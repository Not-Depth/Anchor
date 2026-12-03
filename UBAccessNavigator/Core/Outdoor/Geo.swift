import Foundation

// Outdoor geometry: GPS coordinates turned into flat meters around Davis Hall, and the
// small bits of math the outdoor guidance needs (distance, bearing, snapping a point onto
// a walkway, inside-a-building test).
//
// Plain Swift with no Core Location, so every rule here is unit-tested without GPS.
// The app turns a CLLocation into a `LatLon` in Services/LocationTracker.swift.

/// A GPS position (WGS 84), in degrees.
struct LatLon: Equatable {
    var latitude: Double
    var longitude: Double

    init(_ latitude: Double, _ longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// A position in meters on the flat local map: `x` meters east and `y` meters north of
/// `Geo.origin`.
struct LocalPoint: Equatable {
    var x: Double
    var y: Double

    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    static func + (a: LocalPoint, b: LocalPoint) -> LocalPoint { LocalPoint(a.x + b.x, a.y + b.y) }
    static func - (a: LocalPoint, b: LocalPoint) -> LocalPoint { LocalPoint(a.x - b.x, a.y - b.y) }
    static func * (a: LocalPoint, k: Double) -> LocalPoint { LocalPoint(a.x * k, a.y * k) }

    func dot(_ other: LocalPoint) -> Double { x * other.x + y * other.y }
    var length: Double { (x * x + y * y).squareRoot() }
}

/// Where a point lands when it is moved onto a line segment.
struct SegmentSnap: Equatable {
    /// The closest point on the segment.
    var point: LocalPoint
    /// How far along the segment it is: 0 at the start, 1 at the end.
    var fraction: Double
    /// How far the original point was from the segment, in meters.
    var distance: Double
}

enum Geo {
    /// The middle of the demo area, next to Davis Hall. Every local position is measured
    /// from here. Over a few hundred meters the flat-map error is a few centimeters.
    static let origin = LatLon(43.0027, -78.7873)

    static let metersPerDegreeLatitude = 111_132.0
    static let metersPerDegreeLongitudeAtEquator = 111_320.0

    private static var metersPerDegreeLongitude: Double {
        metersPerDegreeLongitudeAtEquator * cos(origin.latitude * .pi / 180)
    }

    /// GPS position → local meters.
    static func local(_ position: LatLon) -> LocalPoint {
        LocalPoint((position.longitude - origin.longitude) * metersPerDegreeLongitude,
                   (position.latitude - origin.latitude) * metersPerDegreeLatitude)
    }

    /// Local meters → GPS position (the reverse of `local`).
    static func latLon(_ point: LocalPoint) -> LatLon {
        LatLon(origin.latitude + point.y / metersPerDegreeLatitude,
               origin.longitude + point.x / metersPerDegreeLongitude)
    }

    static func distance(_ a: LocalPoint, _ b: LocalPoint) -> Double {
        (b - a).length
    }

    /// Compass bearing from `a` to `b` in degrees: 0 north, 90 east, 180 south, 270 west.
    static func bearing(from a: LocalPoint, to b: LocalPoint) -> Double {
        let degrees = atan2(b.x - a.x, b.y - a.y) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// How much the direction changes from one bearing to the next, in degrees from
    /// -180 to 180: positive turns right, negative turns left.
    static func turnAngle(bearingIn: Double, bearingOut: Double) -> Double {
        (bearingOut - bearingIn + 540).truncatingRemainder(dividingBy: 360) - 180
    }

    /// Moves `point` onto the segment from `a` to `b`.
    static func snap(_ point: LocalPoint, toSegment a: LocalPoint, _ b: LocalPoint) -> SegmentSnap {
        let ab = b - a
        let lengthSquared = ab.dot(ab)
        let fraction = lengthSquared == 0 ? 0 : min(max((point - a).dot(ab) / lengthSquared, 0), 1)
        let closest = a + ab * fraction
        return SegmentSnap(point: closest, fraction: fraction, distance: distance(point, closest))
    }

    /// Whether `point` is inside `polygon` (corners in order; closing the ring by repeating
    /// the first corner is optional). Uses the even-odd ray test.
    static func contains(_ polygon: [LocalPoint], _ point: LocalPoint) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > point.y) != (b.y > point.y),
               point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    /// The average of some positions, each weighted by 1 / accuracy², so a reading with a
    /// 5 m accuracy radius counts four times as much as one with 10 m. Nil if there are none.
    static func weightedAverage(_ readings: [(point: LocalPoint, accuracy: Double)]) -> LocalPoint? {
        var sum = LocalPoint(0, 0)
        var totalWeight = 0.0
        for reading in readings where reading.accuracy > 0 {
            let weight = 1 / (reading.accuracy * reading.accuracy)
            sum = sum + reading.point * weight
            totalWeight += weight
        }
        return totalWeight > 0 ? sum * (1 / totalWeight) : nil
    }

    /// The compass word for a bearing: north, northeast, east, …
    static func compassWord(_ bearing: Double) -> String {
        let words = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        let index = Int(((bearing.truncatingRemainder(dividingBy: 360) + 360) / 45).rounded()) % 8
        return words[index]
    }
}
