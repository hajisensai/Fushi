/// 字体库里一款字体的**内容语言范围**：这款字体只给哪些内容语言用。
///
/// 每个用途（正文、查词弹窗、复习卡面……）只有一条有序字体链，用户字体排在任何按语言的
/// 系统兜底之前。同时读日文和中文的用户没法说「思源宋体 SC 只给中文」：中文字体排第一，
/// 日文汉字就取中文字形；排在 Klee One 后面，中文书又混用两种字体。给字体挂上语言范围后，
/// 字体链按内容语言取舍（`ReaderCustomFontCss.resolveChain`）：范围不含这种内容语言的字体
/// 不进这条链。
///
/// - 空范围 = 所有语言（加这个字段前的行为，旧数据全是空范围）。
/// - 范围里的标签按 BCP-47 前缀匹配（[FontLanguageScope.admits]）：`zh` 命中 `zh-Hans` /
///   `zh-TW`；`zh-Hant` 只命中繁体（`zh-TW` / `zh-HK` 按地区推断为繁体）；`ja` 命中
///   `ja-JP` / `jpn`。繁简判据与 CJK 字体表同一份（[cjkScriptForLanguageTag]）。
/// - 内容语言未知时，有范围的字体一律不进链：「只给中文」的字体不该接管语言不明的内容。
///
/// 持久化：字体目录行（`font_catalog` 的 `fonts[i]`）里可选的 [kFontLanguagesKey] 字符串
/// 数组，空范围不写这个键（与加字段前逐字节相同），旧版本按未知键忽略。
library;

import 'package:fushi_engine/sync/remote_json.dart' show remoteJsonParser;
import 'package:flutter/foundation.dart' show immutable, setEquals;
import 'package:fushi/src/models/cjk_font_families.dart';
import 'package:fushi_engine/models/content_language.dart'
    show contentLanguageKey;

/// 目录行与用途列表行里存语言范围的键（字符串数组）。
const String kFontLanguagesKey = 'languages';

/// 一款字体的内容语言范围（见 library 注释）。
@immutable
final class FontLanguageScope {
  const FontLanguageScope._(this.tags);

  /// 从标签集合建范围：去空白、`_` 换 `-`、去重（不分大小写）、丢掉未知语言（`und` 等）。
  factory FontLanguageScope.of(Iterable<String> tags) {
    final Map<String, String> byLower = <String, String>{};
    for (final String raw in tags) {
      final String tag = raw.trim().replaceAll('_', '-');
      if (contentLanguageKey(tag).isEmpty) continue;
      byLower.putIfAbsent(tag.toLowerCase(), () => tag);
    }
    final List<String> sorted = byLower.values.toList()..sort();
    return FontLanguageScope._(Set<String>.unmodifiable(sorted));
  }

  /// 所有语言（空范围）。
  static const FontLanguageScope all = FontLanguageScope._(<String>{});

  /// 范围里的语言标签（保序：按字典序）。空 = 所有语言。
  final Set<String> tags;

  bool get isAll => tags.isEmpty;

  /// 从持久化值（目录行 / 用途列表行的 [kFontLanguagesKey]）读范围；缺键、形状不对一律
  /// 视为 [all]——宁可退回旧行为，也不让一个坏值把字体从所有链里拿掉。
  @remoteJsonParser
  static FontLanguageScope parse(Object? raw) {
    if (raw is! List) return all;
    return FontLanguageScope.of(<String>[
      for (final Object? tag in raw)
        if (tag is String) tag,
    ]);
  }

  /// 用途列表行（`{name, path, enabled, axes?, languages?}`）上的范围。
  static FontLanguageScope ofEntry(Map<String, dynamic> entry) =>
      parse(entry[kFontLanguagesKey]);

  /// 写进 JSON 的形态；[all] 时调用方不写这个键。
  List<String> toJson() => tags.toList(growable: false);

  /// 两个范围的并集；任一边是 [all] 则为 [all]（同一家族的多档字重文件合并时用）。
  FontLanguageScope union(FontLanguageScope other) => isAll || other.isAll
      ? all
      : FontLanguageScope.of(<String>[...tags, ...other.tags]);

  /// 这款字体是否用于内容语言为 [contentLanguage] 的内容。唯一判据：字体链解析、查词弹窗
  /// 分语言规则、复习卡面分语言变量都走这里。
  bool admits(String? contentLanguage) {
    if (isAll) return true;
    final String content = _languageFamily(contentLanguage);
    if (content.isEmpty) return false;
    for (final String tag in tags) {
      if (_tagAdmits(tag, contentLanguage!, content)) return true;
    }
    return false;
  }

  static bool _tagAdmits(String tag, String contentLanguage, String family) {
    if (_languageFamily(tag) != family) return false;
    final String normalizedTag = _normalize(tag);
    // 只有主语言子标签（`ja` / `zh` / `en`）：同一语言的任何写法都命中。
    if (!normalizedTag.contains('-')) return true;
    // 中日韩带文字 / 地区子标签：按书写系统比（`zh-Hant` 命中 `zh-TW`）。
    final CjkScript? script = cjkScriptForLanguageTag(tag);
    if (script != null) {
      return cjkScriptForLanguageTag(contentLanguage) == script;
    }
    // 其它语言带子标签（`pt-BR`）：RFC 4647 basic filtering 前缀匹配。
    final String normalizedContent = _normalize(contentLanguage);
    return normalizedContent == normalizedTag ||
        normalizedContent.startsWith('$normalizedTag-');
  }

  static String _normalize(String tag) =>
      tag.trim().replaceAll('_', '-').toLowerCase();

  /// 语言族：CJK 按书写系统归到 `ja` / `ko` / `zh`（`jpn` / `cmn` / `yue` 一并归入），
  /// 其它语言取主语言子标签；未知为空串。
  static String _languageFamily(String? tag) =>
      switch (cjkScriptForLanguageTag(tag)) {
        CjkScript.japanese => 'ja',
        CjkScript.korean => 'ko',
        CjkScript.simplifiedChinese || CjkScript.traditionalChinese => 'zh',
        null => contentLanguageKey(tag),
      };

  @override
  bool operator ==(Object other) =>
      other is FontLanguageScope && setEquals(other.tags, tags);

  @override
  int get hashCode => Object.hashAllUnordered(tags);

  @override
  String toString() =>
      isAll ? 'FontLanguageScope.all' : 'FontLanguageScope($tags)';
}

/// 一条字体链为哪种内容解析：决定有语言范围的字体（[FontLanguageScope]）进不进链。
@immutable
final class FontChainLanguage {
  const FontChainLanguage._(this.contentLanguage, {required this.filters});

  /// 为内容语言 [tag] 解析（null / 空 = 语言未知：只有不限语言的字体进链）。阅读器正文、
  /// 歌词视图、查词弹窗的分语言规则、复习卡面的分语言变量用它。
  const FontChainLanguage.content(String? tag) : this._(tag, filters: true);

  /// 不看语言范围，所有字体都进链。给**不按内容语言渲染**的用途：软件界面（跟显示语言，
  /// 一份全局字体）、视频字幕 / 游戏浮窗 / 悬浮字幕（native / Flutter 侧全局加载一份字体，
  /// 渲染时不知道每行的语言），以及字体库页的预览。
  static const FontChainLanguage anyContent = FontChainLanguage._(
    null,
    filters: false,
  );

  final String? contentLanguage;

  /// false = [anyContent]。
  final bool filters;

  bool admits(FontLanguageScope scope) =>
      !filters || scope.admits(contentLanguage);

  /// 用途列表行（`{name, path, enabled, languages?}`）是否进这条链。
  bool admitsEntry(Map<String, dynamic> entry) =>
      !filters || FontLanguageScope.ofEntry(entry).admits(contentLanguage);

  @override
  bool operator ==(Object other) =>
      other is FontChainLanguage &&
      other.filters == filters &&
      other.contentLanguage == contentLanguage;

  @override
  int get hashCode => Object.hash(filters, contentLanguage);
}
