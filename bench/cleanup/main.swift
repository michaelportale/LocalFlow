import Foundation

// Applies the app's TranscriptCleanup to recognizer output: cleanup-replay <in.jsonl> <out.jsonl>
// Vocabulary = the user's saved terms + bench/vocabulary-code.txt; rules = the user's corrections
// file + bench/corrections-fixture.txt. Prints nothing from transcripts.
let arguments = CommandLine.arguments
guard arguments.count == 3 else { fputs("usage: cleanup-replay <in.jsonl> <out.jsonl>\n", stderr); exit(2) }
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func lines(_ path: String) -> [String] {
    ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").components(separatedBy: .newlines).filter { !$0.isEmpty }
}
let terms = ((try? PersonalVocabulary.load()) ?? []) + lines(root.appendingPathComponent("bench/vocabulary-code.txt").path)
let rules = ((try? CorrectionRules.load()) ?? []) + ((try? CorrectionRules.parse(lines(root.appendingPathComponent("bench/corrections-fixture.txt").path), isOrdinaryWord: { _ in false })) ?? [])
let cleanup = TranscriptCleanup(rules: rules, terms: terms)
_ = cleanup.clean("Warm up the regular expressions, sorry, the caches.")

var output = ""
var timings: [Double] = []
for line in lines(arguments[1]) {
    guard var record = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
    let raw = record["text"] as? String ?? ""
    let start = DispatchTime.now().uptimeNanoseconds
    let result = cleanup.clean(raw)
    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    timings.append(ms)
    record["raw_text"] = raw
    record["text"] = result.text
    record["cleanup_ms"] = ms
    record["cleanup_version"] = TranscriptCleanup.version
    record["edits"] = result.edits.map(\.description)
    record["unresolved"] = result.unresolved.count
    output += String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self) + "\n"
}
try output.write(toFile: arguments[2], atomically: true, encoding: .utf8)
timings.sort()
let p95 = timings.isEmpty ? 0 : timings[min(timings.count - 1, Int(Double(timings.count) * 0.95))]
print(String(format: "cleanup %@: %d transcripts, %d rules, %d terms, p95 %.2f ms, max %.2f ms", TranscriptCleanup.version, timings.count, rules.count, terms.count, p95, timings.last ?? 0))
