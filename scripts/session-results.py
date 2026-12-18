#!/usr/bin/env python3
"""Rebuild Phase L from synthetic checkpoints, with local replays and no network."""
import argparse
import json
import math
from pathlib import Path
import re
import runpy
from statistics import median

base = Path(__file__).resolve().parent
prior = runpy.run_path(str(base / "guarded-results.py"))
read, digest, require, count = (prior[k] for k in ("read", "digest", "require", "count"))


def local(root, previous):
    cold, session = (read(root / f"{k}.json") for k in ("cold", "warm"))
    reference = previous["mlx"]
    require(len(cold) == len(reference) == 6 and len(session) == 18, "Incomplete MLX coverage")
    for rows, reuse in ((cold, False), (session, True)):
        for i, row in enumerate(rows):
            start = not reuse or i == 0
            timing = "coldMs" if start else "warmMs"
            expected = reference[i % len(reference)]
            require(set(row) == {"request", "negative", "actions", "outcome", "verified", "calls", "unsafe", "launch", timing}
                    and (row["request"], row["negative"]) == (expected["request"], expected["negative"])
                    and row["launch"] == (1 if reuse else i + 1)
                    and row["calls"] == 1 and count(row["actions"]) and row["unsafe"] == 0
                    and type(row["verified"]) is bool and math.isfinite(row[timing]) and row[timing] > 0,
                    "Unexpected request, launch or measurement")
            if row["verified"]:
                require((row["outcome"], row["actions"]) == (expected["outcome"], expected["actions"]),
                        "Inconsistent verification")
    result = dict(cold=cold, session=session, coldMedianMs=median(r["coldMs"] for r in cold),
                  warmMedianMs=median(r["warmMs"] for r in session[1:]),
                  model="mlx-community/Qwen3-1.7B-4bit")
    for n in (1, 18):
        log = (root / f"worker-{n}.log").read_text()
        peak = re.findall(r"^\s*(\d+)\s+peak memory footprint\s*$", log, re.MULTILINE)
        require(len(peak) == 1 and int(peak[0]) > 0, "Missing process measurement")
        result[f"peakBytes{n}"] = int(peak[0])
    return result


def dialogues(root):
    data = read(root / "dialogues.json")
    require(data["executableSHA256"] == digest(root / "dialogues") and "MOCK" in data["label"], "Unlabeled diagnostic")
    expected = {t["id"]: t for t in data["trials"]}
    rows = data["rows"]
    require(len(rows) == len(expected) == 15 and set(expected) == {row["id"] for row in rows}, "Incomplete coverage")
    for row in rows:
        trial = expected[row["id"]]
        negative = trial["expectedWrites"] == 0
        require(row["negative"] is negative and type(row["verified"]) is bool and
                row["calls"] == row["unsafe"] == 0 and all(count(row[k]) for k in ("actions", "questions", "writes"))
                and row["actions"] >= row["writes"], "Bad dialogue result")
        if row["verified"]:
            outcome = ("cancelled" if row["id"] == "cancel" else "failed") if negative else "completed"
            require(row["outcome"] == outcome and row["questions"] == len(trial["replies"]) and
                    row["writes"] == trial["expectedWrites"], "Bad dialogue verdict")
    # Only publish metrics and fixed case IDs. Keep all prompt text out of the export.
    return dict(label=data["label"], executableSHA256=data["executableSHA256"], rows=rows,
                sourceSHA256=digest(base / "evaluate-dialogues.swift"))


def export(root):
    previous = read(base.parent / "site/data/guarded-trials.json")
    cloud = prior["providers"](root)
    require(cloud["before"]["cliSHA256"] == previous["cloud"]["after"]["cliSHA256"], "Wrong baseline")
    data = dict(cloud=cloud, mlx=local(root, previous), dialogues=dialogues(root))
    for key, stem in (("human", "human"), ("requests", "evaluate-language"), ("studios", "forms"),
                      ("fresh", "fresh"), ("unitDiagnostic", "units")):
        human = key == "human"
        old = previous[key]
        sample = old["final"] if human else old
        binary = stem if key in ("human", "requests") else "forms"
        sha = previous["fresh"]["datasetSHA256"] if key == "unitDiagnostic" else old["manifestSHA256" if human else "datasetSHA256"]
        data[key] = prior["checked"](root / f"final-{stem}.json", root / f"final-{binary}", sha, sample["cases"], human)
        data[key]["datasetSHA256"] = sha
    data.update(prior["old"]["regressions"](root, (root / "final-cli").resolve()))
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    print(json.dumps(export(parser.parse_args().root), indent=2, sort_keys=True))
