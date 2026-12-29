import Foundation
import CoreLocation
import Combine

/// Spatial hash grid + Bidirectional Learning + Bidirectional Predictive I-See Lookahead Engine.
@MainActor
final class ElevationLearningEngine: ObservableObject {
    @Published private(set) var segments: [RoadSegment] = []
    @Published var lookahead: LookaheadState = LookaheadState()
    @Published var settings: BaroSlopeSettings
    @Published var isRecording: Bool = true
    @Published var databaseStatusBanner: String = ""

    /// Incremented whenever the road database changes so MapKit refreshes overlays cleanly
    @Published private(set) var mapDataRevision: Int = 0

    private struct GridKey: Hashable {
        let latIdx: Int
        let lonIdx: Int
    }

    // ~220m spatial grid cells for O(1) lookup across 20,000+ segments
    private let cellSizeDeg: Double = 0.002
    private var spatialIndex: [GridKey: [Int]] = [:]

    private let storage = StorageManager.shared
    private let alerts = AcousticAlertManager.shared
    private var lastLookaheadEvalTime: Date = .distantPast

    init() {
        let loadedSettings = StorageManager.shared.loadSettings()
        self.settings = loadedSettings
        self.isRecording = loadedSettings.autoRecordWhenDriving

        let result = storage.loadSegmentsOrSeed()
        self.segments = result.segments
        rebuildSpatialIndex()
        self.mapDataRevision += 1

        if result.loadedFromSeed {
            self.databaseStatusBanner = "Rota calibrada carregada (\(result.segments.count) trechos)"
        } else {
            self.databaseStatusBanner = "\(result.segments.count) trechos na memória"
        }
    }

    // MARK: - Settings & Maintenance

    func updateSettings(_ newSettings: BaroSlopeSettings) {
        self.settings = newSettings
        storage.saveSettings(newSettings)
    }

    func applyPreset(_ preset: VehiclePreset) {
        var updated = settings
        updated.preset = preset
        if preset != .custom {
            updated.glideDescentThresholdPct = preset.defaultGlideThreshold
            updated.cutOffDescentThresholdPct = preset.defaultCutOffThreshold
            updated.climbAlertThresholdPct = preset.defaultClimbThreshold
        }
        updateSettings(updated)
    }

    func restoreCalibratedSeed() {
        if let seeded = storage.loadBundledSeed() {
            self.segments = seeded
            rebuildSpatialIndex()
            self.mapDataRevision += 1
            storage.saveImmediately(seeded)
            self.databaseStatusBanner = "Rota calibrada restaurada (\(seeded.count) trechos)"
        }
    }

    func clearAllSegments() {
        self.segments = []
        self.spatialIndex = [:]
        self.lookahead = LookaheadState()
        self.mapDataRevision += 1
        storage.saveImmediately([])
        self.databaseStatusBanner = "Base limpa"
    }

    func flushToDiskNow() {
        storage.flushNow(segments: segments)
    }

    func exportCSVURL() -> URL? {
        storage.exportCSV(segments: segments)
    }

    // MARK: - Spatial Index

    private func gridKey(lat: Double, lon: Double) -> GridKey {
        GridKey(
            latIdx: Int(floor(lat / cellSizeDeg)),
            lonIdx: Int(floor(lon / cellSizeDeg))
        )
    }

    private func rebuildSpatialIndex() {
        var idx = [GridKey: [Int]]()
        idx.reserveCapacity(segments.count / 4)
        for i in segments.indices {
            let s = segments[i]
            let key = gridKey(lat: s.midLat, lon: s.midLon)
            idx[key, default: []].append(i)
        }
        self.spatialIndex = idx
    }

    private func candidateIndicesNear(_ coord: CLLocationCoordinate2D, radiusCells: Int = 1) -> [Int] {
        let center = gridKey(lat: coord.latitude, lon: coord.longitude)
        var result = [Int]()
        for dLat in -radiusCells...radiusCells {
            for dLon in -radiusCells...radiusCells {
                let k = GridKey(latIdx: center.latIdx + dLat, lonIdx: center.lonIdx + dLon)
                if let list = spatialIndex[k] {
                    result.append(contentsOf: list)
                }
            }
        }
        return result
    }

    // MARK: - Bidirectional Segment Learning (Fuses Forward & Opposite Passes)

    func ingestSample(_ sample: RawSegmentSample) {
        guard isRecording else { return }

        let mid = CLLocationCoordinate2D(
            latitude: (sample.startCoord.latitude + sample.endCoord.latitude) * 0.5,
            longitude: (sample.startCoord.longitude + sample.endCoord.longitude) * 0.5
        )
        let candidates = candidateIndicesNear(mid, radiusCells: 1)

        var bestIndex: Int?
        var bestDist = Double.greatestFiniteMagnitude
        var bestIsOpposite = false

        for idx in candidates {
            let seg = segments[idx]
            let d = GeoUtils.distanceMeters(from: mid, to: seg.midCoord)
            if d > 32.0 { continue }

            let fwdDiff = GeoUtils.angleDiff(sample.headingDeg, seg.headingDeg)
            if fwdDiff <= 35.0 && d < bestDist {
                bestDist = d
                bestIndex = idx
                bestIsOpposite = false
                continue
            }

            let revDiff = GeoUtils.angleDiff(sample.headingDeg, seg.oppositeHeadingDeg)
            if revDiff <= 35.0 && d < bestDist {
                bestDist = d
                bestIndex = idx
                bestIsOpposite = true
            }
        }

        if let idx = bestIndex {
            // Weighted running average (caps weight growth at 10 so recent calibrations still refine)
            var existing = segments[idx]
            let measuredGradeInExistingDir = bestIsOpposite ? -sample.gradePct : sample.gradePct
            let weight = Double(min(existing.samples, 10))
            let newGrade = (existing.gradePct * weight + measuredGradeInExistingDir) / (weight + 1.0)
            existing.gradePct = (newGrade * 100.0).rounded() / 100.0
            existing.deltaHM = ((newGrade / 100.0) * existing.distanceM * 1000.0).rounded() / 1000.0
            existing.samples += 1
            existing.lastUpdated = sample.timestamp
            segments[idx] = existing
        } else {
            let newSeg = RoadSegment(
                id: UUID(),
                startLat: sample.startCoord.latitude,
                startLon: sample.startCoord.longitude,
                endLat: sample.endCoord.latitude,
                endLon: sample.endCoord.longitude,
                headingDeg: (sample.headingDeg * 10.0).rounded() / 10.0,
                distanceM: (sample.distanceM * 10.0).rounded() / 10.0,
                deltaHM: (sample.deltaHM * 1000.0).rounded() / 1000.0,
                gradePct: (sample.gradePct * 100.0).rounded() / 100.0,
                samples: 1,
                lastUpdated: sample.timestamp
            )
            let newIdx = segments.count
            segments.append(newSeg)
            let key = gridKey(lat: newSeg.midLat, lon: newSeg.midLon)
            spatialIndex[key, default: []].append(newIdx)
            if newIdx % 10 == 0 {
                mapDataRevision += 1
            }
        }

        // Batched save every 30s on background queue
        storage.scheduleBatchedSave(segments, delaySeconds: 30.0)
    }

    // MARK: - Bidirectional Predictive I-See Lookahead

    func evaluateLookahead(
        at coord: CLLocationCoordinate2D,
        speedMps: Double,
        headingDeg: Double
    ) {
        let now = Date()
        guard now.timeIntervalSince(lastLookaheadEvalTime) >= 0.8 else { return }
        lastLookaheadEvalTime = now

        // Dynamic speed-based lookahead: 18s ahead clamped to [300 m, 600 m]
        let targetLookaheadM = max(300.0, min(600.0, speedMps * settings.dynamicLookaheadSeconds))

        // Walk forward up to targetLookaheadM
        let forwardWalk = walkRoad(
            from: coord,
            headingDeg: headingDeg,
            maxDistanceM: targetLookaheadM
        )

        guard forwardWalk.coveredM >= 150.0 else {
            var empty = LookaheadState()
            empty.lookaheadWindowM = targetLookaheadM
            empty.hasCoverage = false
            self.lookahead = empty
            return
        }

        // Walk backward 250m to know what slope we just came from (for accurate Crista & Vale detection!)
        let backwardWalk = walkRoad(
            from: coord,
            headingDeg: GeoUtils.oppositeHeading(headingDeg),
            maxDistanceM: 250.0
        )
        // Because backwardWalk walks against direction of travel, negate its deltaH to get our recent driven grade
        let behindGradePct: Double = backwardWalk.coveredM >= 80.0
            ? (-backwardWalk.totalDeltaH / backwardWalk.coveredM) * 100.0
            : 0.0

        let aheadGradePct = (forwardWalk.totalDeltaH / forwardWalk.coveredM) * 100.0

        // Also inspect the first 350m ahead specifically for crisp crest/valley transitions
        let aheadShortGradePct = forwardWalk.gradeUpTo(distanceM: min(350.0, forwardWalk.coveredM))

        // Classify I-See event with priority order:
        // 1. Crest I-See (climbing >= +2% now, turning to descent <= -2% ahead)
        // 2. Valley Momentum (descending <= -2% now, turning to climb >= +2% ahead)
        // 3. Strong Cut-Off Descent (<= -4.0% on Polo)
        // 4. Mild Glide / Roda-Livre Descent (-3.0% to -3.9% on Polo)
        // 5. Steep Climb (>= +3.5%)
        let crestMin = settings.crestTransitionMinPct
        let cutOffThresh = -abs(settings.cutOffDescentThresholdPct)
        let glideThresh = -abs(settings.glideDescentThresholdPct)
        let climbThresh = abs(settings.climbAlertThresholdPct)

        var alertKind: PredictiveAlertKind = .none
        if behindGradePct >= crestMin && aheadShortGradePct <= -crestMin {
            alertKind = .crestISee
        } else if behindGradePct <= -crestMin && aheadShortGradePct >= crestMin {
            alertKind = .valleyMomentum
        } else if aheadGradePct <= cutOffThresh {
            alertKind = .descentCutOff
        } else if aheadGradePct <= glideThresh {
            alertKind = .descentGlide
        } else if aheadGradePct >= climbThresh {
            alertKind = .steepClimb
        }

        let state = LookaheadState(
            hasCoverage: true,
            usedReverseFallback: forwardWalk.usedReverse,
            lookaheadWindowM: targetLookaheadM,
            coveredDistanceM: forwardWalk.coveredM,
            aheadGradePct: aheadGradePct,
            aheadDeltaHM: forwardWalk.totalDeltaH,
            behindGradePct: behindGradePct,
            activeAlert: alertKind,
            sampleConfidence: forwardWalk.minSamples,
            profile: forwardWalk.profile
        )
        self.lookahead = state

        // Fire acoustic/voice alerts only when genuinely driving on road (>= 35 km/h)
        if alertKind != .none && speedMps >= (35.0 / 3.6) {
            alerts.triggerAlert(
                kind: alertKind,
                aheadGradePct: aheadGradePct,
                lookaheadM: forwardWalk.coveredM,
                mode: settings.audioMode
            )
        }
    }

    private struct WalkResult {
        let coveredM: Double
        let totalDeltaH: Double
        let usedReverse: Bool
        let minSamples: Int
        let profile: [ElevationProfilePoint]

        func gradeUpTo(distanceM: Double) -> Double {
            guard distanceM > 30.0, let pt = profile.last(where: { $0.distanceM <= distanceM }) ?? profile.last,
                  pt.distanceM > 30.0 else {
                return coveredM > 0 ? (totalDeltaH / coveredM) * 100.0 : 0.0
            }
            return (pt.relativeAltM / pt.distanceM) * 100.0
        }
    }

    private func walkRoad(
        from startCoord: CLLocationCoordinate2D,
        headingDeg: Double,
        maxDistanceM: Double
    ) -> WalkResult {
        var cursor = startCoord
        var curHeading = headingDeg
        var visited = Set<Int>()
        var coveredM = 0.0
        var cumAltM = 0.0
        var usedReverse = false
        var minSamples = Int.max
        var points: [ElevationProfilePoint] = [
            ElevationProfilePoint(id: 0, distanceM: 0.0, relativeAltM: 0.0, gradePct: 0.0)
        ]

        let maxSteps = 26
        for step in 0..<maxSteps {
            if coveredM >= maxDistanceM { break }

            let candidates = candidateIndicesNear(cursor, radiusCells: 1)
            let searchLimitM: Double = (step == 0) ? 55.0 : 48.0

            var bestIdx: Int?
            var bestScore = Double.greatestFiniteMagnitude
            var bestReversed = false

            for idx in candidates where !visited.contains(idx) {
                let seg = segments[idx]

                // Forward direction match: enter near startCoord, exit at endCoord
                let fwdAng = GeoUtils.angleDiff(curHeading, seg.headingDeg)
                if fwdAng <= 48.0 {
                    let entryDist = (step == 0)
                        ? min(GeoUtils.distanceMeters(from: cursor, to: seg.startCoord),
                              GeoUtils.distanceMeters(from: cursor, to: seg.midCoord))
                        : GeoUtils.distanceMeters(from: cursor, to: seg.startCoord)
                    if entryDist <= searchLimitM {
                        let score = entryDist + fwdAng * 0.35
                        if score < bestScore {
                            bestScore = score
                            bestIdx = idx
                            bestReversed = false
                        }
                    }
                }

                // Reverse direction match (bidirectional fallback): enter near endCoord, exit at startCoord
                let revAng = GeoUtils.angleDiff(curHeading, seg.oppositeHeadingDeg)
                if revAng <= 48.0 {
                    let entryDist = (step == 0)
                        ? min(GeoUtils.distanceMeters(from: cursor, to: seg.endCoord),
                              GeoUtils.distanceMeters(from: cursor, to: seg.midCoord))
                        : GeoUtils.distanceMeters(from: cursor, to: seg.endCoord)
                    if entryDist <= searchLimitM {
                        let score = entryDist + revAng * 0.35 + 1.5 // tiny tie-breaker toward native forward
                        if score < bestScore {
                            bestScore = score
                            bestIdx = idx
                            bestReversed = true
                        }
                    }
                }
            }

            guard let chosenIdx = bestIdx else { break }
            visited.insert(chosenIdx)

            let seg = segments[chosenIdx]
            let effDH = bestReversed ? -seg.deltaHM : seg.deltaHM
            let effGrade = bestReversed ? -seg.gradePct : seg.gradePct
            if bestReversed { usedReverse = true }
            minSamples = min(minSamples, seg.samples)

            coveredM += seg.distanceM
            cumAltM += effDH
            points.append(
                ElevationProfilePoint(
                    id: step + 1,
                    distanceM: coveredM,
                    relativeAltM: cumAltM,
                    gradePct: effGrade
                )
            )

            cursor = bestReversed ? seg.startCoord : seg.endCoord
            curHeading = bestReversed ? seg.oppositeHeadingDeg : seg.headingDeg
        }

        return WalkResult(
            coveredM: coveredM,
            totalDeltaH: cumAltM,
            usedReverse: usedReverse,
            minSamples: minSamples == Int.max ? 0 : minSamples,
            profile: points
        )
    }

    // MARK: - Viewport Polyline Batching for 60 FPS MapKit Rendering

    enum SlopeColorBand: Int {
        case flat = 0
        case glideDescent = 1
        case cutOffDescent = 2
        case climb = 3
    }

    struct MapSegmentBatch {
        let coordinates: [CLLocationCoordinate2D]
        let band: SlopeColorBand
    }

    func visibleSegmentBatches(
        center: CLLocationCoordinate2D,
        radiusDegrees: Double = 0.14
    ) -> [MapSegmentBatch] {
        let minLat = center.latitude - radiusDegrees
        let maxLat = center.latitude + radiusDegrees
        let minLon = center.longitude - radiusDegrees
        let maxLon = center.longitude + radiusDegrees

        let glideT = -abs(settings.glideDescentThresholdPct)
        let cutOffT = -abs(settings.cutOffDescentThresholdPct)
        let climbT = abs(settings.climbAlertThresholdPct)

        var batches = [MapSegmentBatch]()
        var curCoords = [CLLocationCoordinate2D]()
        var curBand: SlopeColorBand?

        func flush() {
            if curCoords.count >= 2, let b = curBand {
                batches.append(MapSegmentBatch(coordinates: curCoords, band: b))
            }
            curCoords.removeAll(keepingCapacity: true)
            curBand = nil
        }

        for seg in segments {
            guard seg.midLat >= minLat && seg.midLat <= maxLat &&
                  seg.midLon >= minLon && seg.midLon <= maxLon else {
                flush()
                continue
            }

            let band: SlopeColorBand
            if seg.gradePct <= cutOffT {
                band = .cutOffDescent
            } else if seg.gradePct <= glideT {
                band = .glideDescent
            } else if seg.gradePct >= climbT {
                band = .climb
            } else {
                band = .flat
            }

            if let activeBand = curBand, activeBand == band, let last = curCoords.last {
                let gap = GeoUtils.distanceMeters(from: last, to: seg.startCoord)
                if gap <= 80.0 {
                    curCoords.append(seg.endCoord)
                    continue
                }
            }
            flush()
            curBand = band
            curCoords = [seg.startCoord, seg.endCoord]
        }
        flush()
        return batches
    }
}
