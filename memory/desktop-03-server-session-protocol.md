# 桌面端服务、会话与协议

## 何时读取

当任务涉及 WiFi WebSocket、PIN、设备审批、单控制器规则、消息格式、TLV 帧、心跳或断线时读取。

## 主要文件

- `src-tauri/src/server.rs`
- `src-tauri/src/protocol.rs`
- `src-tauri/src/codec.rs`

## ServerState 职责

`ServerState` 是三种传输共用的会话核心，持有输入模拟器、当前 PIN、活动设备名、WebSocket/USB/BLE 发送通道、虚拟手柄状态、事件通知和 IME 状态。传输层应把已解码消息交给这里的统一处理逻辑，避免各传输重复实现业务规则。

## WiFi 服务

Rust 使用 Axum 只提供 `/ws` WebSocket 路由，不再托管网页。局域网地址用于生成手机 App 可扫描的连接二维码；IP 探测会过滤明显不适合展示的虚拟网卡/VPN 地址。

## 认证与设备审批

- WiFi 使用六位 PIN，PIN 会周期更新。
- 新 WebSocket 客户端先完成 PIN 验证，再进入设备审批流程。
- 桌面端只允许一个活动控制器；新设备获准后会替换旧控制器。
- 审批等待有超时，拒绝、超时或认证失败都不能进入控制状态。
- USB 和 BLE 是本地传输，不复用 WiFi PIN 流程，但物理链路建立不等于控制会话成立。USB 等待 `usb_hello`，BLE 必须完成带 nonce 的应用层握手。

处理认证相关改动时，要同时验证服务器状态、React UI 事件和手机端状态机。

## JSON 控制协议

JSON 使用字段 `a` 作为动作判别。客户端动作包括：

- 鼠标移动、点击、双击、按下/抬起、滚动、缩放。
- 文本输入、按键、按键按下、退格。
- IME 切换和状态刷新。
- 认证、审批响应、主动断开。
- ViGEm 检查、创建/更新/销毁虚拟手柄。

服务器消息包括 `ctrl_ok`、`wait`、`approval_req`、`auth_required`、`auth_fail`、`ime_init` 和 `vigem` 等。BLE 的定向 `ctrl_ok` 额外带 `transport=ble` 和原样 nonce；完整字段以 `protocol.rs`、`ble.rs` 的实际序列化路径和手机端协议模型为准。

## BLE 应用层握手

BLE 客户端在 TX notify 订阅成功后发送 TLV control：

```text
ble_hello(v=1, nonce=<32 个十六进制字符>)
```

桌面 BLE 层先校验版本、nonce 和当前 WiFi/USB 占用状态，再建立 `SESSION_BLE`，并通过当前订阅者定向返回：

```text
ctrl_ok(transport=ble, nonce=<原 nonce>)
```

握手前的普通输入必须丢弃。重复相同 nonce 只重发确认；新 nonce 表示同一 GATT 服务实例上的新业务会话。忙碌时返回带 BLE transport/nonce 的 `wait`，不能误建控制会话。

## TLV 二进制协议

高频数据使用统一格式：

```text
[type: 1 byte][length: 2 bytes, big-endian][payload: length bytes]
```

帧类型：

| 类型 | 值 | 用途 |
| --- | --- | --- |
| Control | `0x01` | JSON 控制数据 |
| Input | `0x02` | 高频移动/滚动 |
| Gamepad | `0x03` | 手柄状态快照 |
| System | `0x04` | 手机端保留并按 JSON 解析；当前 Rust 服务端不主动发送 |
| Rumble | `0x05` | 桌面到手机的震动 |
| Heartbeat | `0xFF` | 心跳（v2 起携带时钟同步字段） |

手柄载荷最少 13 字节：四个大端 `i16` 摇杆、两个 `u8` 扳机、一个大端 `u16` 按钮位图和一个陀螺仪标志。v2 扩展为 21 字节，尾部追加 8 字节手机 wall-clock 时间戳（端到端延迟测量）；旧 13 字节帧仍可解码。震动载荷固定 5 字节：版本、大电机、小电机、租约毫秒和序列号。

## 心跳与时钟同步（v2）

- 下行心跳（桌面→手机）：payload = 8 字节桌面 wall-clock micros（USB 500ms、BLE 500ms、WiFi 通过新增 WS 二进制心跳任务）。
- 上行心跳（手机→桌面）：payload = `[8B p_send][8B d_echo][8B p_hold_us]`，三传输同一 500ms 定时器发送。
- 桌面 `GamepadMetrics.record_heartbeat` 用 NTP 式交换估计手机-桌面时钟偏移：`rtt=(d_rx-d_echo)-p_hold`，`offset=p_send-d_rx+rtt/2`，min-RTT 8 秒窗口采样。
- 手机端每 ~2s 上报 `{"a":"src_rate","hz":N}`（`CSrcRate` / `ClientMsg::SrcRate`）——应用实际拿到的源采样速率，桌面存入 `GamepadMetrics.source_rate_hz`，诊断页显示「手机源采样速率」，与真实回报率对照自证链路零损耗。
- 旧端兼容：旧桌面发 3 字节空心跳、旧手机发 3 字节空心跳，双方都容忍。

## 手柄性能测量

`GamepadMetrics`（`perf.rs`）在三传输的手柄分发入口统一采集：

- 真实回报率：`GamepadStateBinary::same_state`（排除时间戳）判定状态变化，2 秒滚动窗口变化率 + 峰值；传输帧率统计全部帧（含 C++ 1ms 重复帧）。
- 端到端延迟：帧携带的手机时间戳 + 时钟偏移 → 绝对延迟 `arrival - ts + offset`，LatencyWindow 出 p50/p95/p99/max。
- Tauri 命令 `get_gamepad_metrics` / `reset_gamepad_metrics`，桌面设置-诊断页展示。

## 会话与所有权

- 普通输入仅应由当前被确认的控制会话驱动。
- 虚拟手柄有传输所有权，防止其他连接的残留帧更新当前手柄。
- 主动断开、传输关闭、服务器停止都必须释放会话并停止震动/销毁手柄。
- 对二进制流要支持粘包和拆包；不能假设一次读取恰好是一帧。具体重组由相应传输层负责。
- BLE 的 TX 订阅只是物理可达性；`active_ble`、设备名和 UI connected 必须在 nonce 握手成功后设置。

## Motion 与快速数据面

- `MotionSampleV1` 使用 TLV `0x06`，包含版本、有效轴标志、32 位序号、单调微秒时间戳、Q12 陀螺仪、Q8 加速度、校准和精度状态。
- 客户端先用 `caps` 控制消息协商 motion、DS4、右摇杆、UDP 和 BLE 能力；缺失能力时保持兼容回退，不能宣称真实 DS4 motion 可用。
- WiFi 高频状态使用会话绑定的 UDP 数据面，32 字节信封包含版本、标志、128 位令牌、序号和时间戳；WebSocket 继续承载认证与控制。
- `MotionDiagnostics` 按序号统计丢失、实际采样/接收/ViGEm 速率、相对延迟分位数和抖动。跨设备未共享时钟时，延迟值是以最小观测偏移为基线的相对排队延迟。

## 手机后台断连状态（2026-11-05）

- `handle_ws` 鉴权循环和活动消息循环显式处理 `Message::Ping`/`Message::Pong`。此前 2 秒客户端 Ping 导致 PIN 回到 `START` 的独立回归已由真机验证解决；它不代表后台保活已修复。
- 最新手机端结果：Android 16 OnePlus PKR110 的 LAN 后台数秒后主动断开；Android 11 OPPO PCLM10 的 LAN 后台测试未观察到主动断开。Android 16 测试没有同步桌面/手机日志，无法定位是手机进程/网络被系统管理、WebSocket 关闭，还是桌面 liveness/事件复位。
- 设备系统后台管理仅为待验证假设；完整矩阵和证据缺口见 [设备问题报告](../device-issues/android-background-disconnect.md)。
- **搁置状态：已搁置**，恢复条件见 [putOff/android-background-disconnect.md](../putOff/android-background-disconnect.md)。
