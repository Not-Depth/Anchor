import SwiftUI

/// Routes tab: choose where you're going. By default the start is your GPS position
/// (outside Davis Hall); indoors, you choose the landmark you're at instead.
///
/// Or say it: the microphone listens as soon as the tab shows ("From Classroom 203 to
/// Floor 3 restroom"). Anchor reads the trip back ("The route is set from … Say yes to
/// start.") and a "yes" does what the Start guidance button does: guidance opens straight
/// away, with no route summary in between.
struct RoutesView: View {
    /// The "Starting point" choice that means "use GPS".
    static let myLocationID = "my-location"

    @Environment(AppModel.self) private var model

    @State private var startID: String? = RoutesView.myLocationID
    @State private var destinationID: String?
    @State private var path: [RouteRequest] = []
    @State private var outdoorPlan: OutdoorPlan?
    /// Indoor guidance, opened straight from this screen (no route summary in between).
    @State private var guidance: RouteGuidance?
    @State private var voice = VoiceCommandService()
    /// Anchor has read the trip back and is waiting for "yes".
    @State private var awaitingYes = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let map = model.map {
                    form(for: map)
                } else {
                    ContentUnavailableView(
                        "Map could not be loaded",
                        systemImage: "exclamationmark.triangle",
                        description: Text(model.mapLoadError ?? "Unknown error.")
                    )
                }
            }
            .navigationTitle("Routes")
            .navigationDestination(for: RouteRequest.self) { request in
                RouteResultView(request: request)
            }
            .fullScreenCover(item: $outdoorPlan) { plan in
                OutdoorGuidanceView(plan: plan)
                    .environment(model)
            }
            .fullScreenCover(item: $guidance) { guidance in
                GuidanceView(guidance: guidance)
                    .environment(model)
            }
        }
        // Listen only while this screen is the one showing.
        .onAppear { updateListening() }
        .onDisappear { voice.stop() }
        .onChange(of: path) { updateListening() }
        .onChange(of: outdoorPlan) { updateListening() }
        .onChange(of: guidance) { updateListening() }
        .onChange(of: model.map != nil) { updateListening() }
    }

    private var usesMyLocation: Bool { startID == Self.myLocationID }

    private func form(for map: CampusMap) -> some View {
        Form {
            voiceSection

            Section {
                LandmarkPicker(title: "Starting point", map: map,
                               landmarks: map.startLandmarks, selection: $startID,
                               myLocationID: Self.myLocationID)
                LandmarkPicker(title: "Destination", map: map,
                               landmarks: map.destinationLandmarks, selection: $destinationID)
            } header: {
                Text("Where are you?")
            } footer: {
                if usesMyLocation {
                    Text("Outside, Anchor uses GPS to find you and guides you to the best Davis Hall entrance, then indoor directions continue from there. Inside the building, choose the landmark you're at instead.")
                } else {
                    Text("Choose the landmark you are at now. Guidance starts right away and moves on as you walk.")
                }
            }

            Section {
                Button {
                    findRoute()
                } label: {
                    Text("Start guidance")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSearch)
                .accessibilityHint(searchHint)
            }
        }
    }

    /// What the Start guidance button does (and a spoken "yes"): opens guidance directly.
    private func findRoute() {
        guard let startID, let destinationID, canSearch else { return }
        awaitingYes = false
        if usesMyLocation {
            outdoorPlan = model.outdoorPlan(to: destinationID)
            if outdoorPlan == nil {
                model.speakDirection("Anchor can't guide you there from outside yet. Choose your starting point instead.",
                                     recordedVoice: false)
            }
        } else {
            let request = RouteRequest(startID: startID, destinationID: destinationID)
            if case .success(let route)? = model.planRoute(request) {
                // Straight into guidance.
                guidance = model.makeGuidance(for: route)
            } else {
                // No route: the result screen explains why.
                path.append(request)
            }
        }
    }

    // MARK: Voice

    @ViewBuilder
    private var voiceSection: some View {
        Section {
            switch voice.status {
            case .listening, .paused, .askingPermission, .off:
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(voice.status == .paused ? "Speaking…" : "Listening")
                            .font(.headline)
                        if !voice.hearing.isEmpty {
                            Text("“\(voice.hearing)”")
                        } else if awaitingYes {
                            Text("Say yes to start, or no to change the trip.")
                        } else {
                            Text("Say where you are and where you're going, for example “From Classroom 203 to Floor 3 restroom.”")
                        }
                    }
                } icon: {
                    Image(systemName: voice.status == .listening ? "mic.fill" : "mic")
                        .foregroundStyle(voice.status == .listening ? Color.red : Color.secondary)
                        .symbolEffect(.pulse, isActive: voice.status == .listening)
                }
                .accessibilityElement(children: .combine)
            case .denied:
                Label("To choose by voice, allow Microphone and Speech Recognition for Anchor in the Settings app.",
                      systemImage: "mic.slash")
            case .unavailable:
                Label("Speech recognition isn't available right now. Choose below instead.", systemImage: "mic.slash")
            }
        }
    }

    private func updateListening() {
        guard let map = model.map, path.isEmpty, outdoorPlan == nil, guidance == nil else {
            voice.stop()
            return
        }
        let names = (map.startLandmarks + map.destinationLandmarks).map(\.name)
        voice.contextualStrings = Array(Set(names)) + ["Floor 3 restroom", "from", "to", "yes", "no", "restroom", "classroom"]
        voice.onSentence = { sentence in handle(sentence, in: map) }
        voice.start()
    }

    private func handle(_ sentence: String, in map: CampusMap) {
        let parser = VoiceRouteParser(map: map)
        switch parser.command(from: sentence) {
        case .route(let start, let destination):
            if let start { startID = start }
            if let destination { destinationID = destination }
            guard let destinationID else {
                awaitingYes = false
                say([SpokenPhrases.sayWhereTo])
                return
            }
            guard canSearch else {
                awaitingYes = false
                say(["Your starting point and destination are the same. Say where you're going."])
                return
            }
            awaitingYes = true
            say(parser.confirmation(startID: usesMyLocation ? nil : startID, destinationID: destinationID))
        case .yes where awaitingYes:
            findRoute()
        case .no where awaitingYes:
            awaitingYes = false
            say([SpokenPhrases.sayWhereFromAndTo])
        default:
            break  // Not something to act on; keep listening.
        }
    }

    /// Speaks without the microphone hearing it, then listens again.
    private func say(_ phrases: [String]) {
        voice.pause()
        Task {
            await model.speech.speakAndWait(phrases)
            voice.resume()
        }
    }

    private var canSearch: Bool {
        guard let startID, let destinationID else { return false }
        return startID != destinationID
    }

    private var searchHint: String {
        if startID == nil || destinationID == nil {
            return "Choose a starting point and destination first."
        }
        if startID == destinationID {
            return "Starting point and destination are the same."
        }
        if usesMyLocation {
            return "Finds where you are with GPS and starts spoken directions right away."
        }
        return "Starts spoken directions right away."
    }
}

/// A picker that lists landmarks grouped by floor.
struct LandmarkPicker: View {
    let title: String
    let map: CampusMap
    let landmarks: [Landmark]
    @Binding var selection: String?
    /// If set, a "My location (GPS)" choice with this tag comes first.
    var myLocationID: String? = nil

    var body: some View {
        Picker(title, selection: $selection) {
            Text("Not selected").tag(String?.none)
            if let myLocationID {
                Label("My location (GPS)", systemImage: "location.fill").tag(Optional(myLocationID))
            }
            ForEach(map.sortedFloors) { floor in
                let onFloor = landmarks.filter { $0.floorID == floor.id }
                if !onFloor.isEmpty {
                    Section(floor.name) {
                        ForEach(onFloor) { landmark in
                            Text(landmark.name).tag(Optional(landmark.id))
                        }
                    }
                }
            }
        }
        .pickerStyle(.navigationLink)
    }
}
