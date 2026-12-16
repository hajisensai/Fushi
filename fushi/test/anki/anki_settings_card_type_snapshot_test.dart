// 制卡卡型（AnkiSettings.cardType）随 Profile / 组合快照走（ProfileKeys.ankiSettingsToMap /
// mapToAnkiSettings）：往返不丢；卡型之前的旧快照没有这个键 = 照笔记类型的映射（null），
// 不沿用切换前的卡型。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi_anki/fushi_anki.dart';

void main() {
  test('snapshot round-trips every card type and null', () {
    for (final CardType? t in <CardType?>[null, ...CardType.values]) {
      final Map<String, String> snap = ProfileKeys.ankiSettingsToMap(
        AnkiSettings(cardType: t),
      );
      expect(snap['cardType'], t?.wire ?? '');
      final AnkiSettings back = ProfileKeys.mapToAnkiSettings(
        snap,
        const AnkiSettings(cardType: CardType.click),
      );
      expect(back.cardType, t, reason: '$t');
    }
  });

  test('old snapshot without the key → null (follow the mapping)', () {
    final Map<String, String> old = ProfileKeys.ankiSettingsToMap(
      const AnkiSettings(),
    )..remove('cardType');
    expect(
      ProfileKeys.mapToAnkiSettings(
        old,
        const AnkiSettings(cardType: CardType.audio),
      ).cardType,
      isNull,
    );
  });
}
