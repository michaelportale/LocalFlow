#!/usr/bin/env python3
"""Build local-data/bench/manifest.jsonl: one line per clip shared by every benchmark stage.

Sets: synthetic (bench/cases.json via make-fixtures.sh), wispr-dev, wispr-holdout,
recorded (local-data/recordings/*.wav with a matching .txt reference, when present).
Held-out clips are listed but tools skip them unless explicitly passed --sets wispr-holdout.
"""
import json, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "local-data"


def duration(path: Path) -> float:
    out = subprocess.run(["/usr/bin/afinfo", str(path)], capture_output=True, text=True).stdout
    for line in out.splitlines():
        if "estimated duration" in line:
            return float(line.split(":")[1].split()[0])
    return 0.0


def main() -> None:
    rows = []
    cases = json.load(open(ROOT / "bench/cases.json"))["cases"]
    for c in cases:
        audio = DATA / "bench/synthetic" / f"{c['id']}.wav"
        if audio.exists():
            rows.append({"clip": c["id"], "set": "synthetic", "cat": c["cat"], "audio": str(audio), "duration": duration(audio),
                         "reference": c["expected"], "spoken": c["spoken"]})
    wispr = DATA / "wispr/clips.jsonl"
    if wispr.exists():
        for line in open(wispr):
            r = json.loads(line)
            rows.append({"clip": r["id"], "set": f"wispr-{r['split']}", "cat": "real", "audio": str(DATA / "wispr" / r["audio"]),
                         "duration": r["duration"], "reference": None, "wispr_asr": r["asrText"],
                         "wispr_formatted": r["formattedText"], "wispr_pasted": r["pastedText"], "wispr_latency": r["e2eLatency"]})
    rec = DATA / "recordings"
    if rec.exists():
        for audio in sorted(rec.glob("*.wav")):
            ref = audio.with_suffix(".txt")
            split = "recorded-holdout" if audio.stem.startswith("h") else "recorded-dev"
            rows.append({"clip": audio.stem, "set": split, "cat": "recorded", "audio": str(audio), "duration": duration(audio),
                         "reference": ref.read_text().strip() if ref.exists() else None})
    out = DATA / "bench/manifest.jsonl"
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(out, "w") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    sets = {}
    for r in rows:
        sets[r["set"]] = sets.get(r["set"], 0) + 1
    print(f"{out}: {sets}")


if __name__ == "__main__":
    main()
