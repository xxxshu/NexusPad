# 手机端传输层

## 何时读取

当任务涉及 WebSocket、Android USB Accessory、BLE GATT、消息边界、TLV 拆包、写入队列、断线通知或 `TransportChannel` 抽象时读取。

## 主要文件

- `app/lib/transport/transport.dart`
- `app/lib/transport/ws_channel.dart`
- `app/lib/transport/usb_channel.dart`
- `app/lib/transport/ble_channel.dart`
- `app/lib/services/ws_service.dart`

## 统一接口

`TransportChannel` 只负责收发和底层连接状态，不负责 PIN、审批、自动重连或控制权。它暴露 `connect`、`disconnect`、`sendText`、`sendBinary`、`dispose` 和消息流。

消息类型为：

- `TextMessage`：JSON 文本。
- `BinaryMessage`：完整或由通道重组后的 TLV 数据。
- `TransportClosedMessage`：非 WebSocket 通道的明确关闭通知。

业务状态由 `WsService` 管理；不要把认证逻辑下沉到通道实现。

## WebSocket

`WsChannel` 连接 `ws://host:port/ws`，等待 `ready` 后把 String 和二进制列表转换为统一消息。它保留 WebSocket close code，并通过 `onDisconnect` 通知 `WsService` 判断是否重连。

WebSocket 自带消息边界，因此一条二进制消息通常可直接上交；仍应由协议层验证帧头和长度。

## USB

`UsbChannel` 仅在 Android 通过以下通道连接原生插件：

- MethodChannel：`com.nexuspad.usb`
- EventChannel：`com.nexuspad.usb/stream`

连接流程为检测 accessory、请求权限、打开 accessory、订阅原生下行流。USB 没有 host、port 或 close code。文本消息会先包装为 TLV control 帧，再走二进制写入。

USB 读取是字节流，`_rxBuffer` 会拼接分片并循环调用 `TlvCodec.decode`，既处理拆包也处理粘包。残留缓冲超过 TLV 最大尺寸时视为流失步并断开。

原生数据可能早于 Dart 监听建立，因此通道最多暂存 64 条消息并在首个监听器出现时刷新。关闭通知有幂等保护，避免 EventChannel error/done 重复清理。

普通控制、触控板和 Dart 回退手柄帧仍通过 `UsbChannel` 写入；Android 原生手柄快路径启用时，24 字节手柄快照（v2，含 8 字节时间戳；旧 16 字节帧仍兼容）由 C++ 发送线程直接写 accessory，以绕过 Dart/MethodChannel 高频发送链路。下行心跳（0xFF，11 字节）在 `WsService._onMessage` 解析桌面时间戳。

## BLE

`BleChannel` 使用 `flutter_blue_plus`：

- Service：`4e5c0001-f2cb-4931-a20c-7b1981273948`
- TX notify：`4e5c0002-f2cb-4931-a20c-7b1981273948`
- RX write without response：`4e5c0003-f2cb-4931-a20c-7b1981273948`

扫描按服务 UUID 过滤，并把同一物理桌面端的地址别名整理为逻辑设备。逻辑设备保留本轮发现的真实候选，按 bond、可连接性、RSSI 和最近时间排序；连接失败时完成清理后尝试同组下一候选。

单次连接依次完成连接、服务发现、TX/RX 校验和 notify 订阅，每个阶段有独立超时。连接订阅使用 generation 隔离迟到回调；失败或断开时统一取消 connection/notify 订阅、清空特征引用、写入槽和分片状态。Android 在 GATT 建立阶段遇到可重试的 `133/GATT_ERROR` 时，会关闭旧 GATT、退避 750ms 并自动重试一次。

连接先使用默认 MTU；服务发现后 Android 请求高连接优先级、2M PHY 和 MTU 517，协商失败时继续使用系统实际值。18 字节 motion 紧凑记录与 24 字节 v2 手柄帧在 MTU 517 下单包传输；手柄帧判定兼容旧 16 字节帧（`length >= 16`）。

BLE 写入调度分两类：

- 控制帧使用 FIFO，保证离散命令顺序。
- 手柄帧和 motion 帧各自只保留最新快照，防止高频输入在慢速 GATT 队列中累积。

控制帧优先于待发送的高频快照。超过当前 ATT 载荷的控制 TLV 使用 `BleFragmentV1` 分片；下行 notify 也支持对应的有界重组。写入失败或远端物理断开会产生一次 `TransportClosedMessage` 并清理 GATT。

GATT 建立和 notify 订阅完成只表示 `BleChannel` 可收发。连接页随后要求 `WsService` 完成 `ble_hello -> ctrl_ok` nonce 握手，成功前不能进入业务已连接状态或发送受保护输入。

## 修改约束

- 三个通道都必须遵守相同的文本/二进制语义。
- USB/BLE 文本必须包装为 TLV control；不能直接发送裸 JSON 字节。
- USB 流必须继续支持任意拆包/粘包。
- BLE 若修改 MTU 或分片协议，要同步桌面 GATT 解析，不能只改手机端。
- 高频手柄状态适合 latest-wins；认证、断开和设置命令不能被覆盖。
- BLE 物理链路、应用层控制权和 UI 已连接状态是三个不同阶段，不能互相替代。

## 高频传输

- USB：Android 原生 C++ 同时维护手柄和 motion 最新槽，组合写入 accessory。
- WiFi：WebSocket 能力协商成功后，Android/iOS 原生层用会话令牌向桌面 UDP 端点以 4ms pacing 发送最新组合快照；未就绪或失败时回退 WebSocket。桌面在 WS 连接上新增 500ms 下行二进制心跳（8 字节时间戳 payload），供手机端时钟同步。
- BLE：手柄和 `BleMotionRecordV1` 分别 latest-wins，控制 TLV 通过 `BleFragmentV1` 有序发送；断开时必须清除所有槽和分片状态。桌面 BLE 下行心跳每 500ms 一次（原 5s），携带 8 字节时间戳。

## 当前验收与兼容性

Android 真机已完成 BLE 扫描、握手、触控板、手柄、主动断开和再次连接验收，流畅度在高优先级、2M PHY 和 MTU 协商恢复后符合预期。已测 ColorOS/HeyTap 版本存在独立的厂商 GATT 约 31 秒断链问题；隔离厂商配件服务后连接超过 2 分钟稳定，详见 `device-issues/coloros-heytap-gatt-read-timeout.md`。不要通过降低 NexusPad 数据速率来掩盖该系统兼容性问题。

## Android 后台断连状态（2026-11-05）

- 用户测试显示 Android 16 OnePlus PKR110 的 LAN 后台数秒后主动断开；Android 11 OPPO PCLM10 的 LAN、USB、蓝牙后台测试未观察到主动断开。
- Android 16 USB 后台保持未测试；USB 链路连接功能现已恢复，但这不代表其后台保持通过。Android 16 BLE 后台保持也未测试。
- 旧 USB 诊断曾观察到手机仍发送约 500ms 一次心跳，而桌面 Bulk OUT 随后连续超时；这只能说明上行路径一度存活，不能证明 Android 进程、下行 fd 或桌面 liveness 状态完整。
- 设备/系统后台管理是待验证假设；设备问题报告与当前搁置状态见 [android-background-disconnect.md](../device-issues/android-background-disconnect.md) 和 [putOff/android-background-disconnect.md](../putOff/android-background-disconnect.md)。
- ADB 仅用于日志和设备状态观测，不是 USB AOA 数据通道；恢复排查时抓日志前必须确认无线 ADB 在线。
