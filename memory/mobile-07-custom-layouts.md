# 手机端自定义手柄布局

## 何时读取

当任务涉及自定义手柄布局模型、schema、元素坐标、保存/重命名/删除、布局列表、Android 原生编辑器或自定义布局运行时渲染时读取。

## 主要文件

- `app/lib/models/gamepad_layout.dart`
- `app/lib/screens/custom_layout_editor_screen.dart`
- `app/lib/screens/custom_layout_list_screen.dart`
- `app/lib/screens/gamepad_screen.dart`
- `app/lib/services/native_gamepad_bridge.dart`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/NativeCustomLayout.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/NativeCustomLayoutEditorActivity.kt`
- `app/android/app/src/main/kotlin/com/nexuspad/nexuspad_app/NativeGamepadView.kt`

## 数据模型

`GamepadLayout` 当前 schema 版本为 2，包含布局 ID、名称、手柄家族和元素列表。手柄家族为 Xbox 或 DualShock 4；自定义布局仍需选择一个家族，以决定面键命名、视觉和桌面虚拟目标类型。

`LayoutElement` 描述控件类型、ID、标准化位置与百分比尺寸。位置使用归一化坐标，使布局能适配不同屏幕；运行时再转换为页面实际尺寸。保留的 `custom` 元素 ID/类型用于区分用户布局元素。

模型层集中维护家族支持的控件目录、显示名称、基础尺寸和兼容过滤。读取旧 JSON 时会归一化坐标/尺寸、忽略当前家族不支持的控件、按 `controlId` 去重，并保证元素 ID 唯一。

## 持久化

`LayoutStorage` 使用 SharedPreferences 保存 JSON 列表，支持：

- 加载全部布局。
- 保存或覆盖单个布局。
- 保存完整列表。
- 按 ID 删除。

读取时要考虑旧 schema、缺失字段和未知元素；迁移应集中在模型解析层，而不是散落到页面。

## 列表与编辑流程

`CustomLayoutListScreen` 负责：

- 加载和展示布局。
- 创建并命名新布局。
- 打开 Flutter `CustomLayoutEditorScreen`。
- 重命名、使用和删除布局。
- 在连接断开时停止后续手柄启动流程。

Flutter 编辑器直接编辑布局副本，使用根 Stack 提供的沉浸式全屏坐标区域和覆盖式控件板，不再创建额外的画布容器：页面不再有顶部栏，布局名称、保存和退出操作均集成在控件板中；新建布局点击保存后返回列表并弹出命名框。控件板可通过标题空白区拖到全屏区域内任意可见位置，支持折叠/展开；面板左侧纵向放置手柄类型与控件选择表单，右侧为方向微调区，底部横排尺寸滑块和“移除控件”按钮，表单标签保留顶部空间、添加控件字段下移至尺寸行上方，底部操作行与顶部保持一致的内边距，选择状态合并显示在“添加控件”字段中。面板保持紧凑但为左右分区保留至少 320 逻辑像素宽度。控件通过全屏区域点选后以主题蓝色柔和光晕高亮，不再绘制矩形选框。编辑器支持控件选择/添加、单指拖动、每次 1px 的方向微调（长按持续重复）、0% 到 100% 缩放；新标尺的 50% 对应历史 100% 基础尺寸，实际控件尺寸按滑块值的两倍换算，最大为历史 200%。同时支持删除非 Custom 控件，以及切换 Xbox/DS4 家族前确认并清除旧家族控件。保存返回完整布局；取消、系统返回和页面销毁都不会覆盖原布局。编辑器进入时锁定横屏，退出后恢复竖屏偏好。

Android 原生 `NativeCustomLayoutEditorActivity`、`NativeCustomLayout`、`NativeGamepadView` 和 MethodChannel 分支目前仅作为回退比对保留，不再是默认入口。必须在用户完成真实设备的新建、编辑、取消、保存、重命名和使用布局验收后再删除。

## 运行时

选择“使用布局”后，`GamepadScreen` 根据元素列表定位控件，并将最终矩形同步给原生共享手柄快路径。编辑器和运行时通过公开的 `GamepadLayoutControl` 共享 Xbox/DS4 控件渲染适配层，避免编辑态另做一套视觉。自定义布局只改变控件位置、尺寸和家族，不改变 TLV 手柄协议。

## 编辑约束

- 新元素类型必须同时支持模型序列化、Flutter 编辑器、运行时绘制/命中和原生快路径命中；在旧原生编辑器删除前还需同步回退实现。
- 坐标变换必须区分归一化布局坐标、Flutter 逻辑坐标和 Android 物理坐标。
- ID 应稳定，重命名布局不能改变布局 ID。
- 删除当前使用布局时要避免页面继续持有失效对象。
- schema 升级要保留旧布局的可读性，并为模型迁移增加测试。

## 现有测试

`app/test/custom_layout_test.dart` 直接覆盖 Flutter 编辑器的创建、命名、编辑、取消、保存、重命名、添加、拖动、长按微调、缩放、删除、家族切换确认、旧 JSON 往返兼容、窄画布边界、控件板覆盖/拖动/折叠以及编辑器/运行时坐标一致性。`app/test/gamepad_layout_test.dart` 除默认 Xbox/DS4 几何外，还覆盖两个家族完整自定义控件目录、面键按钮位、自定义 D-pad 不显示中心圆，以及自定义控件对原生按钮位图的视觉状态同步。方向微调按钮按“上 / 左右 / 下”排布，去除悬浮微调文案并支持按住连续移动；尺寸标尺测试覆盖新 50% 对应旧 100% 以及新 100% 对应旧 200%。2026-08-31 最终全量 Flutter 测试为 89 项通过，静态检查仅剩 `connection_screen.dart` 中既有的 4 条异步 Context 提示。

自定义布局运行时不得同时渲染默认顶部扳机/肩键；所有控件都应只来自布局元素，否则相同命中 `GlobalKey` 会冲突。共享 `GamepadLayoutControl` 的 Xbox/DS4 D-pad 不再启用遗留中心圆；DS4 D-pad 仍要抵消组件自身的 1.15 倍外扩，使最终矩形严格匹配 schema 尺寸。布局字段 `sizePercent` 保留历史实际尺寸语义（100 为基础尺寸），编辑器滑块仅以 0.5 倍显示它，因此无需升级 schema，也不会改变已有布局的实际几何。

原生快路径是自定义布局的真实输入拥有者；它通过完整按钮位图反馈当前按压状态。`GamepadScreen` 必须把该位图传入 `GamepadLayoutControl`，再由共享 `DPadWidget.nativeButtons` 与 `FaceBtn.nativeActive` 绘制高亮。只依赖各个 Flutter `GestureDetector` 会在按住滑到相邻 D-pad/面键时保留旧目标的本地状态，导致“实际触发但 UI 不亮”。Android 通过 `gamepadVisualState` 回调，iOS 也必须在发布原生帧时发送同名视觉状态回调。
