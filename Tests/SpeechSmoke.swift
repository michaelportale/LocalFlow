import Foundation
import AVFoundation
import Speech

// Optional real-model check. No microphone, asset downloads, or permission prompts.
@main
enum SpeechSmoke {
    static func main() async {
        do { try await run() }
        catch { fputs("Speech check failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }

    @MainActor static func run() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw LocalFlowError.message("Pass the generated speech-check AIFF path.")
        }
        let preparation = SpeechPreparation()
        let coldStart = ContinuousClock.now
        let cold = try await preparation.take()
        print("Unprepared speech setup: \(coldStart.duration(to: .now))")
        await cold.analyzer.cancelAndFinishNow()
        preparation.warm()
        // Allow idle prewarming to complete without opening a microphone.
        try await Task.sleep(for: .seconds(2))
        let warmStart = ContinuousClock.now
        let prepared = try await preparation.take()
        print("Prewarmed speech handoff: \(warmStart.duration(to: .now))")
        let module = prepared.transcriber
        print("App speech factory model status: \(await AssetInventory.status(forModules: [module]))")
        guard await AssetInventory.status(forModules: [module]) == .installed else {
            throw LocalFlowError.message("Install the speech model first. This check never downloads models.")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
        guard file.length > 0 else { throw LocalFlowError.message("Speech fixture is empty.") }
        let analyzer = prepared.analyzer
        let configured = await analyzer.context.contextualStrings[.general] ?? []
        guard configured == (try PersonalVocabulary.load()) else {
            throw LocalFlowError.message("Vocabulary did not reach the speech analyzer.")
        }
        print("Personal vocabulary context: \(configured.count) terms")
        let started = Date()
        let output = Task {
            var committed = ""
            for try await result in module.results {
                if result.isFinal { committed += String(result.text.characters) }
            }
            return committed
        }
        guard let end = try await analyzer.analyzeSequence(from: file) else {
            await analyzer.cancelAndFinishNow()
            throw LocalFlowError.message("No audio was analyzed.")
        }
        try await analyzer.finalizeAndFinish(through: end)
        let text = try await output.value
        print("Transcript: \(text)")
        let normalized = text.lowercased()
        guard normalized.contains("keeps my voice on this mac"), normalized.contains("short transcription test") else {
            throw LocalFlowError.message("Expected speech-check phrases were not recognized.")
        }
        print("PASS: real on-device transcription")
        // The same words through the path Retry uses: a finished 16 kHz recording.
        file.framePosition = 0
        let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: source)
        let recording = SampleBuffer()
        recording.append(try AudioConversion(from: file.processingFormat, to: SampleBuffer.format).convert(source))
        let retried = try await preparation.transcribe(recording.contents())
        guard retried.lowercased().contains("keeps my voice on this mac"), retried.lowercased().contains("short transcription test") else {
            throw LocalFlowError.message("Retry did not recognize the kept recording: \(retried)")
        }
        print("PASS: a kept recording transcribes again")
        print(String(format: "Audio duration: %.2f s; file analysis and finalization: %.2f s", Double(file.length) / file.processingFormat.sampleRate, Date().timeIntervalSince(started)))
    }
}
