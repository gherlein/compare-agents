#!/usr/bin/env bash
# Shared constants and helpers. Sourced, never executed.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESULTS_ROOT="$REPO_ROOT/results"

# Agent workspaces live on LOCAL disk, not in the repo: the repo sits on an
# NFS mount, and the agents build and test inside their workspace during the
# timed window -- NFS metadata latency there would inflate and add variance to
# the primary metric. Archived copies land in results/ after the clock stops.
WORKTREES_ROOT="${WORKTREES_ROOT:-$HOME/.cache/compare-agents/worktrees}"

# The independent variable of the experiment.
AGENTS="omp hax kit pi"

# The pinned inference stack. Everything below is a control: preflight.sh
# verifies the live server against these values before every batch, and
# telemetry.py voids any trial whose session records show a different
# provider or model.
SERVER_HOST="dgx"
SERVER_URL="http://dgx:8888"
MODEL="qwen3.8-27b-sglang"
EXPECTED_MODEL_PATH="RadixArk/Qwen3.8-27B-NVFP4"
EXPECTED_CONTEXT_LENGTH=262144
# The provider id both agent configs register for the pinned server. Session
# records must stamp exactly this id on every model turn.
PROVIDER_ID="bench"

log()  { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die()  { printf 'FATAL: %s\n' "$*" >&2; exit 1; }

# Sources the adapter for one agent, which must define agent_version and
# agent_run (contract documented in harness/agents/omp.sh).
load_agent() {
  local agent="$1"
  case " $AGENTS " in
    *" $agent "*) ;;
    *) die "unknown agent: $agent (known: $AGENTS)" ;;
  esac
  # shellcheck source=/dev/null
  source "$REPO_ROOT/harness/agents/$agent.sh"
}

server_model_present() {
  curl -sS --max-time 15 "$SERVER_URL/v1/models" \
    | jq -e --arg m "$MODEL" '[.data[]?.id] | index($m) != null' >/dev/null
}

# Server-side token counters from sglang's Prometheus endpoint, summed across
# label sets. Snapshotted before and after each agent run, the deltas are an
# independent, server-side cross-check of the tokens the agent's own session
# log reports -- and a negative delta means the server restarted mid-trial,
# which is a control violation worth seeing. Deltas are only attributable to
# the trial because run-all.sh runs trials strictly sequentially.
server_counters() {
  curl -sS --max-time 15 "$SERVER_URL/metrics" | awk '
    /^sglang:(prompt_tokens_total|generation_tokens_total|num_requests_total|cached_tokens_total)\{/ {
      name=$1; sub(/\{.*/, "", name); sub(/^sglang:/, "", name); sums[name] += $2
    }
    END {
      printf "{\"prompt_tokens\":%.0f,\"generation_tokens\":%.0f,\"requests\":%.0f,\"cached_tokens\":%.0f}",
        sums["prompt_tokens_total"], sums["generation_tokens_total"],
        sums["num_requests_total"], sums["cached_tokens_total"]
    }'
}

rtt_ms() {
  # ping -q summary line splits on '/' as:
  #   1:"rtt min" 2:"avg" 3:"max" 4:"mdev = <min>" 5:<avg> 6:<max> 7:"<mdev> ms"
  ping -c 5 -q "$SERVER_HOST" 2>/dev/null \
    | awk -F'/' '/rtt/ {printf "%s %s", $5, $6}'
}
