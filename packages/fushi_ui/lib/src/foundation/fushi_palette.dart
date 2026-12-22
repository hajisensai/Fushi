import 'dart:ui' show Brightness, Color;

import 'package:flutter/foundation.dart';

/// 一套颜色。角色按「纸」与「身」分：身是所有能操作的软体，纸是内容。
@immutable
class FushiPalette {
  const FushiPalette({
    required this.brightness,
    required this.page,
    required this.paper,
    required this.body,
    required this.bodyShade,
    required this.bodyRim,
    required this.shadow,
    required this.ink,
    required this.inkMuted,
    required this.mist,
    required this.selected,
    required this.onSelected,
    required this.accent,
    required this.onAccent,
  });

  /// 浅滩：白天。
  static const FushiPalette shallows = FushiPalette(
    brightness: Brightness.light,
    page: Color(0xFFEEEBFA),
    paper: Color(0xFFFDFCFF),
    body: Color(0xFFFFFFFF),
    bodyShade: Color(0xFFCFC6EC),
    bodyRim: Color(0xFFFFFFFF),
    shadow: Color(0x33332440),
    ink: Color(0xFF3E3142),
    inkMuted: Color(0xFF6B5E74),
    mist: Color(0xFFD3D2EA),
    selected: Color(0xFF3E3142),
    onSelected: Color(0xFFFFFFFF),
    accent: Color(0xFFFF8E72),
    onAccent: Color(0xFF2A1F30),
  );

  /// 深海：夜里。
  static const FushiPalette deep = FushiPalette(
    brightness: Brightness.dark,
    page: Color(0xFF1B1426),
    paper: Color(0xFF1E1729),
    body: Color(0xFF372C47),
    bodyShade: Color(0xFF241B31),
    bodyRim: Color(0xFF5E4F78),
    shadow: Color(0x6B05030A),
    ink: Color(0xFFF1ECFB),
    inkMuted: Color(0xFFB3A8C6),
    mist: Color(0xFF544768),
    selected: Color(0xFFE6E0FF),
    onSelected: Color(0xFF2A1F30),
    accent: Color(0xFFFF8E72),
    onAccent: Color(0xFF2A1F30),
  );

  /// 海沟：纯黑底，给 OLED。
  static const FushiPalette trench = FushiPalette(
    brightness: Brightness.dark,
    page: Color(0xFF000000),
    paper: Color(0xFF000000),
    body: Color(0xFF251D31),
    bodyShade: Color(0xFF15101D),
    bodyRim: Color(0xFF4A3E60),
    shadow: Color(0x6B000000),
    ink: Color(0xFFEDE8F7),
    inkMuted: Color(0xFFA59AB8),
    mist: Color(0xFF43384F),
    selected: Color(0xFFE6E0FF),
    onSelected: Color(0xFF2A1F30),
    accent: Color(0xFFFF8E72),
    onAccent: Color(0xFF2A1F30),
  );

  final Brightness brightness;

  /// 页面底色。
  final Color page;

  /// 纸：书页、卡片。
  final Color paper;

  /// 身体本身，以及它背光处、受光边缘的颜色。
  final Color body;
  final Color bodyShade;
  final Color bodyRim;
  final Color shadow;

  final Color ink;
  final Color inkMuted;

  /// 斑点与空轨道。
  final Color mist;

  /// 选中的那一团。
  final Color selected;
  final Color onSelected;

  /// 强调色：一屏只给最要紧的一个动作。
  final Color accent;
  final Color onAccent;

  /// 换强调色。[onAccent] 必须与它有足够对比度。
  FushiPalette withAccent(Color accent, Color onAccent) => FushiPalette(
    brightness: brightness,
    page: page,
    paper: paper,
    body: body,
    bodyShade: bodyShade,
    bodyRim: bodyRim,
    shadow: shadow,
    ink: ink,
    inkMuted: inkMuted,
    mist: mist,
    selected: selected,
    onSelected: onSelected,
    accent: accent,
    onAccent: onAccent,
  );

  List<Color> get _all => <Color>[
    page, paper, body, bodyShade, bodyRim, shadow, ink, //
    inkMuted, mist, selected, onSelected, accent, onAccent,
  ];

  @override
  bool operator ==(Object other) =>
      other is FushiPalette &&
      other.brightness == brightness &&
      listEquals(other._all, _all);

  @override
  int get hashCode => Object.hash(brightness, Object.hashAll(_all));
}
