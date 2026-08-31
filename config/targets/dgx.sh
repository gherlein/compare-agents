#!/usr/bin/env bash
# dgx target -- the original pinned stack. Sourced by harness/lib.sh when
# TARGET=dgx (the default). Defines the server constants and the three
# server-introspection functions the harness calls; sglang's shapes live here
# so preflight.sh and trial.sh stay target-agnostic.
#
# sglang serving RadixArk/Qwen3.8-27B-NVFP4 at http://dgx:8888, 262144 context.

SERVER_HOST="dgx"
SERVER_URL="http://dgx:8888"
MODEL="qwen3.8-27b-sglang"
EXPECTED_MODEL_PATH="RadixArk/Qwen3.8-27B-NVFP4"
EXPECTED_CONTEXT_LENGTH=262144
# The provider id every agent config registers for this server. Session records
# must stamp exactly this id on every model turn; telemetry.py asserts it.
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/dgx"

# Echo {model_path, context_length, server} as JSON, or return non-zero if the
# server is unreachable. sglang exposes /get_model_info and /get_server_info.
server_model_info() {
  local mi si
  mi="$(curl -sS --max-time 15 "$SERVER_URL/get_model_info")"   || return 1
  si="$(curl -sS --max-time 15 "$SERVER_URL/get_server_info")"  || return 1
  jq -n --argjson mi "$mi" --argjson si "$si" '{
    model_path: $mi.model_path,
    context_length: $si.context_length,
    server: ($si | {context_length, kv_cache_dtype, quantization,
                    max_running_requests, chunked_prefill_size,
                    mem_fraction_static, version: (.version // null)})
  }'
}

# Number of requests the server is currently generating (0 when idle).
server_running_reqs() {
  curl -sS --max-time 15 "$SERVER_URL/metrics" \
    | awk '/^sglang:num_running_reqs\{/ {sum += $2} END {printf "%.0f", sum+0}'
}

# Server-side token/request counters, summed across label sets. Snapshotted
# before and after each agent run; the deltas are an independent cross-check of
# the tokens the agent's own session log reports, and -- for kit, whose log
# carries no per-turn stamps -- the evidence telemetry.py uses to prove routing.
server_counters() {
  curl -sS --max-time 15 "$SERVER_URL/metrics" | awk '
    /^sglang:(prompt_tokens_total|generation_tokens_total|num_requests_total|cached_tokens_total)\{/ {
      name=$1; sub(/\{.*/, "", name); sub(/^sglang:/, "", name); sums[name] += $2
    }
    END {
      printf "{\"prompt_tokens\":%.0f,\"generation_tokens\":%.0f,\"requests\":%.0f,\"cached_tokens\":%.0f}",
        sums["prompt_tokens_total"]+0, sums["generation_tokens_total"]+0,
        sums["num_requests_total"]+0, sums["cached_tokens_total"]+0
    }'
}
