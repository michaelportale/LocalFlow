#!/usr/bin/env python3
"""Scorecard for the four LocalFlow configurations on identical clips.

  baseline     Apple DictationTranscriber, raw text          runs/apple.jsonl
  recognition  Parakeet TDT v2, raw text                     runs/parakeet.jsonl
  cleanup      Apple + deterministic cleanup                 runs/apple.cleaned.jsonl
  combined     Parakeet + deterministic cleanup              runs/parakeet.cleaned.jsonl

Synthetic clips are scored automatically against bench/cases.json. Real clips (Wispr history,
recordings) are scored from blind human judgments made with bench/review.py when present.
Writes local-data/bench/scorecard.md and prints it. python3 stdlib only.
"""
import argparse, json, re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "local-data/bench"
CONFIGS = [("baseline", "apple.jsonl"), ("recognition", "parakeet.jsonl"), ("cleanup", "apple.cleaned.jsonl"), ("combined", "parakeet.cleaned.jsonl")]
UNITS = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
TENS = {"twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90}
ORD = {"first": "1st", "second": "2nd", "third": "3rd", "fourth": "4th", "fifth": "5th", "sixth": "6th", "seventh": "7th", "eighth": "8th", "ninth": "9th", "tenth": "10th"}
NEG = re.compile(r"(?<![\w'’])(not|no|never|nothing|nobody|none|neither|nor|cannot|\w+n['’]t)(?![\w'’])", re.I)
CODE = re.compile(r"[\w-]+(?:[./_][\w-]+)+|\b[a-z]+[A-Z]\w*")
NUM = re.compile(r"\b\d[\d:.,]*\b")


def norm_words(text: str) -> list:
    t = text.lower().replace("’", "'")
    t = re.sub(r"(?<![\w])(\d+)\s*(st|nd|rd|th)\b", r"\1\2", t)
    t = re.sub(r"[^\w\s./:'-]|(?<!\w)[./:'-]|[./:'-](?!\w)", " ", t)
    words, out = t.split(), []
    i = 0
    while i < len(words):
        w = words[i].replace("-", " ").split() if re.fullmatch(r"[a-z]+-[a-z]+", words[i]) else [words[i]]
        if w[0] in TENS:
            value = TENS[w[0]]
            nxt = w[1] if len(w) > 1 else (words[i + 1] if i + 1 < len(words) else None)
            if nxt in UNITS[1:10]:
                value += UNITS.index(nxt)
                i += 0 if len(w) > 1 else 1
            out.append(str(value))
        elif w[0] in UNITS:
            out.append(str(UNITS.index(w[0])))
        elif w[0] in ORD:
            out.append(ORD[w[0]])
        else:
            out.extend(w)
        i += 1
    return out


def wer(ref: str, hyp: str) -> tuple:
    r, h = norm_words(ref), norm_words(hyp)
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(h) + 1):
            cur = min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
            prev, d[j] = d[j], cur
    return d[len(h)], max(len(r), 1)


def literal_ok(text: str, literal) -> bool:
    options = literal if isinstance(literal, list) else [literal]
    return any(o in text for o in options)


def judge_synthetic(case: dict, text: str) -> dict:
    errors, words = wer(case["expected"], text)
    missing = [l if isinstance(l, str) else l[0] for l in case.get("literals", []) if not literal_ok(text, l)]
    present = [a for a in case.get("absent", []) if re.search(r"(?<![\w])" + re.escape(a) + r"(?![\w])", text, re.I)]
    structure = True
    if "paragraphs" in case:
        structure &= len([p for p in re.split(r"\n\s*\n", text.strip()) if p.strip()]) == case["paragraphs"]
    if "list" in case:
        structure &= len(re.findall(r"(?m)^\s*\d+\.\s", text)) == case["list"]
    return {"errors": errors, "words": words, "missing": missing, "present": present, "structure": structure,
            "ready": errors == 0 and not missing and not present and structure}


def meaning_flags(raw: str, final: str, case: dict, edits: list) -> list:
    """Cleanup-introduced risks: lost negations, code literals or numbers not expected to disappear.
    Negations inside validated repair edits (cue words, or a negated clause restated as negated) are accounted for."""
    flags = []
    allowed = " ".join(a.lower() for a in case.get("absent", [])) if case else ""
    removed = sum(len(NEG.findall(e)) for e in edits if e.startswith("repair:") or e.startswith("repetition:"))
    if len(NEG.findall(final)) < len(NEG.findall(raw)) - removed:
        flags.append("negation removed")
    folded = final.lower().replace(":", ".")
    for token in set(CODE.findall(raw)) | set(NUM.findall(raw)):
        t = token.rstrip(".").lower().replace(":", ".")
        if t not in folded and t not in allowed:
            flags.append(f"lost '{token}'")
    return flags


def pct(values: list, q: float):
    if not values:
        return None
    values = sorted(values)
    return values[min(len(values) - 1, int(round(q * (len(values) - 1))))]


def load(path: Path) -> dict:
    return {json.loads(l)["clip"]: json.loads(l) for l in open(path)} if path.exists() else {}


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", default=str(DATA / "runs"))
    parser.add_argument("--sets", default="synthetic,wispr-dev")
    parser.add_argument("--paste-ms", type=float, default=float("nan"), help="measured paste overhead added to latency, if known")
    args = parser.parse_args()
    sets = args.sets.split(",")
    manifest = {json.loads(l)["clip"]: json.loads(l) for l in open(DATA / "manifest.jsonl")}
    cases = {c["id"]: c for c in json.load(open(ROOT / "bench/cases.json"))["cases"]}
    reviews = {}
    for f in (DATA / "review").glob("*-answers.jsonl") if (DATA / "review").exists() else []:
        for l in open(f):
            a = json.loads(l)
            reviews[(a["clip"], a["config"])] = a["verdict"]
    lines = [f"# LocalFlow scorecard ({', '.join(sets)})", ""]
    header = "| Config | Clips | Ready (auto, synthetic) | WER synthetic | Literals kept | Meaning flags | Ready (blind review, real) | Meaning changes (review) | Release→text p50/p95 ≤15 s (ms) | >15 s p95 (ms) | Errors/timeouts |"
    lines += [header, "|---" * (header.count("|") - 1) + "|"]
    failures = {}
    for name, file in CONFIGS:
        runs = {k: v for k, v in load(Path(args.runs) / file).items() if manifest.get(k, {}).get("set") in sets}
        if not runs:
            lines.append(f"| {name} | 0 | – | – | – | – | – | – | – | – | – |")
            continue
        ready = n_syn = err_sum = word_sum = lit_ok = lit_n = flags_n = errors = 0
        short, long_ = [], []
        rev_ready = rev_n = rev_meaning = 0
        failures[name] = []
        for clip, run in runs.items():
            m = manifest[clip]
            if run.get("error"):
                errors += 1
                failures[name].append(f"{clip}: error {run['error']}")
                continue
            latency = (run.get("release_to_result_ms") or 0) + (run.get("cleanup_ms") or 0)
            if args.paste_ms == args.paste_ms:
                latency += args.paste_ms
            (short if m["duration"] <= 15 else long_).append(latency)
            text = run.get("text") or ""
            if m["set"] == "synthetic":
                case = cases[clip]
                j = judge_synthetic(case, text)
                n_syn += 1
                ready += j["ready"]
                err_sum += j["errors"]
                word_sum += j["words"]
                lit_n += len(case.get("literals", []))
                lit_ok += len(case.get("literals", [])) - len(j["missing"])
                flags = meaning_flags(run["raw_text"], text, case, run.get("edits", [])) if "raw_text" in run else []
                flags_n += bool(flags)
                if not j["ready"] or flags:
                    detail = [f"WER {j['errors']}/{j['words']}"] + [f"missing {x}" for x in j["missing"]] + [f"kept '{x}'" for x in j["present"]]
                    detail += [] if j["structure"] else ["format"]
                    failures[name].append(f"{clip} ({case['cat']}): " + ", ".join(detail + flags) + f" → {text!r}"[:240])
            verdict = reviews.get((clip, name))
            if verdict:
                rev_n += 1
                rev_ready += verdict == "ready"
                rev_meaning += verdict == "meaning"
        p = lambda v, q: "–" if pct(v, q) is None else f"{pct(v, q):.0f}"
        lines.append(f"| {name} | {len(runs)} | {ready}/{n_syn} | {err_sum / max(word_sum, 1):.1%} | {lit_ok}/{lit_n} | {flags_n} | "
                     f"{f'{rev_ready}/{rev_n}' if rev_n else 'not reviewed'} | {rev_meaning if rev_n else '–'} | {p(short, .5)}/{p(short, .95)} (n={len(short)}) | {p(long_, .95)} (n={len(long_)}) | {errors} |")
    lines += ["", "Latency is replay release-to-final-text plus cleanup; it excludes the paste itself unless --paste-ms is given.",
              "Meaning flags are automatic warnings (lost negation, number, or code literal versus the raw transcript); review them manually.", ""]
    for name, items in failures.items():
        if items:
            lines += [f"## Remaining synthetic failures — {name} ({len(items)})", ""] + [f"- {x}" for x in items] + [""]
    report = "\n".join(lines)
    out = DATA / "scorecard.md"
    out.write_text(report)
    print(report)


if __name__ == "__main__":
    main()
