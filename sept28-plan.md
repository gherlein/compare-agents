# Sept 28 Plan — omp/pi/erg across cloud coding models, with a combined chart

**Audience:** a fresh agent with no prior context. This is a self-contained runbook to
execute a benchmark comparison and produce a chart. Read it top to bottom before acting.

---

## 0. Goal in one sentence

Run the **compare-agents** harness with three terminal coding agents — **omp, pi, erg** —
each driven by four **cloud** LLMs behind LiteLLM (**glm-5.3, kimi-k2.7-code,
deepseek-v4-pro, claude-sonnet**), on the frozen `pngdec` task, then score every run with
the frozen 32-case anchor suite and produce **one combined chart** comparing the models
(with the local 80B qwen as the baseline).

---

## 1. Where things are

- **Repo / working dir:** `/home/gherlein/compare-agents` (this is the harness; run all
  `make` commands from here).
- **Inference:** a **LiteLLM** proxy at `http://dgx1:4000/v1` fronting local Ollama (on
  dgx1 and dgx2) and cloud providers. It is the single endpoint every agent talks to. The
  harness never holds provider keys — LiteLLM does.
- **Findings context (optional read):** `exported-findings/harness-not-model.md` and
  `HARNESS.md` explain the harness, the failure modes, and why the *harness* (not the
  model) usually decides success. Not required to run, but useful.

---

## 2. How the harness works (mental model)

- **Task:** implement `pngdec`, a structural PNG-chunk decoder in Go, specified in
  `spec/REQUIREMENTS.md`, kicked off with `spec/PROMPT.txt`. Frozen, byte-identical for
  every agent.
- **Scorer:** `spec/anchor/` — a frozen 32-case Go suite that drives the produced binary as
  a subprocess (via `PNGDEC_BIN`) and checks JSON output, exit codes, and every rule. It
  lives **outside** the agent's workspace (agents never see it). `make anchor-selftest`
  proves it against `spec/reference/`.
- **A trial** (`harness/trial.sh`): fresh throwaway workspace containing only
  `REQUIREMENTS.md`, launch the agent non-interactively under an external `timeout` (clock
  runs only during the agent), then — clock stopped — `make build`, run the anchor suite,
  write `meta.json` + `telemetry.json` + archived tree.
- **Trials run strictly sequentially** (a global lock; the timing model assumes no
  concurrency). Do not parallelize.
- **Targets** = inference stacks. Selected with `TARGET=<name>`. Each is one file
  `config/targets/<name>.sh` (server URL, model alias, expected upstream/context, and the
  three server-introspection functions) plus per-agent configs in `config/<name>/`.
  Results and workspaces are namespaced by target (`results/<target>/`,
  `~/.cache/compare-agents/worktrees/<target>/`), so targets never clobber each other.
- **Agent set** is the env var `AGENTS` (default `omp hax kit pi erg`). Override it to
  subset: `AGENTS="omp pi erg"`. `harness/lib.sh` reads it; `run-all.sh` and
  `config-smoke.sh` honor it.

### Core commands (run from `/home/gherlein/compare-agents`)
```sh
make preflight    TARGET=<t>                 # verify server/model/context live + agents on PATH
make config-smoke TARGET=<t>                 # one routed tool-turn per agent; asserts routing
make run-all      TARGET=<t> TRIALS=<N>      # N rounds per agent (N=1 => one trial each)
make score        TARGET=<t>                 # -> results/<t>/scores.{json,md}
make compare      ARGS="<t1> <t2>"           # two targets side by side (compare.py)
# subset agents on any of the above:
AGENTS="omp pi erg" make run-all TARGET=<t> TRIALS=<N>
```
- `run-all` is **resumable/idempotent**: a trial with a valid `meta.json` is skipped, so
  re-running continues where it stopped. A *fresh* target starts clean.
- `run-all` re-runs `preflight` + `config-smoke` before the batch.

---

## 3. The targets to use (ALL VALIDATED 2026-09-28)

| TARGET | LiteLLM alias | Model | Cost /1M (in/out) | Notes |
|---|---|---|---|---|
| `glm53` | `glm-5.3` | Z.ai GLM-5.3 (flagship coder) | $1.40 / $4.40 (cached in $0.26) | cloud, Ollama Cloud |
| `kimi` | `kimi-k2.7-code` | Moonshot Kimi-K2.7-Code | $0.95 / $4.00 | cloud, Ollama Cloud |
| `deepseek` | `deepseek-v4-pro` → `openai/deepseek-v4-pro:0813` | DeepSeek-V4-Pro | $1.32 / $3.96 | cloud, Ollama Cloud |
| `claude` | `claude-sonnet` → `anthropic/claude-sonnet-5` | Claude Sonnet 5 | $2.00 / $10.00 | cloud, Anthropic. **temperature=1 only** (configs already set this) |
| `dgx` (baseline) | `local-qwen` | qwen3-coder-next 80B Q4 | free (local) | **already has N=10 data in `results/dgx/`** — use as the reference |

**All four cloud targets passed `preflight` + `config-smoke` for `omp pi erg` on
2026-09-28** — routing to `bench`, sampling accepted, and each **drives the tool loop**
(they are tool-calling coders). So you can skip re-setup; re-running config-smoke is a fine
cheap sanity check but not required.

**Do NOT use these targets:** `gpt` (gpt-oss) and `devstral` — in prior runs they
**collapsed to early-stop / no binary** (reasoning-first / wrong tool-call format).
`qwen480` — the model is **retired on Ollama Cloud (410 Gone)**; ignore it.

---

## 4. Prerequisites (all currently satisfied — verify, don't assume)

```sh
command -v erg omp pi        # all must be on PATH (also hax, kit, but we're not using them)
curl -s http://dgx1:4000/v1/models | jq -r '.data[].id'   # must list: glm-5.3, kimi-k2.7-code, deepseek-v4-pro, claude-sonnet
go version                   # Go toolchain (anchor suite is go 1.24)
make anchor-selftest         # must print: reference passes the suite (proves the scorer)
```
- **LiteLLM Prometheus `/metrics` must be enabled** (it is). Reason: `erg` (and `kit`)
  carry no per-turn provider stamp, so `telemetry.py` verifies their routing from the
  server-side request-counter delta. `omp`/`pi` verify from their own per-turn stamps.
  `config-smoke` fails loudly for `erg` if metrics are off. (`/metrics` 307-redirects to
  `/metrics/`; the target files already handle it.)
- **If a LiteLLM alias is edited, the proxy must be RELOADED/RESTARTED** on dgx1 to pick it
  up (config is read at startup; it does not hot-apply). All four aliases are already live.

---

## 5. Cost & safety — READ BEFORE LAUNCHING (this spends real money)

- Every trial resends growing context each turn, so **input tokens dominate**: ~2–6M input
  + ~30–40k output per trial (from the qwen runs). Rough per-model cost for `omp/pi/erg`:
  - **N=1** (3 trials): ~$10–25/model
  - **N=2** (6 trials): ~$20–50/model
  - All four models at N=2 ≈ **$70–190 total** (claude is the priciest; the Ollama-Cloud
    three are cheaper, and glm-5.3 cached input at $0.26/M can cut cost sharply if caching
    engages).
- **Confirm the intended N and model set with the user before spending.** Default proposal:
  **all four cloud models, `omp pi erg`, N=2**, charted against the local `dgx` baseline.
- **Driver-host memory:** this box has ~14 GB RAM and a background-shell **memory reaper**
  has killed long idle background runs before. **Run batches in the FOREGROUND**, or launch
  Claude Code with `CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1`. If you must background a
  long run, expect possible reaping; the run is resumable, so just re-invoke `run-all`.
- Trials are cloud calls; a wedged/long run can be stopped by killing the `run-all` +
  `trial.sh` + `timeout` + agent process tree and confirming the trial lock at
  `~/.cache/compare-agents/trial.lock` is free.

---

## 6. Execution steps

1. **Confirm scope with the user:** which models (default: glm53, kimi, deepseek, claude)
   and rounds per agent (default N=2). State the cost estimate (§5) and get a go.
2. **Sanity (cheap):** `make anchor-selftest`, and `curl http://dgx1:4000/v1/models` to
   confirm the four aliases are live.
3. **Run each model's batch** (sequential; foreground). For each TARGET in your set:
   ```sh
   AGENTS="omp pi erg" make run-all TARGET=<t> TRIALS=<N> 2>&1 | tee results/<t>/run.log
   ```
   Expect roughly tens of minutes per trial on the big cloud models. Watch for:
   - `void=true` telemetry (contamination — a mismatched provider/model): investigate, do
     not count.
   - early-stop / no-binary trials (agent quit before delivering) — a real result, record it.
4. **Score each:** `make score TARGET=<t>` → `results/<t>/scores.{json,md}`.
5. **Build the combined chart** (see §7).
6. **Report** the chart + honest caveats (N size, any voids, cost actually incurred).

---

## 7. Producing the combined chart

`make compare` only does **two** targets at a time (`compare.py ARGS="dgx glm53"`), and
`score.py`'s per-agent markdown summary table is **legacy (omp/hax only)** — do not rely on
it. Instead aggregate the per-agent medians from each target's `results/<t>/scores.json`
(`by_agent` object has, per agent: `n`, `voided`, `finished_rate`,
`completed_unassisted_rate`, and median/IQR dicts for `anchor_rate`, `wall_seconds`,
`time_to_finished_seconds`, `turns`, `tokens_input`, `tokens_output`).

Suggested chart = a table (or grouped bars) of **anchor_rate (median)**, **finished_rate**,
**wall_seconds (median)**, and **tokens_output (median)**, with rows = models
(dgx/glm53/kimi/deepseek/claude) × the three agents (omp/pi/erg). Example aggregation:

```sh
python3 - <<'PY'
import json, pathlib
targets = ["dgx","glm53","kimi","deepseek","claude"]   # dgx = local-qwen baseline (N=10)
agents  = ["omp","pi","erg"]
def med(x): return x.get("median") if isinstance(x,dict) else x
print(f"{'model':10} {'agent':4} {'n':>2} {'fin':>4} {'anchor':>6} {'wall_s':>7} {'out_tok':>8}")
for t in targets:
    p = pathlib.Path(f"results/{t}/scores.json")
    if not p.exists(): print(f"{t}: (no scores.json — not run)"); continue
    ba = json.loads(p.read_text())["by_agent"]
    for a in agents:
        m = ba.get(a);
        if not m: continue
        f=lambda v,d=2: (f"{v:.{d}f}" if isinstance(v,(int,float)) else "-")
        print(f"{t:10} {a:4} {m.get('n','?'):>2} {f(m.get('finished_rate')):>4} "
              f"{f(med(m.get('anchor_rate',{}))):>6} {f(med(m.get('wall_seconds',{})),0):>7} "
              f"{f(med(m.get('tokens_output',{})),0):>8}")
PY
```
If the user wants a visual, render those rows as a grouped bar chart (anchor_rate by
model, grouped by agent) — but confirm the destination first (a terminal table is usually
enough; a shareable chart could be an artifact).

---

## 8. How to read results / where they live

Per trial: `results/<t>/trials/<agent>-NN/`
- `meta.json` — `wall_seconds`, `agent_exit` (124 = hit time cap), `build_exit`,
  `test_exit`, `binary_present`, `server_delta` (LiteLLM token/request counters for this
  trial — usable for **actual cost accounting**: cost ≈ input×price_in + output×price_out).
- `telemetry.json` — `turns`, `tool_calls`, `tokens_*`, `compactions`,
  `turns_before_first_edit`, `void`/`void_reason`, `completed_unassisted`,
  `providers_seen`/`models_seen`.
- `anchor.json` — raw `go test -json` from the frozen suite (the correctness truth).
- `tree/` — the agent's produced workspace.

"finished" = completed unassisted AND anchor rate ≥ 0.8 (threshold in `score.py`).

---

## 9. Known gotchas (things that already bit us)

- **Alias edits need a LiteLLM reload** (see §4). New aliases won't appear in `/v1/models`
  until the proxy restarts.
- **Cloud model retirement:** upstreams change (qwen3-coder:480b was retired). If a target
  suddenly 410s, the model is gone — pick a current one from `ollama.com/search?c=cloud`.
- **`EXPECTED_MODEL_PATH` must equal the live `litellm_params.model`** (preflight asserts
  it). If it mismatches (e.g. a version suffix like deepseek's `:0813`), read
  `/model/info` and update the target file's `EXPECTED_MODEL_PATH`.
- **claude rejects all sampling except `temperature=1`** — `config/claude/*` already send
  only that. The Ollama-Cloud coders accept the full bench sampling.
- **Do not trust `score.py`'s per-agent summary** (legacy omp/hax); use `by_agent` in
  `scores.json` (§7).
- **erg specifics** (context, if relevant): erg's routing is verified server-side; erg has
  known failure modes (occasional early-stop / "false-pass" where its own tests pass but
  the binary is wrong) documented in `exported-findings/harness-not-model.md`.

---

## 10. State snapshot (as of 2026-09-28)

- Targets built & validated for `omp pi erg`: **glm53, kimi, deepseek, claude** (preflight
  + config-smoke green). `dgx` baseline has **N=10** existing data.
- No omp/pi/erg *batch* has been run yet on the four cloud targets — that is the remaining
  work.
- The user was deciding the run scope (which models + N) when this plan was written. Start
  at §6 step 1: confirm scope + cost, then execute.
