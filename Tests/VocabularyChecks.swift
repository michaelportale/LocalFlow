import Foundation

@main
enum VocabularyChecks {
    static var checks = 0
    static func check(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); check(false, message) } catch { check(true, message) }
    }
    static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func main() throws {
        let clean = try PersonalVocabulary.normalized(["  AlphaFlow  ", "alphaflow", "", "Jane\t  Example", "Caf\u{e9}", "Cafe\u{301}"])
        check(clean == ["AlphaFlow", "Jane Example", "Café"], "normalize whitespace and Unicode, deduplicate without losing first spelling")
        rejects("reject more than 100 distinct terms") { _ = try PersonalVocabulary.normalized((1...101).map { "Term \($0)" }) }
        rejects("reject a multiline term instead of introducing another file record") { _ = try PersonalVocabulary.normalized(["One\nTwo"]) }
        rejects("reject a paragraph-length hint") { _ = try PersonalVocabulary.normalized([String(repeating: "a", count: 81)]) }
        check(try PersonalVocabulary.normalized(Array(repeating: "Same", count: 101)) == ["Same"], "limit counts normalized unique terms")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VocabularyChecks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("support/vocabulary.txt")
        check(try PersonalVocabulary.load(from: file).isEmpty, "missing dictionary is empty")
        try PersonalVocabulary.save(["AlphaFlow", "Jane Example"], to: file)
        check(try PersonalVocabulary.load(from: file) == ["AlphaFlow", "Jane Example"], "saved terms round-trip in order")
        let before = try Data(contentsOf: file)
        rejects("oversized save fails") { try PersonalVocabulary.save((1...101).map { "Term \($0)" }, to: file) }
        check(try Data(contentsOf: file) == before, "failed save preserves existing file")
        try Data([0xff, 0xfe, 0xff]).write(to: file)
        rejects("invalid UTF-8 cannot silently disable the dictionary") { _ = try PersonalVocabulary.load(from: file) }

        let vault = root.appendingPathComponent("vault"), projects = root.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try write("---\naliases: [Wrong Spelling, Everyday Words]\n---\n# GLE - Jane Example\nPrivate body words never become hints.\n## Secret Person\n", to: vault.appendingPathComponent("Areas/GLE Fantasy/Players/GLE - Jane Example.md"))
        try write("# GLE - Player Index\n", to: vault.appendingPathComponent("Areas/GLE Fantasy/Players/GLE - Player Index.md"))
        try write("# Rejected Secret\n", to: vault.appendingPathComponent("Areas/GLE Fantasy/Players/credentials-note.md"))
        try write("# ProjectBeta\n", to: vault.appendingPathComponent("Projects/ProjectBeta/ProjectBeta - Home.md"))
        try write("# Archived Name\n", to: vault.appendingPathComponent("Projects/_archived/Archived Name.md"))
        try write("# AlphaFlow\n\nOrdinary body text.\n## Other Person\n", to: projects.appendingPathComponent("alpha/README.md"))
        try write("# Hidden Product\n", to: projects.appendingPathComponent(".hidden/README.md"))
        try write("# Dependency Product\n", to: projects.appendingPathComponent("node_modules/pkg/README.md"))
        try write("# Archive Product\n", to: projects.appendingPathComponent("archive/README.md"))
        let external = root.appendingPathComponent("external.md")
        try write("# External Person\n", to: external)
        try FileManager.default.createSymbolicLink(at: vault.appendingPathComponent("Areas/GLE Fantasy/Players/GLE - Linked Person.md"), withDestinationURL: external)
        let found = try PersonalVocabulary.importCandidates(vaultURL: vault, projectsURL: projects)
        check(found == ["AlphaFlow", "Jane Example", "ProjectBeta"], "imports canonical metadata, rejects aliases, body headings, secrets, indexes, excluded trees and symlinks")
        check(try PersonalVocabulary.importCandidates(vaultURL: vault, projectsURL: projects) == found, "extraction order is deterministic")
        let merged = try PersonalVocabulary.normalized(["UserTerm", "alphaflow"] + found)
        check(merged == ["UserTerm", "alphaflow", "Jane Example", "ProjectBeta"], "merging candidates preserves custom terms and their spelling")
        let linkedFile = root.appendingPathComponent("linked-vocabulary.txt")
        try FileManager.default.createSymbolicLink(at: linkedFile, withDestinationURL: external)
        rejects("saving cannot overwrite a symlink destination") { try PersonalVocabulary.save(["Changed"], to: linkedFile) }
        check(try String(contentsOf: external, encoding: .utf8) == "# External Person\n", "refused save preserves the linked file")
        let linkedVault = root.appendingPathComponent("linked-vault")
        try FileManager.default.createSymbolicLink(at: linkedVault, withDestinationURL: vault)
        rejects("a symlink source root is refused") { _ = try PersonalVocabulary.importCandidates(vaultURL: linkedVault, projectsURL: projects) }
        let crowded = root.appendingPathComponent("crowded")
        try FileManager.default.createDirectory(at: crowded, withIntermediateDirectories: true)
        for index in 0...512 { try write("", to: crowded.appendingPathComponent("entry-\(index).txt")) }
        rejects("directory enumeration has a visible size limit") { _ = try PersonalVocabulary.importCandidates(vaultURL: vault, projectsURL: crowded) }
        print("PASS: \(checks) vocabulary checks using temporary fixtures; no personal sources or speech model opened")
    }
}
