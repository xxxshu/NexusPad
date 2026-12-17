# 桌面端构建、依赖与发布

## 何时读取

当任务涉及 Rust/React 构建、Tauri 打包、依赖、窗口配置、资源目录、平台条件编译、发布产物或版本号时读取。

## 主要配置

- `src-tauri/Cargo.toml`：Rust crate、Tauri 2、Axum/Tokio、Enigo、rusb、Windows API 和 `cc` 构建依赖。
- `src-tauri/tauri.conf.json`：应用名、版本、开发服务器、前端产物、窗口和 NSIS/deb 打包目标。
- `src-tauri/ui/package.json`：React/Vite/Tailwind/MUI/Lucide/Motion 依赖和前端脚本。
- `src-tauri/build.rs`：Tauri 构建和 ViGEm 原生代码编译入口。
- `.github/workflows/release.yml`：当前发布工作流。

## 构建关系

Tauri 开发/构建前会运行桌面 React UI 的 Vite 命令，前端产物位于 `src-tauri/ui/dist`。Rust 连接服务不再包含额外网页资源。

## 平台条件

- `usb_winusb.rs` 和 `vigem_native.rs` 仅在 Windows 条件编译。
- Windows 依赖 `windows` crate 的设备、GATT、SetupAPI、线程和文件系统 API；当前 Rust 源码不再使用注册表 API。
- Linux/macOS 共享通用服务和输入抽象，但硬件驱动与 BLE/虚拟手柄能力不可默认等价。

## 版本注意

当前 Rust/Tauri 产品版本为 `0.9.6`。React UI 包自身版本是 `0.6.1`，Flutter `pubspec` 另有移动端版本号；修改发布版本时必须核对 Rust、Tauri 配置、移动端和 UI 显示文本，避免只改一处。

## 发布范围

工作流包含 Windows x64、Linux x64 和 Linux ARM64 目标；自动 tag 触发当前已注释，只保留手动 `workflow_dispatch`。发布目录中已有历史安装包和 APK，它们是产物，不应作为源码修改目标。

## 构建排查顺序

1. 先确认 Node/npm、Rust/Cargo、Tauri CLI 和平台 SDK 可用；桌面 UI 当前使用 `package-lock.json`，CI 通过 `npm install` 安装依赖。
2. 单独构建 `src-tauri/ui`，排除 TypeScript/Vite 错误。
3. 再构建 Rust，重点查看条件编译和原生 ViGEm/WinUSB 链接。
4. 最后执行 Tauri bundle，并检查桌面 UI、图标和配置资源是否进入包。

不要因为编译缓存、`target/`、`node_modules/` 或历史安装包变化而修改记忆文件；这些属于生成状态，只有在用户要求更新项目状态时才应记录。
