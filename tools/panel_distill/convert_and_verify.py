#!/usr/bin/env python3
"""Convert exported YOLO11s ONNX to FP16 .tflite and verify numerical parity.

Runs inside a clean CPU export venv (tensorflow + onnx2tf + ai-edge-litert)
so TensorFlow never conflicts with the PyTorch ROCm training venv.
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image


def letterbox_rgb(img: Image.Image, size: int = 640) -> tuple[np.ndarray, float, float, float]:
    """Ultralytics-compatible letterbox: aspect-preserving resize + 114 gray padding.

    Returns (nhwc_float32_in_0_1, scale, pad_x, pad_y).
    """
    orig_w, orig_h = img.size
    scale = min(size / orig_w, size / orig_h)
    new_w = max(1, int(round(orig_w * scale)))
    new_h = max(1, int(round(orig_h * scale)))
    resized = img.resize((new_w, new_h), Image.BILINEAR)

    pad_x = (size - new_w) * 0.5
    pad_y = (size - new_h) * 0.5
    left = int(round(pad_x - 0.1))
    top = int(round(pad_y - 0.1))

    canvas = Image.new("RGB", (size, size), (114, 114, 114))
    canvas.paste(resized, (left, top))
    arr = np.asarray(canvas, dtype=np.float32) / 255.0
    return arr[None, ...], scale, float(left), float(top)


def decode_yolo_single_class(
    raw: np.ndarray,
    *,
    orig_w: int,
    orig_h: int,
    imgsz: int,
    scale: float,
    pad_x: float,
    pad_y: float,
    conf_thresh: float = 0.28,
    iou_thresh: float = 0.50,
) -> list[tuple[float, float, float, float, float]]:
    """Decode single-class YOLO11 raw output into normalized [l, t, r, b, score]."""
    arr = np.squeeze(raw, axis=0)
    if arr.ndim != 2:
        raise ValueError(f"Unexpected output shape: {raw.shape}")
    # Support both [5, 8400] and [8400, 5] layouts.
    if arr.shape[0] == 5 and arr.shape[1] != 5:
        arr = arr.T  # -> [N, 5]
    elif arr.shape[1] != 5:
        raise ValueError(f"Expected 5 channels for 1-class YOLO, got {arr.shape}")

    scores = arr[:, 4]
    keep = scores >= conf_thresh
    if not np.any(keep):
        return []
    cand = arr[keep]
    scores = scores[keep]

    cx, cy, bw, bh = cand[:, 0], cand[:, 1], cand[:, 2], cand[:, 3]
    # Detect whether coordinates are normalized [0, 1] or pixel [0, imgsz].
    if float(np.max(bw)) <= 1.5 and float(np.max(bh)) <= 1.5:
        cx = cx * imgsz
        cy = cy * imgsz
        bw = bw * imgsz
        bh = bh * imgsz

    x1 = (cx - bw * 0.5 - pad_x) / scale
    y1 = (cy - bh * 0.5 - pad_y) / scale
    x2 = (cx + bw * 0.5 - pad_x) / scale
    y2 = (cy + bh * 0.5 - pad_y) / scale

    x1 = np.clip(x1 / orig_w, 0.0, 1.0)
    y1 = np.clip(y1 / orig_h, 0.0, 1.0)
    x2 = np.clip(x2 / orig_w, 0.0, 1.0)
    y2 = np.clip(y2 / orig_h, 0.0, 1.0)

    order = np.argsort(-scores)
    selected: list[tuple[float, float, float, float, float]] = []
    for idx in order:
        l, t, r, b, s = float(x1[idx]), float(y1[idx]), float(x2[idx]), float(y2[idx]), float(scores[idx])
        if (r - l) < 0.05 or (b - t) < 0.04:
            continue
        suppressed = False
        for sl, st, sr, sb, _ in selected:
            ix1 = max(l, sl)
            iy1 = max(t, st)
            ix2 = min(r, sr)
            iy2 = min(b, sb)
            inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
            area_a = (r - l) * (b - t)
            area_b = (sr - sl) * (sb - st)
            iou = inter / max(1e-9, area_a + area_b - inter)
            if iou > iou_thresh:
                suppressed = True
                break
        if not suppressed:
            selected.append((l, t, r, b, s))
    return selected


def box_iou(a: tuple[float, ...], b: tuple[float, ...]) -> float:
    ix1 = max(a[0], b[0])
    iy1 = max(a[1], b[1])
    ix2 = min(a[2], b[2])
    iy2 = min(a[3], b[3])
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    area_a = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1])
    area_b = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1])
    return inter / max(1e-9, area_a + area_b - inter)


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--onnx", required=True, help="Path to best.onnx")
    p.add_argument("--out-dir", required=True, help="Directory for SavedModel & TFLite outputs")
    p.add_argument("--val-images-dir", required=True, help="Path to dataset/images/val")
    p.add_argument("--asset-dest", default="", help="Optional path to copy final FP16 .tflite")
    p.add_argument("--imgsz", type=int, default=640)
    args = p.parse_args()

    onnx_path = Path(args.onnx).resolve()
    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    tf_out = out_dir / "saved_model"
    if tf_out.exists():
        shutil.rmtree(tf_out)

    print(f"Converting {onnx_path} -> SavedModel + FP16 TFLite via onnx2tf...")
    # Build local 20x128x128x3 float32 sample data from real manga validation pages
    # so onnx2tf validates every op offline without fetching remote sample files.
    calib_imgs = sorted(Path(args.val_images_dir).glob("*.jpg"))[:20]
    calib_batch = np.stack(
        [
            np.asarray(Image.open(p).convert("RGB").resize((128, 128), Image.BILINEAR), dtype=np.float32) / 255.0
            for p in calib_imgs
        ],
        axis=0,
    )
    if calib_batch.shape[0] < 20:
        pad = np.repeat(calib_batch[-1:], 20 - calib_batch.shape[0], axis=0)
        calib_batch = np.concatenate([calib_batch, pad], axis=0)
    np.save(out_dir / "calibration_image_sample_data_20x128x128x3_float32.npy", calib_batch)

    cmd = [
        sys.executable,
        "-m",
        "onnx2tf",
        "-i",
        str(onnx_path),
        "-o",
        str(tf_out),
        "-osd",
        "--non_verbose",
    ]
    subprocess.run(cmd, cwd=str(out_dir), check=True)

    # Find FP16 and FP32 tflite generated by onnx2tf, or convert explicitly via TFLiteConverter.
    fp16_candidates = sorted(tf_out.glob("*float16.tflite"))
    fp32_candidates = sorted(tf_out.glob("*float32.tflite"))

    fp16_path = out_dir / "panel_detector_fp16.tflite"
    fp32_path = out_dir / "panel_detector_fp32.tflite"

    if fp16_candidates:
        shutil.copy2(fp16_candidates[0], fp16_path)
    else:
        import tensorflow as tf

        converter = tf.lite.TFLiteConverter.from_saved_model(str(tf_out))
        converter.optimizations = [tf.lite.Optimize.DEFAULT]
        converter.target_spec.supported_types = [tf.float16]
        fp16_path.write_bytes(converter.convert())

    if fp32_candidates:
        shutil.copy2(fp32_candidates[0], fp32_path)

    print(f"FP16 TFLite: {fp16_path} ({fp16_path.stat().st_size / (1024 * 1024):.2f} MB)")

    # Verify with onnxruntime vs ai-edge-litert (or tf.lite.Interpreter) on held-out val pages.
    import onnxruntime as ort
    try:
        from ai_edge_litert.interpreter import Interpreter as LiteInterpreter
    except ImportError:
        import tensorflow as tf
        LiteInterpreter = tf.lite.Interpreter

    ort_sess = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    ort_in_name = ort_sess.get_inputs()[0].name

    interp = LiteInterpreter(model_path=str(fp16_path))
    interp.allocate_tensors()
    in_det = interp.get_input_details()[0]
    out_det = interp.get_output_details()[0]
    print(f"TFLite input : shape={in_det['shape'].tolist()}, dtype={in_det['dtype']}")
    print(f"TFLite output: shape={out_det['shape'].tolist()}, dtype={out_det['dtype']}")

    val_imgs = sorted(Path(args.val_images_dir).glob("*.jpg"))[:12]
    assert val_imgs, f"No val images found in {args.val_images_dir}"

    matched_ious: list[float] = []
    golden_records = []
    for img_path in val_imgs:
        pil = Image.open(img_path).convert("RGB")
        orig_w, orig_h = pil.size
        nhwc, scale, pad_x, pad_y = letterbox_rgb(pil, args.imgsz)
        nchw = np.transpose(nhwc, (0, 3, 1, 2)).astype(np.float32)

        ort_out = ort_sess.run(None, {ort_in_name: nchw})[0]
        interp.set_tensor(in_det["index"], nhwc.astype(np.float32))
        interp.invoke()
        tfl_out = interp.get_tensor(out_det["index"])

        ort_boxes = decode_yolo_single_class(
            ort_out, orig_w=orig_w, orig_h=orig_h, imgsz=args.imgsz, scale=scale, pad_x=pad_x, pad_y=pad_y
        )
        tfl_boxes = decode_yolo_single_class(
            tfl_out, orig_w=orig_w, orig_h=orig_h, imgsz=args.imgsz, scale=scale, pad_x=pad_x, pad_y=pad_y
        )

        # Match each ONNX box to best TFLite box.
        for ob in ort_boxes:
            best_iou = max((box_iou(ob, tb) for tb in tfl_boxes), default=0.0)
            matched_ious.append(best_iou)

        if len(golden_records) < 3:
            golden_records.append(
                {
                    "image": str(img_path),
                    "width": orig_w,
                    "height": orig_h,
                    "onnx_boxes": [list(b) for b in ort_boxes],
                    "tflite_boxes": [list(b) for b in tfl_boxes],
                    "tflite_output_shape": list(tfl_out.shape),
                    "max_raw_abs_diff": float(
                        np.max(np.abs(ort_out - (tfl_out if tfl_out.shape == ort_out.shape else np.transpose(tfl_out, (0, 2, 1)))))
                    ),
                }
            )

    mean_iou = float(np.mean(matched_ious)) if matched_ious else 0.0
    min_iou = float(np.min(matched_ious)) if matched_ious else 0.0
    print(f"ONNX vs FP16 TFLite parity across {len(val_imgs)} unseen pages ({len(matched_ious)} panels):")
    print(f"  mean IoU = {mean_iou:.5f}, min IoU = {min_iou:.5f}")

    report = {
        "fp16_tflite": str(fp16_path),
        "fp16_size_mb": round(fp16_path.stat().st_size / (1024 * 1024), 2),
        "input_shape": in_det["shape"].tolist(),
        "output_shape": out_det["shape"].tolist(),
        "mean_iou_vs_onnx": round(mean_iou, 5),
        "min_iou_vs_onnx": round(min_iou, 5),
        "golden": golden_records,
    }
    report_path = out_dir / "verify_report.json"
    report_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(f"Saved verification report to {report_path}")

    if args.asset_dest:
        dest = Path(args.asset_dest)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(fp16_path, dest)
        print(f"Copied verified model to {dest}")


if __name__ == "__main__":
    main()
