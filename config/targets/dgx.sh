#!/usr/bin/env bash
# dgx target -- LiteLLM proxy on host dgx, fronting Ollama on the same host.
# Sourced by harness/lib.sh when TARGET=dgx (the default). Defines the server
# constants and the three server-introspection functions the harness calls;
# LiteLLM's shapes live here so preflight.sh and trial.sh stay target-agnostic.
#
# The whole benchmark drives ONE LiteLLM endpoint (http://dgx:4000). LiteLLM is
# the single control point: every agent's `bench` provider points here, and the
# `local-qwen` alias routes to Ollama's qwen3-coder-next on dgx
# (ollama_chat/qwen3-coder-next:q4_K_M, 262144 context). LiteLLM is keyless in
# this deployment (no master key / DB), so the agent configs send no auth.
#
# NOTE: this replaced the earlier sglang stack (dgx:8888). All five agents now
# route through LiteLLM->Ollama, so the agent is still the only variable.

SERVER_HOST="dgx1"
# lib.sh appends /v1/models to SERVER_URL; LiteLLM's OpenAI base is /v1, so
# SERVER_URL is the proxy root and the append lands on /v1/models. Agent configs
# use the full http://dgx:4000/v1.
SERVER_URL="http://dgx1:4000"
# The LiteLLM model alias every agent requests. LiteLLM looks it up in its
# model_list and routes to the upstream (Ollama) behind it.
MODEL="local-qwen"
# The upstream model string LiteLLM resolves the alias to, reported by
# /model/info as litellm_params.model. preflight.sh asserts it live so a change
# to LiteLLM's routing table (pointing `local-qwen` at a different backend) is
# caught rather than silently benchmarked.
EXPECTED_MODEL_PATH="ollama_chat/qwen3-coder-next:q4_K_M"
EXPECTED_CONTEXT_LENGTH=262144
# The provider id every agent config registers for this endpoint. Session
# records must stamp exactly this id on every model turn; telemetry.py asserts
# it. It names the agent's provider ("talk to LiteLLM"), not the upstream.
PROVIDER_ID="bench"
CONFIG_DIR="$REPO_ROOT/config/dgx"

# Echo {model_path, context_length, server} as JSON, or return non-zero if the
# server is unreachable / the alias is absent. LiteLLM exposes /model/info with
# one entry per alias; the `local-qwen` entry carries litellm_params.model (the
# upstream) and litellm_params.num_ctx (the window Ollama is configured for).
server_model_info() {
  local info
  info="$(curl -sS --max-time 15 "$SERVER_URL/model/info")" || return 1
  jq -e -n --argjson d "$info" --arg m "$MODEL" '
    [$d.data[]? | select(.model_name == $m)][0] as $e
    | if $e == null then error("alias \($m) not in LiteLLM model_info") else
        {
          model_path: $e.litellm_params.model,
          context_length: ($e.litellm_params.num_ctx // $e.model_info.max_input_tokens),
          server: {
            backend: "litellm->ollama",
            api_base: $e.litellm_params.api_base,
            upstream: $e.litellm_params.model,
            context_length: ($e.litellm_params.num_ctx // $e.model_info.max_input_tokens)
          }
        }
      end'
}

# Number of requests the proxy is currently generating, from LiteLLM's
# `litellm_in_flight_requests` gauge. That gauge counts the in-flight /metrics
# scrape itself, so one request is discounted; the result is best-effort and
# preflight only WARNS when it is >0. NOTE the trailing slash: /metrics 307-
# redirects to /metrics/, so -L (follow) is required or the body comes back empty.
server_running_reqs() {
  curl -sSL --max-time 15 "$SERVER_URL/metrics/" 2>/dev/null | awk '
    /^litellm_in_flight_requests[ {]/ { sum += $NF }
    END { v = sum - 1; if (v < 0) v = 0; printf "%.0f", v }'
}

# Server-side token/request counters, summed across label sets, from LiteLLM's
# Prometheus /metrics. Snapshotted before and after each agent run; the deltas
# are an independent cross-check of the tokens the agent's own session log
# reports and -- for kit and erg, whose logs carry no per-turn stamps -- the
# evidence telemetry.py uses to prove routing (at least one request per turn).
#
# Exact metric names, verified live against this LiteLLM's /metrics:
#   litellm_input_tokens_metric_total   -> prompt tokens
#   litellm_output_tokens_metric_total  -> generation tokens
#   litellm_requests_metric_total       -> one increment per LLM call (per turn)
# Matching by exact name (anchored, with the _total suffix) deliberately EXCLUDES
# the _created/_bucket/_sum/_count siblings AND litellm_remaining_api_key_* (which
# carry 9.2e18 sentinel values that would wreck any sum). cached_tokens is not
# exposed by this LiteLLM, so it is 0. The trailing slash + -L handle the
# /metrics -> /metrics/ 307 redirect. If Prometheus metrics are disabled these
# come back 0 and config-smoke.sh fails LOUDLY for kit/erg (their routing needs a
# non-zero request delta) -- a deliberate tripwire, not a silent zero.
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
