// tests-for-changes: fushi/test/pages/*
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 守卫：`test/pages/` 下跑真 popup.js 的 node 测试只经共享宿主
/// `_popup_dom_host.js` 装载，不再各自复制一份假 DOM + 沙盒。
///
/// 起因（PR #4679 复审）：同一套 ~100 行宿主（makeElement / makeSandbox / loadPopup）被逐字
/// 复制进十几个 popup_*_test.js，SonarCloud 的 new_duplicated_lines_density 门（限 3%）
/// 每碰一份就红；改宿主语义（如补 replaceWith）也得改 N 份。现在全部是宿主的选项。
///
/// 判据（文本扫描，作用于 test/pages/*.js，宿主自己除外）：
/// - 自建 vm 上下文（`vm.createContext` / `vm.runInNewContext` / `new vm.Script`）——装载
///   只许在宿主里做；在宿主装好的沙盒里 `vm.runInContext('fn()', sandbox)` 调函数不算。
/// - 自己读 popup 资源源码（`assets/popup/popup.js`、`dict-media.js` 路径）。
/// - 自己定义假 DOM 工厂（`function makeElement` / `makeSandbox` / `mkEl` / `mkText` /
///   `miniNode`）。
///
/// 边界：只看 test/pages/。其它目录的 popup 测试（dictionary/、anki/、reader/、lookup/、
/// utils/misc/）是另几套宿主，收编登记在 BUG-5652。
void main() {
  final Directory pages = Directory(p.join('test', 'pages'));

  final Map<String, RegExp> rules = <String, RegExp>{
    '自建 vm 上下文': RegExp(
      r'vm\s*\.\s*(createContext|runInNewContext)\s*\(|new\s+vm\s*\.\s*Script\b',
    ),
    '自读 popup 源码': RegExp(
      r'''assets/popup/(popup|dict-media)\.js|['"](popup|dict-media)\.js['"]''',
    ),
    '自建假 DOM 工厂': RegExp(
      r'function\s+(makeElement|makeSandbox|mkEl|mkText|miniNode|makeTextNode)\s*\(',
    ),
  };

  List<String> violations(String source) => <String>[
    for (final MapEntry<String, RegExp> rule in rules.entries)
      if (rule.value.hasMatch(source)) rule.key,
  ];

  test('test/pages 的 popup node 测试只经 _popup_dom_host.js 装载', () {
    final List<File> tests = pages
        .listSync()
        .whereType<File>()
        .where(
          (File f) =>
              f.path.endsWith('.js') &&
              p.basename(f.path) != '_popup_dom_host.js',
        )
        .toList();
    // 规模哨兵：判据因目录挪动整体失效时不许空过。
    expect(tests.length, greaterThanOrEqualTo(20), reason: '实测 24 个');
    final List<String> found = <String>[
      for (final File f in tests)
        for (final String rule in violations(f.readAsStringSync()))
          '${p.basename(f.path)}: $rule',
    ];
    expect(found, isEmpty, reason: '改用 _popup_dom_host.js 的 loadPopup 选项');
    final List<String> users = <String>[
      for (final File f in tests)
        if (f.readAsStringSync().contains('_popup_dom_host'))
          p.basename(f.path),
    ];
    expect(users.length, tests.length, reason: '每个 popup node 测试都经共享宿主');
  });

  test('宿主本身是唯一装载点', () {
    final String host = File(
      p.join(pages.path, '_popup_dom_host.js'),
    ).readAsStringSync();
    expect(host, contains('vm.createContext(sandbox)'));
    expect(host, contains("'dict-media.js'"));
    expect(host, contains('function makeElement('));
  });

  group('判据自检（复审列出的复制写法都要红）', () {
    const Map<String, String> mutants = <String, String>{
      'vm.createContext(sandbox);': '自建 vm 上下文',
      'vm.runInNewContext(src, ctx);': '自建 vm 上下文',
      'new vm.Script(source)': '自建 vm 上下文',
      "path.resolve(__dirname, '../../assets/popup/popup.js')": '自读 popup 源码',
      "path.join(dir, 'dict-media.js')": '自读 popup 源码',
      'function makeElement(tag) {}': '自建假 DOM 工厂',
      'function makeSandbox(opts) {}': '自建假 DOM 工厂',
      'function mkEl(tag) {}': '自建假 DOM 工厂',
      'function miniNode(type, tag, text) {}': '自建假 DOM 工厂',
    };
    mutants.forEach((String source, String rule) {
      test(source, () => expect(violations(source), contains(rule)));
    });

    test('经宿主的正常写法不误报', () {
      expect(
        violations(
          "const { loadPopup } = require('./_popup_dom_host.js');\n"
          "const sb = loadPopup({ exports: 'build: buildKanjiCards' });\n"
          "vm.runInContext('window.__fushiResetPopupScroll()', sb);\n"
          "const card = sb.document.createElement('div');",
        ),
        isEmpty,
      );
    });
  });
}
