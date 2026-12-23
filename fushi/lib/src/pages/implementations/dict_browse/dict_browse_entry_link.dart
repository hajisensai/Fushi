/// 翻阅里点词典正文链接时，JS 回传的原始 href 的解析（spec §6.2）。
///
/// 纯函数、与平台无关：页内锚点 / 外链 / 发音在 popup.js 里就地处理，走到 Dart 的只有
/// 「指向别的词条」的那几种形态，这里把它们拆成（键, 锚点）。解析与路由分开：路由
/// （先本词典、再词典组完全一致、最后退回可见文字查词）在 [DictBrowseController] 里。
library;

import 'dart:convert';

/// 一条词条链接的目标。
sealed class DictBrowseLink {
  const DictBrowseLink();

  /// 解析 [href]；认不出的（空串、外链、发音、`javascript:` 等）返回 null，调用方
  /// 退回现有行为（用可见文字弹查词弹窗）。
  static DictBrowseLink? parse(String href) {
    final String raw = href.trim();
    if (raw.isEmpty) return null;
    final RegExpMatch? scheme = _schemePattern.firstMatch(raw);
    String rest;
    // Yomitan 词典的站内链接：`?query=<词头>&wildcards=off`。
    if (raw.startsWith('?')) {
      for (final String pair in raw.substring(1).split('#').first.split('&')) {
        if (!pair.startsWith('query=')) continue;
        final String key = _decode(
          pair.substring('query='.length).replaceAll('+', ' '),
        ).trim();
        return key.isEmpty ? null : DictBrowseEntryLink(key);
      }
      return null;
    }
    if (scheme != null) {
      final String name = scheme.group(1)!.toLowerCase();
      if (name != 'entry' && name != 'bword') return null;
      rest = raw.substring(scheme.end);
    } else if (_otherSchemePattern.hasMatch(raw)) {
      // http: / sound: / file: / javascript: …：不是词条链接。
      return null;
    } else {
      rest = raw;
    }
    // `entry:///X`、`entry:/X` 这类多 / 少斜杠的写法照样认。
    rest = rest.replaceFirst(RegExp(r'^/+'), '');
    final int hash = rest.indexOf('#');
    final String keyPart = hash < 0 ? rest : rest.substring(0, hash);
    final String anchorPart = hash < 0 ? '' : rest.substring(hash + 1);
    final String key = _decode(keyPart).trim();
    final String anchor = _decode(anchorPart).trim();
    if (key.isEmpty) {
      return anchor.isEmpty ? null : DictBrowseAnchorLink(anchor);
    }
    return DictBrowseEntryLink(key, anchor: anchor.isEmpty ? null : anchor);
  }

  /// `entry://` / `bword://`（大小写不敏感，斜杠个数宽松）。
  static final RegExp _schemePattern = RegExp(
    r'^(entry|bword):/{0,3}',
    caseSensitive: false,
  );

  /// 其余 URI scheme（两个以上字母 + 冒号；单字母冒号是 Windows 盘符，当相对键处理）。
  static final RegExp _otherSchemePattern = RegExp(
    r'^[a-zA-Z][a-zA-Z0-9+.-]+:',
  );

  /// 百分号解码；坏的转义（`%E3%81` 截断等）原样保留，不让整条链接失效。
  /// 只解码 `%XX` 连段（按 UTF-8）：词典里的链接常是「百分号编码 + 原样汉字」混写，
  /// `Uri.decodeComponent` 遇到非 ASCII 字符会整段拒绝。坏的连段原样保留。
  static String _decode(String value) {
    if (!value.contains('%')) return value;
    return value.replaceAllMapped(_percentRun, (Match m) {
      final String run = m[0]!;
      final List<int> bytes = <int>[
        for (int i = 0; i < run.length; i += 3)
          int.parse(run.substring(i + 1, i + 3), radix: 16),
      ];
      try {
        return utf8.decode(bytes);
      } on FormatException {
        return run;
      }
    });
  }

  static final RegExp _percentRun = RegExp(r'(?:%[0-9A-Fa-f]{2})+');
}

/// `entry://#id` / `#id`：当前词条内的锚点。
final class DictBrowseAnchorLink extends DictBrowseLink {
  const DictBrowseAnchorLink(this.anchor);

  final String anchor;

  @override
  bool operator ==(Object other) =>
      other is DictBrowseAnchorLink && other.anchor == anchor;

  @override
  int get hashCode => anchor.hashCode;

  @override
  String toString() => 'DictBrowseAnchorLink(#$anchor)';
}

/// `entry://X`、`entry://X#id`、`bword://X`、相对键 `X`、`?query=X`：指向词条 X（可带锚点）。
final class DictBrowseEntryLink extends DictBrowseLink {
  const DictBrowseEntryLink(this.key, {this.anchor});

  /// 百分号解码后的原始键。
  final String key;
  final String? anchor;

  @override
  bool operator ==(Object other) =>
      other is DictBrowseEntryLink &&
      other.key == key &&
      other.anchor == anchor;

  @override
  int get hashCode => Object.hash(key, anchor);

  @override
  String toString() =>
      'DictBrowseEntryLink($key${anchor == null ? '' : '#$anchor'})';
}
