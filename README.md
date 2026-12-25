# compare-agents

Comparing five terminal **coding agents** on a single, pinned, local inference
stack — to see which reaches a finished, correct solution fastest, and why.

The five agents are [**hax**](https://github.com/gherlein/hax),
[**Pi**](https://github.com/earendil-works/pi),
[**oh-my-pi (omp)**](https://github.com/can1357/oh-my-pi),
[**kit**](https://github.com/mark3labs/kit), and
[**erg**](https://github.com/emergingrobotics/erg). They are held to the *same*
model, the *same* server, the *same* sampling, the *same* task, and the *same*
per-agent configuration, so the agent itself is the only variable.

---

## Executive summary

- **What this is.** A controlled benchmark: one frozen task (implement a PNG
  decoder to pass a frozen 32-case suite), one pinned inference server and
  model, and a wall-clock stopwatch that runs *only* while the agent works.
  Build, test, and scoring happen after the clock stops, so driver cost never
  pollutes the comparison. Full method in [VISION.md](VISION.md); how to run it
  in [HARNESS.md](HARNESS.md).

- **Same everything except the agent.** Every agent runs against the identical
  inference stack, identical sampling (temp 0.7, topP 0.8, topK 20), identical
  task/prompt/scoring/time-cap, and **identical skill provisioning** — one shared
  `SKILL.md` set (`config/skills/`) is mapped onto all five agents (all use the
  same skill format), seeded into each trial's `.agents/skills` and loaded through
  each agent's own skill mechanism. What is deliberately *not* normalized is each
  agent's own system prompt, tool set, and turn-loop — that bundle is precisely
  the thing being measured.

- **The agents split into clear camps on tool use** (this part is settled, from
  reading each agent's source):
  - **hax** — minimalist: 5 flat hand-rolled tools, native-only tool calling,
    everything else through `bash`. Tiny, instant-start C binary.
  - **Pi** — lean, self-extensible TypeScript upstream: 7 core tools + an
    extension API; native tool calling; no MCP or dialect layer out of the box.
  - **omp** — the maximalist fork of Pi: ~31 built-in tools (LSP, DAP debugger,
    browser, computer-use, web search…), MCP auto-inheritance, an approvals
    layer, and a per-model **dialect engine** that is the *only* one of the four
    that can drive tool calling on models that don't natively support it.
  - **kit** — lean flat native **Go** core (8 hand-schema'd tools) with the
    *widest attach surface* of the four: built-in MCP **plus** a Go-interpreter
    plugin runtime **plus** ACP, and the best subagent story. Reaches omp-grade
    capability by *attaching* tools rather than shipping them.
  - **erg** — minimalist native **Go** agent, newest to the bench: ~8 core tools
    (read/list/glob/grep/write/edit/bash + `ask`/`task`), native-only tool
    calling, no MCP, no plugin ABI, and no permission prompts. Shape-driven (one
    engine, named config bundles) and built to front its models through a LiteLLM
    proxy, with `task`-based subagents. Sits in the lean-native camp with hax and
    kit.

- **⚠️ Timing results are pending a re-run.** The architectural/tool-use
  findings below are solid, but the **wall-clock numbers are not yet valid**:
  the earlier batches predate correct configuration for **Pi and kit**. Both are
  now wired and validated live against the pinned server (kit's routing is fixed
  and it must be built from source; Pi is now a first-class adapter). Do not cite
  timing figures until a fresh 5-way batch is run (erg is newly added and awaits
  live validation too). See
  [Status: re-run required](#status-re-run-required).

---

## The five agents (downloads)

| Agent | Language | Get it | Install (typical) |
|---|---|---|---|
| **hax** | C (native binary) | <https://github.com/gherlein/hax> | build from source (`make`); tiny, no runtime deps |
| **Pi** | TypeScript | <https://github.com/earendil-works/pi> | `npm install -g @earendil-works/pi-coding-agent` **or** build the monorepo (`npm install && npm run build`) |
| **oh-my-pi (omp)** | Rust core + TypeScript | <https://github.com/can1357/oh-my-pi> | per repo (Bun/Rust toolchain) |
| **kit** | Go | <https://github.com/mark3labs/kit> | `go install github.com/mark3labs/kit/cmd/kit@latest` **or** build from a checkout (see note) |
| **erg** | Go (native binary) | <https://github.com/emergingrobotics/erg> | build from source (`make build` → `./bin/erg`) **or** `make install` (→ `~/bin/erg`) |

> **kit note:** the benchmark needs a kit build recent enough to support the
> `providers:` config section used by `config/kit-bench.yml` — older
> `kit version dev` binaries reject the custom `bench` provider. Build from a
> current checkout: `go build -o "$(go env GOPATH)/bin/kit" ./cmd/kit`.

---

## Findings: tool use (settled)

A fuller write-up lives in the companion doc *"hax vs. Pi vs. oh-my-pi vs. kit —
tool-calling capabilities."* The core of it:

**Tool inventory**

| | hax | Pi | omp | kit | erg |
|---|---|---|---|---|---|
| Built-in tools | **5** | **7** | **31** | **8** | **8** |
| Deep integrations (LSP/DAP/browser) | none | none | **yes, built-in** | none built-in (add via MCP/plugins) | none |
| How it grows | it doesn't | TS extensions | ships everything | **MCP + Go-interpreter plugins + ACP** | it doesn't (shapes reconfigure; `task` subagents) |

**Where each pairs off** (erg was added after this analysis; it slots into the
lean-native camp, closest to hax):

| Axis | Groups together | Odd one out |
|---|---|---|
| Core tool count (5–8) | hax, Pi, kit, erg | omp (31) |
| Flat hand-rolled schemas | hax, kit, erg | Pi, omp (rich typed) |
| **Native-only** tool-call format | hax, Pi, kit, erg | **omp** (has a dialect engine) |
| MCP built in | omp, kit | hax, Pi, erg |
| In-process code-plugin runtime | **kit** (yaegi) | none of the others |
| First-class subagents | omp, kit, erg (`task`) | hax, Pi |
| Default permission layer | omp only | hax, Pi, kit, erg (permissionless) |
| Native binary / instant start | hax (C), kit (Go), erg (Go) | Pi, omp (TS/Bun/Rust) |

**One-line positioning**

> **hax** strips tool calling to the metal; **Pi** keeps a small core you extend
> yourself; **omp** is Pi with everything turned on — more tools, more providers,
> and the only one that drives tool calling on models that don't natively support
> it; **kit** keeps hax's lean flat native core but reaches omp-grade capability
> by *attaching* tools (MCP + Go-interpreter plugins) rather than shipping them,
> and adds the best subagent story of the four; **erg** is a fifth take in the
> lean-native mold — a minimalist Go binary like hax, shape-driven and pointed at
> its models through a LiteLLM proxy, with no MCP or plugin surface but its own
> `task` subagents.

**Timing thesis (to be confirmed by the re-run).** Round-trips to the model — not
local exec speed — dominate wall-clock time. On simple, well-scoped edits, the
lean agents (hax, bare kit) tie or win: small prompt, instant start, `bash` is
the right tool. On big-codebase navigation, refactors, live debugging, or
browser/research work, omp's specialized tools compress many round-trips into
one; bare kit lags like hax unless the equivalent MCP/plugin tools are
pre-attached. This is architectural reasoning — the measured crossover is exactly
what the benchmark exists to establish, and depends heavily on the driving model.

---

## The inference stack

One model, one proxy, one box — pinned for every trial and re-verified live
before each batch. Every agent drives a single **LiteLLM** endpoint on host
`dgx`, which is the one control point (models, routing, usage); LiteLLM fronts
**Ollama** on the same box. So the agent stays the only variable.

| | |
|---|---|
| **Model** | `qwen3-coder-next`, **Q4_K_M** GGUF (~52 GB; 79.7B params), served by Ollama; reached through the LiteLLM alias **`local-qwen`** → `ollama_chat/qwen3-coder-next:q4_K_M` |
| **Inference server** | **LiteLLM** proxy (OpenAI-compatible, keyless in this deployment) fronting **Ollama** — both on host `dgx` |
| **Hardware** | **ASUS Ascent GX10** — NVIDIA **GB10**, 128 GB unified memory; Ubuntu 24.04 (arm64), CUDA 13.x, Docker |
| **Context window** | **262 144** (262K) tokens (Ollama `num_ctx`, reported by LiteLLM `/model/info`) |
| **Endpoint** | OpenAI-compatible; the harness reaches LiteLLM at `http://dgx:4000/v1`. Every agent's `bench` provider points here and requests `local-qwen` |
| **Sampling (pinned by the harness)** | temperature 0.7, topP 0.8, topK 20, repetition penalty 1.05 — passed verbatim through LiteLLM (kit cannot set repetition penalty; see HARNESS.md) |

> **Sampling caveat.** The sampling knobs pass through LiteLLM to Ollama
> verbatim; whether Ollama honors `repetition_penalty`/`top_k` byte-identically to
> another backend is a backend detail. Because all five agents send the *same*
> knobs, the comparison stays controlled regardless.

This project pins the model alias (`local-qwen`), its upstream
(`ollama_chat/qwen3-coder-next:q4_K_M`), and the 262144 context as controls in
`config/targets/dgx.sh` and fails `make preflight` if the live proxy ever
disagrees. (The earlier sglang stack on `dgx:8888` this replaced is described in
git history and the blog write-up.)

---

## Methodology in one screen

**Held identical across agents** (controls):

| Control | Mechanism |
|---|---|
| Server, model, context window | pinned in `harness/lib.sh`; verified live by `preflight.sh` |
| Sampling | `config/omp-bench.yml`, `extra_body` in `config/hax-config.json`, `config/pi-models.json`, `config/erg-config.json`, `config/kit-bench.yml` |
| Task, prompt, scoring suite | frozen in `spec/`; SHA-256 recorded per trial |
| Time cap | identical external `timeout` for every agent |
| Skills | one shared `SKILL.md` set (`config/skills/`) seeded into each trial's `.agents/skills` and loaded by every agent (hax/omp auto-discover it; kit/pi via `--skill`; erg via its shape) |
| Agent isolation | throwaway per-trial profile/roots so no cross-trial state leaks |

**Deliberately *not* normalized:** each agent's own system prompt, tools, and
turn-loop — the bundle under test.

**Contamination defense.** The upstream is Ollama on `dgx`, but the *driver* can
also have a local ollama, and omp was observed silently falling back to a local
daemon when its provider was misconfigured. So every model turn's provider/model
stamp is checked and any mismatched trial is voided. kit and erg carry no
per-turn stamp in their logs, but each is configured with a single no-fallback
provider (an unreachable proxy makes it hard-error, not reroute), so their
routing is verified **server-side** from LiteLLM's request counter instead
(LiteLLM's Prometheus `/metrics` must be enabled). Details in
[HARNESS.md](HARNESS.md).

---

## Status: re-run required

The tool-use findings above are settled. The whole stack was also **re-pointed
from sglang (`dgx:8888`) to LiteLLM→Ollama (`dgx:4000`, model `local-qwen`)**, so
all earlier live validations and every timing number predate the current stack
and must be regenerated. **erg** is newly added (`harness/agents/erg.sh` +
`parse_erg`, `config/<target>/erg-config.json`) and also needs live validation.
The **timing/route-decomposition numbers are not valid** until a fresh batch runs
on the LiteLLM stack:

- **kit** — routing is now fixed (custom `bench` provider via the `providers:`
  config section), and it must be run from a **source-built** binary, not the
  stale one that was previously on `PATH`.
- **Pi** — now a first-class adapter (`harness/agents/pi.sh` + `parse_pi`), with
  the bench provider defined in `config/pi-models.json`. Pi is the one agent that
  matches the **full** bench sampling including `repetition_penalty` (via
  `samplingParams`), and it stamps provider/model + per-turn usage in its session
  log, so its contamination check and token counts are native and directly
  comparable to omp/hax.
- **erg** — an OpenAI-compatible Go agent pointed at the LiteLLM proxy
  (`dgx:4000/v1`, keyless like hax) — its own docs assume LiteLLM in front of
  inference — matching the **full** bench sampling incl. `repetition_penalty` via
  `params`. Like kit it carries no per-turn provider stamp, so its routing and
  tokens are taken **server-side** from LiteLLM's request counter;
  turns/tool-calls/first-edit/compactions come from its JSONL log.
- **stack** — LiteLLM's Prometheus `/metrics` must be **enabled** on `dgx` for
  kit/erg routing verification (and kit's token counts) to work; `make
  config-smoke` fails loudly for them if it is off.
- All five must be run **with the same, corrected configuration** before any
  wall-clock comparison is published.

To regenerate once the adapters are in place:

```sh
make preflight        # verify the pinned server/model/context live
make config-smoke     # prove each agent routes to the pinned provider/model
make run-all TRIALS=10 # interleaved batch, all agents
make score            # results/scores.md
```

---

## Repository map

| Path | What |
|---|---|
| [README.md](README.md) | this summary |
| [HARNESS.md](HARNESS.md) | how to run the benchmark; adapter contract; contamination defense |
| [VISION.md](VISION.md) | problem statement and design rationale |
| `spec/` | frozen task, prompt, and the 32-case scoring suite |
| `config/` | frozen per-agent configuration (one file per agent) |
| `harness/` | the driver: `lib.sh`, `preflight.sh`, `config-smoke.sh`, `trial.sh`, `run-all.sh`, `telemetry.py`, `score.py`, and `agents/<name>.sh` adapters |
| `results/` | trial artifacts (gitignored, regenerated) |

*Built with AI in the loop. "Works for me" is the whole guarantee — check your
own biases, fork freely, and don't cite the timing numbers until the re-run.*

## Write-ups

I wrote about this on my blog:

- [Right, But It Wouldn't Stop: Turning Thinking Off in the Agent Loop](https://blog.herlein.com/post/compare-models-thinking-off/)
- [AI Agents are a Context Management Strategy in a Trenchcoat](https://blog.herlein.com/post/ai-agents-in-trenchcoats/)
