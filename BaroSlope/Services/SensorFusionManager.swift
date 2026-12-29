import Foundation
import CoreLocation
import CoreMotion
import Combine

struct RawSegmentSample {
    let startCoord: CLLocationCoordinate2D
    let endCoord: CLLocationCoordinate2D
    let headingDeg: Double
    let distanceM: Double
    let deltaHM: Double
    let gradePct: Double
    let timestamp: Date
}

struct TimestampedFix {
    let timestamp: Date
    let coordinate: CLLocationCoordinate2D
    let speedMps: Double
    let courseDeg: Double
    let horizontalAccuracyM: Double
}

/// Fuses CoreLocation GPS + CoreMotion Barometer with:
/// 1) 1:1 true altitude scale (fixes v1.0 0.28 attenuation bug)
/// 2) Configurable 4.5s barometer phase-lag compensation via GPS ring buffer
/// 3) Pressure spike rejection (window open / door slam / passing truck)
/// 4) Stop freeze (< 5.4 km/h) + 4.5s settle time after long stops
/// 5) Relaxed accuracy gate for UI display while keeping strict <= 35 m gate for learning
final class SensorFusionManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var currentLocation: CLLocation?
    @Published var currentSpeedKmh: Double = 0.0
    @Published var currentHeadingDeg: Double = 0.0
    @Published var horizontalAccuracyM: Double = -1.0
    @Published var isBarometerActive: Bool = false
    @Published var currentLiveGradePct: Double = 0.0
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var sessionDistanceKm: Double = 0.0
    @Published var sessionAscentM: Double = 0.0
    @Published var sessionDescentM: Double = 0.0

    var barometerLagSeconds: Double = 4.5
    var isRecordingEnabled: Bool = true

    var onSegmentCompleted: ((RawSegmentSample) -> Void)?
    var onLocationUpdated: ((CLLocationCoordinate2D, Double, Double, Double) -> Void)?

    private let locationManager = CLLocationManager()
    private let altimeter = CMAltimeter()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.natanmiranda.baroslope.altimeter"
        q.maxConcurrentOperationCount = 1
        return q
    }()

    // GPS ring buffer for 4.5s lag compensation (keeps last 20s of fixes)
    private var fixBuffer: [TimestampedFix] = []
    private let bufferLock = NSLock()

    // Barometer state (protected on motionQueue)
    private var lastBaroAltM: Double?
    private var lastBaroTime: Date?
    private var isStopped: Bool = true
    private var stopStartTime: Date?
    private var settleUntilTime: Date = .distantPast

    // Current accumulating ~25–35 m road segment (paired at t - lag)
    private var segStartCoord: CLLocationCoordinate2D?
    private var segLastCoord: CLLocationCoordinate2D?
    private var segAccumDistM: Double = 0.0
    private var segAccumDeltaHM: Double = 0.0

    // Rolling ~150 m live grade estimator for instant HUD readout
    private var recentDeltas: [(dist: Double, dh: Double)] = []

    private let minSpeedMpsForLearning: Double = 1.5     // 5.4 km/h
    private let maxAccuracyMForLearning: Double = 35.0   // strict for DB learning only
    private let minSegmentDistanceM: Double = 26.0       // ~26-35m segments
    private let maxVerticalSpeedMps: Double = 4.5        // rejects sudden cabin pressure hits
    private let maxPhysicalGradePct: Double = 12.5       // clamps outliers

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = 5.0
        locationManager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = locationManager.authorizationStatus
    }

    func start() {
        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestAlwaysAuthorization()
        }
        enableBackgroundIfAuthorized()
        locationManager.startUpdatingLocation()
        startBarometer()
    }

    func stop() {
        locationManager.stopUpdatingLocation()
        altimeter.stopRelativeAltitudeUpdates()
        DispatchQueue.main.async {
            self.isBarometerActive = false
        }
    }

    func resetSessionStats() {
        DispatchQueue.main.async {
            self.sessionDistanceKm = 0.0
            self.sessionAscentM = 0.0
            self.sessionDescentM = 0.0
        }
    }

    private func enableBackgroundIfAuthorized() {
        let status = locationManager.authorizationStatus
        if status == .authorizedAlways || status == .authorizedWhenInUse {
            if let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
               modes.contains("location") {
                locationManager.allowsBackgroundLocationUpdates = true
                locationManager.showsBackgroundLocationIndicator = true
            }
        }
    }

    private func startBarometer() {
        guard CMAltimeter.isRelativeAltitudeAvailable() else {
            DispatchQueue.main.async { self.isBarometerActive = false }
            return
        }
        altimeter.stopRelativeAltitudeUpdates()
        lastBaroAltM = nil
        lastBaroTime = nil

        altimeter.startRelativeAltitudeUpdates(to: motionQueue) { [weak self] data, error in
            guard let self, error == nil, let data else { return }
            self.handleBarometerSample(relativeAltM: data.relativeAltitude.doubleValue, now: Date())
        }
        DispatchQueue.main.async { self.isBarometerActive = true }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        DispatchQueue.main.async {
            self.authorizationStatus = status
        }
        if status == .authorizedAlways || status == .authorizedWhenInUse {
            enableBackgroundIfAuthorized()
            locationManager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for loc in locations {
            // Reject obviously invalid coordinates only; allow >35m accuracy for map UI display!
            guard loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 200.0 else { continue }

            let speedMps = max(0.0, loc.speed)
            let heading = loc.course >= 0 ? loc.course : currentHeadingDeg

            let fix = TimestampedFix(
                timestamp: loc.timestamp,
                coordinate: loc.coordinate,
                speedMps: speedMps,
                courseDeg: heading,
                horizontalAccuracyM: loc.horizontalAccuracy
            )

            bufferLock.lock()
            fixBuffer.append(fix)
            let cutoff = loc.timestamp.addingTimeInterval(-20.0)
            if fixBuffer.count > 60 {
                fixBuffer.removeAll { $0.timestamp < cutoff }
            }
            bufferLock.unlock()

            DispatchQueue.main.async {
                self.currentLocation = loc
                self.currentSpeedKmh = speedMps * 3.6
                if loc.course >= 0 && speedMps >= 1.2 {
                    self.currentHeadingDeg = loc.course
                }
                self.horizontalAccuracyM = loc.horizontalAccuracy
                self.onLocationUpdated?(loc.coordinate, speedMps, self.currentHeadingDeg, loc.horizontalAccuracy)
            }
        }
    }

    // MARK: - Lag-Compensated 1:1 Barometric Integration

    private func handleBarometerSample(relativeAltM: Double, now: Date) {
        defer {
            lastBaroAltM = relativeAltM
            lastBaroTime = now
        }

        guard let prevAlt = lastBaroAltM, let prevTime = lastBaroTime else {
            return
        }

        let dt = now.timeIntervalSince(prevTime)
        guard dt > 0.1 && dt <= 6.0 else {
            // Long gap in barometer stream -> reset segment cleanly
            resetCurrentSegment()
            return
        }

        // 1:1 physical altitude delta (NO 0.28 low-pass attenuation!)
        let rawDeltaH = relativeAltM - prevAlt

        // Reject sudden cabin pressure hits (door slam / window opened / truck blast)
        let verticalRate = abs(rawDeltaH / dt)
        guard verticalRate <= maxVerticalSpeedMps else {
            return
        }

        // Pair this barometer reading at time `now` with the car's exact GPS fix at `now - barometerLagSeconds`
        let lagTargetTime = now.addingTimeInterval(-barometerLagSeconds)
        guard let laggedFix = interpolatedFix(at: lagTargetTime) else {
            return
        }

        // Freeze barometer during stops (< 5.4 km/h) and enforce 4.5s settle time after stops > 15s
        if laggedFix.speedMps < minSpeedMpsForLearning {
            if !isStopped {
                isStopped = true
                stopStartTime = now
                resetCurrentSegment()
            }
            return
        } else if isStopped {
            isStopped = false
            if let stopStart = stopStartTime, now.timeIntervalSince(stopStart) > 15.0 {
                settleUntilTime = now.addingTimeInterval(4.5)
            }
            stopStartTime = nil
            resetCurrentSegment()
            return
        }

        if now < settleUntilTime {
            resetCurrentSegment()
            return
        }

        // Strict GPS accuracy gate ONLY for learning/recording segments
        guard laggedFix.horizontalAccuracyM > 0 && laggedFix.horizontalAccuracyM <= maxAccuracyMForLearning else {
            resetCurrentSegment()
            return
        }

        if segStartCoord == nil {
            segStartCoord = laggedFix.coordinate
            segLastCoord = laggedFix.coordinate
            segAccumDistM = 0.0
            segAccumDeltaHM = 0.0
            return
        }

        guard let lastC = segLastCoord else { return }
        let stepDistM = GeoUtils.distanceMeters(from: lastC, to: laggedFix.coordinate)

        // Ignore GPS micro-jitter or teleport jumps (> 120 m in a single ~1s tick)
        if stepDistM < 0.8 { return }
        if stepDistM > 120.0 {
            resetCurrentSegment()
            return
        }

        segLastCoord = laggedFix.coordinate
        segAccumDistM += stepDistM
        segAccumDeltaHM += rawDeltaH

        // Update rolling ~150m live grade indicator
        recentDeltas.append((dist: stepDistM, dh: rawDeltaH))
        var sumD = 0.0
        var sumH = 0.0
        var trimCount = 0
        for item in recentDeltas.reversed() {
            sumD += item.dist
            sumH += item.dh
            trimCount += 1
            if sumD >= 150.0 { break }
        }
        if recentDeltas.count > trimCount + 5 {
            recentDeltas.removeFirst(recentDeltas.count - trimCount)
        }
        if sumD >= 40.0 {
            let liveG = max(-maxPhysicalGradePct, min(maxPhysicalGradePct, (sumH / sumD) * 100.0))
            DispatchQueue.main.async {
                self.currentLiveGradePct = liveG
            }
        }

        // Emit completed ~26–35 m road segment when threshold reached
        if segAccumDistM >= minSegmentDistanceM, let startC = segStartCoord {
            let endC = laggedFix.coordinate
            let totalDist = segAccumDistM
            let rawGradePct = (segAccumDeltaHM / totalDist) * 100.0
            let clampedGrade = max(-maxPhysicalGradePct, min(maxPhysicalGradePct, rawGradePct))
            let clampedDeltaH = (clampedGrade / 100.0) * totalDist
            let heading = GeoUtils.bearingDegrees(from: startC, to: endC)

            let sample = RawSegmentSample(
                startCoord: startC,
                endCoord: endC,
                headingDeg: heading,
                distanceM: totalDist,
                deltaHM: clampedDeltaH,
                gradePct: clampedGrade,
                timestamp: lagTargetTime
            )

            // Chain next segment seamlessly from endC
            segStartCoord = endC
            segLastCoord = endC
            segAccumDistM = 0.0
            segAccumDeltaHM = 0.0

            DispatchQueue.main.async {
                self.sessionDistanceKm += totalDist / 1000.0
                if clampedDeltaH > 0 {
                    self.sessionAscentM += clampedDeltaH
                } else {
                    self.sessionDescentM += abs(clampedDeltaH)
                }
                if self.isRecordingEnabled {
                    self.onSegmentCompleted?(sample)
                }
            }
        }
    }

    private func resetCurrentSegment() {
        segStartCoord = nil
        segLastCoord = nil
        segAccumDistM = 0.0
        segAccumDeltaHM = 0.0
    }

    private func interpolatedFix(at targetTime: Date) -> TimestampedFix? {
        bufferLock.lock()
        defer { bufferLock.unlock() }

        guard fixBuffer.count >= 2 else { return nil }
        guard let first = fixBuffer.first, let last = fixBuffer.last else { return nil }
        if targetTime < first.timestamp || targetTime > last.timestamp.addingTimeInterval(0.5) {
            return nil
        }

        // Find bracketing fixes around targetTime
        var idx = fixBuffer.count - 1
        while idx > 0 && fixBuffer[idx - 1].timestamp > targetTime {
            idx -= 1
        }
        guard idx > 0 else { return fixBuffer[0] }

        let a = fixBuffer[idx - 1]
        let b = fixBuffer[idx]
        let span = b.timestamp.timeIntervalSince(a.timestamp)
        guard span > 0.01 && span <= 8.0 else { return b }

        let t = max(0.0, min(1.0, targetTime.timeIntervalSince(a.timestamp) / span))
        let lat = a.coordinate.latitude + (b.coordinate.latitude - a.coordinate.latitude) * t
        let lon = a.coordinate.longitude + (b.coordinate.longitude - a.coordinate.longitude) * t
        let speed = a.speedMps + (b.speedMps - a.speedMps) * t
        let acc = max(a.horizontalAccuracyM, b.horizontalAccuracyM)

        return TimestampedFix(
            timestamp: targetTime,
            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
            speedMps: speed,
            courseDeg: b.courseDeg,
            horizontalAccuracyM: acc
        )
    }
}
