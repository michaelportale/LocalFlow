#!/usr/bin/env python3
"""Write a commit-safe summary of local benchmark runs to bench/results/<date>/.

Reads the git-ignored run files under local-data/bench and writes numbers only:
no transcript text, no clip IDs and no file paths. python3 stdlib only.

  python3 bench/publish-results.py --date 2026-11-19 --note "what else the machine was doing"

Inputs it looks for (each is optional; missing ones are reported as not run):
  local-data/bench/holdout/<backend>.jsonl[.cleaned]   held-out replays (--final-eval)
  local-data/bench/runs/<backend>.jsonl[.cleaned]      synthetic replays
  local-data/bench/llm-edits/run-output.txt            stdout of bench/llm-edits/run.sh
"""
import argparse, difflib, importlib.util, json, platform, re, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "local-data/bench"
BACKENDS = [("apple", "Apple Dictation"), ("parakeet", "Parakeet v2"), ("parakeet-boost", "Parakeet v2 + name boosting")]
spec = importlib.util.spec_from_file_location("score", ROOT / "bench/score.py")
score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(score)


def sh(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def rows(path):
    return [json.loads(l) for l in open(path)] if path.exists() else []


def dist(values):
    values = [v for v in values if v is not None]
    if not values:
        return None
    return {"n": len(values), "p50": round(score.pct(values, .5)), "p95": round(score.pct(values, .95)), "max": round(max(values))}


def recognition(directory, wanted_set):
    out = {}
    for backend, _ in BACKENDS:
        run = [r for r in rows(directory / f"{backend}.jsonl") if r["set"] == wanted_set]
        if not run:
            continue
        ok = [r for r in run if not r.get("error")]
        ms = lambda sel: dist([r["release_to_result_ms"] for r in ok if sel(r)])
        meta = json.loads((directory / f"{backend}.meta.json").read_text()) if (directory / f"{backend}.meta.json").exists() else {}
        cleaned = {r["clip"]: r for r in rows(directory / f"{backend}.cleaned.jsonl") if r["set"] == wanted_set}
        out[backend] = {
            "clips": len(run), "audio_minutes": round(sum(r["audio_s"] for r in run) / 60, 1), "errors": len(run) - len(ok),
            "over_8s_app_deadline": sum(r["release_to_result_ms"] > 8000 for r in ok),
            "release_to_text_ms": {"all": ms(lambda r: True), "audio_15s_or_less": ms(lambda r: r["audio_s"] <= 15),
                                   "audio_over_15s": ms(lambda r: r["audio_s"] > 15)},
            "cleanup_ms": None if not cleaned else {k: round(v, 2) for k, v in zip(("p50", "p95", "max"), (
                score.pct([r["cleanup_ms"] for r in cleaned.values()], .5), score.pct([r["cleanup_ms"] for r in cleaned.values()], .95),
                max(r["cleanup_ms"] for r in cleaned.values())))},
            "cleanup_changed_clips": None if not cleaned else sum(r["text"] != r["raw_text"] for r in cleaned.values()),
            # Machine- and run-level facts from the harness; the model directory (a home path) is dropped.
            "harness": {k: (round(v, 1) if isinstance(v, float) else v) for k, v in meta.items()
                        if k in {"macos", "pace", "versions", "models_load_ms", "cold_load_ms", "warm_prepare_ms", "model_disk_mb",
                                 "peak_rss_mb_after_run", "vocabulary_terms", "vocab_terms", "ctc_model_disk_mb"}},
        }
    return out


def boost_effect(directory, wanted_set):
    plain = {r["clip"]: r for r in rows(directory / "parakeet.jsonl") if r["set"] == wanted_set and not r.get("error")}
    boost = {r["clip"]: r for r in rows(directory / "parakeet-boost.jsonl") if r["set"] == wanted_set and not r.get("error")}
    both = sorted(set(plain) & set(boost))
    if not both:
        return None
    changed_clips = changed_words = words = 0
    for clip in both:
        a, b = plain[clip]["text"].split(), boost[clip]["text"].split()
        words += len(a)
        edits = sum(max(i2 - i1, j2 - j1) for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(a=a, b=b, autojunk=False).get_opcodes() if tag != "equal")
        changed_words += edits
        changed_clips += edits > 0
    def extra(sel):
        d = [boost[c]["release_to_result_ms"] - plain[c]["release_to_result_ms"] for c in both if sel(plain[c])]
        return None if not d else {"n": len(d), "median": round(score.pct(d, .5)), "p95": round(score.pct(d, .95))}
    return {"paired_clips": len(both),
            "added_latency_ms": {"audio_15s_or_less": extra(lambda r: r["audio_s"] <= 15), "audio_over_15s": extra(lambda r: r["audio_s"] > 15)},
            "clips_with_changed_text": changed_clips, "words_changed": changed_words, "words_total": words,
            "note": "Counts where boosting changed the transcript. Whether each change is a fix was not checked."}


def synthetic_accuracy():
    cases = {c["id"]: c for c in json.load(open(ROOT / "bench/cases.json"))["cases"]}
    out = {}
    for backend, _ in BACKENDS:
        raw = {r["clip"]: r for r in rows(DATA / f"runs/{backend}.jsonl") if r["set"] == "synthetic" and not r.get("error")}
        cleaned = {r["clip"]: r for r in rows(DATA / f"runs/{backend}.cleaned.jsonl") if r["set"] == "synthetic" and not r.get("error")}
        if not raw:
            continue
        entry = {}
        for label, run in (("raw", raw), ("with_cleanup", cleaned)):
            if not run:
                continue
            judged = [score.judge_synthetic(cases[c], r["text"]) for c, r in run.items()]
            spoken = [score.wer(cases[c]["spoken"], r.get("raw_text", r["text"])) for c, r in run.items()]
            literals = sum(len(cases[c].get("literals", [])) for c in run)
            entry[label] = {"clips": len(run), "paste_ready": sum(j["ready"] for j in judged),
                            "wer_vs_expected_text": round(sum(j["errors"] for j in judged) / max(sum(j["words"] for j in judged), 1), 4),
                            "literals_kept": f"{literals - sum(len(j['missing']) for j in judged)}/{literals}"}
            if label == "raw":
                entry[label]["wer_vs_spoken_script"] = round(sum(e for e, _ in spoken) / max(sum(w for _, w in spoken), 1), 4)
        out[backend] = entry
    return out


def llm_repair():
    path = DATA / "llm-edits/run-output.txt"
    if not path.exists():
        return None
    keep, dropped = [], 0
    table = re.compile(r"^(== |set\s+n\s+repairOK|\S+\s+\d+\s+\d+\s+\d+\s+\d+\(\d+\)|items: |dev dictations \d+)")
    cold = cold_errors = 0
    for line in path.read_text().splitlines():
        if table.match(line):
            keep.append(line)
        elif line.startswith("  "):
            dropped += 1  # per-item detail lines quote dictated text
        elif re.match(r"^\S+ \d+ ms ", line):  # cold-start timing lines from run.sh
            cold += 1
            cold_errors += "Error" in line
    return {"tables": keep, "detail_lines_withheld": dropped, "cold_start_calls": cold, "cold_start_errors": cold_errors}


def table(header, body):
    return ["| " + " | ".join(header) + " |", "|" + "---|" * len(header)] + ["| " + " | ".join(str(c) for c in r) + " |" for r in body]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--date", required=True)
    parser.add_argument("--note", default="")
    args = parser.parse_args()
    memory = sh("/usr/sbin/sysctl", "-n", "hw.memsize")
    result = {
        "date": args.date,
        "machine": {"model": sh("/usr/sbin/sysctl", "-n", "hw.model"), "chip": sh("/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"),
                    "memory_gb": round(int(memory) / 1024**3) if memory.isdigit() else None,
                    "macos": sh("/usr/bin/sw_vers", "-productVersion") + " (" + sh("/usr/bin/sw_vers", "-buildVersion") + ")",
                    "swift": (sh("/usr/bin/xcrun", "swift", "--version").splitlines() or [""])[0], "python": platform.python_version()},
        "conditions": args.note,
        "held_out_real_dictation": {"recognition": recognition(DATA / "holdout", "wispr-holdout"), "name_boosting": boost_effect(DATA / "holdout", "wispr-holdout"),
                                    "accuracy": "not measured: these clips have no reference transcripts and no blind review was done"},
        "synthetic": {"recognition": recognition(DATA / "runs", "synthetic"), "name_boosting": boost_effect(DATA / "runs", "synthetic"),
                      "accuracy": synthetic_accuracy()},
        "llm_repair": llm_repair(),
    }
    out = ROOT / "bench/results" / args.date
    out.mkdir(parents=True, exist_ok=True)
    (out / "results.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")

    m = result["machine"]
    md = [f"# Benchmark results, {args.date}", "",
          f"Machine: {m['model']} ({m['chip']}, {m['memory_gb']} GB), macOS {m['macos']}. {m['swift']}.", ""]
    if args.note:
        md += [f"Conditions: {args.note}", ""]
    md += ["Generated by `bench/publish-results.py` from local run files. It contains numbers only; audio, transcripts and clip IDs stay in the git-ignored `local-data/`.",
           "Raw numbers: [results.json](results.json).", ""]
    names = dict(BACKENDS)
    for key, title, intro in (
            ("held_out_real_dictation", "Held-out real dictation",
             "Real dictations held out from tuning, with one exception: an earlier review of their output exposed two cleanup bugs (final punctuation), which were fixed before this run. Audio is replayed in real time (`--pace 1.0`); latency runs from the last audio chunk (key release) to final text."),
            ("synthetic", "Synthetic clips", "Scripted sentences from `bench/cases.json`, spoken by macOS `say` voices. They have exact expected text, so accuracy can be scored automatically. Synthetic speech is easier than real speech.")):
        section = result[key]
        md += [f"## {title}", "", intro, ""]
        if not section["recognition"]:
            md += ["Not run.", ""]
            continue
        body = []
        for backend, r in section["recognition"].items():
            t = r["release_to_text_ms"]
            f = lambda d: "–" if d is None else f"{d['p50']} / {d['p95']} (n={d['n']})"
            c = r["cleanup_ms"]
            body.append([names[backend], r["clips"], r["audio_minutes"], f(t["audio_15s_or_less"]), f(t["audio_over_15s"]), t["all"]["max"] if t["all"] else "–",
                         r["errors"], r["over_8s_app_deadline"], "–" if c is None else f"{c['p50']} / {c['p95']} / {c['max']}"])
        md += table(["Recognizer", "Clips", "Audio (min)", "Release to text, clips of 15 s or less: p50 / p95 ms", "Clips over 15 s: p50 / p95 ms", "Max ms", "Errors",
                     "Over the app's 8 s deadline", "Cleanup p50 / p95 / max ms"], body) + [""]
        b = section["name_boosting"]
        if b:
            e = lambda d: "not measured" if d is None else f"median {d['median']} ms, p95 {d['p95']} ms (n={d['n']})"
            md += [f"Name boosting, paired clip by clip against plain Parakeet on the same {b['paired_clips']} clips. Added latency on clips of 15 s or less: "
                   f"{e(b['added_latency_ms']['audio_15s_or_less'])}; on clips over 15 s: {e(b['added_latency_ms']['audio_over_15s'])}. "
                   f"It changed {b['words_changed']} of {b['words_total']} words, in {b['clips_with_changed_text']} clips. {b['note']}", ""]
        if key == "held_out_real_dictation":
            md += [f"Accuracy on real speech: {section['accuracy']}.", ""]
        else:
            body = []
            for backend, a in section["accuracy"].items():
                for label, title2 in (("raw", "raw"), ("with_cleanup", "with cleanup")):
                    if label in a:
                        s = a[label]
                        body.append([names[backend], title2, f"{s['paste_ready']}/{s['clips']}", f"{s['wer_vs_expected_text']:.1%}",
                                     f"{s['wer_vs_spoken_script']:.1%}" if "wer_vs_spoken_script" in s else "–", s["literals_kept"]])
            md += table(["Recognizer", "Output", "Scored correct", "Word error rate vs expected text", "Word error rate vs spoken script", "Literals kept"], body) + [
                "", "\"Scored correct\" is `judge_synthetic` in `bench/score.py`: no word errors after normalizing case, most punctuation and number words, "
                "every required literal present, no forbidden word left in, and the expected list or paragraph structure. It is not an exact string match.", ""]
    md += ["## On-device language-model repair (evaluated, not shipped)", ""]
    if result["llm_repair"]:
        md += ["Output of `bench/llm-edits/run.sh`: a model proposes spoken-correction repairs and the app's own validator accepts or rejects each one. "
               "`repairOK` is a correct repair, `noneOK` a correct decision to change nothing, `wrong` a repair that changed the meaning or was not wanted, `missed` a repair it should have made. Times are per call.", "",
               "```text"] + result["llm_repair"]["tables"] + ["```", "",
               f"{result['llm_repair']['detail_lines_withheld']} per-item detail lines are withheld because they quote dictated text. "
               f"Cold-start calls: {result['llm_repair']['cold_start_calls']}, of which {result['llm_repair']['cold_start_errors']} returned an error. "
               "A row whose `errors` equals its `n` means every call failed, so that configuration produced no result.", ""]
    else:
        md += ["Not run.", ""]
    (out / "README.md").write_text("\n".join(md))
    print(out)


if __name__ == "__main__":
    main()
