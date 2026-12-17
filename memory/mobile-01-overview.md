# 手机端总览

## 何时读取

当任务涉及手机端整体架构、页面归属、连接模式、Flutter 与原生层分工，或不确定应继续读取哪一份手机端记忆时，先读本文件。

## 定位

NexusPad 手机端是主要控制客户端，将触摸、键盘和虚拟手柄操作编码后发送给桌面端，并接收连接状态、IME 状态和游戏震动。主体使用 Flutter，Android/iOS 原生代码承担 USB、原始触摸采样、高刷新率和平台震动等能力。

主要目录：

- `app/lib/`：跨平台 Flutter UI、连接状态、协议模型和传输抽象。
- `app/android/app/src/main/`：Android USB Accessory、原始触摸快路径、原生布局编辑器、震动和显示刷新。
- `app/ios/Runner/`：iOS 原始触摸快路径和显示刷新集成。
- `app/test/`：布局、设置、手势和应用启动测试。

## 核心模块

| 模块 | 主要文件 | 职责 |
| --- | --- | --- |
| 应用入口 | `lib/main.dart` | Flutter 初始化、主题、刷新率服务、首屏 |
| 连接与导航 | `screens/connection_screen.dart`、`auth_screen.dart`、`home_screen.dart` | WiFi/USB/BLE 入口、认证、模式选择 |
| 会话状态 | `services/ws_service.dart` | 单一活动传输、认证状态、重连、消息分发 |
| 传输 | `transport/` | WebSocket、USB、BLE 的统一收发接口 |
| 协议 | `models/protocol.dart`、`codec/` | JSON 消息和 TLV 高频帧 |
| 触控板与键盘 | `screens/touchpad_screen.dart`、`utils/gesture_engine.dart` | 手势识别、鼠标、滚动、快捷键、屏幕键盘 |
| 游戏手柄 | `screens/gamepad_screen.dart`、`gamepad_select_screen.dart` | Xbox/DualShock 4/自定义手柄 UI 和状态发送 |
| 自定义布局 | `models/gamepad_layout.dart`、`custom_layout_list_screen.dart` | 布局模型、保存、选择和原生编辑器衔接 |
| 原生桥 | `services/native_gamepad_bridge.dart` | Flutter 手柄区域与 Android/iOS 原始触摸层通信 |
| 震动 | `services/game_rumble_service.dart` | 解析桌面反馈并调用平台震动 |
| 显示刷新 | `services/display_refresh_service.dart` | 前后台和路由切换时请求最高刷新率 |

## 主流程

1. 应用从 `ConnectionScreen` 启动，用户选择局域网、USB 或 BLE。
2. `WsService` 获得一个 `TransportChannel`，并确保全局只有一个活动传输所有者。
3. WiFi 完成 PIN 和可能的设备审批；USB 等待桌面 `ctrl_ok`；BLE 在 GATT/notify 就绪后完成带 nonce 的 `ble_hello -> ctrl_ok`，三种传输都只在桌面确认后进入控制状态。
4. 进入 `HomeScreen` 后选择触控板/键盘或游戏手柄。
5. 离散控制使用 JSON，高频移动、滚动和手柄快照使用 TLV 二进制帧。
6. 游戏手柄页面优先使用原生触摸快路径；不支持时回退到 Dart 定时采样。
7. 桌面发回的震动 TLV 由 `GameRumbleService` 转给平台实现。
8. 主动断开或底层传输关闭时停止原生手柄、震动和重连资源并返回连接状态。

## 重要边界

- `WsService` 名称保留自早期实现，但现在管理 WebSocket、USB 和 BLE，不只是 WebSocket。
- 同一应用进程只能有一个活动传输；跨页面共享同一个 `WsService` 实例。
- Android USB 和原始触摸路径属于低延迟关键路径，不应改成 Flutter MethodChannel 逐帧发送。
- Flutter 是当前唯一的运行时游戏手柄 UI；旧的 Android 全原生手柄 Activity 已移除。`NativeGamepadView` 仅作为现有 Android 自定义布局编辑器的原生画布保留。
- 陀螺仪在协议和部分 UI 中留有字段/设置，但当前不能视为完整接入。
- BLE、USB 和原生桥均有平台能力差异，Flutter 通用层不得假设所有平台都支持。
- Android 到 Windows 的 BLE 扫描、握手、触控板、手柄、断开和再次连接已通过真机验收；已测 ColorOS/HeyTap 固定约 31 秒断开是独立设备兼容性问题，详见 `device-issues/coloros-heytap-gatt-read-timeout.md`。

## iOS 构建与安装状态

- iOS 构建、签名、iPhone SE3 安装和真机验收目前搁置，详见 [`putOff/ios-build-install.md`](../putOff/ios-build-install.md)。当前仓库没有 macOS/Xcode 构建、签名或设备安装证据。
- 在零新增费用且不发布的约束下，未来只考虑实体 Mac + Xcode + 免费 Personal Team + iPhone 通过 USB 直连 Mac 的开发安装路径；TestFlight、App Store Connect、付费 Developer Program、云 Mac、付费 CI 和 USB 转发服务均不在范围内。
- Windows 只能验证 Dart/Flutter 通用层，不能替代 Xcode/iOS SDK 构建。恢复时必须在 Mac 上重新生成 Flutter 平台文件和 Darwin 依赖，不能复用包含 Windows 路径的生成配置。

## 最近变更点

- 2026-09-13：将 iOS 构建与 iPhone SE3 安装任务标记为搁置，并将恢复条件与构建阻塞项集中记录到 `putOff/ios-build-install.md`。

## 搁置状态

- 搁置：iOS 构建、签名、iPhone SE3 安装和真机验收；恢复入口为 [`putOff/ios-build-install.md`](../putOff/ios-build-install.md)。

## 继续读取

- 应用入口和页面导航：`mobile-02-app-navigation.md`
- 连接状态和会话所有权：`mobile-03-connection-state.md`
- WebSocket/USB/BLE 传输：`mobile-04-transports.md`
- 触控板和键盘：`mobile-05-touchpad-keyboard.md`
- 游戏手柄和偏好：`mobile-06-gamepad-runtime.md`
- 自定义布局：`mobile-07-custom-layouts.md`
- Android 原生层：`mobile-08-android-native.md`
- iOS 原生层：`mobile-09-ios-native.md`
- 协议、震动、刷新率和测试：`mobile-10-shared-services-tests.md`
