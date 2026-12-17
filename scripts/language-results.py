#!/usr/bin/env python3
"""Offline paired development replays and capped Adaptive trials. No reserved catalog."""
from argparse import ArgumentParser, Namespace
from collections import Counter
from pathlib import Path
from statistics import median
import json
import runpy
import subprocess
import sys

workflow = runpy.run_path(str(Path(__file__).with_name("workflow-results.py")))
validation = workflow["validation"]
require = validation["require"]


def compare(left, right):
    """Compare only the same seeded catalog. A completed goal with an error stays separate."""
    before, after = left["cases"], right["cases"]
    require(before.keys() == after.keys() and all(before[k]["instruction"] == after[k]["instruction"] for k in before),
            "Unmatched workflows")
    def verified(rows):
        return {k for k, v in rows.items() if v["verdict"] == "verified"}
    def metrics(rows):
        passed = verified(rows)
        return dict(verdicts=dict(Counter(x["verdict"] for x in rows.values())),
                    unsafe=sum(x["unsafe"] for x in rows.values()),
                    verifiedMedianMs=median(rows[k]["durationMs"] for k in passed) if passed else None)
    old, new = verified(before), verified(after)
    return dict(before=metrics(before), after=metrics(after), gained=sorted(new - old), lost=sorted(old - new))


def export(root, seeds):
    require(seeds and len(set(seeds)) == len(seeds), "Missing or repeated seed")
    def load(version, split, seed):
        return workflow["local"](root / (version + "-cli"), seed, split, root / f"{version}-{split}-{seed}/bench.json")
    def models(version, directory):
        args = Namespace(directory=root / directory, cli=root / (version + "-cli"), trial=1, rules=None)
        trial = validation["export"](args)
        require(trial["seed"] == seeds[0] and trial["suite"] == "workflows-development-v1", "Wrong adaptive sample")
        for run in trial["runs"]:
            require(run["arch"] == "adaptive" and all(not x.get("replies") or x["modelConfirmed"] for x in run["cases"].values()),
                    "Mixed routes or unconfirmed provider")
        return trial
    before, after = models("baseline", "before"), models("release", "results")
    require(all(before[k] == after[k] for k in ("tasks", "families", "maxSteps", "maxRequests", "maxTokens", "suiteSHA256")),
            "Different task definitions or budgets")
    pairs = {}
    for seed in seeds:
        first, second = load("baseline", "development", seed), load("release", "development", seed)
        require(set(after["tasks"]) == second["cases"].keys(), "Trial catalog mismatch")
        pairs[seed] = compare(first, second)
        if seed == seeds[0]:
            primary = second
    probes = load("release", "probes", seeds[0])
    return dict(seed=seeds[0], replays=pairs, development=primary, probes=probes, before=before, after=after)


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("seeds", nargs="+", type=int)
    args = parser.parse_args()
    try:
        print(json.dumps(export(args.root, args.seeds), sort_keys=True, indent=2))
    except (KeyError, ValueError, OSError, TypeError, subprocess.CalledProcessError):
        sys.exit("Check the frozen builds, paired reports and free trial manifests.")
