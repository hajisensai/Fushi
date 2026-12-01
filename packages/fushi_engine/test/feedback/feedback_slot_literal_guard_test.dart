// 反馈附件槽位名 / 个数只从 services/leaderboard/contract/feedback_wire.js 生成的
// FeedbackLimits 派生（BUG-5493 那类「Worker 收得下、客户端本机先拒」）。这里扫
// fushi_engine 的 lib/ 与 app 的反馈模块，禁止再手写槽位正则或槽位字面量。

import 'dart:io';

import 'package:test/test.dart';

/// 手写槽位个数的正则（`s[0-2]` / `f[0-2]`），任何一行出现都算。只认单个数字区间
/// `[0-<d>]`，`f[0-9a-f]` 这类十六进制字符类不算。
final List<RegExp> _slotRegExps = <RegExp>[
  RegExp(r'''[\^(|][sf]\[0-[0-9]\]'''),
];

/// 槽位字面量（`'s0'` / `'f0'` / `'v0'`、`slot == 'log'`），只在提到 slot 的行里算
/// （别处的 `'s1'` 可能是季号之类）。
final List<RegExp> _slotLiterals = <RegExp>[
  RegExp(r'''['"][sfv][0-9]['"]'''),
  RegExp(r'''slot\s*[=!]=\s*['"]log['"]'''),
];

/// 要扫的源码根（相对 packages/fushi_engine）。
const List<String> _roots = <String>[
  'lib',
  '../../fushi/lib/src/feedback',
  '../../fushi/lib/src/pages/implementations/feedback',
];

Iterable<File> _dartSources(String root) sync* {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return;
  for (final FileSystemEntity e in dir.listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.dart') && !e.path.endsWith('.g.dart')) {
      yield e;
    }
  }
}

void main() {
  test('不手写反馈附件槽位（一律引用 FeedbackLimits）', () {
    final List<String> hits = <String>[];
    final Map<String, int> scanned = <String, int>{};
    for (final String root in _roots) {
      for (final File f in _dartSources(root)) {
        scanned[root] = (scanned[root] ?? 0) + 1;
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i];
          if (line.trimLeft().startsWith('//')) continue;
          final bool mentionsSlot = line.toLowerCase().contains('slot');
          for (final RegExp re in <RegExp>[
            ..._slotRegExps,
            if (mentionsSlot) ..._slotLiterals,
          ]) {
            if (re.hasMatch(line)) hits.add('${f.path}:${i + 1}: $line');
          }
        }
      }
    }
    for (final String root in _roots) {
      expect(scanned[root] ?? 0, greaterThan(0), reason: '扫描根 $root 是空的');
    }
    expect(hits, isEmpty);
  });
}
