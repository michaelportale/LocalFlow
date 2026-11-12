#!/usr/bin/env python3
"""Experiment B: Qwen3-0.6B-4bit (MLX) proposing repairs under the same contract. Not for app integration.

usage: HF_HOME=... HF_HUB_OFFLINE=1 python qwen.py ITEMS OUT
Writes proposals JSONL scored by `repair-bench score` (TranscriptCleanup.apply is the validator).
Uses the repair-v2 instructions text (read from RepairModel.swift) as a JSON-only prompt, thinking disabled.
"""
import json, re, sys, time
from pathlib import Path
from mlx_lm import load, generate
from mlx_lm.sample_utils import make_sampler

HERE = Path(__file__).resolve().parent
src = (HERE / "RepairModel.swift").read_text()
v1 = re.search(r'case \.v1:\s*return """\n(.*?)\n\s*"""', src, re.S).group(1)
v2x = re.search(r'case \.v2:\s*return Self\.v1\.instructions \+ "\\n\\n" \+ """\n(.*?)\n\s*"""', src, re.S).group(1)
dedent = lambda s: "\n".join(line.strip() for line in s.splitlines())
SYSTEM = dedent(v1) + "\n\n" + dedent(v2x) + "\n\n" + (
    'Reply with JSON only: {"repairs": [{"remove": "...", "cue": "..."}]}. '
    'cue is one of: sorry, or sorry, I mean, no wait, wait no, wait, scratch that, or rather, rather.')

model, tok = load("mlx-community/Qwen3-0.6B-4bit")
sampler = make_sampler(temp=0.0)


def ask(sentence):
    msgs = [{"role": "system", "content": SYSTEM}, {"role": "user", "content": f"Text: {sentence}"}]
    prompt = tok.apply_chat_template(msgs, add_generation_prompt=True, tokenize=False, enable_thinking=False)
    return generate(model, tok, prompt=prompt + '{"repairs": [', max_tokens=64, sampler=sampler)


def parse(raw):
    text = '{"repairs": [' + raw
    m = re.search(r"\{.*\}", text, re.S)
    try:
        obj = json.loads(m.group(0)) if m else {}
    except json.JSONDecodeError:
        # Truncated or trailing text: keep the first complete object list if any.
        m = re.match(r'(\{"repairs": \[.*?\]\})', text, re.S)
        obj = json.loads(m.group(1)) if m else {"_invalid": True}
    reps = obj.get("repairs") if isinstance(obj, dict) else None
    if not isinstance(reps, list):
        return [], True
    out = [{"remove": str(r.get("remove", "")), "cue": str(r.get("cue", ""))} for r in reps if isinstance(r, dict)]
    return out, False


items = [json.loads(l) for l in open(sys.argv[1])]
ask("Warm up, sorry, warm-up.")  # load weights and compile kernels before timing
rows = []
for it in items:
    t0 = time.perf_counter()
    raw = ask(it["input"])
    ms = (time.perf_counter() - t0) * 1000
    props, bad = parse(raw)
    row = {"id": it["id"], "proposals": props, "ms": ms, "raw": raw}
    if bad:
        row["error"] = "unparseable JSON"
    rows.append(row)
    print(it["id"], f"{ms:.0f} ms", props, file=sys.stderr)
with open(sys.argv[2], "w") as f:
    for r in rows:
        f.write(json.dumps(r) + "\n")
