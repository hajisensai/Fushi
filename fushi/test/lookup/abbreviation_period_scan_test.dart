import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';

/// 缩写句点：正文 / 弹窗 / 浏览器扩展里点 "Ph.D." 的 P，取词脚本喂给引擎的查询串只有
/// "Ph"——`.` 是 scanDelimiters 里的无条件终点。U.S. / e.g. / a.m. / Mr. 整类缩写点不到。
///
/// 行为级：用 node 真执行浮窗 selection.js 与阅读器注入脚本
/// `ReaderSelectionScripts.source()` 的 `selectFromPosition`
/// （`abbreviation_period_scan_test.js`）。无 node 时 skip。
void main() {
  test(
    'abbreviation period: forward scan keeps the period of Ph.D. / U.S. / '
    'e.g. in the lookup text (executes both selection engines via node)',
    () async {
      final String? nodeExe = _resolveNode();
      if (nodeExe == null) {
        markTestSkipped(
          'node not found on PATH; skipping JS behavior execution',
        );
        return;
      }
      final File jsTest = File('test/lookup/abbreviation_period_scan_test.js');
      expect(jsTest.existsSync(), isTrue);

      // harness 只从这个固定位置读阅读器脚本；.dart_tool 已被 gitignore。
      final File readerJs = File(
        '.dart_tool/fushi_test_scripts/abbreviation_reader_selection.js',
      );
      readerJs.parent.createSync(recursive: true);
      readerJs.writeAsStringSync(ReaderSelectionScripts.source());
      try {
        final ProcessResult result = await Process.run(
          nodeExe,
          <String>[jsTest.path],
          workingDirectory: Directory.current.path,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(
          result.exitCode,
          0,
          reason:
              'abbreviation period scan behavior test failed.\n'
              'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
        );
        expect(result.stdout.toString(), contains('all assertions passed'));
      } finally {
        readerJs.deleteSync();
      }
    },
  );
}

/// Resolve a usable `node` executable, returning null when none is on PATH.
String? _resolveNode() {
  final List<String> candidates = Platform.isWindows
      ? <String>['node.exe', 'node']
      : <String>['node'];
  for (final String name in candidates) {
    try {
      final ProcessResult probe = Process.runSync(name, <String>['--version']);
      if (probe.exitCode == 0) {
        return name;
      }
    } on ProcessException {
      // Not found; try next candidate.
    }
  }
  return null;
}
