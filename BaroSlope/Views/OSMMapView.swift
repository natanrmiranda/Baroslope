import SwiftUI
import MapKit

final class ColoredRoutePolyline: MKPolyline {
    var band: ElevationLearningEngine.SlopeColorBand = .flat
}

struct OSMMapView: UIViewRepresentable {
    let userLocation: CLLocation?
    let userHeadingDeg: Double
    let isFollowingUser: Bool
    let recenterToken: Int
    let mapDataRevision: Int
    let engine: ElevationLearningEngine
    let onUserPan: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = true
        map.showsScale = true
        map.isRotateEnabled = true
        map.isPitchEnabled = false

        let osmOverlay = CachedOSMTileOverlay()
        map.addOverlay(osmOverlay, level: .aboveLabels)

        // Default initial camera centered on the Bahia corridor until first GPS fix arrives
        let fallbackRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: -13.55, longitude: -39.25),
            latitudinalMeters: 45_000,
            longitudinalMeters: 45_000
        )
        map.setRegion(fallbackRegion, animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coord = context.coordinator
        coord.parent = self

        // Re-center on 1-tap button press or while actively following user
        if let loc = userLocation {
            let needsForcedCenter = (recenterToken != coord.lastRecenterToken)
            if needsForcedCenter {
                coord.lastRecenterToken = recenterToken
                let region = MKCoordinateRegion(
                    center: loc.coordinate,
                    latitudinalMeters: 2_800,
                    longitudinalMeters: 2_800
                )
                coord.isProgrammaticMove = true
                map.setRegion(region, animated: true)
            } else if isFollowingUser {
                let lastCenter = coord.lastFollowedCoord
                let moved = lastCenter.map { GeoUtils.distanceMeters(from: $0, to: loc.coordinate) } ?? 999.0
                if moved >= 25.0 || !coord.hasCenteredOnce {
                    coord.hasCenteredOnce = true
                    coord.lastFollowedCoord = loc.coordinate
                    let spanMeters: Double = loc.speed > 18.0 ? 3_800 : 2_200
                    let region = MKCoordinateRegion(
                        center: loc.coordinate,
                        latitudinalMeters: spanMeters,
                        longitudinalMeters: spanMeters
                    )
                    coord.isProgrammaticMove = true
                    map.setRegion(region, animated: true)
                }
            }

            // Refresh color-coded road polylines when database updates or car moves > 3 km
            let movedOverlay = coord.lastOverlayCenter.map {
                GeoUtils.distanceMeters(from: $0, to: loc.coordinate)
            } ?? 999_999.0

            if mapDataRevision != coord.lastMapRevision || movedOverlay >= 3_500.0 {
                coord.lastMapRevision = mapDataRevision
                coord.lastOverlayCenter = loc.coordinate
                refreshPolylines(on: map, around: loc.coordinate)
            }
        } else if mapDataRevision != coord.lastMapRevision {
            coord.lastMapRevision = mapDataRevision
            refreshPolylines(on: map, around: map.centerCoordinate)
        }
    }

    private func refreshPolylines(on map: MKMapView, around center: CLLocationCoordinate2D) {
        let existingRoutes = map.overlays.compactMap { $0 as? ColoredRoutePolyline }
        if !existingRoutes.isEmpty {
            map.removeOverlays(existingRoutes)
        }

        let batches = engine.visibleSegmentBatches(center: center, radiusDegrees: 0.16)
        var newOverlays = [ColoredRoutePolyline]()
        newOverlays.reserveCapacity(batches.count)
        for batch in batches {
            let poly = ColoredRoutePolyline(coordinates: batch.coordinates, count: batch.coordinates.count)
            poly.band = batch.band
            newOverlays.append(poly)
        }
        map.addOverlays(newOverlays, level: .aboveRoads)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: OSMMapView
        var lastRecenterToken: Int = -1
        var lastMapRevision: Int = -1
        var lastFollowedCoord: CLLocationCoordinate2D?
        var lastOverlayCenter: CLLocationCoordinate2D?
        var hasCenteredOnce: Bool = false
        var isProgrammaticMove: Bool = false

        init(parent: OSMMapView) {
            self.parent = parent
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            if !isProgrammaticMove {
                DispatchQueue.main.async {
                    self.parent.onUserPan()
                }
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            isProgrammaticMove = false
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tile)
            }
            if let route = overlay as? ColoredRoutePolyline {
                let renderer = MKPolylineRenderer(polyline: route)
                renderer.lineWidth = 5.0
                renderer.lineCap = .round
                renderer.lineJoin = .round
                switch route.band {
                case .flat:
                    renderer.strokeColor = UIColor.systemGreen.withAlphaComponent(0.72)
                case .glideDescent:
                    renderer.strokeColor = UIColor.systemCyan.withAlphaComponent(0.92)
                case .cutOffDescent:
                    renderer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.95)
                case .climb:
                    renderer.strokeColor = UIColor.systemOrange.withAlphaComponent(0.92)
                }
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
