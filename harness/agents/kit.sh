#!/usr/bin/env bash
# kit adapter. Sourced by trial.sh / config-smoke.sh via load_agent().
# Contract documented in harness/agents/omp.sh.
#
# kit is github.com/mark3labs/kit, a native Go agent. All frozen routing and
# sampling live in config/kit-bench.yml (passed with --config); this adapter
# only handles isolation and the non-interactive invocation.

agent_version() { kit --version; }

agent_run() {
  local tree="$1" out="$2" trial_id="$3" max_time="$4" prompt_file="$5"

  # kit resolves its session dir from $HOME (~/.kit/sessions, session/store.go)
  # and its config/agents dir from $XDG_CONFIG_HOME (~/.config/kit). Pointing
  # both into the trial's output directory isolates the trial from the
  # operator's own kit setup AND puts the session JSONL where the harness
  # archives it and telemetry.py reads it (parse_kit globs
  # $out/home/.kit/sessions/**/*.jsonl). A fresh HOME has no ~/.kit.yml, so the
  # only configuration kit sees is the one --config points at.
  #
  # Provider registration: kit (v0.56.0) has NO config-file `providers:` section
  # -- a provider must exist in kit's model registry, which it loads from the
  # models.dev cache at $XDG_DATA_HOME/kit/providers.json (default
  # $HOME/.local/share/kit). So seed that cache with the "bench" provider
  # (config/kit-bench-providers.json, models.dev api.json schema): kit then
  # resolves bench/<model> and, because the provider has an `api` URL and the
  # @ai-sdk/openai-compatible npm, auto-routes it through openaicompat to LiteLLM.
  # This lands in the isolated trial HOME, so it never touches the operator's kit.
  mkdir -p "$out/home/.config" "$out/home/.local/share/kit"
  cp "$CONFIG_DIR/kit-bench-providers.json" \
     "$out/home/.local/share/kit/providers.json"

  # kit has no --cwd flag; the subshell scopes the cd and the env to this run.
  # stdin is closed: kit treats a positional prompt as non-interactive input and
  # must not block reading a piped stdin.
  # GOCACHE is pinned for the same reason as the hax adapter: Go derives its
  # default from $HOME (here redirected), so without the pin the go builds kit's
  # bash tool runs would pay a cold per-trial build cache while omp's untouched
  # subprocesses use the operator's warm one -- an asymmetry inside the timed
  # window.
  #
  # The cap is external `timeout`, identical to the other agents. --max-steps 0
  # removes kit's step cap so the wall-clock cap is the only limit. --quiet,
  # --no-extensions and --no-prompt-templates strip kit's optional plugin/rule
  # surfaces so the measured behavior is kit's core loop.
  #
  # Skills: the shared control set is seeded into $tree/.agents/skills, but kit's
  # main-CLI auto-discovery scans $cwd/.kit/skills (and ~/.config/kit/skills),
  # NOT .agents/skills -- so each seeded skill directory is loaded EXPLICITLY with
  # a repeatable --skill. HOME/XDG_CONFIG_HOME are redirected to a fresh trial
  # dir, so kit's own skill locations are empty and only the seeded control set
  # is loaded. A session is persisted by default (NOT --no-session), which is
  # what telemetry.py parses.
  local skill_args=()
  local d
  for d in "$tree"/.agents/skills/*/; do
    [ -f "$d/SKILL.md" ] && skill_args+=(--skill "$d")
  done
  (
    cd "$tree" || exit 1
    HOME="$out/home" \
    XDG_CONFIG_HOME="$out/home/.config" \
    KIT_BENCH_KEY="bench-noauth" \
    GOCACHE="${GOCACHE:-$HOME/.cache/go-build}" \
    timeout --signal=TERM --kill-after=60s "$max_time" \
      kit --config "$CONFIG_DIR/kit-bench.yml" \
        --quiet --no-extensions --no-prompt-templates \
        --max-steps 0 \
        "${skill_args[@]}" \
        "$(cat "$prompt_file")" \
      < /dev/null > "$out/agent.out" 2> "$out/agent.err"
  )
}
