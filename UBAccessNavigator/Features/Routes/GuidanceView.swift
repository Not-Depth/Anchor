import SwiftUI

/// Step-by-step guidance. Moves forward when the person confirms a landmark, or by itself
/// on hands-free routes (see `HandsFreeRoute`), using the camera's motion tracking.
///
/// If "Obstacle camera during routes" is on and the iPhone has LiDAR, the camera turns on
/// when guidance starts, fills the screen as in Nearby, and warns about things in the
/// walking path. The step and buttons float over it. Without the camera, the step is shown
/// as a plain page.
struct GuidanceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn

    @State private var guidance: RouteGuidance
    /// Measures progress on hands-free routes.
    @State private var handsFree = HandsFreeTracker()
    /// The step `handsFree` is measuring.
    @State private var handsFreeStep = -1
    /// When the current step started, and whether it has taken so long that the confirm
    /// button should come back as a way out (tracking lost, a missed elevator…).
    @State private var stepStarted = Date()
    @State private var stepOverdue = false
    @State private var confirmingEnd = false
    /// The last floor check result spoken for the current step, so each result is said once.
    @State private var announcedFloorCheck: FloorCheck?
    @AccessibilityFocusState private var instructionFocused: Bool

    init(guidance: RouteGuidance) {
        _guidance = State(initialValue: guidance)
    }

    private var step: GuidanceStep { guidance.current }

    /// One voice for the whole route: the recorded Anchor voice if every phrase on this
    /// route has a clip, otherwise the iPhone voice throughout.
    private var recordedVoice: Bool { model.routeHasRecordedVoice(guidance.route) }

    /// A short reminder of where the route's data comes from, unless it was verified on site.
    private var dataLabel: String? {
        if guidance.route.usesSimulatedData { return "Fictional demo route" }
        switch guidance.route.mapDataStatus {
        case .floorPlanUnverified: return "Route drafted from floor plans"
        case .surveyedUnverified: return "Route not yet verified on site"
        case .fictionalDemo, .surveyedVerified: return nil
        }
    }

    var body: some View {
        // One container, so switching layouts when the camera starts doesn't restart the
        // tasks below (modifiers on a Group would apply to each layout separately).
        ZStack {
            if cameraFillsScreen {
                cameraLayout
            } else {
                pageLayout
            }
        }
        .confirmationDialog("End this route?", isPresented: $confirmingEnd, titleVisibility: .visible) {
            Button("End route", role: .destructive) { endRoute() }
            Button("Keep going", role: .cancel) {}
        }
        .sensoryFeedback(.selection, trigger: guidance.currentIndex)
        .sensoryFeedback(.success, trigger: guidance.isFinished) { _, finished in finished }
        .sensoryFeedback(trigger: floorCheck) { _, check in
            switch check {
            case .matches?: .success
            case .wrongDirection?, .wrongCount?: .warning
            default: nil
            }
        }
        .task {
            // Turn the obstacle camera on first (the first time, iOS asks for camera
            // access), then speak the route intro, saying the camera is on if it is.
            let cameraOn = await startCamera()
            announceCurrentStep(intro: guidance.introText, cameraOn: cameraOn)
            updateFloorTracking()
        }
        .task {
            // Hands-free routes: check progress four times a second.
            guard guidance.isHandsFree else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                checkHandsFreeProgress()
            }
        }
        .onChange(of: guidance.currentIndex) {
            announceCurrentStep()
            updateFloorTracking()
        }
        .onChange(of: floorCheck) { _, check in
            announceFloorCheck(check)
        }
        .onDisappear {
            model.speech.stop()
            model.floorTracker.stop()
            if model.nearby.context == .guidance { model.nearby.stop() }
        }
    }

    // MARK: Obstacle camera

    /// Starts the obstacle camera for this route if it's on in Settings and the iPhone has
    /// LiDAR. Returns whether it is running.
    private func startCamera() async -> Bool {
        let nearby = model.nearby
        guard model.settings.cameraDuringRoutes, nearby.isSupported else { return false }
        nearby.alertsUseRecordedVoice = recordedVoice
        await nearby.start(for: .guidance)
        return nearby.state == .running
    }

    /// The camera fills the screen while it runs during this route.
    private var cameraFillsScreen: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        let nearby = model.nearby
        return model.settings.cameraDuringRoutes && nearby.context == .guidance
            && (nearby.state == .running || nearby.state == .interrupted)
        #endif
    }

    // MARK: Full-screen camera

    /// Like Nearby: the camera covers the whole screen, with the warning, the step and the
    /// buttons floating over it. The camera image is hidden from VoiceOver: warnings are
    /// spoken.
    private var cameraLayout: some View {
        ZStack {
            cameraFeed
                .ignoresSafeArea()

            VStack(spacing: 12) {
                cameraTopBar
                Spacer(minLength: 0)
                if model.nearby.state == .interrupted {
                    Text("Camera paused by the system")
                        .font(.headline)
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                } else if let warning = model.nearby.currentPathWarning {
                    warningBanner(warning.alert, distance: warning.distance)
                }
                stepCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color.black.ignoresSafeArea())
        // Light status bar and dark materials over the camera image.
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var cameraFeed: some View {
        #if !targetEnvironment(simulator)
        let nearby = model.nearby
        DepthCameraView { session in nearby.sessionReady(session) }
            .accessibilityHidden(true)
            .overlay {
                GeometryReader { geometry in
                    ObjectBoxesOverlay(boxes: nearby.currentBoxes)
                        .onAppear { nearby.updateViewport(size: geometry.size) }
                        .onChange(of: geometry.size) { _, size in nearby.updateViewport(size: size) }
                }
            }
        #endif
    }

    private var cameraTopBar: some View {
        HStack(spacing: 8) {
            Button {
                confirmingEnd = true
            } label: {
                Label("End route", systemImage: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            Spacer()
            Text(step.progressLabel)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .accessibilityHidden(true)  // part of the instruction's label
        }
    }

    private func warningBanner(_ alert: PathAlertPolicy.Alert, distance: Double) -> some View {
        let style = PathAlertStyle(alert, distance: distance)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: style.icon)
            Text(SpokenPhrases.pathAlert(alert))
                .font(style.urgent ? Font.title3.weight(.heavy) : Font.headline)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.black)
        .padding(14)
        .background(style.color, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityHidden(true)  // already spoken
    }

    /// The current step and the buttons, over the bottom of the camera image.
    private var stepCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let label = dataLabel {
                Label(label, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            // Long steps scroll inside the card instead of pushing the buttons off screen.
            ScrollView {
                currentStepSection
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)

            primaryButtonIfNeeded
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
    }

    // MARK: Page (no camera)

    private var pageLayout: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let label = dataLabel {
                        // Orange is used only for the icon; orange text would fail contrast.
                        Label {
                            Text(label)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    if model.settings.cameraDuringRoutes, model.nearby.context == .guidance,
                       case .permissionDenied = model.nearby.state {
                        Label("Camera off: allow camera access for Anchor in the Settings app to get obstacle warnings.",
                              systemImage: "camera.badge.ellipsis")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    currentStepSection
                    primaryButtonIfNeeded
                    previewSection
                }
                .padding()
            }
            .navigationTitle(step.progressLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("End route") { confirmingEnd = true }
                }
            }
        }
    }

    // MARK: Hands-free

    /// Whether this step moves on by itself right now: a hands-free route, with the camera
    /// running to measure progress.
    private var stepIsHandsFree: Bool {
        step.handsFreeGoal != nil && model.nearby.context == .guidance && model.nearby.state == .running
    }

    /// Moves to the next step once the camera's tracking says this one is done.
    private func checkHandsFreeProgress() {
        guard !guidance.isFinished, let goal = step.handsFreeGoal, model.nearby.context == .guidance else { return }
        if handsFreeStep != guidance.currentIndex {
            // Moving on to the next step: what's left of an early-ended step carries over.
            let carry = handsFreeStep == guidance.currentIndex - 1 && !model.settings.recordRouteDistances ? handsFree.leftover : 0
            handsFree.begin(goal, carry: carry)
            handsFreeStep = guidance.currentIndex
            stepStarted = Date()
            stepOverdue = false
        }
        if !stepOverdue, Date().timeIntervalSince(stepStarted) > overdueAfter(goal) {
            stepOverdue = true
        }
        let floorSensed = floorCheck == .matches
        // Camera tracking can drop out in an elevator; the barometer alone is enough there.
        guard let position = model.nearby.currentSnapshot?.cameraPosition else {
            if case .changeFloor = goal, floorSensed { guidance.confirmCurrentStep() }
            return
        }
        let done = handsFree.update(position: position, facing: model.nearby.currentSnapshot?.cameraFacing,
                                    floorChangeSensed: floorSensed)
        // While recording distances, the person taps at each landmark instead.
        if done, !isRecordingStep {
            guidance.confirmCurrentStep()
        }
    }

    /// Settings › Demo › Record route distances is on, and this is a walking step.
    private var isRecordingStep: Bool {
        guard model.settings.recordRouteDistances, case .walk? = step.handsFreeGoal else { return false }
        return true
    }

    /// Saves how far the person walked on this step (when recording distances).
    private func recordCurrentStep() {
        guard isRecordingStep, handsFreeStep == guidance.currentIndex,
              case .travel(let legIndex) = step.kind else { return }
        let key = HandsFreeRoute.recordingKey(route: guidance.route, connectionID: guidance.route.legs[legIndex].connection.id,
                                              part: step.partIndex)
        model.settings.recordedStepMeters[key] = (handsFree.walked * 10).rounded() / 10
    }

    /// How long a step may take before the confirm button comes back: a slow walk
    /// (0.5 m/s) plus half a minute, or two minutes for an elevator.
    private func overdueAfter(_ goal: HandsFreeTracker.Goal) -> TimeInterval {
        switch goal {
        case .walk(let meters, _): meters / 0.5 + 30
        case .changeFloor: 120
        }
    }

    @ViewBuilder
    private var handsFreeRow: some View {
        if stepIsHandsFree {
            Label {
                if isRecordingStep, handsFreeStep == guidance.currentIndex {
                    Text("Recording · \(String(format: "%.1f", handsFree.walked)) m walked. Tap the button at the landmark.")
                } else if let remaining = handsFree.remaining, handsFreeStep == guidance.currentIndex {
                    Text("Moves on by itself · \(DistanceText.meters(remaining)) to go")
                } else if step.floorChange != nil {
                    Text("Moves on by itself when you reach the new floor")
                } else {
                    Text("Moves on by itself")
                }
            } icon: {
                Image(systemName: "figure.walk.motion")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Floor check

    /// The barometer runs only while a step that changes floor is on screen, measuring
    /// from the moment that step begins.
    private func updateFloorTracking() {
        announcedFloorCheck = nil
        if step.floorChange != nil && model.settings.floorDetection {
            model.floorTracker.startMeasuring()
        } else {
            model.floorTracker.stop()
        }
    }

    /// `nil` when this step stays on one floor or floor checks are off or not allowed.
    private var floorCheck: FloorCheck? {
        guard let expected = step.floorChange,
              model.settings.floorDetection,
              model.floorTracker.access == .allowed else { return nil }
        return FloorCheck(expected: expected, estimate: model.floorTracker.detector.estimate)
    }

    /// Says a floor check result once. Only hands-free routes move on from it; otherwise the
    /// person still confirms the landmark.
    private func announceFloorCheck(_ check: FloorCheck?) {
        guard let check, let expected = step.floorChange, check != announcedFloorCheck,
              let text = check.spokenText(expected: expected) else { return }
        announcedFloorCheck = check
        if voiceOverOn {
            AccessibilityNotification.Announcement(text).post()
        } else {
            model.speakDirection(text, recordedVoice: recordedVoice)
        }
    }

    @ViewBuilder
    private func floorCheckRow(expected: ExpectedFloorChange) -> some View {
        if let check = floorCheck {
            Label {
                Text(check.displayText(expected: expected))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                // Color is only on the icon; the words carry the meaning.
                switch check {
                case .waiting:
                    Image(systemName: "hourglass")
                case .notYet:
                    Image(systemName: "figure.stairs")
                case .matches:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .wrongDirection, .wrongCount:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .font(.body)
        } else if model.settings.floorDetection, model.floorTracker.isSupported {
            Text("Floor check is off: allow Motion & Fitness for Anchor in Settings.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// With VoiceOver on, moving focus to the instruction makes VoiceOver read it, so we
    /// don't also speak it (that would be two voices at once). Without VoiceOver, the
    /// app's voice reads it if spoken directions are on. The intro and the
    /// step are spoken as separate phrases, matching the recorded clips. When guidance
    /// starts with the obstacle camera on, that is said between the intro and the step.
    private func announceCurrentStep(intro: String? = nil, cameraOn: Bool = false) {
        if voiceOverOn {
            if cameraOn { AccessibilityNotification.Announcement(SpokenPhrases.cameraOn).post() }
            instructionFocused = true
        } else {
            let phrases = [intro, cameraOn ? SpokenPhrases.cameraOn : nil].compactMap { $0 } + step.spokenPhrases
            model.speakDirection(phrases, recordedVoice: recordedVoice)
        }
    }

    // MARK: Sections

    private var currentStepSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(step.instruction)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($instructionFocused)
                .accessibilityAddTraits(.isHeader)
                // One element holds the progress, instruction and cue, so VoiceOver reads
                // the whole step when focus moves here.
                .accessibilityLabel("\(step.progressLabel). \(step.spokenPhrases.joined(separator: " "))")

            if let direction = step.directionCue {
                Label(direction, systemImage: "arrow.triangle.turn.up.right.circle")
                    .font(.body.weight(.semibold))
                    .accessibilityHidden(true)  // already part of the instruction's label
            }

            if let cue = step.arrivalCue {
                Label {
                    Text("Arrival cue: \(cue)")
                } icon: {
                    Image(systemName: "ear")
                }
                .font(.body)
                .accessibilityHidden(true)  // already part of the instruction's label
            }

            if !step.details.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(step.details, id: \.self) { Text($0) }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }

            if let expected = step.floorChange {
                floorCheckRow(expected: expected)
            }

            handsFreeRow
        }
    }

    /// Steps confirm themselves (see `HandsFreeRoute`), so the button only shows at the
    /// end ("Finish"), when a step can't move on by itself (camera off), or when a step is
    /// taking far longer than it should.
    @ViewBuilder
    private var primaryButtonIfNeeded: some View {
        if guidance.isFinished || !stepIsHandsFree || stepOverdue || isRecordingStep {
            primaryButton
        }
    }

    private var primaryButton: some View {
        Button {
            if guidance.isFinished {
                endRoute()
            } else {
                recordCurrentStep()
                guidance.confirmCurrentStep()
            }
        } label: {
            Text(step.confirmLabel ?? "Finish")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityHint(guidance.isFinished ? "Closes guidance." : "Moves to the next step.")
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let next = guidance.next {
                preview(title: "Next", step: next)
            }
            if let previous = guidance.previous {
                preview(title: "Previous", step: previous)
            }
            if !model.settings.spokenDirections {
                Text("Spoken directions are off. Turn them on in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func preview(title: String, step: GuidanceStep) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(step.instruction).font(.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) step: \(step.instruction)")
    }

    private func endRoute() {
        model.speech.stop()
        dismiss()
    }
}
