package com.nexuspad.nexuspad_app

import android.content.Context
import android.os.Build
import android.os.CombinedVibration
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import kotlin.math.roundToInt
import kotlin.math.sqrt

object GameRumbleEngine {
    private const val MIN_LEASE_MS = 20
    private const val MAX_LEASE_MS = 250

    private val lock = Any()
    private val watchdog = Handler(Looper.getMainLooper())
    private var appContext: Context? = null
    private var enabled = true
    private var lastSequence: Int? = null
    private var watchdogGeneration = 0L
    private var watchdogRunnable: Runnable? = null

    fun initialize(context: Context) {
        synchronized(lock) {
            appContext = context.applicationContext
        }
    }

    fun setEnabled(value: Boolean) {
        synchronized(lock) {
            enabled = value
            if (!value) stopLocked(resetSequence = true)
        }
    }

    fun beginSession(value: Boolean) {
        synchronized(lock) {
            stopLocked(resetSequence = true)
            enabled = value
        }
    }

    fun apply(large: Int, small: Int, leaseMs: Int, sequence: Int) {
        synchronized(lock) {
            if (!enabled) {
                return
            }

            val normalizedSequence = sequence and 0xFF
            val previous = lastSequence
            if (previous != null) {
                val delta = (normalizedSequence - previous) and 0xFF
                if (delta == 0 || delta > 127) {
                    return
                }
            }
            lastSequence = normalizedSequence

            val safeLarge = large.coerceIn(0, 255)
            val safeSmall = small.coerceIn(0, 255)
            if ((safeLarge == 0 && safeSmall == 0) || leaseMs <= 0) {
                stopLocked(resetSequence = false)
                return
            }

            val safeLease = leaseMs.coerceIn(MIN_LEASE_MS, MAX_LEASE_MS)
            vibrateLocked(safeLarge, safeSmall, safeLease)
            scheduleWatchdogLocked(safeLease)
        }
    }

    fun stop(resetSequence: Boolean = true) {
        synchronized(lock) {
            stopLocked(resetSequence)
        }
    }

    private fun vibrateLocked(large: Int, small: Int, durationMs: Int) {
        val context = appContext ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val manager = context.getSystemService(VibratorManager::class.java) ?: return
            val ids = manager.vibratorIds
            if (ids.size >= 2) {
                val combination = CombinedVibration.startParallel()
                if (large > 0) {
                    combination.addVibrator(
                        ids[0],
                        oneShot(manager.getVibrator(ids[0]), durationMs, large),
                    )
                }
                if (small > 0) {
                    combination.addVibrator(
                        ids[1],
                        oneShot(manager.getVibrator(ids[1]), durationMs, small),
                    )
                }
                manager.vibrate(combination.combine())
                return
            }
            val amplitude = singleMotorAmplitude(large, small)
            val vibrator = manager.defaultVibrator
            vibrator.vibrate(oneShot(vibrator, durationMs, amplitude))
            return
        }

        @Suppress("DEPRECATION")
        val vibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            vibrator.vibrate(oneShot(vibrator, durationMs, singleMotorAmplitude(large, small)))
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(durationMs.toLong())
        }
    }

    private fun oneShot(vibrator: Vibrator, durationMs: Int, amplitude: Int): VibrationEffect {
        val resolvedAmplitude = if (vibrator.hasAmplitudeControl()) {
            amplitude.coerceIn(1, 255)
        } else {
            VibrationEffect.DEFAULT_AMPLITUDE
        }
        return VibrationEffect.createOneShot(durationMs.toLong(), resolvedAmplitude)
    }

    private fun singleMotorAmplitude(large: Int, small: Int): Int {
        val largeEnergy = large / 255.0
        val smallEnergy = small / 255.0
        return (sqrt(0.72 * largeEnergy * largeEnergy + 0.28 * smallEnergy * smallEnergy) * 255.0)
            .roundToInt()
            .coerceIn(1, 255)
    }

    private fun scheduleWatchdogLocked(leaseMs: Int) {
        watchdogRunnable?.let(watchdog::removeCallbacks)
        val generation = ++watchdogGeneration
        val runnable = Runnable {
            synchronized(lock) {
                if (generation == watchdogGeneration) {
                    stopLocked(resetSequence = false)
                }
            }
        }
        watchdogRunnable = runnable
        watchdog.postDelayed(runnable, leaseMs.toLong())
    }

    private fun stopLocked(resetSequence: Boolean) {
        watchdogGeneration++
        watchdogRunnable?.let(watchdog::removeCallbacks)
        watchdogRunnable = null
        if (resetSequence) lastSequence = null

        val context = appContext ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(VibratorManager::class.java)?.cancel()
        } else {
            @Suppress("DEPRECATION")
            (context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator)?.cancel()
        }
    }
}
