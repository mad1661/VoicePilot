#!/usr/bin/env python3
"""Build the Neural Voice ID model for VoicePilot.

Downloads the pretrained WeSpeaker CAM++ (English, VoxCeleb) ONNX checkpoint published by the
sherpa-onnx project, converts it to CoreML (FLOAT32, fixed 200-frame x 80-bin input = 2.0 s),
compiles it to Sources/VoicePilotMac/Models/WeSpeakerCAMPP.mlmodelc, and checks numerical parity
against ONNX Runtime.

One-time setup (Python 3.11 recommended):
    python3 -m venv .venv && source .venv/bin/activate
    pip install "torch==2.7.0" "torchvision==0.22.0" "numpy<2.3" onnx onnxruntime onnx2torch coremltools

Usage:
    python3 scripts/export-speaker-model.py
    ./scripts/build-app.sh
"""
import argparse
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

MODEL_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
    "speaker-recongition-models/wespeaker_en_voxceleb_CAM++.onnx"
)
ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUT = ROOT / "Sources" / "VoicePilotMac" / "Models" / "WeSpeakerCAMPP.mlmodelc"
FRAMES = 200
MELS = 80


def register_prod_op():
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch.ops import _get_inputs
    from coremltools.converters.mil.frontend.torch.torch_op_registry import register_torch_op

    @register_torch_op(override=True)
    def prod(context, node):  # coremltools has no built-in converter for aten::prod
        inputs = _get_inputs(context, node)
        x = inputs[0]
        if len(inputs) <= 1 or inputs[1] is None:
            res = mb.reduce_prod(x=x, name=node.name)
        else:
            axis = inputs[1].val
            keep_dims = bool(inputs[2].val) if len(inputs) > 2 and inputs[2] is not None else False
            res = mb.reduce_prod(x=x, axes=[axis], keep_dims=keep_dims, name=node.name)
        context.add(res)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--onnx", type=Path, help="use an already downloaded ONNX file instead of downloading")
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT, help="output .mlmodelc directory")
    args = ap.parse_args()

    import numpy as np
    import torch
    import onnxruntime as ort
    import coremltools as ct
    from onnx2torch import convert

    work = Path(tempfile.mkdtemp(prefix="voicepilot-speaker-"))
    try:
        onnx_path = args.onnx or (work / "campp.onnx")
        if args.onnx is None:
            print(f"Downloading {MODEL_URL}")
            urllib.request.urlretrieve(MODEL_URL, onnx_path)

        register_prod_op()
        pt_model = convert(str(onnx_path)).eval()
        with torch.no_grad():
            traced = torch.jit.trace(pt_model, torch.randn(1, FRAMES, MELS), check_trace=False)
        mlmodel = ct.convert(
            traced,
            inputs=[ct.TensorType(name="feats", shape=(1, FRAMES, MELS), dtype=np.float32)],
            outputs=[ct.TensorType(name="embs", dtype=np.float32)],
            convert_to="mlprogram",
            compute_precision=ct.precision.FLOAT32,
            minimum_deployment_target=ct.target.macOS15,
        )
        package = work / "WeSpeakerCAMPP.mlpackage"
        mlmodel.save(str(package))

        sess = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
        rng = np.random.default_rng(0)
        worst = 1.0
        for _ in range(5):
            x = rng.standard_normal((1, FRAMES, MELS)).astype(np.float32)
            a = sess.run(None, {"feats": x})[0].reshape(-1)
            b = np.asarray(mlmodel.predict({"feats": x})["embs"]).reshape(-1)
            worst = min(worst, float(np.dot(a, b) / (np.linalg.norm(a) * np.linalg.norm(b))))
        print(f"CoreML vs ONNX cosine (worst of 5): {worst:.6f}")
        if worst < 0.999:
            print("Parity check failed; not writing the model.", file=sys.stderr)
            return 1

        compiled = work / "compiled"
        compiled.mkdir()
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), str(compiled)], check=True)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        if args.out.exists():
            shutil.rmtree(args.out)
        shutil.move(str(compiled / "WeSpeakerCAMPP.mlmodelc"), str(args.out))
        print(f"Wrote {args.out}")
        return 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
