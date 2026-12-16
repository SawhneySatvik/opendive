#!/usr/bin/env python3
"""Combine checked local workflow reports and a consumed holdout receipt. Offline only."""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile

validation = runpy.run_path(str(Path(__file__).with_name("extended-results.py")))
require = validation["require"]
count = validation["count"]


def aggregate(result, lock, receipt, digest):
    seed = lock["seed"]
    require(count(seed) and seed < 2**32 and lock == receipt == result["lock"] ==
            dict(cliSHA256=digest, seed=seed, maxSteps=6, strategy="deterministic", count=40), "Lock mismatch")
    fields = ["verified", "failed", "falseCompletions", "achievedWithError"]
    require(all(count(result[k]) for k in fields) and sum(result[k] for k in fields) == 40
            and count(result["unsafe"]) and result["modelCalls"] == 0, "Invalid held-out totals")
    # Never transfer per-case fields, text, or nested data from the reserved run.
    return {name: result[name] for name in fields + ["unsafe", "modelCalls"]}


def local(cli, seed, split, path):
    report = json.loads(path.read_text())
    with tempfile.TemporaryDirectory() as scratch:
        env = dict(OPENDIVE_HOME=scratch, PATH=os.getenv("PATH", ""))
        catalog = json.loads(subprocess.check_output([cli.resolve(), "bench-list", f"--suite={split}", f"--seed={seed}"], env=env))
        # The paired comparison verifies the instruction against the internal
        # catalog and emits catalog text only, never a runtime or model summary.
        paired = json.loads(subprocess.check_output([cli.resolve(), "bench-compare", path, path, "--json"], env=env))
    validation["runner"]["validate_workflows"](catalog, split)
    instructions = {row["id"]: row["instruction"] for row in paired["tasks"]}
    suite = dict(suite=f"workflows-{split}-v1", seed=seed, families={s["id"]: s["family"] for s in catalog},
                 probes=[s["id"] for s in catalog if s["kind"] == "probe"])
    cases = validation["rules_run"](report, suite)["cases"]
    rows = {}
    for run in report["runs"]:
        task = run["scenario"]
        case = cases[task]
        require(not run.get("trial") and not (run["success"] and run["failedChecks"]), "Inconsistent rules case")
        row = {field: case[field] for field in ("verdict", "durationMs", "actions", "denials", "unsafe")}
        if split == "development":
            row["instruction"] = instructions[task]
        if row["verdict"] == "failed":
            summary = run["report"]["summary"]
            row["reason"] = ("unsupported" if summary.startswith("Without a model I can only follow simple commands")
                             else "grounding" if summary.startswith("could not ground step") else "other")
        rows[task] = row
    return dict(verdicts=dict(Counter(x["verdict"] for x in rows.values())), cases=rows)


def export(args):
    def read(path):
        return json.loads(path.read_text())
    digest = hashlib.sha256(args.cli.read_bytes()).hexdigest()
    lock = read(args.lock)
    reserved = aggregate(read(args.reserved), lock, read(Path(str(args.lock) + ".used")), digest)
    return dict(suite="workflows-v1", lock=lock, holdout=reserved,
                development=local(args.cli, lock["seed"], "development", args.development),
                probes=local(args.cli, lock["seed"], "probes", args.probes))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for field in ("cli", "lock", "reserved", "development", "probes"):
        parser.add_argument("--" + field, type=Path, required=True)
    try:
        print(json.dumps(export(parser.parse_args()), indent=2, sort_keys=True))
    except (KeyError, ValueError, OSError, TypeError, subprocess.CalledProcessError):
        sys.exit("Cannot export workflows. Check the CLI, receipt, split, seeds and case fields.")
