// recognition-replay: replays manifest clips through Apple DictationTranscriber or Parakeet TDT v2 (FluidAudio)
// with simulated real-time microphone pacing. Benchmark harness only; never touches app sources or user data.
import AVFoundation
import CoreML
import Darwin
import FluidAudio
import Foundation
import Speech

// MARK: - Process start / RSS

func processStartDate() -> Date {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
    let tv = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
}

let processStart = processStartDate()

func peakRSSMB() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_maxrss) / 1_048_576.0  // bytes on macOS
}

func ms(since start: ContinuousClock.Instant) -> Double {
    let d = ContinuousClock.now - start
    return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(2)
}

func log(_ message: String) {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
}

// MARK: - Arguments

struct Options: Sendable {
    var backend = ""
    var sets: [String] = ["synthetic", "wispr-dev"]
    var pace = 1.0
    var out = ""
    var manifest = "local-data/bench/manifest.jsonl"
    var clips: Set<String> = []
    var allowDownload = false
    var finalEval = false
    var limit = Int.max
}

var parsedOptions = Options()
do {
    var args = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = args.next() {
        func value() -> String { guard let v = args.next() else { fail("missing value for \(arg)") }; return v }
        switch arg {
        case "--backend": parsedOptions.backend = value()
        case "--sets": parsedOptions.sets = value().split(separator: ",").map(String.init)
        case "--pace": parsedOptions.pace = Double(value()) ?? 1.0
        case "--out": parsedOptions.out = value()
        case "--manifest": parsedOptions.manifest = value()
        case "--clips": parsedOptions.clips = Set(value().split(separator: ",").map(String.init))
        case "--limit": parsedOptions.limit = Int(value()) ?? Int.max
        case "--allow-download": parsedOptions.allowDownload = true
        case "--final-eval": parsedOptions.finalEval = true
        default: fail("unknown argument \(arg)")
        }
    }
}
let options = parsedOptions
guard ["apple", "parakeet", "parakeet-stream", "parakeet-vocab", "parakeet-boost"].contains(options.backend) else {
    fail("usage: recognition-replay --backend apple|parakeet|parakeet-stream [--sets synthetic,wispr-dev] [--pace 1.0] --out FILE.jsonl [--clips a,b] [--allow-download]")
}
guard !options.out.isEmpty else { fail("--out is required") }
// Held-out clips are reserved for final evaluation and need an explicit --final-eval.
let heldOut = options.sets.filter { $0.hasSuffix("holdout") }
guard heldOut.isEmpty || options.finalEval else { fail("refusing to run \(heldOut.joined(separator: ",")) without --final-eval") }

// MARK: - Manifest and vocabulary

struct Clip {
    let id: String
    let set: String
    let audio: String
    let duration: Double
}

func loadManifest() -> [Clip] {
    guard let text = try? String(contentsOfFile: options.manifest, encoding: .utf8) else { fail("cannot read manifest") }
    var clips: [Clip] = []
    for line in text.split(separator: "\n") where !line.isEmpty {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let set = obj["set"] as? String, options.sets.contains(set),
              let id = obj["clip"] as? String, let audio = obj["audio"] as? String else { continue }
        if !options.clips.isEmpty && !options.clips.contains(id) { continue }
        clips.append(Clip(id: id, set: set, audio: audio, duration: obj["duration"] as? Double ?? 0))
    }
    return Array(clips.prefix(options.limit))
}

func loadVocabulary() -> [String] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let sources = [
        home.appendingPathComponent("Library/Application Support/LocalFlow/vocabulary.txt").path,
        "bench/vocabulary-code.txt",
    ]
    var seen = Set<String>(), terms: [String] = []
    for path in sources {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
        for raw in text.components(separatedBy: .newlines) {
            let term = raw.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
                .precomposedStringWithCanonicalMapping
            guard !term.isEmpty, term.count <= 80, seen.insert(term.lowercased()).inserted else { continue }
            terms.append(term)
        }
    }
    return Array(terms.prefix(100))
}

// MARK: - Audio

/// Reads a WAV as 16 kHz mono Float32 (the manifest guarantees 16 kHz mono Int16 input).
func readSamples(_ path: String) throws -> AVAudioPCMBuffer {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = file.processingFormat
    guard format.sampleRate == 16_000, format.channelCount == 1 else {
        throw NSError(domain: "replay", code: 1, userInfo: [NSLocalizedDescriptionKey: "expected 16 kHz mono, got \(format)"])
    }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw NSError(domain: "replay", code: 2)
    }
    try file.read(into: buffer)
    return buffer
}

func convert(_ input: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
    if input.format == format { return input }
    guard let converter = AVAudioConverter(from: input.format, to: format) else {
        throw NSError(domain: "replay", code: 3, userInfo: [NSLocalizedDescriptionKey: "no converter to \(format)"])
    }
    converter.primeMethod = .none
    let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate)) + 4096
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw NSError(domain: "replay", code: 4) }
    var supplied = false
    var error: NSError?
    _ = converter.convert(to: output, error: &error) { _, state in
        if supplied { state.pointee = .endOfStream; return nil }
        supplied = true
        state.pointee = .haveData
        return input
    }
    if let error { throw error }
    return output
}

/// Splits a non-interleaved mono buffer into independent chunk buffers of `frames` frames.
func chunks(_ buffer: AVAudioPCMBuffer, frames: AVAudioFrameCount) -> [AVAudioPCMBuffer] {
    let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
    let total = Int(buffer.frameLength)
    let src = buffer.audioBufferList.pointee.mBuffers.mData!
    var result: [AVAudioPCMBuffer] = []
    var offset = 0
    while offset < total {
        let n = min(Int(frames), total - offset)
        let chunk = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(n))!
        chunk.frameLength = AVAudioFrameCount(n)
        memcpy(chunk.audioBufferList.pointee.mBuffers.mData!, src.advanced(by: offset * bytesPerFrame), n * bytesPerFrame)
        result.append(chunk)
        offset += n
    }
    return result
}

/// Delivers chunk i at start + (i+1) * 100 ms / pace (a microphone hands over a chunk once it has been captured).
/// Returns the release instant: the moment the last chunk was delivered.
func pace(_ count: Int, deliver: (Int) async throws -> Void) async throws -> ContinuousClock.Instant {
    let start = ContinuousClock.now
    for i in 0..<count {
        if options.pace > 0 {
            let due = start + .milliseconds(Int((Double(i + 1) * 100.0 / options.pace).rounded()))
            try await Task.sleep(until: due, clock: .continuous)
        }
        try await deliver(i)
    }
    return ContinuousClock.now
}

// MARK: - Output

struct ClipResult {
    let clip: Clip
    var text = ""
    var releaseToResultMs: Double?
    var prepareMs: Double?
    var error: String?
}

var outLines: [ClipResult] = []
try? FileManager.default.createDirectory(at: URL(fileURLWithPath: options.out).deletingLastPathComponent(), withIntermediateDirectories: true)
FileManager.default.createFile(atPath: options.out, contents: nil)
guard let outHandle = FileHandle(forWritingAtPath: options.out) else { fail("cannot open \(options.out)") }

func emit(_ r: ClipResult) {
    var obj: [String: Any] = [
        "clip": r.clip.id, "set": r.clip.set, "backend": options.backend, "text": r.text,
        "audio_s": (r.clip.duration * 1000).rounded() / 1000,
        "release_to_result_ms": r.releaseToResultMs.map { ($0 * 10).rounded() / 10 } as Any? ?? NSNull(),
        "error": r.error as Any? ?? NSNull(),
        "pace": options.pace,
    ]
    if let p = r.prepareMs { obj["prepare_ms"] = (p * 10).rounded() / 10 }
    let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
    outHandle.write(data)
    outHandle.write("\n".data(using: .utf8)!)
    outLines.append(r)
    let timing = r.releaseToResultMs.map { String(format: "%.0f ms", $0) } ?? "-"
    log("[\(outLines.count)] \(r.clip.id) \(String(format: "%.1f", r.clip.duration))s release→result \(timing)\(r.error.map { " ERROR \($0)" } ?? "")")
}

// MARK: - Apple backend (mirrors Dictation.makeTranscriber + PreparedSpeech.prepare)

struct ApplePrepared {
    let transcriber: DictationTranscriber
    let analyzer: SpeechAnalyzer
    let format: AVAudioFormat
}

func makeTranscriber() async throws -> DictationTranscriber {
    guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
        throw NSError(domain: "replay", code: 10, userInfo: [NSLocalizedDescriptionKey: "en-US unsupported"])
    }
    let installed = await DictationTranscriber.installedLocales
    if installed.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
        try await AssetInventory.reserve(locale: locale)
    }
    return DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                reportingOptions: [.volatileResults], attributeOptions: [])
}

func applePrepare(vocabulary: [String]) async throws -> ApplePrepared {
    let transcriber = try await makeTranscriber()
    guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
        throw NSError(domain: "replay", code: 11, userInfo: [NSLocalizedDescriptionKey: "Apple speech asset not installed (not downloading)"])
    }
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
        throw NSError(domain: "replay", code: 12, userInfo: [NSLocalizedDescriptionKey: "no audio format"])
    }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    do {
        let context = AnalysisContext()
        context.contextualStrings[.general] = vocabulary
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)
        return ApplePrepared(transcriber: transcriber, analyzer: analyzer, format: format)
    } catch {
        await analyzer.cancelAndFinishNow()
        throw error
    }
}

func appleRun(_ prepared: ApplePrepared, clip: Clip, prepareMs: Double) async -> ClipResult {
    var result = ClipResult(clip: clip, prepareMs: prepareMs)
    do {
        let audio = try convert(try readSamples(clip.audio), to: prepared.format)
        let parts = chunks(audio, frames: AVAudioFrameCount(prepared.format.sampleRate / 10))
        let policy: AsyncStream<AnalyzerInput>.Continuation.BufferingPolicy = options.pace > 0 ? .bufferingNewest(100) : .unbounded
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: policy)
        let transcriber = prepared.transcriber
        let results = Task { () throws -> String in
            // Same accumulation as Dictation.swift: the app delivers its last `current` text.
            var committed = "", current = ""
            for try await r in transcriber.results {
                let phrase = String(r.text.characters)
                if r.isFinal { committed += phrase }
                current = r.isFinal ? committed : committed + phrase
            }
            return current
        }
        try await prepared.analyzer.start(inputSequence: stream)
        let release = try await pace(parts.count) { i in
            if case .dropped = continuation.yield(AnalyzerInput(buffer: parts[i])) {
                throw NSError(domain: "replay", code: 13, userInfo: [NSLocalizedDescriptionKey: "speech engine fell behind (input dropped)"])
            }
        }
        continuation.finish()
        try await prepared.analyzer.finalizeAndFinishThroughEndOfInput()
        result.text = try await results.value
        result.releaseToResultMs = ms(since: release)
    } catch {
        result.error = error.localizedDescription
        await prepared.analyzer.cancelAndFinishNow()
    }
    return result
}

// MARK: - Parakeet backend

let parakeetVersion = AsrModelVersion.v2
let parakeetDir = AsrModels.defaultCacheDirectory(for: parakeetVersion)
let firstLoadRecord = URL(fileURLWithPath: "local-data/bench/runs/parakeet-first-load.json")

func directorySizeMB(_ url: URL) -> Double {
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
    var total = 0
    for case let f as URL in e {
        let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
        if v?.isRegularFile == true { total += v?.totalFileAllocatedSize ?? 0 }
    }
    return Double(total) / 1_048_576.0
}

/// Loads v2 models from disk. Never downloads unless --allow-download and the cache is incomplete.
func parakeetLoadModels() async throws -> (AsrModels, downloaded: Bool) {
    if AsrModels.modelsExist(at: parakeetDir, version: parakeetVersion) {
        ModelHub.offlineMode = true  // guarantee no network on the load path
        return (try await AsrModels.load(from: parakeetDir, version: parakeetVersion), false)
    }
    guard options.allowDownload else {
        throw NSError(domain: "replay", code: 20, userInfo: [NSLocalizedDescriptionKey: "Parakeet v2 not present at \(parakeetDir.path); rerun with --allow-download"])
    }
    log("Downloading Parakeet TDT 0.6B v2 to \(parakeetDir.path)…")
    let models = try await AsrModels.downloadAndLoad(to: parakeetDir, version: parakeetVersion)
    ModelHub.offlineMode = true
    return (models, true)
}

/// CTC vocabulary boosting (FluidAudio VocabularyBoostingSession, Parakeet CTC 110M) with the dictation-safe
/// thresholds FluidAudio recommends (#967): cbw 0, minSimilarity 0.7.
func makeBoostingSession() async throws -> VocabularyBoostingSession {
    let ctcDir = CtcModels.defaultCacheDirectory(for: .ctc110m)
    let models: CtcModels
    if FileManager.default.fileExists(atPath: ctcDir.appendingPathComponent("AudioEncoder.mlmodelc").path) {
        models = try await CtcModels.load(from: ctcDir, variant: .ctc110m)
    } else {
        guard options.allowDownload else { fail("Parakeet CTC 110M not present at \(ctcDir.path); rerun with --allow-download") }
        ModelHub.offlineMode = false
        models = try await CtcModels.downloadAndLoad(variant: .ctc110m)
        ModelHub.offlineMode = true
    }
    let terms = loadVocabulary().map { CustomVocabularyTerm(text: $0) }
    meta["ctc_model_directory"] = ctcDir.path
    meta["ctc_model_disk_mb"] = directorySizeMB(ctcDir)
    meta["vocab_terms"] = terms.count
    return try await VocabularyBoostingSession(vocabulary: CustomVocabularyContext(terms: terms), ctcModels: models,
                                               thresholds: options.backend == "parakeet-boost" || ProcessInfo.processInfo.environment["BOOST"] == "recall" ? .default : .init(cbw: 0, minSimilarity: 0.7))
}
var boosting: VocabularyBoostingSession?
let boostVocabularyWords = Set(loadVocabulary().flatMap { $0.lowercased().split(separator: " ").map(String.init) })

func parakeetBatchRun(_ manager: AsrManager, clip: Clip) async -> ClipResult {
    var result = ClipResult(clip: clip)
    do {
        let audio = try readSamples(clip.audio)
        let total = Int(audio.frameLength)
        let src = UnsafeBufferPointer(start: audio.floatChannelData![0], count: total)
        var captured: [Float] = []
        captured.reserveCapacity(total)
        let count = (total + 1599) / 1600
        let release = try await pace(count) { i in
            captured.append(contentsOf: src[(i * 1600)..<min(total, (i + 1) * 1600)])
        }
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let asr = try await manager.transcribe(captured, decoderState: &state)
        result.text = asr.text
        if let boosting, let timings = asr.tokenTimings,
           let rescored = await boosting.rescore(text: asr.text, tokenTimings: timings, audioSamples: captured), rescored.wasModified {
            if options.backend == "parakeet-boost" {
                // The app's BoostGuard decides which acoustic proposals are safe; apply only those.
                let accepted = rescored.replacements.filter { $0.shouldReplace }.compactMap { r -> (original: String, replacement: String)? in
                    guard let replacement = r.replacementWord, BoostGuard.accept(original: r.originalWord, replacement: replacement, vocabularyWords: boostVocabularyWords) else { return nil }
                    return (r.originalWord, replacement)
                }
                result.text = BoostGuard.apply(accepted, to: asr.text)
            } else {
                result.text = rescored.text
            }
        }
        result.releaseToResultMs = ms(since: release)
    } catch {
        result.error = String(describing: error)
    }
    return result
}

func parakeetStreamRun(_ models: AsrModels, clip: Clip) async -> ClipResult {
    var result = ClipResult(clip: clip)
    do {
        let prepStart = ContinuousClock.now
        let manager = SlidingWindowAsrManager(config: .streaming)
        try await manager.loadModels(models)  // NOTE: loadModels(to:) would download v3; always pass models.
        try await manager.startStreaming(source: .microphone)
        result.prepareMs = ms(since: prepStart)
        let parts = chunks(try readSamples(clip.audio), frames: 1600)
        let release = try await pace(parts.count) { i in
            await manager.streamAudio(parts[i])
        }
        result.text = try await manager.finish()
        result.releaseToResultMs = ms(since: release)
    } catch {
        result.error = String(describing: error)
    }
    return result
}

// MARK: - Timing summary / meta

func percentile(_ values: [Double], _ p: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    let s = values.sorted()
    let rank = p / 100 * Double(s.count - 1)
    let lo = Int(rank.rounded(.down)), hi = Int(rank.rounded(.up))
    return s[lo] + (s[hi] - s[lo]) * (rank - Double(lo))
}

func summary(_ rows: [ClipResult]) -> [String: Any] {
    func stats(_ subset: [ClipResult]) -> [String: Any] {
        let v = subset.compactMap(\.releaseToResultMs)
        return ["n": v.count, "p50": percentile(v, 50) as Any? ?? NSNull(), "p95": percentile(v, 95) as Any? ?? NSNull(),
                "max": v.max() as Any? ?? NSNull()]
    }
    return [
        "all": stats(rows),
        "audio_le_15s": stats(rows.filter { $0.clip.duration <= 15 }),
        "audio_gt_15s": stats(rows.filter { $0.clip.duration > 15 }),
        "errors": rows.filter { $0.error != nil }.count,
        "over_8s_app_deadline": rows.filter { ($0.releaseToResultMs ?? 0) > 8000 }.count,
    ]
}

func writeMeta(_ meta: [String: Any]) {
    let path = options.out.hasSuffix(".jsonl") ? String(options.out.dropLast(6)) + ".meta.json" : options.out + ".meta.json"
    let data = try! JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try! data.write(to: URL(fileURLWithPath: path))
    log("meta → \(path)")
}

// MARK: - Main

let clips = loadManifest()
log("\(clips.count) clips, backend \(options.backend), pace \(options.pace)")
var meta: [String: Any] = [
    "backend": options.backend,
    "pace": options.pace,
    "sets": options.sets,
    "macos": ProcessInfo.processInfo.operatingSystemVersionString,
    "clip_count": clips.count,
]

switch options.backend {
case "apple":
    let vocabulary = loadVocabulary()
    meta["vocabulary_terms"] = vocabulary.count
    meta["recognizer"] = "Apple DictationTranscriber via SpeechAnalyzer (en-US, [.punctuation], [.volatileResults], contextualStrings[.general])"
    meta["model_directory"] = "system-managed by AssetInventory (not app-owned)"
    do {
        var prepStart = ContinuousClock.now
        var prepared = try await applePrepare(vocabulary: vocabulary)
        meta["cold_load_ms"] = Date().timeIntervalSince(processStart) * 1000
        meta["first_prepare_ms"] = ms(since: prepStart)
        meta["audio_format"] = prepared.format.description
        meta["peak_rss_mb_after_load"] = peakRSSMB()
        // warm_prepare: a second preparation in the same process (what the app's idle prewarm does).
        prepStart = ContinuousClock.now
        var next = try await applePrepare(vocabulary: vocabulary)
        meta["warm_prepare_ms"] = ms(since: prepStart)
        await prepared.analyzer.cancelAndFinishNow()
        prepared = next
        var prepMs = meta["warm_prepare_ms"] as! Double
        for (index, clip) in clips.enumerated() {
            emit(await appleRun(prepared, clip: clip, prepareMs: prepMs))
            if index + 1 < clips.count {
                // Fresh analyzer per clip, prepared before pacing (mirrors the app's idle prewarm).
                prepStart = ContinuousClock.now
                next = try await applePrepare(vocabulary: vocabulary)
                prepMs = ms(since: prepStart)
                prepared = next
            }
        }
    } catch {
        meta["fatal_error"] = error.localizedDescription
        log("FATAL \(error)")
    }

case "parakeet", "parakeet-stream", "parakeet-vocab", "parakeet-boost":
    meta["versions"] = ["FluidAudio": "0.18.2", "model": "FluidInference/parakeet-tdt-0.6b-v2-coreml (AsrModelVersion.v2)"]
    meta["model_directory"] = parakeetDir.path
    do {
        let loadStart = ContinuousClock.now
        let (models, downloaded) = try await parakeetLoadModels()
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        let loadMs = ms(since: loadStart)
        let coldMs = Date().timeIntervalSince(processStart) * 1000
        if downloaded {
            meta["first_ever_load_ms"] = coldMs
            let record: [String: Any] = ["first_ever_load_ms": coldMs, "models_load_ms": loadMs, "date": ISO8601DateFormatter().string(from: Date())]
            try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted]).write(to: firstLoadRecord)
        } else {
            meta["cold_load_ms"] = coldMs
            if let data = try? Data(contentsOf: firstLoadRecord),
               let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                meta["first_ever_load_ms"] = record["first_ever_load_ms"]
            }
        }
        meta["models_load_ms"] = loadMs
        meta["model_disk_mb"] = directorySizeMB(parakeetDir)
        meta["peak_rss_mb_after_load"] = peakRSSMB()
        // warm_prepare: load models from disk + init a manager a second time in the same process.
        let warmStart = ContinuousClock.now
        let models2 = try await AsrModels.load(from: parakeetDir, version: parakeetVersion)
        let manager2 = AsrManager(config: .default)
        try await manager2.loadModels(models2)
        meta["warm_prepare_ms"] = ms(since: warmStart)
        await manager2.cleanup()
        for clip in clips {
            if options.backend.hasPrefix("parakeet-") && options.backend != "parakeet-stream" && boosting == nil { boosting = try await makeBoostingSession() }
            if options.backend == "parakeet" || options.backend == "parakeet-vocab" || options.backend == "parakeet-boost" {
                emit(await parakeetBatchRun(manager, clip: clip))
            } else {
                emit(await parakeetStreamRun(models, clip: clip))
            }
        }
    } catch {
        meta["fatal_error"] = String(describing: error)
        log("FATAL \(error)")
    }
default:
    break
}

meta["peak_rss_mb_after_run"] = peakRSSMB()
meta["timing"] = summary(outLines)
try? outHandle.close()
writeMeta(meta)
// A setup failure must fail the run, not look like a benchmark with zero clips.
if meta["fatal_error"] != nil { exit(1) }
