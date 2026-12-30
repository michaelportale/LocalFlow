import AVFoundation

/// Buffers 16 kHz mono samples from the microphone for batch recognition, or for another try after a failure.
final class SampleBuffer: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let lock = NSLock()
    private var samples: [Float] = []

    init() { samples.reserveCapacity(16_000 * 30) }

    /// False when the buffer is not in `format`.
    @discardableResult
    func append(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let channel = buffer.floatChannelData?[0] else { return false }
        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        lock.unlock()
        return true
    }

    func contents() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }
}

enum RecognizerChoice: String, CaseIterable {
    case apple, parakeet
    static let defaultsKey = "recognizer"
    static var current: RecognizerChoice {
        // Default to Parakeet only once its model is on disk; an explicit choice always wins.
        // A saved Parakeet choice cannot apply to a build without it (LOCALFLOW_NO_PARAKEET=1).
        guard ParakeetEngine.isAvailable else { return .apple }
        return RecognizerChoice(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? (ParakeetEngine.isInstalled ? .parakeet : .apple)
    }
    var title: String { self == .apple ? "Apple Dictation (built in)" : "Parakeet v2 (on-device)" }
}

#if canImport(FluidAudio)
import FluidAudio

/// Parakeet TDT 0.6B v2 through FluidAudio. Loads only from disk, offline; downloading requires an explicit call.
actor ParakeetEngine {
    static let shared = ParakeetEngine()
    static let modelName = "FluidInference/parakeet-tdt-0.6b-v2-coreml"
    static let isAvailable = true
    nonisolated static var directory: URL { AsrModels.defaultCacheDirectory(for: .v2) }
    nonisolated static var isInstalled: Bool { AsrModels.modelsExist(at: directory, version: .v2) }

    private var manager: AsrManager?
    private var loading: Task<AsrManager, Error>?
    private var booster: VocabularyBoostingSession?
    private var boostTerms: [String] = []
    private var boostLoading: [String]?
    private var boostWords: Set<String> = []

    var isLoaded: Bool { manager != nil }

    // MARK: Name boosting (Parakeet CTC 110M keyword spotting, filtered by BoostGuard)

    static let boostDefaultsKey = "boostNames"
    nonisolated static var boosterDirectory: URL { CtcModels.defaultCacheDirectory(for: .ctc110m) }
    nonisolated static var isBoosterInstalled: Bool {
        FileManager.default.fileExists(atPath: boosterDirectory.appendingPathComponent("AudioEncoder.mlmodelc").path)
    }

    /// Prepares acoustic boosting for these vocabulary terms, or turns it off for an empty list. Offline only.
    func setBoostTerms(_ terms: [String]) async {
        // The same list while a load is in flight (actor reentrancy) must not start a second load,
        // but a list that has no booster yet (model downloaded since) loads again.
        guard terms != boostLoading, terms != boostTerms || (booster == nil && !terms.isEmpty) else { return }
        boostLoading = terms
        defer { if boostLoading == terms { boostLoading = nil } }
        boostTerms = terms
        boostWords = Set(terms.flatMap { $0.lowercased().split(separator: " ").map(String.init) })
        booster = nil
        guard !terms.isEmpty, Self.isBoosterInstalled else { return }
        do {
            ModelHub.offlineMode = true
            let models = try await CtcModels.load(from: Self.boosterDirectory, variant: .ctc110m)
            let session = try await VocabularyBoostingSession(vocabulary: CustomVocabularyContext(terms: terms.map { CustomVocabularyTerm(text: $0) }),
                                                               ctcModels: models)
            if boostTerms == terms { booster = session }
        } catch {
            timingLog.error("name boosting unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Called only from the explicit, confirmed Setup download button.
    static func downloadBooster() async throws {
        ModelHub.offlineMode = false
        defer { ModelHub.offlineMode = true }
        _ = try await CtcModels.download(variant: .ctc110m)
    }

    /// Loads the model into memory while idle so the next release does not wait. No audio is captured.
    func prepare() async { _ = try? await load() }

    func load() async throws -> AsrManager {
        if let manager { return manager }
        if let loading { return try await loading.value }
        guard Self.isInstalled else { throw LocalFlowError.message("The Parakeet model is not downloaded. Open LocalFlow → Setup to download it, or choose Apple Dictation.") }
        let task = Task<AsrManager, Error> {
            ModelHub.offlineMode = true
            let models = try await AsrModels.load(from: Self.directory, version: .v2)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            return manager
        }
        loading = task
        defer { loading = nil }
        let started = ContinuousClock.now
        let loaded = try await task.value
        manager = loaded
        timingLog.log("parakeet_load_ms=\(TranscriptFinisher.milliseconds(started.duration(to: .now)), privacy: .public)")
        return loaded
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        let manager = try await load()
        // Parakeet expects at least one second of audio; pad short taps with silence.
        let padded = samples.count < 16_000 ? samples + [Float](repeating: 0, count: 16_000 - samples.count) : samples
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let asrStart = ContinuousClock.now
        let result = try await manager.transcribe(padded, decoderState: &state)
        timingLog.log("asr_ms=\(TranscriptFinisher.milliseconds(asrStart.duration(to: .now)), privacy: .public) booster=\(self.booster != nil, privacy: .public)")
        // Very long recordings skip boosting so finishing stays well inside the 8 s deadline.
        guard let booster, padded.count <= 90 * 16_000, let timings = result.tokenTimings, !timings.isEmpty else { return result.text }
        let started = ContinuousClock.now
        guard let rescored = await booster.rescore(text: result.text, tokenTimings: timings, audioSamples: padded), rescored.wasModified else {
            timingLog.log("boost_ms=\(TranscriptFinisher.milliseconds(started.duration(to: .now)), privacy: .public) proposed=0 accepted=0")
            return result.text
        }
        // The rescorer proposes; BoostGuard keeps only replacements that cannot rewrite ordinary words.
        let accepted = rescored.replacements.filter(\.shouldReplace).compactMap { r -> (original: String, replacement: String)? in
            guard let replacement = r.replacementWord, BoostGuard.accept(original: r.originalWord, replacement: replacement, vocabularyWords: boostWords) else { return nil }
            return (r.originalWord, replacement)
        }
        timingLog.log("boost_ms=\(TranscriptFinisher.milliseconds(started.duration(to: .now)), privacy: .public) proposed=\(rescored.replacements.filter(\.shouldReplace).count, privacy: .public) accepted=\(accepted.count, privacy: .public)")
        return BoostGuard.apply(accepted, to: result.text)
    }

    func unload() async {
        loading?.cancel()
        loading = nil
        await manager?.cleanup()
        manager = nil
    }

    /// Called only from the explicit, confirmed Setup download button.
    static func download() async throws {
        ModelHub.offlineMode = false
        defer { ModelHub.offlineMode = true }
        _ = try await AsrModels.download(to: directory, version: .v2)
    }
}
#else
actor ParakeetEngine {
    static let shared = ParakeetEngine()
    static let modelName = "Parakeet (not built in this configuration)"
    static let isAvailable = false
    nonisolated static var isInstalled: Bool { false }
    var isLoaded: Bool { false }
    static let boostDefaultsKey = "boostNames"
    nonisolated static var isBoosterInstalled: Bool { false }
    func setBoostTerms(_ terms: [String]) async {}
    static func downloadBooster() async throws { throw LocalFlowError.message("This build does not include Parakeet.") }
    func prepare() async {}
    func transcribe(_ samples: [Float]) async throws -> String { throw LocalFlowError.message("This build does not include Parakeet.") }
    func unload() async {}
    static func download() async throws { throw LocalFlowError.message("This build does not include Parakeet.") }
}
#endif
