# hax vs. Pi vs. oh-my-pi (omp) vs. kit — tool-calling capabilities

Four terminal coding agents, three bloodlines. **omp is a fork of Pi**, so those
two are a lean-upstream / maximized-fork pair. **hax** is an independent
minimalist in C. **kit** is an independent agent in Go from the authors of
`mcp-go` — and it lands in a genuinely different spot from all three: a *lean,
flat, native core like hax*, but *extensible like omp* — and it reaches that
extensibility through MCP and a runtime plugin interpreter rather than by
shipping dozens of built-in tools.
- **hax** — a single native **C** binary, deliberately tiny fixed tool set.
- **Pi** (`pi-mono`, `@earendil-works/pi-*`) — lean **TypeScript** upstream; small
  core + a self-extensible extension API.
- **oh-my-pi (omp)** — a **Rust-core + TypeScript** fork of Pi that massively
  expands the tool surface and makes tool calling model-adaptive.
- **kit** (`github.com/mark3labs/kit`) — a **Go** binary (~119 KLOC) built on
  Charm's `fantasy` LLM library. Small flat core (8 tools), but first-class
  **MCP** plus a **yaegi Go-interpreter plugin runtime**, in-process **subagents**,
  and an **ACP** server mode.

Where each fits, in one line: **hax** strips to the metal; **Pi** keeps a small
core you extend; **omp** turns everything on; **kit** keeps hax's lean flat core
but bolts on omp-grade extensibility through MCP + code plugins instead of
built-ins.

## 1. Tool inventory

| | hax | Pi (upstream) | oh-my-pi (fork) | kit |
|---|---|---|---|---|
| **Built-in tools** | **5**: `read`, `edit`, `write`, `bash`, `task_wait` | **7**: `read`, `write`, `edit`, `bash`, `grep`, `find`, `ls` | **31**: the Pi set + `glob`, `ast-grep`, `ast-edit`, `lsp`, `debug`, `browser`, `computer`, `web_search`, `task`, `todo`, `memory_edit`/`recall`/`retain`/`reflect`/`learn`, `generate_image`, `inspect_image`, `tts`, `github`, `eval`, `security_scan`, `checkpoint`/`rewind`, `ask`, `hub`, `manage_skill` | **8**: `bash`, `read`, `write`, `edit`, `grep`, `find`, `ls`, `subagent` (+ conditional `activate_skill` when a skill is present) |
| **Deep integrations** | none — everything via `bash` | none built-in — added via extensions | **LSP** (14 ops), **DAP debugger** (28 ops), headless **browser**, **computer** use | **none built-in** — like hax; but addable at runtime via MCP/extensions without shelling out |
| **How it grows** | it doesn't — compiled-in `TOOLS[]` (`agent_core.c:57`) | **extension system**: TS modules register LLM-callable tools, hooks, commands | ships everything built-in; `xd://` hides rarely-used tools; pin with `--tools` | **three runtime paths**: MCP servers (`internal/tools/mcp.go`), **yaegi `.go` plugins** (`kit -e file.go`, `internal/extensions/`), and the `pkg/kit` embedding SDK — no recompile |

The lineage shows in the names: omp's `read`/`write`/`edit`/`bash`/`grep` are the
Pi tools plus 24 more. **kit's core is almost exactly Pi's** — `bash`, `read`,
`write`, `edit`, `grep`, `find`, `ls` — plus one thing Pi lacks in-core and hax
lacks entirely: a first-class **`subagent`** tool.

The important divergence is *philosophy of growth*:

- **hax** rejects growth: a capability is "a CLI tool with a README," called
  through `bash`.
- **omp** grows by *shipping* — 31 built-ins so the model rarely needs `bash`.
- **Pi** grows by *you writing an extension*.
- **kit** grows by *attaching* — the model's default toolbox is deliberately as
  small and flat as hax's, but an operator can bolt on LSP, a browser, a database
  client, or anything else as an **MCP server** or a **yaegi plugin**, and those
  new tools become first-class LLM-callable tools with real schemas. It gets
  omp-style capability *without* omp's always-loaded 31-schema prompt.

So on raw core size kit sits next to Pi; on *extensibility ceiling* it sits next
to omp; on *default footprint* it sits next to hax. That straddle is kit's
signature.

## 2. Schema / tool-definition model

- **hax** hand-builds minimal JSON Schema (`tool_schema.c`): a param is
  `{name, type, item_type, description, required, minimum}`, types limited to
  `string / integer / boolean / array`. No nested objects, enums, or `oneOf`.
- **Pi** defines tools as TS factories (`createReadTool`, …) with full typed
  input/output and a `tool-definition-wrapper`. Rich schemas, modest count.
- **omp** inherits Pi's TS tool model, adds a Rust-backed executor layer, per-tool
  prompt files (`prompts/tools/*.md`), and structured `details` outputs.
- **kit** every tool is a Go value implementing `fantasy.AgentTool`:
  ```go
  type AgentTool interface {
      Info() ToolInfo
      Run(ctx context.Context, params ToolCall) (ToolResponse, error)
      ProviderOptions() ProviderOptions
      SetProviderOptions(opts ProviderOptions)
  }
  ```
  `ToolInfo` is `{Name, Description, Parameters map[string]any, Required []string,
  Parallel bool}` — and **`Parameters` is a flat map of JSON-Schema property
  objects, hand-written**, not a generated nested schema. `bash`
  (`internal/core/bash.go:100`) declares two flat properties (`command`,
  `timeout`); no `$ref`/`oneOf`/nesting. The richest core schema is `edit` (an
  array of edit objects); the only dynamic one is `activate_skill`, which builds
  an `enum` of discovered skill names at runtime
  (`internal/skilltool/skilltool.go`).

**This is the axis where kit and hax rhyme.** Both hand-roll deliberately flat,
minimal schemas — hax in C structs, kit in Go maps — and both keep the core
descriptions inline rather than in per-tool prompt files (omp's approach). kit
*can* reflect a full typed schema from a Go generic (`pkg/kit`'s `NewTool[TInput]`
→ `schema.Generate`), and MCP tools arrive with whatever schema their server
advertises, but kit's own built-ins choose the flat hand-written path on purpose
(`internal/core/tools.go` notes "no MCP layer, no serialization overhead").

## 3. The biggest divergence: tool-call *format* handling

- **hax** assumes the provider speaks **native structured tool calling**
  (OpenAI/Anthropic `tool_use` blocks). One code path, no fallback.

- **Pi** advertises tools through **provider-native API adapters** in `pi-ai`
  (anthropic-messages, openai-completions/responses, google-generative-ai,
  bedrock-converse-stream, mistral, pi-messages, …). Broad reach, but relies on
  each provider's **native** tool calling. No in-band dialect layer (0
  `dialect/` files).

- **omp** adds **`toolconv` — a per-model-family dialect engine**
  (`packages/ai/src/dialect/`): adapters for anthropic, deepseek, gemini, gemma,
  glm-4.5, harmony, hermes, kimi-k2, minimax, qwen3, a prompt-driven **`xml`**
  in-band format for models with `supportsTools: false`, and **`pi-native`**, a
  lossless transport. `tools.format: auto` picks per model. This drives tool
  calling on **~any** model, even non-tool-native ones.

- **kit** is **native structured tool calling only**, delegated to Charm's
  **`fantasy`** provider layer. There is no in-band/XML/ReAct dialect and no
  string-parsing of a model's tool syntax anywhere in `internal/agent/`. kit
  hands `fantasy` a `[]AgentTool` and one unified loop
  (`Agent.GenerateWithCallbacks`, `internal/agent/agent.go`) runs the
  provider-native tool cycle. Per-family differences that *do* exist —
  Anthropic cache-control markers, tool-choice, disabling parallel tool use — are
  handled underneath (`internal/agent/cache_control.go`,
  `internal/models/cache_options.go`), not by reformatting the call.

**On this axis kit groups with hax and Pi, not omp.** kit, hax, and Pi all bet
that the provider serializes tool calls natively; only omp can drive a model that
*can't*. kit's provider breadth comes from `fantasy` (anthropic, openai, google,
ollama, azure, bedrock, openrouter, vercel, and an OpenAI-compatible wire with
auto-routing), so it reaches many providers — but every one of them via their
native tool protocol. If you point kit at a non-tool-native model, kit has no
`toolconv`-style fallback; omp remains unique there.

## 4. Extensibility (MCP / plugins)

- **hax: none, by design.** No MCP, no plugin runtime (`docs/philosophy.md` → "No
  MCP"). Composition via subprocesses/CLIs.
- **Pi: extension API, no built-in MCP.** Self-extensible TS extensions are the
  growth path; MCP would be written as a bridge.
- **omp: MCP built in.** Auto-inherits MCP servers from existing `.claude`,
  `.cursor`, `.windsurf`, `.gemini`, `.codex`, `.cline`, `.github/copilot`,
  `.vscode` configs on first run, plus a `bash-interceptor` that steers the model
  toward better tools.
- **kit: MCP built in *and* a code-plugin runtime *and* ACP.** This is the widest
  extensibility surface of the four:
  - **MCP**, from the `mcp-go` authors themselves (`go.mod` pulls
    `github.com/mark3labs/mcp-go`): full client manager (`internal/tools/mcp.go`,
    ~46 KB) over **stdio, SSE, and streamable-HTTP**, with a connection pool,
    **OAuth** for remote servers, MCP **prompts** and **tasks**, and per-server
    `allowedTools`/`excludedTools` filtering. Configured in `.kit.yml`. Tools are
    namespaced `server__tool` and adapted to `fantasy.AgentTool`.
  - **yaegi plugins** — kit embeds `github.com/traefik/yaegi`, a Go interpreter,
    and runs **`.go` extension scripts at runtime** (`kit -e file.go`). The
    extension API (`internal/extensions/api.go`) exposes `RegisterTool`,
    `RegisterCommand`, `RegisterOption`, `RegisterShortcut`,
    `RegisterToolRenderer`, and a **40+-event hook system**. ~40 examples ship in
    `examples/extensions/`. **None of the other three has an in-process code
    interpreter for plugins.**
  - **ACP** — `kit acp` runs kit as an Agent Client Protocol server over
    stdio/JSON-RPC for editors (Zed/OpenCode-style).

Two nuances vs. omp: (1) kit does **not** auto-inherit `.claude`/`.cursor`/etc.
MCP configs the way omp does — it reads its own `.kit.yml`, so wiring is explicit.
(2) omp's `bash-interceptor` actively nudges the model off `bash` toward better
tools; kit has no such interceptor — its lean core means the model reaches for
`bash` freely unless you've attached better tools.

## 5. Permissions & safety around tool calls

- **hax: no per-command permission prompts, by design.** Leans on the Unix trust
  model / external sandboxing.
- **Pi: no built-in permission system** — runs with the launching user's
  permissions; containerize to restrict.
- **omp: adds an approvals system** tied to `tools.format`/settings, plus
  `security_scan` and `checkpoint`/`rewind` for reversibility.
- **kit: no default gating; opt-in via hooks.** `bash` runs with **full user
  permissions**. The only compiled-in guards are a regex banning a few shell
  builtins (`alias|source|set|kill|trap|…`, `internal/core/bash.go`) and
  timeouts (default 120 s, max 600 s). Real approval is a *policy you install*:
  the `OnToolCall` hook fires before a tool runs and can return
  `{Block: true, Reason: …}`, and the shipped `examples/extensions/
  permission-gate.go` demonstrates prompting the user and blocking `rm -rf`,
  `sudo`, `chmod 777`, `dd`, fork bombs. A separate `trust` package gates loading
  of *project-local skills* (a prompt-injection mitigation), not tool execution.

So **hax, Pi, and kit all ship without a default permission layer**; only omp has
one out of the box. kit is the most *configurable* of the three permissionless
ones — its hook system makes an approval gate a ~40-line extension rather than a
fork.

## 6. Background / async execution & subagents

- **hax**: background `bash` jobs are adopted into a `task_registry`; the model
  reclaims output via the dedicated **`task_wait`** tool. No subagents.
- **Pi**: has an **RPC mode** to spawn the agent as a subprocess, but **no
  first-class subagent/`task` tool** in the core set.
- **omp**: a full **`task`** tool for subagents/orchestration, plus `async`
  background jobs on `bash` (returns a job id).
- **kit**: **first-class in-process subagents**, arguably the richest of the four.
  The `subagent` core tool (`internal/core/subagent.go`) spawns an in-process kit
  instance with `task` (required) + optional `agent` (a **named preset**),
  `model`, `system_prompt`, `timeout_seconds` (default 300, max 1800), and a
  `session_id` to **resume** a prior subagent's accumulated context. Subagents
  receive all core tools **minus `subagent`** (no recursion). **Named agents**
  are reusable YAML presets (system prompt, model, tool allowlist, timeout).
  What kit lacks is a background-`bash` primitive: `bash` is **synchronous**
  (streamed, timeout-bounded) with no detached-job tool — so hax's `task_wait`
  and omp's async-`bash` job ids have no direct kit equivalent. kit's answer to
  parallelism is subagents, not backgrounded shell jobs; long-running background
  work is done from an extension goroutine that posts results back via
  `ctx.SendMessage`.

Positioning: on **subagents**, kit ≈ omp (both first-class) ≫ Pi ≈ hax (none). On
**background shell jobs**, hax and omp have a primitive kit lacks. kit uniquely
adds **resumable** subagents (`session_id`) and **named presets**.

## Bottom line

- **hax** — *minimalist, native-format tool calling.* 5 tools, flat hand-rolled
  schemas, no MCP, no dialects, no permissions. Bets `bash` + real CLIs cover
  everything. Tiny, auditable, instant-start native binary.
- **Pi** — *lean, self-extensible upstream.* 7 core tools + a real extension API,
  broad native-provider support. Small core, grow via extensions. No dialect
  engine, no MCP, no permissions out of the box.
- **omp** — *maximalist fork of Pi.* Pi's core + ~24 more built-ins,
  LSP/DAP/browser/computer, MCP auto-inheritance, an approvals/security layer,
  and — most distinctively — the `toolconv` dialect engine that makes tool
  calling work across nearly any model. Most capable and portable, at the cost of
  large complexity.
- **kit** — *lean flat core, maximal extensibility, native Go.* 8 hand-schema'd
  core tools (hax-like footprint, Pi-like membership) with native-only tool
  calling via `fantasy`, but the widest *attach* surface of the four: built-in
  MCP (stdio/SSE/HTTP + OAuth), a yaegi **Go-interpreter plugin runtime**, ACP
  server mode, and an embedding SDK. First-class **resumable subagents** and
  **named-agent presets**. Permissionless by default, but a hook system makes an
  approval gate trivial. No `toolconv`-style dialect layer, so — like hax and Pi
  — it needs a natively tool-calling model.

### One-line positioning
> **hax** strips tool calling to the metal; **Pi** keeps a small core you extend
> yourself; **omp** is Pi with everything turned on — more tools, more providers,
> and the only one that drives tool calling on models that don't natively support
> it; **kit** keeps hax's lean flat native core but reaches omp-grade capability
> by *attaching* tools (MCP + Go-interpreter plugins) rather than shipping them,
> and adds the best subagent story of the four.

### Where each pairs off

| Axis | Groups with | Odd one out |
|---|---|---|
| **Core tool count** (5–8) | hax, Pi, kit | omp (31) |
| **Flat hand-rolled schemas** | hax, kit | Pi, omp (rich typed + prompt files) |
| **Native-only tool-call format** | hax, Pi, kit | omp (has `toolconv` dialects) |
| **MCP built in** | omp, kit | hax, Pi (none) |
| **Code-plugin runtime** | kit (yaegi) | hax, Pi, omp — none has an in-process interpreter |
| **First-class subagents** | omp, kit | hax, Pi (none) |
| **Background shell jobs** | hax (`task_wait`), omp (async ids) | Pi, kit (none) |
| **Default permission layer** | omp only | hax, Pi, kit (permissionless, kit gates via hooks) |
| **Native binary / instant start** | hax (C), kit (Go) | Pi, omp (TS/Bun/Rust stack) |

---

## Timing analysis: how kit's tool model affects wall-clock time

Short answer: **kit's default timing profile looks like hax's** — lean prompt,
instant native start, semantic work funneled through `bash` + model reasoning —
**but kit has an escape hatch hax doesn't: pre-attached MCP/plugin tools that buy
omp-style round-trip compression, and a `subagent` tool for parallel fan-out.**
This section reasons about wall-clock time architecturally; it is not a benchmark.

### The currency that matters: model round-trips, not local exec speed

Every tool call is one model inference round-trip — emit call, wait, reason about
the result. That round-trip (model latency + tokens in/out) dominates wall-clock.
The local difference between hax shelling to `rg` and omp's native `grep` is
milliseconds — noise. So the real question is **how many round-trips a task takes
and how many tokens per round-trip.** Tool design moves those two numbers.

### Where kit (like hax) spends extra round-trips

Out of the box kit has no LSP, no DAP debugger, no browser, no web-search tool —
same as hax. So on the same task types, kit pays the same bash-reasoning tax:

| Task type | hax / **kit (default)** | omp (specialized) |
|---|---|---|
| **Cross-file rename / refactor** | grep name → read to disambiguate → edit each → re-check. Many turns. | `lsp` rename: one semantically-correct call. |
| **"Where is X used?"** | grep → false positives → read to confirm. | `lsp` references: exact, one call. |
| **Structural edit** | read + manual edits file by file. | `ast-grep`/`ast-edit`: one structural pass. |
| **Debugging a runtime bug** | add prints → rebuild → run → read → repeat. | `debug` (DAP): breakpoint + inspect. |
| **Web / GUI verification** | script headless browser via bash — fragile. | `browser`/`computer`: direct. |
| **Research** | needs a search CLI + key + parse. | `web_search`: one call with citations. |

The mechanism is identical to hax: each `bash` call the model rebuilds flags and
quoting; noisy `rg` output costs input tokens and disambiguation reads; a
mis-quoted command burns an error turn plus a recovery turn.

### kit's two escape hatches hax lacks

1. **Attach the specialized tool.** Because kit has first-class MCP and a plugin
   runtime, an operator who *knows* the workload can pre-wire an LSP MCP server, a
   browser MCP server, or a `web_search` plugin. Those arrive as schema-validated,
   semantically-precise tools — the exact round-trip compression that is omp's
   whole value proposition — **without** loading omp's 31-schema prompt on every
   turn. kit only pays for the tools you attach.
2. **Fan out with `subagent`.** Independent subtasks that hax must do serially
   (only background `bash` via `task_wait`) can be dispatched to parallel kit
   subagents, and resumed later via `session_id`. On decomposable work this cuts
   the critical-path round-trip count the way omp's `task` tool does.

So kit's crossover point is *movable*: bare kit ≈ hax; MCP-extended kit ≈ omp on
the extended dimension, at a fraction of the always-on prompt cost.

### Where kit (and hax, and lean Pi) win

The fixed cost kit avoids by default is omp's:

- **Bigger prompt every turn** — 31 tool schemas (+ MCP + per-tool guidance)
  inflate input tokens on *every* request, used or not. kit's 8 flat schemas are
  tiny, close to hax's 5. (Each MCP/plugin tool you attach to kit adds its own
  schema to the prompt — so kit's leanness is a dial, not a fixed win.)
- **Tool-selection overhead** — with 8 options the model rarely dithers; with 31
  it occasionally picks wrong.
- **Startup** — kit is a **native Go binary** that starts near-instantly, like
  hax's C binary and unlike omp's Bun/Rust stack. For many short one-shot
  invocations that compounds. (kit does connect MCP servers at startup, but
  asynchronously — `WaitForMCPTools` — so a no-MCP run starts cold-fast.)

For **small, well-scoped work** — "edit this function, run `make`, fix the failing
test" where the location is known — kit, like hax, is often *just as fast or
snappier*: lean prompt, instant start, and `bash` genuinely is the right tool.

### Bottom line on timing

- **Bare kit takes longer on complex, exploratory, semantic, or debugging-heavy
  work**, for the same reason hax does: everything funnels through the model
  reasoning over raw `bash` output — more round-trips, more tokens, more variance.
- **omp's built-in specialized tools buy round-trip compression by default**;
  **kit buys the same thing only if you pre-attach the equivalent MCP/plugin**,
  and its `subagent` tool buys parallel fan-out hax can't.
- **The crossover point is task complexity *and* how the operator provisioned
  kit.** Simple/local edits: kit's leanness wins or ties. Big-codebase
  navigation, refactors, live debugging, browser/GUI, research: bare kit lags like
  hax; MCP-extended kit closes the gap without paying omp's per-turn schema tax.

Two caveats carry over: this is architectural reasoning, not measured data — the
real crossover depends heavily on the **model** driving each agent (a stronger
model reconstructs `bash` invocations more reliably, shrinking the penalty for
hax and bare kit alike) and on whether the **CLIs / MCP servers each agent leans
on are installed and wired**. Display verbosity is not latency: round-trips and
tokens are what cost time.
