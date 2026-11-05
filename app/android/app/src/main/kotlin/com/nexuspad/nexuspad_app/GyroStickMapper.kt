package com.nexuspad.nexuspad_app

import kotlin.math.pow
import kotlin.math.sqrt

internal data class StickVector(val x: Float, val y: Float) {
    val magnitude: Float get() = sqrt(x * x + y * y)
}

internal data class GyroStickSettings(
    val sensitivityX: Float = 1f,
    val sensitivityY: Float = 1f,
    val invertX: Boolean = false,
    val invertY: Boolean = false,
    val deadzone: Float = 0.025f,
    val stickAntiDeadzone: Float = 0f,
    val responseExponent: Float = 1f,
)

internal object GyroStickMapper {
    fun mapAngularVelocity(
        horizontalRadPerSecond: Float,
        verticalRadPerSecond: Float,
        settings: GyroStickSettings,
    ): StickVector {
        val xSign = if (settings.invertX) -1f else 1f
        val ySign = if (settings.invertY) -1f else 1f
        val raw = StickVector(
            horizontalRadPerSecond * settings.sensitivityX.coerceAtLeast(0f) * xSign,
            verticalRadPerSecond * settings.sensitivityY.coerceAtLeast(0f) * ySign,
        )
        val magnitude = raw.magnitude
        val deadzone = settings.deadzone.coerceIn(0f, 0.99f)
        if (magnitude <= deadzone || magnitude == 0f) return StickVector(0f, 0f)

        val normalizedMagnitude = ((magnitude - deadzone) / (1f - deadzone)).coerceIn(0f, 1f)
        val curvedMagnitude = normalizedMagnitude.toDouble()
            .pow(settings.responseExponent.coerceIn(0.25f, 4f).toDouble())
            .toFloat()
        val antiDeadzone = settings.stickAntiDeadzone.coerceIn(0f, 0.95f)
        val outputMagnitude = antiDeadzone + (1f - antiDeadzone) * curvedMagnitude
        val scale = outputMagnitude / magnitude
        return StickVector(raw.x * scale, raw.y * scale)
    }

    fun fuse(manual: StickVector, gyro: StickVector): StickVector {
        if (gyro.x == 0f && gyro.y == 0f) return manual
        return radialClamp(StickVector(manual.x + gyro.x, manual.y + gyro.y))
    }

    fun radialClamp(value: StickVector): StickVector {
        val magnitude = value.magnitude
        if (magnitude <= 1f || magnitude == 0f) return value
        return StickVector(value.x / magnitude, value.y / magnitude)
    }
}
