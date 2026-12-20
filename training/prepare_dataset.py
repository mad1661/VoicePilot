#!/usr/bin/env python3
"""Convert VoicePilot traces + seed navigation examples into ChatML JSONL."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

SYSTEM_PROMPT = (
    "You are VoicePilot, a macOS desktop action router. Respond with JSON only: "
    '{"actions":[{"kind":"scrollDown","parameters":{}}]}'
)


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.exists():
        return []
    rows: list[dict[str, Any]] = []
    with path.open() as f:
        for line in f:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    return rows


def trace_to_chatml(row: dict[str, Any]) -> dict[str, Any] | None:
    try:
        action = json.loads(row.get("actionJSON", "{}"))
    except json.JSONDecodeError:
        return None
    user = {
        "spoken": row.get("spokenCommand", ""),
        "app": row.get("frontmostApp", ""),
        "ax": row.get("compactAXElements", "{}"),
    }
    assistant = json.dumps({"actions": [action]})
    return {
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": json.dumps(user)},
            {"role": "assistant", "content": assistant},
        ]
    }


def seed_examples() -> list[dict[str, Any]]:
    seeds = [
        ("scroll down", "scrollDown", {}),
        ("switch to safari", "switchApp", {"app": "Safari"}),
        ("click submit", "clickElement", {"label": "Submit"}),
        ("close tab", "closeTab", {}),
        ("copy", "copy", {}),
    ]
    out = []
    for spoken, kind, params in seeds:
        user = {"spoken": spoken, "app": "Safari", "ax": "{\"roots\":[]}"}
        assistant = json.dumps({"actions": [{"kind": kind, "parameters": params}]})
        out.append(
            {
                "messages": [
                    {"role": "system", "content": SYSTEM_PROMPT},
                    {"role": "user", "content": json.dumps(user)},
                    {"role": "assistant", "content": assistant},
                ]
            }
        )
    return out


def write_jsonl(path: Path, rows: list[dict[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--traces",
        type=Path,
        help="JSONL trace file (default: ~/Library/Application Support/VoicePilot/traces.jsonl)",
    )
    parser.add_argument("--out-dir", type=Path, default=Path("training/data"))
    parser.add_argument("--valid-ratio", type=float, default=0.1)
    args = parser.parse_args()

    traces_path = args.traces or (Path.home() / "Library/Application Support/VoicePilot/traces.jsonl")
    traces = load_jsonl(traces_path)
    chat_rows = [r for t in traces if (r := trace_to_chatml(t))]
    chat_rows.extend(seed_examples())

    split = max(1, int(len(chat_rows) * args.valid_ratio))
    valid = chat_rows[:split]
    train = chat_rows[split:] or chat_rows

    write_jsonl(args.out_dir / "train.jsonl", train)
    write_jsonl(args.out_dir / "valid.jsonl", valid)
    print(f"wrote train={len(train)} valid={len(valid)} to {args.out_dir}")


if __name__ == "__main__":
    main()