import SwiftUI

/// Routes tab: choose where you're going. By default the start is your GPS position
/// (outside Davis Hall); indoors, you choose the landmark you're at instead.
struct RoutesView: View {
    /// The "Starting point" choice that means "use GPS".
    static let myLocationID = "my-location"

    @Environment(AppModel.self) private var model

    @State private var startID: String? = RoutesView.myLocationID
    @State private var destinationID: String?
    @State private var path: [RouteRequest] = []
    @State private var outdoorPlan: OutdoorPlan?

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
        }
    }

    private var usesMyLocation: Bool { startID == Self.myLocationID }

    private func form(for map: CampusMap) -> some View {
        Form {
            Section {
                DemoDataBanner(map: map)
            }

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
                    Text("Choose the landmark you are at now. You'll confirm it before guidance starts; the app does not track your position indoors.")
                }
            }

            Section {
                Button {
                    guard let startID, let destinationID else { return }
                    if usesMyLocation {
                        outdoorPlan = model.outdoorPlan(to: destinationID)
                        if outdoorPlan == nil {
                            model.speakDirection("Anchor can't guide you there from outside yet. Choose your starting point instead.",
                                                 recordedVoice: false)
                        }
                    } else {
                        path.append(RouteRequest(startID: startID, destinationID: destinationID))
                    }
                } label: {
                    Text(usesMyLocation ? "Start guidance" : "Find route")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSearch)
                .accessibilityHint(searchHint)
            }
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
        return "Shows a summary of the route before guidance starts."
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
