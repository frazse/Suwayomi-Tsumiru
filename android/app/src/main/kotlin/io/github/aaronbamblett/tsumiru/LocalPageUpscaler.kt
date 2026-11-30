package io.github.aaronbamblett.tsumiru

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.LiteRtException
import com.google.ai.edge.litert.TensorBuffer
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

private const val UPSCALER_TAG = "TsumiruLocalUpscaler"
private const val UPSCALER_ASSET_NAME = "manga_upscaler_anime6b_4x.tflite"
private const val UPSCALER_MODEL_VERSION = "v2_anime6b_4x"
private const val UPSCALER_TILE_SIZE = 160
private const val UPSCALER_TILE_OVERLAP = 10
private const val UPSCALER_TILE_STRIDE = UPSCALER_TILE_SIZE - 2 * UPSCALER_TILE_OVERLAP // 140
private const val UPSCALER_SCALE = 4
private const val UPSCALER_OUT_TILE_SIZE = UPSCALER_TILE_SIZE * UPSCALER_SCALE // 640
private const val UPSCALER_OUT_OVERLAP = UPSCALER_TILE_OVERLAP * UPSCALER_SCALE // 40
private const val UPSCALER_TILE_INPUT_ELEMENTS = UPSCALER_TILE_SIZE * UPSCALER_TILE_SIZE * 3
private const val UPSCALER_TILE_OUTPUT_ELEMENTS = UPSCALER_OUT_TILE_SIZE * UPSCALER_OUT_TILE_SIZE * 3

/**
 * Adaptive input long-edge cap before running 4x RealESRGAN_x4plus_anime_6B.
 *
 * Real-world low-quality manga scans are frequently already stretched/blurred to
 * 1000–1600px tall with thick smeared 4–6px outlines and WebP/JPEG mosquito noise.
 * Downscaling soft scans to ~768px long edge before 4x restoration:
 *   1. Collapses blurry smeared strokes back to ~1–2px where RRDBNet reconstructs
 *      razor-sharp official-print-quality line art and clean speech-bubble text.
 *   2. Produces crisp ~2160x3072 output (net ~1.9x–2.5x) while keeping tile count low.
 * Truly tiny scans (<= 768px long edge) run at native 1.0x for full 4x super-resolution.
 */
private const val TARGET_INPUT_LONG_EDGE = 768
private const val DEFAULT_MAX_INPUT_LONG_EDGE = 2200
private const val DEFAULT_MAX_INPUT_SHORT_EDGE = 1600
private const val MAX_CACHE_BYTES = 160L * 1024L * 1024L
private const val CACHE_IMAGE_EXT = "jpg"

/**
 * Pure LiteRT [CompiledModel] wrapper for the 4x RRDBNet manga/anime restoration
 * & super-resolution upscaler (`RealESRGAN_x4plus_anime_6B`, 6 RRDB blocks, FP16).
 *
 * Must be created, invoked, and closed strictly on a single dedicated thread.
 */
private class LocalUpscalerModel(
    context: Context,
    val accelerator: Accelerator,
) : AutoCloseable {
    private val model: CompiledModel
    private val inputs = mutableListOf<TensorBuffer>()
    private val outputs = mutableListOf<TensorBuffer>()

    init {
        val stagedFile = stageModelAsset(
            context = context,
            assetName = UPSCALER_ASSET_NAME,
            version = UPSCALER_MODEL_VERSION,
        )
        val options = buildModelOptions(
            context = context,
            accelerator = accelerator,
            assetName = UPSCALER_ASSET_NAME,
            version = UPSCALER_MODEL_VERSION,
        )
        model = CompiledModel.create(stagedFile.path, options, litertEnvironment)
        try {
            inputs += model.createInputBuffers()
            outputs += model.createOutputBuffers()
            // Warm-up inference absorbs one-time GPU shader compilation / XNNPACK setup.
            infer(FloatArray(UPSCALER_TILE_INPUT_ELEMENTS))
        } catch (e: Exception) {
            close()
            throw e
        }
    }

    fun infer(input: FloatArray): FloatArray {
        inputs[0].writeFloat(input)
        model.run(inputs, outputs)
        // Synchronous readback ensures GPU execution finishes before timing/stitching.
        return outputs[0].readFloat()
    }

    override fun close() {
        (inputs + outputs).forEach { runCatching { it.close() } }
        inputs.clear()
        outputs.clear()
        runCatching { model.close() }
    }
}

private data class UpscaleRequest(
    val cacheKey: String,
    val filePath: String,
    val cropBorders: Boolean,
    val cropThreshold: Int,
    val maxInputLongEdge: Int,
    val force: Boolean,
    val isHighPriority: Boolean,
    val preferredAccelerator: String,
    val callbacks: MutableList<(Map<String, Any?>?) -> Unit>,
)

/**
 * Single-thread-confined manager for the on-device LiteRT manga AI upscaler.
 *
 * Features:
 * - Strict single-thread confinement for LiteRT [CompiledModel] + reusable [TensorBuffer]s.
 * - GPU preferred with clean [LiteRtException] and NaN/Inf fallback to CPU (XNNPACK).
 * - Adaptive input normalization + mirror-padded overlapped 160x160 -> 640x640 tiling
 *   with interior crop stitching (zero seams).
 * - Foreground priority queue with cooperative preemption of background prefetch tasks between tiles.
 * - Disk LRU cache in `cacheDir` keyed by source file identity, crop settings, and model version.
 */
class LocalPageUpscalerManager(context: Context) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val cacheDir = File(appContext.cacheDir, "ai_upscale_$UPSCALER_MODEL_VERSION").apply {
        mkdirs()
    }

    // Queue synchronization (worker thread waits on condition when idle).
    private val queueLock = ReentrantLock()
    private val queueCondition = queueLock.newCondition()
    private val highQueue = ArrayDeque<UpscaleRequest>()
    private val lowQueue = ArrayDeque<UpscaleRequest>()
    private val pendingByKey = HashMap<String, UpscaleRequest>()
    private val extraTasks = ArrayDeque<() -> Unit>()
    @Volatile
    private var closed = false
    @Volatile
    private var hasHighPending = false

    // Accessed strictly on [workerThread].
    private var activeModel: LocalUpscalerModel? = null
    private var modelUnavailable = false
    private val tileInputScratch = FloatArray(UPSCALER_TILE_INPUT_ELEMENTS)
    private var cachePruneCounter = 0

    private val workerThread = Thread({ workerLoop() }, "tsumiru-litert-upscaler").apply {
        isDaemon = true
        start()
    }

    fun upscalePage(
        filePath: String,
        cropBorders: Boolean = false,
        cropThreshold: Int = 20,
        maxInputLongEdge: Int = DEFAULT_MAX_INPUT_LONG_EDGE,
        force: Boolean = false,
        highPriority: Boolean = true,
        preferredAccelerator: String = "auto",
        callback: (Map<String, Any?>?) -> Unit,
    ) {
        if (closed || filePath.isEmpty()) {
            mainHandler.post { callback(null) }
            return
        }
        val file = File(filePath)
        if (!file.isFile || file.length() == 0L) {
            mainHandler.post { callback(null) }
            return
        }
        val cacheKey = buildCacheKey(file, cropBorders, cropThreshold)

        // Fast-path disk cache hit without touching the worker queue when possible.
        readCachedPayload(cacheKey, file)?.let { payload ->
            mainHandler.post { callback(payload) }
            return
        }

        queueLock.withLock {
            if (closed) {
                mainHandler.post { callback(null) }
                return
            }
            val existing = pendingByKey[cacheKey]
            if (existing != null) {
                existing.callbacks.add(callback)
                // Promote a queued prefetch to high priority if the page just became visible.
                if (highPriority && !existing.isHighPriority && lowQueue.remove(existing)) {
                    val promoted = existing.copy(isHighPriority = true)
                    pendingByKey[cacheKey] = promoted
                    highQueue.addFirst(promoted)
                    hasHighPending = true
                }
            } else {
                val req = UpscaleRequest(
                    cacheKey = cacheKey,
                    filePath = filePath,
                    cropBorders = cropBorders,
                    cropThreshold = cropThreshold,
                    maxInputLongEdge = maxInputLongEdge,
                    force = force,
                    isHighPriority = highPriority,
                    preferredAccelerator = preferredAccelerator,
                    callbacks = mutableListOf(callback),
                )
                pendingByKey[cacheKey] = req
                if (highPriority) {
                    // Most recently requested visible page jumps to the front.
                    highQueue.addFirst(req)
                    hasHighPending = true
                } else {
                    // Bound prefetch backlog so rapid flipping doesn't pile up stale work.
                    while (lowQueue.size >= 4) {
                        val dropped = lowQueue.removeFirst()
                        pendingByKey.remove(dropped.cacheKey)
                        dispatchCallbacks(dropped.callbacks, null)
                    }
                    lowQueue.addLast(req)
                }
            }
            queueCondition.signal()
        }
    }

    fun clearCache(callback: (Boolean) -> Unit) {
        enqueueControlTask {
            val ok = runCatching {
                cacheDir.listFiles()?.forEach { it.delete() }
                true
            }.getOrDefault(false)
            mainHandler.post { callback(ok) }
        }
    }

    /**
     * Dev-only hardware verification helper: benchmarks CPU vs GPU on a single
     * 160x160 -> 640x640 tile (warm-up, 5-run median with synchronous readback,
     * correlation & max abs diff), then runs a full-page tiled GPU upscale and
     * logs timing and output path.
     */
    fun runVerificationSelfCheck(filePath: String) {
        enqueueControlTask {
            try {
                val file = File(filePath)
                if (!file.isFile || file.length() == 0L) {
                    Log.e(UPSCALER_TAG, "VERIFY: Missing test image $filePath")
                    return@enqueueControlTask
                }
                val bitmap = decodeFullBitmap(file) ?: run {
                    Log.e(UPSCALER_TAG, "VERIFY: Failed to decode $filePath")
                    return@enqueueControlTask
                }
                try {
                    val w = bitmap.width
                    val h = bitmap.height
                    val srcPixels = IntArray(w * h)
                    bitmap.getPixels(srcPixels, 0, w, 0, 0, w, h)
                    fillMirrorPaddedTile(
                        srcPixels = srcPixels,
                        srcW = w,
                        srcH = h,
                        srcX0 = max(0, (w - UPSCALER_TILE_SIZE) / 2),
                        srcY0 = max(0, (h - UPSCALER_TILE_SIZE) / 2),
                        dst = tileInputScratch,
                    )

                    val outputsByAccel = linkedMapOf<String, FloatArray>()
                    for (accelName in listOf("cpu", "gpu")) {
                        val model = ensureModelLoaded(accelName)
                        if (model == null) {
                            Log.w(UPSCALER_TAG, "VERIFY [$accelName]: accelerator unavailable")
                            continue
                        }
                        val runs = if (accelName == "cpu") 3 else 5
                        val times = DoubleArray(runs)
                        var lastOut = FloatArray(0)
                        for (i in 0 until runs) {
                            val t0 = SystemClock.elapsedRealtimeNanos()
                            lastOut = model.infer(tileInputScratch)
                            times[i] = (SystemClock.elapsedRealtimeNanos() - t0) / 1_000_000.0
                        }
                        times.sort()
                        val medianMs = times[times.size / 2]
                        outputsByAccel[accelName] = lastOut.copyOf()
                        Log.i(
                            UPSCALER_TAG,
                            "VERIFY [${model.accelerator}] tile ${UPSCALER_TILE_SIZE}->${UPSCALER_OUT_TILE_SIZE}: " +
                                "median=${"%.1f".format(medianMs)}ms " +
                                "all=[${times.joinToString(",") { "%.1f".format(it) }}] " +
                                "len=${lastOut.size}"
                        )
                    }

                    val cpuOut = outputsByAccel["cpu"]
                    val gpuOut = outputsByAccel["gpu"]
                    if (cpuOut != null && gpuOut != null && cpuOut.size == gpuOut.size && cpuOut.isNotEmpty()) {
                        val (corr, maxDiff, meanDiff) = compareFloatArrays(cpuOut, gpuOut)
                        Log.i(
                            UPSCALER_TAG,
                            "VERIFY PARITY (CPU vs GPU): corr=${"%.6f".format(corr)} " +
                                "maxDiff=${"%.5f".format(maxDiff)} meanDiff=${"%.5f".format(meanDiff)}"
                        )
                    }

                    // Restore auto (GPU preferred) and benchmark full-page tiled upscale.
                    ensureModelLoaded("auto")
                    File(cacheDir, "verify_output_4x.$CACHE_IMAGE_EXT").delete()
                    File(cacheDir, "verify_output_4x.meta").delete()
                    val tFull0 = SystemClock.elapsedRealtimeNanos()
                    val fullResult = upscaleOnWorker(
                        UpscaleRequest(
                            cacheKey = "verify_output_4x",
                            filePath = filePath,
                            cropBorders = false,
                            cropThreshold = 20,
                            maxInputLongEdge = 4096,
                            force = true,
                            isHighPriority = true,
                            preferredAccelerator = "auto",
                            callbacks = mutableListOf(),
                        )
                    )
                    val fullWallMs = (SystemClock.elapsedRealtimeNanos() - tFull0) / 1_000_000.0
                    Log.i(
                        UPSCALER_TAG,
                        "VERIFY FULL PAGE (${w}x${h}): wall=${"%.1f".format(fullWallMs)}ms result=$fullResult"
                    )
                } finally {
                    bitmap.recycle()
                }
            } catch (t: Throwable) {
                Log.e(UPSCALER_TAG, "VERIFY error: ${t.message}", t)
            }
        }
    }

    fun close() {
        queueLock.withLock {
            if (closed) return
            closed = true
            while (highQueue.isNotEmpty()) {
                dispatchCallbacks(highQueue.removeFirst().callbacks, null)
            }
            while (lowQueue.isNotEmpty()) {
                dispatchCallbacks(lowQueue.removeFirst().callbacks, null)
            }
            pendingByKey.clear()
            extraTasks.clear()
            hasHighPending = false
            queueCondition.signalAll()
        }
    }

    private fun enqueueControlTask(task: () -> Unit) {
        queueLock.withLock {
            if (closed) return
            extraTasks.addLast(task)
            queueCondition.signal()
        }
    }

    private fun cleanupLegacyCaches() {
        runCatching {
            appContext.cacheDir.listFiles()?.forEach { f ->
                if (f.isDirectory && f.name.startsWith("ai_upscale_") && f.name != cacheDir.name) {
                    f.deleteRecursively()
                }
            }
            appContext.noBackupFilesDir.listFiles()?.forEach { f ->
                if (f.name.contains("manga_upscaler_") && f.name != "$UPSCALER_MODEL_VERSION-$UPSCALER_ASSET_NAME") {
                    f.delete()
                }
            }
            appContext.codeCacheDir.listFiles()?.forEach { f ->
                if (f.name.startsWith("manga_upscaler_") &&
                    f.name.endsWith(".xnnpack_cache") &&
                    !f.name.startsWith("$UPSCALER_ASSET_NAME-$UPSCALER_MODEL_VERSION")
                ) {
                    f.delete()
                }
            }
        }
    }

    private fun workerLoop() {
        cleanupLegacyCaches()
        try {
            while (true) {
                var controlTask: (() -> Unit)? = null
                var nextReq: UpscaleRequest? = null

                queueLock.withLock {
                    while (!closed && extraTasks.isEmpty() && highQueue.isEmpty() && lowQueue.isEmpty()) {
                        queueCondition.await()
                    }
                    if (closed) return
                    if (extraTasks.isNotEmpty()) {
                        controlTask = extraTasks.removeFirst()
                    } else if (highQueue.isNotEmpty()) {
                        nextReq = highQueue.removeFirst()
                        hasHighPending = highQueue.isNotEmpty()
                    } else if (lowQueue.isNotEmpty()) {
                        nextReq = lowQueue.removeFirst()
                    }
                }

                val task = controlTask
                if (task != null) {
                    runCatching { task.invoke() }
                        .onFailure { Log.w(UPSCALER_TAG, "Control task error: ${it.message}", it) }
                    continue
                }

                val req = nextReq ?: continue
                val result = try {
                    upscaleOnWorker(req)
                } catch (t: Throwable) {
                    Log.w(UPSCALER_TAG, "Local AI upscale error: ${t.message}", t)
                    null
                }

                // Collect any callbacks appended while this request was executing.
                val callbacksToNotify: List<(Map<String, Any?>?) -> Unit> = queueLock.withLock {
                    val entry = pendingByKey.remove(req.cacheKey)
                    entry?.callbacks?.toList() ?: req.callbacks.toList()
                }
                dispatchCallbacks(callbacksToNotify, result)
            }
        } catch (_: InterruptedException) {
            // Shutdown.
        } finally {
            activeModel?.close()
            activeModel = null
        }
    }

    private fun dispatchCallbacks(
        callbacks: List<(Map<String, Any?>?) -> Unit>,
        result: Map<String, Any?>?,
    ) {
        if (callbacks.isEmpty()) return
        mainHandler.post {
            for (cb in callbacks) {
                cb(result)
            }
        }
    }

    private fun ensureModelLoaded(preferredAccelerator: String): LocalUpscalerModel? {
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
                val created = LocalUpscalerModel(appContext, accel)
                val loadMs = (SystemClock.elapsedRealtimeNanos() - t0) / 1_000_000.0
                Log.i(
                    UPSCALER_TAG,
                    "Initialized LiteRT anime_6B 4x upscaler on $accel (including warm-up) in ${"%.1f".format(loadMs)} ms"
                )
                activeModel = created
                return created
            } catch (e: LiteRtException) {
                Log.w(UPSCALER_TAG, "LiteRT $accel init failed: ${e.message}")
            } catch (e: Exception) {
                Log.w(UPSCALER_TAG, "LiteRT $accel unavailable: ${e.message}")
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

    private fun readCachedPayload(cacheKey: String, sourceFile: File?): Map<String, Any?>? {
        val cachedFile = File(cacheDir, "$cacheKey.$CACHE_IMAGE_EXT")
        if (!cachedFile.isFile || cachedFile.length() == 0L) return null
        cachedFile.setLastModified(System.currentTimeMillis())

        val outBounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(cachedFile.path, outBounds)
        if (outBounds.outWidth <= 0 || outBounds.outHeight <= 0) return null

        var origW = 0
        var origH = 0
        val metaFile = File(cacheDir, "$cacheKey.meta")
        if (metaFile.isFile) {
            runCatching {
                val parts = metaFile.readText().trim().split('x')
                if (parts.size == 2) {
                    origW = parts[0].toInt()
                    origH = parts[1].toInt()
                }
            }
        }
        if ((origW <= 0 || origH <= 0) && sourceFile != null) {
            val inBounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.path, inBounds)
            origW = inBounds.outWidth
            origH = inBounds.outHeight
        }
        if (origW <= 0 || origH <= 0) {
            origW = outBounds.outWidth / 2
            origH = outBounds.outHeight / 2
        }
        val effectiveScale = outBounds.outWidth.toDouble() / origW.toDouble()
        return mapOf(
            "outputPath" to cachedFile.path,
            "skipped" to false,
            "cached" to true,
            "width" to origW,
            "height" to origH,
            "outputWidth" to outBounds.outWidth,
            "outputHeight" to outBounds.outHeight,
            "scale" to effectiveScale,
        )
    }

    private fun upscaleOnWorker(req: UpscaleRequest): Map<String, Any?>? {
        val tTotal0 = SystemClock.elapsedRealtimeNanos()
        val file = File(req.filePath)
        if (!file.isFile || file.length() == 0L) return null

        readCachedPayload(req.cacheKey, file)?.let { return it }

        val fullBitmap = decodeFullBitmap(file) ?: return null
        var workBitmap = fullBitmap
        try {
            if (req.cropBorders) {
                val contentRect = findPageContentRect(fullBitmap, threshold = req.cropThreshold)
                if (contentRect != null &&
                    (contentRect.width() < fullBitmap.width || contentRect.height() < fullBitmap.height)
                ) {
                    val cropped = Bitmap.createBitmap(
                        fullBitmap,
                        contentRect.left,
                        contentRect.top,
                        contentRect.width(),
                        contentRect.height(),
                    )
                    fullBitmap.recycle()
                    workBitmap = cropped
                }
            }

            val origW = workBitmap.width
            val origH = workBitmap.height
            if (origW < 32 || origH < 32) {
                return mapOf(
                    "outputPath" to null,
                    "skipped" to true,
                    "reason" to "too_small",
                    "width" to origW,
                    "height" to origH,
                )
            }

            // Skip already crisp very-high-resolution scans unless explicitly forced.
            if (!req.force &&
                (max(origW, origH) > req.maxInputLongEdge || min(origW, origH) > DEFAULT_MAX_INPUT_SHORT_EDGE)
            ) {
                return mapOf(
                    "outputPath" to null,
                    "skipped" to true,
                    "reason" to "already_high_res",
                    "width" to origW,
                    "height" to origH,
                )
            }

            // Adaptive input normalization: downscale soft >768px scans so smeared
            // strokes collapse to sharp 1–2px detail before 4x RRDBNet reconstruction.
            val longEdge = max(origW, origH)
            if (longEdge > TARGET_INPUT_LONG_EDGE) {
                val preScale = TARGET_INPUT_LONG_EDGE.toDouble() / longEdge.toDouble()
                val targetW = max(32, (origW * preScale).roundToInt())
                val targetH = max(32, (origH * preScale).roundToInt())
                val resized = Bitmap.createScaledBitmap(workBitmap, targetW, targetH, true)
                if (resized !== workBitmap) {
                    workBitmap.recycle()
                    workBitmap = resized
                }
            }

            val srcW = workBitmap.width
            val srcH = workBitmap.height
            val model = ensureModelLoaded(req.preferredAccelerator) ?: return null

            val srcPixels = IntArray(srcW * srcH)
            workBitmap.getPixels(srcPixels, 0, srcW, 0, 0, srcW, srcH)

            val outW = srcW * UPSCALER_SCALE
            val outH = srcH * UPSCALER_SCALE
            val outPixels = IntArray(outW * outH)

            val tilesX = (srcW + UPSCALER_TILE_STRIDE - 1) / UPSCALER_TILE_STRIDE
            val tilesY = (srcH + UPSCALER_TILE_STRIDE - 1) / UPSCALER_TILE_STRIDE
            var inferNanos = 0L
            var tilesRun = 0

            for (ty in 0 until tilesY) {
                val dstY0 = ty * UPSCALER_TILE_STRIDE
                val dstY1 = min(srcH, dstY0 + UPSCALER_TILE_STRIDE)
                val srcY0 = dstY0 - UPSCALER_TILE_OVERLAP
                val copyH = (dstY1 - dstY0) * UPSCALER_SCALE

                for (tx in 0 until tilesX) {
                    if (closed) return null
                    // Cooperatively yield background prefetch if a foreground visible page arrived.
                    if (!req.isHighPriority && hasHighPending) {
                        return null
                    }

                    val dstX0 = tx * UPSCALER_TILE_STRIDE
                    val dstX1 = min(srcW, dstX0 + UPSCALER_TILE_STRIDE)
                    val srcX0 = dstX0 - UPSCALER_TILE_OVERLAP
                    val copyW = (dstX1 - dstX0) * UPSCALER_SCALE

                    fillMirrorPaddedTile(
                        srcPixels = srcPixels,
                        srcW = srcW,
                        srcH = srcH,
                        srcX0 = srcX0,
                        srcY0 = srcY0,
                        dst = tileInputScratch,
                    )

                    val tTile0 = SystemClock.elapsedRealtimeNanos()
                    val tileOut = model.infer(tileInputScratch)
                    inferNanos += (SystemClock.elapsedRealtimeNanos() - tTile0)
                    tilesRun++

                    // Guard against corrupted/NaN FP16 GPU output; retry cleanly on CPU.
                    if (tileOut.size < UPSCALER_TILE_OUTPUT_ELEMENTS ||
                        tileOut[0].isNaN() || tileOut[0].isInfinite() ||
                        tileOut[tileOut.size / 2].isNaN()
                    ) {
                        if (model.accelerator == Accelerator.GPU && req.preferredAccelerator == "auto") {
                            Log.w(UPSCALER_TAG, "Detected NaN/Inf on GPU; falling back to CPU")
                            activeModel?.close()
                            activeModel = null
                            return upscaleOnWorker(req.copy(preferredAccelerator = "cpu"))
                        }
                        return null
                    }

                    // Stitch interior region [UPSCALER_OUT_OVERLAP ..) to eliminate tile seams.
                    val outStartX = dstX0 * UPSCALER_SCALE
                    val outStartY = dstY0 * UPSCALER_SCALE
                    for (oy in 0 until copyH) {
                        val tileRowBase = ((UPSCALER_OUT_OVERLAP + oy) * UPSCALER_OUT_TILE_SIZE + UPSCALER_OUT_OVERLAP) * 3
                        val dstRowBase = (outStartY + oy) * outW + outStartX
                        var fIdx = tileRowBase
                        for (ox in 0 until copyW) {
                            val r = (tileOut[fIdx++] * 255f + 0.5f).toInt().coerceIn(0, 255)
                            val g = (tileOut[fIdx++] * 255f + 0.5f).toInt().coerceIn(0, 255)
                            val b = (tileOut[fIdx++] * 255f + 0.5f).toInt().coerceIn(0, 255)
                            outPixels[dstRowBase + ox] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
                        }
                    }
                }
            }

            val cachedFile = File(cacheDir, "${req.cacheKey}.$CACHE_IMAGE_EXT")
            val metaFile = File(cacheDir, "${req.cacheKey}.meta")
            val tEnc0 = SystemClock.elapsedRealtimeNanos()
            val outBitmap = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
            try {
                outBitmap.setPixels(outPixels, 0, outW, 0, 0, outW, outH)
                runCatching { metaFile.writeText("${origW}x${origH}") }
                writeAtomicCompressed(outBitmap, cachedFile)
            } finally {
                outBitmap.recycle()
            }
            val encodeMs = (SystemClock.elapsedRealtimeNanos() - tEnc0) / 1_000_000.0
            val inferMs = inferNanos / 1_000_000.0
            val totalMs = (SystemClock.elapsedRealtimeNanos() - tTotal0) / 1_000_000.0
            val effectiveScale = outW.toDouble() / origW.toDouble()

            Log.i(
                UPSCALER_TAG,
                "AI anime_6B upscaled ${origW}x${origH} (work ${srcW}x${srcH}) -> ${outW}x${outH} " +
                    "(net ${"%.2f".format(effectiveScale)}x, $tilesRun tiles) " +
                    "on ${model.accelerator} in ${"%.0f".format(totalMs)}ms " +
                    "(infer=${"%.0f".format(inferMs)}ms, enc=${"%.0f".format(encodeMs)}ms, " +
                    "size=${cachedFile.length() / 1024}KB)"
            )

            if (++cachePruneCounter >= 12) {
                cachePruneCounter = 0
                pruneCacheIfNeeded()
            }

            return mapOf(
                "outputPath" to cachedFile.path,
                "skipped" to false,
                "cached" to false,
                "width" to origW,
                "height" to origH,
                "outputWidth" to outW,
                "outputHeight" to outH,
                "scale" to effectiveScale,
                "accelerator" to model.accelerator.name,
                "tiles" to tilesRun,
                "inferenceMs" to inferMs,
                "encodeMs" to encodeMs,
                "totalMs" to totalMs,
            )
        } finally {
            if (!workBitmap.isRecycled) {
                workBitmap.recycle()
            }
        }
    }

    private fun decodeFullBitmap(file: File): Bitmap? {
        if (looksLikeAvifFile(file)) {
            val avif = decodeAvifFile(file, maxPixels = 16_000_000L, maxDim = 2400, threads = 2)
            if (avif != null) return avif
        }
        val opts = BitmapFactory.Options().apply {
            inPreferredConfig = Bitmap.Config.ARGB_8888
            inScaled = false
        }
        val decoded = BitmapFactory.decodeFile(file.path, opts) ?: return null
        if (decoded.config == Bitmap.Config.ARGB_8888) return decoded
        val copy = decoded.copy(Bitmap.Config.ARGB_8888, false)
        decoded.recycle()
        return copy
    }

    private fun fillMirrorPaddedTile(
        srcPixels: IntArray,
        srcW: Int,
        srcH: Int,
        srcX0: Int,
        srcY0: Int,
        dst: FloatArray,
    ) {
        val inv255 = 1f / 255f
        val maxX = srcW - 1
        val maxY = srcH - 1
        var outIdx = 0
        for (iy in 0 until UPSCALER_TILE_SIZE) {
            val sy = reflectCoord(srcY0 + iy, maxY)
            val rowOffset = sy * srcW
            for (ix in 0 until UPSCALER_TILE_SIZE) {
                val sx = reflectCoord(srcX0 + ix, maxX)
                val p = srcPixels[rowOffset + sx]
                dst[outIdx++] = ((p shr 16) and 0xFF) * inv255
                dst[outIdx++] = ((p shr 8) and 0xFF) * inv255
                dst[outIdx++] = (p and 0xFF) * inv255
            }
        }
    }

    private fun reflectCoord(v: Int, maxVal: Int): Int {
        if (maxVal <= 0) return 0
        var x = v
        if (x < 0) x = -x
        if (x > maxVal) {
            x = maxVal - (x - maxVal)
            if (x < 0) x = 0
        }
        return x
    }

    private fun writeAtomicCompressed(bitmap: Bitmap, target: File) {
        val tmp = File("${target.path}.tmp")
        try {
            FileOutputStream(tmp).use { fos ->
                // JPEG Q95 is ~15-20x faster than WebP lossy on mobile CPUs (~35ms vs ~700ms)
                // while preserving crisp B&W manga line art and speech-bubble text.
                check(bitmap.compress(Bitmap.CompressFormat.JPEG, 95, fos)) {
                    "Failed to encode upscaled bitmap"
                }
            }
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = true)
                tmp.delete()
            }
        } catch (e: Exception) {
            tmp.delete()
            throw e
        }
    }

    private fun buildCacheKey(file: File, cropBorders: Boolean, cropThreshold: Int): String {
        val raw = "${file.absolutePath}|${file.length()}|${file.lastModified()}|$cropBorders|$cropThreshold|$UPSCALER_MODEL_VERSION"
        val digest = MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.UTF_8))
        val sb = StringBuilder(32)
        for (i in 0 until 16) {
            val b = digest[i].toInt() and 0xFF
            sb.append("0123456789abcdef"[b ushr 4])
            sb.append("0123456789abcdef"[b and 0x0F])
        }
        return sb.toString()
    }

    private fun pruneCacheIfNeeded() {
        val files = cacheDir.listFiles() ?: return
        var total = 0L
        for (f in files) {
            if (f.name.endsWith(".tmp")) {
                f.delete()
            } else {
                total += f.length()
            }
        }
        if (total <= MAX_CACHE_BYTES) return
        val sorted = files.filter { it.isFile && !it.name.endsWith(".tmp") && !it.name.endsWith(".meta") }
            .sortedBy { it.lastModified() }
        val targetBytes = (MAX_CACHE_BYTES * 3) / 4
        for (f in sorted) {
            if (total <= targetBytes) break
            val len = f.length()
            if (f.delete()) {
                total -= len
                File(cacheDir, "${f.nameWithoutExtension}.meta").delete()
            }
        }
    }

    private fun compareFloatArrays(a: FloatArray, b: FloatArray): Triple<Double, Double, Double> {
        var sumA = 0.0
        var sumB = 0.0
        var maxDiff = 0.0
        var sumDiff = 0.0
        val n = a.size
        for (i in 0 until n) {
            val va = a[i].toDouble()
            val vb = b[i].toDouble()
            sumA += va
            sumB += vb
            val d = abs(va - vb)
            if (d > maxDiff) maxDiff = d
            sumDiff += d
        }
        val meanA = sumA / n
        val meanB = sumB / n
        var cov = 0.0
        var varA = 0.0
        var varB = 0.0
        for (i in 0 until n) {
            val da = a[i].toDouble() - meanA
            val db = b[i].toDouble() - meanB
            cov += da * db
            varA += da * da
            varB += db * db
        }
        val denom = sqrt(varA * varB)
        val corr = if (denom > 1e-12) cov / denom else 1.0
        return Triple(corr, maxDiff, sumDiff / n)
    }
}
