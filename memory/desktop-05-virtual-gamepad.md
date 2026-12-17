# 桌面端虚拟手柄与震动反馈

## 何时读取

当任务涉及 Xbox/DualShock 4 虚拟手柄、ViGEmBus、按钮位图、摇杆/扳机映射、手柄连接所有权、震动反馈、ABI 或性能时读取。

## 主要文件

- `src-tauri/src/gamepad.rs`
- `src-tauri/src/vigem_native.rs`
- `src-tauri/src/codec.rs`
- `src-tauri/src/server.rs`
- `src-tauri/build.rs`
- `src-tauri/vendor/vigem-client/`
- `tools/vigem-rumble-probe/`

## 角色分工

`GamepadManager` 提供上层生命周期和状态更新接口；Windows 下由 `vigem_native.rs` 通过 vendored ViGEmClient 创建虚拟 Xbox 360 或 DualShock 4 设备。非 Windows 平台不能假定具备等价实现。

## 生命周期

1. 客户端发送创建手柄请求，类型为 `xbox` 或 `ps`。
2. 服务为当前传输建立虚拟目标，并记录手柄所有者。
3. 后续 JSON `gp` 或 TLV `0x03` 快照更新同一个目标。
4. 客户端主动断开、传输关闭、服务停止或所有权变化时销毁目标。

每次更新都必须验证传输所有权，避免旧连接或并发连接污染当前手柄。

## 状态映射

- 四个摇杆轴在协议中为归一化浮点或有符号 16 位整数。
- LT/RT 为 `0..255` 扳机值。
- 按键使用位图，Xbox 与 DS4 在本地分别映射为对应报告结构。
- `GamepadStateBinary`（`codec.rs`）v2 增加 `sample_time_micros: Option<u64>`（21 字节 payload 尾部 8 字节时间戳；旧 13 字节帧为 None）。`same_state()` 只比较 13 字节语义状态、排除时间戳——「真实回报率」统计用它判定状态变化。
- 修改按钮位定义时必须同步手机端布局/原生快路径、`codec.rs` 和两种虚拟目标映射。

## 手柄测量挂钩

`ServerState::handle_usb_gamepad_binary` 与 `handle_binary_msg`（BLE/WiFi/UDP 共用）在所有权校验后调用 `GamepadMetrics.record_frame(state, transport)`，三传输统一采集真实回报率与端到端延迟。`GamepadManager::kind_name()` 暴露当前虚拟目标类型（xbox/ds4/none）。测量不影响更新路径：记录是轻量计数 + 有界延迟窗口。

## 震动反馈

ViGEm 输出反馈被转换为统一 `RumblePayload`，再通过当前活动传输返回手机：

```text
[version][large motor][small motor][lease ms][sequence]
```

- Xbox 使用目标回调接收反馈。
- DS4 使用输出报告等待/读取机制。
- 最新反馈采用合并策略，避免高频反馈队列堆积。
- 停止震动具有更高优先级，防止手机在断线或消息丢失后持续振动。
- `lease_ms` 和 `sequence` 让手机端能够拒绝陈旧反馈并在租约到期后自动停止。

## 本地构建与 ABI

`build.rs` 通过 `cc` 构建 ViGEm C/C++ 桥接代码。`vigem_native.rs` 定义 Rust FFI 边界；结构体布局、回调签名和线程生命周期都属于 ABI 约束，不能只改 Rust 一侧。

项目含针对以下内容的测试或探针：

- 震动 TLV 编解码。
- 最新反馈合并与停止反馈优先级。
- FFI 结构布局/ABI。
- `tools/vigem-rumble-probe/` 的双目标震动实机探测。

## 性能约束

- 手柄状态是快照，不需要无界排队；实时性优先于逐帧必达。
- 反馈线程不能阻塞输入更新线程。
- 销毁目标前要停止回调/等待任务，避免悬空指针和退出时竞态。
- 驱动未安装时应向 UI/客户端返回明确状态，而不是让整个输入服务崩溃。

## DS4 Motion

DualShock 4 目标使用 `DS4_REPORT_EX` 和 `vigem_target_ds4_update_ex`。最新手柄与 motion 状态存入有界 latest-wins 槽，由固定 250Hz worker 合并提交；旧 motion 序号被拒绝，退出或所有权变更时清槽。角速度和加速度只在 ViGEm 边界转换为上游 DS4 报告单位，ABI 尺寸、偏移、饱和和校准缩放由 Rust golden tests 固定。Xbox 目标不宣称真实 motion，只接受右摇杆映射结果。
