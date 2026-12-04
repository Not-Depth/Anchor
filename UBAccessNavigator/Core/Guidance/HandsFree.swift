import Foundation

// Hands-free guidance: on routes that have been walked and measured on site, guidance
// moves to the next step by itself instead of waiting for "I've reached …".
//
// How it knows: during guidance the obstacle camera is on, and ARKit's motion tracking
// says how far the phone has moved and which way it points. Each walking step has a
// measured distance; once the person has walked most of it, the step is done. A step that
// ends with a turn (the elevators on your left, a side passage) is done when the person
// makes that turn, after at least half the distance. A step that changes floor is done
// when the barometer senses the floor change (or ARKit sees the phone rise or drop a floor).
// The "I'm here" button still works, for when it moves on too early or too late.
//
// Plain Swift, so the rules are unit-tested. GuidanceView feeds it the camera position.

/// A route that has been walked on site, with what hands-free guidance needs per step.
struct HandsFreeRoute: Equatable {
    struct Leg: Equatable {
        /// The map connection this step travels.
        var connectionID: String
        /// Meters actually walked on this step, measured on site. Nil for a step that
        /// changes floor (elevator, stairs): that one ends with the floor change.
        var meters: Double?
        /// The turn that ends this step, if it ends with one.
        var turn: Side? = nil
        /// Said before the step's instruction, e.g. "Turn left out of the door." or
        /// "The elevators will be on your left."
        var cue: String?
        /// When set, this map step is walked as several guidance steps, one per part
        /// (for example out of the elevator and left, then along the hallway to the next
        /// turn), each moving on by itself. `meters`, `turn` and `cue` are then unused.
        var parts: [Part]? = nil
    }

    /// One guidance step within a map step.
    struct Part: Equatable {
        var meters: Double
        var turn: Side? = nil
        /// What to do, shown and spoken as the step's instruction. Nil for the first part,
        /// which uses the map's instruction.
        var instruction: String? = nil
        /// Said before the instruction.
        var cue: String?
    }

    var startID: String
    var destinationID: String
    var legs: [Leg]
    /// Said with "You have arrived at …", e.g. "Your destination is on your left."
    var arrivalCue: String? = nil

    func leg(for connectionID: String) -> Leg? {
        legs.first { $0.connectionID == connectionID }
    }

    /// Whether the distances were measured on site (true) or taken from the map (false).
    var isMeasured = true

    /// The hands-free profile for a route: the measured one if it has one and its steps
    /// still match the map, otherwise one estimated from the map (`estimated(for:)`).
    static func profile(for route: Route) -> HandsFreeRoute? {
        measured(for: route) ?? estimated(for: route)
    }

    /// The profile measured on site for this route, if there is one.
    static func measured(for route: Route) -> HandsFreeRoute? {
        all.first {
            $0.startID == route.start.id && $0.destinationID == route.destination.id
                && $0.legs.map(\.connectionID) == route.legs.map(\.connection.id)
        }
    }

    /// Meters assumed for a step whose length the map doesn't give.
    static let unknownLength = 8.0

    /// A profile from the map alone, so every route moves on by itself: each walking step
    /// uses the map's length (from the floor plans, so less exact than a measured route),
    /// and a step that changes floor ends with the floor change. No direction cues.
    static func estimated(for route: Route) -> HandsFreeRoute? {
        guard !route.legs.isEmpty else { return nil }
        let legs = route.legs.map { leg in
            Leg(connectionID: leg.connection.id,
                meters: route.expectedFloorChange(for: leg) == nil ? (leg.connection.lengthMeters ?? unknownLength) : nil)
        }
        return HandsFreeRoute(startID: route.start.id, destinationID: route.destination.id, legs: legs, isMeasured: false)
    }

    /// The key a recorded distance is saved under: route and step (and part, for a map
    /// step walked in parts).
    static func recordingKey(route: Route, connectionID: String, part: Int? = nil) -> String {
        "\(route.start.id)>\(route.destination.id)|\(connectionID)" + (part.map { "#\($0)" } ?? "")
    }

    /// The same profile with distances recorded on the iPhone (by `recordingKey`) in place
    /// of the ones it had.
    func applying(recorded: [String: Double], for route: Route) -> HandsFreeRoute {
        var copy = self
        copy.legs = legs.map { leg in
            var leg = leg
            if leg.meters != nil, let meters = recorded[Self.recordingKey(route: route, connectionID: leg.connectionID)], meters > 0.5 {
                leg.meters = meters
            }
            leg.parts = leg.parts?.enumerated().map { index, part in
                var part = part
                if let meters = recorded[Self.recordingKey(route: route, connectionID: leg.connectionID, part: index)], meters > 0.5 {
                    part.meters = meters
                }
                return part
            }
            return leg
        }
        return copy
    }

    /// Every route measured on site.
    static let all: [HandsFreeRoute] = [classroom203ToRestrooms3]

    /// Demo route, Classroom 203 → Floor 3 restroom (Restrooms 307 and 308).
    ///
    /// Calibrated from a video of the walk (December 3, 2026): how long each step took at
    /// the pace in the video (74 steps a minute, about 0.8 m/s), and the sides and turns as
    /// seen in it. From the classroom door: turn left (railing on the right), through a
    /// pair of open doors, past the seating area and the open stairway on the right, along
    /// the hallway until the elevators are on the left. On Floor 3: straight out to the
    /// railing, turn left (railing on the right), left again at the end into the side
    /// passage, and the restrooms are on the left at its end.
    ///
    /// Distances recorded on the iPhone (Settings › Demo › Record route distances) replace
    /// these.
    static let classroom203ToRestrooms3 = HandsFreeRoute(
        startID: "room-203",
        destinationID: "restrooms-3",
        legs: [
            Leg(connectionID: "classroom-203-door", meters: 3, turn: .left,
                cue: "Once you're out of the classroom, turn left. The railing will be on your right."),
            Leg(connectionID: "corridor-c202", meters: 7.2,
                cue: "Keep the railing on your right. You'll go through a pair of open doors."),
            Leg(connectionID: "c203-to-c202", meters: 6.8,
                cue: "Keep going straight. The seating area will be on your right."),
            Leg(connectionID: "c203-south-hall", meters: 12, turn: .left,
                cue: "Keep going straight down the hallway. I'll tell you when the elevators are on your left."),
            Leg(connectionID: "elevators-2-3", meters: nil,
                cue: "The elevators are on your left now. The call button is on the wall between the two elevator doors. Inside, turn around: the floor buttons are to the right of the doors."),
            Leg(connectionID: "c309-north-hall", meters: 10.6, parts: [
                // Second video (Dec 4): about 4 s from the elevator doors to the railing,
                // then left; about 9.5 s along the hallway to the narrower one, then left.
                Part(meters: 3, turn: .left,
                     cue: "Walk straight out of the elevator to the railing, then turn left. The railing will be on your right."),
                Part(meters: 7.6, turn: .left,
                     instruction: "Keep walking along the hallway with the railing on your right.",
                     cue: "I'll tell you when to turn left."),
            ]),
            // About 7 s down the narrower hallway until the water fountains are on the left.
            Leg(connectionID: "restroom-passage-3", meters: 5.6, turn: .left,
                cue: "Turn left now, into the narrower hallway. Keep walking until the water fountains are on your left."),
        ],
        arrivalCue: "Your destination is on your left. Men's is on the left, and women's is on the right."
    )
}

/// Decides when a hands-free step is done, from the camera's position.
struct HandsFreeTracker {
    /// What ends the current step.
    enum Goal: Equatable {
        /// Walk about this many meters, and make this turn at the end if there is one.
        case walk(meters: Double, turn: Side? = nil)
        /// Go up or down this many floors.
        case changeFloor(ExpectedFloorChange)
    }

    /// A walking step is done after this share of its distance: steps end at a landmark
    /// the person should hear about a little before they bump into it.
    static let arrivalShare = 0.85
    /// Movements smaller than this are phone sway, not walking.
    static let minimumMove: Float = 0.15
    /// A jump bigger than this between two updates is ARKit re-finding its place, not walking.
    static let maximumJump: Float = 3.0
    /// ARKit's backup for the barometer: the phone rising or dropping this much per floor.
    static let floorHeight: Float = 3.0
    /// A step that ends with a turn ends when the person turns at least this much…
    static let turnAngle: Float = 45 * .pi / 180
    /// …within this many updates (4 seconds at four updates a second)…
    static let turnWindow = 16
    /// …after walking at least this share of the step (so a turn at the start of the step,
    /// such as stepping out of the elevator, doesn't count)…
    static let turnAfterShare = 0.5
    /// …or, if they don't turn (walking past, or the turn isn't picked up), once they've
    /// walked the whole distance.
    static let turnFallbackShare = 1.0
    /// At most this much of an early-ended step carries over to the next one.
    static let maximumCarry = 3.0

    private(set) var goal: Goal?
    /// Meters walked on this step so far.
    private(set) var walked = 0.0
    private var anchor: WorldPoint?
    private var startHeight: Float?
    /// Recent directions the phone pointed, newest last.
    private var facings: [FloorVector] = []

    /// Starts measuring a new step.
    ///
    /// - Parameter carry: meters already walked toward it, negative if the last step ended
    ///   early. A straight step ends at 85% of its distance, so the rest of it still has to
    ///   be walked before the next step's distance starts counting: without this, every
    ///   early announcement would push the end of the following steps further away.
    mutating func begin(_ goal: Goal?, carry: Double = 0) {
        self.goal = goal
        walked = max(-Self.maximumCarry, min(carry, Self.maximumCarry))
        anchor = nil
        startHeight = nil
        facings = []
    }

    /// Never learn a distance shorter than this share of the current one, so a glance to
    /// the side early on can't shrink a step much.
    static let learnShare = 0.6

    /// When a step that ends with a turn has just ended because the person made the turn
    /// (rather than at the full distance), how far they walked to it: the real distance to
    /// that turn, worth remembering so next time the step ends there even if they walk
    /// straight on. Nil otherwise.
    var learnedDistance: Double? {
        guard case .walk(let meters, let turn?)? = goal, turn == .left || turn == .right,
              walked < meters * Self.turnFallbackShare, walked >= meters * Self.learnShare else { return nil }
        return (walked * 10).rounded() / 10
    }

    /// What carries over to the next step when this one is done: the part of a straight
    /// step not yet walked (negative), or nothing.
    var leftover: Double {
        guard case .walk(let meters, nil)? = goal else { return 0 }
        return min(0, walked - meters)
    }

    /// Meters left on a walking step, or nil.
    var remaining: Double? {
        guard case .walk(let meters, _)? = goal else { return nil }
        return max(0, meters - walked)
    }

    /// The biggest turn toward `side` over the last few updates, in radians: from any
    /// recent direction to the current one.
    func recentTurn(toward side: Side) -> Float {
        guard let last = facings.last else { return 0 }
        let turns = facings.map { atan2(last.dot($0.right), last.dot($0)) }  // positive = right
        return side == .right ? (turns.max() ?? 0) : -(turns.min() ?? 0)
    }

    /// Takes the camera's latest position and direction (and whether the barometer has
    /// sensed the expected floor change). Returns true once the step is done.
    mutating func update(position: WorldPoint, facing: FloorVector? = nil, floorChangeSensed: Bool = false) -> Bool {
        guard let goal else { return false }
        if startHeight == nil { startHeight = position.y }
        defer { if anchor == nil { anchor = position } }
        if let facing {
            facings.append(facing)
            if facings.count > Self.turnWindow { facings.removeFirst(facings.count - Self.turnWindow) }
        }

        if let last = anchor {
            let move = (position.flat - last.flat).length
            if move > Self.maximumJump {
                anchor = position  // tracking jumped: start counting again from here
            } else if move >= Self.minimumMove {
                walked += Double(move)
                anchor = position
            }
        }

        switch goal {
        case .walk(let meters, nil):
            return walked >= meters * Self.arrivalShare
        case .walk(let meters, let side?):
            if walked >= meters * Self.turnAfterShare, recentTurn(toward: side) >= Self.turnAngle { return true }
            return walked >= meters * Self.turnFallbackShare
        case .changeFloor(let change):
            if floorChangeSensed { return true }
            let rise = position.y - (startHeight ?? position.y)
            let needed = Self.floorHeight * Float(change.floors) * 0.8
            return change.direction == .up ? rise >= needed : -rise >= needed
        }
    }
}
