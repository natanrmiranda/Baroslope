import Foundation
import CoreLocation
import Combine
import UIKit

/// Core engine: records barometric micro-segments, refines them via EMA across passes,
/// and continuously evaluates a 500m directional lookahead for >= 3% slopes.
@MainActor
final class ElevationLearningEngine: ObservableObject {
    @Published var sensorManager = SensorFusionManager()
    @Published var settings: AppSettings
    @Published var learnedSegments: [LearnedSegment] = []
    @Published var activeAlert: SlopeAlert?
    @Published var liveGradePercent: Double = 0.0
    @Published var aheadMaxGradePercent: Double = 0.0
    @Published var aheadCoverageMeters: Double = 0.0
    @Published var lookaheadSegmentIDs: Set<UUID> = []
    @Published var isSimulating: Bool = false
    @Published var simulatedCoordinate: CLLocationCoordinate2D?
    @Published var simulatedHeading: Double = 0.0
    @Published var simulatedSpeedKmh: Double = 0.0

    // Spatial hash index for O(1) nearby segment lookup
    private var spatialIndex: [String: [Int]] = [:]

    // Anchor for building the next 25m micro-segment
    private var anchorLocation: CLLocation?
    private var anchorAltitude: Double?
    private var recentDeltaBuffer: [(dist: Double, dh: Double)] = []
    private var simulationTimer: Timer?
    private var simulationStepIndex: Int = 0
    private var simulationTrack: [(coord: CLLocationCoordinate2D, alt: Double, heading: Double)] = []
    private var cancellables = Set<AnyCancellable>()

    init() {
        self.settings = StorageManager.shared.loadSettings()
        self.learnedSegments = StorageManager.shared.loadSegments()
        rebuildSpatialIndex()

        UIApplication.shared.isIdleTimerDisabled = settings.keepScreenAwake

        sensorManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        sensorManager.onFusedSample = { [weak self] location, altitude, heading in
            Task { @MainActor in
                guard let self = self, !self.isSimulating else { return }
                self.handleDrivingSample(
                    coordinate: location.coordinate,
                    altitude: altitude,
                    speedMps: max(0.0, location.speed),
                    heading: heading
                )
            }
        }
    }

    func startSensors() {
        sensorManager.start()
    }

    func updateSettings(_ newSettings: AppSettings) {
        settings = newSettings
        UIApplication.shared.isIdleTimerDisabled = newSettings.keepScreenAwake
        StorageManager.shared.saveSettings(newSettings)
    }

    func clearAllLearnedData() {
        learnedSegments.removeAll()
        spatialIndex.removeAll()
        activeAlert = nil
        lookaheadSegmentIDs.removeAll()
        aheadCoverageMeters = 0
        aheadMaxGradePercent = 0
        StorageManager.shared.saveSegments([])
    }

    var currentDisplayCoordinate: CLLocationCoordinate2D? {
        isSimulating ? simulatedCoordinate : sensorManager.currentLocation?.coordinate
    }

    var currentDisplayHeading: Double {
        isSimulating ? simulatedHeading : sensorManager.headingDegrees
    }

    var currentDisplaySpeedKmh: Double {
        isSimulating ? simulatedSpeedKmh : sensorManager.speedKmh
    }

    // MARK: - Spatial Index

    private func rebuildSpatialIndex() {
        spatialIndex.removeAll()
        for (idx, seg) in learnedSegments.enumerated() {
            let key = GeoMath.spatialKey(lat: seg.midLat, lon: seg.midLon)
            spatialIndex[key, default: []].append(idx)
        }
    }

    private func nearbySegmentIndices(around coord: CLLocationCoordinate2D, cellRadius: Int = 1) -> [Int] {
        let baseLat = Int(floor(coord.latitude * 1000.0))
        let baseLon = Int(floor(coord.longitude * 1000.0))
        var result: [Int] = []
        for dLat in -cellRadius...cellRadius {
            for dLon in -cellRadius...cellRadius {
                let key = "\(baseLat + dLat)_\(baseLon + dLon)"
                if let list = spatialIndex[key] {
                    result.append(contentsOf: list)
                }
            }
        }
        return result
    }

    // MARK: - Core Learning & Lookahead Pipeline

    private func handleDrivingSample(
        coordinate: CLLocationCoordinate2D,
        altitude: Double,
        speedMps: Double,
        heading: Double
    ) {
        let currentLoc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)

        // 1. Record / Learn micro-segment every ~25m when moving
        if settings.learningEnabled && speedMps >= 1.5 {
            if let anchor = anchorLocation, let anchorAlt = anchorAltitude {
                let dist = currentLoc.distance(from: anchor)
                if dist >= settings.segmentLengthMeters {
                    if dist <= 120.0 { // reject GPS teleports
                        let dh = altitude - anchorAlt
                        let segHeading = GeoMath.bearing(from: anchor.coordinate, to: coordinate)
                        recordOrRefineSegment(
                            start: anchor.coordinate,
                            end: coordinate,
                            heading: segHeading,
                            distance: dist,
                            deltaH: dh
                        )
                        updateLiveGrade(distance: dist, deltaH: dh)
                    }
                    anchorLocation = currentLoc
                    anchorAltitude = altitude
                }
            } else {
                anchorLocation = currentLoc
                anchorAltitude = altitude
            }
        }

        // 2. Run 500m directional lookahead
        evaluateLookahead(from: coordinate, heading: heading)
    }

    private func updateLiveGrade(distance: Double, deltaH: Double) {
        recentDeltaBuffer.append((distance, deltaH))
        if recentDeltaBuffer.count > 4 { // ~100m rolling live grade
            recentDeltaBuffer.removeFirst()
        }
        let totalD = recentDeltaBuffer.reduce(0.0) { $0 + $1.dist }
        let totalH = recentDeltaBuffer.reduce(0.0) { $0 + $1.dh }
        if totalD >= 20.0 {
            liveGradePercent = (totalH / totalD) * 100.0
        }
    }

    private func recordOrRefineSegment(
        start: CLLocationCoordinate2D,
        end: CLLocationCoordinate2D,
        heading: Double,
        distance: Double,
        deltaH: Double
    ) {
        let mid = CLLocationCoordinate2D(
            latitude: (start.latitude + end.latitude) * 0.5,
            longitude: (start.longitude + end.longitude) * 0.5
        )

        // Clamp unrealistic single-segment grade (> 28%)
        let clampedDH = max(-distance * 0.28, min(distance * 0.28, deltaH))
        let newGrade = (clampedDH / distance) * 100.0

        // Search existing directional match within 22m and +-35 deg heading
        let candidates = nearbySegmentIndices(around: mid, cellRadius: 1)
        var bestIdx: Int?
        var bestDist: Double = 22.0

        for idx in candidates {
            let seg = learnedSegments[idx]
            let hDiff = GeoMath.angleDifference(seg.headingDegrees, heading)
            guard hDiff <= 35.0 else { continue }

            let d = GeoMath.distance(from: seg.midCoordinate, to: mid)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }

        if let idx = bestIdx {
            // Refine existing segment using Exponential Moving Average (EMA)
            var seg = learnedSegments[idx]
            let nextCount = seg.sampleCount + 1
            let alpha = max(0.20, 1.0 / Double(nextCount))
            seg.deltaH = (1.0 - alpha) * seg.deltaH + alpha * clampedDH
            seg.distanceMeters = (1.0 - alpha) * seg.distanceMeters + alpha * distance
            seg.gradePercent = (seg.deltaH / max(1.0, seg.distanceMeters)) * 100.0
            seg.sampleCount = nextCount
            seg.lastUpdated = Date()
            learnedSegments[idx] = seg
        } else {
            let newSeg = LearnedSegment(
                id: UUID(),
                startLat: start.latitude,
                startLon: start.longitude,
                endLat: end.latitude,
                endLon: end.longitude,
                midLat: mid.latitude,
                midLon: mid.longitude,
                headingDegrees: heading,
                distanceMeters: distance,
                deltaH: clampedDH,
                gradePercent: newGrade,
                sampleCount: 1,
                lastUpdated: Date()
            )
            let newIdx = learnedSegments.count
            learnedSegments.append(newSeg)
            let key = GeoMath.spatialKey(lat: mid.latitude, lon: mid.longitude)
            spatialIndex[key, default: []].append(newIdx)
        }

        StorageManager.shared.saveSegments(learnedSegments)
    }

    // MARK: - 500m Directional Lookahead (Chain Following)

    private func evaluateLookahead(from origin: CLLocationCoordinate2D, heading: Double) {
        let targetDistance = settings.lookaheadMeters
        var chain: [LearnedSegment] = []
        var visitedIDs = Set<UUID>()

        var cursorCoord = origin
        var cursorHeading = heading
        var accumulatedDist: Double = 0.0

        // Chain learned road segments ahead along curves up to lookaheadMeters + 50m
        for _ in 0..<40 {
            if accumulatedDist >= targetDistance + 50.0 { break }

            let candidates = nearbySegmentIndices(around: cursorCoord, cellRadius: 1)
            var bestSeg: LearnedSegment?
            var bestScore: Double = Double.greatestFiniteMagnitude

            for idx in candidates {
                let seg = learnedSegments[idx]
                if visitedIDs.contains(seg.id) { continue }

                let hDiff = GeoMath.angleDifference(seg.headingDegrees, cursorHeading)
                guard hDiff <= 45.0 else { continue }

                let offset = GeoMath.relativeOffset(
                    from: cursorCoord,
                    headingDegrees: cursorHeading,
                    to: seg.midCoordinate
                )
                // Must be ahead (5m to 85m) and laterally close to current trajectory (< 35m)
                guard offset.forward >= 5.0 && offset.forward <= 85.0 && offset.lateral <= 35.0 else {
                    continue
                }

                let score = offset.forward + offset.lateral * 2.2 + hDiff * 0.5
                if score < bestScore {
                    bestScore = score
                    bestSeg = seg
                }
            }

            guard let nextSeg = bestSeg else { break }
            visitedIDs.insert(nextSeg.id)
            chain.append(nextSeg)
            accumulatedDist += nextSeg.distanceMeters
            cursorCoord = nextSeg.endCoordinate
            cursorHeading = nextSeg.headingDegrees
        }

        lookaheadSegmentIDs = visitedIDs
        aheadCoverageMeters = accumulatedDist

        guard !chain.isEmpty else {
            aheadMaxGradePercent = 0.0
            activeAlert = nil
            return
        }

        // Evaluate both:
        // (A) Cumulative grade across the whole lookahead corridor (up to 500m)
        // (B) Sliding sub-window (~150m) so a dip followed by a climb doesn't cancel out
        var strongestGrade: Double = 0.0
        var strongestAlert: SlopeAlert?

        // (A) Overall lookahead corridor
        if accumulatedDist >= 100.0 {
            let totalDH = chain.reduce(0.0) { $0 + $1.deltaH }
            let totalGrade = (totalDH / accumulatedDist) * 100.0
            strongestGrade = totalGrade
            if qualifiesForAlert(grade: totalGrade) {
                let minSamples = chain.map(\.sampleCount).min() ?? 1
                strongestAlert = SlopeAlert(
                    distanceAheadMeters: min(accumulatedDist, targetDistance),
                    gradePercent: totalGrade,
                    totalDeltaHMeters: totalDH,
                    targetCoordinate: chain.last!.endCoordinate,
                    sampleConfidence: minSamples
                )
            }
        }

        // (B) Sliding sub-window (~125m to 200m) starting at each point along the next 500m
        var distPrefix: Double = 0.0
        for i in 0..<chain.count {
            var winDist = 0.0
            var winDH = 0.0
            var endIdx = i
            while endIdx < chain.count && winDist < 150.0 {
                winDist += chain[endIdx].distanceMeters
                winDH += chain[endIdx].deltaH
                endIdx += 1
            }
            if winDist >= 75.0 {
                let winGrade = (winDH / winDist) * 100.0
                if abs(winGrade) > abs(strongestGrade) {
                    strongestGrade = winGrade
                }
                if qualifiesForAlert(grade: winGrade) {
                    let currentBestAbs = strongestAlert?.absGrade ?? 0.0
                    if abs(winGrade) > currentBestAbs {
                        let alertDist = max(50.0, distPrefix)
                        let sampleConf = chain[i..<endIdx].map(\.sampleCount).min() ?? 1
                        strongestAlert = SlopeAlert(
                            distanceAheadMeters: alertDist,
                            gradePercent: winGrade,
                            totalDeltaHMeters: winDH,
                            targetCoordinate: chain[i].midCoordinate,
                            sampleConfidence: sampleConf
                        )
                    }
                }
            }
            distPrefix += chain[i].distanceMeters
        }

        aheadMaxGradePercent = strongestGrade
        activeAlert = strongestAlert

        if let alert = strongestAlert, settings.voiceAlertsEnabled {
            VoiceAlertManager.shared.speakIfAppropriate(alert: alert, currentLocation: origin)
        }
    }

    private func qualifiesForAlert(grade: Double) -> Bool {
        let thresh = settings.gradeThresholdPercent
        switch settings.alertMode {
        case .both:
            return abs(grade) >= thresh
        case .uphillOnly:
            return grade >= thresh
        case .downhillOnly:
            return grade <= -thresh
        }
    }

    // MARK: - Built-in Route Simulation (for indoor testing)

    func toggleSimulation() {
        if isSimulating {
            stopSimulation()
        } else {
            startSimulation()
        }
    }

    private func startSimulation() {
        stopSimulation()
        VoiceAlertManager.shared.resetCooldown()

        // Base coordinate: uses current GPS if available, otherwise Salvador coastal avenue
        let startLat = sensorManager.currentLocation?.coordinate.latitude ?? -12.9890
        let startLon = sensorManager.currentLocation?.coordinate.longitude ?? -38.4500

        // Build a 1.6 km virtual learned road heading North-East (~35 deg):
        // 0m - 550m: flat (0.3%)
        // 550m - 1050m: steep uphill (+4.6% -> +23m over 500m)
        // 1050m - 1600m: steep downhill (-3.8% -> -21m over 550m)
        let stepMeters = 25.0
        let headingRad = 35.0 * .pi / 180.0
        let metersPerDegLat = 111_132.0
        let metersPerDegLon = 111_320.0 * cos(startLat * .pi / 180.0)

        var track: [(coord: CLLocationCoordinate2D, alt: Double, heading: Double)] = []
        var alt: Double = 10.0

        for step in 0...64 {
            let d = Double(step) * stepMeters
            let dLat = (d * cos(headingRad)) / metersPerDegLat
            let dLon = (d * sin(headingRad)) / metersPerDegLon
            let coord = CLLocationCoordinate2D(latitude: startLat + dLat, longitude: startLon + dLon)

            if step > 0 {
                if d <= 550 {
                    alt += stepMeters * 0.003
                } else if d <= 1050 {
                    alt += stepMeters * 0.046
                } else {
                    alt -= stepMeters * 0.038
                }
            }
            track.append((coord, alt, 35.0))
        }

        // Pre-seed this simulated road as already "learned" (2 passes) so 500m alerts trigger immediately!
        for i in 0..<(track.count - 1) {
            let a = track[i]
            let b = track[i + 1]
            let segDist = GeoMath.distance(from: a.coord, to: b.coord)
            let dh = b.alt - a.alt
            recordOrRefineSegment(start: a.coord, end: b.coord, heading: 35.0, distance: segDist, deltaH: dh)
        }

        simulationTrack = track
        simulationStepIndex = 0
        isSimulating = true
        simulatedSpeedKmh = 60.0

        simulationTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                guard self.simulationStepIndex < self.simulationTrack.count else {
                    self.stopSimulation()
                    return
                }
                let pt = self.simulationTrack[self.simulationStepIndex]
                self.simulatedCoordinate = pt.coord
                self.simulatedHeading = pt.heading
                self.handleDrivingSample(
                    coordinate: pt.coord,
                    altitude: pt.alt,
                    speedMps: 60.0 / 3.6,
                    heading: pt.heading
                )
                self.simulationStepIndex += 1
            }
        }
    }

    func stopSimulation() {
        simulationTimer?.invalidate()
        simulationTimer = nil
        isSimulating = false
        simulatedCoordinate = nil
        simulatedSpeedKmh = 0.0
    }
}
