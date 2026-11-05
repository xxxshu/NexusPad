package com.nexuspad.nexuspad_app

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class GyroSignalProcessorTest {
    @Test
    fun stationaryStartupEstimatesBiasWithoutBlockingSamples() {
        val processor = GyroSignalProcessor()
        val bias = MotionVector3(0.02f, -0.01f, 0.005f)
        var output = MotionVector3(0f, 0f, 0f)
        repeat(72) { output = processor.process(bias) }

        assertTrue(processor.calibrated)
        assertVector(bias, processor.bias, 0.00001f)
        assertTrue(output.magnitude < 0.001f)
    }

    @Test
    fun movementDuringStartupIsNotMistakenForBias() {
        val processor = GyroSignalProcessor()
        var largestOutput = 0f
        repeat(96) { index ->
            val value = if (index % 2 == 0) 1f else -1f
            largestOutput = maxOf(
                largestOutput,
                processor.process(MotionVector3(value, 0f, 0f)).magnitude,
            )
        }

        assertFalse(processor.calibrated)
        assertVector(MotionVector3(0f, 0f, 0f), processor.bias, 0f)
        assertTrue(largestOutput > 0.5f)
    }

    @Test
    fun outliersAreBoundedWithoutChangingDirection() {
        val processor = GyroSignalProcessor()
        val output = processor.process(MotionVector3(60f, 80f, 0f))
        assertEquals(20f, output.magnitude, 0.0001f)
        assertEquals(0.75f, output.x / output.y, 0.0001f)
    }

    private fun assertVector(expected: MotionVector3, actual: MotionVector3, tolerance: Float) {
        assertEquals(expected.x, actual.x, tolerance)
        assertEquals(expected.y, actual.y, tolerance)
        assertEquals(expected.z, actual.z, tolerance)
    }
}
