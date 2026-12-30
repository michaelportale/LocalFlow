import Foundation
import AVFoundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

// Catch duplicate completion, stale callbacks, and accidental pasting of failed partials.
var session = DictationSession()
let firstID = session.start()
check(firstID != nil, "idle session can start a recording")
let first = firstID!
check(session.start() == nil, "cannot start a second concurrent recording")
check(session.update(id: first, text: "Hello"), "recording accepts partial text")
check(session.stop() == first, "stop enters finalization")
check(session.start() == nil, "cannot restart before finalization")
check(session.complete(id: first, text: "Hello world.") == "Hello world.", "final result is available for insertion")
check(session.complete(id: first, text: "Duplicate") == nil, "duplicate result cannot paste twice")
let second = session.start()!
check(!session.update(id: first, text: "Stale"), "stale callback cannot overwrite new text")
check(session.complete(id: first, text: "Stale") == nil, "stale final cannot finish a newer session")
check(session.update(id: second, text: "Partial"), "new session receives text")
session.fail(id: second)
check(session.text == "Partial" && session.phase == .idle, "failure retains partial text for manual recovery")
check(session.complete(id: second, text: "Late final") == nil, "failure prevents later auto insertion")
let third = session.start()!
_ = session.update(id: third, text: "  \n")
check(session.complete(id: third, text: "  \n") == nil, "empty result cannot be pasted")
let fourth = session.start()!
session.cancel()
check(session.complete(id: fourth, text: "Cancelled") == nil, "cancelled recording cannot paste")
let fifth = session.start()!
session.fail(id: fourth)
check(session.id == fifth, "failure from an old recording cannot cancel the current one")
check(session.text.isEmpty, "new recording clears old transcript")
check(session.complete(id: fifth, text: "  Café 👋\n") == "  Café 👋\n", "transcription wording and whitespace are preserved")

let safe = InsertionContext(accessibility: true, sameApp: true, sameField: true, secureField: false)
check(safe.canInsert, "unchanged ordinary field permits insertion")
check(!InsertionContext(accessibility: false, sameApp: true, sameField: true, secureField: false).canInsert, "missing accessibility blocks insertion")
check(!InsertionContext(accessibility: true, sameApp: false, sameField: true, secureField: false).canInsert, "switching apps blocks insertion")
check(!InsertionContext(accessibility: true, sameApp: true, sameField: false, secureField: false).canInsert, "switching fields blocks insertion")
check(!InsertionContext(accessibility: true, sameApp: true, sameField: true, secureField: true).canInsert, "password field blocks insertion")
check(shouldRestoreClipboard(stagedCount: 4, currentCount: 4), "unchanged staged clipboard can be restored")
check(!shouldRestoreClipboard(stagedCount: 4, currentCount: 5), "new user copy must survive clipboard cleanup")
check(MicrophoneIndicatorState.resolve(isOn: false, phase: .idle) == .off, "idle microphone shows off")
check(MicrophoneIndicatorState.resolve(isOn: false, phase: .recording) == .starting, "preparation cannot claim the microphone is on")
check(MicrophoneIndicatorState.resolve(isOn: true, phase: .recording) == .on, "running microphone shows on")
check(MicrophoneIndicatorState.resolve(isOn: false, phase: .finishing) == .finishing, "finalization shows the microphone is off")
check(MicrophoneIndicatorState.resolve(isOn: true, phase: .idle) == .on, "actual microphone state takes priority over session phase")
check(MicrophoneIndicatorState.starting.title == "Starting" && MicrophoneIndicatorState.starting.detail(target: "Codex") == "Mic off · Codex", "starting pill never implies microphone capture")
check(MicrophoneIndicatorState.on.title == "Listening" && MicrophoneIndicatorState.on.detail(target: "Codex") == "Codex", "listening pill identifies the destination")
check(MicrophoneIndicatorState.finishing.title == "Finishing" && MicrophoneIndicatorState.finishing.detail(target: nil) == "Mic off", "finishing pill makes stopped microphone explicit")
check(!MicrophoneIndicatorState.off.isVisible && MicrophoneIndicatorState.on.isVisible, "idle pill is hidden while actual microphone activity stays visible")
let insertedFeedback = IndicatorFeedback.resolve("Inserted transcript into the original text field.", target: "Codex")
check(insertedFeedback.kind == .success && insertedFeedback.title == "Inserted into Codex" && insertedFeedback.duration == 1.2, "only confirmed insertion gets a brief destination receipt")
let frontFeedback = IndicatorFeedback.resolve("LocalFlow’s window is in front. Click the text field you want, then press Right Option again.")
check(frontFeedback.title == "Click your text field first" && frontFeedback.detail.contains("Mic stayed off") && frontFeedback.kind == .notice, "a refused start explains what to click instead of reporting a mic problem")
check(IndicatorFeedback.resolve("No accessible text field is focused in Notes. Click a text field, then try again.").title == "Click a text field first", "per-app capture refusals get the same plain guidance")
let copiedFeedback = IndicatorFeedback.resolve("Copied. Paste your words wherever you want.")
check(copiedFeedback.kind == .success && copiedFeedback.title == "Copied" && copiedFeedback.duration == 1.2, "confirmed copy gets a brief receipt")
let previewFeedback = IndicatorFeedback.resolve("Preview ready. Copy it, or use Right Option from another app to insert directly.")
check(previewFeedback.kind == .success && previewFeedback.title == "Preview ready", "preview completion never claims insertion")
for message in ["Paste sent. This editor cannot confirm insertion. Check the field; use Copy text if needed.", "Paste sent, but insertion was not confirmed. Check the field; use Copy text if needed."] {
    let feedback = IndicatorFeedback.resolve(message, target: "Codex")
    check(feedback.kind == .unconfirmed && feedback.title == "Paste sent" && feedback.detail == "Check Codex · Mic off" && feedback.duration == 5,
          "unconfirmed delivery remains distinct and visible long enough to read")
}
let pastingFeedback = IndicatorFeedback.resolve("Pasting into the original text field…", target: "Codex")
check(pastingFeedback.kind == .pending && pastingFeedback.title == "Pasting" && pastingFeedback.duration == 5, "an in-progress paste cannot become a success receipt")
let failedFeedback = IndicatorFeedback.resolve("Focus changed or field is protected. Nothing inserted; use Copy text.")
check(failedFeedback.kind == .failure && failedFeedback.title == "Couldn’t insert" && failedFeedback.duration == 5, "failed insertion points to recovery and keeps the longer duration")
for message in ["Not inserted", "Inserted transcript into the original text field. Error", "Copied failed", "Preview ready but recognition failed", "The app did not confirm insertion."] {
    let feedback = IndicatorFeedback.resolve(message)
    check(feedback.kind != .success && feedback.duration == 5, "unrecognized feedback containing success words cannot claim success")
}
check(IndicatorFeedback.resolve("Cancelled. Nothing was inserted. Any text remains here until your next recording.").kind == .notice, "cancellation is neutral and never an insertion success")
let keptFeedback = IndicatorFeedback.resolve("Final result timed out. Nothing was inserted. \(keptRecordingNote)")
check(keptFeedback.kind == .failure && keptFeedback.title == "Recording kept" && keptFeedback.detail.contains("retry"), "a failure that kept the audio says how to get the words back")
let recoveredFeedback = IndicatorFeedback.resolve("Recording recovered. Nothing was inserted; use Copy text.")
check(recoveredFeedback.kind == .success && recoveredFeedback.title == "Recording recovered" && recoveredFeedback.duration == 5, "a recovered recording never claims insertion")
let shortened = IndicatorFeedback.resolve("Inserted transcript into the original text field.", target: "Codex", microphoneChanged: true)
check(shortened.title == "Inserted into Codex" && shortened.detail.hasPrefix("Microphone changed") && shortened.duration == 5, "an early finish is not reported as an ordinary insertion")
check(IndicatorFeedback.resolve("Pasting into the original text field…", microphoneChanged: true) == IndicatorFeedback.resolve("Pasting into the original text field…"), "an in-progress paste stays an in-progress paste")
print("PASS: \(checks) behavioral checks")

// Catch wrong resampling ratios, silent samples, and reuse of the audio tap's memory.
let natural = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
let speech = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
let conversion = try AudioConversion(from: natural, to: speech)
let buffer = AVAudioPCMBuffer(pcmFormat: natural, frameCapacity: 4800)!
buffer.frameLength = 4800
var frames = 0
var peak: Float = 0
for _ in 0..<10 {
    for frame in 0..<4800 { buffer.floatChannelData![0][frame] = 0.25 * sin(Float(frame) * 2 * .pi * 440 / 48_000) }
    let output = try conversion.convert(buffer)
    check(output.format.sampleRate == 16_000, "speech audio uses the required sample rate")
    frames += Int(output.frameLength)
    for frame in 0..<Int(output.frameLength) { peak = max(peak, abs(output.floatChannelData![0][frame])) }
}
frames += Int(try conversion.flush().frameLength)
check(abs(frames - 16_000) <= 32, "one second of converted audio stays within 2 ms including filter padding (got \(frames) frames)")
check(peak > 0.1 && peak < 0.4, "converted speech audio retains the signal")
let identity = try AudioConversion(from: natural, to: natural)
let copied = try identity.convert(buffer)
let before = copied.floatChannelData![0][100]
buffer.floatChannelData![0][100] = -0.99
check(copied.floatChannelData![0][100] == before, "queued audio owns its samples after the microphone buffer is reused")
print("PASS: \(checks) total checks including real audio conversion (\(frames) frames)")
