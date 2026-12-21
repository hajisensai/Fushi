import 'dart:ui' show FontWeight;

import 'package:flutter/foundation.dart';

/// 字幕样式里的字体名（ASS `Fontname` / 行内 `\fn`）→ Flutter 引擎里真正注册的家族名：
/// **唯一**的映射（BUG-6231 的字幕侧）。
///
/// 引擎里能被字幕命中的字体有三类，注册名各不相同：
/// - **MKV 内嵌字体**（`SubtitleEmbeddedFontLoader`）：按字体 `name` 表的家族名注册，
///   正是 .ass 点名的那份字节；
/// - **用户导入的字体文件**（`AppFontLoader`）：按 `fontEntryFamilyName` 派生的
///   「显示名 #文件身份哈希」注册——显示名可以重名，引擎家族名必须跟着文件走；ASS 却只会
///   写字体内部的家族名（或用户看到的显示名），按字面查永远对不上派生名；
/// - **系统字体**：平台按家族名解析。
///
/// 解析顺序（[resolveAssFontName]）：内嵌 > 导入 > 系统。内嵌是字幕作者随片带的那份；
/// 导入是用户在 app 里明确装的（和以前「按显示名注册的导入字体遮住同名系统字体」一致）。
/// 名字比较不分大小写（libass / GDI 的字体名匹配也不分）。
///
/// 只对已注册进引擎的字体生效：导入字体在任一字体用途（界面 / 字幕 / ……）里启用时由
/// `AppFontLoader` 注册并登记到这里。
///
/// mpv / libass 一侧：画面文本字幕由本 overlay 画（mpv `sub-visibility=no`）；libass 只在
/// 卡拉 OK 原样渲染与图形字幕（PGS 位图，不涉及字体）里出画，它只看得到系统字体与 MKV
/// 附件（mpv 默认 `embeddedfonts=yes`），导入字体从未交给 mpv（没有 `sub-fonts-dir`），
/// 派生家族名也就与它无关。
class SubtitleFontNameIndex {
  SubtitleFontNameIndex._();

  static final SubtitleFontNameIndex instance = SubtitleFontNameIndex._();

  /// 小写名 → 内嵌字体的注册家族名。
  final Map<String, String> _embedded = <String, String>{};

  /// 小写名（导入字体的 `name` 表家族名 / 显示名）→ 派生家族名。
  final Map<String, String> _imported = <String, String>{};

  /// 任一层有新名字时 +1；渲染层据此重解析。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// MKV 内嵌字体按 `name` 表家族 [family] 注册进引擎之后调用。
  void registerEmbedded(String family) {
    final String key = family.trim().toLowerCase();
    if (key.isEmpty || _embedded[key] == family) return;
    _embedded[key] = family;
    revision.value++;
  }

  /// 导入字体文件以派生家族名 [family] 注册进引擎之后调用：[displayName]（字体库里的
  /// 名字）与 [faceFamilies]（文件 `name` 表 nameID 1 / 16，含本地化名）都映射到它。
  ///
  /// 同一个名字被后注册的文件接管：用户删掉旧文件、再导入同名新文件时，字幕跟着新文件。
  void registerImported({
    required String family,
    required String displayName,
    required Iterable<String> faceFamilies,
  }) {
    bool changed = false;
    for (final String name in <String>[displayName, ...faceFamilies]) {
      final String key = name.replaceAll('_', ' ').trim().toLowerCase();
      if (key.isEmpty || _imported[key] == family) continue;
      _imported[key] = family;
      changed = true;
    }
    if (changed) revision.value++;
  }

  /// 内嵌字体的注册家族名；没有返回 null。
  String? embeddedFamilyFor(String name) =>
      _embedded[name.trim().toLowerCase()];

  /// 导入字体的派生家族名；没有返回 null。
  String? importedFamilyFor(String name) =>
      _imported[name.trim().toLowerCase()];

  @visibleForTesting
  void debugReset() {
    _embedded.clear();
    _imported.clear();
    revision.value = 0;
  }
}

/// 解析字幕样式字体名 [name] 到「引擎可解析的家族名 + 字重覆盖」。
///
/// ASS 存的是 GDI **全名**（家族+字重后缀，如 `FOT-Matisse ProN B` = 家族
/// `FOT-Matisse ProN` 的 Bold 面；libass / GDI / PotPlayer 按全名解析）；Flutter
/// `fontFamily` 需要**家族名**。依次试：① 原名 ② 剥尾部字重后缀（[assFontWeightFromSuffix]）
/// 后的家族名 + 对应字重。每个候选按 [SubtitleFontNameIndex] 的内嵌 → 导入顺序查，
/// 都不是再问 [systemFamilyExists]（系统字体）。竖排前缀 `@` 先剥掉。找不到返回 null。
({String family, FontWeight? weight})? resolveAssFontName(
  String? name, {
  required bool Function(String family) systemFamilyExists,
  SubtitleFontNameIndex? index,
}) {
  if (name == null || name.isEmpty) return null;
  final SubtitleFontNameIndex names = index ?? SubtitleFontNameIndex.instance;
  String? lookup(String candidate) =>
      names.embeddedFamilyFor(candidate) ??
      names.importedFamilyFor(candidate) ??
      (systemFamilyExists(candidate) ? candidate : null);

  final String base = (name.startsWith('@') ? name.substring(1) : name).trim();
  if (base.isEmpty) return null;
  final String? whole = lookup(base);
  if (whole != null) return (family: whole, weight: null);
  final int sp = base.lastIndexOf(' ');
  if (sp <= 0) return null;
  final FontWeight? weight = assFontWeightFromSuffix(base.substring(sp + 1));
  if (weight == null) return null;
  final String stripped = base.substring(0, sp).trimRight();
  if (stripped.isEmpty) return null;
  final String? family = lookup(stripped);
  return family == null ? null : (family: family, weight: weight);
}

/// ASS 字体全名尾部的字重后缀 → [FontWeight]；不是字重后缀返回 null（家族名成分如
/// `ProN` / `Std` / `75S` 不得被误剥）。
FontWeight? assFontWeightFromSuffix(String suffix) {
  return switch (suffix.toUpperCase()) {
    'B' || 'BOLD' => FontWeight.w700,
    'DB' || 'SB' || 'SEMIBOLD' || 'DEMIBOLD' => FontWeight.w600,
    'EB' || 'EXTRABOLD' || 'H' || 'HEAVY' || 'BLACK' => FontWeight.w800,
    'U' || 'UB' || 'ULTRA' => FontWeight.w900,
    'M' || 'MEDIUM' => FontWeight.w500,
    'R' || 'REGULAR' || 'NORMAL' => FontWeight.w400,
    'L' || 'LIGHT' => FontWeight.w300,
    'EL' || 'UL' || 'THIN' => FontWeight.w200,
    _ => switch (RegExp(r'^[Ww](\d)$').firstMatch(suffix)?.group(1)) {
      '1' || '2' => FontWeight.w200,
      '3' => FontWeight.w300,
      '4' => FontWeight.w400,
      '5' => FontWeight.w500,
      '6' => FontWeight.w600,
      '7' => FontWeight.w700,
      '8' || '9' => FontWeight.w800,
      _ => null,
    },
  };
}
