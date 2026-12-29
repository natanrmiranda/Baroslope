import Foundation

final class StorageManager {
    static let shared = StorageManager()

    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "com.natanmiranda.baroslope.storage", qos: .utility)

    private let segmentsFileName = "baroslope_segments_v11.json"
    private let legacyV1FileName = "segments.json"
    private let settingsFileName = "baroslope_settings_v11.json"
    private let seedVersionKey = "BaroSlope_SeedVersion_Applied"
    private let currentSeedVersion = "1.1.0-fused-713km"

    private var saveWorkItem: DispatchWorkItem?
    private var pendingSegments: [RoadSegment]?
    private var isDirty = false

    private var documentsURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var segmentsURL: URL {
        documentsURL.appendingPathComponent(segmentsFileName)
    }

    private var settingsURL: URL {
        documentsURL.appendingPathComponent(settingsFileName)
    }

    private init() {}

    // MARK: - Settings

    func loadSettings() -> BaroSlopeSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? JSONDecoder().decode(BaroSlopeSettings.self, from: data) else {
            return BaroSlopeSettings()
        }
        return decoded
    }

    func saveSettings(_ settings: BaroSlopeSettings) {
        ioQueue.async { [settingsURL] in
            if let data = try? JSONEncoder().encode(settings) {
                try? data.write(to: settingsURL, options: .atomic)
            }
        }
    }

    // MARK: - Segments Load & v1.1 Seed Migration

    func loadSegmentsOrSeed() -> (segments: [RoadSegment], loadedFromSeed: Bool) {
        let appliedVersion = UserDefaults.standard.string(forKey: seedVersionKey)

        // If v1.1 database already exists and seed version matches, load it directly
        if appliedVersion == currentSeedVersion, fileManager.fileExists(atPath: segmentsURL.path) {
            if let loaded = decodeSegments(from: segmentsURL) {
                return (loaded, false)
            }
        }

        // Backup any legacy v1.0 file if present (never overwrite user's old data without backup)
        let legacyURL = documentsURL.appendingPathComponent(legacyV1FileName)
        let backupURL = documentsURL.appendingPathComponent("segments_v1_backup.json")
        if fileManager.fileExists(atPath: legacyURL.path) && !fileManager.fileExists(atPath: backupURL.path) {
            try? fileManager.copyItem(at: legacyURL, to: backupURL)
        }

        // Load calibrated & fused v1.1 seed bundled in the .ipa
        if let seeded = loadBundledSeed() {
            saveImmediately(seeded)
            UserDefaults.standard.set(currentSeedVersion, forKey: seedVersionKey)
            return (seeded, true)
        }

        // Fallback to existing file if bundle seed missing
        if let loaded = decodeSegments(from: segmentsURL) {
            return (loaded, false)
        }
        return ([], false)
    }

    func loadBundledSeed() -> [RoadSegment]? {
        guard let url = Bundle.main.url(forResource: "seed_segments", withExtension: "json") else {
            return nil
        }
        return decodeSegments(from: url)
    }

    private func decodeSegments(from url: URL) -> [RoadSegment]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([RoadSegment].self, from: data)
    }

    // MARK: - Batched Disk Persistence (every 30s or immediate on background)

    func scheduleBatchedSave(_ segments: [RoadSegment], delaySeconds: Double = 30.0) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.pendingSegments = segments
            self.isDirty = true

            // Keep existing timer if one is already pending (true 30s batching!)
            if self.saveWorkItem != nil { return }

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.saveWorkItem = nil
                self.flushLocked()
            }
            self.saveWorkItem = work
            self.ioQueue.asyncAfter(deadline: .now() + delaySeconds, execute: work)
        }
    }

    func flushNow(segments: [RoadSegment]? = nil) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            if let segments {
                self.pendingSegments = segments
                self.isDirty = true
            }
            self.saveWorkItem?.cancel()
            self.saveWorkItem = nil
            self.flushLocked()
        }
    }

    func saveImmediately(_ segments: [RoadSegment]) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.pendingSegments = segments
            self.isDirty = true
            self.saveWorkItem?.cancel()
            self.saveWorkItem = nil
            self.flushLocked()
        }
    }

    private func flushLocked() {
        guard isDirty, let snapshot = pendingSegments else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: segmentsURL, options: .atomic)
            isDirty = false
        }
    }

    // MARK: - CSV Export (identical schema to BaroSlope_Rotas.csv)

    func exportCSV(segments: [RoadSegment]) -> URL? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        var lines = [String]()
        lines.reserveCapacity(segments.count + 1)
        lines.append("start_lat,start_lon,end_lat,end_lon,heading_deg,distance_m,delta_h_m,grade_pct,samples,last_updated")

        for s in segments {
            let ts = formatter.string(from: s.lastUpdated)
            let line = String(
                format: "%.6f,%.6f,%.6f,%.6f,%.1f,%.1f,%.3f,%.2f,%d,%@",
                s.startLat, s.startLon, s.endLat, s.endLon,
                s.headingDeg, s.distanceM, s.deltaHM, s.gradePct,
                s.samples, ts
            )
            lines.append(line)
        }

        let csvContent = lines.joined(separator: "\n")
        let exportURL = fileManager.temporaryDirectory.appendingPathComponent("BaroSlope_Rotas_v11.csv")
        do {
            try csvContent.write(to: exportURL, atomically: true, encoding: .utf8)
            return exportURL
        } catch {
            return nil
        }
    }
}
