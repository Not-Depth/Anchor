import SwiftUI
import UIKit

/// Nearby tab: experimental LiDAR depth readings from the center of the camera view.
struct NearbyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    /// Size of the depth reading, scaled with the person's text size.
    @ScaledMetric(relativeTo: .largeTitle) private var readingSize: CGFloat = 56

    private var vm: NearbyViewModel { model.nearby }

    /// While depth sensing runs, the camera fills the whole screen, like a camera app.
    private var cameraActive: Bool { vm.state == .running || vm.state == .interrupted }

    var body: some View {
        NavigationStack {
            Group {
                if cameraActive {
                    cameraScreen
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            experimentalNotice
                            content
                        }
                        .padding()
                    }
                    .navigationTitle("Nearby")
                }
            }
            .toolbar(cameraActive ? .hidden : .automatic, for: .navigationBar)
            .toolbar(cameraActive ? .hidden : .automatic, for: .tabBar)
        }
        // Never leave the camera on when the person switches tabs.
        .onDisappear { vm.stop() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: vm.suspend()
            case .active: Task { await vm.resume() }
            default: break
            }
        }
    }

    // MARK: Content per state

    @ViewBuilder
    private var content: some View {
        switch vm.state {
        case .unsupported(let message):
            messageCard(title: "Not available on this device", message: message, systemImage: "sensor")

        case .permissionDenied(let restricted):
            messageCard(
                title: "Camera access is off",
                message: restricted
                    ? "Camera access is restricted on this device (for example by Screen Time), so Nearby can't run. Routes work normally."
                    : "Nearby needs the camera to read LiDAR depth. You can allow camera access for Anchor in the Settings app. Routes work without it.",
                systemImage: "camera.badge.ellipsis"
            )
            if !restricted {
                largeButton("Open Settings app", systemImage: "gear") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }

        case .idle:
            Text("Point the back camera in the direction you're facing. The app reports how far away surfaces are in the center of the view.")
            alertSummary
            largeButton("Start depth sensing", systemImage: "play.fill") {
                Task { await vm.start() }
            }

        case .running, .interrupted:
            // Shown full screen by `cameraScreen` instead.
            EmptyView()

        case .failed(let message):
            messageCard(title: "Depth sensing stopped", message: message, systemImage: "exclamationmark.triangle")
            largeButton("Try again", systemImage: "arrow.clockwise") {
                Task { await vm.start() }
            }
        }
    }

    // MARK: Pieces

    private var experimentalNotice: some View {
        Label {
            Text("Experimental. Readings are approximate and do not identify objects. They can miss glass, thin poles, overhangs and drop-offs. Keep using your usual mobility aids.")
                .font(.subheadline)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Full-screen camera

    private var cameraScreen: some View {
        ZStack {
            cameraFeed
                .ignoresSafeArea()

            targetBox
                .ignoresSafeArea()

            VStack(spacing: 12) {
                topBar
                Spacer(minLength: 0)
                if vm.state == .interrupted {
                    Text("Camera paused by the system")
                        .font(.headline)
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    Spacer(minLength: 0)
                }
                if let proximity {
                    warningBanner(distance: proximity.distance, backUp: proximity.backUp)
                }
                readingCard
                stopButton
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
        #if targetEnvironment(simulator)
        Color.black
        #else
        DepthCameraView { session in vm.sessionReady(session) }
            // The image carries no information beyond the reading and warnings on top of it.
            .accessibilityHidden(true)
        #endif
    }

    /// Marks the analyzed region: about the center 30% of the view. It turns orange inside
    /// the alert distance and red when it's time to back up; the banner says so in words.
    private var targetBox: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height) * 0.3
            RoundedRectangle(cornerRadius: 18)
                .stroke(targetColor, lineWidth: 4)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.5), radius: 3)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var targetColor: Color {
        guard let proximity else { return .white }
        return proximity.backUp ? .red : .orange
    }

    private var topBar: some View {
        HStack {
            Label("Experimental", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            Spacer()
        }
    }

    /// The nearest reading inside the alert distance, if any. Shown even when audio and
    /// haptic alerts are off, for people who can see the screen.
    private var proximity: (distance: Double, backUp: Bool)? {
        guard vm.state == .running,
              let reading = vm.currentReading,
              case .measured(let distance) = reading.status,
              distance <= model.settings.nearbyAlertDistance else { return nil }
        return (distance, ProximityAlertPolicy.needsBackUp(distance))
    }

    private func warningBanner(distance: Double, backUp: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: backUp ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text("Warning: object \(String(format: "%.1f", DistanceText.depthTenths(distance))) m away")
                    .font(.headline)
                if backUp {
                    Text("Back up")
                        .font(.title.weight(.heavy))
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.black)
        .padding(16)
        .background(backUp ? Color.red : Color.orange, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    private var readingCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Nearest surface, center of view")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(readingText.visual)
                .font(.system(size: readingSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(readingText.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            alertSummary
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nearest surface, center of view")
        .accessibilityValue("\(readingText.spoken). \(readingText.detail)")
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// A camera-style round button where the shutter would be.
    private var stopButton: some View {
        Button {
            vm.stop()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.6), lineWidth: 4)
                        .frame(width: 84, height: 84)
                    Circle()
                        .fill(.white)
                        .frame(width: 70, height: 70)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.red)
                        .frame(width: 26, height: 26)
                }
                Text("Stop")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop depth sensing")
    }

    /// Text for the reading card, in visual and spoken form.
    private var readingText: (visual: String, spoken: String, detail: String) {
        if vm.state == .interrupted {
            return ("—", "No reading", "The camera is paused. Readings resume when the system releases it.")
        }
        guard let reading = vm.currentReading else {
            return ("—", "No current reading", "Waiting for depth data.")
        }
        switch reading.status {
        case .measured(let distance) where distance > 4.5:
            return ("> 4.5 m", "More than 4.5 meters", "Nothing close detected in the center of the view.")
        case .measured(let distance):
            return (DistanceText.depth(distance), "About \(DistanceText.spokenDepth(distance))",
                    "Depth quality: \(Int(reading.usableFraction * 100))% of points usable.")
        case .insufficientData:
            return ("—", "No reliable reading",
                    "Too few confident depth points (\(Int(reading.usableFraction * 100))% usable). Try pointing at surfaces within a few meters.")
        }
    }

    private var alertSummary: some View {
        let settings = model.settings
        let text: String
        if settings.anyNearbyAlertsEnabled {
            var kinds: [String] = []
            if settings.nearbyAudioAlerts { kinds.append("audio") }
            if settings.nearbyHapticAlerts { kinds.append("haptic") }
            text = "Alerts on (\(kinds.joined(separator: " and "))) for surfaces closer than \(String(format: "%.2g", settings.nearbyAlertDistance)) m. Change in Settings."
        } else {
            text = "Alerts are off. Turn on audio or haptic alerts in Settings."
        }
        return Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func messageCard(title: String, message: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.title3.weight(.semibold))
            Text(message)
        }
        .accessibilityElement(children: .combine)
    }

    private func largeButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
    }
}
