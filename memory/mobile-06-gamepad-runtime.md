# 手机端游戏手柄运行时

## 何时读取

当任务涉及 Xbox/DualShock 4 手柄页面、按钮位图、摇杆、扳机、原生触摸快路径、Dart 回退、ViGEm 创建/销毁、手柄偏好或退出清理时读取。

## 主要文件

- `app/lib/screens/gamepad_select_screen.dart`
- `app/lib/screens/gamepad_screen.dart`
- `app/lib/services/native_gamepad_bridge.dart`
- `app/lib/services/gamepad_preferences.dart`
- `app/lib/models/protocol.dart`
- `app/lib/services/ws_service.dart`

## 进入流程

`GamepadSelectScreen` 展示 Xbox、DualShock 4 和自定义布局入口。选择后先向桌面发送 `gc` 创建相应虚拟目标，再打开 `GamepadScreen`。退出手柄页时发送 `gd` 并停止手机原生采样和震动，避免虚拟设备或按键状态残留。

## 状态模型

手柄状态是完整快照：

- 左右摇杆 `lx/ly/rx/ry`：`-1.0..1.0`。
- 左右扳机 `lt/rt`：`0.0..1.0`。
- 按钮：16 位位图。
- TLV 载荷另有 `gyro_flag`：0 = 无 motion，1 = DS4 motion，2 = 右摇杆映射。

Flutter 页面为 Xbox 和 DualShock 4 提供不同视觉/控制家族，但发送到桌面的基础状态结构一致。修改按钮位定义必须同步桌面映射、Android/iOS 原生快路径和自定义布局元素。

## 共享 Flutter UI 与原生采样

Flutter 是唯一手柄界面，继续绘制按钮和响应触摸以提供视觉反馈，同时把各控件在 Flutter 逻辑坐标中的矩形、模式和布局配置交给原生层。

原生层从系统原始/合并触摸事件进行命中测试并生成完整 TLV 手柄帧（v2 = 24 字节：3 字节帧头 + 13 字节状态 + 8 字节手机 wall-clock 时间戳；旧 16 字节帧仍兼容）。WiFi/BLE 帧通过 `gamepadFrame` 回调给 `WsService` 和当前 `TransportChannel`；Android USB 帧则直接进入 C++ 快速发送线程。两条路径共用一套 Flutter UI，同时避免通过 MethodChannel 逐个传递 pointer 事件。

## Dart 回退

若平台不支持原生快路径或配置失败，`GamepadScreen` 使用约 16ms 定时器发送当前 Dart 状态。原生快路径启用后必须取消该定时器，防止同一会话同时出现两套手柄帧。

原生配置依赖首帧布局尺寸和控件 GlobalKey/RenderBox，页面变化后通过调度同步区域。坐标明确标记为 `flutterLogical`，原生层负责与物理像素或窗口坐标换算。

## 控件行为

- 摇杆按触点到中心的向量计算，限制在圆形活动半径内，释放归零。
- 扳机可作为按钮或线性滑动输入，取决于用户偏好。线性模式在按压期间显示实时 `0%..100%`，非线性模式按下后显示 `100%`；填充渐变的深色端位于控制器内侧。
- D-pad 和面键使用按下/释放位图，原生快路径在允许跨键滑动时发布完整按钮位图；Flutter 默认与自定义控件都必须消费这份位图并同步显示视觉高亮，不能只依赖单个 `GestureDetector` 的本地按压态。
- 肩键、摇杆按压、Home/Menu/View/触摸板等有各自位定义。
- 自定义布局复用同一状态输出，不创建新的协议格式。

## 默认手柄 UI 基线

2026-08-13 已完成 Xbox/DualShock 4 默认横屏手柄的真机视觉与操作验收，后续修改应保持以下稳定约束：

- Xbox 与 DualShock 4 的扳机、肩键、摇杆、D-pad 和面键采用同一套响应式定位基线；两种手柄的面键整体与单键尺寸一致。
- DualShock 4 D-pad 使用四个独立的连续圆角楔形按键和靠外侧的圆角三角图标；Xbox D-pad 使用外圆框与内部十字轮廓，方向按压时只对当前方向做实心渐变填充，外圆框不高亮，渐变由按键外围深色过渡到中心根部浅色。
- D-pad 与面键的可见区域和命中区域必须一致。Xbox D-pad 四方向槽位使用稳定 key 和显式 opaque 命中，并由组件自身立即刷新按下/释放视觉状态。
- 肩键、摇杆、Guide/PS、View/Create/Menu 等独占控件不能从其他按键滑入触发，也不能按住后滑出触发其他控件；D-pad 与面键保留允许的跨键滑动行为，并同步显示视觉高亮。
- DualShock 4 触控板当前只实现 UI 与预留回调，不发送触控板输入。其点阵完整铺设，顶部呼吸灯为中间较亮、两端较深的圆角渐变；长按 PS 键退出前一秒切换为红色断连预警。旧的独立 TOUCH 键已移除。
- DualShock 4 几何面键使用自绘并保持线宽、居中一致；摇杆释放动画不得产生无效阴影参数导致的 `dart:ui/painting.dart` 断言。

默认布局的几何、命中和视觉回归集中在 `app/test/gamepad_layout_test.dart`。调整共享控件时必须同时检查 Xbox、DualShock 4 和自定义布局调用方，并确保 Flutter 上报给原生快路径的矩形随真实布局变化更新。

## 偏好设置

`GamepadPreferences` 用 SharedPreferences 保存：

- 是否启用线性扳机。
- 是否接收游戏震动。

这些偏好和 `GyroSettings` 在配置原生快路径时一并传入。DualShock 4 支持关闭、真实 DS4 motion、映射右摇杆；Xbox 只支持关闭或映射右摇杆。设置包含双轴灵敏度、反向、死区、反死区和响应曲线，并由 SharedPreferences 持久化。

## 陀螺仪运行时

Android/iOS 原生层采集角速度与加速度，使用单调时间戳、静止零偏估计、方差门控慢速校准和动态一阶低通。映射模式输出 `radialClamp(manualRightStick + gyroStick)`，因此 gyro 为零时手动右摇杆保持不变；真实模式则发送独立 `MotionSampleV1`。`gyro_flag` 只表示当前手柄快照是否关联真实 motion，不承载传感器值。

## 生命周期约束

- 连接断开时立即停止原生采样、Dart 定时器和游戏震动。
- 页面退出前发送中立状态或销毁手柄，避免卡键。
- 原生 `gamepadClosed` 需要回到统一会话清理路径。
- 高频状态采用快照语义；不要求逐帧必达，但最新状态必须尽快覆盖旧状态。
