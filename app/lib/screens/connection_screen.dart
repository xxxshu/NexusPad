import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../l10n/app_localizations.dart';
import '../services/connection_recovery.dart';
import '../services/display_refresh_service.dart';
import '../services/ws_service.dart';
import '../transport/ble_channel.dart';
import '../transport/ble_scan_identity.dart';
import '../transport/usb_channel.dart';
import 'auth_screen.dart';
import 'home_screen.dart';

/// 连接服务端页（竖屏）—— 新的入口页面
/// 底部滑块切换：局域网连接 / USB连接 / 蓝牙连接
class ConnectionScreen extends StatefulWidget {
  /// An optional service injection keeps the page testable while preserving
  /// the existing page-owned service for normal app entry.
  final WsService? wsService;

  const ConnectionScreen({super.key, this.wsService});

  @override
  State<ConnectionScreen> createState() => _ConnectionScreenState();
}

class _ConnectionScreenState extends State<ConnectionScreen>
    with WidgetsBindingObserver {
  int _tabIndex = 0; // 0=局域网, 1=USB, 2=蓝牙
  late final WsService _wsService;
  bool _connecting = false;
  String? _error;
  bool _handled = false;
  bool _navigating = false;
  final bool _cameraFailed = false;
  final MobileScannerController _cameraController = MobileScannerController(
    autoStart: false,
  );
  bool _cameraRunning = false;
  bool _appIsActive = true;
  Future<void>? _cameraTransition;
  bool _cameraSyncPending = false;

  // USB 相关状态
  final UsbChannel _usbChannel = UsbChannel();
  bool _usbConnecting = false;
  Map<String, dynamic>? _usbAccessory;
  Timer? _usbAccessoryPollTimer;
  bool _usbSyncInFlight = false;
  bool _usbAutoConnectInFlight = false;
  DateTime _usbRetryAfter = DateTime.fromMillisecondsSinceEpoch(0);

  /// 上一轮 USB 会话是否曾建立（用于问题 5 的「需重新插拔」闸门）。
  bool _wasUsbConnected = false;
  bool _usbNeedsFreshAttach = false;

  /// 用户显式选择 WiFi/BLE 后的 USB 自动行为抑制（防止轮询强制切回 USB 标签）。
  bool _usbAutoSuppressed = false;

  // BLE 相关状态
  final BleChannel _bleChannel = BleChannel();
  bool _bleScanning = false;
  bool _bleConnecting = false;
  String? _bleError;
  List<BleLogicalDevice<BluetoothDevice>> _bleDevices = [];

  @override
  void initState() {
    super.initState();
    _wsService = widget.wsService ?? WsService();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    WidgetsBinding.instance.addObserver(this);
    _wsService.addListener(_onWsChange);
    ConnectionRecovery.showDisconnectedNotice = _showDisconnectedNotice;
    _syncUsbConnection();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_syncCameraState());
    });
    _usbAccessoryPollTimer = Timer.periodic(const Duration(milliseconds: 500), (
      _,
    ) {
      _syncUsbConnection();
    });
  }

  @override
  void dispose() {
    _wsService.removeListener(_onWsChange);
    if (identical(
      ConnectionRecovery.showDisconnectedNotice,
      _showDisconnectedNotice,
    )) {
      ConnectionRecovery.showDisconnectedNotice = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    _usbAccessoryPollTimer?.cancel();
    _usbChannel.dispose();
    _bleChannel.dispose();
    _cameraController.dispose();
    if (!_navigating && widget.wsService == null) _wsService.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _wsService.setAppBackgrounded(true);
    } else if (state == AppLifecycleState.resumed) {
      _wsService.setAppBackgrounded(false);
    }
    if (state == AppLifecycleState.detached &&
        _wsService.state != ConnState.disconnected) {
      // detached 是 Flutter 能观察到的宿主彻底脱离边界；paused/hidden
      // 只是暂时退到后台，必须保留 WiFi/USB/BLE 会话与自动重连状态。
      _wsService.disconnect();
    }
    _appIsActive = state == AppLifecycleState.resumed;
    if (_appIsActive) unawaited(_syncUsbConnection());
    unawaited(_syncCameraState());
  }

  void _onWsChange() {
    if (!mounted) return;
    switch (_wsService.state) {
      case ConnState.connected:
        _wasUsbConnected = _wsService.isConnectedVia(TransportKind.usb);
        setState(() {
          _connecting = false;
          _usbConnecting = false;
          _error = null;
        });
        if (_wsService.isConnectedVia(TransportKind.usb) && !_navigating) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                !_navigating &&
                _wsService.isConnectedVia(TransportKind.usb)) {
              _openHome();
            }
          });
        }
        break;
      case ConnState.disconnected:
        // 「已断开连接」提示与导航复位由统一被动断连入口
        // （WsService -> ConnectionRecovery）负责；这里只复位本地 UI 状态。
        if (_wasUsbConnected) {
          // USB 会话结束：同一插拔上不再自动重连（问题 5）
          _usbNeedsFreshAttach = true;
        }
        _wasUsbConnected = false;
        _usbRetryAfter = DateTime.now().add(const Duration(milliseconds: 300));
        setState(() {
          _connecting = false;
          _usbConnecting = false;
          _error = null;
          _usbAccessory = null;
          _handled = false;
        });
        break;
      case ConnState.waitingAuth:
        // 连接成功，进入认证页
        if (mounted) setState(() => _navigating = true);
        unawaited(_syncCameraState());
        Navigator.of(context)
            .push(
              MaterialPageRoute(
                builder: (_) => AuthScreen(wsService: _wsService),
              ),
            )
            .then((_) {
              // AuthScreen pop 回来（用户取消认证）
              if (mounted) {
                _navigating = false;
                _handled = false;
                unawaited(_syncCameraState());
              }
            });
        break;
      case ConnState.error:
        final strings = AppLocalizations.of(context);
        setState(() {
          _connecting = false;
          _error = strings.errorText(_wsService.errorMessage);
          _handled = false;
        });
        break;
      default:
        break;
    }
  }

  bool get _hasActiveConnection => _wsService.isConnected;
  bool get _hasLanConnection => _wsService.isConnectedVia(TransportKind.wifi);
  bool get _hasUsbConnection => _wsService.isConnectedVia(TransportKind.usb);
  bool get _hasBleConnection => _wsService.isConnectedVia(TransportKind.ble);
  bool get _hasPendingUsbConnection =>
      _wsService.activeTransport == TransportKind.usb &&
      _wsService.state == ConnState.connecting;

  TransportKind get _currentTabTransport {
    switch (_tabIndex) {
      case 1:
        return TransportKind.usb;
      case 2:
        return TransportKind.ble;
      default:
        return TransportKind.wifi;
    }
  }

  bool get _hasConnectionForCurrentTab =>
      _wsService.isConnectedVia(_currentTabTransport);

  void _openHome() {
    if (!_hasConnectionForCurrentTab) return;
    if (mounted) setState(() => _navigating = true);
    unawaited(_syncCameraState());
    Navigator.of(context)
        .push(
          MaterialPageRoute(builder: (_) => HomeScreen(wsService: _wsService)),
        )
        .then((_) {
          if (mounted) {
            _navigating = false;
            setState(() {});
            unawaited(_syncCameraState());
          }
        });
  }

  bool get _shouldCameraRun =>
      mounted &&
      _appIsActive &&
      !_navigating &&
      _tabIndex == 0 &&
      !_hasLanConnection;

  Future<void> _syncCameraState() async {
    _cameraSyncPending = true;
    final existing = _cameraTransition;
    if (existing != null) return existing;

    final transition = _drainCameraState();
    _cameraTransition = transition;
    transition.whenComplete(() {
      if (identical(_cameraTransition, transition)) {
        _cameraTransition = null;
      }
      if (_cameraSyncPending && mounted) {
        unawaited(_syncCameraState());
      }
    });
    return transition;
  }

  Future<void> _drainCameraState() async {
    while (_cameraSyncPending) {
      _cameraSyncPending = false;
      final shouldRun = _shouldCameraRun;
      if (shouldRun == _cameraRunning) continue;
      try {
        if (shouldRun) {
          await _cameraController.start();
          _cameraRunning = true;
        } else {
          await _cameraController.stop();
          _cameraRunning = false;
          await DisplayRefreshService.requestHighestRefreshRate();
        }
      } catch (_) {
        _cameraRunning = false;
      }
    }
  }

  void _selectTab(int index) {
    if (_tabIndex == index) return;
    // 用户显式选择 WiFi(0)/BLE(2) 后，USB 轮询不得再强制切回 USB 标签
    // 或触发自动连接；点回 USB 标签(1)即恢复 USB 自动行为。
    _usbAutoSuppressed = index != 1;
    setState(() => _tabIndex = index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_syncCameraState());
    });
    unawaited(DisplayRefreshService.requestHighestRefreshRate());
  }

  Future<void> _syncUsbConnection() async {
    // Android may suspend MethodChannel/USB callbacks while the app is in the
    // background. Never interpret a transient probe failure as a physical
    // detach; resume polling when the app becomes active again.
    if (!_appIsActive || !mounted) return;
    if (_usbSyncInFlight) return;
    _usbSyncInFlight = true;
    try {
      final ownsUsbSession =
          _wsService.activeTransport == TransportKind.usb &&
          _wsService.state != ConnState.disconnected;

      if (ownsUsbSession) {
        // The connection page stays mounted below HomeScreen. Do not enumerate
        // accessoryList while an AOA stream is open: some vendor builds return
        // transient empty lists and that must never tear down a live session.
        final streamOpen = await _usbChannel.isNativeConnected();
        if (!mounted || !_appIsActive) return;
        if (streamOpen) return;
        _wsService.disconnect();
        return;
      }

      final accessory = await _usbChannel.getAccessory();
      if (!mounted || !_appIsActive) return;
      if (accessory == null) {
        // 配件消失（拔线/重插拔中间态）：清除「需重新插拔」闸门，
        // 下一次物理连接视为新连接事件，允许建立新会话（问题 5）；
        // 同时恢复 USB 自动行为（新插拔 = 新的物理意图）。
        if (_usbAccessory != null) {
          _usbNeedsFreshAttach = false;
          _usbAutoSuppressed = false;
          setState(() {
            _usbAccessory = null;
            _usbConnecting = false;
          });
        }
        return;
      }
      if (_wsService.isConnected && !_hasUsbConnection) return;
      final currentSerial = _usbAccessory?['serial']?.toString();
      final nextSerial = accessory['serial']?.toString();
      if (_tabIndex == 1 &&
          _usbAccessory != null &&
          currentSerial == nextSerial) {
        if (!_hasActiveConnection &&
            !_usbAutoConnectInFlight &&
            DateTime.now().isAfter(_usbRetryAfter)) {
          _startAutomaticUsbConnection();
        }
        return;
      }
      setState(() {
        if (_usbAutoSuppressed) {
          // 用户已显式选择 WiFi/BLE：只更新配件状态，不强制切回 USB 标签。
          _usbAccessory = accessory;
        } else {
          _tabIndex = 1;
          _usbAccessory = accessory;
        }
      });
      unawaited(_syncCameraState());
      if (_usbAutoSuppressed) return;
      if (!_hasActiveConnection &&
          !_usbAutoConnectInFlight &&
          DateTime.now().isAfter(_usbRetryAfter)) {
        _startAutomaticUsbConnection();
      }
    } finally {
      _usbSyncInFlight = false;
    }
  }

  Future<void> _startAutomaticUsbConnection() async {
    if (_usbAutoConnectInFlight ||
        _hasActiveConnection ||
        _hasPendingUsbConnection) {
      return;
    }
    // 会话结束后的同一物理连接不得自动重建（问题 5）：
    // 只有观察到拔线（_usbNeedsFreshAttach 被清除）后的新连接才自动开始。
    if (_usbNeedsFreshAttach) return;
    _usbAutoConnectInFlight = true;
    if (mounted) {
      setState(() {
        _usbConnecting = true;
      });
    }

    try {
      if (!await _usbChannel.connectUsb()) {
        throw StateError(AppLocalizations.of(context).usbOpenFailed);
      }
      if (!_wsService.connectTransport(
        _usbChannel,
        TransportKind.usb,
        waitForServerAck: true,
      )) {
        throw StateError(
          AppLocalizations.of(
                context,
              ).errorText(_wsService.errorMessage).isNotEmpty
              ? AppLocalizations.of(context).errorText(_wsService.errorMessage)
              : AppLocalizations.of(context).usbTransportRejected,
        );
      }
      // 等待桌面确认（ctrl_ok）。桌面未启动、已 STOP 或连接建立竞态时，
      // 6 秒超时复位，避免手机永远停留在「等待桌面确认」（问题 3/4）。
      // 成功后仍由 _onWsChange 的 connected 分支自动导航首页；超时复位后
      // 500ms 轮询会在桌面就绪时重新尝试。
      await _wsService.waitForTransportReady();
    } catch (_) {
      if (_wsService.activeTransport == TransportKind.usb &&
          !_wsService.isConnected) {
        _wsService.disconnect();
      } else {
        _usbChannel.disconnect();
      }
      _usbRetryAfter = DateTime.now().add(const Duration(seconds: 1));
    } finally {
      _usbAutoConnectInFlight = false;
      if (mounted && !_hasUsbConnection && !_hasPendingUsbConnection) {
        setState(() => _usbConnecting = false);
      }
    }
  }

  void _showDisconnectedNotice() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).disconnectedNotice),
          ),
        );
    });
  }

  void _onDetect(BarcodeCapture capture) {
    if (_hasLanConnection) {
      _openHome();
      return;
    }
    if (_hasActiveConnection) {
      setState(() {
        _error = AppLocalizations.of(context).otherConnectionActive.replaceAll(
          '{mode}',
          AppLocalizations.of(context).lanMode,
        );
      });
      return;
    }
    if (_handled) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      final parsed = _parseUrl(raw);
      if (parsed == null) continue;
      _handled = true;
      setState(() {
        _connecting = true;
        _error = null;
      });
      _wsService.connect(parsed.$1, parsed.$2);
      break;
    }
  }

  (String, int)? _parseUrl(String text) {
    try {
      final uri = Uri.parse(text);
      if (uri.host.isNotEmpty && uri.port > 0) return (uri.host, uri.port);
    } catch (_) {}
    final parts = text.split(':');
    if (parts.length == 2) {
      final port = int.tryParse(parts[1]);
      if (port != null && port > 0 && port < 65536) return (parts[0], port);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: const Color(0xFFeef4fd),
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 48),
            // Logo
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF003472).withValues(alpha: 0.2),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.asset('assets/icon.png', width: 64, height: 64),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              'NexusPad',
              style: TextStyle(
                color: Color(0xFF003472),
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              strings.connectDesktop,
              style: const TextStyle(color: Color(0xFF6e8aa8), fontSize: 13),
            ),
            const SizedBox(height: 32),
            // 连接方式滑块
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: _buildTabBar(),
            ),
            const SizedBox(height: 20),
            // 连接内容区
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: IndexedStack(
                  index: _tabIndex,
                  children: [
                    SingleChildScrollView(
                      physics: const ClampingScrollPhysics(),
                      child: _buildLanTab(),
                    ),
                    _buildUsbTab(),
                    _buildBleTab(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─── 顶部滑块（支持点击 + 拖拽）────────────────────────────────
  Widget _buildTabBar() {
    final strings = AppLocalizations.of(context);
    final labels = [strings.lan, 'USB', strings.bluetooth];
    const icons = [Icons.wifi, Icons.usb, Icons.bluetooth];
    return LayoutBuilder(
      builder: (context, constraints) {
        final tabW = constraints.maxWidth / 3;
        return GestureDetector(
          onHorizontalDragEnd: (d) {
            final v = d.primaryVelocity ?? 0;
            if (v < -200 && _tabIndex > 0) _selectTab(_tabIndex - 1);
            if (v > 200 && _tabIndex < 2) _selectTab(_tabIndex + 1);
          },
          child: Container(
            height: 42,
            decoration: BoxDecoration(
              color: const Color(0xFFdde8f4),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Stack(
              children: [
                // 滑动的白色药丸
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeInOut,
                  left: _tabIndex * tabW + 2,
                  top: 2,
                  width: tabW - 4,
                  height: 38,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(
                            0xFF1446a0,
                          ).withValues(alpha: 0.08),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
                // 三个可点击区域 + 文字（垂直居中）
                Row(
                  children: List.generate(3, (i) {
                    final selected = _tabIndex == i;
                    return Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _selectTab(i),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                icons[i],
                                size: 15,
                                color: selected
                                    ? const Color(0xFF2395f3)
                                    : const Color(0xFF8ea8c8),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                labels[i],
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: selected
                                      ? const Color(0xFF1a2e4a)
                                      : const Color(0xFF8ea8c8),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ─── 局域网连接 Tab ──────────────────────────────────────────
  Widget _buildLanTab() {
    final strings = AppLocalizations.of(context);
    if (_hasLanConnection) {
      return Column(
        children: [
          _buildConnectedPanel(Icons.wifi),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: ElevatedButton.icon(
              onPressed: _openHome,
              icon: const Icon(Icons.arrow_forward, size: 18),
              label: Text(strings.continueLabel),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2395f3),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
      );
    }

    return Column(
      children: [
        // QR 扫码区 — 外层圆角正方矩形
        AspectRatio(
          aspectRatio: 1,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: _cameraFailed
                ? _buildCameraError()
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_shouldCameraRun)
                        MobileScanner(
                          controller: _cameraController,
                          onDetect: _onDetect,
                        )
                      else
                        const ColoredBox(color: Color(0xFFdde8f4)),
                      // 蓝色扫码框 — 正方形
                      Center(
                        child: Container(
                          width: 220,
                          height: 220,
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: const Color(0x882395f3),
                              width: 2.5,
                            ),
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                      if (_connecting)
                        Container(
                          color: Colors.black45,
                          child: const Center(
                            child: CircularProgressIndicator(
                              color: Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
        if (_error?.isNotEmpty == true) ...[
          const SizedBox(height: 10),
          Text(
            _error!,
            style: const TextStyle(color: Color(0xFFe53935), fontSize: 12),
          ),
        ],
        const SizedBox(height: 14),
        // 手动输入
        SizedBox(
          width: double.infinity,
          height: 44,
          child: OutlinedButton.icon(
            onPressed: _showManualEntry,
            icon: const Icon(Icons.keyboard, size: 18),
            label: Text(strings.manualIp),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFF2395f3),
              side: const BorderSide(color: Color(0xFFc4d9f0)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
      ],
    );
  }

  Widget _buildConnectedPanel(IconData icon) {
    final strings = AppLocalizations.of(context);
    return AspectRatio(
      aspectRatio: 1,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFFdde8f4),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: const Color(0xFF34a853).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, size: 32, color: const Color(0xFF34a853)),
              ),
              const SizedBox(height: 14),
              Text(
                strings.connectedServer,
                style: const TextStyle(
                  color: Color(0xFF1a2e4a),
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                strings.canContinue,
                style: const TextStyle(color: Color(0xFF4a7c59), fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCameraError() {
    final strings = AppLocalizations.of(context);
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFdde8f4),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.camera_alt_outlined,
              size: 48,
              color: Color(0xFF8ea8c8),
            ),
            const SizedBox(height: 12),
            Text(
              strings.cameraUnavailable,
              style: const TextStyle(
                color: Color(0xFF6e8aa8),
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              strings.cameraPermission,
              style: const TextStyle(color: Color(0xFF8ea8c8), fontSize: 12),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: _showManualEntry,
              icon: const Icon(Icons.keyboard, size: 18),
              label: Text(strings.manualIp),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2395f3),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─── USB 连接 Tab ──────────────────────────────────────────
  Widget _buildUsbTab() {
    final strings = AppLocalizations.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final minimumPanelHeight = constraints.maxHeight > 20
            ? constraints.maxHeight - 20
            : 0.0;
        return SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 20),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minimumPanelHeight),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
              decoration: BoxDecoration(
                color: const Color(0xFFdde8f4),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.usb, size: 26, color: Color(0xFF2395f3)),
                      SizedBox(width: 10),
                      Text(
                        strings.usbSteps,
                        style: const TextStyle(
                          color: Color(0xFF1a2e4a),
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  _buildUsbStep(1, strings.usbStep1),
                  _buildUsbStep(2, strings.usbStep2),
                  _buildUsbStep(3, strings.usbStep3),
                  _buildUsbStep(4, strings.usbStep4),
                  _buildUsbStep(5, strings.usbStep5),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      if (_usbConnecting)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2.2),
                        )
                      else
                        Icon(
                          _usbAccessory == null
                              ? Icons.info_outline
                              : Icons.usb,
                          size: 17,
                          color: _usbAccessory == null
                              ? const Color(0xFF8ea8c8)
                              : const Color(0xFF34a853),
                        ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _usbConnecting
                              ? strings.waitingDesktopConfirm
                              : _usbAccessory == null
                              ? strings.waitingDesktopStart
                              : strings.usbReady,
                          style: const TextStyle(
                            color: Color(0xFF6e8aa8),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildUsbStep(int number, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              '$number',
              style: const TextStyle(
                color: Color(0xFF2395f3),
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                text,
                style: const TextStyle(
                  color: Color(0xFF36516f),
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── 蓝牙连接 Tab ──────────────────────────────────────────
  Widget _buildBleTab() {
    final strings = AppLocalizations.of(context);
    if (_hasBleConnection) {
      return Column(
        children: [
          _buildConnectedPanel(Icons.bluetooth),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: ElevatedButton.icon(
              onPressed: _openHome,
              icon: const Icon(Icons.arrow_forward, size: 18),
              label: Text(strings.continueLabel),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2395f3),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
      );
    }

    return Column(
      children: [
        // BLE 设备列表区（与摄像头区相同大小）
        AspectRatio(
          aspectRatio: 1,
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFFdde8f4),
              borderRadius: BorderRadius.circular(16),
            ),
            child: _bleScanning
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 48,
                          height: 48,
                          child: CircularProgressIndicator(
                            color: Color(0xFF2395f3),
                            strokeWidth: 3,
                          ),
                        ),
                        SizedBox(height: 16),
                        Text(
                          strings.scanningDevices,
                          style: const TextStyle(
                            color: Color(0xFF6e8aa8),
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  )
                : _bleDevices.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: const Color(0xFFdde8f4),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: const Icon(
                            Icons.bluetooth_searching,
                            size: 32,
                            color: Color(0xFF8ea8c8),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          strings.scanButtonHint,
                          style: const TextStyle(
                            color: Color(0xFF6e8aa8),
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          strings.ensureBluetooth,
                          style: const TextStyle(
                            color: Color(0xFF8ea8c8),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: _bleDevices.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) {
                      final device = _bleDevices[i];
                      return Material(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: _bleConnecting
                              ? null
                              : () => _connectBle(device),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: const Color(
                                      0xFF2395f3,
                                    ).withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: const Icon(
                                    Icons.bluetooth,
                                    size: 20,
                                    color: Color(0xFF2395f3),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        device.displayName,
                                        style: const TextStyle(
                                          color: Color(0xFF1a2e4a),
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        'RSSI: ${device.rssi} dBm',
                                        style: const TextStyle(
                                          color: Color(0xFF8ea8c8),
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const Icon(
                                  Icons.chevron_right,
                                  color: Color(0xFFc4d9f0),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
        if (_bleError?.isNotEmpty == true) ...[
          const SizedBox(height: 10),
          Text(
            _bleError!,
            style: const TextStyle(color: Color(0xFFe53935), fontSize: 12),
          ),
        ],
        const SizedBox(height: 14),
        // 扫描/连接按钮
        SizedBox(
          width: double.infinity,
          height: 44,
          child: ElevatedButton.icon(
            onPressed: (_bleScanning || _bleConnecting) ? null : _startBleScan,
            icon: Icon(
              _bleConnecting
                  ? Icons.bluetooth_connected
                  : Icons.bluetooth_searching,
              size: 18,
            ),
            label: Text(
              _bleConnecting
                  ? strings.connecting
                  : _bleScanning
                  ? strings.scanning
                  : strings.scanBluetooth,
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2395f3),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
      ],
    );
  }

  Future<void> _startBleScan() async {
    if (_hasBleConnection) {
      _openHome();
      return;
    }
    if (_hasActiveConnection) {
      final strings = AppLocalizations.of(context);
      setState(() {
        _bleError = strings.otherConnectionActive.replaceAll(
          '{mode}',
          strings.bleMode,
        );
      });
      return;
    }

    // 检查蓝牙权限
    final available = await BleChannel.isAvailable();
    if (!available) {
      setState(
        () => _bleError = AppLocalizations.of(context).bluetoothDisabled,
      );
      return;
    }

    setState(() {
      _bleScanning = true;
      _bleError = null;
      _bleDevices = [];
    });

    try {
      final devices = await _bleChannel.scan(
        timeout: const Duration(seconds: 6),
      );
      if (mounted) {
        setState(() {
          _bleScanning = false;
          _bleDevices = devices;
          if (devices.isEmpty) {
            _bleError = AppLocalizations.of(context).noNexusPadDevice;
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _bleScanning = false;
          _bleError = AppLocalizations.of(context).scanFailed.replaceAll(
            '{error}',
            AppLocalizations.of(context).errorText(e.toString()),
          );
        });
      }
    }
  }

  Future<void> _connectBle(BleLogicalDevice<BluetoothDevice> device) async {
    if (_hasBleConnection) {
      _openHome();
      return;
    }
    if (_hasActiveConnection) {
      final strings = AppLocalizations.of(context);
      setState(() {
        _bleError = strings.otherConnectionActive.replaceAll(
          '{mode}',
          strings.bleMode,
        );
      });
      return;
    }

    setState(() {
      _bleConnecting = true;
      _bleError = null;
    });

    try {
      await _bleChannel.connectLogicalDevice(device);

      // GATT is only the physical link. Wait for the desktop application to
      // confirm the nonce before exposing HomeScreen and enabling input.
      final accepted = _wsService.connectTransport(
        _bleChannel,
        TransportKind.ble,
        waitForServerAck: true,
      );
      if (!accepted) {
        setState(() {
          _bleConnecting = false;
          _bleError = AppLocalizations.of(
            context,
          ).errorText(_wsService.errorMessage);
        });
        return;
      }
      await _wsService.waitForTransportReady();

      if (mounted) {
        setState(() {
          _bleConnecting = false;
        });
        _openHome();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _bleConnecting = false;
          _bleError = AppLocalizations.of(context).bleConnectFailed.replaceAll(
            '{error}',
            AppLocalizations.of(context).errorText(e.toString()),
          );
        });
      }
    }
  }

  // ─── 手动输入 ────────────────────────────────────────────────
  void _showManualEntry() {
    final strings = AppLocalizations.of(context);
    if (_hasLanConnection) {
      _openHome();
      return;
    }
    if (_hasActiveConnection) {
      setState(() {
        _error = strings.otherConnectionActive.replaceAll(
          '{mode}',
          strings.lanMode,
        );
      });
      return;
    }
    final ipCtrl = TextEditingController();
    final portCtrl = TextEditingController(text: '8765');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.manualConnect),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ipCtrl,
              decoration: InputDecoration(
                labelText: strings.ipAddress,
                hintText: '192.168.1.100',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: portCtrl,
              decoration: InputDecoration(
                labelText: strings.port,
                hintText: '8765',
              ),
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(strings.cancel),
          ),
          ElevatedButton(
            onPressed: () {
              final port = int.tryParse(portCtrl.text) ?? 8765;
              Navigator.pop(ctx);
              setState(() {
                _connecting = true;
                _error = null;
                _handled = true;
              });
              _wsService.connect(ipCtrl.text.trim(), port);
            },
            child: Text(strings.connect),
          ),
        ],
      ),
    );
  }
}
