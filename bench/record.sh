#!/bin/bash
# Record evaluation clips into git-ignored local-data/recordings (16 kHz mono WAV, owner-only).
#   bash bench/record.sh h001            # free dictation; held-out because the id starts with h
#   bash bench/record.sh d001 "Run test dash insertion dot sh."   # scripted; the text becomes the reference
# Press Return to stop. Uses ffmpeg's AVFoundation input; macOS asks once for microphone access for Terminal.
set -euo pipefail
cd "$(dirname "$0")/.."
id=${1:?usage: record.sh <id> [reference text]}
dir=local-data/recordings
mkdir -p "$dir"
chmod 700 local-data "$dir"
[[ -n "${2:-}" ]] && printf '%s\n' "$2" > "$dir/$id.txt" && printf 'Say:\n\n  %s\n\n' "$2"
printf 'Recording %s — press Return to stop.\n' "$id"
ffmpeg -loglevel error -f avfoundation -i ":${LOCALFLOW_MIC:-0}" -ac 1 -ar 16000 -c:a pcm_s16le -y "$dir/$id.wav" &
pid=$!
read -r
kill -INT "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true
chmod 600 "$dir/$id.wav" "$dir/$id.txt" 2>/dev/null || true
printf 'Saved %s (%s s)\n' "$dir/$id.wav" "$(afinfo "$dir/$id.wav" | awk '/estimated duration/ {print $3}')"
