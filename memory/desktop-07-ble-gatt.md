# 桌面端 BLE GATT

## 何时读取

当任务涉及 BLE 服务端、Windows GATT、UUID、通知/写入、连接状态、跨平台限制或 BLE 与 USB/WiFi 的会话差异时读取。

## 主要文件

- `src-tauri/src/ble.rs`
- `app/lib/transport/ble_channel.dart`
- `src-tauri/src/server.rs`
- `src-tauri/Cargo.toml`

## 服务定义

桌面端 Windows BLE 服务使用固定服务 UUID `4e5c0001...`（完整值以 `ble.rs` 为准），包含：

- TX 特征（UUID 末段 `0002`）：桌面端通过 notify 向手机发送控制响应、IME 状态和震动帧。
- RX 特征（UUID 末段 `0003`）：手机通过 write without response 向桌面端发送控制和高频输入。

修改 UUID、属性或 MTU 相关逻辑时，必须同步 Flutter BLE 通道和手机扫描/订阅逻辑。

## 服务端流程

`start_ble_server` 在 Windows 上注册并广播 GATT 服务，监听 TX 的订阅集合和 RX 写入事件，并把完成握手后的 TLV/控制消息交给统一服务分发。TX 出现订阅者只表示物理 GATT 通道可用，不能直接授予业务控制权。

当前 Windows 实现只保留 `GattSubscribedClient` 用于定向 notify，不创建 `GattSession`，不启用 `MaintainConnection`，也不依赖 `SessionStatusChanged` 判断业务会话。服务端每 500ms 发送一个下行 heartbeat notify，payload 为 8 字节桌面 wall-clock 时间戳（手机端时钟同步，v2）；通知失败会释放当前 BLE 业务会话，但 GATT 服务继续广播并等待下次连接。

当前实现对非 Windows 平台没有等价的服务端能力，不能把 `cfg` 外的空实现误认为已经支持 macOS/Linux BLE 服务。

## 数据约束

- BLE RX 写入可能天然按单次 write 交付，也可能受平台缓冲影响；解析层不能依赖 WebSocket 的消息边界。
- 手柄帧应走紧凑 TLV；认证/控制消息可使用 JSON 控制帧。
- 手机端使用 FIFO 控制写入，并分别只保留最新的手柄和 motion 快照，避免 BLE 队列积压。
- 桌面端回传震动必须服从序列号和租约语义。

## 会话规则

手机订阅 TX 后，桌面等待 `ble_hello(v=1, nonce)`。只有版本和由 32 个十六进制字符组成的 nonce 合法、且 WiFi/USB 没有占用控制权时，桌面才设置 `active_ble`、`ble_device_name` 和 `connected_device`，并定向返回 `ctrl_ok(transport=ble, nonce)`。握手前的普通输入一律丢弃；重复 nonce 可重复确认，新 nonce 可接管同一服务实例上的新会话。

订阅归零、notify 失败或服务停止时，必须清空 nonce、活动订阅者、解码器和 BLE 状态，并销毁 BLE 所有的虚拟手柄。物理断线只释放当前会话，不停止整个 GATT 服务；桌面随后回到等待状态。

## 当前成熟度

Windows BLE 连接、应用层握手、触控板、手柄、主动断开后的等待状态和再次连接已经通过 Android 真机验收，当前功能基本符合预期。macOS/Linux 仍没有等价 BLE 服务端能力。

已确认的设备兼容性边界：OnePlus PKR110、ColorOS build `PKR110_16.0.7.200(CN01)` 上的 `com.heytap.accessory` 16.34.16 会暴露 `0xBB15/0x9890`，Windows 对其读取无响应后约 30 秒主动断链。临时禁用该系统包后连接持续超过 2 分钟，证明固定约 31 秒断开来自厂商配件服务路径，而不是 NexusPad GATT 会话逻辑。该结论只适用于已测设备和版本；详细记录见 `device-issues/coloros-heytap-gatt-read-timeout.md`。

调试其他 BLE 问题时优先检查 UUID、特征属性、Windows 蓝牙权限、notify 订阅、应用层 nonce、手机 MTU/PHY 和厂商 GATT 服务，不要先修改协议格式。

## 高频记录与分片

- Motion 使用固定 18 字节 `BleMotionRecordV1`（类型 `0x07`），即使 MTU 协商失败也能放进默认 20 字节 ATT payload；桌面解码器负责扩展 16 位序号和低位时间戳回完整单调序列。
- 较长离散控制 TLV 使用 `BleFragmentV1`（类型 `0x08`）显式分片，按 message id、start/end 标志有界重组；错误顺序或超过 4096 字节时丢弃并重置。
- 手机控制帧保持 FIFO，手柄和 motion 各自 latest-wins。能力消息上报实际协商 MTU 和 PHY 请求状态，桌面诊断页展示它们。
