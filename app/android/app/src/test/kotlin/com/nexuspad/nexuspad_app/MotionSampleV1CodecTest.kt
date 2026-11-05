package com.nexuspad.nexuspad_app

import kotlin.test.Test
import kotlin.test.assertContentEquals

class MotionSampleV1CodecTest {
    @Test
    fun matchesCrossLanguageGoldenVector() {
        val encoded = MotionSampleV1Codec.encodeTlv(
            MotionSampleV1Wire(
                sequence = 0x01020304u,
                sampleTimeMicros = 0x0102030405060708uL,
                gyroX = 1.0,
                gyroY = -0.5,
                gyroZ = 0.25,
                accelX = 9.8125,
                accelY = -4.0,
                accelZ = 0.5,
                calibration = 2,
                precision = 1,
            ),
        )

        assertContentEquals(
            byteArrayOf(
                0x06, 0x00, 0x1c, 0x01, 0x03, 0x01, 0x02, 0x03, 0x04,
                0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
                0x10, 0x00, 0xf8.toByte(), 0x00, 0x04, 0x00,
                0x09, 0xd0.toByte(), 0xfc.toByte(), 0x00, 0x00, 0x80.toByte(),
                0x02, 0x01,
            ),
            encoded,
        )
    }
}
