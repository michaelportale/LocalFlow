#!/usr/bin/env python3
"""Real-voice accuracy: read 25 fixed sentences aloud, then score the default pipeline and Apple Dictation.

  python3 bench/real-voice/run.py record            # shows each sentence, records until Enter (resumes where you stopped)
  python3 bench/real-voice/run.py score             # transcribes every recording and writes bench/results/<date>-real-voice/
  python3 bench/real-voice/run.py selfcheck         # checks the scoring code; no microphone or models
  python3 bench/real-voice/run.py rehearse          # runs the whole pipeline on macOS `say` audio; publishes nothing

Nothing is transcribed until all 25 are recorded, so a take cannot be redone because of its score.
Recordings stay in git-ignored local-data/real-voice. python3 stdlib plus ffmpeg.
"""
import argparse, datetime, importlib.util, json, os, platform, re, signal, subprocess, sys, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ROWS = [l.split("\t", 1) for l in (ROOT / "bench/real-voice/sentences.txt").read_text().splitlines() if l.strip()]
SENTENCES = [text for _, text in ROWS]
GROUPS = [group for group, _ in ROWS]  # "vocab": contains a term from the vocabulary both systems get; "everyday": none
DATA = ROOT / "local-data/real-voice"
REPLAY = ROOT / "local-data/bench/recognition-build/release/recognition-replay"
BACKENDS = [("parakeet-boost", "LocalFlow default (Parakeet v2 + name boosting + cleanup)"),
            ("apple", "Apple Dictation (DictationTranscriber, as returned)")]
spec = importlib.util.spec_from_file_location("score", ROOT / "bench/score.py")
score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(score)


def sh(*cmd):
    return subprocess.run(cmd, capture_output=True, text=True).stdout.strip()


def wav(directory, i):
    return directory / f"rv{i:02d}.wav"


def seconds(path):
    m = re.search(r"estimated duration: ([\d.]+)", sh("/usr/bin/afinfo", str(path)))
    return float(m.group(1)) if m else 0.0


def peak_db(path):
    err = subprocess.run(["ffmpeg", "-hide_banner", "-i", str(path), "-af", "volumedetect", "-f", "null", "-"], capture_output=True, text=True).stderr
    m = re.search(r"max_volume: (-?[\d.]+) dB", err)
    return float(m.group(1)) if m else -99.0


def take(path, mic):
    """Records until Enter. Says to speak only once audio is arriving, and keeps a short tail after Enter."""
    tmp = path.with_suffix(".part.wav")
    tmp.unlink(missing_ok=True)
    proc = subprocess.Popen(["ffmpeg", "-loglevel", "error", "-f", "avfoundation", "-i", f":{mic}", "-ac", "1", "-ar", "16000",
                             "-c:a", "pcm_s16le", "-flush_packets", "1", "-y", str(tmp)], stdin=subprocess.DEVNULL)
    deadline = time.time() + 30
    while not (tmp.exists() and tmp.stat().st_size > 4000):
        if proc.poll() is not None or time.time() > deadline:
            proc.kill()
            sys.exit(f"Could not record from '{mic}'. Allow microphone access for this terminal, or set LOCALFLOW_MIC to a name from:\n"
                     "  ffmpeg -f avfoundation -list_devices true -i ''")
        time.sleep(0.05)
    input("  RECORDING. Read it, then press Enter. ")
    time.sleep(0.4)
    proc.send_signal(signal.SIGINT)
    proc.wait()
    return tmp


def record():
    DATA.mkdir(parents=True, exist_ok=True)
    os.chmod(DATA.parent, 0o700)
    os.chmod(DATA, 0o700)
    mic = os.environ.get("LOCALFLOW_MIC", "MacBook Pro Microphone")
    print(f"Microphone: {mic}. {len(SENTENCES)} sentences. Read at your normal dictation pace.\n"
          "Redo a take only if you misread it. No transcript is shown until the end.\n")
    for i, text in enumerate(SENTENCES, 1):
        if wav(DATA, i).exists():
            continue
        while True:
            print(f"\n[{i}/{len(SENTENCES)}]\n\n  {text}\n")
            input("  Press Enter to start recording. ")
            tmp = take(wav(DATA, i), mic)
            length, peak = seconds(tmp), peak_db(tmp)
            if peak < -45 or length < 1:
                print(f"  Nothing audible ({length:.1f} s, peak {peak:.0f} dB). Wrong microphone? Try again.")
                continue
            if input(f"  Got {length:.1f} s. Enter to keep, r to redo if you misread it: ").strip().lower() == "r":
                with open(DATA / "retakes.log", "a") as f:
                    f.write(f"{i}\n")
                continue
            tmp.rename(wav(DATA, i))
            os.chmod(wav(DATA, i), 0o600)
            break
    print("\nAll recorded. Next: python3 bench/real-voice/run.py score")


def corpus_wer(pairs):
    errors = words = 0
    for ref, hyp in pairs:
        e, w = score.wer(ref, hyp)
        errors, words = errors + e, words + w
    return errors, words


def transcribe(directory):
    missing = [i for i in range(1, len(SENTENCES) + 1) if not wav(directory, i).exists()]
    if missing:
        sys.exit(f"{len(missing)} of {len(SENTENCES)} sentences are not recorded yet: {missing}")
    if not REPLAY.exists():
        subprocess.run(["swift", "build", "-c", "release", "--package-path", "bench/recognition", "--scratch-path",
                        "local-data/bench/recognition-build"], cwd=ROOT, check=True)
    subprocess.run(["bash", "bench/run-cleanup.sh", "none"], cwd=ROOT, check=True)  # builds .build/cleanup-replay
    manifest = directory / "manifest.jsonl"
    manifest.write_text("".join(json.dumps({"clip": f"rv{i:02d}", "set": "real-voice", "audio": str(wav(directory, i)),
                                            "duration": seconds(wav(directory, i)), "reference": t}) + "\n" for i, t in enumerate(SENTENCES, 1)))
    runs = {}
    for backend, _ in BACKENDS:
        out = directory / f"{backend}.jsonl"
        subprocess.run([str(REPLAY), "--backend", backend, "--sets", "real-voice", "--manifest", str(manifest), "--pace", "1.0", "--out", str(out)], cwd=ROOT, check=True)
        subprocess.run([str(ROOT / ".build/cleanup-replay"), str(out), str(directory / f"{backend}.cleaned.jsonl")], cwd=ROOT, check=True)
        runs[backend] = {"raw": {r["clip"]: r for r in map(json.loads, open(out))},
                         "cleaned": {r["clip"]: r for r in map(json.loads, open(directory / f"{backend}.cleaned.jsonl"))},
                         "meta": json.loads((directory / f"{backend}.meta.json").read_text())}
    return runs


def summarize(runs):
    clips = [f"rv{i:02d}" for i in range(1, len(SENTENCES) + 1)]
    ref = dict(zip(clips, SENTENCES))
    out = {"sentences": len(clips), "reference_words": corpus_wer([(t, t) for t in SENTENCES])[1], "systems": {}}
    group_of = dict(zip(clips, GROUPS))
    for backend, name in BACKENDS:
        failed = [c for c in clips if c not in runs[backend]["raw"] or runs[backend]["raw"][c].get("error")]
        text = lambda kind, c: "" if c in failed else runs[backend][kind][c]["text"]  # a failed clip counts every word as wrong
        entry = {"name": name, "errored_clips": len(failed)}
        for kind in ("raw", "cleaned"):
            e, w = corpus_wer([(ref[c], text(kind, c)) for c in clips])
            entry[kind] = {"word_errors": e, "wer": round(e / w, 4), "sentences_without_errors": sum(score.wer(ref[c], text(kind, c))[0] == 0 for c in clips)}
        entry["headline"] = "cleaned" if backend == "parakeet-boost" else "raw"
        kind = entry["headline"]
        entry["by_group"] = {}
        for group in ("vocab", "everyday"):
            members = [c for c in clips if group_of[c] == group]
            e, w = corpus_wer([(ref[c], text(kind, c)) for c in members])
            entry["by_group"][group] = {"sentences": len(members), "reference_words": w, "word_errors": e, "wer": round(e / w, 4),
                                        "sentences_without_errors": sum(score.wer(ref[c], text(kind, c))[0] == 0 for c in members)}
        out["systems"][backend] = entry
    a, b = (runs["parakeet-boost"]["cleaned"], runs["apple"]["raw"])
    per = []
    for c in clips:
        x, y = (a.get(c, {}).get("text", ""), b.get(c, {}).get("text", ""))
        per.append({"clip": c, "group": group_of[c], "said": ref[c], "default": x, "apple": y, "default_errors": score.wer(ref[c], x)[0], "apple_errors": score.wer(ref[c], y)[0]})
    out["per_sentence"] = per
    out["default_better"] = sum(p["default_errors"] < p["apple_errors"] for p in per)
    out["apple_better"] = sum(p["default_errors"] > p["apple_errors"] for p in per)
    out["tied"] = sum(p["default_errors"] == p["apple_errors"] for p in per)
    vocab = runs["apple"]["meta"].get("vocabulary_terms")
    out["vocabulary_terms_given_to_both"] = vocab
    return out


def vocabulary_overlap():
    """Checks the group labels against the vocabulary both systems are given; returns how many sentences contain a term."""
    path = Path.home() / "Library/Application Support/LocalFlow/vocabulary.txt"
    terms = (path.read_text().splitlines() if path.exists() else []) + (ROOT / "bench/vocabulary-code.txt").read_text().splitlines()
    words = lambda t: " " + " ".join(score.norm_words(t)) + " "
    hits = [any(words(t) in words(s) for t in terms if t.strip()) for s in SENTENCES]
    wrong = [i + 1 for i, (hit, g) in enumerate(zip(hits, GROUPS)) if hit != (g == "vocab")]
    if wrong:
        sys.exit(f"Group labels disagree with the vocabulary on sentences {wrong}; fix sentences.txt or the vocabulary before scoring.")
    return sum(hits)


def publish(result):
    date = datetime.date.today().isoformat()
    result = {"date": date, "speakers": 1,
              "machine": {"model": sh("/usr/sbin/sysctl", "-n", "hw.model"), "chip": sh("/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"),
                          "macos": f"{sh('/usr/bin/sw_vers', '-productVersion')} ({sh('/usr/bin/sw_vers', '-buildVersion')})", "python": platform.python_version()},
              "models": {"default": "FluidInference/parakeet-tdt-0.6b-v2-coreml via FluidAudio 0.18.2, Parakeet CTC 110M name boosting, rule-based cleanup",
                         "apple": "DictationTranscriber via SpeechAnalyzer, en-US, system model"},
              "microphone": os.environ.get("LOCALFLOW_MIC", "MacBook Pro Microphone"),
              "retakes": len((DATA / "retakes.log").read_text().split()) if (DATA / "retakes.log").exists() else 0,
              "sentences_containing_a_vocabulary_term": vocabulary_overlap(), **result}
    out = ROOT / "bench/results" / f"{date}-real-voice"
    out.mkdir(parents=True, exist_ok=True)
    (out / "results.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
    s = result["systems"]
    n = result["sentences"]
    row = lambda b, k, label: f"| {label} | {s[b][k]['wer']:.1%} | {s[b][k]['word_errors']} of {result['reference_words']} | {s[b][k]['sentences_without_errors']} of {n} |"
    md = [f"# Real-voice accuracy, {date}", "",
          f"{n} scripted everyday sentences read aloud by one speaker (me), {result['reference_words']} reference words. "
          f"{result['machine']['model']} ({result['machine']['chip']}), macOS {result['machine']['macos']}, {result['microphone']}.", "",
          f"Both systems heard the same recordings and were given the same {result['vocabulary_terms_given_to_both']}-term vocabulary; "
          f"{result['sentences_containing_a_vocabulary_term']} of the {n} sentences contain one of those terms. "
          f"Nothing was transcribed until all {n} were recorded. Misread takes redone: {result['retakes']}.", "",
          "| System | Word error rate | Word errors | Sentences with no word errors |", "|---|---|---|---|",
          row("parakeet-boost", "cleaned", "LocalFlow default: Parakeet v2 + name boosting + cleanup"),
          row("apple", "raw", "Apple Dictation, as returned"),
          row("parakeet-boost", "raw", "(for reference) LocalFlow default before cleanup"),
          row("apple", "cleaned", "(for reference) Apple Dictation + LocalFlow cleanup"), "",
          "By group: sentences with a vocabulary name or term, and everyday sentences without one.", "",
          "| System | Group | Sentences | Word error rate | Word errors | Sentences with no word errors |", "|---|---|---|---|---|---|"] + [
          f"| {label} | {g} | {s[b]['by_group'][g]['sentences']} | {s[b]['by_group'][g]['wer']:.1%} | {s[b]['by_group'][g]['word_errors']} of {s[b]['by_group'][g]['reference_words']} | {s[b]['by_group'][g]['sentences_without_errors']} |"
          for b, label in (("parakeet-boost", "LocalFlow default"), ("apple", "Apple Dictation")) for g in ("vocab", "everyday")] + ["",
          f"Sentence by sentence, the default had fewer errors on {result['default_better']}, Apple Dictation on {result['apple_better']}, tied on {result['tied']}. "
          f"Clips that returned an error: default {s['parakeet-boost']['errored_clips']}, Apple {s['apple']['errored_clips']}.", "",
          "\"Apple Dictation\" is Apple's `DictationTranscriber` speech API called directly, not the system Dictation feature in the keyboard settings. "
          "Word errors ignore case, most punctuation and number spelling (`bench/score.py`). Reading from a script is easier than speaking freely, "
          "and one speaker on one microphone says nothing about other voices.", "",
          "Every sentence, both outputs and the error counts are in [results.json](results.json). The sentences are scripted, so publishing them reveals nothing private; the recordings stay local.", ""]
    (out / "README.md").write_text("\n".join(md))
    print("\n".join(md))
    print(f"\nWrote {out}")


def rehearse():
    directory = ROOT / "local-data/real-voice-rehearsal"
    directory.mkdir(parents=True, exist_ok=True)
    os.chmod(directory.parent, 0o700)
    for i, t in enumerate(SENTENCES, 1):
        if not wav(directory, i).exists():
            subprocess.run(["/usr/bin/say", "-o", str(wav(directory, i)), "--data-format=LEI16@16000", t], check=True)
    r = summarize(transcribe(directory))
    print(json.dumps({k: v for k, v in r.items() if k != "per_sentence"}, indent=1))
    for p in r["per_sentence"]:
        if p["default_errors"] or p["apple_errors"]:
            print(json.dumps(p))
    print("Synthetic speech: a rehearsal, not a result. Nothing was published.")


def selfcheck():
    assert len(SENTENCES) == 25, len(SENTENCES)
    assert len(set(SENTENCES)) == 25
    assert GROUPS.count("vocab") == 8 and set(GROUPS) == {"vocab", "everyday"}
    assert score.wer("Ask Priya about Postgres.", "ask priya about postgres")[0] == 0
    assert score.wer("a b c d", "a x c") == (2, 4)
    assert corpus_wer([("a b", "a b"), ("c d", "c")]) == (1, 4)
    ok = lambda t: {f"rv{i:02d}": {"text": x} for i, x in enumerate(t, 1)}
    apple = ok(SENTENCES)
    apple["rv01"] = {"text": "", "error": "boom"}
    r = summarize({"parakeet-boost": {"raw": ok(SENTENCES), "cleaned": ok(SENTENCES), "meta": {}}, "apple": {"raw": apple, "cleaned": apple, "meta": {}}})
    assert r["systems"]["parakeet-boost"]["cleaned"]["wer"] == 0
    assert r["systems"]["apple"]["errored_clips"] == 1 and r["systems"]["apple"]["raw"]["word_errors"] == score.wer(SENTENCES[0], "")[1]
    assert (r["default_better"], r["apple_better"], r["tied"]) == (1, 0, 24)
    g = r["systems"]["apple"]["by_group"]
    assert g["vocab"]["sentences"] == 8 and g["everyday"]["sentences"] == 17
    assert g["vocab"]["word_errors"] + g["everyday"]["word_errors"] == r["systems"]["apple"]["raw"]["word_errors"]
    print("PASS: real-voice scoring checks; no microphone or models")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["record", "score", "selfcheck", "rehearse"])
    command = parser.parse_args().command
    {"record": record, "score": lambda: publish(summarize(transcribe(DATA))), "selfcheck": selfcheck, "rehearse": rehearse}[command]()
