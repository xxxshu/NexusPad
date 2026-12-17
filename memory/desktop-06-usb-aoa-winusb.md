# 桌面端 USB AOA 与 WinUSB

## 何时读取

当任务涉及 USB 直连、Android Open Accessory、设备枚举、WinUSB、驱动诊断、批量端点、USB 线程或 ADB 启动辅助时读取。

## 主要文件

- `src-tauri/src/usb.rs`
- `src-tauri/src/usb_winusb.rs`
- `src-tauri/src/server.rs`
- `app/android/.../UsbHostPlugin.kt`
- `app/android/.../nexuspad_usb_fastpath.cpp`
- `test_aoa_connection.ps1`

## 链路定位

NexusPad 的 USB 数据通道是 Android Open Accessory（AOA）直连，不是 ADB 端口转发。ADB 只可作为设备已进入 AOA 后的启动辅助，不能把它当作游戏手柄数据路径。

手机端原生插件负责 USB accessory 权限、打开文件描述符、读取桌面下行数据和写入上行数据；桌面端负责枚举设备、完成 AOA 握手并运行批量读写循环。

## AOA 流程

1. 枚举 Android 厂商设备。
2. 通过 AOA 控制请求读取协议版本和设备信息。
3. 写入 NexusPad 的 manufacturer/model/description/version/URI/serial 信息。
4. 发送启动 accessory 请求。
5. 设备重新枚举到 AOA PID（`2D00` 到 `2D05` 范围）。
6. 找到 bulk IN/OUT 端点后开始 TLV 数据传输。

手机端会周期发送 `usb_hello`，桌面端返回 `ctrl_ok` 后才认为会话正式建立。帧数据可能被 USB 分片，双方都必须支持缓存、拆包和多帧连续读取。

## 读写循环与吞吐

- 读超时固定为 **10ms**（libusb `read_bulk` 与 WinUSB bulk IN 管道超时一致），不是限速：有数据立即返回，只有空闲才每 10ms 醒一次。100ms 超时曾把手机上行节奏卡成 ~190ms/帧，导致积压回放（问题 3 根因）。
- 读/写任务通过 `Mutex<DeviceHandle>` **串行**访问 libusb 句柄。曾尝试改为 `Arc` 并发访问（rusb 句柄标称 Send+Sync），实测会破坏本机 libusb Windows 后端的下行写完成（`ctrl_ok` 发出但手机收不到），导致握手循环——**不要恢复并发访问**。写不阻塞时锁持有时间极短，不影响上行吞吐。
- 下行写超时 100ms；下行心跳每 500ms 一次，payload 为 8 字节桌面 wall-clock 时间戳（手机端时钟同步用，v2）。
- 实测满负荷吞吐：手柄 C++ 快路径持续 ~1000fps、帧间隔 1-3ms；`read_rate` 日志中 gap≈500ms 的窗口是空闲心跳周期，不是停摆。

## liveness 与看门狗

- 读循环 liveness：任何成功读到的帧（含心跳）刷新 `last_frame_at`，静默 `USB_LIVENESS_TIMEOUT`（2.5s）即判定手机失联并结束会话（手机进程被杀/退后台未告辞时，AOA 设备仍保持枚举）。
- 确认超时 `USB_CONFIRM_TIMEOUT`（10s）：未确认前收不到 `usb_hello` 即关闭通道。
- 会话代际 `usb_session_gen`：每次会话递增，confirm 与清理都必须携带代际并通过 `is_current_usb_session` 校验，旧会话迟到事件不得污染新会话（问题 7）。清理统一走 `ServerState::reset_session`（幂等）。
- 监听器带「同枚举不重建」闸门：上一会话的设备地址未消失（未重插拔）前不自动重建会话（问题 5）。

## 打开竞态防护（快速 START）

手机进入 AOA 配件模式有约 1.6s 的「断开→重连→配置完成」窗口。桌面打开前先轮询 `active_config_descriptor` 等 SET_CONFIGURATION 完成（最多 2s），再对 open→claim→find_bulk_endpoints 整体重试 8×400ms；WinUSB 路径对 `open_any` 同样重试。诊断 `open_race`/`winusb_open_retry`。曾因缺少此防护出现「快速点 START 后无限僵持」（桌面标记已会话拒绝重试 + 手机 10s accessory 进入超时互相驱动循环）。

## 诊断日志

`usb_diagnostic` 写入 `%LOCALAPPDATA%\NexusPad\debug\usb.log`（unix-ms 时间戳、256KB 轮转）。关键事件：`session_start/session_ready/session_end`（含代际）、`read_loop_diag`（前 20 次读）、`read_loop_alive`（2s 活性）、`read_rate`（2s 帧数与最大间隔）、`read_gap`（>60ms）、`dispatch_slow`（>20ms）、`usb_write`（>10ms）、`phone_diag`、`first_input_dispatch`/`first_frame_type`、`open_race`。诊断只记异常/低频事件，零开销路径不受影响。

## Windows WinUSB 路径

Windows 上常规 `rusb/libusb` 打开 AOA 设备可能受驱动占用影响，因此 `usb_winusb.rs` 使用 Windows SetupAPI 和通用 `GUID_DEVINTERFACE_USB_DEVICE` 枚举接口路径，再按 Google AOA VID/PID 过滤并排除 `MI_01`，最后通过 WinUSB 打开端点。当前实现不再读取注册表中的自定义接口 GUID。读写方向分离到并发任务，避免下行震动或控制消息阻塞上行手柄帧。

排查连接问题时仍应区分：

- 设备未进入 AOA。
- AOA 设备存在但 WinUSB 驱动缺失。
- 接口存在但被其他驱动/进程占用。
- NexusPad 自身已打开设备。

当前桌面设置面板只通过 `check_usb_driver` 和 `driver_version` 展示粗粒度的 USB 可用性与版本信息；早期无 UI 调用方的详细诊断和自动安装接口已经移除。具体的 AOA/WinUSB 打开失败原因以运行日志和实机排查为准。

## Android 原生高频路径

Android 插件可以复制 accessory 文件描述符交给 C++ 快速路径。`nexuspad_usb_fastpath.cpp` 使用高优先级线程，发送最新的手柄快照并允许重复发送最新值，以降低 USB 调度空窗；这条路径只负责上行高频手柄数据，普通控制消息仍由 Kotlin/Dart 通道处理。

## 连接与断开

- USB 监听器需要处理权限未授予、设备拔出、端点关闭和读写超时。
- 设备断开时必须清除 `ServerState` 的 USB 设备名/发送通道、停止手柄和震动。
- 服务停止时向手机发送停止控制帧后再释放设备，给对端一个短暂的清理窗口。
- 不要重新引入 ADB forwarding 作为数据通道，这会破坏低延迟设计。

## 相关工具和资料

根目录的 `test_aoa_connection.ps1` 用于 AOA 实机连通性测试，`releases/` 保存发布产物。早期独立 USB 诊断/连接文档已经移除。Windows 驱动安装属于用户机器级变更，当前代码不提供 USB 驱动自动安装，不能假设驱动必然存在。

## Motion 快路径

Android C++ 发送线程维护独立的最新手柄帧和最新 `MotionSampleV1` 槽，并在同一次 accessory 写入周期组合发送；队列不会随采样率增长。桌面 USB/WinUSB 解析器可从同一字节流连续解出 `0x03` 手柄与 `0x06` motion，并在更新 ViGEm 前执行所有权与序号校验。普通控制消息仍使用原有 TLV 通道。

## 手柄帧 v2 与时钟同步

- 手柄帧 `0x03` payload v2 = 13 字节状态 + 8 字节手机 wall-clock 时间戳（共 24 字节帧）；旧 13 字节帧仍可解码（时间戳为 None）。桌面解码用 `GamepadStateBinary.sample_time_micros`。
- 上行心跳（手机→桌面）payload v2 = `[8B p_send][8B d_echo][8B p_hold]`，桌面读循环解析后交给 `GamepadMetrics.record_heartbeat` 做 NTP 式时钟偏移估计（min-RTT 采样），用于手柄端到端延迟测量。
- 下行心跳 payload = 8 字节桌面 wall-clock 时间戳，由 `heartbeat_frame_bytes()` 生成。

## 手机后台断连状态（2026-11-05）

- 旧 USB 诊断基线曾显示后台期间手机仍约每 500ms 上行，而桌面 Bulk OUT 随后连续超时并触发 `liveness_timeout`。这表明必须分别验证 IN/OUT 端点和双方看门狗，不能只检查 AOA 是否仍枚举。
- 本轮 Android 11 OPPO PCLM10 的 USB 后台测试未观察到主动断开。Android 16 OnePlus PKR110 的 USB 连接功能现已恢复，但其后台保持尚未测试；不能把 LAN 的 Android 16 断连结果外推到 USB。
- Android 侧有 USB 后台心跳、写入代际闸门和前台保活服务；桌面侧有写入错误诊断与统一会话复位。Android 16 USB 若恢复测试，仍需同步确认服务、fd、bulk 方向和 liveness 事件。
- 设备对照和证据边界见 [设备问题报告](../device-issues/android-background-disconnect.md)。
- **搁置状态：已搁置**，恢复条件见 [putOff/android-background-disconnect.md](../putOff/android-background-disconnect.md)。
