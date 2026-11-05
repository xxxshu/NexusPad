package com.nexuspad.nexuspad_app

internal data class Ds4TouchPointV1(
    val active: Boolean,
    val trackingId: Int,
    val x: Int,
    val y: Int,
) {
    fun encode(): ByteArray? {
        if (trackingId !in 0..0x7f || x !in 0..1919 || y !in 0..942) return null
        return byteArrayOf(
            ((if (active) 0 else 0x80) or trackingId).toByte(),
            x.toByte(),
            (((y and 0x0f) shl 4) or ((x ushr 8) and 0x0f)).toByte(),
            (y ushr 4).toByte(),
        )
    }

    companion object {
        fun decode(bytes: ByteArray): Ds4TouchPointV1? {
            if (bytes.size != 4) return null
            val point = Ds4TouchPointV1(
                active = bytes[0].toInt() and 0x80 == 0,
                trackingId = bytes[0].toInt() and 0x7f,
                x = (bytes[1].toInt() and 0xff) or ((bytes[2].toInt() and 0x0f) shl 8),
                y = ((bytes[2].toInt() ushr 4) and 0x0f) or ((bytes[3].toInt() and 0xff) shl 4),
            )
            return if (point.encode() == null) null else point
        }
    }
}

internal data class TouchSampleV1Wire(
    val sequence: UInt,
    val sampleTimeMicros: ULong,
    val slot1: Ds4TouchPointV1,
    val slot2: Ds4TouchPointV1,
    val touchpadButtonDown: Boolean = false,
    val forceRelease: Boolean = false,
)

internal object TouchSampleV1Codec {
    const val VERSION = 1
    const val FRAME_TYPE = 0x09
    const val BLE_FRAME_TYPE = 0x0a
    const val PAYLOAD_LENGTH = 22
    const val BLE_RECORD_LENGTH = 15
    const val FLAG_SLOT_1_ACTIVE = 1 shl 0
    const val FLAG_SLOT_2_ACTIVE = 1 shl 1
    const val FLAG_BUTTON_DOWN = 1 shl 2
    const val FLAG_FORCE_RELEASE = 1 shl 3

    fun encodeTlv(sample: TouchSampleV1Wire): ByteArray? {
        val payload = encodePayload(sample) ?: return null
        return byteArrayOf(FRAME_TYPE.toByte(), 0, PAYLOAD_LENGTH.toByte()) + payload
    }

    fun encodeBle(sample: TouchSampleV1Wire): ByteArray? {
        val payload = encodePayload(sample) ?: return null
        val record = ByteArray(BLE_RECORD_LENGTH)
        record[0] = BLE_FRAME_TYPE.toByte()
        record[1] = VERSION.toByte()
        record[2] = payload[1]
        putU16(record, 3, sample.sequence.toInt() and 0xffff)
        putU16(record, 5, (sample.sampleTimeMicros / 1000uL).toInt() and 0xffff)
        payload.copyInto(record, 7, 14, 18)
        payload.copyInto(record, 11, 18, 22)
        return record
    }

    fun decodePayload(payload: ByteArray): TouchSampleV1Wire? {
        if (payload.size != PAYLOAD_LENGTH || payload[0].toInt() and 0xff != VERSION) return null
        val flags = payload[1].toInt() and 0xff
        if (flags and 0xf0 != 0) return null
        val slot1 = Ds4TouchPointV1.decode(payload.copyOfRange(14, 18)) ?: return null
        val slot2 = Ds4TouchPointV1.decode(payload.copyOfRange(18, 22)) ?: return null
        if (slot1.active != (flags and FLAG_SLOT_1_ACTIVE != 0) ||
            slot2.active != (flags and FLAG_SLOT_2_ACTIVE != 0)
        ) return null
        val forceRelease = flags and FLAG_FORCE_RELEASE != 0
        return TouchSampleV1Wire(
            sequence = readU32(payload, 2),
            sampleTimeMicros = readU64(payload, 6),
            slot1 = if (forceRelease) slot1.copy(active = false) else slot1,
            slot2 = if (forceRelease) slot2.copy(active = false) else slot2,
            touchpadButtonDown = !forceRelease && flags and FLAG_BUTTON_DOWN != 0,
            forceRelease = forceRelease,
        )
    }

    private fun encodePayload(sample: TouchSampleV1Wire): ByteArray? {
        val slot1 = sample.slot1.encode() ?: return null
        val slot2 = sample.slot2.encode() ?: return null
        val payload = ByteArray(PAYLOAD_LENGTH)
        payload[0] = VERSION.toByte()
        payload[1] = (
            (if (sample.slot1.active) FLAG_SLOT_1_ACTIVE else 0) or
                (if (sample.slot2.active) FLAG_SLOT_2_ACTIVE else 0) or
                (if (sample.touchpadButtonDown) FLAG_BUTTON_DOWN else 0) or
                (if (sample.forceRelease) FLAG_FORCE_RELEASE else 0)
            ).toByte()
        putU32(payload, 2, sample.sequence)
        putU64(payload, 6, sample.sampleTimeMicros)
        slot1.copyInto(payload, 14)
        slot2.copyInto(payload, 18)
        return payload
    }

    private fun putU16(target: ByteArray, offset: Int, value: Int) {
        target[offset] = (value ushr 8).toByte()
        target[offset + 1] = value.toByte()
    }

    private fun putU32(target: ByteArray, offset: Int, value: UInt) {
        for (index in 0 until 4) target[offset + index] = (value shr ((3 - index) * 8)).toByte()
    }

    private fun putU64(target: ByteArray, offset: Int, value: ULong) {
        for (index in 0 until 8) target[offset + index] = (value shr ((7 - index) * 8)).toByte()
    }

    private fun readU16(source: ByteArray, offset: Int): Int =
        ((source[offset].toInt() and 0xff) shl 8) or (source[offset + 1].toInt() and 0xff)

    private fun readU32(source: ByteArray, offset: Int): UInt {
        var value = 0u
        for (index in 0 until 4) value = (value shl 8) or (source[offset + index].toUInt() and 0xffu)
        return value
    }

    private fun readU64(source: ByteArray, offset: Int): ULong {
        var value = 0uL
        for (index in 0 until 8) value = (value shl 8) or (source[offset + index].toULong() and 0xffuL)
        return value
    }

    class Decoder {
        private var latestSequence: UInt? = null

        fun decode(payload: ByteArray): TouchSampleV1Wire? {
            val sample = decodePayload(payload) ?: return null
            val latest = latestSequence
            if (latest != null) {
                val delta = sample.sequence - latest
                if (delta == 0u || delta >= 0x80000000u) return null
            }
            latestSequence = sample.sequence
            return sample
        }
    }

    class BleDecoder {
        private var latestSequenceLow: Int? = null
        private var extendedSequence = 0u
        private var latestTimeLow: Int? = null
        private var extendedTimeMillis = 0uL

        fun decode(record: ByteArray): TouchSampleV1Wire? {
            if (record.size != BLE_RECORD_LENGTH ||
                record[0].toInt() and 0xff != BLE_FRAME_TYPE ||
                record[1].toInt() and 0xff != VERSION
            ) return null
            val sequenceLow = readU16(record, 3)
            val latestSequenceLow = latestSequenceLow
            val nextSequence = if (latestSequenceLow == null) sequenceLow.toUInt() else {
                val delta = (sequenceLow - latestSequenceLow) and 0xffff
                if (delta == 0 || delta >= 0x8000) return null
                extendedSequence + delta.toUInt()
            }
            val timeLow = readU16(record, 5)
            val latestTimeLowValue = latestTimeLow
            val nextTime = if (latestTimeLowValue == null) timeLow.toULong() else {
                val delta = (timeLow - latestTimeLowValue) and 0xffff
                if (delta >= 0x8000) return null
                extendedTimeMillis + delta.toULong()
            }
            val payload = ByteArray(PAYLOAD_LENGTH)
            payload[0] = VERSION.toByte()
            payload[1] = record[2]
            putU32(payload, 2, nextSequence)
            putU64(payload, 6, nextTime * 1000uL)
            record.copyInto(payload, 14, 7, 11)
            record.copyInto(payload, 18, 11, 15)
            val sample = decodePayload(payload) ?: return null
            this.latestSequenceLow = sequenceLow
            this.extendedSequence = nextSequence
            this.latestTimeLow = timeLow
            this.extendedTimeMillis = nextTime
            return sample
        }
    }
}
