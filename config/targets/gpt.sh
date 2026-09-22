#!/usr/bin/env bash
# gpt target -- the SAME LiteLLM proxy on host dgx as the `dgx` target, but
# routing to a different model: the alias `gpt-oss-120b-cloud`, which LiteLLM
# maps to `openai/gpt-oss:120b` on Ollama Cloud (https://ollama.com/v1). Sourced
# by harness/lib.sh when TARGET=gpt.
#
# This runs FULLY PARALLEL to the `dgx` (qwen) target: results land in
# results/gpt/ and workspaces in .../worktrees/gpt/, so neither target's data
# touches the other. Per-agent configs live under config/gpt/.
#
# NOTE (external / metered): unlike `dgx` (local Ollama on the box), this model
# is served by Ollama Cloud, so every trial sends the task and code off-box and
# may be billed or quota-limited on the account LiteLLM authenticates with.
#
# NOTE (reasoning model): gpt-oss emits `reasoning_content` separately from
# `content`; agents that support reasoning models handle it. Sampling params are
# forwarded but a reasoning model may not honor temperature/top_k the way a
# non-reasoning model does -- all agents send the same knobs, so the comparison
# stays controlled within this target.

SERVER_HOST="dgx1"
SERVER_URL="http://dgx1:4000"
# The LiteLLM alias every agent requests for this target.
MODEL="gpt-oss-120b-cloud"
# The upstream LiteLLM resolves the alias to, reported by /model/info. preflight
# asserts it live so a change to LiteLLM's routing table is caught.
EXPECTED_MODEL_PATH="openai/gpt-oss:120b"
# gpt-oss-120b's spec context is 131072. LiteLLM does NOT report a window for this
# cloud model (/model/info num_ctx is null), so unlike the qwen target this value
# is PINNED from the model's spec rather than read live; server_model_info below
# falls back to it. The agent configs (config/gpt/*) pin the same 131072.
EXPECTED_CONTEXT_LENGTH=131072
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/gpt"

# Echo {model_path, context_length, server} as JSON, or non-zero if unreachable /
# the alias is absent. LiteLLM /model/info carries litellm_params.model (the
# upstream); it does NOT report num_ctx for this cloud model, so context_length
# falls back to the pinned EXPECTED_CONTEXT_LENGTH (documented above).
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
            api_base: $e.litellm_params.api_base,
            upstream: $e.litellm_params.model,
            context_length: ($e.litellm_params.num_ctx // $e.model_info.max_input_tokens // $pinctx),
            context_pinned: (($e.litellm_params.num_ctx // $e.model_info.max_input_tokens) == null)
          }
        }
      end'
}

# Identical to the dgx target -- same LiteLLM proxy. In-flight gauge minus the
# scrape itself; best-effort, preflight only WARNS when >0. Trailing slash + -L
# handle the /metrics -> /metrics/ 307 redirect.
server_running_reqs() {
  curl -sSL --max-time 15 "$SERVER_URL/metrics/" 2>/dev/null | awk '
    /^litellm_in_flight_requests[ {]/ { sum += $NF }
    END { v = sum - 1; if (v < 0) v = 0; printf "%.0f", v }'
}

# Server-side token/request counters from LiteLLM's Prometheus /metrics, summed
# across label sets (the counters are per-model-labeled, so a gpt trial's delta
# reflects only gpt-oss requests). Same exact metric names as the dgx target;
# kit/erg routing verification and kit tokens depend on these. cached_tokens is
# not exposed by this LiteLLM, so it is 0.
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
