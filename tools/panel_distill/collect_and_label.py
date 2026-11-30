#!/usr/bin/env python3
"""Collect diverse manga pages from Suwayomi and pseudo-label them with Magi v2.

Builds a YOLO-format single-class (`panel`) dataset split strictly by manga ID
(90% train / 10% val) so validation measures generalization to unseen series.
"""

from __future__ import annotations

import argparse
import asyncio
import io
import json
import logging
import os
import random
import time
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import httpx
import numpy as np
import torch
from PIL import Image
from transformers import AutoConfig, AutoModel
from transformers.image_transforms import center_to_corners_format

try:
    import pillow_avif  # noqa: F401
except ImportError:
    pass

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
)
logging.getLogger("httpx").setLevel(logging.WARNING)
logging.getLogger("httpcore").setLevel(logging.WARNING)
log = logging.getLogger("panel_distill")

MODEL_ID = "ragavsachdeva/magiv2"


BAD_GENRE_TOKENS = (
    "manhwa",
    "manhua",
    "webtoon",
    "long strip",
    "longstrip",
    "web comic",
    "webcomic",
    "vertical",
    "full color",
    "official colored",
    "4-koma",
    "scroll",
)
BAD_SOURCE_TOKENS = (
    "webtoons.com",
    "kun manga",
    "lua scans",
    "valir scans",
    "asura",
    "flame",
    "reaper",
)


@dataclass
class ChapterCandidate:
    chapter_id: int
    manga_id: int
    manga_title: str
    page_count: int
    is_downloaded: bool
    explicit_manga_genre: bool = False


def _is_manhwa_or_webtoon(manga_node: dict[str, Any]) -> bool:
    genres = [str(g).lower() for g in (manga_node.get("genre") or [])]
    if any(tok in g for g in genres for tok in BAD_GENRE_TOKENS):
        return True
    src = str(((manga_node.get("source") or {}).get("name")) or "").lower()
    if any(tok in src for tok in BAD_SOURCE_TOKENS):
        return True
    meta = {
        str(kv.get("key") or ""): str(kv.get("value") or "")
        for kv in (manga_node.get("meta") or [])
    }
    if "webtoon" in meta.get("flutter_readerMode", "").lower():
        return True
    if meta.get("webUI_readingMode") in ("4", "5"):
        return True
    return False


def fetch_candidate_chapters(suwayomi_url: str) -> list[ChapterCandidate]:
    """Fetch downloaded chapters first, then already-fetched chapters with >5 pages,
    strictly excluding manhwa / manhua / webtoon / long-strip series."""
    gql_url = f"{suwayomi_url.rstrip('/')}/api/graphql"
    query = """
    query {
      downloaded: chapters(condition: { isDownloaded: true }) {
        nodes {
          id
          mangaId
          pageCount
          isDownloaded
          manga {
            title
            genre
            source { name }
            meta { key value }
          }
        }
      }
      fetched: chapters(filter: { pageCount: { greaterThan: 5 } }, first: 10000) {
        nodes {
          id
          mangaId
          pageCount
          isDownloaded
          manga {
            title
            genre
            source { name }
            meta { key value }
          }
        }
      }
    }
    """
    resp = httpx.post(gql_url, json={"query": query}, timeout=60.0)
    resp.raise_for_status()
    data = resp.json()["data"]

    seen: set[int] = set()
    excluded_manga: set[int] = set()
    out: list[ChapterCandidate] = []
    for bucket in ("downloaded", "fetched"):
        for node in data[bucket]["nodes"]:
            cid = int(node["id"])
            if cid in seen:
                continue
            seen.add(cid)
            pc = int(node.get("pageCount") or 0)
            if pc < 4:
                continue
            manga_node = node.get("manga") or {}
            mid = int(node["mangaId"])
            if _is_manhwa_or_webtoon(manga_node):
                excluded_manga.add(mid)
                continue
            genres_lower = [str(g).lower() for g in (manga_node.get("genre") or [])]
            explicit_manga = any(g == "manga" for g in genres_lower)
            out.append(
                ChapterCandidate(
                    chapter_id=cid,
                    manga_id=mid,
                    manga_title=manga_node.get("title") or f"manga_{mid}",
                    page_count=pc,
                    is_downloaded=bool(node.get("isDownloaded")),
                    explicit_manga_genre=explicit_manga,
                )
            )
    log.info("Filtered out %d manhwa/manhua/webtoon series by metadata", len(excluded_manga))
    return out


def fetch_chapter_pages(client: httpx.Client, suwayomi_url: str, chapter_id: int) -> list[str]:
    """Fetch page URLs for a chapter via Suwayomi GraphQL fetchChapterPages."""
    gql_url = f"{suwayomi_url.rstrip('/')}/api/graphql"
    mutation = """
    mutation FetchPages($id: Int!) {
      fetchChapterPages(input: { chapterId: $id }) {
        pages
      }
    }
    """
    try:
        resp = client.post(
            gql_url,
            json={"query": mutation, "variables": {"id": chapter_id}},
            timeout=25.0,
        )
        resp.raise_for_status()
        payload = resp.json()
        pages = ((payload.get("data") or {}).get("fetchChapterPages") or {}).get("pages")
        if isinstance(pages, list):
            return [str(p) for p in pages if p]
    except Exception as exc:
        log.debug("Failed fetchChapterPages(%d): %s", chapter_id, exc)
    return []


def plan_page_samples(
    candidates: list[ChapterCandidate],
    *,
    target_pages: int,
    max_pages_per_manga: int,
    max_pages_per_chapter: int,
    seed: int,
    downloaded_only: bool,
) -> tuple[list[tuple[ChapterCandidate, list[int]]], set[int]]:
    """Round-robin across distinct manga series so training covers diverse art styles."""
    rng = random.Random(seed)
    by_manga: dict[int, list[ChapterCandidate]] = defaultdict(list)
    for c in candidates:
        if downloaded_only and not c.is_downloaded:
            continue
        by_manga[c.manga_id].append(c)

    # Sort chapters inside each manga: downloaded first, then shuffled.
    manga_ids = list(by_manga.keys())
    rng.shuffle(manga_ids)
    for mid in manga_ids:
        dl = [c for c in by_manga[mid] if c.is_downloaded]
        other = [c for c in by_manga[mid] if not c.is_downloaded]
        rng.shuffle(dl)
        rng.shuffle(other)
        by_manga[mid] = dl + other

    # Prefer manga with downloaded chapters first in round-robin order.
    manga_ids.sort(key=lambda mid: 0 if any(c.is_downloaded for c in by_manga[mid]) else 1)

    manga_budget: dict[int, int] = defaultdict(int)
    chapter_cursor: dict[int, int] = defaultdict(int)
    planned: list[tuple[ChapterCandidate, list[int]]] = []
    total_planned = 0

    # Aim for ~1.18x oversampling so skipped webtoon strips / failed fetches still hit target_pages.
    goal = int(target_pages * 1.18)

    made_progress = True
    while total_planned < goal and made_progress:
        made_progress = False
        for mid in manga_ids:
            if total_planned >= goal:
                break
            if manga_budget[mid] >= max_pages_per_manga:
                continue
            chapters = by_manga[mid]
            idx = chapter_cursor[mid]
            if idx >= len(chapters):
                continue
            ch = chapters[idx]
            chapter_cursor[mid] = idx + 1

            remaining_for_manga = max_pages_per_manga - manga_budget[mid]
            take = min(max_pages_per_chapter, remaining_for_manga, ch.page_count)
            if take <= 0:
                continue

            # Sample spread across chapter; include page 0 only ~25% of the time so interior
            # multi-panel pages dominate while still learning title/cover single-panel layouts.
            all_indices = list(range(ch.page_count))
            if ch.page_count > 3 and rng.random() < 0.75:
                all_indices = all_indices[1:-1] or all_indices
            chosen = sorted(rng.sample(all_indices, k=min(take, len(all_indices))))
            planned.append((ch, chosen))
            manga_budget[mid] += len(chosen)
            total_planned += len(chosen)
            made_progress = True

    used_manga = {ch.manga_id for ch, _ in planned}
    return planned, used_manga


class MagiBatchLabeler:
    def __init__(self, device: str, panel_threshold: float = 0.30) -> None:
        self.device = device
        self.panel_threshold = panel_threshold
        t0 = time.perf_counter()
        log.info("Loading %s on %s...", MODEL_ID, device)
        config = AutoConfig.from_pretrained(MODEL_ID, trust_remote_code=True)
        config.disable_ocr = True
        config.disable_crop_embeddings = True
        config.disable_detections = False
        self.model = AutoModel.from_pretrained(
            MODEL_ID,
            config=config,
            trust_remote_code=True,
            ignore_mismatched_sizes=True,
        ).to(device).eval()
        log.info("Loaded Magi v2 in %.2fs", time.perf_counter() - t0)

    def detect_batch(self, rgb_images: list[np.ndarray]) -> list[list[tuple[float, float, float, float]]]:
        """Returns normalized [x1, y1, x2, y2] panel boxes per image."""
        if not rgb_images:
            return []
        use_amp = self.device.startswith("cuda")
        with torch.inference_mode():
            inputs = self.model.processor.preprocess_inputs_for_detection(rgb_images)
            inputs = self.model.move_to_device(inputs)
            if use_amp:
                with torch.amp.autocast("cuda", dtype=torch.float16):
                    det_out = self.model._get_detection_transformer_output(**inputs)
                    pred_scores, pred_bboxes = self.model._get_predicted_bboxes_and_classes(det_out)
            else:
                det_out = self.model._get_detection_transformer_output(**inputs)
                pred_scores, pred_bboxes = self.model._get_predicted_bboxes_and_classes(det_out)
            pred_scores = pred_scores.float()
            pred_bboxes = pred_bboxes.float()

            scores, labels = pred_scores.max(-1)
            scores = scores.sigmoid()
            labels = labels.long()
            bboxes = center_to_corners_format(pred_bboxes)

            dims = torch.tensor(
                [[img.shape[1], img.shape[0], img.shape[1], img.shape[0]] for img in rgb_images],
                dtype=bboxes.dtype,
                device=bboxes.device,
            )
            scaled_bboxes = (bboxes * dims[:, None, :]).detach().cpu()
            panel_indices_batch = self.model.processor._get_indices_of_panels_to_keep(
                scores.detach().cpu(),
                labels.detach().cpu(),
                scaled_bboxes,
                self.panel_threshold,
            )

            results: list[list[tuple[float, float, float, float]]] = []
            for img, sb, indices in zip(rgb_images, scaled_bboxes, panel_indices_batch):
                h, w = img.shape[:2]
                boxes: list[tuple[float, float, float, float]] = []
                for idx in indices:
                    x1, y1, x2, y2 = sb[idx].tolist()
                    l = max(0.0, min(1.0, x1 / w))
                    t = max(0.0, min(1.0, y1 / h))
                    r = max(0.0, min(1.0, x2 / w))
                    b = max(0.0, min(1.0, y2 / h))
                    if (r - l) < 0.06 or (b - t) < 0.05:
                        continue
                    boxes.append((l, t, r, b))
                if not boxes:
                    boxes = [(0.0, 0.0, 1.0, 1.0)]
                results.append(boxes)
            return results


def _is_color_page(pil_img: Image.Image) -> bool:
    """Returns True if the page is noticeably full-color (vs grayscale/B&W manga)."""
    thumb = np.asarray(pil_img.resize((96, 96), Image.BILINEAR), dtype=np.int16)
    spread = np.maximum(
        np.maximum(np.abs(thumb[:, :, 0] - thumb[:, :, 1]), np.abs(thumb[:, :, 1] - thumb[:, :, 2])),
        np.abs(thumb[:, :, 0] - thumb[:, :, 2]),
    )
    return float(spread.mean()) > 16.0


def decode_and_normalize_image(
    raw_bytes: bytes,
    *,
    max_side: int = 1280,
    max_aspect: float = 2.0,
) -> tuple[Image.Image, np.ndarray, bool] | None:
    """Decode bytes, reject tall webtoon strips or tiny icons, resize for fast training."""
    try:
        img = Image.open(io.BytesIO(raw_bytes))
        img.load()
    except Exception:
        return None

    w, h = img.size
    if w < 250 or h < 250:
        return None
    aspect = max(h / w, w / h)
    if aspect > max_aspect:
        # Skip tall webtoon/manhwa strips; paged guided reading operates on manga pages/spreads.
        return None

    if img.mode != "RGB":
        img = img.convert("RGB")

    # Resize down if huge so dataset stays compact while preserving all panel detail.
    if max(w, h) > max_side:
        scale = max_side / max(w, h)
        img = img.resize((max(1, int(round(w * scale))), max(1, int(round(h * scale)))), Image.LANCZOS)

    is_color = _is_color_page(img)
    # Match Magi v2's training distribution (grayscale -> 3-channel RGB) for teacher input,
    # while saving the original RGB image for the student so the student handles both B&W and color!
    teacher_rgb = np.array(img.convert("L").convert("RGB"))
    return img, teacher_rgb, is_color


async def download_pages_batch(
    client: httpx.AsyncClient,
    suwayomi_url: str,
    jobs: list[tuple[int, int, int, str]],
) -> list[tuple[int, int, int, bytes | None]]:
    """Fetch a batch of page bytes concurrently from Suwayomi."""
    base = suwayomi_url.rstrip("/")

    async def _one(job: tuple[int, int, int, str]) -> tuple[int, int, int, bytes | None]:
        manga_id, chapter_id, page_idx, rel_url = job
        url = rel_url if rel_url.startswith("http") else f"{base}{rel_url}"
        try:
            r = await client.get(url, timeout=20.0)
            if r.status_code == 200 and r.content:
                return (manga_id, chapter_id, page_idx, r.content)
        except Exception:
            pass
        return (manga_id, chapter_id, page_idx, None)

    return await asyncio.gather(*(_one(j) for j in jobs))


def write_yolo_sample(
    dataset_dir: Path,
    split: str,
    sample_id: str,
    pil_img: Image.Image,
    boxes: list[tuple[float, float, float, float]],
) -> None:
    img_path = dataset_dir / "images" / split / f"{sample_id}.jpg"
    lbl_path = dataset_dir / "labels" / split / f"{sample_id}.txt"
    pil_img.save(img_path, format="JPEG", quality=92, optimize=False)
    lines = []
    for l, t, r, b in boxes:
        cx = (l + r) * 0.5
        cy = (t + b) * 0.5
        bw = r - l
        bh = b - t
        lines.append(f"0 {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}")
    lbl_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


async def run_pipeline(args: argparse.Namespace) -> None:
    dataset_dir = Path(args.output_dir)
    for split in ("train", "val"):
        (dataset_dir / "images" / split).mkdir(parents=True, exist_ok=True)
        (dataset_dir / "labels" / split).mkdir(parents=True, exist_ok=True)

    # Count existing samples for resumability.
    existing_ids: set[str] = set()
    for split in ("train", "val"):
        for p in (dataset_dir / "labels" / split).glob("*.txt"):
            existing_ids.add(p.stem)
    if existing_ids:
        log.info("Found %d existing labeled samples in %s (resuming)", len(existing_ids), dataset_dir)

    candidates = fetch_candidate_chapters(args.suwayomi_url)
    distinct_all = len({c.manga_id for c in candidates})
    dl_manga = len({c.manga_id for c in candidates if c.is_downloaded})
    log.info(
        "Suwayomi has %d candidate chapters across %d distinct manga (%d manga with downloaded chapters)",
        len(candidates),
        distinct_all,
        dl_manga,
    )

    planned, used_manga = plan_page_samples(
        candidates,
        target_pages=args.target_pages,
        max_pages_per_manga=args.max_pages_per_manga,
        max_pages_per_chapter=args.max_pages_per_chapter,
        seed=args.seed,
        downloaded_only=args.downloaded_only,
    )
    log.info(
        "Planned %d chapters (%d candidate pages) across %d distinct manga",
        len(planned),
        sum(len(ps) for _, ps in planned),
        len(used_manga),
    )

    # Deterministic manga-level train/val split (90/10).
    rng = random.Random(args.seed)
    manga_sorted = sorted(used_manga)
    rng.shuffle(manga_sorted)
    val_count = max(1, int(round(len(manga_sorted) * args.val_ratio)))
    val_manga = set(manga_sorted[:val_count])
    log.info(
        "Manga-level split: %d train manga, %d val manga (strict zero leakage)",
        len(manga_sorted) - len(val_manga),
        len(val_manga),
    )

    device = args.device
    if device == "auto":
        device = "cuda" if torch.cuda.is_available() else "cpu"
    labeler = MagiBatchLabeler(device=device, panel_threshold=args.panel_threshold)

    saved_count = len(existing_ids)
    initial_saved = saved_count
    skipped_aspect_or_err = 0
    skipped_untagged_manhwa = 0
    total_panels = 0
    labeled_this_run = 0
    t_start = time.perf_counter()
    explicit_manga_ids = {c.manga_id for c in candidates if c.explicit_manga_genre}
    banned_manga_ids: set[int] = set()
    stop_event = asyncio.Event()

    async def fetch_chapter_pages_async(
        client: httpx.AsyncClient, chapter_id: int
    ) -> list[str]:
        gql_url = f"{args.suwayomi_url.rstrip('/')}/api/graphql"
        mutation = """
        mutation FetchPages($id: Int!) {
          fetchChapterPages(input: { chapterId: $id }) {
            pages
          }
        }
        """
        try:
            resp = await client.post(
                gql_url,
                json={"query": mutation, "variables": {"id": chapter_id}},
                timeout=25.0,
            )
            resp.raise_for_status()
            payload = resp.json()
            pages = ((payload.get("data") or {}).get("fetchChapterPages") or {}).get("pages")
            if isinstance(pages, list):
                return [str(p) for p in pages if p]
        except Exception as exc:
            log.debug("Failed fetchChapterPages(%d): %s", chapter_id, exc)
        return []

    async with httpx.AsyncClient(
        follow_redirects=True,
        limits=httpx.Limits(max_connections=32, max_keepalive_connections=32),
    ) as async_client:
        work_queue: asyncio.Queue[list[tuple[int, str, Image.Image, np.ndarray]] | None] = asyncio.Queue(maxsize=6)
        chapter_iter = iter(planned)

        async def producer_worker() -> None:
            nonlocal skipped_aspect_or_err, skipped_untagged_manhwa
            while not stop_event.is_set():
                try:
                    ch, page_indices = next(chapter_iter)
                except StopIteration:
                    return
                if ch.manga_id in banned_manga_ids:
                    continue
                needed = [
                    p
                    for p in page_indices
                    if f"m{ch.manga_id}_c{ch.chapter_id}_p{p:04d}" not in existing_ids
                ]
                if not needed:
                    continue
                page_urls = await fetch_chapter_pages_async(async_client, ch.chapter_id)
                if not page_urls or stop_event.is_set():
                    continue
                jobs = [
                    (ch.manga_id, ch.chapter_id, p, page_urls[p])
                    for p in needed
                    if 0 <= p < len(page_urls)
                ]
                if not jobs:
                    continue
                fetched = await download_pages_batch(async_client, args.suwayomi_url, jobs)
                items: list[tuple[int, str, Image.Image, np.ndarray, bool]] = []
                for manga_id, chapter_id, page_idx, content in fetched:
                    if not content:
                        skipped_aspect_or_err += 1
                        continue
                    res = await asyncio.to_thread(
                        decode_and_normalize_image,
                        content,
                        max_side=args.max_side,
                        max_aspect=args.max_aspect,
                    )
                    if res is None:
                        skipped_aspect_or_err += 1
                        continue
                    pil_img, teacher_rgb, is_color = res
                    sample_id = f"m{manga_id}_c{chapter_id}_p{page_idx:04d}"
                    items.append((manga_id, sample_id, pil_img, teacher_rgb, is_color))

                if not items:
                    continue
                color_frac = sum(1 for it in items if it[4]) / max(1, len(items))
                if len(items) >= 3 and color_frac >= 0.85 and ch.manga_id not in explicit_manga_ids:
                    banned_manga_ids.add(ch.manga_id)
                    skipped_untagged_manhwa += len(items)
                    continue
                decoded_ch = [(m_id, sid, pil_img, teacher_rgb) for m_id, sid, pil_img, teacher_rgb, _ in items]
                await work_queue.put(decoded_ch)

        async def run_producers() -> None:
            workers = [asyncio.create_task(producer_worker()) for _ in range(4)]
            await asyncio.gather(*workers)
            await work_queue.put(None)

        producer_task = asyncio.create_task(run_producers())

        buffer: list[tuple[int, str, Image.Image, np.ndarray]] = []
        bs = args.batch_size
        last_log_saved = saved_count

        async def process_chunk(chunk: list[tuple[int, str, Image.Image, np.ndarray]]) -> None:
            nonlocal saved_count, total_panels, labeled_this_run, last_log_saved
            if not chunk or saved_count >= args.target_pages:
                return
            boxes_batch = await asyncio.to_thread(
                labeler.detect_batch, [item[3] for item in chunk]
            )
            for (manga_id, sample_id, pil_img, _), boxes in zip(chunk, boxes_batch):
                if saved_count >= args.target_pages:
                    break
                if sample_id in existing_ids:
                    continue
                split = "val" if manga_id in val_manga else "train"
                await asyncio.to_thread(write_yolo_sample, dataset_dir, split, sample_id, pil_img, boxes)
                existing_ids.add(sample_id)
                saved_count += 1
                labeled_this_run += 1
                total_panels += len(boxes)

            if saved_count - last_log_saved >= 48 or saved_count >= args.target_pages:
                last_log_saved = saved_count
                elapsed = max(0.001, time.perf_counter() - t_start)
                log.info(
                    "Progress: %d/%d pages (%.1f pages/s, skipped=%d, untagged_color=%d, avg_panels=%.2f)",
                    saved_count,
                    args.target_pages,
                    (labeled_this_run / elapsed),
                    skipped_aspect_or_err,
                    skipped_untagged_manhwa,
                    (total_panels / max(1, labeled_this_run)),
                )

        while True:
            batch_items = await work_queue.get()
            if batch_items is None:
                break
            buffer.extend(batch_items)
            while len(buffer) >= bs and saved_count < args.target_pages:
                chunk = buffer[:bs]
                del buffer[:bs]
                await process_chunk(chunk)
            if saved_count >= args.target_pages:
                stop_event.set()
                break

        if buffer and saved_count < args.target_pages:
            await process_chunk(buffer)

        stop_event.set()
        producer_task.cancel()
        try:
            await producer_task
        except asyncio.CancelledError:
            pass

    train_imgs = len(list((dataset_dir / "images" / "train").glob("*.jpg")))
    val_imgs = len(list((dataset_dir / "images" / "val").glob("*.jpg")))
    yaml_text = (
        f"path: {dataset_dir.resolve()}\n"
        f"train: images/train\n"
        f"val: images/val\n"
        f"names:\n"
        f"  0: panel\n"
    )
    (dataset_dir / "dataset.yaml").write_text(yaml_text, encoding="utf-8")

    meta = {
        "teacher_model": MODEL_ID,
        "panel_threshold": args.panel_threshold,
        "train_images": train_imgs,
        "val_images": val_imgs,
        "val_manga_ids": sorted(val_manga),
        "skipped": skipped_aspect_or_err,
        "skipped_untagged_manhwa": skipped_untagged_manhwa,
        "banned_manga_ids": sorted(banned_manga_ids),
        "elapsed_sec": round(time.perf_counter() - t_start, 1),
    }
    (dataset_dir / "meta.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    log.info(
        "Dataset ready at %s: train=%d, val=%d (elapsed %.1fs)",
        dataset_dir,
        train_imgs,
        val_imgs,
        meta["elapsed_sec"],
    )


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--suwayomi-url", default=os.environ.get("SUWAYOMI_URL", "http://10.0.0.100:4567"))
    p.add_argument("--output-dir", default="/home/azu/.cache/tsumiru_panel_distill/dataset")
    p.add_argument("--target-pages", type=int, default=5000)
    p.add_argument("--max-pages-per-manga", type=int, default=45)
    p.add_argument("--max-pages-per-chapter", type=int, default=8)
    p.add_argument("--val-ratio", type=float, default=0.10)
    p.add_argument("--batch-size", type=int, default=12)
    p.add_argument("--max-side", type=int, default=1280)
    p.add_argument("--max-aspect", type=float, default=2.0)
    p.add_argument("--panel-threshold", type=float, default=0.30)
    p.add_argument("--device", default="auto")
    p.add_argument("--seed", type=int, default=42)
    p.add_argument("--downloaded-only", action="store_true")
    args = p.parse_args()
    asyncio.run(run_pipeline(args))


if __name__ == "__main__":
    main()
