#!/usr/bin/env python3
"""Mine dev-split dictations that contain a self-correction cue and trim them to the sentences around it.

Reads ONLY rows with "split": "dev" from local-data/wispr/text-corpus.jsonl (never holdout).
Writes local-data/bench/llm-edits/real-snippets.jsonl (git-ignored). Real text never goes into bench/.
"""
import json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CORPUS = ROOT / "local-data/wispr/text-corpus.jsonl"
OUT = ROOT / "local-data/bench/llm-edits/real-snippets.jsonl"

# Same strong cue as TranscriptCleanup.strongCue (comma-isolated).
STRONG = re.compile(r",\s*(or\s+)?(sorry|i mean|no wait|wait no|wait|actually|scratch that|or rather|rather|no)\s*,\s*", re.I)
ANY = re.compile(r"(?<![\w'])(sorry|i mean|actually|no wait|wait|scratch that|or rather)(?![\w'])", re.I)
SENT = re.compile(r"(?<=[.!?])\s+")


def snippet(text, start, end):
    """The sentence holding the cue plus one neighbour on each side, capped to ~45 words around the cue."""
    sentences, pos = [], 0
    for part in SENT.split(text):
        i = text.index(part, pos)
        sentences.append((i, i + len(part)))
        pos = i + len(part)
    k = next(i for i, (a, b) in enumerate(sentences) if a <= start < b + 1)
    lo, hi = max(0, k - 1), min(len(sentences), k + 2)
    a, b = sentences[lo][0], sentences[hi - 1][1]
    s = text[a:b]
    before, after = text[a:start].split(), text[end:b].split()
    if len(before) > 25 or len(after) > 20:
        s = " ".join(before[-25:]) + " " + text[start:end].strip() + " " + " ".join(after[:20])
    return re.sub(r"\s+", " ", s).strip()


def main():
    dev = []
    for line in CORPUS.open():
        row = json.loads(line)
        if row.get("split") != "dev":
            continue
        dev.append(row)
    strong, weak = [], []
    for row in dev:
        text = row.get("asrText") or ""
        seen = set()
        for m in STRONG.finditer(text):
            s = snippet(text, m.start(), m.end())
            if s not in seen:
                seen.add(s)
                strong.append({"row": row["id"][:8], "cue": m.group(2).lower(), "kind": "strong", "text": s})
        for m in ANY.finditer(text):
            s = snippet(text, m.start(), m.end())
            if s not in seen and not any(s in x or x in s for x in seen):
                seen.add(s)
                weak.append({"row": row["id"][:8], "cue": m.group(1).lower(), "kind": "weak", "text": s})
    # All comma-isolated cues, then rarer weak cues first, then a sample of I mean / actually.
    rank = {"scratch that": 0, "no wait": 0, "or rather": 0, "wait": 1, "sorry": 2, "actually": 3, "i mean": 4}
    weak.sort(key=lambda x: rank[x["cue"]])
    per = {}
    picked = list(strong)
    for w in weak:
        cap = {"sorry": 12, "actually": 5, "i mean": 5}.get(w["cue"], 99)
        if per.get(w["cue"], 0) < cap:
            per[w["cue"]] = per.get(w["cue"], 0) + 1
            picked.append(w)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with OUT.open("w") as f:
        for i, p in enumerate(picked):
            f.write(json.dumps({"id": f"real-{i:02d}", **p}) + "\n")
    print(f"dev rows {len(dev)}; strong {len(strong)}; picked {len(picked)} -> {OUT}", file=sys.stderr)


if __name__ == "__main__":
    main()
