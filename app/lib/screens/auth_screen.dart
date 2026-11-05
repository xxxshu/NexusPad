import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../services/ws_service.dart';
import 'home_screen.dart';

/// PIN 认证页
class AuthScreen extends StatefulWidget {
  final WsService wsService;

  const AuthScreen({super.key, required this.wsService});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final TextEditingController _pinController = TextEditingController();
  final FocusNode _pinFocus = FocusNode();
  String? _error;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    widget.wsService.addListener(_onWsChange);
    // 自动聚焦
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pinFocus.requestFocus();
    });
  }

  void _onWsChange() {
    if (!mounted) return;
    final ws = widget.wsService;

    switch (ws.state) {
      case ConnState.connected:
        Navigator.of(context).pushReplacement(
          PageRouteBuilder(
            pageBuilder: (_, a, b) => HomeScreen(wsService: ws),
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
          ),
        );
        break;
      case ConnState.waitingApproval:
        setState(() {
          _error = null;
          _submitting = false;
        });
        break;
      case ConnState.waitingAuth:
        final strings = AppLocalizations.of(context);
        setState(() {
          _error = strings.errorText(ws.errorMessage); // auth_fail 消息
          _submitting = false;
        });
        if (_error?.isNotEmpty == true) {
          _pinController.clear();
          _pinFocus.requestFocus();
        }
        break;
      case ConnState.error:
        final strings = AppLocalizations.of(context);
        setState(() {
          _error = strings.errorText(ws.errorMessage);
          _submitting = false;
        });
        break;
      default:
        break;
    }

    // 审批请求
    if (ws.approvalIp != null && mounted) {
      _showApprovalDialog(ws.approvalIp!);
    }
  }

  void _submitPin() {
    final pin = _pinController.text.trim();
    if (pin.length < 4) {
      setState(() => _error = AppLocalizations.of(context).pinLengthError);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    widget.wsService.sendPin(pin);
  }

  void _showApprovalDialog(String ip) {
    final strings = AppLocalizations.of(context);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(strings.deviceApproval),
        content: Text(strings.approvalRequest.replaceAll('{ip}', ip)),
        actions: [
          TextButton(
            onPressed: () {
              widget.wsService.sendApproval('reject');
              Navigator.of(ctx).pop();
            },
            child: Text(
              strings.reject,
              style: const TextStyle(color: Colors.red),
            ),
          ),
          TextButton(
            onPressed: () {
              widget.wsService.sendApproval('accept');
              Navigator.of(ctx).pop();
            },
            child: Text(
              strings.accept,
              style: const TextStyle(color: Color(0xFF2395f3)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    widget.wsService.removeListener(_onWsChange);
    _pinController.dispose();
    _pinFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final ws = widget.wsService;
    final isWaiting = ws.state == ConnState.waitingApproval;

    return Scaffold(
      backgroundColor: const Color(0xFFeef4fd),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          onPressed: () {
            ws.disconnect();
            Navigator.of(context).pop();
          },
          icon: const Icon(Icons.arrow_back, color: Color(0xFF1a2e4a)),
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.lock_outline,
                size: 48,
                color: Color(0xFF2395f3),
              ),
              const SizedBox(height: 24),
              Text(
                isWaiting ? strings.waitingApproval : strings.enterPairingCode,
                style: const TextStyle(
                  color: Color(0xFF1a2e4a),
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isWaiting ? strings.approvalHint : strings.pairingCodeHint,
                style: const TextStyle(color: Color(0xFF6e8aa8), fontSize: 14),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 32),

              if (!isWaiting) ...[
                SizedBox(
                  width: 280,
                  child: TextField(
                    controller: _pinController,
                    focusNode: _pinFocus,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    maxLength: 6,
                    style: const TextStyle(
                      color: Color(0xFF2395f3),
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 12,
                    ),
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: '······',
                      hintStyle: const TextStyle(
                        color: Color(0xFFc4d9f0),
                        letterSpacing: 12,
                      ),
                      filled: true,
                      fillColor: Colors.white,
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFFc4d9f0)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(
                          color: Color(0xFF2395f3),
                          width: 2,
                        ),
                      ),
                    ),
                    onSubmitted: (_) => _submitPin(),
                  ),
                ),

                const SizedBox(height: 24),

                SizedBox(
                  width: 280,
                  height: 48,
                  child: ElevatedButton(
                    onPressed: _submitting ? null : _submitPin,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF2395f3),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 0,
                    ),
                    child: _submitting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            strings.connect,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                  ),
                ),
              ],

              if (_error?.isNotEmpty == true) ...[
                const SizedBox(height: 16),
                Text(
                  _error!,
                  style: const TextStyle(
                    color: Color(0xFFe53935),
                    fontSize: 14,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
