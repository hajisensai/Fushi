// tests-for-changes: fushi/windows/runner/main.cpp
// tests-for-changes: fushi/windows/runner/CMakeLists.txt
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// BUG-7101：主消息循环写成裸 `GetMessage` 时，连续出帧会把鼠标 / 键盘饿死。
/// 循环本身的行为由 windows/runner/tests/input_first_message_pump_test.cpp 验，
/// 这里只钉「主循环用的是它、且那个测试随构建执行」。
void main() {
  test('runner main loop is the input-first pump', () {
    final String code = File(
      'windows/runner/main.cpp',
    ).readAsLinesSync().map((String line) => line.split('//').first).join('\n');
    expect(code, contains('RunInputFirstMessageLoop('));
    expect(code, isNot(contains(RegExp(r'\bGetMessage[AW]?\('))));
  });

  test('the pump test runs on every Windows build', () {
    final String cmake = File(
      'windows/runner/CMakeLists.txt',
    ).readAsStringSync();
    expect(
      cmake,
      contains(
        RegExp(
          r'add_dependencies\(\$\{BINARY_NAME\} '
          r'fushi_windows_input_first_message_pump_gate\)',
        ),
      ),
    );
  });
}
