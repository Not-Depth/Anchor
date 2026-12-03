import SwiftUI

@main
struct UBAccessNavigatorApp: App {
    @State private var model = AppModel()
    /// The logo animation plays once each time the app is launched (not when it comes
    /// back from the background).
    @State private var showingLaunch = true

    init() {
        AppFonts.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView(launchFinished: !showingLaunch)
                    .environment(model)
                if showingLaunch {
                    LaunchAnimationView { showingLaunch = false }
                        .transition(.identity)
                        .zIndex(1)
                }
            }
        }
    }
}

struct RootView: View {
    /// The first-launch floor screen waits until the logo animation has finished.
    var launchFinished = true

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingFloorIntro = false

    // Written out because the private properties above would make the automatic one private.
    init(launchFinished: Bool = true) {
        self.launchFinished = launchFinished
    }

    var body: some View {
        TabView {
            RoutesView()
                .tabItem { Label("Routes", systemImage: "map") }

            NearbyView()
                .tabItem { Label("Nearby", systemImage: "dot.radiowaves.forward") }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .onAppear {
            if launchFinished { offerFloorIntro() }
        }
        .onChange(of: launchFinished) { _, finished in
            if finished { offerFloorIntro() }
        }
        .onChange(of: scenePhase) { _, phase in
            // The person may have changed the permission in iPhone Settings.
            if phase == .active { model.floorTracker.refreshAccess() }
        }
        .sheet(isPresented: $showingFloorIntro) {
            FloorIntroView()
                .environment(model)
        }
    }

    /// First launch only, and only on iPhones with a barometer whose Motion & Fitness
    /// permission hasn't been answered yet.
    private func offerFloorIntro() {
        model.floorTracker.refreshAccess()
        showingFloorIntro = !model.settings.hasSeenFloorIntro && model.floorTracker.access == .notAsked
    }
}
