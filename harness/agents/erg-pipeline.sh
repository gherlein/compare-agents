#!/usr/bin/env bash
# erg-pipeline adapter. Sourced by trial.sh / config-smoke.sh via load_agent().
# Contract documented in harness/agents/omp.sh.
#
# This is erg (github.com/emergingrobotics/erg) run NOT as a single agent but as
# a spec-driven pipeline: one `lead` shape (oneshot) orchestrates designer ->
# implementer -> verify-loop -> audit-loop -> fixer sub-runs through erg's
# in-process `task` tool. It is a DIFFERENT experiment from the `erg` adapter and
# is scored as its own agent:
#
#   * It starts from the SAME frozen REQUIREMENTS.md as every other agent (the
#     lead prompt enters at the designer stage; there is no VISION.md in a
#     trial), so the task input is controlled.
#   * It deliberately uses TWO models -- glm-4.5-air (reasoner: design/audit) and
#     local-qwen (coder: implement/fix) -- routed through the ONE LiteLLM proxy
#     on dgx1 (coder -> dgx1, reasoner -> dgx2). It is therefore HETEROGENEOUS
#     compute and is NOT on the single-model control the other five share; never
#     table it as a single-model entry. Both models are pinned resident on their
#     own host, so stage alternation does not thrash a shared GPU.
#   * Its wall-clock INCLUDES in-band verification and audit (the lead runs
#     `make build && make test` and the auditor sub-run inside the timed window),
#     which the single agents get for free after the clock stops. Read
#     time_to_finished with that asymmetry in mind; the correctness axes
#     (anchor/finished/catch) are unaffected.
#
# Config: config/<target>/erg-pipeline-config.json (two providers + the pipeline
# shapes; system prompts under config/pipeline-prompts/, absolute paths because
# the agent's cwd is a throwaway trial workspace). Unlike erg.sh, no
# --provider/--model is passed: each shape selects its own provider.

agent_version() { erg --version; }

agent_run() {
  local tree="$1" out="$2" trial_id="$3" max_time="$4" prompt_file="$5"

  # Same per-trial isolation as the erg adapter: a private HOME (no state leak
  # between trials), the JSONL session under $out/session for telemetry.py, a
  # pinned GOCACHE so the coder's in-window `go build`/`go test` are not cold,
  # and stdin closed so `-p` runs oneshot instead of reading the pipe. The cap
  # is the external `timeout`, identical to every other agent.
  mkdir -p "$out/home" "$out/session"
  (
    cd "$tree" || exit 1
    HOME="$out/home" \
    ERG_CONFIG="$CONFIG_DIR/erg-pipeline-config.json" \
    ERG_SESSIONS="$out/session" \
    GOCACHE="${GOCACHE:-$HOME/.cache/go-build}" \
    timeout --signal=TERM --kill-after=60s "$max_time" \
      erg -p --shape lead \
        "$(cat "$prompt_file")" \
      < /dev/null > "$out/agent.out" 2> "$out/agent.err"
  )
}
