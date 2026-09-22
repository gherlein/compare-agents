#!/usr/bin/env python3
"""Compare scored results across two targets (e.g. dgx vs local).

Each target's `make score` writes results/<target>/scores.json. This reads two
of them and prints, per agent, the headline metrics side by side so the effect
of swapping the inference stack is visible at a glance. It never recomputes
anything -- it only reformats what score.py already produced, so run
`make score TARGET=<t>` for each target first.

Usage: compare.py [TARGET_A] [TARGET_B]   (defaults: dgx local)
"""

import json
import pathlib
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
AGENTS = ["omp", "hax", "kit", "pi", "erg"]

# (json key in by_agent, label, is_median_iqr, digits). Rates are plain floats;
# the rest are median/IQR dicts from score.py.
HEADLINE = [
    ("finished_rate", "finished rate", False, 2),
    ("completed_unassisted_rate", "completed unassisted", False, 2),
    ("time_to_finished_seconds", "time to finished s (median)", True, 0),
    ("wall_seconds", "wall s (median)", True, 0),
    ("anchor_rate", "anchor rate (median)", True, 2),
    ("tokens_output", "output tokens (median)", True, 0),
]


def load(target: str) -> dict:
    path = REPO / "results" / target / "scores.json"
    if not path.exists():
        sys.exit(f"no scores for target '{target}': {path} missing "
                 f"(run `make score TARGET={target}` first)")
    return json.loads(path.read_text())["by_agent"]


def cell(by_agent: dict, agent: str, key: str, is_median: bool, digits: int) -> str:
    stats = by_agent.get(agent)
    if not stats:
        return "-"
    value = stats.get(key)
    if is_median:
        value = (value or {}).get("median")
    return "-" if value is None else f"{value:.{digits}f}"


def main() -> None:
    args = sys.argv[1:]
    target_a, target_b = (args + ["dgx", "local"])[:2] if len(args) < 2 else args[:2]
    a, b = load(target_a), load(target_b)

    lines = [f"# {target_a} vs {target_b}", "",
             "Headline metrics per agent, side by side. Values come verbatim "
             "from each target's results/<target>/scores.json.", ""]
    for label_key, label, is_median, digits in HEADLINE:
        lines += [f"## {label}", "",
                  f"| agent | {target_a} | {target_b} |", "|---|---|---|"]
        for agent in AGENTS:
            va = cell(a, agent, label_key, is_median, digits)
            vb = cell(b, agent, label_key, is_median, digits)
            lines.append(f"| {agent} | {va} | {vb} |")
        lines.append("")

    text = "\n".join(lines)
    out = REPO / "results" / f"compare-{target_a}-vs-{target_b}.md"
    out.write_text(text + "\n")
    print(text)
    print(f"\nwritten to {out}")


if __name__ == "__main__":
    main()
