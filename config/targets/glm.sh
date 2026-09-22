#!/usr/bin/env bash
# glm target -- the SAME LiteLLM proxy on host dgx as the other targets, routing
# to the alias `glm-4.5-air`, which LiteLLM maps to `ollama_chat/glm-4.5-air:q4_K_M`
# on the LOCAL Ollama on dgx (host.docker.internal:11434) -- Zhipu's GLM-4.5-Air
# (110.5B glm4moe). Sourced when TARGET=glm.
#
# Runs FULLY PARALLEL to the other targets: config/glm/*, results/glm/, own
# worktrees. Nothing about dgx/gpt/claude/devstral is touched.
#
# Like `dgx` (qwen) and `devstral` this is a LOCAL Ollama model -- no cloud, no
# external data, no per-token cost -- and it accepts the full bench sampling
# (temperature 0.7 / top_p / top_k / repetition_penalty), so config/glm/* keep the
# standard sampling and this target is directly comparable to `dgx`.
#
# REASONING: GLM-4.5 is a hybrid reasoning model -- it emits `reasoning_content`
# alongside the final `content` (and, unlike gpt-oss, returns a real content
# body, not just reasoning). Agents that support reasoning models handle it;
# config-smoke confirms each one drives the loop.
#
# CONTEXT: LiteLLM reports this model's window live as num_ctx (131072), so the
# value is verified, not pinned.

SERVER_HOST="dgx1"
SERVER_URL="http://dgx1:4000"
MODEL="glm-4.5-air"
EXPECTED_MODEL_PATH="ollama_chat/glm-4.5-air:q4_K_M"
EXPECTED_CONTEXT_LENGTH=131072
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/glm"

# Echo {model_path, context_length, server} as JSON, or non-zero if unreachable /
# the alias is absent. LiteLLM reports num_ctx (131072) for this Ollama model, so
# context is read live; the pinned value is only a last-resort fallback.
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
# labeled so a glm trial's delta reflects only glm-4.5-air requests. Same exact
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
