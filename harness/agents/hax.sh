#!/usr/bin/env bash
# hax adapter. Sourced by trial.sh / config-smoke.sh via load_agent().
# Contract documented in harness/agents/omp.sh.

agent_version() { hax --version; }

agent_run() {
  local tree="$1" out="$2" trial_id="$3" max_time="$4" prompt_file="$5"

  # hax follows XDG paths for everything: config, remembered selections,
  # sessions, model-metadata cache. Pointing all three roots into the trial's
  # output directory both isolates the trial from the operator's own hax
  # setup and puts the session jsonl where the harness archives it.
  mkdir -p "$out/xdg/config/hax" "$out/xdg/state" "$out/xdg/cache"
  cp "$REPO_ROOT/config/hax-config.json" "$out/xdg/config/hax/config.json"

  # hax has no --cwd flag; the subshell scopes the cd and the env to this run.
  # stdin is closed: with a prompt argument hax must not read a piped stdin.
  # GOCACHE is pinned because Go derives its default from XDG_CACHE_HOME:
  # without the pin, go builds run by hax's bash tool pay a cold per-trial
  # build cache while omp's subprocesses (whose environment is untouched) use
  # the operator's warm one -- an asymmetry inside the timed window.
  (
    cd "$tree" || exit 1
    GOCACHE="${GOCACHE:-$HOME/.cache/go-build}" \
    XDG_CONFIG_HOME="$out/xdg/config" \
    XDG_STATE_HOME="$out/xdg/state" \
    XDG_CACHE_HOME="$out/xdg/cache" \
    timeout --signal=TERM --kill-after=60s "$max_time" \
      hax -p "$(cat "$prompt_file")" \
      < /dev/null > "$out/agent.out" 2> "$out/agent.err"
  )
}
