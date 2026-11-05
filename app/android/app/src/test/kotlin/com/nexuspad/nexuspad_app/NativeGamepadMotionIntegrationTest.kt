package com.nexuspad.nexuspad_app

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class NativeGamepadMotionIntegrationTest {
    @Test
    fun rightStickModePublishesFusedGamepadSnapshot() {
        val gamepadFrames = mutableListOf<ByteArray>()
        val fastPath = NativeGamepadFastPath(gamepadFrames::add, { }, { }, { })
        assertTrue(fastPath.configure(config("xbox", "right_stick")))
        fastPath.setEnabled(true)

        fastPath.handleMotion(sample(gyroY = 0.5))

        val frame = gamepadFrames.single()
        assertEquals(0x03, frame[0].toInt())
        assertTrue(readI16(frame, 7) > 0)
        assertEquals(2, frame[15].toInt())
    }

    @Test
    fun ds4MotionPublishesOnlyForDualShock4Configuration() {
        val psMotion = mutableListOf<ByteArray>()
        val ps = NativeGamepadFastPath({ }, psMotion::add, { }, { })
        assertTrue(ps.configure(config("ps", "ds4_motion")))
        assertTrue(ps.requiresMotionSampling())
        ps.setEnabled(true)
        ps.handleMotion(sample(gyroY = 0.5))
        assertEquals(0x06, psMotion.single()[0].toInt())

        val xboxMotion = mutableListOf<ByteArray>()
        val xbox = NativeGamepadFastPath({ }, xboxMotion::add, { }, { })
        assertTrue(xbox.configure(config("xbox", "ds4_motion")))
        assertFalse(xbox.requiresMotionSampling())
        xbox.setEnabled(true)
        xbox.handleMotion(sample(gyroY = 0.5))
        assertTrue(xboxMotion.isEmpty())
    }

    private fun config(gamepadType: String, gyroMode: String): Map<String, Any> = mapOf(
        "gamepadType" to gamepadType,
        "coordinateSpace" to "flutterLogical",
        "devicePixelRatio" to 1.0,
        "sticks" to listOf(
            mapOf(
                "id" to "right",
                "cx" to 100.0,
                "cy" to 100.0,
                "maxR" to 50.0,
                "activationR" to 100.0,
            ),
        ),
        "gyro" to mapOf(
            "mode" to gyroMode,
            "sensitivityX" to 1.0,
            "sensitivityY" to 1.0,
            "deadzone" to 0.0,
            "stickAntiDeadzone" to 0.0,
            "responseExponent" to 1.0,
        ),
    )

    private fun sample(gyroY: Double) = MotionSampleV1Wire(
        sequence = 1u,
        sampleTimeMicros = 1000uL,
        gyroX = 0.0,
        gyroY = gyroY,
        gyroZ = 0.0,
        accelX = 0.0,
        accelY = 0.0,
        accelZ = 9.8125,
    )

    private fun readI16(frame: ByteArray, offset: Int): Int {
        return ((frame[offset].toInt() and 0xff) shl 8 or
            (frame[offset + 1].toInt() and 0xff)).toShort().toInt()
    }
}
