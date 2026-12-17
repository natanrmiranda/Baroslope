import SwiftUI
import MapKit

/// Custom MKTileOverlay serving OpenStreetMap tiles with proper User-Agent header and local disk caching.
final class OSMTileOverlay: MKTileOverlay {
    private let session: URLSession
    private let cacheDir: URL

    override init(urlTemplate: String?) {
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = [
            "User-Agent": "BaroSlope-iOS/1.0 (Personal Barometric Elevation Navigator)"
        ]
        config.requestCachePolicy = .returnCacheDataElseLoad
        self.session = URLSession(configuration: config)

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheDir = caches.appendingPathComponent("OSMTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        super.init(urlTemplate: urlTemplate ?? "https://tile.openstreetmap.org/{z}/{x}/{y}.png")
        self.canReplaceMapContent = true
        self.minimumZ = 2
        self.maximumZ = 19
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let fileURL = cacheDir.appendingPathComponent("\(path.z)_\(path.x)_\(path.y).png")
        if let cachedData = try? Data(contentsOf: fileURL) {
            result(cachedData, nil)
            return
        }

        let tileURL = url(forTilePath: path)
        var request = URLRequest(url: tileURL)
        request.setValue("BaroSlope-iOS/1.0 (Personal Barometric Elevation Navigator)", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: request) { data, response, error in
            if let data = data,
               let http = response as? HTTPURLResponse,
               http.statusCode == 200 {
                try? data.write(to: fileURL, options: .atomic)
                result(data, nil)
            } else {
                result(nil, error)
            }
        }.resume()
    }
}

struct OSMMapView: UIViewRepresentable {
    let userCoordinate: CLLocationCoordinate2D?
    let userHeading: Double
    let segments: [LearnedSegment]
    let lookaheadIDs: Set<UUID>
    let thresholdPercent: Double
    let followUser: Bool
    let isSimulating: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: .zero)
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = !isSimulating
        mapView.showsCompass = true
        mapView.showsScale = true
        mapView.isPitchEnabled = true
        mapView.isRotateEnabled = true

        let osmOverlay = OSMTileOverlay(urlTemplate: "https://tile.openstreetmap.org/{z}/{x}/{y}.png")
        mapView.addOverlay(osmOverlay, level: .aboveLabels)

        // Default initial camera before first GPS fix
        let defaultCoord = CLLocationCoordinate2D(latitude: -12.9777, longitude: -38.5016)
        let region = MKCoordinateRegion(center: defaultCoord, latitudinalMeters: 1200, longitudinalMeters: 1200)
        mapView.setRegion(region, animated: false)

        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.parent = self
        mapView.showsUserLocation = !isSimulating

        // Update camera to follow vehicle with heading-up perspective
        if followUser, let coord = userCoordinate {
            let camera = MKMapCamera(
                lookingAtCenter: coord,
                fromDistance: 750,
                pitch: 35,
                heading: userHeading
            )
            mapView.setCamera(camera, animated: true)
        }

        // Update simulated vehicle marker
        let existingSimAnn = mapView.annotations.filter { $0.title == "SimCar" }
        if isSimulating, let coord = userCoordinate {
            if let existing = existingSimAnn.first as? MKPointAnnotation {
                existing.coordinate = coord
            } else {
                let ann = MKPointAnnotation()
                ann.title = "SimCar"
                ann.coordinate = coord
                mapView.addAnnotation(ann)
            }
        } else if !existingSimAnn.isEmpty {
            mapView.removeAnnotations(existingSimAnn)
        }

        // Redraw grade overlays efficiently when segment count or lookahead changes
        let signature = "\(segments.count)_\(lookaheadIDs.count)_\(Int(thresholdPercent * 10))"
        if context.coordinator.lastOverlaySignature != signature {
            context.coordinator.lastOverlaySignature = signature
            let oldPolylines = mapView.overlays.compactMap { $0 as? MKPolyline }
            mapView.removeOverlays(oldPolylines)
            context.coordinator.polylineMeta.removeAll()

            // Draw only segments within ~3.5 km of current view or last 400 segments for smooth 60fps
            let visibleSegments: [LearnedSegment]
            if let center = userCoordinate {
                visibleSegments = segments.filter {
                    GeoMath.distance(from: center, to: $0.midCoordinate) <= 3500
                }
            } else {
                visibleSegments = Array(segments.suffix(400))
            }

            var newPolylines: [MKPolyline] = []
            for seg in visibleSegments {
                var coords = [seg.startCoordinate, seg.endCoordinate]
                let poly = MKPolyline(coordinates: &coords, count: 2)
                context.coordinator.polylineMeta[ObjectIdentifier(poly)] = (
                    gradePercent: seg.gradePercent,
                    isLookahead: lookaheadIDs.contains(seg.id)
                )
                newPolylines.append(poly)
            }
            mapView.addOverlays(newPolylines, level: .aboveLabels)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: OSMMapView
        var lastOverlaySignature: String = ""
        var polylineMeta: [ObjectIdentifier: (gradePercent: Double, isLookahead: Bool)] = [:]

        init(_ parent: OSMMapView) {
            self.parent = parent
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tileOverlay = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tileOverlay)
            }
            if let poly = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: poly)
                let meta = polylineMeta[ObjectIdentifier(poly)] ?? (0.0, false)
                let absGrade = abs(meta.gradePercent)
                if absGrade >= parent.thresholdPercent {
                    renderer.strokeColor = meta.gradePercent >= 0 ? UIColor.systemRed : UIColor.systemBlue
                } else if absGrade >= parent.thresholdPercent * 0.6 {
                    renderer.strokeColor = UIColor.systemOrange
                } else {
                    renderer.strokeColor = UIColor.systemGreen.withAlphaComponent(0.8)
                }
                renderer.lineWidth = meta.isLookahead ? 7.5 : 4.5
                renderer.lineCap = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation.title == "SimCar" else { return nil }
            let id = "SimCarView"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
            let config = UIImage.SymbolConfiguration(pointSize: 26, weight: .bold)
            view.image = UIImage(systemName: "location.north.circle.fill", withConfiguration: config)?
                .withTintColor(.systemCyan, renderingMode: .alwaysOriginal)
            return view
        }
    }
}
