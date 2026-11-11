import Carbon
import ApplicationServices
import os

/// Session lifecycle and status messages (never transcript text): starts, stops, cancels with their cause, failures, delivery.
let eventLog = Logger(subsystem: "local.michael.LocalFlow", category: "events")

enum DictationShortcut {
    static let label = "Right Option"
    static let symbol = "⌥"
    static let fallbackLabel = "Control–Shift–D"
    static let handsFreeLabel = "Right Option + Command"
    static let keyCode = UInt32(kVK_ANSI_D)
    static let modifiers = UInt32(controlKey | shiftKey)
    /// Right Option's key code and its device-specific flag (NX_DEVICERALTKEYMASK).
    static let triggerKeyCode: Int64 = 61
    static let triggerDeviceFlag: UInt64 = 0x40
    /// Left Option's device flag, so Left Option held with Right Option counts as another modifier.
    static let leftOptionDeviceFlag: UInt64 = 0x20
}

/// Shortcut gestures. Only modifier-key edges and Escape are interpreted; nothing typed is ever swallowed except a
/// cancelling Escape, so there is nothing to race with and no stray characters.
///
/// - Hold Right Option: push-to-talk; release finishes. A quick tap or Option+key discards the provisional recording.
/// - Right Option + Command together (either order), released with no other key: hands-free. ⌥⌘ shortcuts are untouched.
/// - During hands-free, Right Option (alone or with Command) finishes.
struct DictationKeyGesture {
    enum Input: Equatable {
        /// Right Option edge. `command`: Command is down; `otherModifiers`: Shift, Control, Fn or Left Option is down.
        case trigger(down: Bool, otherModifiers: Bool, command: Bool = false)
        /// Command edge, with whether Shift, Control, Fn or Left Option is down.
        case command(down: Bool, otherModifiers: Bool = false)
        case otherKey, otherModifier
        case escape(down: Bool, otherModifiers: Bool = false)
    }
    /// `discard` ends a provisional recording silently (quick tap or Option+key); `cancel` is a user cancellation.
    enum Action { case start, stop, cancel, discard }
    struct Result {
        var action: Action? = nil
        var consume = false
        /// The recording now continues without holding a key.
        var handsFree = false
    }

    static let holdThreshold: TimeInterval = 0.3

    private struct Press {
        let began: TimeInterval
        var startedSession: Bool
        var chord: Bool
        /// Command joined this press: becomes hands-free if released with no other key.
        var handsFreeArmed = false
    }
    private var press: Press?
    private var consumedEscape = false

    mutating func handle(_ input: Input, at time: TimeInterval, isActive: Bool) -> Result {
        switch input {
        case let .trigger(down, otherModifiers, command):
            if down {
                guard press == nil else { return Result() }
                if otherModifiers {
                    press = Press(began: time, startedSession: false, chord: true)
                    return Result()
                }
                if isActive {
                    press = Press(began: time, startedSession: false, chord: false)
                    return Result(action: .stop)
                }
                press = Press(began: time, startedSession: true, chord: false, handsFreeArmed: command)
                return Result(action: .start)
            }
            guard let current = press else { return Result() }
            press = nil
            guard !current.chord, current.startedSession, isActive else { return Result() }
            if current.handsFreeArmed { return Result(handsFree: true) }
            return Result(action: time - current.began >= Self.holdThreshold ? .stop : .discard)
        case let .command(down, otherModifiers):
            guard let current = press, !current.chord, current.startedSession else { return Result() }
            if otherModifiers { return discardProvisional() }
            if down {
                press!.handsFreeArmed = true
                return Result()
            }
            guard current.handsFreeArmed, isActive else { return Result() }
            // Command released first: hands-free now; the later Right Option release does nothing.
            press!.startedSession = false
            return Result(handsFree: true)
        case .otherKey, .otherModifier:
            return discardProvisional()
        case let .escape(down, otherModifiers):
            if !down {
                defer { consumedEscape = false }
                return Result(consume: consumedEscape)
            }
            if consumedEscape { return Result(consume: true) }
            guard isActive && !otherModifiers else { return discardProvisional() }
            consumedEscape = true
            press?.startedSession = false
            return Result(action: .cancel, consume: true)
        }
    }

    /// Another key during a Right Option hold means Option+key or an ⌥⌘ shortcut, not dictation.
    private mutating func discardProvisional() -> Result {
        guard let current = press, !current.chord else { return Result() }
        press!.chord = true
        return current.startedSession ? Result(action: .discard) : Result()
    }

    /// After the event tap was disabled, a key release may have been missed. A held push-to-talk recording whose key
    /// is no longer down should stop as if released; hands-free recordings and still-held keys are unaffected.
    mutating func recoverMissedRelease(triggerHeld: Bool, isActive: Bool) -> Action? {
        guard let current = press, !triggerHeld else { return nil }
        press = nil
        guard current.startedSession, isActive, !current.chord else { return nil }
        return current.handsFreeArmed ? nil : .stop
    }

    mutating func reset() {
        // Keep the held-key edge paired, but never stop a later session on its release.
        press?.startedSession = false
    }
}

@MainActor
final class DictationKeyMonitor {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    /// A provisional recording ended without the user asking for dictation (quick tap, Option+key).
    var onDiscard: (() -> Void)?
    var onHandsFree: (() -> Void)?
    var isActive: () -> Bool = { false }
    var onAvailabilityChange: ((Bool) -> Void)?
    private(set) var isAvailable = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var gesture = DictationKeyGesture()
    private var pendingActions: [DictationKeyGesture.Action] = []
    private var deliveringAction: DictationKeyGesture.Action?
    private var deliveryScheduled = false
    private var resetGeneration: UInt64 = 0
    private var availabilityGeneration: UInt64 = 0

    @discardableResult
    func start() -> Bool {
        guard AXIsProcessTrusted() else { stop(); return false }
        if let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) {
            setAvailable(true)
            return true
        }
        stop()
        let mask = [CGEventType.flagsChanged.rawValue, CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue]
            .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { proxy, type, event, pointer in
                guard let pointer else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<DictationKeyMonitor>.fromOpaque(pointer).takeUnretainedValue()
                return MainActor.assumeIsolated { monitor.receive(proxy: proxy, type: type, event: event) }
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        setAvailable(CGEvent.tapIsEnabled(tap: tap))
        return isAvailable
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        reset()
        gesture = DictationKeyGesture()
        setAvailable(false)
    }

    func reset() {
        gesture.reset()
        pendingActions.removeAll()
        deliveringAction = nil
        resetGeneration &+= 1
    }

    func handle(_ input: DictationKeyGesture.Input, at time: TimeInterval) -> DictationKeyGesture.Result {
        let queued = deliveringAction.map { [$0] } ?? []
        let projectedActive = (queued + pendingActions).reduce(isActive()) { active, action in
            switch action {
            case .start: return true
            case .cancel, .discard: return false
            case .stop: return active
            }
        }
        let result = gesture.handle(input, at: time, isActive: projectedActive)
        if let action = result.action {
            if action == .cancel || action == .discard { eventLog.log("shortcut \(action == .cancel ? "cancel" : "discard", privacy: .public) from \(String(describing: input), privacy: .public)") }
            enqueue(action)
        }
        if result.handsFree { DispatchQueue.main.async { [weak self] in self?.onHandsFree?() } }
        return result
    }

    private func enqueue(_ action: DictationKeyGesture.Action) {
        pendingActions.append(action)
        guard !deliveryScheduled else { return }
        deliveryScheduled = true
        // AX capture and microphone setup must run after the event-tap callback returns.
        DispatchQueue.main.async { [weak self] in self?.deliverActions() }
    }

    private func deliverActions() {
        defer { deliveringAction = nil; deliveryScheduled = false }
        while !pendingActions.isEmpty {
            let action = pendingActions.removeFirst()
            deliveringAction = action
            let generation = resetGeneration
            switch action {
            case .start:
                guard !isActive() else { reset(); continue }
                onStart?()
                if generation != resetGeneration {
                    if isActive() { onCancel?() }
                } else if !isActive() {
                    reset()
                }
            case .stop:
                if isActive() { onStop?() }
            case .cancel:
                if isActive() { onCancel?() }
            case .discard:
                if isActive() { onDiscard?() }
            }
            deliveringAction = nil
        }
    }

    private func setAvailable(_ available: Bool) {
        guard isAvailable != available else { return }
        isAvailable = available
        availabilityGeneration &+= 1
        let generation = availabilityGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.availabilityGeneration == generation else { return }
            self.onAvailabilityChange?(available)
        }
    }

    private static func triggerHeld(_ flags: CGEventFlags) -> Bool {
        flags.rawValue & DictationShortcut.triggerDeviceFlag != 0
    }

    private func receive(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout, let tap {
            // macOS disables a tap whose callback was slow once. Turn it back on rather than losing the shortcut until
            // relaunch, and settle a release that may have been missed while it was off.
            CGEvent.tapEnable(tap: tap, enable: true)
            let held = Self.triggerHeld(CGEventSource.flagsState(.combinedSessionState))
            eventLog.error("shortcut listener timed out; re-enabled=\(CGEvent.tapIsEnabled(tap: tap), privacy: .public) held=\(held, privacy: .public)")
            if let action = gesture.recoverMissedRelease(triggerHeld: held, isActive: isActive()) { enqueue(action) }
            setAvailable(CGEvent.tapIsEnabled(tap: tap))
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByUserInput {
            eventLog.error("shortcut listener disabled by user input (secure input)")
            let wasActive = isActive()
            reset()
            gesture = DictationKeyGesture()
            setAvailable(false)
            if wasActive { enqueue(.cancel) }
            return Unmanaged.passUnretained(event)
        }
        let input: DictationKeyGesture.Input
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let others = !flags.intersection([.maskShift, .maskControl, .maskSecondaryFn]).isEmpty
            || flags.rawValue & DictationShortcut.leftOptionDeviceFlag != 0
        if type == .flagsChanged && keyCode == DictationShortcut.triggerKeyCode {
            input = .trigger(down: Self.triggerHeld(flags), otherModifiers: others, command: flags.contains(.maskCommand))
        } else if type == .flagsChanged && (keyCode == 54 || keyCode == 55) {
            // Right (54) or left (55) Command.
            input = .command(down: flags.contains(.maskCommand), otherModifiers: others)
        } else if type == .flagsChanged {
            input = .otherModifier
        } else if keyCode == 53 {
            input = .escape(down: type == .keyDown, otherModifiers: others || flags.contains(.maskAlternate) || flags.contains(.maskCommand))
        } else if type == .keyDown {
            input = .otherKey
        } else {
            // Key-ups (including of keys pressed before the shortcut) never form a chord.
            return Unmanaged.passUnretained(event)
        }
        let result = handle(input, at: Double(event.timestamp) / 1_000_000_000)
        return result.consume ? nil : Unmanaged.passUnretained(event)
    }

    deinit {
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }
}
