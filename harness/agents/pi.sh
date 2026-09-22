#!/usr/bin/env bash
# pi adapter. Sourced by trial.sh / config-smoke.sh via load_agent().
# Contract documented in harness/agents/omp.sh.
#
# pi is @earendil-works/pi-coding-agent -- the lean TypeScript upstream that omp
# forked. It has NONE of omp's --cwd / --config / --profile / --auto-approve
# flags: the working directory is the process cwd, the frozen provider lives in
# a models.json under the agent dir, print mode runs tools with no approval
# gate, and state is isolated by relocating the agent dir.

agent_version() { pi --version; }

agent_run() {
  local tree="$1" out="$2" trial_id="$3" max_time="$4" prompt_file="$5"

  # pi has no --config flag. A custom provider is defined in models.json inside
  # the agent dir (default ~/.pi/agent, relocatable via PI_CODING_AGENT_DIR).
  # Seed the frozen bench provider there before pi runs, the same role
  # omp-models.yml plays for the omp adapter: without it pi's default provider
  # is google and every trial would die with no available model. The agent dir
  # is per-trial, so no auth/session/catalog state leaks between trials.
  local agent_dir="$out/home/.pi/agent"
  mkdir -p "$agent_dir"
  cp "$CONFIG_DIR/pi-models.json" "$agent_dir/models.json"

  # pi has no --cwd flag; the subshell scopes the cd and the env to this run.
  # stdin is closed: with a prompt argument pi must not read a piped stdin (and
  # a non-TTY stdin already forces print mode).
  # HOME + PI_CODING_AGENT_DIR both point the agent dir at the trial output so
  # the seeded models.json is found and any state stays per-trial. GOCACHE is
  # pinned for the same reason as the hax/kit adapters: pi's bash tool runs go
  # builds during the timed window, and a redirected HOME would otherwise give
  # it a cold per-trial build cache while omp's untouched subprocesses use the
  # operator's warm one.
  #
  # The cap is external `timeout`, identical to the other agents. --print is
  # non-interactive; --offline disables pi's own startup network calls (catalog
  # refresh / update checks) without affecting inference requests -- the "no
  # network beyond the inference server" control. --no-extensions /
  # --no-prompt-templates / --no-context-files strip pi's optional discovery
  # surfaces. A session is written to --session-dir, where parse_pi reads it.
  #
  # Skills: --no-skills is intentionally NOT passed (it would also disable the
  # explicit --skill). Instead the shared control set seeded into
  # $tree/.agents/skills is loaded EXPLICITLY, one repeatable --skill per skill
  # dir, so provisioning does not depend on pi's project-dir discovery name. HOME
  # is a fresh per-trial dir, so pi's own user-level skill dirs are empty and only
  # the seeded control set is presented.
  local skill_args=()
  local d
  for d in "$tree"/.agents/skills/*/; do
    [ -f "$d/SKILL.md" ] && skill_args+=(--skill "$d")
  done
  (
    cd "$tree" || exit 1
    HOME="$out/home" \
    PI_CODING_AGENT_DIR="$agent_dir" \
    GOCACHE="${GOCACHE:-$HOME/.cache/go-build}" \
    timeout --signal=TERM --kill-after=60s "$max_time" \
      pi --print --offline \
        --model "$PROVIDER_ID/$MODEL" \
        --session-dir "$out/session" \
        --no-extensions --no-prompt-templates --no-context-files \
        "${skill_args[@]}" \
        "$(cat "$prompt_file")" \
      < /dev/null > "$out/agent.out" 2> "$out/agent.err"
  )
}
