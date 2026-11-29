import Foundation

/// Every sentence the app can speak, built by the same code that speaks it.
///
/// The recorded Anchor voice is a set of audio clips generated ahead of time
/// (see Tools/VoiceClips). This catalog is what the clips are generated from.
/// - `fixed()`: messages that don't depend on the map. The tests require a clip for each.
/// - `routePhrases(in:)`: everything said along routes, which changes whenever the map
///   does. Phrases without a clip are spoken by the iPhone voice, and Settings says how
///   many there are, so a map edit is never a silent change of voice.
public enum SpokenPhrases {
    static let voiceTest = "This is how route directions will sound."
    static let depthReadingsUnavailable = "Depth readings unavailable. Alerts paused."
    static let depthReadingsRestored = "Depth readings restored."
    static let floorChangeWrongDirection = "Check your floor. Anchor sensed you going the other way."
    static let floorChangeWrongCount = "Check your floor. Anchor sensed a different number of floors."

    /// Floor check result, e.g. "Floor change sensed: you went up 1 floor."
    static func floorChangeConfirmed(_ change: ExpectedFloorChange) -> String {
        "Floor change sensed: you went \(change.direction.word) \(FloorText.count(change.floors))."
    }

    /// Nearby alert, e.g. "Warning, object 0.8 meters away." Within the back-up distance
    /// it adds "Back up.", e.g. "Warning, object 0.4 meters away. Back up."
    static func proximityWarning(atMeters distance: Double) -> String {
        let warning = "Warning, object \(DistanceText.spokenDepth(distance)) away."
        return ProximityAlertPolicy.needsBackUp(distance) ? warning + " Back up." : warning
    }

    /// Every distance a nearby alert can report, at the one-decimal precision it is spoken.
    ///
    /// Readings start at the depth filter's lower limit. An alert can repeat while the
    /// person stays near, up to the largest alert distance plus the policy's hysteresis.
    static func alertDistances() -> [Double] {
        let lowest = Double(DepthAnalysisSettings().validRange.lowerBound)
        let highest = (ProximityAlertPolicy.alertDistanceOptions.max() ?? 0)
            + ProximityAlertPolicy(alertDistance: 0).hysteresis
        let first = Int((lowest * 10).rounded(.down))
        let last = Int((highest * 10).rounded(.up))
        guard first <= last else { return [] }
        return (first...last).map { Double($0) / 10 }
    }

    /// All phrases for this map, sorted and without duplicates.
    static func all(in map: CampusMap) -> [String] {
        Array(Set(fixed()).union(routePhrases(in: map))).sorted()
    }

    /// Messages that are the same whatever the map: voice test, nearby alerts, depth and
    /// floor-check problems. Sorted.
    public static func fixed() -> [String] {
        var phrases: Set<String> = [voiceTest, depthReadingsUnavailable, depthReadingsRestored,
                                    floorChangeWrongDirection, floorChangeWrongCount]
        for distance in alertDistances() {
            phrases.insert(proximityWarning(atMeters: distance))
        }
        return phrases.sorted()
    }

    /// Everything said along this map's routes, spoken exactly as GuidanceView speaks it:
    /// route intros, steps and floor-check confirmations. Sorted.
    static func routePhrases(in map: CampusMap) -> [String] {
        var phrases: Set<String> = []
        let planner = RoutePlanner(map: map)
        for start in map.startLandmarks {
            for destination in map.destinationLandmarks where destination.id != start.id {
                guard case .success(let route) = planner.route(from: start.id, to: destination.id) else {
                    continue
                }
                let guidance = RouteGuidance(route: route)
                phrases.insert(guidance.introText)
                for step in guidance.steps {
                    phrases.insert(step.spokenText)
                    if let change = step.floorChange {
                        phrases.insert(floorChangeConfirmed(change))
                    }
                }
            }
        }
        return phrases.sorted()
    }

    /// Entry point for Tools/VoiceClips, which only has the map file.
    public static func all(mapJSON: Data) throws -> [String] {
        all(in: try CampusMap.load(from: mapJSON))
    }
}
