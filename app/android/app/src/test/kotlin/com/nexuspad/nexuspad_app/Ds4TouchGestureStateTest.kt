package com.nexuspad.nexuspad_app

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class Ds4TouchGestureStateTest {
    private val region = Ds4TouchGestureState.Region(10f, 20f, 110f, 70f, 8f)

    @Test
    fun ownsTwoStableSlotsClampsEdgesAndIgnoresThirdPointer() {
        val samples = mutableListOf<TouchSampleV1Wire>()
        val state = Ds4TouchGestureState(samples::add)
        state.configure(region)
        assertTrue(state.down(10, 10f, 20f, 0))
        assertTrue(state.down(11, 110f, 70f, 1_000))
        assertFalse(state.down(12, 50f, 40f, 2_000))
        state.move(10, -20f, 100f, 3_000)
        state.up(10, -20f, 100f, 4_000)

        assertEquals(0, samples[0].slot1.trackingId)
        assertEquals(1, samples[1].slot2.trackingId)
        assertEquals(1, samples[2].slot2.trackingId)
        assertEquals(0, samples[2].slot1.x)
        assertEquals(942, samples[2].slot1.y)
        assertFalse(samples.last().slot1.active)
        assertTrue(samples.last().slot2.active)
        assertFalse(state.owns(12))
    }

    @Test
    fun tapPulsesForAtLeast32msAndNewTouchDoesNotExtendIt() {
        val samples = mutableListOf<TouchSampleV1Wire>()
        val state = Ds4TouchGestureState(samples::add)
        state.configure(region)
        state.down(1, 30f, 30f, 0)
        state.up(1, 30f, 30f, 100_000)
        assertTrue(samples.last().touchpadButtonDown)
        state.down(2, 40f, 30f, 110_000)
        state.tick(131_999)
        assertTrue(samples.last().touchpadButtonDown)
        state.tick(132_000)
        assertFalse(samples.last().touchpadButtonDown)
    }

    @Test
    fun longPressAndSecondFingerRulesMatchTheContract() {
        val samples = mutableListOf<TouchSampleV1Wire>()
        val state = Ds4TouchGestureState(samples::add)
        state.configure(region)
        state.down(1, 30f, 30f, 0)
        state.down(2, 40f, 30f, 100_000)
        state.up(2, 40f, 30f, 120_000)
        state.up(1, 30f, 30f, 150_000)
        assertTrue(samples.none { it.touchpadButtonDown })

        state.down(3, 30f, 30f, 1_000_000)
        state.tick(1_350_000)
        assertTrue(samples.last().touchpadButtonDown)
        state.down(4, 40f, 30f, 1_360_000)
        assertTrue(samples.last().touchpadButtonDown)
        state.up(3, 30f, 30f, 1_370_000)
        assertFalse(samples.last().touchpadButtonDown)
    }

    @Test
    fun movementCancelsTapKeepaliveIsBoundedAndForceReleaseWins() {
        val samples = mutableListOf<TouchSampleV1Wire>()
        val state = Ds4TouchGestureState(samples::add)
        state.configure(region, Ds4TouchGestureState.BLE_KEEPALIVE_MICROS)
        state.down(1, 30f, 30f, 0)
        state.move(1, 39f, 30f, 10_000)
        state.tick(29_999)
        val beforeKeepalive = samples.size
        state.tick(40_000)
        assertEquals(beforeKeepalive + 1, samples.size)
        state.up(1, 39f, 30f, 100_000)
        assertFalse(samples.last().touchpadButtonDown)
        state.forceRelease(101_000)
        assertTrue(samples.last().forceRelease)
        assertFalse(samples.last().slot1.active)
        assertFalse(samples.last().slot2.active)
    }

    @Test
    fun trackingIdWrapsWithoutChangingSurvivingSlot() {
        val samples = mutableListOf<TouchSampleV1Wire>()
        val trackingIds = mutableListOf<Int>()
        val state = Ds4TouchGestureState(samples::add)
        state.configure(region)
        repeat(129) { index ->
            val pointer = index + 1
            state.down(pointer, 30f, 30f, index * 1_000L)
            trackingIds += samples.last().slot1.trackingId
            state.up(pointer, 50f, 30f, index * 1_000L + 500)
            state.tick(index * 1_000L + 40_000)
        }
        assertEquals(0, trackingIds.first())
        assertEquals(127, trackingIds[127])
        assertEquals(0, trackingIds[128])
    }
}
