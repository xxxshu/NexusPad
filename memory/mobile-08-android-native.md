# 手机端 Android 原生层

## 何时读取

当任务涉及 Android USB Accessory、原始触摸快路径、JNI/C++ USB 发送、原生布局编辑器、游戏震动、最高刷新率、Activity 生命周期或 Android 权限时读取。

## 主要文件

- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/MainActivity.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/UsbHostPlugin.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/NativeGamepadFastPath.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/GameRumbleEngine.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/NativeCustomLayout.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/NativeCustomLayoutEditorActivity.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/NativeGamepadView.kt`
- `app/android/app/src/main/cpp/nexuspad_usb_fastpath.cpp`
- `app/android/app/src/main/AndroidManifest.xml`

## MainActivity

`MainActivity` 注册 `UsbHostPlugin` 和 `com.nexuspad.display` MethodChannel。它重写 `dispatchTouchEvent`，先请求 unbuffered dispatch，再把同一个 `MotionEvent` 交给原生手柄快路径，最后继续调用 Flutter 的默认处理。因此原生采样不会吞掉 Flutter 触摸，Flutter 仍可更新视觉按压状态。

Activity 在创建、恢复和重新获得窗口焦点时请求性能/刷新率提示；进入 `onStop` 时停止共享手柄，发送中立状态、停止震动并通知 Flutter 关闭，避免后台卡键。

## USB Host 插件

`UsbHostPlugin` 同时承载三个通道：

- `com.nexuspad.usb`：accessory 检测、权限、打开、写入、关闭和连接状态。
- `com.nexuspad.usb/stream`：把 accessory bulk IN 的桌面下行字节推给 Dart。
- `com.nexuspad.gamepad/native`：共享手柄配置、启停、布局编辑和震动。

插件监听 USB attach/detach 和权限广播，打开 `ParcelFileDescriptor` 后运行读循环。普通 Dart 写入经 MethodChannel 到输出流；原生手柄在 USB 模式下可直接进入 C++ 快速发送路径。关闭或拔线时必须结束读写、关闭文件描述符、清理事件流并停止手柄。

## NativeGamepadFastPath

Flutter 将摇杆、扳机、按钮和 D-pad 的逻辑坐标区域传入 Kotlin。`NativeGamepadFastPath`：

- 为左右摇杆和线性扳机分配独占 pointer owner。
- 对每个 `MotionEvent` 以及其中的 historical samples 重新计算完整状态。
- 只有状态变化或需要强制中立帧时发布；变化判定**只比较前 16 字节状态段**（v2 帧尾部 8 字节时间戳每次不同，不参与判定）。
- 编码为完整 24 字节 TLV（v2）：3 字节帧头 + 13 字节手柄载荷 + 8 字节手机 wall-clock micros 时间戳（`System.currentTimeMillis()*1000 + System.nanoTime()%1_000_000`），供桌面端端到端延迟测量。
- **常驻速率打点**：启用期间每秒打一行 `NexusPadRate`（events/history/published/skipped/maxHist）到 logcat 与内部文件 `files/nexuspad_rate.log`（256KB 轮转），并每 2 秒经 `onRateSample` → MethodChannel `rateSample` → Dart 上报 `published` 值（`CSrcRate` 帧），桌面诊断页显示「手机源采样速率」。这是「真实回报率 = 设备触摸采样上限、链路零损耗」的自证工具（见 `plan/usb-gamepad-report-rate.md`）。

坐标输入为 Flutter 逻辑坐标；转换逻辑由插件配置阶段处理。新增控件或按钮位时必须同步 Kotlin 命中逻辑、Flutter 区域配置、iOS 实现和桌面解码。

## C++ USB 快速发送

`nexuspad_usb_fastpath.cpp` 通过 JNI 接收复制后的 accessory 文件描述符和最新手柄帧。专用高优先级线程以低延迟节奏发送 latest-wins 快照，并可重复最新状态以减少 USB 调度空窗。

这条路径只用于 USB 高频手柄上行。WiFi/BLE 原生帧仍回调 Flutter，由当前 `TransportChannel` 发送；普通 USB 控制消息也继续走 Kotlin/Dart 管道。JNI 生命周期必须先停止线程再关闭复制的 fd。

## 游戏震动

`GameRumbleEngine` 验证启用状态、8 位序列号和租约。Android 12+ 优先通过 `VibratorManager`：有多个振动器时并行映射大小电机，只有一个振动器时按能量合成振幅；旧系统回退到 `Vibrator`。租约 watchdog 到期自动停止，后台、断开或禁用也必须取消振动。

## 原生布局编辑器

`NativeCustomLayoutEditorActivity`、`NativeCustomLayout` 和 `NativeGamepadView` 是旧 Android 自定义布局编辑器链路。自 2026-08-28 起默认入口已迁移到 Flutter `CustomLayoutEditorScreen`；这些类及 `UsbHostPlugin` 的启动/结果回传分支只为回退比对保留。完成真实设备的新建、编辑、取消、保存、重命名和使用布局验收后，才可连同 Manifest Activity 声明和 Dart 编辑器 MethodChannel 一并删除。`NativeGamepadView` 只属于旧编辑器，不得误删运行时 `NativeGamepadFastPath`。

## 刷新率和性能

Android 会选择最高刷新率显示模式，设置窗口 preferred refresh rate，并在支持的系统上为 View/Surface 调用 frame-rate API，同时把线程设为 urgent display。由于厂商策略可能覆盖请求，代码会在窗口附着后的多个时间点重申。`com.nexuspad.display` 返回的是请求值、Surface 请求次数/结果和消息快照，只能说明 API 请求过程，不保证面板实际运行频率。

## 配置与约束

- Manifest 声明网络、相机、震动、USB accessory、BLE 扫描/连接和旧系统定位权限。
- USB attach 可自动启动 `MainActivity`；主 Activity 使用 `singleTask`。
- 手柄页面和布局编辑器使用横屏或传感器横屏。
- Android 使用 CMake/C++17 构建 USB 快路径。
- 当前 release 构建仍使用 debug signing 配置，这是发布前必须显式处理的状态。

## Motion 与原生网络

`AndroidMotionSampler` 在专用 `HandlerThread` 上以系统最快档监听未校准陀螺仪和加速度计，统一坐标后交给 `GyroSignalProcessor`，再按模式生成右摇杆增量或 `MotionSampleV1`。`NativeGamepadFastPath` 负责与手动右摇杆径向融合并在后台、断线和页面退出时归零。

USB 模式把最新 motion 直接交给 C++ accessory 发送线程；WiFi 模式由 `WifiUdpFastPath` 使用 4ms timer、128 位会话令牌和单 in-flight send 发送最新组合快照。两条路径都采用有界 latest-wins 状态，不把传感器事件排入无界队列。`WifiUdpFastPath.publishGamepad` 接受 ≥16 字节的手柄帧（v2 24 字节或旧 16 字节）。

## Android 后台断连状态（2026-11-05）

- Android 侧已有 `MainActivity.onStop/onResume` 生命周期转发、USB 后台原生心跳、`UsbKeepAliveService`、WakeLock/Wi-Fi Lock 和前台服务声明；这些代码不能单独证明 OEM 后台策略允许应用持续运行。
- 最新对照是不同设备：Android 16 OnePlus PKR110 的 LAN 后台数秒后主动断开；Android 11 OPPO PCLM10 用户测试 LAN/USB/蓝牙未观察到主动断开。用户推测可能与部分手机系统后台管理有关，但原因未证实。
- Android 16 USB 后台保持尚未测试；USB 连接功能已恢复。后台期间 Android 16 进程/前台服务/生命周期和传输状态没有同步日志，需在恢复调查时采集，不能继续凭猜测增加保活措施。
- 设备范围、证据缺口和用户判断见 [device-issues/android-background-disconnect.md](../device-issues/android-background-disconnect.md)。
- **搁置状态：已搁置**，恢复条件见 [putOff/android-background-disconnect.md](../putOff/android-background-disconnect.md)。
