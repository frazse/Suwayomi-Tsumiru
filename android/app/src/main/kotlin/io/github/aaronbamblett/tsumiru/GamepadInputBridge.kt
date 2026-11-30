package io.github.aaronbamblett.tsumiru

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.max

/**
 * Bridges Android gamepad/joystick MotionEvents (which Flutter's Android
 * embedding ignores) into clean Flutter-compatible navigation events:
 *
 * - D-Pad HAT (`AXIS_HAT_X/Y`) and Left Analog Stick (`AXIS_X/Y`) -> synthetic
 *   `KEYCODE_DPAD_*` events with smooth console-style auto-repeat.
 * - Analog L2/R2 triggers (`AXIS_LTRIGGER`/`AXIS_BRAKE`, `AXIS_RTRIGGER`/`AXIS_GAS`)
 *   -> synthetic `KEYCODE_BUTTON_L2` / `KEYCODE_BUTTON_R2` events.
 * - Right Analog Stick (`AXIS_Z`/`AXIS_RZ`, fallback `AXIS_RX`/`AXIS_RY`) ->
 *   smooth 60fps scroll deltas over `tsumiru/gamepad` MethodChannel.
 */
class GamepadInputBridge(
    private val dispatchSyntheticKey: (KeyEvent) -> Unit,
) {
    companion object {
        private const val STICK_ACTIVATE = 0.50f
        private const val STICK_RELEASE = 0.30f
        private const val HAT_THRESHOLD = 0.50f
        private const val TRIGGER_ACTIVATE = 0.55f
        private const val TRIGGER_RELEASE = 0.28f
        private const val RIGHT_STICK_DEADZONE = 0.22f

        private const val INITIAL_REPEAT_DELAY_MS = 300L
        private const val REPEAT_INTERVAL_MS = 95L
        private const val RIGHT_STICK_TICK_MS = 16L
        private const val HARDWARE_DEDUP_WINDOW_MS = 45L
        private const val TRIGGER_HARDWARE_DEDUP_WINDOW_MS = 200L
    }

    private val handler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var dispatchingSynthetic = false
    // Track the controller's non-virtual InputDevice ID (> 0). Passing -1
    // (KeyCharacterMap.VIRTUAL_KEYBOARD) causes Flutter's FocusManager to treat
    // synthetic keys as Android soft-keyboard (IME) events and stay stuck in
    // FocusHighlightMode.touch until a hardware button is pressed.
    private var lastGamepadDeviceId = 1

    // Active synthetic directions from HAT and Left Stick (combined cleanly).
    private var hatDirX = 0 // -1 left, 0 neutral, +1 right
    private var hatDirY = 0 // -1 up, 0 neutral, +1 down
    private var stickDirX = 0
    private var stickDirY = 0
    private var activeDpadKeyCode = 0 // Currently held synthetic DPAD keycode

    // Analog & hardware L2/R2 state (prevent double-firing when full trigger
    // pulls emit both analog MotionEvents and digital KeyEvents).
    private var l2AnalogPressed = false
    private var r2AnalogPressed = false
    private var l2HwPressed = false
    private var r2HwPressed = false

    // Right stick state
    private var rightX = 0f
    private var rightY = 0f
    private var rightStickTicking = false

    // Dedup timestamps for hardware digital events to avoid double-firing
    // on controllers that emit both KeyEvent and MotionEvent simultaneously.
    private var lastHwDpadTimeMs = 0L
    private var lastHwL2TimeMs = 0L
    private var lastHwR2TimeMs = 0L

    private val repeatRunnable = object : Runnable {
        override fun run() {
            val keyCode = activeDpadKeyCode
            if (keyCode == 0) return
            emitKey(keyCode, KeyEvent.ACTION_DOWN, repeat = 1)
            handler.postDelayed(this, REPEAT_INTERVAL_MS)
        }
    }

    private val rightStickRunnable = object : Runnable {
        override fun run() {
            if (abs(rightX) < RIGHT_STICK_DEADZONE && abs(rightY) < RIGHT_STICK_DEADZONE) {
                rightStickTicking = false
                return
            }
            val nx = applyDeadzone(rightX, RIGHT_STICK_DEADZONE)
            val ny = applyDeadzone(rightY, RIGHT_STICK_DEADZONE)
            channel?.invokeMethod(
                "rightStick",
                mapOf("dx" to nx.toDouble(), "dy" to ny.toDouble()),
            )
            handler.postDelayed(this, RIGHT_STICK_TICK_MS)
        }
    }

    fun attachChannel(methodChannel: MethodChannel) {
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "hasConnectedGamepad" -> result.success(hasConnectedGamepad())
                else -> result.notImplemented()
            }
        }
    }

    fun detachChannel() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    fun hasConnectedGamepad(): Boolean {
        for (id in InputDevice.getDeviceIds()) {
            val dev = InputDevice.getDevice(id) ?: continue
            if (dev.isVirtual) continue
            val sources = dev.sources
            if ((sources and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
                (sources and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK
            ) {
                return true
            }
        }
        return false
    }

    fun isDispatchingSynthetic(): Boolean = dispatchingSynthetic

    /**
     * Observes real hardware key events so we can dedup controllers that fire
     * both hardware KeyEvents and MotionEvent axes for the same press.
     *
     * Returns `true` if the event is a duplicate of an already-emitted
     * synthetic analog trigger press and should be consumed.
     */
    fun onHardwareKeyEvent(event: KeyEvent): Boolean {
        if (dispatchingSynthetic) return false
        if (event.deviceId > 0 && KeyEvent.isGamepadButton(event.keyCode)) {
            lastGamepadDeviceId = event.deviceId
        }
        val now = SystemClock.uptimeMillis()
        return when (event.keyCode) {
            KeyEvent.KEYCODE_DPAD_UP,
            KeyEvent.KEYCODE_DPAD_DOWN,
            KeyEvent.KEYCODE_DPAD_LEFT,
            KeyEvent.KEYCODE_DPAD_RIGHT -> {
                lastHwDpadTimeMs = now
                false
            }
            KeyEvent.KEYCODE_BUTTON_L2 -> {
                lastHwL2TimeMs = now
                when (event.action) {
                    KeyEvent.ACTION_DOWN -> {
                        // Analog trigger already fired L2 during this pull -> swallow duplicate.
                        if (l2AnalogPressed || l2HwPressed) {
                            true
                        } else {
                            l2HwPressed = true
                            false
                        }
                    }
                    KeyEvent.ACTION_UP -> {
                        l2HwPressed = false
                        // Analog release will dispatch UP if synthetic press owns it.
                        l2AnalogPressed
                    }
                    else -> false
                }
            }
            KeyEvent.KEYCODE_BUTTON_R2 -> {
                lastHwR2TimeMs = now
                when (event.action) {
                    KeyEvent.ACTION_DOWN -> {
                        if (r2AnalogPressed || r2HwPressed) {
                            true
                        } else {
                            r2HwPressed = true
                            false
                        }
                    }
                    KeyEvent.ACTION_UP -> {
                        r2HwPressed = false
                        r2AnalogPressed
                    }
                    else -> false
                }
            }
            else -> false
        }
    }

    /**
     * Processes Android joystick/gamepad MotionEvents. Returns true if the event
     * came from a joystick/gamepad and was handled.
     */
    fun onGenericMotionEvent(event: MotionEvent): Boolean {
        val isJoystick = (event.source and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK
        val isGamepad = (event.source and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD
        if (!isJoystick && !isGamepad) return false
        if (event.action != MotionEvent.ACTION_MOVE) return false
        if (event.deviceId > 0) {
            lastGamepadDeviceId = event.deviceId
        }

        val now = SystemClock.uptimeMillis()

        // 1. D-Pad HAT axes (many Android handhelds like AYN Thor / Xbox mode report D-Pad here)
        val rawHatX = event.getAxisValue(MotionEvent.AXIS_HAT_X)
        val rawHatY = event.getAxisValue(MotionEvent.AXIS_HAT_Y)
        val nextHatX = when {
            rawHatX <= -HAT_THRESHOLD -> -1
            rawHatX >= HAT_THRESHOLD -> 1
            else -> 0
        }
        val nextHatY = when {
            rawHatY <= -HAT_THRESHOLD -> -1
            rawHatY >= HAT_THRESHOLD -> 1
            else -> 0
        }

        // Only update HAT if we didn't just receive a direct hardware DPAD KeyEvent.
        val hwDpadRecent = (now - lastHwDpadTimeMs) < HARDWARE_DEDUP_WINDOW_MS
        if (!hwDpadRecent || (nextHatX == 0 && nextHatY == 0)) {
            hatDirX = nextHatX
            hatDirY = nextHatY
        }

        // 2. Left Analog Stick (AXIS_X, AXIS_Y) with hysteresis
        val rawX = getCenteredAxis(event, MotionEvent.AXIS_X)
        val rawY = getCenteredAxis(event, MotionEvent.AXIS_Y)
        stickDirX = updateAxisDir(rawX, stickDirX)
        stickDirY = updateAxisDir(rawY, stickDirY)

        // Pick dominant single cardinal direction (HAT takes precedence over Left Stick).
        val desiredKey = when {
            hatDirY < 0 -> KeyEvent.KEYCODE_DPAD_UP
            hatDirY > 0 -> KeyEvent.KEYCODE_DPAD_DOWN
            hatDirX < 0 -> KeyEvent.KEYCODE_DPAD_LEFT
            hatDirX > 0 -> KeyEvent.KEYCODE_DPAD_RIGHT
            stickDirY != 0 && stickDirX != 0 -> {
                if (abs(rawY) >= abs(rawX)) {
                    if (stickDirY < 0) KeyEvent.KEYCODE_DPAD_UP else KeyEvent.KEYCODE_DPAD_DOWN
                } else {
                    if (stickDirX < 0) KeyEvent.KEYCODE_DPAD_LEFT else KeyEvent.KEYCODE_DPAD_RIGHT
                }
            }
            stickDirY < 0 -> KeyEvent.KEYCODE_DPAD_UP
            stickDirY > 0 -> KeyEvent.KEYCODE_DPAD_DOWN
            stickDirX < 0 -> KeyEvent.KEYCODE_DPAD_LEFT
            stickDirX > 0 -> KeyEvent.KEYCODE_DPAD_RIGHT
            else -> 0
        }
        updateActiveDpad(desiredKey)

        // 3. Analog L2 / R2 triggers (suppressed if hardware digital L2/R2 owns this pull)
        val l2Val = max(
            event.getAxisValue(MotionEvent.AXIS_LTRIGGER),
            event.getAxisValue(MotionEvent.AXIS_BRAKE),
        )
        val r2Val = max(
            event.getAxisValue(MotionEvent.AXIS_RTRIGGER),
            event.getAxisValue(MotionEvent.AXIS_GAS),
        )
        if (!l2AnalogPressed && !l2HwPressed &&
            (now - lastHwL2TimeMs) >= TRIGGER_HARDWARE_DEDUP_WINDOW_MS &&
            l2Val >= TRIGGER_ACTIVATE
        ) {
            l2AnalogPressed = true
            emitKey(KeyEvent.KEYCODE_BUTTON_L2, KeyEvent.ACTION_DOWN)
        } else if (l2AnalogPressed && l2Val <= TRIGGER_RELEASE) {
            l2AnalogPressed = false
            emitKey(KeyEvent.KEYCODE_BUTTON_L2, KeyEvent.ACTION_UP)
        }

        if (!r2AnalogPressed && !r2HwPressed &&
            (now - lastHwR2TimeMs) >= TRIGGER_HARDWARE_DEDUP_WINDOW_MS &&
            r2Val >= TRIGGER_ACTIVATE
        ) {
            r2AnalogPressed = true
            emitKey(KeyEvent.KEYCODE_BUTTON_R2, KeyEvent.ACTION_DOWN)
        } else if (r2AnalogPressed && r2Val <= TRIGGER_RELEASE) {
            r2AnalogPressed = false
            emitKey(KeyEvent.KEYCODE_BUTTON_R2, KeyEvent.ACTION_UP)
        }

        // 4. Right Analog Stick (AXIS_Z/AXIS_RZ on Xbox/AYN, fallback AXIS_RX/AXIS_RY)
        var rzX = getCenteredAxis(event, MotionEvent.AXIS_Z)
        var rzY = getCenteredAxis(event, MotionEvent.AXIS_RZ)
        if (abs(rzX) < 0.01f && abs(rzY) < 0.01f) {
            val rx = getCenteredAxis(event, MotionEvent.AXIS_RX)
            val ry = getCenteredAxis(event, MotionEvent.AXIS_RY)
            if (abs(rx) > 0.01f || abs(ry) > 0.01f) {
                rzX = rx
                rzY = ry
            }
        }
        rightX = rzX
        rightY = rzY
        if ((abs(rightX) >= RIGHT_STICK_DEADZONE || abs(rightY) >= RIGHT_STICK_DEADZONE) &&
            !rightStickTicking
        ) {
            rightStickTicking = true
            handler.post(rightStickRunnable)
        }

        return true
    }

    fun reset() {
        handler.removeCallbacks(repeatRunnable)
        handler.removeCallbacks(rightStickRunnable)
        rightStickTicking = false
        rightX = 0f
        rightY = 0f
        hatDirX = 0
        hatDirY = 0
        stickDirX = 0
        stickDirY = 0
        if (activeDpadKeyCode != 0) {
            val old = activeDpadKeyCode
            activeDpadKeyCode = 0
            emitKey(old, KeyEvent.ACTION_UP)
        }
        l2HwPressed = false
        r2HwPressed = false
        if (l2AnalogPressed) {
            l2AnalogPressed = false
            emitKey(KeyEvent.KEYCODE_BUTTON_L2, KeyEvent.ACTION_UP)
        }
        if (r2AnalogPressed) {
            r2AnalogPressed = false
            emitKey(KeyEvent.KEYCODE_BUTTON_R2, KeyEvent.ACTION_UP)
        }
    }

    private fun updateActiveDpad(desiredKey: Int) {
        if (desiredKey == activeDpadKeyCode) return
        handler.removeCallbacks(repeatRunnable)
        if (activeDpadKeyCode != 0) {
            emitKey(activeDpadKeyCode, KeyEvent.ACTION_UP)
        }
        activeDpadKeyCode = desiredKey
        if (desiredKey != 0) {
            emitKey(desiredKey, KeyEvent.ACTION_DOWN)
            handler.postDelayed(repeatRunnable, INITIAL_REPEAT_DELAY_MS)
        }
    }

    private fun emitKey(keyCode: Int, action: Int, repeat: Int = 0) {
        val now = SystemClock.uptimeMillis()
        val keyEvent = KeyEvent(
            now,
            now,
            action,
            keyCode,
            repeat,
            0,
            lastGamepadDeviceId,
            0,
            KeyEvent.FLAG_FROM_SYSTEM,
            InputDevice.SOURCE_GAMEPAD or InputDevice.SOURCE_DPAD,
        )
        dispatchingSynthetic = true
        try {
            dispatchSyntheticKey(keyEvent)
        } finally {
            dispatchingSynthetic = false
        }
    }

    private fun updateAxisDir(value: Float, currentDir: Int): Int {
        return when (currentDir) {
            -1 -> if (value > -STICK_RELEASE) {
                if (value >= STICK_ACTIVATE) 1 else 0
            } else -1
            1 -> if (value < STICK_RELEASE) {
                if (value <= -STICK_ACTIVATE) -1 else 0
            } else 1
            else -> when {
                value <= -STICK_ACTIVATE -> -1
                value >= STICK_ACTIVATE -> 1
                else -> 0
            }
        }
    }

    private fun getCenteredAxis(event: MotionEvent, axis: Int): Float {
        val value = event.getAxisValue(axis)
        val range = event.device?.getMotionRange(axis, event.source)
        val flat = range?.flat ?: 0.08f
        return if (abs(value) > flat) value else 0f
    }

    private fun applyDeadzone(value: Float, deadzone: Float): Float {
        val mag = abs(value)
        if (mag < deadzone) return 0f
        val scaled = ((mag - deadzone) / (1f - deadzone)).coerceIn(0f, 1f)
        // Smooth quadratic curve for fine control at small deflections + brisk scrolling at full tilt.
        val curved = scaled * scaled
        return if (value < 0f) -curved else curved
    }
}
