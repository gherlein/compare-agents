#!/usr/bin/env bash
# Shared constants and helpers. Sourced, never executed.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log()  { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die()  { printf 'FATAL: %s\n' "$*" >&2; exit 1; }

# Which inference stack this run targets. The default (dgx) is the LiteLLM proxy
# on host dgx fronting Ollama; TARGET=local points the whole harness at this
# host's Lemonade. Each target
# file (config/targets/$TARGET.sh) defines the server constants -- SERVER_HOST,
# SERVER_URL, MODEL, EXPECTED_MODEL_PATH, EXPECTED_CONTEXT_LENGTH, PROVIDER_ID,
# CONFIG_DIR -- and the three server-introspection functions the harness calls
# (server_model_info, server_running_reqs, server_counters), so preflight.sh and
# trial.sh carry no server-specific shapes.
TARGET="${TARGET:-dgx}"
TARGET_FILE="$REPO_ROOT/config/targets/$TARGET.sh"
[ -f "$TARGET_FILE" ] || die "unknown target: $TARGET (see config/targets/)"
# shellcheck source=/dev/null
source "$TARGET_FILE"
: "${SERVER_URL:?target $TARGET did not set SERVER_URL}"
: "${MODEL:?target $TARGET did not set MODEL}"
: "${PROVIDER_ID:?target $TARGET did not set PROVIDER_ID}"
: "${CONFIG_DIR:?target $TARGET did not set CONFIG_DIR}"

# Results and workspaces are namespaced by target so dgx and local runs coexist
# and neither clobbers the other. (results/ is gitignored; score.py honors
# TARGET the same way.)
RESULTS_ROOT="$REPO_ROOT/results/$TARGET"

# Agent workspaces live on LOCAL disk, not in the repo: the repo sits on an
# NFS mount, and the agents build and test inside their workspace during the
# timed window -- NFS metadata latency there would inflate and add variance to
# the primary metric. Archived copies land in results/ after the clock stops.
WORKTREES_ROOT="${WORKTREES_ROOT:-$HOME/.cache/compare-agents/worktrees/$TARGET}"

# The independent variable of the experiment. Overridable by env so a run can
# target a subset, e.g. AGENTS="hax pi erg" make run-all -- the default is all five.
AGENTS="${AGENTS:-omp hax kit pi erg}"

# The shared skill set provisioned IDENTICALLY onto every agent -- the "same
# skills available" control. Target-independent: one canonical set for all
# targets. All five agents use the same <name>/SKILL.md format, so one directory
# maps onto each. See seed_skills below and HARNESS.md ("Skill provisioning").
SKILLS_DIR="$REPO_ROOT/config/skills"

# Seed the canonical skill set into a trial workspace at the project-local skills
# location every agent discovers ($TREE/.agents/skills). hax and omp auto-discover
# it there (hax from cwd; omp via its enableAgentsProject provider); the kit and
# pi adapters pass each subdir with --skill; erg's shape lists ".agents/skills/*"
# (relative to its cwd). Called by trial.sh and config-smoke.sh BEFORE the agent
# runs, so every agent is presented exactly the same SKILL.md set. Idempotent:
# the destination is wiped and refilled each call.
seed_skills() {
  local tree="$1" dest="$1/.agents/skills"
  rm -rf "$dest"
  mkdir -p "$dest"
  if [ -d "$SKILLS_DIR" ] && [ -n "$(ls -A "$SKILLS_DIR" 2>/dev/null)" ]; then
    cp -r "$SKILLS_DIR"/. "$dest"/
  fi
}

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

# server_counters, server_model_info, and server_running_reqs are provided by
# the target file sourced above -- their shapes are stack-specific. The counter
# deltas they yield are only attributable to a trial because run-all.sh runs
# trials strictly sequentially.

rtt_ms() {
  # ping -q summary line splits on '/' as:
  #   1:"rtt min" 2:"avg" 3:"max" 4:"mdev = <min>" 5:<avg> 6:<max> 7:"<mdev> ms"
  ping -c 5 -q "$SERVER_HOST" 2>/dev/null \
    | awk -F'/' '/rtt/ {printf "%s %s", $5, $6}'
}

# Serialize inference load across the whole driver. The harness's timing model
# assumes trials run one at a time (run-all.sh runs them strictly sequentially),
# and a single-slot server -- Lemonade runs llama-server with --parallel 1 --
# would starve a second concurrent run until its client times out. Acquiring a
# global, non-blocking lock makes a second trial fail fast with a clear message
# instead. The lock is global (not per-target) because two trials on one driver
# add build/CPU contention that pollutes the wall-clock primary metric even when
# they hit different servers. Fd 9 stays open for the caller's lifetime and the
# lock releases automatically on exit, including on kill. Call once, early.
acquire_trial_lock() {
  local lock="$HOME/.cache/compare-agents/trial.lock"
  mkdir -p "$(dirname "$lock")"
  exec 9>"$lock"
  flock -n 9 || die "another trial or smoke run holds $lock; trials must run" \
    "one at a time (the inference server is single-slot and timings assume no" \
    "concurrency). Wait for it to finish or stop it, then retry."
}

# SIGTERM then SIGKILL every descendant of a pid, depth-first so children die
# before their parents can be reaped and orphan the grandchildren. Used by
# trial.sh's interrupt trap: a Ctrl-C on `make` kills make but leaves the
# agent's timeout/agent/inhibit tree running, so the trap must tear it down
# explicitly rather than rely on the process group.
kill_tree() {
  local sig="$1" pid="$2" child
  for child in $(pgrep -P "$pid" 2>/dev/null); do
    kill_tree "$sig" "$child"
  done
  kill "-$sig" "$pid" 2>/dev/null || true
}
