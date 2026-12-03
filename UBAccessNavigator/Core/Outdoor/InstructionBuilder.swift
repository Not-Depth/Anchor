import Foundation

/// Which way the walkway turns at a corner.
enum TurnDirection: Equatable {
    case straight, right, left, turnAround

    /// From a turn angle in degrees (positive is right): within ±30° is straight, up to
    /// ±150° is a right or left turn, more is turning around.
    init(angle: Double) {
        switch abs(angle) {
        case ...30: self = .straight
        case ...150: self = angle > 0 ? .right : .left
        default: self = .turnAround
        }
    }

    var spoken: String {
        switch self {
        case .straight: "continue straight"
        case .right: "turn right"
        case .left: "turn left"
        case .turnAround: "turn around"
        }
    }
}

/// One stretch of walking: straight along the route until a turn, or until the destination.
struct Maneuver: Equatable {
    /// Meters along the route where this stretch starts and ends.
    var start: Double
    var end: Double
    /// Compass bearing of the first piece of the stretch.
    var bearing: Double
    /// The turn at the end, or nil if the stretch ends at the destination.
    var turn: TurnDirection?

    var length: Double { end - start }
}

/// Turns a route into short spoken sentences.
enum InstructionBuilder {
    /// Say "In 20 meters, turn right." this far before a turn.
    static let approachDistance = 20.0
    /// Say "Turn right now." this close to a turn.
    static let turnNowDistance = 5.0
    /// Stretches shorter than this get no "In 20 meters" reminder: the instruction at the
    /// start of the stretch already said where it turns.
    static let minimumLengthForApproach = 30.0

    /// The route split at every real turn; corners within ±30° are walked straight through.
    static func maneuvers(for route: OutdoorRoute) -> [Maneuver] {
        let points = route.points.map(\.local)
        guard points.count >= 2 else { return [] }
        var maneuvers: [Maneuver] = []
        var start = 0.0
        var bearing = Geo.bearing(from: points[0], to: points[1])
        for i in points.indices.dropFirst().dropLast() {
            let bearingIn = Geo.bearing(from: points[i - 1], to: points[i])
            let bearingOut = Geo.bearing(from: points[i], to: points[i + 1])
            let turn = TurnDirection(angle: Geo.turnAngle(bearingIn: bearingIn, bearingOut: bearingOut))
            guard turn != .straight else { continue }
            maneuvers.append(Maneuver(start: start, end: route.distances[i], bearing: bearing, turn: turn))
            start = route.distances[i]
            bearing = bearingOut
        }
        maneuvers.append(Maneuver(start: start, end: route.length, bearing: bearing, turn: nil))
        return maneuvers
    }

    /// The turn at a route node, if the route goes through it.
    static func turn(at nodeID: String, in route: OutdoorRoute) -> TurnDirection? {
        guard let i = route.points.firstIndex(where: { $0.nodeID == nodeID }),
              i > 0, i < route.points.count - 1 else { return nil }
        let p = route.points.map(\.local)
        return TurnDirection(angle: Geo.turnAngle(bearingIn: Geo.bearing(from: p[i - 1], to: p[i]),
                                                  bearingOut: Geo.bearing(from: p[i], to: p[i + 1])))
    }

    /// Distances as spoken: whole meters under 10, then the nearest 5, then the nearest 10.
    static func roundedMeters(_ meters: Double) -> Int {
        switch meters {
        case ..<10: max(1, Int(meters.rounded()))
        case ..<100: Int((meters / 5).rounded()) * 5
        default: Int((meters / 10).rounded()) * 10
        }
    }

    static func aboutMeters(_ meters: Double) -> String {
        let rounded = roundedMeters(meters)
        return "about \(rounded) \(rounded == 1 ? "meter" : "meters")"
    }

    // MARK: Sentences

    /// At the start of a stretch: "Walk east about 85 meters, then turn right." or
    /// "Walk south about 20 meters to the Davis Hall east entrance."
    static func walk(_ maneuver: Maneuver, destination: CampusGraph.Destination) -> String {
        let walk = "Walk \(Geo.compassWord(maneuver.bearing)) \(aboutMeters(maneuver.length))"
        guard let turn = maneuver.turn else { return "\(walk) to the \(destination.name)." }
        return "\(walk), then \(turn.spoken)."
    }

    /// Shortly before a turn: "In 20 meters, turn right."
    static func approach(_ turn: TurnDirection) -> String {
        "In \(Int(approachDistance)) meters, \(turn.spoken)."
    }

    /// At a turn: "Turn right now." plus what comes next when the next stretch is short.
    static func turnNow(_ turn: TurnDirection, next: Maneuver?, destination: CampusGraph.Destination) -> String {
        let now = "\(turn.spoken.prefix(1).uppercased())\(turn.spoken.dropFirst()) now."
        guard let next else { return now }
        if next.turn == nil {
            return "\(now) The \(destination.name) is \(aboutMeters(next.length)) ahead."
        }
        if next.length < minimumLengthForApproach, let nextTurn = next.turn {
            return "\(now) Then in \(aboutMeters(next.length)), \(nextTurn.spoken)."
        }
        return "\(now) Then walk \(aboutMeters(next.length))."
    }

    static func arrived(_ destination: CampusGraph.Destination) -> String {
        "You've arrived at the \(destination.name)."
    }

    /// Clock-face direction of a bearing relative to where the phone points: 12 is
    /// straight ahead, 3 to the right, 6 behind, 9 to the left.
    static func clockHour(bearing: Double, heading: Double) -> Int {
        let relative = (bearing - heading + 720).truncatingRemainder(dividingBy: 360)
        let hour = Int((relative / 30).rounded()) % 12
        return hour == 0 ? 12 : hour
    }

    /// "The path is at your 2 o'clock."
    static func clock(bearing: Double, heading: Double) -> String {
        "The path is at your \(clockHour(bearing: bearing, heading: heading)) o'clock."
    }

    static func indoors(_ building: CampusGraph.Building) -> String {
        "You're at \(building.name). Outdoor directions are paused."
    }

    static let findingPosition = "Finding your position."
    static let recalculating = "Recalculating."
}
