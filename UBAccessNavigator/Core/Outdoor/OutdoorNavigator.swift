import Foundation

/// Outdoor guidance, one smoothed GPS position at a time.
///
/// Feed it a position about once a second with `update(position:now:)`; it returns the
/// sentences to speak (usually none). It finds where you are on the walkways, plans the
/// route, tells you each stretch, warns 20 m before a turn, says "Turn right now." at the
/// turn, re-routes if you wander more than 10 m off for 3 updates in a row, and says when
/// you've arrived.
///
/// Plain Swift, so the whole loop is unit-tested with made-up positions.
/// The app's NavigationSession feeds it from GPS (or the demo walk) and speaks for it.
struct OutdoorNavigator {
    enum State: Equatable {
        /// Waiting for a position close enough to a walkway.
        case locating
        case navigating
        /// Off route; waiting for a position to plan a new route from.
        case rerouting
        case arrived
        /// Inside a building (GPS is unreliable there): outdoor directions are paused, and
        /// resume if they come back out.
        case indoors
    }

    /// Off the route by more than this…
    static let offRouteDistance = 10.0
    /// …for this many updates in a row means re-route.
    static let offRouteUpdates = 3
    /// Within this of the destination counts as arrived.
    static let arrivalDistance = 5.0
    /// While still looking for a position, say "Finding your position." again this often.
    static let locatingRepeat: TimeInterval = 20
    /// Inside a building for this many updates in a row means indoors (one reading often
    /// lands inside a building by mistake); outside as many in a row means back out.
    static let indoorUpdates = 3
    /// Only positions at least this far inside the walls count. The north walkway passes
    /// within 2 m of Davis Hall's corner, so GPS drift alone mustn't count as going inside.
    static let indoorMargin = 5.0

    let graph: CampusGraph
    /// Where to go. With more than one (for example, both Davis Hall entrances when the
    /// final destination is a room inside), the first route picks the one with the lowest
    /// outdoor length plus its `extraCost`, such as the indoor walk from that entrance.
    let candidates: [CampusGraph.Destination]
    let extraCost: [String: Double]

    private(set) var state: State = .locating
    private(set) var route: OutdoorRoute?
    private(set) var maneuvers: [Maneuver] = []
    /// The stretch being walked.
    private(set) var maneuverIndex = 0
    /// The last sentence that was given, for "Repeat".
    private(set) var lastInstruction: String?
    /// Meters left to walk, while navigating.
    private(set) var remaining: Double?
    /// Which way the phone points (compass degrees, 0 north), if known. When set, new
    /// routes also get a clock-face direction: "The path is at your 2 o'clock."
    var heading: Double?

    /// How far ahead along the route the clock-face direction points.
    static let clockLookahead = 10.0

    /// The building they're in, while indoors.
    private(set) var building: CampusGraph.Building?

    private var insideCount = 0
    private var outsideCount = 0
    private var approachSaid = false
    private var offRouteCount = 0
    private var lastLocatingMessage: TimeInterval?
    private let router: OutdoorRouter

    init(graph: CampusGraph, candidates: [CampusGraph.Destination], extraCost: [String: Double] = [:]) {
        self.graph = graph
        self.candidates = candidates
        self.extraCost = extraCost
        self.router = OutdoorRouter(graph: graph)
    }

    /// The destination being guided to, once a route has been chosen.
    var destination: CampusGraph.Destination? { route?.destination }

    /// The sentence to say when guidance starts, before any position arrives.
    mutating func start(now: TimeInterval) -> [String] {
        lastLocatingMessage = now
        return [say(InstructionBuilder.findingPosition)]
    }

    /// Handles a new smoothed position (nil if there is none yet). Returns what to say.
    mutating func update(position: LocalPoint?, now: TimeInterval) -> [String] {
        if let position, state != .arrived, let indoors = checkIndoors(position, now: now) {
            return indoors
        }
        switch state {
        case .arrived, .indoors:
            return []
        case .locating, .rerouting:
            return planRoute(from: position, now: now)
        case .navigating:
            guard let position, let route else { return [] }
            return follow(route, from: position, now: now)
        }
    }

    /// "The path is at your 2 o'clock.": the direction to a point a few meters ahead on
    /// the route, relative to `heading`. Nil without a heading or a route.
    func clockDirection(from position: LocalPoint) -> String? {
        guard let heading, let route, state == .navigating else { return nil }
        let ahead = route.point(at: route.progress(of: position).along + Self.clockLookahead)
        guard Geo.distance(position, ahead) >= 2 else { return nil }
        return InstructionBuilder.clock(bearing: Geo.bearing(from: position, to: ahead), heading: heading)
    }

    // MARK: Indoors

    /// Switches to or from `.indoors` when warranted, returning what to say; nil to carry
    /// on as usual.
    private mutating func checkIndoors(_ position: LocalPoint, now: TimeInterval) -> [String]? {
        if state == .indoors {
            let outside = !graph.buildings.contains { $0.contains(position) }
            outsideCount = outside ? outsideCount + 1 : 0
            guard outsideCount >= Self.indoorUpdates else { return [] }
            // Back outside: plan again (to the same destination, if one was chosen).
            building = nil
            insideCount = 0
            state = route == nil ? .locating : .rerouting
            lastLocatingMessage = nil
            return nil
        }
        // Reaching the door counts as arriving, not as going indoors.
        if let route, Geo.distance(position, route.end) <= Self.arrivalDistance { return nil }
        guard let inside = graph.buildings.first(where: { deeplyInside(position, $0) }) else {
            insideCount = 0
            return nil
        }
        insideCount += 1
        guard insideCount >= Self.indoorUpdates else { return nil }
        state = .indoors
        building = inside
        outsideCount = 0
        offRouteCount = 0
        return [say(InstructionBuilder.indoors(inside))]
    }

    private func deeplyInside(_ position: LocalPoint, _ building: CampusGraph.Building) -> Bool {
        guard building.contains(position) else { return false }
        let outline = building.localOutline
        return outline.indices.allSatisfy {
            Geo.snap(position, toSegment: outline[$0], outline[($0 + 1) % outline.count]).distance >= Self.indoorMargin
        }
    }

    // MARK: Planning

    private mutating func planRoute(from position: LocalPoint?, now: TimeInterval) -> [String] {
        let rerouting = state == .rerouting
        guard let position, let newRoute = bestRoute(from: position) else {
            // Nothing to route from yet: remind them every so often that Anchor is working.
            if let last = lastLocatingMessage, now - last < Self.locatingRepeat { return [] }
            lastLocatingMessage = now
            return [say(InstructionBuilder.findingPosition)]
        }
        lastLocatingMessage = nil
        begin(newRoute)
        if Geo.distance(position, newRoute.end) <= Self.arrivalDistance {
            return arrive(newRoute)
        }
        let first = say(InstructionBuilder.walk(maneuvers[0], destination: newRoute.destination))
        let clock = clockDirection(from: position).map { [$0] } ?? []
        return (rerouting ? [InstructionBuilder.recalculating, first] : [first]) + clock
    }

    private func bestRoute(from position: LocalPoint) -> OutdoorRoute? {
        // Re-routing keeps the destination already chosen, so it doesn't flip mid-walk.
        let targets = route.map { [$0.destination] } ?? candidates
        guard var best = Self.bestRoute(from: position, to: targets, extraCost: extraCost, router: router) else {
            return nil
        }
        // Far off the walkways (after wandering off), start the route where they really
        // are, so the first instruction leads back to the walkway and following it doesn't
        // count as being off route again.
        if let start = best.points.first, Geo.distance(position, start.local) > Self.offRouteDistance {
            best = OutdoorRoute(points: [OutdoorRoute.Point(nodeID: nil, local: position)] + best.points,
                                destination: best.destination)
        }
        return best
    }

    /// The route to whichever target has the lowest length plus extra cost.
    static func bestRoute(from position: LocalPoint, to targets: [CampusGraph.Destination],
                          extraCost: [String: Double], router: OutdoorRouter) -> OutdoorRoute? {
        targets
            .compactMap { router.route(from: position, to: $0.nodeID) }
            .min { $0.length + (extraCost[$0.destination.nodeID] ?? 0) < $1.length + (extraCost[$1.destination.nodeID] ?? 0) }
    }

    private mutating func begin(_ newRoute: OutdoorRoute) {
        route = newRoute
        maneuvers = InstructionBuilder.maneuvers(for: newRoute)
        maneuverIndex = 0
        approachSaid = maneuvers[0].length < InstructionBuilder.minimumLengthForApproach
        offRouteCount = 0
        remaining = newRoute.length
        state = .navigating
    }

    // MARK: Following

    private mutating func follow(_ route: OutdoorRoute, from position: LocalPoint, now: TimeInterval) -> [String] {
        if Geo.distance(position, route.end) <= Self.arrivalDistance {
            return arrive(route)
        }

        let progress = route.progress(of: position)
        remaining = max(route.length - progress.along, 0)
        if progress.offRoute > Self.offRouteDistance {
            offRouteCount += 1
            guard offRouteCount >= Self.offRouteUpdates else { return [] }
            state = .rerouting
            lastLocatingMessage = nil
            let replanned = planRoute(from: position, now: now)
            if state == .rerouting {
                // Too far from every walkway to plan from: say so and keep trying.
                lastInstruction = InstructionBuilder.recalculating
                return [InstructionBuilder.recalculating] + replanned
            }
            return replanned
        }
        offRouteCount = 0

        guard maneuverIndex < maneuvers.count - 1, let turn = maneuvers[maneuverIndex].turn else { return [] }
        let toTurn = maneuvers[maneuverIndex].end - progress.along
        if toTurn <= InstructionBuilder.turnNowDistance {
            let next = maneuvers[maneuverIndex + 1]
            maneuverIndex += 1
            approachSaid = next.length < InstructionBuilder.minimumLengthForApproach
            return [say(InstructionBuilder.turnNow(turn, next: next, destination: route.destination))]
        }
        if toTurn <= InstructionBuilder.approachDistance, !approachSaid {
            approachSaid = true
            return [say(InstructionBuilder.approach(turn))]
        }
        return []
    }

    private mutating func arrive(_ route: OutdoorRoute) -> [String] {
        state = .arrived
        remaining = 0
        return [say(InstructionBuilder.arrived(route.destination))]
    }

    private mutating func say(_ sentence: String) -> String {
        lastInstruction = sentence
        return sentence
    }
}

/// Stops the same sentence from being spoken twice within a few seconds (GPS jitter can
/// otherwise make an instruction bounce).
struct SpeechRepeatLimiter {
    var interval: TimeInterval = 8
    private var lastSpoken: [String: TimeInterval] = [:]

    /// Whether to say `sentence` now. Remembers it if so.
    mutating func allow(_ sentence: String, now: TimeInterval) -> Bool {
        if let last = lastSpoken[sentence], now - last < interval { return false }
        lastSpoken[sentence] = now
        return true
    }
}
