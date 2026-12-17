# 桌面端系统输入与 IME

## 何时读取

当任务涉及鼠标、触控板手势落地、键盘、文本注入、快捷键、IME 状态、平台差异或输入资源释放时读取。

## 主要文件

- `src-tauri/src/input.rs`
- `src-tauri/src/platform/mod.rs`
- `src-tauri/src/platform/windows.rs`
- `src-tauri/src/platform/macos.rs`
- `src-tauri/src/platform/linux.rs`
- `src-tauri/src/server.rs`

## InputSimulator

`InputSimulator` 是协议消息到操作系统输入的统一入口，底层主要使用 `enigo`。它处理：

- 相对鼠标移动和滚动。
- 左/中/右键点击、双击、按下与抬起。
- 键盘按键、组合键、退格和文本输入。
- 缩放等手势到平台快捷键的转换。
- IME 切换键模拟。

初始化失败时运行时允许采用延迟初始化，以免桌面服务因输入后端暂时不可用而完全无法启动。

## 键名与平台映射

手机端发送的是协议层键名，`input.rs` 将其映射为 Enigo 或平台按键。增加新键位时要检查：

1. 手机端发送名称。
2. `protocol.rs` 是否能接收对应动作。
3. `input.rs` 的通用映射。
4. Windows/macOS/Linux 是否需要专属处理。
5. 现有 Windows 键映射测试是否需要扩展。

不要在 UI 层直接编码操作系统扫描码。

## IME

桌面端既能模拟物理 IME 切换键，也能读取并推送当前输入法状态。服务启动或状态变化时，服务器向客户端发送 `ime_init`。

- 用户可配置 IME 切换组合键，例如 Shift、Ctrl+Space 或 CapsLock。
- 未配置时使用平台默认策略。
- 平台模块负责查询当前 IME/输入源状态以及必要的原生调用。
- 服务端存在周期性 IME 状态监测，避免客户端状态长期过期。

## 平台差异

- Windows：有较完整的系统 API 与键位处理，也是当前主要目标平台。
- macOS：通过平台模块处理输入源/IME 相关能力。
- Linux：部分场景依赖桌面会话能力，并有 `xdotool` 等后备路径；Wayland/X11 行为不可默认等价。

## 资源与安全约束

- 服务停止时调用输入模拟器的关闭流程，释放可能保持按下的键和鼠标状态。
- 断线或异常消息不能留下持续按键/鼠标按下状态。
- 高频移动和滚动优先走二进制路径，离散按键与文本保留 JSON，避免为了统一形式牺牲可维护性。
- 修改输入缩放、符号方向或灵敏度时，要同时检查手机端手势算法，避免桌面端和客户端重复放大。

Windows 输入补充：`InputSimulator::press_key` 优先走平台 `SendInput`，以保留物理键语义。OEM 键名映射位于 `platform/windows.rs`（如 `comma`=VK_OEM_COMMA、`period`=VK_OEM_PERIOD、`quote`=VK_OEM_7），供手机符号页的 `kp` 消息使用；这样中文 IME 可按系统状态转换中英文标点。Win 组合同样使用 `SendInput`，组合字符串按 `win+ctrl+shift+alt+主键` 生成。
