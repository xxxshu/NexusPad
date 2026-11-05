package com.nexuspad.nexuspad_app

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import java.util.concurrent.atomic.AtomicBoolean

internal data class MotionSamplerStats(
    val sampleCount: Long,
    val measuredGyroHz: Double,
    val firstTimestampNanos: Long,
    val latestTimestampNanos: Long,
)

internal class AndroidMotionSampler(
    context: Context,
    private val rotationProvider: () -> Int,
    private val onSample: (MotionSampleV1Wire) -> Unit,
) : SensorEventListener {
    private val sensorManager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val gyroscope = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE_UNCALIBRATED)
        ?: sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
    private val accelerometer = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER_UNCALIBRATED)
        ?: sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
    private val running = AtomicBoolean(false)
    private var sensorThread: HandlerThread? = null
    private var sequence = 0u
    private var latestAcceleration: FloatArray? = null
    private var sampleCount = 0L
    private var firstTimestampNanos = 0L
    private var latestTimestampNanos = 0L

    val isAvailable: Boolean get() = gyroscope != null

    @Synchronized
    fun start(): Boolean {
        if (running.get()) return true
        val gyro = gyroscope ?: return false
        val thread = HandlerThread("NPMotionSampler", Process.THREAD_PRIORITY_URGENT_DISPLAY)
        thread.start()
        val handler = Handler(thread.looper)
        latestAcceleration = null
        sequence = 0u
        sampleCount = 0
        firstTimestampNanos = 0
        latestTimestampNanos = 0
        running.set(true)
        accelerometer?.let {
            sensorManager.registerListener(this, it, 0, 0, handler)
        }
        val registered = sensorManager.registerListener(this, gyro, 0, 0, handler)
        if (!registered) {
            running.set(false)
            sensorManager.unregisterListener(this)
            thread.quitSafely()
            return false
        }
        sensorThread = thread
        return true
    }

    @Synchronized
    fun stop() {
        if (!running.getAndSet(false)) return
        sensorManager.unregisterListener(this)
        sensorThread?.quitSafely()
        sensorThread = null
        latestAcceleration = null
    }

    @Synchronized
    fun stats(): MotionSamplerStats {
        val elapsedNanos = latestTimestampNanos - firstTimestampNanos
        val measuredHz = if (sampleCount > 1 && elapsedNanos > 0) {
            (sampleCount - 1).toDouble() * 1_000_000_000.0 / elapsedNanos.toDouble()
        } else {
            0.0
        }
        return MotionSamplerStats(sampleCount, measuredHz, firstTimestampNanos, latestTimestampNanos)
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (!running.get()) return
        val rotation = rotationProvider()
        when (event.sensor.type) {
            Sensor.TYPE_ACCELEROMETER,
            Sensor.TYPE_ACCELEROMETER_UNCALIBRATED,
            -> latestAcceleration = transformToScreen(event.values, rotation)

            Sensor.TYPE_GYROSCOPE,
            Sensor.TYPE_GYROSCOPE_UNCALIBRATED,
            -> {
                val gyro = transformToScreen(event.values, rotation)
                val acceleration = latestAcceleration
                val flags = MotionSampleV1Wire.FLAG_GYROSCOPE or if (acceleration != null) {
                    MotionSampleV1Wire.FLAG_ACCELEROMETER
                } else {
                    0
                }
                sequence += 1u
                synchronized(this) {
                    if (firstTimestampNanos == 0L) firstTimestampNanos = event.timestamp
                    latestTimestampNanos = event.timestamp
                    sampleCount += 1
                }
                onSample(
                    MotionSampleV1Wire(
                        sequence = sequence,
                        sampleTimeMicros = (event.timestamp / 1_000L).toULong(),
                        gyroX = gyro[0].toDouble(),
                        gyroY = gyro[1].toDouble(),
                        gyroZ = gyro[2].toDouble(),
                        accelX = acceleration?.get(0)?.toDouble() ?: 0.0,
                        accelY = acceleration?.get(1)?.toDouble() ?: 0.0,
                        accelZ = acceleration?.get(2)?.toDouble() ?: 0.0,
                        flags = flags,
                    ),
                )
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    companion object {
        const val ROTATION_0 = 0
        const val ROTATION_90 = 1
        const val ROTATION_180 = 2
        const val ROTATION_270 = 3

        fun transformToScreen(values: FloatArray, rotation: Int): FloatArray {
            val x = values.getOrElse(0) { 0f }
            val y = values.getOrElse(1) { 0f }
            val z = values.getOrElse(2) { 0f }
            return when (rotation) {
                ROTATION_90 -> floatArrayOf(y, -x, z)
                ROTATION_180 -> floatArrayOf(-x, -y, z)
                ROTATION_270 -> floatArrayOf(-y, x, z)
                else -> floatArrayOf(x, y, z)
            }
        }
    }
}
