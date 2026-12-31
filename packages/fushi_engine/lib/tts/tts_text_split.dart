/// TTS 文本按引擎单次输入上限切块（纯 Dart，Galgame 台词朗读与漫画朗读共用）。
library;

final RegExp _combiningMark = RegExp(r'\p{M}', unicode: true);

bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

bool _isDevanagariConsonant(int cp) =>
    (cp >= 0x0915 && cp <= 0x0939) ||
    (cp >= 0x0958 && cp <= 0x095F) ||
    (cp >= 0x0978 && cp <= 0x097F);

int _codePointAt(String text, int index) {
  final int u0 = text.codeUnitAt(index);
  if (_isHighSurrogate(u0) && index + 1 < text.length) {
    final int u1 = text.codeUnitAt(index + 1);
    if (_isLowSurrogate(u1)) {
      return 0x10000 + ((u0 - 0xD800) << 10) + (u1 - 0xDC00);
    }
  }
  return u0;
}

/// 硬切位置 [cut]（UTF-16 码元偏移，`0 < cut < text.length`）是否会切开代理对、
/// 组合记号 / ZWJ / ZWNJ 或天城文 Virama/Halant（`U+094D`）连字簇。
/// 与 `tts_split.rs` 的簇边界保护保持一致，供 [splitTtsTextForInputLimit] 与
/// `tts_reject_split.dart` 共用。
bool isMidTtsClusterBoundary(String text, int cut) {
  if (cut <= 0 || cut >= text.length) return false;
  final int nextUnit = text.codeUnitAt(cut);
  if (_isLowSurrogate(nextUnit)) return true;
  final int nextCp = _codePointAt(text, cut);
  if (nextCp == 0x200C ||
      nextCp == 0x200D ||
      _combiningMark.hasMatch(String.fromCharCode(nextCp))) {
    return true;
  }
  final int prevUnit = text.codeUnitAt(cut - 1);
  if (prevUnit == 0x094D) return true;
  if ((prevUnit == 0x200D || prevUnit == 0x200C) &&
      cut >= 2 &&
      text.codeUnitAt(cut - 2) == 0x094D &&
      _isDevanagariConsonant(nextCp)) {
    return true;
  }
  return false;
}

/// 按引擎单次输入上限切句：先按句末标点（含天城文 `।॥`）切，单句仍超长再按簇安全硬切。
List<String> splitTtsTextForInputLimit(String text, {required int maxLength}) {
  final String trimmed = text.trim();
  if (trimmed.isEmpty) return const <String>[];
  if (maxLength <= 0 || trimmed.length <= maxLength) return <String>[trimmed];
  final List<String> sentences = <String>[
    for (final Match m in RegExp(
      r'[^。！？!?…\n।॥]+[。！？!?…।॥」』]*|[。！？!?…।॥]+',
    ).allMatches(trimmed))
      if (m.group(0)!.trim().isNotEmpty) m.group(0)!.trim(),
  ];
  final List<String> out = <String>[];
  final StringBuffer buffer = StringBuffer();
  void flush() {
    if (buffer.isNotEmpty) out.add(buffer.toString());
    buffer.clear();
  }

  for (final String sentence in sentences) {
    if (sentence.length > maxLength) {
      flush();
      int start = 0;
      while (start < sentence.length) {
        int end = start + maxLength > sentence.length
            ? sentence.length
            : start + maxLength;
        if (end < sentence.length) {
          int safe = end;
          while (safe > start && isMidTtsClusterBoundary(sentence, safe)) {
            safe--;
          }
          if (safe > start) end = safe;
        }
        out.add(sentence.substring(start, end));
        start = end;
      }
      continue;
    }
    if (buffer.length + sentence.length > maxLength) flush();
    buffer.write(sentence);
  }
  flush();
  return out;
}
