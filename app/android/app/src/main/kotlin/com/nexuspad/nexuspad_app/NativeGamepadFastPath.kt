package com.nexuspad.nexuspad_app

import android.os.SystemClock
import android.util.Log
import android.view.MotionEvent
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.math.sqrt

internal class NativeGamepadFastPath(
    private val onFrame: (ByteArray) -> Unit,
    private val onMotionFrame: (ByteArray) -> Unit,
    private val onTouchFrame: (ByteArray) -> Unit,
    private val onVisualState: (ByteArray) -> Unit,
    private val onRateSample: (Int) -> Unit,
) {
    private data class StickRegion(
        val id: String,
        val cx: Float,
        val cy: Float,
        val maxR: Float,
        val activationR: Float,
    ) {
        fun hit(x: Float, y: Float): Boolean {
            val dx = x - cx
            val dy = y - cy
            return dx * dx + dy * dy <= activationR * activationR
        }

        fun apply(x: Float, y: Float, state: PadState) {
            if (maxR <= 0f) return
            var dx = x - cx
            var dy = y - cy
            val dist = sqrt(dx * dx + dy * dy)
            if (dist > maxR && dist > 0f) {
                dx = dx / dist * maxR
                dy = dy / dist * maxR
            }
            val nx = (dx / maxR).coerceIn(-1f, 1f)
            val ny = (dy / maxR).coerceIn(-1f, 1f)
            if (id == "left") {
                state.lx = nx
                state.ly = ny
            } else {
                state.rx = nx
                state.ry = ny
            }
        }
    }

    private open class RectRegion(
        val left: Float,
        val top: Float,
        val right: Float,
        val bottom: Float,
    ) {
        val width: Float get() = right - left
        val height: Float get() = bottom - top

        open fun contains(x: Float, y: Float): Boolean {
            return x >= left && x <= right && y >= top && y <= bottom
        }
    }

    private class TriggerRegion(
        val id: String,
        left: Float,
        top: Float,
        right: Float,
        bottom: Float,
    ) : RectRegion(left, top, right, bottom) {
        fun valueAt(x: Float, linear: Boolean): Float {
            if (!linear || width <= 0f) return 1f
            val fraction = if (id == "lt") {
                (x - left) / width
            } else {
                (right - x) / width
            }
            return fraction.coerceIn(0f, 1f)
        }
    }

    private class ButtonRegion(
        val bit: Int,
        left: Float,
        top: Float,
        right: Float,
        bottom: Float,
        val exclusive: Boolean,
        private val circular: Boolean,
    ) : RectRegion(left, top, right, bottom) {
        override fun contains(x: Float, y: Float): Boolean {
            if (!circular) return super.contains(x, y)
            val dx = x - (left + right) / 2f
            val dy = y - (top + bottom) / 2f
            val radius = minOf(width, height) / 2f
            return dx * dx + dy * dy <= radius * radius
        }
    }

    private class DpadRegion(
        left: Float,
        top: Float,
        right: Float,
        bottom: Float,
        private val sector: Boolean,
    ) : RectRegion(left, top, right, bottom) {
        fun apply(x: Float, y: Float, state: PadState) {
            if (!contains(x, y) || width <= 0f || height <= 0f) return

            if (sector) {
                val dx = x - (left + right) / 2f
                val dy = y - (top + bottom) / 2f
                val bit = if (kotlin.math.abs(dx) > kotlin.math.abs(dy)) {
                    if (dx < 0f) 6 else 7
                } else {
                    if (dy < 0f) 4 else 5
                }
                state.buttons = state.buttons or (1 shl bit)
                return
            }

            val aX = width / 3f
            val aY = height / 3f
            val localX = x - left
            val localY = y - top
            val inMiddleX = localX >= aX && localX <= aX * 2f
            val inMiddleY = localY >= aY && localY <= aY * 2f

            if (inMiddleX && localY <= aY) state.buttons = state.buttons or (1 shl 4)
            if (inMiddleX && localY >= aY * 2f) state.buttons = state.buttons or (1 shl 5)
            if (inMiddleY && localX <= aX) state.buttons = state.buttons or (1 shl 6)
            if (inMiddleY && localX >= aX * 2f) state.buttons = state.buttons or (1 shl 7)
        }
    }

    private data class Config(
        val linearTriggers: Boolean = false,
        val gyroMode: String = "off",
        val gyroStickSettings: GyroStickSettings = GyroStickSettings(),
        val sticks: Map<String, StickRegion> = emptyMap(),
        val triggers: List<TriggerRegion> = emptyList(),
        val buttons: List<ButtonRegion> = emptyList(),
        val dpads: List<DpadRegion> = emptyList(),
        val touch: Ds4TouchGestureState.Region? = null,
        val touchKeepaliveMicros: Long = Ds4TouchGestureState.WIFI_USB_KEEPALIVE_MICROS,
    ) {
        val hasControls: Boolean
            get() = sticks.isNotEmpty() || triggers.isNotEmpty() || buttons.isNotEmpty() || dpads.isNotEmpty()
    }

    private data class PadState(
        var lx: Float = 0f,
        var ly: Float = 0f,
        var rx: Float = 0f,
        var ry: Float = 0f,
        var lt: Float = 0f,
        var rt: Float = 0f,
        var buttons: Int = 0,
    )

    private val lock = Any()
    private val touchTicker = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "NPTouchTick").apply { isDaemon = true }
    }
    // Phase 0 打点（plan/usb-gamepad-report-rate.md）：源采样率定位。
    // 每 1s 打一行 NexusPadRate 日志，用于判定 USB 真实回报率 ~230Hz
    // 是触摸面板硬件天花板还是输入管线浪费。仅日志，不影响行为。
    private val rateProbeTicker = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "NPRateProbe").apply { isDaemon = true }
    }
    private var rateProbeFuture: ScheduledFuture<*>? = null
    private var rateProbeTickCount = 0
    private val rateProbeEvents = java.util.concurrent.atomic.AtomicLong(0)
    private val rateProbeHistory = java.util.concurrent.atomic.AtomicLong(0)
    private val rateProbePublished = java.util.concurrent.atomic.AtomicLong(0)
    private val rateProbeSkipped = java.util.concurrent.atomic.AtomicLong(0)
    private val rateProbeMaxHistory = java.util.concurrent.atomic.AtomicLong(0)
    private val touchGesture = Ds4TouchGestureState { sample ->
        TouchSampleV1Codec.encodeTlv(sample)?.let(onTouchFrame)
    }
    private var touchTickFuture: ScheduledFuture<*>? = null
    private val touchTick = Runnable {
        synchronized(lock) {
            if (enabled && config.touch != null) touchGesture.tick(nowMicros())
        }
    }
    private var enabled = false
    private var config = Config()
    private var leftStickPointer: Int? = null
    private var rightStickPointer: Int? = null
    private var leftTriggerPointer: Int? = null
    private var rightTriggerPointer: Int? = null
    private val exclusiveButtonPointers = mutableMapOf<Int, ButtonRegion>()
    private val glidePointers = mutableSetOf<Int>()
    private val blockedPointers = mutableSetOf<Int>()
    private var state = PadState()
    private var lastFrame: ByteArray? = null
    private var latestGyroStick = StickVector(0f, 0f)
    private val gyroProcessor = GyroSignalProcessor()

    fun requiresMotionSampling(): Boolean = synchronized(lock) {
        config.gyroMode != "off"
    }

    fun setEnabled(value: Boolean) {
        synchronized(lock) {
            if (enabled && !value) touchGesture.forceRelease(nowMicros(), emitWhenIdle = false)
            enabled = value
            leftStickPointer = null
            rightStickPointer = null
            leftTriggerPointer = null
            rightTriggerPointer = null
            exclusiveButtonPointers.clear()
            glidePointers.clear()
            blockedPointers.clear()
            state = PadState()
            lastFrame = null
            latestGyroStick = StickVector(0f, 0f)
            gyroProcessor.reset()
            updateTouchTickerLocked()
        }
    }

    fun configure(args: Map<*, *>?): Boolean {
        val next = parseConfig(args) ?: return false
        synchronized(lock) {
            touchGesture.forceRelease(0L, emitWhenIdle = false)
            config = next
            touchGesture.configure(next.touch, next.touchKeepaliveMicros)
            leftStickPointer = null
            rightStickPointer = null
            leftTriggerPointer = null
            rightTriggerPointer = null
            exclusiveButtonPointers.clear()
            glidePointers.clear()
            blockedPointers.clear()
            state = PadState()
            lastFrame = null
            latestGyroStick = StickVector(0f, 0f)
            gyroProcessor.reset()
            updateTouchTickerLocked()
        }
        return true
    }

    fun handle(event: MotionEvent) {
        synchronized(lock) {
            if (!enabled || (!config.hasControls && config.touch == null)) return
            rateProbeEvents.incrementAndGet()

            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN,
                MotionEvent.ACTION_POINTER_DOWN -> {
                    val index = event.actionIndex
                    val touchOwned = touchGesture.down(
                        event.getPointerId(index),
                        event.getX(index),
                        event.getY(index),
                        event.eventTime * 1000L,
                    )
                    if (touchOwned) {
                        Log.i(
                            "NexusPadDs4Touch",
                            "down pointer=${event.getPointerId(index)} x=${event.getX(index)} y=${event.getY(index)}",
                        )
                    }
                    if (!touchOwned) acquireControlForPointer(event, index)
                    recompute(event, historyIndex = -1, excludedPointerIndex = -1)
                    publishIfChanged(force = true)
                }

                MotionEvent.ACTION_MOVE -> {
                    val historySize = event.historySize
                    rateProbeHistory.addAndGet(historySize.toLong())
                    rateProbeMaxHistory.accumulateAndGet(historySize.toLong()) { a, b ->
                        if (b > a) b else a
                    }
                    for (historyIndex in 0 until historySize) {
                        updateTouchPointers(event, historyIndex)
                        recompute(event, historyIndex, excludedPointerIndex = -1)
                        publishIfChanged(force = false)
                    }
                    updateTouchPointers(event, historyIndex = -1)
                    recompute(event, historyIndex = -1, excludedPointerIndex = -1)
                    publishIfChanged(force = false)
                }

                MotionEvent.ACTION_POINTER_UP -> {
                    releaseTouchPointer(event, event.actionIndex)
                    recompute(event, historyIndex = -1, excludedPointerIndex = -1)
                    publishIfChanged(force = true)
                    releasePointer(event.getPointerId(event.actionIndex))
                    recompute(event, historyIndex = -1, excludedPointerIndex = event.actionIndex)
                    publishIfChanged(force = true)
                }

                MotionEvent.ACTION_UP -> {
                    releaseTouchPointer(event, event.actionIndex)
                    recompute(event, historyIndex = -1, excludedPointerIndex = -1)
                    publishIfChanged(force = true)
                    leftStickPointer = null
                    rightStickPointer = null
                    leftTriggerPointer = null
                    rightTriggerPointer = null
                    exclusiveButtonPointers.clear()
                    glidePointers.clear()
                    blockedPointers.clear()
                    state = PadState()
                    publishIfChanged(force = true)
                }

                MotionEvent.ACTION_CANCEL -> {
                    touchGesture.forceRelease(event.eventTime * 1000L, emitWhenIdle = false)
                    leftStickPointer = null
                    rightStickPointer = null
                    leftTriggerPointer = null
                    rightTriggerPointer = null
                    exclusiveButtonPointers.clear()
                    glidePointers.clear()
                    blockedPointers.clear()
                    state = PadState()
                    publishIfChanged(force = true)
                }
            }
        }
    }

    private fun updateTouchPointers(event: MotionEvent, historyIndex: Int) {
        val timeMicros = if (historyIndex >= 0) {
            event.getHistoricalEventTime(historyIndex) * 1000L
        } else {
            event.eventTime * 1000L
        }
        for (index in 0 until event.pointerCount) {
            val pointerId = event.getPointerId(index)
            if (!touchGesture.owns(pointerId)) continue
            val x = if (historyIndex >= 0) event.getHistoricalX(index, historyIndex) else event.getX(index)
            val y = if (historyIndex >= 0) event.getHistoricalY(index, historyIndex) else event.getY(index)
            touchGesture.move(pointerId, x, y, timeMicros)
        }
    }

    private fun releaseTouchPointer(event: MotionEvent, index: Int) {
        val pointerId = event.getPointerId(index)
        if (!touchGesture.owns(pointerId)) return
        touchGesture.up(pointerId, event.getX(index), event.getY(index), event.eventTime * 1000L)
    }

    private fun updateTouchTickerLocked() {
        val shouldRun = enabled && config.touch != null
        if (shouldRun && touchTickFuture == null) {
            touchTickFuture = touchTicker.scheduleAtFixedRate(
                touchTick,
                0L,
                TOUCH_TICK_MILLIS,
                TimeUnit.MILLISECONDS,
            )
        } else if (!shouldRun) {
            touchTickFuture?.cancel(false)
            touchTickFuture = null
        }
        updateRateProbeLocked()
    }

    private fun updateRateProbeLocked() {
        val shouldRun = enabled
        if (shouldRun && rateProbeFuture == null) {
            rateProbeTickCount = 0
            rateProbeFuture = rateProbeTicker.scheduleAtFixedRate(
                {
                    val published = rateProbePublished.get()
                    val line =
                        "${System.currentTimeMillis()} events=${rateProbeEvents.get()} " +
                            "history=${rateProbeHistory.get()} " +
                            "published=$published skipped=${rateProbeSkipped.get()} " +
                            "maxHist=${rateProbeMaxHistory.get()}"
                    Log.i("NexusPadRate", line)
                    // 同时落盘（内部存储固定路径，无需 Context），有界轮转 ~256KB：
                    // 拔线/切换 USB 模式/退出应用都不会丢，测完用
                    // `adb shell run-as com.nexuspad.nexuspad_app cat files/nexuspad_rate.log` 读取。
                    try {
                        val file = java.io.File(
                            "/data/data/com.nexuspad.nexuspad_app/files/nexuspad_rate.log",
                        )
                        if (file.length() > 256 * 1024) {
                            java.io.FileOutputStream(file, false).use { }
                        }
                        java.io.FileOutputStream(file, true).use { out ->
                            out.write((line + "\n").toByteArray(Charsets.UTF_8))
                        }
                    } catch (ignored: Exception) {
                    }
                    // 每 2 秒通过 Dart 上报一次源采样速率（诊断页自证链路零损耗）
                    rateProbeTickCount += 1
                    if (rateProbeTickCount % 2 == 0) {
                        try {
                            onRateSample(published.toInt())
                        } catch (ignored: Exception) {
                        }
                    }
                    rateProbeEvents.set(0)
                    rateProbeHistory.set(0)
                    rateProbePublished.set(0)
                    rateProbeSkipped.set(0)
                    rateProbeMaxHistory.set(0)
                },
                1000L,
                1000L,
                TimeUnit.MILLISECONDS,
            )
        } else if (!shouldRun) {
            rateProbeFuture?.cancel(false)
            rateProbeFuture = null
        }
    }

    private fun nowMicros(): Long = SystemClock.elapsedRealtimeNanos() / 1000L

    fun handleMotion(sample: MotionSampleV1Wire) {
        synchronized(lock) {
            if (!enabled || config.gyroMode == "off") return
            val processed = gyroProcessor.process(
                MotionVector3(
                    sample.gyroX.toFloat(),
                    sample.gyroY.toFloat(),
                    sample.gyroZ.toFloat(),
                ),
            )
            val processedSample = sample.copy(
                gyroX = processed.x.toDouble(),
                gyroY = processed.y.toDouble(),
                gyroZ = processed.z.toDouble(),
                calibration = if (gyroProcessor.calibrated) 2 else 1,
            )
            if (config.gyroMode == "right_stick") {
                latestGyroStick = GyroStickMapper.mapAngularVelocity(
                    processed.y,
                    processed.x,
                    config.gyroStickSettings,
                )
                publishIfChanged(force = false)
            } else if (config.gyroMode == "ds4_motion") {
                onMotionFrame(MotionSampleV1Codec.encodeTlv(processedSample))
            }
        }
    }

    private fun acquireControlForPointer(event: MotionEvent, pointerIndex: Int) {
        if (pointerIndex < 0 || pointerIndex >= event.pointerCount) return
        val id = event.getPointerId(pointerIndex)
        val x = event.getX(pointerIndex)
        val y = event.getY(pointerIndex)
        val leftTrigger = config.triggers.firstOrNull { it.id == "lt" }
        if (leftTriggerPointer == null && leftTrigger?.contains(x, y) == true) {
            leftTriggerPointer = id
            return
        }
        val rightTrigger = config.triggers.firstOrNull { it.id == "rt" }
        if (rightTriggerPointer == null && rightTrigger?.contains(x, y) == true) {
            rightTriggerPointer = id
            return
        }
        val exclusiveButton = config.buttons.firstOrNull { it.exclusive && it.contains(x, y) }
        if (exclusiveButton != null) {
            exclusiveButtonPointers[id] = exclusiveButton
            return
        }
        val left = config.sticks["left"]
        if (leftStickPointer == null && left != null && left.hit(x, y)) {
            leftStickPointer = id
            return
        }

        val right = config.sticks["right"]
        if (rightStickPointer == null && right != null && right.hit(x, y)) {
            rightStickPointer = id
            return
        }
        val glidableHit = config.buttons.any { !it.exclusive && it.contains(x, y) } ||
            config.dpads.any { it.contains(x, y) }
        if (glidableHit) glidePointers += id else blockedPointers += id
    }

    private fun releasePointer(pointerId: Int) {
        if (leftStickPointer == pointerId) leftStickPointer = null
        if (rightStickPointer == pointerId) rightStickPointer = null
        if (leftTriggerPointer == pointerId) leftTriggerPointer = null
        if (rightTriggerPointer == pointerId) rightTriggerPointer = null
        exclusiveButtonPointers.remove(pointerId)
        glidePointers.remove(pointerId)
        blockedPointers.remove(pointerId)
    }

    private fun recompute(event: MotionEvent, historyIndex: Int, excludedPointerIndex: Int) {
        val next = PadState()
        var leftSeen = false
        var rightSeen = false

        for (i in 0 until event.pointerCount) {
            if (i == excludedPointerIndex) continue

            val id = event.getPointerId(i)
            val x = if (historyIndex >= 0) event.getHistoricalX(i, historyIndex) else event.getX(i)
            val y = if (historyIndex >= 0) event.getHistoricalY(i, historyIndex) else event.getY(i)

            if (id == leftStickPointer) {
                leftSeen = true
                config.sticks["left"]?.apply(x, y, next)
            } else if (id == rightStickPointer) {
                rightSeen = true
                config.sticks["right"]?.apply(x, y, next)
            }

            for (trigger in config.triggers) {
                val ownsPointer = when (trigger.id) {
                    "lt" -> id == leftTriggerPointer
                    "rt" -> id == rightTriggerPointer
                    else -> false
                }
                if (ownsPointer) {
                    val value = trigger.valueAt(x, config.linearTriggers)
                    if (trigger.id == "lt") next.lt = value else next.rt = value
                }
            }

            exclusiveButtonPointers[id]?.let { button ->
                if (button.bit in 0..15) next.buttons = next.buttons or (1 shl button.bit)
            }

            if (id in glidePointers) {
                for (button in config.buttons) {
                    if (!button.exclusive && button.contains(x, y) && button.bit in 0..15) {
                        next.buttons = next.buttons or (1 shl button.bit)
                    }
                }

                for (dpad in config.dpads) {
                    dpad.apply(x, y, next)
                }
            }
        }

        if (!leftSeen && !pointerExists(event, leftStickPointer, excludedPointerIndex)) {
            leftStickPointer = null
        }
        if (!rightSeen && !pointerExists(event, rightStickPointer, excludedPointerIndex)) {
            rightStickPointer = null
        }
        if (!pointerExists(event, leftTriggerPointer, excludedPointerIndex)) {
            leftTriggerPointer = null
        }
        if (!pointerExists(event, rightTriggerPointer, excludedPointerIndex)) {
            rightTriggerPointer = null
        }

        state = next
    }

    private fun pointerExists(event: MotionEvent, pointerId: Int?, excludedPointerIndex: Int): Boolean {
        if (pointerId == null) return false
        for (i in 0 until event.pointerCount) {
            if (i == excludedPointerIndex) continue
            if (event.getPointerId(i) == pointerId) return true
        }
        return false
    }

    private fun publishIfChanged(force: Boolean) {
        val frame = encodeState(state)
        val previous = lastFrame
        // 只比较状态段（前 16B）：v2 帧尾部 8B 时间戳每次不同，
        // 不能参与「状态是否变化」判定，否则每次 tick 都视为变化。
        // The range overload of java.util.Arrays.equals was added after the
        // Android API level supported by this app. Keep the hot path allocation
        // free so Android 11 can compare the state prefix safely.
        var sameState = previous != null && previous.size == frame.size
        if (sameState) {
            for (index in 0 until 16) {
                if (previous!![index] != frame[index]) {
                    sameState = false
                    break
                }
            }
        }
        val changed = !sameState
        if (!force && !changed) {
            rateProbeSkipped.incrementAndGet()
            return
        }
        rateProbePublished.incrementAndGet()
        lastFrame = frame
        onFrame(frame)
        if (changed) onVisualState(frame)
    }

    private fun parseConfig(args: Map<*, *>?): Config? {
        if (args == null) return null
        val coordinateScale = if (args["coordinateSpace"]?.toString() == "flutterLogical") {
            (number(args["devicePixelRatio"]) ?: 1f).coerceAtLeast(0.1f)
        } else {
            1f
        }

        val sticks = mutableMapOf<String, StickRegion>()
        for (item in (args["sticks"] as? List<*>) ?: emptyList<Any>()) {
            val map = item as? Map<*, *> ?: continue
            val id = map["id"]?.toString() ?: continue
            val cx = (number(map["cx"]) ?: continue) * coordinateScale
            val cy = (number(map["cy"]) ?: continue) * coordinateScale
            val rawMaxR = number(map["maxR"]) ?: continue
            val maxR = rawMaxR * coordinateScale
            val activationR = (number(map["activationR"]) ?: rawMaxR * 2f) * coordinateScale
            if (id == "left" || id == "right") {
                sticks[id] = StickRegion(id, cx, cy, maxR, activationR)
            }
        }

        val triggers = mutableListOf<TriggerRegion>()
        for (item in (args["triggers"] as? List<*>) ?: emptyList<Any>()) {
            val map = item as? Map<*, *> ?: continue
            val id = map["id"]?.toString() ?: continue
            val rect = rect(map, coordinateScale) ?: continue
            if (id == "lt" || id == "rt") {
                triggers += TriggerRegion(id, rect.left, rect.top, rect.right, rect.bottom)
            }
        }

        val buttons = mutableListOf<ButtonRegion>()
        for (item in (args["buttons"] as? List<*>) ?: emptyList<Any>()) {
            val map = item as? Map<*, *> ?: continue
            val bit = (map["bit"] as? Number)?.toInt() ?: continue
            val rect = rect(map, coordinateScale) ?: continue
            val exclusive = map["exclusive"] as? Boolean ?: false
            val circular = map["circular"] as? Boolean ?: false
            buttons += ButtonRegion(
                bit,
                rect.left,
                rect.top,
                rect.right,
                rect.bottom,
                exclusive,
                circular,
            )
        }

        val dpads = mutableListOf<DpadRegion>()
        for (item in (args["dpads"] as? List<*>) ?: emptyList<Any>()) {
            val map = item as? Map<*, *> ?: continue
            val rect = rect(map, coordinateScale) ?: continue
            val sector = map["sector"] as? Boolean ?: false
            dpads += DpadRegion(rect.left, rect.top, rect.right, rect.bottom, sector)
        }

        val linearTriggers = args["linearTriggers"] as? Boolean ?: false
        val gamepadType = args["gamepadType"]?.toString() ?: "xbox"
        val touch = if (gamepadType == "ps") {
            val map = args["touchpad"] as? Map<*, *>
            val parsed = map?.let { rect(it, coordinateScale) }
            parsed?.let {
                val defaultTolerance = (minOf(it.right - it.left, it.bottom - it.top) * 0.03f)
                    .coerceIn(8f, 14f)
                Ds4TouchGestureState.Region(
                    it.left,
                    it.top,
                    it.right,
                    it.bottom,
                    (number(map["movementTolerance"])?.times(coordinateScale) ?: defaultTolerance),
                )
            }
        } else {
            null
        }
        if (gamepadType == "ps") {
            Log.i("NexusPadDs4Touch", "configured region=$touch")
        }
        val touchKeepaliveMicros = if (args["transport"]?.toString() == "ble") {
            Ds4TouchGestureState.BLE_KEEPALIVE_MICROS
        } else {
            Ds4TouchGestureState.WIFI_USB_KEEPALIVE_MICROS
        }
        val gyro = args["gyro"] as? Map<*, *>
        val requestedMode = gyro?.get("mode")?.toString() ?: "off"
        val gyroMode = when {
            requestedMode == "right_stick" -> requestedMode
            requestedMode == "ds4_motion" && gamepadType == "ps" -> requestedMode
            else -> "off"
        }
        val gyroStickSettings = GyroStickSettings(
            sensitivityX = number(gyro?.get("sensitivityX")) ?: 1f,
            sensitivityY = number(gyro?.get("sensitivityY")) ?: 1f,
            invertX = gyro?.get("invertX") as? Boolean ?: false,
            invertY = gyro?.get("invertY") as? Boolean ?: false,
            deadzone = number(gyro?.get("deadzone")) ?: 0.025f,
            stickAntiDeadzone = number(gyro?.get("stickAntiDeadzone")) ?: 0f,
            responseExponent = number(gyro?.get("responseExponent")) ?: 1f,
        )
        return Config(
            linearTriggers,
            gyroMode,
            gyroStickSettings,
            sticks,
            triggers,
            buttons,
            dpads,
            touch,
            touchKeepaliveMicros,
        )
    }

    private data class ParsedRect(val left: Float, val top: Float, val right: Float, val bottom: Float)

    private fun rect(map: Map<*, *>, scale: Float = 1f): ParsedRect? {
        val left = (number(map["left"]) ?: return null) * scale
        val top = (number(map["top"]) ?: return null) * scale
        val right = (number(map["right"]) ?: return null) * scale
        val bottom = (number(map["bottom"]) ?: return null) * scale
        if (right <= left || bottom <= top) return null
        return ParsedRect(left, top, right, bottom)
    }

    private fun number(value: Any?): Float? {
        return when (value) {
            is Number -> value.toFloat()
            is String -> value.toFloatOrNull()
            else -> null
        }
    }

    private fun encodeState(value: PadState): ByteArray {
        val output = if (config.gyroMode == "right_stick") {
            val fused = GyroStickMapper.fuse(
                StickVector(value.rx, value.ry),
                latestGyroStick,
            )
            value.copy(rx = fused.x, ry = fused.y)
        } else {
            value
        }
        val frame = ByteArray(24)
        frame[0] = 0x03
        frame[1] = 0x00
        frame[2] = 0x15
        putI16(frame, 3, axis(output.lx))
        putI16(frame, 5, axis(output.ly))
        putI16(frame, 7, axis(output.rx))
        putI16(frame, 9, axis(output.ry))
        frame[11] = trigger(output.lt)
        frame[12] = trigger(output.rt)
        val buttons = output.buttons and 0xFFFF
        frame[13] = ((buttons ushr 8) and 0xFF).toByte()
        frame[14] = (buttons and 0xFF).toByte()
        frame[15] = when (config.gyroMode) {
            "ds4_motion" -> 1
            "right_stick" -> 2
            else -> 0
        }
        // v2 扩展：8B 手机端 wall-clock micros 时间戳（端到端延迟测量）
        val wallMicros = System.currentTimeMillis() * 1000L + (System.nanoTime() % 1_000_000L)
        putI64(frame, 16, wallMicros)
        return frame
    }

    private fun putI64(frame: ByteArray, offset: Int, value: Long) {
        for (index in 0..7) {
            frame[offset + index] = ((value shr ((7 - index) * 8)) and 0xFF).toByte()
        }
    }

    private fun axis(value: Float): Int {
        return (value.coerceIn(-1f, 1f) * 32767f).toInt()
    }

    private fun trigger(value: Float): Byte {
        return (value.coerceIn(0f, 1f) * 255f).toInt().toByte()
    }

    companion object {
        private const val TOUCH_TICK_MILLIS = 8L
    }

    private fun putI16(frame: ByteArray, offset: Int, value: Int) {
        val v = value.toShort().toInt()
        frame[offset] = ((v shr 8) and 0xFF).toByte()
        frame[offset + 1] = (v and 0xFF).toByte()
    }
}
