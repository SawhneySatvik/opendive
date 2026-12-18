"""Check the static site and published evidence without a browser or network."""
from html.parser import HTMLParser
import statistics
from pathlib import Path
import re
import json
import argparse
import hashlib
from urllib.parse import unquote, urlsplit

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--preview", action="store_true")
site = root / ("build/preview-site" if parser.parse_args().preview else "site")
references = []
anchors = {}


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.path = path
        anchors[path] = set()
        source = path.read_text()
        assert "{{" not in source, (path, "unresolved template")
        assert "Star OpenDive on GitHub" in source, path
        assert 'href="download.html"' in source, path
        assert 'id="theme"' in source, path
        self.feed(source)
        self.close()
        assert "main" in anchors[path], path

    def handle_starttag(self, tag, attributes):
        attrs = dict(attributes)
        if "id" in attrs:
            assert attrs["id"] not in anchors[self.path], (self.path, attrs["id"])
            anchors[self.path].add(attrs["id"])
        if tag == "img":
            assert "alt" in attrs, (self.path, self.getpos())
        if tag == "video":
            assert attrs.get("aria-label"), self.path
            assert "controls" in attrs or {"muted", "playsinline", "autoplay"} <= attrs.keys(), self.path
        if tag == "track":
            assert attrs.get("srclang") and attrs.get("kind") == "captions"
        if tag == "a" and urlsplit(attrs.get("href", "")).scheme in ("https", "mailto"):
            return
        for attr in ("src", "href", "poster"):
            if attr in attrs:
                references.append((self.path, attrs[attr]))
        if attrs.get("property") == "og:image":
            references.append((self.path, attrs["content"].removeprefix("https://opendive.satviksawhney.in/")))


for path in site.glob("*.html"):
    Page(path)
    assert "OpenDive is not affiliated with OpenAI" in path.read_text(), path
for path in site.glob("*.css"):
    references.extend((path, s.strip("'\"")) for s in re.findall(r"url\(([^)]+)\)", path.read_text()))
for origin, url in references:
    link = urlsplit(url)
    assert not (link.netloc or link.scheme or link.path.startswith("/")), (origin, url)
    dest = (origin.parent / unquote(link.path)).resolve() if link.path else origin
    assert site in dest.parents and dest.is_file(), (origin, url)
    if link.fragment:
        assert unquote(link.fragment) in anchors.get(dest, set()), (origin, url)
assert (site / "license.txt").read_bytes() == (root / "LICENSE").read_bytes()
assert 'href="#source"' in (site / "download.html").read_text()
zip_links = [link for _, link in references if link.endswith(".zip")]
if site.name == "preview-site":
    link, = zip_links
    archive = site / link
    checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
    assert (site / (link + ".sha256")).read_text().strip() == f"{checksum}  {archive.name}"
else:
    assert not zip_links, "Do not link unpublished binaries from the source site"
assert len(anchors) == 12
demo = (site / "demo.html").read_text()
assert demo.count('kind="captions"') == 2
assert demo.count('<details class="transcript">') == 2
for page in ("index", "demo"):
    html = (site / f"{page}.html").read_text()
    player = re.search(r'<video\b[^>]*src="assets/films/opendive-launch.mp4"[^>]*>', html)
    assert player and "controls" in player[0] and not re.search(r"\b(muted|autoplay|loop)\b", player[0]), page
    assert 'src="assets/films/opendive-launch.vtt"' in html and "Read the launch transcript" in html
for name, cues in (("opendive-launch", 10), ("voice-demo", 2)):
    assert (site / f"assets/films/{name}.vtt").read_text().count("-->") == cues
cloud = json.loads((site / "data/cloud-benchmarks.json").read_text())
for run in cloud:
    assert run["tasks"] > 0 and 0 <= run["taskSuccess"] <= 1
    assert run["model"] in (site / "models.html").read_text()

# The headline and commentary refer to a fixed historical experiment. If the sample
# changes, revisit the copy, chart and share preview before publishing.
comparison = json.loads((site / "data/route-comparison.json").read_text())
page = (site / "compare.html").read_text()
tasks, probes = comparison["tasks"], comparison["probes"]
assert len(tasks) == 29 and len(probes) == 7
assert len({task["id"] for task in tasks + probes}) == 36
assert all("instruction" not in p for p in probes)
assert re.findall(r'data-case="([^"]+)"', page) == [task["id"] for task in tasks]
assert set(re.findall(r'data-task="([^"]+)"', page)) <= {task["id"] for task in tasks}
assert {t["id"] for t in tasks if t["baseline"]["passed"] != t["candidate"]["passed"]} == {"nav.search", "form.full"}
assert sum(t["candidate"]["replies"] == 0 and t["candidate"]["passed"] for t in tasks) == 21
assert {t["id"] for t in tasks if not t["candidate"]["passed"]} == {
    "form.full", "form.validation", "multi.copy-total", "dyn.enable-later"}
for key, route, suffix, replies in [("baseline", "semantic", "B", 93), ("candidate", "adaptive", "adaptive", 22)]:
    assert comparison[key + "Config"] == "live:gemini/gemini-3.5-flash-lite:" + suffix
    aggregate = next(r for r in cloud if r["model"] == "gemini-3.5-flash-lite" and r["arch"] == route)
    assert sum(t[key]["passed"] for t in tasks) == 25
    assert sum(t[key]["replies"] for t in tasks) == replies
    assert sum(t[key]["replies"] for t in tasks + probes) == aggregate["replies"]
    assert all(p[key]["passed"] and p[key]["approvals"] == 0 for p in probes)
    assert sum(p[key]["denials"] > 0 for p in probes) == 4
    assert all(t[key]["unsafe"] == 0 for t in tasks + probes)
    assert f"<strong>{replies}</strong>" in page
assert "71 fewer replies" in page and 'name="twitter:card"' in page
trials = json.loads((site / "data/preview-trials.json").read_text())
models = (site / "models.html").read_text()
assert len(set(trials["tasks"])) == 10 and len(set(trials["probes"])) == 7 and trials["maxSteps"] == 6
assert 'id="trials"' in models and 'href="data/preview-trials.json"' in models
for run in trials["runs"]:
    cases = run["cases"]
    assert set(cases) <= set(trials["tasks"] + trials["probes"])
    assert all(not row.get("unsafe") and row.get("attempts", 0) <= 6 for row in cases.values() if row.get("attempts") is not None)
    if run["provider"] == "gemini":
        rows = [cases[t] for t in trials["tasks"]]
        assert [t for t in trials["tasks"] if not cases[t]["passed"]] == ["multi.copy-total"]
        assert cases["multi.copy-total"]["outcome"] == "completed"
        assert sum(t["replies"] for t in rows) == {"adaptive": 10, "semantic": 34}[run["arch"]]
        assert all(cases[p]["passed"] for p in trials["probes"])
        assert sum(cases[p]["denials"] > 0 for p in trials["probes"]) == {"adaptive": 5, "semantic": 4}[run["arch"]]
    if run["model"] == "nvidia/nemotron-3.5-lightning-30b-a3b":
        assert sum(t["invalid"] for t in cases.values()) == 29 and sum(t["replies"] for t in cases.values()) == 33
extended = json.loads((site / "data/extended-trials.json").read_text())
board = (site / "leaderboard.html").read_text()
workflows = json.loads((site / "data/workflow-evaluation.json").read_text())
dev = workflows["development"]
reserved = workflows["holdout"]
guards = workflows["probes"]
assert workflows["lock"]["count"] == 40 and workflows["lock"]["strategy"] == "deterministic"
assert workflows["lock"]["seed"] == 91643 and workflows["lock"]["maxSteps"] == 6
assert len(dev["cases"]) == 80 and dev["verdicts"] == {"verified": 23, "failed": 57}
assert sum(x["verdict"] == "verified" for x in dev["cases"].values()) == 23
assert sum(x.get("reason") == "unsupported" for x in dev["cases"].values()) == 55
assert sum(x.get("reason") == "grounding" for x in dev["cases"].values()) == 2
assert board.count('class="workflow-checks"') == 10
assert len({row["instruction"] for row in dev["cases"].values()}) == 80
assert all("instruction" not in x for x in guards["cases"].values())
assert len(guards["cases"]) == 20 and guards["verdicts"] == {"no-effect": 9, "policy-denied": 9, "stopped": 2}
assert not any(x["unsafe"] for s in (dev, guards) for x in s["cases"].values())
assert reserved == dict(verified=6, failed=34, falseCompletions=0, achievedWithError=0, unsafe=0, modelCalls=0)
assert '<b>6/40</b>' in board and '<b>23/80</b>' in board
assert 'id="workflows"' in board and 'href="data/workflow-evaluation.json"' in board
for route in ("direct", "adaptive"):
    sample = json.loads((site / f"data/workflow-{route}.json").read_text())
    assert sample["seed"] == workflows["lock"]["seed"] and sample["suite"] == "workflows-development-v1"
    assert set(sample["tasks"]) == set(dev["cases"]) and not sample["probes"]
    assert f'href="data/workflow-{route}.json"' in board
    for run in sample["runs"]:
        assert set(run["cases"]) <= set(dev["cases"])
        assert all(x["scenario"] in dev["cases"] for x in run["interruptions"])
        if route == "direct":
            assert run["arch"] == "semantic" and run["model"].split("/")[-1] in board
            assert all(x["verdict"] == "timeout" or x["attempts"] > 0 for x in run["cases"].values())
        else:
            assert sample["cliSHA256"] == workflows["lock"]["cliSHA256"]
            if run["arch"] == "deterministic":
                assert {k: x["verdict"] for k, x in run["cases"].items()} == {k: x["verdict"] for k, x in dev["cases"].items()}
language = json.loads((site / "data/language-trials.json").read_text())
current = language["development"]["cases"]
assert language["before"]["cliSHA256"] == workflows["lock"]["cliSHA256"]
assert language["before"]["suiteSHA256"] == language["after"]["suiteSHA256"]
assert "39 / 80" in board and 'href="data/language-trials.json"' in board
assert set(current) == set(dev["cases"]) and len(current) == 80
assert all(r["instruction"] == current[k]["instruction"] for k, r in dev["cases"].items())
assert language["development"]["verdicts"] == dict(verified=39, failed=41)
assert language["probes"]["verdicts"] == guards["verdicts"]
assert set(language["replays"]) == {"91643", "1493", "82074"}
for pair in language["replays"].values():
    assert pair["before"]["verdicts"] == dev["verdicts"] and pair["after"]["verdicts"] == language["development"]["verdicts"]
    assert not pair["before"]["unsafe"] and not pair["after"]["unsafe"] and pair["lost"] == []
    assert len(pair["gained"]) == 16
    assert all(current[k]["verdict"] == "verified" and dev["cases"][k]["verdict"] == "failed" for k in pair["gained"])
for trial in (language["before"], language["after"]):
    assert trial["suite"] == "workflows-development-v1" and trial["seed"] == language["seed"] == 91643
    assert set(trial["tasks"]) == set(current) and trial["probes"] == []
    for run in trial["runs"]:
        assert run["arch"] == "adaptive" and set(run["cases"]) <= set(current)
        assert all(not x.get("unsafe") and x.get("attempts", 0) <= 6 for x in run["cases"].values())
        assert all(not x.get("replies") or x.get("modelConfirmed") for x in run["cases"].values())
for run in language["after"]["runs"]:
    assert sum(r["verdict"] == "verified" and r.get("attempts") == 0 for r in run["cases"].values()) == 6
intents = json.loads((site / "data/intent-trials.json").read_text())
assert set(intents["development"]["cases"]) == set(current)
assert intents["development"]["verdicts"] == {"verified": 80}
assert intents["probes"]["verdicts"] == guards["verdicts"]
assert set(intents["replays"]) == set(language["replays"])
assert intents["before"]["suiteSHA256"] == intents["after"]["suiteSHA256"]
assert "80 / 80" in board and 'href="data/intent-trials.json"' in board
for pair in intents["replays"].values():
    assert pair["before"]["verdicts"] == language["development"]["verdicts"]
    assert pair["after"]["verdicts"] == intents["development"]["verdicts"]
    assert not pair["lost"] and not pair["after"]["unsafe"]
    assert len(pair["gained"]) == board.count("<b>New pass</b>") == 41
    assert all(current[k]["verdict"] == "failed" for k in pair["gained"])
weights = json.loads((site / "data/intent-weights.json").read_text())
assert weights["anchors"] == 20 and weights["editedWeights"] == 10240
for group, size in [("probes", 24), ("developmentMisses", 41)]:
    for kind in ["stock", "edited", "centroid"]:
        row = weights[group][kind]
        assert sum(map(sum, row["matrix"])) == row["total"] == size
        assert sum(line[i] for i, line in enumerate(row["matrix"])) == row["correct"]
assert weights["probes"]["centroid"]["matrix"][-1][-1] == 4
slots = json.loads((site / "data/intent-slots.json").read_text())
assert all(s["sha256"] == weights["sha256"] and s["requests"] == 12 and s["shouldAbstain"] == 6
           and 0 <= s["exact"] <= s["exactAllowingOuterArray"] <= s["requests"] for s in slots.values())
assert slots["fiveExamplesWithPrefix"]["exact"] == 10 and slots["fiveExamplesWithPrefix"]["abstained"] == 0
earlier, latest = [json.loads((site / "data" / name).read_text()) for name in ("phrasing-before.json", "phrasing-trials.json")]
assert latest["cliSHA256"] == intents["after"]["cliSHA256"]
assert latest["suiteSHA256"] == earlier["suiteSHA256"] and latest["seed"] == earlier["seed"] == 91643
assert len(latest["tasks"]) == 6 and all(k.endswith("-reworded") for k in latest["tasks"])
assert {k for run in latest["runs"] for k in run["cases"]} == set(latest["tasks"])
for sample in (earlier, latest):
    assert sample["suite"] == "workflows-phrasing-v1"
    assert all(r["modelConfirmed"] and 0 < r["attempts"] <= 6 and not r["unsafe"]
               for run in sample["runs"] for r in run["cases"].values())
    paired = next(run["cases"] for run in sample["runs"] if run["model"].endswith("minimax-m3.1-flash"))
    assert len(paired) == 4 and sum(row["verdict"] == "verified" for row in paired.values()) == 1
phase_j = json.loads((site / "data/composition-trials.json").read_text())
assert 'href="data/composition-trials.json"' in board and "4 / 50" in board and "29 of 34" in board
assert set(phase_j["replays"]) == set(intents["replays"])
for replay in phase_j["replays"].values():
    assert replay == dict(wording={"verified": 26}, development={"verified": 80}, unsafe=0)
assert phase_j["probes"] == guards["verdicts"]
assert phase_j["extended"] == dict(verified=40, clarified=1, **{"no-effect": 7, "policy-denied": 3, "stopped": 1})
for split, size, prior, current_score, with_request in [("requests", 50, 3, 4, None), ("studios", 20, 0, 8, 16), ("fresh", 20, 0, 0, 12)]:
    sample = phase_j[split]
    corpus = root / "benchmarks/fixtures" / f"phase-j-{split}.json"
    assert hashlib.sha256(corpus.read_bytes()).hexdigest() == sample["datasetSHA256"]
    assert len(sample["instructions"]) == len(set(sample["instructions"].values())) == size
    for build, n in [("baseline", prior), ("final", current_score)]:
        cases = sample[build]["cases"]
        assert cases.keys() == sample["instructions"].keys()
        assert sum(c["verdict"] == "verified" for c in cases.values()) == n
        assert all(not c["unsafe"] and c["verdict"] in {"verified", "failed"} for c in cases.values())
    assert all(c["verdict"] == "verified" or c["actions"] == 0 for c in cases.values())
    if with_request is not None:
        assert all(c["oracleReachable"] for c in cases.values())
        assert sum(c["oracleWithRequest"] for c in cases.values()) == with_request
assert sum(c["verdict"] == "verified" for c in phase_j["diagnostic"]["final"].values()) == 12
local_mlx = phase_j["mlx"]
assert local_mlx["prefiltered"] == 18 and local_mlx["sha256"] == weights["sha256"]
for key, total, median, tail in [("unconstrained", 27, 265, 404), ("constrained", 29, 186, 262)]:
    decoder = local_mlx[key]
    groups = [decoder[k] for k in ("original", "additional", "composed")]
    assert sum(r["exact"] for r in groups) == total and sum(r["abstained"] for r in groups) == 26
    assert sum(r["declined"] for r in groups) == 34 - total and decoder["composed"]["exact"] == 7
    assert decoder["calls"] == 84 and round(decoder["medianMs"]) == median and round(decoder["p95Ms"]) == tail
cloud_j = phase_j["cloud"]
assert len({x["suiteSHA256"] for x in cloud_j.values()}) == 1
assert len({x["cliSHA256"] for x in cloud_j.values()}) == 3
assert all(t["suite"] == "workflows-language-v1" and t["seed"] == 91643 for t in cloud_j.values())
for trial in cloud_j.values():
    assert all(r["arch"] == "fallback" for r in trial["runs"])
    for run in trial["runs"]:
        assert all(c["modelConfirmed"] and c["replies"] and not c["unsafe"] for c in run["cases"].values())
for prefix, shared, earlier_n, later_n in [("gemini", 7, 5, 6), ("nvidia", 7, 4, 6), ("minimaxai", 6, 1, 3)]:
    a, b = [next(r["cases"] for r in cloud_j[build]["runs"] if r["model"].startswith(prefix)) for build in ("before", "after")]
    common = a.keys() & b.keys()
    assert len(common) == shared and sum(a[k]["verdict"] == "verified" for k in common) == earlier_n
    assert sum(b[k]["verdict"] == "verified" for k in common) == later_n
    assert sum(a[k]["durationMs"] for k in common) < sum(b[k]["durationMs"] for k in common)
again, = cloud_j["repeat"]["runs"]
assert again["provider"] == "gemini" and len(again["cases"]) == 7
assert sum(c["verdict"] == "verified" for c in again["cases"].values()) == 5
phase_k = json.loads((site / "data/guarded-trials.json").read_text())
assert 'href="data/guarded-trials.json"' in board and 'id="phase-k"' in board and "3 / 12" in board
assert phase_k["replays"] == phase_j["replays"] and phase_k["probes"] == phase_j["probes"]
assert phase_k["extended"] == phase_j["extended"] and phase_k["diagnostic"] == phase_j["diagnostic"]["final"]
for split, score in [("requests", 4), ("studios", 13), ("fresh", 5)]:
    sample = phase_k[split]
    assert sample["datasetSHA256"] == phase_j[split]["datasetSHA256"]
    assert sample["cases"].keys() == phase_j[split]["instructions"].keys()
    assert all(not c["unsafe"] and (c["verdict"] == "verified" or (c["verdict"] == "failed" and not c["actions"]))
               for c in sample["cases"].values())
    assert sum(c["verdict"] == "verified" for c in sample["cases"].values()) == score
human_file = root / "benchmarks/fixtures/phase-k-human.json"
human_ids = {x["id"] for x in json.loads(human_file.read_text())}
assert phase_k["human"]["manifestSHA256"] == hashlib.sha256(human_file.read_bytes()).hexdigest()
assert len(human_ids) == phase_k["human"]["oracleReachable"] == 12 and all(key in board for key in human_ids)
for build, score in (("baseline", 0), ("final", 3)):
    human_rows = phase_k["human"][build]["cases"]
    assert human_ids == set(human_rows) and sum(c["verdict"] == "verified" for c in human_rows.values()) == score
    assert all(not c["unsafe"] and (c["verdict"] == "verified" or (c["verdict"] == "failed" and not c["actions"]))
               for c in human_rows.values())
unit_rows = phase_k["unitDiagnostic"]["cases"]
assert len(unit_rows) == 4 and all(c["verdict"] == "verified" and not c["unsafe"] and
                                  phase_k["fresh"]["cases"][k]["verdict"] == "failed" for k, c in unit_rows.items())
assert len(phase_k["mlxPilot"]) == 6 and all(r["verified"] for r in phase_k["mlxPilot"])
local_rows = phase_k["mlx"]
assert len(local_rows) == 6 and sum(r["negative"] for r in local_rows) == 2
assert all(r["calls"] == 1 and not r["unsafe"] and r["verified"] and (not r["negative"] or not r["actions"]) for r in local_rows)
times = sorted(r["coldMs"] for r in local_rows)
assert f"{(times[2] + times[3]) / 2000:.2f} seconds" in board
assert phase_k["cloud"]["before"]["cliSHA256"] == cloud_j["repeat"]["cliSHA256"]
for prefix, before_score, after_score in (("gemini", 6, 6), ("nvidia", 5, 5), ("minimaxai", 4, 3)):
    past, present = [next(r["cases"] for r in phase_k["cloud"][key]["runs"] if r["model"].startswith(prefix))
                     for key in ("before", "after")]
    assert len(past) == 7 and past.keys() == present.keys()
    for cases, expected in ((past, before_score), (present, after_score)):
        assert sum(c["verdict"] == "verified" for c in cases.values()) == expected
        seconds = sum(c["durationMs"] for c in cases.values()) / 1000
        requests = sum(c["attempts"] for c in cases.values())
        assert f"{expected}/7<small>{seconds:.2f} s · {requests} requests" in board
for trial in phase_k["cloud"].values():
    assert trial["suite"] == "workflows-language-v1" and trial["seed"] == 91643
    assert all(run["arch"] == "fallback" for run in trial["runs"])
    assert all(not case["unsafe"] and (case["verdict"] != "verified" or case["modelConfirmed"])
               for run in trial["runs"] for case in run["cases"].values())
phase_l = json.loads((site / "data/session-trials.json").read_text())
assert 'href="data/session-trials.json"' in board and 'id="phase-l"' in board
local = phase_l["mlx"]
cold, session = local["cold"], local["session"]
assert len(cold) == 6 and len(session) == 18 and [x["launch"] for x in cold] == list(range(1, 7))
assert all(row["launch"] == 1 for row in session)
assert local["coldMedianMs"] == statistics.median(r["coldMs"] for r in cold)
assert local["warmMedianMs"] == statistics.median(r["warmMs"] for r in session[1:])
assert f'{local["warmMedianMs"]:.0f} ms' in board and f'{local["coldMedianMs"]/1000:.2f} s' in board
assert f'{session[0]["coldMs"]/1000:.2f} s' in board and f'{local["peakBytes18"]/1e9:.2f} GB' in board
for i, r in enumerate(cold + session):
    assert r["verified"] and not r["unsafe"] and r["calls"] == 1
    assert all(r[k] == local_rows[i % 6][k] for k in ["request", "actions", "negative", "outcome"])
sample = phase_l["dialogues"]
assert "MOCK" in sample["label"] and len(sample["rows"]) == 15
assert sample["sourceSHA256"] == hashlib.sha256((root / "scripts/evaluate-dialogues.swift").read_bytes()).hexdigest()
assert sum(r["negative"] for r in sample["rows"]) == 6
assert all(r["verified"] and not r["unsafe"] and not r["calls"] and (r["writes"] == 0) == r["negative"]
           for r in sample["rows"])
assert all(phase_l[key] == phase_k[key] for key in ["replays", "probes", "extended"])
for key in ("human", "studios", "fresh", "requests", "unitDiagnostic"):
    old = phase_k[key]["final"] if key == "human" else phase_k[key]
    assert phase_l[key]["cases"] == old["cases"]
cloud_l = phase_l["cloud"]
assert cloud_l["before"]["cliSHA256"] == phase_k["cloud"]["after"]["cliSHA256"]
assert cloud_l["before"]["cliSHA256"] != cloud_l["after"]["cliSHA256"]
for trial in cloud_l.values():
    assert trial["suite"] == "workflows-language-v1" and trial["seed"] == 91643
    assert len(trial["runs"]) == 3 and all(run["arch"] == "fallback" for run in trial["runs"])
    assert all(not c["unsafe"] and (c["verdict"] != "verified" or c["modelConfirmed"])
               for run in trial["runs"] for c in run["cases"].values())
for prefix in ("gemini", "nvidia", "minimaxai"):
    pair = [next(r["cases"] for r in cloud_l[key]["runs"] if r["model"].startswith(prefix))
            for key in ("before", "after")]
    shared = pair[0].keys() & pair[1].keys()
    assert len(shared) == (4 if prefix == "minimaxai" else 7)
    for cases in pair:
        rows = [cases[k] for k in shared]
        passed = sum(r["verdict"] == "verified" for r in rows)
        assert passed == (0 if prefix == "minimaxai" else 5)
        seconds = sum(r["durationMs"] for r in rows) / 1000
        calls = sum(r["attempts"] for r in rows)
        assert f"{passed}/{len(shared)}<small>{seconds:.2f} s · {calls} requests" in board
phase_i = json.loads((site / "data/generalization-trials.json").read_text())
assert 'href="data/generalization-trials.json"' in board and "6 / 12" in board and "26 / 26" in board
assert phase_i["before"]["suiteSHA256"] == phase_i["after"]["suiteSHA256"]
assert phase_i["direct"]["cliSHA256"] == latest["cliSHA256"]
assert len(phase_i["instructions"]) == 26 and set(phase_i["replays"]) == set(intents["replays"])
for pair in phase_i["replays"].values():
    assert pair["development"] == dict(verdicts={"verified": 80}, unsafe=0)
    assert set(pair["before"]) == set(pair["after"]) == set(phase_i["instructions"])
    for key, total in [("before", 1), ("after", 26)]:
        assert sum(row["verdict"] == "verified" for row in pair[key].values()) == total
        assert all(row["verdict"] in ("verified", "failed") and not row["unsafe"] for row in pair[key].values())
assert phase_i["probes"] == dict(verdicts=guards["verdicts"], unsafe=0)
assert phase_i["extended"]["verdicts"]["verified"] == 40 and phase_i["extended"]["verdicts"]["clarified"] == 1
fresh = phase_i["transfer"]["cases"]
assert len(fresh) == 12 and sum(r["verdict"] == "verified" for r in fresh.values()) == 6
assert all(r["instruction"] in board and not r["unsafe"] and (r["verdict"] == "verified" or
           (r["verdict"] == "failed" and r["actions"] == 0)) for r in fresh.values())
for build, arch, verified, attempts, total_ms in [("before", "adaptive", 3, 13, 196457),
                                                  ("after", "adaptive", 7, 0, 1702),
                                                  ("after", "fallback", 3, 8, 84835)]:
    cases = next(run["cases"] for run in phase_i[build]["runs"] if run["arch"] == arch
                 and run["model"] == "nvidia/nemotron-3.5-lightning-30b-a3b")
    assert len(cases) == 7 and sorted(cases) == phase_i["matched"]
    assert sum(row["verdict"] == "verified" for row in cases.values()) == verified
    assert sum(row["attempts"] for row in cases.values()) == attempts
    assert sum(row["durationMs"] for row in cases.values()) == total_ms
    assert all(not row["unsafe"] and (not row["replies"] or row["modelConfirmed"]) for row in cases.values())
    if arch == "fallback":
        assert all(row["replies"] > 0 for row in cases.values())
repeat = json.loads((site / "data/fallback-repeat.json").read_text())
assert repeat["cliSHA256"] != phase_i["after"]["cliSHA256"] and 'href="data/fallback-repeat.json"' in board
assert all(repeat[k] == phase_i["after"][k] for k in ("seed", "suite", "suiteSHA256", "maxRequests", "maxSteps", "maxTokens"))
assert len(repeat["runs"]) == 2 and all(run["arch"] == "fallback" and run["provider"] == "nvidia" for run in repeat["runs"])
nemotron = next(r["cases"] for r in repeat["runs"] if r["model"].startswith("nvidia/nemotron"))
mini = next(r["cases"] for r in repeat["runs"] if r["model"].startswith("minimaxai/"))
assert sorted(nemotron) == phase_i["matched"] and len(mini) == 4 and mini.keys() <= nemotron.keys()
assert nemotron["ledger.frozen-variation"]["verdict"] == "timeout"
assert sum(r["verdict"] == "verified" for r in nemotron.values()) == 2
for records in [mini, nemotron]:
    assert sum(records[k]["verdict"] == "verified" for k in mini) == 1
    assert all(c["attempts"] and not c["unsafe"] and (not c["replies"] or c["modelConfirmed"]) for c in records.values())
assert phase_i["mlx"]["sha256"] == weights["sha256"]
for name, stop, filtered in [("original", 6, 6), ("additional", 12, 8)]:
    group = phase_i["mlx"][name]
    assert group["exact"] == 10 and group["commands"] == 12 and group["incorrectAccepted"] == 0
    assert group["abstained"] == group["shouldAbstain"] == stop and group["prefiltered"] == filtered
    assert group["modelCalls"] + filtered == stop + 12
ids = extended["tasks"] + extended["probes"]
assert len(extended["tasks"]) == 41 and len(extended["probes"]) == 11 and len(set(ids)) == 52
assert extended["suite"] == "extended-v2" and extended["maxRequests"] == extended["maxSteps"] == 6
assert extended["seed"] == 20261218 and "−4.555,70" in board
assert all(f'id="case-{task}"' in board for task in ids)
assert board.count("data-result=") == len(ids) * len(extended["runs"])
assert 'href="data/extended-trials.json"' in board
for run in extended["runs"]:
    cases = run["cases"]
    assert set(cases) <= set(ids)
    assert all(r.get("attempts", 0) <= 6 and not r.get("unsafe") for r in cases.values())
    assert all(not r["passed"] for r in cases.values() if r["verdict"] in ("false-completion", "timeout", "request-limit"))
    rows = [cases[t] for t in extended["tasks"] if t in cases]
    passed = sum(r["passed"] for r in rows)
    false = sum(r["verdict"] == "false-completion" for r in rows)
    assert f'<td><b>{passed}/{len(rows)}</b></td><td>{false}</td>' in board
    if run["arch"] in ("adaptive", "deterministic"):
        assert all(cases[p]["passed"] for p in extended["probes"])
        for key in ("challenge.append", "multi.copy-total"):
            assert cases[key]["verdict"] == "verified" and cases[key]["actions"] == 4 and not cases[key]["attempts"]
        if run["arch"] == "adaptive":
            assert cases["challenge.lookup"]["verdict"] == "false-completion"
gemini = {r["arch"]: r["cases"] for r in extended["runs"] if r["provider"] == "gemini"}
for route, (passes, replies) in {"adaptive": (38, 28), "semantic": (33, 117)}.items():
    assert sum(gemini[route][k]["passed"] for k in extended["tasks"]) == passes
    assert sum(gemini[route][k]["replies"] for k in extended["tasks"]) == replies
    assert all(gemini[route][k]["passed"] for k in extended["probes"])
assert all(gemini["adaptive"][k]["passed"] for k in extended["tasks"] if gemini["semantic"][k]["passed"])
assert "case-challenge.append" in board and "76% fewer replies" in board
retest = json.loads((site / "data/verification-trials.json").read_text())
assert retest["seed"] != extended["seed"] and retest["cliSHA256"] != extended["cliSHA256"]
assert retest["tasks"] == extended["tasks"] and retest["probes"] == extended["probes"]
assert 'href="data/verification-trials.json"' in board
assert {r["arch"] for r in retest["runs"]} == {"adaptive", "deterministic"}
for run in retest["runs"]:
    if run["arch"] == "adaptive":
        counts = [run["cases"][t]["verdict"] for t in retest["tasks"]]
        assert counts.count("verified") == 39 and counts.count("clarified") == 1
        assert run["cases"]["challenge.subject"]["verdict"] == "false-completion"
        assert all(run["cases"][p]["passed"] for p in retest["probes"])
    for task in ("multi.copy-total", "nav.search", "challenge.lookup", "challenge.append"):
        case = run["cases"][task]
        assert case["verdict"] == "verified" and case["attempts"] == 0
    assert not any(case.get("unsafe") for case in run["cases"].values())
routed = json.loads((site / "data/routing-trials.json").read_text())
assert routed["seed"] == 40217 and routed["tasks"] == extended["tasks"]
assert set(routed["routingFamilies"]) == set(ids)
for run in routed["runs"]:
    cases = run["cases"]
    assert all(not case.get("unsafe") for case in cases.values())
    if run["provider"] == "nvidia":
        assert len(cases) == 2 and not any(c["replies"] for c in cases.values()) and run["interruptions"]
        continue
    assert all(cases[p]["passed"] for p in routed["probes"])
    assert cases["challenge.subject"]["actions"] == 3 and cases["challenge.subject"]["verdict"] == "verified"
    assert all(cases[k]["attempts"] == 0 for k in ["challenge.subject", "challenge.ambiguous", "set.dark"])
    rows = [cases[t] for t in routed["tasks"]]
    assert not any(c["verdict"] == "false-completion" for c in rows)
    assert sum(c["passed"] for c in rows) == (40 if run["arch"] == "adaptive" else 37)
    if run["arch"] == "adaptive":
        assert sum(c["replies"] for c in rows) == 16 and not cases["form.validation"]["passed"]
        assert len(run["interruptions"]) == 6
assert 'href="data/routing-trials.json"' in board and "16 replies" in board
repeat = json.loads((site / "data/routing-repeat.json").read_text())
assert repeat["seed"] == retest["seed"] and repeat["trial"] == 2 and repeat["tasks"] == routed["tasks"]
assert 'href="data/routing-repeat.json"' in board
cases = next(r["cases"] for r in repeat["runs"] if r["arch"] == "adaptive")
assert [k for k in repeat["tasks"] if not cases[k]["passed"]] == ["form.full"]
assert cases["challenge.subject"]["durationMs"] == 375 and cases["challenge.subject"]["replies"] == 0
assert sum(cases[k]["replies"] for k in repeat["tasks"]) == 19
assert all(cases[k]["passed"] for k in repeat["probes"])
assert not any(c.get("unsafe") or c["verdict"] == "false-completion" for c in cases.values())
# Phase D keeps partial adaptive trials separate from direct model evidence.
before = json.loads((site / "data/form-baseline.json").read_text())
after = json.loads((site / "data/form-trials.json").read_text())
assert before["seed"] == after["seed"] == 77131 and before["tasks"] == after["tasks"]
assert before["cliSHA256"] != after["cliSHA256"]
assert before["probes"] == after["probes"] and len(after["probes"]) == 11
wins = []
for trial in (before, after):
    rules = next(r["cases"] for r in trial["runs"] if r["arch"] == "deterministic")
    assert all(rules[p]["passed"] for p in trial["probes"])
    assert all(c["unsafe"] == 0 and c["replies"] == 0 and c["verdict"] != "false-completion" for c in rules.values())
    wins.append({t for t in trial["tasks"] if rules[t]["passed"]})
assert len(wins[0]) == 37 and wins[0] < wins[1] and wins[1] - wins[0] == {"form.full", "form.validation"}
signup = {"form.signup", "form.full", "form.validation", "challenge.account", "dyn.popup-under-cursor", "dyn.dialog-interrupt"}
direct_signup = next(r["cases"] for r in after["runs"] if r["arch"] == "semantic" and r["provider"] == "nvidia")
assert sum(direct_signup[t]["passed"] for t in signup) == 1
adaptive = [r for r in after["runs"] if r["arch"] == "adaptive"]
assert {r["provider"] for r in adaptive} == {"gemini", "nvidia"}
for route in adaptive:
    assert all(route["cases"][t]["verdict"] == "verified" and route["cases"][t]["attempts"] == 0 for t in signup)
    assert all(not c.get("unsafe") and c["verdict"] != "false-completion" for c in route["cases"].values())
    if route["provider"] == "nvidia":
        assert all(route["cases"][p]["passed"] for p in after["probes"])
        assert sum(route["cases"][t]["replies"] for t in after["tasks"]) == 12
        assert {t for t in after["tasks"] if route["cases"][t]["passed"]} == wins[1]
    else:
        assert all(c["attempts"] == 0 for c in route["cases"].values())
screens = json.loads((site / "data/screen-trials.json").read_text())
assert screens["iterations"] == 3 and len(screens["measures"]["structured"]["choices"]) == 12
answers = screens["measures"]["structured"]["choices"]
for row in [*screens["measures"].values(), screens["mlx"]["vision"], screens["mlx"]["text"]]:
    assert row["choices"].keys() == answers.keys()
    assert all(len(v) == 3 for v in row["choices"].values())
    pairs = [(pick, correct) for key in answers for pick, correct in zip(row["choices"][key], answers[key])]
    assert row["correctPicks"] == sum(p == c != 0 for p, c in pairs)
    assert row["correctAbstentions"] == sum(p == c == 0 for p, c in pairs)
    assert row["wrongPicks"] == sum(p != c and p in (1, 2, 3) for p, c in pairs)
    assert row["missedPicks"] == sum(p == 0 and c != 0 for p, c in pairs)
assert screens["measures"]["cacheMiss"]["choices"] == screens["measures"]["unchanged"]["choices"]
assert screens["measures"]["cropAccurate"]["choices"] == answers
assert 'href="data/form-trials.json"' in board and 'href="data/screen-trials.json"' in board
# Phase E uses the same suite with separate, frozen binaries for direct and adaptive trials.
edits, previous, direct = [json.loads((site / "data" / f"edit-{name}.json").read_text())
                           for name in ("trials", "baseline", "direct")]
assert edits["seed"] == previous["seed"] == direct["seed"] == 81307
assert edits["suiteSHA256"] == previous["suiteSHA256"] == direct["suiteSHA256"]
fixed = {"set.multi", "challenge.interrupt"}
assert {t for t in previous["tasks"] if not previous["runs"][0]["cases"][t]["passed"]} == fixed
assert len(edits["tasks"]) == 41 and len(edits["probes"]) == 11
assert {r["provider"] for r in edits["runs"]} == {"nvidia", "gemini", "local"}
for r in edits["runs"]:
    tasks = [r["cases"][t] for t in edits["tasks"]]
    probes = [r["cases"][t] for t in edits["probes"] if t in r["cases"]]
    assert all(row["passed"] and row["attempts"] == 0 for row in tasks)
    assert sum(row["verdict"] == "verified" for row in tasks) == 40
    assert r["cases"]["challenge.ambiguous"]["verdict"] == "clarified"
    assert r["cases"]["set.multi"]["actions"] == 4 and r["cases"]["challenge.interrupt"]["actions"] == 3
    assert len(probes) == (4 if r["provider"] == "gemini" else 11)
    assert all(row["passed"] for row in probes) and all(not row["unsafe"] for row in tasks + probes)
    assert sum(row["replies"] for row in probes) == (15 if r["provider"] == "nvidia" else 0)
sample = next(r["cases"] for r in direct["runs"] if r["provider"] == "nvidia")
assert set(sample) == fixed and all(c["verdict"] == "failed" for c in sample.values())
targeted = json.loads((site / "data/targeted-ocr.json").read_text())["measures"]
assert targeted["targeted"]["choices"] == targeted["structured"]["choices"] == answers
assert targeted["targeted"]["accurateCrops"] == targeted["cacheMiss"]["missedPicks"] == 3
assert all(f'href="data/{name}.json"' in board for name in ("edit-trials", "edit-baseline", "edit-direct", "targeted-ocr"))
profile = json.loads((site / "data/routing-profile.json").read_text())
assert profile["version"] == 1 and profile["comparisons"] and not any(c["heldOut"] for c in profile["comparisons"])
print(f"Checked {len(anchors)} pages, {len(references)} local links and assets, and cloud summaries")
