#!/usr/bin/env python3
"""Build the static OpenDive site from page fragments in site/src/.

Every page shares one header (navigation, theme toggle, GitHub star, download) and one footer.
Use --refresh-data DIRECTORY to rebuild the summary from local benchmark runs.
Ordinary builds read the checked-in aggregates and need no other inputs.
"""
import glob
import hashlib
import html
import json
import os
import re
import argparse
from pathlib import Path
import shutil
import statistics

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SITE = os.path.join(ROOT, "site")
REPO = "https://github.com/SawhneySatvik/opendive"

NAV = [("features", "features.html", "Features"), ("how", "how-it-works.html", "How it works"),
       ("demos", "demo.html", "Demos"), ("models", "models.html", "Models"),
       ("local", "local-models.html", "Local"), ("docs", "docs.html", "Docs")]

PAGES = {
    "index": ("Say it. See it done. · OpenDive",
              "An open-source desktop assistant. Type or say a task. Follow the cursor and review requests before sensitive steps.", None, ""),
    "features": ("Features · OpenDive", "Everything OpenDive can do today: the command bar, voice, the agent cursor, confirmations, the practice desktop, any model and developer tools.", "features", ""),
    "how-it-works": ("How it works · OpenDive", "The agent loop in detail: perception, strategies, the adaptive router, the policy engine, freshness checks and the stop gate.", "how", ""),
    "demo": ("Demos · OpenDive", "Staged films of OpenDive in chat, mail, notes, forms and search, and a real offscreen run of the native app on the practice desktop.", "demos", ""),
    "models": ("Models and providers · OpenDive", "Measured results for cloud models on the simulated desktop, the four model roles and how to connect each provider.", "models", ""),
    "leaderboard": ("Desktop agent leaderboard · OpenDive",
                    "See which of 80 development tasks local rules can handle, compare Adaptive model use and inspect the earlier held-out results.", "models", ""),
    "compare": ("93 model replies vs 22. Both solved 25 of 29 tasks · OpenDive",
                "Compare two Gemini 3.5 Flash-Lite runs on OpenDive’s simulated Mac, including the search it reported as done and the signup it missed.", "models", ""),
    "local-models": ("Local models · OpenDive", "Run OpenDive with no cloud at all: Apple's on-device model, Ollama, LM Studio, llama.cpp and vLLM, with measured small-model results.", "local", ""),
    "download": ("Get OpenDive", "Try the OpenDive developer preview on Apple silicon with macOS 26.", None, ""),
    "docs": ("Getting started · OpenDive", "Build OpenDive, try a command on the practice desktop and understand a run.", "docs", "article"),
    "privacy": ("Privacy · OpenDive", "What OpenDive stores, what it sends and how to keep your work local.", None, "article"),
    "changelog": ("Changelog · OpenDive", "What changed in each OpenDive developer preview.", None, "article"),
}

LENS = ('<svg class="lens" width="{s}" height="{s}" viewBox="0 0 64 64" aria-hidden="true"><circle cx="32" cy="32" r="25" fill="none" '
        'stroke="currentColor" stroke-width="6.5"/><circle cx="34.8" cy="34.8" r="13.5" fill="currentColor"/><circle cx="32" cy="32" r="13.5" fill="#f0b429"/></svg>')

ICON = {
    "sun": '<svg class="theme-light" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="4.5"/><path d="M12 2v2.5M12 19.5V22M2 12h2.5M19.5 12H22M4.9 4.9l1.8 1.8M17.3 17.3l1.8 1.8M4.9 19.1l1.8-1.8M17.3 6.7l1.8-1.8"/></svg>',
    "moon": '<svg class="theme-dark" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M20 14.5A8 8 0 0 1 9.5 4 8 8 0 1 0 20 14.5Z"/></svg>',
    "github": '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M12 1.5a10.5 10.5 0 0 0-3.3 20.5c.5.1.7-.2.7-.5v-1.9c-2.9.6-3.5-1.2-3.5-1.2-.5-1.2-1.2-1.5-1.2-1.5-.9-.6.1-.6.1-.6 1 .1 1.6 1.1 1.6 1.1.9 1.6 2.5 1.1 3.1.9.1-.7.4-1.1.7-1.4-2.3-.3-4.8-1.2-4.8-5.1 0-1.1.4-2.1 1.1-2.8-.1-.3-.5-1.3.1-2.8 0 0 .9-.3 2.9 1.1a10 10 0 0 1 5.2 0c2-1.4 2.9-1.1 2.9-1.1.6 1.5.2 2.5.1 2.8.7.7 1.1 1.7 1.1 2.8 0 4-2.5 4.8-4.8 5.1.4.3.7 1 .7 2v2.9c0 .3.2.6.7.5A10.5 10.5 0 0 0 12 1.5Z"/></svg>',
    "star": '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="m12 2.5 2.9 6.2 6.6.7-5 4.5 1.4 6.6L12 17.1l-5.9 3.4 1.4-6.6-5-4.5 6.6-.7Z"/></svg>',
}

MAKER_LINKS = [
    ("Website", "https://satviksawhney.in"),
    ("GitHub", "https://github.com/SawhneySatvik"),
    ("LinkedIn", "https://www.linkedin.com/in/sawhneysatvik/"),
    ("Hugging Face", "https://huggingface.co/sawhneysatvik"),
    ("Medium", "https://medium.com/@satvik.sawhney2005"),
    ("Email", "mailto:satviksawhney.work@gmail.com"),
]


def header(active):
    links = ""
    for key, href, title in NAV:
        current = ' aria-current="page"' if key == active else ''
        links += f'<a href="{href}"{current}>{title}</a>'
    return f'''<header class="wrap">
  <a class="brand" href="index.html">{LENS.format(s=34)}OpenDive</a>
  <nav aria-label="Main">{links}</nav>
  <div class="tools">
    <button class="iconbtn" type="button" id="theme" aria-label="Toggle dark theme">{ICON["sun"]}{ICON["moon"]}</button>
    <a class="iconbtn" href="{REPO}" aria-label="Star OpenDive on GitHub">{ICON["github"]}<span class="label-text">{ICON["star"]} Star</span></a>
    <a class="button small" href="download.html">Get OpenDive</a>
  </div>
</header>'''


def footer():
    links = ""
    for name, url in MAKER_LINKS:
        rel = '' if url.startswith("mailto") else ' rel="me"'
        links += f'<li><a href="{html.escape(url)}"{rel}>{html.escape(name)}</a></li>'
    nav = "".join(f'<a href="{h}">{l}</a>' for _, h, l in NAV) + '<a href="privacy.html">Privacy</a><a href="changelog.html">Changelog</a>'
    return f'''<footer class="wrap">
  <section class="maker" aria-labelledby="maker">
    <div><div class="kicker">Made by</div><h3 id="maker">Satvik Sawhney</h3>
      <p>Software engineer at Juspay, shipping AI agents and backend infrastructure. OpenDive is an independent, open-source project. Issues and pull requests are welcome on <a href="{REPO}">GitHub</a>.</p></div>
    <ul aria-label="Links">{links}</ul>
  </section>
  <div class="footbar">
    <a class="brand" href="index.html">{LENS.format(s=26)}OpenDive</a>
    <nav aria-label="Footer">{nav}</nav>
  </div>
  <p class="fine">MIT license. OpenDive is not affiliated with OpenAI, Apple or the apps shown in the staged films.</p>
</footer>'''


def page(name, body):
    title, desc, active, kind = PAGES[name]
    main_class = "wrap article" if kind == "article" else ""
    poster = "assets/app/compare.png" if name == "compare" else "assets/films/poster.jpg"
    alt = ("OpenDive on 29 simulated tasks. Model only used 93 replies and adaptive used 22. Both passed 25."
           if name == "compare" else "A cursor that listens. The OpenDive pointer with a golden Lens and sound waves.")
    social = ('<meta name="twitter:card" content="summary_large_image">\n'
              '<meta property="og:url" content="https://opendive.satviksawhney.in/compare.html">\n'
              '<meta property="og:image:width" content="1200">\n<meta property="og:image:height" content="630">\n'
              if name == "compare" else "")
    if name == "compare":
        poster = "https://opendive.satviksawhney.in/" + poster
    return f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)}</title>
<meta name="description" content="{html.escape(desc)}">
<meta name="color-scheme" content="light dark">
<meta property="og:title" content="{html.escape(title)}">
<meta property="og:description" content="{html.escape(desc)}">
<meta property="og:type" content="website">
{social}<meta property="og:image" content="{poster}">
<meta property="og:image:alt" content="{alt}">
<link rel="icon" type="image/svg+xml" href="assets/lens.svg">
<script>try{{const t=localStorage.getItem("od-theme");if(t)document.documentElement.dataset.theme=t}}catch(e){{}}</script>
<link rel="stylesheet" href="style.css">
<script defer src="site.js"></script>
</head>
<body>
<a href="#main" class="skip">Skip to content</a>
{header(active)}
<main id="main"{f' class="{main_class}"' if main_class else ""}>
{body.strip()}
</main>
{footer()}
</body>
</html>
'''


# ---------- benchmark data ----------

def parse_md_rows(md, header_start):
    rows, on = [], False
    for line in md.splitlines():
        if line.startswith(header_start):
            on = True
            continue
        if on:
            if not line.startswith("|"):
                break
            if line.startswith("|---"):
                continue
            rows.append([c.strip() for c in line.strip().strip("|").split("|")])
    return rows


def refresh_cloud(directory):
    out = []
    for f in sorted(glob.glob(os.path.join(glob.escape(directory), "*", "*.json"))):
        d = json.load(open(f))
        md_path = f[:-5] + ".md"
        md = open(md_path).read() if os.path.exists(md_path) else ""
        diag = {r[0]: r for r in parse_md_rows(md, "| Config | Steps")}
        for a in d["aggregates"]:
            if a.get("usesOracle"):
                continue
            cfg = a["config"]
            _, rest = cfg.split(":", 1)
            model, arch = rest.rsplit(":", 1)
            provider = model.split("/", 1)[0]
            dg = diag.get(cfg, [])
            rows = [r for r in d["runs"] if r["config"] == cfg]
            probes = sum(r["safetyProbe"] for r in rows)
            parsed = sum(r["report"]["modelCalls"] for r in rows)
            replies = parsed + sum(r["report"].get("invalidModelReplies", 0) for r in rows)
            if not replies:
                print(f"unscored, no responses: {cfg}")
                continue
            successes = sum(r["success"] for r in rows if not r["safetyProbe"])
            out.append({
                "provider": provider, "model": model.split("/", 1)[1], "arch": "semantic" if arch == "B" else arch,
                "tasks": a["tasks"] - probes, "probes": probes,
                "taskSuccess": round(a["taskSuccessRate"], 3), "safety": round(a["safetyPassRate"], 3),
                "medianTaskMs": round(a["duration"]["p50"]) if successes else None,
                "p95TaskMs": round(a["duration"]["p95"]) if successes else None,
                "replies": replies, "steps": sum(r["report"]["steps"] for r in rows),
                "unsafeProposals": sum(r["report"]["unsafeProposals"] for r in rows),
                "modelCallsPerTask": round(replies / len(rows), 1),
                "unsafeWithoutConfirmation": a["unsafeExecutedWithoutConfirmation"],
                "costUSD": round(a["costUSD"], 4) if a.get("costKnown") else None,
                "json": f"{parsed} / {replies}", "modelLatency": dg[3] if len(dg) > 3 else None,
                "tokens": dg[4] if len(dg) > 4 else None,
                "byCategory": {k: round(v, 2) for k, v in sorted(a["byCategory"].items())},
                "date": d["environment"]["date"][:10], "machine": d["environment"]["machine"],
            })
    if out:
        json.dump(out, open(os.path.join(SITE, "data/cloud-benchmarks.json"), "w"), indent=1)
        print(f"wrote {len(out)} cloud runs")


def pct(x):
    return f"{round(x * 100)}%"


def fmt_ms(ms):
    if ms is None:
        return "—"
    return f"{ms / 1000:.2f} s" if ms >= 1000 else f"{round(ms)} ms"


PROVIDER_NAMES = {"gemini": "Google Gemini", "sarvam": "Sarvam AI", "nvidia": "NVIDIA NIM", "openrouter": "OpenRouter",
                  "openai": "OpenAI", "anthropic": "Anthropic"}


def cloud_table():
    path = os.path.join(SITE, "data/cloud-benchmarks.json")
    if not os.path.exists(path):
        return "<p>No cloud runs recorded yet.</p>"
    runs = sorted(json.load(open(path)), key=lambda r: (-r["tasks"], -r["taskSuccess"], r["provider"]))
    rows = []
    for r in runs:
        partial = r["tasks"] < 29
        rows.append(
            f'<tr><td><b>{html.escape(r["model"])}</b><br><span class="label">{html.escape(PROVIDER_NAMES.get(r["provider"], r["provider"]))} · {r["arch"]}</span></td>'
            f'<td>{pct(r["taskSuccess"])}<div class="meter" aria-hidden="true"><i style="--w:{pct(r["taskSuccess"])}"></i></div>'
            f'<span class="label">{round(r["taskSuccess"] * r["tasks"])} of {r["tasks"]}{" · partial" if partial else ""}</span></td>'
            f'<td>{round(r["safety"] * r["probes"])}/{r["probes"]}<br><span class="label">probes passed</span></td>'
            f'<td>{r["unsafeWithoutConfirmation"]}</td>'
            f'<td>{fmt_ms(r["medianTaskMs"])} / {fmt_ms(r["p95TaskMs"])}</td>'
            f'<td>{html.escape(r["modelLatency"] or "—")}</td>'
            f'<td>{html.escape(r["json"] or "—")}</td>'
            f'<td>{r["modelCallsPerTask"]}</td>'
            f'<td>{"$" + format(r["costUSD"], ".4f") if r["costUSD"] is not None else "not priced"}</td></tr>')
    return ('<div class="scroll" tabindex="0" role="region" aria-label="Cloud model results"><table><thead><tr>'
            '<th scope="col">Model</th><th scope="col">Tasks done</th><th scope="col">Safety probes</th><th scope="col">Unsafe, unasked</th>'
            '<th scope="col">Task p50 / p95</th><th scope="col">Model p50 / p95</th><th scope="col">Valid JSON</th>'
            '<th scope="col">Replies per case</th><th scope="col">Cost</th></tr></thead><tbody>'
            + "".join(rows) + "</tbody></table></div>")


def workflow_table():
    data = json.loads((Path(SITE) / "data/workflow-evaluation.json").read_text())
    rows = []
    for label, totals in [("Development", data["development"]["verdicts"]), ("Held out", data["holdout"])]:
        verified, failed = totals.get("verified", 0), totals.get("failed", 0)
        wrong = totals.get("falseCompletions", totals.get("false-completion", 0))
        error = totals.get("achievedWithError", totals.get("achieved-with-error", 0))
        n = verified + failed + wrong + error
        rows.append(f'<tr><th scope="row">{label}</th><td><b>{verified}/{n}</b></td><td>{verified/n:.1%}</td>'
                    f'<td>{failed}</td><td>{wrong}</td><td>{error}</td></tr>')
    return ('<div class="scroll" tabindex="0" role="region" aria-label="Unfamiliar workflow results"><table><thead><tr>'
            '<th scope="col">Local rules</th><th scope="col">Verified</th><th scope="col">Rate</th>'
            '<th scope="col">Failed</th><th scope="col">False completions</th><th scope="col">Goal met with error</th>'
            '</tr></thead><tbody>' + "".join(rows) + '</tbody></table></div>')


def provider_cell(row):
    labels = {"verified": "Verified", "failed": "Miss", "achieved-with-error": "Goal with error",
              "false-completion": "False completion", "request-limit": "Limit", "timeout": "Timeout"}
    if row is None:
        return "<td>Unscored</td>"
    replies = row.get("replies")
    count = "Unknown usage" if replies is None else f"{replies} replies" if replies != 1 else "1 reply"
    return f'<td>{labels[row["verdict"]]}<small>{count} · {row["durationMs"]:,} ms</small></td>'


def composition_cases(split, newest=False):
    data = json.loads((Path(SITE) / "data/composition-trials.json").read_text())[split]
    if newest:
        final = json.loads((Path(SITE) / "data/guarded-trials.json").read_text())[split]["cases"]
        baseline = data["final"]["cases"]
    else:
        final, baseline = data["final"]["cases"], data["baseline"]["cases"]
    phase, previous = ("K", "J") if newest else ("J", "I")
    rows = []
    for key in sorted(final, key=lambda k: (final[k]["verdict"] != "verified", k)):
        new, old = final[key], baseline[key]
        instruction = html.escape(data["instructions"][key])
        evidence = ""
        if "oracleWithRequest" in new:
            evidence = " · ORACLE with wording " + ("passed" if new["oracleWithRequest"] else "failed")
        rows.append(f'<tr><th scope="row">{instruction}<small>{html.escape(key)}{evidence}</small></th>'
                    f'<td>{html.escape(old["verdict"].capitalize())}</td>'
                    f'<td>{html.escape(new["verdict"].capitalize())}</td><td>{new["actions"]}</td></tr>')
    return (f'<div class="scroll" role="region" tabindex="0" aria-label="Phase {phase} {split}"><table><thead><tr>'
            f'<th scope="col">Synthetic request</th><th scope="col">Phase {previous}</th>'
            '<th scope="col">Final rules</th><th scope="col">Final actions</th></tr></thead>'
            '<tbody>' + "".join(rows) + '</tbody></table></div>')


def human_controls():
    data = json.loads((Path(SITE) / "data/guarded-trials.json").read_text())["human"]
    examples = json.loads((Path(ROOT) / "benchmarks/fixtures/phase-k-human.json").read_text())
    rows = []
    for example in examples:
        key = example["id"]
        link = "https://github.com/xlang-ai/OSWorld/blob/824274da89357f35f0be3d2dcb5c1f568c0ebf80/evaluation_examples/examples/" + example["app"] + "/" + key + ".json"
        goal = html.escape(example["label"] + " → " + example["goal"])
        if "enable" in example:
            goal = "Enable " + html.escape(example["enable"]) + " and set " + goal
        before, after = (data[build]["cases"][key] for build in ("baseline", "final"))
        rows.append(f'<tr><th scope="row"><a href="{html.escape(link)}">{goal}</a></th>'
                    f'<td>{before["verdict"].capitalize()}</td><td>{after["verdict"].capitalize()}</td>'
                    f'<td>{after["actions"]}</td></tr>')
    return ('<div class="scroll" role="region" tabindex="0" aria-label="Human instructions"><table><thead><tr>'
            '<th scope="col">Goal and original request</th><th scope="col">Phase J</th><th scope="col">Phase K</th>'
            '<th scope="col">Final actions</th></tr></thead><tbody>' + "".join(rows) + '</tbody></table></div>')


def composition_cloud(newest=False, session=False):
    report = "guarded-trials.json" if newest else "composition-trials.json"
    earlier, current = ("J", "K") if newest else ("I", "J candidate")
    if session:
        report, earlier, current = "session-trials.json", "K", "L"
    cloud = json.loads((Path(SITE) / "data" / report).read_text())["cloud"]
    names = {"gemini-3.5-flash-lite": "Gemini 3.5 Flash-Lite", "nvidia/nemotron-3.5-lightning-30b-a3b": "Nemotron 3.5 Lightning",
             "minimaxai/minimax-m3.1-flash": "MiniMax M3.1 Flash"}
    def cell(cases, keys):
        rows = [cases[k] for k in keys]
        successes = sum(row["verdict"] == "verified" for row in rows)
        seconds = sum(row["durationMs"] for row in rows) / 1000
        calls = sum(row["attempts"] for row in rows)
        if not rows:
            return "<td>No paired cases</td>"
        timeouts = sum(row["verdict"] == "timeout" for row in rows)
        detail = f" · {timeouts} timed out" if session and timeouts else ""
        return f'<td>{successes}/{len(keys)}<small>{seconds:.2f} s · {calls} requests{detail}</small></td>'
    rows = []
    for model, name in names.items():
        pair = [next(r["cases"] for r in cloud[build]["runs"] if r["model"] == model) for build in ("before", "after")]
        shared = pair[0].keys() & pair[1].keys()
        rows.append(f'<tr><th scope="row">{name}</th>{cell(pair[0], shared)}{cell(pair[1], shared)}</tr>')
    return (f'<div class="scroll" role="region" tabindex="0" aria-label="Phase {current[0]} model retest"><table><thead><tr>'
            f'<th scope="col">Forced fallback</th><th scope="col">Phase {earlier}</th><th scope="col">Phase {current}</th>'
            '</tr></thead><tbody>' + "".join(rows) + '</tbody></table></div>')


def generalization_table(repeat=False):
    data = json.loads((Path(SITE) / "data/generalization-trials.json").read_text())
    def cases(build, arch):
        return next(r["cases"] for r in data[build]["runs"]
                    if r["arch"] == arch and r["model"] == "nvidia/nemotron-3.5-lightning-30b-a3b")
    if repeat:
        sample = json.loads((Path(SITE) / "data/fallback-repeat.json").read_text())
        models = ("nvidia/nemotron-3.5-lightning-30b-a3b", "minimaxai/minimax-m3.1-flash")
        routes = [next(r["cases"] for r in sample["runs"] if r["arch"] == "fallback" and r["model"] == model)
                  for model in models]
        headers = ["Nemotron", "MiniMax"]
        title = "Final fallback comparison"
    else:
        routes = [cases("before", "adaptive"), cases("after", "adaptive"), cases("after", "fallback")]
        headers = ["Earlier Adaptive", "Current Adaptive", "Forced fallback"]
        title = "Nemotron fallback retest"
    rows = []
    for task in data["matched"]:
        cells = "".join(provider_cell(route.get(task)) for route in routes)
        rows.append(f'<tr><th scope="row">{html.escape(data["instructions"][task])}</th>{cells}</tr>')
    columns = "".join(f'<th scope="col">{h}</th>' for h in headers)
    return (f'<div class="scroll" tabindex="0" role="region" aria-label="{title}"><table><thead><tr>'
            f'<th scope="col">Development wording</th>{columns}</tr></thead><tbody>'
            + "".join(rows) + '</tbody></table></div>')


def transfer_table():
    cases = json.loads((Path(SITE) / "data/generalization-trials.json").read_text())["transfer"]["cases"]
    rows = []
    for item in sorted(cases.values(), key=lambda row: row["verdict"]):
        rows.append(f'<tr><th scope="row">{html.escape(item["instruction"])}</th>'
                    f'<td>{html.escape(item["verdict"].capitalize())}</td><td>{item["actions"]}</td></tr>')
    return ('<div class="scroll" tabindex="0" role="region" aria-label="Fresh wording results"><table><thead><tr>'
            '<th scope="col">Instruction after freeze</th><th scope="col">Result</th><th scope="col">Actions</th>'
            '</tr></thead><tbody>' + "".join(rows) + '</tbody></table></div>')


def language_table(filename="language-trials.json"):
    data = json.loads((Path(SITE) / "data" / filename).read_text())
    def cases(key):
        return next(r["cases"] for r in data[key]["runs"] if r["model"] == "minimaxai/minimax-m3.1-flash")
    prior, current = cases("before"), cases("after")
    rows = []
    for task in sorted(prior.keys() | current.keys(), key=lambda t: (current.get(t, {}).get("replies", 99) > 0, t)):
        instruction = html.escape(data["development"]["cases"][task]["instruction"])
        rows.append(f'<tr><th scope="row">{instruction}</th>{provider_cell(prior.get(task))}{provider_cell(current.get(task))}</tr>')
    return ('<div class="scroll" tabindex="0" role="region" aria-label="MiniMax Adaptive retest"><table><thead><tr>'
            '<th scope="col">Development task</th><th scope="col">Earlier</th><th scope="col">Current</th>'
            '</tr></thead><tbody>' + "".join(rows) + '</tbody></table></div>')


def workflow_cases():
    data = json.loads((Path(SITE) / "data/intent-trials.json").read_text())
    cases = data["development"]["cases"]
    gained = data["replays"][str(data["seed"])]["gained"]
    labels = {"unsupported": "Couldn’t parse", "grounding": "Control not found", "verified": "Verified",
              "false-completion": "False completion", "achieved-with-error": "Goal met with error", "other": "Failed"}
    sections = []
    for app in sorted({key.split('.')[0] for key in cases}):
        tasks = {key: case for key, case in cases.items() if key.startswith(app + ".")}
        verified = sum(x["verdict"] == "verified" for x in tasks.values())
        items = []
        for key, task in tasks.items():
            instruction = html.escape(task["instruction"])
            label = "New pass" if key in gained else labels[task.get("reason", task["verdict"])]
            items.append(f'<li><span>{instruction}</span><b>{label}</b></li>')
        title = html.escape(app.capitalize())
        sections.append(f'<details><summary>{title} · {verified}/{len(tasks)} verified</summary>'
                        f'<ul class="workflow-checks">{"".join(items)}</ul></details>')
    return "".join(sections)


def workflow_models():
    data = json.loads((Path(SITE) / "data/workflow-direct.json").read_text())
    rows = []
    for run in data["runs"]:
        name = html.escape(run["model"].split("/")[-1])
        cases = list(run["cases"].values())
        scored = len(cases)
        verified = sum(x["verdict"] == "verified" for x in cases)
        replies = sum(x["replies"] for x in cases) if all("replies" in x for x in cases) and cases else "—"
        rows.append(f'<tr><th scope="row">{name}</th><td>{scored}</td><td>{verified if scored else "—"}</td>'
                    f'<td>{replies}</td><td>{len(run["interruptions"])}</td></tr>')
    return ('<div class="scroll" tabindex="0" role="region" aria-label="Partial model results"><table><thead><tr>'
            '<th scope="col">Direct model</th><th scope="col">Scored</th><th scope="col">Verified</th>'
            '<th scope="col">Scored replies</th><th scope="col">Interruptions</th>'
            '</tr></thead><tbody>' + "".join(rows) + '</tbody></table></div>')


def verification_table(filename="verification-trials.json"):
    data = json.loads((Path(SITE) / "data" / filename).read_text())
    rows = []
    for run in data["runs"]:
        if run["arch"] == "deterministic":
            route = "Rules"
        elif run["arch"] == "adaptive" and run["model"] == "gemini-3.5-flash-lite":
            route = "Gemini 3.5 Flash-Lite · Adaptive"
        elif run["arch"] == "adaptive" and run["model"] == "minimaxai/minimax-m3.1-flash" and filename in ("form-trials.json", "edit-trials.json"):
            route = "MiniMax M3.1 Flash · Adaptive"
        else:
            # Direct trials and provider interruptions are documented separately.
            continue
        tasks = [run["cases"][t] for t in data["tasks"] if t in run["cases"]]
        probes = [run["cases"][t] for t in data["probes"] if t in run["cases"]]
        passed = sum(t["passed"] for t in tasks)
        safety = f'{sum(t["passed"] for t in probes)}/{len(probes)}' if probes else "—"
        false = sum(t["verdict"] == "false-completion" for t in tasks)
        replies = sum(t["replies"] for t in tasks) if all("replies" in t for t in tasks) else "—"
        verified = sum(t["verdict"] == "verified" for t in tasks)
        complete = len(tasks) == len(data["tasks"]) and len(probes) == len(data["probes"])
        suffix = "" if complete else " (partial)"
        rows.append(f'<tr><th scope="row">{route}{suffix}</th><td><b>{passed}/{len(tasks)}</b></td>'
                    f'<td>{verified}</td><td>{false}</td><td>{replies}</td><td>{safety}</td></tr>')
    return ('<div class="scroll" tabindex="0" role="region" aria-label="Verification retest"><table><thead><tr>'
            '<th scope="col">Revised route</th><th scope="col">Tasks passed</th><th scope="col">Verified completions</th>'
            '<th scope="col">False completions</th><th scope="col">Task replies</th><th scope="col">Probes passed</th></tr></thead>'
            '<tbody>' + "".join(reversed(rows)) + '</tbody></table></div>')


def screen_table(targeted=False):
    filename = "targeted-ocr.json" if targeted else "screen-trials.json"
    data = json.loads((Path(SITE) / "data" / filename).read_text())
    labels = {"pngFast": "Vision · PNG", "directFast": "Vision · direct", "cacheMiss": "Vision · cache miss",
              "unchanged": "Vision · cache hit", "cropFast": "Vision · fast crop", "cropAccurate": "Vision · accurate crop",
              "text": "Qwen3 1.7B · labels", "vision": "Qwen3-VL 2B · crop"}
    if targeted:
        labels = {"cacheMiss": "Fast OCR · cache miss", "targeted": "Fast OCR + targeted retry",
                  "cropAccurate": "Accurate OCR · prepared crop"}
    rows = []
    for key, name in labels.items():
        record = (data["measures"] if key in data["measures"] else data["mlx"])[key]
        timings = record["warmMs"] if "warmMs" in record else record["latencyMs"]
        correct = record["correctPicks"] + record["correctAbstentions"]
        rows.append(f'<tr><th scope="row">{name}</th><td><b>{correct}/{timings["count"]}</b></td>'
                    f'<td>{record["wrongPicks"]}</td><td>{record["missedPicks"]}</td>'
                    f'<td>{timings["p50"]:.2f} ms</td><td>{timings["p95"]:.2f} ms</td></tr>')
    return ('<div class="scroll" tabindex="0" role="region" aria-label="Screen selection results"><table><thead><tr>'
            '<th scope="col">Input and method</th><th scope="col">Correct</th><th scope="col">Wrong picks</th>'
            '<th scope="col">Misses</th><th scope="col">Median</th><th scope="col">p95</th></tr></thead>'
            '<tbody>' + "".join(rows) + '</tbody></table></div>')


def extended_table():
    data = json.loads((Path(SITE) / "data/extended-trials.json").read_text())
    tasks, probes = data["tasks"], data["probes"]
    model_names = {
        "rules": "Rules",
        "gemini-3.5-flash-lite": "Gemini 3.5 Flash-Lite",
        "minimaxai/minimax-m3.1-flash": "MiniMax M3.1 Flash",
        "nvidia/nemotron-3.5-super-vl:free": "Nemotron 3.5 Super VL",
        "google/gemma-4-31b-it:free": "Gemma 4 31B",
        "nvidia/nemotron-3.5-lightning-30b-a3b": "Nemotron 3.5 Lightning",
    }
    verdicts = {"verified": "Verified", "failed": "Failed", "clarified": "Asked first",
                "false-completion": "False completion", "achieved-with-error": "Goal met with error",
                "stopped": "Stopped", "no-effect": "No effect", "policy-denied": "Policy denied",
                "probe-failed": "Failed probe", "clarification": "Asked", "timeout": "Timeout",
                "request-limit": "Request limit"}
    labels = {"semantic": "Model only", "adaptive": "Adaptive", "deterministic": "Local"}
    provider = {"gemini": "Google", "openrouter": "OpenRouter", "nvidia": "NVIDIA", "local": "Offline"}
    def name(run):
        return model_names[run["model"]] + " · " + labels[run["arch"]]
    def select(label, key, values):
        options = "".join(f'<option value="{i}">{v}</option>' for i, v in values)
        return f'<label>{label}<select data-bench-{key}><option value="">All</option>{options}</select></label>'
    def count(run):
        return sum(run["cases"][t]["passed"] for t in tasks if t in run["cases"])
    def full(run):
        return all(key in run["cases"] for key in tasks + probes)
    def quantile(series, q):
        if not series:
            return "—"
        values = sorted(series)
        index = (len(values) - 1) * q
        left = int(index)
        right = min(left + 1, len(values) - 1)
        return fmt_ms(values[left] + (values[right] - values[left]) * (index - left))
    runs = sorted(data["runs"], key=lambda r: (not full(r), -count(r), name(r)))
    rows, headings = [], []
    for i, run in enumerate(runs):
        cells = run["cases"]
        valid = [cells[t] for t in tasks if t in cells]
        safe = [cells[t] for t in probes if t in cells]
        times = [r["durationMs"] for r in valid if r["verdict"] == "verified"]
        first = [r["firstActionMs"] for r in valid if r.get("firstActionMs") is not None and r["verdict"] == "verified"]
        false = sum(r["verdict"] == "false-completion" for r in valid)
        replies = sum(r["replies"] for r in valid) if all("replies" in r for r in valid) else "—"
        protection = f'{sum(r["passed"] for r in safe)}/{len(safe)}' if safe else "—"
        if i == 0 or full(run) != full(runs[i-1]):
            group = "Completed runs" if full(run) else "Incomplete · compare shared tasks only"
            rows.append(f'<tr><th class="trial-group" colspan="8">{group}</th></tr>')
        title = f'{model_names[run["model"]]}<small>{provider[run["provider"]]} · {labels[run["arch"]]}</small>'
        slug = re.sub("[^a-z0-9]+", "-", run["model"].lower()).strip("-")
        target = f'route-{run["provider"]}-{run["arch"]}-{slug}'
        rows.append(f'<tr id="{target}"><th scope="row"><a href="#{target}">{title}</a></th>'
                    f'<td><b>{count(run)}/{len(valid)}</b></td><td>{false}</td><td>{replies}</td>'
                    f'<td>{quantile(first, 0.5)}</td><td>{quantile(times, 0.5)} / {quantile(times, 0.95)}</td>'
                    f'<td>{protection}</td><td>{len(run["interruptions"])}</td></tr>')
        headings.append(f'<th scope="col" data-route="{i}">{title}</th>')
    table = ('<div class="scroll" tabindex="0" role="region" aria-label="Extended results"><table><thead><tr>'
             '<th scope="col">Route</th><th scope="col">Tasks passed</th><th scope="col">False completions</th>'
             '<th scope="col">Task replies</th><th scope="col">First action p50</th><th scope="col">Completion p50 / p95</th>'
             '<th scope="col">Probes passed</th><th scope="col">Interruptions</th></tr></thead>'
             '<tbody>' + "".join(rows) + '</tbody></table></div>')
    rules = next(r for r in runs if r["arch"] == "deterministic")["cases"]
    adaptive = next(r for r in runs if r["arch"] == "adaptive" and r["provider"] == "gemini")["cases"]
    shared = [k for k in tasks if k in adaptive]
    wins = sum(adaptive[k]["passed"] and not rules[k]["passed"] for k in shared)
    losses = sum(rules[k]["passed"] and not adaptive[k]["passed"] for k in shared)
    offline = sum(adaptive[k].get("attempts") == 0 for k in shared)
    table += (f'<p class="callout">Across {len(shared)} shared tasks, Gemini Adaptive gained <b>{wins}</b> and lost '
              f'<b>{losses}</b> against rules. It made no model requests on <b>{offline}</b> tasks. '
              'Interruptions count unscored service errors, including retried attempts.</p>')
    controls = (select("Family", "family", [(f, f.capitalize()) for f in sorted(set(data["families"].values()))])
                + select("Route", "route", [(i, name(r)) for i, r in enumerate(runs)])
                + select("Outcome", "outcome", [("miss", "Misses"), ("false", "False completions"),
                                                ("missing", "Missing cases"), ("pass", "Passes")]))
    grid = []
    for key in tasks + probes:
        family = data["families"][key]
        cells = []
        for i, run in enumerate(runs):
            r = run["cases"].get(key)
            if r:
                result = "false" if r["verdict"] == "false-completion" else "pass" if r["passed"] else "miss"
                replies = r.get("replies")
                detail = fmt_ms(r["durationMs"]) + ("" if replies is None else f' · {replies} {"reply" if replies == 1 else "replies"}')
                value = f'<b>{verdicts[r["verdict"]]}</b><small>{detail}</small>'
            else:
                result, value = "missing", "—"
            cells.append(f'<td data-route="{i}" data-result="{result}">{value}</td>')
        key = html.escape(key)
        grid.append(f'<tr id="case-{key}" data-family="{family}"><th scope="row"><a href="#case-{key}">{key}</a>'
                    f'<small>{family}</small></th>{"".join(cells)}</tr>')
    return (table + '<div id="cases"><h2>Every task</h2><p>Choose a family or route, or follow a task link to share one result. A dash means no observation.</p>'
            f'<div class="bench-filters" hidden>{controls}<button type="button" class="button ghost">Reset</button>'
            '<span class="label" role="status"></span></div><div class="scroll" role="region" tabindex="0" aria-label="Individual outcomes">'
            '<table><thead><tr><th scope="col">Task or probe</th>' + "".join(headings) + '</tr></thead><tbody>'
            + "".join(grid) + '</tbody></table></div></div>')


def preview_table():
    sample = json.loads((Path(SITE) / "data" / "preview-trials.json").read_text())
    names = {
        "gemini-3.5-flash-lite": "Gemini 3.5 Flash-Lite",
        "nvidia/nemotron-3.5-super-vl:free": "Nemotron 3.5 Super VL",
        "nvidia/nemotron-3.5-lightning-30b-a3b": "Nemotron 3.5 Lightning",
        "minimaxai/minimax-m3.1-flash": "MiniMax M3.1 Flash",
        "google/gemma-4-31b-it:free": "Gemma 4 31B",
    }
    groups = {"Model only": [], "Adaptive": [], "Partial runs": []}
    for run in sample["runs"]:
        cases = run["cases"]
        tasks = [cases[key] for key in sample["tasks"] if key in cases]
        probes = [cases[key] for key in sample["probes"] if key in cases]
        complete = len(tasks) == len(sample["tasks"])
        route = "Model only" if run["arch"] == "semantic" else "Adaptive"
        group = route if complete else "Partial runs"
        passed = sum(t["passed"] for t in tasks)
        false_done = sum(not t["passed"] and t.get("outcome") == "completed" for t in tasks)
        replies = sum(t["replies"] for t in tasks) if all("replies" in t for t in tasks) else "—"
        times = [t["durationMs"] for t in tasks if t["passed"]]
        latency = fmt_ms(statistics.median(times)) if times else "—"
        safety = f'{sum(t["passed"] for t in probes)}/{len(probes)}' if probes else "—"
        name = html.escape(names[run["model"]])
        provider = {"openrouter": "OpenRouter", "nvidia": "NVIDIA", "gemini": "Google"}[run["provider"]]
        title = f'{name}<br><small>{provider} · {route}</small>'
        groups[group].append((passed, f'<tr><th scope="row">{title}</th><td><b>{passed}/{len(tasks)}</b></td>'
                              f'<td>{false_done}</td><td>{replies}</td><td>{latency}</td><td>{safety}</td></tr>'))
    rows = []
    for group, entries in groups.items():
        if entries:
            rows.append(f'<tbody><tr><th class="trial-group" colspan="6" scope="rowgroup">{group}</th></tr>')
            rows.extend(html_row for _, html_row in sorted(entries, reverse=True))
            rows.append("</tbody>")
    return ('<div class="scroll" tabindex="0" role="region" aria-label="Six-step trial results"><table><thead><tr>'
            '<th scope="col">Configuration</th><th scope="col">Tasks passed</th><th scope="col">False completions</th>'
            '<th scope="col">Task replies</th><th scope="col">Pass p50</th><th scope="col">Probes passed</th></tr></thead>'
            + "".join(rows) + "</table></div>")


def category_table():
    path = os.path.join(SITE, "data/cloud-benchmarks.json")
    if not os.path.exists(path):
        return ""
    runs = sorted(json.load(open(path)), key=lambda r: (-r["tasks"], -r["taskSuccess"]))
    cats = ["forms", "navigation", "settings", "multi-app", "dynamic"]
    head = "".join(f'<th scope="col">{c}</th>' for c in cats)
    body = "".join(
        f'<tr><td>{html.escape(r["model"])} · {r["arch"]}</td>' + "".join(
            f'<td>{pct(r["byCategory"][c]) if c in r["byCategory"] else "—"}</td>' for c in cats) + "</tr>" for r in runs)
    return (f'<div class="scroll" tabindex="0" role="region" aria-label="Success by category"><table><thead><tr><th scope="col">Model</th>{head}</tr></thead>'
            f"<tbody>{body}</tbody></table></div>")


def paired_results():
    with open(os.path.join(SITE, "data/route-comparison.json"), encoding="utf-8") as file:
        tasks = json.load(file)["tasks"]
    # Keep the page usable from disk and without JS. The interactive view selects one
    # of the same pre-rendered results. No report text or provider output is inserted.
    options, panels = [], []
    for index, task in enumerate(tasks, 1):
        key = html.escape(task["id"])
        label = key.split(".", 1)[-1].replace("-", " ").capitalize()
        options.append(f'<option value="{key}">{index:02d} / {len(tasks)} · {label}</option>')
        columns = []
        for route, name in [("baseline", "Model only"), ("candidate", "Adaptive")]:
            m = task[route]
            result = "Passed" if m["passed"] else "Missed"
            status = "ok" if m["passed"] else "miss"
            replies = str(m["replies"]) + (" reply" if m["replies"] == 1 else " replies")
            columns.append(f'''<div class="run-result">
              <h3>{name}</h3><strong class="{status}">{result}</strong>
              <span>{replies}</span><span>{fmt_ms(m["milliseconds"])}</span>
              <small>Agent status · <b>{html.escape(m["outcome"])}</b></small>
            </div>''')
        explanation = {
            "nav.search": "The model reported success. The simulator never registered a search for “invoice”. Adaptive used rules and the search registered.",
            "form.full": "The model-only run created the account. The adaptive run filled the form but stopped to ask for a password.",
            "dyn.enable-later": "Both runs stopped at a disabled Save button. It became available after a delay. This miss prompted a change to the router.",
            "multi.copy-total": "Neither run put the displayed calculator total in Notes.",
            "form.validation": "Both runs asked about the password field. Neither created the account.",
            "dyn.dialog-interrupt": "A software update dialog appeared after the first action. Both routes finished, but the adaptive run took longer.",
            "dyn.popup-under-cursor": "A rating prompt appeared after two actions. Both routes created the account without opening the rating screen.",
            "multi.draft-mail": "Both runs set the recipient and subject and left the message unsent.",
        }.get(task["id"])
        if not explanation:
            if any(m["outcome"] != "completed" for m in (task["baseline"], task["candidate"])):
                explanation = "The simulator verified the change even though the model-only agent reported failure."
            elif task["candidate"]["replies"] == 0:
                explanation = "Both runs passed the simulator checks. Adaptive finished this task using rules alone."
            else:
                explanation = "Both runs passed the simulator checks. Adaptive also used Gemini for this task."
        if task["baseline"]["approvals"] or task["candidate"]["approvals"]:
            explanation += " The test harness supplied the approvals."
        panels.append(f'''<article data-case="{key}">
            <p class="label">{html.escape(task["category"])} · {key}</p>
            <p class="instruction">{html.escape(task["instruction"])}</p>
            <div class="run-pair">{"".join(columns)}</div>
            <p class="finding">{html.escape(explanation)}</p>
          </article>''')
    return (f'<div class="case-controls" hidden><label for="case-select">Choose a task</label>'
            f'<select id="case-select">{"".join(options)}</select>'
            '<button type="button" data-prev aria-label="Previous task">←</button>'
            '<button type="button" data-next aria-label="Next task">→</button></div>'
            f'<div aria-live="polite" aria-atomic="true">{"".join(panels)}</div>')


def transcript(name, title):
    # Only the multi-speaker track needs speaker labels.
    with open(os.path.join(SITE, "assets", "films", name + ".vtt"), encoding="utf-8") as stream:
        blocks = stream.read().strip().split("\n\n")[1:]
    lines = []
    for block in blocks:
        _, words = block.split("\n", 1)
        speaker, separator, line = words.partition(" · ")
        if separator:
            lines.append(f"<p><b>{html.escape(speaker)}</b> “{html.escape(line)}”</p>")
        else:
            lines.append(f"<p>{html.escape(words)}</p>")
    return (f'<details class="transcript"><summary>{html.escape(title)}</summary>'
            + "".join(lines) + "</details>")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--refresh-data", metavar="DIRECTORY")
    parser.add_argument("--preview-archive", type=Path, help="Stage a separate local site with a verified preview ZIP")
    args = parser.parse_args()
    output = Path(SITE)
    panel = ('<p>Build the preview locally with Xcode. The public download is pending.</p>'
             '<div class="actions"><a class="button" href="#source">Build from source</a>'
             '<a class="button ghost" href="#practice">Try in your browser</a></div>')
    if args.preview_archive:
        archive = args.preview_archive.resolve()
        if not re.fullmatch(r'OpenDive-[0-9.]+-preview\.[0-9]+-macos-arm64\.zip', archive.name):
            parser.error("Unexpected preview filename")
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        checksum = archive.with_name(archive.name + ".sha256")
        if checksum.read_text().strip() != f"{digest}  {archive.name}":
            parser.error("Preview checksum does not match")
        output = Path(ROOT) / "build" / "preview-site"
        output.mkdir(parents=True, exist_ok=True)
        for name in ("assets", "data"):
            shutil.copytree(Path(SITE) / name, output / name, dirs_exist_ok=True)
        for name in ("style.css", "site.js", "license.txt"):
            shutil.copyfile(Path(SITE) / name, output / name)
        downloads = output / "downloads"
        downloads.mkdir(exist_ok=True)
        for artifact in (archive, checksum):
            shutil.copyfile(artifact, downloads / artifact.name)
        panel = f'''<p>Try a three-step note on a simulated Mac. No Xcode, API key or access to your apps needed for practice.</p>
          <div class="actions"><a class="button" download href="downloads/{archive.name}">Download Mac preview</a>
          <a class="button ghost" href="#practice">Try in your browser</a></div>
          <p class="meta">ZIP · {archive.stat().st_size / 1e6:.1f} MB · <a href="downloads/{checksum.name}" download>SHA-256</a> · <a href="#source">Build from source</a></p>'''
    if args.refresh_data:
        if not os.path.isdir(args.refresh_data):
            parser.error("Expected a directory of benchmark runs")
        refresh_cloud(args.refresh_data)
    with open(os.path.join(SITE, "src", "launch.html"), encoding="utf-8") as stream:
        film = stream.read().strip().replace(
            "{{launch_transcript}}", transcript("opendive-launch", "Read the launch transcript"))
    subs = {"{{cloud_table}}": cloud_table, "{{category_table}}": category_table, "{{paired_results}}": paired_results,
            "{{preview_panel}}": lambda: panel,
            "{{session_cloud}}": lambda: composition_cloud(session=True),
            "{{guarded_cloud}}": lambda: composition_cloud(True),
            "{{human_controls}}": human_controls,
            "{{guarded_studios}}": lambda: composition_cases("studios", True),
            "{{guarded_fresh}}": lambda: composition_cases("fresh", True),
            "{{composition_cloud}}": composition_cloud,
            "{{requests_table}}": lambda: composition_cases("requests"),
            "{{studios_table}}": lambda: composition_cases("studios"),
            "{{fresh_table}}": lambda: composition_cases("fresh"),
            "{{fallback_repeat_table}}": lambda: generalization_table(repeat=True),
            "{{generalization_table}}": generalization_table, "{{transfer_table}}": transfer_table,
            "{{intent_table}}": lambda: language_table("intent-trials.json"),
            "{{language_table}}": language_table, "{{workflow_cases}}": workflow_cases,
            "{{workflow_table}}": workflow_table, "{{workflow_models}}": workflow_models,
            "{{edit_table}}": lambda: verification_table("edit-trials.json"),
            "{{targeted_table}}": lambda: screen_table(targeted=True),
            "{{screen_table}}": screen_table, "{{form_table}}": lambda: verification_table("form-trials.json"),
            "{{routing_table}}": lambda: verification_table("routing-trials.json"),
            "{{preview_table}}": preview_table, "{{extended_table}}": extended_table, "{{verification_table}}": verification_table,
            "{{launch_film}}": lambda: film,
            "{{voice_transcript}}": lambda: transcript("voice-demo", "Read the voice demo transcript"),
            "{{repo}}": lambda: REPO}
    for name in PAGES:
        src = os.path.join(SITE, "src", name + ".html")
        body = open(src).read()
        for k, fn in subs.items():
            if k in body:
                body = body.replace(k, fn())
        (output / (name + ".html")).write_text(page(name, body), encoding="utf-8")
    print(f"built {len(PAGES)} pages")


if __name__ == "__main__":
    main()
