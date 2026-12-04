import AVFoundation
import Foundation
import Observation
import Speech

/// Listens to the microphone and turns what the person says into text, for choosing a
/// route by voice on the Routes tab. Nothing to switch on: it starts when asked (when the
/// Routes tab shows) and keeps listening until stopped.
///
/// - Uses on-device recognition when the iPhone supports it, so nothing leaves the phone.
/// - A sentence ends after a short pause; `onSentence` gets it, then listening resumes.
/// - Call `pause()` before the app speaks (so it doesn't hear itself) and `resume()` after.
@MainActor
@Observable
final class VoiceCommandService {
    enum Status: Equatable {
        case off
        case askingPermission
        /// Microphone or speech recognition not allowed.
        case denied
        /// No speech recognizer for this language, or it isn't available right now.
        case unavailable
        case listening
        /// Stopped for a moment while Anchor speaks.
        case paused
    }

    private(set) var status: Status = .off
    /// What it is hearing right now (cleared after each sentence).
    private(set) var hearing = ""
    /// The last full sentence it heard.
    private(set) var lastSentence = ""

    /// Gets each sentence heard. Set by the screen that listens.
    @ObservationIgnored var onSentence: ((String) -> Void)?
    /// Words to listen out for (place names), which helps recognition.
    @ObservationIgnored var contextualStrings: [String] = []

    /// A pause this long after speech ends a sentence.
    private static let sentencePause: Duration = .milliseconds(1300)

    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var sentenceTimer: Task<Void, Never>?
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    /// Increases with every recognition task, so late callbacks from an old one are ignored.
    @ObservationIgnored private var generation = 0
    /// True between start() and stop(), including while paused.
    @ObservationIgnored private var wanted = false

    // MARK: Control

    /// Asks for permission the first time, then starts listening.
    func start() {
        guard !wanted else { return }
        wanted = true
        Task {
            guard await authorize() else {
                status = .denied
                return
            }
            await begin()
        }
    }

    func stop() {
        wanted = false
        restartTask?.cancel()
        end()
        status = .off
        hearing = ""
    }

    /// Stops listening while the app speaks.
    func pause() {
        guard wanted else { return }
        restartTask?.cancel()
        end()
        status = .paused
    }

    /// Listens again after `pause()`.
    func resume() {
        guard wanted, status == .paused else { return }
        Task { await begin() }
    }

    // MARK: Permission

    private func authorize() async -> Bool {
        status = .askingPermission
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    // MARK: Listening

    private func begin() async {
        guard wanted, task == nil else { return }
        guard let recognizer, recognizer.isAvailable else {
            status = .unavailable
            scheduleRestart(after: .seconds(3))
            return
        }

        // On the app's one audio queue, after any speech has released the session.
        let configured = await withCheckedContinuation { continuation in
            SpeechService.audioQueue.async {
                continuation.resume(returning: Self.activateRecordingSession())
            }
        }
        guard wanted, task == nil, configured else {
            if wanted { scheduleRestart(after: .seconds(1)) }
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .search
        request.contextualStrings = contextualStrings
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            scheduleRestart(after: .seconds(1))
            return
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            scheduleRestart(after: .seconds(1))
            return
        }

        generation += 1
        let current = generation
        self.request = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in self?.received(text, isFinal: isFinal, failed: failed, generation: current) }
        }
        status = .listening
    }

    private func received(_ text: String?, isFinal: Bool, failed: Bool, generation: Int) {
        guard generation == self.generation, task != nil else { return }
        if let text, !text.isEmpty {
            hearing = text
            // A sentence ends with a short pause.
            sentenceTimer?.cancel()
            sentenceTimer = Task { [weak self] in
                try? await Task.sleep(for: Self.sentencePause)
                guard !Task.isCancelled else { return }
                self?.finishSentence()
            }
        }
        if isFinal {
            finishSentence()
        } else if failed {
            // Often just "no speech heard" after a while: start a fresh recognition.
            end()
            scheduleRestart(after: .milliseconds(300))
        }
    }

    private func finishSentence() {
        let sentence = hearing
        end()
        hearing = ""
        guard wanted else { return }
        if !sentence.isEmpty {
            lastSentence = sentence
            onSentence?(sentence)
        }
        // The handler may have paused to speak; otherwise keep listening.
        if wanted, status != .paused {
            scheduleRestart(after: .milliseconds(200))
        }
    }

    private func scheduleRestart(after delay: Duration) {
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.wanted, self.status != .paused else { return }
            await self.begin()
        }
    }

    private func end() {
        sentenceTimer?.cancel()
        sentenceTimer = nil
        generation += 1
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
    }

    // MARK: Audio session (runs on SpeechService.audioQueue)

    nonisolated private static func activateRecordingSession() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            // Speaker, not the earpiece, so Anchor's replies stay loud between sentences.
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth, .duckOthers])
            try session.setActive(true)
            return true
        } catch {
            print("VoiceCommandService: could not set up the microphone: \(error)")
            return false
        }
    }
}
