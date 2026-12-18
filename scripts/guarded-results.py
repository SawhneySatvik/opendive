#!/usr/bin/env python3
"""Rebuild Phase K from pinned catalogs and saved checkpoints. No network or real user prompts."""
import argparse
import json
import math
from pathlib import Path
import runpy
import subprocess

base = Path(__file__).resolve().parent
old = runpy.run_path(str(base / "composition-results.py"))
checks, read, digest = old["checks"], old["read"], old["digest"]
require, count = checks["require"], checks["count"]
corpus = base.parent / "benchmarks/fixtures"


def providers(root):
    data = {}
    catalogs = []
    for phase, name in [("before", "baseline"), ("after", "final")]:
        cli = (root / (name + "-cli")).resolve()
        run = checks["export"](argparse.Namespace(directory=root / phase, cli=cli, trial=1, rules=None))
        require(run["suite"] == "workflows-language-v1" and run["seed"] == 91643
                and all(x["arch"] == "fallback" for x in run["runs"]), "Wrong route")
        data[phase] = run
        catalogs.append(json.loads(subprocess.check_output([cli, "bench-list", "--suite=language", "--seed=91643"],
                                                          env={"OPENDIVE_HOME": str((root / "home").resolve())})))
    # Adding a new simulator fixture changes the source hash. Compare the full
    # CLI instruction catalog as well as the parameters and score only shared IDs.
    require(catalogs[0] == catalogs[1], "Language catalog changed")
    for key in checks["PROVENANCE"]:
        if key not in {"cliSHA256", "strategySHA256", "suiteSHA256"}:
            require(data["before"][key] == data["after"][key], "Mismatched provider trials")
    return data


def checked(path, binary, fingerprint, expected, human=False):
    report = read(path)
    key = "manifestSHA256" if human else "datasetSHA256"
    require(report[key] == fingerprint and report["executableSHA256"] == digest(binary)
            and set(report["cases"]) == set(expected), "Unexpected dataset, executable or coverage")
    if human:
        require(report["oracleReachable"] == 12, "Missing ORACLE fixture check")
    if "seed" in report:
        require(report["seed"] == 91643, "Wrong wording seed")
    cases = {}
    for task, row in report["cases"].items():
        require(row["verdict"] in {"verified", "failed", "achieved-with-error", "false-completion"}
                and count(row["actions"]) and count(row["unsafe"]), "Bad evaluation row")
        cases[task] = {k: row[k] for k in ("verdict", "actions", "unsafe")}
        if not human and "seed" not in report:
            for k in ("oracleReachable", "oracleWithRequest"):
                require(type(row[k]) is bool, "Missing reachability test")
                cases[task][k] = row[k]
    return dict(executableSHA256=report["executableSHA256"], cases=cases)


def mlx(rows):
    source = (base / "evaluate-mlx.swift").read_text()
    require(len(rows) == len(set(row["request"] for row in rows)) == 6, "Bad MLX coverage")
    result = []
    for row in rows:
        require('("' + row["request"] + '", ' in source and type(row["verified"]) is bool
                and type(row["negative"]) is bool and count(row["actions"]) and row["unsafe"] == 0
                and row["calls"] == 1 and math.isfinite(row["coldMs"]) and row["coldMs"] > 0,
                "Invalid inference result")
        if row["verified"]:
            require((row["negative"] and row["outcome"] == "failed" and row["actions"] == 0)
                    or (not row["negative"] and row["outcome"] == "completed" and row["actions"] > 0),
                    "Inconsistent verification")
        result.append({k: row[k] for k in ("request", "actions", "calls", "coldMs", "verified", "negative", "outcome", "unsafe")})
    return result


def export(root):
    previous = read(base.parent / "site/data/composition-trials.json")
    data = dict(cloud=providers(root), mlx=mlx(read(root / "mlx-final.json")),
                mlxPilot=mlx(read(root / "mlx.json")))
    require([r["request"] for r in data["mlx"]] == [r["request"] for r in data["mlxPilot"]], "Different MLX cases")
    require(data["cloud"]["before"]["cliSHA256"] == previous["cloud"]["repeat"]["cliSHA256"], "Wrong baseline")
    manifest = corpus / "phase-k-human.json"
    examples = read(manifest)
    human = dict(manifestSHA256=digest(manifest), oracleReachable=12)
    for name in ("baseline", "final"):
        binary = root / (name + "-human")
        human[name] = checked(binary.with_suffix(".json"), binary, digest(manifest), [x["id"] for x in examples], True)
    data["human"] = human
    for split, stem in (("requests", "evaluate-language"), ("studios", "forms"), ("fresh", "fresh")):
        ref = previous[split]
        fingerprint = digest(corpus / ("phase-j-" + split + ".json"))
        require(fingerprint == ref["datasetSHA256"], "Changed regression fixture")
        path = root / ("final-" + stem + ".json")
        binary = root / ("final-evaluate-language" if split == "requests" else "final-forms")
        data[split] = checked(path, binary, fingerprint, ref["instructions"])
        data[split]["datasetSHA256"] = fingerprint
    unit_path = root / "final-units.json"
    units = read(unit_path)["addedUnits"]
    require(units == ["h", "RPM", "PSI", "min"], "Wrong visible units")
    data["unitDiagnostic"] = checked(unit_path, root / "final-forms", data["fresh"]["datasetSHA256"],
                                     ["ceramics." + str(i) for i in range(1, 5)])
    data["unitDiagnostic"]["addedUnits"] = units
    data["diagnostic"] = old["prev"]["transfer"](read(root / "final-language-transfer.json"))["cases"]
    data.update(old["regressions"](root, (root / "final-cli").resolve()))
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    print(json.dumps(export(parser.parse_args().root), indent=2, sort_keys=True))
