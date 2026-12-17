# NexusPad iOS 构建与 iPhone SE3 安装搁置计划

## 状态

- 状态：已搁置
- 搁置日期：2026-09-13
- 搁置范围：iOS/macOS 工具链准备、iOS 编译、签名、iPhone SE3 安装和真机验收
- 当前阶段：不继续执行 iOS 构建，不修改 iOS 工程，不操作 iPhone

本计划由原 iOS 构建与安装交接文档整理而来。搁置不是“iOS 已完成”，而是暂时停止执行；当前仓库没有 macOS/Xcode 编译证据，也没有 iPhone 安装或真机验收证据。

## 搁置决策与费用边界

本阶段只考虑将来使用免费的个人开发测试路径，不考虑任何发布或需要付款的方案：

1. 恢复时必须有一台可以实际运行 Xcode 的实体 Mac。优先使用用户已有、借用或组织已经提供的 Mac，不新增租赁、云主机、CI、USB 转发或其他服务费用。
2. iPhone SE3 必须通过数据线连接到运行 Xcode 的同一台 Mac。插在当前 Windows 电脑上的数据线不会自动让远程 Mac 或 GitHub-hosted runner 访问手机。
3. 使用用户自己的 Apple Account/Personal Team，通过 Xcode 或 Flutter 将 Development/Debug 构建直接安装到用户本人的 iPhone SE3。
4. 不上传 App Store Connect，不使用 TestFlight，不发布到 Apple Store，也不办理 Apple Developer Program 付费会员。
5. 安装后是否启动、点击、输入、截图、读取设备状态、采集日志和进行功能验收，必须按用户当时明确授权的范围执行。

在没有可用实体 Mac 的情况下，基于“零新增费用、不发布”的约束，任务应保持搁置；Windows 上不存在可替代 Xcode/iOS SDK 的本地构建命令。

## 研究结论

### 工具链与平台

- Flutter 的 iOS 工具链要求 macOS 和 Xcode；Windows 只能进行 Dart/Flutter 通用层检查，不能证明 iOS 工程可以编译。
- CocoaPods 或 Flutter 支持的 Darwin 依赖管理必须在 Mac 上重新生成和解析。不能把 Windows 工作树里的生成配置、缓存或路径直接当作 Mac 构建输入。
- 免费 Personal Team 支持在 Xcode 中对个人设备进行开发测试，但不提供 App Store Connect/TestFlight/正式分发资格。其设备数量、签名有效期和能力限制以 Apple 当前政策为准，恢复时重新核对。
- TestFlight、App Store Connect 和正式分发需要 Apple Developer Program；该路径不符合当前费用边界，已排除。

官方资料：

- [Flutter：Set up iOS development](https://docs.flutter.dev/platform-integration/ios/setup)
- [Flutter：Build and release an iOS app](https://docs.flutter.dev/deployment/ios)
- [Apple：Choosing a membership](https://developer.apple.com/support/compare-memberships/)
- [Apple：Membership details and pricing](https://developer.apple.com/programs/whats-included/)
- [FlutterBluePlus：iOS permissions](https://pub.dev/packages/flutter_blue_plus#add-permissions-for-ios)

### 当前仓库事实

1. iOS 工程位于 `app/ios`，包含 `Runner.xcworkspace`、`Runner.xcodeproj`、`AppDelegate.swift`、`SceneDelegate.swift` 和 `NativeGamepadInputPlugin.swift`。
2. 当前 Flutter SDK 为 3.44.2，Dart 为 3.12.2；项目 `.metadata` 对应 Flutter revision `c9a6c48423`。
3. `Runner` 的 iOS 部署目标为 13.0，目标设备族为 iPhone/iPad，Swift 版本为 5.0；这些设置与当前 Flutter 和已解析插件的最低 iOS 版本相容。
4. Bundle ID 当前为 `com.nexuspad.nexuspadApp`，工程没有提交用户的 `DEVELOPMENT_TEAM`。恢复时必须在 Xcode 选择用户的 Personal Team，并确认 Bundle ID 对该 Team 唯一；如被占用，再改成唯一 ID。
5. 当前仓库没有 `app/ios/Podfile`，也没有 `app/ios/Pods`。在 Mac 上应先运行 `flutter pub get` 重新生成平台工具文件，再检查 Flutter 实际生成的依赖管理文件；不得把 `flutter create --platforms=ios .` 作为无审查的恢复手段，因为它可能覆盖现有 AppDelegate、SceneDelegate、原生插件引用和 Xcode 设置。
6. 当前 `app/ios/Flutter/Generated.xcconfig` 和 `flutter_export_environment.sh` 含有 Windows 路径（例如 `D:\flutter`、`E:\Code\NexusPad\app`），属于生成文件；在 Mac 上必须重新生成，不能直接复用。
7. 当前工作树存在大量既有未提交修改和生成文件。恢复 iOS 任务时不得使用 `git reset --hard`、整库清理或覆盖无关改动。
8. [Info.plist](../app/ios/Runner/Info.plist) 当前存在孤立的 `</string>`，XML 解析失败；这是恢复构建前必须修复的阻塞项。
9. 应用使用 `flutter_blue_plus` 的 iOS BLE 路径，但当前 `Info.plist` 没有 `NSBluetoothAlwaysUsageDescription`；恢复 BLE 真机测试前必须补充合法的用途说明。相机用途说明已经存在，局域网用途说明也已经存在。
10. iOS 原生桥通道为 `com.nexuspad.gamepad/native`，显示刷新通道为 `com.nexuspad.display`。iOS 手柄帧当前仍为 16 字节 v1，没有 Android v2 的 8 字节 wall-clock 时间戳；这会使端到端延迟显示为 `--`，不是首轮构建失败。
11. iOS 原生插件包含 CoreMotion、Network、原始触摸采样和后台清理逻辑；这些只能在 Mac/Xcode 和真实 iPhone 上编译、安装和验证，Windows 静态阅读不能代替实机结果。

### 已有通用层证据

- Windows 上 `flutter test --no-pub` 已通过 106 项。
- Windows 上 `flutter analyze --no-pub` 只有 `connection_screen.dart` 中交接前已知的 4 条 `use_build_context_synchronously` 信息，没有分析错误。
- 这些结果只能作为 Flutter/Dart 通用层基线，不能作为 iOS 编译、签名、安装或真机功能已完成的证据。

## 搁置时的完成度

- Android 横屏、卡片修复、自动化测试和 Debug APK 安装：按原交接记录保留，不属于本次搁置范围。
- iOS 工程静态核对：已完成部分事实核验。
- macOS/Xcode 构建：0%，未执行。
- iPhone SE3 配对、签名和安装：0%，未执行。
- iOS 真机功能验收：0%，未执行。

不得把仓库中存在 `xcodeproj`、`xcworkspace` 或 Swift 源文件，误写成“iOS 已构建”或“已安装”。

## 恢复条件

只有同时满足以下条件，才恢复本计划：

1. 用户明确要求继续 iOS 构建/安装。
2. 有一台可访问且不产生新增费用的实体 Mac，能够运行 Xcode、Flutter 和所需的 Darwin 依赖工具。
3. iPhone SE3 能物理连接到该 Mac；用户能够解锁设备并处理 Trust this computer、Developer Mode 和开发证书信任提示。
4. 用户接受仅安装到本人设备的 Personal Team 开发测试，不要求 TestFlight、多人分发或 App Store Connect。
5. 恢复前先确认当前工作树和 iOS 文件是否又发生变化，重新读取 `memory-Index.md` 及本任务需要的手机端记忆文件。

如果上述任一条件不满足，继续保持搁置，不通过付费服务或发布渠道绕过条件。

## 恢复后的最短执行顺序

### 1. 保护工作树并复核源码

- 在 Mac 上使用独立副本或安全同步方式，不覆盖 Windows 工作树中的用户修改。
- 先修复 `app/ios/Runner/Info.plist` 的非法 XML，并加入 `NSBluetoothAlwaysUsageDescription`；修改前后保留 diff。
- 不删除 `NativeGamepadInputPlugin.swift`、`SceneDelegate.swift`、现有 Flutter 插件注册和 Android 回退代码。

### 2. 在 Mac 上重新生成依赖和平台文件

在 `app` 目录按当前项目锁定版本执行：

```sh
flutter doctor -v
flutter pub get
```

然后检查 `app/ios/Podfile`、Pods 或 Flutter 选择的其他 Darwin 依赖管理结果。只有在工具链生成/要求 CocoaPods 时，才执行对应的 `pod install`；不要凭猜测手工复制 Podfile，也不要运行会覆盖工程的脚手架命令。

### 3. 先做无设备构建基线

```sh
flutter analyze --no-pub
flutter test --no-pub
flutter build ios --debug --no-codesign
```

保留第一个真实失败点和完整版本信息。不要通过删除插件、放宽测试、升级整套工具链或修改协议来制造通过。

### 4. 配置 Personal Team 并直接安装

- 用 `open app/ios/Runner.xcworkspace` 打开工作区；若没有 Pods，则以 Mac 上 Flutter 生成的实际结果为准。
- 在 Xcode 的 Runner target → Signing & Capabilities 中选择用户的 Personal Team，确认 Bundle ID 唯一和自动签名状态。
- 将 iPhone SE3 连接到该 Mac，完成 Trust this computer、Developer Mode、设备配对和开发证书信任。
- 从 `flutter devices` 的实际输出读取设备 ID，再使用 Xcode Run 或 `flutter run -d <设备ID>` 安装 Development/Debug 构建。
- 安装完成后立即停止，后续启动、点击、输入、截图、日志和功能验收遵守用户当时授权范围。

### 5. 分层验收

如果用户另外授权功能测试，再依次验证连接页、横屏页面、手柄原生触摸与 Flutter 视觉、BLE/WiFi、后台中立帧和断连复位。iOS 不支持 Android USB AOA，不能照搬 Android USB 验收步骤；v1 手柄帧缺少时间戳也应按已知差异记录。

## 明确排除的方案

以下方案在本搁置计划中不执行：

- App Store Connect、TestFlight、App Store 发布和外部测试员邀请。
- Apple Developer Program 付费会员、企业签名或其他付费 Apple 分发资格。
- 付费云 Mac、付费 CI、租赁 Mac 和 USB 转发服务。
- 将 iOS 构建交给 GitHub-hosted runner 后再假设它能访问当前 Windows 上插着的 iPhone。
- 为了本次安装统一版本号、删除旧回退代码或补做 iOS v2 时间戳协议。
- 在仓库、交接文档、聊天消息或 CI 日志中保存 Apple 密码、证书私钥、配置文件原文或 API 私钥。

## 恢复后回写要求

恢复并完成某一阶段后，必须记录 Mac、Xcode、Flutter、CocoaPods/其他依赖管理版本、构建命令、实际产物、签名类型、Bundle ID 和失败点。构建成功不等于安装成功，安装成功也不等于用户完成连接、手柄、触控板和断连验收；在用户没有明确验收前，状态仍应写为“待用户验收”。
