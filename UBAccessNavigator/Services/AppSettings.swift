import Foundation
import Observation

/// User preferences, saved to UserDefaults whenever they change.
///
/// Each preference is independent, so they can be combined freely (for example,
/// spoken directions + haptic alerts but no audio alerts).
@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let spokenDirections = "settings.spokenDirections"
        static let nearbyAudioAlerts = "settings.nearbyAudioAlerts"
        static let nearbyHapticAlerts = "settings.nearbyHapticAlerts"
        static let nearbyAlertDistance = "settings.nearbyAlertDistance"
        static let nearbyAlertMode = "settings.nearbyAlertMode"
        static let cameraDuringRoutes = "settings.cameraDuringRoutes"
        static let speechVoice = "settings.speechVoice"
        static let floorDetection = "settings.floorDetection"
        static let hasSeenFloorIntro = "settings.hasSeenFloorIntro"
        static let demoWalk = "settings.demoWalk"
        static let demoWalkDetour = "settings.demoWalkDetour"
        static let recordRouteDistances = "settings.recordRouteDistances"
        static let recordedStepMeters = "settings.recordedStepMeters"
    }

    /// Which voice speaks directions and alerts when VoiceOver is off.
    enum SpeechVoice: String, CaseIterable, Identifiable {
        /// The recorded Anchor voice bundled with the app.
        case anchor
        /// The iPhone's own voice, following the person's Spoken Content settings.
        case system

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .anchor: "Anchor voice"
            case .system: "iPhone voice"
            }
        }
    }

    /// What Nearby warns about.
    enum NearbyAlertMode: String, CaseIterable, Identifiable {
        /// Only things the person is walking toward, people about to cross their path, and
        /// what is in front of them right after a sudden turn. Says what kind of thing it is.
        case path
        /// The nearest surface in the center of the camera view, whichever way they walk.
        case center

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .path: "Things in my path"
            case .center: "Anything in front"
            }
        }
    }

    /// Distances offered for nearby alerts, in meters.
    static let alertDistanceOptions = ProximityAlertPolicy.alertDistanceOptions

    private let defaults: UserDefaults

    var spokenDirections: Bool {
        didSet { defaults.set(spokenDirections, forKey: Key.spokenDirections) }
    }
    var speechVoice: SpeechVoice {
        didSet { defaults.set(speechVoice.rawValue, forKey: Key.speechVoice) }
    }
    var nearbyAudioAlerts: Bool {
        didSet { defaults.set(nearbyAudioAlerts, forKey: Key.nearbyAudioAlerts) }
    }
    var nearbyHapticAlerts: Bool {
        didSet { defaults.set(nearbyHapticAlerts, forKey: Key.nearbyHapticAlerts) }
    }
    var nearbyAlertDistance: Double {
        didSet { defaults.set(nearbyAlertDistance, forKey: Key.nearbyAlertDistance) }
    }
    var nearbyAlertMode: NearbyAlertMode {
        didSet { defaults.set(nearbyAlertMode.rawValue, forKey: Key.nearbyAlertMode) }
    }
    /// Turn the LiDAR camera on during route guidance, warning about things in the path.
    var cameraDuringRoutes: Bool {
        didSet { defaults.set(cameraDuringRoutes, forKey: Key.cameraDuringRoutes) }
    }

    /// Check floor changes on stairs and elevator steps with the barometer.
    var floorDetection: Bool {
        didSet { defaults.set(floorDetection, forKey: Key.floorDetection) }
    }
    /// Whether the first-launch screen about floor detection has been shown.
    var hasSeenFloorIntro: Bool {
        didSet { defaults.set(hasSeenFloorIntro, forKey: Key.hasSeenFloorIntro) }
    }

    /// Demo: outdoor guidance follows a scripted walk instead of GPS.
    var demoWalk: Bool {
        didSet { defaults.set(demoWalk, forKey: Key.demoWalk) }
    }
    /// Demo: the scripted walk wanders off the walkway once, to show re-routing.
    var demoWalkDetour: Bool {
        didSet { defaults.set(demoWalkDetour, forKey: Key.demoWalkDetour) }
    }
    /// Demo: during guidance, tap at each landmark to record how far each step really is.
    var recordRouteDistances: Bool {
        didSet { defaults.set(recordRouteDistances, forKey: Key.recordRouteDistances) }
    }
    /// Distances recorded that way, in meters, keyed by route and step
    /// (`HandsFreeRoute.recordingKey`).
    var recordedStepMeters: [String: Double] {
        didSet { defaults.set(recordedStepMeters, forKey: Key.recordedStepMeters) }
    }

    var anyNearbyAlertsEnabled: Bool { nearbyAudioAlerts || nearbyHapticAlerts }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Values used until the person changes a setting.
        defaults.register(defaults: [
            Key.spokenDirections: true,
            // Nearby warnings speak and vibrate unless the person turns them off.
            Key.nearbyAudioAlerts: true,
            Key.nearbyHapticAlerts: true,
            Key.nearbyAlertDistance: ProximityAlertPolicy.defaultAlertDistance,
            Key.nearbyAlertMode: NearbyAlertMode.path.rawValue,
            Key.cameraDuringRoutes: true,
            Key.speechVoice: SpeechVoice.anchor.rawValue,
            Key.floorDetection: true,
            Key.hasSeenFloorIntro: false,
            Key.demoWalk: false,
            Key.demoWalkDetour: true,
        ])
        spokenDirections = defaults.bool(forKey: Key.spokenDirections)
        speechVoice = defaults.string(forKey: Key.speechVoice).flatMap(SpeechVoice.init(rawValue:)) ?? .anchor
        nearbyAudioAlerts = defaults.bool(forKey: Key.nearbyAudioAlerts)
        nearbyHapticAlerts = defaults.bool(forKey: Key.nearbyHapticAlerts)
        nearbyAlertDistance = defaults.double(forKey: Key.nearbyAlertDistance)
        nearbyAlertMode = defaults.string(forKey: Key.nearbyAlertMode).flatMap(NearbyAlertMode.init(rawValue:)) ?? .path
        cameraDuringRoutes = defaults.bool(forKey: Key.cameraDuringRoutes)
        floorDetection = defaults.bool(forKey: Key.floorDetection)
        hasSeenFloorIntro = defaults.bool(forKey: Key.hasSeenFloorIntro)
        demoWalk = defaults.bool(forKey: Key.demoWalk)
        demoWalkDetour = defaults.bool(forKey: Key.demoWalkDetour)
        recordRouteDistances = defaults.bool(forKey: Key.recordRouteDistances)
        recordedStepMeters = defaults.dictionary(forKey: Key.recordedStepMeters) as? [String: Double] ?? [:]
    }
}
