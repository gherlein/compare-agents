#!/usr/bin/env bash
# devstral target -- the SAME LiteLLM proxy on host dgx as `dgx`/`gpt`/`claude`,
# routing to the alias `devstral`, which LiteLLM maps to
# `ollama_chat/devstral:latest` on the LOCAL Ollama on dgx (host.docker.internal
# :11434) -- Mistral's Devstral coding model. Sourced when TARGET=devstral.
#
# Runs FULLY PARALLEL to the other targets: config/devstral/*, results/devstral/,
# own worktrees. Nothing about dgx/gpt/claude is touched.
#
# Like the `dgx` (qwen) target this is a LOCAL Ollama model -- no cloud, no
# external data, no per-token cost -- and it accepts the full bench sampling
# (temperature 0.7 / top_p / top_k / repetition_penalty), so config/devstral/*
# keep the standard sampling and this target is directly comparable to `dgx`.
#
# CONTEXT: LiteLLM reports no window for this Ollama model (num_ctx null), so the
# value is PINNED to Devstral's spec (131072); server_model_info falls back to it.
# Note that Ollama's effective num_ctx depends on how the model is loaded on the
# box; the pin is the model's spec, not a live-verified value.

SERVER_HOST="dgx1"
SERVER_URL="http://dgx1:4000"
MODEL="devstral"
EXPECTED_MODEL_PATH="ollama_chat/devstral:latest"
EXPECTED_CONTEXT_LENGTH=131072
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/devstral"

# Echo {model_path, context_length, server} as JSON, or non-zero if unreachable /
# the alias is absent. Context falls back to the pinned spec value (LiteLLM
# reports no num_ctx for this Ollama model).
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
# labeled so a devstral trial's delta reflects only devstral requests. Same exact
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
