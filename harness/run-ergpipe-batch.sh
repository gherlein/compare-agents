#!/usr/bin/env bash
# One-off driver: run the scored erg-pipeline batch after the N=0 shakedown
# finishes. Sequential (respects the single-slot trial lock), 60m cap, then
# scores. Not part of the standard harness; safe to delete after the batch.
set -uo pipefail
cd "$HOME/compare-agents"

export TARGET=dgx
export MAX_TIME=90m
export AGENTS="omp hax kit pi erg erg-pipeline"
TRIALS=5
SHAKE="$HOME/compare-agents/results/dgx/trials/erg-pipeline-00"
LOG="$HOME/compare-agents/results/dgx/ergpipe-batch.log"
mkdir -p "$(dirname "$LOG")"

say() { echo "[$(date -u +%H:%M:%S)] $*" | tee -a "$LOG"; }

# 1. Wait for the shakedown process to fully exit (releases the trial lock).
say "waiting for shakedown (erg-pipeline-00) to finish..."
while pgrep -f "trial.sh erg-pipeline 0" >/dev/null; do sleep 15; done

# 2. Sanity gate: the shakedown must have produced a binary. If it did not, the
#    adapter/config path is broken -- abort rather than burn 5x60m.
if [ ! -s "$SHAKE/meta.json" ]; then
  say "ABORT: shakedown wrote no meta.json (plumbing failure). Not starting batch."
  exit 1
fi
bin_present=$(jq -r '.binary_present' "$SHAKE/meta.json" 2>/dev/null)
build_exit=$(jq -r '.build_exit' "$SHAKE/meta.json" 2>/dev/null)
say "shakedown: binary_present=$bin_present build_exit=$build_exit wall=$(jq -r '.wall_seconds' "$SHAKE/meta.json")s"
if [ "$bin_present" != "true" ]; then
  say "ABORT: shakedown produced no binary. Inspect $SHAKE before running the batch."
  exit 1
fi

# 3. Scored trials 1..N, sequential. trial.sh is idempotent (skips a trial whose
#    meta.json already exists), so a re-run resumes rather than repeats.
say "shakedown clean; running $TRIALS scored trials (cap $MAX_TIME)..."
for n in $(seq 1 "$TRIALS"); do
  say "=== erg-pipeline trial $n / $TRIALS ==="
  bash harness/trial.sh erg-pipeline "$n" >>"$LOG" 2>&1
  say "trial $n done: $(jq -r '{wall:.wall_seconds,bin:.binary_present,build:.build_exit,test:.test_exit}' \
      "$HOME/compare-agents/results/dgx/trials/erg-pipeline-$(printf %02d "$n")/meta.json" 2>/dev/null)"
done

# 4. Score (anchor + cross-matrix + catch + time). Includes all agents present
#    in results/dgx; erg-pipeline appears as its own row.
say "scoring..."
make score TARGET=dgx >>"$LOG" 2>&1 && say "SCORED ok" || say "score returned non-zero (see log)"
say "BATCH COMPLETE"
