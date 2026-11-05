package com.nexuspad.nexuspad_app

import android.os.Build
import android.os.Bundle
import android.os.Process
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.WeakHashMap

class MainActivity : FlutterActivity() {
    companion object {
        @Volatile private var lastRequestedRefreshRate = 0f
        @Volatile private var lastSurfaceFrameRateHz = 0f
        @Volatile private var lastSurfaceRequestCount = 0
        @Volatile private var lastSurfaceRequestOk = 0
        @Volatile private var lastSurfaceRequestErrors = 0
        @Volatile private var lastSurfaceRequestMessage: String? = null

        fun refreshHintSnapshot(): Map<String, Any?> {
            return mapOf(
                "requestedHz" to lastRequestedRefreshRate,
                "surfaceRequestedHz" to lastSurfaceFrameRateHz,
                "surfaceRequests" to lastSurfaceRequestCount,
                "surfaceAccepted" to lastSurfaceRequestOk,
                "surfaceErrors" to lastSurfaceRequestErrors,
                "message" to lastSurfaceRequestMessage,
                "sdk" to Build.VERSION.SDK_INT,
            )
        }

        private fun beginRefreshHintPass(refreshRate: Float) {
            lastRequestedRefreshRate = refreshRate
            lastSurfaceFrameRateHz = 0f
            lastSurfaceRequestCount = 0
            lastSurfaceRequestOk = 0
            lastSurfaceRequestErrors = 0
            lastSurfaceRequestMessage = null
        }

        private fun recordSurfaceFrameRateRequest(success: Boolean, refreshRate: Float, message: String?) {
            lastSurfaceRequestCount += 1
            lastSurfaceFrameRateHz = refreshRate
            if (success) {
                lastSurfaceRequestOk += 1
            } else {
                lastSurfaceRequestErrors += 1
            }
            if (!message.isNullOrBlank()) {
                lastSurfaceRequestMessage = message
            }
        }
    }

    private val surfaceCallbacks = WeakHashMap<SurfaceView, SurfaceHolder.Callback>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyGamePerformanceHints()
    }

    override fun onResume() {
        UsbHostPlugin.setAppBackgroundedForLifecycle(false)
        super.onResume()
        applyGamePerformanceHints()
    }

    override fun onStop() {
        UsbHostPlugin.stopSharedGamepadForLifecycle()
        UsbHostPlugin.setAppBackgroundedForLifecycle(true)
        super.onStop()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            applyGamePerformanceHints()
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(UsbHostPlugin())
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.nexuspad.display")
            .setMethodCallHandler { call, result ->
                if (call.method == "requestHighestRefreshRate") {
                    requestHighestRefreshRate()
                    result.success(refreshHintSnapshot())
                } else {
                    result.notImplemented()
                }
            }
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        try {
            window?.decorView?.requestUnbufferedDispatch(event)
        } catch (_: Exception) {
        }
        UsbHostPlugin.dispatchNativeGamepadTouch(event)
        return super.dispatchTouchEvent(event)
    }

    fun requestHighestRefreshRate() {
        applyGamePerformanceHints()
    }

    private fun applyGamePerformanceHints() {
        applyGamePerformanceHintsNow()

        // Some OEM refresh-rate managers apply their own policy after the
        // window is attached. Re-assert the request a few times without
        // forcing extra Flutter frames or touching the UI animation design.
        try {
            window.decorView.post { applyGamePerformanceHintsNow() }
            window.decorView.postDelayed({ applyGamePerformanceHintsNow() }, 250)
            window.decorView.postDelayed({ applyGamePerformanceHintsNow() }, 1000)
        } catch (_: Exception) {
        }
    }

    private fun applyGamePerformanceHintsNow() {
        try {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            window.decorView.keepScreenOn = true
        } catch (_: Exception) {
        }
        try {
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_DISPLAY)
        } catch (_: Exception) {
        }

        val maxRefresh = highestRefreshRate()
        beginRefreshHintPass(maxRefresh)
        if (maxRefresh > 0f) {
            try {
                val attrs = window.attributes
                attrs.preferredRefreshRate = maxRefresh
                preferredDisplayModeId()?.let { attrs.preferredDisplayModeId = it }
                window.attributes = attrs
                requestFrameRate(window.decorView, maxRefresh)
            } catch (_: Exception) {
            }
        }
    }

    private fun highestRefreshRate(): Float {
        return try {
            supportedDisplayModes()
                .maxOfOrNull { it.refreshRate }
                ?: 0f
        } catch (_: Exception) {
            0f
        }
    }

    private fun preferredDisplayModeId(): Int? {
        return try {
            supportedDisplayModes()
                .maxWithOrNull(
                    compareBy<android.view.Display.Mode> { it.refreshRate }
                        .thenBy { it.physicalWidth * it.physicalHeight }
                )
                ?.modeId
                ?.takeIf { it > 0 }
        } catch (_: Exception) {
            null
        }
    }

    private fun supportedDisplayModes(): Array<android.view.Display.Mode> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.supportedModes ?: emptyArray()
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay.supportedModes
        }
    }

    private fun requestFrameRate(view: View?, refreshRate: Float) {
        if (view == null || refreshRate <= 0f) return
        if (Build.VERSION.SDK_INT >= 35) {
            try {
                view.setRequestedFrameRate(refreshRate)
            } catch (_: Exception) {
            }
        }
        if (view is SurfaceView) {
            registerSurfaceCallback(view)
            requestSurfaceFrameRate(view, refreshRate)
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                requestFrameRate(view.getChildAt(i), refreshRate)
            }
        }
    }

    private fun registerSurfaceCallback(surfaceView: SurfaceView) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        if (surfaceCallbacks.containsKey(surfaceView)) return
        val callback = object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                requestSurfaceFrameRate(surfaceView, highestRefreshRate())
            }

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                requestSurfaceFrameRate(surfaceView, highestRefreshRate())
            }

            override fun surfaceDestroyed(holder: SurfaceHolder) = Unit
        }
        surfaceCallbacks[surfaceView] = callback
        surfaceView.holder.addCallback(callback)
    }

    private fun requestSurfaceFrameRate(surfaceView: SurfaceView, refreshRate: Float) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            recordSurfaceFrameRateRequest(false, refreshRate, "Surface.setFrameRate requires Android 11+")
            return
        }
        try {
            val surface = surfaceView.holder.surface
            if (!surface.isValid) {
                recordSurfaceFrameRateRequest(false, refreshRate, "Surface is not valid yet")
                return
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                surface.setFrameRate(
                    refreshRate,
                    Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                    Surface.CHANGE_FRAME_RATE_ALWAYS,
                )
            } else {
                surface.setFrameRate(refreshRate, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            }
            recordSurfaceFrameRateRequest(true, refreshRate, "Surface.setFrameRate accepted")
        } catch (e: Exception) {
            recordSurfaceFrameRateRequest(
                false,
                refreshRate,
                "${e.javaClass.simpleName}: ${e.message ?: "unknown error"}",
            )
        }
    }
}
