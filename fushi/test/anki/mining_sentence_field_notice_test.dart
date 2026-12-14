import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/mining_sentence_field_notice.dart';
import 'package:fushi_anki/fushi_anki_core.dart';

import '../../tool/i18n_source.dart';

/// PR #5223 审查：阅读器「句子没有字段接」的诊断此前只有一条写死 Anki 的文案，改读复习
/// 映射后对挖到复习的用户既指错对象（「your Anki note type」）又给错指引（「Create Lapis
/// deck」）。文案按映射出自哪一处选。
void main() {
  const Map<String, String> noSentence = <String, String>{
    'Word': '{expression}',
  };

  test('落复习：用复习文案', () {
    expect(
      unmappedSentenceFieldNotice(
        const MiningFieldMappings(
          store: MiningCardStore.review,
          byField: noSentence,
        ),
      ),
      t.card_mined_unmapped_sentence_field_review,
    );
  });

  test('落 Anki：沿用 Anki 文案', () {
    expect(
      unmappedSentenceFieldNotice(
        const MiningFieldMappings(
          store: MiningCardStore.anki,
          byField: noSentence,
        ),
      ),
      t.card_mined_unmapped_sentence_field,
    );
  });

  test('有字段接句子 / 没有任何映射 / 无法判定：不提示', () {
    for (final MiningCardStore store in MiningCardStore.values) {
      expect(
        unmappedSentenceFieldNotice(
          MiningFieldMappings(
            store: store,
            byField: const <String, String>{'Sentence': '{sentence}'},
          ),
        ),
        isNull,
      );
      expect(
        unmappedSentenceFieldNotice(
          MiningFieldMappings(store: store, byField: const <String, String>{}),
        ),
        isNull,
      );
    }
    expect(unmappedSentenceFieldNotice(null), isNull);
  });

  test('复习文案在每种语言里都不提 Anki、不指「Lapis 卡组」', () {
    for (final String language in appI18nLocales()) {
      final String text = appI18nTable(
        language,
      )['card_mined_unmapped_sentence_field_review']!;
      expect(text, isNot(contains('Anki')), reason: language);
      expect(text, isNot(contains('Lapis')), reason: language);
      expect(text, contains('{sentence}'), reason: language);
    }
  });

  test('阅读器的诊断经 unmappedSentenceFieldNotice 选文案，不自己写死某一条', () {
    final String src = File(
      'lib/src/pages/implementations/reader_fushi/mining.part.dart',
    ).readAsStringSync();
    expect(src, contains('unmappedSentenceFieldNotice('));
    expect(src.contains('t.card_mined_unmapped_sentence_field'), isFalse);
  });
}
