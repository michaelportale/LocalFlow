#!/usr/bin/env python3
"""Score recognition-replay runs (python3 stdlib, 3.9+).

usage: score_recognition.py RUN.jsonl [RUN.jsonl ...] [--manifest M] [--cases C] [--json OUT] [--show clip,clip]

- synthetic: corpus WER vs `reference` (paste-ready expected text), overall and by category; also WER vs the
  verbatim `spoken` script from cases.json (raw recognizer accuracy, no cleanup expected); literal hits.
- wispr-dev: WER vs `wispr_asr`, reported as "disagreement with Wispr ASR" (pseudo-reference only), plus the
  most frequent differing words. Never prints real-clip transcripts.
- wispr-holdout rows are ignored even if present.
"""
import argparse
import collections
import json
import re
import statistics
import sys

UNITS = {
    "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
    "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
    "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
}
TENS = {"twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90}
CATEGORIES = ["ordinary", "names", "code", "correction", "disfluency", "format", "instruction", "ambiguity", "long"]


def strip_punct(text):
    # Keep . / - : only when between alphanumerics; everything else that is not a word char or space goes.
    out = []
    for i, ch in enumerate(text):
        if ch.isalnum() or ch.isspace():
            out.append(ch)
        elif ch in "./-:" and 0 < i < len(text) - 1 and text[i - 1].isalnum() and text[i + 1].isalnum():
            out.append(ch)
        elif ch in "'\u2019":
            continue  # don't -> dont (joins instead of splitting)
        else:
            out.append(" ")
    return "".join(out)


def numbers_to_digits(tokens):
    result = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if "-" in tok:
            a, _, b = tok.partition("-")
            if a in TENS and b in UNITS and 0 < UNITS[b] < 10:
                result.append(str(TENS[a] + UNITS[b]))
                i += 1
                continue
        if tok in TENS:
            nxt = tokens[i + 1] if i + 1 < len(tokens) else None
            if nxt in UNITS and 0 < UNITS[nxt] < 10:
                result.append(str(TENS[tok] + UNITS[nxt]))
                i += 2
                continue
            result.append(str(TENS[tok]))
        elif tok in UNITS:
            result.append(str(UNITS[tok]))
        else:
            result.append(tok)
        i += 1
    return result


def normalize(text):
    text = (text or "").lower()
    text = strip_punct(text)
    return numbers_to_digits(text.split())


def align(ref, hyp):
    """Levenshtein alignment -> list of (op, ref_word, hyp_word); op in = S D I."""
    n, m = len(ref), len(hyp)
    d = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1):
        d[i][0] = i
    for j in range(m + 1):
        d[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            cost = 0 if ref[i - 1] == hyp[j - 1] else 1
            d[i][j] = min(d[i - 1][j - 1] + cost, d[i - 1][j] + 1, d[i][j - 1] + 1)
    ops = []
    i, j = n, m
    while i > 0 or j > 0:
        if i > 0 and j > 0 and d[i][j] == d[i - 1][j - 1] + (0 if ref[i - 1] == hyp[j - 1] else 1):
            ops.append(("=" if ref[i - 1] == hyp[j - 1] else "S", ref[i - 1], hyp[j - 1]))
            i, j = i - 1, j - 1
        elif i > 0 and d[i][j] == d[i - 1][j] + 1:
            ops.append(("D", ref[i - 1], None))
            i -= 1
        else:
            ops.append(("I", None, hyp[j - 1]))
            j -= 1
    return list(reversed(ops))


def edits(ref, hyp):
    ops = align(ref, hyp)
    return sum(1 for o in ops if o[0] != "="), ops


def literal_hits(text, literals):
    hits = 0
    misses = []
    for entry in literals or []:
        alts = entry if isinstance(entry, list) else [entry]
        if any(a in (text or "") for a in alts):
            hits += 1
        else:
            misses.append(alts[0])
    return hits, len(literals or []), misses


def pct(e, n):
    return round(100.0 * e / n, 1) if n else None


def score_run(path, manifest, cases):
    rows = [json.loads(l) for l in open(path) if l.strip()]
    rows = [r for r in rows if r.get("set") in ("synthetic", "wispr-dev")]
    backend = rows[0]["backend"] if rows else path
    out = {"run": path, "backend": backend, "clips": len(rows), "errors": sum(1 for r in rows if r.get("error"))}

    cat_e = collections.Counter()
    cat_n = collections.Counter()
    cat_ev = collections.Counter()
    cat_nv = collections.Counter()
    lit_hit = lit_tot = 0
    lit_misses = []
    per_clip = {}
    for r in rows:
        if r["set"] != "synthetic":
            continue
        m = manifest[r["clip"]]
        case = cases.get(r["clip"], {})
        ref = normalize(m["reference"])
        hyp = normalize(r.get("text"))
        e, _ = edits(ref, hyp)
        ev, _ = edits(normalize(case.get("spoken", m["reference"])), hyp)
        cat = m.get("cat") or case.get("cat")
        for key in (cat, "_all"):
            cat_e[key] += e
            cat_n[key] += len(ref)
            cat_ev[key] += ev
            cat_nv[key] += len(normalize(case.get("spoken", m["reference"])))
        h, t, miss = literal_hits(r.get("text"), case.get("literals"))
        lit_hit += h
        lit_tot += t
        lit_misses += [(r["clip"], x) for x in miss]
        per_clip[r["clip"]] = {"wer": pct(e, len(ref)), "wer_verbatim": pct(ev, len(normalize(case.get("spoken", "")))),
                               "literal_misses": miss}
    out["synthetic_wer"] = pct(cat_e["_all"], cat_n["_all"])
    out["synthetic_wer_vs_spoken"] = pct(cat_ev["_all"], cat_nv["_all"])
    out["synthetic_wer_by_cat"] = {c: pct(cat_e[c], cat_n[c]) for c in CATEGORIES if cat_n[c]}
    out["synthetic_wer_vs_spoken_by_cat"] = {c: pct(cat_ev[c], cat_nv[c]) for c in CATEGORIES if cat_nv[c]}
    out["literal_hits"] = [lit_hit, lit_tot]
    out["literal_misses"] = lit_misses
    out["per_clip"] = per_clip

    we = wn = 0
    diffs = collections.Counter()
    per_wispr = []
    for r in rows:
        if r["set"] != "wispr-dev":
            continue
        ref = normalize(manifest[r["clip"]].get("wispr_asr"))
        hyp = normalize(r.get("text"))
        e, ops = edits(ref, hyp)
        we += e
        wn += len(ref)
        per_wispr.append((r["clip"], pct(e, len(ref))))
        for op, a, b in ops:
            if op == "S":
                diffs["%s→%s" % (a, b)] += 1
            elif op == "D":
                diffs["%s→∅" % a] += 1
            elif op == "I":
                diffs["∅→%s" % b] += 1
    out["wispr_dev_disagreement"] = pct(we, wn)
    out["wispr_dev_per_clip"] = per_wispr
    out["wispr_dev_top_diffs"] = diffs.most_common(25)

    def stats(sub):
        v = [r["release_to_result_ms"] for r in sub if r.get("release_to_result_ms") is not None]
        if not v:
            return None
        v.sort()
        p95 = v[min(len(v) - 1, int(round(0.95 * (len(v) - 1))))]
        return {"n": len(v), "p50": round(statistics.median(v)), "p95": round(p95), "max": round(v[-1])}

    out["release_to_result"] = {
        "le_15s": stats([r for r in rows if r["audio_s"] <= 15]),
        "gt_15s": stats([r for r in rows if r["audio_s"] > 15]),
    }
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("runs", nargs="+")
    ap.add_argument("--manifest", default="local-data/bench/manifest.jsonl")
    ap.add_argument("--cases", default="bench/cases.json")
    ap.add_argument("--json")
    ap.add_argument("--show", default="", help="comma-separated synthetic clip ids to print raw text for")
    args = ap.parse_args()

    manifest = {}
    for line in open(args.manifest):
        if line.strip():
            o = json.loads(line)
            if o.get("set") in ("synthetic", "wispr-dev"):
                manifest[o["clip"]] = o
    cases = {c["id"]: c for c in json.load(open(args.cases))["cases"]}

    results = [score_run(p, manifest, cases) for p in args.runs]
    for r in results:
        print("== %s (%s) clips=%d errors=%d" % (r["backend"], r["run"], r["clips"], r["errors"]))
        print("  synthetic WER vs reference: %s%%   vs spoken script: %s%%" % (r["synthetic_wer"], r["synthetic_wer_vs_spoken"]))
        print("  by category (ref | spoken): " + ", ".join(
            "%s %s|%s" % (c, r["synthetic_wer_by_cat"].get(c), r["synthetic_wer_vs_spoken_by_cat"].get(c))
            for c in CATEGORIES if c in r["synthetic_wer_by_cat"]))
        print("  literal hits: %d/%d" % tuple(r["literal_hits"]))
        print("  literal misses: " + "; ".join("%s:%s" % m for m in r["literal_misses"]))
        print("  wispr-dev disagreement with Wispr ASR: %s%%  per clip: %s" % (
            r["wispr_dev_disagreement"], ", ".join("%s=%s" % x for x in r["wispr_dev_per_clip"])))
        print("  wispr-dev top differing words (wispr→backend): " + ", ".join(
            "%s×%d" % (k, v) for k, v in r["wispr_dev_top_diffs"][:15]))
        print("  release→result ms: %s" % json.dumps(r["release_to_result"]))
    if args.show:
        want = args.show.split(",")
        texts = {}
        for p in args.runs:
            for line in open(p):
                o = json.loads(line)
                if o.get("set") == "synthetic" and o["clip"] in want:
                    texts.setdefault(o["clip"], []).append((o["backend"], o.get("text")))
        for clip in want:
            print("-- %s spoken: %s" % (clip, cases.get(clip, {}).get("spoken")))
            for b, t in texts.get(clip, []):
                print("   %-9s %s" % (b, t))
    if args.json:
        with open(args.json, "w") as f:
            json.dump(results, f, indent=1, ensure_ascii=False)


if __name__ == "__main__":
    sys.exit(main())
