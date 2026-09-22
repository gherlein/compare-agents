#!/usr/bin/env bash
# Prove, per agent, that provider routing and contamination detection take
# effect before spending 90-minute trials: run a one-tool prompt through the
# real adapter path, then assert the session records stamp exactly the pinned
# provider and model. Shakedown showed why this exists: a misconfigured omp
# provider is rejected silently and the driver's local ollama answers instead.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

SMOKE_ROOT="$RESULTS_ROOT/config-smoke"
PROMPT_FILE="$SMOKE_ROOT/prompt.txt"
rm -rf "$SMOKE_ROOT"
mkdir -p "$SMOKE_ROOT"
printf "Run the shell command 'echo smoke-ok' and tell me its output.\n" > "$PROMPT_FILE"

for agent in $AGENTS; do
  (
    load_agent "$agent"
    out="$SMOKE_ROOT/$agent"
    tree="$out/ws"
    mkdir -p "$out" "$tree"
    # Same skill provisioning as a real trial, so config-smoke exercises the
    # skill-loading path too.
    seed_skills "$tree"
    log "config-smoke: $agent"
    # Snapshot the pinned server's counters around the run and write a minimal
    # meta.json with the delta. omp/hax verify routing from their per-turn
    # session stamps and ignore this; kit's headless log carries no stamps, so
    # telemetry.py verifies kit/erg routing from the LiteLLM request-counter delta
    # (see the kit branch in telemetry.py). Without a meta.json here that
    # server-side proof would be unavailable and kit's smoke would falsely void.
    server_before="$(server_counters)"
    set +e
    agent_run "$tree" "$out" "smoke-$agent" 5m "$PROMPT_FILE"
    exit_code=$?
    set -e
    [ "$exit_code" -eq 0 ] || die "$agent smoke run exited $exit_code; see $out/agent.err"
    server_after="$(server_counters)"
    jq -n --argjson b "$server_before" --argjson a "$server_after" \
      '{server_delta: {
          prompt_tokens: ($a.prompt_tokens - $b.prompt_tokens),
          generation_tokens: ($a.generation_tokens - $b.generation_tokens),
          requests: ($a.requests - $b.requests),
          cached_tokens: ($a.cached_tokens - $b.cached_tokens)
        }}' > "$out/meta.json"

    python3 "$REPO_ROOT/harness/telemetry.py" --trial "$out" --agent "$agent" \
      --provider "$PROVIDER_ID" --model "$MODEL" > /dev/null

    jq -e --arg p "$PROVIDER_ID" --arg m "$MODEL" '
      (.void | not)
      and (.turns >= 1)
      and (.providers_seen == [$p])
      and (.models_seen == [$m])' "$out/telemetry.json" >/dev/null \
      || die "$agent smoke telemetry failed routing assertions; see $out/telemetry.json"
    log "config-smoke: $agent OK (providers=$(jq -c .providers_seen "$out/telemetry.json"))"
  )
done

log "config-smoke OK for: $AGENTS"
