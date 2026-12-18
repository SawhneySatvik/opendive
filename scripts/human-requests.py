"""Fetch pinned human-written OSWorld instruction strings. Never execute upstream setup or scripts."""
import hashlib
import json
from pathlib import Path
import sys
import urllib.request
from uuid import UUID

REVISION = "824274da89357f35f0be3d2dcb5c1f568c0ebf80"
MANIFEST = Path(__file__).resolve().parents[1] / "benchmarks/fixtures/phase-k-human.json"


def source(row):
    group = row["app"]
    if group not in {"os", "vlc", "vs_code"} or str(UUID(row["id"])) != row["id"]:
        raise ValueError("Invalid example ID")
    return f"https://raw.githubusercontent.com/xlang-ai/OSWorld/{REVISION}/evaluation_examples/examples/{group}/{row['id']}.json"


def collect(fetch):
    requests = {}
    for row in json.loads(MANIFEST.read_text()):
        instruction = json.loads(fetch(source(row)))["instruction"]
        if hashlib.sha256(instruction.encode()).hexdigest() != row["sha256"]:
            raise ValueError("Unexpected instruction digest")
        requests[row["id"]] = instruction
    if len(requests) != 12:
        raise ValueError("Incomplete catalog")
    return requests


if __name__ == "__main__":
    def fetch(url):
        with urllib.request.urlopen(url, timeout=20) as stream:
            return stream.read(500000)
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/human-requests.py OUTPUT.json")
    payload = collect(fetch)
    with Path(sys.argv[1]).open("x") as output:
        print(json.dumps(payload, indent=2, sort_keys=True), file=output)
