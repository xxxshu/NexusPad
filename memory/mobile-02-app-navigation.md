# 手机端应用入口与页面导航

## 何时读取

当任务涉及 Flutter 启动、主题、屏幕方向、应用生命周期、首屏、认证页、首页、页面跳转或服务实例的所有权时读取。

## 主要文件

- `app/lib/main.dart`
- `app/lib/screens/connection_screen.dart`
- `app/lib/screens/auth_screen.dart`
- `app/lib/screens/home_screen.dart`
- `app/lib/screens/gamepad_select_screen.dart`
- `app/lib/screens/settings_screen.dart`
- `app/lib/services/display_refresh_service.dart`

## 应用入口

`main.dart` 先初始化 Flutter binding 和 `DisplayRefreshService`，再运行 `NexusPadApp`。应用使用 Material 3 浅色主题，主色为蓝色，首屏固定为 `ConnectionScreen`；导航观察器用于在路由变化时重新请求最高刷新率。

## ConnectionScreen

连接页是 WiFi、USB 和 BLE 的统一入口，默认保持竖屏并使用 edge-to-edge 系统 UI。它拥有：

- 一个 `WsService` 会话管理器。
- 一个 `UsbChannel` 和 USB accessory 自动探测/连接逻辑。
- 一个 `BleChannel` 和扫描/连接状态。
- 一个 `MobileScannerController`，用于读取桌面二维码。

底部模式切换的索引为：`0=局域网`、`1=USB`、`2=蓝牙`。切换页签不等于切换活动会话；若其他传输已连接，`WsService` 会拒绝新传输。

### WiFi

二维码或手动输入解析出主机与端口后调用 `WsService.connect`。收到 `auth_required` 后进入 `AuthScreen`，认证成功再进入首页。摄像头只在应用前台、连接页可见、局域网页签选中且尚未连接时运行，页面离开或摄像头停止后会重新请求高刷新率。

### USB

连接页每约 500ms 查询 accessory 状态。检测到 USB accessory 后自动切换到 USB 页签并尝试打开通道。已有活动 USB 流时不再反复枚举 accessory，避免部分厂商系统短暂返回空列表而误断开。

USB 打开后调用 `connectTransport(..., waitForServerAck: true)`，保持文件描述符开启并等待桌面端启动服务。只有收到 `ctrl_ok` 才导航首页。

### BLE

用户触发扫描后，页面展示按广播指纹归并的逻辑桌面设备；选择设备时，`BleChannel` 按候选优先级建立 GATT、发现服务并订阅 notify，再交给 `WsService`。BLE 不走 WiFi PIN 页，但必须使用 `waitForServerAck: true` 完成 `ble_hello -> ctrl_ok` nonce 握手；只有确认成功才导航首页。握手失败、物理断开或主动断开后，页面清理旧状态并回到可扫描/连接状态。

## AuthScreen

认证页监听同一个 `WsService`：

- 输入配对码并发送 `auth`。
- 收到 `approval_req` 时展示接受/拒绝对话框。
- `auth_fail` 时清空输入并允许重试。
- `ctrl_ok` 后以无动画替换当前路由并进入 `HomeScreen`；早期直达触控板或手柄选择的兼容路由已经移除。

返回认证页时会主动断开，避免留下后台会话。

## HomeScreen 与功能导航

首页接收而不新建 `WsService`，提供触控板/键盘和游戏手柄两类入口。进入手柄前会查询 ViGEm 状态；未安装时提示用户在桌面端处理驱动。

首页右上角统一进入 `SettingsScreen`。设置页按通用设置、触控板设置和手柄设置分组；手柄选择页不再单独提供设置入口。

页面链路概念上为：

```text
ConnectionScreen
  -> AuthScreen（仅 WiFi）
  -> HomeScreen
       -> TouchpadScreen
       -> GamepadSelectScreen
            -> GamepadScreen
            -> CustomLayoutListScreen
```

## 生命周期约束

- `ConnectionScreen` 在下层页面打开时仍可能保留在导航栈中，因此不能因一次探测空结果关闭真实 USB 会话。
- 页面跳转时必须传递现有 `WsService`，不能创建第二个服务争夺全局传输。
- 应用进入 `detached` 时主动断开；普通路由切换不应断开。
- 页面销毁时分别释放摄像头、USB/BLE 通道、监听器和定时器；若只是导航到子页面，不能提前 dispose 共享会话。
