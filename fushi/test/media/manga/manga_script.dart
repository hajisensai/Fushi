import '../../helpers/source_guard.dart';

/// 只扫描正文手势 IIFE。用 JS 词法掩码跳过字符串、正则和注释，按配对的
/// 括号和语句末尾分号收集完整语句，保留监听器的选项实参与初始化调用。
class MangaScript {
  MangaScript(String document)
    : script = RegExp(r'<script\b[^>]*>([\s\S]*?)</script>')
          .allMatches(document)
          .map((Match m) => m.group(1)!)
          .singleWhere(
            (String js) => js.contains('window.__mangaDocumentGeneration='),
          );

  final String script;
  late final String _masked = maskJsCommentsAndStrings(script);
  late final List<String> _statements = _parse().toList();

  Iterable<String> _parse() sync* {
    final Match wrapper = RegExp(
      r'\(\s*function\s*\(\s*\)\s*\{',
    ).firstMatch(_masked)!;
    int start = wrapper.end;
    final List<String> closing = <String>[];
    const Map<String, String> pairs = <String, String>{
      '(': ')',
      '[': ']',
      '{': '}',
    };
    final RegExp block = RegExp(r'^\s*(?:function|if)\b');
    for (final Match token in RegExp(
      r'[;{}()\[\]]',
    ).allMatches(_masked, start)) {
      final String c = token[0]!;
      if (pairs.containsKey(c)) {
        closing.add(pairs[c]!);
        continue;
      }
      if (c != ';') {
        if (closing.isEmpty && c == '}') return;
        if (closing.removeLast() != c) throw StateError('JS 括号不配对 $token');
      }
      if (closing.isNotEmpty) continue;
      if (c != ';' &&
          (c != '}' || !block.hasMatch(_masked.substring(start, token.end)))) {
        continue;
      }
      yield maskJsComments(script.substring(start, token.end)).trim();
      start = token.end;
    }
    throw StateError('手势 IIFE 未闭合');
  }

  /// 名字指向完整函数、变量声明、属性赋值或调用。组合时保留生产顺序，
  /// 不依赖下一段的名字、缩进或注释。
  String statements(String first, [String? last]) {
    final int begin = _statements.indexWhere(_named(first));
    if (begin < 0) throw StateError('找不到 JS 语句 $first');
    if (last == null) return _statements[begin];
    final int end = _statements.indexWhere(_named(last), begin);
    if (end < 0) throw StateError('找不到 $first 之后的 JS 语句 $last');
    return _statements.getRange(begin, end + 1).join('\n');
  }

  bool Function(String) _named(String name) {
    final RegExp declaration = RegExp(
      r'^(?:(?:function|var|let|const)\s+)?' +
          RegExp.escape(name) +
          r'(?![\w$])',
    );
    if (name.endsWith('(')) return (String stmt) => stmt.startsWith(name);
    return declaration.hasMatch;
  }

  String get fit => statements('FIT_IMAGES', '_scheduleRefit');
  String get pan => statements('_clampPan', '_panBy');
  String get swipe => statements('sx', '_swipeRelease');
  String get release => statements('_end', '_consumeLongPressRelease');
  String get tap => statements('TAP_ZONE_PAGING', '_onTap');
  String get wide => statements('WIDE_PAGE_RATIO', '_pageIsWide');
  String get widePolicy => statements('_recenterPan', '_applyWidePolicy');
  String get layout => statements('_layoutSource', '_layoutSourceBox');
  String get zoomOptions => statements('ZOOM_OUT_LIMIT', 'QUICK_ZOOM_TARGET');
  String get bubbleZoom =>
      statements('BZ_ENABLED', "window.addEventListener('scroll'");

  String get wheel => _statements.singleWhere(
    (String stmt) => stmt.startsWith('if') && stmt.contains('var _wheelLock'),
  );
  String get webtoonWheel => _statements.singleWhere(
    (String stmt) =>
        stmt.startsWith('if') && stmt.contains('var WEBTOON_FINE_WHEEL_PX'),
  );

  String branch(String condition) {
    final Match match = RegExp(
      r'\bif\s*\(\s*' + RegExp.escape(condition) + r'\s*\)\s*\{',
    ).allMatches(_masked).single;
    return maskJsComments(
      balancedBlockFrom(script, match.start, lexicon: SourceLexicon.js),
    );
  }
}
