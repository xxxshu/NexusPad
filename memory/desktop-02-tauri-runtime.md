# 桌面端 Tauri 运行时与生命周期

## 何时读取

当任务涉及桌面应用启动、连接模式切换、服务启停、Tauri command、托盘、关闭窗口、配置保存或状态展示时读取。

## 主要文件

- `src-tauri/src/lib.rs`
- `src-tauri/src/main.rs`
- `src-tauri/src/config.rs`
- `src-tauri/src/perf.rs`
- `src-tauri/tauri.conf.json`

## 核心状态

`AppState` 由 Tauri 管理并包在 `tokio::sync::Mutex` 中，关键字段包括：

- `server_state`：连接层共享状态。
- `stop_tx`：向运行任务广播停止信号。
- `server_handle`、`usb_handle`、`ble_handle`：各监听任务句柄。
- `port`、`running`、`connection_mode`：当前服务配置和生命周期状态。
- `config_path`、`config`：持久化配置。
- `allow_exit`：区分用户确认退出和普通窗口关闭。
- `usb_ready_cache`、`usb_ready_misses`：USB 空闲设备探测的防抖缓存。

连接模式枚举为 `Wifi`、`Usb`、`Ble`。服务运行期间禁止切换模式。

## 状态查询

`get_status` 返回 `ServerStatus`，包括 IP、端口、URL、二维码、设备名、待连接设备名、PIN、模式和连接状态。连接状态语义：

- `disconnected`：监听未运行且没有 USB 就绪设备。
- `ready`：USB 模式未启动，但检测到可用 AOA 设备。
- `connecting`：监听已启动，尚未建立控制会话。
- `connected`：已有活动控制设备。

USB 就绪探测允许短暂失败，连续若干次未发现后才清空缓存，避免 UI 状态抖动。

## 启停流程

`start_server_cmd` 会创建或延迟创建 `InputSimulator`，创建 `ServerState` 和停止广播，然后按模式启动任务。WiFi 启动只提供 `/ws` 的 Axum 服务；USB/BLE 启动各自监听器。

`stop_server_cmd` 先通知活动客户端服务器停止，再清理连接名和发送通道、销毁虚拟手柄、广播停止信号，并等待任务在超时内退出，最后关闭输入模拟器。

## Tauri command 范围

桌面 UI 通过命令完成以下工作：

- 获取状态、获取/设置连接模式、启动/停止服务。
- 读取/保存 IME 切换键。
- 检查端口、读取应用版本。
- 查询 ViGEm 和 USB 驱动状态；当前只为 ViGEm 提供通过 `winget` 安装的命令，USB 仅做状态/版本查询。
- 获取/重置手柄性能指标（`get_gamepad_metrics`、`reset_gamepad_metrics`，供设置-诊断页使用）。
- 读取/设置开机启动和最小化到托盘。
- 确认退出。

具体命令名以 `lib.rs` 的 `invoke_handler` 注册表为准，修改 Rust 命令时必须同步检查 React 侧的 `invoke` 调用。

## 窗口和托盘

- 主窗口无系统装饰，默认尺寸约 `420 x 620`，允许调整，最小尺寸约 `420 x 520`。
- 单实例插件会让已有主窗口显示并获得焦点。
- 关闭窗口时根据配置最小化到托盘；存在活动连接时需要避免无提示地中断控制。
- `has_active_connection` 判断的是实际会话槽位和设备状态，而不只是 `running`。

## 配置与性能

`config.rs` 将 `ime_toggle_key` 和 `minimize_to_tray` 保存到应用配置目录的 `config.json`。无文件或内容无效时使用默认值。

`perf.rs` 在 Windows 上请求更高计时精度，并提升进程或相关线程优先级，以降低高频输入处理的调度抖动。`perf.rs` 还承载 `MotionDiagnostics`（运动采样诊断）与 `GamepadMetrics`（真实回报率 + 端到端延迟 + 心跳时钟同步）。修改时要避免把平台专属 API 扩散到通用模块。

## 约束

- `running` 仅表示监听任务存在，不代表手机已建立控制会话。
- 关闭流程必须同时考虑 WebSocket、USB、BLE 以及虚拟手柄资源。
- IME 配置在当前实现中保存后可能要到下一次服务启动才完全生效。
