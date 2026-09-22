#!/usr/bin/env bash
# Verify every experimental control against the live server and record the
# state of the world in results/preflight.json. Run before every batch, not
# once ever: an unattended server change partway through would silently
# confound everything after it.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

mkdir -p "$RESULTS_ROOT"
OUT="$RESULTS_ROOT/preflight.json"

MODELS_JSON="$(curl -sS --max-time 15 "$SERVER_URL/v1/models")" \
  || die "cannot reach $SERVER_URL/v1/models"
# server_model_info is target-specific (config/targets/$TARGET.sh): it returns
# {model_path, context_length, server} however this stack exposes them.
MODEL_INFO="$(server_model_info)" \
  || die "cannot read model info from $SERVER_URL (target $TARGET)"

# The driver's own ollama daemon is the contamination hazard: shakedown showed
# omp silently falling back to it when the bench provider was misconfigured.
# Reachability is recorded and warned about, not fatal -- telemetry.py voids
# any trial whose session records show a provider other than $PROVIDER_ID.
LOCAL_OLLAMA=false
if curl -sS --max-time 2 http://localhost:11434/api/version >/dev/null 2>&1; then
  LOCAL_OLLAMA=true
  log "WARNING: a local ollama daemon is running on the driver; a misrouted" \
      "agent can silently answer from it. Such trials are voided by telemetry."
fi

# Wall-clock time is the primary metric, so a server already generating for
# someone else at batch start halves throughput and confounds every timing in
# the batch. Recorded and warned, not fatal: a wedged request that never
# finishes should not brick the harness, and the operator can judge.
RUNNING_REQS="$(server_running_reqs)"
if [ "${RUNNING_REQS:-0}" -gt 0 ]; then
  log "WARNING: the server is already running $RUNNING_REQS request(s);" \
      "wall-clock timings taken now share throughput with foreign load."
fi

read -r RTT_AVG RTT_MAX <<<"$(rtt_ms)"

OMP_VERSION="$(bash -lc 'omp --version' | tail -1)"
HAX_VERSION="$(hax --version)"
KIT_VERSION="$(kit --version)"
PI_VERSION="$(pi --version)"
ERG_VERSION="$(erg --version)"

jq -n \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg driver "$(hostname)" \
  --arg target "$TARGET" \
  --arg server_url "$SERVER_URL" --arg expected_model "$MODEL" \
  --arg expected_model_path "$EXPECTED_MODEL_PATH" \
  --argjson expected_context "$EXPECTED_CONTEXT_LENGTH" \
  --argjson models "$MODELS_JSON" --argjson model_info "$MODEL_INFO" \
  --argjson local_ollama "$LOCAL_OLLAMA" \
  --argjson running_reqs "${RUNNING_REQS:-0}" \
  --arg omp_version "$OMP_VERSION" --arg hax_version "$HAX_VERSION" \
  --arg kit_version "$KIT_VERSION" \
  --arg go_version "$(go version)" --arg python_version "$(python3 --version)" \
  --arg requirements_sha256 "$(sha256sum "$REPO_ROOT/spec/REQUIREMENTS.md" | cut -d' ' -f1)" \
  --arg prompt_sha256 "$(sha256sum "$REPO_ROOT/spec/PROMPT.txt" | cut -d' ' -f1)" \
  --arg omp_bench_sha256 "$(sha256sum "$CONFIG_DIR/omp-bench.yml" | cut -d' ' -f1)" \
  --arg omp_models_sha256 "$(sha256sum "$CONFIG_DIR/omp-models.yml" | cut -d' ' -f1)" \
  --arg hax_config_sha256 "$(sha256sum "$CONFIG_DIR/hax-config.json" | cut -d' ' -f1)" \
  --arg kit_bench_sha256 "$(sha256sum "$CONFIG_DIR/kit-bench.yml" | cut -d' ' -f1)" \
  --arg pi_version "$PI_VERSION" \
  --arg pi_models_sha256 "$(sha256sum "$CONFIG_DIR/pi-models.json" | cut -d' ' -f1)" \
  --arg erg_version "$ERG_VERSION" \
  --arg erg_config_sha256 "$(sha256sum "$CONFIG_DIR/erg-config.json" | cut -d' ' -f1)" \
  --argjson rtt_avg_ms "${RTT_AVG:-null}" --argjson rtt_max_ms "${RTT_MAX:-null}" '
  {
    timestamp: $ts, driver: $driver, target: $target, server_url: $server_url,
    model_served: ([$models.data[]?.id] | index($expected_model) != null),
    model_path: $model_info.model_path,
    model_path_ok: ($model_info.model_path == $expected_model_path),
    context_length: $model_info.context_length,
    context_ok: ($model_info.context_length == $expected_context),
    server: $model_info.server,
    local_ollama_on_driver: $local_ollama,
    server_busy_requests: $running_reqs,
    agents: {omp: $omp_version, hax: $hax_version, kit: $kit_version, pi: $pi_version, erg: $erg_version},
    go_version: $go_version, python_version: $python_version,
    frozen: {
      requirements_sha256: $requirements_sha256,
      prompt_sha256: $prompt_sha256,
      omp_bench_sha256: $omp_bench_sha256,
      omp_models_sha256: $omp_models_sha256,
      hax_config_sha256: $hax_config_sha256,
      kit_bench_sha256: $kit_bench_sha256,
      pi_models_sha256: $pi_models_sha256,
      erg_config_sha256: $erg_config_sha256
    },
    rtt_avg_ms: $rtt_avg_ms, rtt_max_ms: $rtt_max_ms,
    ok: (
      ([$models.data[]?.id] | index($expected_model) != null)
      and ($model_info.model_path == $expected_model_path)
      and ($model_info.context_length == $expected_context)
    )
  }' > "$OUT"

jq -r '"target         \(.target) (\(.server_url))",
       "model served   \(.model_served)",
       "model path     \(.model_path) (ok: \(.model_path_ok))",
       "context        \(.context_length) (ok: \(.context_ok))",
       "kv cache       \(.server.kv_cache_dtype)",
       "local ollama   \(.local_ollama_on_driver)",
       "busy requests  \(.server_busy_requests)",
       "omp            \(.agents.omp)",
       "hax            \(.agents.hax)",
       "kit            \(.agents.kit)",
       "pi             \(.agents.pi)",
       "erg            \(.agents.erg)",
       "rtt avg ms     \(.rtt_avg_ms)",
       "OK             \(.ok)"' "$OUT"

jq -e '.ok' "$OUT" >/dev/null || die "controls not satisfied; see $OUT"
log "preflight OK -> $OUT"
