// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

package io.github.aaronbamblett.tsumiru

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.util.LruCache
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.abs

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

    private data class DecodedPage(val bitmap: Bitmap, val source: Rect)

    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val destination = RectF()
    private val bitmaps = object : LruCache<WebtoonSplitPage, DecodedPage>(32 * 1024 * 1024) {
        override fun sizeOf(key: WebtoonSplitPage, value: DecodedPage): Int = value.bitmap.byteCount
    }
    private var state = WebtoonSplitState()
    private val failed = mutableSetOf<WebtoonSplitPage>()
    private var executor = Executors.newSingleThreadExecutor()
    private var loading = false
    private var gestureStarted = false
    private var lastTouchY = 0f
    private var velocityTracker: VelocityTracker? = null
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop

    fun updateState(next: WebtoonSplitState) {
        if (next == state) return
        state = next
        failed.retainAll(next.pages.toSet())
        invalidate()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (executor.isShutdown) executor = Executors.newSingleThreadExecutor()
    }

    override fun onDetachedFromWindow() {
        finishGesture("cancel")
        executor.shutdown()
        bitmaps.evictAll()
        failed.clear()
        super.onDetachedFromWindow()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        if (w != oldw) bitmaps.evictAll()
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(state.backgroundColor)
        var top = 0f
        for ((index, page) in state.pages.withIndex()) {
            val decoded = bitmaps.get(page)
            if (decoded == null) {
                requestPage(page)
                break
            }
            val pageHeight = width.toFloat() * decoded.source.height() / decoded.source.width()
            if (index == 0) top -= pageHeight * state.fraction.coerceIn(0f, 1f)
            destination.set(0f, top, width.toFloat(), top + pageHeight)
            canvas.drawBitmap(decoded.bitmap, decoded.source, destination, paint)
            top += pageHeight
            if (top >= height) {
                val nextPage = state.pages.getOrNull(index + 1)
                if (nextPage != null && bitmaps.get(nextPage) == null) requestPage(nextPage)
                break
            }
        }
    }

    private fun requestPage(page: WebtoonSplitPage) {
        if (loading || page in failed || width == 0 || !isAttachedToWindow) return
        val targetWidth = width
        loading = true
        executor.execute {
            val decoded = runCatching { decode(page, targetWidth) }.getOrNull()
            post {
                loading = false
                if (isAttachedToWindow && targetWidth == width && page in state.pages) {
                    if (decoded == null) failed.add(page) else bitmaps.put(page, decoded)
                }
                invalidate()
            }
        }
    }

    private fun decode(page: WebtoonSplitPage, targetWidth: Int): DecodedPage? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(page.path, bounds)
        val sourceWidth = bounds.outWidth
        val sourceHeight = bounds.outHeight
        if (sourceWidth <= 0 || sourceHeight <= 0) {
            val bitmap = decodeAvifFile(File(page.path), maxPixels = 4_000_000L, maxDim = 4096)
                ?: return null
            return DecodedPage(bitmap, Rect(0, 0, bitmap.width, bitmap.height))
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
        return DecodedPage(bitmap, source)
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
