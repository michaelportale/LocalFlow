#!/usr/bin/env python3
"""Blind review of real dictations: which outputs are ready to paste without edits?

  python3 bench/review.py prepare --set wispr-holdout [--configs baseline,combined,wispr]
  python3 bench/review.py review  --set wispr-holdout      # interactive; plays audio with afplay
  python3 bench/review.py export  --set wispr-holdout      # unlabeled sheet for another judge

Outputs per clip are shuffled and identical texts are merged, so the reviewer cannot tell which app
produced them. 'wispr' is Wispr Flow's pasted text from the same dictation. Answers are written to
local-data/bench/review/<set>-answers.jsonl and read by bench/score.py. Everything stays local.
"""
import argparse, json, random, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "local-data/bench"
FILES = {"baseline": "apple.jsonl", "recognition": "parakeet.jsonl", "cleanup": "apple.cleaned.jsonl", "combined": "parakeet.cleaned.jsonl"}
VERDICTS = {"r": "ready", "e": "edit", "m": "meaning"}


def paths(name: str):
    d = DATA / "review"
    d.mkdir(parents=True, exist_ok=True)
    return d / f"{name}-sheet.jsonl", d / f"{name}-key.json", d / f"{name}-answers.jsonl"


def prepare(args) -> None:
    _, _, answers_path = paths(args.set)
    if answers_path.exists() and answers_path.stat().st_size > 0:
        if not args.force:
            raise SystemExit(f"{answers_path.name} already has answers for the current sheet. Score them first, or pass --force to archive them and start over.")
        answers_path.rename(answers_path.with_name(f"{args.set}-answers-{int(__import__('time').time())}.jsonl"))
    manifest = [json.loads(l) for l in open(DATA / "manifest.jsonl")]
    clips = [m for m in manifest if m["set"] == args.set]
    run_dir = Path(args.runs)
    runs = {c: {json.loads(l)["clip"]: json.loads(l) for l in open(run_dir / FILES[c])} for c in args.configs.split(",") if c in FILES and (run_dir / FILES[c]).exists()}
    rng = random.Random(args.seed)
    sheet, key = [], {}
    for m in clips:
        outputs = {}
        for config, run in runs.items():
            text = (run.get(m["clip"]) or {}).get("text")
            if text:
                outputs.setdefault(text.strip(), []).append(config)
        if "wispr" in args.configs.split(",") and (m.get("wispr_pasted") or m.get("wispr_formatted")):
            outputs.setdefault((m.get("wispr_pasted") or m["wispr_formatted"]).strip(), []).append("wispr")
        items = list(outputs.items())
        rng.shuffle(items)
        letters = "ABCDEFG"
        sheet.append({"clip": m["clip"], "audio": m["audio"], "duration": m["duration"], "options": {letters[i]: t for i, (t, _) in enumerate(items)}})
        key[m["clip"]] = {letters[i]: configs for i, (_, configs) in enumerate(items)}
    sheet_path, key_path, _ = paths(args.set)
    with open(sheet_path, "w") as f:
        for row in sheet:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    key_path.write_text(json.dumps(key))
    print(f"{len(sheet)} clips, configs {sorted(runs) + (['wispr'] if 'wispr' in args.configs else [])} → {sheet_path}")


def review(args) -> None:
    sheet_path, key_path, answers_path = paths(args.set)
    key = json.loads(key_path.read_text())
    done = {(a["clip"], a["letter"]) for a in map(json.loads, open(answers_path))} if answers_path.exists() else set()
    rows = [json.loads(l) for l in open(sheet_path)]
    print("For each option: r = ready to paste as is, e = needs an edit, m = meaning changed. p = play audio again, q = quit.\n")
    with open(answers_path, "a") as out:
        for n, row in enumerate(rows, 1):
            pending = [l for l in row["options"] if (row["clip"], l) not in done]
            if not pending:
                continue
            print(f"\n=== {n}/{len(rows)} · {row['duration']:.1f} s ===")
            player = subprocess.Popen(["/usr/bin/afplay", row["audio"]]) if not args.no_audio else None
            for letter in pending:
                print(f"\n[{letter}]\n{row['options'][letter]}\n")
                while True:
                    answer = input(f"{letter} verdict (r/e/m/p/q): ").strip().lower()
                    if answer == "p":
                        if player: player.kill()
                        player = subprocess.Popen(["/usr/bin/afplay", row["audio"]])
                        continue
                    if answer == "q":
                        if player: player.kill()
                        return
                    if answer in VERDICTS:
                        break
                note = input("  note (optional): ").strip() if answer != "r" else ""
                for config in key[row["clip"]][letter]:
                    out.write(json.dumps({"clip": row["clip"], "letter": letter, "config": config, "verdict": VERDICTS[answer], "note": note}) + "\n")
                out.flush()
            if player: player.kill()
    summarize(args)


def summarize(args) -> None:
    _, _, answers_path = paths(args.set)
    if not answers_path.exists():
        return
    tally = {}
    for a in map(json.loads, open(answers_path)):
        t = tally.setdefault(a["config"], {"ready": 0, "edit": 0, "meaning": 0})
        t[a["verdict"]] += 1
    for config, t in sorted(tally.items()):
        n = sum(t.values())
        print(f"{config:12s} ready {t['ready']}/{n}  needs edit {t['edit']}  meaning changed {t['meaning']}")


def export(args) -> None:
    sheet_path, _, _ = paths(args.set)
    for l in open(sheet_path):
        row = json.loads(l)
        print(json.dumps({"clip": row["clip"], "options": row["options"]}, ensure_ascii=False))


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("command", choices=["prepare", "review", "export", "summary"])
    p.add_argument("--set", required=True)
    p.add_argument("--configs", default="baseline,recognition,cleanup,combined,wispr")
    p.add_argument("--seed", type=int, default=7)
    p.add_argument("--runs", default=str(DATA / "runs"), help="directory with apple/parakeet(.cleaned).jsonl")
    p.add_argument("--no-audio", action="store_true")
    p.add_argument("--force", action="store_true", help="prepare: archive existing answers instead of refusing")
    a = p.parse_args()
    {"prepare": prepare, "review": review, "export": export, "summary": summarize}[a.command](a)
