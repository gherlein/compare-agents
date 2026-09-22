# Vision: Comparing Coding Agents on a Fixed Inference Stack

## Core Question

Which coding agent reaches a finished, correct solution fastest when everything
except the agent is held constant? This project is the mirror image of
[compare-gx10-to-G1a-coding](https://github.com/gherlein/compare-gx10-to-G1a-coding):
that project held the agent constant and varied the inference server; this one
pins a single inference server and model, and varies only the agent driving it.

"Finished solution" has a precise meaning here: the agent self-terminates, the
produced binary builds, and it passes a frozen, mechanically-scored test suite
the agent never sees. **Wall-clock time to that state is the primary metric.**
Everything else measured is there to explain the time, not to replace it.

This repository is a harness. It does not contain the agents, the model, or
human judgment about code quality. It contains the frozen task, the frozen
scoring suite, per-agent adapters, and the automation that runs trials and
records results.

## Systems Under Test

The initial pair, with more agents added later through the same adapter
interface:

**omp** (v18.0.3 at time of writing): a full-featured coding agent derived
from the pi lineage. Rich tool set, model-role routing (smol/slow/plan),
skills, subagents, planning modes. Invoked non-interactively with
`omp -p --model=<pinned> ...` under an isolated `--profile` so no user-level
configuration leaks into trials.

**hax** (v0.3.0 at time of writing): a deliberately minimalist coding
assistant. Small tool set, small system prompt. Invoked non-interactively with
`hax -p --provider=<pinned> --model=<pinned> ...` with project/user
configuration isolated the same way.

An "agent" here means the whole bundle: its system prompt, tool
implementations, context-management strategy, turn-loop policy, and stopping
behavior. We do not try to normalize these away -- they are exactly the thing
being measured. What we normalize is everything underneath and around them.

## Why the Outcome Is Uncertain

Both agents call the identical model on the identical server, so raw token
quality is identical by construction. The honest prior is *not* "no
difference" this time. Plausible outcomes pull in opposite directions:

- A richer agent (omp) may finish in fewer, smarter turns: better planning,
  better tool ergonomics, fewer wasted edits.
- A leaner agent (hax) may finish faster on the clock: smaller system prompt
  and leaner tool results mean less prefill per turn, and prefill cost
  compounds across dozens of turns on a local server.
- Either may fail to self-terminate at all on some trials. The prior project
  showed completion rate is a first-class result, not a footnote.

If the two finish in similar wall-clock time by very different routes (few
heavy turns vs. many light ones), that itself is the finding.

## What Is Held Constant

Everything except the agent, verified by `make preflight` before every batch
and recorded in every trial's metadata:

| Control | How it is pinned |
|---|---|
| Inference server | One host: LiteLLM proxy at `dgx:4000` fronting Ollama, recorded and checked |
| Model | `local-qwen` (LiteLLM alias for `ollama_chat/qwen3-coder-next:q4_K_M`), 262144 context |
| Context window | Identical server-side limit for both agents |
| Sampling parameters | Identical temperature/topP (vendor-recommended, per prior findings) |
| Task | Frozen `spec/REQUIREMENTS.md`, byte-identical across all trials |
| Scoring | Frozen anchor suite in `spec/anchor/`, never exposed to the agent |
| User prompt | One identical kickoff prompt for both agents |
| Workspace | Fresh, identical scaffold per trial (Go toolchain version pinned) |
| Driver machine | One machine launches all trials for all agents |
| Autonomy | Full-auto, no human input after kickoff |
| Time budget | Identical, generous cap (the prior project showed tight caps corrupt completion data) |
| Network | Agents reach only the pinned inference server; any cloud-model contamination voids the trial |

What is *deliberately not* normalized: each agent's own system prompt, tools,
and default behavior. Agents run as their out-of-the-box selves at a pinned
version, with user- and project-level configuration isolated out. Comparing a
tuned agent to a stock one would answer a different question.

## Test Method

The method is carried over from the prior project unchanged wherever it still
applies.

### The Task

The same frozen task: implement `pngdec`, a Go CLI that parses PNG chunk
structure and emits JSON, per `spec/REQUIREMENTS.md`. The spec and the 32-case
anchor suite are imported verbatim from the prior project, so results are
directly comparable to its Layer B data. If the task is ever revised, it
becomes a new task ID and old results are not mixed with new ones.

### Scoring Without Human Judgment

Correctness is decided by executable tests, not by reading diffs. Every
trial's binary runs against the frozen anchor suite; the pass fraction is the
anchor score. The suite is never in the agent's workspace, its prompt, or its
reachable filesystem, so it cannot be overfit.

`completed_unassisted` (the agent stopped cleanly on its own) is recorded
separately from correctness. The prior project found correct code stranded by
time limits; conflating the two hides that.

### Trial Protocol

```mermaid
sequenceDiagram
    participant D as Driver (harness)
    participant A as Agent under test
    participant S as Pinned inference server
    participant K as Anchor scorer

    D->>D: preflight: verify server binary, model digest,<br/>context window, agent version, env
    D->>D: create fresh workspace, copy frozen spec
    D->>A: launch non-interactive with kickoff prompt<br/>(clock starts)
    loop agent turns
        A->>S: inference requests (telemetry: tokens, timing)
        A->>A: edit / build / test in workspace
    end
    A->>D: self-terminates (clock stops) or hits time cap
    D->>K: build binary, run frozen 32-case suite
    K->>D: anchor score
    D->>D: write trial metadata + raw artifacts to results/
```

- **Interleaved batches.** Trials alternate agents (A, B, A, B, ...) so
  server-side drift (thermal state, background load, software updates)
  distributes evenly instead of biasing one agent.
- **N trials per agent.** Agentic runs are stochastic at nonzero temperature.
  Batches target at least 10 trials per agent; medians and completion rates
  are reported, never single runs. Single-run comparisons were the prior
  project's weakest data and are explicitly not repeated here.
- **Resumable.** A trial with valid recorded metadata is skipped on re-run, so
  multi-day batches survive interruption.
- **Contamination detection.** Server logs are checked per trial; any trial
  served by anything other than the pinned host/model is voided, not
  reattributed.

### Server-Constancy Check (replaces Layer A)

The prior project's Layer A measured raw server throughput because the server
was the variable. Here the server is a control, so Layer A becomes a
null-check: per-trial decode and prefill rates are extracted from server
telemetry, and batches where server throughput drifted materially between the
two agents' trials are flagged. This confirms observed time differences come
from the agents' behavior (turn count, prompt size, tool churn), not from the
server treating them differently.

## Metrics

| Metric | Role |
|---|---|
| **Time to finished solution** | Primary. Wall-clock from kickoff to clean self-termination, counted only for trials whose binary passes the anchor threshold |
| Anchor score | Correctness of what was produced, finished or not |
| Completion rate | Fraction of trials that self-terminate within the cap |
| Turn count | How many agent iterations the route took |
| Total tokens (prefill / decode, per turn and per trial) | Where the time went; separates "thinks more" from "carries more baggage per turn" |
| Turns before first edit | Planning overhead before the agent starts producing code, in completed model turns (precisely extractable from both agents' session logs, unlike wall-clock time-to-first-edit) |
| Cross-agent anchor comparison | Whether both agents converge on solutions of equal quality |

## Success Criteria

The evaluation answers four questions:

1. **Time separation.** Does one agent reach a finished solution materially
   faster, measured across enough trials that the medians are trustworthy?
2. **Quality parity.** Do both agents converge to similar anchor scores, or
   does one produce systematically better code from the same model?
3. **Route explanation.** Can the time difference be decomposed into turn
   count, per-turn token load, and tool behavior -- i.e., do we understand
   *why* one is faster, not just that it is?
4. **Reliability.** Do completion rates differ? An agent that finishes in 20
   minutes 60% of the time is a different animal from one that finishes in 35
   minutes 100% of the time, and the report must present both honestly.

## Methodological Principles

Inherited from the prior project, restated as commitments:

- **Single-variable isolation.** Everything except the agent is held constant
  and verified before every batch, not assumed.
- **Automated evaluation.** Correctness is decided by executable tests against
  a frozen suite the agent never sees.
- **Transparent failure reporting.** Stalls, context overflows, non-clean
  terminations, and voided trials are reported as data, not omitted. The prior
  project retracted conclusions when controls turned out to be asymmetric;
  this project inherits that standard.
- **Generous budgets.** Time caps are set high enough that the cap itself is
  not the differentiator.
- **Reproducibility.** Every trial records agent version, model digest, server
  version, config hashes, and the full transcript, sufficient for anyone to
  rerun the batch and for future agents to be slotted in against the same
  frozen task.

## Extensibility

The harness treats agents as adapters behind a small interface: launch
non-interactively in a workspace with a prompt, run to termination, expose a
transcript and token telemetry. omp and hax are the first two adapters.
Claude Code, and any other CLI agent with a non-interactive mode, can be added
later without touching the task, the scorer, or the metrics -- new agent, same
frozen yardstick.

## Out of Scope

- Model ranking (the model is a constant)
- Inference-server or hardware comparison (the prior project's job)
- Prompt engineering or agent tuning (agents run stock at pinned versions)
- Interactive / human-in-the-loop workflows (trials are fully autonomous)
- Cost, power, or thermal analysis

## Deliverable

A comparative report (`docs/FINDINGS.md`) with raw per-trial artifacts:
median time to finished solution, completion rates, anchor scores, and the
turn/token decomposition explaining the difference -- plus everything needed
to reproduce the batches or extend them to new agents.
