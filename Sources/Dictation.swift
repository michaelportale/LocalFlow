import AVFoundation
import Speech
import ApplicationServices

@MainActor
final class Dictation {
    private(set) var session = DictationSession()
    var onChange: (() -> Void)?
    var onComplete: ((DeliveredTranscript) -> Void)?
    let finisher = TranscriptFinisher()
    private(set) var releasedAt: ContinuousClock.Instant?
    private(set) var message = "Click Set up to prepare local dictation."
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var worker: Task<Void, Never>?
    private var results: Task<Void, Error>?
    private var deadline: Timer?
    private var limit: Timer?
    private var hasTap = false
    private var conversion: AudioConversion?
    /// Parakeet recordings buffer samples here; Apple recordings stream into `input`.
    private var samples: SampleBuffer?
    private var audioSink: ((AVAudioPCMBuffer) -> Bool)?
    /// Opt-in evaluation archive: keep this recording's 16 kHz audio until the app has saved it.
    var keepsAudio: () -> Bool = { false }
    private var archiveSamples: SampleBuffer?
    private(set) var lastAudio: [Float]?
    private(set) var lastRecognitionMs: Double?
    private var usesParakeet: Bool { RecognizerChoice.current == .parakeet }
    private var setupInProgress = false
    private(set) var modelIsReady = false
    private(set) var modelStatusMessage = "Checking…"
    private var statusRequest = 0
    private var configurationObserver: NSObjectProtocol?
    private let preparation = SpeechPreparation()
    private var isSuspended = false
    var microphoneIsOn: Bool { engine?.isRunning == true }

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
                guard session.phase == .idle, !setupInProgress, request == statusRequest else { return }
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
                modelStatusMessage = modelIsReady ? "Ready" : "Installation incomplete — try again"
                if modelIsReady && !isSuspended { preparation.warm() }
                show(modelIsReady ? "Local model ready. Hold Right Option in a text field to dictate." : "Model installation did not finish. Try Download model again.")
            } catch {
                modelStatusMessage = "Download failed: \(error.localizedDescription)"
                show(modelStatusMessage)
            }
        }
    }

    func start() {
        guard !isSuspended else { show("Unlock this Mac before starting dictation."); return }
        guard !setupInProgress else { show("Wait for model setup to finish."); return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            show("Microphone permission is needed. Open LocalFlow → Setup → Allow.")
            return
        }
        guard let id = session.start() else { return }
        let parakeet = usesParakeet
        eventLog.log("start backend=\(parakeet ? "parakeet" : "apple", privacy: .public)")
        show("Preparing local speech engine…")
        worker = Task {
            do {
                let format: AVAudioFormat
                var startAnalyzer: (() async throws -> Void)?
                if parakeet {
                    guard ParakeetEngine.isInstalled else {
                        throw LocalFlowError.message("The Parakeet model is not downloaded. Open LocalFlow → Setup, or choose Apple Dictation. Nothing was recorded.")
                    }
                    // If the model is not warm yet (just after launch), load it while the user speaks.
                    Task { await ParakeetEngine.shared.prepare() }
                    format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
                    let buffer = SampleBuffer()
                    samples = buffer
                    audioSink = { converted in
                        guard let channel = converted.floatChannelData?[0] else { return false }
                        buffer.append(channel, count: Int(converted.frameLength))
                        return true
                    }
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
                            self.fail(id, "Recognition failed: \(error.localizedDescription). Copy any partial text manually.")
                            throw error
                        }
                    }
                    startAnalyzer = { try await analyzer.start(inputSequence: stream) }
                }
                modelIsReady = true
                modelStatusMessage = parakeet ? "Parakeet v2 ready" : "Ready"

                let engine = AVAudioEngine()
                let node = engine.inputNode
                let natural = node.outputFormat(forBus: 0)
                guard natural.sampleRate > 0, natural.channelCount > 0 else {
                    throw LocalFlowError.message("No usable microphone. Check the system sound input.")
                }
                let converter = try AudioConversion(from: natural, to: format)
                conversion = converter
                self.engine = engine
                let sink = audioSink!
                // Apple's analyzer format is not the archive's; keep a separate 16 kHz float copy only when opted in.
                var archiveTap: ((AVAudioPCMBuffer) throws -> Void)?
                if keepsAudio() && !parakeet {
                    let archive = SampleBuffer()
                    let archiveConverter = try AudioConversion(from: natural, to: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!)
                    archiveSamples = archive
                    archiveTap = { buffer in
                        let copy = try archiveConverter.convert(buffer)
                        if let channel = copy.floatChannelData?[0] { archive.append(channel, count: Int(copy.frameLength)) }
                    }
                }
                node.installTap(onBus: 0, bufferSize: 1024, format: natural) { [weak self] buffer, _ in
                    do {
                        try archiveTap?(buffer)
                        let converted = try converter.convert(buffer)
                        guard converted.frameLength > 0 else { return }
                        if !sink(converted) {
                            Task { @MainActor in self?.fail(id, "Speech engine fell behind; recording stopped. Copy any partial text manually.") }
                        }
                    } catch {
                        let detail = error.localizedDescription
                        Task { @MainActor in self?.fail(id, "Audio error: \(detail)") }
                    }
                }
                hasTap = true
                try await startAnalyzer?()
                try Task.checkCancellation()
                guard session.id == id, session.phase == .recording else { return }
                engine.prepare()
                try engine.start()
                configurationObserver = NotificationCenter.default.addObserver(
                    forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fail(id, "Microphone configuration changed. Recording stopped; start again when ready.") }
                }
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
        let analyzer = self.analyzer, buffered = samples, archived = archiveSamples
        lastAudio = nil
        guard engine?.isRunning == true, analyzer != nil || buffered != nil else {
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
        deadline = Timer(timeInterval: 8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fail(id, "Final result timed out. Partial text is available to copy; nothing was inserted.") }
        }
        if let deadline { RunLoop.main.add(deadline, forMode: .common) }
        worker = Task {
            do {
                if let buffered {
                    let audio = buffered.take()
                    if keepsAudio() { lastAudio = audio }
                    let text = try await ParakeetEngine.shared.transcribe(audio)
                    guard session.id == id else { return }
                    _ = session.update(id: id, text: text)
                    timingLog.log("audio_s=\(Double(audio.count) / 16_000, privacy: .public)")
                } else if let analyzer {
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                    try await results?.value
                    lastAudio = archived?.take()
                }
                guard session.id == id else { return }
                lastRecognitionMs = TranscriptFinisher.milliseconds(released.duration(to: .now))
                timingLog.log("recognition_ms=\(TranscriptFinisher.milliseconds(released.duration(to: .now)), privacy: .public) backend=\(buffered == nil ? "apple" : "parakeet", privacy: .public)")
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
                let text = session.complete(id: id, text: raw)
                cleanUp()
                show(text == nil ? "No speech recognized. Nothing was inserted." : "Transcript ready.")
                if text != nil, let delivered { onComplete?(delivered) }
            } catch {
                if session.id == id { fail(id, "Recognition failed: \(error.localizedDescription). Copy any partial text manually.") }
            }
        }
    }

    func cancel(reason: String = "cancel") {
        if session.phase != .idle { eventLog.log("cancel reason=\(reason, privacy: .public) phase=\(String(describing: self.session.phase), privacy: .public)") }
        session.cancel()
        cleanUp()
        show("Cancelled. Nothing was inserted. Any text remains here until your next recording.")
    }

    func suspend() {
        isSuspended = true
        cancel(reason: "sleep or lock")
        preparation.discard()
    }

    func resume() {
        isSuspended = false
        refreshStatus()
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
        session.fail(id: id)
        cleanUp()
        show(text)
    }

    private func stopAudio(flush: Bool = false) throws {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine?.stop()
        if hasTap { engine?.inputNode.removeTap(onBus: 0); hasTap = false }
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
        samples = nil
        archiveSamples = nil
        engine = nil
        conversion = nil
        deadline?.invalidate()
        deadline = nil
        if modelIsReady && !isSuspended && !usesParakeet { preparation.warm() }
    }
}
