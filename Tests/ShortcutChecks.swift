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

    typealias G = DictationKeyGesture
    static let down = G.Input.trigger(down: true, otherModifiers: false)
    static let up = G.Input.trigger(down: false, otherModifiers: false)

    @MainActor
    static func main() async {
        // Hold to talk.
        var gesture = G()
        var result = gesture.handle(down, at: 0, isActive: false)
        check(result.action == .start && !result.consume, "Right Option down starts immediately and is never swallowed")
        result = gesture.handle(up, at: 0.3, isActive: true)
        check(result.action == .stop && !result.consume, "releasing after the 300 ms boundary finishes push-to-talk")
        check(gesture.handle(up, at: 0.4, isActive: false).action == nil, "a repeated release cannot stop twice")

        // Right Option + Command (either order, released cleanly) is hands-free; Right Option finishes.
        let cmdDown = G.Input.command(down: true), cmdUp = G.Input.command(down: false)
        gesture = G()
        check(gesture.handle(down, at: 1, isActive: false).action == .start, "Right Option starts recording immediately")
        check(gesture.handle(cmdDown, at: 1.05, isActive: true).action == nil, "adding Command arms hands-free without stopping")
        result = gesture.handle(up, at: 1.2, isActive: true)
        check(result.action == nil && result.handsFree, "releasing Right Option after ⌥⌘ keeps recording hands-free")
        check(gesture.handle(cmdUp, at: 1.25, isActive: true).action == nil, "releasing Command afterwards does nothing")
        check(gesture.handle(.otherKey, at: 2, isActive: true).action == nil, "typing during hands-free passes through")
        check(gesture.handle(down, at: 5, isActive: true).action == .stop, "a Right Option tap finishes hands-free")
        check(gesture.handle(up, at: 5.05, isActive: false).action == nil, "its release does nothing")

        gesture = G()
        check(gesture.handle(.trigger(down: true, otherModifiers: false, command: true), at: 6, isActive: false).action == .start, "Command first, then Right Option, also starts")
        result = gesture.handle(cmdUp, at: 6.2, isActive: true)
        check(result.action == nil && result.handsFree, "releasing Command first locks hands-free")
        check(gesture.handle(up, at: 6.3, isActive: true).action == nil, "the later Right Option release does not stop it")
        _ = gesture.handle(.trigger(down: true, otherModifiers: false, command: true), at: 8, isActive: true)
        check(gesture.handle(up, at: 8.1, isActive: false).action == nil, "⌥⌘ during hands-free finished it with a single stop")

        gesture = G()
        _ = gesture.handle(down, at: 9, isActive: false)
        _ = gesture.handle(cmdDown, at: 9.05, isActive: true)
        check(gesture.handle(.otherKey, at: 9.1, isActive: true).action == .discard, "⌥⌘+key shortcuts discard the provisional recording")
        check(gesture.handle(up, at: 9.2, isActive: false).action == nil && gesture.handle(cmdUp, at: 9.25, isActive: false).action == nil, "and never become hands-free")
        _ = gesture.handle(down, at: 10, isActive: false)
        check(gesture.handle(.command(down: true, otherModifiers: true), at: 10.05, isActive: true).action == .discard, "⌥⌘ with Shift or Control is a shortcut, not dictation")
        _ = gesture.handle(up, at: 10.1, isActive: false)

        // A quick Right Option tap is not a dictation (and never a double-tap gesture other apps use).
        gesture = G()
        _ = gesture.handle(down, at: 10, isActive: false)
        check(gesture.handle(up, at: 10.1, isActive: true).action == .discard, "a quick tap discards its provisional recording quietly")
        _ = gesture.handle(down, at: 10.2, isActive: false)
        check(gesture.handle(up, at: 10.25, isActive: true).action == .discard, "a second quick tap is just another discarded tap")

        // Option combinations stay native and discard the provisional recording.
        gesture = G()
        _ = gesture.handle(down, at: 20, isActive: false)
        result = gesture.handle(.otherKey, at: 20.1, isActive: true)
        check(result.action == .discard && !result.consume, "Option+letter keeps its character and drops the provisional recording")
        check(gesture.handle(up, at: 20.5, isActive: false).action == nil, "a chord's release does nothing")
        check(gesture.handle(.trigger(down: true, otherModifiers: true), at: 21, isActive: false).action == nil, "Right Option with another modifier never starts")
        check(gesture.handle(.trigger(down: false, otherModifiers: false), at: 21.5, isActive: false).action == nil, "and its release does nothing")
        _ = gesture.handle(down, at: 22, isActive: false)
        check(gesture.handle(.otherModifier, at: 22.1, isActive: true).action == .discard, "adding Shift/Command while holding discards")
        _ = gesture.handle(up, at: 22.2, isActive: false)
        gesture = G()
        _ = gesture.handle(down, at: 23, isActive: true)
        check(gesture.handle(.otherKey, at: 23.1, isActive: true).action == nil, "a chord during a press that stopped a session cancels nothing")

        // Escape.
        gesture = G()
        check(gesture.handle(.escape(down: true), at: 30, isActive: false).consume == false, "Escape belongs to the app when idle")
        result = gesture.handle(.escape(down: true), at: 31, isActive: true)
        check(result.action == .cancel && result.consume, "Escape cancels an active dictation")
        check(gesture.handle(.escape(down: true), at: 31.1, isActive: false).consume, "Escape autorepeat after cancelling stays paired")
        check(gesture.handle(.escape(down: false), at: 31.2, isActive: false).consume, "and its release is consumed")
        check(!gesture.handle(.escape(down: true, otherModifiers: true), at: 32, isActive: true).consume, "modified Escape stays a system shortcut")
        _ = gesture.handle(.escape(down: false), at: 32.1, isActive: true)
        _ = gesture.handle(down, at: 33, isActive: false)
        check(gesture.handle(.escape(down: true), at: 33.1, isActive: true).action == .cancel, "Escape while holding cancels")
        _ = gesture.handle(.escape(down: false), at: 33.15, isActive: false)
        check(gesture.handle(up, at: 33.5, isActive: false).action == nil, "the release after Escape does nothing")

        // External cancellation and a listener that macOS disabled.
        gesture = G()
        _ = gesture.handle(down, at: 40, isActive: false)
        gesture.reset()
        check(gesture.handle(up, at: 41, isActive: true).action == nil, "a stale release cannot stop a later session")
        check(gesture.handle(down, at: 42, isActive: false).action == .start, "the next press works after external cancellation")
        check(gesture.recoverMissedRelease(triggerHeld: true, isActive: true) == nil, "a still-held key keeps recording after the listener returns")
        check(gesture.recoverMissedRelease(triggerHeld: false, isActive: true) == .stop, "a release missed while the listener was off stops push-to-talk")
        check(gesture.recoverMissedRelease(triggerHeld: false, isActive: true) == nil, "recovery happens once")

        // The monitor delivers callbacks after the event returns and keeps them ordered.
        let monitor = DictationKeyMonitor()
        var active = false
        var delivered: [String] = []
        monitor.isActive = { active }
        monitor.onStart = { delivered.append("start"); active = true }
        monitor.onStop = { delivered.append("stop"); active = false }
        monitor.onCancel = { delivered.append("cancel"); active = false; monitor.reset() }
        monitor.onDiscard = { delivered.append("discard"); active = false; monitor.reset() }
        _ = monitor.handle(down, at: 0)
        check(monitor.handle(up, at: 0.4).action == .stop, "a held release sees the queued start as active")
        check(delivered.isEmpty, "event handling never invokes app callbacks inline")
        await flushCallbacks()
        check(delivered == ["start", "stop"] && !active, "queued start and stop execute in order")

        delivered = []
        _ = monitor.handle(down, at: 1)
        _ = monitor.handle(up, at: 1.05)
        await flushCallbacks()
        check(delivered == ["start", "discard"] && !active, "a quick tap starts provisionally and is discarded")

        delivered = []
        _ = monitor.handle(down, at: 2)
        _ = monitor.handle(.command(down: true), at: 2.05)
        _ = monitor.handle(up, at: 2.1)
        _ = monitor.handle(.command(down: false), at: 2.15)
        await flushCallbacks()
        check(delivered == ["start"] && active, "Right Option + Command starts hands-free")
        _ = monitor.handle(down, at: 5)
        _ = monitor.handle(up, at: 5.05)
        await flushCallbacks()
        check(delivered == ["start", "stop"] && !active, "a Right Option tap finishes")

        delivered = []
        monitor.onStart = { delivered.append("rejected") }
        _ = monitor.handle(down, at: 6)
        await flushCallbacks()
        active = true
        check(monitor.handle(up, at: 7).action == nil, "a rejected start disarms the release")
        await flushCallbacks()
        check(delivered == ["rejected"] && active, "a rejected start cannot stop an unrelated session")
        print("PASS: \(checks) shortcut gesture checks; no event tap or microphone opened")
    }
}
