#!/usr/bin/env python3
"""Improvement rounds over dictations kept by LocalFlow's opt-in evaluation archive.

A round takes a snapshot of the unreviewed dictations, you (or an agent) work on them, and closing the
round marks them consumed so LocalFlow deletes them on its next save or launch. Data that has been
improved around is not kept.

  python3 bench/round.py status            # how many kept dictations are waiting; whether a round is due
  python3 bench/round.py start             # snapshot: dev clips to study, held-out clips to judge blind
  (tune on localflow-dev; replay and review localflow-holdout with --final-eval, see README → Benchmark)
  python3 bench/round.py close             # consume dev clips and the held-out clips that were reviewed
  python3 bench/round.py close --all       # also consume held-out clips that were never reviewed

A round is due when at least --due held-out dictations are waiting (default 25): enough for a scorecard,
small enough to review in about 15 minutes.
"""
import argparse, json, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ARCHIVE = Path.home() / "Library/Application Support/LocalFlow/Evaluation"
ROUNDS = ROOT / "local-data/bench/rounds"
REVIEW = ROOT / "local-data/bench/review"


def kept() -> list:
    consumed = {l.split()[0] for l in open(ARCHIVE / "consumed.txt") if l.strip()} if (ARCHIVE / "consumed.txt").exists() else set()
    entries = [json.loads(p.read_text()) for p in sorted(ARCHIVE.glob("*.json"))] if ARCHIVE.exists() else []
    return [e for e in entries if e["id"] not in consumed and (ARCHIVE / f"{e['id']}.wav").exists()]


def current_round():
    rounds = sorted(ROUNDS.glob("round-*.json")) if ROUNDS.exists() else []
    open_rounds = [r for r in rounds if not json.loads(r.read_text()).get("closed")]
    return open_rounds[-1] if open_rounds else None


def status(args) -> None:
    entries = kept()
    dev = [e for e in entries if e["split"] == "dev"]
    hold = [e for e in entries if e["split"] == "holdout"]
    size = sum((ARCHIVE / f"{e['id']}.wav").stat().st_size for e in entries)
    edited = sum(1 for e in entries if e.get("edited"))
    print(f"kept: {len(entries)} ({len(dev)} dev, {len(hold)} held out), {size / 1e6:.1f} MB, {edited} with your edits")
    r = current_round()
    if r:
        print(f"open round: {r.name} — close it when done")
    elif len(hold) >= args.due:
        print(f"a round is due: {len(hold)} held-out dictations waiting (threshold {args.due}). Run: python3 bench/round.py start")
    else:
        print(f"no round due yet ({len(hold)}/{args.due} held-out dictations)")


def start(args) -> None:
    if current_round():
        raise SystemExit("A round is already open; close it first.")
    entries = kept()
    ROUNDS.mkdir(parents=True, exist_ok=True)
    n = len(list(ROUNDS.glob("round-*.json"))) + 1
    path = ROUNDS / f"round-{n:03d}.json"
    path.write_text(json.dumps({"started": time.strftime("%Y-%m-%dT%H:%M:%S"), "dev": [e["id"] for e in entries if e["split"] == "dev"],
                                "holdout": [e["id"] for e in entries if e["split"] == "holdout"]}, indent=1))
    print(f"{path.name}: {sum(e['split'] == 'dev' for e in entries)} dev, {sum(e['split'] == 'holdout' for e in entries)} held out")
    print("Next: python3 bench/manifest.py, then replay --sets localflow-dev (tuning) and --sets localflow-holdout --final-eval (scoring).")


def close(args) -> None:
    path = current_round()
    if not path:
        raise SystemExit("No open round.")
    r = json.loads(path.read_text())
    # A held-out clip is consumed only when every option on its review sheet was judged.
    answered = {}
    answers, sheet = REVIEW / "localflow-holdout-answers.jsonl", REVIEW / "localflow-holdout-sheet.jsonl"
    if answers.exists():
        for a in map(json.loads, open(answers)):
            answered.setdefault(a["clip"], set()).add(a["letter"])
    options = {r["clip"]: set(r["options"]) for r in map(json.loads, open(sheet))} if sheet.exists() else {}
    reviewed = {c for c, letters in options.items() if letters and letters <= answered.get(c, set())}
    holdout = r["holdout"] if args.all else [i for i in r["holdout"] if i in reviewed]
    ids = r["dev"] + holdout
    with open(ARCHIVE / "consumed.txt", "a") as out:
        for i in ids:
            out.write(f"{i} {path.stem}\n")
    r.update(closed=time.strftime("%Y-%m-%dT%H:%M:%S"), consumed=len(ids))
    path.write_text(json.dumps(r, indent=1))
    print(f"{path.name} closed: {len(ids)} dictations consumed ({len(r['dev'])} dev, {len(holdout)} held out). "
          f"LocalFlow deletes them at its next save or launch; {len(r['holdout']) - len(holdout)} unreviewed held-out clips stay for the next round.")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("command", choices=["status", "start", "close"])
    p.add_argument("--due", type=int, default=25)
    p.add_argument("--all", action="store_true")
    a = p.parse_args()
    {"status": status, "start": start, "close": close}[a.command](a)
