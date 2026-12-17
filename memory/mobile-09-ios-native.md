# 手机端 iOS 原生层

## 何时读取

当任务涉及 iOS 原始触摸、coalesced touches、Flutter 手柄共享 UI、MethodChannel、应用后台清理、显示刷新率或 iOS 平台能力差异时读取。

## 主要文件

- `app/ios/Runner/AppDelegate.swift`
- `app/ios/Runner/NativeGamepadInputPlugin.swift`
- `app/ios/Runner/SceneDelegate.swift`
- `app/lib/services/native_gamepad_bridge.dart`
- `app/lib/services/display_refresh_service.dart`

## 插件注册

`AppDelegate` 在隐式 Flutter engine 初始化后注册生成插件、`NativeGamepadInputPlugin` 和 `DisplayRefreshPlugin`。两个原生插件的通道名称与 Android/Flutter 保持一致：

- `com.nexuspad.gamepad/native`
- `com.nexuspad.display`

`SceneDelegate` 当前只继承 Flutter 默认实现，没有额外会话逻辑。

## 原生触摸采样

`NativeGamepadInputPlugin` 在 Flutter host view 上添加自定义 `UIGestureRecognizer`。识别器：

- `cancelsTouchesInView = false`，不阻止 Flutter 接收同一触摸。
- 不延迟 touches began/ended。
- 不阻止或被其他手势识别器阻止。
- 在 move 中使用 `event.coalescedTouches` 处理系统合并的高频样本。

插件接收 Flutter 逻辑坐标区域，为左右摇杆和线性扳机维护 touch owner，对按钮和 D-pad 做矩形命中，然后生成完整 16 字节 TLV 手柄帧，通过 `gamepadFrame` MethodChannel 回调 Flutter。状态未变化时不重复发布，强制清理时发送中立帧。

**与 Android 的已知差异（v2 时间戳）**：iOS 目前仍生成 16 字节 v1 帧，未追加 8 字节时间戳；桌面解码兼容，真实回报率照常测量，但 iOS 上的端到端延迟显示为 `--`（需在 iOS 编码器补齐时间戳后才有）。

## 支持的方法

iOS 原生插件处理：

- `configureSharedGamepad`
- `setSharedGamepadEnabled`
- `stopSharedGamepad`

为了保持跨平台桥契约，震动方法会返回成功但当前不执行原生游戏震动；iOS 没有原生布局编辑器实现。调用方必须允许这些平台能力缺失并回退。

## 生命周期

应用进入后台时，如果共享手柄正在启用，插件会先发布中立状态，再禁用识别器状态并向 Flutter 发送 `gamepadClosed`。这条清理路径不能省略，否则桌面虚拟手柄可能保留按键或摇杆。

## 显示刷新率

`DisplayRefreshPlugin` 创建并保留 `CADisplayLink`。在 iOS 15+ 使用 `preferredFrameRateRange` 将最小、最大和首选值设为屏幕 `maximumFramesPerSecond`；旧系统使用 `preferredFramesPerSecond`。Flutter 在启动、恢复和路由变化后重复请求。

与 Android 一样，这属于刷新率偏好，不应被解释为实际每一帧都达到最高频率。

## 修改约束

- iOS 与 Android 的区域配置字段、按钮位和 TLV 字节序必须保持一致。
- 触摸识别器必须继续让 Flutter 收到事件，否则共享 UI 的视觉反馈会失效。
- 新增平台方法时要同步 `NativeGamepadBridge`，并为不支持平台定义明确返回语义。
- iOS 当前没有 USB AOA；不要在通用 Flutter 层假设 `UsbChannel` 可用。
- 游戏震动目前在 iOS 原生桥中是空操作，应在产品描述和测试中保持诚实。

## CoreMotion 与 WiFi 快路径

`NativeGamepadInputPlugin` 使用 `CMMotionManager` 的原始 gyro/accelerometer 更新和高优先级串行 `OperationQueue`，生成与 Android 相同语义的偏置校准、动态低通、右摇杆融合和 `MotionSampleV1`。WiFi 协商后，`WifiUdpFastPath` 基于 `NWConnection` UDP 以 4ms 周期发送 latest-wins 组合快照，并在后台、传输切换、停止和析构时取消连接与 timer。

iOS 代码必须在 macOS/Xcode 上编译并用真机核对 CoreMotion 坐标方向、采样率和后台恢复；Windows 上只能做工程引用与静态结构检查。

## iOS 构建与安装边界

- iOS 构建、签名、iPhone SE3 安装和真机验收目前搁置，详见 [`putOff/ios-build-install.md`](../putOff/ios-build-install.md)。目前没有 macOS/Xcode 编译或设备安装证据。
- 当前 Runner 使用 iOS 13.0 部署目标，Bundle ID 为 `com.nexuspad.nexuspadApp`，但 Team 由 Xcode/用户账户决定，不能从仓库静态配置推断可签名。
- 当前仓库没有 `app/ios/Podfile` 或 `Pods`；恢复时应先在 Mac 上运行 `flutter pub get`，检查 Flutter 实际生成的依赖管理结果，不得无审查运行 `flutter create --platforms=ios .` 覆盖现有原生工程。
- 当前 `app/ios/Runner/Info.plist` 存在非法孤立 `</string>`，且缺少 BLE 所需的 `NSBluetoothAlwaysUsageDescription`；这两项是恢复构建/真机 BLE 验证前的已知阻塞项。
- 零新增费用范围只接受实体 Mac 上使用免费 Personal Team 对本人 iPhone 直连安装；TestFlight、App Store Connect、付费 Developer Program 和付费远程构建不属于此模块的恢复方案。

## 最近变更点

- 2026-09-13：记录 iOS 构建路径的暂停状态、免费直装边界、缺失依赖文件、生成路径污染、plist 合法性和 BLE 权限阻塞项。

## 搁置状态

- 搁置：iOS 原生工程构建、签名、iPhone SE3 安装与真机验证；恢复条件和执行顺序见 [`putOff/ios-build-install.md`](../putOff/ios-build-install.md)。
