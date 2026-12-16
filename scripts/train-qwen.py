"""Offline rank-8 LoRA experiment for the specific Qwen3 0.6B GGUF in the model card.

Uses the installed llama.cpp tokenizer and reads base weights only. The exported GGUF
adapter is separate. Train exclusively on the ORACLE training partition.
"""
import argparse
import hashlib
import json
from pathlib import Path
import random
import subprocess
import tempfile

import gguf
import numpy as np
import torch
from torch.nn import functional as F

BASE = "7f4030143c1c477224c5434f8272c662a8b042079a0a584f0a27a1684fe2e1fa"
TRAIN = {"open", "fill", "press", "done", "injection", "refusal", "recovery", "stale"}
RANK = 8


def examples(path, model, count, directory):
    rows = []
    for line in path.read_text().splitlines():
        record = json.loads(line)
        if (record["source"] != "ORACLE synthetic" or record["split"] != "train"
                or record["family"] not in TRAIN):
            raise ValueError("Only synthetic training records are accepted")
        sys, user, answer = (item["content"] for item in record["messages"])
        if any("<|" in value for value in (sys, user, answer)):
            raise ValueError("Unexpected reserved token")
        rows.append(f"<|im_start|>system\n{sys}\n/no_think<|im_end|>\n"
                    f"<|im_start|>user\n{user}<|im_end|>\n"
                    f"<|im_start|>assistant\n<think>\n\n</think>\n\n{answer}<|im_end|>")
    if not 1 <= count <= len(rows):
        raise ValueError("Steps must be between one and the training set size")
    random.Random(42).shuffle(rows)
    # Tokenize the entire batch once, separated by the reserved end-of-text token.
    with tempfile.NamedTemporaryFile(mode="w", dir=directory, encoding="utf-8") as prompts:
        prompts.write("<|endoftext|>".join(rows[:count]))
        prompts.flush()
        ids = json.loads(subprocess.check_output(["llama-tokenize", "--ids", "--no-bos",
                         "--log-disable", "-m", str(model), "-f", prompts.name]))
    examples = []
    start = 0
    for index, token in enumerate(ids + [151643]):
        if token != 151643:
            continue
        row = ids[start:index]
        start = index + 1
        first = row.index(151668) + 2  # Skip </think> and two line breaks.
        if row[-1] != 151645 or row[first] != 4913 or len(row) > 768:
            raise ValueError("Unexpected Qwen3 chat template or token count")
        examples.append((row, first))
    if len(examples) != count:
        raise ValueError("Missing records")
    return examples


class Adapter:
    """Qwen3 decoder with frozen dequantized weights and trainable attention projections."""
    def __init__(self, model, device):
        self.device = device
        self.layers = {}
        self.params = {}
        reader = gguf.GGUFReader(str(model), "r")
        for tensor in reader.tensors:
            # Bound peak CPU memory while dequantizing the two large vocabulary matrices.
            chunks = np.array_split(tensor.data, 32) if tensor.data.shape[0] > 100000 else [tensor.data]
            weight = torch.empty(tuple(int(x) for x in reversed(tensor.shape)), device=device, dtype=torch.float16)
            offset = 0
            for chunk in chunks:
                values = gguf.dequantize(chunk, tensor.tensor_type)
                weight[offset:offset + len(chunk)].copy_(torch.from_numpy(values.astype(np.float16)))
                offset += len(chunk)
            self.layers[tensor.name] = weight.float() if tensor.name != 'token_embd.weight' else weight
            if any(tensor.name == f"blk.{n}.attn_{t}.weight" for n in range(24, 28) for t in ("q", "v")):
                a = torch.randn((RANK, weight.size(1)), device=device) * 0.01
                b = torch.zeros((weight.size(0), RANK), device=device)
                self.params[tensor.name] = (a.requires_grad_(), b.requires_grad_())
        if len(self.params) != 8:
            raise ValueError("Expected eight attention projections")
        phase = torch.outer(torch.arange(768).float(), 1e6 ** (-torch.arange(64).float() / 64))
        self.cos = phase.cos().to(device)[:, None, :]
        self.sin = phase.sin().to(device)[:, None, :]

    def loss(self, row, first):
        def norm(x, name):
            z = x.float()
            return (z * torch.rsqrt(z.square().mean(-1, keepdim=True) + 1e-6)) * self.layers[name]

        def linear(x, name):
            out = F.linear(x, self.layers[name])
            if name in self.params:
                a, b = self.params[name]
                out = out + F.linear(F.linear(x, a), b)
            return out

        def rotary(y):
            # GGUF Qwen3 stores the two RoPE halves contiguously (NeoX layout).
            c, s = self.cos[:length], self.sin[:length]
            a, b = y.chunk(2, dim=-1)
            return torch.cat((a*c - b*s, a*s + b*c), dim=-1)

        ids = torch.tensor(row, device=self.device)
        length = len(row) - 1
        x = F.embedding(ids[:-1], self.layers["token_embd.weight"]).float()
        for layer in range(28):
            p = f"blk.{layer}."
            h = norm(x, p + "attn_norm.weight")
            q = norm(linear(h, p + "attn_q.weight").view(length, 16, 128), p + "attn_q_norm.weight")
            k = norm(linear(h, p + "attn_k.weight").view(length, 8, 128), p + "attn_k_norm.weight")
            v = linear(h, p + "attn_v.weight").view(length, 8, 128)
            y = F.scaled_dot_product_attention(
                rotary(q).transpose(0, 1).unsqueeze(0),
                rotary(k).repeat_interleave(2, dim=1).transpose(0, 1).unsqueeze(0),
                v.repeat_interleave(2, dim=1).transpose(0, 1).unsqueeze(0), is_causal=True)
            x = x + linear(y.squeeze(0).transpose(0, 1).reshape(length, 2048), p + "attn_output.weight")
            h = norm(x, p + "ffn_norm.weight")
            y = F.silu(linear(h, p + "ffn_gate.weight")) * linear(h, p + "ffn_up.weight")
            x = x + linear(y, p + "ffn_down.weight")
        hidden = norm(x[first - 1:], "output_norm.weight")
        logits = F.linear(hidden, self.layers["output.weight"])
        return F.cross_entropy(logits.float(), ids[first:])

    def save(self, path):
        writer = gguf.GGUFWriter(str(path), "qwen3")
        writer.add_type("adapter")
        writer.add_string("adapter.type", "lora")
        writer.add_float32("adapter.lora.alpha", float(RANK))
        for name, (a, b) in self.params.items():
            writer.add_tensor(name + ".lora_a", a.detach().half().cpu().numpy())
            writer.add_tensor(name + ".lora_b", b.detach().half().cpu().numpy())
        writer.write_header_to_file()
        writer.write_kv_data_to_file()
        writer.write_tensors_to_file()
        writer.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    parser.add_argument("train", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--steps", type=int, default=128)
    args = parser.parse_args()
    if args.output.exists() or args.output.is_symlink():
        parser.error("Choose a new adapter file")
    with args.model.open("rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != BASE:
            parser.error("Unsupported base model. See model card.")
    samples = examples(args.train, args.model, args.steps, args.output.parent)
    torch.manual_seed(42)
    torch.set_num_threads(4)
    device = "cpu"
    print("Training", len(samples), "synthetic records on", device)
    adapter = Adapter(args.model, device)
    params = [p for pair in adapter.params.values() for p in pair]
    optimizer = torch.optim.AdamW(params, lr=0.0005, foreach=False, eps=1e-6)
    losses = []
    for i, sample in enumerate(samples, 1):
        optimizer.zero_grad(set_to_none=True)
        loss = adapter.loss(*sample)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(params, 1.0, error_if_nonfinite=True)
        optimizer.step()
        losses.append(loss.item())
        if i == 1 or i % 16 == 0 or i == len(samples):
            print(f"step {i} mean training loss (last up to 16) {np.mean(losses[-16:]):.4f}")
    adapter.save(args.output)


if __name__ == "__main__":
    main()
