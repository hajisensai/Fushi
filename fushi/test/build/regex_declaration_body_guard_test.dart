import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_source_regex_scan.dart';
import 'regex_dart_source_capture_ledger.dart';

/// 源码守卫不许再拿正则从 **Dart 源码原文**里抠东西（复审 #4778、#4785）：
///
/// ```dart
/// RegExp(r'void dispose\(\) \{(.*?)\n  \}', dotAll: true).firstMatch(src)!.group(1)
/// RegExp(r'final Color captionFill =([^;]*);').firstMatch(src)!.group(1)
/// RegExp('\\b$param:\\s*([\\w.]+)').allMatches(src)   // 命名实参
/// ```
///
/// 正则扫的是带注释的原文：前置一段注释掉的同名声明就先匹配到诱饵；把要求的那一行注释掉
/// （`// stillFormat: mining.stillFormat,`）照样命中，漏传不红（复审 #4785 变异实测）；
/// `\n  \}` 靠缩进猜收口；`=([^;]*);` 遇到初值里的分号就截早。Dart 源码一律改用
/// `test/helpers/dart_decl_ast.dart`（按语法树取声明 / 初值 / 命名实参 / 调用 / 语句）。
///
/// 判据认**用途**，不认 pattern 写法（`test/helpers/dart_source_regex_scan.dart`）：
/// `<re>.firstMatch / allMatches / matchAsPrefix(<text>)`，`<re>` 的 pattern 有捕获组、
/// `<text>` 是 Dart 源码——两头都按数据流追到定义：pattern 写成字面量、`+` 拼接、变量、
/// 经形参传进来都一样；文本追到读文件的路径（`.dart` 才算，`.css` / `.cpp` / `.yml` …
/// 自动不算，不用逐条豁免），形参逐个调用点绑定实参分别判。
///
/// 两档：
/// - **抠值**（锚点 `=` / `=>` / `{` / `label:` 后紧跟捕获组，[capturesValue]）：清零，
///   不设账本。追不到调用方、实际扫的是非 Dart 语料的，逐条写进 [_notDartSource]；
/// - **其余捕获**（拿正则结果断言名字 / 列表等）：同一类问题，存量按文件冻结在
///   `regex_dart_source_capture_ledger.dart`，只减不增、登记数与现状相等，按批改走
///   语法树（BUG-5766）。
///
/// [_notDartSource]：判据看不出语料是 Dart 以外（调用方在别的文件，或 Dart 文件里拼进来
/// 的 JS 语料），按「文件 → 正则原文 → 实际语料」逐条写明。
const Map<String, Map<String, String>> _notDartSource =
    <String, Map<String, String>>{
      'test/helpers/native_registry.dart': <String, String>{
        r'^(\s*)paths:\s*(.*)$':
            'YAML（workflowPathFilters 扫 workflow 触发器；调用方在别的测试文件）',
      },
      'test/lookup/sentence_extraction_test.dart': <String, String>{
        "\$field: '([^']*)'": 'JS（readReaderSources 拼进来的阅读器引擎脚本对象字段）',
      },
    };

/// 本守卫与扫描器自身（样例都在字符串里，不是调用）。
const Set<String> _self = <String>{
  'test/build/regex_declaration_body_guard_test.dart',
  'test/helpers/dart_source_regex_scan.dart',
};

void main() {
  test('判据自检：认用途不认写法', () {
    const String src = r"""
import 'dart:io';
String _read(String rel) => File(rel).readAsStringSync();
String _label(String src, String label) =>
    RegExp('\\b$label:\\s*([\\w.]+)').firstMatch(src)!.group(1)!;
String? _grab(String pattern, String src) => RegExp(pattern).firstMatch(src)?.group(1);
void main() {
  final String dart = File('lib/a.dart').readAsStringSync();
  final String css = File('assets/a.css').readAsStringSync();
  RegExp(r'label:\s*([^,]+)').firstMatch(dart);
  RegExp(r'^\s*' + 'x' + r'\s*=\s*(\S+)').firstMatch(dart);
  const String rule = r'type X = ([^;]+);';
  RegExp(rule).firstMatch(dart);
  RegExp(r'color:\s*([^;]+)').firstMatch(css);
  RegExp(r'label:\s*([^,]+)').firstMatch(buildHtml());
  RegExp(r'class (\w+)').allMatches(dart);
  RegExp(r'class \w+').allMatches(dart);
  _label(_read('lib/b.dart'), 'icon');
  _label(css, 'color');
  _grab(r'final x = ([^;]+);', dart);
  for (final File f in Directory('lib').listSync().whereType<File>()) {
    if (!f.path.endsWith('.dart')) continue;
    RegExp(r'x = (\d+)').firstMatch(f.readAsStringSync());
  }
  final RegExp re = RegExp(r'(\w+)\(');
  re.allMatches(_read('lib/c.dart'));
  RegExp(r'bytes=(\d+)').firstMatch(dart);
  RegExp(r'on="(\w+)"').firstMatch(dart);
  _cssOnly(css);
}
String _cssOnly(String s) => RegExp(r'color:\s*([^;]+)').firstMatch(s)!.group(1)!;
""";
    final List<RegexCapture> hits = dartSourceRegexCaptures(src);
    expect(
      <String>[
        for (final RegexCapture c in hits)
          '${c.line}${c.valueCapture ? ' value' : ''}',
      ],
      <String>[
        // 形参拼进 pattern 的命名实参（第 17 行传 Dart、第 18 行传 CSS，逐调用点判）。
        '4 value',
        // 经形参传进来的 pattern。
        '5 value',
        // 命名实参、`+` 拼接、存进变量的 pattern。
        '9 value',
        '10 value',
        '12 value',
        // 第 13 行 CSS、第 14 行生成的文本、第 16 行没有捕获组：都不算。
        '15',
        // for-in 里按 `.dart` 过滤的文件。
        '22 value',
        '25',
        // `key=value` 协议文本 / HTML 属性不是声明，但仍是对 Dart 原文的捕获。
        '26',
        '27',
        // 第 30 行只被传过 CSS：不算。
      ],
    );
  });

  test('test/ 下不拿正则从 Dart 源码原文抠值；其余正则捕获只减不增', () {
    final Map<String, List<RegexCapture>> found =
        <String, List<RegexCapture>>{};
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (_self.contains(path)) continue;
      final List<RegexCapture> hits = dartSourceRegexCaptures(
        e.readAsStringSync(),
      );
      if (hits.isNotEmpty) found[path] = hits;
    }
    bool exempt(String path, RegexCapture c) => c.patterns.any(
      (String p) => _notDartSource[path]?.containsKey(p) ?? false,
    );
    final List<String> problems = <String>[
      for (final MapEntry<String, List<RegexCapture>> f in found.entries)
        for (final RegexCapture c in f.value)
          if (c.valueCapture && !exempt(f.key, c))
            '${f.key}:${c.line} ${c.patterns.join(' | ')} —— 抠 Dart 源码里的值，'
                '改用 dart_decl_ast.dart（initializer / namedArgumentNodes / '
                'callsNamed / namedArgumentOf / body）',
      for (final MapEntry<String, Map<String, String>> f
          in _notDartSource.entries)
        for (final String pattern in f.value.keys)
          if (!(found[f.key] ?? const <RegexCapture>[]).any(
            (RegexCapture c) => c.valueCapture && c.patterns.contains(pattern),
          ))
            '${f.key} 的 $pattern 已不再命中，从 _notDartSource 删掉',
    ];
    final Map<String, int> counts = <String, int>{
      for (final MapEntry<String, List<RegexCapture>> f in found.entries)
        if (f.value.any((RegexCapture c) => !c.valueCapture))
          f.key: f.value.where((RegexCapture c) => !c.valueCapture).length,
    };
    for (final String path in <String>{
      ...counts.keys,
      ...regexDartSourceCaptureLedger.keys,
    }) {
      final int now = counts[path] ?? 0;
      final int was = regexDartSourceCaptureLedger[path] ?? 0;
      if (now > was) {
        problems.add(
          '$path 对 Dart 源码原文的正则捕获 $was → $now：新增的改走 '
          'dart_decl_ast.dart 的语法树查询，不许往账本里加',
        );
      } else if (now < was) {
        problems.add(
          '$path 的正则捕获已从 $was 减到 $now：把 '
          'regex_dart_source_capture_ledger.dart 里的登记数改成 $now'
          '${now == 0 ? '（删掉这一行）' : ''}',
        );
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
