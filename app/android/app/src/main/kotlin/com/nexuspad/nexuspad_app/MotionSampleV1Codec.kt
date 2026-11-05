package com.nexuspad.nexuspad_app

import kotlin.math.roundToInt

internal data class MotionSampleV1Wire(
    val sequence: UInt,
    val sampleTimeMicros: ULong,
    val gyroX: Double,
    val gyroY: Double,
    val gyroZ: Double,
    val accelX: Double,
    val accelY: Double,
    val accelZ: Double,
    val flags: Int = FLAG_GYROSCOPE or FLAG_ACCELEROMETER,
    val calibration: Int = 0,
    val precision: Int = 0,
) {
    companion object {
        const val FLAG_GYROSCOPE = 1 shl 0
        const val FLAG_ACCELEROMETER = 1 shl 1
    }
}

internal object MotionSampleV1Codec {
    const val VERSION = 1
    const val FRAME_TYPE = 0x06
    const val PAYLOAD_LENGTH = 28
    private const val GYRO_SCALE = 4096.0
    private const val ACCELERATION_SCALE = 256.0

    fun encodeTlv(sample: MotionSampleV1Wire): ByteArray {
        val frame = ByteArray(3 + PAYLOAD_LENGTH)
        frame[0] = FRAME_TYPE.toByte()
        putU16(frame, 1, PAYLOAD_LENGTH)
        frame[3] = VERSION.toByte()
        frame[4] = sample.flags.toByte()
        putU32(frame, 5, sample.sequence)
        putU64(frame, 9, sample.sampleTimeMicros)
        putI16(frame, 17, fixed16(sample.gyroX, GYRO_SCALE))
        putI16(frame, 19, fixed16(sample.gyroY, GYRO_SCALE))
        putI16(frame, 21, fixed16(sample.gyroZ, GYRO_SCALE))
        putI16(frame, 23, fixed16(sample.accelX, ACCELERATION_SCALE))
        putI16(frame, 25, fixed16(sample.accelY, ACCELERATION_SCALE))
        putI16(frame, 27, fixed16(sample.accelZ, ACCELERATION_SCALE))
        frame[29] = sample.calibration.toByte()
        frame[30] = sample.precision.toByte()
        return frame
    }

    private fun fixed16(value: Double, scale: Double): Int {
        return (value * scale).roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
    }

    private fun putU16(target: ByteArray, offset: Int, value: Int) {
        target[offset] = ((value ushr 8) and 0xff).toByte()
        target[offset + 1] = (value and 0xff).toByte()
    }

    private fun putI16(target: ByteArray, offset: Int, value: Int) {
        putU16(target, offset, value and 0xffff)
    }

    private fun putU32(target: ByteArray, offset: Int, value: UInt) {
        for (index in 0 until 4) {
            target[offset + index] = ((value shr ((3 - index) * 8)) and 0xffu).toByte()
        }
    }

    private fun putU64(target: ByteArray, offset: Int, value: ULong) {
        for (index in 0 until 8) {
            target[offset + index] = ((value shr ((7 - index) * 8)) and 0xffuL).toByte()
        }
    }
}
