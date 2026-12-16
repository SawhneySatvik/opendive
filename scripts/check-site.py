"""Check the static site and published evidence without a browser or network."""
from html.parser import HTMLParser
from pathlib import Path
import re
import json
from urllib.parse import unquote, urlsplit

root = Path(__file__).resolve().parents[1]
site = root / "site"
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
            references.append((self.path, attrs["content"]))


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
assert len(anchors) == 10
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
for run in json.loads((site / "data/cloud-benchmarks.json").read_text()):
    assert run["tasks"] > 0 and 0 <= run["taskSuccess"] <= 1
    assert run["model"] in (site / "models.html").read_text()
print(f"Checked {len(anchors)} pages, {len(references)} local links and assets, and cloud summaries")
