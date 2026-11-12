import Foundation
import FoundationModels

// Bench harness for model-proposed repairs. Compiled with Sources/{Vocabulary,Corrections,Cleanup}.swift
// so TranscriptCleanup.apply is the ground-truth validator. See bench/llm-edits/run.sh.
//
//   items  CASES SYN_GOLD REAL_LABELS OUT     build model inputs (unresolved sentences + probes) with gold
//   rate   CORPUS                             unresolved-cue rate per dev dictation (asrText; dev rows only)
//   apple  ITEMS OUT PROMPT MODE [default]    MODE: fresh (new prewarmed session per call) | reused | cold (first item only)
//   score  ITEMS PROPOSALS [LABEL]            validate proposals with TranscriptCleanup.apply and score
//   validate                                  stdin JSONL {text, proposals} -> stdout JSONL {text, applied, rejected}

typealias JSON = [String: Any]

func readJSONL(_ path: String) -> [JSON] {
    let s = try! String(contentsOfFile: path, encoding: .utf8)
    return s.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSON }
}

func writeJSONL(_ rows: [JSON], _ path: String) {
    let lines = rows.map { String(data: try! JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), encoding: .utf8)! }
    try! (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
}

func proposals(_ any: Any?) -> [TranscriptCleanup.RepairProposal] {
    ((any as? [JSON]) ?? []).map { .init(remove: $0["remove"] as? String ?? "", cue: $0["cue"] as? String ?? "") }
}

func norm(_ s: String) -> String {
    s.lowercased().replacingOccurrences(of: "’", with: "'").components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
        .filter { !$0.isEmpty }.joined(separator: " ")
}

func percentile(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted()
    return s[min(s.count - 1, Int((p * Double(s.count - 1)).rounded(.up)))]
}

let cleanup = TranscriptCleanup()
let args = CommandLine.arguments

switch args.count > 1 ? args[1] : "" {
case "items":
    let cases = (try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as! JSON)["cases"] as! [JSON]
    let syn = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! JSON
    let synGold = syn["cases"] as! [String: Any]
    var items: [JSON] = []
    func add(_ id: String, _ set: String, _ input: String, _ gold: Any) {
        items.append(["id": id, "set": set, "input": input, "gold": gold])
    }
    // Deterministic first; the model would only see unresolved sentences.
    func route(_ id: String, _ base: String, _ text: String, _ gold: Any) {
        let r = cleanup.clean(text)
        if r.unresolved.isEmpty {
            // Keep only gold alternatives that still apply after deterministic cleanup.
            let still = (gold as? [Any] ?? []).filter { RepairModel.apply(proposals($0), to: r.text).rejected == 0 }
            add(id, base + "-resolved", r.text, still)
        } else {
            for (i, s) in r.unresolved.enumerated() { add(r.unresolved.count > 1 ? "\(id).\(i)" : id, base + "-unresolved", s, gold) }
        }
        FileHandle.standardError.write("[\(id)] unresolved=\(r.unresolved.count) clean: \(r.text.replacingOccurrences(of: "\n", with: " ⏎ "))\n".data(using: .utf8)!)
    }
    for c in cases where ["correction", "ambiguity", "instruction", "disfluency"].contains(c["cat"] as! String) {
        let id = c["id"] as! String, spoken = c["spoken"] as! String
        route(id, "syn", spoken, synGold[id] ?? [Any]())
        if c["cat"] as! String == "correction" { add(id + ".raw", "syn-raw", spoken, synGold[id] ?? [Any]()) }
    }
    for e in syn["extra"] as! [JSON] { route(e["id"] as! String, "syn", e["text"] as! String, e["gold"] ?? [Any]()) }
    for l in readJSONL(args[4]) {
        let id = l["id"] as! String
        route(id, "real", l["text"] as! String, l["gold"] ?? [Any]())
        if let p = l["punct"] as? String { route(id + ".p", "realp", p, l["gold"] ?? [Any]()) }
    }
    writeJSONL(items, args[5])
    let counts = Dictionary(grouping: items, by: { $0["set"] as! String }).mapValues(\.count)
    print("items: \(counts.sorted { $0.key < $1.key })")

case "rate":
    var n = 0, withCue = 0, sentences = 0, words = 0
    for row in readJSONL(args[2]) where row["split"] as? String == "dev" {
        let text = row["asrText"] as? String ?? ""
        n += 1
        words += text.split(whereSeparator: \.isWhitespace).count
        let r = cleanup.clean(text)
        if !r.unresolved.isEmpty { withCue += 1 }
        sentences += r.unresolved.count
    }
    print(String(format: "dev dictations %d, with ≥1 unresolved sentence %d (%.1f%%), unresolved sentences %d (%.3f per dictation, %.2f per 1k words)",
                 n, withCue, 100 * Double(withCue) / Double(n), sentences, Double(sentences) / Double(n), 1000 * Double(sentences) / Double(words)))

case "apple":
    let items = readJSONL(args[2])
    let prompt = RepairPrompt(rawValue: args[4])!
    let mode = args[5]
    let options = args.count > 6 && args[6] == "default" ? GenerationOptions() : RepairModel.options
    let single = args.count > 7 && args[7] == "max1"
    var out: [JSON] = []
    var reused: LanguageModelSession?
    if mode == "reused" { reused = RepairModel.makeSession(prompt); reused!.prewarm(); try await Task.sleep(for: .seconds(2)) }
    for item in mode == "cold" ? Array(items.prefix(1)) : items {
        let input = item["input"] as! String
        var session: LanguageModelSession
        let t0: ContinuousClock.Instant
        if mode == "cold" {
            t0 = .now
            session = RepairModel.makeSession(prompt)
        } else if let s = reused {
            session = s
            t0 = .now
        } else {
            // App shape: create and prewarm the session at Fn press, so it is ready at release.
            session = RepairModel.makeSession(prompt)
            session.prewarm(promptPrefix: Prompt(prompt == .v3 ? "Before: \"" : "Text: "))
            try await Task.sleep(for: .seconds(1))
            t0 = .now
        }
        var row: JSON = ["id": item["id"]!]
        do {
            let ps = try await RepairModel.propose(input, prompt: prompt, session: session, options: options, single: single)
            row["proposals"] = ps.map { ["remove": $0.remove, "cue": $0.cue] }
        } catch {
            row["proposals"] = [Any]()
            row["error"] = String(describing: error).prefix(160).description
            if mode == "reused" { reused = RepairModel.makeSession(prompt); reused!.prewarm() }
        }
        let d = ContinuousClock.now - t0
        row["ms"] = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        out.append(row)
        FileHandle.standardError.write("\(item["id"]!) \(String(format: "%.0f", row["ms"] as! Double)) ms \(row["proposals"]!) \(row["error"] ?? "")\n".data(using: .utf8)!)
    }
    writeJSONL(out, args[3])

case "score":
    let items = readJSONL(args[2])
    let props = Dictionary(uniqueKeysWithValues: readJSONL(args[3]).map { ($0["id"] as! String, $0) })
    let label = args.count > 4 ? args[4] : args[3]
    struct Tally { var n = 0, repairOK = 0, noneOK = 0, wrong = 0, benign = 0, missed = 0, rejected = 0, errors = 0, ms: [Double] = [] }
    var tallies: [String: Tally] = [:]
    var details: [String] = []
    for item in items {
        let id = item["id"] as! String, set = item["set"] as! String, input = item["input"] as! String
        guard let p = props[id] else { continue }
        let golds = (item["gold"] as? [Any] ?? []).map { proposals($0) }
        var goldTexts = Set<String>()
        for g in golds {
            let r = RepairModel.apply(g, to: input)
            if r.rejected > 0 { details.append("  GOLD-REJECTED \(id): \(g)") } else { goldTexts.insert(norm(r.text)) }
        }
        let r = RepairModel.apply(proposals(p["proposals"]), to: input)
        var t = tallies[set] ?? Tally()
        t.n += 1
        t.rejected += r.rejected
        if let ms = p["ms"] as? Double { t.ms.append(ms) }
        if p["error"] != nil { t.errors += 1 }
        let outcome: String
        if r.applied == 0 {
            outcome = golds.isEmpty ? "none-ok" : "MISSED"
        } else if goldTexts.contains(norm(r.text)) {
            outcome = "repair-ok"
        } else {
            outcome = golds.isEmpty ? "WRONG(false repair)" : "WRONG(bad repair)"
        }
        switch outcome {
        case "none-ok": t.noneOK += 1
        case "repair-ok": t.repairOK += 1
        case "MISSED": t.missed += 1
        default:
            t.wrong += 1
            // Benign: every removed word (beyond the cue) is a discourse word, so meaning is unchanged.
            var removed = norm(input).split(separator: " ").map(String.init)
            for w in norm(r.text).split(separator: " ") { if let i = removed.firstIndex(of: String(w)) { removed.remove(at: i) } }
            let cueWords: Set<String> = ["sorry", "i", "mean", "no", "wait", "scratch", "that", "or", "rather"]
            let discourse: Set<String> = ["yeah", "yes", "so", "like", "well", "okay", "ok", "oh", "and", "but", "then", "right", "sure", "honestly", "you", "know", "um", "uh"]
            if removed.allSatisfy({ cueWords.contains($0) || discourse.contains($0) }) { t.benign += 1 }
        }
        tallies[set] = t
        if outcome.hasPrefix("MISSED") || outcome.hasPrefix("WRONG") || r.rejected > 0 || p["error"] != nil {
            let ps = String(data: try! JSONSerialization.data(withJSONObject: p["proposals"] ?? [Any]()), encoding: .utf8)!
            let err = (p["error"] as? String).map { " ERR " + $0.prefix(40) } ?? ""
            details.append("  \(outcome) \(id) rejected=\(r.rejected) \(ps)\(err) → \(r.text.prefix(140))")
        }
    }
    print("== \(label)")
    print("set                 n  repairOK noneOK wrong(benign) missed rejected errors   p50   p95   max (ms)")
    var all = Tally()
    for (set, t) in tallies.sorted(by: { $0.key < $1.key }) {
        print(String(format: "%@ %3d %8d %6d %5d(%d) %6d %8d %6d %5.0f %5.0f %5.0f", set.padding(toLength: 17, withPad: " ", startingAt: 0) as NSString, t.n, t.repairOK, t.noneOK, t.wrong, t.benign, t.missed, t.rejected, t.errors,
                     percentile(t.ms, 0.5), percentile(t.ms, 0.95), t.ms.max() ?? .nan))
        all.n += t.n; all.repairOK += t.repairOK; all.noneOK += t.noneOK; all.wrong += t.wrong; all.benign += t.benign; all.missed += t.missed
        all.rejected += t.rejected; all.errors += t.errors; all.ms += t.ms
    }
    print(String(format: "%@ %3d %8d %6d %5d(%d) %6d %8d %6d %5.0f %5.0f %5.0f", "ALL".padding(toLength: 17, withPad: " ", startingAt: 0) as NSString, all.n, all.repairOK, all.noneOK, all.wrong, all.benign, all.missed, all.rejected, all.errors,
                 percentile(all.ms, 0.5), percentile(all.ms, 0.95), all.ms.max() ?? .nan))
    details.forEach { print($0) }

case "validate":
    while let line = readLine() {
        guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSON else { continue }
        let r = RepairModel.apply(proposals(row["proposals"]), to: row["text"] as? String ?? "")
        print(String(data: try! JSONSerialization.data(withJSONObject: ["text": r.text, "applied": r.applied, "rejected": r.rejected]), encoding: .utf8)!)
    }

default:
    print("usage: see header of bench/llm-edits/main.swift")
}
