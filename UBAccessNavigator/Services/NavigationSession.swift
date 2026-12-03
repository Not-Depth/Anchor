import CoreLocation
import Foundation
import Observation

/// Runs outdoor guidance: reads positions from GPS (or the demo walk), smooths them with
/// `LocationTracker`, passes them to `OutdoorNavigator` and speaks what it says.
///
/// States: idle → locating → navigating ⇄ rerouting → arrived.
@MainActor
@Observable
final class NavigationSession {
    enum Phase: Equatable {
        case idle
        case locating
        case navigating
        case rerouting
        case arrived
        case indoors
    }

    let tracker = LocationTracker()
    private(set) var phase: Phase = .idle
    /// The last instruction, shown large on screen and read by "Repeat".
    private(set) var instruction: String?
    /// Meters left to the entrance, while navigating.
    private(set) var remaining: Double?
    /// Where guidance is taking you, once chosen.
    private(set) var destination: CampusGraph.Destination?
    /// True while positions come from the scripted demo walk instead of GPS.
    private(set) var usingDemoWalk = false
    /// Said when guidance starts, before "Finding your position."
    var openingNote: String?
    /// Said right after "You've arrived at …", e.g. how to continue inside.
    var arrivalFollowUp: String?
    /// Said right after "You're at Davis Hall. Outdoor directions are paused."
    var indoorsFollowUp: String? = "For directions inside, end guidance and choose the landmark you're at as your starting point."

    /// The compass, for clock-face directions. Off during the demo walk, where the phone's
    /// real direction has nothing to do with the simulated one.
    @ObservationIgnored private var compass: HeadingProvider?
    @ObservationIgnored private var navigator: OutdoorNavigator?
    @ObservationIgnored private var limiter = SpeechRepeatLimiter()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let speak: @MainActor (String) -> Void
    @ObservationIgnored private let started = Date()

    /// `speak` says a sentence out loud (the app passes its speech service).
    init(speak: @escaping @MainActor (String) -> Void) {
        self.speak = speak
    }

    private var now: TimeInterval { Date().timeIntervalSince(started) }

    /// Starts guiding to the best of `candidates` (see `OutdoorNavigator`).
    func start(graph: CampusGraph = .davisDemo,
               candidates: [CampusGraph.Destination],
               extraCost: [String: Double] = [:],
               provider: LocationProviding,
               isDemo: Bool = false) {
        stop()
        usingDemoWalk = isDemo
        tracker.reset()
        var navigator = OutdoorNavigator(graph: graph, candidates: candidates, extraCost: extraCost)
        var opening = navigator.start(now: now)
        if let openingNote { opening.insert(openingNote, at: 0) }
        // Never let a scripted walk pass for real GPS.
        if isDemo { opening.insert("Demo walk, not real GPS.", at: 0) }
        say(opening)
        self.navigator = navigator
        sync()
        if !isDemo {
            let compass = HeadingProvider()
            compass.start()
            self.compass = compass
        }

        task = Task { [weak self] in
            for await location in provider.locations() {
                guard let self, !Task.isCancelled else { return }
                self.handle(location)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        compass?.stop()
        compass = nil
        navigator = nil
        phase = .idle
    }

    /// Says the last instruction again (the person asked, so the repeat limit doesn't apply).
    /// With the compass on, it also says which way the path is.
    func repeatInstruction() {
        guard let instruction else { return }
        var sentences = [instruction]
        if var navigator, let position = tracker.localPosition {
            navigator.heading = compass?.heading
            if let clock = navigator.clockDirection(from: position) { sentences.append(clock) }
        }
        speak(sentences.joined(separator: " "))
    }

    private func handle(_ location: CLLocation) {
        guard var navigator else { return }
        let kept = tracker.add(location)
        // A reading too vague to use only matters while there's no position at all.
        guard kept || tracker.localPosition == nil else { return }
        navigator.heading = compass?.heading
        var sentences = navigator.update(position: tracker.localPosition, now: now)
        if navigator.state == .arrived, phase != .arrived, let arrivalFollowUp {
            sentences.append(arrivalFollowUp)
        }
        if navigator.state == .indoors, phase != .indoors, let indoorsFollowUp {
            sentences.append(indoorsFollowUp)
        }
        say(sentences)
        self.navigator = navigator
        sync()
        if phase == .arrived {
            task?.cancel()
            task = nil
        }
    }

    private func say(_ sentences: [String]) {
        let fresh = sentences.filter { limiter.allow($0, now: now) }
        guard !fresh.isEmpty else { return }
        speak(fresh.joined(separator: " "))
    }

    private func sync() {
        guard let navigator else { return }
        switch navigator.state {
        case .locating: phase = .locating
        case .navigating: phase = .navigating
        case .rerouting: phase = .rerouting
        case .arrived: phase = .arrived
        case .indoors: phase = .indoors
        }
        instruction = navigator.lastInstruction
        remaining = navigator.remaining
        destination = navigator.destination
    }
}
