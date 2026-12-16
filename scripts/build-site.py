#!/usr/bin/env python3
"""Build the static OpenDive site from page fragments in site/src/.

Every page shares one header (navigation, theme toggle, GitHub star, download) and one footer.
Use --refresh-data DIRECTORY to rebuild the summary from local benchmark runs.
Ordinary builds read the checked-in aggregates and need no other inputs.
"""
import glob
import html
import json
import os
import re
import argparse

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
    "local-models": ("Local models · OpenDive", "Run OpenDive with no cloud at all: Apple's on-device model, Ollama, LM Studio, llama.cpp and vLLM, with measured small-model results.", "local", ""),
    "download": ("Get OpenDive", "Build and install the OpenDive developer preview from source on macOS 26.", None, ""),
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
<meta property="og:image" content="assets/films/poster.jpg">
<meta property="og:image:alt" content="A cursor that listens. The OpenDive pointer with a golden Lens and sound waves.">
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
    args = parser.parse_args()
    if args.refresh_data:
        if not os.path.isdir(args.refresh_data):
            parser.error("Expected a directory of benchmark runs")
        refresh_cloud(args.refresh_data)
    with open(os.path.join(SITE, "src", "launch.html"), encoding="utf-8") as stream:
        film = stream.read().strip().replace(
            "{{launch_transcript}}", transcript("opendive-launch", "Read the launch transcript"))
    subs = {"{{cloud_table}}": cloud_table, "{{category_table}}": category_table,
            "{{launch_film}}": lambda: film,
            "{{voice_transcript}}": lambda: transcript("voice-demo", "Read the voice demo transcript"),
            "{{repo}}": lambda: REPO}
    for name in PAGES:
        src = os.path.join(SITE, "src", name + ".html")
        body = open(src).read()
        for k, fn in subs.items():
            if k in body:
                body = body.replace(k, fn())
        open(os.path.join(SITE, name + ".html"), "w").write(page(name, body))
    print(f"built {len(PAGES)} pages")


if __name__ == "__main__":
    main()
