import Carbon
import ApplicationServices

enum DictationShortcut {
    static let label = "Fn / Globe"
    static let symbol = "🌐"
    static let fallbackLabel = "Control–Shift–D"
    static let handsFreeLabel = "Fn–Space"
    static let keyCode = UInt32(kVK_ANSI_D)
    static let modifiers = UInt32(controlKey | shiftKey)
}

struct DictationKeyGesture {
    enum Input {
        case fn(down: Bool, otherModifiers: Bool)
        case otherKey, otherModifier
        case escape(down: Bool, otherModifiers: Bool = false)
        case space(down: Bool, otherModifiers: Bool = false)
    }
    enum Action { case start, stop, cancel }
    struct Result {
        var action: Action? = nil
        var consume = false
        var replayFnDown = false
        /// The session this press started continues without holding Fn.
        var handsFree = false
    }

    private struct Press {
        let began: TimeInterval
        var startedSession: Bool
        var chord: Bool
    }
    private var press: Press?
    private var consumedEscape = false
    private var consumedSpace = false

    mutating func handle(_ input: Input, at time: TimeInterval, isActive: Bool) -> Result {
        switch input {
        case let .fn(down, otherModifiers):
            if down {
                if let press {
                    return otherModifiers ? chord() : Result(consume: !press.chord)
                }
                press = Press(began: time, startedSession: !isActive && !otherModifiers, chord: otherModifiers)
                guard !otherModifiers else { return Result() }
                return Result(action: isActive ? .stop : .start, consume: true)
            }
            guard let press else { return Result() }
            defer { self.press = nil }
            if otherModifiers { return chord() }
            guard !press.chord else { return Result() }
            let held = time - press.began >= 0.3
            let shouldStop = press.startedSession && isActive && held
            return Result(action: shouldStop ? .stop : nil, consume: true, handsFree: press.startedSession && isActive && !held)
        case let .space(down, otherModifiers):
            // Fn–Space: the recording this Fn press started keeps going hands-free; Fn or Fn–Space stops it.
            if down, let current = press, !current.chord, !otherModifiers {
                press?.startedSession = false
                consumedSpace = true
                return Result(consume: true, handsFree: current.startedSession && isActive)
            }
            if consumedSpace {
                if !down { consumedSpace = false }
                return Result(consume: true)
            }
            return chord()
        case .otherKey, .otherModifier:
            return chord()
        case let .escape(down, otherModifiers):
            if press != nil { return chord() }
            if !down {
                defer { consumedEscape = false }
                return Result(consume: consumedEscape)
            }
            if consumedEscape { return Result(consume: true) }
            guard isActive && !otherModifiers else { return Result() }
            consumedEscape = true
            return Result(action: .cancel, consume: true)
        }
    }

    private mutating func chord() -> Result {
        guard let press, !press.chord else { return Result() }
        self.press?.chord = true
        return Result(action: press.startedSession ? .cancel : nil, replayFnDown: true)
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
    var onHandsFree: (() -> Void)?
    var isActive: () -> Bool = { false }
    var onAvailabilityChange: ((Bool) -> Void)?
    private(set) var isAvailable = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var gesture = DictationKeyGesture()
    private var pendingFnDown: CGEvent?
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
        // 14 is the system-defined event type used by brightness/media Fn chords.
        let mask = [CGEventType.flagsChanged.rawValue, CGEventType.keyDown.rawValue,
                    CGEventType.keyUp.rawValue, 14].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1) }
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
        pendingFnDown = nil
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
            case .cancel: return false
            case .stop: return active
            }
        }
        let result = gesture.handle(input, at: time, isActive: projectedActive)
        if let action = result.action { enqueue(action) }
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

    private func receive(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let wasActive = isActive()
            reset()
            gesture = DictationKeyGesture()
            pendingFnDown = nil
            setAvailable(false)
            if wasActive { enqueue(.cancel) }
            return Unmanaged.passUnretained(event)
        }
        let input: DictationKeyGesture.Input
        let isFnEdge = type == .flagsChanged && event.getIntegerValueField(.keyboardEventKeycode) == 63
        let fnDown = event.flags.contains(.maskSecondaryFn)
        let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        let otherModifiers = !event.flags.intersection(modifiers).isEmpty
        if isFnEdge {
            input = .fn(down: fnDown, otherModifiers: otherModifiers)
        } else if type == .flagsChanged {
            input = .otherModifier
        } else if (type == .keyDown || type == .keyUp) && event.getIntegerValueField(.keyboardEventKeycode) == 53 {
            input = .escape(down: type == .keyDown, otherModifiers: otherModifiers)
        } else if (type == .keyDown || type == .keyUp) && event.getIntegerValueField(.keyboardEventKeycode) == 49 {
            input = .space(down: type == .keyDown, otherModifiers: otherModifiers)
        } else {
            input = .otherKey
        }
        let result = handle(input, at: Double(event.timestamp) / 1_000_000_000)
        if isFnEdge && fnDown && result.consume && pendingFnDown == nil {
            pendingFnDown = event.copy()
        }
        if result.replayFnDown, let pendingFnDown {
            // Restore the suppressed modifier before delivering its native chord downstream.
            pendingFnDown.tapPostEvent(proxy)
            self.pendingFnDown = nil
        }
        if isFnEdge && !fnDown { pendingFnDown = nil }
        return result.consume ? nil : Unmanaged.passUnretained(event)
    }

    deinit {
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }
}
