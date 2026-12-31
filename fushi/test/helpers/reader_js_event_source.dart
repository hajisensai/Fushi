import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dart_decl_ast.dart';

/// 阅读器 WebView 事件在 Dart 侧的落地代码，给源码守卫用（G3）。
///
/// 事件不再各自 `addJavaScriptHandler(handlerName: …, callback: …)`：两个表面（正文 /
/// 歌词）的 [ReaderJsRouter] 解码后交给页面的 `_onBodyJsEvent` / `_onLyricsJsEvent`，按
/// [ReaderJsEvent] 子类 `switch`。守卫要看「某事件的处理体」，就取它在这些 switch 里的
/// `case` 分支，外加分支委托出去的 `_onXxx(` 落地方法（只把处理体挪出去的那一层）。
///
/// 另一个表面上那串 `case A() || B() …: return null;`（本表面不注册的事件）不算处理体。
List<String> readerJsEventCaseBodies(String code, String eventClass) {
  final DartSource src = DartSource(code);
  if (src.units.every((CompilationUnit u) => u.declarations.isEmpty)) {
    fail('readerJsEventCaseBodies 要整份源码：方法体片段解析不出声明，永远找不到 case');
  }
  final List<String> out = <String>[];
  for (final CompilationUnit unit in src.units) {
    for (final SwitchPatternCase branch in nodesOf<SwitchPatternCase>(unit)) {
      final DartPattern pattern = branch.guardedPattern.pattern;
      if (!_patternMatchesEvent(pattern, eventClass)) continue;
      final bool alternatives = pattern is LogicalOrPattern;
      final bool returnsNullOnly =
          branch.statements.length == 1 &&
          branch.statements.single is ReturnStatement &&
          (branch.statements.single as ReturnStatement).expression
              is NullLiteral;
      if (alternatives && returnsNullOnly) continue;
      final String body = src.code(branch);
      out.add(body + _delegates(src, branch));
    }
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

bool _patternMatchesEvent(DartPattern pattern, String eventClass) {
  if (pattern is LogicalOrPattern) {
    return _patternMatchesEvent(pattern.leftOperand, eventClass) ||
        _patternMatchesEvent(pattern.rightOperand, eventClass);
  }
  if (pattern is ParenthesizedPattern) {
    return _patternMatchesEvent(pattern.pattern, eventClass);
  }
  if (pattern is ObjectPattern) {
    return pattern.type.name.lexeme == eventClass;
  }
  return false;
}

/// 分支体里调用的 `_onXxx(` 落地方法的方法体。
String _delegates(DartSource src, SwitchPatternCase branch) {
  final StringBuffer out = StringBuffer();
  final Set<String> seen = <String>{};
  final RegExp delegateName = RegExp(r'^_on[A-Z]\w*$');
  for (final MethodInvocation call in nodesOf<MethodInvocation>(branch)) {
    final String name = call.methodName.name;
    if (!delegateName.hasMatch(name) || !seen.add(name)) continue;
    final List<AstNode> decls = src.functionsNamed(name);
    if (decls.isEmpty) continue;
    out
      ..write('\n')
      ..write(src.code(decls.first));
  }
  return out.toString();
}
