# compare-agents — harness operations

Operational guide for running the benchmark. For the executive summary, the
tool-use findings, agent download links, and the inference-stack description,
see [README.md](README.md).

A benchmark harness that compares coding agents -- currently
[omp](https://github.com/can1357/oh-my-pi), hax,
[kit](https://github.com/mark3labs/kit), [pi](https://github.com/earendil-works/pi),
and [erg](https://github.com/emergingrobotics/erg) -- on a fixed inference stack,
measuring wall-clock time to a finished, correct solution.

Disclaimer: This works for me -- that's the entire guarantee. Built with AI in
the loop, so check your own biases before you love it or hate it on principle.
Use at your own risk, fork freely, and don't @ me when it explodes. (But do
drop me a note if it helps -- pay it forward.)

## The problem being solved

[compare-gx10-to-G1a-coding](https://github.com/gherlein/compare-gx10-to-G1a-coding)
held the coding agent constant and varied the inference server. This project
is its mirror image: one pinned server and model, and the agent is the only
variable. The question: which agent reaches a finished solution fastest, and
why? See [VISION.md](VISION.md) for the full design rationale.

The task, prompt, and 32-case anchor suite are imported byte-identical from
the prior project, so results remain comparable to its Layer B data.

## Prerequisites

- The pinned inference stack reachable at `http://dgx:4000` (a **LiteLLM** proxy
  serving the alias `local-qwen` → `ollama_chat/qwen3-coder-next:q4_K_M`, 262144
  context, keyless) fronting **Ollama** on `dgx`. For kit/erg routing verification
  (and kit's tokens), LiteLLM's Prometheus `/metrics` must be **enabled** on the
  proxy; `make config-smoke` fails loudly for kit/erg if it is off.
- `omp`, `hax`, `kit`, `pi`, and `erg` on PATH (versions are recorded per trial). kit
  must be a build **recent enough to support the `providers:` config section**
  used by `config/kit-bench.yml` -- older `kit version dev` binaries reject the
  `bench` provider ("unsupported provider: bench"). Build from source if unsure:
  `go build -o "$(go env GOPATH)/bin/kit" ./cmd/kit` from the kit checkout. pi is
  `@earendil-works/pi-coding-agent`: `npm install -g @earendil-works/pi-coding-agent`,
  or build the monorepo (`npm install && npm run build`) and put its
  `dist/bundle/cli.js` on PATH as `pi`. erg is
  [erg](https://github.com/emergingrobotics/erg): build from source
  (`make build`) and put `./bin/erg` on PATH, or `make install` (defaults to
  `~/bin/erg`).
- Go toolchain, Node.js (>=22 for pi), `python3`, `jq`, `rsync`, `curl`
- `make preflight` verifies all of it before any trial runs

## Quick start

```sh
make preflight        # verify every experimental control
make config-smoke     # prove each agent routes to the pinned provider/model
make anchor-selftest  # prove the frozen suite passes the reference pngdec
make trial AGENT=hax N=0    # one shakedown trial (N=0 is never scored)
make run-all TRIALS=10      # the real batch: 10 trials per agent, interleaved
make score            # scores.json / scores.md in results/
```

Batches are resumable: a trial with a valid `meta.json` is skipped on re-run,
so an interrupted `make run-all` continues where it stopped.

## Targets

`TARGET` selects the inference stack; it defaults to `dgx`, so every command
above is unchanged. `dgx` is LiteLLM→Ollama on host dgx serving `local-qwen`
(qwen3-coder-next). Two more targets exist:

- **`gpt`** — the **same LiteLLM proxy** (`dgx:4000`) but the alias
  `gpt-oss-120b-cloud` → `openai/gpt-oss:120b` on **Ollama Cloud**. Fully parallel
  to `dgx`: `config/gpt/*`, `results/gpt/`, own worktrees. gpt-oss is a
  **reasoning** model, and it is **external/metered** (trials hit ollama.com and
  may be billed). Its context window is pinned to 131072 (LiteLLM does not report
  one for the cloud model).
- **`claude`** — same LiteLLM proxy, alias `claude-sonnet` →
  `anthropic/claude-sonnet-5` (Anthropic's cloud API). Parallel: `config/claude/*`,
  `results/claude/`. **PAID** (~$2/1M input, ~$10/1M output) — a full batch can
  cost real money; budget before running. 1M context (verified live via
  `max_input_tokens`). **Sampling: temperature=1 ONLY** — claude-sonnet-5 rejects
  temperature≠1, top_p, top_k and repetition_penalty, so `config/claude/*` send
  only `temperature: 1`; the bench's 0.7/top_p/top_k/repetition_penalty are
  impossible for this model. Recommended: enable `drop_params: true` on the proxy
  as a safety net for any agent that emits a default sampling param claude rejects.
- **`devstral`** — same proxy, alias `devstral` → `ollama_chat/devstral:latest`,
  **local Ollama on dgx** (free, full bench sampling, like qwen). Context pinned
  131072. `config/devstral/*`, `results/devstral/`.
- **`glm`** — same proxy, alias `glm-4.5-air` → `ollama_chat/glm-4.5-air:q4_K_M`,
  **local Ollama on dgx** (Zhipu GLM-4.5-Air, 110.5B glm4moe; free, full bench
  sampling). 131072 context (live). GLM-4.5 is a hybrid **reasoning** model
  (emits `reasoning_content` alongside a real `content`). `config/glm/*`,
  `results/glm/`.
- **`local`** — this host's Lemonade server (llama.cpp, OpenAI-compatible) at
  `localhost:13305` serving `Qwen3.8-27B-GGUF`.

```sh
# gpt-oss-120b via Ollama Cloud (external/metered):
make preflight TARGET=gpt
make config-smoke TARGET=gpt        # confirm all five parse the reasoning model
make run-all TRIALS=10 TARGET=gpt
make score TARGET=gpt

# subset an agent set on any target:
AGENTS="hax pi erg" make run-all TARGET=gpt TRIALS=10
```

```sh
make preflight TARGET=local
make trial AGENT=hax N=0 TARGET=local
make run-all TRIALS=10 TARGET=local
make score TARGET=local
make compare                       # dgx vs local, headline metrics side by side
```

Each target is defined by one file, `config/targets/<target>.sh`, which sets the
server constants (`SERVER_URL`, `MODEL`, `EXPECTED_MODEL_PATH`,
`EXPECTED_CONTEXT_LENGTH`, `PROVIDER_ID`, `CONFIG_DIR`) and the three
server-introspection functions the harness calls (`server_model_info`,
`server_running_reqs`, `server_counters`) -- so `preflight.sh` and `trial.sh`
carry no stack-specific shapes. Per-agent configs live under `config/<target>/`.
Results and agent workspaces are namespaced by target
(`results/<target>/`, `~/.cache/compare-agents/worktrees/<target>/`), so dgx and
local runs coexist and neither clobbers the other.

**Comparing across targets is NOT a controlled peer comparison.** The whole
premise of "What is held constant" below is one pinned server and model. The
`local` target deliberately breaks that: it is a different stack and model
(this host's Lemonade/llama.cpp serving `Qwen3.8-27B-GGUF` Q4_K_XL) than `dgx`
(LiteLLM→Ollama serving `qwen3-coder-next` Q4_K_M). A dgx-vs-local comparison
measures this host's *whole stack* against dgx's, not the same model on two
boxes. Within a single target the agent is still the only variable, so
per-target results remain clean; only the cross-target delta carries the caveat.
Sampling honoring also differs by stack: neither Lemonade (llama.cpp) nor Ollama
(behind LiteLLM on dgx) is guaranteed to honor `repetition_penalty`/`top_k`
identically. Within a target all five agents send the same knobs, so each
target's comparison stays controlled regardless.

## How a trial works

```mermaid
sequenceDiagram
    participant D as Driver (harness)
    participant A as Agent under test
    participant S as dgx:4000 (LiteLLM→Ollama)
    participant K as Anchor scorer

    D->>D: fresh workspace with frozen REQUIREMENTS.md
    D->>A: launch non-interactive, external timeout (clock starts)
    loop agent turns
        A->>S: inference requests
        A->>A: edit / build / test in workspace
    end
    A->>D: self-terminates or is killed at the cap (clock stops)
    D->>D: make build / make test in the workspace
    D->>K: run frozen 32-case suite against the produced binary
    D->>D: meta.json + telemetry.json + archived tree
```

The clock covers only the agent's run. Build, test, and scoring happen after
it stops, so driver-side cost never pollutes the comparison.

## What is held constant

| Control | Mechanism |
|---|---|
| Server (LiteLLM→Ollama on dgx), model alias, context window | `config/targets/dgx.sh` pins; `preflight.sh` verifies live values |
| Sampling (temp 0.7, topP 0.8, topK 20, repetition penalty 1.05) | `config/omp-bench.yml`, `extra_body` in `config/hax-config.json`, `config/pi-models.json` (`samplingParams`, matches all four incl. repetition penalty), `config/erg-config.json` (`params`, matches all four incl. repetition penalty), `config/kit-bench.yml` (kit cannot set repetition penalty -- see Configuration notes) |
| Task and prompt | `spec/REQUIREMENTS.md`, `spec/PROMPT.txt`; SHA-256 recorded per trial |
| Skills | one shared `SKILL.md` set (`config/skills/`) seeded into each trial's `.agents/skills` and loaded by every agent -- see "Skill provisioning" below |
| Scoring | `spec/anchor/` frozen suite, never in the agent's workspace |
| Time cap | identical external `timeout` for every agent (`MAX_TIME`, default 90m) |
| Agent isolation | omp: throwaway `--profile` per trial; hax: per-trial `XDG_*` roots; kit: per-trial `HOME`/`XDG_CONFIG_HOME` roots; pi: per-trial `HOME`/`PI_CODING_AGENT_DIR`; erg: per-trial `HOME`/`ERG_SESSIONS` with a frozen `ERG_CONFIG` |
| Cross-trial state | omp memory/learning features disabled in `omp-bench.yml`; hax, kit, pi, and erg state dirs are per-trial (fresh `HOME`; pi also runs `--offline` so no catalog fetch; erg has no catalog/network beyond inference and runs with `auto_instructions` off) |
| Stream idle timeout | 900s on omp and hax (kit and pi use their own defaults) |

What is deliberately NOT normalized: each agent's own system prompt, tools,
and turn-loop behavior. That bundle is the thing being measured.

## Skill provisioning

Skills are held constant: **one shared set is presented to every agent**, so
skill availability is not a confound. All five agents use the same skill format
-- a `<name>/SKILL.md` directory with `name:`/`description:` YAML frontmatter --
so a single canonical set maps onto all of them.

- **Canonical set:** `config/skills/<name>/SKILL.md` (target-independent; edit or
  extend it there). `harness/lib.sh`'s `seed_skills` copies it into each trial's
  `$TREE/.agents/skills` before the agent runs (from `trial.sh` and
  `config-smoke.sh`), after the requirements commit so the skill files are not in
  the agent's git baseline.
- **How each agent loads it** (each keeps its *own* loading behavior -- eager
  inline vs. lazy catalog -- which is part of the bundle under test; only the
  available set is normalized):
  - **hax** -- auto-discovers `$cwd/.agents/skills` (no flag; `--bare` is NOT
    passed). Its global XDG skills dir is the empty per-trial root.
  - **omp** -- `omp-bench.yml` enables only the project-level `agents` skill
    provider (`.agents/skills`) and **disables every user-level source**, so it
    sees exactly the seeded set and never scans the operator's `~/.claude/skills`
    (omp isolates by `--profile`, not a fresh `HOME`, so this matters).
  - **kit** -- each seeded skill dir is passed with a repeatable `--skill`
    (kit's own auto-discovery scans `.kit/skills`, not `.agents/skills`).
  - **pi** -- each seeded skill dir is passed with a repeatable `--skill`
    (fresh `HOME`, so pi's own user skill dirs are empty).
  - **erg** -- its `coder` shape lists `.agents/skills/*` (resolved against its
    cwd), eager-loaded into the system prompt.
- **Verified live** against the LiteLLM→Ollama stack: asked to name the skills in
  its prompt, each of **all five agents** (hax, omp, kit, pi, erg) answered
  exactly `go-review, verify-before-done`.

## Known stack requirements

The LiteLLM→Ollama stack on `dgx` needs one proxy-side setting for a clean batch:

- **Prometheus `/metrics` enabled** (already on): kit and erg verify routing, and
  kit sources tokens, from the request/token counters `config/targets/dgx.sh`
  reads. Without it `config-smoke` fails loudly for kit/erg.

(A second incompatibility is handled config-side, no proxy change needed: pi
otherwise sends OpenAI's `store` parameter, which `ollama_chat` rejects with
`400 UnsupportedParamsError`; `config/pi-models.json` sets
`compat.supportsStore: false` so pi never sends it. The alternative --
`litellm_settings: drop_params: true` on the proxy -- would also work.)

## Contamination detection

The driver runs a local ollama daemon, and shakedown proved omp silently falls
back to it when its configured provider fails -- the trial would score the
wrong model with nothing in the code revealing it. Defenses, in order:

1. `make config-smoke` runs a one-tool prompt through each agent's real
   adapter path and asserts the session records stamp exactly the pinned
   provider and model. `run-all` does this before every batch.
2. `harness/telemetry.py` checks the provider and model stamped on every
   model turn of every trial and voids the trial on any mismatch. Voided
   trials are reported in the Excluded table, never reattributed.

## Metrics

`make score` writes `results/scores.json` and `results/scores.md`:

- **time_to_finished_seconds** (primary): wall seconds for trials that
  completed unassisted AND whose binary passes >= 80% of the anchor suite
  (`--threshold` to change)
- **finished_rate / completed_unassisted_rate**: reliability, reported
  separately from correctness
- **anchor_rate**: frozen-suite pass fraction, finished or not
- **turns, tool_calls, tokens, turns_before_first_edit, compactions**: the
  route decomposition explaining where the time went
- **cross-matrix and catch rate**: whether a binary survives suites it was
  not written against, and whether a trial's own suite catches anything

## Project structure

```
VISION.md            problem statement and methodology
spec/REQUIREMENTS.md frozen task (imported verbatim from the prior project)
spec/PROMPT.txt      frozen kickoff prompt (identical for both agents)
spec/anchor/         immutable 32-case scoring suite
spec/reference/      reference implementation validating the anchor suite
config/              frozen agent configuration (see comments in each file)
harness/lib.sh       pinned constants: server, model, provider id
harness/agents/      one adapter per agent (contract in agents/omp.sh)
harness/trial.sh     one trial: workspace, run, build, score, archive
harness/preflight.sh verify controls against the live server
harness/config-smoke.sh  prove routing before burning trial time
harness/run-all.sh   interleaved batch runner
harness/telemetry.py session-log extraction and contamination voiding
harness/score.py     anchor + cross-matrix + time-to-finished report
results/             trial artifacts (gitignored, regenerated)
```

Agent workspaces live outside the repo at `~/.cache/compare-agents/worktrees`
(override with `WORKTREES_ROOT`): the repo sits on NFS, and the agents build
and test inside their workspace during the timed window, where NFS latency
would pollute the primary metric. Each trial's workspace is archived into
`results/trials/<id>/tree/` after the clock stops.

## Adding an agent

Write `harness/agents/<name>.sh` implementing `agent_version` and `agent_run`
(contract documented in `harness/agents/omp.sh`), add a parser to
`harness/telemetry.py` mapping the agent's session log onto the shared
telemetry shape, add the name to `AGENTS` in `harness/lib.sh` and to `AGENTS`
in `harness/score.py` (and `harness/compare.py`), and wire the new agent to load
the shared skill set from `$TREE/.agents/skills` (see "Skill provisioning") so
skill availability stays constant. The task, scorer, and metrics stay untouched.

## Configuration notes

`config/hax-config.json` cannot carry comments, so its intent is recorded
here: it pins the `bench` provider to the server URL, pins the model and a
262144 `context_limit`, disables the models.dev catalog fetch (no network
beyond the inference server), sets `http.idle_timeout` to 15m to match omp's
900s stream pins, and pins sampling through `extra_body` to the same values
as `config/omp-bench.yml`.

`config/pi-models.json` is pure JSON (pi's models file is `JSON.parse`d, so no
comments), and its intent is recorded here. pi is the lean upstream omp forked,
but its CLI has **none** of omp's `--config` / `--profile` / `--cwd` /
`--auto-approve` flags: a custom provider is defined in a `models.json` under the
agent dir, not passed on the command line. So `harness/agents/pi.sh` seeds this
file into a per-trial `PI_CODING_AGENT_DIR` (mirroring how the omp adapter seeds
`models.yml`). It declares the `bench` provider (`api: openai-completions`,
`baseUrl: http://dgx:4000/v1`, a dummy `apiKey` so the keyless LiteLLM proxy's
model is selectable, and `compat.supportsDeveloperRole/ReasoningEffort: false` as
pi's docs recommend for a plain OpenAI-compatible endpoint, plus
`compat.supportsStore: false` so pi does not send OpenAI's `store` param that
Ollama-via-LiteLLM rejects), with the pinned
model enumerated inline (pi does not auto-list `/v1/models` for an unknown
provider). Sampling is pinned in `samplingParams`, which pi merges verbatim into
every request body -- so pi is the one agent that matches **all** of the bench
sampling, `repetition_penalty` included. pi selects it with `--model
bench/local-qwen`, which stamps `provider: bench` / `model: local-qwen` and
per-turn `usage` on every
assistant turn in its session log, so `parse_pi` reads real per-turn tokens and
the standard per-turn contamination stamps (no server-counter fallback, unlike
kit). The one schema quirk `parse_pi` handles: pi records tool calls as
`toolCall` content blocks inside the assistant message, not as omp's separate
`tool_execution_start` records.

`config/kit-bench.yml` (comments inline) pins kit's routing and sampling.
kit stamps the provider/model halves of its `-m provider/model` string onto
every session record, so the model is spelled `bench/local-qwen` to
satisfy the same contamination assertion the other agents face. `bench` is not
in kit's embedded model DB, so kit synthesizes it from `provider-url` +
`provider-wire: openai-compat` (the plain OpenAI chat protocol LiteLLM serves).
Two honest caveats, both documented in the file:

- **Sampling parity is imperfect.** kit has no `repetition_penalty` knob and no
  `extra_body` passthrough, so the bench's `repetition_penalty=1.05` -- which
  omp and hax both pin -- cannot be matched for kit; it runs at kit's default
  (none). temperature/top-p/top-k are matched exactly.
- **kit's token figures come from a different source.** kit does not persist
  per-turn token usage in its session JSONL, so `telemetry.py`'s `parse_kit`
  takes kit's token counts from the server-side LiteLLM counter delta that
  `trial.sh` already records in `meta.json` (attributable per trial because
  trials run sequentially). Those are server-side tokens (include cache and
  retries), so kit's token column is indicative rather than strictly comparable
  to omp/hax's model-reported tokens. turns, tool calls, first-edit turn, and
  compactions are read from kit's session log and are directly comparable.

- **kit's contamination check is verified server-side, not from per-turn
  stamps.** omp and hax stamp the provider and model on every model turn in
  their session log; `telemetry.py` voids a trial if any turn shows a provider
  or model other than the pinned one. **kit's headless (`kit -p`) session log
  carries no such stamp** -- verified live: it persists neither message-level
  provider/model nor a `model_change`/`system_prompt` entry. But kit is
  configured with a **single provider and no fallback**, so the specific hazard
  the stamp check defends against -- an agent silently answering from a
  different model (omp did this from a local ollama) -- cannot happen: an
  unreachable proxy makes kit hard-error, not reroute. So `parse_kit` verifies
  kit's routing **server-side**: if the pinned LiteLLM request counter advanced
  by at least one request per completed turn during the trial, the pinned
  proxy demonstrably served every turn and the pinned provider/model are
  attributed to each turn (`routing_verified_via: "server-request-counter"` in
  `telemetry.json`). Absent that evidence the trial voids exactly like unproven
  routing. `config-smoke.sh` snapshots the same counter around each smoke run so
  kit's routing is proven there too. (If a future kit build stamps provider/
  model in its headless log, `parse_kit` reads those directly and reports
  `routing_verified_via: "session-stamps"` with no code change.)

The kit adapter runs `kit --config config/kit-bench.yml --quiet --no-skills
--no-extensions --no-prompt-templates --max-steps 0 "<prompt>"` with a
per-trial `HOME`/`XDG_CONFIG_HOME` (kit derives its `~/.kit/sessions` session
dir from `HOME`), mirroring the skill/rule/plugin normalization omp gets.

`config/erg-config.json` is pure JSON (erg's config is `json.Unmarshal`d, no
comments), so its intent is recorded here. erg's docs assume exactly this
deployment -- a LiteLLM proxy in front of inference -- so the bench uses `type:
openai` aimed at LiteLLM's `http://dgx:4000/v1`, **keyless** (LiteLLM needs no
auth here, exactly like hax). The `bench` provider pins the model alias
(`local-qwen`) and carries the full bench sampling in `params`, which erg merges
verbatim into every request body -- so, like pi, erg matches **all four**
sampling knobs, `repetition_penalty` included. `compact_at` is set to 209715
(80% of the pinned 262144 context): erg *can* auto-tune compaction from LiteLLM's
`/model/info` probe (LiteLLM reports `num_ctx` for `local-qwen`), but the
explicit value pins it deterministically to the same threshold the context
control implies, independent of detection.
`auto_instructions` is off (erg's analog of omp `--no-rules`: no `AGENTS.md`
walk), and the `coder` shape enables the plain coding toolset
(read/list/glob/grep/write/edit/bash) with no `task` subagents or `ask` human
gate. What is deliberately left at erg's own defaults is its system prompt and
turn-loop -- the bundle under test. The adapter (`harness/agents/erg.sh`) runs
`erg -p --provider bench --model <model> "<prompt>"` with a per-trial `HOME`, a
frozen `ERG_CONFIG`, and `ERG_SESSIONS` pointed at `$out/session` where
`parse_erg` reads the JSONL.

Two honest caveats for erg, both mirroring kit:

- **Routing is verified server-side, not from per-turn stamps.** erg's session
  log (`agent.Item` records) carries no provider/model field -- only the header
  names the model -- so, exactly as for kit, `telemetry.py` cannot read a
  per-turn stamp. This matters because erg's *built-in* `local` provider defaults
  to `127.0.0.1:11434` -- an ollama on the *driver* (not the dgx one behind
  LiteLLM), and the same fallback hazard omp hit. The bench defends the same way
  kit does: erg is pinned to a single provider with no fallback and an explicit
  `--provider`/`--model`, so an unreachable proxy makes it hard-error rather than
  reroute, and `parse_erg` proves routing from the LiteLLM request-counter delta
  (`routing_verified_via: "server-request-counter"`; at least one request per
  completed turn). `config-smoke.sh` snapshots the same counter so erg's routing
  is proven there too.
- **erg's token figures come from the server counter.** erg *does* record
  per-turn usage, but only on text-bearing turns (a tool-only turn logs none), so
  the log sum is incomplete. Like kit, `parse_erg` therefore takes tokens from
  the LiteLLM counter delta in `meta.json` -- complete and per-trial attributable
  (trials run sequentially), but server-side (includes cache/retries), so
  indicative rather than strictly comparable to omp/hax/pi's model-reported
  tokens. turns, tool calls, first-edit turn, and compactions come from erg's
  session log and are directly comparable.
