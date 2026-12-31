package io.github.aaronbamblett.tsumiru

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.PorterDuff
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.os.Environment
import android.os.StatFs
import android.os.storage.StorageManager
import android.view.WindowManager
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterView
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import android.graphics.ImageDecoder
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.aomedia.avif.android.AvifDecoder
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sqrt

import dev.darttools.flutter_android_volume_keydown.FlutterAndroidVolumeKeydownActivity;

private const val MAX_TRANSCODE_PIXELS = 16_000_000L
private const val MAX_AVIF_FILE_BYTES = 50 * 1024 * 1024
private const val AVIF_LOG_TAG = "TsumiruAvif"

/**
 * Decodes an AVIF file in-process via libavif + libdav1d.
 * Handles AV1 High profile (yuv444p), 10/12-bit, and alpha without touching
 * Android's MediaMetadataRetriever / HeifDecoderImpl / MediaCodec pipeline.
 */
internal fun decodeAvifFile(
    sourceFile: File,
    maxPixels: Long = MAX_TRANSCODE_PIXELS,
    maxDim: Int = 0,
    threads: Int = 2,
): Bitmap? {
    val length = sourceFile.length()
    if (length <= 12L || length > MAX_AVIF_FILE_BYTES) return null
    val size = length.toInt()
    val buffer = ByteBuffer.allocateDirect(size)
    FileInputStream(sourceFile).use { fis ->
        val channel = fis.channel
        while (buffer.hasRemaining()) {
            val read = channel.read(buffer)
            if (read <= 0) break
        }
    }
    val actualSize = buffer.position()
    if (actualSize <= 12) return null
    buffer.rewind()
    if (!AvifDecoder.isAvifImage(buffer)) return null

    buffer.rewind()
    val info = AvifDecoder.Info()
    if (!AvifDecoder.getInfo(buffer, actualSize, info)) return null
    if (info.width <= 0 || info.height <= 0) return null

    var targetWidth = info.width
    var targetHeight = info.height
    val pixels = targetWidth.toLong() * targetHeight.toLong()
    if (maxPixels > 0L && pixels > maxPixels) {
        val scale = sqrt(maxPixels.toDouble() / pixels.toDouble())
        targetWidth = max(1, (targetWidth * scale).roundToInt())
        targetHeight = max(1, (targetHeight * scale).roundToInt())
    }
    if (maxDim > 0 && max(targetWidth, targetHeight) > maxDim) {
        val scale = maxDim.toDouble() / max(targetWidth, targetHeight).toDouble()
        targetWidth = max(1, (targetWidth * scale).roundToInt())
        targetHeight = max(1, (targetHeight * scale).roundToInt())
    }

    buffer.rewind()
    val bitmap = Bitmap.createBitmap(targetWidth, targetHeight, Bitmap.Config.ARGB_8888)
    val ok = AvifDecoder.decode(buffer, actualSize, bitmap, threads)
    if (!ok) {
        bitmap.recycle()
        return null
    }
    return bitmap
}

private fun decodeAvifWithImageDecoderFallback(
    sourceFile: File,
    maxPixels: Long,
): Bitmap? {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
    return try {
        val source = ImageDecoder.createSource(sourceFile)
        ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val w = info.size.width
            val h = info.size.height
            val pixels = w.toLong() * h.toLong()
            if (maxPixels > 0L && pixels > maxPixels) {
                val scale = sqrt(maxPixels.toDouble() / pixels.toDouble())
                decoder.setTargetSize(
                    max(1, (w * scale).roundToInt()),
                    max(1, (h * scale).roundToInt()),
                )
            }
        }
    } catch (e: Throwable) {
        Log.w(AVIF_LOG_TAG, "ImageDecoder fallback failed for ${sourceFile.name}: ${e.message}")
        null
    }
}

private const val JPEG_MAX_SIDE = 65_500

class MainActivity: FlutterAndroidVolumeKeydownActivity() {
    private val backgroundExecutor = Executors.newFixedThreadPool(3)
    private var pageStripDecoder: PageStripDecoder? = null
    private var dualScreenManager: DualScreenManager? = null
    private var localPanelDetector: LocalPanelDetectorManager? = null
    private var localPageUpscaler: LocalPageUpscalerManager? = null
    private val gamepadBridge = GamepadInputBridge { keyEvent ->
        dispatchSyntheticGamepadKey(keyEvent)
    }

    private var statusBarRequestId = 0
    private var pendingStatusBarHidden: Boolean? = null

    private fun applyStatusBarHidden(hidden: Boolean, requestId: Int) {
        fun apply() {
            val controller = WindowCompat.getInsetsController(window, window.decorView)
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                // Flutter's edge-to-edge mode is a no-op before Android 10.
                WindowCompat.setDecorFitsSystemWindows(window, false)
                controller.show(WindowInsetsCompat.Type.navigationBars())
            }
            if (hidden) {
                controller.systemBarsBehavior =
                    WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                controller.hide(WindowInsetsCompat.Type.statusBars())
            } else {
                controller.show(WindowInsetsCompat.Type.statusBars())
            }
        }
        apply()
        // Re-apply after the pending layout pass so API 30+ ViewRootImpl
        // legacy flag reconciliation from SystemUiMode.edgeToEdge cannot
        // undo an explicit status-bar hide.
        window.decorView.post {
            if (requestId == statusBarRequestId && !isDestroyed && !isFinishing) {
                apply()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        run {
            window.statusBarColor = Color.TRANSPARENT
            window.navigationBarColor = Color.TRANSPARENT
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        disableDefaultFocusHighlight(window.decorView)
    }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        disableDefaultFocusHighlight(window.decorView)
        ensureFlutterViewFocus()
        window.decorView.post { ensureFlutterViewFocus() }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            ensureFlutterViewFocus()
            val pending = pendingStatusBarHidden ?: return
            pendingStatusBarHidden = null
            applyStatusBarHidden(pending, statusBarRequestId)
        }
    }

    private fun findFlutterView(root: View = window.decorView): FlutterView? {
        if (root is FlutterView) return root
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                val found = findFlutterView(root.getChildAt(i))
                if (found != null) return found
            }
        }
        return null
    }

    private fun ensureFlutterViewFocus(): FlutterView? {
        val flutterView = findFlutterView() ?: return null
        if (!flutterView.isFocusable) {
            flutterView.isFocusable = true
        }
        if (!flutterView.isFocusableInTouchMode) {
            flutterView.isFocusableInTouchMode = true
        }
        if (!flutterView.hasFocus()) {
            flutterView.requestFocus()
        }
        return flutterView
    }

    private fun dispatchSyntheticGamepadKey(keyEvent: KeyEvent) {
        val flutterView = ensureFlutterViewFocus()
        if (currentFocus != null) {
            super.dispatchKeyEvent(keyEvent)
        } else if (flutterView != null) {
            flutterView.dispatchKeyEvent(keyEvent)
        } else {
            super.dispatchKeyEvent(keyEvent)
        }
    }

    private fun isGamepadOrDpadEvent(event: KeyEvent): Boolean {
        val source = event.source
        if ((source and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
            (source and InputDevice.SOURCE_DPAD) == InputDevice.SOURCE_DPAD ||
            (source and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK
        ) {
            return true
        }
        return KeyEvent.isGamepadButton(event.keyCode) || when (event.keyCode) {
            KeyEvent.KEYCODE_DPAD_UP,
            KeyEvent.KEYCODE_DPAD_DOWN,
            KeyEvent.KEYCODE_DPAD_LEFT,
            KeyEvent.KEYCODE_DPAD_RIGHT,
            KeyEvent.KEYCODE_DPAD_CENTER -> true
            else -> false
        }
    }

    private fun disableDefaultFocusHighlight(view: View) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            view.defaultFocusHighlightEnabled = false
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                disableDefaultFocusHighlight(view.getChildAt(i))
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AppUpdateChannel.register(this, flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/image_transcoder")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "transcodeAvif" -> {
                        val src = call.argument<String>("src")
                        val dst = call.argument<String>("dst")
                        val maxPixels = call.argument<Int>("maxPixels")
                        if (src == null || dst == null || maxPixels == null || maxPixels <= 0) {
                            result.error("INVALID_ARGS", "src, dst and a positive maxPixels are required", null)
                            return@setMethodCallHandler
                        }
                        backgroundExecutor.execute {
                            val success = transcodeAvif(File(src), File(dst), maxPixels)
                            runOnUiThread { result.success(success) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        pageStripDecoder = PageStripDecoder(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/page_strips")
            .setMethodCallHandler { call, result ->
                handleStripFileCall(call, result)
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/display_cutout")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setDrawUnderCutout" -> {
                        val enable = call.argument<Boolean>("enable") ?: false
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            runOnUiThread {
                                val attrs = window.attributes
                                attrs.layoutInDisplayCutoutMode = if (enable) {
                                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                                } else {
                                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT
                                }
                                window.attributes = attrs
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/system_ui")
            .setMethodCallHandler { call, result ->
                if (call.method != "setStatusBarHidden") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }

                val hidden = call.argument<Any>("hidden") as? Boolean
                if (hidden == null) {
                    result.error("INVALID_ARGS", "Hidden must be a Boolean", null)
                    return@setMethodCallHandler
                }

                runOnUiThread {
                    val requestId = ++statusBarRequestId
                    pendingStatusBarHidden = if (hasWindowFocus()) null else hidden
                    applyStatusBarHidden(hidden, requestId)
                    result.success(null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/eink")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "deviceInfo" -> result.success(mapOf(
                        "brand" to Build.BRAND,
                        "manufacturer" to Build.MANUFACTURER,
                        "model" to Build.MODEL,
                        "device" to Build.DEVICE,
                        "product" to Build.PRODUCT,
                        "hardware" to Build.HARDWARE,
                        "eink" to isKnownEinkDevice().toString(),
                        "refresh" to if (EinkRefresh.isAvailable(this)) {
                            einkRefreshSpec().kind.wireName
                        } else {
                            EinkRefreshKind.NONE.wireName
                        }
                    ))
                    "fullRefresh" -> EinkRefresh.fullRefresh(this) { ok ->
                        result.success(ok)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/storage")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listVolumes" -> {
                        backgroundExecutor.execute {
                            val volumes = listStorageVolumes()
                            runOnUiThread { result.success(volumes) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // Copy a reader page image to the system clipboard (Komikku parity —
        // ClipData.newUri on a FileProvider content:// URI, no re-encode).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/clipboard")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "copyImage" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("COPY_FAILED", "Path is required", null)
                            return@setMethodCallHandler
                        }
                        backgroundExecutor.execute {
                            try {
                                val source = File(path)
                                val canonical = source.canonicalPath
                                val underInternal =
                                    canonical.startsWith("${filesDir.canonicalPath}${File.separator}") ||
                                        canonical.startsWith("${cacheDir.canonicalPath}${File.separator}")
                                val target = if (underInternal) {
                                    source
                                } else {
                                    val shareDir = File(cacheDir, "clipboard_share")
                                    if (shareDir.exists()) {
                                        shareDir.listFiles()?.forEach { it.delete() }
                                    } else {
                                        shareDir.mkdirs()
                                    }
                                    val staged = File(shareDir, source.name)
                                    source.copyTo(staged, overwrite = true)
                                    staged
                                }
                                val uri = FileProvider.getUriForFile(
                                    this, "$packageName.fileprovider", target
                                )
                                runOnUiThread {
                                    try {
                                        val clip = ClipData.newUri(contentResolver, "image", uri)
                                        val cm = getSystemService(Context.CLIPBOARD_SERVICE)
                                            as ClipboardManager
                                        cm.setPrimaryClip(clip)
                                        result.success(true)
                                    } catch (e: Exception) {
                                        result.error("COPY_FAILED", e.message, null)
                                    }
                                }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("COPY_FAILED", e.message, null) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        val dualChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/dual_screen")
        dualScreenManager?.onDestroy()
        dualScreenManager = DualScreenManager(this, dualChannel).also {
            dualChannel.setMethodCallHandler(it)
        }

        localPanelDetector?.close()
        val detector = LocalPanelDetectorManager(this)
        localPanelDetector = detector
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/local_panel_detector")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "detectPanels" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val rightToLeft = call.argument<Boolean>("rightToLeft") ?: true
                        val cropBorders = call.argument<Boolean>("cropBorders") ?: false
                        val preferredAccelerator =
                            call.argument<String>("preferredAccelerator") ?: "auto"
                        detector.detectPanels(
                            filePath = path,
                            rightToLeft = rightToLeft,
                            cropBorders = cropBorders,
                            preferredAccelerator = preferredAccelerator,
                        ) { payload ->
                            result.success(payload)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        localPageUpscaler?.close()
        val upscaler = LocalPageUpscalerManager(this)
        localPageUpscaler = upscaler
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/local_page_upscaler")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "upscalePage" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val cropBorders = call.argument<Boolean>("cropBorders") ?: false
                        val cropThreshold = call.argument<Int>("cropThreshold") ?: 20
                        val maxInputLongEdge = call.argument<Int>("maxInputLongEdge") ?: 2200
                        val force = call.argument<Boolean>("force") ?: false
                        val priority = call.argument<String>("priority") ?: "high"
                        val preferredAccelerator =
                            call.argument<String>("preferredAccelerator") ?: "auto"
                        upscaler.upscalePage(
                            filePath = path,
                            cropBorders = cropBorders,
                            cropThreshold = cropThreshold,
                            maxInputLongEdge = maxInputLongEdge,
                            force = force,
                            highPriority = priority != "low",
                            preferredAccelerator = preferredAccelerator,
                        ) { payload ->
                            result.success(payload)
                        }
                    }
                    "clearCache" -> {
                        upscaler.clearCache { ok -> result.success(ok) }
                    }
                    else -> result.notImplemented()
                }
            }

        gamepadBridge.attachChannel(
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/gamepad"),
        )
        maybeTriggerLocalAiSelfCheck(intent)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (gamepadBridge.onHardwareKeyEvent(event)) {
            return true
        }
        if (!gamepadBridge.isDispatchingSynthetic() && isGamepadOrDpadEvent(event)) {
            val flutterView = ensureFlutterViewFocus()
            if (currentFocus == null && flutterView != null && flutterView.dispatchKeyEvent(event)) {
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(ev: MotionEvent): Boolean {
        if (gamepadBridge.onGenericMotionEvent(ev)) {
            return true
        }
        return super.dispatchGenericMotionEvent(ev)
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        maybeTriggerLocalAiSelfCheck(intent)
    }

    private fun maybeTriggerLocalAiSelfCheck(launchIntent: android.content.Intent?) {
        if (!packageName.endsWith(".dev")) return
        val testPath = launchIntent?.getStringExtra("verify_local_panel_image")
        if (testPath != null) {
            launchIntent.removeExtra("verify_local_panel_image")
            localPanelDetector?.runVerificationSelfCheck(testPath)
        }
        val upscalePath = launchIntent?.getStringExtra("verify_local_upscaler_image")
        if (upscalePath != null) {
            launchIntent.removeExtra("verify_local_upscaler_image")
            localPageUpscaler?.runVerificationSelfCheck(upscalePath)
        }
    }

    override fun onResume() {
        super.onResume()
        disableDefaultFocusHighlight(window.decorView)
        ensureFlutterViewFocus()
        window.decorView.post { ensureFlutterViewFocus() }
        dualScreenManager?.onActivityResume()
    }

    override fun onPause() {
        gamepadBridge.reset()
        dualScreenManager?.onActivityPause()
        super.onPause()
    }

    override fun onStop() {
        dualScreenManager?.onActivityStop()
        super.onStop()
    }

    private fun handleStripFileCall(
        call: io.flutter.plugin.common.MethodCall,
        result: MethodChannel.Result,
    ) {
        val decoder = pageStripDecoder
        if (decoder == null) {
            result.error(STRIP_ERROR_IO, "Decoder is gone", null)
            return
        }
        when (call.method) {
            "probe" -> {
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("INVALID_ARGS", "Path is required", null)
                    return
                }
                decoder.probe(path) { probe ->
                    probe.fold(
                        { result.success(it) },
                        { result.error((it as? PageStripError)?.code ?: "DECODE_FAILED", it.message, null) },
                    )
                }
            }
            "decodeStripFile" -> {
                val path = call.argument<String>("path")
                val outPath = call.argument<String>("outPath")
                val top = call.argument<Int>("top")
                val height = call.argument<Int>("height")
                if (path == null || outPath == null || top == null || height == null) {
                    result.error("INVALID_ARGS", "path, outPath, top and height are required", null)
                    return
                }
                decoder.decodeStripFile(path, outPath, top, height) { strip ->
                    strip.fold(
                        { result.success(it) },
                        { result.error((it as? PageStripError)?.code ?: "DECODE_FAILED", it.message, null) },
                    )
                }
            }
            "clearMemoryCache" -> {
                decoder.clearMemoryCache { result.success(null) }
            }
            "isLowRam" -> result.success(decoder.isLowRam())
            "keepsPassedStrips" -> result.success(decoder.keepsPassedStrips())
            else -> result.notImplemented()
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        pageStripDecoder?.onTrimMemory(level)
    }

    override fun onDestroy() {
        gamepadBridge.reset()
        gamepadBridge.detachChannel()
        localPanelDetector?.close()
        localPanelDetector = null
        localPageUpscaler?.close()
        localPageUpscaler = null
        dualScreenManager?.onDestroy()
        dualScreenManager = null
        pageStripDecoder?.destroy()
        pageStripDecoder = null
        super.onDestroy()
    }

    private fun listStorageVolumes(): List<Map<String, Any>> {
        val volumes = mutableListOf<Map<String, Any>>()
        val internalOffline = File(filesDir, "offline")
        val internalStats = try {
            StatFs(filesDir.path)
        } catch (_: Throwable) {
            null
        }
        volumes.add(
            mapOf(
                "id" to "internal",
                "isExternal" to false,
                "label" to "Internal storage",
                "path" to internalOffline.absolutePath,
                "freeBytes" to (internalStats?.availableBytes ?: 0L),
                "totalBytes" to (internalStats?.totalBytes ?: 0L),
            )
        )
        val storageManager =
            getSystemService(Context.STORAGE_SERVICE) as? StorageManager ?: return volumes
        val externalDirs = ContextCompat.getExternalFilesDirs(this, null)
        for (i in 1 until externalDirs.size) {
            val dir = externalDirs[i] ?: continue
            if (Environment.getExternalStorageState(dir) != Environment.MEDIA_MOUNTED) {
                continue
            }
            val volume = try {
                storageManager.getStorageVolume(dir)
            } catch (_: Throwable) {
                null
            } ?: continue
            if (!volume.isRemovable || volume.isPrimary || volume.isEmulated) {
                continue
            }
            if (!isWritableStorageDir(dir)) continue
            val stats = try {
                StatFs(dir.path)
            } catch (_: Throwable) {
                null
            }
            volumes.add(
                mapOf(
                    "id" to (volume.uuid ?: dir.absolutePath),
                    "isExternal" to true,
                    "label" to volume.getDescription(this),
                    "path" to File(dir, "offline").absolutePath,
                    "freeBytes" to (stats?.availableBytes ?: 0L),
                    "totalBytes" to (stats?.totalBytes ?: 0L),
                )
            )
        }
        return volumes
    }

    private fun isWritableStorageDir(dir: File): Boolean {
        return try {
            if (!dir.exists() && !dir.mkdirs()) return false
            val probe = File(dir, ".tsumiru-write-probe")
            probe.writeText("ok")
            probe.delete()
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun transcodeAvif(src: File, dst: File, maxPixels: Int): Boolean {
        val temp = try {
            File.createTempFile("transcode", ".tmp", dst.absoluteFile.parentFile)
        } catch (e: Throwable) {
            return false
        }
        var decoded: Bitmap? = null
        return try {
            val bitmap = src.inputStream().use { input ->
                ca.mpreg.imagedecoder.ImageDecoder.open(input).use { decoder ->
                    val pixels = decoder.width.toLong() * decoder.height
                    val longestSide = maxOf(decoder.width, decoder.height)
                    var sampleSize = 1
                    while (pixels > maxPixels.toLong() * sampleSize * sampleSize ||
                        longestSide > JPEG_MAX_SIDE * sampleSize
                    ) {
                        sampleSize *= 2
                    }
                    decoder.decodeToBitmap(Rect(0, 0, decoder.width, decoder.height), sampleSize)
                }
            }
            decoded = bitmap

            // JPEG has no alpha, so transparent pixels would turn black
            Canvas(bitmap).drawColor(Color.WHITE, PorterDuff.Mode.DST_OVER)
            val compressed = FileOutputStream(temp).use { out ->
                bitmap.compress(Bitmap.CompressFormat.JPEG, 95, out)
            }
            compressed && temp.length() > 0L && temp.renameTo(dst)
        } catch (e: Throwable) {
            false
        } finally {
            decoded?.recycle()
            temp.delete()
        }
    }
}
