package com.nexuspad.nexuspad_app

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals

class WifiUdpFastPathTest {
    @Test
    fun udpEnvelopeMatchesRustGoldenVector() {
        val token = ByteArray(16) { index -> (index * 0x11).toByte() }
        val gamepad = byteArrayOf(0x03, 0x00, 0x01, 0x7f)
        val motion = byteArrayOf(0x06, 0x00, 0x01, 0x55)
        val touch = byteArrayOf(0x09, 0x00, 0x01, 0x33)
        val encoded = WifiUdpFastPath.encodePacket(
            token = token,
            sequence = 0x01020304,
            sampleTimeMicros = 0x0102030405060708,
            gamepad = gamepad,
            motion = motion,
            touch = touch,
        )

        assertEquals(44, encoded.size)
        assertContentEquals(byteArrayOf(0x4e, 0x50, 0x01, 0x07), encoded.copyOfRange(0, 4))
        assertContentEquals(token, encoded.copyOfRange(4, 20))
        assertContentEquals(byteArrayOf(1, 2, 3, 4), encoded.copyOfRange(20, 24))
        assertContentEquals(
            byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8),
            encoded.copyOfRange(24, 32),
        )
        assertContentEquals(gamepad + motion + touch, encoded.copyOfRange(32, encoded.size))
    }
}
