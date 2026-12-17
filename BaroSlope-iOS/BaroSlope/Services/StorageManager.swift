import Foundation

final class StorageManager {
    static let shared = StorageManager()

    private let segmentsURL: URL
    private let settingsURL: URL
    private let queue = DispatchQueue(label: "com.baroslope.storage", qos: .utility)

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.segmentsURL = docs.appendingPathComponent("baroslope_segments.json")
        self.settingsURL = docs.appendingPathComponent("baroslope_settings.json")
    }

    func loadSegments() -> [LearnedSegment] {
        guard let data = try? Data(contentsOf: segmentsURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([LearnedSegment].self, from: data)) ?? []
    }

    func saveSegments(_ segments: [LearnedSegment]) {
        queue.async { [segmentsURL] in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(segments) else { return }
            try? data.write(to: segmentsURL, options: .atomic)
        }
    }

    func loadSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: settingsURL) else { return AppSettings() }
        return (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    func saveSettings(_ settings: AppSettings) {
        queue.async { [settingsURL] in
            guard let data = try? JSONEncoder().encode(settings) else { return }
            try? data.write(to: settingsURL, options: .atomic)
        }
    }

    func exportCSV(segments: [LearnedSegment]) -> URL? {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("BaroSlope_Rotas.csv")
        var csv = "start_lat,start_lon,end_lat,end_lon,heading_deg,distance_m,delta_h_m,grade_pct,samples,last_updated\n"
        let formatter = ISO8601DateFormatter()
        for seg in segments {
            let line = String(
                format: "%.6f,%.6f,%.6f,%.6f,%.1f,%.1f,%.3f,%.2f,%d,%@\n",
                seg.startLat, seg.startLon, seg.endLat, seg.endLon,
                seg.headingDegrees, seg.distanceMeters, seg.deltaH, seg.gradePercent,
                seg.sampleCount, formatter.string(from: seg.lastUpdated)
            )
            csv.append(line)
        }
        do {
            try csv.write(to: tempURL, atomically: true, encoding: .utf8)
            return tempURL
        } catch {
            return nil
        }
    }
}
