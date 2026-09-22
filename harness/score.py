#!/usr/bin/env python3
"""Score every archived trial and compare the agents.

Time to a finished solution is the primary metric: wall-clock seconds for
trials that self-terminated cleanly AND whose binary meets the anchor
threshold. Anchor pass rate is the correctness comparison: one frozen suite,
never shown to the agent, identical for every trial. The cross-matrix asks
whether a binary survives scrutiny it was not written against. The catch rate
exposes a run that games the task by writing trivial tests, which would
otherwise score well on its own suite and reveal nothing.
"""

import argparse
import concurrent.futures
import json
import os
import pathlib
import statistics
import subprocess

REPO = pathlib.Path(__file__).resolve().parent.parent
# Results are namespaced by target (see harness/lib.sh) so dgx and local runs
# coexist. Defaults to dgx to match the harness default.
TARGET = os.environ.get("TARGET", "dgx")
RESULTS = REPO / "results" / TARGET
TRIALS_DIR = RESULTS / "trials"
ANCHOR_DIR = REPO / "spec" / "anchor"
REFERENCE_BIN = REPO / "spec" / "reference" / "pngdec-reference"
SUITE_TIMEOUT = 300
AGENTS = ["omp", "hax", "kit", "pi", "erg"]


def leaf_results(go_test_json: str) -> dict[str, bool]:
    """Map leaf test name to pass/fail from `go test -json` output.

    Parent tests are dropped: a parent's pass or fail merely restates its
    subtests and would double-count them.
    """
    outcomes: dict[str, bool] = {}
    for line in go_test_json.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        name = event.get("Test")
        action = event.get("Action")
        if not name or action not in ("pass", "fail"):
            continue
        outcomes[name] = action == "pass"
    names = set(outcomes)
    return {n: ok for n, ok in outcomes.items()
            if not any(other.startswith(n + "/") for other in names)}


def run_suite(suite_dir: pathlib.Path, binary: pathlib.Path) -> tuple[bool, dict[str, bool]]:
    """Run one trial's suite against one binary. Returns (all_passed, per-test)."""
    env = dict(os.environ, PNGDEC_BIN=str(binary.resolve()))
    try:
        proc = subprocess.run(
            # -count=1 defeats Go's test cache, which keys on test inputs and
            # would happily reuse one binary's verdict for the next.
            ["go", "test", "-count=1", "-json", "./..."],
            cwd=suite_dir, env=env, capture_output=True, text=True,
            timeout=SUITE_TIMEOUT,
        )
    except subprocess.TimeoutExpired:
        return False, {}
    results = leaf_results(proc.stdout)
    return (proc.returncode == 0 and bool(results)), results


def median_iqr(values: list[float]) -> dict:
    vals = sorted(v for v in values if v is not None)
    if not vals:
        return {"median": None, "q1": None, "q3": None, "n": 0}
    if len(vals) < 4:
        return {"median": statistics.median(vals), "q1": None, "q3": None, "n": len(vals)}
    q1, _, q3 = statistics.quantiles(vals, n=4)
    return {"median": statistics.median(vals), "q1": q1, "q3": q3, "n": len(vals)}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=6,
                    help="parallel suite runs on the driver")
    ap.add_argument("--threshold", type=float, default=0.80,
                    help="anchor pass rate a trial's binary must reach to count "
                         "as a finished solution (default 0.80 = 26 of 32 cases; "
                         "the prior experiment's median anchor rate was 0.84, so "
                         "the default asks for at-least-typical correctness)")
    args = ap.parse_args()

    # A missing reference binary doesn't crash run_suite() -- the suite just
    # can't exec it, reports every case as a failure, and that looks exactly
    # like a real over-strict finding. Fail loudly here instead.
    if not REFERENCE_BIN.is_file():
        raise SystemExit(
            f"{REFERENCE_BIN} does not exist; run `make anchor-selftest` first. "
            "Without it every trial's suite_over_strict would be indistinguishable "
            "from a real finding rather than a missing binary.")

    trials = []
    excluded = []
    # Before any trial has run, results/trials/ doesn't exist at all -- that's
    # the same "nothing to score" case as an empty directory, not a crash.
    entries = sorted(TRIALS_DIR.iterdir()) if TRIALS_DIR.is_dir() else []
    for d in entries:
        if not (d / "meta.json").is_file():
            continue
        meta = json.loads((d / "meta.json").read_text())
        # A trial can have a valid meta.json but no telemetry.json if it was
        # interrupted between trial.sh's atomic meta.json write and the
        # separate telemetry.py invocation. Exclude it like a void trial
        # rather than crashing scoring for every trial.
        if not (d / "telemetry.json").is_file():
            excluded.append({"trial_id": meta["trial_id"],
                             "reason": "telemetry.json missing (trial interrupted between "
                                       "meta.json and telemetry write)"})
            continue
        telemetry = json.loads((d / "telemetry.json").read_text())
        # Trial 00 is by convention a shakedown run, kept on disk for
        # reference and never scored.
        if meta["trial_id"].endswith("-00"):
            excluded.append({"trial_id": meta["trial_id"], "reason": "shakedown trial"})
            continue
        if telemetry["void"]:
            excluded.append({"trial_id": meta["trial_id"],
                             "reason": f"void: {telemetry['void_reason']}"})
            continue
        trials.append({"dir": d, "meta": meta, "telemetry": telemetry})

    if not trials:
        raise SystemExit("no scorable trials")

    caps = {t["meta"]["max_time"] for t in trials}
    if len(caps) > 1:
        raise SystemExit(f"trials were run at different time caps: {caps}; "
                         "the cap is a control and results are not comparable")

    # Anchor pass rate, from the per-trial anchor.json written by trial.sh.
    for t in trials:
        results = leaf_results((t["dir"] / "anchor.json").read_text())
        t["anchor"] = results
        t["anchor_total"] = len(results)
        t["anchor_pass"] = sum(1 for ok in results.values() if ok)

    anchor_totals = {t["anchor_total"] for t in trials if t["anchor_total"]}
    if len(anchor_totals) > 1:
        raise SystemExit(f"anchor suite case count differs between trials: {anchor_totals}; "
                         "the suite was edited mid-experiment and results are not comparable")

    # Cross-matrix. Every binary against every suite, including its own.
    jobs = [(b, s) for b in trials for s in trials]
    matrix: dict[str, dict[str, bool]] = {t["meta"]["trial_id"]: {} for t in trials}
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
        futures = {
            pool.submit(run_suite, s["dir"] / "tree", b["dir"] / "pngdec"): (b, s)
            for b, s in jobs
        }
        for fut in concurrent.futures.as_completed(futures):
            b, s = futures[fut]
            passed, _ = fut.result()
            matrix[b["meta"]["trial_id"]][s["meta"]["trial_id"]] = passed

    # A suite that fails our own reference implementation is over-strict: it
    # is asserting something REQUIREMENTS.md does not require, so its catch
    # rate is not evidence about other binaries.
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
        ref_futures = {
            pool.submit(run_suite, t["dir"] / "tree", REFERENCE_BIN): t for t in trials
        }
        for fut in concurrent.futures.as_completed(ref_futures):
            t = ref_futures[fut]
            passed, results = fut.result()
            t["suite_portable"] = bool(results)
            t["suite_over_strict"] = bool(results) and not passed

    for t in trials:
        tid = t["meta"]["trial_id"]
        own = matrix[tid]
        others = [v for k, v in own.items() if k != tid]
        t["cross_pass_rate"] = sum(own.values()) / len(own)
        t["cross_pass_rate_excl_self"] = (sum(others) / len(others)) if others else None
        caught = [not matrix[other["meta"]["trial_id"]][tid]
                  for other in trials if other["meta"]["trial_id"] != tid]
        t["catch_rate"] = (sum(caught) / len(caught)) if caught else None

    rows = []
    for t in trials:
        m, tel = t["meta"], t["telemetry"]
        anchor_rate = (t["anchor_pass"] / t["anchor_total"]) if t["anchor_total"] else 0.0
        finished = tel["completed_unassisted"] and anchor_rate >= args.threshold
        rows.append({
            "trial_id": m["trial_id"],
            "agent": m["agent"],
            "void": False,
            "finished": finished,
            "wall_seconds": m["wall_seconds"],
            "time_to_finished_seconds": m["wall_seconds"] if finished else None,
            "anchor_pass": t["anchor_pass"],
            "anchor_total": t["anchor_total"],
            "anchor_rate": anchor_rate,
            "cross_pass_rate": t["cross_pass_rate"],
            "cross_pass_rate_excl_self": t["cross_pass_rate_excl_self"],
            "catch_rate": t["catch_rate"],
            "suite_portable": t["suite_portable"],
            "suite_over_strict": t["suite_over_strict"],
            "agent_exit": m["agent_exit"],
            "build_exit": m["build_exit"],
            "test_exit": m["test_exit"],
            "turns": tel["turns"],
            "tool_calls": tel["tool_calls"],
            "turns_before_first_edit": tel["turns_before_first_edit"],
            "tokens_input": tel["tokens_input"],
            "tokens_output": tel["tokens_output"],
            "tokens_total": tel["tokens_total"],
            "compactions": tel["compactions"],
            "completed_unassisted": tel["completed_unassisted"],
        })

    metrics = ["time_to_finished_seconds", "wall_seconds", "anchor_rate",
               "cross_pass_rate_excl_self", "catch_rate", "turns", "tool_calls",
               "turns_before_first_edit", "tokens_input", "tokens_output",
               "compactions"]
    by_agent = {}
    for agent in AGENTS:
        ar = [r for r in rows if r["agent"] == agent]
        by_agent[agent] = {
            "n": len(ar),
            "voided": sum(1 for e in excluded
                          if e["trial_id"].startswith(agent) and e["reason"].startswith("void")),
            "completed_unassisted_rate": (
                sum(1 for r in ar if r["completed_unassisted"]) / len(ar)) if ar else None,
            "finished_rate": (
                sum(1 for r in ar if r["finished"]) / len(ar)) if ar else None,
            **{m: median_iqr([r[m] for r in ar]) for m in metrics},
        }

    out = {"threshold": args.threshold, "trials": rows, "matrix": matrix,
           "by_agent": by_agent, "excluded": excluded}
    (RESULTS / "scores.json").write_text(json.dumps(out, indent=2) + "\n")

    def fmt(v, digits=2):
        return "-" if v is None else f"{v:.{digits}f}"

    lines = ["# Scores", "",
             f"Finished = completed unassisted AND anchor rate >= {args.threshold}.",
             "Time to finished solution is the primary metric.", "",
             "## Per agent", "",
             "| metric | omp | hax |", "|---|---|---|",
             f"| trials scored | {by_agent['omp']['n']} | {by_agent['hax']['n']} |",
             f"| trials voided | {by_agent['omp']['voided']} | {by_agent['hax']['voided']} |",
             f"| completed unassisted | {fmt(by_agent['omp']['completed_unassisted_rate'])} "
             f"| {fmt(by_agent['hax']['completed_unassisted_rate'])} |",
             f"| finished rate | {fmt(by_agent['omp']['finished_rate'])} "
             f"| {fmt(by_agent['hax']['finished_rate'])} |"]
    for m in metrics:
        o, h = by_agent["omp"][m], by_agent["hax"][m]
        digits = 0 if m in ("time_to_finished_seconds", "wall_seconds",
                            "tokens_input", "tokens_output") else 2
        lines.append(
            f"| {m} (median, IQR) | {fmt(o['median'], digits)} ({fmt(o['q1'], digits)}-{fmt(o['q3'], digits)}) "
            f"| {fmt(h['median'], digits)} ({fmt(h['q1'], digits)}-{fmt(h['q3'], digits)}) |")

    lines += ["", "## Per trial", "",
              "| trial | finished | wall s | anchor | cross (excl self) | catch "
              "| suite over-strict | turns | first-edit turn | tokens |",
              "|---|---|---|---|---|---|---|---|---|---|"]
    for r in rows:
        first_edit = "-" if r["turns_before_first_edit"] is None \
            else str(r["turns_before_first_edit"])
        lines.append(
            f"| {r['trial_id']} | {r['finished']} | {r['wall_seconds']:.0f} "
            f"| {r['anchor_pass']}/{r['anchor_total']} "
            f"| {fmt(r['cross_pass_rate_excl_self'])} | {fmt(r['catch_rate'])} "
            f"| {r['suite_over_strict']} | {r['turns']} | {first_edit} "
            f"| {r['tokens_total']} |")

    if excluded:
        lines += ["", "## Excluded", "", "| trial | reason |", "|---|---|"]
        lines += [f"| {e['trial_id']} | {e['reason']} |" for e in excluded]

    text = "\n".join(lines) + "\n"
    (RESULTS / "scores.md").write_text(text)
    print(text)


if __name__ == "__main__":
    main()
