#!/usr/bin/env bash
# qwen8 target -- the Q8_0 quantization of the SAME model as the `dgx` target
# (qwen3-coder-next), for a quantization A/B. LiteLLM alias `qwen-q8` ->
# `ollama_chat/qwen3-coder-next:q8_0` on the LOCAL Ollama on dgx. Sourced when
# TARGET=qwen8.
#
# This is deliberately IDENTICAL to config/dgx/* except the model: same 262144
# context, same full bench sampling (temperature 0.7 / top_p / top_k /
# repetition_penalty). So the ONLY variable vs. the `dgx` (Q4_K_M) results is
# quantization -- the clean way to test whether Q4 quantization was causing the
# residual code-correctness errors.
#
# Runs FULLY PARALLEL: config/qwen8/*, results/qwen8/, own worktrees. Local
# Ollama -> free, no cloud. NOTE: the `qwen-q8` LiteLLM alias must exist (add it
# to the proxy's model_list pointing at qwen3-coder-next:q8_0) and the weights
# must be pulled on dgx before preflight/config-smoke will pass.

SERVER_HOST="dgx1"
SERVER_URL="http://dgx1:4000"
MODEL="qwen-q8"
EXPECTED_MODEL_PATH="ollama_chat/qwen3-coder-next:q8_0"
EXPECTED_CONTEXT_LENGTH=262144
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/qwen8"

# Echo {model_path, context_length, server} as JSON, or non-zero if unreachable /
# the alias is absent. Context reads num_ctx live if LiteLLM reports it, else
# falls back to the pinned 262144 (same window as the Q4 target).
server_model_info() {
  local info
  info="$(curl -sS --max-time 15 "$SERVER_URL/model/info")" || return 1
  jq -e -n --argjson d "$info" --arg m "$MODEL" \
     --argjson pinctx "$EXPECTED_CONTEXT_LENGTH" '
    [$d.data[]? | select(.model_name == $m)][0] as $e
    | if $e == null then error("alias \($m) not in LiteLLM model_info") else
        {
          model_path: $e.litellm_params.model,
          context_length: ($e.litellm_params.num_ctx // $e.model_info.max_input_tokens // $pinctx),
          server: {
            backend: "litellm->ollama (local dgx)",
            api_base: $e.litellm_params.api_base,
            upstream: $e.litellm_params.model,
            context_length: ($e.litellm_params.num_ctx // $e.model_info.max_input_tokens // $pinctx),
            context_pinned: (($e.litellm_params.num_ctx // $e.model_info.max_input_tokens) == null)
          }
        }
      end'
}

# Same LiteLLM proxy as the other targets. In-flight gauge minus the scrape
# itself; best-effort, preflight only WARNS when >0. Trailing slash + -L handle
# the /metrics -> /metrics/ 307 redirect.
server_running_reqs() {
  curl -sSL --max-time 15 "$SERVER_URL/metrics/" 2>/dev/null | awk '
    /^litellm_in_flight_requests[ {]/ { sum += $NF }
    END { v = sum - 1; if (v < 0) v = 0; printf "%.0f", v }'
}

# Server-side token/request counters from LiteLLM's Prometheus /metrics, per-model
# labeled so a qwen-q8 trial's delta reflects only qwen-q8 requests. Same exact
# metric names as the other targets; kit/erg routing verification and kit tokens
# depend on these. cached_tokens not exposed -> 0.
server_counters() {
  curl -sSL --max-time 15 "$SERVER_URL/metrics/" 2>/dev/null | awk '
    /^litellm_input_tokens_metric_total[ {]/  { prompt += $NF }
    /^litellm_output_tokens_metric_total[ {]/ { gen    += $NF }
    /^litellm_requests_metric_total[ {]/      { req    += $NF }
    END {
      printf "{\"prompt_tokens\":%.0f,\"generation_tokens\":%.0f,\"requests\":%.0f,\"cached_tokens\":0}",
        prompt + 0, gen + 0, req + 0
    }'
}
