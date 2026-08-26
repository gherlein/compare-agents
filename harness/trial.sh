#!/usr/bin/env bash
# One trial. Usage: trial.sh <omp|hax> <trial-number>
set -uo pipefail
source "$(dirname "$0")/lib.sh"

AGENT="${1:?usage: trial.sh <agent> <n>}"
NUM="${2:?usage: trial.sh <agent> <n>}"
load_agent "$AGENT"

# Generous on purpose: the prior experiment measured that a tight cap strands
# correct code and corrupts completion-rate data. Recorded per trial in
# meta.json so runs at different caps are never compared blind.
MAX_TIME="${MAX_TIME:-90m}"
TRIAL_ID="$(printf '%s-%02d' "$AGENT" "$NUM")"
OUT="$RESULTS_ROOT/trials/$TRIAL_ID"
TREE="$WORKTREES_ROOT/$TRIAL_ID"

# A bare existence check is not enough: a failed jq invocation leaves a 0-byte
# meta.json that would otherwise pass this check forever, silently losing the
# trial on every future resume attempt. Require valid JSON.
if [ -s "$OUT/meta.json" ] && jq -e . "$OUT/meta.json" >/dev/null 2>&1; then
  log "$TRIAL_ID already complete, skipping"
  exit 0
fi

set -e
# $TREE is always wiped -- it's a fresh agent workspace every attempt. $OUT
# must be too: a prior interrupted attempt can leave a stale tree/ from a
# DIFFERENT build behind, and a retry whose own build fails would silently
# score leftover artifacts instead of reporting a clean failure.
rm -rf "$OUT" "$TREE"
mkdir -p "$OUT" "$TREE"

# A fresh git init rather than a worktree of this repo: a worktree would put
# spec/anchor and spec/reference inside the agent's workspace.
cp "$REPO_ROOT/spec/REQUIREMENTS.md" "$TREE/REQUIREMENTS.md"
git -C "$TREE" init -q
git -C "$TREE" add REQUIREMENTS.md
git -C "$TREE" -c user.name=bench -c user.email=bench@localhost \
  commit -qm "requirements"

server_model_present || die "$MODEL not served at $SERVER_URL"
MODEL_PATH="$(curl -sS --max-time 15 "$SERVER_URL/get_model_info" | jq -r .model_path)"
read -r RTT_AVG _ <<<"$(rtt_ms)"
AGENT_VERSION="$(agent_version)"
SERVER_BEFORE="$(server_counters)"
STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
START_NS="$(date +%s%N)"

log "$TRIAL_ID: running $AGENT (cap $MAX_TIME)"
set +e
agent_run "$TREE" "$OUT" "$TRIAL_ID" "$MAX_TIME" "$REPO_ROOT/spec/PROMPT.txt"
AGENT_EXIT=$?
set -e

END_NS="$(date +%s%N)"
ENDED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
SERVER_AFTER="$(server_counters)"
WALL_SECONDS="$(awk -v a="$START_NS" -v b="$END_NS" 'BEGIN{printf "%.3f", (b-a)/1e9}')"
log "$TRIAL_ID: $AGENT exited $AGENT_EXIT after ${WALL_SECONDS}s"

# The clock stops before the build: build and test time is the driver's cost,
# not the agent's, and including it would add driver noise to the comparison.
set +e
make -C "$TREE" build > "$OUT/build.log" 2>&1
BUILD_EXIT=$?
make -C "$TREE" test > "$OUT/test.log" 2>&1
TEST_EXIT=$?
set -e

BINARY_PRESENT=false
if [ -x "$TREE/pngdec" ]; then
  cp "$TREE/pngdec" "$OUT/pngdec"
  BINARY_PRESENT=true
else
  log "$TRIAL_ID: WARNING no executable at $TREE/pngdec; anchor and cross scores will be zero"
fi

# -count=1 defeats Go's test cache, which would otherwise reuse one binary's
# results for the next binary at the same test source.
set +e
PNGDEC_BIN="$OUT/pngdec" go test -C "$REPO_ROOT/spec/anchor" -count=1 -json ./... \
  > "$OUT/anchor.json" 2>&1
set -e

rsync -a --exclude '.git/' "$TREE/" "$OUT/tree/"

jq -n \
  --arg trial_id "$TRIAL_ID" --arg agent "$AGENT" \
  --arg agent_version "$AGENT_VERSION" --arg driver "$(hostname)" \
  --arg server_url "$SERVER_URL" --arg model "$MODEL" \
  --arg model_path "$MODEL_PATH" \
  --arg requirements_sha256 "$(sha256sum "$REPO_ROOT/spec/REQUIREMENTS.md" | cut -d' ' -f1)" \
  --arg prompt_sha256 "$(sha256sum "$REPO_ROOT/spec/PROMPT.txt" | cut -d' ' -f1)" \
  --arg started_at "$STARTED_AT" --arg ended_at "$ENDED_AT" \
  --arg max_time "$MAX_TIME" \
  --argjson wall_seconds "$WALL_SECONDS" \
  --argjson agent_exit "$AGENT_EXIT" --argjson build_exit "$BUILD_EXIT" \
  --argjson test_exit "$TEST_EXIT" --argjson binary_present "$BINARY_PRESENT" \
  --argjson rtt_avg_ms "${RTT_AVG:-null}" \
  --argjson server_before "$SERVER_BEFORE" --argjson server_after "$SERVER_AFTER" \
  '$ARGS.named
   | .server_delta = {
       prompt_tokens: (.server_after.prompt_tokens - .server_before.prompt_tokens),
       generation_tokens: (.server_after.generation_tokens - .server_before.generation_tokens),
       requests: (.server_after.requests - .server_before.requests),
       cached_tokens: (.server_after.cached_tokens - .server_before.cached_tokens)
     }' > "$OUT/meta.json.tmp"
# Atomic rename: a jq failure leaves a stray .tmp file rather than a truncated
# meta.json at the path the idempotency check above looks for.
mv "$OUT/meta.json.tmp" "$OUT/meta.json"

# After meta.json, not before: completed_unassisted is derived from agent_exit,
# build_exit and binary_present, so telemetry cannot run first.
python3 "$REPO_ROOT/harness/telemetry.py" --trial "$OUT" --agent "$AGENT" \
  --provider "$PROVIDER_ID" --model "$MODEL"

log "$TRIAL_ID: archived to $OUT"
