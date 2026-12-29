import Foundation
import CoreLocation

struct RoadSegment: Codable, Identifiable, Hashable {
    let id: UUID
    let startLat: Double
    let startLon: Double
    let endLat: Double
    let endLon: Double
    let headingDeg: Double
    let distanceM: Double
    var deltaHM: Double
    var gradePct: Double
    var samples: Int
    var lastUpdated: Date

    var startCoord: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: startLat, longitude: startLon)
    }

    var endCoord: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: endLat, longitude: endLon)
    }

    var midLat: Double { (startLat + endLat) * 0.5 }
    var midLon: Double { (startLon + endLon) * 0.5 }

    var midCoord: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: midLat, longitude: midLon)
    }

    var oppositeHeadingDeg: Double {
        let h = headingDeg + 180.0
        return h >= 360.0 ? h - 360.0 : h
    }
}

struct GeoUtils {
    static let earthRadiusM: Double = 6_371_000.0

    static func distanceMeters(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let sinLat = sin(dLat * 0.5)
        let sinLon = sin(dLon * 0.5)
        let h = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLon * sinLon
        return 2.0 * earthRadiusM * asin(min(1.0, sqrt(h)))
    }

    static func bearingDegrees(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180.0 / .pi
        return deg >= 0 ? deg : deg + 360.0
    }

    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return diff > 180.0 ? 360.0 - diff : diff
    }

    static func oppositeHeading(_ h: Double) -> Double {
        let opp = h + 180.0
        return opp >= 360.0 ? opp - 360.0 : opp
    }
}
