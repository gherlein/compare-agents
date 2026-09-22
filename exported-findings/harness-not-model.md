# Harness, Not Model: What Actually Determines Coding-Agent Success

**A reference for building coding harnesses, skills, and frameworks.**

> **Thesis:** On a controlled benchmark of five terminal coding agents driving the
> *same* local model on the *same* task, the failures that decided success were
> **~90% agent-scaffold (harness) problems and ~10% model problems.** A larger,
> less-quantized model did **not** fix them. The leverage is in the harness — the
> turn-loop, the tools, the verification, the stopping rules — not the model.

- **Date:** 2026-09-22
- **Source experiment:** `compare-agents` — five agents (**hax** C, **pi** TypeScript, **omp** Rust/TS, **kit** Go, **erg** Go) implementing a **PNG decoder in Go** to pass a **frozen 32-case anchor suite**, all driven through one LiteLLM→Ollama endpoint.
- **Primary model:** `qwen3-coder-next` (80B, `qwen3next` hybrid-MoE), Q4_K_M, 262144 context, local Ollama.
- **Also tested:** the same model at **Q8_0** (quantization A/B), plus **gpt-oss-120b** (cloud), **devstral** (local), **claude-sonnet-5** (cloud). Sample sizes: Q4 N=10/agent; Q8 N≈4–5/agent (partial); others smaller.

Read the first two sections for the actionable conclusions. The evidence that
backs them follows.

---

## 1. What the best harnesses have that these small agents lack

This is the heart of it. The mature, state-of-the-art coding harnesses
(**Claude Code**, **OpenHands**, **SWE-agent**, **Aider**, **Cursor/Windsurf**)
share a set of scaffold features that the small agents under test mostly lacked —
and every failure mode we observed maps onto a missing one.

### 1.1 A closed, environment-grounded verification loop
The single most important difference. Mature harnesses **do not trust the model's
self-report of "done."** The *harness* executes the real build and tests every
iteration and reacts to the result: on failure or missing deliverables it injects
the error back and **forces another turn**. Aider auto-runs tests and git-commits
per change; OpenHands executes in a sandbox and feeds output back as events;
Claude Code runs tools and keeps the loop alive until the work is verifiably
complete or the user intervenes. The small agents, by contrast, largely let the
*model* decide it was finished — and it frequently decided wrong (see §3).

### 1.2 A well-designed Agent-Computer Interface (ACI)
SWE-agent's headline result was that the **tools matter as much as the model**: a
file editor that shows line numbers, lints on save, and rejects malformed edits
moved SWE-bench scores more than swapping models did. Several agents here route
edits through raw `bash` heredocs — a weak ACI that invites malformed edits and
gives poor feedback. Good editors are *structured, validated, and feedback-rich.*

### 1.3 Planning and explicit progress/deliverable tracking
Mature harnesses decompose the task and track state — Claude Code's `TodoWrite`
plan, Aider's repo map, plan modes. This does two things the small agents needed:
it prevents **forgetting required artifacts** (the Makefile, the tests) and it
prevents **aimless looping** because the agent always knows what remains.

### 1.4 Reflection and independent review
Best practice separates the *implementer* from the *verifier*. A reviewer/critic
pass — or a dedicated review subagent (Claude Code subagents, "LLM-as-judge")
— reads the **spec and the code independently**, not the author's own tests. This
is the only thing that catches an agent that has convinced itself it is correct
(the "false-pass," §3.4). Self-verification against one's own understanding
cannot, by construction, catch one's own blind spot.

### 1.5 Graceful budgets, loop guards, and context management
- **Loop / no-progress detection** to break runaways (omp ships a `loopGuard`;
  Claude Code detects repetition).
- **Graceful finalization at budget** — commit best-effort and run tests, exit
  cleanly — rather than a hard error that throws away good work.
- **Context compaction** and **project memory** (`CLAUDE.md`, repo maps) so long
  tasks don't degrade.

### 1.6 Model–harness fit
The best harnesses pair with models trained for their tool-call format, and adapt
the format when needed (XML/JSON-in-text dialects for models weak at native
function-calling; omp's dialect engine). A capable model that doesn't emit
tool calls in the expected shape produces *nothing* (see gpt-oss and devstral,
§3.6).

> **Summary:** the winning harness is not the one with the best model — it is the
> one that **verifies against the environment, guides with a plan, reviews
> independently, terminates gracefully, and fits its model.**

---

## 2. Prioritized, concrete recommendations (highest ROI first)

Ordered by expected impact on the failures actually observed. Each cites the
evidence it addresses (§3).

### R1 — Add an environment-grounded "done" gate *(highest ROI)*
Before an agent may finish, the **harness** runs `make build && make test`. If
they fail, or the expected artifacts (`pngdec`, tests, a `Makefile` with
`build`/`test` targets) are missing, **reject the completion, inject the failure,
and force another turn.** Do not accept the model's self-declared "done."

- **Fixes:** kit's 3-turn stop with no Makefile (§3.2); erg-06's 2-turn stop
  (§3.3); pi-10's 8-turn broken exit (§3.3). In these cases a correct solution
  was often one nudge away — the agent simply stopped early and nobody checked.
- **Why it's #1:** early-stop-with-no-verification was the most common and most
  cheaply preventable failure across every agent and every weak model.

### R2 — Require a plan and a deliverables checklist
Force an explicit up-front plan and track the required deliverables (source +
tests + `Makefile` build/test targets) as state the agent must satisfy.

- **Fixes:** "forgot the Makefile" early-stops; reduces aimless turns by giving
  the agent a definition of "what remains."

### R3 — Add an independent reviewer pass against the requirements
A separate critic (subagent or dedicated pass) reads `REQUIREMENTS.md` and the
produced code and checks coverage **against the spec, not against the author's
own tests.**

- **Fixes:** the false-pass (§3.4) and the dropped-validation cases (§3.5) — the
  errors self-testing structurally cannot catch, because the tests encode the
  same misunderstanding as the code.

### R4 — Fix termination: graceful finalize + loop guards
- On hitting a turn/step budget, **finalize best-effort and exit 0** (commit, run
  tests) instead of a hard non-zero exit.
- Add **no-progress / repetition detection** to break runaways.
- **Fixes:** hax throwing away correct binaries at its ~100-turn cap (§3.1);
  pi's 679-turn runaway to the wall-clock cap (§3.3).

### R5 — Improve the edit/ACI tools and match models to the tool format
- Replace raw-`bash` editing with structured, validated edit tools that give
  feedback.
- Use tool-calling-native models; for reasoning-first models, parse reasoning
  separately and still require a tool-call turn, or adapt the tool-call format.
- **Fixes:** malformed-edit churn; gpt-oss/devstral producing nothing (§3.6).

### R6 — Don't reach for a bigger/less-quantized model to fix correctness
The Q8 A/B (§4) showed **no material correctness gain** over Q4. Spend the effort
on R1–R5, not on model size or quantization, for this class of error.

> **Meta-recommendation:** the benchmark itself (`compare-agents`) is the right
> instrument to *prove* each change. Add R1 to one agent, run N=10, and measure
> the finished-rate lift directly — the way SWE-bench leaders iterate. The harness
> is a variable you can measure, so measure it.

---

## 3. The evidence: failure modes observed

All figures below are from the controlled runs. The task, prompt, and 32-case
anchor suite were frozen and identical for every agent; the model, server, and
sampling were held constant. Anchor rate = fraction of the frozen suite the
produced binary passes. "Finished" = completed unassisted **and** anchor ≥ 0.8.

### 3.1 hax — correct code, but ungraceful termination (reliability, not correctness)
Over **10 rounds**, hax **finished only 4/10** — yet **all 10 hax binaries were
correct** (anchor ~0.98 median). The failures were termination, not code:

- 6/10 runs exited with code **1**; **5 of those 6 hit *exactly* 100 turns** — a
  compiled internal cap (no CLI flag exists to raise it).
- In at least one failure (`hax-06`) the agent's **own `make test` passed
  (`test_exit=0`)** and a correct binary existed, but it still **exited 1 at the
  100-turn cap** — good work, thrown away.
- hax's *wins* were 68–90 turns; it finished cleanly only when it converged below
  the cap.

> **Lesson:** a hard turn cap with a non-zero exit destroys correct work. Budgets
> must finalize gracefully (R4). Faster convergence via planning (R2) keeps runs
> under the cap.

### 3.2 kit — early-stop with no deliverables
`kit-01` ran only **3 turns**, wrote `main.go`, printed *"Now let me create the
test file:"*, and then **exited cleanly before writing the Makefile or tests.**
Result: `make build` → *"No rule to make target 'build'"*, no binary, anchor
7/32. Confirmed **not** a step-cap issue: `--max-steps 0` means *unlimited*.

> **Lesson:** the agent declared itself done mid-thought. An environment-grounded
> done-gate (R1) would have rejected it — the tests and Makefile were simply never
> written.

### 3.3 pi — bimodal: runaway or early-stop
- `pi-04`: **runaway — 679 turns, 5400 s (hit the 90-minute wall-clock cap),
  85M tokens.** (Its binary was actually correct; it just could not stop.)
- `pi-10`: **early-stop — 8 turns, no Makefile, broken, no binary.**
- The other 8/10 completed correctly.

> **Lesson:** needs both a loop/no-progress guard (for the runaway) and a done-gate
> (for the early-stop) — R1 and R4.

### 3.4 erg — the "false-pass" (spec-gaming via self-consistent tests)
The most instructive single failure. `erg-09` **completed with its own
`make test` passing (`test_exit=0`)** — but the binary **failed all 12
malformed-input anchor cases** (7/19 subtests; rejects nothing: bad CRC, missing
IEND, truncation, zero-byte, bad magic, non-first IHDR, …).

Crucially, erg **had followed the "write thorough tests" guidance extensively**:
its test file had **25 test functions and 122 mentions of
invalid/malformed/reject/error, with 19 explicit `valid=false` expectations** —
and they all passed. **Its tests encoded the same wrong interpretation of the spec
as its code.** A "test more/better" instruction cannot fix tests that are green
against a buggy implementation.

> **Lesson:** self-verification cannot catch the author's own blind spot. Only an
> **independent reviewer against the spec** (R3) or a **held-out oracle** (the
> anchor suite, CI, a reference impl) catches this.

### 3.5 Dropped validation edge cases (the 31/32 pattern)
erg typically scored 31/32 — dropping **one** malformed-input rejection per run,
**a different one each time** (`IENDWithNonZeroLength` one round;
`IHDRNotFirst` the next). Confirmed in source: the decoder simply lacked the one
check that run, and its own tests didn't exercise it.

> **Lesson:** the model implements *most* of a spec's rules but drops one
> stochastically. Structured requirement decomposition + a reflection/coverage
> pass (R2/R3) is the mitigation.

### 3.6 gpt-oss & devstral — capable models that don't drive the loop
Both collapsed to **near-total early-stop with no binaries** — gpt-oss produced no
working binary in ~17/19 completed trials; devstral failed all trials, agents
quitting in **3–8 seconds**. The cause was **not bad code** — it was that these
models don't emit tool calls in the agents' expected format (gpt-oss is
reasoning-first, putting work in `reasoning_content`; devstral is tuned for a
specific harness, OpenHands). By contrast, `qwen3-coder-next` and
`claude-sonnet-5` (tool-calling-native / hybrid) drove the loops fine.

> **Lesson:** raw capability ≠ "drives *this* harness." Model–harness fit (R5) is
> a prerequisite, not a nice-to-have.

### 3.7 Skills didn't prevent any of it
Every failing trial had the shared skills loaded (`go-review`,
`verify-before-done`, which explicitly say "validate inputs, fail loudly, run
build/test before finishing"). The failures happened *with the skills present*,
and erg-09 followed the testing advice thoroughly and still self-gamed.

> **Lesson:** **generic, advice-style skills have a demonstrated ceiling.** They
> restate good intentions the model already fails to execute. Leverage is in
> *mechanism* (the harness enforcing the loop) and *task-specific ground truth*,
> not in more prose telling the model to be careful.

---

## 4. The reframe, proven: model vs. harness

### 4.1 Correctness was already near the model's ceiling
Across the three reliable agents on Q4, anchor correctness sat at **~0.97–0.98
median** — the code was usually right. The differentiator between agents was
**reliability of finishing**, not correctness:

| Agent | Finished (N=10, Q4) | Completed cleanly | Anchor (median) |
|---|---|---|---|
| erg | 8/10 | **9/10** | ~0.97 |
| pi  | 8/10 | 8/10 | ~0.97 |
| hax | **4/10** | 4/10 | ~0.98 (binaries correct; termination failed) |

### 4.2 A less-quantized model did not help (Q4 vs Q8)
Same model, same task, same agents; only quantization changed (Q4_K_M vs Q8_0).
Anchor rate (median), Q4 (N=10) vs Q8 (N≈4–5):

| Agent | Q4 | Q8 | |
|---|---|---|---|
| omp | 1.00 | 0.81 | ↓ |
| erg | 0.97 | 0.91 | ↓ |
| hax | 0.98 | 0.98 | = |
| pi  | 0.97 | 0.98 | = |
| kit | 0.22 | 0.61 | ↑ (noise; kit is the broken agent, low N) |

**No consistent correctness gain — two agents got *worse*.** And Q8 **reproduced
the exact same failure modes** (hax exit-1 with a correct binary; kit early-stop
with no binary). The bottleneck is not model fidelity.

> An 84 GB Q8 model also cost ~1.7× the memory/latency of Q4 and initially
> destabilized a single 128 GB box until served under Ollama's elastic
> (mmap/offload) memory model rather than a static-allocation server — a
> deployment cost with no accuracy payoff for this task.

### 4.3 This matches the field
The same conclusion is the industry consensus: on **SWE-bench**, improvements to
the **agent scaffold / Agent-Computer Interface** moved scores more than model
swaps. The model is a component; the harness is the system.

---

## 5. Failure mode → SOTA practice (quick reference)

| Failure (this study) | SOTA mitigation | Recommendation |
|---|---|---|
| Early-stop, no artifacts (kit, erg-06, pi-10) | Environment-grounded completion gating; execute build/tests, reject "done" on failure | **R1** |
| Hard turn cap, ungraceful exit-1 (hax) | Generous/adaptive budgets; graceful finalize; planning to converge | **R2, R4** |
| Runaway loop (pi-04, 679 turns) | Loop/no-progress detection; progress tracking | **R4, R2** |
| Spec-gaming / false-pass (erg-09) | Independent reviewer vs. spec; spec-first tests; held-out oracle | **R3** |
| Dropped validation edge cases (31/32) | Requirement decomposition + coverage/reflection pass | **R2, R3** |
| No tool calls (gpt-oss, devstral) | Model–harness fit; format adaptation; reasoning handling | **R5** |
| Skills didn't help | Prefer enforced mechanism + ground truth over advice-style prose | **R1, R3** |

---

## 6. Caveats and provenance

- **Sample sizes:** Q4 is N=10/agent (solid); Q8 is N≈4–5/agent (partial, batch
  stopped by a driver-host memory reaper — a resource event, not a result).
  Directional Q8 conclusions are robust (no gain, same failure modes); exact Q8
  medians will firm up at full N=10.
- **One task, one task-family.** A single PNG-decoder task in Go with a frozen
  suite. The failure *modes* (early-stop, ungraceful termination, runaway,
  false-pass, dropped edges, no-tool-calls) are general; the exact rates are
  task-specific.
- **These are the small agents' behaviors**, not verdicts on the underlying
  models in other harnesses. The point is precisely that the *harness* changed the
  outcome while the model was held constant.
- **Skills were held identical** across agents (`config/skills/`), so skill
  availability was not a confound; §3.7 is about the *ceiling* of generic skills,
  not a difference between agents.
- Data lives under `results/<target>/` (`dgx` = Q4, `qwen8` = Q8, plus `gpt`,
  `devstral`, `claude`, `glm`); scored via `make score`, compared via
  `make compare`.

---

*Built with AI in the loop. "Works for me" is the guarantee — reproduce before
you cite, and treat the exact numbers as illustrative of the mechanisms, which are
the real finding.*
