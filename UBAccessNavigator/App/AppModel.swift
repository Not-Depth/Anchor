import Foundation
import Observation

/// App-wide state shared by all three tabs: settings, the loaded map, and services.
@MainActor
@Observable
final class AppModel {
    let settings: AppSettings
    let speech: SpeechService
    let haptics: HapticsService
    let nearby: NearbyViewModel
    /// Barometer-based floor checks during guidance.
    let floorTracker: FloorTracker

    /// The campus map, as loaded from disk. `nil` if it failed to load or validate.
    private(set) var map: CampusMap?
    /// Shown instead of the route UI if the map failed to load or validate.
    private(set) var mapLoadError: String?

    /// Whether the recorded Anchor voice has a clip for everything the app can say.
    private(set) var voiceStatus: VoiceStatus = .notBundled
    @ObservationIgnored private let voiceClips: VoiceClipLibrary?

    init(settings: AppSettings? = nil, bundle: Bundle = .main) {
        let settings = settings ?? AppSettings()
        let clips = VoiceClipLibrary(bundle: bundle)
        self.voiceClips = clips
        let speech = SpeechService(settings: settings, clips: clips)
        let haptics = HapticsService()
        self.settings = settings
        self.speech = speech
        self.haptics = haptics
        self.nearby = NearbyViewModel(settings: settings, speech: speech, haptics: haptics)
        self.floorTracker = FloorTracker()
        do {
            map = try CampusMap.load(in: bundle)
        } catch {
            mapLoadError = String(describing: error)
        }
        if let clips {
            let phrases = map.map { SpokenPhrases.all(in: $0) } ?? []
            voiceStatus = .bundled(voiceName: clips.manifest.voice.name,
                                   missingPhrases: clips.missingPhrases(in: phrases).count)
        }
    }

    /// Whether every phrase of this route has a recorded clip. If not, the whole route is
    /// spoken by the iPhone voice, rather than switching voice from step to step.
    func routeHasRecordedVoice(_ route: Route) -> Bool {
        guard let voiceClips else { return false }
        return voiceClips.missingPhrases(in: SpokenPhrases.phrases(for: route)).isEmpty
    }

    func planRoute(_ request: RouteRequest) -> Result<Route, RouteFailure>? {
        guard let map else { return nil }
        return RoutePlanner(map: map).route(from: request.startID, to: request.destinationID)
    }

    /// Outdoor guidance to a place on the indoor map: straight to the entrance if it is
    /// one, otherwise to whichever Davis Hall entrance makes the shorter total walk, with
    /// indoor guidance continuing from there. Nil if the place can't be reached.
    func outdoorPlan(to destinationID: String, graph: CampusGraph = .davisDemo) -> OutdoorPlan? {
        guard let map, let place = map.landmark(withID: destinationID) else { return nil }
        if let entrance = graph.destinations.first(where: { $0.indoorLandmarkID == destinationID }) {
            return OutdoorPlan(candidates: [entrance], destinationName: entrance.name)
        }
        var candidates: [CampusGraph.Destination] = []
        var indoorLength: [String: Double] = [:]
        for entrance in graph.destinations {
            guard let entranceID = entrance.indoorLandmarkID,
                  case .success(let route) = RoutePlanner(map: map).route(from: entranceID, to: destinationID)
            else { continue }
            candidates.append(entrance)
            indoorLength[entrance.nodeID] = route.recordedLengthMeters
        }
        guard !candidates.isEmpty else { return nil }
        return OutdoorPlan(candidates: candidates, extraCost: indoorLength,
                           indoorDestinationID: destinationID, destinationName: place.name)
    }

    /// Guidance for a route, with any distances recorded on this iPhone for its steps.
    func makeGuidance(for route: Route) -> RouteGuidance {
        RouteGuidance(route: route, recorded: settings.recordedStepMeters)
    }

    /// Speaks only if the person has spoken directions turned on.
    func speakDirection(_ text: String, recordedVoice: Bool = true) {
        speakDirection([text], recordedVoice: recordedVoice)
    }

    /// Speaks several phrases in order, e.g. the route intro followed by the first step.
    func speakDirection(_ phrases: [String], recordedVoice: Bool = true) {
        guard settings.spokenDirections else { return }
        speech.speak(phrases, recordedVoice: recordedVoice)
    }
}

/// Shown in Settings, so a missing or incomplete recorded voice is never a silent change.
enum VoiceStatus: Equatable {
    /// No voice clips are bundled; the iPhone voice is used.
    case notBundled
    /// Clips are bundled. Phrases without a clip are spoken with the iPhone voice.
    case bundled(voiceName: String, missingPhrases: Int)
}

/// What the person asked for on the Routes screen. Hashable so it can drive navigation.
struct RouteRequest: Hashable {
    var startID: String
    var destinationID: String
}
