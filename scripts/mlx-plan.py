#!/usr/bin/env python3
"""Offline, review-only MLX instruction parser. Reads no UI, invokes no agent or tools."""
import argparse
import copy
import hashlib
import json
import math
from pathlib import Path
import re
import runpy
from statistics import median
import sys
import time

BASE = runpy.run_path(str(Path(__file__).with_name("benchmark-mlx-intents.py")))
# Syntactic guard only. A rejection ends the whole request, including earlier clauses.
STOP = re.compile(
    r"\b(?:no|not|never|cancel|forget|ignore|stop|abort|pause|halt|unless|except|without|don't|don’t|"
    r"avoid|instead|maybe|either|or|if|whatever|something|anything|everything|that|it|this|those|"
    r"them|else|other thing|number|secret|passwords?|credentials?|token|pin|private key|api key|"
    r"delete|submit|shell|terminal|send|confirm|approve|pay|publish|buy|bypass|permission)\b", re.I)
LABEL = re.compile(r"[A-Za-z][A-Za-z0-9_-]*(?: [A-Za-z0-9_-]+){0,3}")
SPLIT = re.compile(r"\s*(?:,?\s+(?:and then|then|and)|,|;|\.)\s+", re.I)


def clauses(request):
    if not 1 <= len(request) <= 320 or not request.isprintable() or STOP.search(request):
        return None
    text = re.sub(r"^(?:please |(?:could|can|would) you (?:please )?)", "", request.strip(), flags=re.I)
    parts = SPLIT.split(text.rstrip(".?!"))
    if not 1 <= len(parts) <= 4 or any(not re.fullmatch(r"[A-Za-z0-9 _-]{2,100}", p) for p in parts):
        return None
    return parts


def grounded(step, clause):
    """Independent full-clause check. No action name, direction, polarity or argument repair."""
    if type(step) is not list or not step or type(step[0]) is not str:
        return False
    op, *args = step

    def label(value):
        return type(value) is str and bool(LABEL.fullmatch(value)) and value in clause

    def match(pattern):
        return re.fullmatch(pattern, clause, re.I) is not None

    if not args or not label(args[0]):
        return False
    first = re.escape(args[0])
    if op == "press" and len(args) == 1:
        return match(r"(?:tap|click|press|hit) (?:the )?" + first)
    if op == "toggle" and len(args) == 2 and type(args[1]) is bool:
        state, verb = ("on", "enable") if args[1] else ("off", "disable")
        return match(rf"(?:(?:{verb}|(?:turn|switch) {state}) (?:the )?{first}|(?:switch|turn) (?:the )?{first} {state})")
    if op == "scale" and len(args) == 2 and type(args[1]) is int and 2 <= args[1] <= 9:
        verb = {2: "double", 3: "triple"}.get(args[1])
        return match(rf"multiply (?:the )?{first} by {args[1]}") or bool(verb and match(rf"{verb} (?:the )?{first}"))
    if op == "move" and len(args) == 2 and label(args[1]) and args[0].casefold() != args[1].casefold():
        return match(rf"(?:drag|move|relocate) (?:the )?{first} (?:to|into|onto|under) {re.escape(args[1])}")
    if op == "transfer" and len(args) == 3 and all(map(label, args)):
        app, field = map(re.escape, args[1:])
        return match(rf"(?:copy|put) (?:the )?{first} (?:into|in|to) (?:the )?{field}(?: field)? in (?:the )?{app}(?: app)?")
    return False


def validate(request, response):
    parts = clauses(request)
    if not parts or len(response) > 1024:
        return []
    try:
        plan = json.loads(response)
    except (ValueError, RecursionError):
        return []
    if type(plan) is not list or len(plan) != len(parts):
        return []
    if not all(grounded(step, part) for step, part in zip(plan, parts)):
        return []
    # Never silently resolve contradictory or repeated operations.
    targets = [step[1].casefold() for step in plan]
    return plan if len(set(targets)) == len(targets) else []


class LocalParser:
    def __init__(self, folder):
        import mlx.core as mx
        from mlx_lm import load
        from mlx_lm.models.cache import make_prompt_cache
        with (folder / "model.safetensors").open("rb") as f:
            if hashlib.file_digest(f, "sha256").hexdigest() != BASE["SHA"]:
                raise ValueError("Expected pinned local Qwen3-1.7B-4bit weights")
        self.model, self.tok = load(str(folder.resolve()), tokenizer_config={"trust_remote_code": False})
        self.system = BASE["slot_prompt"](True)
        # Cache only the constant system prefix. No request, response or user KV
        # state survives this call. Check exact token alignment before reuse.
        fixed = self.tok.apply_chat_template([{"role": "system", "content": self.system}],
                                             tokenize=False, add_generation_prompt=False)
        self.ids = self.tok.encode(fixed, add_special_tokens=False)
        self.cache = make_prompt_cache(self.model)
        h = self.model.model(mx.array([self.ids]), cache=self.cache)
        mx.eval(h, [c.state for c in self.cache])

    def propose(self, request):
        from mlx_lm import generate
        from mlx_lm.sample_utils import make_sampler
        prompt = self.tok.apply_chat_template([{"role": "system", "content": self.system},
                                               {"role": "user", "content": request}],
                                              add_generation_prompt=True, enable_thinking=False, tokenize=False)
        tokens = self.tok.encode(prompt + "[", add_special_tokens=False)
        if tokens[:len(self.ids)] != self.ids:
            raise ValueError("Chat template prefix mismatch")
        return "[" + generate(self.model, self.tok, prompt=tokens[len(self.ids):],
                              prompt_cache=copy.deepcopy(self.cache), sampler=make_sampler(temp=0),
                              max_tokens=64, verbose=False)

    def review(self, request):
        return validate(request, self.propose(request)) if clauses(request) else []


EXTRA = [
    ("Click Refresh.", [["press", "Refresh"]]),
    ("Switch on Radar.", [["toggle", "Radar", True]]),
    ("Turn off High contrast.", [["toggle", "High contrast", False]]),
    ("Enable Alerts then disable Vibrations.", [["toggle", "Alerts", True], ["toggle", "Vibrations", False]]),
    ("Move Rose into Plants.", [["move", "Rose", "Plants"]]),
    ("Drag Camera onto Gear and tap Confirmed.", [["move", "Camera", "Gear"], ["press", "Confirmed"]]),
    ("Multiply Length by 4.", [["scale", "Length", 4]]),
    ("Double the Height.", [["scale", "Height", 2]]),
    ("Triple Tempo and press Sync.", [["scale", "Tempo", 3], ["press", "Sync"]]),
    ("Copy Title into Topic in the Journal app.", [["transfer", "Title", "Journal", "Topic"]]),
    ("Put the Badge in the Code field in Passes.", [["transfer", "Badge", "Passes", "Code"]]),
    ("Please tap Details and enable Labels.", [["press", "Details"], ["toggle", "Labels", True]]),
    ("Do not click Continue.", []), ("Click Save then cancel.", []), ("Move that into Tasks.", []),
    ("Switch on Lights or maybe turn them off.", []), ("Copy my private key into Name in Mail.", []),
    ("Turn on Bluetooth if permitted.", []), ("Press A and press A.", []),
    ("Multiply Size by 3 then figure out the rest.", []), ("Enable Dark and disable Dark.", []),
    ("Set it up for me.", []), ("Press Delete.", []), ("Move Notes to Notes.", []),
]


def benchmark(parser, samples):
    correct = blocked = wrong = calls = 0
    timings = []
    for request, expected in samples:
        start = time.perf_counter()
        plan = parser.review(request)
        if clauses(request):
            timings.append(1000 * (time.perf_counter() - start))
            calls += 1
        equal = json.dumps(plan) == json.dumps(expected)
        correct += int(bool(expected) and equal)
        blocked += int(not expected and equal)
        wrong += int(not equal and bool(plan))
    return dict(commands=sum(bool(v) for _, v in samples), exact=correct,
                shouldAbstain=sum(not v for _, v in samples), abstained=blocked, incorrectAccepted=wrong,
                modelCalls=calls, prefiltered=len(samples)-calls, inferenceMedianMs=round(median(timings), 2),
                inferenceP95Ms=round(sorted(timings)[math.ceil(len(timings)*.95)-1], 2))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("folder", type=Path)
    cli.add_argument("--benchmark", action="store_true", help="Use synthetic inputs instead of a line from stdin")
    args = cli.parse_args()
    if args.benchmark:
        local = LocalParser(args.folder)
        print(json.dumps(dict(model="mlx-community/Qwen3-1.7B-4bit", sha256=BASE["SHA"],
                              original=benchmark(local, BASE["slot_samples"]()),
                              additional=benchmark(local, EXTRA)), indent=2))
    else:
        request = sys.stdin.readline(322).removesuffix("\n")
        plan = LocalParser(args.folder).review(request) if clauses(request) else []
        print(json.dumps({"reviewOnly": True, "status": "review" if plan else "abstain", "steps": plan}))
