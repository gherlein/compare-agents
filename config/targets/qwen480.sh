#!/usr/bin/env bash
# qwen480 target -- the SAME LiteLLM proxy on dgx1, routing the alias `qwen-480b`
# to `qwen3-coder:480b-cloud` on Ollama Cloud (the flagship Qwen3-Coder-480B-A35B,
# 480B total / ~35B active). Sourced when TARGET=qwen480.
#
# Runs FULLY PARALLEL to the other targets: config/qwen480/*, results/qwen480/.
# Nothing about the local-qwen/gpt/claude/etc. targets is touched.
#
# EXTERNAL / METERED: this is cloud-hosted (ollama.com) -- trials send code off-box
# and are billed on the Ollama Cloud account the proxy already authenticates with
# (the same key `gpt-oss-120b-cloud` uses). It is, unlike gpt-oss/devstral, a
# tool-calling coder, so it should DRIVE the agent loops -- the strongest
# "does a bigger model help?" comparison against the local 80B qwen.
#
# SAMPLING: it accepts the full bench sampling (temp/top_p/top_k/repetition_penalty),
# like the local qwen -- so config/qwen480/* keep the standard sampling and this
# target is directly comparable to `dgx` (local-qwen) on everything but model size.
#
# CONTEXT: pinned to 262144 (256K, Qwen3-Coder-480B's native window). LiteLLM may
# not report a window for the cloud model; server_model_info falls back to the pin.

SERVER_HOST="dgx1"
SERVER_URL="http://dgx1:4000"
MODEL="qwen-480b"
# Must match the litellm_params.model you add to the proxy's model_list. If your
# entry differs (e.g. no `-cloud` suffix), run `make preflight TARGET=qwen480` and
# set this to whatever /model/info reports.
EXPECTED_MODEL_PATH="openai/qwen3-coder:480b-cloud"
EXPECTED_CONTEXT_LENGTH=262144
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/qwen480"

# Echo {model_path, context_length, server} as JSON, or non-zero if unreachable /
# the alias is absent. Context reads num_ctx/max_input live if reported, else pins.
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
            backend: "litellm->ollama-cloud",
            api_base: ($e.litellm_params.api_base // "ollama-cloud"),
            upstream: $e.litellm_params.model,
            context_length: ($e.litellm_params.num_ctx // $e.model_info.max_input_tokens // $pinctx),
            context_pinned: (($e.litellm_params.num_ctx // $e.model_info.max_input_tokens) == null)
          }
        }
      end'
}

# Same LiteLLM proxy as the other targets. In-flight gauge minus the scrape itself;
# best-effort, preflight only WARNS when >0. Trailing slash + -L handle the
# /metrics -> /metrics/ 307 redirect.
server_running_reqs() {
  curl -sSL --max-time 15 "$SERVER_URL/metrics/" 2>/dev/null | awk '
    /^litellm_in_flight_requests[ {]/ { sum += $NF }
    END { v = sum - 1; if (v < 0) v = 0; printf "%.0f", v }'
}

# Server-side token/request counters from LiteLLM's Prometheus /metrics, per-model
# labeled so a qwen-480b trial's delta reflects only its requests. Same exact metric
# names as the other targets; kit/erg routing verification and kit tokens depend on
# these. cached_tokens not exposed -> 0.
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
