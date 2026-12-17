# 手机端共享服务、协议与测试

## 何时读取

当任务涉及协议字节布局、游戏震动服务、最高刷新率、SharedPreferences、依赖、版本号、测试覆盖或跨模块一致性检查时读取。

## 主要文件

- `app/lib/models/protocol.dart`
- `app/lib/codec/frame_types.dart`
- `app/lib/codec/tlv_codec.dart`
- `app/lib/services/game_rumble_service.dart`
- `app/lib/services/display_refresh_service.dart`
- `app/lib/services/gamepad_preferences.dart`
- `app/lib/services/touchpad_preferences.dart`
- `app/lib/screens/settings_screen.dart`
- `app/pubspec.yaml`
- `app/test/`

## 协议模型

`models/protocol.dart` 定义手机到桌面的 `ClientMsg` 和桌面到手机的 `ServerMsg`。离散动作编码为 JSON，字段 `a` 是动作判别；移动、滚动和手柄快照还支持 TLV 二进制编码。

TLV 格式：

```text
[type: 1 byte][length: 2 bytes, big-endian][payload]
```

帧类型为 control `0x01`、input `0x02`、gamepad `0x03`、system `0x04`、rumble `0x05`、motion `0x06`、BLE motion `0x07`、BLE fragment `0x08` 和 heartbeat `0xFF`。其中 `system 0x04` 仍由 Flutter 定义并按 JSON 下行解析，但当前 Rust 服务端不主动发送。手柄 TLV v2 总长 24 字节（13 字节状态 + 8 字节手机 wall-clock 时间戳），旧 16 字节帧仍兼容；`MotionSampleV1` 总长 31 字节，BLE motion 固定 18 字节，震动 payload 固定 5 字节。心跳 v2：下行 11 字节（8 字节桌面时间戳），上行 27 字节（`[8B p_send][8B d_echo][8B p_hold]`），旧 3 字节空心跳仍兼容。任何布局或字节序修改都必须同步 Kotlin、C++、Swift 和桌面 Rust `codec.rs`。

## GameRumbleService

游戏震动服务只接受版本 `0x01` 且长度为 5 的 payload。它采用单槽 pending 命令和 drain 循环，始终优先处理最新反馈，避免震动队列延迟。

序列号按 8 位环形数比较：重复或倒退超过半圈的命令被拒绝。零电机或零租约表示停止。Android 委托 `NativeGamepadBridge` 和 `GameRumbleEngine`；其他平台通过 vibration 包合成单电机振幅。watchdog 在租约到期后停止震动。

禁用震动、主动断开、传输关闭和页面退出都要调用 `stop`，同时清除 pending、watchdog 和序列状态。

## DisplayRefreshService

该服务在应用初始化时注册 WidgetsBinding observer，并提供 NavigatorObserver。启动、恢复、push、pop、replace 后通过 `com.nexuspad.display` 请求最高刷新率。非移动平台没有通道时静默忽略。

刷新率服务只发平台偏好，不负责 Flutter 动画帧调度，也不能替代对输入采样率和发送间隔的测量。

## 设置与持久化

`GamepadPreferences` 持久化线性扳机、游戏震动和完整 `GyroSettings`。`TouchpadPreferences` 持久化触控板灵敏度并同步应用到 `GestureEngine`。`SettingsScreen` 根据 DualShock 4/Xbox 能力限制模式，并配置触控板灵敏度、陀螺仪双轴灵敏度、反向、死区、反死区和响应曲线；原生快路径启动时读取同一模型。

## 依赖与版本

Flutter 主要依赖包括 WebSocket、二维码扫描、震动、SharedPreferences、SVG 和 `flutter_blue_plus`。`pubspec.yaml` 当前版本为 `1.0.0+1`，与桌面产品版本 `0.9.6` 不一致；发布时要按实际版本策略同步核对，而不是默认其中一个正确。

## 当前自动化测试

- `custom_layout_test.dart`：创建、命名、保存、编辑和重命名布局，检查生命周期异常。
- `gamepad_preferences_test.dart`：线性扳机和震动偏好持久化，以及向原生桥转发。
- `gamepad_layout_test.dart`：Xbox/DualShock 4 默认布局跨视口几何、面键尺寸、D-pad 形状与四方向命中、Xbox D-pad 实心渐变高亮、摇杆释放绘制、扳机压力文本、DualShock 4 触控板回调与断连预警灯。
- `gesture_engine_test.dart`：三指滑动四个方向、一次触发和剩余手指抑制。
- `widget_test.dart`：应用能启动并显示 NexusPad。
- `protocol_golden_test.dart`：手柄 v2 帧（v1 状态前缀 + 8 字节时间戳）、`MotionSampleV1`、BLE motion/fragment 和能力协商跨端向量。
- `lifecycle_reset_test.dart`：统一被动断连入口幂等/代际、心跳流、**时钟同步激活后上行心跳不得中断**（回归：Dart 十六进制字面量陷阱曾杀死心跳定时器）、桌面静默检测、下行保活。
- `ble_scan_identity_test.dart`：BLE 广播归并、逻辑设备候选和稳定排序。
- `ble_reconnect_policy_test.dart`：Android GATT 建立错误的单次重试判定。
- `ble_fragment_test.dart`：BLE 长帧分片、重组和异常边界。
- `ws_service_transport_handshake_test.dart`：USB/BLE 本地传输确认、BLE transport/nonce 匹配和超时状态。
- Android JVM 测试：陀螺仪映射、信号处理、motion 编码与关键边界。
- Rust 单元测试：协议、序号环绕、诊断窗口、DS4 ABI/缩放、latest-wins、震动，以及 `GamepadMetrics`（回报率只计状态变化、NTP 式时钟偏移、绝对延迟）、下行心跳带时间戳格式。

## 主要测试缺口

当前测试未完整覆盖 WiFi 认证状态机、USB TLV 拆包/粘包、BLE 实际 GATT 系统回调与 latest-wins 写入时序、震动序列/租约、完整手柄按钮映射、原生触摸区域与 Flutter 几何的一致性和页面断线 UI。默认手柄 Flutter 布局与视觉状态已有针对性 widget 测试，但原生快路径命中仍需对应平台实机回归。BLE 协议/状态机已有针对性单元测试，并已完成 Android/Windows 真机验收；修改这些高风险模块时仍应同时运行自动化测试和对应平台实机回归。

## 一致性检查清单

涉及协议或手柄变更时至少检查：Flutter 模型、Android Kotlin、Android C++、iOS Swift、桌面 Rust codec/protocol、ViGEm 映射、三种传输和现有测试。涉及生命周期时至少检查主动断开、系统后台、物理断线、页面退出和服务端停止五条路径。

## iOS 构建与测试基线

- iOS 构建、签名、iPhone SE3 安装和真机验收目前搁置，详见 [`putOff/ios-build-install.md`](../putOff/ios-build-install.md)。现有 Windows 测试结果不能替代 Mac/Xcode 编译或 iPhone 验收。
- 当前 Flutter SDK/Dart 为 3.44.2/3.12.2，`pubspec.yaml` 版本为 `1.0.0+1`；iOS 依赖包含 `mobile_scanner`、`flutter_blue_plus`、`vibration` 等原生插件，依赖解析和平台构建必须在 Mac 上重新生成。
- Windows 侧已有 `flutter test --no-pub` 106 项通过，`flutter analyze --no-pub` 仅保留 4 条已知 `use_build_context_synchronously` 信息；这些属于通用层基线，不代表 iOS 构建成功。
- iOS 恢复前需要修复 `Info.plist` 的非法孤立标签并补充 `NSBluetoothAlwaysUsageDescription`；在 Mac 上重新生成包含本机路径的 Flutter 配置后，才可执行无签名 iOS 构建。
- 零新增费用范围仅保留实体 Mac + 免费 Personal Team 的本人设备直装；不执行 TestFlight、App Store Connect、正式发布或付费构建服务。

## 最近变更点

- 2026-09-13：补充 iOS 构建/安装搁置状态、免费直装范围、Windows 测试证据边界和恢复前依赖/plist 阻塞项。

## 搁置状态

- 搁置：iOS 构建、签名、安装和真机测试；恢复条件与最短验证顺序见 [`putOff/ios-build-install.md`](../putOff/ios-build-install.md)。
