#!/bin/bash
# Reproduces the repair-model evaluation. Outputs go to local-data/bench/llm-edits/ (git-ignored).
# Real dev snippets need local-data/wispr/text-corpus.jsonl (dev rows only) and the hand labels in
# local-data/bench/llm-edits/real-labels.jsonl (written once by hand; not regenerated here).
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=local-data/bench/llm-edits
BIN=$OUT/repair-bench
bash bench/llm-edits/build.sh
python3 bench/llm-edits/mine.py                      # -> $OUT/real-snippets.jsonl
$BIN items bench/cases.json bench/llm-edits/synthetic-gold.json $OUT/real-labels.jsonl $OUT/items.jsonl 2>$OUT/items.log
$BIN rate local-data/wispr/text-corpus.jsonl | tee $OUT/rate.txt

# A. Apple FoundationModels. MODE fresh = new session per call, prewarmed 1 s before the timed call.
for cfg in "repair-v1 max3" "repair-v3 max3" "repair-v2 max3" "repair-v2 max1" "repair-v3 max1"; do
  set -- $cfg
  $BIN apple $OUT/items.jsonl $OUT/apple-${1#repair-}-fresh-$2.jsonl $1 fresh greedy $2 2>$OUT/apple-${1#repair-}-fresh-$2.log
  $BIN score $OUT/items.jsonl $OUT/apple-${1#repair-}-fresh-$2.jsonl "apple $1 fresh greedy/64 $2"
done
$BIN apple $OUT/items.jsonl $OUT/apple-v2-reused-max1.jsonl repair-v2 reused greedy max1 2>$OUT/apple-v2-reused-max1.log
$BIN score $OUT/items.jsonl $OUT/apple-v2-reused-max1.jsonl "apple repair-v2 reused greedy/64 max1"
# Cold: fresh process, no prewarm, first call (timed from session creation).
for i in 1 2 3; do $BIN apple $OUT/items.jsonl $OUT/apple-cold-$i.jsonl repair-v2 cold greedy max1; sleep 20; done 2>&1 | grep ' ms '

# B. Qwen3-0.6B-4bit via MLX (already on disk; offline).
HF_HOME="$HOME/Projects/local-model-lab/models/huggingface" HF_HUB_OFFLINE=1 \
  "$HOME/Projects/local-model-lab/.venv/bin/python" bench/llm-edits/qwen.py $OUT/items.jsonl $OUT/qwen.jsonl 2>$OUT/qwen.log
$BIN score $OUT/items.jsonl $OUT/qwen.jsonl "qwen3-0.6b-4bit repair-v2 json"
