import Foundation
import CoreLocation
import CoreMotion

/// Combines CoreLocation (GPS) and CoreMotion (Barometer) with cabin-pressure spike rejection.
final class SensorFusionManager: NSObject, ObservableObject {
    private let locationManager = CLLocationManager()
    private let altimeter = CMAltimeter()

    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var barometerAvailable: Bool = CMAltimeter.isRelativeAltitudeAvailable()
    @Published var barometerActive: Bool = false
    @Published var currentLocation: CLLocation?
    @Published var speedKmh: Double = 0.0
    @Published var headingDegrees: Double = 0.0
    @Published var pressureHPa: Double = 1013.25
    @Published var filteredRelativeAltitude: Double = 0.0
    @Published var cabinSpikeRejectedCount: Int = 0

    var onFusedSample: ((CLLocation, Double, Double) -> Void)?

    // Internal filter state
    private var lastRawAltitude: Double?
    private var lastAltimeterTimestamp: Date?
    private var currentSpeedMps: Double = 0.0
    private var isInitializedAltitude = false
    private let lowPassAlpha: Double = 0.28

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = 4.0
        locationManager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = locationManager.authorizationStatus
    }

    func start() {
        locationManager.requestAlwaysAuthorization()
        enableBackgroundLocationIfConfigured()
        locationManager.startUpdatingLocation()
        locationManager.startUpdatingHeading()
        startBarometer()
    }

    func stop() {
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        altimeter.stopRelativeAltitudeUpdates()
        barometerActive = false
    }

    private func enableBackgroundLocationIfConfigured() {
        if let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
           modes.contains("location") {
            locationManager.allowsBackgroundLocationUpdates = true
        }
    }

    private func startBarometer() {
        guard CMAltimeter.isRelativeAltitudeAvailable() else {
            barometerAvailable = false
            barometerActive = false
            return
        }
        barometerAvailable = true
        barometerActive = true

        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, error in
            guard let self = self, let data = data, error == nil else { return }
            self.processBarometerReading(
                rawRelativeMeters: data.relativeAltitude.doubleValue,
                pressureKPa: data.pressure.doubleValue
            )
        }
    }

    /// Filters cabin pressure transients (windows opening, AC fans, door closing) using vehicle speed bounds.
    private func processBarometerReading(rawRelativeMeters: Double, pressureKPa: Double) {
        let now = Date()
        pressureHPa = pressureKPa * 10.0

        guard isInitializedAltitude,
              let prevRaw = lastRawAltitude,
              let prevTime = lastAltimeterTimestamp else {
            lastRawAltitude = rawRelativeMeters
            lastAltimeterTimestamp = now
            filteredRelativeAltitude = rawRelativeMeters
            isInitializedAltitude = true
            return
        }

        let dt = max(0.05, now.timeIntervalSince(prevTime))
        let rawDelta = rawRelativeMeters - prevRaw
        lastRawAltitude = rawRelativeMeters
        lastAltimeterTimestamp = now

        // Rule 1: Car is practically stopped (< 5.4 km/h) -> freeze altitude to block weather drift / door slams
        guard currentSpeedMps >= 1.5 else {
            return
        }

        // Rule 2: Physical vertical velocity envelope.
        // Even on an extreme 25% highway ramp, |dh/dt| cannot exceed 0.25 * v + small sensor jitter margin.
        let maxPlausibleDelta = (0.25 * currentSpeedMps + 0.35) * dt
        var acceptedDelta = rawDelta

        if abs(rawDelta) > maxPlausibleDelta {
            cabinSpikeRejectedCount += 1
            // Clamp severe cabin pressure shock (e.g. window opened at 100 km/h)
            acceptedDelta = (rawDelta > 0 ? 1.0 : -1.0) * min(maxPlausibleDelta * 0.25, 0.15)
        }

        // Rule 3: Low-pass exponential smoothing to filter micro-turbulence
        let targetAltitude = filteredRelativeAltitude + acceptedDelta
        filteredRelativeAltitude = filteredRelativeAltitude + lowPassAlpha * (targetAltitude - filteredRelativeAltitude)
    }
}

extension SensorFusionManager: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            self.authorizationStatus = manager.authorizationStatus
            if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
                self.enableBackgroundLocationIfConfigured()
                manager.startUpdatingLocation()
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy >= 0, latest.horizontalAccuracy <= 35 else {
            return
        }

        let speedMps = max(0.0, latest.speed)
        currentSpeedMps = speedMps
        currentLocation = latest
        speedKmh = speedMps * 3.6

        if latest.course >= 0 && speedMps >= 1.5 {
            headingDegrees = latest.course
        }

        let effectiveAltitude = barometerActive ? filteredRelativeAltitude : latest.altitude
        onFusedSample?(latest, effectiveAltitude, headingDegrees)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        if currentSpeedMps < 1.5 && newHeading.trueHeading >= 0 {
            headingDegrees = newHeading.trueHeading
        }
    }
}
