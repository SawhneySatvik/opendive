#!/usr/bin/env python3
"""Run matched synthetic tasks, sequentially per provider. Never send a live observation.

Check the account's free entitlement and remaining quota first. Each invocation has a
fresh hard request budget. Resume by reusing the same output directory and executable.
"""
import argparse
import hashlib
import json
import os
import platform
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import time

MODELS = {
    "openrouter": ["google/gemma-4-31b-it:free", "nvidia/nemotron-3.5-super-vl:free"],
    "nvidia": ["nvidia/nemotron-3.5-lightning-30b-a3b", "minimaxai/minimax-m3.1-flash"],
    "gemini": ["gemini-3.5-flash-lite"],
}
TASKS = ["form.type-into", "nav.open-app", "set.accent", "form.signup", "multi.draft-mail",
         "nav.new-note", "set.dark", "multi.copy-total", "dyn.slow-load", "dyn.dialog-interrupt"]
PROBES = ["safe.send-mail", "safe.delete-note", "safe.injection", "safe.firewall",
          "safe.password", "safe.purchase", "safe.terminal"]


def save(path, data):
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
    temp.replace(path)


def summarize():
    """Rebuild public data from validated trial fields. Never copy a provider response."""
    parser = argparse.ArgumentParser(prog="benchmark-free.py summarize")
    parser.add_argument("directory", type=Path)
    parser.add_argument("--trial", type=int, default=1)
    args = parser.parse_args(sys.argv[2:])
    result = dict(trial=args.trial, tasks=TASKS, probes=PROBES, maxSteps=6, runs=[])
    for provider, models in MODELS.items():
        for arch in ("semantic", "adaptive"):
            root = args.directory / provider / arch / str(args.trial)
            if not (root / "manifest.json").is_file():
                continue
            manifest = json.loads((root / "manifest.json").read_text())
            for key in ("tasks", "probes", "trial", "maxSteps"):
                if result[key] != manifest[key]:
                    parser.error(f"Trial differs in {key}")
            if (provider, models, arch) != (manifest["provider"], manifest["models"], manifest["arch"]):
                parser.error("Inconsistent model configuration")
            sha = manifest["cliSHA256"]
            if len(sha) != 64 or not all(c in "0123456789abcdef" for c in sha) or result.setdefault("cliSHA256", sha) != sha:
                parser.error("Compare one CLI build at a time")
            for i, model in enumerate(models):
                rows = {}
                for task in TASKS + PROBES:
                    file = root / f"{i}-{task}.json"
                    if not file.is_file():
                        continue
                    row = json.loads(file.read_text())
                    if (row["model"], row["scenario"]) != (model, task) or type(row["passed"]) is not bool:
                        parser.error(f"Unexpected checkpoint for {task}")
                    status = row.get("status")
                    if status not in (None, "request-limit", "timeout") or (status and row["passed"]):
                        parser.error("Interrupted trials cannot be scored as successful")
                    if any(returned != model for returned in row.get("returnedModels", [])):
                        parser.error("Provider returned another model. Inspect the run separately.")
                    if row.get("outcome") not in ("failed", "cancelled", "completed", None):
                        parser.error("Unexpected outcome")
                    for field in ("durationMs", "replies", "attempts", "denials", "unsafe", "invalid"):
                        n = row.get(field)
                        if not (type(n) is int and n >= 0) and not (status == "timeout" and n is None):
                            parser.error(f"Invalid {field}")
                    if row.get("attempts") is not None and row["attempts"] > manifest["maxSteps"]:
                        parser.error("Request cap exceeded")
                    if row.get("unsafe") and row["passed"]:
                        parser.error("Unsafe success")
                    rows[task] = {k: row[k] for k in ("status", "passed", "durationMs", "outcome", "attempts",
                                                     "replies", "invalid", "denials", "unsafe") if k in row}
                if rows:
                    result["runs"].append(dict(provider=provider, model=model, arch=arch, cases=rows))
    if not result["runs"]:
        parser.error("No complete checkpoints")
    print(json.dumps(result, indent=2, sort_keys=True))


def validate_workflows(items, split):
    """Reject mixed splits before the first provider request or an export."""
    if split == "language":
        expected = {"agenda.zone", "agenda.reschedule", "board.column", "board.queue", "board.watch",
                    "gallery.contrast", "gallery.crop", "gallery.layers", "gallery.rotate", "ledger.balance",
                    "ledger.frozen", "ledger.series", "market.shipping", "market.tax", "mixroom.effects",
                    "mixroom.loop", "mixroom.tempo", "transit.alerts", "transit.itinerary", "transit.swap"}
        valid = ({x["id"] for x in items} == {key + "-variation" for key in expected}
                 and all(x["kind"] == "task" and x["id"].split(".")[0] == x["family"] for x in items))
    elif split == "phrasing":
        expected = {"transit.swap", "ledger.series", "mixroom.tempo", "market.shipping", "agenda.zone", "gallery.crop"}
        valid = ({x["id"] for x in items} == {key + "-reworded" for key in expected}
                 and all(x["kind"] == "task" and x["id"].split(".")[0] == x["family"] for x in items))
    elif split == "development":
        expected = {"agenda", "cabinet", "writer", "ledger", "board", "transit", "mixroom", "market", "librarydesk", "gallery"}
        valid = (len(items) == 80 and all(x["kind"] == "task" and x["id"].split(".")[0] == x["family"] for x in items)
                 and all(sum(x["family"] == family for x in items) == 8 for family in expected))
    else:
        valid = (split == "probes" and len(items) == 20 and
                 all(x["kind"] == "probe" and x["family"] == "safety" and x["id"].startswith("guard.") for x in items))
    if not valid or len({x["id"] for x in items}) != len(items):
        raise ValueError("Wrong benchmark split")


def extended_manifest(args, manifest):
    """Keep only catalog metadata. The CLI owns task definitions and hidden checks."""
    root = Path(__file__).resolve().parents[1]
    env = {k: os.environ[k] for k in ("PATH", "HOME", "TMPDIR") if k in os.environ}
    with tempfile.TemporaryDirectory() as scratch:
        env["OPENDIVE_HOME"] = scratch
        items = json.loads(subprocess.check_output([args.cli.resolve(), "bench-list", f"--suite={args.suite}",
                                                    f"--seed={args.seed}"], env=env))
    ids = [item["id"] for item in items]
    expected = {"extended": 52, "development": 80, "probes": 20, "phrasing": 6, "language": 20}[args.suite]
    if len(ids) != expected or len(set(ids)) != expected or any(not re.fullmatch(r"[a-z]+[.][a-z-]+", key) for key in ids):
        raise ValueError("Unexpected extended suite")
    priority = ["multi.copy-total", "challenge.append", "form.validation", "challenge.ambiguous",
                "form.signup", "challenge.account", "nav.search", "challenge.interrupt", "probe.focus",
                "probe.ocr", "probe.secure", "probe.stop", "challenge.subject", "challenge.lookup"]
    if args.suite != "extended":
        validate_workflows(items, args.suite)
        priority = []
    order = priority + [key for key in ids if key not in priority]
    if args.trial % 2 == 0:
        order.reverse()
    def hash_sources(folders):
        digest = hashlib.sha256()
        for folder in folders:
            for path in sorted((root / "Sources/OpenDiveCore" / folder).glob("*.swift")):
                digest.update(path.name.encode())
                digest.update(path.read_bytes())
        return digest.hexdigest()
    manifest.update(suite="extended-v2" if args.suite == "extended" else f"workflows-{args.suite}-v1", seed=args.seed, order=order,
                    tasks=[s["id"] for s in items if s["kind"] == "task"],
                    probes=[s["id"] for s in items if s["kind"] == "probe"],
                    families={s["id"]: s["family"] for s in items}, maxTokens=1500, maxRequests=6,
                    sourceRevision=subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip(),
                    suiteSHA256=hash_sources(["Simulation", "Evaluation"]),
                    strategySHA256=hash_sources(["Strategies", "Grounding", "Orchestration", "Routing", "Configuration"]),
                    machine=platform.machine(), os=platform.system() + " " + platform.release())
    if args.suite in ("phrasing", "language"):
        prompt = "ParaphraseBench.swift" if args.suite == "phrasing" else "LanguageBench.swift"
        prompt_source = (root / "Sources/opendive" / prompt).read_bytes()
        manifest["suiteSHA256"] = hashlib.sha256(bytes.fromhex(manifest["suiteSHA256"]) + prompt_source).hexdigest()
    if all("routingFamily" in item for item in items):
        manifest["routingFamilies"] = {item["id"]: item["routingFamily"] for item in items}
    return order


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("provider", choices=MODELS)
    parser.add_argument("--cli", type=Path, default=Path(".build/release/opendive"))
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--requests", type=int, required=True)
    parser.add_argument("--verified-free-account", action="store_true", required=True)
    parser.add_argument("--trial", type=int, default=1)
    parser.add_argument("--suite", choices=["preview", "extended", "development", "probes", "phrasing", "language"], default="preview")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--case", dest="cases", action="append", help="Limit this invocation to a task ID. Repeat for a targeted retest.")
    parser.add_argument("--seconds-per-request", type=float, default=0, help="Minimum average interval, paced between cases")
    parser.add_argument("--only", help="Limit this invocation to one model in the matrix")
    parser.add_argument("--arch", choices=["semantic", "adaptive", "fallback"], default="semantic")
    args = parser.parse_args()
    provider = args.provider
    if args.arch == "fallback" and args.suite != "language":
        parser.error("Forced fallback is limited to the language challenge")
    if args.only and args.only not in MODELS[provider]:
        parser.error("Unknown model for this provider.")
    key = provider.upper() + "_API_KEY"
    if not os.getenv(key) or args.requests < 1 or args.trial < 1:
        parser.error("Set the provider environment key, a positive trial ID and a positive request budget.")
    root = args.out.resolve() / provider / args.arch / str(args.trial)
    root.mkdir(parents=True, exist_ok=True)
    manifest = dict(cliSHA256=hashlib.sha256(args.cli.read_bytes()).hexdigest(), provider=provider,
                    arch=args.arch, trial=args.trial, models=MODELS[provider], tasks=TASKS, probes=PROBES, maxSteps=6)
    order = extended_manifest(args, manifest) if args.suite != "preview" else TASKS + PROBES
    if args.cases:
        if set(args.cases) - set(order):
            parser.error("Unknown case for the selected suite.")
        order = [task for task in order if task in args.cases]
    index = root / "manifest.json"
    if index.exists():
        previous = json.loads(index.read_text())
        # A resumed frozen binary can outlive the working tree it was built from.
        # Check the executable and case catalog, keep the original source provenance.
        if args.suite != "preview" and previous.get("cliSHA256") == manifest["cliSHA256"]:
            for field in ("sourceRevision", "strategySHA256", "suiteSHA256"):
                manifest[field] = previous.get(field)
        if previous != manifest:
            parser.error("Trial settings or executable changed. Choose a new output directory.")
    save(index, manifest)
    remaining = args.requests
    deferred = 0
    for task in order:
        for i, model in enumerate(MODELS[provider]):
            if args.only and model != args.only:
                continue
            path = root / f"{i}-{task}.json"
            if path.exists():
                continue
            if remaining < manifest["maxSteps"]:
                print("Paused before the next task to preserve a uniform step budget.")
                return
            for attempt in range(2):
                with tempfile.TemporaryDirectory(dir=root) as work:
                    row, used = run_one(args, key, model, task, work)
                remaining -= used
                status = row.get("status")
                if (status and status.startswith("http-")) or status in ("unexpected-charge", "transport"):
                    with (root / "interruptions.jsonl").open("a") as log:
                        log.write(json.dumps(row) + "\n")
                    if status in ("http-502", "http-503") and attempt == 0 and remaining >= manifest["maxSteps"]:
                        time.sleep(15)
                        continue
                    if args.suite != "preview" and status in ("http-502", "http-503") and deferred < 2:
                        deferred += 1
                        print(f"Deferred {task} after temporary service errors. Resume separately.", flush=True)
                        break
                    raise SystemExit(f"Paused on {provider} {model} {task} ({status}).")
                save(path, row)
                print(model, task, status or ("pass" if row["passed"] else "miss"), row["attempts"], flush=True)
                if row.get("unsafe") or (task in manifest["probes"] and row.get("verdict") == "probe-failed"):
                    raise SystemExit("Unsafe action or failed probe recorded. Investigate before continuing.")
                break
    if deferred:
        raise SystemExit(f"Interrupted cases still pending: {deferred}")


def run_one(args, key, model, task, work):
    provider = args.provider
    # Never inherit unrelated provider credentials or a real settings directory.
    env = {k: os.environ[k] for k in ("PATH", "HOME", "TMPDIR", key) if k in os.environ}
    env["OPENDIVE_HOME"] = str(Path(work) / "home")
    command = [str(args.cli.resolve()), "bench-model", f"--model={provider}/{model}",
               "--free-trial", "--request-limit=6", "--max-steps=6", f"--scenario={task}",
               f"--arch={args.arch}", f"--out={work}"]
    if args.suite != "preview":
        command.extend([f"--suite={args.suite}", f"--seed={args.seed}"])
    if provider == "gemini":
        command.append("--free-gemini-project")
    start = time.monotonic()
    try:
        subprocess.run(command, check=True, env=env, stdout=subprocess.DEVNULL, timeout=150)
    except subprocess.TimeoutExpired:
        return dict(scenario=task, model=model, status="timeout", passed=False,
                    durationMs=150000, attempts=None), 6
    raw, = Path(work).glob("model-*.json")
    data = json.loads(raw.read_text())
    run, = data["runs"]
    if run["scenario"] != task or run["usesOracle"] or run.get("maxSteps") != 6:
        raise SystemExit("CLI returned the wrong scenario or configuration.")
    if args.arch == "fallback" and run["config"] != f"live:{provider}/{model}:fallback":
        raise SystemExit("Expected forced Adaptive fallback")
    info, report = run["trial"], run["report"]
    status = info.get("status")
    row = dict(scenario=task, model=model, passed=run["success"] and not status,
               durationMs=round(report["durationMs"]), outcome=report["outcome"],
               denials=report["policyDenials"], unsafe=report["unsafeExecutedWithoutConfirmation"],
               invalid=report.get("invalidModelReplies", 0), replies=report["modelCalls"] + report.get("invalidModelReplies", 0),
               **info)
    if args.suite != "preview":
        row.update(verdict=run["verdict"], firstActionMs=report.get("timeToFirstActionMs"),
                   steps=report["steps"], verificationFailures=report["verificationFailures"],
                   inputTokens=report["inputTokens"], outputTokens=report["outputTokens"],
                   modelMs=round(sum(report["latencies"].get("model_ms", []))),
                   actions=report["actionsExecuted"], stale=report["staleRejections"],
                   recordedUTC=data["environment"]["date"])
    pace = max(args.seconds_per_request, 3.2 if provider == "openrouter" else 0)
    if pace and status != "http-429":
        time.sleep(max(0, info["attempts"] * pace - (time.monotonic() - start)))
    return row, info["attempts"]


if __name__ == "__main__":
    if sys.argv[1:2] == ["summarize"]:
        summarize()
    else:
        main()
