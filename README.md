<div align="center">
  <img src="src-tauri/icons/icon.svg" width="88" alt="NexusPad">

  # NexusPad

  **桌面操作，掌中完成。**

  把 Android 手机变成 Windows 电脑的触控板、键盘与可定制游戏手柄。
  Wi-Fi、USB 或 BLE，按你的使用场景连接。

  [![Latest Release](https://img.shields.io/github/v/release/xxxshu/NexusPad?style=flat-square)](https://github.com/xxxshu/NexusPad/releases)
  [![Windows](https://img.shields.io/badge/Windows-10%2F11%20x64-0078D4?style=flat-square&logo=windows&logoColor=white)](#下载安装)
  [![Android](https://img.shields.io/badge/Android-7.0%2B-34A853?style=flat-square&logo=android&logoColor=white)](#下载安装)
  [![License: MIT](https://img.shields.io/badge/License-MIT-5C677D?style=flat-square)](#许可证)

  [下载 Windows 版](https://github.com/xxxshu/NexusPad/releases/download/v0.9.6/NexusPad_0.9.6_x64-setup.exe) ·
  [下载 Android 版](https://github.com/xxxshu/NexusPad/releases/download/v0.9.6/NexusPad_1.0.0.apk) ·
  [查看全部 Releases](https://github.com/xxxshu/NexusPad/releases)
</div>

---

## 产品界面

用一部 Android 手机连接 Windows 电脑，然后把它变成触控板、键盘或游戏手柄。

<p align="center">
  <img src="assets/readme/desktop-connect.png" width="300" alt="NexusPad 桌面端连接界面，可选择局域网、USB 或蓝牙并启动服务">
</p>

<table>
  <tr>
    <td width="50%" align="center"><strong>触控板与键盘</strong></td>
    <td width="50%" align="center"><strong>DS4 风格手柄</strong></td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/readme/touchpad-keyboard.jpg" width="100%" alt="NexusPad 触控板与屏幕键盘界面"></td>
    <td width="50%"><img src="assets/readme/ds4-gamepad.jpg" width="100%" alt="NexusPad DS4 风格虚拟手柄界面，包含方向键、摇杆、肩键和面部按键"></td>
  </tr>
</table>

<details>
<summary>查看 Android USB 连接步骤</summary>

<p align="center">
  <img src="assets/readme/android-usb-guide.jpg" width="420" alt="Android 手机通过 USB 连接 NexusPad 桌面端的五步指引">
</p>
</details>

## 一部手机，覆盖三种使用场景

### 触控板与键盘

手机即电脑的无线指针设备。单指移动、双指滚动与缩放、点击、双击、长按拖动；屏幕键盘提供文字输入、常用功能键和修饰键组合。

### 真正可玩的手机手柄

使用 Xbox 或 DualShock 4 风格布局，也可以自己编辑按键、摇杆和扳机布局。手机陀螺仪可映射到右摇杆；DS4 模式还支持真实 Motion 数据。支持游戏震动回传。

### 按需选择连接方式

Wi-Fi 适合日常无线控制，USB AOA 适合直连，BLE 适合低功耗连接。同一套手机界面和输入状态可切换不同通道。

### 为实时输入设计

Android 手柄触摸由原生事件路径采样，USB 与 Wi-Fi 有专用快速发送通路。桌面诊断页可查看手机采样速率、手柄回报率和端到端延迟，让链路表现可测量。

### 配对与设备审批

使用桌面端显示的 6 位 PIN 配对；已有设备连接时，可在电脑端批准或拒绝新的控制设备。

## 下载与安装

| 设备 | 当前版本 | 下载 |
| --- | --- | --- |
| Windows 10/11 x64 | 桌面端 0.9.6 | [NexusPad_0.9.6_x64-setup.exe](https://github.com/xxxshu/NexusPad/releases/download/v0.9.6/NexusPad_0.9.6_x64-setup.exe) |
| Android 7.0+ | 手机端 1.0.0 | [NexusPad_1.0.0.apk](https://github.com/xxxshu/NexusPad/releases/download/v0.9.6/NexusPad_1.0.0.apk) |

虚拟 Xbox / DS4 手柄需要 Windows 上的 [ViGEmBus 驱动](https://github.com/nefarius/ViGEmBus/releases)。Linux 桌面构建暂未提供；iOS 版本尚未发布。

## 开始使用

1. 在 Windows 电脑安装并启动 NexusPad，选择 Wi-Fi、USB 或 BLE 模式。
2. 打开 Android App：Wi-Fi 模式扫描二维码，或输入桌面端显示的 IP 和端口；USB / BLE 按页面提示连接。
3. 输入桌面端显示的 6 位 PIN。若电脑提示设备审批，在桌面端确认连接。
4. 选择触控板、键盘或游戏手柄开始使用。

Wi-Fi 连接时，手机和电脑需要位于可互相访问的网络中。若无法连接，请检查 Windows 防火墙是否允许 NexusPad 通信。

## 连接与数据流

```mermaid
flowchart LR
    A[Android App] -->|Wi-Fi / USB AOA / BLE| B[Windows 桌面端]
    A --> C[触控板与屏幕键盘]
    A --> D[Xbox / DS4 / 自定义手柄]
    B --> E[鼠标与键盘输入]
    B --> F[ViGEmBus 虚拟手柄]
    F -->|游戏震动| A
```

文本和控制指令使用 JSON；高频手柄与触摸数据使用 TLV 二进制帧。Android 快速输入路径优先发送最新状态，避免积压过期的手柄帧。

## 技术栈

| 部分 | 技术 |
| --- | --- |
| Windows 桌面端 | Tauri 2、Rust、Axum、React、TypeScript |
| Android 手机端 | Flutter、Dart、Kotlin、C++ |
| 输入 | Windows 系统输入 API、ViGEmBus Xbox / DS4 虚拟设备 |
| 连接 | WebSocket、USB AOA、BLE GATT |
| 实时数据 | JSON 控制消息、TLV 二进制帧、Android USB / Wi-Fi 快速通路 |

## 从源码构建

### 前置条件

- Windows 10/11 x64
- [Node.js](https://nodejs.org/) 与 npm
- [Rust stable](https://rustup.rs/) 和 [Tauri CLI v2](https://tauri.app/start/prerequisites/)
- Visual Studio Build Tools（Desktop development with C++）与 WebView2 Runtime
- [Flutter SDK](https://docs.flutter.dev/get-started/install)（构建 Android 端）
- Android SDK、Android NDK 与 JDK 17（构建 Android 端）

若尚未安装 Tauri CLI：

```powershell
cargo install tauri-cli --version "^2"
```

### 桌面端

```powershell
git clone https://github.com/xxxshu/NexusPad.git
cd NexusPad

cd src-tauri/ui
npm install
cd ../..

cargo tauri dev
# 发布构建
cargo tauri build
```

### Android 手机端

```powershell
cd app
flutter pub get
flutter test
flutter build apk --release
```

APK 输出到 `app/build/app/outputs/flutter-apk/app-release.apk`。

## 项目结构

```text
app/                         Flutter 手机端
  lib/screens/               连接、触控板、键盘、手柄与设置
  lib/transport/              WebSocket、USB、BLE 通道
  lib/services/               连接状态、原生桥、震动与偏好
  android/app/src/main/       Android 原生输入与 USB 快速路径
src-tauri/                    Rust + Tauri 桌面端
  src/server.rs               会话、认证与数据分发
  src/input.rs                系统鼠标与键盘输入
  src/gamepad.rs              虚拟手柄与震动反馈
  src/usb.rs                  USB AOA / WinUSB
  src/ble.rs                  BLE GATT 服务
  ui/                         React 桌面管理界面
```

<details>
<summary>WebSocket 消息参考</summary>

### 手机端 → 桌面端

| 动作 | 字段 | 用途 |
| --- | --- | --- |
| `mv` | `x, y` | 鼠标移动 |
| `clk` / `dbl` | `b` | 点击 / 双击 |
| `md` / `mu` | `b` | 鼠标按下 / 释放 |
| `scr` / `pz` | `x, y` / `m` | 滚动 / 缩放 |
| `type` / `key` / `kp` | `t` / `k` | 文字与按键输入 |
| `bs` | `n` | 退格 |
| `ime` / `ime_toggle` / `ime_refresh` | — | 输入法状态 |
| `auth` | `pin` | PIN 配对 |
| `approval_resp` | `r` | 设备审批 |

### 桌面端 → 手机端

| 消息 | 用途 |
| --- | --- |
| `auth_required` / `auth_fail` | 请求认证 / 认证失败 |
| `ctrl_ok` | 连接并取得控制权 |
| `wait` | 等待、繁忙或审批未通过 |
| `approval_req` | 新设备请求连接 |
| `ime_init` / `ime_state` | 输入法状态同步 |

</details>

## 许可证

[MIT](LICENSE)
