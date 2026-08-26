#!/usr/bin/env bash
# Usage: run-all.sh [trials-per-agent]
set -euo pipefail
source "$(dirname "$0")/lib.sh"

TRIALS="${1:-10}"
LOG="$RESULTS_ROOT/run-all.log"
mkdir -p "$RESULTS_ROOT"

# Controls are re-verified at the start of every batch, and routing is proven
# per agent, before any trial burns its cap.
bash "$REPO_ROOT/harness/preflight.sh"
bash "$REPO_ROOT/harness/config-smoke.sh"

# The agent set is the independent variable (harness/lib.sh); rotate through it
# rather than hardcoding an order so adding a third agent needs no change here.
agents=($AGENTS)
k=${#agents[@]}

for n in $(seq 1 "$TRIALS"); do
  # Rotate the starting agent each round so sustained server load, thermal
  # state, or background drift does not always hit the same agent first, which
  # is how a server-side effect turns into an apparent constant agent offset.
  order=()
  for ((i = 0; i < k; i++)); do
    order+=("${agents[$(((i + n - 1) % k))]}")
  done
  for agent in "${order[@]}"; do
    log "=== trial $n on $agent ==="
    bash "$REPO_ROOT/harness/trial.sh" "$agent" "$n" 2>&1 | tee -a "$LOG"
  done
done

log "all trials complete; run 'make score' next"
