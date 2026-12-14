import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('js bridge 日志只记录 handler、词条和载荷大小', () {
    final String source = File(
      'lib/src/lookup/global_lookup_controller.dart',
    ).readAsStringSync();

    expect(source, contains('payloadChars=\${payload.chars}'));
    expect(source, contains("term=\${payload.term ?? '-'}"));
    expect(
      source,
      isNot(contains("handler=\$handler args=\${message['args']}")),
      reason: '不能把几十万字符的词典 HTML 原样拼进日志',
    );
  });
}
