# compare-agents

Comparing four terminal **coding agents** on a single, pinned, local inference
stack — to see which reaches a finished, correct solution fastest, and why.

The four agents are [**hax**](https://github.com/gherlein/hax),
[**Pi**](https://github.com/earendil-works/pi),
[**oh-my-pi (omp)**](https://github.com/can1357/oh-my-pi), and
[**kit**](https://github.com/mark3labs/kit). They are held to the *same* model,
the *same* server, the *same* sampling, the *same* task, and the *same*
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
  task/prompt/scoring/time-cap, and **identical per-agent configuration and skill
  provisioning** (the same skill set is mapped onto each agent with the
  `skills-mapper`/`sm` tool). What is deliberately *not* normalized is each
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

- **⚠️ Timing results are pending a re-run.** The architectural/tool-use
  findings below are solid, but the **wall-clock numbers are not yet valid**:
  the earlier batches predate correct configuration for **Pi and kit**. Both are
  now wired and validated live against the pinned server (kit's routing is fixed
  and it must be built from source; Pi is now a first-class adapter). Do not cite
  timing figures until a fresh 4-way batch is run. See
  [Status: re-run required](#status-re-run-required).

---

## The four agents (downloads)

| Agent | Language | Get it | Install (typical) |
|---|---|---|---|
| **hax** | C (native binary) | <https://github.com/gherlein/hax> | build from source (`make`); tiny, no runtime deps |
| **Pi** | TypeScript | <https://github.com/earendil-works/pi> | `npm install -g @earendil-works/pi-coding-agent` **or** build the monorepo (`npm install && npm run build`) |
| **oh-my-pi (omp)** | Rust core + TypeScript | <https://github.com/can1357/oh-my-pi> | per repo (Bun/Rust toolchain) |
| **kit** | Go | <https://github.com/mark3labs/kit> | `go install github.com/mark3labs/kit/cmd/kit@latest` **or** build from a checkout (see note) |

> **kit note:** the benchmark needs a kit build recent enough to support the
> `providers:` config section used by `config/kit-bench.yml` — older
> `kit version dev` binaries reject the custom `bench` provider. Build from a
> current checkout: `go build -o "$(go env GOPATH)/bin/kit" ./cmd/kit`.

---

## Findings: tool use (settled)

A fuller write-up lives in the companion doc *"hax vs. Pi vs. oh-my-pi vs. kit —
tool-calling capabilities."* The core of it:

**Tool inventory**

| | hax | Pi | omp | kit |
|---|---|---|---|---|
| Built-in tools | **5** | **7** | **31** | **8** |
| Deep integrations (LSP/DAP/browser) | none | none | **yes, built-in** | none built-in (add via MCP/plugins) |
| How it grows | it doesn't | TS extensions | ships everything | **MCP + Go-interpreter plugins + ACP** |

**Where each pairs off**

| Axis | Groups together | Odd one out |
|---|---|---|
| Core tool count (5–8) | hax, Pi, kit | omp (31) |
| Flat hand-rolled schemas | hax, kit | Pi, omp (rich typed) |
| **Native-only** tool-call format | hax, Pi, kit | **omp** (has a dialect engine) |
| MCP built in | omp, kit | hax, Pi |
| In-process code-plugin runtime | **kit** (yaegi) | none of the others |
| First-class subagents | omp, kit | hax, Pi |
| Default permission layer | omp only | hax, Pi, kit (permissionless) |
| Native binary / instant start | hax (C), kit (Go) | Pi, omp (TS/Bun/Rust) |

**One-line positioning**

> **hax** strips tool calling to the metal; **Pi** keeps a small core you extend
> yourself; **omp** is Pi with everything turned on — more tools, more providers,
> and the only one that drives tool calling on models that don't natively support
> it; **kit** keeps hax's lean flat native core but reaches omp-grade capability
> by *attaching* tools (MCP + Go-interpreter plugins) rather than shipping them,
> and adds the best subagent story of the four.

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

One model, one server, one box — pinned for every trial and re-verified live
before each batch. Full write-up:
[blog.herlein.com — Qwen3.8-27B on the GX10](https://blog.herlein.com/post/qwen38-27b-gx10-setup/).

| | |
|---|---|
| **Model** | Qwen3.8-27B, **NVFP4** quantization (~19 GB weights; `RadixArk/Qwen3.8-27B-NVFP4`) |
| **Inference server** | **SGLang**, with DFlash2 speculative decoding (8 draft tokens), `flashinfer` attention + chunked prefill, `kv-cache-dtype fp8_e4m3`, `mem-fraction-static 0.90`, 16 concurrent requests |
| **Hardware** | **ASUS Ascent GX10** — NVIDIA **GB10**, 128 GB unified memory; Ubuntu 24.04 (arm64), CUDA 13.x, Docker |
| **Context window** | native **262 144** (262K) tokens |
| **Endpoint** | OpenAI-compatible `…/v1` (also `/v1/messages`, `/v1/responses`); in this harness the server is reached at `http://dgx:8888` |
| **Sampling (pinned by the harness)** | temperature 0.7, topP 0.8, topK 20, repetition penalty 1.05 |

The blog covers the full container/boot recipe (first boot 10–20 min for weights
+ kernel compilation; warm restarts 2–3 min). This project imports the model id,
weights path, and 262144 context as controls in `harness/lib.sh` and fails
`make preflight` if the live server ever disagrees.

---

## Methodology in one screen

**Held identical across agents** (controls):

| Control | Mechanism |
|---|---|
| Server, model, context window | pinned in `harness/lib.sh`; verified live by `preflight.sh` |
| Sampling | `config/omp-bench.yml`, `extra_body` in `config/hax-config.json`, `config/kit-bench.yml` |
| Task, prompt, scoring suite | frozen in `spec/`; SHA-256 recorded per trial |
| Time cap | identical external `timeout` for every agent |
| Per-agent config / skills | the same skill set provisioned onto every agent (via `skills-mapper`/`sm`) |
| Agent isolation | throwaway per-trial profile/roots so no cross-trial state leaks |

**Deliberately *not* normalized:** each agent's own system prompt, tools, and
turn-loop — the bundle under test.

**Contamination defense.** The driver runs a local ollama, and omp was observed
silently falling back to it when its provider was misconfigured. So every model
turn's provider/model stamp is checked and any mismatched trial is voided. kit's
headless log carries no per-turn stamp, but kit is configured with a single
no-fallback provider (an unreachable server makes it hard-error, not reroute), so
its routing is verified **server-side** from the SGLang request counter instead.
Details in [HARNESS.md](HARNESS.md).

---

## Status: re-run required

The tool-use findings above are settled. All four agents are now wired and each
has been validated live against `dgx:8888` (routes to the pinned provider/model
and its session parses correctly). The **timing/route-decomposition numbers are
still not valid** and must be regenerated, because the earlier batches predate
correct configuration for Pi and kit:

- **kit** — routing is now fixed (custom `bench` provider via the `providers:`
  config section), and it must be run from a **source-built** binary, not the
  stale one that was previously on `PATH`.
- **Pi** — now a first-class adapter (`harness/agents/pi.sh` + `parse_pi`), with
  the bench provider defined in `config/pi-models.json`. Pi is the one agent that
  matches the **full** bench sampling including `repetition_penalty` (via
  `samplingParams`), and it stamps provider/model + per-turn usage in its session
  log, so its contamination check and token counts are native and directly
  comparable to omp/hax.
- All four must be run **with the same, corrected configuration** before any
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
