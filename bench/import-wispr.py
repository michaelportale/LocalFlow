#!/usr/bin/env python3
"""Copy Wispr Flow dictation history into git-ignored local-data/wispr for evaluation.

Opens flow.sqlite read-only (immutable). Writes audio clips and paired text locally.
Split is deterministic: SHA-256 of the transcript ID decides dev versus held-out, so
held-out clips stay held out across re-imports. Nothing leaves this Mac.
"""
import hashlib, json, os, sqlite3, sys
from pathlib import Path

DB = Path.home() / "Library/Application Support/Wispr Flow/flow.sqlite"
OUT = Path(__file__).resolve().parent.parent / "local-data" / "wispr"


def split(entity_id: str, dev_share: int) -> str:
    # dev_share of 6 buckets go to dev; the rest are held out.
    return "dev" if int(hashlib.sha256(entity_id.encode()).hexdigest(), 16) % 6 < dev_share else "holdout"


def main() -> None:
    if not DB.exists():
        sys.exit(f"Wispr history not found at {DB}")
    con = sqlite3.connect(f"file:{DB}?mode=ro&immutable=1", uri=True)
    con.row_factory = sqlite3.Row
    (OUT / "clips").mkdir(parents=True, exist_ok=True)
    os.chmod(OUT.parent, 0o700)
    rows = con.execute(
        "select transcriptEntityId id, asrText, formattedText, editedText, pastedText, timestamp, status, app,"
        " duration, e2eLatency, audio from History where isArchived = 0 order by timestamp").fetchall()
    clips, corpus = [], []
    for r in rows:
        record = {k: r[k] for k in ("id", "asrText", "formattedText", "editedText", "pastedText", "timestamp", "status", "app", "duration", "e2eLatency")}
        audio = r["audio"]
        if audio and len(audio) > 44 and audio[:4] == b"RIFF" and (r["duration"] or 0) > 0.5 and (r["asrText"] or "").strip():
            record["split"] = split(r["id"], 2)
            path = OUT / "clips" / f"{r['id']}.wav"
            path.write_bytes(audio)
            record["audio"] = str(path.relative_to(OUT))
            clips.append(record)
        elif (r["asrText"] or "").strip() and (r["formattedText"] or "").strip():
            record["split"] = split(r["id"], 3)
            corpus.append(record)
    for name, items in (("clips.jsonl", clips), ("text-corpus.jsonl", corpus)):
        with open(OUT / name, "w") as f:
            for item in items:
                f.write(json.dumps(item, ensure_ascii=False) + "\n")
    for p in OUT.rglob("*"):
        os.chmod(p, 0o700 if p.is_dir() else 0o600)
    count = lambda items, s: sum(1 for i in items if i["split"] == s)
    print(f"audio clips: {len(clips)} (dev {count(clips, 'dev')}, holdout {count(clips, 'holdout')})")
    print(f"text corpus: {len(corpus)} (dev {count(corpus, 'dev')}, holdout {count(corpus, 'holdout')})")
    print(f"written to {OUT}")


if __name__ == "__main__":
    main()
