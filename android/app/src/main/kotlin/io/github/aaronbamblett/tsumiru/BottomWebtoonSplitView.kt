// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

package io.github.aaronbamblett.tsumiru

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.util.LruCache
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.min

internal data class WebtoonSplitPage(val path: String, val crop: Rect?)

internal data class WebtoonSplitState(
    val fraction: Float = 0f,
    val pages: List<WebtoonSplitPage> = emptyList(),
    val backgroundColor: Int = Color.BLACK,
)

/** Draws the continuation of the primary reader, and forwards touch to its scroll position. */
internal class BottomWebtoonSplitView(
    context: Context,
    private val onGesture: (String, Float) -> Unit,
) : View(context) {

    private data class PageImage(
        val bounds: Rect,
        val sample: Int,
        val fallback: Bitmap? = null,
        val fallbackSource: Rect? = null,
    )

    private data class Tile(val page: WebtoonSplitPage, val row: Int)

    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val destination = RectF()
    private val pages = object : LruCache<WebtoonSplitPage, PageImage>(32 * 1024 * 1024) {
        override fun sizeOf(key: WebtoonSplitPage, value: PageImage): Int =
            value.fallback?.byteCount ?: 1024
    }
    private val tiles = object : LruCache<Tile, Bitmap>(32 * 1024 * 1024) {
        override fun sizeOf(key: Tile, value: Bitmap): Int = value.byteCount
    }
    private var state = WebtoonSplitState()
    private val failed = mutableSetOf<WebtoonSplitPage>()
    private val needsFallback = mutableSetOf<WebtoonSplitPage>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var executor = Executors.newSingleThreadExecutor()
    private var generation = 0
    private var loading = false
    private var gestureStarted = false
    private var lastTouchY = 0f
    private var velocityTracker: VelocityTracker? = null
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop

    fun updateState(next: WebtoonSplitState) {
        if (next == state) return
        state = next
        val visiblePages = next.pages.toSet()
        failed.retainAll(visiblePages)
        needsFallback.retainAll(visiblePages)
        invalidate()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (executor.isShutdown) executor = Executors.newSingleThreadExecutor()
    }

    override fun onDetachedFromWindow() {
        finishGesture("cancel")
        executor.shutdown()
        generation++
        loading = false
        pages.evictAll()
        tiles.evictAll()
        failed.clear()
        needsFallback.clear()
        super.onDetachedFromWindow()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        if (w != oldw) {
            pages.evictAll()
            tiles.evictAll()
        }
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(state.backgroundColor)
        var top = 0f
        for ((index, page) in state.pages.withIndex()) {
            val image = pages.get(page)
            if (image == null) {
                requestPage(page)
                break
            }
            val scale = width.toFloat() / image.bounds.width()
            val pageHeight = image.bounds.height() * scale
            if (index == 0) top -= pageHeight * state.fraction.coerceIn(0f, 1f)

            if (image.fallback != null) {
                destination.set(0f, top, width.toFloat(), top + pageHeight)
                canvas.drawBitmap(image.fallback, image.fallbackSource, destination, paint)
            } else {
                drawTiles(canvas, page, image, top, scale)
            }
            top += pageHeight
            if (top >= height) {
                val nextPage = state.pages.getOrNull(index + 1)
                if (nextPage != null && pages.get(nextPage) == null) requestPage(nextPage)
                break
            }
        }
    }

    private fun drawTiles(
        canvas: Canvas,
        page: WebtoonSplitPage,
        image: PageImage,
        top: Float,
        scale: Float,
    ) {
        val tileHeight = 1024 * image.sample
        val firstRow = ((-top / scale).toInt() / tileHeight).coerceAtLeast(0)
        val lastRow = ((image.bounds.height() - 1) / tileHeight)
        val visibleEnd = min(lastRow, ((height - top) / scale).toInt() / tileHeight)
        // Fill the viewport first, then warm one strip below it.
        for (row in firstRow..min(lastRow, visibleEnd + 1)) {
            val start = row * tileHeight
            val end = min(start + tileHeight, image.bounds.height())
            val key = Tile(page, row)
            val bitmap = tiles.get(key)
            if (bitmap == null) {
                val region = Rect(
                    image.bounds.left,
                    image.bounds.top + start,
                    image.bounds.right,
                    image.bounds.top + end,
                )
                requestTile(key, image.sample, region)
            } else if (row <= visibleEnd) {
                destination.set(0f, top + start * scale, width.toFloat(), top + end * scale)
                canvas.drawBitmap(bitmap, null, destination, paint)
            }
        }
    }

    private fun requestPage(page: WebtoonSplitPage) {
        if (page in failed) return
        val targetWidth = width
        val fallback = page in needsFallback
        load(page, { if (fallback) decodeFallback(page, targetWidth) else readPage(page, targetWidth) }) {
            if (it == null) failed.add(page) else pages.put(page, it)
        }
    }

    private fun requestTile(key: Tile, sample: Int, region: Rect) {
        load(key.page, { decodeRegion(key.page.path, region, sample) }) {
            if (it == null) {
                needsFallback.add(key.page)
                pages.remove(key.page)
            } else {
                tiles.put(key, it)
            }
        }
    }

    private fun <T> load(page: WebtoonSplitPage, decode: () -> T?, apply: (T?) -> Unit) {
        if (loading || width == 0 || !isAttachedToWindow) return
        val targetWidth = width
        val requestGeneration = generation
        loading = true
        executor.execute {
            val decoded = runCatching(decode).getOrNull()
            mainHandler.post {
                if (requestGeneration != generation) return@post
                loading = false
                if (isAttachedToWindow && targetWidth == width && page in state.pages) {
                    apply(decoded)
                }
                invalidate()
            }
        }
    }

    private fun readPage(page: WebtoonSplitPage, targetWidth: Int): PageImage? {
        val dimensions = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(page.path, dimensions)
        if (dimensions.outWidth <= 0 || dimensions.outHeight <= 0) {
            return decodeFallback(page, targetWidth)
        }
        val bounds = contentBounds(page, dimensions.outWidth, dimensions.outHeight)
        var sample = 1
        while (bounds.width() / sample / 2 >= targetWidth || bounds.width() / sample > 4096) {
            sample *= 2
        }
        return PageImage(bounds, sample)
    }

    private fun contentBounds(page: WebtoonSplitPage, width: Int, height: Int): Rect {
        val bounds = Rect(0, 0, width, height)
        val crop = page.crop ?: return bounds
        return Rect(crop).takeIf { it.intersect(bounds) } ?: bounds
    }

    @Suppress("DEPRECATION")
    private fun decodeRegion(path: String, region: Rect, sample: Int): Bitmap? {
        val decoder = BitmapRegionDecoder.newInstance(path, false) ?: return null
        return try {
            decoder.decodeRegion(region, BitmapFactory.Options().apply { inSampleSize = sample })
        } finally {
            decoder.recycle()
        }
    }

    private fun decodeFallback(page: WebtoonSplitPage, targetWidth: Int): PageImage? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(page.path, bounds)
        val sourceWidth = bounds.outWidth
        val sourceHeight = bounds.outHeight
        if (sourceWidth <= 0 || sourceHeight <= 0) {
            val bitmap = decodeAvifFile(File(page.path), maxPixels = 4_000_000L, maxDim = 4096)
                ?: return null
            val bounds = Rect(0, 0, bitmap.width, bitmap.height)
            return PageImage(bounds, 1, bitmap, bounds)
        }
        var sample = 1
        val artworkWidth = page.crop?.width()?.takeIf { it > 0 } ?: sourceWidth
        while (
            artworkWidth / sample / 2 >= targetWidth ||
            sourceWidth / sample > 4096 ||
            sourceHeight / sample > 4096 ||
            (sourceWidth / sample).toLong() * (sourceHeight / sample) > 4_000_000L
        ) {
            sample *= 2
        }
        val bitmap = BitmapFactory.decodeFile(
            page.path,
            BitmapFactory.Options().apply { inSampleSize = sample },
        ) ?: decodeAvifFile(File(page.path), maxPixels = 4_000_000L, maxDim = 4096) ?: return null
        val crop = page.crop
        val source = if (crop == null) {
            Rect(0, 0, bitmap.width, bitmap.height)
        } else {
            val scaleX = bitmap.width.toFloat() / sourceWidth
            val scaleY = bitmap.height.toFloat() / sourceHeight
            val left = (crop.left * scaleX).toInt().coerceIn(0, bitmap.width - 1)
            val top = (crop.top * scaleY).toInt().coerceIn(0, bitmap.height - 1)
            Rect(
                left,
                top,
                (crop.right * scaleX).toInt().coerceIn(left + 1, bitmap.width),
                (crop.bottom * scaleY).toInt().coerceIn(top + 1, bitmap.height),
            )
        }
        return PageImage(contentBounds(page, sourceWidth, sourceHeight), 1, bitmap, source)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val density = resources.displayMetrics.density
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                finishGesture("cancel")
                lastTouchY = event.y
                velocityTracker = VelocityTracker.obtain().also { it.addMovement(event) }
            }
            MotionEvent.ACTION_MOVE -> {
                velocityTracker?.addMovement(event)
                val delta = event.y - lastTouchY
                if (!gestureStarted && velocityTracker != null && abs(delta) >= touchSlop) {
                    gestureStarted = true
                    onGesture("start", 0f)
                }
                if (gestureStarted) {
                    onGesture("update", delta / density)
                    lastTouchY = event.y
                }
            }
            MotionEvent.ACTION_UP -> {
                val tracker = velocityTracker
                tracker?.addMovement(event)
                tracker?.computeCurrentVelocity(1000)
                finishGesture("end", (tracker?.yVelocity ?: 0f) / density)
            }
            MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_POINTER_DOWN -> finishGesture("cancel")
        }
        return true
    }

    private fun finishGesture(phase: String, velocity: Float = 0f) {
        if (gestureStarted) onGesture(phase, velocity)
        gestureStarted = false
        velocityTracker?.recycle()
        velocityTracker = null
    }
}
