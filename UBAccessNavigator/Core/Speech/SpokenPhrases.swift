import Foundation

/// Every sentence the app can speak, built by the same code that speaks it.
///
/// The recorded Anchor voice is a set of audio clips generated ahead of time
/// (see Tools/VoiceClips). This catalog is what the clips are generated from.
/// - `fixed()`: messages that don't depend on the map. The tests require a clip for each.
/// - `routePhrases(in:)`: everything said along routes, which changes whenever the map
///   does. Phrases without a clip are spoken by the iPhone voice, and Settings says how
///   many there are, so a map edit is never a silent change of voice.
/// What one route says, from `SpokenPhrases.routeGroups`.
public struct RoutePhrases {
    public var startID: String
    public var destinationID: String
    public var phrases: [String]
}

public enum SpokenPhrases {
    static let voiceTest = "This is how route directions will sound."
    static let depthReadingsUnavailable = "Depth readings unavailable. Alerts paused."
    static let depthReadingsRestored = "Depth readings restored."
    static let floorChangeWrongDirection = "Check your floor. Anchor sensed you going the other way."
    static let floorChangeWrongCount = "Check your floor. Anchor sensed a different number of floors."
    /// Said when guidance starts with the obstacle camera on.
    static let cameraOn = "Camera is on. Anchor will warn you about obstacles in your path."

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

    /// Messages that are the same whatever the map: voice test, nearby alerts (both
    /// modes), depth and floor-check problems. Sorted.
    public static func fixed() -> [String] {
        var phrases: Set<String> = [voiceTest, depthReadingsUnavailable, depthReadingsRestored,
                                    floorChangeWrongDirection, floorChangeWrongCount, cameraOn]
        for distance in alertDistances() {
            phrases.insert(proximityWarning(atMeters: distance))
        }
        phrases.formUnion(allPathWarnings())
        phrases.formUnion(recordedConfirmations)
        return phrases.sorted()
    }

    /// Everything said along this map's routes, spoken exactly as GuidanceView speaks it:
    /// route intros, steps and floor-check confirmations. Sorted.
    static func routePhrases(in map: CampusMap) -> [String] {
        Array(Set(routeGroups(in: map).flatMap(\.phrases))).sorted()
    }

    /// Everything said along one route, in order and without duplicates. GuidanceView
    /// uses the recorded voice for a route only if every one of these has a clip, so a
    /// route never switches voice halfway.
    static func phrases(for route: Route) -> [String] {
        let guidance = RouteGuidance(route: route)
        var phrases = [guidance.introText]
        for step in guidance.steps {
            phrases.append(contentsOf: step.spokenPhrases)
            if let change = step.floorChange {
                phrases.append(floorChangeConfirmed(change))
            }
        }
        var seen: Set<String> = []
        return phrases.filter { seen.insert($0).inserted }
    }

    /// Phrases per start/destination pair, for every route the map has.
    static func routeGroups(in map: CampusMap) -> [RoutePhrases] {
        let planner = RoutePlanner(map: map)
        var groups: [RoutePhrases] = []
        for start in map.startLandmarks {
            for destination in map.destinationLandmarks where destination.id != start.id {
                guard case .success(let route) = planner.route(from: start.id, to: destination.id) else {
                    continue
                }
                groups.append(RoutePhrases(startID: start.id, destinationID: destination.id, phrases: phrases(for: route)))
            }
        }
        return groups
    }

    /// Entry point for Tools/VoiceClips: phrases per route.
    public static func routeGroups(mapJSON: Data) throws -> [RoutePhrases] {
        routeGroups(in: try CampusMap.load(from: mapJSON))
    }

    /// Entry point for Tools/VoiceClips, which only has the map file.
    public static func all(mapJSON: Data) throws -> [String] {
        all(in: try CampusMap.load(from: mapJSON))
    }
}
