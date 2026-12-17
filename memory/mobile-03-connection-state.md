# 手机端连接状态与会话管理

## 何时读取

当任务涉及 `WsService`、连接状态、三种传输互斥、认证、审批、重连、服务确认、消息分发、主动断开或页面共享连接时读取。

## 主要文件

- `app/lib/services/ws_service.dart`
- `app/lib/transport/transport.dart`
- `app/lib/models/protocol.dart`
- `app/lib/codec/frame_types.dart`
- `app/lib/codec/tlv_codec.dart`

## 状态模型

`ConnState` 包括：

- `disconnected`：没有活动连接。
- `connecting`：底层连接或本地传输等待桌面确认。
- `waitingAuth`：WiFi 等待用户提交 PIN。
- `waitingApproval`：等待已有控制器审批接管。
- `connected`：已获得控制权，可以发送受保护的控制消息。
- `error`：连接或协议流程失败。

`TransportKind` 为 `none`、`wifi`、`usb`、`ble`。`hasControl` 是消息发送守卫，不能用“底层 socket/GATT/USB 已打开”替代它。

## 单一活动传输

`WsService` 使用静态 `_globalTransportOwner` 和 `_globalActiveTransport` 约束整个进程只保留一种活动传输。获得所有权时挂接 `NativeGamepadBridge`，释放所有权时解绑。

这解决了连接页仍在导航栈、多个页面可能持有服务引用，以及 USB/BLE 自动连接与用户手动 WiFi 连接竞态的问题。任何新增连接入口都必须先经过这套所有权检查。

## WiFi 流程

`connect(host, port)` 创建并拥有 `WsChannel`，等待服务器消息驱动状态：

1. WebSocket 建立。
2. `auth_required` -> `waitingAuth`。
3. 提交 PIN；如果已有控制器，可能进入 `waitingApproval`。
4. `ctrl_ok` -> `connected`，设置 `hasControl` 和 `hasEverControlled`。
5. 仅曾经获得过控制权的意外断线才安排自动重连；主动断开会清除该标志。

## USB/BLE 流程

`connectTransport` 接收外部创建的 `TransportChannel`，因此 `WsService` 通常不拥有并销毁该通道，只负责订阅消息和管理会话。USB 与 BLE 都必须使用 `waitForServerAck: true`，物理通道就绪后仍保持 `connecting` 和 `hasControl=false`。

- USB 每 200ms 发送 TLV control `usb_hello`，直到收到 `ctrl_ok`。
- BLE 为每轮会话生成 16 字节随机 nonce，每 200ms 发送 `ble_hello(v=1, nonce)`；只接受同时匹配 `transport=ble` 和当前 nonce 的 `ctrl_ok`。
- 本地传输确认总超时默认为 6 秒。超时会进入 `error`、释放全局传输所有权并关闭通道，不能留下“手机已连接、桌面仍等待”的假状态。

只有确认成功后才设置 `hasControl=true`、进入 `connected`、上报能力并允许连接页导航。若修改本地传输握手，必须同时更新桌面 `server.rs`/`ble.rs`、USB/BLE 处理和连接页的导航条件。

## 心跳与时钟同步（v2）

- 连接确认后每 500ms 发送一帧上行心跳（**WiFi 也发**，不再跳过），payload = `[8B p_send=本机 wall-clock micros][8B d_echo=最近收到的桌面心跳时间戳][8B p_hold=收到桌面心跳到回发的持有 micros]`。
- 收到桌面下行心跳（0xFF，payload ≥ 8B）时记录 `_lastDesktopHb = (桌面时间戳, 本机接收时刻)`，供下一帧回填同步字段；`_stopHeartbeat` 时清空。
- **心跳回调必须整体 try/catch**：心跳是两端 liveness 的保命线，任何构建/发送异常都不允许杀死定时器。曾因 `clamp(0, 0xFFFFFFFFFFFFFFFF)` 抛异常（Dart 十六进制字面量 `0xFFFFFFFFFFFFFFFF` 按有符号解析为 **-1**，clamp 下界大于上界）导致心跳定时器死亡 → 手机静默 → 桌面 2.5s liveness 超时 → 约 3 秒断连（有输入时手柄帧替心跳保命，故表现为「不操作才断连」）。回归测试见 `lifecycle_reset_test.dart`。
- 下行 liveness：每 500ms tick 检查上一 tick 是否收到任何下行帧，连续 5 tick（约 2.5s）静默判定桌面失联，走统一被动断连入口。

## 发送路径

- `sendMessage`：有控制权时发送 JSON，适合点击、按键、文本、IME 和生命周期消息。
- `sendBinaryMsg`：移动、滚动和手柄状态优先编码为 TLV；不支持二进制的消息回退 JSON。
- 原生手柄桥提供的帧已经是完整 TLV。WiFi/BLE 通过专用 `gamepadFrame` 回调写入当前传输；Android USB 启用原生快速发送后由 C++ 线程直接写 accessory，不再经过 `WsService.sendBinaryMsg`。
- 手柄帧 v2 = 24 字节 TLV（13 字节状态 + 8 字节手机 wall-clock 时间戳）；接收方长度检查均为「至少 16 字节」以兼容旧 16 字节帧。

协议常量和载荷布局必须与桌面端 `codec.rs` 保持逐字节一致。

## 接收路径

传输统一产生 `TextMessage`、`BinaryMessage` 或 `TransportClosedMessage`。`WsService`：

- 将 JSON 解析为 `ServerMsg` 并更新认证、审批、IME、ViGEm 和控制状态。
- 从 TLV 中识别 control/system/rumble 等下行帧。
- 把震动帧交给 `GameRumbleService`。
- 底层关闭时停止原生手柄和震动，清理状态并按规则决定是否重连。
- BLE 的 `TransportClosedMessage` 会清除手机端控制状态并让连接页回到可扫描/连接状态；迟到的旧 generation 回调不能清理新连接。

## 主动断开与清理

`disconnect` 会：

1. 停止手机震动和原生手柄采样。
2. 取消重连和本地传输确认定时器。
3. 尝试发送 `disconnect` 控制消息。
4. 关闭当前传输订阅。
5. 清除控制状态、审批信息和传输类型。
6. 释放全局传输所有权并通知 UI。

## 关键约束

- `isConnected` 表示已取得控制权，不等价于物理链路打开。
- 主动断开不能自动重连；网络意外断开是否重连由 `hasEverControlled` 决定。
- 处理重复 `ctrl_ok`、迟到的关闭事件和页面 dispose 时必须保持幂等。
- 更名 `WsService` 会影响面很大；在没有明确重构任务时应保留名称并理解其真实职责。

## BLE 验收状态

当前 Android 真机已验证 `subscribe -> ble_hello -> ctrl_ok`、触控板和手柄输入、主动断开后的双方状态清理以及再次连接，蓝牙连接方式验收完成并基本符合预期。已测 ColorOS/HeyTap 配件服务导致的固定约 31 秒断开属于设备系统兼容性边界，不应将其解释为 `WsService` 握手超时；详情见 `device-issues/coloros-heytap-gatt-read-timeout.md`。

## Android 后台断连状态（2026-11-05）

- `paused/hidden` 不应直接结束活动会话；`detached` 才是手机端主动结束连接的生命周期边界。此行为已调整。
- 最新用户实测：Android 16 OnePlus PKR110 的 LAN 会在后台数秒后主动断开；Android 11 OPPO PCLM10 用户测试 LAN/USB/蓝牙均未观察到主动断开。Android 16 USB 后台保持未测（USB 连接现已恢复），Android 16 BLE 未测。
- 部分手机系统后台管理是用户提出的可能原因，但设备型号和 Android 版本未受控，Android 16 LAN 也没有同步日志，不能归因于系统或排除应用/传输/桌面问题。细节见 [设备问题报告](../device-issues/android-background-disconnect.md)。
- 现有实现包含 500ms 上行心跳、下行静默检测和原生保活桥。曾加入 2 秒 `dart:io` WebSocket Ping 导致桌面 PIN 回到 `START` 的独立回归已修复；后续修改保活时仍须同步检查鉴权阶段 Ping/Pong。
- **搁置状态：已搁置**，恢复条件和已尝试方案见 [putOff/android-background-disconnect.md](../putOff/android-background-disconnect.md)。
