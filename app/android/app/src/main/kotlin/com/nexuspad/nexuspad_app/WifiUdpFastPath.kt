package com.nexuspad.nexuspad_app

import android.os.Process
import android.os.SystemClock
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

internal class WifiUdpFastPath {
    companion object {
        private const val PERIOD_NANOS = 4_000_000L
        private const val HEADER_SIZE = 32

        internal fun encodePacket(
            token: ByteArray,
            sequence: Int,
            sampleTimeMicros: Long,
            gamepad: ByteArray,
            motion: ByteArray?,
            touch: ByteArray? = null,
        ): ByteArray {
            require(token.size == 16)
            val result = ByteArray(
                HEADER_SIZE + gamepad.size + (motion?.size ?: 0) + (touch?.size ?: 0),
            )
            result[0] = 0x4e
            result[1] = 0x50
            result[2] = 0x01
            result[3] = (0x01 or if (motion == null) 0 else 0x02 or if (touch == null) 0 else 0x04).toByte()
            token.copyInto(result, destinationOffset = 4)
            putU32(result, 20, sequence)
            putU64(result, 24, sampleTimeMicros)
            gamepad.copyInto(result, destinationOffset = HEADER_SIZE)
            motion?.copyInto(result, destinationOffset = HEADER_SIZE + gamepad.size)
            touch?.copyInto(
                result,
                destinationOffset = HEADER_SIZE + gamepad.size + (motion?.size ?: 0),
            )
            return result
        }

        private fun putU32(target: ByteArray, offset: Int, value: Int) {
            for (index in 0 until 4) {
                target[offset + index] = (value ushr ((3 - index) * 8)).toByte()
            }
        }

        private fun putU64(target: ByteArray, offset: Int, value: Long) {
            for (index in 0 until 8) {
                target[offset + index] = (value ushr ((7 - index) * 8)).toByte()
            }
        }
    }

    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    private val lock = java.lang.Object()
    private var socket: DatagramSocket? = null
    private var token = ByteArray(16)
    private var latestGamepad: ByteArray? = null
    private var latestMotion: ByteArray? = null
    private var latestTouch: ByteArray? = null
    private var sequence = 0
    private var running = false
    private var worker: Thread? = null

    fun configure(host: String, port: Int, tokenHex: String): Boolean {
        val decodedToken = decodeToken(tokenHex) ?: return false
        if (port !in 1..65535) return false
        stop()

        val nextSocket = try {
            DatagramSocket().apply { connect(InetAddress.getByName(host), port) }
        } catch (_: Exception) {
            return false
        }
        synchronized(lock) {
            socket = nextSocket
            token = decodedToken
            latestGamepad = null
            latestMotion = null
            latestTouch = null
            sequence = 0
            running = true
            worker = Thread(::sendLoop, "NPWifiFastTx").apply {
                isDaemon = true
                start()
            }
        }
        return true
    }

    fun publishGamepad(frame: ByteArray): Boolean {
        // v2 帧 = 24B（尾部 8B 时间戳），v1 帧 = 16B；兼容两者。
        if (frame.size < 16 || frame[0].toInt() and 0xff != 0x03) return false
        synchronized(lock) {
            if (!running) return false
            latestGamepad = frame.copyOf()
            if (frame[15].toInt() and 0xff != 0x01) latestMotion = null
            lock.notifyAll()
        }
        return true
    }

    fun publishMotion(frame: ByteArray): Boolean {
        if (frame.size != 31 || frame[0].toInt() and 0xff != 0x06) return false
        synchronized(lock) {
            if (!running || latestGamepad == null) return false
            latestMotion = frame.copyOf()
            lock.notifyAll()
        }
        return true
    }

    fun publishTouch(frame: ByteArray): Boolean {
        if (frame.size != 25 || frame[0].toInt() and 0xff != 0x09) return false
        synchronized(lock) {
            if (!running || latestGamepad == null) return false
            latestTouch = frame.copyOf()
            lock.notifyAll()
        }
        return true
    }

    fun stop() {
        val oldWorker: Thread?
        val oldSocket: DatagramSocket?
        synchronized(lock) {
            running = false
            latestGamepad = null
            latestMotion = null
            latestTouch = null
            oldWorker = worker
            worker = null
            oldSocket = socket
            socket = null
            lock.notifyAll()
        }
        oldSocket?.close()
        if (oldWorker != null && oldWorker !== Thread.currentThread()) {
            try {
                oldWorker.join(250)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }

    private fun sendLoop() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_DISPLAY)
        var nextSendNanos = SystemClock.elapsedRealtimeNanos()
        while (true) {
            val snapshot = synchronized(lock) {
                while (running && latestGamepad == null) lock.wait()
                if (!running) return

                var now = SystemClock.elapsedRealtimeNanos()
                while (running && now < nextSendNanos) {
                    val remaining = nextSendNanos - now
                    lock.wait(remaining / 1_000_000L, (remaining % 1_000_000L).toInt())
                    now = SystemClock.elapsedRealtimeNanos()
                }
                if (!running) return
                Snapshot(
                    socket = socket ?: return,
                    gamepad = latestGamepad ?: return,
                    motion = latestMotion,
                    touch = latestTouch,
                    token = token.copyOf(),
                    sequence = sequence++,
                )
            }

            val datagram = encode(snapshot)
            try {
                snapshot.socket.send(DatagramPacket(datagram, datagram.size))
            } catch (_: Exception) {
                synchronized(lock) {
                    running = false
                    latestGamepad = null
                    latestMotion = null
                    latestTouch = null
                    socket = null
                    lock.notifyAll()
                }
                snapshot.socket.close()
                return
            }

            val afterSend = SystemClock.elapsedRealtimeNanos()
            nextSendNanos += PERIOD_NANOS
            if (nextSendNanos <= afterSend) nextSendNanos = afterSend + PERIOD_NANOS
        }
    }

    private fun encode(snapshot: Snapshot): ByteArray {
        val motion = snapshot.motion
        val touch = snapshot.touch
        return encodePacket(
            token = snapshot.token,
            sequence = snapshot.sequence,
            sampleTimeMicros = touch?.let(::touchTimestampMicros)
                ?: motion?.let(::motionTimestampMicros)
                ?: elapsedMicros(),
            gamepad = snapshot.gamepad,
            motion = motion,
            touch = touch,
        )
    }

    private fun motionTimestampMicros(frame: ByteArray): Long {
        var value = 0L
        for (index in 9..16) value = (value shl 8) or (frame[index].toLong() and 0xff)
        return value
    }

    private fun touchTimestampMicros(frame: ByteArray): Long {
        var value = 0L
        for (index in 9..16) value = (value shl 8) or (frame[index].toLong() and 0xff)
        return value
    }

    private fun elapsedMicros(): Long = SystemClock.elapsedRealtimeNanos() / 1_000L

    private fun decodeToken(value: String): ByteArray? {
        if (value.length != 32) return null
        return ByteArray(16) { index ->
            value.substring(index * 2, index * 2 + 2).toIntOrNull(16)?.toByte() ?: return null
        }
    }

    private data class Snapshot(
        val socket: DatagramSocket,
        val gamepad: ByteArray,
        val motion: ByteArray?,
        val touch: ByteArray?,
        val token: ByteArray,
        val sequence: Int,
    )
}
