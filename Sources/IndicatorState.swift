enum MicrophoneIndicatorState: Equatable {
    case off, starting, on, finishing
    var title: String {
        switch self {
        case .off: return "Mic off"
        case .starting: return "Starting"
        case .on: return "Listening"
        case .finishing: return "Finishing"
        }
    }
    var isVisible: Bool { self != .off }
    func detail(target: String?) -> String {
        if self == .on { return target ?? "Your text field" }
        return target.map { "Mic off · \($0)" } ?? "Mic off"
    }
    static func resolve(isOn: Bool, phase: DictationSession.Phase) -> Self {
        if isOn { return .on }
        switch phase {
        case .idle: return .off
        case .recording: return .starting
        case .finishing: return .finishing
        }
    }
}

struct IndicatorFeedback: Equatable {
    enum Kind { case success, pending, unconfirmed, notice, failure }
    let title: String
    let detail: String
    var duration: Double = 5
    var kind: Kind = .failure

    static func resolve(_ message: String, target: String? = nil, microphoneChanged: Bool = false) -> Self {
        var feedback = resolve(message, target: target)
        // The words are only the part spoken before the microphone changed, so say so for long enough to read.
        if microphoneChanged && feedback.kind != .pending && !message.hasSuffix(keptRecordingNote) {
            feedback = Self(title: feedback.title, detail: "Microphone changed · Recording ended early", kind: feedback.kind)
        }
        return feedback
    }

    private static func resolve(_ message: String, target: String?) -> Self {
        if message.hasPrefix("No accessible text field is focused") {
            return Self(title: "Click a text field first", detail: "Mic stayed off", kind: .notice)
        }
        if message.hasSuffix(keptRecordingNote) {
            return Self(title: "Recording kept", detail: "Mic off · Open LocalFlow to retry")
        }
        switch message {
        case "Recording recovered. Nothing was inserted; use Copy text.":
            return Self(title: "Recording recovered", detail: "Mic off · Copy text in LocalFlow", kind: .success)
        case "Inserted transcript into the original text field.":
            return Self(title: target.map { "Inserted into \($0)" } ?? "Inserted", detail: "Mic off", duration: 1.2, kind: .success)
        case "Copied. Paste your words wherever you want.":
            return Self(title: "Copied", detail: "Mic off", duration: 1.2, kind: .success)
        case "Preview ready. Copy it, or use Right Option from another app to insert directly.":
            return Self(title: "Preview ready", detail: "Mic off · Text stays in LocalFlow", duration: 1.2, kind: .success)
        case "Pasting into the original text field…":
            return Self(title: "Pasting", detail: target.map { "Mic off · \($0)" } ?? "Mic off", kind: .pending)
        case "Transcript ready.":
            return Self(title: "Finishing", detail: "Mic off", kind: .pending)
        case "Previous paste is still finishing. Use Copy text.", "The previous paste is finishing. Try again in a moment.":
            return Self(title: "Finishing paste", detail: "Mic off · Try again in a moment", kind: .pending)
        case "Paste sent. This editor cannot confirm insertion. Check the field; use Copy text if needed.",
             "Paste sent, but insertion was not confirmed. Check the field; use Copy text if needed.":
            return Self(title: "Paste sent", detail: "Check \(target ?? "your text field") · Mic off", kind: .unconfirmed)
        case "Focus changed or field is protected. Nothing inserted; use Copy text.",
             "Could not verify the text selection. Nothing inserted; use Copy text.",
             "The text or selection changed. Nothing inserted; use Copy text.",
             "Text ready. Automatic insertion needs Accessibility and a focused text field. Use Copy text.",
             "Clipboard could not be preserved. Nothing inserted; use Copy text.",
             "Could not prepare paste. Use Copy text.", "Could not stage paste. Use Copy text.":
            return Self(title: "Couldn’t insert", detail: "Mic off · Copy text in LocalFlow")
        case "LocalFlow’s window is in front. Click the text field you want, then press Right Option again.":
            return Self(title: "Click your text field first", detail: "LocalFlow was in front · Mic stayed off", kind: .notice)
        case "Focus an editable text field in another app before dictating.",
             "No editable text field is focused. Click where you want to type, then try again.":
            return Self(title: "Click a text field first", detail: "Mic stayed off", kind: .notice)
        case "No speech recognized. Nothing was inserted.":
            return Self(title: "No speech detected", detail: "Mic off · Try again")
        case "Cancelled. Nothing was inserted. Any text remains here until your next recording.":
            return Self(title: "Cancelled", detail: "Mic off", kind: .notice)
        case "Microphone access is allowed.", "Accessibility is allowed.":
            return Self(title: "Access allowed", detail: "Mic off", kind: .notice)
        default:
            return Self(title: "Check LocalFlow", detail: "Mic off · Open for details")
        }
    }
}
