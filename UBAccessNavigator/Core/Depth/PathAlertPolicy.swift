import Foundation

/// Decides what to say in path-aware mode, given a snapshot per depth frame.
///
/// - Things on the floor plan are announced only while the person walks toward them,
///   once they are within the warning distance. Standing still, nothing is announced,
///   unless the person has just turned sharply or lunged: then whatever is now in front
///   of them within the alert distance is announced straight away.
/// - People are announced by how they move relative to the person, so the person knows
///   what to do: walking straight at them ("Stop."), going by on one side ("Keep going."),
///   crossing in front ("Wait."), ahead going the same way ("Slow down."), or standing in
///   the way ("Person ahead, 2 meters."). When someone first heading at them veers off to
///   pass, the warning changes from "Stop." to "Keep going.".
/// - The same warning repeats at most every `repeatInterval` seconds, and only if it got
///   closer, so walking alongside a wall doesn't cause a stream of messages.
struct PathAlertPolicy {
    enum Alert: Equatable {
        case hazard(PathHazard)
        /// Someone moving: walking at the person, passing, crossing or going the same way.
        case person(PersonMovement)
    }

    /// Closer than this, the warning says "Stop." instead of a distance.
    static let stopDistance = 0.75
    /// Distances a warning can say, in meters.
    static let spokenDistances: [Double] = [1, 1.5, 2, 2.5, 3, 3.5]

    /// The distance a warning says: the nearest half meter, or nil within `stopDistance`.
    static func spokenDistance(_ distance: Double) -> Double? {
        guard distance > stopDistance else { return nil }
        let halfMeters = (distance * 2).rounded() / 2
        return min(max(halfMeters, spokenDistances.first!), spokenDistances.last!)
    }

    /// The safety distance from Settings ("Alert distance").
    var alertDistance: Double
    /// While walking, warn early enough for this many seconds of walking.
    var reactionTime: Double = 2.0
    var maximumWarningDistance: Double = 3.5
    var repeatInterval: TimeInterval = 3.0
    /// Within `stopDistance`, the warning repeats this often while still heading for it.
    var stopRepeatInterval: TimeInterval = 2.0
    /// No two warnings closer together than this, so a kind that flickers between frames
    /// ("obstacle", "wall") isn't announced twice in a row.
    var minimumGap: TimeInterval = 1.5

    private var last: (alert: Alert, distance: Double, time: TimeInterval)?
    private var wasSudden = false

    init(alertDistance: Double) {
        self.alertDistance = alertDistance
    }

    mutating func reset() {
        last = nil
        wasSudden = false
    }

    /// How far ahead to warn about things in the path.
    func warningDistance(for motion: MotionState) -> Double {
        guard motion.isWalking else { return alertDistance }
        return min(max(alertDistance, Double(motion.speed) * reactionTime), maximumWarningDistance)
    }

    /// The warning worth giving for this snapshot, ignoring repeats. Shared with the
    /// screen, so what is shown matches what is said.
    func candidate(for snapshot: PathSnapshot) -> (alert: Alert, distance: Double)? {
        var best: (alert: Alert, distance: Double)?
        var bestIsInformational = false
        if let threat = snapshot.personThreat {
            if threat.movement == .standingInPath {
                best = (.hazard(PathHazard(kind: .person, distance: threat.distance)), threat.distance)
            } else {
                best = (.person(threat.movement), threat.distance)
                bestIsInformational = !threat.movement.needsAction
            }
        }
        let motion = snapshot.motion
        // Something in the path beats someone merely passing by, whatever the distances.
        if let hazard = snapshot.hazard, motion.isWalking || motion.suddenMovement,
           hazard.distance <= warningDistance(for: motion),
           best == nil || bestIsInformational || hazard.distance < best!.distance {
            best = (.hazard(hazard), hazard.distance)
        }
        return best
    }

    mutating func update(_ snapshot: PathSnapshot, now: TimeInterval) -> Alert? {
        let suddenStarted = snapshot.motion.suddenMovement && !wasSudden
        wasSudden = snapshot.motion.suddenMovement
        guard let candidate = candidate(for: snapshot) else { return nil }

        if let last {
            let elapsed = now - last.time
            guard elapsed >= minimumGap else { return nil }
            if Self.sameWarning(last.alert, candidate.alert), case .person(.passing) = candidate.alert {
                return nil  // "passing on your left" once is enough
            }
            if Self.sameWarning(last.alert, candidate.alert) && !suddenStarted {
                let close = candidate.distance <= Self.stopDistance
                guard elapsed >= (close ? stopRepeatInterval : repeatInterval) else { return nil }
                // Repeat only if it got closer (or it's right in front of them).
                guard close || candidate.distance <= last.distance - 0.25 else { return nil }
            }
        }
        last = (candidate.alert, candidate.distance, now)
        return candidate.alert
    }

    /// Same kind of thing, so a new message would only repeat the last one.
    private static func sameWarning(_ a: Alert, _ b: Alert) -> Bool {
        switch (a, b) {
        case (.person(let x), .person(let y)): x == y
        case (.hazard(let x), .hazard(let y)): x.kind == y.kind
        default: false
        }
    }
}

extension SpokenPhrases {
    /// What to say about someone moving near the person. Each ends with what to do.
    static func personMovement(_ movement: PersonMovement) -> String {
        switch movement {
        case .headOn: "Person walking toward you. Stop."
        case .passing(let side): "Person passing on your \(side.name). Keep going."
        case .crossing(let side): "Person crossing from your \(side.name). Wait."
        case .sameDirection: "Person ahead, walking the same way. Slow down."
        case .standingInPath: pathWarning(PathHazard(kind: .person, distance: 0))
        }
    }

    /// Every moving-person message (standing people use the distance warnings).
    static let allPersonMovements: [PersonMovement] = [
        .headOn, .passing(.left), .passing(.right), .crossing(from: .left), .crossing(from: .right), .sameDirection,
    ]

    /// Path-aware warning, e.g. "Obstacle ahead, 1.5 meters." or, within the stop distance,
    /// "Stop. Wall right in front of you."
    static func pathWarning(_ hazard: PathHazard) -> String {
        guard let distance = PathAlertPolicy.spokenDistance(hazard.distance) else {
            return "Stop. \(hazard.kind.name) right in front of you."
        }
        return "\(hazard.kind.name) ahead, \(DistanceText.halfMeters(distance))."
    }

    static func pathAlert(_ alert: PathAlertPolicy.Alert) -> String {
        switch alert {
        case .hazard(let hazard): pathWarning(hazard)
        case .person(let movement): personMovement(movement)
        }
    }

    /// Every path-aware warning there is.
    static func allPathWarnings() -> [String] {
        var phrases = allPersonMovements.map(personMovement)
        for kind in PathHazard.Kind.allCases {
            phrases.append(pathWarning(PathHazard(kind: kind, distance: 0)))
            for distance in PathAlertPolicy.spokenDistances {
                phrases.append(pathWarning(PathHazard(kind: kind, distance: distance)))
            }
        }
        return phrases
    }
}
