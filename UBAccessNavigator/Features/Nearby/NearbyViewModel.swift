import AVFoundation
import Foundation
import Observation
import UIKit
#if !targetEnvironment(simulator)
import ARKit
#endif

/// State for the Nearby tab: device support, camera permission, the session lifecycle,
/// the latest depth reading, and alerts.
///
/// Owned by AppModel, so there is exactly one instance for the app's lifetime.
@MainActor
@Observable
final class NearbyViewModel {
    enum State: Equatable {
        case unsupported(String)
        case permissionDenied(restricted: Bool)
        /// Supported and allowed (or not asked yet); camera off.
        case idle
        /// Camera and depth capture running.
        case running
        /// ARKit paused the session (e.g. another app is using the camera).
        case interrupted
        case failed(String)
    }

    /// Where the camera is being used. During route guidance it always warns about things
    /// in the path, speaks warnings when spoken directions are on, and always vibrates.
    enum Context: Equatable {
        case nearbyTab
        case guidance
    }

    private(set) var state: State = .idle
    private(set) var context: Context = .nearbyTab
    /// During guidance, warnings use the same voice as the route's directions, so a route
    /// that isn't fully recorded doesn't mix two voices.
    var alertsUseRecordedVoice = true
    private(set) var latestReading: DepthReading?
    /// What is in the walking path, for "Things in my path" mode.
    private(set) var latestSnapshot: PathSnapshot?
    /// Boxes around what was seen, in camera-view points (from the latest snapshot).
    private(set) var latestBoxes: [ObjectBox] = []
    /// Refreshed by the tick loop, so "too old" readings disappear from the screen even
    /// when no new frames arrive.
    private(set) var now: TimeInterval = ProcessInfo.processInfo.systemUptime

    /// A reading older than this is treated as missing.
    static let maxReadingAge: TimeInterval = 0.6

    private let settings: AppSettings
    private let speech: SpeechService
    private let haptics: HapticsService
    @ObservationIgnored private var alertPolicy = ProximityAlertPolicy(alertDistance: ProximityAlertPolicy.defaultAlertDistance)
    @ObservationIgnored private var pathPolicy = PathAlertPolicy(alertDistance: ProximityAlertPolicy.defaultAlertDistance)
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var resumeWhenActive = false

    #if !targetEnvironment(simulator)
    private let semantic: DepthSemantic?
    private let controller: DepthSessionController
    #endif

    init(settings: AppSettings, speech: SpeechService, haptics: HapticsService) {
        self.settings = settings
        self.speech = speech
        self.haptics = haptics
        #if !targetEnvironment(simulator)
        self.semantic = DepthSemantic.bestSupported()
        self.controller = DepthSessionController()
        #endif
        state = Self.checkSupportAndPermission()
        #if !targetEnvironment(simulator)
        controller.onReading = { [weak self] reading in self?.latestReading = reading }
        controller.onSnapshot = { [weak self] snapshot in self?.latestSnapshot = snapshot }
        controller.onBoxes = { [weak self] boxes in self?.latestBoxes = boxes }
        controller.onEvent = { [weak self] event in self?.handle(event) }
        #endif
    }

    var isSupported: Bool {
        if case .unsupported = state { return false }
        return true
    }

    /// The latest reading, if it is fresh enough to show; otherwise nil.
    var currentReading: DepthReading? {
        guard let reading = latestReading, !reading.isStale(at: now, maxAge: Self.maxReadingAge) else { return nil }
        return reading
    }

    /// The latest path snapshot, if it is fresh enough to show; otherwise nil.
    var currentSnapshot: PathSnapshot? {
        guard let snapshot = latestSnapshot, now - snapshot.time <= Self.maxReadingAge else { return nil }
        return snapshot
    }

    /// Boxes to draw over the camera, or none if the latest snapshot is too old.
    var currentBoxes: [ObjectBox] {
        currentSnapshot == nil ? [] : latestBoxes
    }

    /// The camera view changed size (or the phone rotated): boxes are placed for this view.
    func updateViewport(size: CGSize) {
        #if !targetEnvironment(simulator)
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        controller.viewport.value = CameraViewport(size: size, orientation: scene?.interfaceOrientation ?? .portrait)
        #endif
    }

    /// The warning the path mode would give right now (shown on screen even when audio
    /// and haptic alerts are off), with its distance.
    var currentPathWarning: (alert: PathAlertPolicy.Alert, distance: Double)? {
        guard state == .running, let snapshot = currentSnapshot else { return nil }
        var policy = pathPolicy
        policy.alertDistance = settings.nearbyAlertDistance
        return policy.candidate(for: snapshot)
    }

    /// How far ahead path warnings reach at the current walking speed.
    var currentWarningDistance: Double? {
        guard let snapshot = currentSnapshot else { return nil }
        var policy = pathPolicy
        policy.alertDistance = settings.nearbyAlertDistance
        return policy.warningDistance(for: snapshot.motion)
    }

    // MARK: Support & permission

    private static func checkSupportAndPermission() -> State {
        #if targetEnvironment(simulator)
        return .unsupported("The Simulator has no camera or LiDAR. Run the app on a LiDAR-equipped iPhone to try Nearby. Routes work normally here.")
        #else
        guard DepthSemantic.bestSupported() != nil else {
            return .unsupported("This device has no LiDAR scanner, so depth readings aren't available. Routes work normally.")
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied: return .permissionDenied(restricted: false)
        case .restricted: return .permissionDenied(restricted: true)
        default: return .idle
        }
        #endif
    }

    // MARK: Start / stop

    /// Which kind of warnings apply: the person's choice on the Nearby tab, always path
    /// warnings during guidance.
    var alertMode: AppSettings.NearbyAlertMode {
        context == .guidance ? .path : settings.nearbyAlertMode
    }

    private var speaksAlerts: Bool {
        context == .guidance ? (settings.spokenDirections || settings.nearbyAudioAlerts) : settings.nearbyAudioAlerts
    }

    private var vibratesAlerts: Bool {
        context == .guidance || settings.nearbyHapticAlerts
    }

    /// Called when the person taps Start, or when guidance starts with the camera on.
    /// Asks for camera permission the first time.
    func start(for context: Context = .nearbyTab) async {
        guard isSupported else { return }
        self.context = context
        if context == .nearbyTab { alertsUseRecordedVoice = true }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            beginRunning()
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .video) {
                beginRunning()
            } else {
                state = .permissionDenied(restricted: false)
            }
        case .restricted:
            state = .permissionDenied(restricted: true)
        default:
            state = .permissionDenied(restricted: false)
        }
    }

    private func beginRunning() {
        latestReading = nil
        latestSnapshot = nil
        latestBoxes = []
        alertPolicy.reset()
        pathPolicy.reset()
        haptics.prepare()
        // NearbyView reacts by showing the camera view, which calls sessionReady(_:).
        state = .running
        startTicking()
    }

    func stop() {
        #if !targetEnvironment(simulator)
        controller.stop()
        #endif
        stopTicking()
        latestReading = nil
        latestSnapshot = nil
        latestBoxes = []
        if state == .running || state == .interrupted {
            state = .idle
        }
    }

    #if !targetEnvironment(simulator)
    /// The camera view has created its ARSession: configure and run it.
    func sessionReady(_ session: ARSession) {
        guard let semantic, state == .running else { return }
        controller.start(on: session, semantic: semantic)
    }
    #endif

    // MARK: App lifecycle

    /// The app moved to the background: stop the camera, remember to restart it.
    func suspend() {
        resumeWhenActive = (state == .running || state == .interrupted)
        stop()
    }

    /// The app is active again. Camera permission may have changed in the Settings app.
    func resume() async {
        let fresh = Self.checkSupportAndPermission()
        guard fresh == .idle else {
            stop()
            state = fresh
            resumeWhenActive = false
            return
        }
        if state != .running && state != .interrupted {
            state = .idle
        }
        if resumeWhenActive {
            resumeWhenActive = false
            await start(for: context)
        }
    }

    // MARK: Session events

    #if !targetEnvironment(simulator)
    private func handle(_ event: DepthSessionEvent) {
        switch event {
        case .interrupted:
            if state == .running { state = .interrupted }
            latestReading = nil
            latestSnapshot = nil
            pathPolicy.reset()
        case .interruptionEnded:
            if state == .interrupted { state = .running }
        case .cameraAccessDenied:
            stop()
            state = .permissionDenied(restricted: false)
        case .failed(let message):
            stop()
            state = .failed(message)
        }
    }
    #endif

    // MARK: Tick loop: staleness and alerts

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self else { return }
                self.tick()
            }
        }
    }

    private func stopTicking() {
        tickTask?.cancel()
        tickTask = nil
    }

    private func tick() {
        now = ProcessInfo.processInfo.systemUptime
        guard state == .running else { return }
        alertPolicy.alertDistance = settings.nearbyAlertDistance
        pathPolicy.alertDistance = settings.nearbyAlertDistance
        // The center reading also tells both modes when depth readings stop working.
        if let event = alertPolicy.update(reading: latestReading, now: now) {
            switch (alertMode, event) {
            case (.path, .near): break  // path mode decides for itself what is worth saying
            default: deliver(event)
            }
        }
        if alertMode == .path, let snapshot = currentSnapshot,
           let alert = pathPolicy.update(snapshot, now: now) {
            deliver(alert)
        }
    }

    private func deliver(_ alert: PathAlertPolicy.Alert) {
        // Three different vibrations, so the feel alone says how urgent it is:
        // a warning buzz to stop, a strong tap for something ahead, a light tap for someone
        // passing by.
        if vibratesAlerts {
            switch alert {
            case .hazard(let hazard):
                if PathAlertPolicy.spokenDistance(hazard.distance) == nil { haptics.warning() } else { haptics.proximityAlert() }
            case .person(.headOn):
                haptics.warning()
            case .person(.passing):
                haptics.gentleAlert()
            case .person:
                haptics.proximityAlert()
            }
        }
        if speaksAlerts { speech.speak([SpokenPhrases.pathAlert(alert)], recordedVoice: alertsUseRecordedVoice) }
    }

    private func deliver(_ event: ProximityAlertPolicy.Event) {
        switch event {
        case .near(let distance):
            // Within the back-up distance the stronger warning haptic plays, and the
            // spoken warning adds "Back up."
            if vibratesAlerts {
                if ProximityAlertPolicy.needsBackUp(distance) { haptics.warning() } else { haptics.proximityAlert() }
            }
            if speaksAlerts { speech.speak([SpokenPhrases.proximityWarning(atMeters: distance)], recordedVoice: alertsUseRecordedVoice) }
        case .readingsUnreliable:
            if vibratesAlerts { haptics.warning() }
            if speaksAlerts { speech.speak([SpokenPhrases.depthReadingsUnavailable], recordedVoice: alertsUseRecordedVoice) }
        case .readingsRestored:
            if speaksAlerts { speech.speak([SpokenPhrases.depthReadingsRestored], recordedVoice: alertsUseRecordedVoice) }
        }
    }
}
