import Foundation

@main
enum ShortcutChecks {
    static var checks = 0

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func flushCallbacks() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor
    static func main() async {
        var gesture = DictationKeyGesture()
        var result = gesture.handle(.fn(down: true, otherModifiers: false), at: 0, isActive: false)
        check(result.action == .start && result.consume, "Fn down starts immediately and suppresses the standalone system action")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 0.299, isActive: true)
        check(result.action == nil && result.consume, "a short Fn tap leaves hands-free recording active")
        result = gesture.handle(.otherKey, at: 0.4, isActive: true)
        check(result.action == nil && !result.consume, "typing during hands-free dictation passes through")
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 1, isActive: true)
        check(result.action == .stop && result.consume, "a new Fn press stops an active session immediately")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 2, isActive: true)
        check(result.action == nil && result.consume, "release after stopping cannot stop twice")

        gesture = DictationKeyGesture()
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 0, isActive: false)
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 0.3, isActive: true)
        check(result.action == .stop && result.consume, "the 300 ms boundary is push-to-talk")
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 1, isActive: false)
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 1.1, isActive: true)
        check(result.action == nil && result.consume, "repeated Fn-down edges cannot toggle recording")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 2, isActive: true)
        check(result.action == .stop, "a held Fn stops on release")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 2.1, isActive: true)
        check(result.action == nil && !result.consume, "a repeated Fn-up edge cannot stop twice")

        // A chord must cancel the provisional recording and restore the native Fn edge.
        for chord in [DictationKeyGesture.Input.otherKey, .otherModifier] {
            gesture = DictationKeyGesture()
            _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 0, isActive: false)
            result = gesture.handle(chord, at: 0.1, isActive: true)
            check(result.action == .cancel && !result.consume && result.replayFnDown,
                  "Fn chords cancel their provisional session and preserve the native chord")
            result = gesture.handle(chord, at: 0.2, isActive: true)
            check(result.action == nil && !result.consume && !result.replayFnDown,
                  "repeated chord events cannot cancel or replay twice")
            result = gesture.handle(.fn(down: false, otherModifiers: false), at: 1, isActive: false)
            check(result.action == nil && !result.consume, "Fn release passes after a chord")
        }

        gesture = DictationKeyGesture()
        result = gesture.handle(.fn(down: true, otherModifiers: true), at: 0, isActive: false)
        check(result.action == nil && !result.consume, "Fn with an existing modifier never starts recording")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 1, isActive: false)
        check(result.action == nil && !result.consume, "an existing modifier chord keeps its Fn release")
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 2, isActive: false)
        result = gesture.handle(.fn(down: false, otherModifiers: true), at: 3, isActive: true)
        check(result.action == .cancel && !result.consume && result.replayFnDown,
              "modifier flags on release still classify a missed chord safely")

        gesture = DictationKeyGesture()
        result = gesture.handle(.escape(down: true), at: 0, isActive: false)
        check(result.action == nil && !result.consume, "Escape belongs to the focused app when dictation is idle")
        result = gesture.handle(.escape(down: true), at: 1, isActive: true)
        check(result.action == .cancel && result.consume, "Escape cancels active dictation")
        gesture.reset()
        result = gesture.handle(.escape(down: true), at: 1.1, isActive: false)
        check(result.action == nil && result.consume, "Escape autorepeat after cancellation remains paired")
        result = gesture.handle(.escape(down: false), at: 1.2, isActive: false)
        check(result.action == nil && result.consume, "the consumed Escape also consumes its release")
        result = gesture.handle(.escape(down: true), at: 2, isActive: false)
        check(result.action == nil && !result.consume, "a later Escape returns to the focused app")
        result = gesture.handle(.escape(down: true, otherModifiers: true), at: 2.1, isActive: true)
        check(result.action == nil && !result.consume, "modified Escape preserves system shortcuts during dictation")
        _ = gesture.handle(.escape(down: true), at: 2.2, isActive: true)
        result = gesture.handle(.escape(down: false, otherModifiers: true), at: 2.3, isActive: false)
        check(result.consume, "plain Escape keeps its consumed key-up if modifiers change before release")
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 3, isActive: false)
        result = gesture.handle(.escape(down: true), at: 3.1, isActive: true)
        check(result.action == .cancel && !result.consume && result.replayFnDown,
              "Fn-Escape remains a native chord while cancelling its provisional recording")

        gesture = DictationKeyGesture()
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 0, isActive: false)
        gesture.reset()
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 0.5, isActive: false)
        check(result.action == nil, "external cancellation cannot restart a still-held Fn")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 1, isActive: true)
        check(result.action == nil && result.consume, "external cancellation prevents a stale release stopping a later session")
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 2, isActive: false)
        check(result.action == .start, "the next physical Fn press works after external cancellation")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 3, isActive: false)
        check(result.action == nil, "failed startup cannot trigger a stop on release")

        gesture = DictationKeyGesture()
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 0, isActive: true)
        result = gesture.handle(.otherKey, at: 0.1, isActive: true)
        check(result.action == nil && !result.consume && result.replayFnDown,
              "a chord cannot cancel a session that this Fn press did not start")

        gesture = DictationKeyGesture()
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 0, isActive: false)
        result = gesture.handle(.otherKey, at: 0.1, isActive: false)
        check(result.action == .cancel, "a chord cancels its queued start before the app becomes active")

        // Fn–Space starts hands-free; Fn or Fn–Space stops it; the space never reaches the editor.
        gesture = DictationKeyGesture()
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 10, isActive: false)
        check(result.action == .start, "Fn down of Fn–Space starts recording immediately")
        result = gesture.handle(.space(down: true), at: 10.05, isActive: true)
        check(result.action == nil && result.consume && result.handsFree && !result.replayFnDown, "Fn–Space keeps the recording hands-free and swallows the space")
        result = gesture.handle(.space(down: true), at: 10.1, isActive: true)
        check(result.consume && !result.handsFree, "space autorepeat stays swallowed")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 11, isActive: true)
        check(result.action == nil && result.consume, "releasing Fn after Fn–Space does not stop a long hands-free recording")
        result = gesture.handle(.space(down: false), at: 11.05, isActive: true)
        check(result.action == nil && result.consume, "the swallowed space also swallows its key-up")
        result = gesture.handle(.space(down: true), at: 12, isActive: true)
        check(result.action == nil && !result.consume, "plain Space types normally during hands-free dictation")
        _ = gesture.handle(.space(down: false), at: 12.05, isActive: true)
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 20, isActive: true)
        check(result.action == .stop, "Fn stops hands-free dictation")
        result = gesture.handle(.space(down: true), at: 20.05, isActive: true)
        check(result.action == nil && result.consume && !result.handsFree, "Fn–Space as a stop does not restart or type a space")
        _ = gesture.handle(.fn(down: false, otherModifiers: false), at: 20.2, isActive: false)
        result = gesture.handle(.space(down: false), at: 20.25, isActive: false)
        check(result.consume, "the stopping space's key-up is swallowed after Fn is released")
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 30, isActive: false)
        result = gesture.handle(.space(down: true, otherModifiers: true), at: 30.05, isActive: true)
        check(result.action == .cancel && !result.consume && result.replayFnDown, "Fn–Shift–Space stays a native chord")
        _ = gesture.handle(.fn(down: false, otherModifiers: false), at: 30.2, isActive: false)
        gesture = DictationKeyGesture()
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 40, isActive: false)
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 40.1, isActive: true)
        check(result.handsFree, "a quick Fn tap reports hands-free mode")
        result = gesture.handle(.space(down: true), at: 41, isActive: true)
        check(!result.consume, "Space without Fn is never swallowed")

        // Fn and Space together: Space's key-down can arrive before Fn and only its key-up during the press.
        gesture = DictationKeyGesture()
        result = gesture.handle(.space(down: true), at: 60, isActive: false)
        check(!result.consume && result.action == nil, "a Space press before Fn passes through")
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 60.01, isActive: false)
        check(result.action == .start, "Fn still starts")
        result = gesture.handle(.space(down: false), at: 60.08, isActive: true)
        check(result.action == nil && result.consume && result.handsFree && !result.replayFnDown,
              "a Space release during Fn is Fn–Space: hands-free, no cancel, no replayed Fn (which opens the emoji picker)")
        result = gesture.handle(.fn(down: false, otherModifiers: false), at: 60.5, isActive: true)
        check(result.action == nil && result.consume, "releasing Fn keeps the hands-free recording")

        // When macOS briefly disables the listener, a missed Fn release must not leave push-to-talk recording.
        gesture = DictationKeyGesture()
        _ = gesture.handle(.fn(down: true, otherModifiers: false), at: 50, isActive: false)
        check(gesture.recoverMissedRelease(fnHeld: true, isActive: true) == nil, "a still-held Fn keeps recording after the listener is re-enabled")
        check(gesture.recoverMissedRelease(fnHeld: false, isActive: true) == .stop, "a Fn released while the listener was off stops push-to-talk")
        check(gesture.recoverMissedRelease(fnHeld: false, isActive: true) == nil, "recovery happens once")
        result = gesture.handle(.fn(down: true, otherModifiers: false), at: 51, isActive: false)
        check(result.action == .start, "Fn works normally after recovery")
        _ = gesture.handle(.space(down: true), at: 51.05, isActive: true)
        check(gesture.recoverMissedRelease(fnHeld: false, isActive: true) == nil, "a hands-free recording is not stopped by recovery")
        check(gesture.handle(.space(down: false), at: 52, isActive: true).consume == false, "recovery clears a pending swallowed space")

        let monitor = DictationKeyMonitor()
        var active = false
        var delivered: [String] = []
        monitor.isActive = { active }
        monitor.onStart = { delivered.append("start"); active = true }
        monitor.onStop = { delivered.append("stop"); active = false }
        monitor.onCancel = { delivered.append("cancel"); active = false; monitor.reset() }
        _ = monitor.handle(.fn(down: true, otherModifiers: false), at: 0)
        result = monitor.handle(.fn(down: false, otherModifiers: false), at: 0.4)
        check(result.action == .stop, "held release sees a pending start as active")
        check(delivered.isEmpty, "event handling never invokes app callbacks inline")
        await flushCallbacks()
        check(delivered == ["start", "stop"] && !active, "queued start and held stop execute in order")

        delivered = []
        _ = monitor.handle(.fn(down: true, otherModifiers: false), at: 1)
        result = monitor.handle(.otherKey, at: 1.1)
        check(result.action == .cancel && !result.consume, "a queued Fn chord preserves the native event")
        await flushCallbacks()
        check(delivered == ["start", "cancel"] && !active, "a queued chord cannot leave the microphone active")
        _ = monitor.handle(.fn(down: false, otherModifiers: false), at: 1.2)

        delivered = []
        _ = monitor.handle(.fn(down: true, otherModifiers: false), at: 2)
        _ = monitor.handle(.fn(down: false, otherModifiers: false), at: 2.1)
        result = monitor.handle(.fn(down: true, otherModifiers: false), at: 2.2)
        check(result.action == .stop, "a second tap sees a queued start rather than starting twice")
        await flushCallbacks()
        check(delivered == ["start", "stop"], "rapid tap toggle callbacks stay ordered")
        _ = monitor.handle(.fn(down: false, otherModifiers: false), at: 2.3)

        delivered = []
        monitor.onStart = { delivered.append("rejected") }
        _ = monitor.handle(.fn(down: true, otherModifiers: false), at: 3)
        await flushCallbacks()
        active = true
        result = monitor.handle(.fn(down: false, otherModifiers: false), at: 4)
        await flushCallbacks()
        check(result.action == nil && delivered == ["rejected"] && active,
              "a rejected start disarms release before an unrelated session can be stopped")

        active = false
        delivered = []
        _ = monitor.handle(.fn(down: true, otherModifiers: false), at: 5)
        _ = monitor.handle(.fn(down: false, otherModifiers: false), at: 5.4)
        await flushCallbacks()
        check(delivered == ["rejected"], "rejected startup discards its already queued stop")

        delivered = []
        monitor.onStart = { delivered.append("start"); active = true }
        _ = monitor.handle(.fn(down: true, otherModifiers: false), at: 6)
        monitor.reset()
        await flushCallbacks()
        check(delivered.isEmpty && !active, "external cancellation invalidates an undelivered start")
        _ = monitor.handle(.fn(down: false, otherModifiers: false), at: 6.1)

        monitor.onStart = { delivered.append("start"); monitor.reset(); active = true }
        _ = monitor.handle(.fn(down: true, otherModifiers: false), at: 7)
        await flushCallbacks()
        check(delivered == ["start", "cancel"] && !active,
              "cancellation during startup cannot leave a late-starting microphone active")
        print("PASS: \(checks) shortcut gesture checks; no event tap or microphone opened")
    }
}
