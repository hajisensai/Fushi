import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

/// 源码守卫不许再用「正则从原文取花括号体」（复审 #4778）：
///
/// ```dart
/// RegExp(r'void dispose\(\) \{(.*?)\n  \}', dotAll: true).firstMatch(src)!.group(1)
/// ```
///
/// 正则从原文起扫：前置一段注释掉的同名声明就先匹配到诱饵；取出的体带着注释，把要求的
/// 那一行注释掉 `contains` 照样命中；`\n  \}` 靠缩进猜收口。Dart 源码一律改用
/// `test/helpers/dart_decl_ast.dart`（按语法树取声明 / 语句 / 赋值）或
/// `test/helpers/source_guard.dart` 的 `methodBody` / `topLevelFunctionBody`（词法配对、
/// 返回的体已掩掉注释）。
///
/// 判据：`test/` 下 `RegExp(...)` 的首个实参是字符串字面量，且含「`\{` 后紧跟惰性任意
/// 捕获组」（`\{(.*?)`、`\{([\s\S]*?)`）——这正是「抓一段花括号体」的写法。
///
/// [_nonDart]：被扫的是**非 Dart** 语料（C++ / TypeScript / Rust / pbxproj / CSS），
/// Dart 的 AST 帮不上，逐条写明语言（剩余风险登记在 BUG-5760）；另有一条是守卫自己的变异
/// 夹具（拿正则改写语料造旧写法，不读取体做断言）。新增条目必须属于这两类之一。
const Map<String, String> _nonDart = <String, String>{
  'test/build/linux_floating_lyric_runner_guard_test.dart': 'C++（runner 动作表）',
  'test/build/music_plugin_sdk_sync_guard_test.dart': 'TypeScript（插件 SDK d.ts）',
  'test/build/tracking_plugin_sdk_sync_guard_test.dart':
      'TypeScript d.ts + Rust（valid_site_id）',
  'test/dictionary/fushidicts_ios_packaging_guard_test.dart': 'Xcode pbxproj',
  'test/pages/popup_layout_width_columns_test.dart': 'CSS',
  // 不是取体断言：守卫自己的变异夹具，用正则把语料改写成「旧写法」再看守卫红不红。
  'test/build/native_always_no_fallback_guard_test.dart':
      '变异夹具（改写 app_model.dart 造旧写法，不读取体做断言）',
};

final RegExp _braceBodyCapture = RegExp(r'\\\{\((?:\.\*\?|\[\\s\\S\]\*\?)\)');

/// [source] 里「正则抓花括号体」的 `RegExp(` 所在行。
List<int> braceBodyRegexLines(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _Finder finder = _Finder();
  unit.accept(finder);
  return <int>[
    for (final AstNode n in finder.found)
      unit.lineInfo.getLocation(n.offset).lineNumber,
  ];
}

class _Finder extends RecursiveAstVisitor<void> {
  final List<AstNode> found = <AstNode>[];

  void _check(AstNode node, String name, ArgumentList args) {
    if (name != 'RegExp' || args.arguments.isEmpty) return;
    final Argument first = args.arguments.first;
    if (first is StringLiteral) {
      final String? value = first.stringValue;
      if (value != null && _braceBodyCapture.hasMatch(value)) found.add(node);
    }
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _check(node, node.constructorName.type.name.lexeme, node.argumentList);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null) {
      _check(node, node.methodName.name, node.argumentList);
    }
    super.visitMethodInvocation(node);
  }
}

void main() {
  test('判据自检', () {
    const String src = r"""
final a = RegExp(r'void dispose\(\) \{(.*?)\n  \}', dotAll: true);
final b = RegExp(r'html\s*\{([\s\S]*?)\}');
final c = RegExp(r'regs\[\]\s*=\s*\{([^}]*)\}');
// final d = RegExp(r'void f\(\) \{(.*?)\n\}');
""";
    expect(braceBodyRegexLines(src), <int>[1, 2]);
  });

  test('test/ 下的 Dart 源码守卫不用正则抓花括号体', () {
    final Map<String, List<int>> found = <String, List<int>>{};
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (path == 'test/build/regex_declaration_body_guard_test.dart') continue;
      final List<int> lines = braceBodyRegexLines(e.readAsStringSync());
      if (lines.isNotEmpty) found[path] = lines;
    }
    final List<String> problems = <String>[
      for (final MapEntry<String, List<int>> f in found.entries)
        if (!_nonDart.containsKey(f.key))
          '${f.key}:${f.value.join(',')} —— 改用 dart_decl_ast.dart / methodBody',
      for (final String stale in _nonDart.keys)
        if (!found.containsKey(stale)) '$stale 已不再命中，从 _nonDart 删掉',
    ];
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
