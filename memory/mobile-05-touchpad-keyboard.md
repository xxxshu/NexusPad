# 手机端触控板与键盘

## 何时读取

当任务涉及触控板手势、鼠标移动、点击/拖拽、双指滚动、缩放、三指快捷操作、惯性、屏幕键盘、IME 或触觉反馈时读取。

## 主要文件

- `app/lib/screens/touchpad_screen.dart`
- `app/lib/services/touchpad_preferences.dart`
- `app/lib/utils/gesture_engine.dart`
- `app/lib/utils/haptic.dart`
- `app/lib/models/protocol.dart`
- `app/lib/services/ws_service.dart`

## 职责分工

`TouchpadScreen` 负责页面、键盘区域和将手势回调转换为协议消息；通用设置页负责触控板灵敏度 UI，`TouchpadPreferences` 统一持久化并应用灵敏度。`GestureEngine` 只处理原始 pointer 序列和手势判定。高频移动/滚动通过 `sendBinaryMsg` 发送 TLV，点击、按键、文本和 IME 等离散动作发送 JSON。

## 手势模式

`GestureMode` 包括 idle、singleFinger、scroll、pinch、drag 和 threeFingerSwipe。主要行为：

- 单指移动：平滑 delta、按速度分三段加速，并保留亚像素余量。
- 单指轻点：左键；短时间近距离连续轻点：双击。
- 长按：单指静止 250ms 后按下鼠标进入拖拽，所有手指抬起或取消时释放。
- 双指轻点：右键。
- 双指同向移动：水平/垂直滚动，带曲线、灵敏度和惯性。
- 双指距离主导变化：缩放。
- 三指滑动：固定跟踪最先按下的三根手指，其中至少两根同向移动 20 逻辑像素后触发快捷操作；整段三指序列只允许触发一次。

双指阶段先判别 pinch 或 scroll；若短时间内不能明确判定，会回退为滚动。三指进入后会抑制剩余两指/单指的后续处理，防止抬指过程中误触点击或滚动。抬起和系统取消事件都会先使用末次坐标再判定方向，以兼容真机合并末次移动或抢占触摸序列的事件流。

## 灵敏度与惯性

移动灵敏度限制在 `0.5..5.5`；滚动灵敏度限制在 `0.0..1.0`。慢速滚动使用线性曲线保证精细控制，快速滚动使用有限加速。惯性使用约 16ms 定时器并持续衰减，任何新 pointer down 都会立即停止惯性。

灵敏度只应在一个层级生效。`TouchpadPreferences` 使用 `sensitivity` 键保存 0.0..1.0 的 UI 值，设置页按 1% 步进显示。当前标尺规定新 50% 等于旧 100%：滚动倍率为 `value`，移动倍率为 `0.5 + value * 5.0`。`sensitivity_scale_version=2` 用于把旧保存值减半且只迁移一次；修改时要核对 UI 显示值和实际缩放，避免手机与桌面重复放大。

右键手势标签单独显示 450ms；其他手势反馈仍使用默认 900ms。

## 触觉反馈

`Haptic` 为点击、拖拽开始/结束和滚动刻度提供本地触觉。滚动反馈按累计距离和最小时间间隔节流，不能在每个 pointer move 上直接震动。游戏震动是另一条服务链路，不应与 UI 触觉混用。

## 屏幕键盘和 IME

触控板页面提供屏幕键盘、修饰键、快捷键、文本输入、退格和 IME 切换。协议区分：

- `key`：一般按键或组合键。
- `kp`：需要经过桌面 IME 处理的按键。
- `type`：直接输入文本。
- `bs`：连续退格。
- `ime_toggle` / `ime_refresh`：切换或刷新桌面输入法状态。

桌面回传 `ime_init` 后由 `WsService.imeStatus` 驱动 UI。新增键位时必须与桌面 `input.rs` 的键名映射一致。

键盘组合键由 `TouchpadScreen` 维护。Win 键采用“按住等待”语义：按下时只记录状态，下一次按键发送 `win+...` 组合；若没有后续按键，抬起时才发送单独的 `win`。Fn 快捷键、字母键、方向键、Space、Enter、退格和符号键都必须继承该状态。组合修饰键顺序固定为 `win`、`ctrl`、`shift`、`alt`。

符号页使用 `kp` 发送物理键位名称（例如 `comma`、`shift+slash`），而不是 `type` 直接注入 ASCII 字符。Windows 平台通过 `SendInput` 的 OEM 虚拟键码发送这些键，使当前桌面 IME 决定输出中文或英文标点。

## 清理约束

- 页面退出、断线或 pointer cancel 必须释放鼠标按下状态。
- dispose 时取消长按、惯性和其他定时器。
- 手势回调发送前仍受 `WsService.hasControl` 保护。
- 三指滑动测试覆盖四个方向、短距离移动、取消事件末次坐标、反向移动防误触、单次触发和抬指抑制，修改状态机时应同步扩展测试。
