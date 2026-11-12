import Foundation

struct CleanupEdit: Equatable, CustomStringConvertible {
    enum Kind: String { case rule, term, command, filler, repetition, repair, list, paragraph }
    let kind: Kind
    let before: String
    let after: String
    var description: String { "\(kind.rawValue): “\(before)” → “\(after)”" }
}

/// Deterministic transcript cleanup. Every step only deletes or rearranges the speaker's own words,
/// except explicit vocabulary rules and code-term spellings the user saved.
struct TranscriptCleanup {
    static let version = "cleanup-v2"
    let rules: [CorrectionRule]
    private let spokenTerms: [SpokenTerm]

    private let nameTerms: [NameTerm]

    init(rules: [CorrectionRule] = [], terms: [String] = [], isOrdinaryWord: (String) -> Bool = OrdinaryWords.contains) {
        // Longer phrases first so an overlapping shorter rule or term cannot split them.
        self.rules = rules.sorted { $0.heard.count > $1.heard.count }
        let ordered = terms.sorted { $0.count > $1.count }
        spokenTerms = ordered.compactMap(SpokenTerm.init)
        nameTerms = ordered.compactMap { NameTerm($0, isOrdinaryWord: isOrdinaryWord) }
    }

    struct Result {
        let text: String
        let edits: [CleanupEdit]
        /// Sentences that still contain an explicit correction cue no deterministic rule could resolve.
        let unresolved: [String]
    }

    func clean(_ raw: String) -> Result {
        var edits: [CleanupEdit] = []
        var text = Self.times(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        for rule in rules { text = rule.apply(to: text, edits: &edits) }
        for term in spokenTerms { text = term.apply(to: text, edits: &edits) }
        text = NameTerm.apply(nameTerms, to: text, edits: &edits)
        text = Self.spokenFilenames(text, &edits)
        text = Self.commands(text, &edits)
        text = Self.fillers(text, &edits)
        text = Self.repetitions(text, &edits)
        var unresolved: [String] = []
        text = Self.repairs(text, &edits, unresolved: &unresolved)
        text = Self.tidy(text)
        text = Self.lists(text, &edits)
        text = Self.paragraphs(text, &edits)
        return Result(text: Self.finalMark(Self.tidy(text)), edits: edits, unresolved: unresolved)
    }

    // MARK: Spoken formatting commands

    // A command must stand alone: after a sentence end or comma, and followed by a sentence end, comma, or the end.
    private static let paragraphCommand = pattern(#"(^|[.!?,])\s*new paragraph\s*(?:[.,!]\s*|$)"#)
    private static let lineCommand = pattern(#"(^|[.!?,])\s*new line\s*(?:[.,!]\s*|$)"#)

    static func commands(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        func end(_ m: NSTextCheckingResult, _ s: NSString) -> String {
            let mark = s.substring(with: m.range(at: 1))
            return mark == "," ? "." : mark
        }
        var text = replace(text, paragraphCommand, .command, &edits) { m, s in end(m, s) + "\n\n" }
        text = replace(text, lineCommand, .command, &edits) { m, s in end(m, s) + "\n" }
        return text
    }

    // MARK: Spoken file names without a vocabulary entry

    private static let extensions = "swift|sh|zsh|md|py|js|ts|tsx|jsx|json|yaml|yml|toml|txt|rs|go|rb|java|kt|cpp|hpp|html|css|scss|plist|xml|csv|sql|env|lock|log"
    private static let spokenExtension = pattern(#"(?<![\w./-])([a-z0-9_]+)\s+dot\s+("# + extensions + #")(?![\w-]|\.\w)"#)
    private static let dashedFilename = pattern(#"(?<![\w./-])([a-z0-9_]+)\s+(?:dash|hyphen)\s+([a-z0-9_]+\.(?:"# + extensions + #"))(?![\w-]|\.\w)"#)

    /// "build dot sh" → "build.sh"; "test dash insertion.sh" → "test-insertion.sh". Only known extensions qualify.
    static func spokenFilenames(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        var text = replace(text, spokenExtension, .term, &edits) { m, s in s.substring(with: m.range(at: 1)) + "." + s.substring(with: m.range(at: 2)).lowercased() }
        for _ in 0..<3 {
            let next = replace(text, dashedFilename, .term, &edits) { m, s in s.substring(with: m.range(at: 1)) + "-" + s.substring(with: m.range(at: 2)) }
            if next == text { break }
            text = next
        }
        return text
    }

    // MARK: Recognizer formatting quirks

    private static let dottedTime = pattern(#"(?<=\b(?:at|until|till) )([01]?\d|2[0-3])\.([0-5]\d)(?![\d.]\w)"#)
    // A dotted number is a time only when its sentence schedules something ("meet Wednesday at 2.30", "at 4.15 pm")
    // and says nothing about amounts; "closed at 12.50 today" or "by 12.50 percent" stay decimals.
    private static let timeContext = pattern(#"\b(?:[ap]\.?m\b|o'clock|monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorrow|tonight|meet|meeting|standup|appointment|call me|call you|call us|reminder|remind)\b"#)
    private static let amountContext = pattern(#"[$€£%]|\b(?:percent|price|prices|cost|costs|closed|close|opened|stock|stocks|shares|revenue|rate|grew|fell|dropped|rose|dollars?|euros?|pounds?|cents?|points?|score|average|mph|km|miles?|degrees?)\b"#)
    private static let questionStart = pattern(#"^(?:can|could|would|will|should|do|does|did|is|are|was|were|what|why|how|when|where|which|who|whose|have|has|shall|may)\b"#)

    /// "at 2.30" is a time.
    static func times(_ text: String) -> String {
        let ns = text as NSString
        var result = text
        for match in dottedTime.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let start = ns.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?\n"), options: .backwards,
                                            range: NSRange(location: 0, length: max(0, match.range.location - 1))).upperBoundOrZero
            let end = ns.rangeOfCharacter(from: CharacterSet(charactersIn: "!?\n"), range: NSRange(location: NSMaxRange(match.range), length: ns.length - NSMaxRange(match.range))).location
            let sentence = NSRange(location: start, length: (end == NSNotFound ? ns.length : end) - start)
            guard timeContext.firstMatch(in: text, range: sentence) != nil, amountContext.firstMatch(in: text, range: sentence) == nil else { continue }
            result = (result as NSString).replacingCharacters(in: NSRange(location: match.range.location + match.range(at: 1).length, length: 1), with: ":")
        }
        return result
    }

    // A dictation that stops on one of these was cut off mid-thought; a period would hide that.
    private static let danglingWords: Set<String> = ["the", "a", "an", "and", "or", "but", "to", "of", "with", "for", "in", "on", "at", "by", "from", "that", "how", "my", "your", "is", "was", "so", "if", "because"]

    /// Restores a missing final period or question mark, after every other edit.
    static func finalMark(_ text: String) -> String {
        guard let last = text.last, last.isLetter || last.isNumber, text.split(whereSeparator: \.isWhitespace).count >= 3,
              let lastWord = text.split(whereSeparator: { $0.isWhitespace }).last.map({ $0.lowercased() }), !danglingWords.contains(lastWord) else { return text }
        let finalSentence = splitSentences(text).last?.text ?? text
        return text + (firstMatch(questionStart, finalSentence.trimmingCharacters(in: .whitespaces)) != nil ? "?" : ".")
    }

    // MARK: Fillers and false starts

    // Never inside a path or file name: "scripts/um.py" keeps its "um".
    private static let filler = pattern(#"(?<![\w./\\-])(?:um+|uh+|uhm|erm)(?![\w'’-]|[./\\][\w])\s*,?"#)

    // Discourse fillers only when set off by commas on both sides: "and, you know, he" / "it was, like, fine".
    private static let isolatedFiller = pattern(#",\s*(?:you know|like)\s*,(?=\s)"#)

    static func fillers(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        let text = replace(text, filler, .filler, &edits) { _, _ in "" }
        return replace(text, isolatedFiller, .filler, &edits) { _, _ in "" }
    }

    // "that that" and "had had" are grammatical; they are deliberately absent.
    private static let repeatedWord = pattern(#"(?<![\w'’-])(i|we|you|he|she|they|it|it's|i'm|the|a|an|to|and|so|but|my|our|can|is|was|will|would|of|in|on|for|this|if|what|which|there)(?:,?\s+\1)+(?![\w'’-])"#)
    private static let repeatedPhrase = pattern(#"(?<![\w'’-])((?:[a-z'’]+\s+){1,3}[a-z'’]+),?\s+\1(?![\w'’-])"#)

    static func repetitions(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        var text = replace(text, repeatedPhrase, .repetition, &edits) { m, s in s.substring(with: m.range(at: 1)) }
        text = replace(text, repeatedWord, .repetition, &edits) { m, s in s.substring(with: m.range(at: 1)) }
        return text
    }

    // MARK: Spoken self-corrections

    static let strongCue = pattern(#",\s*(or\s+)?(sorry|i mean|no wait|wait no|wait|actually|scratch that|or rather|rather|no)\s*,\s*"#)
    static let weakCue = pattern(#"\s+(or\s+)?(sorry|i mean|no wait|scratch that|or rather)\s*,?\s+"#)
    private static let modelCues: Set<String> = ["sorry", "i mean", "no wait", "wait no", "wait", "scratch that", "or rather", "rather"]
    private static let scratchSentence = pattern(#"^\s*scratch that[.!]?\s*$"#)

    static func repairs(_ text: String, _ edits: inout [CleanupEdit], unresolved: inout [String]) -> String {
        var sentences = splitSentences(text)
        var index = 0
        while index < sentences.count {
            if index > 0, firstMatch(scratchSentence, sentences[index].text) != nil, !sentences[index - 1].text.contains("\n") {
                edits.append(CleanupEdit(kind: .repair, before: sentences[index - 1].text + " " + sentences[index].text, after: ""))
                sentences.removeSubrange(index - 1...index)
                index -= 1
                continue
            }
            var sentence = sentences[index].text
            for _ in 0..<3 {
                guard let repaired = repairOnce(sentence, &edits) else { break }
                sentence = repaired
            }
            if let cue = firstMatch(strongCue, sentence), modelCues.contains((sentence as NSString).substring(with: cue.range(at: 2)).lowercased()) {
                unresolved.append(sentence)
            }
            sentences[index].text = sentence
            index += 1
        }
        return sentences.map { $0.text + $0.separator }.joined()
    }

    private static func repairOnce(_ sentence: String, _ edits: inout [CleanupEdit]) -> String? {
        let ns = sentence as NSString
        for (cueRegex, strong) in [(strongCue, true), (weakCue, false)] {
            for match in cueRegex.matches(in: sentence, range: NSRange(location: 0, length: ns.length)) {
                let cue = ns.substring(with: match.range(at: 2)).lowercased()
                let left = words(in: sentence, upTo: match.range.location)
                let right = words(in: sentence, from: NSMaxRange(match.range))
                guard !left.isEmpty, !right.isEmpty else { continue }
                var deletion: (start: Int, keep: String?)?
                if let k = substitution(left, right) {
                    let tail = Array(left[(k + 1)...])
                    let restated = right.dropFirst().prefix(tail.count).map(\.norm) == tail.map(\.norm)
                    // Keep the unit only when the repair is a bare value ("five seconds, I mean eight").
                    let bare = right.allSatisfy { Self.category($0.norm) == Self.category(left[k].norm) || Self.category($0.norm) == "number" }
                    let value = ns.substring(with: NSRange(location: right[0].range.location, length: NSMaxRange(right[right.count - 1].range) - right[0].range.location))
                    deletion = (left[k].range.location, restated || tail.isEmpty || !bare ? nil : value)
                } else if strong, let s = restart(left, right, minimum: cue == "sorry" ? 3 : 2),
                          negations(in: ns.substring(to: left[s].range.location)) == 0 {
                    // A negation before the restarted words ("Don't push it, no wait, push it now") would attach to
                    // the repair and invert it, so such a restart is left as spoken.
                    deletion = (left[s].range.location, nil)
                }
                guard let deletion else { continue }
                let removed = ns.substring(with: NSRange(location: deletion.start, length: NSMaxRange(match.range) - deletion.start))
                let repair = ns.substring(from: NSMaxRange(match.range))
                let reparandum = ns.substring(with: NSRange(location: deletion.start, length: match.range.location - deletion.start))
                guard safeToRemove(reparandum, repair: repair) else { continue }
                var result: String
                if let replacement = deletion.keep {
                    // "five seconds, I mean eight" keeps the unit spoken only before the cue.
                    // The replaced value may span several words ("twenty five"); keep the words after it.
                    var j = left.firstIndex { $0.range.location == deletion.start }!
                    while j + 1 < left.count, Self.category(left[j + 1].norm) == "number" { j += 1 }
                    let afterItem = NSMaxRange(left[j].range)
                    result = ns.substring(to: deletion.start) + replacement + ns.substring(with: NSRange(location: afterItem, length: match.range.location - afterItem))
                        + ns.substring(from: NSMaxRange(right[right.count - 1].range))
                } else {
                    result = ns.substring(to: deletion.start) + repair
                }
                if deletion.start == 0 { result = capitalizeFirst(result) }
                edits.append(CleanupEdit(kind: .repair, before: removed, after: ""))
                return result
            }
        }
        return nil
    }

    /// Index of the left-context item the first repaired word replaces, when both share a category.
    private static func substitution(_ left: [Word], _ right: [Word]) -> Int? {
        let window = left.indices.suffix(4)
        if prepositions.contains(right[0].norm), right.count > 1, let category = category(right[1].norm),
           let p = window.last(where: { left[$0].norm == right[0].norm }), p + 1 < left.count, Self.category(left[p + 1].norm) == category {
            return p
        }
        guard let category = category(right[0].norm) else { return nil }
        guard var k = left.indices.suffix(3).last(where: { Self.category(left[$0].norm) == category }) else { return nil }
        // A spoken number spans several words ("twenty five"); replace all of it, not just its last word.
        while category == "number" || category == "ordinal", k > 0, let previous = Self.category(left[k - 1].norm), previous == "number" { k -= 1 }
        // "a hundred and twenty": the number's start is unclear, so leave the correction as spoken.
        if category == "number" || category == "ordinal", k >= 2, ["and", "a"].contains(left[k - 1].norm), Self.category(left[k - 2].norm) == "number" { return nil }
        return k
    }

    /// Start of a restarted clause: the repair repeats the clause's opening words.
    private static func restart(_ left: [Word], _ right: [Word], minimum: Int) -> Int? {
        let limit = min(right.count, 6)
        guard limit >= minimum else { return nil }
        for m in stride(from: limit, through: minimum, by: -1) {
            let prefix = right.prefix(m).map(\.norm)
            if let s = left.indices.reversed().first(where: { $0 + m <= left.count && left[$0..<($0 + m)].map(\.norm) == prefix }), left.count - s <= 12 {
                return s
            }
        }
        return nil
    }

    static func safeToRemove(_ removed: String, repair: String) -> Bool {
        let repairClause = repair.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).first ?? repair
        guard negations(in: removed) <= negations(in: repairClause) else { return false }
        return !containsCode(removed) || containsCode(repairClause)
    }

    // MARK: Model-proposed repairs (validated here, applied in code)

    struct RepairProposal: Equatable { let remove: String; let cue: String }

    /// Applies a proposed deletion only when it is unambiguous and passes every safety rule; otherwise nil.
    static func apply(_ proposal: RepairProposal, to text: String) -> (text: String, edit: CleanupEdit)? {
        let remove = proposal.remove.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        let cue = proposal.cue.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        let count = remove.split(whereSeparator: \.isWhitespace).count
        guard (1...8).contains(count), modelCues.contains(cue.lowercased()) || cue.lowercased() == "or sorry",
              remove.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?\n")) == nil || containsCode(remove) else { return nil }
        let words = remove.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        let regex = pattern(#"(?<![\w'’-])"# + words.joined(separator: #"\s+"#) + #"\s*,?\s*"# + cue.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#) + #"\s*,?\s*"#)
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.count == 1, let match = matches.first else { return nil }
        let repair = ns.substring(from: NSMaxRange(match.range))
        let repairClause = repair.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).first ?? ""
        guard repairClause.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let removed = ns.substring(with: match.range)
        guard safeToRemove(remove, repair: repair) else { return nil }
        let prefix = ns.substring(to: match.range.location)
        let atStart = prefix.trimmingCharacters(in: .whitespaces).isEmpty || prefix.trimmingCharacters(in: .whitespaces).last.map { ".!?\n".contains($0) } == true
        let result = prefix + (atStart ? capitalizeFirst(repair) : repair)
        return (tidy(result), CleanupEdit(kind: .repair, before: removed, after: ""))
    }

    // MARK: Lists and paragraphs

    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
    private static let cardinals = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
    private static let enumerator = pattern(#"^(?:and\s+)?(first(?:ly)?|second(?:ly)?|third(?:ly)?|fourth|fifth|sixth|seventh|eighth|ninth|tenth|finally|lastly|one|two|three|four|five|six|seven|eight|nine|ten|\d{1,2}|number (?:one|two|three|four|five|six|\d))\s*[,:.)]\s*"#)

    private static func enumeration(_ sentence: String) -> (family: Int, index: Int, rest: String)? {
        guard let m = firstMatch(enumerator, sentence) else { return nil }
        var token = (sentence as NSString).substring(with: m.range(at: 1)).lowercased()
        token = token.replacingOccurrences(of: "number ", with: "")
        if token.hasSuffix("ly"), token != "finally", token != "lastly" { token.removeLast(2) }
        let rest = (sentence as NSString).substring(from: NSMaxRange(m.range))
        guard rest.contains(where: \.isLetter) else { return nil }
        if token == "finally" || token == "lastly" { return (0, -1, rest) }
        if let i = ordinals.firstIndex(of: token) { return (0, i, rest) }
        if let i = cardinals.firstIndex(of: token) { return (1, i, rest) }
        if let n = Int(token), n >= 1 { return (1, n - 1, rest) }
        return nil
    }

    static func lists(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        guard !text.contains("\n") else { return text }
        let sentences = splitSentences(text).map(\.text)
        var start = 0
        while start < sentences.count {
            guard let first = enumeration(sentences[start]), first.index == 0 else { start += 1; continue }
            var items = [first.rest], end = start + 1
            while end < sentences.count, let next = enumeration(sentences[end]), next.family == first.family,
                  next.index == items.count || (next.index == -1 && items.count >= 2) {
                items.append(next.rest)
                end += 1
                if next.index == -1 { break }
            }
            guard items.count >= 3 else { start += 1; continue }
            var intro = sentences[..<start].joined(separator: " ")
            if intro.hasSuffix(".") { intro = String(intro.dropLast()) + ":" }
            let list = items.enumerated().map { "\($0.offset + 1). " + capitalizeFirst($0.element) }.joined(separator: "\n")
            let rest = sentences[end...].joined(separator: " ")
            let result = [intro, list, rest].filter { !$0.isEmpty }.joined(separator: "\n\n")
            edits.append(CleanupEdit(kind: .list, before: sentences[start..<end].joined(separator: " "), after: list))
            return result
        }
        return text
    }

    private static let transition = pattern(#"^(also|another thing|one more thing|the other thing|next|separately|anyway|additionally|on another note|okay,? so|ok,? so|second|finally|lastly|besides that|beyond that|that said|for context|in terms of)\b"#)

    static func paragraphs(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        guard !text.contains("\n"), text.split(whereSeparator: \.isWhitespace).count >= 70 else { return text }
        let sentences = splitSentences(text).map(\.text)
        var paragraphs: [[String]] = [[]]
        for sentence in sentences {
            let current = paragraphs[paragraphs.count - 1]
            let words = current.joined(separator: " ").split(whereSeparator: \.isWhitespace).count
            if current.count >= 2, words >= 35, firstMatch(transition, sentence) != nil {
                paragraphs.append([sentence])
            } else {
                paragraphs[paragraphs.count - 1].append(sentence)
            }
        }
        guard paragraphs.count > 1 else { return text }
        edits.append(CleanupEdit(kind: .paragraph, before: "", after: "\(paragraphs.count) paragraphs"))
        return paragraphs.map { $0.joined(separator: " ") }.joined(separator: "\n\n")
    }

    // MARK: Punctuation and capitalization after edits

    private static let tidyRules: [(NSRegularExpression, String)] = [
        (pattern(#"[ \t]+"#), " "),
        (pattern(#" +([,.!?;:])"#), "$1"),
        (pattern(#",+"#), ","),
        (pattern(#",([.!?;:])"#), "$1"),
        (pattern(#"(^|\n)[ \t]*[,;:][ \t]*"#), "$1"),
        (pattern(#"([.!?])[ \t]*,"#), "$1"),
        (pattern(#"[ \t]*\n[ \t]*"#), "\n"),
        (pattern(#"\n{3,}"#), "\n\n"),
    ]

    static func tidy(_ text: String) -> String {
        var text = text
        for (regex, template) in tidyRules {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Capitalize sentence starts, leaving code-like and mixed-case tokens alone.
        let ns = NSMutableString(string: text)
        for m in sentenceStart.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let token = ns.substring(with: m.range(at: 1))
            guard token == token.lowercased(), !containsCode(token) else { continue }
            ns.replaceCharacters(in: NSRange(location: m.range(at: 1).location, length: 1), with: String(token.prefix(1)).uppercased())
        }
        return ns as String
    }

    private static let sentenceStart = pattern(#"(?:^|[.!?][ \t]+|\n(?:\d+\.[ \t]+)?)([a-z][\w'’./-]*)"#, [])

    // MARK: Helpers

    struct Word { let text: String; let norm: String; let range: NSRange }

    private static let wordPattern = pattern(#"[\p{L}\p{N}][\p{L}\p{N}'’:./_-]*[\p{L}\p{N}]|[\p{L}\p{N}]"#, [])

    static func allWords(in text: String) -> [Word] {
        let ns = text as NSString
        return wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            let token = ns.substring(with: $0.range)
            return Word(text: token, norm: token.lowercased().replacingOccurrences(of: "’", with: "'"), range: $0.range)
        }
    }

    static func words(in text: String, upTo end: Int? = nil, from start: Int = 0) -> [Word] {
        let ns = text as NSString
        var range = NSRange(location: start, length: (end ?? ns.length) - start)
        if end == nil {
            // Right context stops at the end of the repaired clause.
            let rest = ns.substring(from: start) as NSString
            let stop = rest.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?\n"))
            if stop.location != NSNotFound { range.length = stop.location }
        }
        return wordPattern.matches(in: text, range: range).map {
            let token = ns.substring(with: $0.range)
            return Word(text: token, norm: token.lowercased().replacingOccurrences(of: "’", with: "'"), range: $0.range)
        }
    }

    private static let weekdays: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "today", "tomorrow", "tonight", "yesterday"]
    private static let months: Set<String> = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let numberWords: Set<String> = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "noon", "midnight", "half"]
    private static let ordinalWords: Set<String> = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "twentieth", "thirtieth"]
    private static let prepositions: Set<String> = ["at", "on", "to", "for", "by", "in", "from", "until", "before", "after"]
    private static let numeric = pattern(#"^\$?\d+(?:[:.,]\d+)?(?:%|k|am|pm)?$"#)
    private static let ordinalNumeric = pattern(#"^\d+(?:st|nd|rd|th)$"#)

    static func category(_ word: String) -> String? {
        if weekdays.contains(word) { return "day" }
        if months.contains(word) { return "month" }
        if ordinalWords.contains(word) || firstMatch(ordinalNumeric, word) != nil { return "ordinal" }
        if firstMatch(numeric, word) != nil { return "number" }
        let parts = word.split(separator: "-").map(String.init)
        if !parts.isEmpty, parts.allSatisfy({ numberWords.contains($0) }) { return "number" }
        if parts.count == 2, numberWords.contains(parts[0]), ordinalWords.contains(parts[1]) { return "ordinal" }
        return nil
    }

    private static let negation = pattern(#"(?<![\w'’])(not|no|never|nothing|nobody|none|neither|nor|cannot|\w+n['’]t)(?![\w'’])"#)
    static func negations(in text: String) -> Int {
        negation.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static let codeToken = pattern(#"[\p{L}\p{N}][./_][\p{L}\p{N}]|[a-z][A-Z]|`"#, [])
    static func containsCode(_ text: String) -> Bool { firstMatch(codeToken, text) != nil }

    struct Sentence { var text: String; var separator: String }

    static func splitSentences(_ text: String) -> [Sentence] {
        var result: [Sentence] = []
        let chars = Array(text)
        var current = "", i = 0
        while i < chars.count {
            let c = chars[i]
            current.append(c)
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            // "1. The crash log." keeps its enumerator with the item.
            let body = current.dropLast()
            let enumerator = c == "." && !body.isEmpty && body.count <= 2 && body.allSatisfy(\.isNumber)
            if c == "\n" || (".!?".contains(c) && !enumerator && (next == nil || next!.isWhitespace)) {
                var separator = ""
                if c == "\n" { current.removeLast(); separator = "\n" }
                while i + 1 < chars.count, chars[i + 1].isWhitespace { separator.append(chars[i + 1]); i += 1 }
                if !current.isEmpty || !separator.isEmpty { result.append(Sentence(text: current, separator: separator)) }
                current = ""
            }
            i += 1
        }
        if !current.isEmpty { result.append(Sentence(text: current, separator: "")) }
        return result
    }

    static func capitalizeFirst(_ text: String) -> String {
        guard let first = text.firstIndex(where: { !$0.isWhitespace }) else { return text }
        let token = text[first...].prefix { !$0.isWhitespace }
        guard token == token.lowercased(), !containsCode(String(token)) else { return text }
        return text.replacingCharacters(in: first...first, with: text[first].uppercased())
    }

    static func pattern(_ source: String, _ options: NSRegularExpression.Options = [.caseInsensitive]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: source, options: options)
    }

    static func firstMatch(_ regex: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    static func replace(_ text: String, _ regex: NSRegularExpression, _ kind: CleanupEdit.Kind, _ edits: inout [CleanupEdit],
                        _ transform: (NSTextCheckingResult, NSString) -> String?) -> String {
        let ns = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            guard let replacement = transform(match, text as NSString) else { continue }
            let before = (text as NSString).substring(with: match.range)
            guard before != replacement else { continue }
            ns.replaceCharacters(in: match.range, with: replacement)
            edits.insert(CleanupEdit(kind: kind, before: before, after: replacement), at: edits.count)
        }
        return ns as String
    }
}

private extension NSRange {
    var upperBoundOrZero: Int { location == NSNotFound ? 0 : NSMaxRange(self) }
}
