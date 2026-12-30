import AVFoundation

/// Drives the real `Dictation` with a scripted microphone and recognizer: no audio hardware, model or permission.
@MainActor
private final class ScriptedMicrophone: Microphone {
    private(set) var isRunning = false
    private(set) var configurationChanged: (@MainActor () -> Void)?
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!

    func open() throws -> AVAudioFormat { format }
    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onConfigurationChange: @escaping @MainActor () -> Void) throws {
        self.onBuffer = onBuffer
        configurationChanged = onConfigurationChange
        isRunning = true
    }
    func stop() { isRunning = false; onBuffer = nil }

    func speak(seconds: Double) {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        buffer.frameLength = 1600
        for i in 0..<1600 { buffer.floatChannelData![0][i] = 0.25 }
        for _ in 0..<Int((seconds * 10).rounded()) { onBuffer?(buffer) }
    }
    /// macOS stops the engine before it reports the change.
    func changeInput() { isRunning = false; configurationChanged?() }
}

private struct ModelFailure: LocalizedError { var errorDescription: String? { "model error" } }

@MainActor
private final class Bench {
    enum Reply { case text(String), failure, hang }
    var replies: [Reply] = []
    var heard: [Int] = []
    var microphones: [ScriptedMicrophone] = []
    var delivered: [String] = []
    var sessionAvailable = true
    private(set) var dictation: Dictation!
    /// Cancelled recognizers can still be starting when a check returns.
    private static var alive: [Bench] = []
    var microphone: ScriptedMicrophone { microphones.last! }

    init(finishLimit: TimeInterval = 5) {
        var environment = DictationEnvironment()
        environment.microphoneAllowed = { true }
        environment.usesParakeet = { true }
        environment.parakeetInstalled = { true }
        environment.prepareParakeet = {}
        environment.finishLimit = finishLimit
        environment.sessionIsAvailable = { [unowned self] in sessionAvailable }
        environment.makeMicrophone = { [unowned self] in
            microphones.append(ScriptedMicrophone())
            return microphone
        }
        environment.transcribe = { [unowned self] samples in
            heard.append(samples.count)
            switch replies.isEmpty ? .text("") : replies.removeFirst() {
            case .text(let text): return text
            case .failure: throw ModelFailure()
            case .hang:
                try await Task.sleep(for: .seconds(60))
                return "too late"
            }
        }
        dictation = Dictation(environment: environment)
        Self.alive.append(self)
        dictation.finisher.isEnabled = { false }
        dictation.onComplete = { [unowned self] in delivered.append($0.text) }
    }

    func record(seconds: Double) async throws {
        let before = microphones.count
        dictation.start()
        try await eventually("the microphone starts") { self.microphones.count > before && self.microphone.isRunning }
        microphone.speak(seconds: seconds)
    }
    func settle() async throws { try await eventually("the session ends") { self.dictation.session.phase == .idle } }
}

@MainActor private func eventually(_ what: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition() {
        guard ContinuousClock.now < deadline else { check(false, "timed out waiting until \(what)"); throw ModelFailure() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor private var failures = 0
@MainActor private func check(_ passed: Bool, _ message: String) {
    print("\(passed ? "PASS" : "FAIL"): \(message)")
    if !passed { failures += 1 }
}

@main
enum RecordingChecks {
    @MainActor static func main() async {
        let checks: [() async throws -> Void] = [
            recognitionFailure, timeout, microphoneChange, screenLock, lockWhileFinishing, repeatedFailure,
            cancelledRetry, deliberateCancel, laterRecordings, silentRetry, tooShort, unlocking, lockBeforeNotice, sleeping
        ]
        for run in checks { try? await run() }
        guard failures == 0 else { fputs("FAIL: \(failures) recording checks\n", stderr); exit(1) }
        print("PASS: recording checks; no microphone, model or UI")
    }

    @MainActor static func recognitionFailure() async throws {
        let bench = Bench()
        bench.replies = [.failure, .text("saved words")]
        try await bench.record(seconds: 2)
        bench.dictation.stop()
        try await bench.settle()
        check(bench.dictation.canRetry, "a recognition error keeps the recording")
        check(bench.dictation.message.hasSuffix(keptRecordingNote), "the message says the recording is kept")
        check(bench.delivered.isEmpty, "a failed recording delivers nothing")
        bench.dictation.retry()
        try await bench.settle()
        check(bench.delivered == ["saved words"], "Retry delivers the words")
        check(bench.heard.count == 2 && bench.heard[0] == bench.heard[1] && bench.heard[0] >= 32_000, "Retry hears the whole recording")
        check(bench.microphones.count == 1, "Retry never opens the microphone")
        check(!bench.dictation.canRetry, "a recovered recording is released")
    }

    @MainActor static func timeout() async throws {
        let bench = Bench(finishLimit: 0.05)
        bench.replies = [.hang, .text("saved words")]
        try await bench.record(seconds: 1)
        bench.dictation.stop()
        try await bench.settle()
        check(bench.dictation.canRetry, "a timeout keeps the recording")
        check(!bench.dictation.message.contains("Partial text"), "a timeout does not promise partial text that does not exist")
        bench.dictation.retry()
        try await bench.settle()
        check(bench.delivered == ["saved words"], "a timed-out recording can be retried")
    }

    @MainActor static func microphoneChange() async throws {
        let bench = Bench()
        bench.replies = [.text("before the switch")]
        try await bench.record(seconds: 2)
        bench.microphone.changeInput()
        try await bench.settle()
        check(bench.delivered == ["before the switch"], "a microphone change transcribes what was captured")
        check(bench.heard.first ?? 0 >= 32_000, "nothing captured before the change is dropped")
        check(bench.dictation.microphoneChanged, "the app can say that the recording ended early")
        bench.replies = [.text("next")]
        try await bench.record(seconds: 1)
        check(!bench.dictation.microphoneChanged, "the next recording starts without that note")
        bench.dictation.stop()
        try await bench.settle()
    }

    @MainActor static func screenLock() async throws {
        let bench = Bench()
        bench.replies = [.text("saved words")]
        try await bench.record(seconds: 2)
        bench.dictation.suspend()
        check(!bench.microphone.isRunning && bench.dictation.session.phase == .idle, "locking stops the microphone at once")
        check(bench.dictation.canRetry && bench.heard.isEmpty && bench.delivered.isEmpty, "locking keeps the recording and delivers nothing")
        bench.sessionAvailable = false
        bench.dictation.retry()
        check(bench.dictation.session.phase == .idle, "nothing is transcribed while locked")
        bench.sessionAvailable = true
        bench.dictation.resume()
        bench.dictation.retry()
        try await bench.settle()
        check(bench.delivered == ["saved words"], "the recording is available after unlocking")
    }

    @MainActor static func lockWhileFinishing() async throws {
        let bench = Bench()
        bench.replies = [.hang]
        try await bench.record(seconds: 1)
        bench.dictation.stop()
        try await eventually("recognition starts") { !bench.heard.isEmpty }
        bench.dictation.suspend()
        check(bench.dictation.canRetry && bench.delivered.isEmpty, "locking while finishing keeps the recording")
    }

    @MainActor static func repeatedFailure() async throws {
        let bench = Bench()
        bench.replies = [.failure, .failure, .text("third time")]
        try await bench.record(seconds: 1)
        bench.dictation.stop()
        try await bench.settle()
        bench.dictation.retry()
        try await bench.settle()
        check(bench.dictation.canRetry, "a failed retry can be retried")
        bench.dictation.retry()
        try await bench.settle()
        check(bench.delivered == ["third time"], "a later retry still has the audio")
    }

    @MainActor static func cancelledRetry() async throws {
        let bench = Bench()
        bench.replies = [.failure, .hang]
        try await bench.record(seconds: 1)
        bench.dictation.stop()
        try await bench.settle()
        bench.dictation.retry()
        bench.dictation.cancel()
        check(bench.dictation.canRetry, "cancelling a retry keeps the recording")
    }

    @MainActor static func deliberateCancel() async throws {
        let bench = Bench()
        try await bench.record(seconds: 2)
        bench.dictation.cancel()
        check(!bench.dictation.canRetry, "cancelling a recording discards its audio")
    }

    @MainActor static func laterRecordings() async throws {
        let bench = Bench()
        bench.replies = [.failure]
        try await bench.record(seconds: 3)
        bench.dictation.stop()
        try await bench.settle()
        try await bench.record(seconds: 1)
        bench.dictation.cancel()
        check(bench.dictation.canRetry, "a cancelled later recording leaves the kept one alone")
        bench.replies = [.text("new words")]
        try await bench.record(seconds: 1)
        bench.dictation.stop()
        try await bench.settle()
        check(bench.delivered == ["new words"] && bench.dictation.canRetry, "a later delivered dictation leaves the kept recording alone")
        bench.replies = [.text("old words")]
        bench.dictation.retry()
        try await bench.settle()
        check(bench.heard.last ?? 0 >= 48_000 && bench.delivered.last == "old words", "the kept recording is still the one that failed")
    }

    @MainActor static func silentRetry() async throws {
        let bench = Bench()
        bench.replies = [.failure, .text("")]
        try await bench.record(seconds: 1)
        bench.dictation.stop()
        try await bench.settle()
        bench.dictation.retry()
        try await bench.settle()
        check(!bench.dictation.canRetry && bench.delivered.isEmpty, "a recording with no speech in it is not offered forever")
    }

    @MainActor static func lockBeforeNotice() async throws {
        let bench = Bench()
        bench.replies = [.text("private words")]
        try await bench.record(seconds: 1)
        bench.sessionAvailable = false
        bench.dictation.stop()
        try await bench.settle()
        check(bench.delivered.isEmpty && bench.dictation.canRetry, "nothing is delivered behind the lock screen, even before its notice arrives")
        bench.dictation.start()
        check(bench.dictation.session.phase == .idle, "recording cannot start behind the lock screen before its notice arrives")
    }

    @MainActor static func sleeping() async throws {
        let bench = Bench()
        bench.dictation.suspend(untilWake: true)
        bench.dictation.start()
        check(bench.dictation.session.phase == .idle, "recording cannot start while the Mac is going to sleep")
        bench.dictation.cancel()
        bench.sessionAvailable = false
        check(!bench.dictation.resume(afterWake: true), "waking behind the lock screen waits for the unlock")
        bench.sessionAvailable = true
        check(bench.dictation.resume(), "unlocking after sleep allows dictation")
    }

    @MainActor static func tooShort() async throws {
        let bench = Bench()
        try await bench.record(seconds: 0.2)
        bench.dictation.suspend()
        check(!bench.dictation.canRetry && !bench.dictation.message.contains(keptRecordingNote), "a stray tap is not offered for retry")
    }

    @MainActor static func unlocking() async throws {
        let bench = Bench()
        bench.dictation.suspend()
        bench.sessionAvailable = false
        bench.dictation.resume()
        bench.dictation.start()
        check(bench.dictation.session.phase == .idle, "waking behind the lock screen does not allow recording")
        bench.sessionAvailable = true
        bench.dictation.start()
        check(bench.dictation.session.phase == .recording, "a missed unlock notice cannot block dictation")
        bench.dictation.cancel()
    }
}
