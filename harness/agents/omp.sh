#!/usr/bin/env bash
# omp adapter. Sourced by trial.sh / config-smoke.sh via load_agent().
#
# Adapter contract (every file in harness/agents/ implements it):
#   agent_version                                  -> echo a version string
#   agent_run TREE OUT TRIAL_ID MAX_TIME PROMPT_FILE
#     Run the agent non-interactively in TREE with the prompt from
#     PROMPT_FILE, under an external `timeout MAX_TIME` so the cap mechanism
#     is identical for every agent. Write stdout/stderr to OUT/agent.out and
#     OUT/agent.err and the session record somewhere under OUT that
#     telemetry.py's parser for this agent knows to read. Return the agent's
#     exit code (124 when the external cap killed it).

agent_version() { omp --version | tail -1; }

agent_run() {
  local tree="$1" out="$2" trial_id="$3" max_time="$4" prompt_file="$5"
  local profile="bench-$trial_id" dir exit_code

  # `omp --profile` isolates models.yml along with auth, sessions, settings and
  # caches, so a throwaway profile has no custom providers and every trial
  # would die in seconds with "No models available". Seed the frozen provider
  # definition in before omp runs. The destination comes from omp itself so a
  # change to omp's profile layout cannot silently put the file somewhere omp
  # no longer reads.
  dir="$(omp --profile "$profile" config path)" \
    || die "cannot resolve omp profile dir for $profile"
  [ -n "$dir" ] || die "omp returned an empty profile dir for $profile"
  mkdir -p "$dir"
  cp "$CONFIG_DIR/omp-models.yml" "$dir/models.yml"

  # stdin is closed: omp treats a pipe on stdin as piped input and blocks
  # waiting for EOF, which under nohup or cron would hang every trial until
  # the cap expires. The prompt is passed as an argument.
  #
  # The cap is external `timeout`, not omp's --max-time, so both agents are
  # stopped by the identical mechanism.
  # --no-skills is intentionally NOT passed: skills are the shared control set
  # seeded into $tree/.agents/skills, which omp discovers via its
  # enableAgentsProject provider (omp-bench.yml disables every user-level and
  # non-agents skill source, so nothing leaks from the operator's home). --no-rules
  # and --no-extensions still strip omp's other discovery surfaces.
  timeout --signal=TERM --kill-after=60s "$max_time" \
    omp -p --profile "$profile" \
    --config "$CONFIG_DIR/omp-bench.yml" \
    --cwd "$tree" --session-dir "$out/session" \
    --no-rules --no-extensions --no-title --auto-approve \
    "$(cat "$prompt_file")" \
    < /dev/null > "$out/agent.out" 2> "$out/agent.err"
  exit_code=$?

  # The profile is throwaway and the session already lives in OUT/session;
  # without this, profiles accumulate one per trial forever. The guard keeps a
  # surprising `config path` answer from deleting anything outside the bench
  # namespace.
  case "$dir" in
    "$HOME/.omp/profiles/bench-"*) rm -rf "$(dirname "$dir")" ;;
  esac

  return "$exit_code"
}
