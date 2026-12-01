import 'package:flutter_test/flutter_test.dart';

/// 阅读器 WebView 事件在 Dart 侧的落地代码，给源码守卫用（G3）。
///
/// 事件不再各自 `addJavaScriptHandler(handlerName: …, callback: …)`：两个表面（正文 /
/// 歌词）的 [ReaderJsRouter] 解码后交给页面的 `_onBodyJsEvent` / `_onLyricsJsEvent`，按
/// [ReaderJsEvent] 子类 `switch`。守卫要看「某事件的处理体」，就取它在这些 switch 里的
/// `case` 分支，外加分支委托出去的 `_onXxx(` 落地方法（只把处理体挪出去的那一层）。
///
/// 另一个表面上那串 `case A() || B() …: return null;`（本表面不注册的事件）不算处理体。
List<String> readerJsEventCaseBodies(String code, String eventClass) {
  final RegExp head = RegExp(
    r'\bcase ((?:[A-Z]\w*\(\)\s*\|\|\s*)*)' +
        RegExp.escape(eventClass) +
        r'\(\)((?:\s*\|\|\s*[A-Z]\w*\(\))*):',
  );
  final List<String> out = <String>[];
  for (final RegExpMatch m in head.allMatches(code)) {
    final int end = _caseEnd(code, m.end);
    final String body = code.substring(m.start, end);
    final bool alternatives =
        m.group(1)!.isNotEmpty || m.group(2)!.trim().isNotEmpty;
    final String statements = code.substring(m.end, end).trim();
    if (alternatives && statements == 'return null;') continue;
    out.add(body + _delegates(code, body));
  }
  return out;
}

/// [readerJsEventCaseBodies] 的单处版本：事件只在一个表面落地时用；找不到直接判红。
String readerJsEventCaseBody(String code, String eventClass) {
  final List<String> bodies = readerJsEventCaseBodies(code, eventClass);
  expect(
    bodies,
    isNotEmpty,
    reason: 'no `case $eventClass():` in the reader event switches',
  );
  return bodies.first;
}

int _caseEnd(String code, int from) {
  final int nextCase = code.indexOf('\n      case ', from);
  final int switchEnd = code.indexOf('\n    }\n', from);
  if (nextCase < 0) return switchEnd < 0 ? code.length : switchEnd;
  if (switchEnd < 0) return nextCase;
  return nextCase < switchEnd ? nextCase : switchEnd;
}

/// 分支体里调用的 `_onXxx(` 落地方法的方法体（类成员缩进两格）。
String _delegates(String code, String body) {
  final StringBuffer out = StringBuffer();
  final Set<String> seen = <String>{};
  for (final RegExpMatch call in RegExp(
    r'\b(_on[A-Z]\w*)\(',
  ).allMatches(body)) {
    final String name = call.group(1)!;
    if (!seen.add(name)) continue;
    final RegExpMatch? decl = RegExp(
      r'\n  [\w<>?][\w<>?, ]* ' + RegExp.escape(name) + r'\(',
    ).firstMatch(code);
    if (decl == null) continue;
    final int end = code.indexOf('\n  }\n', decl.start);
    out
      ..write('\n')
      ..write(code.substring(decl.start, end < 0 ? code.length : end));
  }
  return out.toString();
}
