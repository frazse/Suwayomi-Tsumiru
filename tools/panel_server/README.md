# Tsumiru Panel Detection Sidecar (Magi v2)

Self-hosted companion server for Suwayomi-Tsumiru that runs `ragavsachdeva/magiv2`'s Conditional DETR panel detector and manga reading-order sorter (with OCR and crop embeddings disabled for fast CPU inference and low RAM usage).

## Quick Start (Docker Compose)

1. Copy `tools/panel_server/` to your Suwayomi server (e.g. your i5-13500 host).
2. Edit `SUWAYOMI_URL` in `docker-compose.yml` if Suwayomi runs on a different host/port or Docker network (and set `SUWAYOMI_AUTH_USER` / `SUWAYOMI_AUTH_PASS` if you use Basic Auth).
3. Start the sidecar:

```bash
docker compose up -d --build
```

The first startup downloads `ragavsachdeva/magiv2` into the `panel_hf_cache` volume. Check readiness with:

```bash
curl http://localhost:4568/health
```

## Configure in Tsumiru

1. Open **Settings → Reader → Pager Viewer**.
2. Enable **Guided reading** (or **Dual-screen page overview**).
3. Tap **Panel detection server** and enter your sidecar URL (for example `http://192.168.1.x:4568` or `http://your-domain:4568`).
4. Tap **Test** to confirm connectivity.

### Notes
- **Prefetching**: When you open a page in Tsumiru, the app immediately requests the current page and tells the sidecar to prefetch the next 6 pages in the background. Results are cached in SQLite on the server and in Tsumiru's local disk cache.
- **Offline / Fallback**: If the sidecar is unreachable, timed out, or not configured, Tsumiru falls back seamlessly to its built-in on-device detector.
- **Image upload fallback**: If `SUWAYOMI_URL` is left empty or unreachable from the sidecar, Tsumiru automatically falls back to uploading the already-downloaded page image bytes via `POST /api/v1/panels/image`.
