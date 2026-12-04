import Foundation

/// One screen's worth of guidance.
struct GuidanceStep: Equatable {
    enum Kind: Equatable {
        /// The person confirms they are at the starting landmark.
        case confirmStart
        /// The person travels one leg, then confirms arrival at the next landmark.
        case travel(legIndex: Int)
        /// The destination has been confirmed.
        case arrived
    }

    var kind: Kind
    /// e.g. "Step 2 of 7"
    var progressLabel: String
    /// What to do now. Comes straight from the map's authored text.
    var instruction: String
    /// Non-visual cue for confirming arrival, if the map provides one.
    var arrivalCue: String?
    /// Label for the button that confirms this step, e.g. "I've reached Elevator lobby".
    /// `nil` on the final step.
    var confirmLabel: String?
    /// Facts about the connection: type, recorded length, availability.
    var details: [String]
    /// The floor change this step should produce (stairs, elevator), checked with the
    /// barometer. `nil` for steps that stay on one floor.
    var floorChange: ExpectedFloorChange? = nil
    /// On hands-free routes: which way to go, said before the instruction
    /// (e.g. "Turn left out of the door.").
    var directionCue: String? = nil
    /// On hands-free routes: what ends this step without the person confirming it.
    var handsFreeGoal: HandsFreeTracker.Goal? = nil

    /// On hands-free routes: said after the instruction, e.g. "Your destination is on your left."
    var closingCue: String? = nil
    /// On hands-free routes: which part of a map step this is, when the step is walked in
    /// parts (see `HandsFreeRoute.Part`).
    var partIndex: Int? = nil

    /// Everything said for this step, in order: the direction cue (if any), the
    /// instruction and arrival cue, then the closing cue (if any).
    var spokenPhrases: [String] {
        [directionCue, spokenText, closingCue].compactMap { $0 }
    }

    /// Text for speech output. Built only from the fields above, so nothing is spoken
    /// that isn't also on screen.
    var spokenText: String {
        var parts = [instruction]
        if let cue = arrivalCue {
            parts.append("Arrival cue: \(cue)")
        }
        return parts.joined(separator: " ")
    }
}

/// Step-by-step guidance along a route.
///
/// The app does not know where the person is indoors. It only moves forward when the
/// person confirms they have reached the next landmark, and they can always go back.
/// The exception is a route walked and measured on site (`HandsFreeRoute`): there,
/// GuidanceView moves forward by itself as the camera's tracking measures progress.
struct RouteGuidance: Equatable {
    let route: Route
    let steps: [GuidanceStep]
    /// Set on routes that move forward by themselves.
    let handsFree: HandsFreeRoute?
    private(set) var currentIndex: Int = 0

    /// - Parameters:
    ///   - automatic: steps move on by themselves (every route, with distances
    ///   from the map when it hasn't been measured on site). False for the classic flow,
    ///   where the person confirms every landmark, including the start.
    ///   - recorded: distances recorded on the iPhone for this route's steps (see
    ///     `HandsFreeRoute.recordingKey`), used in place of the profile's.
    init(route: Route, automatic: Bool = true, recorded: [String: Double] = [:]) {
        self.route = route
        let handsFree = automatic ? HandsFreeRoute.profile(for: route)?.applying(recorded: recorded, for: route) : nil
        self.handsFree = handsFree
        self.steps = Self.makeSteps(for: route, handsFree: handsFree)
        // Hands-free routes start walking right away: guidance opens where the route starts.
        if handsFree != nil { currentIndex = 1 }
    }

    var isHandsFree: Bool { handsFree != nil }

    /// Spoken once when guidance opens, before the first step,
    /// e.g. "Fictional demo route to Room 201 (demo lab)."
    var introText: String {
        "\(route.usesSimulatedData ? "Fictional demo route" : "Route") to \(route.destination.name)."
    }

    var current: GuidanceStep { steps[currentIndex] }
    var previous: GuidanceStep? { currentIndex > 0 ? steps[currentIndex - 1] : nil }
    var next: GuidanceStep? { currentIndex + 1 < steps.count ? steps[currentIndex + 1] : nil }

    var canGoBack: Bool { currentIndex > 0 }
    var isFinished: Bool { current.kind == .arrived }

    /// The person confirms the current step (they are at the start, or reached the next landmark).
    mutating func confirmCurrentStep() {
        guard currentIndex + 1 < steps.count else { return }
        currentIndex += 1
    }

    /// Go back one step, e.g. if the person confirmed too early.
    mutating func goBack() {
        guard canGoBack else { return }
        currentIndex -= 1
    }

    // MARK: - Building steps

    private static func makeSteps(for route: Route, handsFree: HandsFreeRoute?) -> [GuidanceStep] {
        // 1 start confirmation + 1 per leg (or per part of a leg) + 1 arrival.
        var steps: [GuidanceStep] = []

        steps.append(GuidanceStep(
            kind: .confirmStart,
            progressLabel: "",
            instruction: "Start at \(route.start.name).",
            arrivalCue: route.start.arrivalCue,
            confirmLabel: "I'm at \(route.start.name)",
            details: []
        ))

        for leg in route.legs {
            let floorChange = route.expectedFloorChange(for: leg)
            let measured = handsFree?.leg(for: leg.connection.id)

            if let parts = measured?.parts, !parts.isEmpty {
                for (index, part) in parts.enumerated() {
                    let isLast = index == parts.count - 1
                    steps.append(GuidanceStep(
                        kind: .travel(legIndex: leg.index),
                        progressLabel: "",
                        instruction: part.instruction ?? leg.instruction,
                        arrivalCue: isLast ? leg.to.arrivalCue : nil,
                        confirmLabel: isLast ? "I've reached \(leg.to.name)" : "Next",
                        details: index == 0 ? details(for: leg, lengthNote: route.lengthNote) : [],
                        directionCue: part.cue,
                        handsFreeGoal: .walk(meters: part.meters, turn: part.turn),
                        partIndex: index
                    ))
                }
                continue
            }

            var goal: HandsFreeTracker.Goal?
            if let measured {
                if let meters = measured.meters {
                    goal = .walk(meters: meters, turn: measured.turn)
                } else if let floorChange {
                    goal = .changeFloor(floorChange)
                }
            }
            steps.append(GuidanceStep(
                kind: .travel(legIndex: leg.index),
                progressLabel: "",
                instruction: leg.instruction,
                arrivalCue: leg.to.arrivalCue,
                confirmLabel: "I've reached \(leg.to.name)",
                details: details(for: leg, lengthNote: route.lengthNote),
                floorChange: floorChange,
                directionCue: measured?.cue,
                handsFreeGoal: goal
            ))
        }

        steps.append(GuidanceStep(
            kind: .arrived,
            progressLabel: "",
            instruction: "You have arrived at \(route.destination.name).",
            arrivalCue: nil,
            confirmLabel: nil,
            details: [],
            closingCue: handsFree?.arrivalCue
        ))

        for index in steps.indices {
            steps[index].progressLabel = "Step \(index + 1) of \(steps.count)"
        }
        return steps
    }

    private static func details(for leg: RouteLeg, lengthNote: String?) -> [String] {
        let c = leg.connection
        var lines = ["\(c.type.displayName): \(c.name)"]
        if let length = c.lengthMeters {
            lines.append("Length: \(DistanceText.meters(length))" + (lengthNote.map { " (\($0))" } ?? ""))
        } else {
            lines.append("Length not recorded")
        }
        lines.append(c.availability.displayName)
        return lines
    }
}
