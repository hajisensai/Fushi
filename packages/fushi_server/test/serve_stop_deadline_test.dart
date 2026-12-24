import 'dart:io';

import 'package:test/test.dart';

import 'support/compiled_script.dart';

/// `serve` 停机的总时限（serve_stop_deadline.dart）：卡住的停机到点以约定的退出码结束，
/// 正常收完的不受影响、也不被计时拖住。
void main() {
  final CompiledDartScript script = compiledDartScript(
    'test/support/hung_shutdown.dart',
  );

  for (final String kind in <String>['hang', 'block']) {
    test('$kind：到点以给定的退出码结束', () async {
      final ProcessResult r = await script.run(<String>[kind, '200']);
      expect(r.exitCode, 10);
      expect(r.stderr, isNotEmpty);
    });
  }

  test('正常收完：用自己的退出码，不等时限', () async {
    // 时限远长于用例超时：真等它就是超时失败。
    final ProcessResult r = await script.run(<String>['done', '3600000']);
    expect(r.exitCode, 3);
  });
}
