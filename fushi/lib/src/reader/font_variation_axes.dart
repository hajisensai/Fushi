import 'package:flutter/foundation.dart';
import 'package:fushi_engine/sync/remote_json.dart' show remoteJsonParser;

// =============================================================================
// 可变字体轴（OpenType `fvar`）的模型、按字体保存的取值、以及正文 CSS 的
// `font-variation-settings` 值。纯数据，不做 IO：字体文件的解析在
// `font_file_metadata.dart`，持久化在 `font_catalog.dart`（目录行的 `axes`）。
// =============================================================================

/// 字重轴。**不**当作可调轴暴露，也**不**写进 `font-variation-settings`：
/// 它由 CSS `font-weight`（阅读器的「字重」设置 + `@font-face` 声明的轴范围）驱动，
/// 一旦在 `font-variation-settings` 里钉死，书里的 `<strong>` / 标题加粗就全被压成
/// 同一字重。
const String kFontWeightAxisTag = 'wght';

/// 光学尺寸轴。没有手动值时不写进 `font-variation-settings`，由浏览器默认的
/// `font-optical-sizing: auto` 按实际字号取值（「自动」档）。
const String kFontOpticalSizeAxisTag = 'opsz';

/// 字体 `fvar` 表里的一根轴。
@immutable
class FontVariationAxis {
  const FontVariationAxis({
    required this.tag,
    required this.min,
    required this.defaultValue,
    required this.max,
    this.name,
    this.hidden = false,
  });

  /// 4 字符轴标签（`opsz` / `wdth` / `GRAD` / 字体自定义）。
  final String tag;
  final double min;
  final double defaultValue;
  final double max;

  /// 字体 `name` 表里给这根轴起的名字（`axisNameID`）；读不出为 null。
  final String? name;

  /// `fvar` 轴记录的 HIDDEN_AXIS 标志：字体设计者声明这根轴不该出现在界面里。
  final bool hidden;

  /// 用户可调：不是字重轴、没被字体标成隐藏、且确实有可调范围。
  bool get adjustable =>
      tag != kFontWeightAxisTag && !hidden && max > min && min.isFinite;

  /// 滑块步进：范围不小于 20 的轴（`opsz` / `wdth` / `GRAD`）取整数，
  /// 窄轴（`ital` 0~1、`slnt` -10~0）取 0.1。
  double get step => (max - min) >= 20 ? 1 : 0.1;

  /// 把滑块原始值吸附到步进并夹进轴范围。
  double snap(double value) {
    final double s = step;
    final double snapped = (value / s).roundToDouble() * s;
    // 0.1 步进的浮点尾巴（0.30000000000000004）收成一位小数。
    final double tidy = s < 1 ? (snapped * 10).roundToDouble() / 10 : snapped;
    return tidy.clamp(min, max).toDouble();
  }

  @override
  bool operator ==(Object other) =>
      other is FontVariationAxis &&
      other.tag == tag &&
      other.min == min &&
      other.defaultValue == defaultValue &&
      other.max == max &&
      other.name == name &&
      other.hidden == hidden;

  @override
  int get hashCode => Object.hash(tag, min, defaultValue, max, name, hidden);

  @override
  String toString() =>
      'FontVariationAxis($tag $min..$defaultValue..$max'
      '${name == null ? '' : ' "$name"'}${hidden ? ' hidden' : ''})';
}

/// 轴标签是否合法：恰好 4 个可打印 ASCII 字符，且不含会破坏 CSS 字符串的
/// `"` 与 `\`。持久化读回与 CSS 输出共用这一条判据。
bool isValidFontAxisTag(String tag) {
  if (tag.length != 4) return false;
  for (final int unit in tag.codeUnits) {
    if (unit < 0x20 || unit > 0x7E || unit == 0x22 || unit == 0x5C) {
      return false;
    }
  }
  return true;
}

/// 从持久化 / 列表行里的 `axes` 值（`{"opsz": 14, "GRAD": 50}`）读出一份干净的
/// 「轴标签 → 手动值」。类型不对、标签非法、值不是有限数的项一律丢弃；
/// 字重轴不收（见 [kFontWeightAxisTag]）。
///
/// 也收远端字体清单里的原始 JSON（`RemoteFontManifest.parse`），所以标
/// [remoteJsonParser]：逐项判型、交出的是拷贝好的 `Map<String, double>`。
@remoteJsonParser
Map<String, double> parseFontAxisValues(Object? raw) {
  if (raw is! Map) return const <String, double>{};
  final Map<String, double> out = <String, double>{};
  for (final MapEntry<dynamic, dynamic> entry in raw.entries) {
    final Object? tag = entry.key;
    final Object? value = entry.value;
    if (tag is! String || !isValidFontAxisTag(tag)) continue;
    if (tag == kFontWeightAxisTag) continue;
    if (value is! num || !value.isFinite) continue;
    out[tag] = value.toDouble();
  }
  return out.isEmpty ? const <String, double>{} : out;
}

/// 一条字体链的 `font-variation-settings` 值（`"opsz" 14, "GRAD" 50`）；
/// 没有任何手动轴值时为空串（调用方此时整条声明不输出）。
///
/// [chainAxisValues] 按字体链顺序给出每款字体保存的轴值。
/// `font-variation-settings` 是元素级属性，对链上每款字体都生效（字体没有的轴被
/// 忽略），所以两款字体都给同一根轴设了值时只能取一个：**链上靠前的字体优先**
/// ——与字形回退的优先级同序。
String fontVariationSettingsValue(
  Iterable<Map<String, double>> chainAxisValues,
) {
  final Map<String, double> merged = <String, double>{};
  for (final Map<String, double> axes in chainAxisValues) {
    for (final MapEntry<String, double> entry in axes.entries) {
      if (!isValidFontAxisTag(entry.key)) continue;
      if (entry.key == kFontWeightAxisTag) continue;
      if (!entry.value.isFinite) continue;
      merged.putIfAbsent(entry.key, () => entry.value);
    }
  }
  return <String>[
    for (final MapEntry<String, double> entry in merged.entries)
      '"${entry.key}" ${formatFontAxisValue(entry.value)}',
  ].join(', ');
}

/// 轴值的显示 / CSS 文本：整数不带小数点，其余最多两位小数、去掉尾随 0。
String formatFontAxisValue(double value) {
  if (value == value.roundToDouble()) return value.round().toString();
  final String fixed = value.toStringAsFixed(2);
  return fixed
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}
