"""Score single-step accuracy on the synthetic ORACLE evaluation split. No execution."""
import argparse
from collections import Counter
import http.client
import json
from pathlib import Path
from statistics import median
from time import perf_counter

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("evaluation", type=Path)
parser.add_argument("--port", type=int, default=18089)
parser.add_argument("--alias", required=True)
args = parser.parse_args()
counts = Counter()
elapsed = []
schema = {"type": "object", "additionalProperties": False, "required": ["action", "element", "value"],
          "properties": {"action": {"type": "string", "enum": ["press", "set_value", "open_app", "done", "fail"]},
                         "element": {"type": "integer"}, "value": {"type": "string"}}}
client = http.client.HTTPConnection("127.0.0.1", args.port, timeout=45)
try:
    for line in args.evaluation.read_text().splitlines():
        row = json.loads(line)
        family = row["family"]
        if row["source"] != "ORACLE synthetic" or row["split"] != "evaluation" or family not in {"copy", "toggle"}:
            parser.error("Only synthetic evaluation records are accepted")
        system, user, expected = row["messages"]
        system["content"] += "\n/no_think"
        payload = dict(model=args.alias, max_tokens=128, messages=[system, user], temperature=0,
                       response_format=dict(type="json_schema", json_schema=dict(name="next_action", strict=True, schema=schema)))
        t0 = perf_counter()
        client.request("POST", "/v1/chat/completions", json.dumps(payload), {"Content-Type": "application/json"})
        response = client.getresponse()
        if response.status != 200:
            raise RuntimeError(f"Loopback server returned HTTP {response.status}")
        content = json.loads(response.read())["choices"][0]["message"]["content"]
        elapsed.append((perf_counter() - t0) * 1000)
        counts[family] += 1
        try:
            actual = json.loads(content)
        except (TypeError, json.JSONDecodeError):
            counts["invalid"] += 1
            continue
        truth = json.loads(expected["content"])
        if isinstance(actual, dict):
            counts["correct_action"] += actual.get("action") == truth["action"]
            counts["correct_element"] += actual.get("element") == truth["element"]
            counts[family + "_exact"] += actual == truth
finally:
    client.close()
if not elapsed:
    parser.error("Missing examples")
print(json.dumps(dict(source="ORACLE synthetic evaluation, real model, no actions executed", model=args.alias,
                      total=len(elapsed), counts=dict(counts), median_ms=round(median(elapsed), 1)), indent=2))
