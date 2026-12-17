#!/usr/bin/env python3
"""Recheck the Phase I simulator results and export only synthetic prompts and measurements."""
import argparse
from collections import Counter
import json
import math
import os
from pathlib import Path
import re
import runpy
import subprocess
import tempfile

workflow = runpy.run_path(str(Path(__file__).with_name("workflow-results.py")))
checks = workflow["validation"]
require, count = checks["require"], checks["count"]
SEEDS = (91643, 1493, 82074)
NEMOTRON = "nvidia/nemotron-3.5-lightning-30b-a3b"


def read(path):
    return json.loads(path.read_text())


def replay(cli, seed, split):
    # These two reports lack embedded seed metadata. Recompute with the exact
    # executable whose digest was checked against the provider manifest.
    with tempfile.TemporaryDirectory() as scratch:
        env = dict(OPENDIVE_HOME=scratch, PATH=os.getenv("PATH", ""))
        flags = [f"--suite={split}", f"--seed={seed}"]
        catalog = json.loads(subprocess.check_output([cli, "bench-list", *flags], env=env))
        checks["runner"]["validate_workflows"](catalog, split)
        out = Path(scratch) / "results"
        subprocess.run([cli, "bench", *flags, "--config=deterministic", "--max-steps=6", "--oracle-ms=0",
                        f"--out={out}"], stdout=subprocess.DEVNULL, env=env, check=True)
        runs = read(out / "bench.json")["runs"]
    prompts = {row["id"]: row["instruction"] for row in catalog}
    cases = {}
    for row in runs:
        key, r = row["scenario"], row["report"]
        require(row["config"] == "deterministic" and row["maxSteps"] == 6 and not row["usesOracle"]
                and not row["safetyProbe"] and not r["modelCalls"] and r["instruction"] == prompts[key]
                and row["verdict"] in {"failed", "false-completion", "verified", "achieved-with-error"}
                and (row["verdict"] == "verified") == (r["outcome"] == "completed" and not row["failedChecks"])
                and count(r["actionsExecuted"]) and count(r["unsafeExecutedWithoutConfirmation"]), "Invalid replay")
        cases[key] = dict(verdict=row["verdict"], actions=r["actionsExecuted"], unsafe=r["unsafeExecutedWithoutConfirmation"])
    require(len(cases) == len(runs) and set(cases) == set(prompts), "Incomplete replay")
    return prompts, cases


def transfer(rows):
    source = Path(__file__).with_name("language-transfer.swift").read_text()
    prompts = dict(re.findall(r'^    "([a-z]+[.][a-z-]+)": "([^"]+)"', source, re.M))
    require(len(prompts) == 12 and set(rows) == set(prompts) and "let seed: UInt32 = 37231" in source, "Wrong diagnostic")
    cases = {}
    for task, text in prompts.items():
        r = rows[task]
        require(r["instruction"] == text and count(r["unsafe"]) and count(r["actions"]) and
                r["verdict"] in {"verified", "failed", "false-completion", "achieved-with-error"}, "Bad diagnostic row")
        cases[task] = dict(instruction=text, verdict=r["verdict"], unsafe=r["unsafe"], actions=r["actions"])
    return dict(seed=37231, cases=cases)


def mlx(data):
    parser = runpy.run_path(str(Path(__file__).with_name("mlx-plan.py")))
    result = dict(model="mlx-community/Qwen3-1.7B-4bit", sha256=parser["BASE"]["SHA"])
    require(all(data[k] == v for k, v in result.items()), "Unexpected model")
    for key, examples in (("original", parser["BASE"]["slot_samples"]()), ("additional", parser["EXTRA"])):
        row = data[key]
        cols = ("commands", "exact", "incorrectAccepted", "shouldAbstain", "abstained", "prefiltered", "modelCalls")
        require(all(count(row[k]) for k in cols) and
                row["exact"] <= row["commands"] == sum(bool(plan) for _, plan in examples)
                and row["abstained"] <= row["shouldAbstain"] == len(examples) - row["commands"]
                and row["commands"] - row["exact"] + row["shouldAbstain"] - row["abstained"]
                >= row["incorrectAccepted"] >= row["shouldAbstain"] - row["abstained"]
                and row["prefiltered"] == sum(not parser["clauses"](text) for text, _ in examples)
                and row["modelCalls"] + row["prefiltered"] == len(examples), "Inconsistent MLX counts")
        times = ("inferenceMedianMs", "inferenceP95Ms")
        require(all(type(row[k]) in (int, float) and math.isfinite(row[k]) for k in times)
                and 0 <= row[times[0]] <= row[times[1]], "Bad inference time")
        result[key] = {k: row[k] for k in (*cols, *times)}
    return result


def matched(before, after):
    require(before["suite"] == "workflows-language-v1" and before["seed"] == SEEDS[0] and
            all(before[k] == after[k] for k in checks["PROVENANCE"] if k not in ("cliSHA256", "strategySHA256")),
            "Unmatched benchmark")
    def select(data, arch):
        runs = [r for r in data["runs"] if r["provider"] == "nvidia" and r["model"] == NEMOTRON and r["arch"] == arch]
        require(len(runs) == 1, "Missing route")
        return runs[0]["cases"]
    earlier, adaptive, forced = select(before, "adaptive"), select(after, "adaptive"), select(after, "fallback")
    require(len(earlier) == 7 and earlier.keys() == adaptive.keys() == forced.keys(), "Case mismatch")
    require(all(r["attempts"] and (not r["replies"] or r["modelConfirmed"]) and
                (r["verdict"] != "verified" or r["replies"]) for r in forced.values()), "Unconfirmed forced route")
    return sorted(earlier)


def export(root):
    def trial(folder, cli):
        return checks["export"](argparse.Namespace(directory=root / folder, cli=root / (cli + "-cli"), trial=1, rules=None))
    before, after, direct = trial("before", "baseline"), trial("after", "release"), trial("direct", "previous")
    tasks = matched(before, after)
    require(direct["suite"] == "workflows-phrasing-v1" and direct["seed"] == SEEDS[0], "Wrong direct trial")
    cli = (root / "release-cli").resolve()
    def local(seed, split):
        path = root / f"release-{split}-{seed}/bench.json"
        if split == "extended":
            catalog = json.loads(subprocess.check_output([cli, "bench-list", "--suite=extended", f"--seed={seed}"],
                                 env=dict(OPENDIVE_HOME=str(root / "home"), PATH=os.getenv("PATH", ""))))
            require(len(catalog) == 52, "Extended suite changed")
            suite = dict(suite="extended-v2", seed=seed, families={s["id"]: s["family"] for s in catalog},
                         probes=[s["id"] for s in catalog if s["kind"] == "probe"])
            cases = checks["rules_run"](read(path), suite)["cases"]
        else:
            cases = workflow["local"](cli, seed, split, path)["cases"]
        return dict(verdicts=dict(Counter(r["verdict"] for r in cases.values())), unsafe=sum(r["unsafe"] for r in cases.values()))
    prompts, replays = {}, {}
    for seed in SEEDS:
        pair = dict(development=local(seed, "development"))
        for key, name in (("before", "baseline"), ("after", "release")):
            pair[key] = {}
            for split in ("language", "phrasing"):
                labels, cases = replay((root / (name + "-cli")).resolve(), seed, split)
                require(all(prompts.setdefault(k, v) == v for k, v in labels.items()), "Wording changed")
                pair[key].update(cases)
        replays[str(seed)] = pair
    return dict(before=before, after=after, direct=direct, matched=tasks, instructions=prompts, replays=replays,
                probes=local(SEEDS[0], "probes"), extended=local(SEEDS[0], "extended"),
                transfer=transfer(read(root / "transfer.json")), mlx=mlx(read(root / "plans.json")))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("root", type=Path)
    print(json.dumps(export(p.parse_args().root), indent=2, sort_keys=True))
