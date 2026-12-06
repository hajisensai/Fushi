// tests-for-changes: fushi/lib/**

import 'dart:io';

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

final RegExp _typeDecl = RegExp(
  r'^(?:(?:abstract|base|final|sealed|interface|mixin)\s+)*'
  r'(?:class|enum|mixin|typedef|extension\s+type)\s+([A-Z]\w*)',
  multiLine: true,
);

/// 顶层函数 / 常量 / getter（行首无缩进、非 import / export / part）。
final RegExp _topLevelValue = RegExp(
  r'^(?!\s)'
  r'(?!import |export |part |library|class |enum |mixin |typedef |abstract |'
  r'final class |sealed |base |interface |extension )'
  r'(?:const\s+|final\s+)?[\w<>?, ]+?\s+((?:reader|kReader)\w*)\s*(?:\(|=)',
  multiLine: true,
);

String _rel(File f) => f.path.replaceAll(r'\', '/');

Iterable<File> _libDartFiles() => Directory('lib')
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart'))
    .where((File f) => !f.path.endsWith('.g.dart'));

Set<String> _declaredNames(String source) => <String>{
  for (final RegExpMatch m in _typeDecl.allMatches(source))
    if (!m.group(1)!.startsWith('_')) m.group(1)!,
  for (final RegExpMatch m in _topLevelValue.allMatches(source)) m.group(1)!,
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
      for (final RegExpMatch m in _typeDecl.allMatches(f.readAsStringSync())) {
        final String name = m.group(1)!;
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
