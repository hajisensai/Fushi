// tests-for-changes: fushi/test/**
// tests-for-changes: fushi/assets/popup/*

import 'dart:io';

import 'package:test/test.dart';

/// `test/` 下的 `*_test.js` / `*_test.mjs` 要由某份 Dart 测试用 node 跑起来：全量测试只收
/// `*_test.dart`，没人启动的 JS 测试永远不红。
///
/// 没有专属 Dart 测试的在这里直接跑；其余的必须有一份 Dart 测试写着它的路径（注释不算）。
const List<String> _ranHere = <String>[
  'test/lookup/popup_bridge_adapter_test.mjs',
  'test/utils/misc/popup_html_media_rewrite_test.js',
];

void main() {
  for (final String path in _ranHere) {
    test(path, () async {
      final ProcessResult r;
      try {
        r = await Process.run('node', <String>[path]);
      } on ProcessException {
        markTestSkipped('没有 node，跑不了 JS 行为测试');
        return;
      }
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    });
  }

  test('每份 JS 测试都有 Dart 测试启动它', () {
    final List<File> files = Directory(
      'test',
    ).listSync(recursive: true).whereType<File>().toList();
    String unix(File f) => f.path.replaceAll(r'\', '/');
    final String code = <String>[
      for (final File f in files)
        if (unix(f).endsWith('_test.dart'))
          for (final String line in f.readAsLinesSync())
            if (!line.trimLeft().startsWith('//')) line,
    ].join('\n');
    final List<String> orphans = <String>[
      for (final File f in files)
        if (RegExp(r'_test\.m?js$').hasMatch(f.path) &&
            !code.contains(unix(f).split('/').last))
          unix(f),
    ];
    expect(orphans, isEmpty, reason: '没有 Dart 测试启动它们，全量测试跑不到');
  });
}
