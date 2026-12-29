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
    static let version = "cleanup-v3"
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
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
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
    private static let notFileStems: Set<String> = ["a", "an", "the", "my", "your", "our", "this", "that", "in", "to", "of", "and", "or", "with", "from", "for", "is"]
    private static let dashedFilename = pattern(#"(?<![\w./-])([a-z0-9_]+)\s+(?:dash|hyphen)\s+([a-z0-9_]+\.(?:"# + extensions + #"))(?![\w-]|\.\w)"#)

    /// "build dot sh" → "build.sh"; "test dash insertion.sh" → "test-insertion.sh". Only known extensions qualify.
    static func spokenFilenames(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        var text = replace(text, spokenExtension, .term, &edits) { m, s in
            let stem = s.substring(with: m.range(at: 1)), ext = s.substring(with: m.range(at: 2)).lowercased()
            // "a dot env file" and "edit dot env" name the dotfile itself; the word before it is not a stem.
            return stem + (ext == "env" || notFileStems.contains(stem.lowercased()) ? " ." : ".") + ext
        }
        for _ in 0..<3 {
            let next = replace(text, dashedFilename, .term, &edits) { m, s in s.substring(with: m.range(at: 1)) + "-" + s.substring(with: m.range(at: 2)) }
            if next == text { break }
            text = next
        }
        return text
    }

    // MARK: Final punctuation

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

    // Only openings that cannot also start a statement or an instruction: "When I get home…", "Do not merge…",
    // "What a day" and "Will is coming" get a period.
    private static let questionStart = pattern(#"^(?:(?:can|could|would|will|should|is|are|was|were|shall|may)\s+(?!(?:is|was|has|had|will|can|could|would|said|says|and|be|do|send|works)\b)|can't\s|(?:does|did|has)\s|(?:do|have)\s+(?:i|you|we|they)\b|(?:why|who|whose)\b|which\s+(?!(?:is\s+why|means)\b)|what's\b|what\s+(?!(?:an?|i|we|you|he|she|they|it|the)\b)|how\s+(?!(?:to|an?|i|we|you|he|she|they|it|the|this|that|my|your|our)\b)|(?:how|when|where)(?:'s|\s+(?:is|are|was|were|do|does|did|can|could|would|should|will|has|have|had)\b))"#)
    // Never inside a path or file name: "scripts/um.py" keeps its "um".
    private static let filler = pattern(#"(?<![\w./\\-])(?:um+|uh+|uhm|erm)(?![\w'’-]|[./\\][\w])\s*,?"#)

    // Discourse fillers only when set off by commas on both sides: "and, you know, he" / "it was, like, fine".
    private static let isolatedFiller = pattern(#",\s*(?:you know|like)\s*,(?=\s)"#)

    static func fillers(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        // An all-capitals "UM" is an abbreviation, not a filler.
        let text = replace(text, filler, .filler, &edits) { m, s in s.substring(with: m.range).hasPrefix("UM") ? nil : "" }
        return replace(text, isolatedFiller, .filler, &edits) { _, _ in "" }
    }

    // "that that", "had had" are grammatical; they are deliberately absent.
    private static let repeatedWord = pattern(#"(?<![\w'’-])(i|we|you|he|she|they|it|it's|i'm|the|a|an|to|and|so|but|my|our|can|will|is|was|would|of|in|on|for|this|if|what|which|there)(?:,?\s+\1)+(?![\w'’-])"#)
    private static let repeatedPhrase = pattern(#"(?<![\w'’-])((?:[a-z'’]+\s+){1,3}[a-z'’]+),?\s+\1(?![\w'’-])"#)
    // These never end a clause, so a repeat is a stutter even across a comma.
    private static let clauseOpeners: Set<String> = ["i", "we", "he", "she", "they", "i'm", "it's", "the", "a", "an", "and", "but", "my", "our"]
    // These can end one clause and start the next ("if I can help you, you should"), so only a repeat that opens a clause is a stutter.
    private static let clauseEnders: Set<String> = ["you", "it", "this", "there", "what", "which", "so"]
    private static let auxiliaries: Set<String> = ["do", "did", "can", "could", "would", "will", "should", "are", "were", "is", "was", "have"]
    private static let formsOfBe: Set<String> = ["is", "are", "was", "were", "be", "been", "it's", "that's", "i'm", "we're", "they're", "you're"]
    private static let conjunctions: Set<String> = ["and", "but", "so", "that", "because", "if", "when", "since", "think", "as"]
    private static let conditionals: Set<String> = ["what", "as", "if", "when", "whenever", "whatever", "since", "once", "unless", "until", "while"]
    private static let iterators: Set<String> = ["and", "by", "after"]
    private static let pronouns: Set<String> = ["i", "you", "we", "he", "she", "they", "it"]

    static func repetitions(_ text: String, _ edits: inout [CleanupEdit]) -> String {
        var text = replace(text, repeatedPhrase, .repetition, &edits) { m, s in
            let phrase = s.substring(with: m.range(at: 1)), phraseWords = allWords(in: phrase).map(\.norm)
            // "one two one two" is a code; "over and over and over" is an idiom.
            if phraseWords.filter({ category($0) == "number" }).count > 1 { return nil }
            if phraseWords.count == 2, phraseWords.contains(where: iterators.contains),
               !phraseWords.contains(where: { clauseOpeners.subtracting(iterators).contains($0) || clauseEnders.contains($0) || $0 == "then" }) { return nil }
            // "If he says I can, I can." answers a condition; "we should, we should probably" restarts.
            if clause(before: m.range.location, in: s).contains(where: conditionals.contains) { return nil }
            let after = s.substring(from: NSMaxRange(m.range)).trimmingCharacters(in: .whitespaces)
            if s.substring(with: m.range).contains(","), after.first.map({ ".!?".contains($0) }) ?? true { return nil }
            return phrase
        }
        text = replace(text, repeatedWord, .repetition, &edits) { m, s in
            let word = s.substring(with: m.range(at: 1)), norm = word.lowercased().replacingOccurrences(of: "’", with: "'")
            let before = clause(before: m.range.location, in: s), previous = before.last
            let comma = s.substring(with: m.range).contains(",")
            if clauseOpeners.contains(norm) { return comma && before.suffix(2) == ["you", "and"] ? nil : word }
            if comma { return nil }
            if clauseEnders.contains(norm) {
                guard let previous else { return word }
                return conjunctions.contains(previous) || (["you", "it", "there"].contains(norm) && auxiliaries.contains(previous)) ? word : nil
            }
            switch norm {
            case "in", "on":  // "it's in in the folder", but "turn it on on Monday"
                return previous.map { formsOfBe.contains($0) || conjunctions.contains($0) } ?? true ? word : nil
            case "can", "will":  // "we will will fix it", but "Will will call" and "if you can can you"
                let next = allWords(in: s.substring(from: NSMaxRange(m.range))).first?.norm
                return previous.map(pronouns.contains) ?? (norm == "can") && !(next.map(pronouns.contains) ?? false) ? word : nil
            case "is", "was":  // "what it is is a problem"
                return before.contains(where: ["what", "who", "where", "how", "why", "all"].contains) ? nil : word
            default: break
            }
            return word
        }
        return text
    }

    /// Words between the last punctuation mark and `end`, normalized.
    private static func clause(before end: Int, in text: NSString) -> [String] {
        let head = text.substring(to: end)
        let start = head.lastIndex { ",.!?;:\n".contains($0) }.map { head.index(after: $0) } ?? head.startIndex
        return allWords(in: String(head[start...])).map(\.norm)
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
                    let keep = restated || tail.isEmpty || !bare ? nil : value
                    guard replacesOnlyTheValue(left, k, right, keepsTail: keep != nil, in: ns) else { continue }
                    // "$20, sorry, $30": the sign belongs to the replaced value when the repair brings its own.
                    let start = left[k].range.location
                    let signed = keep == nil && hasCurrencySign(before: start, in: ns) && hasCurrencySign(before: right[0].range.location, in: ns)
                    deletion = (signed ? start - 1 : start, keep)
                } else if strong, let s = restart(left, right, minimum: cue == "sorry" ? 3 : 2),
                          // "I like the blue one, actually, I like the red one too" adds; it does not correct.
                          !right.contains(where: { additions.contains($0.norm) }),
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

    /// True when the words after the cue are a replacement value and not the start of a new clause:
    /// "Monday, sorry, Tuesday at noon" corrects, "Monday, sorry, Tuesday works" does not. Unsure means false.
    private static func replacesOnlyTheValue(_ left: [Word], _ k: Int, _ right: [Word], keepsTail: Bool, in text: NSString) -> Bool {
        let aligned = category(right[0].norm) == nil ? 1 : 0  // the shared preposition in "at four, sorry, at six"
        // "Give me a second" is a duration, not an ordinal.
        if left[k].norm == "second", k > 0, ["a", "one", "per", "every", "each"].contains(left[k - 1].norm) { return false }
        func afterValue(_ words: ArraySlice<Word>) -> ArraySlice<Word> { words.dropFirst(aligned).drop { category($0.norm) != nil } }
        let tail = afterValue(left[k...]).map(\.norm)
        var rest = afterValue(right[...])
        // "Monday at three, sorry, Tuesday at four": the rest is restated with new values.
        func restates(_ a: String, _ b: String) -> Bool {
            a == b || (category(a) != nil && category(a) == category(b)) || (dayParts.contains(a) && dayParts.contains(b))
        }
        if !tail.isEmpty, rest.count >= tail.count, zip(tail, rest).allSatisfy({ restates($0, $1.norm) }) {
            rest = rest.dropFirst(tail.count)
        } else if !tail.isEmpty, !keepsTail {
            return false  // "Monday with the team, sorry, on Tuesday" would lose "with the team"
        }
        guard let next = rest.first else { return true }
        // A comma closes the value: "Tuesday, but Wednesday works".
        if rest.startIndex > 0 {
            let previous = right[rest.startIndex - 1].range
            if text.substring(with: NSRange(location: NSMaxRange(previous), length: next.range.location - NSMaxRange(previous))).contains(",") { return true }
        }
        // After a negation anything longer than the value could belong to either clause.
        if negations(in: text.substring(to: left[k].range.location)) > 0 { return false }
        // "Six foot two, sorry, six foot three" restarts before the matched word.
        if k > 0, next.norm == left[k - 1].norm || determiners.contains(next.norm) { return false }
        // Any noun can follow a number ("thirty dollars"), but after a day or month only these continue the phrase.
        let kind = category(right[aligned].norm)
        let adjective = k > 0 && ["the", "a", "my", "our", "this"].contains(left[k - 1].norm)  // "the Monday, sorry, Tuesday meeting"
        if kind == "day" || kind == "month", !adjective, !prepositions.contains(next.norm), !valueContinuations.contains(next.norm) { return false }
        for (i, word) in rest.enumerated() {
            if clauseBoundaries.contains(word.norm) { return true }
            // "Twenty and make sure it is saved" goes on to something else; "Tuesday and Wednesday work" does not.
            if ["and", "then"].contains(word.norm), i + 1 < rest.count, category(rest[rest.startIndex + i + 1].norm) == nil { return true }
            let stem = word.norm.split(separator: "'").first.map(String.init) ?? word.norm
            if subjects.contains(stem) { return false }
            if clauseVerbs.contains(word.norm) || word.norm.hasSuffix("n't") { return false }
        }
        return true
    }

    private static func hasCurrencySign(before location: Int, in text: NSString) -> Bool {
        location > 0 && ["$", "€", "£"].contains(text.substring(with: NSRange(location: location - 1, length: 1)))
    }

    private static let additions: Set<String> = ["too", "also", "both", "either"]
    private static let subjects: Set<String> = ["i", "we", "he", "she", "they"]
    private static let clauseBoundaries: Set<String> = ["so", "because", "if", "when", "while", "but", "since", "unless", "that", "which", "who"]
    private static let valueContinuations: Set<String> = ["with", "morning", "afternoon", "evening", "night", "next", "around", "a.m", "p.m", "am", "pm", "instead", "please", "then", "and", "or", "as",
                                                          "so", "because", "if", "when", "while", "but", "since", "unless"]
    private static let dayParts: Set<String> = ["morning", "afternoon", "evening", "night"]
    private static let determiners: Set<String> = ["the", "my", "your", "our", "his", "her", "their", "it", "you"]
    private static let clauseVerbs: Set<String> = ["is", "are", "was", "were", "be", "has", "have", "had", "does", "did", "will", "would", "can", "could", "should", "must",
                                                   "might", "may", "let", "works", "work", "worked", "failed", "looks", "sounds", "seems", "feels", "suits", "fits", "goes",
                                                   "went", "makes", "made", "comes", "came", "needs", "gets", "got", "passed", "broke"]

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
        let repairClause = splitSentences(repair).first?.text ?? repair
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
        // A mark left alone after an edit: "Thanks. ." and "It works. ,".
        (pattern(#"([.!?])[ \t]+[.,](?!\w)"#), "$1"),
        // The space before ".env" or ".5" belongs there.
        (pattern(#" +([,!?;:]|\.(?!\w))"#), "$1"),
        (pattern(#",+"#), ","),
        (pattern(#",([.!?;:])"#), "$1"),
        (pattern(#"(^|\n)[ \t]*[,;:][ \t]*"#), "$1"),
        (pattern(#"([!?]),"#), "$1"),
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
            guard token == token.lowercased(), !containsCode(token), !endsInAbbreviation(ns.substring(to: m.range(at: 1).location)) else { continue }
            ns.replaceCharacters(in: NSRange(location: m.range(at: 1).location, length: 1), with: String(token.prefix(1)).uppercased())
        }
        return ns as String
    }

    private static let sentenceStart = pattern(#"(?:^|[.!?][ \t]+|\n(?:\d+\.[ \t]+)?)([a-z][\w'’./-]*)"#, [])

    // "3 p.m. on Friday": the period belongs to the abbreviation, so it does not end the sentence.
    private static let abbreviation = pattern(#"(?<![\w.])(?:(?:\p{L}\.){2,}|(?:mr|mrs|ms|dr|prof|st|jr|sr|vs|etc|approx|inc|ltd|corp)\.)\s*$"#)
    static func endsInAbbreviation(_ text: String) -> Bool { firstMatch(abbreviation, String(text.suffix(16))) != nil }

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
        let range = NSRange(location: start, length: (end ?? ns.length) - start)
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
            var ends = ".!?".contains(c) && !enumerator && (next == nil || next!.isWhitespace)
            // After an abbreviation only a capital letter or a number can open a new sentence.
            if ends, c == ".", let following = chars[(i + 1)...].first(where: { !$0.isWhitespace }), following.isLowercase, endsInAbbreviation(current) { ends = false }
            if c == "\n" || ends {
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
