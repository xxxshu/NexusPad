import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../models/gamepad_layout.dart';
import '../utils/neu_tokens.dart';
import 'gamepad_screen.dart';

/// Flutter-native custom layout editor. The page edits a copy and only returns
/// it after an explicit save, so cancel/system back never mutates persistence.
class CustomLayoutEditorScreen extends StatefulWidget {
  final GamepadLayout layout;

  const CustomLayoutEditorScreen({super.key, required this.layout});

  @override
  State<CustomLayoutEditorScreen> createState() =>
      _CustomLayoutEditorScreenState();
}

class _CustomLayoutEditorScreenState extends State<CustomLayoutEditorScreen> {
  late GamepadLayout _layout;
  String? _selectedElementId;
  int? _dragPointerId;
  Size _viewportSize = Size.zero;
  Offset? _panelOffset;
  bool _panelCollapsed = false;

  GamepadFamily get _family => _layout.family;
  GamepadControlFamily get _controlFamily => _family == GamepadFamily.xbox
      ? GamepadControlFamily.xbox
      : GamepadControlFamily.ds4;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _layout = GamepadLayout.fromJson(widget.layout.toJson());
    _selectedElementId = _layout.elements.firstOrNull?.id;
  }

  @override
  void dispose() {
    super.dispose();
  }

  LayoutElement? get _selected {
    final id = _selectedElementId;
    if (id == null) return null;
    for (final element in _layout.elements) {
      if (element.id == id) return element;
    }
    return null;
  }

  double _controlScale(LayoutElement element) {
    return (element.sizePercent / 100).clamp(
      GamepadLayout.minSizePercent / 100,
      GamepadLayout.maxSizePercent / 100,
    );
  }

  double _sizeSliderValue(LayoutElement element) {
    return (element.sizePercent * GamepadLayout.sizeSliderScale).clamp(
      0.0,
      100.0,
    );
  }

  void _save() {
    Navigator.of(context).pop(GamepadLayout.fromJson(_layout.toJson()));
  }

  void _select(String id) {
    if (_selectedElementId == id) return;
    setState(() => _selectedElementId = id);
  }

  void _moveSelected(Offset delta, Size canvasSize) {
    final element = _selected;
    if (element == null || canvasSize.width <= 0 || canvasSize.height <= 0) {
      return;
    }
    final base = LayoutElement.baseSizeFor(element.controlId);
    final scale = _controlScale(element);
    final halfW = normalizedLayoutHalfExtent(
      controlExtent: base.width * scale,
      canvasExtent: canvasSize.width,
    );
    final halfH = normalizedLayoutHalfExtent(
      controlExtent: base.height * scale,
      canvasExtent: canvasSize.height,
    );
    setState(() {
      element.x = (element.x + delta.dx / canvasSize.width).clamp(
        halfW,
        1.0 - halfW,
      );
      element.y = (element.y + delta.dy / canvasSize.height).clamp(
        halfH,
        1.0 - halfH,
      );
    });
  }

  void _nudgeSelected(Offset pixelDelta) {
    final size = _viewportSize;
    if (size.isEmpty) return;
    _moveSelected(pixelDelta, size);
  }

  void _setSize(double value) {
    final element = _selected;
    if (element == null) return;
    setState(
      () => element.sizePercent = (value / GamepadLayout.sizeSliderScale).clamp(
        GamepadLayout.minSizePercent,
        GamepadLayout.maxSizePercent,
      ),
    );
  }

  void _addOrSelect(String controlId) {
    final existing = _layout.elements.where(
      (element) => element.controlId == controlId,
    );
    if (existing.isNotEmpty) {
      _select(existing.first.id);
      return;
    }
    final element = LayoutElement(
      id: _newElementId(),
      controlId: controlId,
      x: 0.5,
      y: 0.62,
      sizePercent: 50,
    );
    setState(() {
      _layout.elements.add(element);
      _selectedElementId = element.id;
    });
  }

  String _newElementId() {
    final base = DateTime.now().microsecondsSinceEpoch.toString();
    final usedIds = _layout.elements.map((element) => element.id).toSet();
    var candidate = base;
    var suffix = 0;
    while (usedIds.contains(candidate)) {
      suffix += 1;
      candidate = '$base-$suffix';
    }
    return candidate;
  }

  void _deleteSelected() {
    final element = _selected;
    if (element == null || element.isCustom) return;
    setState(() {
      _layout.elements.removeWhere((item) => item.id == element.id);
      _selectedElementId = _layout.elements.firstOrNull?.id;
    });
  }

  double _panelWidth(Size viewport) {
    return (viewport.width * 0.46).clamp(320.0, 420.0).toDouble();
  }

  double _panelHeight(Size viewport) {
    if (_panelCollapsed) return 56;
    return (viewport.height * 0.58).clamp(280.0, 360.0).toDouble();
  }

  Offset _defaultPanelOffset(Size viewport) {
    final width = _panelWidth(viewport);
    return Offset(
      (viewport.width - width - 16).clamp(12.0, double.infinity),
      16,
    );
  }

  Offset _clampPanelOffset(Offset offset, Size viewport) {
    final width = _panelWidth(viewport);
    final maxLeft = (viewport.width - width - 12).clamp(12.0, double.infinity);
    final maxTop = (viewport.height - _panelHeight(viewport) - 12).clamp(
      12.0,
      double.infinity,
    );
    return Offset(
      offset.dx.clamp(12.0, maxLeft),
      offset.dy.clamp(12.0, maxTop),
    );
  }

  Offset _currentPanelOffset(Size viewport) {
    return _clampPanelOffset(
      _panelOffset ?? _defaultPanelOffset(viewport),
      viewport,
    );
  }

  void _movePanel(DragUpdateDetails details) {
    if (_viewportSize.isEmpty) return;
    setState(() {
      _panelOffset = _clampPanelOffset(
        _currentPanelOffset(_viewportSize) + details.delta,
        _viewportSize,
      );
    });
  }

  Future<void> _chooseFamily(GamepadFamily next) async {
    if (next == _family) return;
    final strings = AppLocalizations.of(context);
    final hasFamilyControls = _layout.elements.any(
      (element) => !element.isCustom,
    );
    if (hasFamilyControls) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(strings.layoutSwitchControllerType),
          content: Text(strings.layoutSwitchControllerTypeWarning),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(strings.confirm),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      _layout.family = next;
      _layout.elements.removeWhere((element) => !element.isCustom);
      _selectedElementId = _layout.elements.firstOrNull?.id;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: neuBg,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = constraints.biggest;
          _viewportSize = viewport;
          final panelWidth = _panelWidth(viewport);
          final panelOffset = _currentPanelOffset(viewport);
          return Stack(
            key: const Key('custom-layout-editor-stack'),
            clipBehavior: Clip.none,
            children: <Widget>[
              for (final element in _layout.elements)
                _buildElement(element, viewport),
              Positioned(
                left: panelOffset.dx,
                top: panelOffset.dy,
                width: panelWidth,
                child: _buildEditorPanel(viewport),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildElement(LayoutElement element, Size canvasSize) {
    final base = LayoutElement.baseSizeFor(element.controlId);
    final scale = _controlScale(element);
    final width = base.width * scale;
    final height = base.height * scale;
    final center = Offset(
      layoutControlCenter(
        normalizedPosition: element.x,
        canvasExtent: canvasSize.width,
        controlExtent: width,
      ),
      layoutControlCenter(
        normalizedPosition: element.y,
        canvasExtent: canvasSize.height,
        controlExtent: height,
      ),
    );
    final selected = element.id == _selectedElementId;
    return Positioned(
      left: center.dx - width / 2,
      top: center.dy - height / 2,
      width: width,
      height: height,
      child: Listener(
        key: ValueKey('layout-element-${element.id}'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          _select(element.id);
          _dragPointerId = event.pointer;
        },
        onPointerMove: (event) {
          if (_dragPointerId == event.pointer) {
            _moveSelected(event.delta, canvasSize);
          }
        },
        onPointerUp: (event) {
          if (_dragPointerId == event.pointer) _dragPointerId = null;
        },
        onPointerCancel: (event) {
          if (_dragPointerId == event.pointer) _dragPointerId = null;
        },
        child: DecoratedBox(
          key: ValueKey('layout-selection-highlight-${element.id}'),
          decoration: BoxDecoration(
            // Selection is a soft theme-blue halo rather than a rectangular
            // frame, so the control's own silhouette stays unobstructed.
            boxShadow: selected
                ? <BoxShadow>[
                    BoxShadow(
                      color: neuAc.withValues(alpha: 0.66),
                      blurRadius: 14,
                      spreadRadius: 4,
                    ),
                  ]
                : const <BoxShadow>[],
            borderRadius: BorderRadius.circular(8),
          ),
          child: IgnorePointer(
            child: GamepadLayoutControl(
              element: element,
              size: Size(width, height),
              family: _controlFamily,
              hitKey: GlobalKey(),
              onButton: (_, _) {},
              onLeftStickChanged: (_, _) {},
              onRightStickChanged: (_, _) {},
              onLeftTriggerChanged: (_) {},
              onRightTriggerChanged: (_) {},
              onGuideDown: () {},
              onGuideUp: () {},
              onGuideLongPress: () {},
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditorPanel(Size viewport) {
    final strings = AppLocalizations.of(context);
    final selected = _selected;
    final controls = LayoutElement.controlIds[_family]!;
    return Material(
      key: const Key('custom-layout-control-panel'),
      color: Colors.white.withValues(alpha: 0.68),
      elevation: 12,
      shadowColor: Colors.black.withValues(alpha: 0.25),
      borderRadius: BorderRadius.circular(18),
      child: ConstrainedBox(
        constraints: BoxConstraints.tightFor(height: _panelHeight(viewport)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildPanelHeader(strings),
            if (!_panelCollapsed)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  child: _buildPanelBody(strings, selected, controls),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPanelHeader(AppLocalizations strings) {
    return SizedBox(
      height: 56,
      child: Row(
        children: <Widget>[
          Expanded(
            child: GestureDetector(
              key: const Key('custom-layout-panel-drag-handle'),
              behavior: HitTestBehavior.opaque,
              onPanUpdate: _movePanel,
              child: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _layout.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: neuInk,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),
          ),
          TextButton(
            key: const Key('custom-layout-save-button'),
            onPressed: _save,
            child: Text(strings.save),
          ),
          IconButton(
            key: const Key('custom-layout-panel-toggle'),
            tooltip: _panelCollapsed
                ? strings.layoutShowPanel
                : strings.layoutHidePanel,
            icon: Icon(_panelCollapsed ? Icons.expand_more : Icons.expand_less),
            onPressed: () => setState(() => _panelCollapsed = !_panelCollapsed),
          ),
        ],
      ),
    );
  }

  Widget _buildPanelBody(
    AppLocalizations strings,
    LayoutElement? selected,
    List<String> controls,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: SizedBox(
                height: 136,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildFamilyField(strings),
                    const Spacer(),
                    _buildControlField(strings, selected, controls),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            _buildNudgePad(),
          ],
        ),
        const SizedBox(height: 14),
        const Spacer(),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Text(
              strings.layoutControlSize(
                selected == null ? 0 : _sizeSliderValue(selected).round(),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Slider(
                key: const Key('custom-layout-size-slider'),
                min: 0,
                max: 100,
                divisions: 100,
                value: selected == null ? 0 : _sizeSliderValue(selected),
                onChanged: selected == null ? null : _setSize,
              ),
            ),
            const SizedBox(width: 6),
            SizedBox(
              height: 32,
              child: OutlinedButton(
                key: const Key('custom-layout-delete-button'),
                onPressed: selected == null || selected.isCustom
                    ? null
                    : _deleteSelected,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(strings.layoutRemoveControl),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildNudgePad() {
    return SizedBox(
      width: 124,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _nudgeButton(Icons.keyboard_arrow_up, const Offset(0, -1)),
          const SizedBox(height: 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              _nudgeButton(Icons.keyboard_arrow_left, const Offset(-1, 0)),
              _nudgeButton(Icons.keyboard_arrow_right, const Offset(1, 0)),
            ],
          ),
          const SizedBox(height: 2),
          _nudgeButton(Icons.keyboard_arrow_down, const Offset(0, 1)),
        ],
      ),
    );
  }

  Widget _buildFamilyField(AppLocalizations strings) {
    return InputDecorator(
      key: const Key('custom-layout-family-field'),
      decoration: InputDecoration(
        labelText: strings.layoutControllerType,
        border: const OutlineInputBorder(),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<GamepadFamily>(
          key: const Key('custom-layout-family-picker'),
          value: _family,
          isExpanded: true,
          isDense: true,
          items: GamepadFamily.values
              .map(
                (family) => DropdownMenuItem<GamepadFamily>(
                  value: family,
                  child: Text(
                    family == GamepadFamily.ds4 ? 'DS4' : 'Xbox',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              )
              .toList(),
          onChanged: (value) {
            if (value != null) _chooseFamily(value);
          },
        ),
      ),
    );
  }

  Widget _buildControlField(
    AppLocalizations strings,
    LayoutElement? selected,
    List<String> controls,
  ) {
    final selectedLabel = selected == null
        ? null
        : _controlLabel(selected.controlId, strings);
    return InputDecorator(
      key: const Key('custom-layout-control-field'),
      decoration: InputDecoration(
        labelText: strings.layoutAddOrSelectControlLabel(selectedLabel),
        border: const OutlineInputBorder(),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: const Key('custom-layout-control-picker'),
          value: null,
          isExpanded: true,
          isDense: true,
          hint: Text(strings.layoutChooseControl),
          items: controls
              .where((controlId) => controlId != LayoutElement.customId)
              .map(
                (controlId) => DropdownMenuItem<String>(
                  value: controlId,
                  child: Text(_controlLabel(controlId, strings)),
                ),
              )
              .toList(),
          onChanged: (value) {
            if (value != null) _addOrSelect(value);
          },
        ),
      ),
    );
  }

  Widget _nudgeButton(IconData icon, Offset delta) {
    return _RepeatingNudgeButton(
      icon: icon,
      enabled: _selected != null,
      onNudge: () => _nudgeSelected(delta),
    );
  }

  String _controlLabel(String controlId, AppLocalizations strings) {
    return switch (controlId) {
      'left_stick' => strings.layoutLeftStick,
      'right_stick' => strings.layoutRightStick,
      _ => LayoutElement.labelFor(controlId, _family),
    };
  }
}

class _RepeatingNudgeButton extends StatefulWidget {
  final IconData icon;
  final bool enabled;
  final VoidCallback onNudge;

  const _RepeatingNudgeButton({
    required this.icon,
    required this.enabled,
    required this.onNudge,
  });

  @override
  State<_RepeatingNudgeButton> createState() => _RepeatingNudgeButtonState();
}

class _RepeatingNudgeButtonState extends State<_RepeatingNudgeButton> {
  Timer? _delayTimer;
  Timer? _repeatTimer;

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _start(TapDownDetails _) {
    if (!widget.enabled) return;
    _stop();
    widget.onNudge();
    _delayTimer = Timer(const Duration(milliseconds: 320), () {
      _repeatTimer = Timer.periodic(
        const Duration(milliseconds: 45),
        (_) => widget.onNudge(),
      );
    });
  }

  void _stop() {
    _delayTimer?.cancel();
    _repeatTimer?.cancel();
    _delayTimer = null;
    _repeatTimer = null;
  }

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTapDown: widget.enabled ? _start : null,
      onTapUp: widget.enabled ? (_) => _stop() : null,
      onTapCancel: widget.enabled ? _stop : null,
      radius: 20,
      child: SizedBox.square(
        dimension: 38,
        child: Icon(
          widget.icon,
          color: widget.enabled ? neuInk : neuMuted.withValues(alpha: 0.4),
        ),
      ),
    );
  }
}
