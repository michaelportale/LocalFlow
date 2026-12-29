import Foundation

struct DictationSession {
    enum Phase { case idle, recording, finishing }
    private(set) var phase: Phase = .idle
    private(set) var text = ""
    private(set) var id: UUID?
    mutating func start() -> UUID? {
        guard phase == .idle else { return nil }
        let next = UUID()
        id = next
        text = ""
        phase = .recording
        return next
    }
    mutating func update(id: UUID, text: String) -> Bool {
        guard self.id == id, phase != .idle else { return false }
        self.text = text
        return true
    }
    mutating func stop() -> UUID? {
        guard phase == .recording else { return nil }
        phase = .finishing
        return id
    }
    mutating func complete(id: UUID, text: String) -> String? {
        guard update(id: id, text: text) else { return nil }
        phase = .idle
        self.id = nil
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
    mutating func fail(id: UUID) {
        guard self.id == id else { return }
        cancel()
    }
    mutating func cancel() {
        phase = .idle
        id = nil
    }
}
struct InsertionContext {
    let accessibility: Bool
    let sameApp: Bool
    let sameField: Bool
    let secureField: Bool
    var canInsert: Bool { accessibility && sameApp && sameField && !secureField }
}
func shouldRestoreClipboard(stagedCount: Int, currentCount: Int) -> Bool {
    stagedCount == currentCount
}
/// Ends every failure message whose audio can still be transcribed.
let keptRecordingNote = "Your recording is kept. Choose Retry."
