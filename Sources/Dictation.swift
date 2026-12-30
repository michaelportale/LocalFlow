import AVFoundation
import Speech
import ApplicationServices

/// Everything a recording needs from this Mac. Tests replace it to drive `Dictation` without a microphone or model.
@MainActor
struct DictationEnvironment {
    var microphoneAllowed: () -> Bool = { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    var usesParakeet: () -> Bool = { RecognizerChoice.current == .parakeet }
    var parakeetInstalled: () -> Bool = { ParakeetEngine.isInstalled }
    var prepareParakeet: () async -> Void = { await ParakeetEngine.shared.prepare() }
    var transcribe: ([Float]) async throws -> String = { try await ParakeetEngine.shared.transcribe($0) }
    var makeMicrophone: () -> any Microphone = { EngineMicrophone() }
    /// False behind the lock screen and while another user is on screen.
    var sessionIsAvailable: () -> Bool = {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool != true && session[kCGSessionOnConsoleKey as String] as? Bool != false
    }
    var finishLimit: TimeInterval = 8
    /// Nobody is holding a key during a retry, and the model may still be loading, so it gets longer.
    var retryLimit: TimeInterval = 60
}

@MainActor
final class Dictation {
    private(set) var session = DictationSession()
    var onChange: (() -> Void)?
    var onComplete: ((DeliveredTranscript) -> Void)?
    /// The microphone changed, so the recording is about to finish without a key release.
    var willFinishEarly: (() -> Void)?
    let finisher = TranscriptFinisher()
    private(set) var releasedAt: ContinuousClock.Instant?
    private(set) var message = "Click Set up to prepare local dictation."
    private let environment: DictationEnvironment
    private var microphone: (any Microphone)?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var worker: Task<Void, Never>?
    private var results: Task<Void, Error>?
    private var deadline: Timer?
    private var limit: Timer?
    private var conversion: AudioConversion?
    /// This recording's 16 kHz audio. Parakeet reads it after release; for Apple, which streams through `input`, it is the retry copy.
    private var recording: SampleBuffer?
    /// Audio of the last recording that ended without a transcript. Memory only.
    private var keptRecording: [Float]?
    private var isRetrying = false
    /// The microphone changed during this recording, so it holds only what came before.
    private(set) var microphoneChanged = false
    private var microphoneStarted = false
    private static let awayMessage = "Stopped because this Mac locked or slept."
    private static let shortestKept = 8_000 // Half a second: below this it is a stray tap.
    private var audioSink: ((AVAudioPCMBuffer) -> Bool)?
    /// Opt-in evaluation archive: keep this recording's 16 kHz audio until the app has saved it.
    var keepsAudio: () -> Bool = { false }
    private(set) var lastAudio: [Float]?
    private(set) var lastRecognitionMs: Double?
    private var usesParakeet: Bool { environment.usesParakeet() }
    private var setupInProgress = false
    private(set) var modelIsReady = false
    private(set) var modelStatusMessage = "Checking…"
    private var statusRequest = 0
    private let preparation = SpeechPreparation()
    private var isSuspended = false
    private var isAsleep = false
    var microphoneIsOn: Bool { microphone?.isRunning == true }
    var canRetry: Bool { keptRecording != nil }

    init(environment: DictationEnvironment? = nil) { self.environment = environment ?? DictationEnvironment() }


    static func makeTranscriber() async throws -> DictationTranscriber {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw LocalFlowError.message("Apple's on-device transcriber is unavailable for US English on this Mac.")
        }
        // Asset status is reservation-specific even when model files are already on this Mac.
        let installed = await DictationTranscriber.installedLocales
        if installed.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
            try await AssetInventory.reserve(locale: locale)
        }
        return DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults], attributeOptions: [])
    }

    static func applyVocabulary(to analyzer: SpeechAnalyzer) async throws {
        let terms = try PersonalVocabulary.load()
        let context = AnalysisContext()
        context.contextualStrings[.general] = terms
        try await analyzer.setContext(context)
    }

    func refreshStatus() {
        guard session.phase == .idle, !setupInProgress, !isSuspended else { return }
        statusRequest += 1
        let request = statusRequest
        Task {
            do {
                let parakeet = usesParakeet
                let installed: Bool
                if parakeet {
                    installed = ParakeetEngine.isInstalled
                } else {
                    let transcriber = try await Self.makeTranscriber()
                    installed = await AssetInventory.status(forModules: [transcriber]) == .installed
                }
                guard session.phase == .idle, !setupInProgress, !isSuspended, request == statusRequest else { return }
                modelIsReady = installed
                modelStatusMessage = installed ? (parakeet ? "Parakeet v2 ready" : "Ready") : (parakeet ? "Parakeet download required" : "Download required")
                // Keep exactly one recognizer warm; neither opens the microphone.
                if installed && parakeet {
                    preparation.discard()
                    Task { await ParakeetEngine.shared.prepare() }
                } else if installed {
                    preparation.warm()
                }
                let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                message = "Local model: \(installed ? "ready" : "download required") · Microphone: \(mic ? "allowed" : "setup required")\nAutomatic insertion: \(AXIsProcessTrusted() ? "allowed" : "Accessibility setup required")"
                onChange?()
            } catch {
                guard session.phase == .idle, !setupInProgress, request == statusRequest else { return }
                modelIsReady = false
                modelStatusMessage = error.localizedDescription
                show(error.localizedDescription)
            }
        }
    }

    // Called only by the explicit model download button, never at launch or record.
    func downloadModel() {
        guard session.phase == .idle, !setupInProgress else { return }
        setupInProgress = true
        modelStatusMessage = "Preparing download…"
        show("Preparing Apple's model download…")
        Task {
            defer { setupInProgress = false }
            do {
                let transcriber = try await Self.makeTranscriber()
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    modelStatusMessage = "Downloading… keep LocalFlow open"
                    show("Downloading Apple's local model. Size is managed by macOS; this may take several minutes…")
                    try await request.downloadAndInstall()
                }
                modelIsReady = await AssetInventory.status(forModules: [transcriber]) == .installed
                modelStatusMessage = modelIsReady ? "Ready" : "Installation incomplete. Try again"
                if modelIsReady && !isSuspended { preparation.warm() }
                show(modelIsReady ? "Local model ready. Hold Right Option in a text field to dictate." : "Model installation did not finish. Try Download model again.")
            } catch {
                modelStatusMessage = "Download failed: \(error.localizedDescription)"
                show(modelStatusMessage)
            }
        }
    }

    func start() {
        guard isAvailable() else { show("Unlock this Mac before starting dictation."); return }
        guard !setupInProgress else { show("Wait for model setup to finish."); return }
        guard environment.microphoneAllowed() else {
            show("Microphone permission is needed. Open LocalFlow → Setup → Allow.")
            return
        }
        guard let id = session.start() else { return }
        isRetrying = false
        microphoneChanged = false
        microphoneStarted = false
        let parakeet = usesParakeet
        eventLog.log("start backend=\(parakeet ? "parakeet" : "apple", privacy: .public)")
        show("Preparing local speech engine…")
        worker = Task {
            do {
                let format: AVAudioFormat
                var startAnalyzer: (() async throws -> Void)?
                let recording = SampleBuffer()
                self.recording = recording
                if parakeet {
                    guard environment.parakeetInstalled() else {
                        throw LocalFlowError.message("The Parakeet model is not downloaded. Open LocalFlow → Setup, or choose Apple Dictation. Nothing was recorded.")
                    }
                    // If the model is not warm yet (just after launch), load it while the user speaks.
                    Task { await environment.prepareParakeet() }
                    format = SampleBuffer.format
                    audioSink = { recording.append($0) }
                } else {
                    let prepared = try await preparation.take()
                    guard !Task.isCancelled, session.id == id, session.phase == .recording else {
                        await prepared.analyzer.cancelAndFinishNow()
                        return
                    }
                    let transcriber = prepared.transcriber
                    let analyzer = prepared.analyzer
                    format = prepared.format
                    self.analyzer = analyzer
                    let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(100))
                    input = continuation
                    audioSink = { converted in
                        if case .dropped = continuation.yield(AnalyzerInput(buffer: converted)) { return false }
                        return true
                    }
                    results = Task {
                        var committed = ""
                        do {
                            for try await result in transcriber.results {
                                try Task.checkCancellation()
                                guard self.session.id == id else { return }
                                let phrase = String(result.text.characters)
                                if result.isFinal { committed += phrase }
                                let current = result.isFinal ? committed : committed + phrase
                                if self.session.update(id: id, text: current) { self.onChange?() }
                            }
                        } catch {
                            self.fail(id, "Recognition failed: \(error.localizedDescription).")
                            throw error
                        }
                    }
                    startAnalyzer = { try await analyzer.start(inputSequence: stream) }
                }
                modelIsReady = true
                modelStatusMessage = parakeet ? "Parakeet v2 ready" : "Ready"

                let microphone = environment.makeMicrophone()
                let natural = try microphone.open()
                let converter = try AudioConversion(from: natural, to: format)
                conversion = converter
                self.microphone = microphone
                let sink = audioSink!
                // Apple's analyzer has its own format, so the copy kept for a retry is converted separately.
                let copy = parakeet ? nil : try AudioConversion(from: natural, to: SampleBuffer.format)
                try await startAnalyzer?()
                try Task.checkCancellation()
                guard session.id == id, session.phase == .recording else { return }
                try microphone.start(onBuffer: { [weak self] buffer in
                    do {
                        if let copy { recording.append(try copy.convert(buffer)) }
                        let converted = try converter.convert(buffer)
                        guard converted.frameLength > 0 else { return }
                        if !sink(converted) {
                            Task { @MainActor in self?.fail(id, "Speech engine fell behind; recording stopped.") }
                        }
                    } catch {
                        let detail = error.localizedDescription
                        Task { @MainActor in self?.fail(id, "Audio error: \(detail)") }
                    }
                }, onConfigurationChange: { [weak self] in
                    guard let self, self.session.id == id, self.session.phase == .recording else { return }
                    eventLog.log("microphone changed; finishing early")
                    self.microphoneChanged = true
                    self.willFinishEarly?()
                    self.stop()
                })
                microphoneStarted = true
                limit = Timer(timeInterval: 120, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stop() }
                }
                if let limit { RunLoop.main.add(limit, forMode: .common) }
                show("Listening locally… \(DictationShortcut.label) to finish · Cancel to discard insertion")
            } catch {
                if session.id == id { fail(id, "Dictation stopped: \(error.localizedDescription)") }
            }
        }
    }

    func stop() {
        guard let id = session.stop() else { return }
        eventLog.log("stop")
        let released = ContinuousClock.now
        releasedAt = released
        lastAudio = nil
        // Not `isRunning`: macOS has already stopped the engine when the microphone changes.
        guard microphoneStarted, let recording else {
            fail(id, "Stopped before the microphone started. Try again when ready.")
            return
        }
        do {
            try stopAudio(flush: true)
        } catch {
            fail(id, "Audio finalization failed: \(error.localizedDescription). Nothing inserted.")
            return
        }
        show("Finishing local transcript…")
        let samples = recording.contents()
        if let analyzer {
            finish(id, samples: samples, within: environment.finishLimit, backend: "apple") { [self] in
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                try await results?.value
                return session.text
            }
        } else {
            finish(id, samples: samples, within: environment.finishLimit, backend: "parakeet") { [self] in
                try await environment.transcribe(samples)
            }
        }
    }

    /// Transcribes the kept recording again with the current recognizer. The app shows the result instead of pasting it,
    /// because the field it was meant for may be long gone.
    func retry() {
        guard let samples = keptRecording, session.phase == .idle else { return }
        guard isAvailable() else { show("Unlock this Mac before starting dictation."); return }
        guard !setupInProgress else { show("Wait for model setup to finish."); return }
        guard session.start() != nil, let id = session.stop() else { return }
        eventLog.log("retry")
        isRetrying = true
        microphoneChanged = false
        releasedAt = .now
        lastAudio = nil
        show("Transcribing your kept recording…")
        let parakeet = usesParakeet
        finish(id, samples: samples, within: environment.retryLimit, backend: parakeet ? "parakeet" : "apple") { [self] in
            parakeet ? try await environment.transcribe(samples) : try await preparation.transcribe(samples)
        }
    }

    private func finish(_ id: UUID, samples: [Float], within limit: TimeInterval, backend: String, recognize: @escaping () async throws -> String) {
        let released = releasedAt ?? .now
        let deadline = Timer(timeInterval: limit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fail(id, "Final result timed out. Nothing was inserted.") }
        }
        self.deadline = deadline
        RunLoop.main.add(deadline, forMode: .common)
        worker = Task {
            do {
                let recognized = try await recognize()
                guard session.id == id else { return }
                _ = session.update(id: id, text: recognized)
                if keepsAudio() { lastAudio = samples }
                let recognitionMs = TranscriptFinisher.milliseconds(released.duration(to: .now))
                lastRecognitionMs = recognitionMs
                timingLog.log("audio_s=\(Double(samples.count) / 16_000, privacy: .public) recognition_ms=\(recognitionMs, privacy: .public) backend=\(backend, privacy: .public)")
                // Cleanup runs while the session is still finishing, so Escape cancels it and stale output is dropped.
                let raw = session.text
                var delivered: DeliveredTranscript?
                if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let finished = await finisher.finish(raw, isCurrent: { [weak self] in
                        !Task.isCancelled && self?.session.id == id && self?.session.phase == .finishing
                    }) else { return }
                    delivered = finished
                }
                guard session.id == id else { return }
                // The lock notice may still be on its way.
                guard isAvailable() else { fail(id, Self.awayMessage); return }
                let text = session.complete(id: id, text: raw)
                // Only a retry has transcribed the kept recording; another dictation says nothing about it.
                if isRetrying { keptRecording = nil }
                cleanUp()
                show(text == nil ? "No speech recognized. Nothing was inserted." : "Transcript ready.")
                if text != nil, let delivered { onComplete?(delivered) }
            } catch {
                if session.id == id { fail(id, "Recognition failed: \(error.localizedDescription).") }
            }
        }
    }

    /// The person chose to stop, so this recording's audio goes too. A recording kept earlier stays.
    func cancel(reason: String = "cancel") {
        if session.phase != .idle { eventLog.log("cancel reason=\(reason, privacy: .public) phase=\(String(describing: self.session.phase), privacy: .public)") }
        session.cancel()
        cleanUp()
        show("Cancelled. Nothing was inserted. Any text remains here until your next recording.")
    }

    /// Something other than the person ended the session: stop now, insert nothing and keep the audio.
    func interrupt(_ text: String) {
        guard let id = session.id else { return }
        fail(id, text)
    }

    func suspend(untilWake: Bool = false) {
        isSuspended = true
        if untilWake { isAsleep = true }
        interrupt(Self.awayMessage)
        preparation.discard()
    }

    /// Asks macOS as well as `isSuspended`: a lock notice can arrive late, and a missed unlock notice must not block dictation.
    private func isAvailable() -> Bool {
        guard !isAsleep, environment.sessionIsAvailable() else { return false }
        isSuspended = false
        return true
    }

    /// False when this Mac woke behind the lock screen; the unlock notice resumes later.
    @discardableResult
    func resume(afterWake: Bool = false) -> Bool {
        if afterWake { isAsleep = false }
        guard isAvailable() else { return false }
        refreshStatus()
        return true
    }

    func vocabularyDidChange() {
        preparation.discard()
        if session.phase == .idle && modelIsReady && !isSuspended && !usesParakeet { preparation.warm() }
    }

    /// Switching recognizers releases the idle one; neither opens the microphone.
    func recognizerDidChange() {
        preparation.discard()
        if !usesParakeet { Task { await ParakeetEngine.shared.unload() } }
        refreshStatus()
    }

    // Called only by the explicit, confirmed Parakeet download button.
    func downloadParakeet() {
        guard session.phase == .idle, !setupInProgress else { return }
        setupInProgress = true
        modelStatusMessage = "Downloading Parakeet… keep LocalFlow open"
        show("Downloading the Parakeet model (about 450 MB) from Hugging Face. Audio never leaves this Mac.")
        Task {
            defer { setupInProgress = false; refreshStatus() }
            do {
                try await ParakeetEngine.download()
                show(ParakeetEngine.isInstalled ? "Parakeet ready. Hold Right Option in a text field to dictate." : "Parakeet download did not finish. Try again.")
            } catch {
                modelStatusMessage = "Download failed: \(error.localizedDescription)"
                show(modelStatusMessage)
            }
        }
    }

    func show(_ text: String) {
        statusRequest += 1
        message = text
        onChange?()
    }

    private func fail(_ id: UUID, _ text: String) {
        guard session.id == id else { return }
        eventLog.error("fail: \(text, privacy: .public)")
        var kept = isRetrying
        if !isRetrying, let samples = recording?.contents(), samples.count >= Self.shortestKept {
            keptRecording = samples
            kept = true
        }
        session.fail(id: id)
        cleanUp()
        show(kept ? "\(text) \(keptRecordingNote)" : text)
    }

    private func stopAudio(flush: Bool = false) throws {
        microphone?.stop()
        if flush, let final = try conversion?.flush(), final.frameLength > 0, audioSink?(final) == false {
            throw LocalFlowError.message("The speech queue was full at the end of recording.")
        }
        input?.finish()
        input = nil
        audioSink = nil
        limit?.invalidate()
        limit = nil
    }

    private func cleanUp() {
        try? stopAudio()
        worker?.cancel()
        worker = nil
        results?.cancel()
        results = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        recording = nil
        microphone = nil
        conversion = nil
        deadline?.invalidate()
        deadline = nil
        if modelIsReady && !isSuspended && !usesParakeet { preparation.warm() }
    }
}
