/// 笔记类型的媒体别名表（BUG-5618）：Anki 模板在运行时用 JS 拼出 `_` 开头的媒体名（例如
/// `'_mascot_' + kind + '.webp'`），而 Fushi 的媒体库按内容寻址存成 `<sha1>.<ext>`
/// （fushi_engine `srs_media_store.dart`），导入时「原名 → 存储名」的对应关系要按笔记类型留下来，
/// 卡面运行时才能把请求的原名解析到存下来的文件。
///
/// 持久化形状（冻结）：笔记类型的修改键 [SrsFieldKeys.mediaAliases]，值是**二元字符串列表的列表**
/// `[[原名, 存储名], ...]`（不用 JSON 对象：文件名当对象键会撞上内核整份 JSON 的 ID 键规范化，
/// native/fushi_fsrs/src/store/gen4/class.rs `JSON_ID_KEYS`）；内核物化视图键 `ma`（registers.rs
/// `note_type_view`，与这里同一套校验：[SrsMediaAliases.fromWire]）。
library;

import 'dart:convert';

import 'field_edit.dart';

/// 一张别名表最多几对（超出时按原名 UTF-16 序留前面的）。与内核 registers.rs `MEDIA_ALIASES_MAX_PAIRS` 同值。
const int kSrsMediaAliasesMaxPairs = 2048;

/// 一张别名表全部名字（原名 + 存储名）的 UTF-8 字节总数上限（超出时按原名序留住放得下的前缀）。
/// 与内核 registers.rs `MEDIA_ALIASES_MAX_BYTES` 同值。
const int kSrsMediaAliasesMaxBytes = 256 * 1024;

/// 单个名字最多几个 UTF-16 码元。与内核 registers.rs `MEDIA_ALIAS_NAME_MAX` 同值。
const int kSrsMediaAliasNameMax = 255;

/// [name] 能不能当别名表里的名字：非空、不超过 [kSrsMediaAliasNameMax] 个 UTF-16 码元、是裸文件名
/// （不含 `/` `\` `:`，不是 `.` / `..`）、不含控制字符（U+0000–U+001F、U+007F）。原名与存储名同一条规则；
/// 内核 registers.rs `is_media_alias_name` 逐条一致。
bool srsIsMediaAliasName(String name) {
  if (name.isEmpty || name.length > kSrsMediaAliasNameMax) return false;
  if (name == '.' || name == '..') return false;
  for (int i = 0; i < name.length; i++) {
    final int c = name.codeUnitAt(i);
    if (c < 0x20 || c == 0x7f) return false;
    if (c == 0x2f /* / */ || c == 0x5c /* \ */ || c == 0x3a /* : */ ) {
      return false;
    }
  }
  return true;
}

/// 每个笔记类型一张：Anki 原媒体名（如 `_mascot.webp`）→ 存储名（`<sha1>.webp`）。不可变，值相等。
///
/// 构造（[SrsMediaAliases.fromWire] / [SrsMediaAliases.fromMap]）一律校验：丢掉不合规的对
/// （[srsIsMediaAliasName]），同一原名后出现的胜出，按原名 UTF-16 序排好后截到
/// [kSrsMediaAliasesMaxPairs] 对、[kSrsMediaAliasesMaxBytes] 字节。
final class SrsMediaAliases {
  const SrsMediaAliases._(this._origs, this._byOrig, this._byLower);

  /// 空表。
  static const SrsMediaAliases empty = SrsMediaAliases._(
    <String>[],
    <String, String>{},
    <String, String>{},
  );

  /// 从线格式 `[[原名, 存储名], ...]` 读（视图键 `ma` / 修改记录的值）。不是列表 = 空表；
  /// 不是恰好两个字符串的项、名字不合规的项丢掉。
  factory SrsMediaAliases.fromWire(Object? value) {
    if (value is! List) return empty;
    final Map<String, String> m = <String, String>{};
    for (final Object? pair in value) {
      if (pair is! List || pair.length != 2) continue;
      final Object? orig = pair[0];
      final Object? stored = pair[1];
      if (orig is! String || stored is! String) continue;
      if (!srsIsMediaAliasName(orig) || !srsIsMediaAliasName(stored)) continue;
      m[orig] = stored; // 同一原名后出现的胜出。
    }
    return _build(m);
  }

  /// 从「原名 → 存储名」读，校验同 [SrsMediaAliases.fromWire]。
  ///
  /// 超出上限时 [first] 里的原名先占位（按原名序、放不下的第一对起不要），其余的再按原名序填剩下的位置；
  /// [first] 为空时与 [SrsMediaAliases.fromWire] 的截断完全相同。结果不超上限，内核按同一套校验读回来一对不少
  /// （registers.rs `media_aliases` 只在超上限时截断）。
  factory SrsMediaAliases.fromMap(
    Map<String, String> origToStored, {
    Set<String> first = const <String>{},
  }) {
    final Map<String, String> m = <String, String>{
      for (final MapEntry<String, String> e in origToStored.entries)
        if (srsIsMediaAliasName(e.key) && srsIsMediaAliasName(e.value))
          e.key: e.value,
    };
    return _build(m, first);
  }

  /// [valid] 里的名字都已合规：排序、截断（[first] 先占位，见 [SrsMediaAliases.fromMap]）、建索引。
  static SrsMediaAliases _build(
    Map<String, String> valid, [
    Set<String> first = const <String>{},
  ]) {
    if (valid.isEmpty) return empty;
    final List<String> sorted = valid.keys.toList()..sort();
    final Set<String> kept = <String>{};
    int bytes = 0;
    void admit(Iterable<String> names) {
      for (final String orig in names) {
        if (kept.length >= kSrsMediaAliasesMaxPairs) return;
        final int size =
            utf8.encode(orig).length + utf8.encode(valid[orig]!).length;
        if (bytes + size > kSrsMediaAliasesMaxBytes) return;
        bytes += size;
        kept.add(orig);
      }
    }

    if (first.isNotEmpty) admit(sorted.where(first.contains));
    admit(sorted.where((String o) => !kept.contains(o) && !first.contains(o)));
    final List<String> keptSorted = <String>[
      for (final String o in sorted)
        if (kept.contains(o)) o,
    ];
    final Map<String, String> byOrig = <String, String>{
      for (final String o in keptSorted) o: valid[o]!,
    };
    final Map<String, String> byLower = <String, String>{};
    for (final String o in keptSorted) {
      // 只按 ASCII 折叠大小写；同一折叠形有几条时取原名序第一条（确定性）。
      byLower.putIfAbsent(_asciiLower(o), () => byOrig[o]!);
    }
    return SrsMediaAliases._(
      List<String>.unmodifiable(keptSorted),
      Map<String, String>.unmodifiable(byOrig),
      Map<String, String>.unmodifiable(byLower),
    );
  }

  /// 原名，按 UTF-16 序。
  final List<String> _origs;
  final Map<String, String> _byOrig;
  final Map<String, String> _byLower;

  /// 线格式：按原名排序的 `[[原名, 存储名], ...]`；空表 = `[]`。
  List<List<String>> toWire() => <List<String>>[
    for (final String o in _origs) <String>[o, _byOrig[o]!],
  ];

  /// [requested] 对应的存储名：先精确匹配原名，再按 ASCII 不分大小写匹配；都没有 = null。
  String? storedNameOf(String requested) =>
      _byOrig[requested] ?? _byLower[_asciiLower(requested)];

  /// 全部存储名（按原名序，可能重复：几个原名可以指向同一份内容）。
  Iterable<String> get storedNames => _origs.map((String o) => _byOrig[o]!);

  /// 「原名 → 存储名」（不可改）。
  Map<String, String> get asMap => _byOrig;

  bool get isEmpty => _origs.isEmpty;
  bool get isNotEmpty => _origs.isNotEmpty;
  int get length => _origs.length;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SrsMediaAliases || other.length != length) return false;
    for (int i = 0; i < _origs.length; i++) {
      final String o = _origs[i];
      if (other._origs[i] != o || other._byOrig[o] != _byOrig[o]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(<String>[
    for (final String o in _origs) ...<String>[o, _byOrig[o]!],
  ]);

  @override
  String toString() => 'SrsMediaAliases($_byOrig)';
}

/// 只折叠 ASCII 大写字母（`A`–`Z`），别的码元不动。
String _asciiLower(String s) {
  bool any = false;
  for (int i = 0; i < s.length; i++) {
    final int c = s.codeUnitAt(i);
    if (c >= 0x41 && c <= 0x5a) {
      any = true;
      break;
    }
  }
  if (!any) return s;
  final List<int> units = s.codeUnits.toList();
  for (int i = 0; i < units.length; i++) {
    final int c = units[i];
    if (c >= 0x41 && c <= 0x5a) units[i] = c + 0x20;
  }
  return String.fromCharCodes(units);
}
