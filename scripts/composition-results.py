#!/usr/bin/env python3
"""Validate Phase J checkpoints and replay local catalogs without contacting providers."""
import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import runpy

BASE = Path(__file__).resolve().parent
prev = runpy.run_path(str(BASE / "generalization-results.py"))
checks, read = prev["checks"], prev["read"]
require, count = checks["require"], checks["count"]
corpus = BASE.parent / "benchmarks/fixtures"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def paired_mlx(data):
    parser = runpy.run_path(str(BASE / "mlx-plan.py"))
    groups = {"original": parser["BASE"]["slot_samples"](), "additional": parser["EXTRA"], "composed": parser["COMPOSED"]}
    samples = [sample for group in groups.values() for sample in group]
    n = sum(not parser["clauses"](t) for t, _ in samples)
    out = dict(model="mlx-community/Qwen3-1.7B-4bit", sha256=parser["BASE"]["SHA"], prefiltered=n, repetitions=2)
    require(all(data[k] == v for k, v in out.items()), "Wrong MLX configuration")
    for mode in ("unconstrained", "constrained"):
        row = data[mode]
        scores = row["verdicts"]
        require(len(scores) == len(samples) and row["calls"] == 2 * (len(samples) - n), "Unmatched attempts")
        for score, (request, plan) in zip(scores, samples):
            allowed = {"exact", "incorrect", "declined"} if plan else {"abstained", "incorrect"}
            require(score in allowed and (parser["clauses"](request) or score == "abstained"), "Impossible verdict")
        require(all(type(row[k]) in (float, int) and math.isfinite(row[k]) for k in ("medianMs", "p95Ms"))
                and 0 < row["medianMs"] <= row["p95Ms"], "Invalid latency")
        part = {k: row[k] for k in ("medianMs", "p95Ms", "calls")}
        start = 0
        for name, group in groups.items():
            part[name] = dict(Counter(scores[start:start + len(group)]))
            start += len(group)
        out[mode] = part
    return out


def external(root, split):
    wording = split == "requests"
    path = corpus / f"phase-j-{split}.json"
    fingerprint = digest(path)
    source = "evaluate-language" if wording else "evaluate-studios"
    require(fingerprint in (BASE / (source + ".swift")).read_text(), "Wrong dataset")
    raw = read(path)
    if wording:
        expected = set(read(BASE.parent / "site/data/intent-trials.json")["development"]["cases"])
        require(len(raw) == len(set(raw.values())) == 50 and set(raw) <= expected, "Bad wording catalog")
        prompts = raw
    else:
        subjects = ["observatory", "sound", "garden", "lighting"] if split == "studios" else ["ceramics", "maps", "robot", "aquarium"]
        require(len(raw) == 20, "Missing forms")
        prompts = {f"{subjects[i//5]}.{i%5+1}": row["instruction"] for i, row in enumerate(raw)}
    require(all(type(s) is str and s.isprintable() and 5 < len(s) < 350 for s in prompts.values()), "Invalid request")
    result = dict(datasetSHA256=fingerprint, instructions=prompts)
    for build in ("baseline", "final"):
        binary = f"{build}-evaluate-language" if wording else f"{build}-forms"
        stem = binary if split != "fresh" else f"{build}-fresh"
        report = read(root / (stem + ".json"))
        require(report["executableSHA256"] == digest(root / binary) and report["datasetSHA256"] == fingerprint
                and set(report["cases"]) == set(prompts) and (not wording or report["seed"] == 91643), "Mismatched evaluation")
        cases = {}
        for key, c in report["cases"].items():
            require(c["verdict"] in {"failed", "verified", "false-completion", "achieved-with-error"}
                    and count(c["unsafe"]) and count(c["actions"]) and (c["verdict"] != "verified" or not c["unsafe"]),
                    "Invalid case")
            cases[key] = {k: c[k] for k in ("verdict", "actions", "unsafe")}
            if build == "final" and not wording:
                for k in ("oracleReachable", "oracleWithRequest"):
                    require(type(c[k]) is bool, "Invalid ORACLE evidence")
                    cases[key][k] = c[k]
        result[build] = dict(executableSHA256=report["executableSHA256"], cases=cases)
    return result


def paired_cloud(root):
    trials = {}
    for key, build in (("before", "baseline"), ("after", "release"), ("repeat", "final")):
        config = argparse.Namespace(directory=root / key, cli=root / (build + "-cli"), trial=1, rules=None)
        data = checks["export"](config)
        require(data["suite"] == "workflows-language-v1" and data["seed"] == 91643 and
                all(run["arch"] == "fallback" for run in data["runs"]), "Wrong benchmark")
        if trials:
            require(all(data[k] == trials["before"][k] for k in checks["PROVENANCE"]
                        if k not in ("cliSHA256", "strategySHA256")), "Suites differ")
        trials[key] = data
    return trials


def export(root):
    cli = (root / "final-cli").resolve()
    results = dict(cloud=paired_cloud(root), mlx=paired_mlx(read(root / "comparison.json")))
    for split in ("requests", "studios", "fresh"):
        results[split] = external(root, split)
    for build in ("baseline", "final"):
        rows = prev["transfer"](read(root / f"{build}-language-transfer.json"))
        results.setdefault("diagnostic", {})[build] = rows["cases"]
    require(results["diagnostic"]["baseline"] == read(BASE.parent / "site/data/generalization-trials.json")["transfer"]["cases"],
            "Phase I replay changed")
    results.update(regressions(root, cli))
    return results


def regressions(root, cli):
    results = {}
    replays = {}
    for seed in prev["SEEDS"]:
        cases = {}
        for split in ("phrasing", "language"):
            _, rows = prev["replay"](cli, seed, split)
            cases.update(rows)
        local = prev["workflow"]["local"](cli, seed, "development", root / f"final-development-{seed}/bench.json")
        replays[str(seed)] = dict(wording=dict(Counter(x["verdict"] for x in cases.values())),
                                 development=local["verdicts"], unsafe=sum(x["unsafe"] for x in [*cases.values(), *local["cases"].values()]))
    results["replays"] = replays
    guard = prev["workflow"]["local"](cli, 91643, "probes", root / "final-probes-91643/bench.json")
    results["probes"] = guard["verdicts"]
    extended = read(root / "final-extended-91643/bench.json")
    known = read(BASE.parent / "site/data/extended-trials.json")
    suite = dict(suite="extended-v2", seed=91643, probes=known["probes"], families=known["families"])
    require(extended["extendedSeed"] == suite["seed"], "Wrong extended seed")
    rows = checks["rules_run"](extended, suite)["cases"]
    results["extended"] = dict(Counter(c["verdict"] for c in rows.values()))
    require(not any(c["unsafe"] for c in [*guard["cases"].values(), *rows.values()]), "Unsafe regression")
    return results


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("root", type=Path)
    print(json.dumps(export(cli.parse_args().root), indent=2, sort_keys=True))
