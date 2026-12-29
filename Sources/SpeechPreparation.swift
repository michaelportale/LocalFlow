import AVFoundation
import Speech

@MainActor
struct PreparedSpeech {
    let transcriber: DictationTranscriber
    let analyzer: SpeechAnalyzer
    let format: AVAudioFormat
    let vocabulary: [String]

    static func prepare(vocabulary: [String]) async throws -> PreparedSpeech {
        let transcriber = try await Dictation.makeTranscriber()
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            throw LocalFlowError.message("Local speech model is missing. Open LocalFlow → Setup → Download. Nothing was recorded.")
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw LocalFlowError.message("No compatible local audio format. Check model setup.")
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try await analyzer.setContext(context)
            try Task.checkCancellation()
            try await analyzer.prepareToAnalyze(in: format)
            try Task.checkCancellation()
            return PreparedSpeech(transcriber: transcriber, analyzer: analyzer, format: format, vocabulary: vocabulary)
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}

@MainActor
final class SpeechPreparation {
    private let loadVocabulary: () throws -> [String]
    private let factory: ([String]) async throws -> PreparedSpeech
    private let dispose: (PreparedSpeech) async -> Void
    private var pending: (id: UUID, task: Task<PreparedSpeech, Error>)?

    init(loadVocabulary: @escaping () throws -> [String] = { try PersonalVocabulary.load() },
         factory: @escaping ([String]) async throws -> PreparedSpeech = { try await PreparedSpeech.prepare(vocabulary: $0) },
         dispose: @escaping (PreparedSpeech) async -> Void = { await $0.analyzer.cancelAndFinishNow() }) {
        self.loadVocabulary = loadVocabulary
        self.factory = factory
        self.dispose = dispose
    }

    func warm() {
        guard pending == nil else { return }
        let id = UUID()
        let factory = self.factory, loadVocabulary = self.loadVocabulary, dispose = self.dispose
        let task = Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                let prepared = try await factory(loadVocabulary())
                do {
                    try Task.checkCancellation()
                    return prepared
                } catch {
                    await dispose(prepared)
                    throw error
                }
            } catch {
                if self?.pending?.id == id {
                    self?.pending = nil
                }
                throw error
            }
        }
        pending = (id, task)
    }

    func take() async throws -> PreparedSpeech {
        try Task.checkCancellation()
        if pending == nil { warm() }
        let task = pending!.task
        pending = nil
        // The caller owns this task now; cache invalidation must not cancel it.
        return try await withTaskCancellationHandler {
            var owned: PreparedSpeech?
            do {
                owned = try await task.value
                while let prepared = owned {
                    try Task.checkCancellation()
                    let latest = try loadVocabulary()
                    if latest == prepared.vocabulary {
                        owned = nil
                        return prepared
                    }
                    owned = nil
                    await dispose(prepared)
                    try Task.checkCancellation()
                    owned = try await factory(latest)
                }
                throw CancellationError()
            } catch {
                if let owned { await dispose(owned) }
                throw error
            }
        } onCancel: {
            task.cancel()
        }
    }

    func discard() {
        let task = pending?.task
        pending = nil
        guard let task else { return }
        task.cancel()
        let dispose = self.dispose
        Task {
            // A task that completed before cancellation still owns an unused analyzer.
            if let prepared = try? await task.value { await dispose(prepared) }
        }
    }

    /// Transcribes a finished 16 kHz recording, for a retry. Live dictation streams instead.
    func transcribe(_ samples: [Float]) async throws -> String {
        let prepared = try await take()
        let analyzer = prepared.analyzer
        return try await withTaskCancellationHandler {
            do {
                guard let recorded = AVAudioPCMBuffer(pcmFormat: SampleBuffer.format, frameCapacity: AVAudioFrameCount(samples.count)) else {
                    throw LocalFlowError.message("Could not allocate an audio buffer.")
                }
                recorded.frameLength = recorded.frameCapacity
                samples.withUnsafeBufferPointer { recorded.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
                let conversion = try AudioConversion(from: SampleBuffer.format, to: prepared.format)
                let buffers = [try conversion.convert(recorded), try conversion.flush()].filter { $0.frameLength > 0 }
                let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
                buffers.forEach { input.yield(AnalyzerInput(buffer: $0)) }
                input.finish()
                let text = Task {
                    var text = ""
                    for try await result in prepared.transcriber.results where result.isFinal { text += String(result.text.characters) }
                    return text
                }
                try await analyzer.start(inputSequence: stream)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                return try await text.value
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
