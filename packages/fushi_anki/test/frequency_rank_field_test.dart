import 'dart:io';

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:test/test.dart';

void main() {
  test('hasFrequencyRank：空与占位数不算有词频', () {
    for (final String? none in <String?>[
      null,
      '',
      '  ',
      kFrequencyRankPlaceholder,
      ' $kFrequencyRankPlaceholder ',
    ]) {
      expect(hasFrequencyRank(none), isFalse, reason: '$none');
    }
    for (final String rank in <String>['1', '1234', '99999999']) {
      expect(hasFrequencyRank(rank), isTrue, reason: rank);
    }
  });

  test('占位数在写卡的弹窗、卡片样式与这里是同一个值', () {
    final String popup = File(
      '../../tools/popup/src/00-core.js',
    ).readAsStringSync();
    final String written = RegExp(
      r"DEFAULT_HARMONIC_RANK\s*=\s*'?(\d+)'?",
    ).firstMatch(popup)!.group(1)!;
    expect(written, kFrequencyRankPlaceholder);

    final Iterable<String?> styled = RegExp(r'data-fc-rank="(\d+)"')
        .allMatches(File('templates/fushi_card/styling.css').readAsStringSync())
        .map((RegExpMatch m) => m.group(1));
    expect(styled, isNotEmpty);
    expect(styled.toSet(), <String>{kFrequencyRankPlaceholder});
  });
}
