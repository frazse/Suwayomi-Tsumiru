#!/usr/bin/env python3
"""Train a compact YOLO11s student panel detector on Magi v2 pseudo-labels and export."""

from __future__ import annotations

import argparse
import json
import logging
from pathlib import Path

from ultralytics import YOLO

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
)
log = logging.getLogger("panel_train")


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--data", default="/home/azu/.cache/tsumiru_panel_distill/dataset/dataset.yaml")
    p.add_argument("--model", default="yolo11s.pt")
    p.add_argument("--project", default="/home/azu/.cache/tsumiru_panel_distill/runs")
    p.add_argument("--name", default="panel_yolo11s")
    p.add_argument("--epochs", type=int, default=60)
    p.add_argument("--imgsz", type=int, default=640)
    p.add_argument("--batch", type=int, default=32)
    p.add_argument("--workers", type=int, default=2)
    p.add_argument("--device", default="0")
    p.add_argument("--patience", type=int, default=12)
    p.add_argument("--close-mosaic", type=int, default=10)
    args = p.parse_args()

    log.info("Training %s on %s (epochs=%d, imgsz=%d, batch=%d, workers=%d)", args.model, args.data, args.epochs, args.imgsz, args.batch, args.workers)
    model = YOLO(args.model)
    results = model.train(
        data=args.data,
        epochs=args.epochs,
        imgsz=args.imgsz,
        batch=args.batch,
        device=args.device,
        workers=args.workers,
        project=args.project,
        name=args.name,
        exist_ok=True,
        deterministic=False,
        cos_lr=True,
        patience=args.patience,
        close_mosaic=args.close_mosaic,
        # Manga-appropriate augmentations:
        # Horizontal mirror preserves valid manga panel geometry; vertical flip does not.
        fliplr=0.5,
        flipud=0.0,
        degrees=2.0,
        translate=0.08,
        scale=0.35,
        shear=1.0,
        perspective=0.0004,
        hsv_h=0.01,
        hsv_s=0.15,
        hsv_v=0.25,
        mosaic=0.6,
        mixup=0.0,
        copy_paste=0.0,
        plots=False,
        verbose=True,
    )

    best_pt = Path(args.project) / args.name / "weights" / "best.pt"
    log.info("Validating best weights: %s", best_pt)
    best = YOLO(str(best_pt))
    metrics = best.val(data=args.data, imgsz=args.imgsz, device=args.device, workers=args.workers, plots=False)

    summary = {
        "best_pt": str(best_pt),
        "mAP50": float(metrics.box.map50),
        "mAP50_95": float(metrics.box.map),
        "precision": float(metrics.box.mp),
        "recall": float(metrics.box.mr),
    }
    log.info("Validation summary: %s", json.dumps(summary, indent=2))

    # Export ONNX (FP32 static 640x640) for clean TFLite conversion.
    onnx_path = best.export(format="onnx", imgsz=args.imgsz, opset=12, simplify=True, dynamic=False)
    summary["onnx_path"] = str(onnx_path)
    out_summary = Path(args.project) / args.name / "summary.json"
    out_summary.write_text(json.dumps(summary, indent=2), encoding="utf-8")
    log.info("Saved summary to %s", out_summary)


if __name__ == "__main__":
    main()
