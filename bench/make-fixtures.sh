#!/bin/bash
# Synthesize bench/cases.json into 16 kHz mono WAV clips under local-data/bench/synthetic.
# macOS `say` only; no microphone, network, or downloads.
set -euo pipefail
cd "$(dirname "$0")/.."
out=local-data/bench/synthetic
mkdir -p "$out"
chmod 700 local-data
voices=("Samantha" "Reed (English (US))" "Shelley (English (US))" "Eddy (English (US))" "Sandy (English (US))" "Flo (English (US))")
i=0
while IFS=$'\t' read -r id spoken; do
  voice=${voices[$((i % ${#voices[@]}))]}
  if [[ ! -s "$out/$id.wav" ]]; then
    /usr/bin/say -v "$voice" -r 180 -o "$out/$id.aiff" -- "$spoken"
    /usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$out/$id.aiff" "$out/$id.wav"
    rm "$out/$id.aiff"
  fi
  i=$((i + 1))
done < <(python3 -c 'import json; [print(c["id"], c["spoken"], sep="\t") for c in json.load(open("bench/cases.json"))["cases"]]')
printf 'Synthetic clips: %s in %s\n' "$(ls "$out"/*.wav | wc -l | tr -d ' ')" "$out"
