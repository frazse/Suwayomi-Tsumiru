package io.github.aaronbamblett.tsumiru

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.Environment
import com.google.ai.edge.litert.LiteRtException
import com.google.ai.edge.litert.TensorBuffer
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

private const val LOCAL_AI_TAG = "TsumiruLocalAI"
private const val MODEL_ASSET_NAME = "panel_detector.tflite"
private const val MODEL_VERSION = "v1"
private const val INPUT_DIM = 640
private const val INPUT_ELEMENTS = INPUT_DIM * INPUT_DIM * 3
private const val DEFAULT_CONF_THRESHOLD = 0.28f
private const val DEFAULT_IOU_THRESHOLD = 0.50f
private const val PANEL_PADDING = 0.006f

// One shared Environment for the process so LiteRT loads the GPU accelerator library once.
internal val litertEnvironment by lazy { Environment.create() }

/**
 * Copies the bundled `.tflite` asset into `noBackupFilesDir` via atomic rename
 * so LiteRT memory-maps weights off the native heap and cleans up stale versions.
 */
internal fun stageModelAsset(
    context: Context,
    assetName: String = MODEL_ASSET_NAME,
    version: String = MODEL_VERSION,
): File =
    File(context.noBackupFilesDir, "$version-$assetName").also { target ->
        if (!target.isFile || target.length() == 0L) {
            context.noBackupFilesDir.listFiles()?.forEach { existing ->
                if (existing.name.endsWith("-$assetName") || existing.name.endsWith("-$assetName.tmp")) {
                    existing.delete()
                }
            }
            val tmp = File("${target.path}.tmp")
            context.assets.open(assetName).use { input ->
                tmp.outputStream().use { output -> input.copyTo(output) }
            }
            check(tmp.renameTo(target)) { "Failed to stage LiteRT model to ${target.path}" }
        }
    }

internal fun buildModelOptions(
    context: Context,
    accelerator: Accelerator,
    assetName: String = MODEL_ASSET_NAME,
    version: String = MODEL_VERSION,
): CompiledModel.Options =
    CompiledModel.Options(accelerator).apply {
        if (accelerator == Accelerator.CPU) {
            val prefix = "$assetName-"
            val cache = File(context.codeCacheDir, "$prefix$version.xnnpack_cache")
            context.codeCacheDir.listFiles()?.forEach { file ->
                if (file.name.startsWith(prefix) && file.name.endsWith(".xnnpack_cache") && file != cache) {
                    file.delete()
                }
            }
            cpuOptions = CompiledModel.CpuOptions(
                numThreads = 4,
                xnnPackFlags = 0x23,
                xnnPackWeightCachePath = cache.path,
            )
        }
    }

/**
 * Pure LiteRT [CompiledModel] wrapper. Must be created, invoked, and closed
 * strictly on a single dedicated background thread.
 */
private class LocalPanelModel(
    context: Context,
    val accelerator: Accelerator,
) : AutoCloseable {
    private val model: CompiledModel
    private val inputs = mutableListOf<TensorBuffer>()
    private val outputs = mutableListOf<TensorBuffer>()

    init {
        val stagedFile = stageModelAsset(context)
        val options = buildModelOptions(context, accelerator)
        model = CompiledModel.create(stagedFile.path, options, litertEnvironment)
        try {
            inputs += model.createInputBuffers()
            outputs += model.createOutputBuffers()
            // Warm-up inference absorbs first-run GPU shader compilation / XNNPACK setup.
            infer(FloatArray(INPUT_ELEMENTS))
        } catch (e: Exception) {
            close()
            throw e
        }
    }

    fun infer(input: FloatArray): FloatArray {
        inputs[0].writeFloat(input)
        model.run(inputs, outputs)
        // Synchronous readback ensures GPU work completes before timing/returning.
        return outputs[0].readFloat()
    }

    override fun close() {
        (inputs + outputs).forEach { runCatching { it.close() } }
        inputs.clear()
        outputs.clear()
        runCatching { model.close() }
    }
}

private data class RawBox(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
    val score: Float,
) {
    val width: Float get() = (right - left).coerceAtLeast(0f)
    val height: Float get() = (bottom - top).coerceAtLeast(0f)
    val area: Float get() = width * height
    val centerX: Float get() = (left + right) * 0.5f
    val centerY: Float get() = (top + bottom) * 0.5f
}

private data class LetterboxParams(
    val scale: Float,
    val padX: Float,
    val padY: Float,
)

private data class DecodedPage(
    val bitmap: Bitmap,
    val origWidth: Int,
    val origHeight: Int,
)

/**
 * Single-thread-confined manager for the on-device distilled YOLO11s LiteRT
 * manga panel detector. Handles GPU -> CPU fallback, buffer reuse, AVIF/JPEG
 * decoding, exact Ultralytics letterbox preprocessing, NMS, border-crop
 * coordinate alignment, and recursive XY-cut manga reading-order sorting.
 */
class LocalPanelDetectorManager(context: Context) {
    private val appContext = context.applicationContext
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "tsumiru-litert-panel").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())

    // Accessed strictly on [executor].
    private var activeModel: LocalPanelModel? = null
    private var modelUnavailable = false
    private val letterboxBitmap = Bitmap.createBitmap(INPUT_DIM, INPUT_DIM, Bitmap.Config.ARGB_8888)
    private val letterboxCanvas = Canvas(letterboxBitmap)
    private val letterboxPaint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val pixelScratch = IntArray(INPUT_DIM * INPUT_DIM)
    private val inputScratch = FloatArray(INPUT_ELEMENTS)

    fun detectPanels(
        filePath: String,
        rightToLeft: Boolean,
        cropBorders: Boolean,
        preferredAccelerator: String = "auto",
        callback: (Map<String, Any?>?) -> Unit,
    ) {
        executor.execute {
            val result = try {
                detectOnWorker(
                    filePath = filePath,
                    rightToLeft = rightToLeft,
                    cropBorders = cropBorders,
                    preferredAccelerator = preferredAccelerator,
                )
            } catch (t: Throwable) {
                Log.w(LOCAL_AI_TAG, "Local panel detection error: ${t.message}", t)
                null
            }
            mainHandler.post { callback(result) }
        }
    }

    /**
     * Dev-only hardware verification helper: runs both CPU and GPU on a single
     * golden test page, logs warm-up, 5-run median latency, exact decoded boxes,
     * and GPU-vs-CPU IoU parity, then restores auto accelerator mode.
     */
    fun runVerificationSelfCheck(filePath: String) {
        executor.execute {
            try {
                val file = File(filePath)
                if (!file.isFile || file.length() == 0L) {
                    Log.e(LOCAL_AI_TAG, "VERIFY: Missing test image $filePath")
                    return@execute
                }
                val decoded = decodePageBitmap(file) ?: run {
                    Log.e(LOCAL_AI_TAG, "VERIFY: Failed to decode $filePath")
                    return@execute
                }
                try {
                    val bm = decoded.bitmap
                    val letterbox = preprocessLetterbox(bm)
                    val resultsByAccel = linkedMapOf<String, List<RawBox>>()

                    for (accelName in listOf("cpu", "gpu")) {
                        val model = ensureModelLoaded(accelName)
                        if (model == null) {
                            Log.w(LOCAL_AI_TAG, "VERIFY [$accelName]: accelerator unavailable")
                            continue
                        }
                        // Measure 5 steady-state inferences (synchronous readback included).
                        val times = DoubleArray(5)
                        var lastOut = FloatArray(0)
                        for (i in 0 until 5) {
                            val t0 = SystemClock.elapsedRealtimeNanos()
                            lastOut = model.infer(inputScratch)
                            times[i] = (SystemClock.elapsedRealtimeNanos() - t0) / 1_000_000.0
                        }
                        times.sort()
                        val medianMs = times[times.size / 2]
                        val boxes = decodeYoloSingleClass(
                            rawOut = lastOut,
                            origW = bm.width,
                            origH = bm.height,
                            letterbox = letterbox,
                            confThreshold = DEFAULT_CONF_THRESHOLD,
                            iouThreshold = DEFAULT_IOU_THRESHOLD,
                        ) ?: emptyList()
                        resultsByAccel[accelName] = boxes
                        val formatted = boxes.joinToString("; ") { b ->
                            "[%.4f,%.4f,%.4f,%.4f s=%.4f]".format(b.left, b.top, b.right, b.bottom, b.score)
                        }
                        Log.i(
                            LOCAL_AI_TAG,
                            "VERIFY [${model.accelerator}]: median=${"%.1f".format(medianMs)}ms " +
                                "all=[${times.joinToString(",") { "%.1f".format(it) }}] " +
                                "count=${boxes.size} boxes=$formatted"
                        )
                    }

                    val cpuBoxes = resultsByAccel["cpu"]
                    val gpuBoxes = resultsByAccel["gpu"]
                    if (cpuBoxes != null && gpuBoxes != null && cpuBoxes.isNotEmpty()) {
                        val ious = cpuBoxes.map { cb ->
                            gpuBoxes.maxOfOrNull { gb ->
                                val inter = intersectionArea(cb, gb)
                                val union = cb.area + gb.area - inter
                                if (union > 1e-9f) inter / union else 0f
                            } ?: 0f
                        }
                        val minIou = ious.minOrNull() ?: 0f
                        val meanIou = ious.average()
                        Log.i(
                            LOCAL_AI_TAG,
                            "VERIFY PARITY (CPU vs GPU): count=${cpuBoxes.size}/${gpuBoxes.size} " +
                                "meanIoU=${"%.5f".format(meanIou)} minIoU=${"%.5f".format(minIou)}"
                        )
                    }
                    // Restore preferred default (GPU if available, else CPU).
                    ensureModelLoaded("auto")
                } finally {
                    decoded.bitmap.recycle()
                }
            } catch (t: Throwable) {
                Log.e(LOCAL_AI_TAG, "VERIFY error: ${t.message}", t)
            }
        }
    }

    fun close() {
        executor.execute {
            activeModel?.close()
            activeModel = null
            if (!letterboxBitmap.isRecycled) {
                letterboxBitmap.recycle()
            }
        }
        executor.shutdown()
    }

    private fun ensureModelLoaded(preferredAccelerator: String): LocalPanelModel? {
        val requested: Accelerator? = when (preferredAccelerator.lowercase()) {
            "gpu" -> Accelerator.GPU
            "cpu" -> Accelerator.CPU
            else -> null
        }

        val current = activeModel
        if (current != null && (requested == null || current.accelerator == requested)) {
            return current
        }
        if (requested == null && modelUnavailable) {
            return null
        }

        // Switching accelerator explicitly (e.g., CPU vs GPU verification).
        if (current != null && requested != null && current.accelerator != requested) {
            current.close()
            activeModel = null
        }

        val tryOrder = when (requested) {
            Accelerator.GPU -> listOf(Accelerator.GPU)
            Accelerator.CPU -> listOf(Accelerator.CPU)
            else -> listOf(Accelerator.GPU, Accelerator.CPU)
        }

        for (accel in tryOrder) {
            val t0 = SystemClock.elapsedRealtimeNanos()
            try {
                val created = LocalPanelModel(appContext, accel)
                val loadMs = (SystemClock.elapsedRealtimeNanos() - t0) / 1_000_000.0
                Log.i(
                    LOCAL_AI_TAG,
                    "Initialized LiteRT panel detector on $accel (including warm-up) in ${"%.1f".format(loadMs)} ms"
                )
                activeModel = created
                return created
            } catch (e: LiteRtException) {
                Log.w(LOCAL_AI_TAG, "LiteRT $accel init failed: ${e.message}")
            } catch (e: Exception) {
                Log.w(LOCAL_AI_TAG, "LiteRT $accel unavailable: ${e.message}")
                if (requested == null && e is java.io.FileNotFoundException) {
                    modelUnavailable = true
                    return null
                }
            }
        }
        if (requested == null) {
            modelUnavailable = true
        }
        return null
    }

    private fun detectOnWorker(
        filePath: String,
        rightToLeft: Boolean,
        cropBorders: Boolean,
        preferredAccelerator: String,
    ): Map<String, Any?>? {
        val file = File(filePath)
        if (!file.isFile || file.length() == 0L) return null

        val model = ensureModelLoaded(preferredAccelerator) ?: return null
        val decoded = decodePageBitmap(file) ?: return null

        try {
            val bm = decoded.bitmap
            val bmW = bm.width
            val bmH = bm.height
            if (bmW < 32 || bmH < 32) return null

            val cropRectBm = if (cropBorders) findPageContentRect(bm, threshold = 20) else null
            val letterbox = preprocessLetterbox(bm)

            val tStart = SystemClock.elapsedRealtimeNanos()
            val rawOut = model.infer(inputScratch)
            val inferMs = (SystemClock.elapsedRealtimeNanos() - tStart) / 1_000_000.0

            val boxes = decodeYoloSingleClass(
                rawOut = rawOut,
                origW = bmW,
                origH = bmH,
                letterbox = letterbox,
                confThreshold = DEFAULT_CONF_THRESHOLD,
                iouThreshold = DEFAULT_IOU_THRESHOLD,
            )

            // Guard against NaN/corrupted GPU FP16 outputs (fall back to CPU if detected).
            if (boxes == null) {
                if (model.accelerator == Accelerator.GPU && preferredAccelerator == "auto") {
                    Log.w(LOCAL_AI_TAG, "Detected NaN/Inf on GPU; falling back to CPU")
                    activeModel?.close()
                    activeModel = null
                    return detectOnWorker(filePath, rightToLeft, cropBorders, "cpu")
                }
                return null
            }

            val baseLeft = cropRectBm?.left ?: 0
            val baseTop = cropRectBm?.top ?: 0
            val baseW = max(1, (cropRectBm?.width() ?: bmW)).toFloat()
            val baseH = max(1, (cropRectBm?.height() ?: bmH)).toFloat()

            val mapped = boxes.mapNotNull { box ->
                val pxL = box.left * bmW
                val pxT = box.top * bmH
                val pxR = box.right * bmW
                val pxB = box.bottom * bmH

                var nl = ((pxL - baseLeft) / baseW).coerceIn(0f, 1f)
                var nt = ((pxT - baseTop) / baseH).coerceIn(0f, 1f)
                var nr = ((pxR - baseLeft) / baseW).coerceIn(0f, 1f)
                var nb = ((pxB - baseTop) / baseH).coerceIn(0f, 1f)
                if ((nr - nl) < 0.05f || (nb - nt) < 0.04f) return@mapNotNull null

                nl = (nl - PANEL_PADDING).coerceIn(0f, 1f)
                nt = (nt - PANEL_PADDING).coerceIn(0f, 1f)
                nr = (nr + PANEL_PADDING).coerceIn(0f, 1f)
                nb = (nb + PANEL_PADDING).coerceIn(0f, 1f)
                RawBox(nl, nt, nr, nb, box.score)
            }

            val sorted = if (mapped.isEmpty()) {
                listOf(RawBox(0f, 0f, 1f, 1f, 1f))
            } else {
                sortMangaPanels(mapped, rightToLeft = rightToLeft)
            }

            Log.i(
                LOCAL_AI_TAG,
                "Detected ${sorted.size} panels on ${model.accelerator} in ${"%.1f".format(inferMs)} ms (${file.name})"
            )

            val panelMaps = sorted.map { p ->
                mapOf(
                    "left" to p.left.toDouble(),
                    "top" to p.top.toDouble(),
                    "right" to p.right.toDouble(),
                    "bottom" to p.bottom.toDouble(),
                )
            }

            val cropMap = if (cropRectBm != null) {
                val sx = decoded.origWidth.toFloat() / bmW.toFloat()
                val sy = decoded.origHeight.toFloat() / bmH.toFloat()
                mapOf(
                    "left" to (cropRectBm.left * sx).roundToInt().coerceIn(0, decoded.origWidth),
                    "top" to (cropRectBm.top * sy).roundToInt().coerceIn(0, decoded.origHeight),
                    "right" to (cropRectBm.right * sx).roundToInt().coerceIn(0, decoded.origWidth),
                    "bottom" to (cropRectBm.bottom * sy).roundToInt().coerceIn(0, decoded.origHeight),
                    "imageWidth" to decoded.origWidth,
                    "imageHeight" to decoded.origHeight,
                )
            } else {
                null
            }

            return mapOf(
                "panels" to panelMaps,
                "cropRect" to cropMap,
                "accelerator" to model.accelerator.name,
                "inferenceMs" to inferMs,
            )
        } finally {
            decoded.bitmap.recycle()
        }
    }

    /**
     * Exact Ultralytics-compatible letterbox resize to 640x640 RGB float32 in [0, 1]
     * with (114, 114, 114) border padding.
     */
    private fun preprocessLetterbox(bitmap: Bitmap): LetterboxParams {
        val origW = bitmap.width
        val origH = bitmap.height
        val scale = min(INPUT_DIM.toFloat() / origW.toFloat(), INPUT_DIM.toFloat() / origH.toFloat())
        val newW = max(1, (origW * scale).roundToInt())
        val newH = max(1, (origH * scale).roundToInt())

        val padX = ((INPUT_DIM - newW) * 0.5f - 0.1f).roundToInt().coerceAtLeast(0)
        val padY = ((INPUT_DIM - newH) * 0.5f - 0.1f).roundToInt().coerceAtLeast(0)

        letterboxCanvas.drawColor(Color.rgb(114, 114, 114))
        val dst = Rect(padX, padY, padX + newW, padY + newH)
        letterboxCanvas.drawBitmap(bitmap, null, dst, letterboxPaint)
        letterboxBitmap.getPixels(pixelScratch, 0, INPUT_DIM, 0, 0, INPUT_DIM, INPUT_DIM)

        val inv255 = 1f / 255f
        var outIdx = 0
        for (p in pixelScratch) {
            inputScratch[outIdx++] = ((p shr 16) and 0xFF) * inv255
            inputScratch[outIdx++] = ((p shr 8) and 0xFF) * inv255
            inputScratch[outIdx++] = (p and 0xFF) * inv255
        }
        return LetterboxParams(scale = scale, padX = padX.toFloat(), padY = padY.toFloat())
    }

    /**
     * Decodes YOLO11 single-class output tensor `[1, 5, 8400]` (channels-first:
     * row 0 = cx, row 1 = cy, row 2 = bw, row 3 = bh, row 4 = confidence),
     * applies confidence filtering, NMS, and nested-box suppression.
     * Returns `null` if NaN/Inf is detected so caller can fall back to CPU.
     */
    private fun decodeYoloSingleClass(
        rawOut: FloatArray,
        origW: Int,
        origH: Int,
        letterbox: LetterboxParams,
        confThreshold: Float,
        iouThreshold: Float,
    ): List<RawBox>? {
        if (rawOut.size < 5 || rawOut.size % 5 != 0) return emptyList()
        val numAnchors = rawOut.size / 5

        // Collect candidates above confidence threshold from [1, 5, N] layout.
        val cxs = ArrayList<Float>(32)
        val cys = ArrayList<Float>(32)
        val bws = ArrayList<Float>(32)
        val bhs = ArrayList<Float>(32)
        val scores = ArrayList<Float>(32)
        var maxDimVal = 0f

        val row1 = numAnchors
        val row2 = numAnchors * 2
        val row3 = numAnchors * 3
        val row4 = numAnchors * 4
        for (i in 0 until numAnchors) {
            val s = rawOut[row4 + i]
            if (s.isNaN() || s.isInfinite()) return null
            if (s < confThreshold) continue
            val cx = rawOut[i]
            val cy = rawOut[row1 + i]
            val bw = rawOut[row2 + i]
            val bh = rawOut[row3 + i]
            if (cx.isNaN() || cy.isNaN() || bw.isNaN() || bh.isNaN()) return null
            cxs.add(cx)
            cys.add(cy)
            bws.add(bw)
            bhs.add(bh)
            scores.add(s)
            maxDimVal = max(maxDimVal, max(bw, bh))
        }

        if (scores.isEmpty()) return emptyList()

        // Ultralytics TFLite exports may output coordinates in [0, 1] or [0, 640].
        val coordScale = if (maxDimVal <= 1.5f) INPUT_DIM.toFloat() else 1f
        val candidates = ArrayList<RawBox>(scores.size)
        val invScale = 1f / letterbox.scale
        val invW = 1f / origW.toFloat()
        val invH = 1f / origH.toFloat()

        for (i in scores.indices) {
            val cx = cxs[i] * coordScale
            val cy = cys[i] * coordScale
            val bw = bws[i] * coordScale
            val bh = bhs[i] * coordScale

            val x1 = ((cx - bw * 0.5f - letterbox.padX) * invScale * invW).coerceIn(0f, 1f)
            val y1 = ((cy - bh * 0.5f - letterbox.padY) * invScale * invH).coerceIn(0f, 1f)
            val x2 = ((cx + bw * 0.5f - letterbox.padX) * invScale * invW).coerceIn(0f, 1f)
            val y2 = ((cy + bh * 0.5f - letterbox.padY) * invScale * invH).coerceIn(0f, 1f)
            if ((x2 - x1) < 0.05f || (y2 - y1) < 0.04f) continue
            candidates.add(RawBox(x1, y1, x2, y2, scores[i]))
        }

        candidates.sortByDescending { it.score }

        val selected = ArrayList<RawBox>()
        for (cand in candidates) {
            var suppressed = false
            for (kept in selected) {
                val inter = intersectionArea(cand, kept)
                if (inter <= 0f) continue
                val union = cand.area + kept.area - inter
                val iou = if (union > 1e-9f) inter / union else 0f
                val containment = if (cand.area > 1e-9f) inter / cand.area else 0f
                if (iou > iouThreshold || containment > 0.88f) {
                    suppressed = true
                    break
                }
            }
            if (!suppressed) {
                selected.add(cand)
            }
        }
        return selected
    }

    private fun intersectionArea(a: RawBox, b: RawBox): Float {
        val ix1 = max(a.left, b.left)
        val iy1 = max(a.top, b.top)
        val ix2 = min(a.right, b.right)
        val iy2 = min(a.bottom, b.bottom)
        return max(0f, ix2 - ix1) * max(0f, iy2 - iy1)
    }

    /**
     * Recursive XY-cut manga reading-order sorter.
     *
     * Attempts a clean horizontal gutter split (top -> bottom) first, then a
     * clean vertical gutter split (right -> left for RTL, left -> right for LTR).
     * Handles classic multi-column tiers (e.g., tall right panel beside two stacked
     * left panels) accurately without relying on fragile fixed row tolerances.
     */
    private fun sortMangaPanels(
        panels: List<RawBox>,
        rightToLeft: Boolean,
        depth: Int = 0,
    ): List<RawBox> {
        if (panels.size <= 1 || depth > 16) return panels

        // 1. Try horizontal split (top before bottom).
        findBestCut(panels, horizontal = true)?.let { (topGroup, bottomGroup) ->
            return sortMangaPanels(topGroup, rightToLeft, depth + 1) +
                sortMangaPanels(bottomGroup, rightToLeft, depth + 1)
        }

        // 2. Try vertical split (right before left when RTL, left before right when LTR).
        findBestCut(panels, horizontal = false)?.let { (leftGroup, rightGroup) ->
            return if (rightToLeft) {
                sortMangaPanels(rightGroup, rightToLeft, depth + 1) +
                    sortMangaPanels(leftGroup, rightToLeft, depth + 1)
            } else {
                sortMangaPanels(leftGroup, rightToLeft, depth + 1) +
                    sortMangaPanels(rightGroup, rightToLeft, depth + 1)
            }
        }

        // 3. Fallback for tightly interlocked/diagonal layouts: sort by vertical tier then X.
        val sortedByY = panels.sortedBy { it.top }
        val rows = ArrayList<MutableList<RawBox>>()
        for (p in sortedByY) {
            val row = rows.lastOrNull()
            if (row == null) {
                rows.add(mutableListOf(p))
            } else {
                val rowMinY = row.minOf { it.top }
                val rowMaxY = row.maxOf { it.bottom }
                val overlap = min(rowMaxY, p.bottom) - max(rowMinY, p.top)
                val minH = min(rowMaxY - rowMinY, p.height).coerceAtLeast(1e-4f)
                if (overlap / minH >= 0.40f) {
                    row.add(p)
                } else {
                    rows.add(mutableListOf(p))
                }
            }
        }
        return rows.flatMap { row ->
            if (rightToLeft) row.sortedByDescending { it.centerX }
            else row.sortedBy { it.centerX }
        }
    }

    /**
     * Finds the cleanest axis-aligned cut separating [panels] into two non-empty groups
     * where no panel is deeply bisected by the cut line (max intrusion <= 15% of panel size).
     */
    private fun findBestCut(
        panels: List<RawBox>,
        horizontal: Boolean,
    ): Pair<List<RawBox>, List<RawBox>>? {
        val candidates = ArrayList<Float>(panels.size * 2)
        for (p in panels) {
            if (horizontal) {
                candidates.add(p.top)
                candidates.add(p.bottom)
            } else {
                candidates.add(p.left)
                candidates.add(p.right)
            }
        }
        candidates.sort()

        var bestPenalty = Float.POSITIVE_INFINITY
        var bestSplit: Pair<List<RawBox>, List<RawBox>>? = null

        for (i in 0 until candidates.size - 1) {
            val mid = (candidates[i] + candidates[i + 1]) * 0.5f
            val first = ArrayList<RawBox>()
            val second = ArrayList<RawBox>()
            var maxIntrusion = 0f
            var totalIntrusion = 0f

            for (p in panels) {
                val start = if (horizontal) p.top else p.left
                val end = if (horizontal) p.bottom else p.right
                val size = (end - start).coerceAtLeast(1e-4f)
                val center = (start + end) * 0.5f
                if (center <= mid) {
                    first.add(p)
                    val over = (end - mid).coerceAtLeast(0f) / size
                    if (over > maxIntrusion) maxIntrusion = over
                    totalIntrusion += over
                } else {
                    second.add(p)
                    val over = (mid - start).coerceAtLeast(0f) / size
                    if (over > maxIntrusion) maxIntrusion = over
                    totalIntrusion += over
                }
            }

            if (first.isEmpty() || second.isEmpty()) continue
            if (maxIntrusion > 0.16f) continue

            // Prefer zero-overlap cuts, breaking ties by earlier top/right position.
            val penalty = totalIntrusion * 10f + maxIntrusion * 20f
            if (penalty < bestPenalty) {
                bestPenalty = penalty
                bestSplit = Pair(first, second)
            }
        }
        return bestSplit
    }

    private fun decodePageBitmap(file: File): DecodedPage? {
        if (looksLikeAvifFile(file)) {
            val avif = decodeAvifFile(file, maxPixels = 4_000_000L, maxDim = 1600, threads = 2)
            if (avif != null) {
                // Re-read exact dimensions from AVIF header if needed; for now decodeAvifFile
                // preserves aspect ratio and border crop scales proportionally.
                return DecodedPage(avif, avif.width, avif.height)
            }
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        val origW = bounds.outWidth
        val origH = bounds.outHeight
        if (origW <= 0 || origH <= 0) return null

        var sample = 1
        while (max(origW / sample, origH / sample) > 1600) {
            sample *= 2
        }

        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
            inScaled = false
        }
        val decoded = BitmapFactory.decodeFile(file.path, opts) ?: return null
        val argb = if (decoded.config == Bitmap.Config.ARGB_8888) {
            decoded
        } else {
            val copy = decoded.copy(Bitmap.Config.ARGB_8888, false)
            decoded.recycle()
            copy ?: return null
        }
        return DecodedPage(argb, origW, origH)
    }
}

internal fun looksLikeAvifFile(file: File): Boolean {
    if (file.length() < 12L) return false
    return try {
        val hdr = ByteArray(16)
        FileInputStream(file).use { fis ->
            if (fis.read(hdr) < 12) return false
        }
        hdr[4] == 'f'.code.toByte() &&
            hdr[5] == 't'.code.toByte() &&
            hdr[6] == 'y'.code.toByte() &&
            hdr[7] == 'p'.code.toByte() &&
            (String(hdr, 8, 4, Charsets.US_ASCII) in setOf("avif", "avis", "mif1"))
    } catch (_: Exception) {
        false
    }
}

/**
 * Mirrors Tsumiru's `findContentRect` / panel_server `_find_content_rect`
 * so border-cropped normalized panel boxes and AI-upscaled crops align with
 * `ServerImage(cropBorders: true)`.
 */
internal fun findPageContentRect(bitmap: Bitmap, threshold: Int = 20): Rect? {
    val w = bitmap.width
    val h = bitmap.height
    if (w < 32 || h < 32) return null

    val pixels = IntArray(w * h)
    bitmap.getPixels(pixels, 0, w, 0, 0, w, h)

    var whiteCount = 0
    var blackCount = 0
    var total = 0

    fun sample(x: Int, y: Int) {
        val p = pixels[y * w + x]
        val r = (p shr 16) and 0xFF
        val g = (p shr 8) and 0xFF
        val b = p and 0xFF
        val lum = (r * 77 + g * 150 + b * 29) shr 8
        if (lum >= 210) whiteCount++
        if (lum <= 45) blackCount++
        total++
    }

    val stepX = max(1, w / 32)
    val stepY = max(1, h / 32)
    var x = 0
    while (x < w) {
        sample(x, 0)
        sample(x, h - 1)
        x += stepX
    }
    var y = 0
    while (y < h) {
        sample(0, y)
        sample(w - 1, y)
        y += stepY
    }

    val bg = when {
        total > 0 && whiteCount >= total * 0.35f -> 255
        total > 0 && blackCount >= total * 0.45f -> 0
        else -> return null
    }

    val minRowInk = max(1, (w * 0.015f).toInt())
    val minColInk = max(1, (h * 0.015f).toInt())

    fun rowHasInk(row: Int): Boolean {
        var ink = 0
        val offset = row * w
        for (cx in 0 until w) {
            val p = pixels[offset + cx]
            val dr = abs(((p shr 16) and 0xFF) - bg)
            val dg = abs(((p shr 8) and 0xFF) - bg)
            val db = abs((p and 0xFF) - bg)
            if (max(dr, max(dg, db)) > threshold && ++ink > minRowInk) return true
        }
        return false
    }

    fun colHasInk(col: Int): Boolean {
        var ink = 0
        for (cy in 0 until h) {
            val p = pixels[cy * w + col]
            val dr = abs(((p shr 16) and 0xFF) - bg)
            val dg = abs(((p shr 8) and 0xFF) - bg)
            val db = abs((p and 0xFF) - bg)
            if (max(dr, max(dg, db)) > threshold && ++ink > minColInk) return true
        }
        return false
    }

    var top = 0
    while (top < h && !rowHasInk(top)) top++
    var bottom = h - 1
    while (bottom > top && !rowHasInk(bottom)) bottom--
    var left = 0
    while (left < w && !colHasInk(left)) left++
    var right = w - 1
    while (right > left && !colHasInk(right)) right--

    val rectW = right - left + 1
    val rectH = bottom - top + 1
    if (rectW < 32 || rectH < 32) return null
    return Rect(left, top, right + 1, bottom + 1)
}
