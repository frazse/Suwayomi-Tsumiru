package io.github.aaronbamblett.tsumiru

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterView
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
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

class MainActivity: FlutterAndroidVolumeKeydownActivity() {
    private val stripExecutor = Executors.newSingleThreadExecutor()
    private val stripDecoders = mutableMapOf<String, Pair<BitmapRegionDecoder, MutableSet<String>>>()
    // Pure in-process libdav1d AVIF -> JPEG transcoding (zero MediaCodec/HeifDecoder IPC).
    private val backgroundExecutor = Executors.newFixedThreadPool(2)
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
                    "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                    "transcodeFileToJpeg" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("INVALID_ARGS", "Path cannot be null", null)
                            return@setMethodCallHandler
                        }

                        val sourceFile = File(path)
                        if (!sourceFile.exists()) {
                            result.error("FILE_NOT_FOUND", "File does not exist: $path", null)
                            return@setMethodCallHandler
                        }

                        backgroundExecutor.execute {
                            val tempFile = File(sourceFile.parentFile, "${sourceFile.name}.tmp")
                            var decoded: Bitmap? = null
                            var flattened: Bitmap? = null
                            var success = false
                            try {
                                val bitmap = decodeAvifFile(
                                    sourceFile = sourceFile,
                                    maxPixels = MAX_TRANSCODE_PIXELS,
                                    threads = 2,
                                ) ?: decodeAvifWithImageDecoderFallback(
                                    sourceFile = sourceFile,
                                    maxPixels = MAX_TRANSCODE_PIXELS,
                                )
                                if (bitmap != null) {
                                    decoded = bitmap

                                    // JPEG has no alpha, so transparent pixels would turn black
                                    val opaque = if (bitmap.hasAlpha()) {
                                        flattenOnWhite(bitmap).also { flattened = it }
                                    } else {
                                        bitmap
                                    }

                                    FileOutputStream(tempFile).use { out ->
                                        opaque.compress(Bitmap.CompressFormat.JPEG, 92, out)
                                    }
                                    success = tempFile.length() > 0L && tempFile.renameTo(sourceFile)
                                } else {
                                    Log.w(AVIF_LOG_TAG, "libdav1d failed to decode AVIF: ${sourceFile.name}")
                                }
                            } catch (e: Throwable) {
                                Log.w(AVIF_LOG_TAG, "AVIF transcode error for ${sourceFile.name}: ${e.message}")
                                success = false
                            } finally {
                                decoded?.recycle()
                                flattened?.recycle()
                                if (tempFile.exists()) {
                                    tempFile.delete()
                                }
                                runOnUiThread { result.success(success) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/page_strips")
            .setMethodCallHandler { call, result ->
                if (call.method != "decodeStrip" && call.method != "release") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val owner = call.argument<String>("owner")
                if (path == null || owner == null) {
                    result.error("INVALID_ARGS", "Path and owner are required", null)
                    return@setMethodCallHandler
                }
                stripExecutor.execute {
                    try {
                        if (call.method == "release") {
                            stripDecoders[path]?.let { entry ->
                                entry.second.remove(owner)
                                if (entry.second.isEmpty()) {
                                    entry.first.recycle()
                                    stripDecoders.remove(path)
                                }
                            }
                            runOnUiThread { result.success(null) }
                        } else {
                            val top = call.argument<Int>("top") ?: -1
                            val height = call.argument<Int>("height") ?: 0
                            val entry = stripDecoders.getOrPut(path) {
                                Pair(
                                    requireNotNull(BitmapRegionDecoder.newInstance(path, false)),
                                    mutableSetOf()
                                )
                            }
                            entry.second.add(owner)
                            val decoder = entry.first
                            // Strip height is decided in Dart (texture limit, or
                            // two screens when Split tall images is on); only the
                            // bounds are checked here.
                            require(top >= 0 && height > 0 &&
                                top.toLong() + height <= decoder.height)
                            val options = BitmapFactory.Options().apply {
                                inPreferredConfig = Bitmap.Config.ARGB_8888
                                inScaled = false
                            }
                            val bitmap = requireNotNull(decoder.decodeRegion(
                                Rect(0, top, decoder.width, top + height), options
                            ))
                            val payload = try {
                                val pixels = IntArray(bitmap.width * bitmap.height)
                                bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
                                val rgba = ByteArray(pixels.size * 4)
                                for (i in pixels.indices) {
                                    val pixel = pixels[i]
                                    val offset = i * 4
                                    rgba[offset] = (pixel shr 16).toByte()
                                    rgba[offset + 1] = (pixel shr 8).toByte()
                                    rgba[offset + 2] = pixel.toByte()
                                    rgba[offset + 3] = (pixel ushr 24).toByte()
                                }
                                mapOf("rgba" to rgba, "width" to bitmap.width, "height" to bitmap.height)
                            } finally {
                                bitmap.recycle()
                            }
                            runOnUiThread { result.success(payload) }
                        }
                    } catch (e: Exception) {
                        stripDecoders.remove(path)?.first?.recycle()
                        runOnUiThread { result.error("STRIP_FAILED", e.message, null) }
                    }
                }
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
        // Copy a reader page image to the system clipboard (Komikku parity —
        // ClipData.newUri on a FileProvider content:// URI, no re-encode).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tsumiru/clipboard")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "copyImage" -> {
                        try {
                            val path = call.argument<String>("path")!!
                            val uri = FileProvider.getUriForFile(
                                this, "$packageName.fileprovider", File(path)
                            )
                            val clip = ClipData.newUri(contentResolver, "image", uri)
                            val cm = getSystemService(Context.CLIPBOARD_SERVICE)
                                as ClipboardManager
                            cm.setPrimaryClip(clip)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("COPY_FAILED", e.message, null)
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

    override fun onDestroy() {
        gamepadBridge.reset()
        gamepadBridge.detachChannel()
        localPanelDetector?.close()
        localPanelDetector = null
        localPageUpscaler?.close()
        localPageUpscaler = null
        dualScreenManager?.onDestroy()
        dualScreenManager = null
        stripExecutor.execute {
            stripDecoders.values.forEach { it.first.recycle() }
            stripDecoders.clear()
        }
        stripExecutor.shutdown()
        super.onDestroy()
    }

    private fun flattenOnWhite(bitmap: Bitmap): Bitmap {
        val flat = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(flat)
        canvas.drawColor(Color.WHITE)
        canvas.drawBitmap(bitmap, 0f, 0f, null)
        return flat
    }
}
