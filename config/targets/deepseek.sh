#!/usr/bin/env bash
# deepseek target -- the SAME LiteLLM proxy on dgx1, routing the alias `deepseek-v4-pro` to
# DeepSeek-V4-Pro (frontier MoE, large context) on Ollama Cloud. Sourced when TARGET=deepseek. Fully parallel:
# config/deepseek/*, results/deepseek/. Nothing else is touched.
#
# EXTERNAL / METERED (Ollama Cloud, billed on the account the proxy authenticates
# with). Tool-calling coder -- should drive the agent loops (unlike gpt-oss/devstral).
# Full bench sampling kept (Ollama Cloud's OpenAI endpoint accepts extra params, as
# gpt-oss does); if it 400s, config-smoke reveals it. Context pinned to 131072
# (LiteLLM does not report a window for cloud models); reconcile via preflight.

SERVER_HOST="dgx1"
SERVER_URL="http://dgx1:4000"
MODEL="deepseek-v4-pro"
# Must equal your model_list litellm_params.model. If /model/info reports a
# different string, set this to match (a one-line fix after preflight).
EXPECTED_MODEL_PATH="openai/deepseek-v4-pro:0813"
EXPECTED_CONTEXT_LENGTH=131072
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/deepseek"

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
