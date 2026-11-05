import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../l10n/app_localizations.dart';
import '../models/gamepad_layout.dart';
import '../models/protocol.dart';
import '../services/ws_service.dart';
import '../utils/haptic.dart';
import '../utils/landscape_system_ui.dart';
import '../utils/neu_tokens.dart';
import 'gamepad_screen.dart';
import 'custom_layout_editor_screen.dart';

class CustomLayoutListScreen extends StatefulWidget {
  final WsService wsService;

  const CustomLayoutListScreen({super.key, required this.wsService});

  @override
  State<CustomLayoutListScreen> createState() => _CustomLayoutListScreenState();
}

class _CustomLayoutListScreenState extends State<CustomLayoutListScreen> {
  List<GamepadLayout> _layouts = <GamepadLayout>[];
  bool _loading = true;
  bool _openingEditor = false;
  String? _openLayoutId;

  @override
  void initState() {
    super.initState();
    LandscapeSystemUi.enter();
    widget.wsService.addListener(_onConnectionChanged);
    _loadLayouts();
  }

  @override
  void dispose() {
    widget.wsService.removeListener(_onConnectionChanged);
    super.dispose();
  }

  void _onConnectionChanged() {
    if (!mounted) return;
    if (!widget.wsService.isConnected &&
        widget.wsService.state != ConnState.waitingAuth) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  Future<void> _loadLayouts() async {
    final layouts = await LayoutStorage.loadAll();
    if (!mounted) return;
    setState(() {
      _layouts = layouts;
      _loading = false;
    });
  }

  Future<void> _createLayout() async {
    final now = DateTime.now();
    await _openEditor(
      GamepadLayout(
        id: now.microsecondsSinceEpoch.toString(),
        name: AppLocalizations.of(context).createLayout,
        createdAt: now.toIso8601String(),
      ),
      isNew: true,
    );
  }

  Future<void> _editLayout(GamepadLayout layout) async {
    await _openEditor(GamepadLayout.fromJson(layout.toJson()), isNew: false);
  }

  Future<void> _openEditor(GamepadLayout layout, {required bool isNew}) async {
    if (_openingEditor) return;
    Haptic.tap();
    setState(() => _openingEditor = true);
    final result = await LandscapeSystemUi.pushAndRestore<GamepadLayout>(
      context,
      MaterialPageRoute<GamepadLayout>(
        fullscreenDialog: true,
        builder: (_) => CustomLayoutEditorScreen(layout: layout),
      ),
    );
    if (!mounted) return;
    setState(() => _openingEditor = false);
    if (result == null) return;

    final edited = GamepadLayout.fromJson(result.toJson());
    if (isNew) {
      final name = await _promptForName(edited.name, isNew: true);
      if (name == null || !mounted) return;
      edited.name = name;
    } else {
      edited.name = layout.name;
    }
    await LayoutStorage.save(edited);
    await _loadLayouts();
  }

  Future<String?> _promptForName(String initial, {required bool isNew}) async {
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          _LayoutNameDialog(initialValue: isNew ? '' : initial, isNew: isNew),
    );
  }

  Future<void> _renameLayout(GamepadLayout layout) async {
    Haptic.tap();
    final name = await _promptForName(layout.name, isNew: false);
    if (name == null || !mounted || name == layout.name) return;
    final renamed = GamepadLayout.fromJson(layout.toJson())..name = name;
    await LayoutStorage.save(renamed);
    await _loadLayouts();
  }

  Future<void> _useLayout(GamepadLayout layout) async {
    Haptic.tap();
    widget.wsService.sendMessage(CGamepadConnect(layout.family.wireValue));
    if (!mounted) return;
    await LandscapeSystemUi.pushAndRestore<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => GamepadScreen(
          wsService: widget.wsService,
          mode: layout.family.wireValue,
          customLayout: layout,
        ),
      ),
    );
  }

  Future<void> _deleteLayout(GamepadLayout layout) async {
    final strings = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(strings.deleteLayout),
        content: Text(
          strings.deleteLayoutQuestion.replaceAll('{name}', layout.name),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(strings.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              strings.deleteLayout,
              style: const TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await LayoutStorage.delete(layout.id);
    if (!mounted) return;
    await _loadLayouts();
  }

  void _openActions(String layoutId) {
    if (_openLayoutId == layoutId) return;
    setState(() => _openLayoutId = layoutId);
  }

  void _closeActions() {
    if (_openLayoutId == null) return;
    setState(() => _openLayoutId = null);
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
              key: const Key('custom-layout-list-header'),
              height: 58,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      key: const Key('custom-layout-list-back'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.arrow_back, color: neuInk),
                    ),
                  ),
                  Text(
                    strings.customLayout,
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
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final horizontalPadding = constraints.maxWidth < 700
                            ? 24.0
                            : 40.0;
                        return Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 960),
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onTap: _closeActions,
                              child: ListView(
                                key: const Key('custom-layout-list'),
                                padding: EdgeInsets.fromLTRB(
                                  horizontalPadding,
                                  12,
                                  horizontalPadding,
                                  24,
                                ),
                                children: <Widget>[
                                  _buildCreateButton(),
                                  const SizedBox(height: 14),
                                  ..._layouts.map(_buildLayoutCard),
                                  if (_layouts.isEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 36),
                                      child: Center(
                                        child: Text(
                                          strings.noCustomLayouts,
                                          style: const TextStyle(
                                            color: neuMuted,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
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

  Widget _buildCreateButton() {
    final strings = AppLocalizations.of(context);
    return SizedBox(
      key: const Key('custom-layout-create'),
      height: 58,
      child: FilledButton.icon(
        onPressed: _openingEditor ? null : _createLayout,
        icon: _openingEditor
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.add),
        label: Text(strings.createLayout),
        style: FilledButton.styleFrom(
          backgroundColor: neuAc,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          elevation: 0,
        ),
      ),
    );
  }

  Widget _buildLayoutCard(GamepadLayout layout) {
    final strings = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _SwipeLayoutCard(
        key: ValueKey<String>('custom-layout-card-${layout.id}'),
        layout: layout,
        displayName: layout.name == '未命名布局'
            ? strings.unnamedLayout
            : layout.name,
        isOpen: _openLayoutId == layout.id,
        editLabel: strings.edit,
        renameLabel: strings.rename,
        deleteLabel: strings.delete,
        onRequestOpen: () => _openActions(layout.id),
        onRequestClose: _closeActions,
        onUse: () => _useLayout(layout),
        onEdit: () {
          _closeActions();
          _editLayout(layout);
        },
        onRename: () {
          _closeActions();
          _renameLayout(layout);
        },
        onDelete: () {
          _closeActions();
          _deleteLayout(layout);
        },
      ),
    );
  }
}

class _SwipeLayoutCard extends StatefulWidget {
  const _SwipeLayoutCard({
    super.key,
    required this.layout,
    required this.displayName,
    required this.isOpen,
    required this.editLabel,
    required this.renameLabel,
    required this.deleteLabel,
    required this.onRequestOpen,
    required this.onRequestClose,
    required this.onUse,
    required this.onEdit,
    required this.onRename,
    required this.onDelete,
  });

  static const double actionWidth = 88;
  static const double revealWidth = actionWidth * 3;
  static const double openThreshold = revealWidth * 0.32;
  static const double flingThreshold = 450;

  final GamepadLayout layout;
  final String displayName;
  final bool isOpen;
  final String editLabel;
  final String renameLabel;
  final String deleteLabel;
  final VoidCallback onRequestOpen;
  final VoidCallback onRequestClose;
  final VoidCallback onUse;
  final VoidCallback onEdit;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  State<_SwipeLayoutCard> createState() => _SwipeLayoutCardState();
}

class _SwipeLayoutCardState extends State<_SwipeLayoutCard> {
  double _dragOffset = 0;
  bool _dragging = false;

  double get _settledOffset =>
      widget.isOpen ? -_SwipeLayoutCard.revealWidth : 0;

  void _startDrag(DragStartDetails details) {
    setState(() {
      _dragging = true;
      _dragOffset = _settledOffset;
    });
  }

  void _updateDrag(DragUpdateDetails details) {
    setState(() {
      _dragOffset = (_dragOffset + details.delta.dx).clamp(
        -_SwipeLayoutCard.revealWidth,
        0,
      );
    });
  }

  void _finishDrag(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final shouldOpen =
        velocity < -_SwipeLayoutCard.flingThreshold ||
        (velocity <= _SwipeLayoutCard.flingThreshold &&
            _dragOffset.abs() >= _SwipeLayoutCard.openThreshold);
    setState(() => _dragging = false);
    if (shouldOpen) {
      widget.onRequestOpen();
    } else {
      widget.onRequestClose();
    }
  }

  void _cancelDrag() {
    setState(() => _dragging = false);
    if (_dragOffset.abs() >= _SwipeLayoutCard.openThreshold) {
      widget.onRequestOpen();
    } else {
      widget.onRequestClose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final offset = _dragging ? _dragOffset : _settledOffset;
    return SizedBox(
      height: 74,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Positioned.fill(
              child: Align(
                alignment: Alignment.centerRight,
                child: ExcludeSemantics(
                  excluding: !widget.isOpen,
                  child: IgnorePointer(
                    ignoring: !widget.isOpen,
                    child: SizedBox(
                      key: ValueKey<String>(
                        'custom-layout-actions-${widget.layout.id}',
                      ),
                      width: _SwipeLayoutCard.revealWidth,
                      child: Row(
                        children: <Widget>[
                          _LayoutAction(
                            key: ValueKey<String>(
                              'custom-layout-edit-${widget.layout.id}',
                            ),
                            iconAsset: 'assets/icons/edit.svg',
                            iconSize: 21,
                            label: widget.editLabel,
                            color: neuAc,
                            onTap: widget.onEdit,
                          ),
                          _LayoutAction(
                            key: ValueKey<String>(
                              'custom-layout-rename-${widget.layout.id}',
                            ),
                            iconAsset: 'assets/icons/rename.svg',
                            label: widget.renameLabel,
                            color: neuMuted,
                            onTap: widget.onRename,
                          ),
                          _LayoutAction(
                            key: ValueKey<String>(
                              'custom-layout-delete-${widget.layout.id}',
                            ),
                            iconAsset: 'assets/icons/delete.svg',
                            label: widget.deleteLabel,
                            color: const Color(0xFFE34D59),
                            onTap: widget.onDelete,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            AnimatedContainer(
              key: ValueKey<String>(
                'custom-layout-card-surface-${widget.layout.id}',
              ),
              duration: _dragging
                  ? Duration.zero
                  : GamepadVisuals.pressDuration,
              curve: GamepadVisuals.pressCurve,
              transform: Matrix4.translationValues(offset, 0, 0),
              decoration: BoxDecoration(
                color: neuBg,
                borderRadius: BorderRadius.circular(16),
                border: GamepadVisuals.sideBorder(neuAc),
                boxShadow: GamepadVisuals.compactRaised,
              ),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: _startDrag,
                onHorizontalDragUpdate: _updateDrag,
                onHorizontalDragEnd: _finishDrag,
                onHorizontalDragCancel: _cancelDrag,
                onTap: widget.isOpen ? widget.onRequestClose : widget.onUse,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          widget.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: neuInk,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_left, color: neuMuted, size: 20),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LayoutAction extends StatelessWidget {
  const _LayoutAction({
    super.key,
    required this.iconAsset,
    this.iconSize = 24,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String iconAsset;
  final double iconSize;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: _SwipeLayoutCard.actionWidth,
      child: Semantics(
        button: true,
        label: label,
        child: Tooltip(
          message: label,
          child: Material(
            color: color.withValues(alpha: 0.11),
            child: InkWell(
              onTap: onTap,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  SvgPicture.asset(
                    iconAsset,
                    width: iconSize,
                    height: iconSize,
                    fit: BoxFit.contain,
                    colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LayoutNameDialog extends StatefulWidget {
  const _LayoutNameDialog({required this.initialValue, required this.isNew});

  final String initialValue;
  final bool isNew;

  @override
  State<_LayoutNameDialog> createState() => _LayoutNameDialogState();
}

class _LayoutNameDialogState extends State<_LayoutNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isNotEmpty) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.isNew ? strings.nameLayout : strings.renameLayout),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 24,
        decoration: InputDecoration(hintText: strings.layoutNameHint),
        onSubmitted: (_) => _submit(),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(strings.save)),
      ],
    );
  }
}
