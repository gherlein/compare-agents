# Finding: hax reaches a finished solution 1.8x faster than omp

**Status:** complete and self-contained. Scored 2026-08-26 against
`requirements_sha256 = 8f96ba01f2efc1a30d67dd8c89a69cbad9cc7b557b6f10b49cb75f3764ab9e01`.
Any change to `spec/REQUIREMENTS.md` creates a new task ID and these trials do
not carry over to it.

**Scope:** omp vs hax only. The kit and pi trials in `results/trials/` are NOT
part of this finding and are not scorable; see [Why kit and pi are
excluded](#why-kit-and-pi-are-excluded).

## Headline

On the frozen `pngdec` task, with the agent as the only free variable:

- **hax reaches a finished solution 1.82x faster than omp** (median 45.7 min vs
  83.4 min, exact Mann-Whitney p=0.00033).
- **Correctness is a tie, at the anchor ceiling.** Both agents finished 100% of
  trials with a median anchor score of 32/32. This is a ceiling effect, not a
  demonstration of equal correctness.
- **The time difference is entirely context volume, not generation.** omp sends
  2.38x more prefill per request and makes 1.80x as many requests. Tokens
  generated per request are statistically indistinguishable (p=0.81).

This confirms the leaner-agent hypothesis stated in `VISION.md` before the data
was collected: *"a leaner agent may finish faster on the clock: smaller system
prompt and leaner tool results mean less prefill per turn, and prefill cost
compounds across dozens of turns on a local server."*

## Trials

17 trials, all on driver `helios`, cap 150m, 2026-08-24.

| | omp | hax |
|---|---|---|
| version | `omp/18.0.3` | `hax v0.3.0-20-gcd9396d` |
| trials | 9 (`omp-01`..`omp-09`) | 8 (`hax-01`..`hax-08`) |
| voided | 0 | 0 |
| completed unassisted | **9/9** | **8/8** |
| finished (completed AND anchor >= 0.80) | **9/9** | **8/8** |

Every control recorded in trial metadata is identical across all 17: driver
(`helios`), cap (`150m`), model (`qwen3.8-27b-sglang`), weights
(`RadixArk/Qwen3.8-27B-NVFP4`), server (`http://dgx:8888`),
`requirements_sha256`, and `prompt_sha256`. Exactly one agent version per arm.

Launch order alternated as `VISION.md` requires, so server-side drift
distributes evenly rather than biasing one arm:

```
omp hax hax omp omp hax hax omp omp hax hax omp omp hax hax omp omp
```

## Primary metric: time to finished solution

| metric | omp (n=9) | hax (n=8) | ratio | exact MWU p |
|---|---|---|---|---|
| **time to finished, median** | **83.4 min** | **45.7 min** | **1.82x** | **0.00033** |
| IQR | 64.1-92.1 min | 44.9-49.9 min | | |
| min / max | 59.2 / 110.9 min | 39.2 / 61.7 min | | |

The distributions overlap at a single point: hax's slowest trial (`hax-07`,
61.7 min) against omp's fastest (`omp-01`, 59.2 min). Every other omp trial is
slower than every hax trial.

p-values are exact two-sided Mann-Whitney U by full enumeration of all
`C(17,9) = 24310` rank assignments. No normality assumption; appropriate at
this n.

## Correctness: tied, and the instrument is saturated

| | omp | hax |
|---|---|---|
| anchor median | 1.000 (32/32) | 1.000 (32/32) |
| anchor mean | 0.9931 | 0.9961 |
| worst single trial | 31/32 | 31/32 |
| build exit / test exit | 0 / 0, all trials | 0 / 0, all trials |

14 of 17 binaries score a perfect 32/32; the other three score 31/32. The
frozen 32-case anchor suite cannot discriminate these two agents on this task.

**Read this as a limitation of the task, not as proof the agents are equally
correct.** If correctness is the axis you need to separate, `pngdec` is too
easy and the spec needs harder cases.

## Mechanism: prefill volume, not generation

Token figures are the sglang server's own counters (`server_delta` in each
trial's `meta.json`), captured before and after each trial. This is the same
instrument for both agents. See
[Do not use `tokens_total`](#do-not-use-tokens_total-across-agents).

| metric | omp | hax | ratio | exact MWU p |
|---|---|---|---|---|
| prompt tokens | 1,095,525 | 288,696 | 3.79x | 0.00156 |
| generation tokens | 128,243 | 74,336 | 1.73x | 0.00058 |
| prompt + generation | 1,232,603 | 380,758 | 3.24x | 0.00058 |
| server requests | 36 | 20 | 1.80x | 0.01452 |
| **prompt tokens / request** | **34,235** | **14,414** | **2.38x** | **0.00016** |
| **generation tokens / request** | **4,284** | **3,670** | **1.17x** | **0.81 (n.s.)** |

Medians. The decomposition is consistent: 1.80x requests x 2.38x prefill per
request ~= the 3.79x prompt-token ratio.

The two per-request rows carry the finding:

- **Generation per request does not differ** (p=0.81). The model does the same
  amount of work per call for both agents. That is expected -- same model, same
  server, same sampling -- and it confirms the measurement is sound.
- **Prefill per request differs 2.38x** (p=0.00016, the strongest effect in the
  dataset). This is the agent bundle: system prompt size, tool-result
  verbosity, and how much conversation is resent per turn.

Prefix caching does not rescue omp. Both agents run high cache-hit rates
(omp 92-98%, hax 90-95%), so omp's larger context is mostly cached -- and it is
still 1.82x slower on the clock. The volume itself is the cost.

Secondary signals in the same direction:

- **Turns:** omp median 34, hax 20 (1.70x, p=0.014).
- **Turns before first edit:** omp 4-6, hax 1-2. omp spends materially longer
  orienting before it writes code.
- **Compactions:** omp triggered context compaction in 4 of 9 trials
  (`omp-04`..`omp-07`); hax never did, in any trial. Consistent with omp
  carrying far more context per turn.

## Per-trial data

| trial | min | anchor | turns | 1st edit | prompt tok | gen tok | reqs | compactions |
|---|---|---|---|---|---|---|---|---|
| omp-01 | 59.2 | 32/32 | 56 | 6 | 2,357,256 | 90,073 | 57 | 0 |
| omp-02 | 69.6 | 32/32 | 56 | 4 | 2,746,958 | 99,262 | 56 | 0 |
| omp-03 | 67.3 | 32/32 | 23 | 6 | 757,539 | 104,563 | 24 | 0 |
| omp-04 | 84.8 | 32/32 | 27 | 4 | 885,000 | 134,868 | 28 | 1 |
| omp-05 | 96.2 | 32/32 | 34 | 6 | 1,039,767 | 150,208 | 36 | 1 |
| omp-06 | 88.1 | 32/32 | 31 | 4 | 1,095,525 | 137,078 | 32 | 1 |
| omp-07 | 61.0 | 32/32 | 14 | 3 | 411,512 | 95,633 | 15 | 1 |
| omp-08 | 110.9 | 31/32 | 35 | 6 | 1,331,905 | 164,937 | 37 | 0 |
| omp-09 | 83.4 | 31/32 | 48 | 4 | 2,561,916 | 128,243 | 49 | 0 |
| hax-01 | 46.4 | 32/32 | 21 | 2 | 563,489 | 75,870 | 21 | 0 |
| hax-02 | 44.9 | 32/32 | 33 | 1 | 923,445 | 72,520 | 33 | 0 |
| hax-03 | 45.0 | 32/32 | 19 | 2 | 213,096 | 72,744 | 19 | 0 |
| hax-04 | 50.2 | 32/32 | 22 | 2 | 321,727 | 81,983 | 22 | 0 |
| hax-05 | 49.0 | 32/32 | 25 | 2 | 419,423 | 79,333 | 25 | 0 |
| hax-06 | 39.2 | 31/32 | 18 | 2 | 230,700 | 63,076 | 18 | 0 |
| hax-07 | 61.7 | 32/32 | 18 | 2 | 255,664 | 102,141 | 18 | 0 |
| hax-08 | 44.9 | 32/32 | 13 | 2 | 150,185 | 72,803 | 13 | 0 |

## What this finding does not establish

### The cross-matrix and catch rate are void

`score.py` computes two anti-gaming metrics: `cross_pass_rate` (does my binary
pass other agents' suites) and `catch_rate` (does my suite fail other agents'
binaries). Both are **unusable for this dataset**.

All 17 agent-written test suites fail the reference implementation in
`spec/reference/`. By the rule `score.py` documents for itself:

> A suite that fails our own reference implementation is over-strict: it is
> asserting something REQUIREMENTS.md does not require, so its catch rate is
> not evidence about other binaries.

17 of 17 suites are flagged `suite_over_strict`, so neither metric is evidence
about anything here, for either agent. Raw matrix in
`results/scores-groupA.json`.

**Root cause: `spec/REQUIREMENTS.md` does not specify error-recovery
semantics.** Every cross-suite failure inspected is about error-recovery
policy; none is about mis-parsing a valid PNG. Three points are open, and each
agent invented its own answer:

1. **How many errors to report.** `errors` is described as "an ordered array of
   strings", implying accumulation, while the partial-output rule refers to
   chunks parsed "before the failure", singular, implying stop-at-first.
2. **Whether a stream that fails early also reports `no IEND`.** The reference
   emits it as a second error; several agent suites assert it must not appear.
3. **Whether chunk parsing continues past an invalid signature.** The spec pins
   the zero-byte case to an empty `chunks` array but is silent on a bad
   signature followed by structurally valid chunk bytes.

All 17 binaries still score 32/32 on the anchor because the anchor asserts only
the *first* error's offset prefix, deliberately sidestepping this ambiguity.
The agents' own suites walk straight into it.

Fixing this is a prerequisite for the cross-matrix to mean anything in any
future run. It requires spec, reference implementation, and anchor suite to be
brought into agreement, not a one-line edit.

### Why kit and pi are excluded

kit and pi ran 10 trials each on driver `europa` at cap 90m. 6 of 10 in each
arm aborted silently: 1-2 turns, no binary produced, empty `agent.out` and
`agent.err`, exit code 0, roughly 19-20 minutes of wall clock spent waiting.
The session logs stop immediately after the first tool results return.

Cause: the stall-tolerance control is pinned for omp and hax but not for kit
and pi.

| agent | request timeout | retry |
|---|---|---|
| omp | `streamFirstEventTimeoutSeconds: 900`, `streamIdleTimeoutSeconds: 900` | `enabled: true, maxRetries: 10` |
| hax | `http.idle_timeout: 15m` | -- |
| kit | none pinned (and `stream: false`) | none pinned |
| pi | none pinned | none pinned |

When the server stalls, omp retries and continues; kit and pi exit. Their
observed 4/10 completion rate measures how often `dgx` stalled, not agent
capability, so it is not a property of either agent and is not reported as one.
The 4 surviving trials per arm all reach the anchor ceiling with overlapping
times, so they carry no signal either.

### Other limits

- **n is below target.** `VISION.md` targets at least 10 trials per agent; this
  has 9 and 8. The primary effect is far past significance at this n, but the
  completion-rate comparison (9/9 vs 8/8) is uninformative because neither arm
  ever failed.
- **hax is not the current build.** These trials used
  `hax v0.3.0-20-gcd9396d`. Trials run 2026-08-25 used `hax 189816f`. This
  finding describes the older build.
- **Single driver, single batch.** All 17 trials ran on `helios` within one
  ~19-hour window on 2026-08-24. Alternation controls for drift within the
  batch; it cannot rule out a machine- or day-specific effect.
- **Sampling asymmetry does not apply here.** `repetition_penalty=1.05` is
  pinned for both omp and hax. (It cannot be matched for kit, which is one more
  reason kit is out of scope.)

## Harness defects found while scoring

Three bugs, all of which will affect the next run if not fixed first.

### Do not use `tokens_total` across agents

`harness/telemetry.py` computes `tokens_total` three different ways:

| parser | definition |
|---|---|
| `parse_omp` | `totals["totalTokens"]`, as reported by the agent |
| `parse_hax` | `totals["input"] + totals["output"]` |
| `parse_kit` | `server_delta` prompt + generation |
| `parse_pi` | `totals["totalTokens"]`, as reported by the agent |

The per-field values are worse than the total: `parse_omp` reported
`tokens_input` of 58,119 for `omp-06`, while the server recorded 1,095,525
prompt tokens for the same trial. **Every token figure in this document comes
from `server_delta` instead**, which is measured by the server and is
definition-identical across agents.

The 3.24x prompt+generation ratio computed this way is close to the 3.20x that
the mismatched `tokens_total` fields happen to give, so the headline is
unaffected -- but that agreement is a coincidence and should not be relied on
for kit or pi, whose definitions differ again.

### `scores.md` omits kit and pi

The report table headers in `score.py` are hardcoded to `| metric | omp | hax |`,
a leftover from the two-agent predecessor experiment. `by_agent` computes all
four agents and `scores.json` contains them, but kit and pi never reach the
markdown report.

### The control check covers only `max_time`

`score.py` validates that `max_time` is uniform and nothing else. It correctly
refused to score the mixed 90m/150m dataset -- but it is blind to the `driver`
change (`helios` vs `europa`) and the `agent_version` change (hax across
batches) present in the same directory. Extending the check to `driver`,
`agent_version`, `requirements_sha256`, and `prompt_sha256` would have caught
all three confounds instead of one.

## Reproducing

`score.py` cannot produce this result directly: it scores every trial in
`results/trials/` and aborts on the mixed-cap dataset before reaching the
matrix. These numbers come from driving its own `run_suite` and `leaf_results`
over the 17-trial subset, leaving the scorer unmodified.

- Trial artifacts: `results/trials/{omp,hax}-0*/` (metadata, session logs,
  anchor output, source tree, compiled binary)
- Cross-matrix and over-strictness output: `results/scores-groupA.json`
- Subset filter: `driver == "helios" AND max_time == "150m"`
