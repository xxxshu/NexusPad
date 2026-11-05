import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum GamepadFamily { xbox, ds4 }

extension GamepadFamilyValue on GamepadFamily {
  String get wireValue => this == GamepadFamily.xbox ? 'xbox' : 'ps';
  String get displayName =>
      this == GamepadFamily.xbox ? 'Xbox' : 'DualShock 4 Controller';

  static GamepadFamily parse(String? value) {
    // `ps` is the legacy wire value retained for saved layouts and protocol compatibility.
    return value == 'ps' ? GamepadFamily.ds4 : GamepadFamily.xbox;
  }
}

class GamepadLayout {
  static const int schemaVersion = 2;

  /// `sizePercent` keeps its historical meaning: 100 is the control's base
  /// size. The editor presents half this value, so old 100 appears as 50 on
  /// the new 0..100 slider while existing layouts keep identical geometry.
  static const double minSizePercent = 0;
  static const double maxSizePercent = 200;
  static const double sizeSliderScale = 0.5;

  String id;
  String name;
  String createdAt;
  GamepadFamily family;
  List<LayoutElement> elements;

  GamepadLayout({
    required this.id,
    required this.name,
    required this.createdAt,
    this.family = GamepadFamily.xbox,
    List<LayoutElement>? elements,
  }) : elements = elements ?? <LayoutElement>[LayoutElement.customDefault()];

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'id': id,
    'name': name,
    'createdAt': createdAt,
    'family': family.wireValue,
    'elements': elements.map((element) => element.toJson()).toList(),
  };

  factory GamepadLayout.fromJson(Map<String, dynamic> json) {
    final family = GamepadFamilyValue.parse(json['family']?.toString());
    final elements = <LayoutElement>[];
    final seenControlIds = <String>{};
    final seenElementIds = <String>{};
    for (final value in (json['elements'] as List?) ?? const <dynamic>[]) {
      if (value is! Map) continue;
      final item = Map<String, dynamic>.from(value);
      final controlId = item['controlId']?.toString() ?? LayoutElement.customId;
      if (!LayoutElement.isSupportedControl(family, controlId) ||
          !seenControlIds.add(controlId)) {
        continue;
      }
      final parsed = LayoutElement.fromJson(item);
      if (!seenElementIds.add(parsed.id)) {
        parsed.id = _newElementId(seenElementIds);
      }
      elements.add(parsed);
    }
    if (!elements.any(
      (element) => element.controlId == LayoutElement.customId,
    )) {
      elements.insert(0, LayoutElement.customDefault());
    }
    return GamepadLayout(
      id:
          json['id']?.toString() ??
          DateTime.now().millisecondsSinceEpoch.toString(),
      name: json['name']?.toString() ?? '未命名布局',
      createdAt:
          json['createdAt']?.toString() ?? DateTime.now().toIso8601String(),
      family: family,
      elements: elements,
    );
  }

  String toNativeJson() => jsonEncode(toJson());

  factory GamepadLayout.fromNativeJson(String value) {
    return GamepadLayout.fromJson(
      Map<String, dynamic>.from(jsonDecode(value) as Map),
    );
  }
}

class LayoutElement {
  static const String customId = 'custom';

  String id;
  String controlId;
  double x;
  double y;
  double sizePercent;

  LayoutElement({
    required this.id,
    required this.controlId,
    required this.x,
    required this.y,
    required this.sizePercent,
  });

  factory LayoutElement.customDefault() => LayoutElement(
    id: customId,
    controlId: customId,
    x: 0.5,
    y: 0.5,
    sizePercent: 50,
  );

  bool get isCustom => controlId == customId;

  static const Map<GamepadFamily, List<String>> controlIds = {
    GamepadFamily.xbox: <String>[
      customId,
      'left_stick',
      'right_stick',
      'dpad',
      'lt',
      'rt',
      'lb',
      'rb',
      'ls',
      'rs',
      'view',
      'menu',
      'face_a',
      'face_b',
      'face_x',
      'face_y',
    ],
    GamepadFamily.ds4: <String>[
      customId,
      'left_stick',
      'right_stick',
      'dpad',
      'lt',
      'rt',
      'lb',
      'rb',
      'ls',
      'rs',
      'create',
      'menu',
      'face_cross',
      'face_circle',
      'face_square',
      'face_triangle',
    ],
  };

  static const Map<String, String> labels = {
    customId: 'Custom',
    'left_stick': '左摇杆',
    'right_stick': '右摇杆',
    'dpad': 'D-PAD',
    'lt': 'LT / L2',
    'rt': 'RT / R2',
    'lb': 'LB / L1',
    'rb': 'RB / R1',
    'ls': 'LS / L3',
    'rs': 'RS / R3',
    'view': 'VIEW',
    'create': 'CREATE',
    'menu': 'MENU',
    'face_a': 'A',
    'face_b': 'B',
    'face_x': 'X',
    'face_y': 'Y',
    'face_cross': '×',
    'face_circle': '○',
    'face_square': '□',
    'face_triangle': '△',
  };

  static String labelFor(String controlId, GamepadFamily family) {
    final label = labels[controlId] ?? controlId;
    if (controlId == 'lt') return family == GamepadFamily.ds4 ? 'L2' : 'LT';
    if (controlId == 'rt') return family == GamepadFamily.ds4 ? 'R2' : 'RT';
    if (controlId == 'lb') return family == GamepadFamily.ds4 ? 'L1' : 'LB';
    if (controlId == 'rb') return family == GamepadFamily.ds4 ? 'R1' : 'RB';
    if (controlId == 'ls') return family == GamepadFamily.ds4 ? 'L3' : 'LS';
    if (controlId == 'rs') return family == GamepadFamily.ds4 ? 'R3' : 'RS';
    return label;
  }

  static ({double width, double height}) baseSizeFor(String controlId) {
    return switch (controlId) {
      'left_stick' || 'right_stick' => (width: 112, height: 112),
      'dpad' => (width: 110, height: 110),
      'lt' || 'rt' => (width: 120, height: 42),
      'lb' || 'rb' => (width: 76, height: 42),
      'ls' || 'rs' => (width: 48, height: 42),
      'view' || 'create' || 'menu' => (width: 36, height: 36),
      'custom' => (width: 64, height: 64),
      _ => (width: 54, height: 54),
    };
  }

  static bool isSupportedControl(GamepadFamily family, String controlId) =>
      controlIds[family]!.contains(controlId);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'controlId': controlId,
    'x': x.clamp(0.0, 1.0),
    'y': y.clamp(0.0, 1.0),
    'sizePercent': sizePercent.clamp(
      GamepadLayout.minSizePercent,
      GamepadLayout.maxSizePercent,
    ),
  };

  factory LayoutElement.fromJson(Map<String, dynamic> json) => LayoutElement(
    id:
        json['id']?.toString() ??
        DateTime.now().microsecondsSinceEpoch.toString(),
    controlId: json['controlId']?.toString() ?? customId,
    x: ((json['x'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
    y: ((json['y'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
    sizePercent: ((json['sizePercent'] as num?)?.toDouble() ?? 50).clamp(
      GamepadLayout.minSizePercent,
      GamepadLayout.maxSizePercent,
    ),
  );
}

String _newElementId([Set<String>? usedIds]) {
  final base = DateTime.now().microsecondsSinceEpoch.toString();
  if (usedIds == null) return base;
  var candidate = base;
  var suffix = 0;
  while (usedIds.contains(candidate)) {
    suffix += 1;
    candidate = '$base-$suffix';
  }
  usedIds.add(candidate);
  return candidate;
}

double layoutControlCenter({
  required double normalizedPosition,
  required double canvasExtent,
  required double controlExtent,
}) {
  if (canvasExtent <= 0) return 0;
  final halfExtent = (controlExtent / 2).clamp(0.0, canvasExtent / 2);
  return (normalizedPosition * canvasExtent).clamp(
    halfExtent,
    canvasExtent - halfExtent,
  );
}

double normalizedLayoutHalfExtent({
  required double controlExtent,
  required double canvasExtent,
}) {
  if (canvasExtent <= 0) return 0.5;
  return (controlExtent / 2 / canvasExtent).clamp(0.0, 0.5);
}

// The standard runtime canvas reserves this exact logical inset around the
// default layout. Custom layouts intentionally use the full-screen viewport.
const double customLayoutCanvasLeftInset = 14.0;
const double customLayoutCanvasTopInset = 4.0;
const double customLayoutCanvasRightInset = 14.0;
const double customLayoutCanvasBottomInset = 10.0;

class LayoutStorage {
  // Versioned key intentionally starts the rebuilt custom-layout system clean.
  static const String _key = 'custom_gamepad_layouts_v2';

  static Future<List<GamepadLayout>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_key);
    if (value == null || value.isEmpty) return <GamepadLayout>[];
    try {
      final list = jsonDecode(value) as List;
      return list
          .whereType<Map>()
          .map(
            (item) => GamepadLayout.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList();
    } catch (_) {
      return <GamepadLayout>[];
    }
  }

  static Future<void> saveAll(List<GamepadLayout> layouts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode(layouts.map((layout) => layout.toJson()).toList()),
    );
  }

  static Future<void> save(GamepadLayout layout) async {
    final layouts = await loadAll();
    final index = layouts.indexWhere((item) => item.id == layout.id);
    if (index >= 0) {
      layouts[index] = layout;
    } else {
      layouts.add(layout);
    }
    await saveAll(layouts);
  }

  static Future<void> delete(String id) async {
    final layouts = await loadAll();
    layouts.removeWhere((layout) => layout.id == id);
    await saveAll(layouts);
  }
}
