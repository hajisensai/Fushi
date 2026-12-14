import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 反馈 fvCxyVxE9l：没人要的句子音频不抽。判据 = 没选「不要音频」且落点有字段引用
/// `{sentence-audio}`；落点读不到映射（卡在别的设备上建）时当作要。
void main() {
  group('BaseAnkiRepository.wantsSentenceAudio', () {
    test('没有字段引用 {sentence-audio} → 不要', () async {
      final _Repo repo = _Repo(const <String, String>{
        'Sentence': '{sentence}',
        'Word': '{expression}',
      });
      expect(await repo.wantsSentenceAudio(), isFalse);
    });

    test('有字段引用 → 要；「不要音频」覆盖项永远压过', () async {
      final _Repo repo = _Repo(const <String, String>{
        'SentenceAudio': '{sentence-audio}',
      });
      expect(await repo.wantsSentenceAudio(), isTrue);
      expect(
        await repo.wantsSentenceAudio(
          overrides: const MiningRequestOverrides(omitAudio: true),
        ),
        isFalse,
      );
    });

    test('「高级制卡」字段模板给已有字段写 {sentence-audio} → 这一张要', () async {
      final _Repo repo = _Repo(const <String, String>{'Meaning': '{glossary}'});
      expect(await repo.wantsSentenceAudio(), isFalse);
      expect(
        await repo.wantsSentenceAudio(
          overrides: const MiningRequestOverrides(
            fieldTemplates: <String, String>{'Meaning': '{sentence-audio}'},
          ),
        ),
        isTrue,
      );
    });

    test('落点读不到映射（null）→ 当作要', () async {
      expect(await _Repo(null).wantsSentenceAudio(), isTrue);
    });
  });
}

class _Repo extends BaseAnkiRepository {
  _Repo(this.mappings);

  final Map<String, String>? mappings;

  @override
  Future<Map<String, String>?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
  }) async => mappings == null
      ? null
      : AnkiSettings(
          fieldMappings: mappings!,
        ).forRequest(overrides).fieldMappings;

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('unused');

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => MineOutcome.failure('unused');

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => true;

  @override
  Future<bool> createDeck(String name) async => true;
}
