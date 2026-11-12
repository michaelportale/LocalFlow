import Foundation
import os

/// What a finished dictation delivers: the paste text plus the untouched recognizer output for recovery.
struct DeliveredTranscript: Equatable {
    let raw: String
    let text: String
    let edits: [CleanupEdit]
    /// Why the optional model step did not contribute, when it was attempted.
    let modelNote: String?
    var cleaned: Bool { raw.trimmingCharacters(in: .whitespacesAndNewlines) != text }
}

typealias RepairProposer = @Sendable (_ sentences: [String]) async -> [TranscriptCleanup.RepairProposal]

let timingLog = Logger(subsystem: "local.michael.LocalFlow", category: "timing")

/// Runs after the recognizer's final result and before insertion, while the session is still finishing.
/// It never pastes; the caller re-checks session ownership with `isCurrent` after every suspension.
@MainActor
final class TranscriptFinisher {
    var cleanup: () -> TranscriptCleanup
    var isEnabled: () -> Bool
    var proposer: RepairProposer?
    var budget: Duration

    init(cleanup: @escaping () -> TranscriptCleanup = { TranscriptCleanup() }, isEnabled: @escaping () -> Bool = { true },
         proposer: RepairProposer? = nil, budget: Duration = .milliseconds(400)) {
        self.cleanup = cleanup
        self.isEnabled = isEnabled
        self.proposer = proposer
        self.budget = budget
    }

    /// Returns nil when the session stopped being current (cancelled, failed, or replaced).
    func finish(_ raw: String, isCurrent: () -> Bool) async -> DeliveredTranscript? {
        guard isCurrent() else { return nil }
        guard isEnabled() else { return DeliveredTranscript(raw: raw, text: raw, edits: [], modelNote: nil) }
        let started = ContinuousClock.now
        let result = cleanup().clean(raw)
        var text = result.text, edits = result.edits, note: String?
        if let proposer, !result.unresolved.isEmpty {
            let sentences = result.unresolved
            let modelStart = ContinuousClock.now
            if let proposals = await Self.firstResult(within: budget, { await proposer(sentences) }) {
                guard isCurrent() else { return nil }
                for proposal in proposals {
                    if let applied = TranscriptCleanup.apply(proposal, to: text) {
                        text = applied.text
                        edits.append(applied.edit)
                    }
                }
                if !proposals.isEmpty && !edits.contains(where: { $0.kind == .repair }) { note = "Model suggestion rejected; kept your wording." }
            } else {
                guard isCurrent() else { return nil }
                note = "Model step skipped (over \(Int(Self.milliseconds(budget))) ms); kept your wording."
            }
            timingLog.log("model_ms=\(Self.milliseconds(modelStart.duration(to: .now)), privacy: .public) applied=\(note == nil, privacy: .public)")
        }
        guard isCurrent() else { return nil }
        timingLog.log("cleanup_ms=\(Self.milliseconds(started.duration(to: .now)), privacy: .public) edits=\(edits.count, privacy: .public)")
        // Cleanup never turns speech into an empty or punctuation-only paste.
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return DeliveredTranscript(raw: raw, text: raw, edits: [], modelNote: note) }
        return DeliveredTranscript(raw: raw, text: text, edits: edits, modelNote: note)
    }

    nonisolated static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    /// The operation's result, or nil if it does not finish within `budget` or the caller is cancelled.
    /// A late result is discarded; the operation is cancelled but never awaited.
    nonisolated static func firstResult<T: Sendable>(within budget: Duration, _ operation: @escaping @Sendable () async -> T) async -> T? {
        let gate = ResumeOnce<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.set(continuation)
                let work = Task { gate.resume(await operation()) }
                Task {
                    try? await Task.sleep(for: budget)
                    work.cancel()
                    gate.resume(nil)
                }
            }
        } onCancel: {
            gate.resume(nil)
        }
    }
}

private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    private var pending: T??

    func set(_ continuation: CheckedContinuation<T?, Never>) {
        lock.lock()
        if let pending {
            lock.unlock()
            continuation.resume(returning: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ value: T?) {
        lock.lock()
        guard pending == nil else { lock.unlock(); return }
        pending = .some(value)
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
