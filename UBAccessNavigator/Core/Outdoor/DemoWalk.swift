import Foundation

/// A scripted walk for demos, because GPS next to buildings can drift 5–10 m.
///
/// It starts on the north walkway west of Davis Hall, walks the route to the entrance at
/// 1.4 m/s with one position per second, and adds up to ±3 m of random noise to each
/// position, like real GPS. With `detour`, it wanders about 12 m off the walkway partway
/// along the 66 m stretch north of Davis Hall and comes back, so re-routing can be heard.
///
/// The same walk (without noise) is in DavisDemoWalk.gpx, for Xcode's Simulate Location.
enum DemoWalk {
    /// On the north walkway, about 19 m west of the path to the Davis north door.
    static let start = LatLon(43.0030264, -78.7878261)
    static let speed = 1.4
    static let interval: TimeInterval = 1
    static let noise = 3.0
    static let detourOffset = 12.0
    /// The accuracy each demo position reports, in meters.
    static let accuracy = 5.0

    /// The route the demo walks: from `start` to the best of `candidates`.
    static func route(graph: CampusGraph, candidates: [CampusGraph.Destination],
                      extraCost: [String: Double] = [:]) -> OutdoorRoute? {
        OutdoorNavigator.bestRoute(from: Geo.local(start), to: candidates, extraCost: extraCost,
                                   router: OutdoorRouter(graph: graph))
    }

    /// Positions every `speed × interval` meters along the route, without noise.
    static func path(along route: OutdoorRoute, detour: Bool) -> [LocalPoint] {
        let window = detour ? detourWindow(in: route) : nil
        var points: [LocalPoint] = []
        var distance = 0.0
        while true {
            let along = min(distance, route.length)
            var point = position(at: along, on: route)
            if let window {
                let offset = window.offset(at: along)
                if offset > 0 {
                    // Off to the left of the direction of travel (north, away from Davis Hall).
                    let direction = window.direction
                    point = point + LocalPoint(-direction.y, direction.x) * offset
                }
            }
            points.append(point)
            if along >= route.length { break }
            distance += speed * interval
        }
        return points
    }

    /// The path with GPS-like noise: up to ±`noise` m east and north, from a fixed seed so
    /// a demo run is repeatable.
    static func readings(along path: [LocalPoint], seed: UInt64 = 2026) -> [LocationReading] {
        var random = SeededRandom(seed: seed)
        return path.map { point in
            let noisy = point + LocalPoint(random.next(in: -noise...noise), random.next(in: -noise...noise))
            return LocationReading(position: Geo.latLon(noisy), accuracy: accuracy)
        }
    }

    /// The demo walk as a GPX file, one waypoint per second.
    static func gpx(along path: [LocalPoint], startTime: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<gpx version="1.1" creator="Anchor" xmlns="http://www.topografix.com/GPX/1/1">"#,
        ]
        for (i, point) in path.enumerated() {
            let position = Geo.latLon(point)
            let time = formatter.string(from: startTime.addingTimeInterval(Double(i) * interval))
            lines.append(String(format: #"  <wpt lat="%.7f" lon="%.7f"><time>%@</time></wpt>"#,
                                position.latitude, position.longitude, time))
        }
        lines.append("</gpx>")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Details

    private static func position(at along: Double, on route: OutdoorRoute) -> LocalPoint {
        let i = route.distances.lastIndex { $0 <= along } ?? 0
        guard i < route.points.count - 1 else { return route.end }
        let span = route.distances[i + 1] - route.distances[i]
        let fraction = span > 0 ? (along - route.distances[i]) / span : 0
        return route.points[i].local + (route.points[i + 1].local - route.points[i].local) * fraction
    }

    /// Where along the route the detour happens: out over 8 m, off for 6 m, back over 8 m,
    /// starting 20 m into the stretch from the Davis north junction to the east corner.
    private struct DetourWindow {
        var start: Double
        var direction: LocalPoint
        static let out = 8.0, hold = 6.0, back = 8.0

        func offset(at along: Double) -> Double {
            let d = along - start
            switch d {
            case ..<0: return 0
            case ..<Self.out: return DemoWalk.detourOffset * d / Self.out
            case ..<(Self.out + Self.hold): return DemoWalk.detourOffset
            case ..<(Self.out + Self.hold + Self.back):
                return DemoWalk.detourOffset * (1 - (d - Self.out - Self.hold) / Self.back)
            default: return 0
            }
        }
    }

    private static func detourWindow(in route: OutdoorRoute) -> DetourWindow? {
        guard let i = route.points.firstIndex(where: { $0.nodeID == "walk_davis_north" }),
              i + 1 < route.points.count, route.points[i + 1].nodeID == "walk_east_corner" else { return nil }
        let a = route.points[i].local, b = route.points[i + 1].local
        let direction = (b - a) * (1 / Geo.distance(a, b))
        return DetourWindow(start: route.distances[i] + 20, direction: direction)
    }
}

/// A tiny repeatable random number generator (so demo noise is the same every run).
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 6364136223846793005 &+ 1442695040888963407
    }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 11
    }

    mutating func next(in range: ClosedRange<Double>) -> Double {
        let unit = Double(next()) / Double(UInt64(1) << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }
}
