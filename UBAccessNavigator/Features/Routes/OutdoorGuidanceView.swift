import SwiftUI
import UIKit

/// Where outdoor guidance goes: one Davis Hall entrance, or the better of both when the
/// final destination is inside (then indoor guidance continues from that entrance).
struct OutdoorPlan: Identifiable, Equatable {
    var candidates: [CampusGraph.Destination]
    /// Extra meters per entrance node, e.g. the indoor walk from it to the room.
    var extraCost: [String: Double] = [:]
    /// The indoor landmark to continue to after the entrance, if any.
    var indoorDestinationID: String?
    /// e.g. "Davis Hall east entrance" or "Room 101".
    var destinationName: String

    var id: String { candidates.map(\.nodeID).joined(separator: ",") + "→" + (indoorDestinationID ?? "") }
}

/// Outdoor guidance from wherever you are (GPS) to a Davis Hall entrance. Nothing to
/// choose or confirm: it finds your position, plans the route and speaks each step.
struct OutdoorGuidanceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let plan: OutdoorPlan

    @State private var session: NavigationSession?
    @State private var permission = LocationPermission()
    @State private var indoorGuidance: RouteGuidance?
    @State private var confirmingEnd = false
    @AccessibilityFocusState private var instructionFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if session?.usingDemoWalk == true {
                        Label("Demo walk, not real GPS", systemImage: "theatermasks")
                            .font(.subheadline.weight(.semibold))
                    }

                    Label(phaseLabel, systemImage: phaseIcon)
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    Text(instructionText)
                        .font(.title2.weight(.bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityFocused($instructionFocused)
                        .accessibilityAddTraits(.updatesFrequently)

                    details

                    if permission.status == .denied, session?.usingDemoWalk != true {
                        deniedSection
                    } else if permission.reducedAccuracy, session?.usingDemoWalk != true {
                        Label("Precise Location is off for Anchor, so directions may be wrong. Turn it on in Settings › Anchor › Location.",
                              systemImage: "location.slash")
                            .font(.subheadline)
                    }

                    if session?.phase == .indoors {
                        Text("GPS doesn't work well indoors. For directions inside, tap End and choose the landmark you're at as your starting point. Outdoor directions come back if you go outside.")
                            .font(.subheadline)
                    }

                    if session?.phase == .arrived, plan.indoorDestinationID != nil {
                        Button {
                            continueInside()
                        } label: {
                            Text("Continue inside to \(plan.destinationName)")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button {
                        session?.repeatInstruction()
                    } label: {
                        Label("Repeat instruction", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .disabled(session?.instruction == nil)
                }
                .padding()
            }
            .navigationTitle("To \(plan.destinationName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("End") { confirmingEnd = true }
                }
            }
            .confirmationDialog("End guidance?", isPresented: $confirmingEnd, titleVisibility: .visible) {
                Button("End guidance", role: .destructive) { end() }
                Button("Keep going", role: .cancel) {}
            }
        }
        .task { startWhenAllowed() }
        .onChange(of: permission.status) { startWhenAllowed() }
        // Ending indoor guidance ends the whole trip.
        .fullScreenCover(item: $indoorGuidance, onDismiss: {
            session?.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            dismiss()
        }) { guidance in
            GuidanceView(guidance: guidance)
                .environment(model)
        }
    }

    // MARK: Pieces

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let destination = session?.destination, plan.candidates.count > 1 {
                Text("Going to the \(destination.name)")
            }
            if let remaining = session?.remaining, session?.phase == .navigating {
                Text("\(DistanceText.meters(remaining)) to go")
            }
            if let accuracy = session?.tracker.accuracy {
                Text("GPS accurate to about \(Int(accuracy.rounded())) m")
            } else if let raw = session?.tracker.lastReadingAccuracy, raw > LocationFilter.maximumAccuracy {
                Text("GPS signal is weak (about \(Int(raw.rounded())) m). Waiting for a better one.")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var deniedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Location access is off, so Anchor can't tell where you are. Turn it on in Settings, or go back and choose your starting point instead.")
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private var instructionText: String {
        if permission.status == .denied, session?.usingDemoWalk != true { return "Location access is off." }
        return session?.instruction ?? InstructionBuilder.findingPosition
    }

    private var phaseLabel: String {
        switch session?.phase ?? .idle {
        case .idle: "Starting"
        case .locating: "Finding your position"
        case .navigating: "Guiding"
        case .rerouting: "Recalculating"
        case .arrived: "Arrived"
        case .indoors: "Inside the building"
        }
    }

    private var phaseIcon: String {
        switch session?.phase ?? .idle {
        case .idle, .locating: "location.magnifyingglass"
        case .navigating: "figure.walk"
        case .rerouting: "arrow.triangle.branch"
        case .arrived: "checkmark.circle"
        case .indoors: "building.2"
        }
    }

    // MARK: Actions

    private func startWhenAllowed() {
        if model.settings.demoWalk {
            startDemoWalk()
            return
        }
        switch permission.status {
        case .notAsked:
            permission.request()
        case .denied:
            model.speakDirection("Location access is off. Turn it on in Settings, or choose your starting point instead.",
                                 recordedVoice: false)
        case .allowed:
            // Starts once; coming back from indoor guidance doesn't start it again.
            guard session == nil else { return }
            start(provider: LiveLocationProvider(), isDemo: false)
        }
    }

    /// Demo mode (Settings › Demo): the scripted walk instead of GPS, no permission needed.
    private func startDemoWalk() {
        guard session == nil,
              let route = DemoWalk.route(graph: .davisDemo, candidates: plan.candidates, extraCost: plan.extraCost)
        else { return }
        let path = DemoWalk.path(along: route, detour: model.settings.demoWalkDetour)
        start(provider: DemoLocationProvider(readings: DemoWalk.readings(along: path)), isDemo: true)
    }

    private func start(provider: LocationProviding, isDemo: Bool) {
        let speak: @MainActor (String) -> Void = { [model] text in
            model.speakDirection(text, recordedVoice: false)
        }
        let session = NavigationSession(speak: speak)
        if plan.indoorDestinationID != nil {
            session.arrivalFollowUp = "Tap Continue inside for directions to \(plan.destinationName)."
        }
        if !isDemo, permission.reducedAccuracy {
            session.openingNote = "Precise Location is off for Anchor, so directions may be wrong."
        }
        // Location updates stop when the screen locks, so keep it on during guidance.
        UIApplication.shared.isIdleTimerDisabled = true
        session.start(candidates: plan.candidates, extraCost: plan.extraCost, provider: provider, isDemo: isDemo)
        self.session = session
        instructionFocused = true
    }

    private func continueInside() {
        guard let indoorID = plan.indoorDestinationID,
              let entranceID = session?.destination?.indoorLandmarkID,
              case .success(let route)? = model.planRoute(RouteRequest(startID: entranceID, destinationID: indoorID))
        else { return }
        indoorGuidance = model.makeGuidance(for: route)
    }

    private func end() {
        session?.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        model.speech.stop()
        dismiss()
    }
}
