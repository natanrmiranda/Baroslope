import Foundation
import MapKit

/// Custom offline-caching OpenStreetMap tile overlay for native MapKit (zero SPM dependencies).
final class CachedOSMTileOverlay: MKTileOverlay {
    private let cacheDir: URL
    private let session: URLSession

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.cacheDir = caches.appendingPathComponent("BaroSlope_OSMTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.cacheDir, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.httpAdditionalHeaders = [
            "User-Agent": "BaroSlope-iOS/1.1 (personal-offline-navigation)"
        ]
        self.session = URLSession(configuration: config)

        super.init(urlTemplate: "https://tile.openstreetmap.org/{z}/{x}/{y}.png")
        self.canReplaceMapContent = true
        self.minimumZ = 4
        self.maximumZ = 18
    }

    private func tileFileURL(for path: MKTileOverlayPath) -> URL {
        cacheDir
            .appendingPathComponent("\(path.z)", isDirectory: true)
            .appendingPathComponent("\(path.x)_\(path.y).png")
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let fileURL = tileFileURL(for: path)

        // 1. Instant offline cache hit
        if let cached = try? Data(contentsOf: fileURL), !cached.isEmpty {
            result(cached, nil)
            return
        }

        // 2. Fetch from OSM with proper User-Agent and cache to disk
        let remoteURL = self.url(forTilePath: path)
        let task = session.dataTask(with: remoteURL) { data, response, error in
            if let data,
               let http = response as? HTTPURLResponse,
               http.statusCode == 200,
               !data.isEmpty {
                let folder = fileURL.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? data.write(to: fileURL, options: .atomic)
                result(data, nil)
            } else {
                result(nil, error)
            }
        }
        task.resume()
    }
}
