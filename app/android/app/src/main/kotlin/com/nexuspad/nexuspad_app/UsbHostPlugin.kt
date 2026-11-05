package com.nexuspad.nexuspad_app

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import android.view.MotionEvent
import android.view.Surface
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.util.ArrayDeque
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/**
 * USB AOA (Android Open Accessory) 通信插件
 *
 * MethodChannel: com.nexuspad.usb
 *   - getAccessory: 检查已连接的 AOA 设备
 *   - requestPermission: 请求 USB Accessory 权限
 *   - openAccessory: 打开 Accessory 并建立读写流
 *   - writeData: 发送 TLV 帧数据
 *   - close: 关闭连接
 *
 * EventChannel: com.nexuspad.usb/stream
 *   - 接收 TLV 帧数据 (from Bulk In)
 */
class UsbHostPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler,
    ActivityAware, PluginRegistry.NewIntentListener, PluginRegistry.ActivityResultListener {

    companion object {
        init {
            System.loadLibrary("nexuspad_usb_fastpath")
        }

        private const val MAX_PENDING_EVENT_BYTES = 256 * 1024
        private const val TAG = "NexusPadUsb"
        private const val CUSTOM_EDITOR_REQUEST_CODE = 9401
        @Volatile private var activeInstance: UsbHostPlugin? = null

        fun dispatchNativeGamepadTouch(event: MotionEvent) {
            activeInstance?.nativeGamepad?.handle(event)
        }

        fun publishNeutralGamepadFrame(transport: String = "usb"): Boolean {
            val neutral = ByteArray(16)
            neutral[0] = 0x03
            neutral[1] = 0x00
            neutral[2] = 0x0D
            val instance = activeInstance ?: return false
            return if (transport == "usb") {
                instance.writeFrameImmediateForShutdown(neutral)
            } else {
                instance.publishNativeGamepadFrame(neutral, transport)
            }
        }

        fun stopSharedGamepadForLifecycle() {
            activeInstance?.stopSharedGamepadForLifecycleInternal()
        }

        fun setAppBackgroundedForLifecycle(backgrounded: Boolean) {
            activeInstance?.setAppBackgroundedInternal(backgrounded)
        }
    }

    private lateinit var methodChannel: MethodChannel
    private lateinit var gamepadMethodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var context: Context

    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingCustomEditorResult: MethodChannel.Result? = null
    private var usbManager: UsbManager? = null
    private var currentAccessory: UsbAccessory? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    @Volatile private var accessoryFd: ParcelFileDescriptor? = null
    @Volatile private var inputStream: FileInputStream? = null
    @Volatile private var outputStream: FileOutputStream? = null
    private var readThread: Thread? = null
    @Volatile private var nativeTxAvailable = false
    @Volatile private var nativeGamepadTransport = "usb"
    @Volatile private var sharedGamepadActive = false
    @Volatile private var eventSink: EventChannel.EventSink? = null
    private val pendingEventLock = Any()
    private val pendingEventChunks = ArrayDeque<ByteArray>()
    private var pendingEventBytes = 0
    private val mainHandler = Handler(Looper.getMainLooper())
    private val writeExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "NPUsbControlTx").apply { isDaemon = true }
    }
    private var backgroundHeartbeatExecutor: ScheduledExecutorService? = null
    private val downlinkLock = Any()
    private var downlinkBuffer = ByteArray(0)
    private val closeLock = Any()
    private val writeLock = Any()
    @Volatile private var writeGeneration = 0L
    @Volatile private var closing = false
    @Volatile private var writeFaulted = false
    @Volatile private var keepAliveTransport = "none"
    private var lastIntent: Intent? = null
    private var lastAttachAtMs = 0L
    private val nativeGamepad = NativeGamepadFastPath(
        onFrame = { frame -> publishNativeGamepadFrame(frame) },
        onMotionFrame = { frame -> publishNativeMotionFrame(frame) },
        onTouchFrame = { frame -> publishNativeTouchFrame(frame) },
        onVisualState = { frame -> publishNativeVisualState(frame) },
        onRateSample = { hz ->
            // 源采样速率上报（诊断页自证）：投递给 Dart 后随当前传输发出。
            mainHandler.post {
                if (::gamepadMethodChannel.isInitialized) {
                    gamepadMethodChannel.invokeMethod("rateSample", hz)
                }
            }
        },
    )
    private val wifiUdpFastPath = WifiUdpFastPath()
    private val motionSampler by lazy {
        AndroidMotionSampler(
            context,
            rotationProvider = { activity?.display?.rotation ?: Surface.ROTATION_0 },
            onSample = nativeGamepad::handleMotion,
        )
    }

    private external fun nativeStartGamepadTx(fd: Int): Boolean
    private external fun nativeStopGamepadTx()
    private external fun nativeSetGamepadTxEnabled(enabled: Boolean)
    private external fun nativePublishGamepadFrame(frame: ByteArray): Boolean
    private external fun nativePublishMotionFrame(frame: ByteArray): Boolean
    private external fun nativePublishTouchFrame(frame: ByteArray): Boolean

    private val ACTION_USB_PERMISSION = "com.nexuspad.nexuspad_app.USB_PERMISSION"

    private val permissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            if (ACTION_USB_PERMISSION == intent.action) {
                synchronized(this) {
                    val accessory = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(UsbManager.EXTRA_ACCESSORY, UsbAccessory::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(UsbManager.EXTRA_ACCESSORY)
                    }
                    val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
                    val pending = pendingPermissionResult
                    pendingPermissionResult = null
                    if (granted && accessory != null) {
                        currentAccessory = accessory
                        pending?.success(granted)
                    } else {
                        pending?.success(false)
                        // Permission denied — notify via method channel if pending
                    }
                }
            }
        }
    }

    private val accessoryReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            handleAccessoryIntent(intent)
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        activeInstance = this
        context = binding.applicationContext
        GameRumbleEngine.initialize(context)
        usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager

        methodChannel = MethodChannel(binding.binaryMessenger, "com.nexuspad.usb")
        methodChannel.setMethodCallHandler(this)
        gamepadMethodChannel = MethodChannel(binding.binaryMessenger, "com.nexuspad.gamepad/native")
        gamepadMethodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, "com.nexuspad.usb/stream")
        eventChannel.setStreamHandler(this)

        // Register permission receiver
        val filter = IntentFilter(ACTION_USB_PERMISSION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(permissionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(permissionReceiver, filter)
        }

        val accessoryFilter = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_ACCESSORY_ATTACHED)
            addAction(UsbManager.ACTION_USB_ACCESSORY_DETACHED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(accessoryReceiver, accessoryFilter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(accessoryReceiver, accessoryFilter)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        if (activeInstance === this) activeInstance = null
        methodChannel.setMethodCallHandler(null)
        gamepadMethodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        pendingCustomEditorResult?.error("DETACHED", "USB plugin detached while custom editor was open", null)
        pendingCustomEditorResult = null
        pendingPermissionResult?.error("DETACHED", "USB plugin detached", null)
        pendingPermissionResult = null
        motionSampler.stop()
        wifiUdpFastPath.stop()
        closeConnection()
        stopKeepAliveService()
        writeExecutor.shutdownNow()
        try {
            context.unregisterReceiver(permissionReceiver)
        } catch (_: Exception) {}
        try {
            context.unregisterReceiver(accessoryReceiver)
        } catch (_: Exception) {}
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addOnNewIntentListener(this)
        binding.addActivityResultListener(this)
        handleAccessoryIntent(binding.activity.intent)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        onDetachedFromActivity()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onNewIntent(intent: Intent): Boolean {
        activity?.setIntent(intent)
        return handleAccessoryIntent(intent)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != CUSTOM_EDITOR_REQUEST_CODE) return false
        val pending = pendingCustomEditorResult
        pendingCustomEditorResult = null
        if (resultCode == Activity.RESULT_OK) {
            pending?.success(data?.getStringExtra(NativeCustomLayoutEditorActivity.EXTRA_LAYOUT_JSON))
        } else {
            pending?.success(null)
        }
        return true
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getAccessory" -> {
                val accessory = findAccessory()
                if (accessory != null) {
                    result.success(accessoryToMap(accessory))
                } else {
                    result.success(null)
                }
            }

            "configureSharedGamepad" -> {
                val args = call.arguments as? Map<*, *>
                val transport = validatedTransport(args?.get("transport"))
                val rumbleEnabled = args?.get("rumbleEnabled") as? Boolean ?: true
                GameRumbleEngine.beginSession(rumbleEnabled)
                val configured = configureNativeGamepadInternal(args, transport)
                if (configured) {
                    (activity as? MainActivity)?.requestHighestRefreshRate()
                }
                result.success(configured)
            }

            "setSharedGamepadEnabled" -> {
                val args = call.arguments as? Map<*, *>
                val transport = validatedTransport(args?.get("transport"))
                val enabled = args?.get("enabled") as? Boolean ?: false
                if (enabled && transport == "usb" && !isConnectionAlive()) {
                    result.success(false)
                } else {
                    val success = setNativeGamepadEnabledInternal(enabled, transport)
                    sharedGamepadActive = enabled && success
                    if (sharedGamepadActive) {
                        (activity as? MainActivity)?.requestHighestRefreshRate()
                    }
                    result.success(success)
                }
            }

            "configureWifiUdp" -> {
                val host = call.argument<String>("host")
                val port = call.argument<Int>("port")
                val token = call.argument<String>("token")
                result.success(
                    host != null && port != null && token != null &&
                        wifiUdpFastPath.configure(host, port, token)
                )
            }

            "stopWifiUdp" -> {
                wifiUdpFastPath.stop()
                result.success(null)
            }

            "setConnectionKeepAlive" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                val transport = validatedTransport(call.argument<String>("transport"))
                if (enabled) {
                    startKeepAliveService(transport)
                } else {
                    stopKeepAliveService(transport)
                }
                result.success(null)
            }

            "stopSharedGamepad" -> {
                val args = call.arguments as? Map<*, *>
                val transport = validatedTransport(args?.get("transport"))
                publishNeutralGamepadFrame(transport)
                setNativeGamepadEnabledInternal(false, transport)
                sharedGamepadActive = false
                GameRumbleEngine.stop()
                result.success(null)
            }

            "setGameRumbleEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                GameRumbleEngine.setEnabled(enabled)
                result.success(null)
            }

            "gameRumble" -> {
                GameRumbleEngine.apply(
                    call.argument<Int>("large") ?: 0,
                    call.argument<Int>("small") ?: 0,
                    call.argument<Int>("leaseMs") ?: 0,
                    call.argument<Int>("sequence") ?: 0,
                )
                result.success(null)
            }

            "stopGameRumble" -> {
                GameRumbleEngine.stop()
                result.success(null)
            }

            "startNativeCustomLayoutEditor" -> {
                val currentActivity = activity
                if (currentActivity == null) {
                    result.error("NO_ACTIVITY", "No foreground Activity", null)
                    return
                }
                if (pendingCustomEditorResult != null) {
                    result.error("EDITOR_BUSY", "Custom layout editor is already open", null)
                    return
                }
                val args = call.arguments as? Map<*, *>
                val layoutJson = args?.get("layoutJson")?.toString()
                try {
                    pendingCustomEditorResult = result
                    val intent = Intent(currentActivity, NativeCustomLayoutEditorActivity::class.java)
                        .putExtra(NativeCustomLayoutEditorActivity.EXTRA_LAYOUT_JSON, layoutJson)
                    currentActivity.startActivityForResult(intent, CUSTOM_EDITOR_REQUEST_CODE)
                } catch (e: Exception) {
                    pendingCustomEditorResult = null
                    result.error("START_FAILED", e.message, null)
                }
            }

            "requestPermission" -> {
                val accessory = findAccessory()
                if (accessory == null) {
                    result.error("NO_DEVICE", "No AOA accessory found", null)
                    return
                }
                if (usbManager?.hasPermission(accessory) == true) {
                    result.success(true)
                    return
                } else {
                    if (pendingPermissionResult != null) {
                        result.error("PERMISSION_PENDING", "USB permission request already pending", null)
                        return
                    }
                    val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                    } else {
                        PendingIntent.FLAG_UPDATE_CURRENT
                    }
                    val permissionIntent = PendingIntent.getBroadcast(
                        context,
                        0,
                        Intent(ACTION_USB_PERMISSION).setPackage(context.packageName),
                        flags
                    )
                    pendingPermissionResult = result
                    usbManager?.requestPermission(accessory, permissionIntent)
                    val pending = result
                    mainHandler.postDelayed({
                        if (pendingPermissionResult === pending) {
                            pendingPermissionResult = null
                            pending.error("PERMISSION_TIMEOUT", "USB permission request timed out", null)
                        }
                    }, 30000)
                }
            }

            "openAccessory" -> {
                val accessory = findAccessory()
                if (accessory == null) {
                    result.error("NO_DEVICE", "No AOA accessory found", null)
                    return
                }
                if (usbManager?.hasPermission(accessory) != true) {
                    result.error("NO_PERMISSION", "USB permission not granted", null)
                    return
                }
                result.success(openAccessoryInternal(accessory))
            }

            "writeData" -> {
                val data = call.arguments as? ByteArray
                if (data == null) {
                    result.error("INVALID_DATA", "Expected byte array", null)
                    return
                }
                val generation: Long
                synchronized(closeLock) {
                    if (closing || writeFaulted || outputStream == null) {
                        result.error("NOT_OPEN", "USB accessory is not open", null)
                        return
                    }
                    generation = writeGeneration
                }
                val payload = data.copyOf()
                writeExecutor.execute {
                    try {
                        writeImmediate(payload, generation)
                        mainHandler.post { result.success(true) }
                    } catch (e: Exception) {
                        val current = markWriteGenerationFailed(generation)
                        if (current) {
                            Log.w(TAG, "USB write failed; closing the active stream", e)
                            // 写失败先通知 Flutter（统一被动断连入口），再关本地流。
                            mainHandler.post {
                                eventSink?.error("WRITE_ERROR", e.message, null)
                            }
                            mainHandler.post { closeConnection("flutter_write_error") }
                        }
                        mainHandler.post {
                            result.error(
                                if (current) "WRITE_ERROR" else "NOT_OPEN",
                                if (current) e.message else "USB accessory is not open",
                                null,
                            )
                        }
                    }
                }
            }

            "isConnected" -> {
                // Once an accessory stream is open, accessoryList is not a reliable
                // liveness signal on every Android vendor build. Physical detach is
                // reported by the detach receiver and by read/write failures.
                result.success(inputStream != null && outputStream != null)
            }

            "close" -> {
                closeConnection("flutter_requested_close")
                result.success(true)
            }

            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        if (events != null) {
            flushPendingEvents(events)
        }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun emitUsbData(data: ByteArray) {
        val sink = eventSink
        if (sink != null) {
            sink.success(data)
            return
        }

        synchronized(pendingEventLock) {
            pendingEventChunks.addLast(data)
            pendingEventBytes += data.size
            while (pendingEventBytes > MAX_PENDING_EVENT_BYTES && !pendingEventChunks.isEmpty()) {
                pendingEventBytes -= pendingEventChunks.removeFirst().size
            }
        }
    }

    private fun flushPendingEvents(sink: EventChannel.EventSink) {
        val chunks = ArrayList<ByteArray>()
        synchronized(pendingEventLock) {
            while (!pendingEventChunks.isEmpty()) {
                val chunk = pendingEventChunks.removeFirst()
                pendingEventBytes -= chunk.size
                chunks.add(chunk)
            }
            pendingEventBytes = 0
        }
        for (chunk in chunks) {
            sink.success(chunk)
        }
    }

    private fun accessoryFromIntent(intent: Intent?): UsbAccessory? {
        if (intent == null) return null
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(UsbManager.EXTRA_ACCESSORY, UsbAccessory::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(UsbManager.EXTRA_ACCESSORY)
        }
    }

    private fun accessoryToMap(accessory: UsbAccessory): Map<String, Any?> {
        return mapOf(
            "manufacturer" to accessory.manufacturer,
            "model" to accessory.model,
            "version" to accessory.version,
            "description" to accessory.description,
            "uri" to accessory.uri,
            "serial" to accessory.serial,
        )
    }

    private fun handleAccessoryIntent(intent: Intent?): Boolean {
        if (intent != null && intent === lastIntent) {
            return false
        }
        lastIntent = intent
        return when (intent?.action) {
            UsbManager.ACTION_USB_ACCESSORY_ATTACHED -> {
                val accessory = accessoryFromIntent(intent)
                if (accessory != null) {
                    currentAccessory = accessory
                    lastAttachAtMs = SystemClock.elapsedRealtime()
                    true
                } else {
                    false
                }
            }
            UsbManager.ACTION_USB_ACCESSORY_DETACHED -> {
                // 物理拔线：先通知 Flutter（统一被动断连入口），再关本地流。
                if (inputStream != null || outputStream != null) {
                    mainHandler.post {
                        eventSink?.error("ACCESSORY_DETACHED", "USB 配件已拔出", null)
                    }
                }
                closeConnection("android_accessory_detached")
                currentAccessory = null
                true
            }
            else -> false
        }
    }

    private fun hasAttachedAccessory(): Boolean {
        val accessories = try {
            usbManager?.accessoryList
        } catch (_: Exception) {
            null
        }
        return !accessories.isNullOrEmpty()
    }

    private fun findAccessory(): UsbAccessory? {
        handleAccessoryIntent(activity?.intent)
        val accessories = try {
            usbManager?.accessoryList
        } catch (_: Exception) {
            null
        }
        val listed = accessories?.firstOrNull()
        if (listed != null) {
            currentAccessory = listed
            return listed
        }

        // Do not keep returning a stale Activity attach intent after the cable
        // has been removed. Android may leave the launch intent on the Activity.
        val isOpen = inputStream != null && outputStream != null
        if (isOpen) {
            return currentAccessory
        }

        val recentlyAttached =
            currentAccessory != null &&
                SystemClock.elapsedRealtime() - lastAttachAtMs < 2500
        if (recentlyAttached) {
            return currentAccessory
        }

        currentAccessory = null
        return null
    }

    private fun isGamepadFrame(data: ByteArray): Boolean {
        return data.size >= 3 && ((data[0].toInt() and 0xFF) == 0x03)
    }

    private fun publishNativeGamepadFrame(data: ByteArray, transport: String = nativeGamepadTransport): Boolean {
        if (transport == "wifi" && wifiUdpFastPath.publishGamepad(data)) return true
        if (transport != "usb") {
            mainHandler.post {
                if (::gamepadMethodChannel.isInitialized) {
                    gamepadMethodChannel.invokeMethod("gamepadFrame", data)
                }
            }
            return true
        }
        if (outputStream == null) return false
        if (nativeTxAvailable && nativePublishGamepadFrame(data)) return true
        try {
            writeImmediate(data)
            return true
        } catch (e: Exception) {
            mainHandler.post {
                eventSink?.error("WRITE_ERROR", e.message, null)
            }
            closeConnection("flutter_write_error")
            return false
        }
    }

    private fun publishNativeVisualState(data: ByteArray) {
        mainHandler.post {
            if (::gamepadMethodChannel.isInitialized) {
                gamepadMethodChannel.invokeMethod("gamepadVisualState", data)
            }
        }
    }

    private fun configureNativeGamepadInternal(args: Map<*, *>?, transport: String = "usb"): Boolean {
        nativeGamepadTransport = transport
        if (transport != "wifi") wifiUdpFastPath.stop()
        val configured = nativeGamepad.configure(args)
        if (!nativeGamepad.requiresMotionSampling()) motionSampler.stop()
        return configured
    }

    private fun validatedTransport(value: Any?): String {
        return value?.toString()?.takeIf { it == "usb" || it == "wifi" || it == "ble" } ?: "usb"
    }

    private fun stopSharedGamepadForLifecycleInternal() {
        if (!sharedGamepadActive) return
        val transport = nativeGamepadTransport
        publishNeutralGamepadFrame(transport)
        setNativeGamepadEnabledInternal(false, transport)
        sharedGamepadActive = false
        GameRumbleEngine.stop()
        notifyNativeGamepadClosedInternal(transport)
    }

    private fun setAppBackgroundedInternal(backgrounded: Boolean) {
        if (backgrounded && outputStream != null) {
            startBackgroundHeartbeat()
        } else {
            stopBackgroundHeartbeat()
        }
    }

    private fun startBackgroundHeartbeat() {
        if (backgroundHeartbeatExecutor != null) return
        val executor = Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "NPUsbBackgroundHeartbeat").apply { isDaemon = true }
        }
        backgroundHeartbeatExecutor = executor
        executor.scheduleAtFixedRate(
            { sendBackgroundHeartbeat() },
            0L,
            500L,
            TimeUnit.MILLISECONDS,
        )
    }

    private fun stopBackgroundHeartbeat() {
        backgroundHeartbeatExecutor?.shutdownNow()
        backgroundHeartbeatExecutor = null
    }

    private fun sendBackgroundHeartbeat() {
        val generation: Long
        synchronized(closeLock) {
            if (closing || writeFaulted || outputStream == null) return
            generation = writeGeneration
        }
        val frame = ByteArray(11)
        frame[0] = 0xFF.toByte()
        frame[1] = 0
        frame[2] = 8
        val timestampMicros = System.currentTimeMillis() * 1000L
        for (index in 0 until 8) {
            frame[3 + index] =
                (timestampMicros ushr ((7 - index) * 8) and 0xFF).toByte()
        }
        try {
            writeImmediate(frame, generation)
        } catch (error: Exception) {
            if (markWriteGenerationFailed(generation)) {
                Log.w(TAG, "Background USB heartbeat failed", error)
                mainHandler.post { closeConnection("background_heartbeat_write_error") }
            }
        }
    }

    private fun setNativeGamepadEnabledInternal(enabled: Boolean, transport: String = nativeGamepadTransport): Boolean {
        nativeGamepadTransport = transport
        nativeGamepad.setEnabled(enabled)
        if (enabled && nativeGamepad.requiresMotionSampling()) {
            motionSampler.start()
        } else {
            motionSampler.stop()
        }
        nativeSetGamepadTxEnabled(enabled && transport == "usb")
        return true
    }

    private fun publishNativeMotionFrame(data: ByteArray) {
        if (nativeGamepadTransport == "wifi" && wifiUdpFastPath.publishMotion(data)) return
        if (nativeGamepadTransport == "usb") {
            if (outputStream == null || !sharedGamepadActive) return
            if (nativeTxAvailable && nativePublishMotionFrame(data)) return
            try {
                writeImmediate(data)
            } catch (e: Exception) {
                mainHandler.post {
                    eventSink?.error("WRITE_ERROR", e.message, null)
                }
                closeConnection("flutter_write_error")
            }
            return
        }
        mainHandler.post {
            if (::gamepadMethodChannel.isInitialized && sharedGamepadActive) {
                gamepadMethodChannel.invokeMethod("motionFrame", data)
            }
        }
    }

    private fun publishNativeTouchFrame(data: ByteArray) {
        if (nativeGamepadTransport == "wifi" && wifiUdpFastPath.publishTouch(data)) return
        if (nativeGamepadTransport == "usb") {
            if (outputStream == null || !sharedGamepadActive) return
            if (nativeTxAvailable && nativePublishTouchFrame(data)) return
            try {
                writeImmediate(data)
            } catch (e: Exception) {
                mainHandler.post {
                    eventSink?.error("WRITE_ERROR", e.message, null)
                }
                closeConnection("flutter_write_error")
            }
            return
        }
        mainHandler.post {
            if (::gamepadMethodChannel.isInitialized && sharedGamepadActive) {
                gamepadMethodChannel.invokeMethod("touchFrame", data)
            }
        }
    }

    private fun notifyNativeGamepadClosedInternal(transport: String) {
        if (transport == "usb") {
            sendControlJsonInternal("""{"a":"gd"}""")
            return
        }
        mainHandler.post {
            if (::gamepadMethodChannel.isInitialized) {
                gamepadMethodChannel.invokeMethod("gamepadClosed", null)
            }
        }
    }

    private fun sendControlJsonInternal(json: String): Boolean {
        val payload = json.toByteArray(StandardCharsets.UTF_8)
        if (payload.size > 65535) return false
        val frame = ByteArray(3 + payload.size)
        frame[0] = 0x01
        frame[1] = ((payload.size ushr 8) and 0xFF).toByte()
        frame[2] = (payload.size and 0xFF).toByte()
        payload.copyInto(frame, 3)
        return try {
            writeImmediate(frame)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun writeFrameImmediateForShutdown(data: ByteArray): Boolean {
        return try {
            writeImmediate(data)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun isConnectionAlive(): Boolean {
        return !closing && !writeFaulted && inputStream != null && outputStream != null
    }

    private fun writeImmediate(data: ByteArray, expectedGeneration: Long? = null) {
        synchronized(writeLock) {
            synchronized(closeLock) {
                if (closing || writeFaulted || outputStream == null ||
                    (expectedGeneration != null && expectedGeneration != writeGeneration)) {
                    throw IllegalStateException("USB accessory is not open")
                }
                val out = outputStream ?: throw IllegalStateException("USB accessory is not open")
                out.write(data)
                out.flush()
            }
        }
    }

    private fun markWriteGenerationFailed(generation: Long): Boolean {
        synchronized(closeLock) {
            if (closing || writeFaulted || generation != writeGeneration || outputStream == null) {
                return false
            }
            writeFaulted = true
            return true
        }
    }

    private fun openAccessoryInternal(accessory: UsbAccessory): Boolean {
        closeConnection()

        return try {
            val fd = usbManager?.openAccessory(accessory) ?: return false
            synchronized(closeLock) {
                writeGeneration += 1
                writeFaulted = false
                accessoryFd = fd
            }
            inputStream = FileInputStream(fd.fileDescriptor)
            outputStream = FileOutputStream(fd.fileDescriptor)
            synchronized(downlinkLock) {
                downlinkBuffer = ByteArray(0)
            }
            nativeTxAvailable = try {
                val txFd = ParcelFileDescriptor.dup(fd.fileDescriptor).detachFd()
                nativeStartGamepadTx(txFd)
            } catch (_: Exception) {
                false
            }

            // Start read thread
            readThread = Thread {
                val buffer = ByteArray(4096)
                try {
                    while (!Thread.currentThread().isInterrupted) {
                        val len = inputStream?.read(buffer) ?: break
                        if (len <= 0) {
                            // 桌面进程被杀/正常关闭 bulk 端点时读到 EOF：
                            // 必须映射到 EventChannel 错误，让 Flutter 走统一被动断连入口（问题 2）。
                            if (!Thread.currentThread().isInterrupted) {
                                mainHandler.post {
                                    eventSink?.error(
                                        "READ_EOF",
                                        "USB 下行流已结束（桌面端可能已退出）",
                                        null,
                                    )
                                }
                            }
                            break
                        }
                        val data = buffer.copyOf(len)
                        val serverStopped = inspectServerFrames(data)
                        // Post to main thread for EventChannel
                        mainHandler.post {
                            emitUsbData(data)
                        }
                        if (serverStopped) {
                            mainHandler.post {
                                eventSink?.error("SERVER_STOPPED", "桌面端已停止连接", null)
                            }
                            break
                        }
                    }
                } catch (e: Exception) {
                    if (!Thread.currentThread().isInterrupted) {
                        mainHandler.post {
                            eventSink?.error("READ_ERROR", e.message, null)
                        }
                    }
                } finally {
                    closeConnection()
                }
            }
            readThread?.start()
            startKeepAliveService("usb")
            true
        } catch (e: Exception) {
            closeConnection()
            false
        }
    }

    private fun closeConnection(reason: String = "unspecified") {
        synchronized(closeLock) {
            if (closing) return
            closing = true
            writeGeneration += 1
            writeFaulted = true
        }
        try {
            if (inputStream != null || outputStream != null || accessoryFd != null) {
                Log.w(TAG, "Closing USB session: $reason", Throwable("USB close origin"))
            }
            synchronized(downlinkLock) {
                downlinkBuffer = ByteArray(0)
            }
            GameRumbleEngine.stop()
            nativeGamepad.setEnabled(false)
            // USB 会话结束时停止运动采样 HandlerThread（此前仅引擎 detach 才停，
            // gyro 传感器监听会一直运行——报告附带的泄漏点）。
            if (nativeGamepadTransport == "usb") {
                motionSampler.stop()
            }
            nativeSetGamepadTxEnabled(false)
            nativeStopGamepadTx()
            nativeTxAvailable = false
            stopBackgroundHeartbeat()
            stopKeepAliveService("usb")
            val thread = readThread
            readThread = null
            if (thread != null && thread != Thread.currentThread()) {
                thread.interrupt()
            }
            synchronized(writeLock) {
                val input: FileInputStream?
                val output: FileOutputStream?
                val fd: ParcelFileDescriptor?
                synchronized(closeLock) {
                    input = inputStream
                    output = outputStream
                    fd = accessoryFd
                    inputStream = null
                    outputStream = null
                    accessoryFd = null
                }
                try { input?.close() } catch (_: Exception) {}
                try { output?.close() } catch (_: Exception) {}
                try { fd?.close() } catch (_: Exception) {}
            }
        } finally {
            synchronized(closeLock) {
                closing = false
            }
        }
    }

    private fun startKeepAliveService(transport: String = "usb") {
        keepAliveTransport = transport
        val intent = Intent(context, UsbKeepAliveService::class.java)
            .putExtra(UsbKeepAliveService.EXTRA_TRANSPORT, transport)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
            Log.i(TAG, "Connection keep-alive foreground service started transport=$transport")
        } catch (error: Exception) {
            // Keep the existing USB session usable if an OEM blocks FGS startup.
            if (keepAliveTransport == transport) keepAliveTransport = "none"
            Log.e(TAG, "Unable to start USB keep-alive foreground service", error)
        }
    }

    private fun stopKeepAliveService(transport: String? = null) {
        if (transport != null && keepAliveTransport != transport) return
        keepAliveTransport = "none"
        try {
            context.stopService(Intent(context, UsbKeepAliveService::class.java))
        } catch (error: Exception) {
            Log.w(TAG, "Unable to stop USB keep-alive foreground service", error)
        }
    }

    private fun inspectServerFrames(chunk: ByteArray): Boolean {
        synchronized(downlinkLock) {
            val combined = ByteArray(downlinkBuffer.size + chunk.size)
            System.arraycopy(downlinkBuffer, 0, combined, 0, downlinkBuffer.size)
            System.arraycopy(chunk, 0, combined, downlinkBuffer.size, chunk.size)
            downlinkBuffer = combined

            var offset = 0
            var serverStopped = false
            while (downlinkBuffer.size - offset >= 3) {
                val frameType = downlinkBuffer[offset].toInt() and 0xFF
                val payloadLength =
                    ((downlinkBuffer[offset + 1].toInt() and 0xFF) shl 8) or
                        (downlinkBuffer[offset + 2].toInt() and 0xFF)
                val frameEnd = offset + 3 + payloadLength
                if (frameEnd > downlinkBuffer.size) break

                if (frameType == 0x01 && payloadLength > 0) {
                    try {
                        val payload = String(
                            downlinkBuffer,
                            offset + 3,
                            payloadLength,
                            StandardCharsets.UTF_8,
                        )
                        val message = JSONObject(payload)
                        when (message.optString("a")) {
                            "wait" -> {
                                if (message.optString("reason") == "server_stopped") {
                                    Log.i(TAG, "Desktop server_stopped received")
                                    serverStopped = true
                                }
                            }
                        }
                    } catch (_: Exception) {
                    }
                } else if (frameType == 0x05 && payloadLength == 5) {
                    val payloadStart = offset + 3
                    if ((downlinkBuffer[payloadStart].toInt() and 0xFF) == 0x01) {
                        GameRumbleEngine.apply(
                            downlinkBuffer[payloadStart + 1].toInt() and 0xFF,
                            downlinkBuffer[payloadStart + 2].toInt() and 0xFF,
                            downlinkBuffer[payloadStart + 3].toInt() and 0xFF,
                            downlinkBuffer[payloadStart + 4].toInt() and 0xFF,
                        )
                    }
                }
                offset = frameEnd
            }

            downlinkBuffer = if (offset == 0) {
                if (downlinkBuffer.size > 65538) ByteArray(0) else downlinkBuffer
            } else {
                downlinkBuffer.copyOfRange(offset, downlinkBuffer.size)
            }
            return serverStopped
        }
    }
}

/** Keeps an active transport process runnable while the Flutter activity is hidden. */
class UsbKeepAliveService : Service() {
    companion object {
        private const val CHANNEL_ID = "nexuspad_usb_connection"
        private const val NOTIFICATION_ID = 2401
        private const val WAKE_LOCK_TAG = "NexusPad:UsbKeepAlive"
        const val EXTRA_TRANSPORT = "transport"
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    @Volatile private var currentTransport = "usb"

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        // Enter the foreground immediately. Some Android/Oplus builds remove
        // the Flutter task before onStartCommand finishes, which otherwise
        // leaves the keep-alive service without foreground protection.
        try {
            startForegroundCompat(currentTransport)
        } catch (error: Exception) {
            Log.e("NexusPadUsb", "Unable to enter foreground immediately", error)
        }
        try {
            val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG).apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (error: Exception) {
            Log.w("NexusPadUsb", "Unable to acquire USB keep-alive wake lock", error)
        }
        Log.i("NexusPadUsb", "Connection keep-alive service active")
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val transport = intent?.getStringExtra(EXTRA_TRANSPORT) ?: "usb"
        currentTransport = transport
        updateTransport(transport)
        try {
            // Refresh the declared service type when the active transport changes.
            startForegroundCompat(transport)
        } catch (error: Exception) {
            Log.e("NexusPadUsb", "Unable to refresh foreground service", error)
        }
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        Log.w("NexusPadUsb", "Flutter task removed; keeping connection service alive")
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        releaseWifiLock()
        wakeLock?.let { lock ->
            try {
                if (lock.isHeld) lock.release()
            } catch (_: Exception) {
            }
        }
        wakeLock = null
        Log.i("NexusPadUsb", "Connection keep-alive service stopped")
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun startForegroundCompat(transport: String) {
        val notification = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("NexusPad")
            .setContentText("Connection active")
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val serviceType = if (transport == "wifi" &&
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE
            ) {
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            } else {
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            }
            startForeground(
                NOTIFICATION_ID,
                notification,
                serviceType,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun updateTransport(transport: String?) {
        if (transport == "wifi") {
            acquireWifiLock()
        } else {
            releaseWifiLock()
        }
        Log.i("NexusPadUsb", "Connection keep-alive transport=${transport ?: "unknown"}")
    }

    private fun acquireWifiLock() {
        if (wifiLock?.isHeld == true) return
        try {
            val wifiManager = getSystemService(Context.WIFI_SERVICE) as WifiManager
            wifiLock = wifiManager.createWifiLock(
                WifiManager.WIFI_MODE_FULL_HIGH_PERF,
                "NexusPad:WifiKeepAlive",
            ).apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (error: Exception) {
            Log.w("NexusPadUsb", "Unable to acquire Wi-Fi keep-alive lock", error)
        }
    }

    private fun releaseWifiLock() {
        wifiLock?.let { lock ->
            try {
                if (lock.isHeld) lock.release()
            } catch (_: Exception) {
            }
        }
        wifiLock = null
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "USB connection",
            NotificationManager.IMPORTANCE_LOW,
        )
        val manager = getSystemService(NotificationManager::class.java)
        manager?.createNotificationChannel(channel)
    }
}
