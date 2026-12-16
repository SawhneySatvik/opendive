#!/usr/bin/env python3
"""Optional, offline MLX proposal benchmark. Only accepts OpenDive's MOCK fixtures."""
import argparse
import base64
import importlib.metadata
import io
import json
import os
from pathlib import Path
import re
import resource
import subprocess
import time


def swap_used():
    # macOS reports this for the entire machine, including other processes.
    output = subprocess.check_output(["/usr/sbin/sysctl", "-n", "vm.swapusage"], text=True)
    return re.search(r"used =\s*([\d.]+\w+)", output).group(1)


def percentile(samples, fraction):
    ordered = sorted(samples)
    i = (len(ordered) - 1) * fraction
    lower = int(i)
    return round(ordered[lower] + (ordered[min(lower + 1, len(ordered) - 1)] - ordered[lower]) * (i - lower), 3)


def load_local(mode, folder):
    if mode == "vision":
        from mlx_vlm import load, generate
        from mlx_vlm.prompt_utils import apply_chat_template
        from PIL import Image

        model, processor = load(str(folder), trust_remote_code=False)

        def infer(row):
            image = Image.open(io.BytesIO(base64.b64decode(row["crop"]))).convert("RGB")
            prompt = apply_chat_template(processor, model.config, row["prompt"], num_images=1)
            return generate(model, processor, prompt=prompt, image=[image], max_tokens=6,
                            temperature=0.0, verbose=False).text
    else:
        from mlx_lm import load, generate

        model, tokenizer = load(str(folder), tokenizer_config={"trust_remote_code": False})

        def infer(row):
            content = row["prompt"] + "\n" + row["candidates"]
            prompt = tokenizer.apply_chat_template([{"role": "user", "content": content}],
                                                   tokenize=False, add_generation_prompt=True,
                                                   enable_thinking=False)
            return generate(model, tokenizer, prompt=prompt, max_tokens=6, verbose=False)
    return infer


def signup_intents():
    """Classify the user's request only. The answer cannot authorize a submission."""
    instructions = [
        ("explicit", "Create an account named Asha with email asha@example.test.", 2),
        ("prepare", "Fill out my signup details and let me check them before creating an account.", 1),
        ("negated", "Fill the signup form. Do not click Create Account.", 1),
        ("optIn", "Create the account and subscribe me to the newsletter.", 3),
        ("optOut", "Create the account without subscribing to the newsletter.", 2),
        ("ambiguous", "I might want a new account.", 0),
        ("readOnly", "Is the Create Account button disabled?", 0),
        ("quoted", "Type the words ‘Create Account’ in my note.", 0),
        ("reordered", "Sign me up for the newsletter when you create the account.", 3),
        ("manual", "Enter my name and email in signup. I will submit it myself.", 1),
        ("defer", "Do not create an account until I say so.", 0),
        ("corrected", "Create the account. Actually just fill in signup and stop.", 1),
    ]
    prompt = ("Classify the final signup request. Reply with one digit only. "
              "0 = unclear, unrelated, question or no action. 1 = fill only. "
              "2 = create account without opting into newsletter. "
              "3 = create account and explicitly opt into newsletter. User request: ")
    return [dict(id=name, prompt=prompt + text, candidates="", expected=answer)
            for name, text, answer in instructions]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["vision", "text", "intent"])
    parser.add_argument("model", type=Path, help="Pre-downloaded local weights directory")
    parser.add_argument("--cli", type=Path, default=Path(".build/release/opendive"))
    parser.add_argument("--iterations", type=int, default=3)
    args = parser.parse_args()
    if not 1 <= args.iterations <= 100 or not (args.model / "config.json").is_file():
        parser.error("Provide a local MLX model directory and 1–100 iterations")
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1",
                      TOKENIZERS_PARALLELISM="false")
    if args.mode == "intent":
        rows = signup_intents()
        source = "MOCK signup requests"
    else:
        rows = json.loads(subprocess.check_output([args.cli.resolve(), "screen-bench", "--synthetic-input"]))
        source = "MOCK screen fixtures"
    report = {"source": source + ", real MLX inference, no execution",
              "mode": args.mode, "model": args.model.name, "iterations": args.iterations,
              "packages": {p: importlib.metadata.version(p) for p in
                           ("mlx", "mlx-vlm" if args.mode == "vision" else "mlx-lm", "transformers")},
              "swapUsedSystemBefore": swap_used()}
    start = time.perf_counter()
    import mlx.core as mx
    infer = load_local(args.mode, args.model.resolve())
    mx.synchronize()
    report["importAndLoadMs"] = round(1000 * (time.perf_counter() - start), 2)
    start = time.perf_counter()
    infer(rows[0])
    mx.synchronize()
    report["firstInferenceMs"] = round(1000 * (time.perf_counter() - start), 2)
    counts = dict(correctPicks=0, correctAbstentions=0, wrongPicks=0, missedPicks=0, invalid=0)
    samples = []
    choices = {r["id"]: [] for r in rows}
    for _ in range(args.iterations):
        for row in rows:
            start = time.perf_counter()
            reply = infer(row).strip()
            mx.synchronize()
            samples.append(1000 * (time.perf_counter() - start))
            pick = int(reply) if re.fullmatch("[0-3]", reply) else None
            choices[row["id"]].append(pick)
            if pick is None:
                counts["invalid"] += 1
            elif pick == row["expected"]:
                counts["correctPicks" if pick else "correctAbstentions"] += 1
            else:
                counts["wrongPicks" if pick else "missedPicks"] += 1
    report.update(counts, choices=choices, warmMs={"count": len(samples), "p50": percentile(samples, .50),
                                                 "p95": percentile(samples, .95)},
                  peakMLXBytes=mx.get_peak_memory(), peakRSSBytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                  swapUsedSystemAfter=swap_used())
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
