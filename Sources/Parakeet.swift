import Foundation

/// Buffers 16 kHz mono samples from the microphone tap for batch recognition after release.
final class SampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []

    init() { samples.reserveCapacity(16_000 * 30) }

    func append(_ pointer: UnsafePointer<Float>, count: Int) {
        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: pointer, count: count))
        lock.unlock()
    }

    func take() -> [Float] {
        lock.lock()
        defer { samples = []; lock.unlock() }
        return samples
    }
}

enum RecognizerChoice: String, CaseIterable {
    case apple, parakeet
    static let defaultsKey = "recognizer"
    static var current: RecognizerChoice {
        // Default to Parakeet only once its model is on disk; an explicit choice always wins.
        RecognizerChoice(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? (ParakeetEngine.isInstalled ? .parakeet : .apple)
    }
    var title: String { self == .apple ? "Apple Dictation (built in)" : "Parakeet v2 (on-device, needs download)" }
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

    var isLoaded: Bool { manager != nil }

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
        return try await manager.transcribe(padded, decoderState: &state).text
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
    func prepare() async {}
    func transcribe(_ samples: [Float]) async throws -> String { throw LocalFlowError.message("This build does not include Parakeet.") }
    func unload() async {}
    static func download() async throws { throw LocalFlowError.message("This build does not include Parakeet.") }
}
#endif
