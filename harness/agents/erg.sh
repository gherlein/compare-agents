#!/usr/bin/env bash
# erg adapter. Sourced by trial.sh / config-smoke.sh via load_agent().
# Contract documented in harness/agents/omp.sh.
#
# erg (github.com/emergingrobotics/erg) is a minimalist, terminal-native Go
# agent. It is an OpenAI-compatible client whose docs assume a LiteLLM proxy in
# front of inference -- exactly this bench's stack -- so it points at LiteLLM on
# dgx (type "openai", keyless like hax). The frozen provider, sampling, and
# compaction threshold live in config/<target>/erg-config.json, selected via
# ERG_CONFIG.

agent_version() { erg --version; }

agent_run() {
  local tree="$1" out="$2" trial_id="$3" max_time="$4" prompt_file="$5"

  # erg has no --cwd flag; the subshell scopes the cd and the env to this run.
  # ERG_CONFIG names the frozen config file (the role omp-models.yml /
  # pi-models.json play for those adapters): it pins the bench provider to the
  # server URL and the pinned model, the full bench sampling via `params`
  # (temp/top_p/top_k/repetition_penalty -- erg matches all four), compaction at
  # 80% of the pinned 262144 context via `compact_at`, and auto_instructions
  # off (erg's analog of omp --no-rules). erg's built-in `local` provider
  # defaults to 127.0.0.1:11434 -- the same ollama the driver runs and the
  # contamination hazard omp hit -- so --provider/--model are pinned explicitly
  # too; telemetry.py additionally proves routing server-side (single no-fallback
  # provider, like kit).
  #
  # ERG_SESSIONS points erg's JSONL session at $out/session, where telemetry.py's
  # parse_erg reads it. HOME is per-trial (no state leaks); GOCACHE is pinned for
  # the same reason as the hax/kit/pi adapters -- erg's bash tool runs go builds
  # in the timed window, and a redirected HOME would otherwise give it a cold
  # per-trial build cache while omp's untouched subprocesses use the warm one.
  #
  # stdin is closed: with a prompt argument and a non-TTY stdin erg runs oneshot
  # and must not read the pipe. -p forces oneshot; the cap is external `timeout`,
  # identical to the other agents.
  mkdir -p "$out/home" "$out/session"
  (
    cd "$tree" || exit 1
    HOME="$out/home" \
    ERG_CONFIG="$CONFIG_DIR/erg-config.json" \
    ERG_SESSIONS="$out/session" \
    GOCACHE="${GOCACHE:-$HOME/.cache/go-build}" \
    timeout --signal=TERM --kill-after=60s "$max_time" \
      erg -p --provider bench --model "$MODEL" \
        "$(cat "$prompt_file")" \
      < /dev/null > "$out/agent.out" 2> "$out/agent.err"
  )
}
