import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class AppLocalizations {
  const AppLocalizations(this.locale);

  final Locale locale;

  static const supportedLocales = <Locale>[
    Locale('zh'),
    Locale('en'),
    Locale('ja'),
  ];

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations) ??
        const AppLocalizations(Locale('zh'));
  }

  String _text(String key) {
    final language = _translations[locale.languageCode] ?? _translations['en']!;
    return language[key] ?? _translations['en']![key] ?? key;
  }

  String get settings => _text('settings');
  String get back => _text('back');
  String get generalSettings => _text('generalSettings');
  String get language => _text('language');
  String get chooseInterfaceLanguage => _text('chooseInterfaceLanguage');
  String get touchpadSettings => _text('touchpadSettings');
  String get mouseSensitivity => _text('mouseSensitivity');
  String get mouseSensitivityHint => _text('mouseSensitivityHint');
  String get sensitivity => _text('sensitivity');
  String get gamepadSettings => _text('gamepadSettings');
  String get gameRumble => _text('gameRumble');
  String get gameRumbleHint => _text('gameRumbleHint');
  String get linearTriggers => _text('linearTriggers');
  String get linearTriggersHint => _text('linearTriggersHint');
  String get gyroscope => _text('gyroscope');
  String get ds4GyroHint => _text('ds4GyroHint');
  String get xboxGyroHint => _text('xboxGyroHint');
  String get outputMode => _text('outputMode');
  String get xSensitivity => _text('xSensitivity');
  String get ySensitivity => _text('ySensitivity');
  String get deadzone => _text('deadzone');
  String get antiDeadzone => _text('antiDeadzone');
  String get invertX => _text('invertX');
  String get invertY => _text('invertY');
  String get responseCurve => _text('responseCurve');
  String get off => _text('off');
  String get ds4Motion => _text('ds4Motion');
  String get mapRightStick => _text('mapRightStick');
  String get linear => _text('linear');
  String get precisionAim => _text('precisionAim');
  String get fastResponse => _text('fastResponse');
  String get save => _text('save');
  String get disconnectQuestion => _text('disconnectQuestion');
  String get disconnectHint => _text('disconnectHint');
  String get cancel => _text('cancel');
  String get confirm => _text('confirm');
  String get touchpad => _text('touchpad');
  String get gamepad => _text('gamepad');
  String get selectGamepadLayout => _text('selectGamepadLayout');
  String get customLayout => _text('customLayout');
  String get customLayoutHint => _text('customLayoutHint');
  String get deleteLayout => _text('deleteLayout');
  String get deleteLayoutQuestion => _text('deleteLayoutQuestion');
  String get edit => _text('edit');
  String get rename => _text('rename');
  String get delete => _text('delete');
  String get noCustomLayouts => _text('noCustomLayouts');
  String get createLayout => _text('createLayout');
  String get layoutControls => _text('layoutControls');
  String get nameLayout => _text('nameLayout');
  String get renameLayout => _text('renameLayout');
  String get layoutNameHint => _text('layoutNameHint');
  String get layoutControllerType => _text('layoutControllerType');
  String get layoutControlPanel => _text('layoutControlPanel');
  String get layoutHidePanel => _text('layoutHidePanel');
  String get layoutShowPanel => _text('layoutShowPanel');
  String get layoutAddOrSelectControl => _text('layoutAddOrSelectControl');
  String layoutAddOrSelectControlLabel(String? selected) {
    if (selected == null || selected.isEmpty) return layoutAddOrSelectControl;
    return _text(
      'layoutAddOrSelectControlSelected',
    ).replaceAll('{name}', selected);
  }

  String get layoutChooseControl => _text('layoutChooseControl');
  String get layoutNoControlSelected => _text('layoutNoControlSelected');
  String layoutSelectedControl(String name) =>
      _text('layoutSelectedControl').replaceAll('{name}', name);
  String layoutControlSize(int percent) =>
      _text('layoutControlSize').replaceAll('{percent}', '$percent');
  String get layoutRemoveControl => _text('layoutRemoveControl');
  String get layoutSwitchControllerType => _text('layoutSwitchControllerType');
  String get layoutSwitchControllerTypeWarning =>
      _text('layoutSwitchControllerTypeWarning');
  String get layoutLeftStick => _text('layoutLeftStick');
  String get layoutRightStick => _text('layoutRightStick');
  String get deviceApproval => _text('deviceApproval');
  String get approvalRequest => _text('approvalRequest');
  String get reject => _text('reject');
  String get accept => _text('accept');
  String get waitingApproval => _text('waitingApproval');
  String get enterPairingCode => _text('enterPairingCode');
  String get approvalHint => _text('approvalHint');
  String get pairingCodeHint => _text('pairingCodeHint');
  String get connect => _text('connect');
  String get pinLengthError => _text('pinLengthError');
  String get connectDesktop => _text('connectDesktop');
  String get lan => _text('lan');
  String get bluetooth => _text('bluetooth');
  String get continueLabel => _text('continueLabel');
  String get manualIp => _text('manualIp');
  String get connectedServer => _text('connectedServer');
  String get canContinue => _text('canContinue');
  String get cameraUnavailable => _text('cameraUnavailable');
  String get cameraPermission => _text('cameraPermission');
  String get usbSteps => _text('usbSteps');
  String get usbStep1 => _text('usbStep1');
  String get usbStep2 => _text('usbStep2');
  String get usbStep3 => _text('usbStep3');
  String get usbStep4 => _text('usbStep4');
  String get usbStep5 => _text('usbStep5');
  String get waitingDesktopConfirm => _text('waitingDesktopConfirm');
  String get waitingDesktopStart => _text('waitingDesktopStart');
  String get usbReady => _text('usbReady');
  String get scanningDevices => _text('scanningDevices');
  String get scanButtonHint => _text('scanButtonHint');
  String get ensureBluetooth => _text('ensureBluetooth');
  String get connecting => _text('connecting');
  String get scanning => _text('scanning');
  String get scanBluetooth => _text('scanBluetooth');
  String get manualConnect => _text('manualConnect');
  String get ipAddress => _text('ipAddress');
  String get port => _text('port');
  String get touchpadLabel => _text('touchpadLabel');
  String get scroll => _text('scroll');
  String get pinch => _text('pinch');
  String get drag => _text('drag');
  String get multiTouch => _text('multiTouch');
  String get rightClick => _text('rightClick');
  String get lanMode => _text('lanMode');
  String get bleMode => _text('bleMode');
  String get otherConnectionActive => _text('otherConnectionActive');
  String get bluetoothDisabled => _text('bluetoothDisabled');
  String get noNexusPadDevice => _text('noNexusPadDevice');
  String get scanFailed => _text('scanFailed');
  String get bleConnectFailed => _text('bleConnectFailed');
  String get usbOpenFailed => _text('usbOpenFailed');
  String get usbTransportRejected => _text('usbTransportRejected');
  String get disconnectedNotice => _text('disconnectedNotice');
  String get startupFailed => _text('startupFailed');
  String get unnamedLayout => _text('unnamedLayout');

  String errorText(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    if (raw.startsWith('当前已通过 ')) {
      final requested = raw.contains('蓝牙')
          ? bleMode
          : raw.contains('局域网')
          ? lanMode
          : 'USB';
      return otherConnectionActive.replaceAll('{mode}', requested);
    }
    if (raw.contains('握手超时') || raw == '等待超时') {
      return _text('connectionTimedOut');
    }
    if (raw == '配对码错误，请重试') return _text('pairingCodeError');
    if (raw == '连接被拒绝') return _text('connectionRejected');
    if (raw == '等待超时') return _text('connectionTimedOut');
    if (raw == '已有设备正在等待') return _text('deviceAlreadyWaiting');
    if (raw == '已被新设备接管') return _text('takenOver');
    if (raw == '认证失败') return _text('authenticationFailed');
    if (raw == '服务端已停止') return _text('serverStopped');
    if (raw == '连接已断开') return _text('connectionLost');
    if (raw == '蓝牙未开启') return _text('bluetoothDisabled');
    if (raw == '未发现 NexusPad 设备' || raw == '未找到 NexusPad BLE 服务') {
      return _text('noNexusPadDevice');
    }
    if (raw.startsWith('扫描失败: ')) {
      return _text('scanFailed').replaceAll('{error}', raw.substring(6));
    }
    if (raw.startsWith('蓝牙连接失败: ')) {
      return _text('bleConnectFailed').replaceAll('{error}', raw.substring(8));
    }
    if (raw.startsWith('BLE 写入失败: ')) {
      return _text('transportError').replaceAll('{error}', raw.substring(10));
    }
    if (raw == 'BLE 连接已断开') return _text('connectionLost');
    if (raw.startsWith('连接失败: ')) {
      return '${_text('connectionFailed')}: ${raw.substring(6)}';
    }
    return raw;
  }

  static const Map<String, Map<String, String>> _translations = {
    'zh': {
      'settings': '设置',
      'back': '返回',
      'generalSettings': '通用设置',
      'language': '语言',
      'chooseInterfaceLanguage': '选择界面语言',
      'touchpadSettings': '触控板设置',
      'mouseSensitivity': '触控板灵敏度',
      'mouseSensitivityHint': '调节触控板控制鼠标的速度',
      'sensitivity': '灵敏度',
      'gamepadSettings': '手柄设置',
      'gameRumble': '游戏震动反馈',
      'gameRumbleHint': '接收游戏的手柄震动指令',
      'linearTriggers': '线性扣机',
      'linearTriggersHint': '滑动扣机控制压力',
      'gyroscope': '陀螺仪',
      'ds4GyroHint': 'DualShock 4 输出模式与瞄准参数',
      'xboxGyroHint': 'Xbox 仅支持映射右摇杆',
      'outputMode': '输出模式',
      'xSensitivity': 'X 灵敏度',
      'ySensitivity': 'Y 灵敏度',
      'deadzone': '死区',
      'antiDeadzone': '反死区',
      'invertX': '反向 X',
      'invertY': '反向 Y',
      'responseCurve': '响应曲线',
      'off': '关闭',
      'ds4Motion': '真实 DS4 motion',
      'mapRightStick': '映射右摇杆',
      'linear': '线性',
      'precisionAim': '精细瞄准',
      'fastResponse': '快速响应',
      'save': '保存',
      'disconnectQuestion': '是否断开连接？',
      'disconnectHint': '断开后将返回连接方式页面，当前输入会立即停止。',
      'cancel': '取消',
      'confirm': '确认',
      'touchpad': '触控板',
      'gamepad': '手柄',
      'selectGamepadLayout': '选择手柄布局',
      'customLayout': '自定义布局',
      'customLayoutHint': '创建你自己的手柄方案',
      'deleteLayout': '删除布局',
      'deleteLayoutQuestion': '确定删除“{name}”吗？',
      'edit': '编辑',
      'rename': '重命名',
      'delete': '删除',
      'noCustomLayouts': '还没有自定义布局',
      'createLayout': '新建布局',
      'layoutControls': '个控件',
      'nameLayout': '命名布局',
      'renameLayout': '重命名布局',
      'layoutNameHint': '输入布局名称',
      'layoutControllerType': '手柄类型',
      'layoutControlPanel': '控件板',
      'layoutHidePanel': '折叠控件板',
      'layoutShowPanel': '显示控件板',
      'layoutAddOrSelectControl': '添加或选择控件',
      'layoutAddOrSelectControlSelected': '添加控件（已选择：{name}）',
      'layoutChooseControl': '选择控件',
      'layoutNoControlSelected': '未选择控件',
      'layoutSelectedControl': '已选择：{name}',
      'layoutControlSize': '尺寸：{percent}%',
      'layoutRemoveControl': '移除控件',
      'layoutSwitchControllerType': '切换控件类型',
      'layoutSwitchControllerTypeWarning': '切换后将移除当前类型的所有控件，仅保留 Custom。',
      'layoutLeftStick': '左摇杆',
      'layoutRightStick': '右摇杆',
      'deviceApproval': '设备审批',
      'approvalRequest': '{ip} 正在请求接管控制',
      'reject': '拒绝',
      'accept': '接受',
      'waitingApproval': '等待审批...',
      'enterPairingCode': '输入配对码',
      'approvalHint': '当前设备正在等待审批，请在已连接的设备上确认',
      'pairingCodeHint': '请输入桌面端显示的6位配对码',
      'connect': '连接',
      'pinLengthError': '请输入至少4位配对码',
      'connectDesktop': '连接到桌面端',
      'lan': '局域网',
      'bluetooth': '蓝牙',
      'continueLabel': '继续',
      'manualIp': '手动输入 IP 地址',
      'connectedServer': '已连接 NexusPad 服务端',
      'canContinue': '可以继续使用触控板键盘或游戏手柄',
      'cameraUnavailable': '无法访问摄像头',
      'cameraPermission': '请检查摄像头权限，或使用手动输入',
      'usbSteps': 'USB 连接步骤',
      'usbStep1': '使用数据线连接手机与电脑',
      'usbStep2': '确保手机处于开启 USB 调试 + 仅充电状态',
      'usbStep3': '打开桌面端，连接模式切换为 USB',
      'usbStep4': '确保桌面端已识别到当前设备，即“就绪”状态',
      'usbStep5': '点击桌面端的“START”按钮，等待连接',
      'waitingDesktopConfirm': '正在等待桌面端确认连接',
      'waitingDesktopStart': '等待桌面端启动 USB 连接',
      'usbReady': 'USB 配件已识别，将自动连接',
      'scanningDevices': '正在扫描附近的设备...',
      'scanButtonHint': '点击下方按钮扫描',
      'ensureBluetooth': '确保桌面端蓝牙已开启',
      'connecting': '连接中...',
      'scanning': '扫描中...',
      'scanBluetooth': '扫描蓝牙设备',
      'manualConnect': '手动连接',
      'ipAddress': 'IP 地址',
      'port': '端口',
      'touchpadLabel': '触控板',
      'scroll': '滚动',
      'pinch': '缩放',
      'drag': '拖动',
      'multiTouch': '多点触控',
      'rightClick': '右键',
      'lanMode': '局域网',
      'bleMode': '蓝牙',
      'otherConnectionActive': '当前已通过其它连接方式连接，请先断开后再使用{mode}。',
      'bluetoothDisabled': '请开启蓝牙后再试',
      'noNexusPadDevice': '未发现 NexusPad 设备，请确认桌面端蓝牙已开启',
      'scanFailed': '扫描失败: {error}',
      'bleConnectFailed': '蓝牙连接失败: {error}',
      'usbOpenFailed': '无法打开 USB Accessory',
      'usbTransportRejected': 'USB transport 被拒绝',
      'disconnectedNotice': '已断开连接',
      'startupFailed': '启动失败',
      'unnamedLayout': '未命名布局',
      'pairingCodeError': '配对码错误，请重试',
      'connectionRejected': '连接被拒绝',
      'connectionTimedOut': '等待超时',
      'deviceAlreadyWaiting': '已有设备正在等待',
      'takenOver': '已被新设备接管',
      'authenticationFailed': '认证失败',
      'serverStopped': '服务端已停止',
      'connectionLost': '连接已断开',
      'connectionFailed': '连接失败',
      'transportError': '传输错误: {error}',
    },
    'en': {
      'settings': 'Settings',
      'back': 'Back',
      'generalSettings': 'General',
      'language': 'Language',
      'chooseInterfaceLanguage': 'Choose the interface language',
      'touchpadSettings': 'Touchpad',
      'mouseSensitivity': 'Touchpad sensitivity',
      'mouseSensitivityHint': 'Adjust the touchpad pointer speed',
      'sensitivity': 'Sensitivity',
      'gamepadSettings': 'Gamepad',
      'gameRumble': 'Game rumble',
      'gameRumbleHint': 'Receive rumble feedback from games',
      'linearTriggers': 'Analog triggers',
      'linearTriggersHint': 'Slide the triggers to control pressure',
      'gyroscope': 'Gyroscope',
      'ds4GyroHint': 'DualShock 4 output mode and aiming parameters',
      'xboxGyroHint': 'Xbox supports right-stick mapping only',
      'outputMode': 'Output mode',
      'xSensitivity': 'X sensitivity',
      'ySensitivity': 'Y sensitivity',
      'deadzone': 'Deadzone',
      'antiDeadzone': 'Anti-deadzone',
      'invertX': 'Invert X',
      'invertY': 'Invert Y',
      'responseCurve': 'Response curve',
      'off': 'Off',
      'ds4Motion': 'Native DS4 motion',
      'mapRightStick': 'Map to right stick',
      'linear': 'Linear',
      'precisionAim': 'Precision aim',
      'fastResponse': 'Fast response',
      'save': 'Save',
      'disconnectQuestion': 'Disconnect?',
      'disconnectHint':
          'You will return to the connection screen and current input will stop.',
      'cancel': 'Cancel',
      'confirm': 'Confirm',
      'touchpad': 'Touchpad',
      'gamepad': 'Gamepad',
      'selectGamepadLayout': 'Choose a gamepad layout',
      'customLayout': 'Custom layout',
      'customLayoutHint': 'Create your own gamepad layout',
      'deleteLayout': 'Delete layout',
      'deleteLayoutQuestion': 'Delete “{name}”?',
      'edit': 'Edit',
      'rename': 'Rename',
      'delete': 'Delete',
      'noCustomLayouts': 'No custom layouts yet',
      'createLayout': 'New layout',
      'layoutControls': 'controls',
      'nameLayout': 'Name layout',
      'renameLayout': 'Rename layout',
      'layoutNameHint': 'Enter a layout name',
      'layoutControllerType': 'Controller type',
      'layoutControlPanel': 'Controls',
      'layoutHidePanel': 'Collapse controls',
      'layoutShowPanel': 'Show controls',
      'layoutAddOrSelectControl': 'Add or select a control',
      'layoutAddOrSelectControlSelected': 'Add control (selected: {name})',
      'layoutChooseControl': 'Choose a control',
      'layoutNoControlSelected': 'No control selected',
      'layoutSelectedControl': 'Selected: {name}',
      'layoutControlSize': 'Size: {percent}%',
      'layoutRemoveControl': 'Remove control',
      'layoutSwitchControllerType': 'Switch controller type',
      'layoutSwitchControllerTypeWarning':
          'Switching removes all controls for the current type and keeps only Custom.',
      'layoutLeftStick': 'Left stick',
      'layoutRightStick': 'Right stick',
      'deviceApproval': 'Device approval',
      'approvalRequest': '{ip} is requesting control',
      'reject': 'Reject',
      'accept': 'Accept',
      'waitingApproval': 'Waiting for approval...',
      'enterPairingCode': 'Enter pairing code',
      'approvalHint':
          'This device is waiting for approval. Confirm on the connected device.',
      'pairingCodeHint': 'Enter the 6-digit code shown on the desktop',
      'connect': 'Connect',
      'pinLengthError': 'Enter at least 4 digits',
      'connectDesktop': 'Connect to desktop',
      'lan': 'LAN',
      'bluetooth': 'Bluetooth',
      'continueLabel': 'Continue',
      'manualIp': 'Enter IP address',
      'connectedServer': 'Connected to NexusPad desktop',
      'canContinue': 'You can now use the touchpad, keyboard or gamepad',
      'cameraUnavailable': 'Camera unavailable',
      'cameraPermission':
          'Check camera permission or enter the address manually',
      'usbSteps': 'USB connection steps',
      'usbStep1': 'Connect the phone and computer with a data cable',
      'usbStep2': 'Enable USB debugging and keep the phone charging only',
      'usbStep3': 'Open the desktop app and switch the mode to USB',
      'usbStep4': 'Make sure the desktop app recognizes this device as ready',
      'usbStep5': 'Click START in the desktop app and wait for the connection',
      'waitingDesktopConfirm':
          'Waiting for the desktop to confirm the connection',
      'waitingDesktopStart': 'Waiting for the desktop to start USB',
      'usbReady': 'USB accessory detected; connecting automatically',
      'scanningDevices': 'Scanning nearby devices...',
      'scanButtonHint': 'Tap the button below to scan',
      'ensureBluetooth': 'Make sure Bluetooth is enabled on the desktop',
      'connecting': 'Connecting...',
      'scanning': 'Scanning...',
      'scanBluetooth': 'Scan for Bluetooth devices',
      'manualConnect': 'Manual connection',
      'ipAddress': 'IP address',
      'port': 'Port',
      'touchpadLabel': 'Touchpad',
      'scroll': 'Scroll',
      'pinch': 'Pinch',
      'drag': 'Drag',
      'multiTouch': 'Multi-touch',
      'rightClick': 'Right click',
      'lanMode': 'LAN',
      'bleMode': 'Bluetooth',
      'otherConnectionActive':
          'Already connected via another mode. Disconnect first to use {mode}.',
      'bluetoothDisabled': 'Turn on Bluetooth and try again',
      'noNexusPadDevice':
          'No NexusPad device found. Make sure desktop Bluetooth is enabled.',
      'scanFailed': 'Scan failed: {error}',
      'bleConnectFailed': 'Bluetooth connection failed: {error}',
      'usbOpenFailed': 'Unable to open USB accessory',
      'usbTransportRejected': 'USB transport was rejected',
      'disconnectedNotice': 'Disconnected',
      'startupFailed': 'Startup failed',
      'unnamedLayout': 'Unnamed layout',
      'pairingCodeError': 'Incorrect pairing code. Try again.',
      'connectionRejected': 'Connection rejected',
      'connectionTimedOut': 'Connection timed out',
      'deviceAlreadyWaiting': 'Another device is already waiting',
      'takenOver': 'Taken over by another device',
      'authenticationFailed': 'Authentication failed',
      'serverStopped': 'Desktop service stopped',
      'connectionLost': 'Connection lost',
      'connectionFailed': 'Connection failed',
      'transportError': 'Transport error: {error}',
    },
    'ja': {
      'settings': '設定',
      'back': '戻る',
      'generalSettings': '一般設定',
      'language': '言語',
      'chooseInterfaceLanguage': '表示言語を選択',
      'touchpadSettings': 'タッチパッド設定',
      'mouseSensitivity': 'タッチパッド感度',
      'mouseSensitivityHint': 'タッチパッドのポインター速度を調整',
      'sensitivity': '感度',
      'gamepadSettings': 'ゲームパッド設定',
      'gameRumble': 'ゲーム振動',
      'gameRumbleHint': 'ゲームからの振動フィードバックを受信',
      'linearTriggers': 'アナログトリガー',
      'linearTriggersHint': 'トリガーをスライドして圧力を調整',
      'gyroscope': 'ジャイロスコープ',
      'ds4GyroHint': 'DualShock 4 出力モードとエイム設定',
      'xboxGyroHint': 'Xbox は右スティック割り当てのみ対応',
      'outputMode': '出力モード',
      'xSensitivity': 'X 感度',
      'ySensitivity': 'Y 感度',
      'deadzone': 'デッドゾーン',
      'antiDeadzone': 'アンチデッドゾーン',
      'invertX': 'X 軸を反転',
      'invertY': 'Y 軸を反転',
      'responseCurve': 'レスポンスカーブ',
      'off': 'オフ',
      'ds4Motion': 'ネイティブ DS4 motion',
      'mapRightStick': '右スティックに割り当て',
      'linear': 'リニア',
      'precisionAim': '精密エイム',
      'fastResponse': '高速レスポンス',
      'save': '保存',
      'disconnectQuestion': '接続を切断しますか？',
      'disconnectHint': '切断すると接続方法画面に戻り、入力を停止します。',
      'cancel': 'キャンセル',
      'confirm': '確認',
      'touchpad': 'タッチパッド',
      'gamepad': 'ゲームパッド',
      'selectGamepadLayout': 'ゲームパッドレイアウトを選択',
      'customLayout': 'カスタムレイアウト',
      'customLayoutHint': '自分のゲームパッドレイアウトを作成',
      'deleteLayout': 'レイアウトを削除',
      'deleteLayoutQuestion': '「{name}」を削除しますか？',
      'edit': '編集',
      'rename': '名前変更',
      'delete': '削除',
      'noCustomLayouts': 'カスタムレイアウトはありません',
      'createLayout': '新規レイアウト',
      'layoutControls': 'コントロール',
      'nameLayout': 'レイアウト名',
      'renameLayout': 'レイアウトを変更',
      'layoutNameHint': 'レイアウト名を入力',
      'layoutControllerType': 'コントローラータイプ',
      'layoutControlPanel': 'コントロール',
      'layoutHidePanel': 'コントロールを折りたたむ',
      'layoutShowPanel': 'コントロールを表示',
      'layoutAddOrSelectControl': 'コントロールを追加または選択',
      'layoutAddOrSelectControlSelected': 'コントロールを追加（選択中：{name}）',
      'layoutChooseControl': 'コントロールを選択',
      'layoutNoControlSelected': 'コントロール未選択',
      'layoutSelectedControl': '選択中：{name}',
      'layoutControlSize': 'サイズ：{percent}%',
      'layoutRemoveControl': 'コントロールを削除',
      'layoutSwitchControllerType': 'コントローラータイプを切替',
      'layoutSwitchControllerTypeWarning':
          '切り替えると現在のタイプのコントロールが削除され、Custom のみ残ります。',
      'layoutLeftStick': '左スティック',
      'layoutRightStick': '右スティック',
      'deviceApproval': 'デバイス承認',
      'approvalRequest': '{ip} が操作を要求しています',
      'reject': '拒否',
      'accept': '許可',
      'waitingApproval': '承認待ち...',
      'enterPairingCode': 'ペアリングコードを入力',
      'approvalHint': 'このデバイスは承認待ちです。接続済みデバイスで確認してください。',
      'pairingCodeHint': 'デスクトップに表示された6桁のコードを入力',
      'connect': '接続',
      'pinLengthError': '4桁以上のコードを入力してください',
      'connectDesktop': 'デスクトップに接続',
      'lan': 'ローカルネットワーク',
      'bluetooth': 'ブルートゥース',
      'continueLabel': '続行',
      'manualIp': 'IP アドレスを手動入力',
      'connectedServer': 'NexusPad サーバーに接続済み',
      'canContinue': 'タッチパッド、キーボード、ゲームパッドを使用できます',
      'cameraUnavailable': 'カメラにアクセスできません',
      'cameraPermission': 'カメラ権限を確認するか、手動入力を使用してください',
      'usbSteps': 'USB 接続手順',
      'usbStep1': 'データケーブルでスマートフォンとPCを接続',
      'usbStep2': 'USBデバッグと充電のみモードを有効化',
      'usbStep3': 'デスクトップアプリでモードをUSBに切替',
      'usbStep4': 'デスクトップがデバイスを準備完了と認識することを確認',
      'usbStep5': 'デスクトップでSTARTを押して接続を待つ',
      'waitingDesktopConfirm': 'デスクトップの接続確認を待っています',
      'waitingDesktopStart': 'デスクトップのUSB起動を待っています',
      'usbReady': 'USBアクセサリを検出、自動接続します',
      'scanningDevices': '近くのデバイスをスキャン中...',
      'scanButtonHint': '下のボタンでスキャン',
      'ensureBluetooth': 'デスクトップのBluetoothを有効にする',
      'connecting': '接続中...',
      'scanning': 'スキャン中...',
      'scanBluetooth': 'Bluetoothデバイスをスキャン',
      'manualConnect': '手動接続',
      'ipAddress': 'IPアドレス',
      'port': 'ポート',
      'touchpadLabel': 'タッチパッド',
      'scroll': 'スクロール',
      'pinch': 'ズーム',
      'drag': 'ドラッグ',
      'multiTouch': 'マルチタッチ',
      'rightClick': '右クリック',
      'lanMode': 'ローカルネットワーク',
      'bleMode': 'Bluetooth',
      'otherConnectionActive': '別の接続方式で接続中です。切断してから{mode}を使用してください。',
      'bluetoothDisabled': 'Bluetoothを有効にして再試行してください',
      'noNexusPadDevice': 'NexusPad デバイスが見つかりません。デスクトップのBluetoothを確認してください。',
      'scanFailed': 'スキャン失敗: {error}',
      'bleConnectFailed': 'Bluetooth接続失敗: {error}',
      'usbOpenFailed': 'USBアクセサリを開けません',
      'usbTransportRejected': 'USBトランスポートが拒否されました',
      'disconnectedNotice': '切断されました',
      'startupFailed': '起動に失敗しました',
      'unnamedLayout': '名前なしレイアウト',
      'pairingCodeError': 'ペアリングコードが正しくありません。再試行してください。',
      'connectionRejected': '接続が拒否されました',
      'connectionTimedOut': '接続がタイムアウトしました',
      'deviceAlreadyWaiting': '別のデバイスがすでに待機中です',
      'takenOver': '別のデバイスに引き継がれました',
      'authenticationFailed': '認証に失敗しました',
      'serverStopped': 'デスクトップサービスが停止しました',
      'connectionLost': '接続が切断されました',
      'connectionFailed': '接続失敗',
      'transportError': '転送エラー: {error}',
    },
  };
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => AppLocalizations.supportedLocales.any(
    (supported) => supported.languageCode == locale.languageCode,
  );

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture<AppLocalizations>(AppLocalizations(locale));

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}
