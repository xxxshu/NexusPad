package com.nexuspad.nexuspad_app

import kotlin.math.sqrt

internal data class MotionVector3(val x: Float, val y: Float, val z: Float) {
    val magnitude: Float get() = sqrt(x * x + y * y + z * z)

    operator fun minus(other: MotionVector3) = MotionVector3(
        x - other.x,
        y - other.y,
        z - other.z,
    )

    operator fun plus(other: MotionVector3) = MotionVector3(
        x + other.x,
        y + other.y,
        z + other.z,
    )

    operator fun times(scale: Float) = MotionVector3(x * scale, y * scale, z * scale)
}

internal class GyroSignalProcessor(
    private val calibrationSamples: Int = 48,
    private val stationaryMeanLimit: Float = 0.15f,
    private val stationaryVarianceLimit: Float = 0.0004f,
    private val maxAngularVelocity: Float = 20f,
) {
    private val calibrationWindow = ArrayList<MotionVector3>(calibrationSamples)
    private var smoothed = MotionVector3(0f, 0f, 0f)
    private var hasOutput = false

    var bias = MotionVector3(0f, 0f, 0f)
        private set
    var calibrated = false
        private set

    fun reset() {
        calibrationWindow.clear()
        smoothed = MotionVector3(0f, 0f, 0f)
        hasOutput = false
        bias = MotionVector3(0f, 0f, 0f)
        calibrated = false
    }

    fun process(rawValue: MotionVector3): MotionVector3 {
        val raw = clampMagnitude(rawValue, maxAngularVelocity)
        observeForBias(raw)
        val corrected = raw - bias
        val alpha = (0.35f + (corrected.magnitude / 3f).coerceIn(0f, 1f) * 0.55f)
        smoothed = if (hasOutput) {
            smoothed * (1f - alpha) + corrected * alpha
        } else {
            hasOutput = true
            corrected
        }
        return smoothed
    }

    private fun observeForBias(value: MotionVector3) {
        calibrationWindow += value
        if (calibrationWindow.size < calibrationSamples) return
        val mean = mean(calibrationWindow)
        val variance = variance(calibrationWindow, mean)
        val stationary = mean.magnitude <= stationaryMeanLimit &&
            variance.x <= stationaryVarianceLimit &&
            variance.y <= stationaryVarianceLimit &&
            variance.z <= stationaryVarianceLimit
        if (stationary) {
            bias = if (calibrated) {
                bias * 0.98f + mean * 0.02f
            } else {
                mean
            }
            calibrated = true
        }
        calibrationWindow.clear()
    }

    private fun mean(values: List<MotionVector3>): MotionVector3 {
        var sum = MotionVector3(0f, 0f, 0f)
        for (value in values) sum += value
        return sum * (1f / values.size)
    }

    private fun variance(values: List<MotionVector3>, mean: MotionVector3): MotionVector3 {
        var x = 0f
        var y = 0f
        var z = 0f
        for (value in values) {
            val delta = value - mean
            x += delta.x * delta.x
            y += delta.y * delta.y
            z += delta.z * delta.z
        }
        val divisor = 1f / values.size
        return MotionVector3(x * divisor, y * divisor, z * divisor)
    }

    private fun clampMagnitude(value: MotionVector3, maximum: Float): MotionVector3 {
        val magnitude = value.magnitude
        if (magnitude <= maximum || magnitude == 0f) return value
        return value * (maximum / magnitude)
    }
}
