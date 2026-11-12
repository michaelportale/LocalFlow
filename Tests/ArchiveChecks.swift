import Foundation

@main
enum ArchiveChecks {
    static var checks = 0
    static func check(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func entry(_ id: String, created: Date) -> DictationArchive.Entry {
        .init(id: id, created: created, split: DictationArchive.split(for: id), duration: 1, recognizer: "parakeet", cleanupVersion: TranscriptCleanup.version,
              app: "Codex", raw: "um hello", delivered: "Hello.", edits: ["filler"], recognitionMs: 100, releaseToPasteMs: 120, outcome: nil, edited: nil)
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveChecks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var archive = DictationArchive(directory: root)
        let now = Date()
        let samples = [Float](repeating: 0.25, count: 16_000)
        try archive.save(entry("a", created: now.addingTimeInterval(-300)), samples: samples)
        try archive.save(entry("b", created: now.addingTimeInterval(-200)), samples: samples)
        try archive.save(entry("c", created: now.addingTimeInterval(-100)), samples: samples)
        check(archive.entries().map(\.id) == ["a", "b", "c"], "saved dictations list oldest first")
        let wav = try Data(contentsOf: root.appendingPathComponent("a.wav"))
        check(wav.count == 44 + 32_000 && wav.prefix(4) == Data("RIFF".utf8), "audio is 16 kHz mono 16-bit WAV")
        let mode = (try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("a.wav").path)[.posixPermissions] as? NSNumber)?.intValue
        let dirMode = (try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue
        check(mode == 0o600 && dirMode == 0o700, "files are owner-only")
        check(archive.usage().count == 3 && archive.usage().bytes > 96_000, "usage reports count and bytes")

        try archive.update("b") { $0.outcome = "Inserted"; $0.edited = "Hello there." }
        check(archive.entries()[1].outcome == "Inserted" && archive.entries()[1].edited == "Hello there.", "later outcome and edits update the entry")

        try "a round-1\n".write(to: root.appendingPathComponent("consumed.txt"), atomically: true, encoding: .utf8)
        check(try archive.prune(now: now) == 1 && archive.entries().map(\.id) == ["b", "c"], "a consumed dictation is deleted on the next prune")
        check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("a.wav").path), "consumed audio is gone")

        archive.maxAge = 150
        check(try archive.prune(now: now) == 1 && archive.entries().map(\.id) == ["c"], "unreviewed dictations past the age cap are deleted")
        archive.maxAge = 30 * 86_400
        try archive.save(entry("d", created: now), samples: samples)
        archive.maxBytes = 40_000
        check(try archive.prune(now: now) == 1 && archive.entries().map(\.id) == ["d"], "over the size cap, the oldest go first")
        try archive.deleteAll()
        check(archive.entries().isEmpty && !FileManager.default.fileExists(atPath: root.path), "delete all removes the store")
        let splits = (0..<200).map { DictationArchive.split(for: "id-\($0)") }
        check(splits.filter { $0 == "holdout" }.count > 70 && splits.filter { $0 == "holdout" }.count < 130, "about half are held out")
        check(DictationArchive.split(for: "same") == DictationArchive.split(for: "same"), "the split is stable")

        // Edit windows only ever read the dictated span.
        let window = EditWindow(original: "Hi team. ", range: NSRange(location: 9, length: 0))!
        check(window.span(in: "Hi team. Jordan Tyson looked great.") == "Jordan Tyson looked great.", "the dictated span is extracted")
        check(window.span(in: "Hi team. Jordyn Tyson looked great.") == "Jordyn Tyson looked great.", "an edited span is extracted")
        check(window.span(in: "") == nil && window.span(in: "Something else") == nil, "a sent or replaced field ends observation")
        let middle = EditWindow(original: "Start  end", range: NSRange(location: 6, length: 0))!
        check(middle.span(in: "Start Codex skills end") == "Codex skills", "suffix text is respected")

        check(EditWindow.isEdit(of: "Jordan Tyson looked great.", "Jordyn Tyson looked great."), "a fix of the dictation is an edit")
        check(!EditWindow.isEdit(of: "Jordan Tyson looked great.", ""), "a field cleared by Send is not an edit")
        check(!EditWindow.isEdit(of: "Jordan Tyson looked great.", "Completely different next message here"), "the next message typed into the field is not an edit")
        check(!EditWindow.isEdit(of: "I think we should ship it today.", "I think we should test it first before anything else ships."), "a new message reusing common words is not an edit")
        check(EditWindow.isEdit(of: "Send it to Carnell tape.", "Send it to Carnell Tate."), "a one-word name fix is an edit")
        let orphan = root.appendingPathComponent("orphan-test")
        let orphans = DictationArchive(directory: orphan)
        try orphans.save(entry("kept", created: now), samples: samples)
        try Data([0, 1, 2]).write(to: orphan.appendingPathComponent("lost.wav"))
        check(try orphans.prune(now: now) == 1 && !FileManager.default.fileExists(atPath: orphan.appendingPathComponent("lost.wav").path)
              && orphans.entries().map(\.id) == ["kept"], "audio without metadata cannot escape retention")

        // Suggestions come from the user's own small fixes, never from rewrites.
        let ordinary: (String) -> Bool = { ["tape", "looked", "great", "the", "and", "sent", "message", "send", "it", "now", "tyson"].contains($0) }
        check(CorrectionSuggestions.derive(delivered: "Jordan Tyson looked great.", edited: "Jordyn Tyson looked great.", isOrdinaryWord: ordinary)
              == [CorrectionRule(heard: "jordan", written: "Jordyn")], "a name fix becomes a suggestion: \(CorrectionSuggestions.derive(delivered: "Jordan Tyson looked great.", edited: "Jordyn Tyson looked great.", isOrdinaryWord: ordinary))")
        check(CorrectionSuggestions.derive(delivered: "I traded for Carnell tape.", edited: "I traded for Carnell Tate.", isOrdinaryWord: ordinary)
              == [CorrectionRule(heard: "carnell tape", written: "Carnell Tate")], "an ordinary misheard word keeps its neighbor for context")
        check(CorrectionSuggestions.derive(delivered: "Send it now.", edited: "Send it now please, and thanks.", isOrdinaryWord: { _ in true }).isEmpty, "additions of ordinary words are not corrections")
        check(CorrectionSuggestions.derive(delivered: "One two three four.", edited: "Completely different words entirely here.", isOrdinaryWord: { _ in false }).isEmpty, "a rewrite yields no suggestion")
        check(CorrectionSuggestions.derive(delivered: "open the opengym repo", edited: "open the openGym repo", isOrdinaryWord: { $0 == "open" || $0 == "the" || $0 == "repo" }) == [CorrectionRule(heard: "opengym", written: "openGym")], "a casing fix of a term is suggested")
        let store = root.appendingPathComponent("suggestions.txt")
        try CorrectionSuggestions.record([CorrectionRule(heard: "jordan", written: "Jordyn")], existing: [], to: store)
        try CorrectionSuggestions.record([CorrectionRule(heard: "jordan", written: "Jordyn")], existing: [], to: store)
        try CorrectionSuggestions.record([CorrectionRule(heard: "kalen black", written: "Kaelon Black")], existing: [CorrectionRule(heard: "Kalen Black", written: "Kaelon Black")], to: store)
        check(CorrectionSuggestions.load(from: store) == [.init(rule: CorrectionRule(heard: "jordan", written: "Jordyn"), count: 2)], "repeat fixes count up; existing rules are not re-suggested")
        print("PASS: \(checks) archive and edit-learning checks using temporary fixtures")
    }
}
