import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/decimal_input.dart';
import 'package:fushi/src/utils/misc/jump_history.dart';

void main() {
  test('逗号与点（含全角）是同一个小数分隔符', () {
    for (final String raw in <String>[
      '0.125',
      '0,125',
      ' .125 ',
      ',125',
      '０．１２５',
      '0，125',
    ]) {
      expect(parseDecimalInput(raw), 0.125, reason: raw);
    }
    expect(parseDecimalInput('3'), 3);
    expect(parseDecimalInput('3.'), 3);
  });

  test('认不准的写法一律拒绝，不猜', () {
    for (final String raw in <String>[
      '',
      '.',
      '1,234.5',
      '1.2.3',
      '-1',
      '1e3',
      '3s',
      'NaN',
    ]) {
      expect(parseDecimalInput(raw), isNull, reason: raw);
    }
  });

  test('输入框文本不带多余的 0', () {
    expect(formatDecimalInput(3.0, decimals: 3), '3');
    expect(formatDecimalInput(30, decimals: 3), '30');
    expect(formatDecimalInput(0.125, decimals: 3), '0.125');
    expect(formatDecimalInput(1.5, decimals: 3), '1.5');
    expect(formatDecimalInput(100, decimals: 0), '100');
  });

  test('小数步进的位置读数带毫秒', () {
    expect(formatJumpHistoryTimeMs(65125), '1:05.125');
    expect(formatJumpHistoryTimeMs(3600007), '1:00:00.007');
    expect(formatJumpHistoryTimeMs(-1), '0:00.000');
  });
}
