"""Self-hosted Magi v2 panel detection sidecar for Suwayomi-Tsumiru.

Runs only the Conditional DETR panel detector + graph reading-order sorter from
`ragavsachdeva/magiv2` (skipping OCR and crop embeddings to keep RAM low and
CPU inference fast on hosts like an Intel Core i5-13500).
"""

from __future__ import annotations

import asyncio
import hashlib
import io
import json
import logging
import os
import sqlite3
import threading
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import httpx
import numpy as np
import torch
from fastapi import FastAPI, HTTPException, Query, Request
from PIL import Image
from pydantic import BaseModel, Field

try:
    import pillow_avif  # noqa: F401 - registers AVIF decoder with Pillow
except ImportError:
    pass

# Compatibility shim if transformers >= 4.47 moved ConditionalDetrHungarianMatcher.
try:
    import transformers.models.conditional_detr.modeling_conditional_detr as _cond_detr

    if not hasattr(_cond_detr, "ConditionalDetrHungarianMatcher"):
        from transformers.loss.loss_for_object_detection import HungarianMatcher

        _cond_detr.ConditionalDetrHungarianMatcher = HungarianMatcher
except Exception:
    pass

from transformers import AutoConfig, AutoModel
from transformers.image_transforms import center_to_corners_format

logging.basicConfig(
    level=os.environ.get("LOG_LEVEL", "INFO").upper(),
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
log = logging.getLogger("panel_server")

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
MODEL_ID = os.environ.get("PANEL_MODEL_ID", "ragavsachdeva/magiv2")
SUWAYOMI_URL = os.environ.get("SUWAYOMI_URL", "").rstrip("/")
SUWAYOMI_AUTH_USER = os.environ.get("SUWAYOMI_AUTH_USER", "")
SUWAYOMI_AUTH_PASS = os.environ.get("SUWAYOMI_AUTH_PASS", "")
SUWAYOMI_BEARER_TOKEN = os.environ.get("SUWAYOMI_BEARER_TOKEN", "")
CACHE_DB_PATH = Path(os.environ.get("CACHE_DB_PATH", "/data/cache/panels.db"))
PANEL_THRESHOLD = float(os.environ.get("PANEL_THRESHOLD", "0.22"))
PANEL_PADDING = float(os.environ.get("PANEL_PADDING", "0.006"))
TORCH_NUM_THREADS = int(
    os.environ.get("TORCH_NUM_THREADS", str(min(6, max(2, (os.cpu_count() or 4) // 2))))
)
MODEL_IDLE_UNLOAD_SECONDS = int(os.environ.get("MODEL_IDLE_UNLOAD_SECONDS", "0"))
PRELOAD_MODEL = os.environ.get("PRELOAD_MODEL", "true").lower() in ("1", "true", "yes")
DEVICE = os.environ.get("PANEL_DEVICE", "cuda" if torch.cuda.is_available() else "cpu")

torch.set_num_threads(TORCH_NUM_THREADS)


# ---------------------------------------------------------------------------
# SQLite persistent cache
# ---------------------------------------------------------------------------
class PanelCache:
    def __init__(self, db_path: Path) -> None:
        self._db_path = db_path
        self._db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(str(self._db_path), check_same_thread=False)
        self._conn.execute("PRAGMA journal_mode=WAL;")
        self._conn.execute(
            """
            CREATE TABLE IF NOT EXISTS panels (
                cache_key TEXT NOT NULL,
                rtl INTEGER NOT NULL,
                crop_borders INTEGER NOT NULL,
                model_id TEXT NOT NULL,
                width INTEGER NOT NULL,
                height INTEGER NOT NULL,
                panels_json TEXT NOT NULL,
                created_at REAL NOT NULL,
                PRIMARY KEY (cache_key, rtl, crop_borders, model_id)
            )
            """
        )
        self._conn.commit()

    def get(
        self, cache_key: str, *, rtl: bool, crop_borders: bool
    ) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute(
                """
                SELECT width, height, panels_json
                FROM panels
                WHERE cache_key = ? AND rtl = ? AND crop_borders = ? AND model_id = ?
                """,
                (cache_key, int(rtl), int(crop_borders), MODEL_ID),
            ).fetchone()
        if row is None:
            return None
        return {
            "width": row[0],
            "height": row[1],
            "panels": json.loads(row[2]),
        }

    def put(
        self,
        cache_key: str,
        *,
        rtl: bool,
        crop_borders: bool,
        width: int,
        height: int,
        panels: list[dict[str, float]],
    ) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT OR REPLACE INTO panels
                    (cache_key, rtl, crop_borders, model_id, width, height, panels_json, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    cache_key,
                    int(rtl),
                    int(crop_borders),
                    MODEL_ID,
                    width,
                    height,
                    json.dumps(panels),
                    time.time(),
                ),
            )
            self._conn.commit()

    def count(self) -> int:
        with self._lock:
            row = self._conn.execute("SELECT COUNT(*) FROM panels").fetchone()
        return int(row[0]) if row else 0


# ---------------------------------------------------------------------------
# Optional border-crop helper (mirrors Tsumiru's findContentRect)
# ---------------------------------------------------------------------------
def _find_content_rect(rgb: np.ndarray, threshold: int = 20) -> tuple[int, int, int, int] | None:
    h, w, _ = rgb.shape
    if w < 32 or h < 32:
        return None
    # Sample perimeter pixels to estimate outer margin color (white or black).
    border_pixels = np.concatenate(
        [rgb[0, :: max(1, w // 32)], rgb[-1, :: max(1, w // 32)],
         rgb[:: max(1, h // 32), 0], rgb[:: max(1, h // 32), -1]],
        axis=0,
    )
    lum = (border_pixels[:, 0].astype(np.int32) * 77
           + border_pixels[:, 1].astype(np.int32) * 150
           + border_pixels[:, 2].astype(np.int32) * 29) >> 8
    if (lum >= 210).mean() >= 0.35:
        bg = np.array([255, 255, 255], dtype=np.int16)
    elif (lum <= 45).mean() >= 0.45:
        bg = np.array([0, 0, 0], dtype=np.int16)
    else:
        return None

    diff = np.abs(rgb.astype(np.int16) - bg).max(axis=2) > threshold
    row_has_ink = diff.sum(axis=1) > max(1, int(w * 0.015))
    col_has_ink = diff.sum(axis=0) > max(1, int(h * 0.015))
    ys = np.flatnonzero(row_has_ink)
    xs = np.flatnonzero(col_has_ink)
    if len(ys) == 0 or len(xs) == 0:
        return None
    top, bottom = int(ys[0]), int(ys[-1]) + 1
    left, right = int(xs[0]), int(xs[-1]) + 1
    if (right - left) < 32 or (bottom - top) < 32:
        return None
    return (left, top, right, bottom)


# ---------------------------------------------------------------------------
# Magi v2 Panel-Only Engine
# ---------------------------------------------------------------------------
class MagiPanelDetector:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._model: Any = None
        self._sort_panels_fn: Any = None
        self._last_used: float = 0.0

    @property
    def is_loaded(self) -> bool:
        return self._model is not None

    def _ensure_loaded_locked(self) -> None:
        if self._model is not None:
            return
        t0 = time.perf_counter()
        log.info(
            "Loading %s (panel-only mode, device=%s, threads=%d)...",
            MODEL_ID,
            DEVICE,
            TORCH_NUM_THREADS,
        )
        config = AutoConfig.from_pretrained(MODEL_ID, trust_remote_code=True)
        config.disable_ocr = True
        config.disable_crop_embeddings = True
        config.disable_detections = False
        model = AutoModel.from_pretrained(
            MODEL_ID,
            config=config,
            trust_remote_code=True,
            ignore_mismatched_sizes=True,
        )
        model = model.to(DEVICE).eval()
        # Grab Magi v2's own graph-based sort_panels from its dynamically loaded module.
        import importlib

        mod_pkg = model.__class__.__module__.rsplit(".", 1)[0]
        utils_mod = importlib.import_module(f"{mod_pkg}.utils")
        self._sort_panels_fn = utils_mod.sort_panels
        self._model = model
        self._last_used = time.perf_counter()
        log.info("Loaded %s in %.2fs", MODEL_ID, time.perf_counter() - t0)

    def preload(self) -> None:
        with self._lock:
            self._ensure_loaded_locked()

    def maybe_unload_if_idle(self) -> None:
        if MODEL_IDLE_UNLOAD_SECONDS <= 0:
            return
        with self._lock:
            if (
                self._model is not None
                and (time.perf_counter() - self._last_used) >= MODEL_IDLE_UNLOAD_SECONDS
            ):
                log.info("Unloading idle model %s to free RAM", MODEL_ID)
                self._model = None
                self._sort_panels_fn = None

    def detect(
        self, image_bytes: bytes, *, rtl: bool = True, crop_borders: bool = False
    ) -> tuple[list[dict[str, float]], int, int]:
        img_pil = Image.open(io.BytesIO(image_bytes)).convert("L").convert("RGB")
        rgb = np.array(img_pil)
        orig_h, orig_w = rgb.shape[:2]

        base_left, base_top, base_right, base_bottom = 0, 0, orig_w, orig_h
        if crop_borders:
            rect = _find_content_rect(rgb)
            if rect is not None:
                base_left, base_top, base_right, base_bottom = rect
        base_w = max(1, base_right - base_left)
        base_h = max(1, base_bottom - base_top)

        with self._lock:
            self._ensure_loaded_locked()
            self._last_used = time.perf_counter()
            model = self._model
            sort_panels = self._sort_panels_fn

            with torch.inference_mode():
                inputs = model.processor.preprocess_inputs_for_detection([rgb])
                inputs = model.move_to_device(inputs)
                det_out = model._get_detection_transformer_output(**inputs)
                pred_scores, pred_bboxes = model._get_predicted_bboxes_and_classes(det_out)

                scores, labels = pred_scores.max(-1)
                scores = scores.sigmoid()
                labels = labels.long()
                bboxes = center_to_corners_format(pred_bboxes)

                scale_fct = torch.tensor(
                    [[orig_w, orig_h, orig_w, orig_h]],
                    dtype=bboxes.dtype,
                    device=bboxes.device,
                )
                scaled_bboxes = (bboxes * scale_fct[:, None, :]).detach().cpu()
                panel_indices_batch = model.processor._get_indices_of_panels_to_keep(
                    scores.detach().cpu(),
                    labels.detach().cpu(),
                    scaled_bboxes,
                    PANEL_THRESHOLD,
                )
                panel_indices = panel_indices_batch[0]
                if not panel_indices:
                    return (
                        [{"left": 0.0, "top": 0.0, "right": 1.0, "bottom": 1.0}],
                        orig_w,
                        orig_h,
                    )

                panel_bboxes = scaled_bboxes[0][panel_indices].numpy()

                if rtl:
                    order = sort_panels(panel_bboxes)
                else:
                    # Mirror horizontally so Magi's RTL graph sorter orders LTR cleanly.
                    mirrored = panel_bboxes.copy()
                    mirrored[:, 0] = orig_w - panel_bboxes[:, 2]
                    mirrored[:, 2] = orig_w - panel_bboxes[:, 0]
                    order = sort_panels(mirrored)

                sorted_bboxes = panel_bboxes[order]

        panels: list[dict[str, float]] = []
        for x1, y1, x2, y2 in sorted_bboxes:
            left = max(0.0, min(1.0, (float(x1) - base_left) / base_w - PANEL_PADDING))
            top = max(0.0, min(1.0, (float(y1) - base_top) / base_h - PANEL_PADDING))
            right = max(0.0, min(1.0, (float(x2) - base_left) / base_w + PANEL_PADDING))
            bottom = max(0.0, min(1.0, (float(y2) - base_top) / base_h + PANEL_PADDING))
            if (right - left) < 0.08 or (bottom - top) < 0.06:
                continue
            panels.append(
                {
                    "left": round(left, 4),
                    "top": round(top, 4),
                    "right": round(right, 4),
                    "bottom": round(bottom, 4),
                }
            )

        if not panels:
            panels = [{"left": 0.0, "top": 0.0, "right": 1.0, "bottom": 1.0}]
        return panels, orig_w, orig_h


# ---------------------------------------------------------------------------
# Priority job scheduler (on-demand beats background prefetch)
# ---------------------------------------------------------------------------
@dataclass(order=True)
class _PrefetchJob:
    priority: int
    seq: int
    page_url: str = ""
    rtl: bool = True
    crop_borders: bool = False


cache = PanelCache(CACHE_DB_PATH)
detector = MagiPanelDetector()
http_client: httpx.AsyncClient | None = None
_inflight: dict[tuple[str, bool, bool], asyncio.Future[dict[str, Any]]] = {}
_prefetch_queue: asyncio.PriorityQueue[_PrefetchJob] = asyncio.PriorityQueue()
_prefetch_queued_keys: set[tuple[str, bool, bool]] = set()
_seq_counter = 0
_worker_task: asyncio.Task[None] | None = None
_idle_task: asyncio.Task[None] | None = None
_interactive_inflight = 0
_no_interactive_event: asyncio.Event | None = None


def _suwayomi_headers() -> dict[str, str]:
    if SUWAYOMI_BEARER_TOKEN:
        return {"Authorization": f"Bearer {SUWAYOMI_BEARER_TOKEN}"}
    return {}


def _suwayomi_auth() -> httpx.BasicAuth | None:
    if SUWAYOMI_AUTH_USER:
        return httpx.BasicAuth(SUWAYOMI_AUTH_USER, SUWAYOMI_AUTH_PASS)
    return None


def _resolve_suwayomi_url(page_url: str) -> str:
    if page_url.startswith("http://") or page_url.startswith("https://"):
        if SUWAYOMI_URL:
            # Rewrite external host to fast localhost/LAN SUWAYOMI_URL while preserving path+query.
            parsed = httpx.URL(page_url)
            path_q = parsed.raw_path.decode("ascii")
            return f"{SUWAYOMI_URL}{path_q}"
        return page_url
    if not SUWAYOMI_URL:
        raise HTTPException(
            status_code=502,
            detail="SUWAYOMI_URL is not configured on the panel server",
        )
    prefix = "" if page_url.startswith("/") else "/"
    return f"{SUWAYOMI_URL}{prefix}{page_url}"


async def _fetch_page_bytes(page_url: str) -> bytes:
    assert http_client is not None
    target_url = _resolve_suwayomi_url(page_url)
    try:
        resp = await http_client.get(target_url, timeout=20.0)
        resp.raise_for_status()
        return resp.content
    except httpx.HTTPError as exc:
        log.warning("Failed fetching page %s: %s", target_url, exc)
        raise HTTPException(status_code=502, detail=f"Failed to fetch page: {exc}") from exc


async def _detect_page_url(
    page_url: str, *, rtl: bool, crop_borders: bool
) -> dict[str, Any]:
    normalized_key = httpx.URL(page_url).raw_path.decode("ascii") if page_url.startswith("http") else page_url
    cached = cache.get(normalized_key, rtl=rtl, crop_borders=crop_borders)
    if cached is not None:
        return {
            **cached,
            "source": MODEL_ID,
            "cached": True,
            "elapsed_ms": 0,
        }

    flight_key = (normalized_key, rtl, crop_borders)
    existing = _inflight.get(flight_key)
    if existing is not None:
        return await asyncio.shield(existing)

    loop = asyncio.get_running_loop()
    fut: asyncio.Future[dict[str, Any]] = loop.create_future()
    _inflight[flight_key] = fut
    try:
        t0 = time.perf_counter()
        raw_bytes = await _fetch_page_bytes(page_url)
        panels, w, h = await asyncio.to_thread(
            detector.detect, raw_bytes, rtl=rtl, crop_borders=crop_borders
        )
        cache.put(
            normalized_key,
            rtl=rtl,
            crop_borders=crop_borders,
            width=w,
            height=h,
            panels=panels,
        )
        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        result = {
            "panels": panels,
            "width": w,
            "height": h,
            "source": MODEL_ID,
            "cached": False,
            "elapsed_ms": elapsed_ms,
        }
        fut.set_result(result)
        log.info(
            "Detected %d panels for %s (rtl=%s, crop=%s) in %dms",
            len(panels),
            normalized_key,
            rtl,
            crop_borders,
            elapsed_ms,
        )
        return result
    except Exception as exc:
        if not fut.done():
            fut.set_exception(exc)
        raise
    finally:
        _inflight.pop(flight_key, None)


async def _prefetch_worker() -> None:
    while True:
        job = await _prefetch_queue.get()
        key = (job.page_url, job.rtl, job.crop_borders)
        try:
            # Pause background prefetch while an interactive page request is active
            # so on-demand pages never wait behind multiple prefetch jobs.
            if _no_interactive_event is not None:
                await _no_interactive_event.wait()
            # Skip if already cached while waiting in queue.
            if cache.get(job.page_url, rtl=job.rtl, crop_borders=job.crop_borders) is None:
                await _detect_page_url(
                    job.page_url, rtl=job.rtl, crop_borders=job.crop_borders
                )
        except Exception as exc:
            log.debug("Prefetch failed for %s: %s", job.page_url, exc)
        finally:
            _prefetch_queued_keys.discard(key)
            _prefetch_queue.task_done()


async def _idle_unloader() -> None:
    while True:
        await asyncio.sleep(60)
        detector.maybe_unload_if_idle()


@asynccontextmanager
async def lifespan(_app: FastAPI):
    global http_client, _worker_task, _idle_task, _no_interactive_event
    _no_interactive_event = asyncio.Event()
    _no_interactive_event.set()
    http_client = httpx.AsyncClient(
        headers=_suwayomi_headers(),
        auth=_suwayomi_auth(),
        follow_redirects=True,
    )
    if PRELOAD_MODEL:
        await asyncio.to_thread(detector.preload)
    _worker_task = asyncio.create_task(_prefetch_worker())
    if MODEL_IDLE_UNLOAD_SECONDS > 0:
        _idle_task = asyncio.create_task(_idle_unloader())
    try:
        yield
    finally:
        if _worker_task:
            _worker_task.cancel()
        if _idle_task:
            _idle_task.cancel()
        if http_client:
            await http_client.aclose()


app = FastAPI(title="Tsumiru Magi v2 Panel Server", lifespan=lifespan)


class PrefetchRequest(BaseModel):
    page_urls: list[str] = Field(default_factory=list, max_length=64)
    rtl: bool = True
    crop_borders: bool = False


@app.get("/health")
async def health() -> dict[str, Any]:
    return {
        "status": "ok",
        "model": MODEL_ID,
        "device": DEVICE,
        "threads": TORCH_NUM_THREADS,
        "loaded": detector.is_loaded,
        "suwayomi_configured": bool(SUWAYOMI_URL),
        "cached_pages": cache.count(),
    }


@app.get("/api/v1/panels")
async def get_panels(
    page_url: str = Query(..., min_length=1),
    rtl: bool = Query(True),
    crop_borders: bool = Query(False),
) -> dict[str, Any]:
    global _interactive_inflight
    _interactive_inflight += 1
    if _no_interactive_event is not None:
        _no_interactive_event.clear()
    try:
        return await _detect_page_url(page_url, rtl=rtl, crop_borders=crop_borders)
    finally:
        _interactive_inflight = max(0, _interactive_inflight - 1)
        if _interactive_inflight == 0 and _no_interactive_event is not None:
            _no_interactive_event.set()


@app.post("/api/v1/panels/image")
async def post_panels_image(
    request: Request,
    rtl: bool = Query(True),
    crop_borders: bool = Query(False),
    cache_key: str | None = Query(None),
) -> dict[str, Any]:
    global _interactive_inflight
    raw_bytes = await request.body()
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="Empty image body")
    key = cache_key or f"sha256:{hashlib.sha256(raw_bytes).hexdigest()}"
    cached = cache.get(key, rtl=rtl, crop_borders=crop_borders)
    if cached is not None:
        return {
            **cached,
            "source": MODEL_ID,
            "cached": True,
            "elapsed_ms": 0,
        }
    _interactive_inflight += 1
    if _no_interactive_event is not None:
        _no_interactive_event.clear()
    try:
        t0 = time.perf_counter()
        panels, w, h = await asyncio.to_thread(
            detector.detect, raw_bytes, rtl=rtl, crop_borders=crop_borders
        )
    finally:
        _interactive_inflight = max(0, _interactive_inflight - 1)
        if _interactive_inflight == 0 and _no_interactive_event is not None:
            _no_interactive_event.set()
    cache.put(
        key,
        rtl=rtl,
        crop_borders=crop_borders,
        width=w,
        height=h,
        panels=panels,
    )
    elapsed_ms = int((time.perf_counter() - t0) * 1000)
    log.info(
        "Detected %d panels from uploaded image %s in %dms",
        len(panels),
        key[:32],
        elapsed_ms,
    )
    return {
        "panels": panels,
        "width": w,
        "height": h,
        "source": MODEL_ID,
        "cached": False,
        "elapsed_ms": elapsed_ms,
    }


@app.post("/api/v1/panels/prefetch")
async def prefetch_panels(body: PrefetchRequest) -> dict[str, Any]:
    global _seq_counter
    queued = 0
    for idx, raw_url in enumerate(body.page_urls):
        if not raw_url:
            continue
        norm_url = (
            httpx.URL(raw_url).raw_path.decode("ascii")
            if raw_url.startswith("http")
            else raw_url
        )
        key = (norm_url, body.rtl, body.crop_borders)
        if key in _prefetch_queued_keys or key in _inflight:
            continue
        if cache.get(norm_url, rtl=body.rtl, crop_borders=body.crop_borders) is not None:
            continue
        _prefetch_queued_keys.add(key)
        _seq_counter += 1
        await _prefetch_queue.put(
            _PrefetchJob(
                priority=10 + idx,
                seq=_seq_counter,
                page_url=norm_url,
                rtl=body.rtl,
                crop_borders=body.crop_borders,
            )
        )
        queued += 1
    return {"queued": queued}
