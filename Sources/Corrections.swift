import Foundation

/// An explicit, user-reviewed replacement: "heard -> written". Matching is whole-phrase and case-insensitive.
struct CorrectionRule: Equatable {
    let heard: String
    let written: String
    private let regex: NSRegularExpression

    init(heard: String, written: String) {
        self.heard = heard
        self.written = written
        let words = heard.split(whereSeparator: { $0.isWhitespace || $0 == "-" }).map { NSRegularExpression.escapedPattern(for: String($0)) }
        // Never match inside a path, identifier, or longer word.
        regex = TranscriptCleanup.pattern(#"(?<![\p{L}\p{N}_./\\-])"# + words.joined(separator: #"[\s-]+"#) + #"(?![\p{L}\p{N}_/\\-]|\.[\p{L}\p{N}])"#)
    }

    static func == (a: CorrectionRule, b: CorrectionRule) -> Bool { a.heard == b.heard && a.written == b.written }

    var line: String { "\(heard) -> \(written)" }

    func apply(to text: String, edits: inout [CleanupEdit]) -> String {
        TranscriptCleanup.replace(text, regex, .rule, &edits) { _, _ in written }
    }
}

struct CorrectionRules {
    enum Failure: LocalizedError {
        case malformed(String), ordinaryWord(String), tooMany(Int), unsafePath
        var errorDescription: String? {
            switch self {
            case .malformed(let line): return "“\(line)” is not a correction. Use one rule per line: heard -> written."
            case .ordinaryWord(let word): return "“\(word)” is an ordinary word, so replacing it everywhere could change normal text. Use the longer phrase you actually hear."
            case .tooMany(let count): return "There are \(count) corrections. Keep at most 200; nothing was saved."
            case .unsafePath: return "The corrections file must be an ordinary file, not a symbolic link."
            }
        }
    }

    static let fileURL = PersonalVocabulary.fileURL.deletingLastPathComponent().appendingPathComponent("corrections.txt")
    static func backupURL(for url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("previous.txt") }

    /// Parses and validates editor lines. `isOrdinaryWord` protects common words from single-word substitutions.
    static func parse(_ lines: [String], isOrdinaryWord: (String) -> Bool = OrdinaryWords.contains) throws -> [CorrectionRule] {
        var rules: [CorrectionRule] = [], seen = Set<String>()
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.components(separatedBy: "->").count == 2 ? line.components(separatedBy: "->") : line.components(separatedBy: "→")
            guard parts.count == 2 else { throw Failure.malformed(line) }
            let heard = parts[0].split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
            let written = parts[1].split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
            guard !heard.isEmpty, !written.isEmpty, heard.count <= 80, written.count <= 80, heard != written,
                  heard.rangeOfCharacter(from: .controlCharacters) == nil, written.rangeOfCharacter(from: .controlCharacters) == nil,
                  heard.contains(where: { $0.isLetter || $0.isNumber }) else { throw Failure.malformed(line) }
            if !heard.contains(" "), isOrdinaryWord(heard.lowercased()) { throw Failure.ordinaryWord(heard) }
            if seen.insert(heard.lowercased()).inserted { rules.append(CorrectionRule(heard: heard, written: written)) }
        }
        guard rules.count <= 200 else { throw Failure.tooMany(rules.count) }
        return rules
    }

    static func load(from url: URL = fileURL) throws -> [CorrectionRule] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        try rejectLink(url)
        return try parse(String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines), isOrdinaryWord: { _ in false })
    }

    static func lines(from url: URL = fileURL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        try rejectLink(url)
        return String(try String(contentsOf: url, encoding: .utf8)).components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Saves validated rules, keeping the previous file as a one-step undo.
    static func save(_ lines: [String], to url: URL = fileURL, isOrdinaryWord: (String) -> Bool = OrdinaryWords.contains) throws {
        let rules = try parse(lines, isOrdinaryWord: isOrdinaryWord)
        try rejectLink(url)
        let backup = backupURL(for: url)
        try rejectLink(backup)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.copyItem(at: url, to: backup)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        let text = rules.map(\.line).joined(separator: "\n") + (rules.isEmpty ? "" : "\n")
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Restores the file as it was before the last save. Returns false when there is nothing to undo.
    @discardableResult
    static func undo(at url: URL = fileURL) throws -> Bool {
        let backup = backupURL(for: url)
        try rejectLink(url)
        try rejectLink(backup)
        guard FileManager.default.fileExists(atPath: backup.path) else { return false }
        let previous = try Data(contentsOf: backup)
        try previous.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try FileManager.default.removeItem(at: backup)
        return true
    }

    private static func rejectLink(_ url: URL) throws {
        if (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink { throw Failure.unsafePath }
    }
}

/// Common lowercase English words from the system word list, used to refuse broad substitutions.
enum OrdinaryWords {
    private static let words: Set<String> = {
        var set = Set<String>()
        for path in ["/usr/share/dict/words", "/usr/share/dict/web2a"] {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") where line.first?.isLowercase == true { set.insert(String(line)) }
        }
        return set
    }()
    static func contains(_ word: String) -> Bool {
        var w = word.lowercased().replacingOccurrences(of: "’", with: "'")
        // Contractions and possessives are ordinary when their base is: "who's", "don't", "we'll".
        if let apostrophe = w.firstIndex(of: "'") {
            let base = String(w[..<apostrophe])
            if ["who", "what", "it", "that", "there", "here", "he", "she", "they", "we", "you", "i", "let", "do", "does", "did", "is", "are", "was", "were",
                "has", "have", "had", "can", "could", "would", "should", "will", "wo", "ca", "ai", "is", "how", "where", "when", "why"].contains(base) { return true }
            w = base
        }
        return words.contains(w) || (w.hasSuffix("s") && words.contains(String(w.dropLast())))
    }
}

/// Repairs a near-miss of a multiword name from the user's vocabulary, e.g. "Carnell tape" → "Carnell Tate".
/// It needs an anchor: a distinctive word of the name (not an ordinary dictionary word) heard exactly.
/// Every other word must be the same or a close spelling with the same first letter. Single names only fix casing.
struct NameTerm {
    let term: String
    private let words: [String]
    private let anchors: Set<Int>

    init?(_ term: String, isOrdinaryWord: (String) -> Bool) {
        let parts = term.split(separator: " ").map(String.init)
        guard (1...3).contains(parts.count), parts.allSatisfy({ $0.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" } }),
              parts.contains(where: { $0.contains(where: \.isUppercase) }) else { return nil }
        let anchors = Set(parts.indices.filter { parts[$0].count >= 4 && !isOrdinaryWord(parts[$0].lowercased()) })
        guard parts.count > 1 || !anchors.isEmpty else { return nil }
        self.term = term
        words = parts.map { $0.lowercased() }
        self.anchors = anchors
    }

    var count: Int { words.count }
    var initial: Character? { words.first?.first }

    /// One pass over the text for all names: tokens are computed once, longer names win, matches never overlap.
    static func apply(_ names: [NameTerm], to text: String, edits: inout [CleanupEdit]) -> String {
        guard !names.isEmpty else { return text }
        let tokens = TranscriptCleanup.allWords(in: text)
        let ns = text as NSString
        let byInitial = Dictionary(grouping: names, by: { $0.initial })
        func whitespaceBetween(_ a: TranscriptCleanup.Word, _ b: TranscriptCleanup.Word) -> Bool {
            (NSMaxRange(a.range)..<b.range.location).allSatisfy { index in
                let c = ns.character(at: index)
                return c == 32 || c == 9
            }
        }
        var replacements: [(NSRange, String)] = []
        var i = 0
        while i < tokens.count {
            var matched: NameTerm?
            for name in byInitial[tokens[i].norm.first] ?? [] where i + name.count <= tokens.count {
                let window = tokens[i..<(i + name.count)]
                guard zip(window, window.dropFirst()).allSatisfy(whitespaceBetween), name.matches(window.map(\.norm)) else { continue }
                if matched == nil || name.count > matched!.count { matched = name }
            }
            guard let name = matched else { i += 1; continue }
            let range = NSRange(location: tokens[i].range.location, length: NSMaxRange(tokens[i + name.count - 1].range) - tokens[i].range.location)
            replacements.append((range, name.term))
            i += name.count
        }
        let result = NSMutableString(string: text)
        for (range, term) in replacements.reversed() {
            let before = ns.substring(with: range)
            guard before != term else { continue }
            result.replaceCharacters(in: range, with: term)
            edits.append(CleanupEdit(kind: .term, before: before, after: term))
        }
        return result as String
    }

    private func matches(_ heard: [String]) -> Bool {
        var fuzzy = false
        for (index, word) in words.enumerated() {
            if heard[index] == word { continue }
            guard let a = heard[index].first, let b = word.first, a == b,
                  Self.distance(heard[index], word) <= max(1, word.count / 4) else { return false }
            fuzzy = true
        }
        // A near-miss needs an exactly heard anchor; an exact match only fixes casing.
        return !fuzzy || anchors.contains { heard[$0] == words[$0] }
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var previous = row[0]
            row[0] = i
            for j in 1...max(b.count, 1) where !b.isEmpty {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return a.isEmpty ? b.count : row[b.count]
    }
}

/// Decides whether an acoustic vocabulary-boost replacement (FluidAudio CTC rescoring) is safe for dictation.
/// The rescorer proposes, this guard disposes: ordinary words are only replaced as part of a close name match,
/// words that are themselves in the user's vocabulary are never replaced, and spans must line up word for word.
enum BoostGuard {
    static func similarity(_ a: String, _ b: String) -> Double {
        let longest = max(a.count, b.count)
        return longest == 0 ? 1 : 1 - Double(NameTerm.distance(a, b)) / Double(longest)
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }.filter { !$0.isEmpty }
    }

    static func accept(original: String, replacement: String, vocabularyWords: Set<String>, isOrdinaryWord: (String) -> Bool = OrdinaryWords.contains) -> Bool {
        let o = words(original), t = words(replacement)
        // Paths and file names are spelled by cleanup, not by acoustics; names like "McMillan" are fine.
        let pathLike = { (s: String) in s.contains(where: { "./_\\".contains($0) && s.last != $0 }) }
        guard !o.isEmpty, !t.isEmpty, o != t, !pathLike(original.trimmingCharacters(in: .punctuationCharacters)), !pathLike(replacement),
              !o.contains(where: { vocabularyWords.contains($0) && !t.contains($0) }) else { return false }
        if o.count == t.count {
            var close = true, loose: [Double] = [], strong = zip(o, t).contains { $0 == $1 && !isOrdinaryWord($0) }
            for (heard, term) in zip(o, t) where heard != term {
                let score = similarity(heard, term)
                if isOrdinaryWord(heard) {
                    guard score >= 0.75 else { return false }
                    continue
                }
                if score >= 0.8 { strong = true }
                if score < 0.4 || (heard.first != term.first && score < 0.6) { close = false }
                loose.append(score)
            }
            // Every misheard word looks like its name word, or one word is a near-exact anchor and the rest are plausible.
            // A lone ordinary word ("tape" → "Tate") is never enough evidence on its own.
            guard !loose.isEmpty || strong else { return false }
            return close ? (!loose.isEmpty || strong) : (strong && o.count > 1 && loose.allSatisfy { $0 >= 0.3 })
        }
        // A spoken compound: "local flow" → "LocalFlow", "real inbox" → "ReelInbox".
        // Two everyday words ("open gym") are indistinguishable from ordinary speech; leave those to explicit corrections.
        guard t.count == 1, o.count == 2, !o.allSatisfy(isOrdinaryWord) else { return false }
        return similarity(o.joined(), t[0]) >= 0.85
    }

    /// Applies accepted replacements in order, each to its first remaining whole-phrase occurrence.
    static func apply(_ replacements: [(original: String, replacement: String)], to text: String) -> String {
        var result = text, searchFrom = result.startIndex
        for (original, replacement) in replacements {
            let phrase = original.trimmingCharacters(in: .whitespaces)
            var start = searchFrom, found: Range<String.Index>?
            while !phrase.isEmpty, let range = result.range(of: phrase, range: start..<result.endIndex) {
                let before = range.lowerBound == result.startIndex || !result[result.index(before: range.lowerBound)].isLetter
                let after = range.upperBound == result.endIndex || !result[range.upperBound].isLetter
                if before && after { found = range; break }
                start = result.index(after: range.lowerBound)
            }
            guard let range = found else { continue }
            // Keep the punctuation the recognizer attached to the replaced words.
            let trailing = String(phrase.reversed().prefix { $0.isPunctuation }.reversed())
            let core = replacement.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            result.replaceSubrange(range, with: core + trailing)
            searchFrom = result.index(range.lowerBound, offsetBy: (core + trailing).count, limitedBy: result.endIndex) ?? result.endIndex
        }
        return result
    }
}

/// Spoken forms of a code-like vocabulary term, e.g. "Sources/TextInsertion.swift" heard as
/// "sources slash text insertion dot swift". Only terms with '.', '/', '_' or '-' between
/// alphanumerics qualify, so ordinary phrases can never be rewritten by vocabulary alone.
struct SpokenTerm {
    let term: String
    private let regex: NSRegularExpression

    init?(_ term: String) {
        guard TranscriptCleanup.firstMatch(TranscriptCleanup.pattern(#"[\p{L}\p{N}][./_-][\p{L}\p{N}]"#, []), term) != nil,
              !term.contains(" ") || term.split(separator: " ").count <= 3 else { return nil }
        var parts: [String] = []
        var word = ""
        func flushWord() {
            guard !word.isEmpty else { return }
            // Split camelCase humps so "TextInsertion" also matches "text insertion".
            let humps = word.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression).split(separator: " ")
            let spoken = humps.map { hump -> String in
                let h = String(hump)
                // Short extensions may be spelled out: "S H", "M D".
                if h.count <= 3, h.allSatisfy(\.isLetter) { return h.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[\s.]*"#) }
                return NSRegularExpression.escapedPattern(for: h)
            }
            parts.append(spoken.joined(separator: #"[\s-]*"#))
            word = ""
        }
        for c in term {
            switch c {
            case ".": flushWord(); parts.append(#"\s*(?:\.|\bdot\b)\s*"#)
            case "/": flushWord(); parts.append(#"\s*(?:/|\b(?:forward\s+)?slash\b)\s*"#)
            case "_": flushWord(); parts.append(#"\s*(?:_|\bunderscore\b)\s*"#)
            case "-": flushWord(); parts.append(#"\s*(?:-|\bdash\b|\bhyphen\b)?\s*"#)
            case " ": flushWord(); parts.append(#"[\s-]+"#)
            default: word.append(c)
            }
        }
        flushWord()
        self.term = term
        regex = TranscriptCleanup.pattern(#"(?<![\p{L}\p{N}_/-])"# + parts.joined() + #"(?![\p{L}\p{N}_/-]|\.[\p{L}\p{N}])"#)
    }

    func apply(to text: String, edits: inout [CleanupEdit]) -> String {
        TranscriptCleanup.replace(text, regex, .term, &edits) { _, _ in term }
    }
}
