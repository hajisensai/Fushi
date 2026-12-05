// tests-for-changes: fushi/test/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/literal_slice_scan.dart';

/// test/ 下不再新写「按文本锚切片」的源码守卫（BUG-5876）。
///
/// `src.substring(start, src.indexOf('\n  void next', start))` 把被测成员的右边界钉在
/// 「它后面紧挨着谁」上：成员拆到别的 host / controller、邻居改名、中间插进新成员，切片就
/// 切错，拆一次红一片（架构重构第二轮收口为这类红修了 11 个提交）。Dart 源码一律用
/// `test/helpers/dart_decl_ast.dart` 的 `DartSource.library(...)` 按「类型 + 成员名」取
/// （跨 `part`、找不到就红并列出 `lib/` 下的新落点）；非 Dart 语料用 `source_guard.dart`
/// 的 `methodBody`（花括号配对）。判据见 `test/helpers/literal_slice_scan.dart`。
///
/// 存量按文件冻结在 [_baselinePath]，**只减不增**：
/// - 文件里的切片比基线多（含不在基线里的新文件）→ 红，改用上面的工具；
/// - 比基线少 → 也红，把基线下调到实际数（不留余量，免得后来者悄悄用掉）；
/// - 基线里的文件已不存在 → 红，删掉那一行。
const String _baselinePath = 'test/build/literal_slice_baseline.tsv';

Map<String, int> _readBaseline() => <String, int>{
  for (final String line in File(_baselinePath).readAsLinesSync())
    if (line.trim().isNotEmpty && !line.startsWith('#'))
      line.split('\t')[0]: int.parse(line.split('\t')[1]),
};

void main() {
  test('判据自检：认得按文本锚切出的右边界，不误伤按行切、配对切与固定参数', () {
    const String src = r'''
void a(String src) {
  final int start = src.indexOf('void foo(');
  final String body = src.substring(start, src.indexOf('\n  void bar', start)); // HIT
  final int end = src.indexOf('\n  }\n', start);
  final String b2 = src.substring(start, end); // HIT
  final int e3 = src.indexOf(RegExp(r'\nclass\s'), start);
  final String b3 = src.substring(start, e3 < 0 ? src.length : e3); // HIT
  int e4 = -1;
  e4 = src.lastIndexOf('Future<', start);
  final int e5 = e4 + 1;
  final String b4 = src.substring(start, e5); // HIT
  final String line = src.substring(start, src.indexOf('\n', start));
  final int slash = src.lastIndexOf('/');
  final String dir = src.substring(0, slash + 1);
  final String rest = src.substring(start);
  final String window = src.substring(start, start + 800);
  int depth = 0;
  int close = start;
  for (int i = start; i < src.length; i++) {
    if (src[i] == '}' && --depth == 0) { close = i; break; }
  }
  final String braced = src.substring(start, close + 1);
}
String slice(String src, int from, int to) => src.substring(from, to);
String mixed(String src) {
  final int end = 10;
  final String Function() f = () {
    final int end = src.indexOf('xyz');
    return src.substring(0, end); // HIT
  };
  return src.substring(0, end);
}
String loops(String src, String name) {
  final int sig = src.indexOf(name);
  for (int i = src.indexOf('(x', sig); i < 0; i++) {}
  final int open = src.indexOf('{', sig);
  for (int i = open; i < src.length; i++) {
    if (src[i] == '}') return src.substring(open, i + 1);
  }
  final int tail = src.indexOf('later');
  return src.substring(open, tail); // HIT
}
''';
    final List<int> hits = literalAnchoredSliceLines(src);
    final List<int> expected = <int>[
      for (final (int i, String l) in src.split('\n').indexed)
        if (l.contains('// HIT')) i + 1,
    ];
    expect(hits, expected);
  });

  test('test/ 下按文本锚切片的存量只减不增（新守卫用 DartSource / methodBody）', () {
    final Map<String, int> baseline = _readBaseline();
    final Map<String, int> actual = <String, int>{};
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      final int n = literalAnchoredSliceLines(e.readAsStringSync()).length;
      if (n > 0) actual[path] = n;
    }
    final List<String> problems = <String>[
      for (final String path in <String>{...actual.keys, ...baseline.keys})
        if ((actual[path] ?? 0) > (baseline[path] ?? 0))
          '$path：按文本锚切片 ${actual[path]} 处，基线 ${baseline[path] ?? 0}'
              '（行 ${literalAnchoredSliceLines(File(path).readAsStringSync()).join(', ')}）'
              '——改用 DartSource.library(...).bodyCode / declarationCode / typeCode'
        else if ((actual[path] ?? 0) < (baseline[path] ?? 0))
          '$path：实际 ${actual[path] ?? 0} 处，基线 ${baseline[path]}'
              '——把 $_baselinePath 这一行下调到实际数（为 0 就删掉）',
    ]..sort();
    expect(problems, isEmpty, reason: problems.join('\n'));
    expect(actual, isNotEmpty, reason: '一处都没扫到：工作目录不是 fushi/？');
  });
}
