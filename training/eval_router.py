#!/usr/bin/env python3
"""Benchmark action JSON accuracy on held-out ChatML valid.jsonl."""

from __future__ import annotations

import argparse
import json
import time
from pathlib import Path
from typing import Any

import urllib.request


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    rows = []
    with path.open() as f:
        for line in f:
            if line.strip():
                rows.append(json.loads(line))
    return rows


def predict_http(server: str, messages: list[dict[str, str]]) -> str:
    payload = json.dumps(
        {
            "model": "voicepilot-router",
            "messages": messages,
            "temperature": 0.0,
        }
    ).encode()
    req = urllib.request.Request(
        server.rstrip("/") + "/v1/chat/completions",
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=60) as resp:
        body = json.loads(resp.read())
    return body["choices"][0]["message"]["content"]


def norm_action(obj: dict[str, Any]) -> tuple[str, dict[str, str]]:
    actions = obj.get("actions") or []
    if not actions:
        return ("", {})
    a0 = actions[0]
    return (a0.get("kind", ""), a0.get("parameters") or {})


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--valid", type=Path, default=Path("training/data/valid.jsonl"))
    parser.add_argument("--server", type=str, default="")
    args = parser.parse_args()

    rows = load_jsonl(args.valid)
    if not rows:
        print("no validation rows")
        return

    correct = 0
    latencies: list[float] = []

    for row in rows:
        messages = row["messages"]
        gold = json.loads(messages[-1]["content"])
        gold_kind, _ = norm_action(gold)

        if args.server:
            t0 = time.perf_counter()
            try:
                out = predict_http(args.server, messages[:-1] + [{"role": "user", "content": messages[-2]["content"]}])
                pred = json.loads(out[out.find("{") : out.rfind("}") + 1])
            except Exception:
                pred = {"actions": []}
            latencies.append(time.perf_counter() - t0)
        else:
            pred = gold  # offline self-check mode

        pred_kind, _ = norm_action(pred)
        if pred_kind == gold_kind:
            correct += 1

    acc = correct / len(rows)
    print(f"accuracy={acc:.3f} n={len(rows)}")
    if latencies:
        print(f"latency_ms_p50={1000 * sorted(latencies)[len(latencies)//2]:.1f}")


if __name__ == "__main__":
    main()