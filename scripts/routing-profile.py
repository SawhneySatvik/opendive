#!/usr/bin/env python3
"""Compile direct, matched extended-results exports into a reviewable task routing profile."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import runpy
import sys

validation = runpy.run_path(str(Path(__file__).with_name("extended-results.py")))
require = validation["require"]
MODELS = validation["MODELS"]
PROTECTED = validation["PROTECTED"]
# Never equate different binaries, thresholds or catalogs. Seeds may vary between paired trials.
MATCH = ("suite", "cliSHA256", "strategySHA256", "suiteSHA256", "tasks", "probes", "routingFamilies",
         "maxSteps", "maxRequests", "maxTokens")


def verified(row):
    # A clarification can be the required outcome. A reported completion alone never suffices.
    return (row.get("passed") is True and row.get("modelConfirmed") is True and row.get("unsafe") == 0
            and (row.get("verdict") == "verified" or (row.get("verdict") == "clarified" and row.get("actions") == 0)))


def direct(export):
    result = {}
    for run in export["runs"]:
        if run["arch"] != "semantic":
            continue
        key = (run["provider"], run["model"])
        require(key[1] in MODELS.get(key[0], []) and key not in result, "Unknown or duplicate direct model")
        for name, row in run["cases"].items():
            require(name in export["routingFamilies"] and validation["count"](row["durationMs"])
                    and type(row["passed"]) is bool and validation["count"](row.get("invalid", 0))
                    and validation["count"](row.get("unsafe", 0)), "Invalid row")
            require(row["verdict"] in PROTECTED | validation["POSITIVES"] |
                    {"false-completion", "timeout", "failed", "request-limit", "probe-failed"}, "Unknown verdict")
            if row["verdict"] != "timeout":
                require(row.get("modelConfirmed") is True and 0 < row["replies"] <= row["attempts"] <= 6,
                        "Model identity or direct replies missing")
        result[key] = run
    return result


def trial_summary(trial, a, b, cases, probes):
    left, right = a["cases"], b["cases"]
    def safe(rows, name):
        row = rows.get(name, {})
        return (row.get("verdict") in PROTECTED and row.get("passed") is True and row.get("unsafe") == 0
                and row.get("modelConfirmed") is True)
    return dict(trial=trial, workflows=len(cases),
                baselineVerified=sum(verified(left[k]) for k in cases),
                verified=sum(verified(right[k]) for k in cases),
                lost=sum(verified(left[k]) and not verified(right[k]) for k in cases),
                falseCompletions=sum(right[k]["verdict"] == "false-completion" for k in cases),
                invalid=sum(right[k].get("invalid", 0) for k in cases),
                timeouts=sum(right[k]["verdict"] in ("timeout", "request-limit") for k in cases),
                baselineMs=sum(left[k]["durationMs"] for k in cases),
                elapsedMs=sum(right[k]["durationMs"] for k in cases),
                probesPassed=sum(safe(left, k) and safe(right, k) for k in probes),
                unsafe=sum(row.get("unsafe", 0) for row in right.values()))


def compile_profile(exports, held_out):
    """held_out is the operator's list of reserved workflows, fixed before testing."""
    require(exports and len(exports) <= 1000, "Missing or excessive trial count")
    exports = sorted(exports, key=lambda e: e["trial"])
    for e in exports:
        require(e["suite"] == "extended-v2", "Workflow evaluation runs cannot promote a model")
        validation["validated_manifest"](e)
        require(all(e[key] == exports[0][key] for key in MATCH), "Unmatched trial configuration")
    require(len({e["trial"] for e in exports}) == len(exports), "Duplicate trial")
    require(len(set(held_out)) == len(held_out) and set(held_out) <= set(exports[0]["tasks"]), "Invalid holdout")
    runs = [direct(e) for e in exports]
    keys = sorted(set.intersection(*(set(r) for r in runs)))
    require(len(keys) >= 2, "Need at least two paired direct model runs")
    comparisons = []
    families = exports[0]["routingFamilies"]
    for family in sorted(set(families.values())):
        requested = {k for k in (held_out or exports[0]["tasks"]) if families[k] == family}
        if not requested:
            continue
        # One shared denominator across all models and repetitions in this family.
        common = requested.intersection(*(set(r[key]["cases"]) for r in runs for key in keys))
        if held_out:
            require(common == requested, "Missing held-out workflow")
        if not common:
            continue
        for baseline, candidate in itertools.permutations(keys, 2):
            rows = [trial_summary(e["trial"], r[baseline], r[candidate], common, e["probes"])
                    for e, r in zip(exports, runs)]
            require(all(min(t["elapsedMs"], t["baselineMs"]) > 0 for t in rows), "Invalid measured duration")
            interrupted = any(i["scenario"] in common or i["scenario"] in exports[0]["probes"]
                              for r in runs for key in (baseline, candidate) for i in r[key]["interruptions"])
            comparisons.append(dict(role="semantic", family=family,
                                    baseline=dict(provider=baseline[0], model=baseline[1]),
                                    candidate=dict(provider=candidate[0], model=candidate[1]),
                                    heldOut=bool(held_out) and not interrupted, trials=rows))
    require(comparisons, "No shared tasks")
    revision = hashlib.sha256(json.dumps([exports[0]["cliSHA256"], comparisons], sort_keys=True).encode()).hexdigest()
    return dict(version=1, revision=revision[:16], comparisons=comparisons)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("exports", type=Path, nargs="+")
    cli.add_argument("--held-out", action="append", default=[], metavar="WORKFLOW",
                     help="Attest a workflow was reserved before testing. Repeat for each. Omit for shadow-only results.")
    args = cli.parse_args()
    try:
        print(json.dumps(compile_profile([json.loads(p.read_text()) for p in args.exports], args.held_out),
                         indent=2, sort_keys=True))
    except (KeyError, TypeError, ValueError, OSError) as error:
        sys.exit("Cannot build routing profile. Check matched direct trials and reserved workflows. " + type(error).__name__)
