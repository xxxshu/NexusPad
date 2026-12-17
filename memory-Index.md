# NexusPad 记忆索引

本文件是项目记忆库的导航入口。新会话应先读取本索引，再根据当前任务按需读取 `memory/` 中的具体记忆文件；不要默认一次性加载全部记忆。

## 项目概览

NexusPad 由 Tauri 2 + Rust/React 18 桌面端和 Flutter + Android/iOS 原生层手机端组成。手机端是控制客户端，采集触摸、键盘和虚拟手柄输入；桌面端接收并解析这些数据，转换为系统输入或虚拟手柄状态，再将震动反馈回传手机。核心数据流为：手机端输入 → Flutter 协议与 WebSocket/USB/BLE 传输 → 桌面端 Rust 服务与协议分发 → 操作系统输入或 ViGEm 虚拟手柄；震动反馈沿相反方向返回。

## 使用原则

1. 根据任务关键词定位到对应记忆文件。
2. 优先读取最少且直接相关的记忆，遇到跨模块调用再补读上下游文件。
3. 记忆用于快速建立上下文，实际修改前仍需核对当前源码，因为代码可能已经变化。
4. 处理协议、连接、手柄或生命周期等跨端功能时，同时读取桌面端和手机端记忆。
5. `memory/` 只保存相对稳定的架构、流程和约束，不保存临时任务进度。

## 新会话最小读取

任务范围尚不明确时，只读取：

- [桌面端总览](memory/desktop-01-overview.md)
- [手机端总览](memory/mobile-01-overview.md)

任务明确只涉及一端时，只读取对应总览，再按下面的索引补读具体模块。

## 桌面端记忆

| 记忆文件 | 内容 | 适用任务 |
| --- | --- | --- |
| [desktop-01-overview.md](memory/desktop-01-overview.md) | 总体架构、模块边界、主数据流和平台限制 | 初次了解桌面端、不确定模块归属、跨模块任务 |
| [desktop-02-tauri-runtime.md](memory/desktop-02-tauri-runtime.md) | Tauri 状态、命令、服务启停、托盘、退出和配置 | 应用启动、窗口、托盘、模式切换、Tauri command |
| [desktop-03-server-session-protocol.md](memory/desktop-03-server-session-protocol.md) | WebSocket、PIN、审批、会话和 JSON/TLV | WiFi、认证、协议、断线 |
| [desktop-04-system-input.md](memory/desktop-04-system-input.md) | 鼠标、键盘、文本、快捷键、IME 和平台差异 | 系统输入、键位映射、输入法 |
| [desktop-05-virtual-gamepad.md](memory/desktop-05-virtual-gamepad.md) | ViGEm、Xbox/DS4、状态映射、所有权和震动 | 虚拟手柄、按钮映射、震动、FFI |
| [desktop-06-usb-aoa-winusb.md](memory/desktop-06-usb-aoa-winusb.md) | AOA、rusb、SetupAPI/WinUSB、端点通信、liveness/心跳、打开竞态防护和 USB 状态检查 | USB 直连、驱动、设备枚举、USB 性能、静默断连 |
| [desktop-07-ble-gatt.md](memory/desktop-07-ble-gatt.md) | Windows BLE GATT、UUID、notify/write 和会话清理 | 蓝牙、GATT、特征值、BLE 服务端 |
| [desktop-08-react-ui.md](memory/desktop-08-react-ui.md) | React 管理界面、状态轮询、设置和 Rust command 契约 | 桌面 UI、按钮状态、设置面板 |
| [desktop-09-build-config.md](memory/desktop-09-build-config.md) | Rust/React 构建、依赖、Tauri 打包、平台和版本 | 编译、打包、发布、依赖、CI |

## 手机端记忆

| 记忆文件 | 内容 | 适用任务 |
| --- | --- | --- |
| [mobile-01-overview.md](memory/mobile-01-overview.md) | Flutter 与原生层总体架构、主流程和边界 | 初次了解手机端、不确定模块归属 |
| [mobile-02-app-navigation.md](memory/mobile-02-app-navigation.md) | 应用入口、连接页、认证页、首页、导航和生命周期 | 首屏、二维码、页面跳转、USB 自动连接、BLE 扫描 |
| [mobile-03-connection-state.md](memory/mobile-03-connection-state.md) | `WsService` 状态机、传输互斥、认证、重连、心跳/时钟同步、liveness 和消息分发 | 连接状态、多传输冲突、审批、主动断开、静默断连 |
| [mobile-04-transports.md](memory/mobile-04-transports.md) | WebSocket、USB、BLE、TLV 拆包、写入队列和关闭通知 | 传输实现、USB 分片、BLE 队列 |
| [mobile-05-touchpad-keyboard.md](memory/mobile-05-touchpad-keyboard.md) | 多指手势、移动加速、滚动惯性、键盘和 IME | 触控板、滚动、缩放、快捷手势、屏幕键盘 |
| [mobile-06-gamepad-runtime.md](memory/mobile-06-gamepad-runtime.md) | Xbox/PS5 UI、默认布局基线、状态快照、原生采样、Dart 回退和偏好 | 手柄页面、按钮、摇杆、扳机、D-pad、触控板、低延迟输入 |
| [mobile-07-custom-layouts.md](memory/mobile-07-custom-layouts.md) | 布局 schema、坐标、持久化、列表、编辑和渲染 | 自定义布局、新增控件、schema 迁移 |
| [mobile-08-android-native.md](memory/mobile-08-android-native.md) | Android USB、原始触摸、Kotlin/C++ 快路径、原生布局编辑器、震动和刷新率 | Android、JNI、MotionEvent、布局画布、Vibrator、Manifest |
| [mobile-09-ios-native.md](memory/mobile-09-ios-native.md) | iOS 原始触摸、coalesced touches、后台清理和刷新率 | iOS、Swift、UIGestureRecognizer、CADisplayLink |
| [mobile-10-shared-services-tests.md](memory/mobile-10-shared-services-tests.md) | 协议、震动、刷新率、设置、依赖、版本和测试 | 字节布局、震动租约、测试、移动端版本 |

## 关键词快速定位

| 关键词或问题 | 优先读取 |
| --- | --- |
| Tauri 启停、托盘、退出确认 | `desktop-02-tauri-runtime.md` |
| 桌面状态显示错误 | `desktop-02-tauri-runtime.md` + `desktop-08-react-ui.md` |
| PIN、认证、设备审批、被踢下线 | `desktop-03-server-session-protocol.md` + `mobile-03-connection-state.md` |
| JSON/TLV、帧类型、字节序 | `desktop-03-server-session-protocol.md` + `mobile-10-shared-services-tests.md` |
| 鼠标、键盘、IME、快捷键 | `desktop-04-system-input.md` + `mobile-05-touchpad-keyboard.md` |
| ViGEm、Xbox、DS4、按钮映射 | `desktop-05-virtual-gamepad.md` + `mobile-06-gamepad-runtime.md` |
| 陀螺仪、MotionSample、右摇杆融合、采样诊断 | `mobile-06-gamepad-runtime.md` + 对应平台原生记忆 + `desktop-05-virtual-gamepad.md` + `desktop-03-server-session-protocol.md` |
| 游戏震动异常 | `desktop-05-virtual-gamepad.md` + `mobile-10-shared-services-tests.md` + 对应平台原生记忆 |
| USB 找不到设备、无法打开、驱动错误 | `desktop-06-usb-aoa-winusb.md` + `mobile-04-transports.md` + `mobile-08-android-native.md` |
| USB 手柄延迟或丢帧 | `desktop-06-usb-aoa-winusb.md` + `mobile-06-gamepad-runtime.md` + `mobile-08-android-native.md` |
| USB 静默断连、liveness、心跳、快速 START 僵持 | `desktop-06-usb-aoa-winusb.md` + `mobile-03-connection-state.md` |
| 手柄回报率/输入延迟测量、诊断页 | `desktop-08-react-ui.md` + `desktop-05-virtual-gamepad.md` + `desktop-03-server-session-protocol.md` + `mobile-10-shared-services-tests.md` |
| BLE 扫描、连接、写入、通知 | `desktop-07-ble-gatt.md` + `mobile-04-transports.md` + `mobile-03-connection-state.md` |
| iOS 构建、签名、安装和真机验收 | `mobile-01-overview.md` + `mobile-09-ios-native.md` + `mobile-10-shared-services-tests.md` + `putOff/ios-build-install.md` |
| 二维码、连接页、导航 | `mobile-02-app-navigation.md` + `mobile-03-connection-state.md` |
| 触控板、滚动、缩放、三指手势 | `mobile-05-touchpad-keyboard.md` + `desktop-04-system-input.md` |
| 手柄 UI、D-pad、面键、触控板、命中区域、原生采样、Dart 回退 | `mobile-06-gamepad-runtime.md` + 对应平台原生记忆；测试补读 `mobile-10-shared-services-tests.md` |
| 自定义布局、编辑器、schema | `mobile-07-custom-layouts.md` + `mobile-08-android-native.md` |
| Android MotionEvent、JNI、原生 USB | `mobile-08-android-native.md` |
| iOS coalesced touches、CADisplayLink | `mobile-09-ios-native.md` |
| Flutter 测试、设置、依赖、版本 | `mobile-10-shared-services-tests.md` |
| 桌面构建、Tauri 打包、发布 | `desktop-09-build-config.md` |
| React 桌面界面、设置面板 | `desktop-08-react-ui.md` |

## 常见跨端读取组合

### 修改连接协议

- `desktop-03-server-session-protocol.md`
- `mobile-03-connection-state.md`
- `mobile-04-transports.md`
- `mobile-10-shared-services-tests.md`

### 修改游戏手柄协议或按钮映射

- `desktop-05-virtual-gamepad.md`
- `mobile-06-gamepad-runtime.md`
- `mobile-08-android-native.md`
- `mobile-09-ios-native.md`
- `mobile-10-shared-services-tests.md`

### 修改 USB 链路

- `desktop-06-usb-aoa-winusb.md`
- `mobile-03-connection-state.md`
- `mobile-04-transports.md`
- `mobile-08-android-native.md`

### 修改 BLE 链路

- `desktop-07-ble-gatt.md`
- `mobile-03-connection-state.md`
- `mobile-04-transports.md`

### 修改触控板或键盘

- `mobile-05-touchpad-keyboard.md`
- `desktop-04-system-input.md`
- 涉及消息格式时补读 `desktop-03-server-session-protocol.md`

### 修改自定义手柄布局

- `mobile-07-custom-layouts.md`
- `mobile-06-gamepad-runtime.md`
- Android 编辑能力相关时补读 `mobile-08-android-native.md`

### 修改震动反馈

- `desktop-05-virtual-gamepad.md`
- `mobile-10-shared-services-tests.md`
- Android 实现补读 `mobile-08-android-native.md`
- iOS 能力边界补读 `mobile-09-ios-native.md`

### 手柄性能测量（回报率/延迟）

- `desktop-08-react-ui.md`（诊断页）
- `desktop-05-virtual-gamepad.md`（测量挂钩）
- `desktop-03-server-session-protocol.md`（v2 帧与心跳时钟同步）
- `mobile-10-shared-services-tests.md`（协议布局与测试）

## 记忆维护规则

- 新增独立模块时，新建单独记忆文件，并在本索引的分类表和关键词表中登记。
- 模块职责、协议、关键流程或平台能力改变时，同步更新对应记忆。
- 仅重构文件位置但行为未变时，更新“主要文件”和相关路径。
- 不记录构建缓存、临时日志、设备序列号、一次性调试结果或短期任务进度。
- 不将猜测写成事实；未完成、未验证或平台受限的能力必须明确标注。
- 索引只描述“去哪里找什么”，实现细节保留在具体记忆文件。

## 后台断连任务索引补充（2026-11-05）

- Android 16 OnePlus PKR110 的 LAN 后台测试会在数秒后主动断开；Android 11 OPPO PCLM10 上用户测试 LAN/USB/蓝牙后台保持均未观察到主动断开。Android 16 USB 后台保持尚未测试（USB 连接功能已恢复），Android 16 蓝牙也未测试。
- 用户推测部分手机系统的后台管理机制可能相关；现有对照同时涉及不同机型与系统版本，且 Android 16 LAN 没有同步日志，因此系统归因未证实。问题当前按用户要求搁置、未修复，见 [设备问题报告](device-issues/android-background-disconnect.md) 与 [搁置记录](putOff/android-background-disconnect.md)。
- 已解决的独立回归：客户端 2 秒 Ping 曾导致桌面 PIN 回到 `START`，桌面鉴权/活动循环现已处理 Ping/Pong。
- 如后续恢复真机排查，先确认无线 ADB 在线并告知用户“开始测试”，再由用户执行测试并同步采集手机和桌面日志。

## 搁置任务清单

| 任务名 | 搁置文档 | 搁置原因 | 搁置日期 |
|---|---|---|---|
| iOS 构建与 iPhone SE3 安装 | [putOff/ios-build-install.md](putOff/ios-build-install.md) | 当前缺少可用的实体 Mac/Xcode 构建环境，暂无法进行 iOS 构建与安装 | 2026-09-13 |
| Android 16 后台连接保持 | [putOff/android-background-disconnect.md](putOff/android-background-disconnect.md) | Android 16 LAN 后台数秒后主动断开，Android 11 对照未复现；原因未证实，用户要求暂缓调查 | 2026-11-05 |
