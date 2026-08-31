# compare-agents — harness operations

Operational guide for running the benchmark. For the executive summary, the
tool-use findings, agent download links, and the inference-stack description,
see [README.md](README.md).

A benchmark harness that compares coding agents -- currently
[omp](https://github.com/can1357/oh-my-pi), hax, and
[kit](https://github.com/mark3labs/kit) -- on a fixed inference stack,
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

- The pinned inference server reachable at `http://dgx:8888` (sglang serving
  `qwen3.8-27b-sglang`, weights `RadixArk/Qwen3.8-27B-NVFP4`, 262144 context)
- `omp`, `hax`, `kit`, and `pi` on PATH (versions are recorded per trial). kit
  must be a build **recent enough to support the `providers:` config section**
  used by `config/kit-bench.yml` -- older `kit version dev` binaries reject the
  `bench` provider ("unsupported provider: bench"). Build from source if unsure:
  `go build -o "$(go env GOPATH)/bin/kit" ./cmd/kit` from the kit checkout. pi is
  `@earendil-works/pi-coding-agent`: `npm install -g @earendil-works/pi-coding-agent`,
  or build the monorepo (`npm install && npm run build`) and put its
  `dist/bundle/cli.js` on PATH as `pi`.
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
above is unchanged. The other target, `local`, points the whole harness at this
host's Lemonade server (llama.cpp, OpenAI-compatible) at `localhost:13305`
serving `Qwen3.8-27B-GGUF`.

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
`local` target deliberately breaks that: it is a different backend (llama.cpp vs
sglang) and a different quantization (GGUF Q4_K_XL vs NVFP4). A dgx-vs-local
comparison measures this host's *whole stack* against dgx's, not the same model
on two boxes. Within a single target the agent is still the only variable, so
per-target results remain clean; only the cross-target delta carries the caveat.
One sampling knob also differs by stack: Lemonade (llama.cpp) may not honor
`repetition_penalty`/`top_k` identically to sglang.

## How a trial works

```mermaid
sequenceDiagram
    participant D as Driver (harness)
    participant A as Agent under test
    participant S as dgx:8888 (sglang)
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
| Server, model, context window | `harness/lib.sh` pins; `preflight.sh` verifies live values |
| Sampling (temp 0.7, topP 0.8, topK 20, repetition penalty 1.05) | `config/omp-bench.yml`, `extra_body` in `config/hax-config.json`, `config/pi-models.json` (`samplingParams`, matches all four incl. repetition penalty), `config/kit-bench.yml` (kit cannot set repetition penalty -- see Configuration notes) |
| Task and prompt | `spec/REQUIREMENTS.md`, `spec/PROMPT.txt`; SHA-256 recorded per trial |
| Scoring | `spec/anchor/` frozen suite, never in the agent's workspace |
| Time cap | identical external `timeout` for every agent (`MAX_TIME`, default 90m) |
| Agent isolation | omp: throwaway `--profile` per trial; hax: per-trial `XDG_*` roots; kit: per-trial `HOME`/`XDG_CONFIG_HOME` roots; pi: per-trial `HOME`/`PI_CODING_AGENT_DIR` |
| Cross-trial state | omp memory/learning features disabled in `omp-bench.yml`; hax, kit, and pi state dirs are per-trial (fresh `HOME`; pi also runs `--offline` so no catalog fetch) |
| Stream idle timeout | 900s on omp and hax (kit and pi use their own defaults) |

What is deliberately NOT normalized: each agent's own system prompt, tools,
and turn-loop behavior. That bundle is the thing being measured.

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
in `harness/score.py`. The task, scorer, and metrics stay untouched.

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
`baseUrl: http://dgx:8888/v1`, a dummy `apiKey` so the keyless server's model is
selectable, and `compat.supportsDeveloperRole/ReasoningEffort: false` as pi's
docs recommend for SGLang), with the pinned model enumerated inline (pi does not
auto-list `/v1/models` for an unknown provider). Sampling is pinned in
`samplingParams`, which pi merges verbatim into every request body -- so pi is
the one agent that matches **all** of the bench sampling, `repetition_penalty`
included. pi selects it with `--model bench/qwen3.8-27b-sglang`, which stamps
`provider: bench` / `model: qwen3.8-27b-sglang` and per-turn `usage` on every
assistant turn in its session log, so `parse_pi` reads real per-turn tokens and
the standard per-turn contamination stamps (no server-counter fallback, unlike
kit). The one schema quirk `parse_pi` handles: pi records tool calls as
`toolCall` content blocks inside the assistant message, not as omp's separate
`tool_execution_start` records.

`config/kit-bench.yml` (comments inline) pins kit's routing and sampling.
kit stamps the provider/model halves of its `-m provider/model` string onto
every session record, so the model is spelled `bench/qwen3.8-27b-sglang` to
satisfy the same contamination assertion the other agents face. `bench` is not
in kit's embedded model DB, so kit synthesizes it from `provider-url` +
`provider-wire: openai-compat` (the plain OpenAI chat protocol sglang serves).
Two honest caveats, both documented in the file:

- **Sampling parity is imperfect.** kit has no `repetition_penalty` knob and no
  `extra_body` passthrough, so the bench's `repetition_penalty=1.05` -- which
  omp and hax both pin -- cannot be matched for kit; it runs at kit's default
  (none). temperature/top-p/top-k are matched exactly.
- **kit's token figures come from a different source.** kit does not persist
  per-turn token usage in its session JSONL, so `telemetry.py`'s `parse_kit`
  takes kit's token counts from the server-side sglang counter delta that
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
  unreachable server makes kit hard-error, not reroute. So `parse_kit` verifies
  kit's routing **server-side**: if the pinned sglang request counter advanced
  by at least one request per completed turn during the trial, the pinned
  server demonstrably served every turn and the pinned provider/model are
  attributed to each turn (`routing_verified_via: "sglang-request-counter"` in
  `telemetry.json`). Absent that evidence the trial voids exactly like unproven
  routing. `config-smoke.sh` snapshots the same counter around each smoke run so
  kit's routing is proven there too. (If a future kit build stamps provider/
  model in its headless log, `parse_kit` reads those directly and reports
  `routing_verified_via: "session-stamps"` with no code change.)

The kit adapter runs `kit --config config/kit-bench.yml --quiet --no-skills
--no-extensions --no-prompt-templates --max-steps 0 "<prompt>"` with a
per-trial `HOME`/`XDG_CONFIG_HOME` (kit derives its `~/.kit/sessions` session
dir from `HOME`), mirroring the skill/rule/plugin normalization omp gets.
