package com.nexuspad.nexuspad_app

import kotlin.math.hypot
import kotlin.math.roundToInt

internal class Ds4TouchGestureState(
    private val emit: (TouchSampleV1Wire) -> Unit,
) {
    data class Region(
        val left: Float,
        val top: Float,
        val right: Float,
        val bottom: Float,
        val movementTolerance: Float,
    ) {
        init {
            require(right > left && bottom > top && movementTolerance >= 0f)
        }

        fun contains(x: Float, y: Float): Boolean =
            x >= left && x <= right && y >= top && y <= bottom

        fun map(x: Float, y: Float): Pair<Int, Int> {
            val mappedX = (((x.coerceIn(left, right) - left) / (right - left)) * 1919f)
                .roundToInt()
                .coerceIn(0, 1919)
            val mappedY = (((y.coerceIn(top, bottom) - top) / (bottom - top)) * 942f)
                .roundToInt()
                .coerceIn(0, 942)
            return mappedX to mappedY
        }
    }

    private data class Slot(
        var pointerId: Int? = null,
        var active: Boolean = false,
        var trackingId: Int = 0,
        var x: Int = 0,
        var y: Int = 0,
    )

    private val slots = arrayOf(Slot(), Slot())
    private var region: Region? = null
    private var keepaliveMicros = WIFI_USB_KEEPALIVE_MICROS
    private var nextTrackingId = 0
    private var sequence = 0u
    private var primaryPointerId: Int? = null
    private var primaryDownMicros = 0L
    private var primaryDownX = 0f
    private var primaryDownY = 0f
    private var tapCandidate = false
    private var longPressEstablished = false
    private var buttonDown = false
    private var pulseReleaseMicros: Long? = null
    private var lastEmitMicros: Long? = null

    fun configure(region: Region?, keepaliveMicros: Long = WIFI_USB_KEEPALIVE_MICROS) {
        require(keepaliveMicros > 0)
        forceRelease(lastEmitMicros ?: 0L, emitWhenIdle = false)
        this.region = region
        this.keepaliveMicros = keepaliveMicros
    }

    fun owns(pointerId: Int): Boolean = slots.any { it.active && it.pointerId == pointerId }

    fun down(pointerId: Int, x: Float, y: Float, timeMicros: Long): Boolean {
        val currentRegion = region ?: return false
        if (!currentRegion.contains(x, y)) return false
        if (owns(pointerId)) return true
        val slot = slots.firstOrNull { !it.active } ?: return false
        val (mappedX, mappedY) = currentRegion.map(x, y)
        slot.pointerId = pointerId
        slot.trackingId = allocateTrackingId()
        slot.active = true
        slot.x = mappedX
        slot.y = mappedY
        if (slots.count { it.active } == 1) {
            primaryPointerId = pointerId
            primaryDownMicros = timeMicros
            primaryDownX = x
            primaryDownY = y
            tapCandidate = true
            longPressEstablished = false
        } else {
            tapCandidate = false
        }
        emitSnapshot(timeMicros)
        return true
    }

    fun move(pointerId: Int, x: Float, y: Float, timeMicros: Long) {
        val slot = slots.firstOrNull { it.active && it.pointerId == pointerId } ?: return
        val currentRegion = region ?: return
        val (mappedX, mappedY) = currentRegion.map(x, y)
        val changed = slot.x != mappedX || slot.y != mappedY
        slot.x = mappedX
        slot.y = mappedY
        if (pointerId == primaryPointerId && tapCandidate &&
            hypot(x - primaryDownX, y - primaryDownY) > currentRegion.movementTolerance
        ) {
            tapCandidate = false
        }
        updateTimers(timeMicros)
        if (changed) emitSnapshot(timeMicros)
    }

    fun up(pointerId: Int, x: Float, y: Float, timeMicros: Long) {
        val slot = slots.firstOrNull { it.active && it.pointerId == pointerId } ?: return
        move(pointerId, x, y, timeMicros)
        val wasPrimary = pointerId == primaryPointerId
        val tap = wasPrimary && tapCandidate && !longPressEstablished &&
            timeMicros - primaryDownMicros <= TAP_MAX_MICROS
        slot.active = false
        slot.pointerId = null
        if (wasPrimary) {
            primaryPointerId = null
            tapCandidate = false
            if (longPressEstablished) {
                longPressEstablished = false
                buttonDown = false
            }
        }
        emitSnapshot(timeMicros)
        if (tap) {
            buttonDown = true
            pulseReleaseMicros = timeMicros + TAP_PULSE_MICROS
            emitSnapshot(timeMicros)
        }
    }

    fun tick(timeMicros: Long) {
        val beforeButton = buttonDown
        updateTimers(timeMicros)
        if (buttonDown != beforeButton) {
            emitSnapshot(timeMicros)
            return
        }
        if ((slots.any { it.active } || buttonDown) &&
            lastEmitMicros?.let { timeMicros - it >= keepaliveMicros } != false
        ) {
            emitSnapshot(timeMicros)
        }
    }

    fun forceRelease(timeMicros: Long, emitWhenIdle: Boolean = true) {
        val hadState = slots.any { it.active } || buttonDown
        slots.forEach {
            it.active = false
            it.pointerId = null
        }
        primaryPointerId = null
        tapCandidate = false
        longPressEstablished = false
        buttonDown = false
        pulseReleaseMicros = null
        if (hadState || emitWhenIdle) emitSnapshot(timeMicros, forceRelease = true)
    }

    private fun updateTimers(timeMicros: Long) {
        if (tapCandidate && !longPressEstablished && primaryPointerId != null &&
            timeMicros - primaryDownMicros >= LONG_PRESS_MICROS
        ) {
            tapCandidate = false
            longPressEstablished = true
            buttonDown = true
        }
        if (pulseReleaseMicros?.let { timeMicros >= it } == true) {
            pulseReleaseMicros = null
            buttonDown = false
        }
    }

    private fun emitSnapshot(timeMicros: Long, forceRelease: Boolean = false) {
        emit(
            TouchSampleV1Wire(
                sequence = sequence++,
                sampleTimeMicros = timeMicros.coerceAtLeast(0).toULong(),
                slot1 = slots[0].wire(),
                slot2 = slots[1].wire(),
                touchpadButtonDown = buttonDown,
                forceRelease = forceRelease,
            ),
        )
        lastEmitMicros = timeMicros
    }

    private fun Slot.wire() = Ds4TouchPointV1(active, trackingId, x, y)

    private fun allocateTrackingId(): Int {
        repeat(128) {
            val candidate = nextTrackingId
            nextTrackingId = (nextTrackingId + 1) and 0x7f
            if (slots.none { it.active && it.trackingId == candidate }) return candidate
        }
        error("two active slots cannot exhaust DS4 tracking ids")
    }

    companion object {
        const val TAP_MAX_MICROS = 220_000L
        const val LONG_PRESS_MICROS = 350_000L
        const val TAP_PULSE_MICROS = 32_000L
        const val WIFI_USB_KEEPALIVE_MICROS = 20_000L
        const val BLE_KEEPALIVE_MICROS = 30_000L
    }
}
