import Foundation

/// Turns the user's own fixes into reviewable correction suggestions. Nothing is applied automatically.
enum CorrectionSuggestions {
    struct Suggestion: Equatable {
        var rule: CorrectionRule
        var count: Int
    }

    private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func bare(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters.union(.symbols)).lowercased()
    }

    /// Small replaced spans (1–3 words) whose replacement looks like a name or term, e.g. "Jordan Tyson" → "Jordyn Tyson".
    /// Wholesale rewrites, pure punctuation or casing of ordinary words, and deletions are ignored.
    static func derive(delivered: String, edited: String, isOrdinaryWord: (String) -> Bool = OrdinaryWords.contains) -> [CorrectionRule] {
        let a = tokens(delivered), b = tokens(edited)
        guard !a.isEmpty, !b.isEmpty, a.count <= 400, b.count <= 400 else { return [] }
        let x = a.map(bare), y = b.map(bare)
        // Longest common subsequence over normalized words.
        var lcs = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in stride(from: x.count - 1, through: 0, by: -1) {
            for j in stride(from: y.count - 1, through: 0, by: -1) {
                lcs[i][j] = x[i] == y[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        // Backtrack into hunks: maximal runs of non-matching words on either side.
        var i = 0, j = 0, changed = 0
        var hunks: [(Range<Int>, Range<Int>)] = []
        var open: (Int, Int)?
        func close() {
            guard let (si, sj) = open else { return }
            changed += max(i - si, j - sj)
            hunks.append((si..<i, sj..<j))
            open = nil
        }
        while i < x.count || j < y.count {
            if i < x.count, j < y.count, x[i] == y[j] {
                close()
                if a[i] != b[j], x[i].count > 2, b[j].contains(where: \.isUppercase), !isOrdinaryWord(x[i]) {
                    hunks.append((i..<(i + 1), j..<(j + 1)))  // casing fix of a non-dictionary word: "opengym" → "openGym"
                }
                i += 1; j += 1
            } else {
                if open == nil { open = (i, j) }
                if j >= y.count || (i < x.count && lcs[i + 1][j] >= lcs[i][j + 1]) { i += 1 } else { j += 1 }
            }
        }
        close()
        guard changed * 3 <= max(x.count, y.count) else { return [] }  // a rewrite, not a fix
        var rules: [CorrectionRule] = []
        for (heardRange, writtenRange) in hunks where (1...3).contains(heardRange.count) && (1...3).contains(writtenRange.count) {
            let writtenWords = b[writtenRange].map { $0.trimmingCharacters(in: .punctuationCharacters) }
            guard writtenWords.contains(where: { word in word.contains(where: \.isUppercase) || !isOrdinaryWord(word.lowercased()) }) else { continue }
            var heard = Array(x[heardRange]), written = writtenWords
            // A single everyday heard word ("tape") needs its unchanged neighbor to stay specific: "carnell tape".
            if heard.count == 1, isOrdinaryWord(heard[0]) {
                if heardRange.lowerBound > 0, writtenRange.lowerBound > 0 {
                    heard.insert(x[heardRange.lowerBound - 1], at: 0)
                    written.insert(b[writtenRange.lowerBound - 1].trimmingCharacters(in: .punctuationCharacters), at: 0)
                } else if heardRange.upperBound < x.count, writtenRange.upperBound < y.count {
                    heard.append(x[heardRange.upperBound])
                    written.append(b[writtenRange.upperBound].trimmingCharacters(in: .punctuationCharacters))
                } else { continue }
            }
            let line = heard.joined(separator: " ") + " -> " + written.joined(separator: " ")
            if let rule = try? CorrectionRules.parse([line], isOrdinaryWord: isOrdinaryWord).first, !rules.contains(rule) { rules.append(rule) }
        }
        return rules
    }

    // MARK: Store: one "heard -> written<TAB>count" per line, owner-only

    static let fileURL = PersonalVocabulary.fileURL.deletingLastPathComponent().appendingPathComponent("suggestions.txt")

    static func load(from url: URL = fileURL) -> [Suggestion] {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t")
            guard let rule = try? CorrectionRules.parse([String(parts[0])], isOrdinaryWord: { _ in false }).first else { return nil }
            return Suggestion(rule: rule, count: parts.count > 1 ? Int(parts[1]) ?? 1 : 1)
        }
    }

    /// Adds newly observed fixes, skipping rules the user already has.
    static func record(_ rules: [CorrectionRule], existing: [CorrectionRule], to url: URL = fileURL) throws {
        var all = load(from: url)
        for rule in rules where !existing.contains(where: { $0.heard.lowercased() == rule.heard.lowercased() }) {
            if let index = all.firstIndex(where: { $0.rule == rule }) { all[index].count += 1 } else { all.append(Suggestion(rule: rule, count: 1)) }
        }
        try save(all, to: url)
    }

    static func save(_ suggestions: [Suggestion], to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let sorted = suggestions.sorted { $0.count > $1.count }.prefix(100)
        try (sorted.map { "\($0.rule.line)\t\($0.count)" }.joined(separator: "\n") + (sorted.isEmpty ? "" : "\n")).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
