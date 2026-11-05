import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../models/gyro_settings.dart';
import '../services/gamepad_preferences.dart';
import '../services/game_rumble_service.dart';
import '../services/language_scope.dart';
import '../services/touchpad_preferences.dart';

/// 设置页（竖屏）
/// 通用、触控板和手柄设置
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _vibrationEnabled = true;
  bool _linearTriggersEnabled = false;
  double _touchpadSensitivity = TouchpadPreferences.defaultSensitivity;
  String _gyroGamepadType = 'ps';
  GyroSettings _gyro = const GyroSettings();

  @override
  void initState() {
    super.initState();
    _loadGamepadPreferences();
    _loadTouchpadSensitivity();
  }

  Future<void> _loadTouchpadSensitivity() async {
    final sensitivity = await TouchpadPreferences.loadSensitivity();
    if (mounted) setState(() => _touchpadSensitivity = sensitivity);
  }

  Future<void> _setTouchpadSensitivity(double value) async {
    setState(() => _touchpadSensitivity = value);
    await TouchpadPreferences.setSensitivity(value);
  }

  Future<void> _loadGamepadPreferences() async {
    final linearEnabled = await GamepadPreferences.linearTriggersEnabled();
    final rumbleEnabled = await GamepadPreferences.rumbleEnabled();
    final gyro = await GamepadPreferences.gyroSettings(_gyroGamepadType);
    if (mounted) {
      setState(() {
        _linearTriggersEnabled = linearEnabled;
        _vibrationEnabled = rumbleEnabled;
        _gyro = gyro;
      });
    }
  }

  Future<void> _setVibrationEnabled(bool enabled) async {
    setState(() => _vibrationEnabled = enabled);
    await GameRumbleService.setEnabled(enabled);
  }

  Future<void> _setLinearTriggersEnabled(bool enabled) async {
    setState(() => _linearTriggersEnabled = enabled);
    await GamepadPreferences.setLinearTriggersEnabled(enabled);
  }

  Future<void> _selectGyroGamepadType(String type) async {
    final gyro = await GamepadPreferences.gyroSettings(type);
    if (!mounted) return;
    setState(() {
      _gyroGamepadType = type;
      _gyro = gyro;
    });
  }

  Future<void> _setGyro(GyroSettings value) async {
    final normalized = value.normalizedFor(_gyroGamepadType);
    setState(() => _gyro = normalized);
    await GamepadPreferences.setGyroSettings(_gyroGamepadType, normalized);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final language = LanguageScope.of(context).locale.languageCode;
    return Scaffold(
      backgroundColor: const Color(0xFFeef4fd),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).pop(),
          tooltip: strings.back,
          icon: const Icon(Icons.arrow_back, color: Color(0xFF1a2e4a)),
        ),
        title: Text(
          strings.settings,
          style: const TextStyle(
            color: Color(0xFF1a2e4a),
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        children: [
          _buildModuleLabel(strings.generalSettings),
          _buildSectionCard(
            icon: Icons.language,
            iconColor: const Color(0xFF2395f3),
            title: strings.language,
            subtitle: strings.chooseInterfaceLanguage,
            trailing: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: language,
                isDense: true,
                items: const [
                  DropdownMenuItem(value: 'zh', child: Text('中文')),
                  DropdownMenuItem(value: 'en', child: Text('English')),
                  DropdownMenuItem(value: 'ja', child: Text('日本語')),
                ],
                onChanged: (value) {
                  if (value != null) {
                    LanguageScope.of(context).setLanguage(value);
                  }
                },
              ),
            ),
          ),
          _buildModuleLabel(strings.touchpadSettings),
          _buildSectionCard(
            icon: Icons.mouse,
            iconColor: const Color(0xFF2395f3),
            title: strings.mouseSensitivity,
            subtitle: strings.mouseSensitivityHint,
            trailing: const SizedBox.shrink(),
            expandChild: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: _buildSlider(
                strings.sensitivity,
                _touchpadSensitivity,
                _setTouchpadSensitivity,
                min: 0.0,
                max: 1.0,
                divisions: 100,
                labelWidth: 64,
                valueWidth: 44,
                valueLabel: (value) => '${(value * 100).round()}%',
              ),
            ),
          ),
          _buildModuleLabel(strings.gamepadSettings),
          _buildSectionCard(
            icon: Icons.vibration,
            iconColor: const Color(0xFF2395f3),
            title: strings.gameRumble,
            subtitle: strings.gameRumbleHint,
            trailing: _NeuSwitch(
              value: _vibrationEnabled,
              onChanged: _setVibrationEnabled,
            ),
          ),
          const SizedBox(height: 14),
          _buildSectionCard(
            icon: Icons.tune,
            iconColor: const Color(0xFF7B5BC7),
            title: strings.linearTriggers,
            subtitle: strings.linearTriggersHint,
            trailing: _NeuSwitch(
              value: _linearTriggersEnabled,
              onChanged: _setLinearTriggersEnabled,
            ),
          ),
          const SizedBox(height: 14),
          // ── 陀螺仪设置 ──
          _buildSectionCard(
            icon: Icons.screen_rotation,
            iconColor: const Color(0xFF4a7c59),
            title: strings.gyroscope,
            subtitle: _gyroGamepadType == 'ps'
                ? strings.ds4GyroHint
                : strings.xboxGyroHint,
            trailing: Icon(
              _gyro.mode == GyroMode.off
                  ? Icons.motion_photos_off_outlined
                  : Icons.motion_photos_on_outlined,
              color: _gyro.mode == GyroMode.off
                  ? const Color(0xFF6e8aa8)
                  : const Color(0xFF4a7c59),
            ),
            expandChild: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: _buildGyroSettings(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModuleLabel(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
      child: Text(
        label,
        style: const TextStyle(
          color: Color(0xFF003472),
          fontSize: 14,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildGyroSettings() {
    final strings = AppLocalizations.of(context);
    final modes = _gyroGamepadType == 'ps'
        ? GyroMode.values
        : const <GyroMode>[GyroMode.off, GyroMode.rightStick];
    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<String>(
            segments: const <ButtonSegment<String>>[
              ButtonSegment<String>(
                value: 'ps',
                label: Text('DualShock 4'),
                icon: Icon(Icons.sports_esports),
              ),
              ButtonSegment<String>(
                value: 'xbox',
                label: Text('Xbox'),
                icon: Icon(Icons.gamepad),
              ),
            ],
            selected: <String>{_gyroGamepadType},
            onSelectionChanged: (value) => _selectGyroGamepadType(value.first),
          ),
        ),
        const SizedBox(height: 14),
        DropdownButtonFormField<GyroMode>(
          initialValue: _gyro.mode,
          decoration: InputDecoration(
            labelText: strings.outputMode,
            border: const OutlineInputBorder(),
          ),
          items: modes
              .map(
                (mode) => DropdownMenuItem<GyroMode>(
                  value: mode,
                  child: Text(_gyroModeLabel(mode)),
                ),
              )
              .toList(growable: false),
          onChanged: (mode) {
            if (mode != null) _setGyro(_gyro.copyWith(mode: mode));
          },
        ),
        if (_gyro.mode != GyroMode.off) ...[
          const SizedBox(height: 14),
          _buildSlider(
            strings.xSensitivity,
            _gyro.sensitivityX,
            (value) => _setGyro(_gyro.copyWith(sensitivityX: value)),
            min: 0.1,
            max: 4.0,
            divisions: 39,
            valueLabel: (value) => '${value.toStringAsFixed(1)}x',
          ),
          const SizedBox(height: 12),
          _buildSlider(
            strings.ySensitivity,
            _gyro.sensitivityY,
            (value) => _setGyro(_gyro.copyWith(sensitivityY: value)),
            min: 0.1,
            max: 4.0,
            divisions: 39,
            valueLabel: (value) => '${value.toStringAsFixed(1)}x',
          ),
          const SizedBox(height: 12),
          _buildSlider(
            strings.deadzone,
            _gyro.deadzone,
            (value) => _setGyro(_gyro.copyWith(deadzone: value)),
            min: 0,
            max: 0.2,
            divisions: 20,
          ),
          if (_gyro.mode == GyroMode.rightStick) ...[
            const SizedBox(height: 12),
            _buildSlider(
              strings.antiDeadzone,
              _gyro.stickAntiDeadzone,
              (value) => _setGyro(_gyro.copyWith(stickAntiDeadzone: value)),
              min: 0,
              max: 0.5,
              divisions: 20,
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: Text(strings.invertX)),
              _NeuSwitch(
                value: _gyro.invertX,
                onChanged: (value) => _setGyro(_gyro.copyWith(invertX: value)),
              ),
              const SizedBox(width: 20),
              Expanded(child: Text(strings.invertY)),
              _NeuSwitch(
                value: _gyro.invertY,
                onChanged: (value) => _setGyro(_gyro.copyWith(invertY: value)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<GyroResponseCurve>(
            initialValue: _gyro.responseCurve,
            decoration: InputDecoration(
              labelText: strings.responseCurve,
              border: const OutlineInputBorder(),
            ),
            items: GyroResponseCurve.values
                .map(
                  (curve) => DropdownMenuItem<GyroResponseCurve>(
                    value: curve,
                    child: Text(_curveLabel(curve)),
                  ),
                )
                .toList(growable: false),
            onChanged: (curve) {
              if (curve != null) {
                _setGyro(_gyro.copyWith(responseCurve: curve));
              }
            },
          ),
        ],
      ],
    );
  }

  String _gyroModeLabel(GyroMode mode) {
    final strings = AppLocalizations.of(context);
    return switch (mode) {
      GyroMode.off => strings.off,
      GyroMode.ds4Motion => strings.ds4Motion,
      GyroMode.rightStick => strings.mapRightStick,
    };
  }

  String _curveLabel(GyroResponseCurve curve) {
    final strings = AppLocalizations.of(context);
    return switch (curve) {
      GyroResponseCurve.linear => strings.linear,
      GyroResponseCurve.precision => strings.precisionAim,
      GyroResponseCurve.aggressive => strings.fastResponse,
    };
  }

  Widget _buildSectionCard({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required Widget trailing,
    Widget? expandChild,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFc4d9f0)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1446a0).withValues(alpha: 0.06),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: iconColor, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Color(0xFF1a2e4a),
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: Color(0xFF6e8aa8),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              trailing,
            ],
          ),
          ...?expandChild != null ? [expandChild] : null,
        ],
      ),
    );
  }

  Widget _buildSlider(
    String label,
    double value,
    ValueChanged<double> onChanged, {
    double min = 0.1,
    double max = 1.0,
    int divisions = 9,
    double labelWidth = 80,
    double valueWidth = 32,
    String Function(double)? valueLabel,
  }) {
    return Row(
      children: [
        SizedBox(
          width: labelWidth,
          child: Text(
            label,
            style: const TextStyle(
              color: Color(0xFF6e8aa8),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(
              activeTrackColor: const Color(0xFF2395f3),
              inactiveTrackColor: const Color(0xFFdde8f4),
              thumbColor: const Color(0xFF2395f3),
              overlayColor: const Color(0xFF2395f3).withValues(alpha: 0.15),
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            ),
            child: Slider(
              value: value,
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
            ),
          ),
        ),
        SizedBox(
          width: valueWidth,
          child: Text(
            valueLabel?.call(value) ?? '${(value * 100).toInt()}%',
            textAlign: TextAlign.right,
            maxLines: 1,
            softWrap: false,
            style: const TextStyle(
              color: Color(0xFF1a2e4a),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

/// 拟态风格拨动开关
class _NeuSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;
  const _NeuSwitch({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => onChanged(!value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 48,
        height: 28,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: value ? const Color(0xFF2395f3) : const Color(0xFFdde8f4),
          boxShadow: [
            if (!value) ...[
              BoxShadow(
                color: const Color(0xFFa9bcce).withValues(alpha: 0.4),
                blurRadius: 2,
                offset: const Offset(1, 1),
              ),
              BoxShadow(
                color: Colors.white.withValues(alpha: 0.8),
                blurRadius: 2,
                offset: const Offset(-1, -1),
              ),
            ],
            if (value)
              BoxShadow(
                color: const Color(0xFF2395f3).withValues(alpha: 0.3),
                blurRadius: 6,
              ),
          ],
        ),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 200),
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 22,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.12),
                  blurRadius: 3,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
