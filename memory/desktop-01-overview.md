# 桌面端总览

## 何时读取

当任务涉及桌面端整体架构、模块归属、连接模式、跨模块数据流，或不知道应继续读取哪一份桌面端记忆时，先读本文件。

## 定位

NexusPad 桌面端负责接收手机端控制数据，将其转换为操作系统输入或虚拟手柄状态，并把手柄震动反馈回手机。桌面应用由两部分组成：

- `src-tauri/`：Tauri 2 + Rust 后端，负责进程生命周期、连接服务、协议解析、输入注入和驱动集成。
- `src-tauri/ui/`：React 18 + TypeScript + Vite 管理界面，负责模式选择、启停、状态展示和设置。

## 核心模块

| 模块 | 主要文件 | 职责 |
| --- | --- | --- |
| 应用生命周期 | `src-tauri/src/lib.rs` | Tauri 状态、命令、托盘、退出策略、服务启停 |
| 服务与会话 | `server.rs` | WebSocket、PIN、设备审批、活动会话、消息分发 |
| 协议与帧 | `protocol.rs`、`codec.rs` | JSON 控制消息、TLV 二进制帧、手柄和震动载荷 |
| 系统输入 | `input.rs`、`platform/` | 鼠标、键盘、文本、IME 状态与切换 |
| 虚拟手柄 | `gamepad.rs`、`vigem_native.rs` | Xbox 360/DS4 虚拟设备、状态更新、震动回传 |
| USB | `usb.rs`、`usb_winusb.rs` | Android Open Accessory、批量端点通信、Windows WinUSB |
| BLE | `ble.rs` | BLE GATT 服务，目前服务端实现以 Windows 为主 |
| 性能策略 | `perf.rs` | Windows 计时器精度、进程和线程优先级 |
| 配置 | `config.rs` | IME 切换键、最小化到托盘等 JSON 配置 |

## 运行主链路

1. React UI 通过 Tauri command 选择 `wifi`、`usb` 或 `ble` 并启动监听。
2. `lib.rs` 创建共享 `ServerState`，按连接模式启动对应任务。
3. 传输层收到 JSON 或 TLV 数据后交给统一协议分发。
4. 普通触控/键盘消息交给 `InputSimulator`；手柄消息交给 `GamepadManager`。
5. ViGEm 的震动反馈经当前活动传输回发手机。
6. 停止服务时关闭活动连接、销毁虚拟手柄、停止传输任务并释放输入资源。

## 重要边界

- 同一时刻只选择一种连接模式，但 `ServerState` 统一保存 WebSocket、USB 和 BLE 会话槽位。
- WiFi 需要 PIN 与设备审批；USB/BLE 属于本地链路，不走相同的 PIN 流程。
- 手机 Flutter 应用是唯一控制客户端；桌面 React 界面只管理服务。
- ViGEm、WinUSB 快速路径和当前 BLE GATT 服务均有明显的 Windows 平台依赖。
- 当前 Rust/Tauri 应用版本为 `0.9.6`；不要从 `src-tauri/ui/package.json` 的 UI 包版本推断产品版本。

## 继续读取

- 生命周期和 Tauri command：`desktop-02-tauri-runtime.md`
- 网络服务、认证和协议：`desktop-03-server-session-protocol.md`
- 系统输入：`desktop-04-system-input.md`
- 虚拟手柄与震动：`desktop-05-virtual-gamepad.md`
- USB：`desktop-06-usb-aoa-winusb.md`
- BLE：`desktop-07-ble-gatt.md`
- 桌面管理界面：`desktop-08-react-ui.md`
- 构建和平台配置：`desktop-09-build-config.md`
