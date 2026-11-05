package com.nexuspad.nexuspad_app

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TouchSampleV1CodecTest {
    private val golden = TouchSampleV1Wire(
        sequence = 0x01020304u,
        sampleTimeMicros = 0x0102030405060708uL,
        slot1 = Ds4TouchPointV1(true, 0x2a, 0x6ab, 0x2cd),
        slot2 = Ds4TouchPointV1(true, 0x7f, 1919, 942),
        touchpadButtonDown = true,
    )

    @Test
    fun matchesCrossLanguageGoldenVectors() {
        assertContentEquals(
            byteArrayOf(
                0x09, 0x00, 0x16, 0x01, 0x07, 0x01, 0x02, 0x03, 0x04,
                0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
                0x2a, 0xab.toByte(), 0xd6.toByte(), 0x2c, 0x7f, 0x7f, 0xe7.toByte(), 0x3a,
            ),
            TouchSampleV1Codec.encodeTlv(golden)!!,
        )
        assertContentEquals(
            byteArrayOf(
                0x0a, 0x01, 0x07, 0x03, 0x04, 0x72, 0x2e,
                0x2a, 0xab.toByte(), 0xd6.toByte(), 0x2c, 0x7f, 0x7f, 0xe7.toByte(), 0x3a,
            ),
            TouchSampleV1Codec.encodeBle(golden)!!,
        )
        val decoded = TouchSampleV1Codec.decodePayload(TouchSampleV1Codec.encodeTlv(golden)!!.copyOfRange(3, 25))!!
        assertEquals(golden, decoded)
    }

    @Test
    fun rejectsMalformedAndNormalizesForceRelease() {
        val payload = TouchSampleV1Codec.encodeTlv(golden)!!.copyOfRange(3, 25)
        assertNull(TouchSampleV1Codec.decodePayload(payload.copyOf(21)))
        val mutations = listOf<(ByteArray) -> Unit>(
            { it[0] = 2 },
            { it[1] = (it[1].toInt() or 0x10).toByte() },
            { it[1] = (it[1].toInt() and 0xfe).toByte() },
            { it[14] = (it[14].toInt() or 0x80).toByte() },
            { it[15] = 0x80.toByte(); it[16] = 0x07; it[17] = 0 },
            { it[19] = 0; it[20] = 0xf0.toByte(); it[21] = 0x3a },
        )
        mutations.forEach { mutate ->
            val bad = payload.copyOf()
            mutate(bad)
            assertNull(TouchSampleV1Codec.decodePayload(bad))
        }

        val force = golden.copy(forceRelease = true)
        val normalized = TouchSampleV1Codec.decodePayload(
            TouchSampleV1Codec.encodeTlv(force)!!.copyOfRange(3, 25),
        )!!
        assertTrue(normalized.forceRelease)
        assertFalse(normalized.slot1.active)
        assertFalse(normalized.slot2.active)
        assertFalse(normalized.touchpadButtonDown)
        assertEquals(golden.slot1.trackingId, normalized.slot1.trackingId)
    }

    @Test
    fun sequenceDecodersHandleWrapAndRejectOldRecords() {
        val standard = TouchSampleV1Codec.Decoder()
        fun payload(sequence: UInt, time: ULong) = TouchSampleV1Codec.encodeTlv(
            golden.copy(sequence = sequence, sampleTimeMicros = time),
        )!!.copyOfRange(3, 25)
        assertEquals(0xffffffffu, standard.decode(payload(0xffffffffu, 1u))!!.sequence)
        assertNull(standard.decode(payload(0xffffffffu, 1u)))
        assertEquals(0u, standard.decode(payload(0u, 2u))!!.sequence)
        assertNull(standard.decode(payload(0xffffffffu, 1u)))

        val ble = TouchSampleV1Codec.BleDecoder()
        fun record(sequence: UInt, time: ULong) = TouchSampleV1Codec.encodeBle(
            golden.copy(sequence = sequence, sampleTimeMicros = time),
        )!!
        assertEquals(0xffffu, ble.decode(record(0xffffu, 0xffffuL * 1000uL))!!.sequence)
        assertNull(ble.decode(record(0xffffu, 0xffffuL * 1000uL)))
        assertEquals(0x10000u, ble.decode(record(0u, 0x10000uL * 1000uL))!!.sequence)
        assertNull(ble.decode(record(1u, 0xffffuL * 1000uL)))
        assertNull(ble.decode(record(0xffffu, 0xffffuL * 1000uL)))
    }
}
