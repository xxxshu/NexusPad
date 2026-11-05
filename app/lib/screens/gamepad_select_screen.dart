import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../l10n/app_localizations.dart';
import '../models/protocol.dart';
import '../services/native_gamepad_bridge.dart';
import '../services/ws_service.dart';
import '../utils/haptic.dart';
import '../utils/landscape_system_ui.dart';
import '../utils/neu_tokens.dart';
import 'custom_layout_list_screen.dart';
import 'gamepad_screen.dart';

/// 手柄类型选择页。
class GamepadSelectScreen extends StatefulWidget {
  final WsService wsService;
  const GamepadSelectScreen({super.key, required this.wsService});

  @override
  State<GamepadSelectScreen> createState() => _GamepadSelectScreenState();
}

class _GamepadSelectScreenState extends State<GamepadSelectScreen> {
  static const double _cardGap = 18;
  static const double _minimumCardWidth = 150;
  static const double _maximumCardWidth = 280;

  @override
  void initState() {
    super.initState();
    LandscapeSystemUi.enter();
    widget.wsService.addListener(_onWsChange);
  }

  void _onWsChange() {
    if (!mounted) return;
    if (!widget.wsService.isConnected &&
        widget.wsService.state != ConnState.waitingAuth) {
      NativeGamepadBridge.stop();
      widget.wsService.removeListener(_onWsChange);
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  @override
  void dispose() {
    widget.wsService.removeListener(_onWsChange);
    LandscapeSystemUi.restorePortrait();
    super.dispose();
  }

  Future<void> _selectGamepad(String type) async {
    Haptic.tap();
    widget.wsService.sendMessage(CGamepadConnect(type));
    if (!mounted) return;
    await LandscapeSystemUi.pushAndRestore<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => GamepadScreen(wsService: widget.wsService, mode: type),
      ),
    );
  }

  Future<void> _openCustomLayouts() async {
    Haptic.tap();
    await LandscapeSystemUi.pushAndRestore<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => CustomLayoutListScreen(wsService: widget.wsService),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: neuBg,
      body: SafeArea(
        top: false,
        left: false,
        right: false,
        maintainBottomViewPadding: true,
        child: Column(
          children: <Widget>[
            SizedBox(
              key: const Key('gamepad-select-header'),
              height: 58,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      key: const Key('gamepad-select-back'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.arrow_back, color: neuInk),
                    ),
                  ),
                  Text(
                    strings.selectGamepadLayout,
                    style: const TextStyle(
                      color: neuInk,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const horizontalPadding = 24.0;
                  final availableWidth =
                      constraints.maxWidth - horizontalPadding * 2;
                  final fittedWidth = (availableWidth - _cardGap * 2) / 3;
                  final cardWidth = fittedWidth.clamp(
                    _minimumCardWidth,
                    _maximumCardWidth,
                  );
                  final cardHeight = (constraints.maxHeight - 32).clamp(
                    174.0,
                    260.0,
                  );
                  final rowWidth = cardWidth * 3 + _cardGap * 2;

                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: horizontalPadding,
                      vertical: 16,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: availableWidth,
                        minHeight: constraints.maxHeight - 32,
                      ),
                      child: Center(
                        child: SizedBox(
                          width: rowWidth,
                          height: cardHeight,
                          child: Row(
                            key: const Key('gamepad-select-card-row'),
                            children: <Widget>[
                              _GamepadCard(
                                key: const Key('gamepad-card-xbox'),
                                width: cardWidth,
                                iconAsset: 'assets/icons/Xbox.svg',
                                title: 'Xbox 360',
                                color: const Color(0xFF107C10),
                                onTap: () => _selectGamepad('xbox'),
                              ),
                              const SizedBox(width: _cardGap),
                              _GamepadCard(
                                key: const Key('gamepad-card-ds4'),
                                width: cardWidth,
                                iconAsset: 'assets/icons/DS4.svg',
                                title: 'DualShock 4',
                                color: const Color(0xFF003087),
                                onTap: () => _selectGamepad('ps'),
                              ),
                              const SizedBox(width: _cardGap),
                              _GamepadCard(
                                key: const Key('gamepad-card-custom'),
                                width: cardWidth,
                                iconAsset: 'assets/icons/Custom.svg',
                                title: strings.customLayout,
                                subtitle: strings.customLayoutHint,
                                color: neuAc,
                                onTap: _openCustomLayouts,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GamepadCard extends StatelessWidget {
  final double width;
  final String iconAsset;
  final String title;
  final String? subtitle;
  final Color color;
  final VoidCallback onTap;

  const _GamepadCard({
    super.key,
    required this.width,
    required this.iconAsset,
    required this.title,
    this.subtitle,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(24),
        child: Container(
          width: width,
          padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
          decoration: BoxDecoration(
            color: neuBg,
            borderRadius: BorderRadius.circular(24),
            border: GamepadVisuals.sideBorder(color),
            boxShadow: GamepadVisuals.raised,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: SvgPicture.asset(
                  iconAsset,
                  width: 46,
                  height: 46,
                  colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
                ),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: neuInk,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle!,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: neuMuted, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
