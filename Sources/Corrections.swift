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
        let w = word.lowercased()
        return words.contains(w) || (w.hasSuffix("s") && words.contains(String(w.dropLast())))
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
