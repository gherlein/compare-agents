#!/usr/bin/env bash
# claude target -- the SAME LiteLLM proxy on host dgx as `dgx`/`gpt`, routing to
# the alias `claude-sonnet`, which LiteLLM maps to `anthropic/claude-sonnet-5`
# (Anthropic's cloud API). Sourced by harness/lib.sh when TARGET=claude.
#
# Runs FULLY PARALLEL to `dgx` (qwen) and `gpt` (gpt-oss): results in
# results/claude/, workspaces in .../worktrees/claude/, configs in config/claude/.
# Nothing about the other targets is touched.
#
# COST WARNING: this is a PAID Anthropic model -- ~$2 / 1M input tokens and
# ~$10 / 1M output tokens. Trials on this project routinely use hundreds of
# thousands to millions of tokens EACH, so a full batch can cost real money.
# Budget deliberately before running run-all here.
#
# SAMPLING: claude-sonnet-5 only supports temperature=1. It REJECTS
# temperature=0.7, top_p, top_k and repetition_penalty (LiteLLM 400s unless
# drop_params is on). So config/claude/* pin temperature=1 as the ONLY sampling
# param -- the bench's 0.7/top_p/top_k/repetition_penalty simply cannot be used
# with this model. All agents on this target share temperature=1, so the
# comparison stays controlled WITHIN the target; cross-target sampling differs.
# Recommended belt-and-suspenders on the proxy: `litellm_settings: drop_params:
# true`, so any agent that emits a default sampling param claude rejects has it
# dropped rather than 400-ing.

SERVER_HOST="dgx1"
SERVER_URL="http://dgx1:4000"
MODEL="claude-sonnet"
EXPECTED_MODEL_PATH="anthropic/claude-sonnet-5"
# LiteLLM reports this model's window live as model_info.max_input_tokens
# (1000000), so unlike the gpt target this is verified, not pinned.
EXPECTED_CONTEXT_LENGTH=1000000
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/claude"

# Echo {model_path, context_length, server} as JSON, or non-zero if unreachable /
# the alias is absent. For claude LiteLLM exposes the window as
# model_info.max_input_tokens (num_ctx is null for cloud models).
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
            backend: "litellm->anthropic",
            api_base: ($e.litellm_params.api_base // "anthropic-default"),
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

# Server-side token/request counters from LiteLLM's Prometheus /metrics. Counters
# are per-model-labeled, so a claude trial's delta reflects only claude-sonnet
# requests. Same exact metric names as the other targets; kit/erg routing
# verification and kit tokens depend on these. cached_tokens not exposed -> 0.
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
