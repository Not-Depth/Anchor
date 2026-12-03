import SwiftUI

/// Shown when the app opens: the Anchor logo draws itself, the signal arcs pulse out, and
/// the name fades in. Then it fades away to reveal the app. About 2.5 seconds.
///
/// - Tap anywhere to skip.
/// - With Reduce Motion or VoiceOver on, the finished logo shows for a moment instead, so
///   nobody waits through an animation they can't see or don't want.
/// - A light tap of haptic feedback marks the moment the app is ready.
struct LaunchAnimationView: View {
    /// Called when the animation has finished and faded out.
    let onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn

    @State private var ring: CGFloat = 0
    @State private var shank: CGFloat = 0
    @State private var crown: CGFloat = 0
    @State private var flukes: CGFloat = 0
    @State private var arrow: CGFloat = 0
    @State private var innerSignal: CGFloat = 0
    @State private var outerSignal: CGFloat = 0
    @State private var pulse = false
    @State private var showTitle = false
    @State private var ready = false
    @State private var leaving = false
    @State private var finished = false

    // Written out because the private properties above would make the automatic one private.
    init(onFinished: @escaping () -> Void) {
        self.onFinished = onFinished
    }

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            VStack(spacing: 28) {
                ZStack {
                    // A soft ring of cyan that spreads out once the signal arcs are drawn.
                    Circle()
                        .stroke(AnchorBrand.cyan.opacity(pulse ? 0 : 0.35), lineWidth: 6)
                        .scaleEffect(pulse ? 1.6 : 0.6)
                    AnchorLogo(ring: ring, shank: shank, crown: crown, flukes: flukes, arrow: arrow,
                               innerSignal: innerSignal, outerSignal: outerSignal)
                }
                .frame(width: 200, height: 200)

                VStack(spacing: 6) {
                    Text("Anchor")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundStyle(AnchorBrand.navy)
                    Text("Campus navigation you can hear")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                .opacity(showTitle ? 1 : 0)
                .offset(y: showTitle ? 0 : 12)
            }
            .scaleEffect(leaving ? 1.08 : 1)
        }
        .opacity(leaving ? 0 : 1)
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Anchor")
        .accessibilityHint("Opening the app.")
        .sensoryFeedback(.impact(weight: .light), trigger: ready)
        .task { await play() }
    }

    private func play() async {
        if reduceMotion || voiceOverOn {
            ring = 1; shank = 1; crown = 1; flukes = 1; arrow = 1; innerSignal = 1; outerSignal = 1
            showTitle = true
            ready = true
            await pause(0.8)
            finish()
            return
        }

        withAnimation(.easeInOut(duration: 0.5)) { ring = 1 }
        await pause(0.3)
        withAnimation(.easeOut(duration: 0.35)) { shank = 1 }
        await pause(0.3)
        withAnimation(.easeInOut(duration: 0.5)) { crown = 1 }
        await pause(0.4)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { flukes = 1 }
        await pause(0.15)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { arrow = 1 }
        await pause(0.25)
        withAnimation(.easeOut(duration: 0.3)) { innerSignal = 1 }
        await pause(0.15)
        withAnimation(.easeOut(duration: 0.35)) { outerSignal = 1 }
        await pause(0.3)
        ready = true
        withAnimation(.easeOut(duration: 0.9)) { pulse = true }
        withAnimation(.easeOut(duration: 0.45)) { showTitle = true }
        await pause(0.85)
        finish()
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Fades out (once), then hands over to the app.
    private func finish() {
        guard !finished else { return }
        finished = true
        withAnimation(.easeIn(duration: 0.35)) { leaving = true }
        Task {
            try? await Task.sleep(for: .seconds(0.35))
            onFinished()
        }
    }
}
