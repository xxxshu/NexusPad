package com.nexuspad.nexuspad_app

import kotlin.math.sqrt
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class GyroStickMapperTest {
    private val linear = GyroStickSettings(deadzone = 0f)

    @Test
    fun zeroGyroPreservesManualStickExactly() {
        val manual = StickVector(0.37f, -0.82f)
        assertEquals(manual, GyroStickMapper.fuse(manual, StickVector(0f, 0f)))
    }

    @Test
    fun sameDirectionAddsAndOppositeDirectionCancels() {
        assertVector(0.75f, 0f, GyroStickMapper.fuse(StickVector(0.5f, 0f), StickVector(0.25f, 0f)))
        assertVector(0.25f, 0f, GyroStickMapper.fuse(StickVector(0.5f, 0f), StickVector(-0.25f, 0f)))
    }

    @Test
    fun orthogonalInputsComposeAndSaturationPreservesDirection() {
        assertVector(0.5f, 0.5f, GyroStickMapper.fuse(StickVector(0.5f, 0f), StickVector(0f, 0.5f)))

        val saturated = GyroStickMapper.fuse(StickVector(0.8f, 0f), StickVector(0.8f, 0.8f))
        assertEquals(1f, saturated.magnitude, 0.0001f)
        assertEquals(2f, saturated.x / saturated.y, 0.0001f)
    }

    @Test
    fun mappingAppliesDeadzoneSensitivityInversionAndAntiDeadzone() {
        val dead = GyroStickMapper.mapAngularVelocity(0.02f, 0f, GyroStickSettings(deadzone = 0.03f))
        assertVector(0f, 0f, dead)

        val mapped = GyroStickMapper.mapAngularVelocity(
            0.5f,
            0.25f,
            GyroStickSettings(
                sensitivityX = 2f,
                sensitivityY = 2f,
                invertY = true,
                deadzone = 0f,
                stickAntiDeadzone = 0.1f,
            ),
        )
        assertTrue(mapped.x > 0f)
        assertTrue(mapped.y < 0f)
        assertEquals(1f, mapped.magnitude, 0.0001f)
    }

    @Test
    fun responseCurveChangesLowSpeedMagnitudeWithoutChangingDirection() {
        val precision = GyroStickMapper.mapAngularVelocity(
            0.25f,
            0.25f,
            linear.copy(responseExponent = 1.35f),
        )
        val aggressive = GyroStickMapper.mapAngularVelocity(
            0.25f,
            0.25f,
            linear.copy(responseExponent = 0.75f),
        )
        assertTrue(precision.magnitude < aggressive.magnitude)
        assertEquals(1f, precision.x / precision.y, 0.0001f)
        assertEquals(1f, aggressive.x / aggressive.y, 0.0001f)
    }

    private fun assertVector(expectedX: Float, expectedY: Float, actual: StickVector) {
        assertEquals(expectedX, actual.x, 0.0001f)
        assertEquals(expectedY, actual.y, 0.0001f)
        assertTrue(actual.magnitude <= sqrt(2f) + 0.0001f)
    }
}
