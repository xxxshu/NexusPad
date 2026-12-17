# 桌面端 React 管理界面

## 何时读取

当任务涉及桌面窗口界面、连接模式切换、启动/停止按钮、设备状态、设置、Tauri 事件或 UI 与 Rust command 的契约时读取。

## 主要文件

- `src-tauri/ui/src/app/App.tsx`
- `src-tauri/ui/src/app/components/ModeSwitcher.tsx`
- `src-tauri/ui/src/app/components/PinButtonModule.tsx`
- `src-tauri/ui/src/app/components/UsbSessionButton.tsx`
- `src-tauri/ui/src/app/components/StatusIndicator.tsx`
- `src-tauri/ui/src/app/components/SettingsPanel.tsx`
- `src-tauri/ui/src/main.tsx`

## 页面职责

`App.tsx` 负责桌面端主布局和轮询/事件状态；组件按连接场景拆分：

- `ModeSwitcher`：WiFi、USB、BLE 模式选择。
- `PinButtonModule`：WiFi 模式展示二维码/PIN，BLE 模式展示等待设备连接，并共用启动/停止状态切换。
- `UsbSessionButton`：USB 设备 ready、启动、连接中和停止状态。
- `StatusIndicator`：设备和服务连接状态。
- `SettingsPanel`：语言、端口、IME、开机启动、最小化到托盘、ViGEm/USB 驱动状态等设置；语言下拉当前仅维护 UI 状态，不持久化或切换实际语言。**「诊断」页为手柄性能测量面板**——1s 轮询 `get_gamepad_metrics`，大字展示真实回报率（Hz），并列出手机源采样速率、峰值回报率、传输帧率、端到端延迟 p50/p95/p99/max、时钟同步状态、链路 RTT 和状态变化/总帧；「重置」调用 `reset_gamepad_metrics`。此页替代了早期的运动（陀螺仪）诊断面板。

## 状态来源

- 通过 `@tauri-apps/api/core` 的 `invoke` 调用 Rust command。
- 通过 Tauri event 接收连接中、认证、断开和错误通知。
- 周期轮询 `get_status`（当前实现约 750ms）作为状态兜底。

修改状态字段时必须同步检查 Rust `ServerStatus`、React 类型/解构、条件渲染和模式切换禁用逻辑。

## UI 状态语义

桌面 UI 需要区分：服务未运行、USB 设备已就绪、监听中、等待认证/审批、已连接和错误。不能只用 `running` 判断“手机已连接”，也不能把 USB ready 或 BLE TX 已订阅当成已建立业务会话；BLE 只有完成 `ble_hello -> ctrl_ok` 后才显示已连接。

WiFi/BLE 与 USB 的按钮流程不同：USB 先等待本地设备出现，再启动传输；WiFi 需要让手机通过二维码/IP/PIN 加入；BLE 依赖手机端扫描并连接 GATT 服务。

BLE 物理断开或 notify 失败时，Rust 会清除 BLE 设备状态并发出断开事件；服务本身继续运行和广播，因此按钮仍保持 `STOP`（表示可停止服务），状态监视器则应回到等待连接，不能残留“蓝牙设备连接成功”。

## 变更约束

- UI 中的 command 名和参数必须与 `lib.rs` 一致。
- 新增设置时要考虑配置持久化、启动时读取和运行中是否即时生效。
- 连接模式运行中不可切换；按钮禁用和错误提示要覆盖异步竞态。
- 不要把移动端控制界面代码复制进此目录；桌面 UI 只管理桌面服务。
- 保持现有窄窗口、无装饰窗口和托盘交互的视觉约束，优先扩展组件而非重写窗口壳。
