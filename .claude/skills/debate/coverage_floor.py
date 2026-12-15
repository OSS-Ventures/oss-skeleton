#!/usr/bin/env python3
"""Fail unless line AND branch coverage each reach the floor, from `coverage json` output.

Usage: coverage_floor.py <coverage.json | -> [floor_percent] (- reads stdin). A missing file or missing branch data fails.
"""
import json
import sys

FLOOR_PERCENT = 80.0


def rates(totals):
    """(line %, branch %) from a coverage.py JSON `totals` object; raises KeyError without branch data."""
    lines = 100.0 * totals["covered_lines"] / totals["num_statements"] if totals["num_statements"] else 100.0
    branches = 100.0 * totals["covered_branches"] / totals["num_branches"] if totals["num_branches"] else 100.0
    return lines, branches


def check(totals, floor=FLOOR_PERCENT):
    """The list of failures: one message per metric under the floor."""
    lines, branches = rates(totals)
    return [f"{name} coverage {value:.1f}% is under {floor:.0f}%"
            for name, value in (("line", lines), ("branch", branches)) if value < floor]


def main(argv):
    if not argv:
        print("usage: coverage_floor.py <coverage.json> [floor_percent]", file=sys.stderr)
        return 2
    try:
        if argv[0] == "-":
            totals = json.load(sys.stdin)["totals"]
        else:
            with open(argv[0], encoding="utf-8") as handle:
                totals = json.load(handle)["totals"]
        failures = check(totals, float(argv[1]) if len(argv) > 1 else FLOOR_PERCENT)
    except (OSError, ValueError, KeyError) as exc:
        print(f"coverage floor: no usable coverage data ({type(exc).__name__}: {exc})", file=sys.stderr)
        return 2
    for failure in failures:
        print(failure, file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
