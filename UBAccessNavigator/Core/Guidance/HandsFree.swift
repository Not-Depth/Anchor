import Foundation

// Hands-free guidance: on routes that have been walked and measured on site, guidance
// moves to the next step by itself instead of waiting for "I've reached …".
//
// How it knows: during guidance the obstacle camera is on, and ARKit's motion tracking
// says how far the phone has moved. Each walking step has a measured distance; once the
// person has walked most of it, the step is done. A step that changes floor is done when
// the barometer senses the floor change (or ARKit sees the phone rise or drop a floor).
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
        /// Said before the step's instruction, e.g. "Turn left out of the door." or
        /// "The elevators will be on your left."
        var cue: String?
    }

    var startID: String
    var destinationID: String
    var legs: [Leg]

    func leg(for connectionID: String) -> Leg? {
        legs.first { $0.connectionID == connectionID }
    }

    /// The hands-free profile for a route, if it has one and its steps still match the map.
    static func profile(for route: Route) -> HandsFreeRoute? {
        all.first {
            $0.startID == route.start.id && $0.destinationID == route.destination.id
                && $0.legs.map(\.connectionID) == route.legs.map(\.connection.id)
        }
    }

    /// Every route with a hands-free profile.
    static let all: [HandsFreeRoute] = [classroom203ToRestrooms3]

    /// Demo route, Classroom 203 → Restrooms 307 and 308.
    ///
    /// Distances are still the floor-plan estimates and the cues are still empty: both get
    /// filled in from the video of the walk.
    static let classroom203ToRestrooms3 = HandsFreeRoute(
        startID: "room-203",
        destinationID: "restrooms-3",
        legs: [
            Leg(connectionID: "classroom-203-door", meters: 6),
            Leg(connectionID: "corridor-c202", meters: 13),
            Leg(connectionID: "c203-to-c202", meters: 8),
            Leg(connectionID: "c203-south-hall", meters: 16),
            Leg(connectionID: "elevators-2-3", meters: nil),
            Leg(connectionID: "c309-north-hall", meters: 11),
            Leg(connectionID: "restroom-passage-3", meters: 11),
        ]
    )
}

/// Decides when a hands-free step is done, from the camera's position.
struct HandsFreeTracker {
    /// What ends the current step.
    enum Goal: Equatable {
        /// Walk about this many meters.
        case walk(meters: Double)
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

    private(set) var goal: Goal?
    /// Meters walked on this step so far.
    private(set) var walked = 0.0
    private var anchor: WorldPoint?
    private var startHeight: Float?

    /// Starts measuring a new step.
    mutating func begin(_ goal: Goal?) {
        self.goal = goal
        walked = 0
        anchor = nil
        startHeight = nil
    }

    /// Meters left on a walking step, or nil.
    var remaining: Double? {
        guard case .walk(let meters)? = goal else { return nil }
        return max(0, meters - walked)
    }

    /// Takes the camera's latest position (and whether the barometer has sensed the
    /// expected floor change). Returns true once the step is done.
    mutating func update(position: WorldPoint, floorChangeSensed: Bool = false) -> Bool {
        guard let goal else { return false }
        if startHeight == nil { startHeight = position.y }
        defer { if anchor == nil { anchor = position } }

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
        case .walk(let meters):
            return walked >= meters * Self.arrivalShare
        case .changeFloor(let change):
            if floorChangeSensed { return true }
            let rise = position.y - (startHeight ?? position.y)
            let needed = Self.floorHeight * Float(change.floors) * 0.8
            return change.direction == .up ? rise >= needed : -rise >= needed
        }
    }
}
