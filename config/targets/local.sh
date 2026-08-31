#!/usr/bin/env bash
# local target -- this host's Lemonade Server. Sourced by harness/lib.sh when
# TARGET=local. Same interface as dgx.sh; the shapes differ because Lemonade is
# a different stack.
#
# Lemonade (OpenAI-compatible, llama.cpp backend) serving
# unsloth/Qwen3.8-27B-GGUF (Q4_K_XL) at http://localhost:13305, 262144 context.
#
# NOT a controlled peer of the dgx target: different backend (llama.cpp vs
# sglang) and different quantization (GGUF Q4_K_XL vs NVFP4). Results here
# compare this host's WHOLE stack against dgx's -- the server is deliberately no
# longer held constant. See HARNESS.md ("Comparing across targets").

SERVER_HOST="localhost"
# lib.sh's model check appends /v1/models to SERVER_URL, and Lemonade's OpenAI
# base is /api/v1 -- so SERVER_URL ends in /api and the append lands on
# /api/v1/models. Agent configs use the full http://localhost:13305/api/v1.
SERVER_URL="http://localhost:13305/api"
MODEL="Qwen3.8-27B-GGUF"
EXPECTED_MODEL_PATH="unsloth/Qwen3.8-27B-GGUF:Qwen3.8-27B-UD-Q4_K_XL.gguf"
EXPECTED_CONTEXT_LENGTH=262144
# Kept as "bench" so telemetry.py's provider assertion is identical for both
# targets: the id is just the label agents stamp, and every config/local/* file
# registers the Lemonade endpoint under this same id.
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/local"

# Lemonade serves its Prometheus counters at /metrics (no /api prefix).
_LEMONADE_METRICS_URL="http://localhost:13305/metrics"

# Echo {model_path, context_length, server} as JSON, or return non-zero if the
# server is unreachable. Lemonade's /api/v1/models entry for a model carries
# both its checkpoint (the model_path equivalent) and its context window.
server_model_info() {
  local models
  models="$(curl -sS --max-time 15 "$SERVER_URL/v1/models")" || return 1
  jq -e --arg m "$MODEL" '
    (.data[] | select(.id == $m)) as $e
    | ($e.max_context_window // $e.context_length) as $ctx
    | {
        model_path: $e.checkpoint,
        context_length: $ctx,
        server: {context_length: $ctx, recipe: $e.recipe,
                 quantization: null, kv_cache_dtype: null, version: null}
      }' <<<"$models"
}

# Models Lemonade is currently generating for. Health reports is_busy per
# loaded model; count the busy ones.
server_running_reqs() {
  curl -sS --max-time 15 "$SERVER_URL/v1/health" \
    | jq '[.all_models_loaded[]? | select(.is_busy == true)] | length' 2>/dev/null \
    || echo 0
}

# Server-side token/request counters for THIS model, from Lemonade's
# lemonade_model_*_total counters (labeled by model_name, so other models loaded
# on the same server are excluded). Field names match the dgx target's output:
# sglang "generation_tokens" maps to Lemonade "output_tokens".
server_counters() {
  curl -sS --max-time 15 "$_LEMONADE_METRICS_URL" | awk -v m="$MODEL" '
    $0 ~ /^lemonade_model_(prompt_tokens|output_tokens|requests|cache_tokens)_total\{/ \
      && index($0, "model_name=\"" m "\"") {
      name=$1; sub(/\{.*/, "", name)
      sub(/^lemonade_model_/, "", name); sub(/_total$/, "", name)
      sums[name] += $2
    }
    END {
      printf "{\"prompt_tokens\":%.0f,\"generation_tokens\":%.0f,\"requests\":%.0f,\"cached_tokens\":%.0f}",
        sums["prompt_tokens"]+0, sums["output_tokens"]+0,
        sums["requests"]+0, sums["cache_tokens"]+0
    }'
}
