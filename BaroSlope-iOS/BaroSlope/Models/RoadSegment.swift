import Foundation
import CoreLocation

enum AlertDirectionMode: String, CaseIterable, Codable, Identifiable {
    case both = "Aclive e Declive"
    case uphillOnly = "Apenas Aclive (+)"
    case downhillOnly = "Apenas Declive (-)"

    var id: String { rawValue }
}

struct LearnedSegment: Identifiable, Codable, Equatable {
    let id: UUID
    let startLat: Double
    let startLon: Double
    let endLat: Double
    let endLon: Double
    let midLat: Double
    let midLon: Double
    var headingDegrees: Double      // 0..<360 direction of travel
    var distanceMeters: Double      // typically ~25m
    var deltaH: Double              // barometric relative elevation change (meters)
    var gradePercent: Double        // (deltaH / distanceMeters) * 100
    var sampleCount: Int            // how many passes refined this segment
    var lastUpdated: Date

    var startCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: startLat, longitude: startLon)
    }

    var endCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: endLat, longitude: endLon)
    }

    var midCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: midLat, longitude: midLon)
    }
}

struct SlopeAlert: Equatable {
    let distanceAheadMeters: Double
    let gradePercent: Double        // positive = uphill, negative = downhill
    let totalDeltaHMeters: Double
    let targetCoordinate: CLLocationCoordinate2D
    let sampleConfidence: Int

    var isUphill: Bool { gradePercent >= 0 }
    var absGrade: Double { abs(gradePercent) }

    var titleText: String {
        isUphill ? "ACLIVE À FRENTE" : "DECLIVE À FRENTE"
    }

    static func == (lhs: SlopeAlert, rhs: SlopeAlert) -> Bool {
        abs(lhs.distanceAheadMeters - rhs.distanceAheadMeters) < 5 &&
        abs(lhs.gradePercent - rhs.gradePercent) < 0.1 &&
        lhs.isUphill == rhs.isUphill
    }
}

struct AppSettings: Codable {
    var lookaheadMeters: Double = 500.0
    var gradeThresholdPercent: Double = 3.0
    var segmentLengthMeters: Double = 25.0
    var voiceAlertsEnabled: Bool = true
    var learningEnabled: Bool = true
    var alertMode: AlertDirectionMode = .both
    var keepScreenAwake: Bool = true
}

enum GeoMath {
    static let earthRadius: Double = 6_371_000.0

    static func distance(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let locA = CLLocation(latitude: a.latitude, longitude: a.longitude)
        let locB = CLLocation(latitude: b.latitude, longitude: b.longitude)
        return locA.distance(from: locB)
    }

    /// Bearing in degrees [0, 360) from coordinate A to coordinate B
    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0

        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let radians = atan2(y, x)
        let degrees = radians * 180.0 / .pi
        return (degrees + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    /// Smallest angular difference between two headings [0, 180]
    static func angleDifference(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return diff > 180.0 ? 360.0 - diff : diff
    }

    /// Forward and lateral projection (meters) of target relative to origin & heading
    static func relativeOffset(
        from origin: CLLocationCoordinate2D,
        headingDegrees: Double,
        to target: CLLocationCoordinate2D
    ) -> (forward: Double, lateral: Double) {
        let dist = distance(from: origin, to: target)
        let brg = bearing(from: origin, to: target)
        let deltaRad = (brg - headingDegrees) * .pi / 180.0
        return (forward: dist * cos(deltaRad), lateral: abs(dist * sin(deltaRad)))
    }

    /// Grid bucket key (~110m x 110m cells) for fast spatial lookups
    static func spatialKey(lat: Double, lon: Double) -> String {
        let latIdx = Int(floor(lat * 1000.0))
        let lonIdx = Int(floor(lon * 1000.0))
        return "\(latIdx)_\(lonIdx)"
    }
}
