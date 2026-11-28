# Benchmark

Measured results are committed under [results/](results/). This page is how to reproduce them.

The harness replays identical audio through four configurations — **baseline** (Apple Dictation, raw), **recognition** (Parakeet, raw), **cleanup** (Apple + cleanup), **combined** (Parakeet + cleanup) — and scores them. All audio, transcripts and results stay in git-ignored `local-data/` (mode 0700).

```sh
python3 bench/import-wispr.py        # read-only copy of my earlier dictation history from another app (audio + its output); fixed dev/held-out split
bash bench/make-fixtures.sh          # 49 synthetic clips from bench/cases.json via `say`
python3 bench/manifest.py            # one manifest for every stage
swift build -c release --package-path bench/recognition --scratch-path local-data/bench/recognition-build
R=local-data/bench/recognition-build/release/recognition-replay
$R --backend parakeet --sets synthetic,wispr-dev --pace 1.0 --out local-data/bench/runs/parakeet.jsonl
$R --backend apple    --sets synthetic,wispr-dev --pace 1.0 --out local-data/bench/runs/apple.jsonl
$R --backend parakeet-boost --sets synthetic,wispr-dev --pace 1.0 --out local-data/bench/runs/parakeet-boost.jsonl   # Parakeet + name boosting, the app's default
bash bench/run-cleanup.sh "apple parakeet parakeet-boost"   # applies the app's cleanup to each run
python3 bench/score.py --sets synthetic,wispr-dev                     # scorecard → local-data/bench/scorecard.md
python3 bench/recognition/score_recognition.py local-data/bench/runs/{apple,parakeet}.jsonl   # recognizer-only WER
```

`--pace 1.0` feeds audio in real time; latency is measured from the last audio chunk (key release) to final text. Run nothing else heavy meanwhile — concurrent Core ML / language-model work inflated latencies several-fold in testing.

**Held-out evaluation** (not for tuning): replay with `$R --backend parakeet|apple|parakeet-boost --sets wispr-holdout --final-eval --pace 1.0 --out local-data/bench/holdout/<backend>.jsonl` (the harness refuses held-out sets without `--final-eval`), apply cleanup with `.build/cleanup-replay local-data/bench/holdout/<backend>.jsonl local-data/bench/holdout/<backend>.cleaned.jsonl`, then judge blind. `bench/review.py` shuffles every configuration's output together with the text the earlier app pasted, merges identical outputs, plays the audio, and asks ready / needs edit / meaning changed per option:

```sh
python3 bench/review.py prepare --set wispr-holdout --runs local-data/bench/holdout
python3 bench/review.py review  --set wispr-holdout
python3 bench/score.py --sets wispr-holdout --runs local-data/bench/holdout
```

**Improvement rounds** with LocalFlow's own kept dictations (no scheduler; Setup shows when a round is due at 25 held-out dictations):

```sh
python3 bench/round.py status        # kept / held out / with your edits; is a round due?
python3 bench/round.py start         # snapshot this round
python3 bench/manifest.py            # sets localflow-dev and localflow-holdout
$R --backend parakeet-boost --sets localflow-holdout --final-eval --pace 1.0 --out local-data/bench/holdout/parakeet.jsonl
python3 bench/review.py prepare --set localflow-holdout --runs local-data/bench/holdout && python3 bench/review-server.py --set localflow-holdout
# study localflow-dev (raw vs delivered vs your edits), improve, re-run the scorecard
python3 bench/round.py close         # consume dev + reviewed held-out clips; LocalFlow deletes them
```

The earlier history clips still work via `import-wispr.py`, and `bash bench/record.sh h001` records scripted clips (ids starting with `h` are held out).

**Publishing results.** The committed results used three backends on two sets: `apple`, `parakeet` and `parakeet-boost`, each replayed on `synthetic` into `local-data/bench/runs/<backend>.jsonl` and on `wispr-holdout` (with `--final-eval`) into `local-data/bench/holdout/<backend>.jsonl`, then cleaned as above. `python3 bench/publish-results.py --date YYYY-MM-DD --note "..."` writes `bench/results/<date>/` from the local run files: numbers only, with no transcript text, clip IDs or paths. To include the language-model repair evaluation, save its output first: `bash bench/llm-edits/run.sh > local-data/bench/llm-edits/run-output.txt`.

The real-dictation sets are named `wispr-dev` and `wispr-holdout` after the app that history came from. They hold my own recordings; nothing from that app's code is used.

**Real-voice accuracy.** 25 scripted sentences ([real-voice/sentences.txt](real-voice/sentences.txt)), read aloud by one speaker. 8 contain a public name or term from the vocabulary both systems are given, so name boosting is exercised; 17 are everyday dictation. Results are reported for each group. `python3 bench/real-voice/run.py record` records them (needs ffmpeg and a microphone), then `python3 bench/real-voice/run.py score` transcribes every take with the default pipeline and with Apple Dictation and writes `bench/results/<date>-real-voice/`. Nothing is transcribed until all 25 exist. Recordings stay in `local-data/`.
