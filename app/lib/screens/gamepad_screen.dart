import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/gamepad_layout.dart';
import '../models/ds4_touch_fallback.dart';
import '../models/protocol.dart';
import '../models/ps_touch_trail.dart';
import '../services/gamepad_preferences.dart';
import '../services/native_gamepad_bridge.dart';
import '../services/ws_service.dart';
import '../utils/neu_tokens.dart';

/// SVG 图标辅助：加载 asset SVG 并染色
Widget _svgIcon(String asset, Color color, double size) {
  return SvgPicture.asset(
    asset,
    width: size,
    height: size,
    colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
  );
}

/// The joystick is intentionally shared across controller families. Every
/// other control keeps its family-specific presentation so a custom layout
/// can reuse the exact Xbox or DualShock 4 control it contains.
enum GamepadControlFamily { xbox, ds4 }

/// 拟态风格手柄主界面 (横屏)
class GamepadScreen extends StatefulWidget {
  final WsService wsService;
  final String mode; // "xbox" | "ps"
  final GamepadLayout? customLayout;
  const GamepadScreen({
    super.key,
    required this.wsService,
    required this.mode,
    this.customLayout,
  });

  @override
  State<GamepadScreen> createState() => _GamepadScreenState();
}

class _GamepadScreenState extends State<GamepadScreen>
    with WidgetsBindingObserver {
  double _lx = 0, _ly = 0, _rx = 0, _ry = 0;
  double _lt = 0, _rt = 0;
  bool _linearTriggers = false;
  int _buttons = 0;
  int _lastSentButtons = -1;
  double _lastLx = -999, _lastLy = -999, _lastRx = -999, _lastRy = -999;
  double _lastLt = -1, _lastRt = -1;

  Timer? _sendTimer;
  late final VoidCallback _wsListener;
  final Map<String, GlobalKey> _hitKeys = <String, GlobalKey>{};
  bool _nativeInputActive = false;
  bool _nativeSyncScheduled = false;
  bool _nativeSyncRunning = false;
  String? _nativeConfigFingerprint;
  late final String _sessionTransport;
  bool _exitAfterResume = false;
  bool _inputSuspended = false;
  bool _psDisconnectWarning = false;
  late final Ds4TouchFallback _touchFallback;
  final Stopwatch _touchClock = Stopwatch()..start();
  bool get _isXbox => widget.mode == 'xbox';
  GamepadControlFamily get _controlFamily =>
      _isXbox ? GamepadControlFamily.xbox : GamepadControlFamily.ds4;
  bool get _supportsNativeInput =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  String get _transport => _sessionTransport;

  static const int _bitA = 0, _bitB = 1, _bitX = 2, _bitY = 3;
  static const int _bitLB = 8, _bitRB = 9, _bitLS = 10, _bitRS = 11;
  static const int _bitBack = 12, _bitMenu = 13, _bitGuide = 14;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sessionTransport = widget.wsService.activeTransport.nativeValue;
    _touchFallback = Ds4TouchFallback(
      widget.wsService.sendTouchSample,
      keepalive: Duration(milliseconds: _sessionTransport == 'ble' ? 30 : 20),
    );
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _wsListener = () {
      if (!mounted) return;
      final ws = widget.wsService;
      _scheduleNativeInputSync();
      // 被动断连的导航复位与「已断开连接」提示由统一入口
      // （WsService -> ConnectionRecovery）负责；本页不再弹独立对话框，
      // 原生采样与手柄销毁随本页被导航复位 pop 后的 dispose 完成。
      if (!ws.isConnected && ws.state != ConnState.waitingAuth) {
        if (_nativeInputActive) {
          _nativeInputActive = false;
          unawaited(
            NativeGamepadBridge.stopSharedGamepad(transport: _transport),
          );
        }
      }
    };
    widget.wsService.addListener(_wsListener);
    NativeGamepadBridge.setVisualStateHandler(_applyNativeVisualState);
    _loadGamepadPreferences();
    if (!_supportsNativeInput) _startDartFallback();
  }

  Future<void> _loadGamepadPreferences() async {
    final enabled = await GamepadPreferences.linearTriggersEnabled();
    if (mounted) setState(() => _linearTriggers = enabled);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sendTimer?.cancel();
    _touchFallback.forceRelease(_touchClock.elapsed);
    NativeGamepadBridge.setVisualStateHandler(null);
    if (_nativeInputActive) {
      unawaited(NativeGamepadBridge.stopSharedGamepad(transport: _transport));
    }
    widget.wsService.removeListener(_wsListener);
    widget.wsService.sendMessage(CGamepadDisconnect());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // Backgrounding must not end the transport session. Reset only the
      // virtual gamepad/input sampler so no key or stick remains latched while
      // the OS suspends the app; the native bridge can be re-enabled on resume.
      _exitAfterResume = state == AppLifecycleState.detached;
      _inputSuspended = true;
      _sendTimer?.cancel();
      _sendTimer = null;
      _touchFallback.forceRelease(_touchClock.elapsed);
      _lx = 0;
      _ly = 0;
      _rx = 0;
      _ry = 0;
      _lt = 0;
      _rt = 0;
      _buttons = 0;
      _lastLx = -999;
      _lastLy = -999;
      _lastRx = -999;
      _lastRy = -999;
      _lastLt = -1;
      _lastRt = -1;
      _lastSentButtons = -1;
      if (_nativeInputActive) {
        _nativeInputActive = false;
        unawaited(NativeGamepadBridge.stopSharedGamepad(transport: _transport));
      }
      // This closes the desktop virtual gamepad, not the WiFi/USB/BLE session.
      widget.wsService.sendMessage(CGamepadDisconnect());
      return;
    }
    if (state == AppLifecycleState.resumed) {
      if (_exitAfterResume && mounted) {
        _exitAfterResume = false;
        _inputSuspended = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        });
      } else if (_inputSuspended) {
        _inputSuspended = false;
        // The background cleanup destroys only the desktop virtual gamepad.
        // Recreate it before resuming native/Dart input; the transport session
        // itself remains owned by WsService throughout the lifecycle change.
        widget.wsService.sendMessage(CGamepadConnect(widget.mode));
        if (_supportsNativeInput) {
          _scheduleNativeInputSync();
        } else {
          _startDartFallback();
        }
      }
    }
  }

  void _startDartFallback() {
    _sendTimer ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      _touchFallback.tick(_touchClock.elapsed);
      _sendState();
    });
  }

  GlobalKey _hitKey(String id) {
    return _hitKeys.putIfAbsent(id, GlobalKey.new);
  }

  Rect? _hitRect(String id) {
    final renderObject = _hitKeys[id]?.currentContext?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return null;
    final origin = renderObject.localToGlobal(Offset.zero);
    return origin & renderObject.size;
  }

  Map<String, double>? _rectConfig(String id) {
    final rect = _hitRect(id);
    if (rect == null || rect.isEmpty) return null;
    return <String, double>{
      'left': rect.left,
      'top': rect.top,
      'right': rect.right,
      'bottom': rect.bottom,
    };
  }

  void _scheduleNativeInputSync() {
    if (!_supportsNativeInput || _nativeSyncScheduled || !mounted) return;
    _nativeSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _nativeSyncScheduled = false;
      if (mounted) unawaited(_syncNativeInput());
    });
  }

  Future<void> _syncNativeInput() async {
    if (_nativeSyncRunning || !mounted) return;
    final left = _hitRect('left_stick');
    final right = _hitRect('right_stick');
    final lt = _rectConfig('lt');
    final rt = _rectConfig('rt');
    final dpad = _rectConfig('dpad');
    final touchpad = _rectConfig('touchpad');
    if (_hitKeys.isEmpty ||
        _hitKeys.values.every((key) => key.currentContext == null)) {
      _scheduleNativeInputSync();
      return;
    }

    final buttons = <Map<String, dynamic>>[];
    for (final entry in _hitKeys.entries) {
      if (!entry.key.startsWith('button_')) continue;
      final bit = int.tryParse(entry.key.split('_')[1]);
      final rect = _rectConfig(entry.key);
      if (bit != null && rect != null) {
        final faceButton = bit >= _bitA && bit <= _bitY;
        buttons.add(<String, dynamic>{
          'bit': bit,
          ...rect,
          'exclusive': !faceButton,
          'circular': faceButton,
        });
      }
    }
    final config = <String, dynamic>{
      'devicePixelRatio': MediaQuery.devicePixelRatioOf(context),
      'sticks': <Map<String, dynamic>>[
        if (left != null)
          <String, dynamic>{
            'id': 'left',
            'cx': left.center.dx,
            'cy': left.center.dy,
            'maxR': left.shortestSide * 0.27,
            'activationR': left.shortestSide * 0.5,
          },
        if (right != null)
          <String, dynamic>{
            'id': 'right',
            'cx': right.center.dx,
            'cy': right.center.dy,
            'maxR': right.shortestSide * 0.27,
            'activationR': right.shortestSide * 0.5,
          },
      ],
      'triggers': <Map<String, dynamic>>[
        if (lt != null) <String, dynamic>{'id': 'lt', ...lt},
        if (rt != null) <String, dynamic>{'id': 'rt', ...rt},
      ],
      'buttons': buttons,
      'dpads': <Map<String, dynamic>>[
        if (dpad != null) <String, dynamic>{...dpad, 'sector': !_isXbox},
      ],
      if (!_isXbox && touchpad != null) 'touchpad': touchpad,
    };
    final fingerprint = config.toString();
    if (_nativeInputActive && fingerprint == _nativeConfigFingerprint) return;

    _nativeSyncRunning = true;
    final configured = await NativeGamepadBridge.configureSharedGamepad(
      config,
      transport: _transport,
      gamepadType: widget.mode,
    );
    final enabled =
        configured &&
        await NativeGamepadBridge.setSharedGamepadEnabled(
          true,
          transport: _transport,
        );
    _nativeSyncRunning = false;
    if (!mounted) return;
    if (enabled) {
      _touchFallback.forceRelease(_touchClock.elapsed);
      _nativeInputActive = true;
      _nativeConfigFingerprint = fingerprint;
      _sendTimer?.cancel();
      _sendTimer = null;
    } else {
      _nativeInputActive = false;
      _startDartFallback();
    }
  }

  void _sendState() {
    if (_lx == _lastLx &&
        _ly == _lastLy &&
        _rx == _lastRx &&
        _ry == _lastRy &&
        _lt == _lastLt &&
        _rt == _lastRt &&
        _buttons == _lastSentButtons) {
      return;
    }
    widget.wsService.sendBinaryMsg(
      CGamepadState(_lx, _ly, _rx, _ry, _lt, _rt, _buttons),
    );
    _lastLx = _lx;
    _lastLy = _ly;
    _lastRx = _rx;
    _lastRy = _ry;
    _lastLt = _lt;
    _lastRt = _rt;
    _lastSentButtons = _buttons;
  }

  void _applyNativeVisualState(Uint8List frame) {
    if (!mounted || frame.length < 15 || frame[0] != 0x03) return;
    int axisAt(int offset) {
      final value = (frame[offset] << 8) | frame[offset + 1];
      return value >= 0x8000 ? value - 0x10000 : value;
    }

    setState(() {
      _lx = axisAt(3) / 32767.0;
      _ly = axisAt(5) / 32767.0;
      _rx = axisAt(7) / 32767.0;
      _ry = axisAt(9) / 32767.0;
      _lt = frame[11] / 255.0;
      _rt = frame[12] / 255.0;
      _buttons = (frame[13] << 8) | frame[14];
    });
  }

  bool _nativeButtonActive(int bit) =>
      _nativeInputActive && (_buttons & (1 << bit)) != 0;

  void _setButton(int bit, bool pressed) {
    if (_nativeInputActive) return;
    setState(() {
      pressed ? _buttons |= (1 << bit) : _buttons &= ~(1 << bit);
    });
  }

  void _exitGamepad() {
    widget.wsService.sendMessage(CGamepadDisconnect());
    Navigator.of(context).pop();
  }

  void _setPsDisconnectWarning(bool warning) {
    if (!mounted || _psDisconnectWarning == warning) return;
    setState(() => _psDisconnectWarning = warning);
  }

  void _handleFallbackTouchDown(int pointer, Offset position, Size size) {
    if (_nativeInputActive) return;
    _touchFallback.down(pointer, position, _touchClock.elapsed, size);
  }

  void _handleFallbackTouchMove(int pointer, Offset position, Size size) {
    if (_nativeInputActive) return;
    _touchFallback.move(pointer, position, _touchClock.elapsed, size);
  }

  void _handleFallbackTouchUp(int pointer, Offset position, Size size) {
    if (_nativeInputActive) return;
    _touchFallback.up(pointer, position, _touchClock.elapsed, size);
  }

  void _handleFallbackTouchCancel() {
    if (_nativeInputActive) return;
    _touchFallback.forceRelease(_touchClock.elapsed);
  }

  String _shoulderLabel(bool l) =>
      _isXbox ? (l ? 'LB' : 'RB') : (l ? 'L1' : 'R1');
  String _triggerLabel(bool l) =>
      _isXbox ? (l ? 'LT' : 'RT') : (l ? 'L2' : 'R2');
  String _stickLabel(bool l) => '';
  String _stickPressLabel(bool l) =>
      _isXbox ? (l ? 'LS' : 'RS') : (l ? 'L3' : 'R3'); // 按下按钮

  @override
  Widget build(BuildContext context) {
    _scheduleNativeInputSync();
    return Scaffold(
      backgroundColor: neuBg,
      body: LayoutBuilder(
        builder: (context, rootConstraints) {
          final mainHeight = math.max(0.0, rootConstraints.maxHeight - 127);
          final mainWidth = math.max(0.0, rootConstraints.maxWidth - 28);
          final xboxHomeSize = (mainHeight * 0.22).clamp(56.0, 74.0);
          final psTouchWidth = (mainWidth * 0.3).clamp(170.0, 260.0) + 65;
          final psTouchHeight =
              (mainHeight * 0.29).clamp(64.0, 92.0) * 2.5 - 10;
          return Stack(
            children: [
              Column(
                children: [
                  // 扳机行
                  if (widget.customLayout == null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                      child: SizedBox(
                        height: 57,
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final triggerWidth = (constraints.maxWidth - 6) / 4;
                            return Row(
                              children: [
                                SizedBox(
                                  width: triggerWidth,
                                  child: Transform.translate(
                                    offset: const Offset(15, 0),
                                    child: TriggerBar(
                                      key: _hitKey('lt'),
                                      label: _triggerLabel(true),
                                      align: 'left',
                                      family: _controlFamily,
                                      linear: _linearTriggers,
                                      height: 57,
                                      nativeValue: _nativeInputActive
                                          ? _lt
                                          : null,
                                      onChanged: (v) => setState(() => _lt = v),
                                    ),
                                  ),
                                ),
                                const Spacer(),
                                SizedBox(
                                  width: triggerWidth,
                                  child: Transform.translate(
                                    offset: const Offset(-15, 0),
                                    child: TriggerBar(
                                      key: _hitKey('rt'),
                                      label: _triggerLabel(false),
                                      align: 'right',
                                      family: _controlFamily,
                                      linear: _linearTriggers,
                                      height: 57,
                                      nativeValue: _nativeInputActive
                                          ? _rt
                                          : null,
                                      onChanged: (v) => setState(() => _rt = v),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  // 肩键行
                  if (widget.customLayout == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          const shoulderWidth = 76.0;
                          final triggerWidth = (constraints.maxWidth - 6) / 4;
                          return SizedBox(
                            height: 42,
                            child: Stack(
                              children: [
                                Positioned(
                                  left: triggerWidth - shoulderWidth,
                                  child: Transform.translate(
                                    offset: const Offset(15, 0),
                                    child: ShoulderBtn(
                                      key: _hitKey('button_8'),
                                      label: _shoulderLabel(true),
                                      family: _controlFamily,
                                      nativeActive: _nativeInputActive
                                          ? _nativeButtonActive(_bitLB)
                                          : null,
                                      onChanged: (v) => _setButton(_bitLB, v),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  right: triggerWidth - shoulderWidth,
                                  child: Transform.translate(
                                    offset: const Offset(-15, 0),
                                    child: ShoulderBtn(
                                      key: _hitKey('button_9'),
                                      label: _shoulderLabel(false),
                                      family: _controlFamily,
                                      nativeActive: _nativeInputActive
                                          ? _nativeButtonActive(_bitRB)
                                          : null,
                                      onChanged: (v) => _setButton(_bitRB, v),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  // 主控制区
                  Expanded(
                    child: widget.customLayout != null
                        ? _buildCustom(widget.customLayout!)
                        : Padding(
                            padding: const EdgeInsets.fromLTRB(
                              customLayoutCanvasLeftInset,
                              customLayoutCanvasTopInset,
                              customLayoutCanvasRightInset,
                              customLayoutCanvasBottomInset,
                            ),
                            child: _isXbox
                                ? _buildXboxMatchedPs()
                                : _buildDs4(),
                          ),
                  ),
                ],
              ),
              if (!_isXbox && widget.customLayout == null)
                Positioned(
                  left: (rootConstraints.maxWidth - psTouchWidth) / 2,
                  top: 8,
                  width: psTouchWidth,
                  height: psTouchHeight,
                  child: PsTouchpadSurface(
                    key: const ValueKey('ps-touchpad-surface'),
                    hitKey: _hitKey('touchpad'),
                    disconnectWarning: _psDisconnectWarning,
                    clearSignal:
                        _exitAfterResume || !widget.wsService.isConnected,
                    touchEnabled: true,
                    onPointerStart: _handleFallbackTouchDown,
                    onPointerMove: _handleFallbackTouchMove,
                    onPointerEnd: _handleFallbackTouchUp,
                    onPointerCancel: _handleFallbackTouchCancel,
                  ),
                ),
              if (_isXbox && widget.customLayout == null)
                Positioned(
                  top: 15,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: HomeBtn(
                      key: _hitKey('button_14'),
                      size: xboxHomeSize,
                      icon: 'Xbox',
                      family: GamepadControlFamily.xbox,
                      nativeActive: _nativeInputActive
                          ? _nativeButtonActive(_bitGuide)
                          : null,
                      iconWidget: _svgIcon(
                        'assets/icons/Xbox.svg',
                        const Color(0xFF43A047),
                        xboxHomeSize,
                      ),
                      onDown: () => _setButton(_bitGuide, true),
                      onUp: () => _setButton(_bitGuide, false),
                      onLongPress: _exitGamepad,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  // ─── Xbox 360 布局 ─────────────────────────────────────────────────────────
  // Left: LS(top) + DPad(bottom)
  // Center: Xbox Guide(top), VIEW(left-bottom), MENU(right-bottom)
  // Right: Face buttons(top) + RS(bottom)
  // LS/RS click buttons at bottom corners
  Widget _buildCustom(GamepadLayout layout) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            for (final element in layout.elements)
              _positionCustomControl(element, constraints),
          ],
        );
      },
    );
  }

  Widget _positionCustomControl(
    LayoutElement element,
    BoxConstraints constraints,
  ) {
    final size = _customControlSize(element);
    final halfWidth = size.width / 2;
    final halfHeight = size.height / 2;
    final centerX = layoutControlCenter(
      normalizedPosition: element.x,
      canvasExtent: constraints.maxWidth,
      controlExtent: size.width,
    );
    final centerY = layoutControlCenter(
      normalizedPosition: element.y,
      canvasExtent: constraints.maxHeight,
      controlExtent: size.height,
    );
    return Positioned(
      left: centerX - halfWidth,
      top: centerY - halfHeight,
      width: size.width,
      height: size.height,
      child: _customControl(element, size),
    );
  }

  Size _customControlSize(LayoutElement element) {
    final base = LayoutElement.baseSizeFor(element.controlId);
    final scale = (element.sizePercent / 100).clamp(
      GamepadLayout.minSizePercent / 100,
      GamepadLayout.maxSizePercent / 100,
    );
    return Size(base.width * scale, base.height * scale);
  }

  Widget _customControl(LayoutElement element, Size size) {
    return GamepadLayoutControl(
      key: ValueKey('runtime-layout-element-${element.id}'),
      element: element,
      size: size,
      family: _controlFamily,
      hitKey: _hitKey(_customHitKeyId(element.controlId)),
      linearTriggers: _linearTriggers,
      nativeButtons: _nativeInputActive ? _buttons : null,
      onButton: _setButton,
      onLeftStickChanged: (x, y) => setState(() {
        _lx = x;
        _ly = y;
      }),
      onRightStickChanged: (x, y) => setState(() {
        _rx = x;
        _ry = y;
      }),
      onLeftTriggerChanged: (value) => setState(() => _lt = value),
      onRightTriggerChanged: (value) => setState(() => _rt = value),
      onGuideDown: () => _setButton(_bitGuide, true),
      onGuideUp: () => _setButton(_bitGuide, false),
      onGuideLongPress: _exitGamepad,
    );
  }

  String _customHitKeyId(String controlId) {
    return switch (controlId) {
      'lb' => 'button_$_bitLB',
      'rb' => 'button_$_bitRB',
      'ls' => 'button_$_bitLS',
      'rs' => 'button_$_bitRS',
      'view' || 'create' => 'button_$_bitBack',
      'menu' => 'button_${_bitMenu}_menu',
      'custom' => 'button_$_bitGuide',
      'face_a' || 'face_cross' => 'button_$_bitA',
      'face_b' || 'face_circle' => 'button_$_bitB',
      'face_x' || 'face_square' => 'button_$_bitX',
      'face_y' || 'face_triangle' => 'button_$_bitY',
      _ => controlId,
    };
  }

  // ignore: unused_element
  Widget _buildXbox() {
    return LayoutBuilder(
      builder: (context, c) {
        final h = c.maxHeight;
        final jsSize = (h * 0.4).clamp(80.0, 125.0);
        final dpSize = (h * 0.3).clamp(62.0, 96.0);
        final cnSize = (h * 0.09).clamp(28.0, 36.0);
        final hmSize = (h * 0.22).clamp(56.0, 74.0);

        final leftW = c.maxWidth * 0.32;
        final rightW = c.maxWidth * 0.32;

        return Stack(
          children: [
            // 左侧: LS over DPad
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: leftW,
              child: Column(
                children: [
                  Expanded(
                    child: Center(
                      child: _JoystickWidget(
                        hitKey: _hitKey('left_stick'),
                        size: jsSize,
                        label: _stickLabel(true),
                        onChanged: (x, y) => setState(() {
                          _lx = x;
                          _ly = y;
                        }),
                        onStickPress: (v) => _setButton(_bitLS, v),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: Center(
                      child: DPadWidget(
                        hitKey: _hitKey('dpad'),
                        size: dpSize,
                        onButton: _setButton,
                        family: GamepadControlFamily.xbox,
                        nativeButtons: _nativeInputActive ? _buttons : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 中间: Guide(top), VIEW/MENU(下方10px)
            Positioned(
              left: leftW,
              right: rightW,
              top: 0,
              bottom: 0,
              child: Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: hmSize,
                    child: Center(
                      child: HomeBtn(
                        key: _hitKey('button_14'),
                        size: hmSize,
                        icon: '⊞',
                        family: GamepadControlFamily.xbox,
                        nativeActive: _nativeInputActive
                            ? _nativeButtonActive(_bitGuide)
                            : null,
                        iconWidget: _svgIcon(
                          'assets/icons/Xbox.svg',
                          const Color(0xFF43A047),
                          hmSize * 0.7,
                        ),
                        onDown: () => _setButton(_bitGuide, true),
                        onUp: () => _setButton(_bitGuide, false),
                        onLongPress: _exitGamepad,
                      ),
                    ),
                  ),
                  Positioned(
                    top: hmSize + 10,
                    left: 0,
                    right: 0,
                    height: cnSize,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        CenterBtn(
                          key: _hitKey('button_12'),
                          label: 'VIEW',
                          size: cnSize,
                          family: GamepadControlFamily.xbox,
                          nativeActive: _nativeInputActive
                              ? _nativeButtonActive(_bitBack)
                              : null,
                          iconWidgetBuilder: (active) => _svgIcon(
                            'assets/icons/Xbox VIEW_new.svg',
                            active ? Colors.white : neuMuted,
                            cnSize * 0.55,
                          ),
                          onChanged: (v) => _setButton(_bitBack, v),
                        ),
                        CenterBtn(
                          key: _hitKey('button_13_menu'),
                          label: 'MENU',
                          size: cnSize,
                          family: GamepadControlFamily.xbox,
                          nativeActive: _nativeInputActive
                              ? _nativeButtonActive(_bitMenu)
                              : null,
                          iconWidgetBuilder: (active) => _svgIcon(
                            'assets/icons/Xbox and DS4 MENU.svg',
                            active ? Colors.white : neuMuted,
                            cnSize * 0.55,
                          ),
                          onChanged: (v) => _setButton(_bitMenu, v),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            // 右侧: Face buttons over RS
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: rightW,
              child: Column(
                children: [
                  Expanded(child: Center(child: _xboxFace(dpSize))),
                  const SizedBox(height: 4),
                  Expanded(
                    child: Center(
                      child: _JoystickWidget(
                        hitKey: _hitKey('right_stick'),
                        size: jsSize,
                        label: _stickLabel(false),
                        onChanged: (x, y) => setState(() {
                          _rx = x;
                          _ry = y;
                        }),
                        onStickPress: (v) => _setButton(_bitRS, v),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // LS — 左摇杆右边缘 + 20px，与左摇杆水平对齐（上移5px）
            Positioned(
              left: leftW / 2 + jsSize / 2 + 20,
              top: h / 4 - 17,
              child: StickPressBtn(
                key: _hitKey('button_10'),
                label: _stickPressLabel(true),
                family: GamepadControlFamily.xbox,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitLS)
                    : null,
                onPressed: (v) => _setButton(_bitLS, v),
              ),
            ),
            // RS — 右摇杆左边缘 - 20px - btnW，与右摇杆水平对齐
            Positioned(
              right: rightW / 2 + jsSize / 2 + 20,
              top: h * 3 / 4 - 12,
              child: StickPressBtn(
                key: _hitKey('button_11'),
                label: _stickPressLabel(false),
                family: GamepadControlFamily.xbox,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitRS)
                    : null,
                onPressed: (v) => _setButton(_bitRS, v),
              ),
            ),
          ],
        );
      },
    );
  }

  // ─── DualShock 4 布局 ──────────────────────────────────────────────────────
  // Left: DPad(top) + LS(bottom)
  // Center: DualShock 4 guide button(top), Touchpad(below PS), CREATE/Options at sides
  // Right: Face buttons(top) + RS(bottom)
  // L3/R3 click buttons at bottom corners
  Widget _buildXboxMatchedPs() {
    return LayoutBuilder(
      builder: (context, c) {
        final h = c.maxHeight;
        final jsSize = (h * 0.4).clamp(80.0, 125.0);
        final psDpadSize = (h * 0.3).clamp(62.0, 96.0) * 1.5;
        final clusterSize = psDpadSize * 1.15;
        final cnSize = (h * 0.09).clamp(28.0, 36.0);
        final expansion = psDpadSize * 0.15;
        final leftW = c.maxWidth * 0.32;
        final rightW = c.maxWidth * 0.32;
        final topCenterY = (h - 4) / 4;
        final bottomCenterY = h - topCenterY;

        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: 0,
              top: -expansion / 2,
              height: (h - 4) / 2 + expansion,
              width: leftW,
              child: Padding(
                padding: const EdgeInsets.only(right: 60),
                child: Center(
                  child: _JoystickWidget(
                    layoutKey: const ValueKey('xbox-left-stick'),
                    hitKey: _hitKey('left_stick'),
                    size: jsSize,
                    label: _stickLabel(true),
                    onChanged: (x, y) => setState(() {
                      _lx = x;
                      _ly = y;
                    }),
                    onStickPress: (v) => _setButton(_bitLS, v),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              bottom: -expansion / 2,
              height: (h - 4) / 2 + expansion,
              width: leftW,
              child: Padding(
                padding: const EdgeInsets.only(left: 90),
                child: Center(
                  child: OverflowBox(
                    minWidth: clusterSize,
                    maxWidth: clusterSize,
                    minHeight: clusterSize,
                    maxHeight: clusterSize,
                    child: DPadWidget(
                      hitKey: _hitKey('dpad'),
                      size: clusterSize,
                      onButton: _setButton,
                      family: GamepadControlFamily.xbox,
                      nativeButtons: _nativeInputActive ? _buttons : null,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 0,
              top: -expansion / 2,
              height: (h - 4) / 2 + expansion,
              width: rightW,
              child: Padding(
                padding: const EdgeInsets.only(left: 60),
                child: Center(
                  child: OverflowBox(
                    minWidth: clusterSize,
                    maxWidth: clusterSize,
                    minHeight: clusterSize,
                    maxHeight: clusterSize,
                    child: _xboxFace(clusterSize),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 0,
              bottom: 0,
              height: (h - 4) / 2,
              width: rightW,
              child: Padding(
                padding: const EdgeInsets.only(right: 90),
                child: Center(
                  child: _JoystickWidget(
                    layoutKey: const ValueKey('xbox-right-stick'),
                    hitKey: _hitKey('right_stick'),
                    size: jsSize,
                    label: _stickLabel(false),
                    onChanged: (x, y) => setState(() {
                      _rx = x;
                      _ry = y;
                    }),
                    onStickPress: (v) => _setButton(_bitRS, v),
                  ),
                ),
              ),
            ),
            Positioned(
              left: leftW / 2 + jsSize / 2 - 10,
              top: topCenterY - 12,
              child: StickPressBtn(
                key: _hitKey('button_10'),
                label: _stickPressLabel(true),
                family: GamepadControlFamily.xbox,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitLS)
                    : null,
                onPressed: (v) => _setButton(_bitLS, v),
              ),
            ),
            Positioned(
              right: rightW / 2 + jsSize / 2 + 65,
              top: bottomCenterY - 12,
              child: StickPressBtn(
                key: _hitKey('button_11'),
                label: _stickPressLabel(false),
                family: GamepadControlFamily.xbox,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitRS)
                    : null,
                onPressed: (v) => _setButton(_bitRS, v),
              ),
            ),
            Positioned(
              left: c.maxWidth / 2 - (cnSize * 2 + 60) / 2,
              top: topCenterY - cnSize / 2,
              child: CenterBtn(
                key: _hitKey('button_12'),
                label: 'VIEW',
                size: cnSize,
                family: GamepadControlFamily.xbox,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitBack)
                    : null,
                iconWidgetBuilder: (active) => Transform.scale(
                  key: const ValueKey('xbox-view-icon-scale'),
                  scale: 1.4,
                  child: _svgIcon(
                    'assets/icons/Xbox VIEW_new.svg',
                    active ? Colors.white : neuMuted,
                    cnSize * 0.55,
                  ),
                ),
                onChanged: (v) => _setButton(_bitBack, v),
              ),
            ),
            Positioned(
              left: c.maxWidth / 2 + (cnSize * 2 + 60) / 2 - cnSize,
              top: topCenterY - cnSize / 2,
              child: CenterBtn(
                key: _hitKey('button_13_menu'),
                label: 'MENU',
                size: cnSize,
                family: GamepadControlFamily.xbox,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitMenu)
                    : null,
                iconWidgetBuilder: (active) => _svgIcon(
                  'assets/icons/Xbox and DS4 MENU.svg',
                  active ? Colors.white : neuMuted,
                  cnSize * 0.55,
                ),
                onChanged: (v) => _setButton(_bitMenu, v),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDs4() {
    return LayoutBuilder(
      builder: (context, c) {
        final h = c.maxHeight;
        final jsSize = (h * 0.4).clamp(80.0, 125.0);
        final dpSize = (h * 0.3).clamp(62.0, 96.0) * 1.5;
        final cnSize = (h * 0.085).clamp(24.0, 34.0);
        final hmSize = (h * 0.22).clamp(56.0, 74.0);
        final tpH = (h * 0.09).clamp(26.0, 36.0);
        final dpadHitExpansion = dpSize * 0.15;

        final leftW = c.maxWidth * 0.32;
        final rightW = c.maxWidth * 0.32;

        return Stack(
          clipBehavior: Clip.none,
          children: [
            // 左侧: DualShock 4-style D-pad shifted 30px left, LS and L3 shifted right.
            Positioned(
              left: 0,
              top: -dpadHitExpansion / 2,
              height: (h - 4) / 2 + dpadHitExpansion,
              width: leftW,
              child: Padding(
                padding: const EdgeInsets.only(right: 60),
                child: Center(
                  child: DPadWidget(
                    hitKey: _hitKey('dpad'),
                    size: dpSize,
                    onButton: _setButton,
                    family: GamepadControlFamily.ds4,
                    nativeButtons: _nativeInputActive ? _buttons : null,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              bottom: 0,
              height: (h - 4) / 2,
              width: leftW,
              child: Padding(
                padding: const EdgeInsets.only(left: 90),
                child: Center(
                  child: _JoystickWidget(
                    layoutKey: const ValueKey('ps-left-stick'),
                    hitKey: _hitKey('left_stick'),
                    size: jsSize,
                    label: _stickLabel(true),
                    onChanged: (x, y) => setState(() {
                      _lx = x;
                      _ly = y;
                    }),
                    onStickPress: (v) => _setButton(_bitLS, v),
                  ),
                ),
              ),
            ),
            // PS button keeps its former position after removing TOUCH.
            Positioned(
              left: leftW,
              right: rightW,
              bottom: 18 + tpH,
              child: Center(
                child: HomeBtn(
                  key: _hitKey('button_14'),
                  size: hmSize * 0.7,
                  icon: 'PS',
                  family: GamepadControlFamily.ds4,
                  nativeActive: _nativeInputActive
                      ? _nativeButtonActive(_bitGuide)
                      : null,
                  iconWidget: _svgIcon(
                    'assets/icons/DS4.svg',
                    const Color(0xFF1B8EF2),
                    hmSize * 0.49,
                  ),
                  onDown: () => _setButton(_bitGuide, true),
                  onUp: () => _setButton(_bitGuide, false),
                  onLongPress: _exitGamepad,
                  onExitWarningChanged: _setPsDisconnectWarning,
                ),
              ),
            ),
            // 右侧: face cluster shifted 30px right, RS and R3 shifted left.
            Positioned(
              right: 0,
              top: -dpadHitExpansion / 2,
              height: (h - 4) / 2 + dpadHitExpansion,
              width: rightW,
              child: Padding(
                padding: const EdgeInsets.only(left: 60),
                child: Center(child: _ds4Face(dpSize * 1.15)),
              ),
            ),
            Positioned(
              right: 0,
              bottom: 0,
              height: (h - 4) / 2,
              width: rightW,
              child: Padding(
                padding: const EdgeInsets.only(right: 90),
                child: Center(
                  child: _JoystickWidget(
                    layoutKey: const ValueKey('ps-right-stick'),
                    hitKey: _hitKey('right_stick'),
                    size: jsSize,
                    label: _stickLabel(false),
                    onChanged: (x, y) => setState(() {
                      _rx = x;
                      _ry = y;
                    }),
                    onStickPress: (v) => _setButton(_bitRS, v),
                  ),
                ),
              ),
            ),
            // CREATE
            Positioned(
              left: (c.maxWidth - 10) / 4 + 17 - cnSize * 0.72,
              top: 8,
              child: CenterBtn(
                key: _hitKey('button_12'),
                label: 'CREATE',
                size: cnSize,
                width: cnSize * 0.72,
                height: cnSize * 1.45,
                family: GamepadControlFamily.ds4,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitBack)
                    : null,
                iconWidgetBuilder: (active) => Transform.scale(
                  key: const ValueKey('ps-create-icon-scale'),
                  scale: 1.5,
                  child: _svgIcon(
                    'assets/icons/DS4 CREATE_new.svg',
                    active ? Colors.white : neuMuted,
                    cnSize * 0.825,
                  ),
                ),
                onChanged: (v) => _setButton(_bitBack, v),
              ),
            ),
            // MENU
            Positioned(
              left: c.maxWidth - (c.maxWidth - 10) / 4 - 17,
              top: 8,
              child: CenterBtn(
                key: _hitKey('button_13_options'),
                label: 'MENU',
                size: cnSize,
                width: cnSize * 0.72,
                height: cnSize * 1.45,
                family: GamepadControlFamily.ds4,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitMenu)
                    : null,
                iconWidgetBuilder: (active) => _svgIcon(
                  'assets/icons/Xbox and DS4 MENU.svg',
                  active ? Colors.white : neuMuted,
                  cnSize * 0.55,
                ),
                onChanged: (v) => _setButton(_bitMenu, v),
              ),
            ),
            // L3 — 左摇杆右边缘 + 20px，与摇杆水平对齐
            Positioned(
              left: leftW / 2 + jsSize / 2 + 65,
              top: (h - 4) * 3 / 4 - 12,
              child: StickPressBtn(
                key: _hitKey('button_10'),
                label: _stickPressLabel(true),
                family: GamepadControlFamily.ds4,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitLS)
                    : null,
                onPressed: (v) => _setButton(_bitLS, v),
              ),
            ),
            // R3 — 右摇杆左边缘 - 20px - btnW，与摇杆水平对齐
            Positioned(
              right: rightW / 2 + jsSize / 2 + 65,
              top: (h - 4) * 3 / 4 - 12,
              child: StickPressBtn(
                key: _hitKey('button_11'),
                label: _stickPressLabel(false),
                family: GamepadControlFamily.ds4,
                nativeActive: _nativeInputActive
                    ? _nativeButtonActive(_bitRS)
                    : null,
                onPressed: (v) => _setButton(_bitRS, v),
              ),
            ),
          ],
        );
      },
    );
  }

  // ─── Face clusters ────────────────────────────────────────────────────────
  Widget _xboxFace(double clusterSize) => FaceCluster(
    size: clusterSize,
    buttonSize: clusterSize * 0.4 - 5,
    top: FaceBtn(
      key: _hitKey('button_3'),
      label: 'Y',
      color: neuWarm,
      family: GamepadControlFamily.xbox,
      size: clusterSize * 0.4 - 5,
      nativeActive: _nativeInputActive ? _nativeButtonActive(_bitY) : null,
      onChanged: (v) => _setButton(_bitY, v),
    ),
    left: FaceBtn(
      key: _hitKey('button_2'),
      label: 'X',
      color: const Color(0xFF1B8EF2),
      family: GamepadControlFamily.xbox,
      size: clusterSize * 0.4 - 5,
      nativeActive: _nativeInputActive ? _nativeButtonActive(_bitX) : null,
      onChanged: (v) => _setButton(_bitX, v),
    ),
    right: FaceBtn(
      key: _hitKey('button_1'),
      label: 'B',
      color: const Color(0xFFE53935),
      family: GamepadControlFamily.xbox,
      size: clusterSize * 0.4 - 5,
      nativeActive: _nativeInputActive ? _nativeButtonActive(_bitB) : null,
      onChanged: (v) => _setButton(_bitB, v),
    ),
    bottom: FaceBtn(
      key: _hitKey('button_0'),
      label: 'A',
      color: const Color(0xFF43A047),
      family: GamepadControlFamily.xbox,
      size: clusterSize * 0.4 - 5,
      nativeActive: _nativeInputActive ? _nativeButtonActive(_bitA) : null,
      onChanged: (v) => _setButton(_bitA, v),
    ),
  );

  Widget _ds4Face(double clusterSize) => FaceCluster(
    size: clusterSize,
    buttonSize: clusterSize * 0.4 - 5,
    top: FaceBtn(
      key: _hitKey('button_3'),
      label: '△',
      color: const Color(0xFF5CC49A),
      family: GamepadControlFamily.ds4,
      size: clusterSize * 0.4 - 5,
      nativeActive: _nativeInputActive ? _nativeButtonActive(_bitY) : null,
      onChanged: (v) => _setButton(_bitY, v),
    ),
    left: FaceBtn(
      key: _hitKey('button_2'),
      label: '□',
      color: const Color(0xFFC46BC4),
      family: GamepadControlFamily.ds4,
      size: clusterSize * 0.4 - 5,
      nativeActive: _nativeInputActive ? _nativeButtonActive(_bitX) : null,
      onChanged: (v) => _setButton(_bitX, v),
    ),
    right: FaceBtn(
      key: _hitKey('button_1'),
      label: '○',
      color: const Color(0xFFE06060),
      family: GamepadControlFamily.ds4,
      size: clusterSize * 0.4 - 5,
      nativeActive: _nativeInputActive ? _nativeButtonActive(_bitB) : null,
      onChanged: (v) => _setButton(_bitB, v),
    ),
    bottom: FaceBtn(
      key: _hitKey('button_0'),
      label: '✕',
      color: const Color(0xFF6EA8DE),
      family: GamepadControlFamily.ds4,
      size: clusterSize * 0.4 - 5,
      nativeActive: _nativeInputActive ? _nativeButtonActive(_bitA) : null,
      onChanged: (v) => _setButton(_bitA, v),
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════════════
//  Figma Make 拟态组件
//  Shadow map:
//    NEU_UP   = outer shadow at (4,4) dark + (-3,-3) light → RAISED/突起
//    NEU_DOWN = inset shadow at (3,3) dark + (-2,-2) light → INSET/凹陷
//    NEU_AC   = inset dark + outer glow → ACTIVE pressed
// ═══════════════════════════════════════════════════════════════════════════════════

/// Joystick:
///   Outer = NEU_UP (突起 raised)
///   Groove = NEU_DOWN (凹陷 inset) — `inset 3px 3px 7px DS, inset -2px -2px 5px LS`
///   Knob inactive = NEU_UP (突起 raised), active = glow + DS
class _JoystickWidget extends StatefulWidget {
  final Key? layoutKey;
  final GlobalKey hitKey;
  final double size;
  final String label;
  final void Function(double x, double y) onChanged;
  final ValueChanged<bool> onStickPress;
  const _JoystickWidget({
    this.layoutKey,
    required this.hitKey,
    required this.size,
    required this.label,
    required this.onChanged,
    required this.onStickPress,
  });

  @override
  State<_JoystickWidget> createState() => _JoystickWidgetState();
}

class _JoystickWidgetState extends State<_JoystickWidget> {
  double _dx = 0, _dy = 0;
  bool _active = false;
  int? _pid;

  double get _maxR => widget.size * 0.27;

  void _update(Offset global) {
    final box = widget.hitKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final center = box.localToGlobal(
      Offset(box.size.width / 2, box.size.height / 2),
    );
    var dx = global.dx - center.dx;
    var dy = global.dy - center.dy;
    final dist = Offset(dx, dy).distance;
    if (dist > _maxR) {
      dx = dx / dist * _maxR;
      dy = dy / dist * _maxR;
    }
    setState(() {
      _dx = dx;
      _dy = dy;
    });
    widget.onChanged(dx / _maxR, dy / _maxR);
  }

  void _release() {
    _pid = null;
    setState(() {
      _active = false;
      _dx = 0;
      _dy = 0;
    });
    widget.onChanged(0, 0);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return RepaintBoundary(
      key: widget.layoutKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Listener(
            key: widget.hitKey,
            onPointerDown: (e) {
              _pid = e.pointer;
              setState(() => _active = true);
              _update(e.position);
            },
            onPointerMove: (e) {
              if (e.pointer == _pid) _update(e.position);
            },
            onPointerUp: (e) {
              if (e.pointer == _pid) _release();
            },
            onPointerCancel: (e) {
              if (e.pointer == _pid) _release();
            },
            child: Container(
              width: s,
              height: s,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: neuBg,
                border: Border.all(color: Colors.white, width: 0.8),
                boxShadow: GamepadVisuals.raised,
              ),
              child: Center(
                child: Container(
                  width: s * 0.78,
                  height: s * 0.78,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: neuInset,
                    boxShadow: GamepadVisuals.recessed,
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Container(
                        width: s * 0.57,
                        height: s * 0.57,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: neuMuted.withValues(alpha: 0.14),
                          ),
                        ),
                      ),
                      AnimatedContainer(
                        duration: _active
                            ? Duration.zero
                            : const Duration(milliseconds: 220),
                        curve: _active ? Curves.linear : Curves.easeOutCubic,
                        width: s * 0.47,
                        height: s * 0.47,
                        transform: Matrix4.translationValues(
                          _dx * 0.65,
                          _dy * 0.65,
                          0,
                        ),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            begin: const Alignment(-0.7, -0.8),
                            end: const Alignment(0.8, 0.7),
                            colors: _active
                                ? const [Color(0xFF08A1F5), Color(0xFF0062AB)]
                                : const [Colors.white, Color(0xFFD9E8F4)],
                          ),
                          border: Border.all(
                            color: _active
                                ? const Color(0xFF8DD8FF)
                                : Colors.white,
                            width: 1,
                          ),
                          boxShadow: _active
                              ? GamepadVisuals.pressed(neuAc)
                              : GamepadVisuals.compactRaised,
                        ),
                        child: Center(
                          child: AnimatedContainer(
                            duration: GamepadVisuals.pressDuration,
                            width: s * 0.12,
                            height: s * 0.12,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _active
                                  ? Colors.white.withValues(alpha: 0.86)
                                  : neuInk.withValues(alpha: 0.12),
                              boxShadow: _active
                                  ? const [
                                      BoxShadow(
                                        color: Color(0x6608A1F5),
                                        blurRadius: 8,
                                      ),
                                    ]
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (widget.label.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              widget.label,
              style: const TextStyle(
                fontSize: 9,
                color: neuMuted,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// TriggerBar: NEU_UP (突起 raised) bar, gradient fill when active
LinearGradient triggerFillGradient(bool isLeft, Color activeColor) {
  return LinearGradient(
    begin: isLeft ? Alignment.centerLeft : Alignment.centerRight,
    end: isLeft ? Alignment.centerRight : Alignment.centerLeft,
    colors: [
      activeColor.withValues(alpha: 0.04),
      activeColor.withValues(alpha: 0.82),
    ],
  );
}

class TriggerBar extends StatefulWidget {
  final String label;
  final String align;
  final GamepadControlFamily family;
  final bool linear;
  final double? nativeValue;
  final double height;
  final ValueChanged<double> onChanged;
  const TriggerBar({
    super.key,
    required this.label,
    required this.align,
    required this.family,
    required this.linear,
    this.nativeValue,
    required this.onChanged,
    this.height = 42,
  });
  @override
  State<TriggerBar> createState() => _TriggerBarState();
}

class _TriggerBarState extends State<TriggerBar> {
  bool _active = false;
  double _value = 0;
  int? _pointer;

  void _update(PointerEvent event, double width) {
    final x = event.localPosition.dx.clamp(0.0, width);
    final value = widget.linear
        ? (widget.align == 'left' ? x / width : (width - x) / width)
        : 1.0;
    setState(() {
      _active = true;
      _value = value.clamp(0.0, 1.0);
    });
    widget.onChanged(_value);
  }

  void _release() {
    _pointer = null;
    setState(() {
      _active = false;
      _value = 0;
    });
    widget.onChanged(0.0);
  }

  @override
  Widget build(BuildContext context) {
    final isLeft = widget.align == 'left';
    final isXbox = widget.family == GamepadControlFamily.xbox;
    final radius = BorderRadius.circular(isXbox ? 12 : 16);
    final activeColor = isXbox ? neuAc : neuInk;
    final value = (_active ? _value : widget.nativeValue ?? _value).clamp(
      0.0,
      1.0,
    );
    final active = _active || (widget.nativeValue != null && value > 0);
    final displayLabel = active ? '${(value * 100).round()}%' : widget.label;
    return LayoutBuilder(
      builder: (context, constraints) => Listener(
        onPointerDown: (event) {
          if (_pointer != null) return;
          _pointer = event.pointer;
          _update(event, constraints.maxWidth);
        },
        onPointerMove: (event) {
          if (_pointer == event.pointer) {
            _update(event, constraints.maxWidth);
          }
        },
        onPointerUp: (event) {
          if (_pointer == event.pointer) _release();
        },
        onPointerCancel: (event) {
          if (_pointer == event.pointer) _release();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          height: widget.height,
          decoration: BoxDecoration(
            color: isXbox ? neuBg : const Color(0xFFF5F9FD),
            border: Border.all(
              color: active
                  ? activeColor.withValues(alpha: 0.72)
                  : Colors.white,
              width: 1,
            ),
            borderRadius: radius,
            boxShadow: active
                ? GamepadVisuals.pressed(activeColor)
                : GamepadVisuals.compactRaised,
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (active && value > 0)
                  Positioned.fill(
                    child: Align(
                      alignment: isLeft
                          ? Alignment.centerLeft
                          : Alignment.centerRight,
                      child: FractionallySizedBox(
                        widthFactor: widget.linear ? value : 1,
                        heightFactor: 1,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: triggerFillGradient(isLeft, activeColor),
                          ),
                        ),
                      ),
                    ),
                  ),
                Text(
                  displayLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: active ? activeColor : neuMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// ShoulderBtn: NEU_UP (突起 raised), fills accent + NEU_AC when active
class ShoulderBtn extends StatefulWidget {
  final String label;
  final GamepadControlFamily family;
  final double width;
  final double height;
  final ValueChanged<bool> onChanged;
  final bool? nativeActive;
  const ShoulderBtn({
    super.key,
    required this.label,
    required this.family,
    required this.onChanged,
    this.nativeActive,
    this.width = 76,
    this.height = 42,
  });
  @override
  State<ShoulderBtn> createState() => _ShoulderBtnState();
}

class _ShoulderBtnState extends State<ShoulderBtn> {
  bool _active = false;
  @override
  Widget build(BuildContext context) {
    final isXbox = widget.family == GamepadControlFamily.xbox;
    final activeColor = isXbox ? neuAc : neuInk;
    final active = widget.nativeActive ?? _active;
    return GestureDetector(
      onTapDown: (_) {
        setState(() => _active = true);
        widget.onChanged(true);
      },
      onTapUp: (_) {
        setState(() => _active = false);
        widget.onChanged(false);
      },
      onTapCancel: () {
        setState(() => _active = false);
        widget.onChanged(false);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: active
              ? activeColor
              : (isXbox ? neuBg : const Color(0xFFF5F9FD)),
          borderRadius: BorderRadius.circular(isXbox ? 9 : 16),
          border: Border.all(
            color: active ? activeColor : Colors.white,
            width: 1,
          ),
          boxShadow: active
              ? GamepadVisuals.pressed(activeColor)
              : GamepadVisuals.compactRaised,
        ),
        child: Center(
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: active ? Colors.white : neuMuted,
            ),
          ),
        ),
      ),
    );
  }
}

/// DPad: Xbox = circular outer + cross arms; DualShock 4 = cross arms + center
class DPadWidget extends StatefulWidget {
  final GlobalKey hitKey;
  final double size;
  final void Function(int bit, bool pressed) onButton;
  final GamepadControlFamily family;
  final bool showCenter;
  final int? nativeButtons;
  const DPadWidget({
    super.key,
    required this.hitKey,
    required this.size,
    required this.onButton,
    required this.family,
    this.showCenter = false,
    this.nativeButtons,
  });
  @override
  State<DPadWidget> createState() => _DPadWidgetState();
}

class _DPadWidgetState extends State<DPadWidget> {
  final _held = <String>{};
  static const _dirBit = {'u': 4, 'd': 5, 'l': 6, 'r': 7};
  static const _xboxDpadSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 202.14 201.62">
  <path d="M94.64.15c87.16-4.52,140.76,96.63,84.22,164.62-48,57.73-138.66,45.63-169.89-22.3C-20.21,78.99,25.29,3.74,94.64.15ZM98.87,3.04C22.16,4.68-23.86,92.2,20.34,156.05c38.01,54.9,117.32,57.05,158.17,4.14C228.58,95.33,179.8,1.31,98.87,3.04Z"/>
  <path d="M23.94,76.1c.7-.75,1.9-1.15,2.92-1.2h42.1c3.13-.41,5.6-3.25,5.9-6.34V26.25c.29-3.09,3.97-3.6,6.46-4.23,12.48-3.17,29.55-3.44,41.82.72,1.7.58,3.24,1.05,3.6,3.09l.02,42.29c.34,3.38,2.6,6.42,6.11,6.81h42.32c2.96.29,3.33,1.94,4.06,4.4,3.8,12.75,4.15,32.29-.44,44.86-.51,1.4-1.18,2.32-2.74,2.6l-42.74.02c-4.09.58-6.28,3.43-6.58,7.45v41.66c-.35,3-4.51,3.46-6.89,4.01-11.6,2.64-23.77,2.7-35.45.48-1.99-.38-7.4-1.32-8.65-2.71-.38-.42-.79-1.46-.87-2.03v-42.08c-.42-3.78-2.96-6.49-6.8-6.79H25.98c-3.07-.36-3.66-5.28-4.23-7.78-2.57-11.22-2.75-22.82-.49-34.12.37-1.87,1.56-7.58,2.68-8.79ZM123.58,26.19c-.48-.5-6.16-1.78-7.25-2-10.03-1.99-20.76-1.93-30.79.04-2.5.49-4.98,1.21-7.43,1.88l-.12,42.24c-.38,5-3.79,8.96-8.81,9.68l-42.82.15c-.5.2-1.35,4.12-1.54,4.93-2.67,11.57-2.76,23.15-.14,34.74.2.89,1.17,5.2,1.51,5.61.18.22.4.24.66.23h41.43c5.54.44,9.2,4.45,9.69,9.9l.11,41.98c.28.47,5.58,1.52,6.53,1.71,9.54,1.85,19,2.11,28.62.7,3.35-.49,6.66-1.25,9.94-2.09l.47-1.09c.71-13.27-1-27.62,0-40.77.43-5.73,4.08-9.86,9.9-10.37l42.24-.12c3.9-13.27,4.37-27.14,1.2-40.63-.21-.91-.83-3.98-1.25-4.54-.21-.29-.37-.39-.75-.37h-42.55c-5.11-.74-8.38-4.86-8.8-9.9.17-12.54-.24-25.11-.01-37.64.02-.99.65-3.54-.05-4.28Z"/>
</svg>
''';
  static const _xboxDpadCrossFillSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 202.14 201.62">
  <path d="M23.94,76.1c.7-.75,1.9-1.15,2.92-1.2h42.1c3.13-.41,5.6-3.25,5.9-6.34V26.25c.29-3.09,3.97-3.6,6.46-4.23,12.48-3.17,29.55-3.44,41.82.72,1.7.58,3.24,1.05,3.6,3.09l.02,42.29c.34,3.38,2.6,6.42,6.11,6.81h42.32c2.96.29,3.33,1.94,4.06,4.4,3.8,12.75,4.15,32.29-.44,44.86-.51,1.4-1.18,2.32-2.74,2.6l-42.74.02c-4.09.58-6.28,3.43-6.58,7.45v41.66c-.35,3-4.51,3.46-6.89,4.01-11.6,2.64-23.77,2.7-35.45.48-1.99-.38-7.4-1.32-8.65-2.71-.38-.42-.79-1.46-.87-2.03v-42.08c-.42-3.78-2.96-6.49-6.8-6.79H25.98c-3.07-.36-3.66-5.28-4.23-7.78-2.57-11.22-2.75-22.82-.49-34.12.37-1.87,1.56-7.58,2.68-8.79Z"/>
</svg>
''';

  void _press(String d) {
    if (_held.add(d)) {
      setState(() {});
      widget.onButton(_dirBit[d]!, true);
    }
  }

  void _release(String d) {
    if (_held.remove(d)) {
      setState(() {});
      widget.onButton(_dirBit[d]!, false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    final a = s / 3;
    final isXbox = widget.family == GamepadControlFamily.xbox;
    final hitSize = isXbox ? s : s * 1.15;
    final activeColor = isXbox ? neuAc : neuInk;
    final centerSize = a * 0.72;
    final psArmSize = a * 1.5;
    final psArmDistance = a * 0.95;
    final center = hitSize / 2;
    bool active(String d) {
      final nativeButtons = widget.nativeButtons;
      if (nativeButtons != null) {
        return (nativeButtons & (1 << _dirBit[d]!)) != 0;
      }
      return _held.contains(d);
    }

    // 4 arm definitions: (dir, x, y, w, h, borderRadius)
    final arms = <(String, double, double, double, double, BorderRadius)>[
      (
        'u',
        isXbox ? a : center - psArmSize / 2,
        isXbox ? 0 : center - psArmDistance - psArmSize / 2,
        isXbox ? a : psArmSize,
        isXbox ? a : psArmSize,
        isXbox
            ? const BorderRadius.only(
                topLeft: Radius.circular(8),
                topRight: Radius.circular(8),
              )
            : const BorderRadius.all(Radius.circular(6)),
      ),
      (
        'd',
        isXbox ? a : center - psArmSize / 2,
        isXbox ? a * 2 : center + psArmDistance - psArmSize / 2,
        isXbox ? a : psArmSize,
        isXbox ? a : psArmSize,
        isXbox
            ? const BorderRadius.only(
                bottomLeft: Radius.circular(8),
                bottomRight: Radius.circular(8),
              )
            : const BorderRadius.all(Radius.circular(6)),
      ),
      (
        'l',
        isXbox ? 0 : center - psArmDistance - psArmSize / 2,
        isXbox ? a : center - psArmSize / 2,
        isXbox ? a : psArmSize,
        isXbox ? a : psArmSize,
        isXbox
            ? const BorderRadius.only(
                topLeft: Radius.circular(8),
                bottomLeft: Radius.circular(8),
              )
            : const BorderRadius.all(Radius.circular(6)),
      ),
      (
        'r',
        isXbox ? a * 2 : center + psArmDistance - psArmSize / 2,
        isXbox ? a : center - psArmSize / 2,
        isXbox ? a : psArmSize,
        isXbox ? a : psArmSize,
        isXbox
            ? const BorderRadius.only(
                topRight: Radius.circular(8),
                bottomRight: Radius.circular(8),
              )
            : const BorderRadius.all(Radius.circular(6)),
      ),
    ];

    final xboxGraphic = SvgPicture.string(
      _xboxDpadSvg,
      fit: BoxFit.fill,
      colorFilter: ColorFilter.mode(
        neuMuted.withValues(alpha: 0.68),
        BlendMode.srcIn,
      ),
    );
    final cross = Stack(
      clipBehavior: isXbox ? Clip.hardEdge : Clip.none,
      children: [
        if (isXbox) Positioned.fill(child: xboxGraphic),
        if (isXbox)
          for (final d in _dirBit.keys)
            if (active(d))
              Positioned.fill(
                child: ClipPath(
                  clipper: _XboxDpadDirectionClipper(d),
                  child: ShaderMask(
                    key: ValueKey('xbox-dpad-highlight-$d'),
                    shaderCallback: (bounds) =>
                        xboxDpadPressGradient(d).createShader(bounds),
                    blendMode: BlendMode.srcIn,
                    child: SvgPicture.string(
                      _xboxDpadCrossFillSvg,
                      fit: BoxFit.fill,
                      colorFilter: const ColorFilter.mode(
                        Colors.white,
                        BlendMode.srcIn,
                      ),
                    ),
                  ),
                ),
              ),
        // 4 arms
        for (final (d, x, y, w, h, _) in arms)
          Positioned(
            key: ValueKey('${isXbox ? 'xbox' : 'ps'}-dpad-slot-$d'),
            left: x,
            top: y,
            width: w,
            height: h,
            child: GestureDetector(
              key: ValueKey('${isXbox ? 'xbox' : 'ps'}-dpad-arm-$d'),
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) => _press(d),
              onTapUp: (_) => _release(d),
              onTapCancel: () => _release(d),
              child: isXbox
                  ? const SizedBox.expand()
                  : CustomPaint(
                      painter: _PsDPadArmPainter(
                        direction: d,
                        color: active(d)
                            ? activeColor
                            : const Color(0xFFF8FBFE),
                        strokeColor: active(d) ? activeColor : Colors.white,
                        iconColor: active(d)
                            ? Colors.white.withValues(alpha: 0.9)
                            : neuMuted.withValues(alpha: 0.72),
                      ),
                    ),
            ),
          ),
        if (widget.showCenter)
          Positioned(
            left: a + (a - centerSize) / 2,
            top: a + (a - centerSize) / 2,
            width: centerSize,
            height: centerSize,
            child: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isXbox ? neuInset : neuBg,
                boxShadow: GamepadVisuals.recessed,
              ),
            ),
          ),
      ],
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          key: widget.hitKey,
          width: hitSize,
          height: hitSize,
          child: isXbox
              ? Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: neuBg,
                    boxShadow: GamepadVisuals.recessed,
                  ),
                  child: ClipOval(child: cross),
                )
              : cross,
        ),
      ],
    );
  }
}

LinearGradient xboxDpadPressGradient(String direction) {
  final (begin, end) = switch (direction) {
    'u' => (Alignment.topCenter, Alignment.center),
    'd' => (Alignment.bottomCenter, Alignment.center),
    'l' => (Alignment.centerLeft, Alignment.center),
    _ => (Alignment.centerRight, Alignment.center),
  };
  return LinearGradient(
    begin: begin,
    end: end,
    colors: const [Color(0xFF0062AB), Color(0xFF08A1F5)],
  );
}

class _XboxDpadDirectionClipper extends CustomClipper<Path> {
  final String direction;

  const _XboxDpadDirectionClipper(this.direction);

  @override
  Path getClip(Size size) {
    final thirdW = size.width / 3;
    final thirdH = size.height / 3;
    final rect = switch (direction) {
      'u' => Rect.fromLTWH(thirdW, 0, thirdW, size.height / 2),
      'd' => Rect.fromLTWH(thirdW, size.height / 2, thirdW, size.height / 2),
      'l' => Rect.fromLTWH(0, thirdH, size.width / 2, thirdH),
      _ => Rect.fromLTWH(size.width / 2, thirdH, size.width / 2, thirdH),
    };
    return Path()..addRect(rect);
  }

  @override
  bool shouldReclip(covariant _XboxDpadDirectionClipper oldClipper) =>
      oldClipper.direction != direction;
}

class _PsDPadArmPainter extends CustomPainter {
  final String direction;
  final Color color;
  final Color strokeColor;
  final Color iconColor;

  const _PsDPadArmPainter({
    required this.direction,
    required this.color,
    required this.strokeColor,
    required this.iconColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final path = psDPadArmPath(size);
    final quarterTurns = switch (direction) {
      'u' => 1,
      'r' => 2,
      'd' => 3,
      _ => 0,
    };
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.rotate(quarterTurns * 3.141592653589793 / 2);
    canvas.translate(-size.width / 2, -size.height / 2);
    canvas.drawShadow(path, Colors.black.withValues(alpha: 0.18), 3, false);
    canvas.drawPath(path, Paint()..color = color);
    canvas.drawPath(
      path,
      Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1,
    );
    final iconWidth = size.width * 0.18;
    final iconHeight = size.height * 0.13;
    final iconCenter = Offset(size.width * 0.29, size.height / 2);
    final iconPath = psDPadDirectionIconPath(
      Rect.fromCenter(center: iconCenter, width: iconWidth, height: iconHeight),
    );
    canvas.drawPath(iconPath, Paint()..color = iconColor);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PsDPadArmPainter oldDelegate) =>
      oldDelegate.direction != direction ||
      oldDelegate.color != color ||
      oldDelegate.strokeColor != strokeColor ||
      oldDelegate.iconColor != iconColor;
}

Path psDPadDirectionIconPath(Rect bounds) {
  final vertices = <Offset>[
    Offset(bounds.left, bounds.center.dy),
    Offset(bounds.right, bounds.top),
    Offset(bounds.right, bounds.bottom),
  ];
  final radius = math.min(bounds.width, bounds.height) * 0.18;

  Offset toward(Offset from, Offset to, double distance) {
    final delta = to - from;
    if (delta.distance == 0) return from;
    return from + delta / delta.distance * distance;
  }

  final path = Path();
  for (var index = 0; index < vertices.length; index++) {
    final vertex = vertices[index];
    final previous = vertices[(index - 1 + vertices.length) % vertices.length];
    final next = vertices[(index + 1) % vertices.length];
    final approach = toward(vertex, previous, radius);
    final departure = toward(vertex, next, radius);
    if (index == 0) {
      path.moveTo(approach.dx, approach.dy);
    } else {
      path.lineTo(approach.dx, approach.dy);
    }
    path.quadraticBezierTo(vertex.dx, vertex.dy, departure.dx, departure.dy);
  }
  return path..close();
}

/// The exact left-facing 36x28 SVG supplied for the DualShock 4 D-pad.
Path psDPadArmPath(Size size) {
  final raw = Path()
    ..moveTo(1, 13.959)
    ..cubicTo(1.00015, 13.9306, 1.0003, 13.8877, 1.00098, 13.8311)
    ..cubicTo(1.00233, 13.7173, 1.00502, 13.5478, 1.01074, 13.332)
    ..cubicTo(1.02219, 12.9003, 1.04599, 12.2809, 1.09277, 11.5361)
    ..cubicTo(1.1866, 10.0427, 1.37474, 8.06038, 1.74902, 6.08008)
    ..cubicTo(2.4189, 2.53679, 5.0191, 1.00015, 7.65918, 1)
    ..cubicTo(9.14848, 1, 12.7541, 1.18177, 16.3311, 1.50293)
    ..cubicTo(18.1157, 1.66317, 19.8774, 1.85667, 21.3525, 2.07715)
    ..cubicTo(22.8634, 2.30298, 23.97, 2.54288, 24.5127, 2.7666)
    ..cubicTo(25.031, 2.98035, 25.9103, 3.58175, 27.0146, 4.48242)
    ..cubicTo(28.0881, 5.35793, 29.2877, 6.44324, 30.4238, 7.53613)
    ..cubicTo(31.5596, 8.62871, 32.6203, 9.71769, 33.416, 10.5957)
    ..cubicTo(33.8147, 11.0356, 34.1387, 11.4138, 34.3701, 11.708)
    ..cubicTo(34.4862, 11.8556, 34.5717, 11.973, 34.6289, 12.0596)
    ..cubicTo(34.6564, 12.1011, 34.6713, 12.1276, 34.6787, 12.1406)
    ..cubicTo(34.8334, 12.5947, 34.917, 13.0601, 34.959, 13.4238)
    ..cubicTo(34.98, 13.6062, 34.99, 13.7569, 34.9951, 13.8594)
    ..cubicTo(34.9976, 13.9105, 34.9994, 13.9494, 35, 13.9736)
    ..lineTo(35, 14.0264)
    ..cubicTo(34.9994, 14.0506, 34.9976, 14.0895, 34.9951, 14.1406)
    ..cubicTo(34.99, 14.2431, 34.98, 14.3938, 34.959, 14.5762)
    ..cubicTo(34.9169, 14.9402, 34.8336, 15.406, 34.6787, 15.8604)
    ..cubicTo(34.6712, 15.8736, 34.6559, 15.8997, 34.6289, 15.9404)
    ..cubicTo(34.5717, 16.027, 34.4862, 16.1444, 34.3701, 16.292)
    ..cubicTo(34.1387, 16.5862, 33.8147, 16.9644, 33.416, 17.4043)
    ..cubicTo(32.6203, 18.2823, 31.5596, 19.3713, 30.4238, 20.4639)
    ..cubicTo(29.2877, 21.5568, 28.0881, 22.6421, 27.0146, 23.5176)
    ..cubicTo(25.9103, 24.4182, 25.031, 25.0197, 24.5127, 25.2334)
    ..cubicTo(23.97, 25.4571, 22.8634, 25.697, 21.3525, 25.9229)
    ..cubicTo(19.8774, 26.1433, 18.1157, 26.3368, 16.3311, 26.4971)
    ..cubicTo(12.7541, 26.8182, 9.14848, 27, 7.65918, 27)
    ..cubicTo(5.0191, 26.9998, 2.41891, 25.4632, 1.74902, 21.9199)
    ..cubicTo(1.37474, 19.9396, 1.1866, 17.9573, 1.09277, 16.4639)
    ..cubicTo(1.04599, 15.7191, 1.02219, 15.0997, 1.01074, 14.668)
    ..cubicTo(1.00502, 14.4522, 1.00233, 14.2827, 1.00098, 14.1689)
    ..cubicTo(1.0003, 14.1123, 1.00015, 14.0694, 1, 14.041)
    ..lineTo(1, 13.959)
    ..close();
  final scale = math.min(size.width / 36, size.height / 28);
  final dx = (size.width - 36 * scale) / 2;
  final dy = (size.height - 28 * scale) / 2;
  return raw.transform(
    Float64List.fromList(<double>[
      scale,
      0,
      0,
      0,
      0,
      scale,
      0,
      0,
      0,
      0,
      1,
      0,
      dx,
      dy,
      0,
      1,
    ]),
  );
}

class _PsFaceGlyphPainter extends CustomPainter {
  final String label;
  final Color color;
  final double strokeWidth;

  const _PsFaceGlyphPainter({
    required this.label,
    required this.color,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.shortestSide * 0.34;
    switch (label) {
      case '△':
        final path = Path()
          ..moveTo(c.dx, c.dy - r)
          ..lineTo(c.dx + r, c.dy + r * 0.78)
          ..lineTo(c.dx - r, c.dy + r * 0.78)
          ..close();
        canvas.drawPath(path, paint);
      case '□':
        canvas.drawRect(
          Rect.fromCenter(center: c, width: r * 1.65, height: r * 1.65),
          paint,
        );
      case '○':
        canvas.drawCircle(c, r * 0.82, paint);
      case '✕':
        canvas.drawLine(
          Offset(c.dx - r, c.dy - r),
          Offset(c.dx + r, c.dy + r),
          paint,
        );
        canvas.drawLine(
          Offset(c.dx + r, c.dy - r),
          Offset(c.dx - r, c.dy + r),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(covariant _PsFaceGlyphPainter oldDelegate) =>
      oldDelegate.label != label ||
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth;
}

/// FaceBtn: NEU_UP (突起 raised) when inactive, filled + glow when active
class FaceBtn extends StatefulWidget {
  final String label;
  final Color color;
  final GamepadControlFamily family;
  final double size;
  final ValueChanged<bool> onChanged;
  final bool? nativeActive;
  const FaceBtn({
    super.key,
    required this.label,
    required this.color,
    required this.family,
    required this.size,
    required this.onChanged,
    this.nativeActive,
  });
  @override
  State<FaceBtn> createState() => _FaceBtnState();
}

class _FaceBtnState extends State<FaceBtn> {
  bool _active = false;
  @override
  Widget build(BuildContext context) {
    final isXbox = widget.family == GamepadControlFamily.xbox;
    final active = widget.nativeActive ?? _active;
    return GestureDetector(
      onTapDown: (_) {
        setState(() => _active = true);
        widget.onChanged(true);
      },
      onTapUp: (_) {
        setState(() => _active = false);
        widget.onChanged(false);
      },
      onTapCancel: () {
        setState(() => _active = false);
        widget.onChanged(false);
      },
      child: AnimatedScale(
        duration: GamepadVisuals.pressDuration,
        curve: GamepadVisuals.pressCurve,
        scale: active ? 0.94 : 1,
        child: AnimatedContainer(
          duration: GamepadVisuals.pressDuration,
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active
                ? (isXbox ? widget.color : widget.color.withValues(alpha: 0.16))
                : (isXbox ? neuBg : const Color(0xFFF8FBFE)),
            border: Border.all(
              color: widget.color.withValues(alpha: active ? 0.82 : 0.32),
              width: isXbox ? 1.5 : 1,
            ),
            boxShadow: active
                ? (isXbox
                      ? GamepadVisuals.coloredPressed(widget.color)
                      : GamepadVisuals.pressed(widget.color))
                : GamepadVisuals.compactRaised,
          ),
          child: Center(
            child: isXbox
                ? Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: widget.size <= 46 ? 13 : 17,
                      fontWeight: FontWeight.w900,
                      color: active ? Colors.white : widget.color,
                    ),
                  )
                : CustomPaint(
                    size: Size.square(widget.size * 0.56),
                    painter: _PsFaceGlyphPainter(
                      label: widget.label,
                      color: widget.color,
                      strokeWidth: (widget.size * 0.06).clamp(1.6, 2.8),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// Face cluster: diamond layout with small gap between buttons (not stacked)
class FaceCluster extends StatelessWidget {
  final double size;
  final double? buttonSize;
  final Widget top, left, right, bottom;
  const FaceCluster({
    super.key,
    required this.size,
    this.buttonSize,
    required this.top,
    required this.left,
    required this.right,
    required this.bottom,
  });

  @override
  Widget build(BuildContext context) {
    // Diamond layout: visible gap between all 4 buttons (not stacked)
    final btnSize = buttonSize ?? size * 0.4;
    final w = size;
    final axisOffset = (w - btnSize) / 2;
    return SizedBox(
      width: w,
      height: w,
      child: Stack(
        children: [
          Positioned(left: axisOffset, top: 0, child: top),
          Positioned(left: 0, top: axisOffset, child: left),
          Positioned(right: 0, top: axisOffset, child: right),
          Positioned(left: axisOffset, bottom: 0, child: bottom),
        ],
      ),
    );
  }
}

/// HomeBtn: large glowing gradient circle, NEU_UP (突起), long press 2s to exit
class HomeBtn extends StatefulWidget {
  final double size;
  final String icon;
  final GamepadControlFamily family;
  final Widget? iconWidget;
  final VoidCallback onDown;
  final VoidCallback onUp;
  final VoidCallback onLongPress;
  final ValueChanged<bool>? onExitWarningChanged;
  final bool? nativeActive;
  const HomeBtn({
    super.key,
    required this.size,
    required this.icon,
    required this.family,
    this.iconWidget,
    required this.onDown,
    required this.onUp,
    required this.onLongPress,
    this.onExitWarningChanged,
    this.nativeActive,
  });
  @override
  State<HomeBtn> createState() => _HomeBtnState();
}

class _HomeBtnState extends State<HomeBtn> {
  bool _active = false;
  Timer? _lpTimer;
  Timer? _warningTimer;
  @override
  void dispose() {
    _lpTimer?.cancel();
    _warningTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isXbox = widget.family == GamepadControlFamily.xbox;
    final activeColor = isXbox ? const Color(0xFF43A047) : neuInk;
    final active = widget.nativeActive ?? _active;
    return GestureDetector(
      onTapDown: (_) {
        setState(() => _active = true);
        widget.onDown();
        _lpTimer?.cancel();
        _lpTimer = Timer(const Duration(seconds: 2), widget.onLongPress);
        _warningTimer?.cancel();
        _warningTimer = Timer(const Duration(seconds: 1), () {
          widget.onExitWarningChanged?.call(true);
        });
      },
      onTapUp: (_) {
        setState(() => _active = false);
        widget.onUp();
        _lpTimer?.cancel();
        _warningTimer?.cancel();
        widget.onExitWarningChanged?.call(false);
      },
      onTapCancel: () {
        setState(() => _active = false);
        widget.onUp();
        _lpTimer?.cancel();
        _warningTimer?.cancel();
        widget.onExitWarningChanged?.call(false);
      },
      child: AnimatedScale(
        duration: GamepadVisuals.pressDuration,
        curve: GamepadVisuals.pressCurve,
        scale: active ? 0.94 : 1,
        child: AnimatedContainer(
          duration: GamepadVisuals.pressDuration,
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active
                ? activeColor.withValues(alpha: isXbox ? 0.22 : 0.13)
                : (isXbox ? neuBg : const Color(0xFFF8FBFE)),
            border: Border.all(
              color: active
                  ? activeColor.withValues(alpha: 0.62)
                  : Colors.white,
            ),
            boxShadow: active
                ? GamepadVisuals.pressed(activeColor)
                : GamepadVisuals.raised,
          ),
          child: Center(
            child:
                widget.iconWidget ??
                Text(
                  widget.icon,
                  style: TextStyle(
                    color: isXbox ? const Color(0xFF43A047) : neuInk,
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                  ),
                ),
          ),
        ),
      ),
    );
  }
}

/// CenterBtn: small NEU_UP (突起 raised) circle
class CenterBtn extends StatefulWidget {
  final String label;
  final double size;
  final double? width;
  final double? height;
  final GamepadControlFamily family;
  final Widget Function(bool active)? iconWidgetBuilder;
  final ValueChanged<bool> onChanged;
  final bool? nativeActive;
  const CenterBtn({
    super.key,
    required this.label,
    required this.size,
    this.width,
    this.height,
    required this.family,
    this.iconWidgetBuilder,
    required this.onChanged,
    this.nativeActive,
  });
  @override
  State<CenterBtn> createState() => _CenterBtnState();
}

class _CenterBtnState extends State<CenterBtn> {
  bool _active = false;
  @override
  Widget build(BuildContext context) {
    final isXbox = widget.family == GamepadControlFamily.xbox;
    final activeColor = isXbox ? neuAc : neuInk;
    final active = widget.nativeActive ?? _active;
    return GestureDetector(
      onTapDown: (_) {
        setState(() => _active = true);
        widget.onChanged(true);
      },
      onTapUp: (_) {
        setState(() => _active = false);
        widget.onChanged(false);
      },
      onTapCancel: () {
        setState(() => _active = false);
        widget.onChanged(false);
      },
      child: SizedBox(
        width: widget.width ?? widget.size,
        height: widget.height ?? widget.size,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          decoration: BoxDecoration(
            shape: isXbox ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: isXbox
                ? null
                : BorderRadius.circular((widget.height ?? widget.size) * 0.5),
            color: active
                ? activeColor
                : (isXbox ? neuBg : const Color(0xFFF8FBFE)),
            border: Border.all(color: active ? activeColor : Colors.white),
            boxShadow: active
                ? GamepadVisuals.pressed(activeColor)
                : GamepadVisuals.compactRaised,
          ),
          child: Center(
            child: widget.iconWidgetBuilder != null
                ? widget.iconWidgetBuilder!(active)
                : Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                      color: active ? Colors.white : neuMuted,
                    ),
                    textAlign: TextAlign.center,
                  ),
          ),
        ),
      ),
    );
  }
}

/// DualShock 4 touch surface. It renders the gesture trail and forwards the same
/// pointer stream to the native fast path or protocol fallback.
class PsTouchpadSurface extends StatefulWidget {
  final GlobalKey? hitKey;
  final ValueChanged<Offset>? onTouchStart;
  final ValueChanged<Offset>? onTouchMove;
  final VoidCallback? onTouchEnd;
  final bool disconnectWarning;
  final bool clearSignal;
  final bool touchEnabled;
  final void Function(int pointer, Offset position, Size size)? onPointerStart;
  final void Function(int pointer, Offset position, Size size)? onPointerMove;
  final void Function(int pointer, Offset position, Size size)? onPointerEnd;
  final VoidCallback? onPointerCancel;

  const PsTouchpadSurface({
    super.key,
    this.hitKey,
    this.onTouchStart,
    this.onTouchMove,
    this.onTouchEnd,
    this.disconnectWarning = false,
    this.clearSignal = false,
    this.touchEnabled = false,
    this.onPointerStart,
    this.onPointerMove,
    this.onPointerEnd,
    this.onPointerCancel,
  });

  @override
  State<PsTouchpadSurface> createState() => _PsTouchpadSurfaceState();
}

class _PsTouchpadSurfaceState extends State<PsTouchpadSurface>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breathingController;
  final PsTouchTrailModel _trails = PsTouchTrailModel();
  final Stopwatch _clock = Stopwatch()..start();
  Size _size = Size.zero;

  @override
  void initState() {
    super.initState();
    _breathingController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
      lowerBound: 0.42,
      upperBound: 1,
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _trails.clear();
    _breathingController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PsTouchpadSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.clearSignal && !oldWidget.clearSignal) _trails.clear();
    if (!widget.touchEnabled && oldWidget.touchEnabled) _trails.clear();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        _size = constraints.biggest;
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            if (widget.touchEnabled) {
              _trails.down(event.pointer, event.localPosition, _clock.elapsed);
            }
            widget.onPointerStart?.call(
              event.pointer,
              event.localPosition,
              _size,
            );
            widget.onTouchStart?.call(event.localPosition);
          },
          onPointerMove: (event) {
            if (widget.touchEnabled) {
              _trails.move(
                event.pointer,
                event.localPosition,
                _clock.elapsed,
                _size,
              );
            }
            widget.onPointerMove?.call(
              event.pointer,
              event.localPosition,
              _size,
            );
            widget.onTouchMove?.call(event.localPosition);
          },
          onPointerUp: (event) {
            if (widget.touchEnabled) _trails.up(event.pointer, _clock.elapsed);
            widget.onPointerEnd?.call(
              event.pointer,
              event.localPosition,
              _size,
            );
            widget.onTouchEnd?.call();
          },
          onPointerCancel: (event) {
            if (widget.touchEnabled) _trails.up(event.pointer, _clock.elapsed);
            widget.onPointerCancel?.call();
            widget.onTouchEnd?.call();
          },
          child: Container(
            key: widget.hitKey,
            decoration: BoxDecoration(
              color: neuInset.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white.withValues(alpha: 0.92)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x26003457),
                  offset: Offset(3, 4),
                  blurRadius: 8,
                ),
                BoxShadow(
                  color: Color(0xD9FFFFFF),
                  offset: Offset(-2, -2),
                  blurRadius: 5,
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: AnimatedBuilder(
                animation: _breathingController,
                builder: (context, _) => CustomPaint(
                  key: ValueKey(
                    widget.disconnectWarning
                        ? 'ps-touchpad-light-warning'
                        : 'ps-touchpad-light-normal',
                  ),
                  painter: _PsTouchpadDotPainter(
                    lightOpacity: _breathingController.value,
                    disconnectWarning: widget.disconnectWarning,
                    trails: _trails,
                    now: _clock.elapsed,
                    disableAnimations: disableAnimations,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PsTouchpadDotPainter extends CustomPainter {
  final double lightOpacity;
  final bool disconnectWarning;
  final PsTouchTrailModel? trails;
  final Duration now;
  final bool disableAnimations;

  const _PsTouchpadDotPainter({
    this.lightOpacity = 1,
    this.disconnectWarning = false,
    this.trails,
    this.now = Duration.zero,
    this.disableAnimations = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final dotPaint = Paint()..color = neuMuted.withValues(alpha: 0.28);
    const spacing = 8.0;
    const radius = 0.9;
    const edgePadding = 8.0;
    final rowCount = math.max(
      1,
      ((size.height - edgePadding * 2) / spacing).floor() + 1,
    );
    final fullColumnCount = math.max(
      1,
      ((size.width - edgePadding * 2) / spacing).floor() + 1,
    );
    final startY = (size.height - (rowCount - 1) * spacing) / 2;
    for (var row = 0; row < rowCount; row++) {
      final columnCount = math.max(1, fullColumnCount - (row.isOdd ? 1 : 0));
      final startX = (size.width - (columnCount - 1) * spacing) / 2;
      final y = startY + row * spacing;
      for (var column = 0; column < columnCount; column++) {
        canvas.drawCircle(
          Offset(startX + column * spacing, y),
          radius,
          dotPaint,
        );
      }
    }
    _paintTrails(canvas);
    final left = size.width * 0.12;
    final right = size.width * 0.88;
    const centerY = 2.6;
    const centerHalfThickness = 2.1;
    const endHalfThickness = 0.8;
    const endCapLength = 0.8;
    final lightPath = Path()
      ..moveTo(left + endCapLength, centerY - endHalfThickness)
      ..quadraticBezierTo(left, centerY - endHalfThickness, left, centerY)
      ..quadraticBezierTo(
        left,
        centerY + endHalfThickness,
        left + endCapLength,
        centerY + endHalfThickness,
      )
      ..quadraticBezierTo(
        size.width * 0.32,
        centerY + centerHalfThickness,
        size.width / 2,
        centerY + centerHalfThickness,
      )
      ..quadraticBezierTo(
        size.width * 0.68,
        centerY + centerHalfThickness,
        right - endCapLength,
        centerY + endHalfThickness,
      )
      ..quadraticBezierTo(right, centerY + endHalfThickness, right, centerY)
      ..quadraticBezierTo(
        right,
        centerY - endHalfThickness,
        right - endCapLength,
        centerY - endHalfThickness,
      )
      ..quadraticBezierTo(
        size.width * 0.68,
        centerY - centerHalfThickness,
        size.width / 2,
        centerY - centerHalfThickness,
      )
      ..quadraticBezierTo(
        size.width * 0.32,
        centerY - centerHalfThickness,
        left + endCapLength,
        centerY - endHalfThickness,
      )
      ..close();
    final baseColors = disconnectWarning
        ? const [Color(0xFF9B1010), Color(0xFFFF3B30), Color(0xFF9B1010)]
        : const [Color(0xFF013DAE), Color(0xFF2773EA), Color(0xFF013DAE)];
    final colors = baseColors
        .map((color) => color.withValues(alpha: lightOpacity))
        .toList(growable: false);
    canvas.drawPath(
      lightPath,
      Paint()
        ..shader = LinearGradient(
          colors: colors,
          stops: const [0, 0.5, 1],
        ).createShader(Rect.fromLTRB(left, 0, right, centerY * 2)),
    );
  }

  void _paintTrails(Canvas canvas) {
    final model = trails;
    if (model == null) return;
    const colors = [Color(0xFF65A7FF), Color(0xFF0B55C9)];
    for (var index = 0; index < model.trails.length; index++) {
      final trail = model.trails[index];
      if (disableAnimations) {
        if (trail.active && trail.current != null) {
          canvas.drawCircle(
            trail.current!,
            5,
            Paint()..color = colors[index].withValues(alpha: 0.82),
          );
        }
        continue;
      }
      if (!trail.visible(now)) continue;
      final opacity = trail.opacity(now);
      final path = Path();
      var hasPoint = false;
      for (final point in trail.points) {
        if (!hasPoint || point.startsSegment) {
          path.moveTo(point.position.dx, point.position.dy);
          hasPoint = true;
        } else {
          path.lineTo(point.position.dx, point.position.dy);
        }
      }
      final glow = Paint()
        ..color = colors[index].withValues(alpha: 0.2 * opacity)
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final line = Paint()
        ..color = colors[index].withValues(alpha: 0.82 * opacity)
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      canvas.drawPath(path, glow);
      canvas.drawPath(path, line);
      if (trail.active && trail.current != null) {
        canvas.drawCircle(
          trail.current!,
          5,
          Paint()..color = colors[index].withValues(alpha: 0.9),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PsTouchpadDotPainter oldDelegate) =>
      oldDelegate.lightOpacity != lightOpacity ||
      oldDelegate.disconnectWarning != disconnectWarning ||
      oldDelegate.now != now ||
      oldDelegate.disableAnimations != disableAnimations ||
      oldDelegate.trails != trails;
}

/// TouchpadBtn (DualShock 4): NEU_UP (突起 raised) rect
/// StickPressBtn: small button for LS/RS click, at bottom corners
class StickPressBtn extends StatefulWidget {
  final String label;
  final GamepadControlFamily family;
  final double width;
  final double height;
  final ValueChanged<bool> onPressed;
  final bool? nativeActive;
  const StickPressBtn({
    super.key,
    required this.label,
    required this.family,
    required this.onPressed,
    this.nativeActive,
    this.width = 40,
    this.height = 24,
  });
  @override
  State<StickPressBtn> createState() => _StickPressBtnState();
}

/// Shared renderer for a custom-layout element. Keeping this adapter beside
/// the runtime controls makes the editor use the exact same visual widgets.
class GamepadLayoutControl extends StatelessWidget {
  final LayoutElement element;
  final Size size;
  final GamepadControlFamily family;
  final GlobalKey hitKey;
  final bool linearTriggers;
  final int? nativeButtons;
  final void Function(int bit, bool pressed) onButton;
  final void Function(double x, double y) onLeftStickChanged;
  final void Function(double x, double y) onRightStickChanged;
  final ValueChanged<double> onLeftTriggerChanged;
  final ValueChanged<double> onRightTriggerChanged;
  final VoidCallback onGuideDown;
  final VoidCallback onGuideUp;
  final VoidCallback onGuideLongPress;

  const GamepadLayoutControl({
    super.key,
    required this.element,
    required this.size,
    required this.family,
    required this.hitKey,
    this.linearTriggers = false,
    this.nativeButtons,
    required this.onButton,
    required this.onLeftStickChanged,
    required this.onRightStickChanged,
    required this.onLeftTriggerChanged,
    required this.onRightTriggerChanged,
    required this.onGuideDown,
    required this.onGuideUp,
    required this.onGuideLongPress,
  });

  static const int _bitA = 0;
  static const int _bitB = 1;
  static const int _bitX = 2;
  static const int _bitY = 3;
  static const int _bitLS = 10;
  static const int _bitRS = 11;
  static const int _bitBack = 12;
  static const int _bitMenu = 13;
  static const int _bitGuide = 14;

  bool? _nativeActive(int bit) {
    final buttons = nativeButtons;
    if (buttons == null) return null;
    return (buttons & (1 << bit)) != 0;
  }

  @override
  Widget build(BuildContext context) {
    final id = element.controlId;
    switch (id) {
      case 'left_stick':
      case 'right_stick':
        final left = id == 'left_stick';
        return _JoystickWidget(
          hitKey: hitKey,
          size: size.shortestSide,
          label: '',
          onChanged: left ? onLeftStickChanged : onRightStickChanged,
          onStickPress: (value) => onButton(left ? _bitLS : _bitRS, value),
        );
      case 'dpad':
        return DPadWidget(
          hitKey: hitKey,
          size: family == GamepadControlFamily.ds4
              ? size.shortestSide / 1.15
              : size.shortestSide,
          onButton: onButton,
          family: family,
          // The family-specific D-pad artwork already defines its complete
          // silhouette. Do not add the legacy center puck in custom layouts.
          showCenter: false,
          nativeButtons: nativeButtons,
        );
      case 'lt':
      case 'rt':
        final left = id == 'lt';
        return TriggerBar(
          key: hitKey,
          label: LayoutElement.labelFor(
            id,
            family == GamepadControlFamily.xbox
                ? GamepadFamily.xbox
                : GamepadFamily.ds4,
          ),
          align: left ? 'left' : 'right',
          family: family,
          linear: linearTriggers,
          height: size.height,
          onChanged: left ? onLeftTriggerChanged : onRightTriggerChanged,
        );
      case 'lb':
      case 'rb':
        final left = id == 'lb';
        final bit = left ? 8 : 9;
        return ShoulderBtn(
          key: hitKey,
          label: LayoutElement.labelFor(
            id,
            family == GamepadControlFamily.xbox
                ? GamepadFamily.xbox
                : GamepadFamily.ds4,
          ),
          family: family,
          width: size.width,
          height: size.height,
          onChanged: (value) => onButton(bit, value),
          nativeActive: _nativeActive(bit),
        );
      case 'ls':
      case 'rs':
        final left = id == 'ls';
        return StickPressBtn(
          key: hitKey,
          label: LayoutElement.labelFor(
            id,
            family == GamepadControlFamily.xbox
                ? GamepadFamily.xbox
                : GamepadFamily.ds4,
          ),
          family: family,
          width: size.width,
          height: size.height,
          onPressed: (value) => onButton(left ? _bitLS : _bitRS, value),
          nativeActive: _nativeActive(left ? _bitLS : _bitRS),
        );
      case 'view':
      case 'create':
        return CenterBtn(
          key: hitKey,
          label: LayoutElement.labelFor(
            id,
            family == GamepadControlFamily.xbox
                ? GamepadFamily.xbox
                : GamepadFamily.ds4,
          ),
          family: id == 'view'
              ? GamepadControlFamily.xbox
              : GamepadControlFamily.ds4,
          size: size.shortestSide,
          iconWidgetBuilder: (active) => _svgIcon(
            id == 'view'
                ? 'assets/icons/Xbox VIEW_new.svg'
                : 'assets/icons/DS4 CREATE_new.svg',
            active ? Colors.white : neuMuted,
            size.shortestSide * 0.55,
          ),
          onChanged: (value) => onButton(_bitBack, value),
          nativeActive: _nativeActive(_bitBack),
        );
      case 'menu':
        return CenterBtn(
          key: hitKey,
          label: 'MENU',
          family: family,
          size: size.shortestSide,
          iconWidgetBuilder: (active) => _svgIcon(
            'assets/icons/Xbox and DS4 MENU.svg',
            active ? Colors.white : neuMuted,
            size.shortestSide * 0.55,
          ),
          onChanged: (value) => onButton(_bitMenu, value),
          nativeActive: _nativeActive(_bitMenu),
        );
      case 'custom':
        return HomeBtn(
          key: hitKey,
          size: size.shortestSide,
          icon: 'Custom',
          family: family,
          nativeActive: _nativeActive(_bitGuide),
          iconWidget: _svgIcon(
            'assets/icons/Custom.svg',
            const Color(0xFF1B8EF2),
            size.shortestSide * 0.7,
          ),
          onDown: onGuideDown,
          onUp: onGuideUp,
          onLongPress: onGuideLongPress,
        );
      case 'face_a':
      case 'face_b':
      case 'face_x':
      case 'face_y':
      case 'face_cross':
      case 'face_circle':
      case 'face_square':
      case 'face_triangle':
        final spec = _faceSpec(id);
        return FaceBtn(
          key: hitKey,
          label: spec.$2,
          color: spec.$3,
          family:
              id.startsWith('face_') &&
                  !id.contains('cross') &&
                  !id.contains('circle') &&
                  !id.contains('square') &&
                  !id.contains('triangle')
              ? GamepadControlFamily.xbox
              : GamepadControlFamily.ds4,
          size: size.shortestSide,
          onChanged: (value) => onButton(spec.$1, value),
          nativeActive: _nativeActive(spec.$1),
        );
      default:
        return const SizedBox.shrink();
    }
  }

  static (int, String, Color) _faceSpec(String id) {
    return switch (id) {
      'face_a' => (_bitA, 'A', const Color(0xFF43A047)),
      'face_b' => (_bitB, 'B', const Color(0xFFE53935)),
      'face_x' => (_bitX, 'X', const Color(0xFF1B8EF2)),
      'face_y' => (_bitY, 'Y', neuWarm),
      'face_cross' => (_bitA, '✕', const Color(0xFF6EA8DE)),
      'face_circle' => (_bitB, '○', const Color(0xFFE06060)),
      'face_square' => (_bitX, '□', const Color(0xFFC46BC4)),
      _ => (_bitY, '△', const Color(0xFF5CC49A)),
    };
  }
}

class _StickPressBtnState extends State<StickPressBtn> {
  bool _active = false;
  @override
  Widget build(BuildContext context) {
    final isXbox = widget.family == GamepadControlFamily.xbox;
    final activeColor = isXbox ? neuAc : neuInk;
    final active = widget.nativeActive ?? _active;
    return GestureDetector(
      onTapDown: (_) {
        setState(() => _active = true);
        widget.onPressed(true);
      },
      onTapUp: (_) {
        setState(() => _active = false);
        widget.onPressed(false);
      },
      onTapCancel: () {
        setState(() => _active = false);
        widget.onPressed(false);
      },
      child: AnimatedContainer(
        duration: GamepadVisuals.pressDuration,
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: active
              ? activeColor
              : (isXbox ? neuBg : const Color(0xFFF8FBFE)),
          borderRadius: BorderRadius.circular(isXbox ? 6 : 12),
          border: Border.all(color: active ? activeColor : Colors.white),
          boxShadow: active
              ? GamepadVisuals.pressed(activeColor)
              : GamepadVisuals.compactRaised,
        ),
        child: Center(
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w800,
              color: active ? Colors.white : neuMuted,
            ),
          ),
        ),
      ),
    );
  }
}
