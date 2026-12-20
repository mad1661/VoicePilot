#!/usr/bin/env bash
# Downloads a speaker-embedding ONNX checkpoint and documents CoreML conversion.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$HOME/Library/Application Support/VoicePilot/models"
mkdir -p "$DEST"

MODEL_URL="${SPEAKER_MODEL_URL:-https://github.com/wenet-e2e/wespeaker/releases/download/v1.0.0/wespeaker_voxceleb_resnet34.onnx}"
OUT="$DEST/wespeaker_resnet34.onnx"

echo "Fetching speaker embedding model to $OUT"
curl -L "$MODEL_URL" -o "$OUT"

cat <<EOF

Model saved: $OUT

Convert to CoreML on your Mac (one-time, requires coremltools):
  python3 -m pip install coremltools onnx
  python3 <<'PY'
import coremltools as ct
import onnx
model = onnx.load("$OUT")
# Replace with the exact WeSpeaker→CoreML converter script for your checkpoint.
mlmodel = ct.converters.onnx.convert(model)
mlmodel.save("$DEST/WespeakerEmbedding.mlpackage")
PY

Point VoicePilot to: $DEST/WespeakerEmbedding.mlpackage
EOF