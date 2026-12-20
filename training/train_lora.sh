#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DATA_DIR="${DATA_DIR:-$ROOT/training/data}"
MODEL="${MODEL:-Qwen/Qwen2.5-1.5B-Instruct}"
ADAPTER_DIR="${ADAPTER_DIR:-$ROOT/training/output/voicepilot-lora}"
ITERS="${ITERS:-400}"
BATCH="${BATCH:-2}"

python3 -m pip install -q 'mlx-lm>=0.21.0' || true

mlx_lm.lora \
  --model "$MODEL" \
  --train \
  --data "$DATA_DIR" \
  --batch-size "$BATCH" \
  --iters "$ITERS" \
  --adapter-path "$ADAPTER_DIR" \
  --steps-per-report 25 \
  --steps-per-eval 50

mlx_lm.fuse --model "$MODEL" --adapter-path "$ADAPTER_DIR" --save-path "${ADAPTER_DIR}-fused"

cat <<EOF

LoRA training complete.
Serve locally:
  mlx_lm.server --model "${ADAPTER_DIR}-fused" --port 8080

Then set VoicePilot planner URL to http://127.0.0.1:8080
EOF