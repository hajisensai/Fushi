// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

/// BUG-5874 守卫：阅读器面板组件库只有一份（`reader_panel_chrome_kit.dart`）。
///
/// 曾有两份同名组件库（`reader_panel_kit.dart` 与 chrome kit），同名的
/// ReaderPanelCard / Tabs / Progress / Header / SectionLabel / QuoteCard / Empty
/// 两边外观与接口各走各的。2026-12-06 拍板以 chrome kit 为准合一；这里防止再分叉：
///
///  1. 旧文件不许复活；
///  2. chrome kit 里声明的每个公开类型 / 顶层函数 / 常量，`lib/` 下别的文件不许再
///     声明同名的一份（要改外观就改 kit 本身，要新变体就在 kit 里加参数）；
///  3. `lib/src/reader/` 下同名公开类型只许一份声明（按名去重）。
const String _kit = 'lib/src/reader/reader_panel_chrome_kit.dart';

String _rel(File f) => f.path.replaceAll(r'\', '/');

Iterable<File> _libDartFiles() => Directory('lib')
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart'))
    .where((File f) => !f.path.endsWith('.g.dart'));

/// 顶层类型声明的名字（class / enum / mixin / typedef / extension type，语法树取，
/// 注释里的同名文本不算）。
List<String> _typeNames(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  return <String>[
    for (final CompilationUnitMember m in unit.declarations)
      ?switch (m) {
        ClassDeclaration() => m.namePart.typeName.lexeme,
        EnumDeclaration() => m.namePart.typeName.lexeme,
        MixinDeclaration() => m.name.lexeme,
        ExtensionTypeDeclaration() => m.namePart.typeName.lexeme,
        TypeAlias() => m.name.lexeme,
        _ => null,
      },
  ].where((String n) => RegExp(r'^[A-Z]').hasMatch(n)).toList();
}

/// 顶层函数 / 变量 / getter 里 `reader*` / `kReader*` 开头的名字（语法树取）。
List<String> _topLevelValueNames(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  return <String>[
        for (final CompilationUnitMember m in unit.declarations)
          if (m is FunctionDeclaration)
            m.name.lexeme
          else if (m is TopLevelVariableDeclaration)
            for (final VariableDeclaration v in m.variables.variables)
              v.name.lexeme,
      ]
      .where((String n) => n.startsWith('reader') || n.startsWith('kReader'))
      .toList();
}

Set<String> _declaredNames(String source) => <String>{
  for (final String n in _typeNames(source))
    if (!n.startsWith('_')) n,
  ..._topLevelValueNames(source),
};

void main() {
  test('旧组件库 reader_panel_kit.dart 不许复活', () {
    expect(
      File('lib/src/reader/reader_panel_kit.dart').existsSync(),
      isFalse,
      reason: 'BUG-5874：面板组件只在 $_kit 定义一次',
    );
  });

  test('chrome kit 的公开组件在 lib/ 别处没有同名的第二份', () {
    final Set<String> kitNames = _declaredNames(File(_kit).readAsStringSync());
    // 自检：守卫真的认出了 kit 里的组件，而不是空集合放行。
    expect(
      kitNames,
      containsAll(<String>[
        'ReaderPanelCard',
        'ReaderPanelTabs',
        'ReaderPanelTab',
        'ReaderPanelProgress',
        'ReaderPanelHeader',
        'ReaderPanelSectionLabel',
        'ReaderQuoteCard',
        'ReaderPanelEmpty',
        'ReaderShapeBadge',
        'ReaderBadgeShape',
        'readerHighlightSpans',
        'readerBadgeShapeBorder',
      ]),
    );
    final List<String> offenders = <String>[];
    for (final File f in _libDartFiles()) {
      final String rel = _rel(f);
      if (rel == _kit) continue;
      final Set<String> clash = _declaredNames(
        f.readAsStringSync(),
      ).intersection(kitNames);
      for (final String name in clash) {
        offenders.add('$rel 重复声明 $name');
      }
    }
    expect(offenders, isEmpty, reason: '同名组件只留 $_kit 一份（BUG-5874）');
  });

  test('lib/src/reader/ 下同名公开类型只许一份声明', () {
    final Map<String, List<String>> owners = <String, List<String>>{};
    for (final File f in _libDartFiles()) {
      final String rel = _rel(f);
      if (!rel.startsWith('lib/src/reader/')) continue;
      for (final String name in _typeNames(f.readAsStringSync())) {
        (owners[name] ??= <String>[]).add(rel);
      }
    }
    final Map<String, List<String>> dup = <String, List<String>>{
      for (final MapEntry<String, List<String>> e in owners.entries)
        if (e.value.length > 1) e.key: e.value,
    };
    expect(dup, isEmpty);
  });
}
