import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('查词日志实现不得在 UI isolate 上做同步文件操作', () {
    final String source = File(
      'lib/src/lookup/global_lookup_log.dart',
    ).readAsStringSync();

    for (final String forbidden in <String>[
      'writeAsStringSync',
      'existsSync',
      'lengthSync',
      'renameSync',
      'deleteSync',
      'openSync',
    ]) {
      expect(
        source,
        isNot(contains(forbidden)),
        reason:
            '$forbidden 属于 BUG-4046 的平台线程停泵根因；'
            '日志必须经异步队列写盘',
      );
    }
    expect(source, contains('Future<void> flushGlookupLog()'));
    expect(source, contains('unawaited(_drainQueue())'));
  });
}
