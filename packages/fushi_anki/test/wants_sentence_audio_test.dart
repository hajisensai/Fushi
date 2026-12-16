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

    // PR #5223 审查：覆写按被覆写笔记自己的类型渲染，判据也必须按它问。
    test('写进现存笔记（into）→ 按那条笔记的映射判，不按落点的', () async {
      final _Repo repo = _Repo(const <String, String>{'Word': '{expression}'})
        ..existing[7] = const <String, String>{
          'SentenceAudio': '{sentence-audio}',
        }
        ..existing[8] = const <String, String>{'Word': '{expression}'};
      expect(await repo.wantsSentenceAudio(), isFalse);
      expect(
        await repo.wantsSentenceAudio(
          into: const ExistingNoteTarget.note(
            AnkiNoteHandle(collection: 'c', noteId: 7),
          ),
        ),
        isTrue,
      );
      expect(
        await repo.wantsSentenceAudio(
          into: const ExistingNoteTarget.note(
            AnkiNoteHandle(collection: 'c', noteId: 8),
          ),
        ),
        isFalse,
      );
      expect(
        await repo.wantsSentenceAudio(
          overrides: const MiningRequestOverrides(omitAudio: true),
          into: const ExistingNoteTarget.note(
            AnkiNoteHandle(collection: 'c', noteId: 7),
          ),
        ),
        isFalse,
      );
      // 要写的笔记读不到 → 无法判定，当作要。
      expect(
        await repo.wantsSentenceAudio(
          into: const ExistingNoteTarget.note(
            AnkiNoteHandle(collection: 'c', noteId: 9),
          ),
        ),
        isTrue,
      );
    });

    test('Anki 后端：覆写按设置里的映射渲染，带不带 into 都读设置，答案标明落在 Anki', () async {
      final _SettingsRepo repo = _SettingsRepo(const <String, String>{
        'SentenceAudio': '{sentence-audio}',
      });
      for (final ExistingNoteTarget? into in <ExistingNoteTarget?>[
        null,
        const ExistingNoteTarget.note(
          AnkiNoteHandle(collection: 'c', noteId: 7),
        ),
        const ExistingNoteTarget.source('s'),
      ]) {
        final MiningFieldMappings? m = await repo.effectiveFieldMappings(
          into: into,
        );
        expect(m!.store, MiningCardStore.anki);
        expect(m.consumesSentenceAudio, isTrue);
        expect(m.consumesSentence, isFalse);
      }
    });
  });
}

class _Repo extends BaseAnkiRepository {
  _Repo(this.mappings);

  final Map<String, String>? mappings;

  /// 被覆写那条现存笔记自己类型的映射（按句柄）；没登记的句柄 = 读不到。
  final Map<int, Map<String, String>> existing = <int, Map<String, String>>{};

  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async {
    final Map<String, String>? base = switch (into) {
      null => mappings,
      ExistingNoteById(:final AnkiNoteHandle note) => existing[note.noteId],
      ExistingNoteBySource() => null,
    };
    return base == null
        ? null
        : MiningFieldMappings(
            store: MiningCardStore.review,
            byField: AnkiSettings(
              fieldMappings: base,
            ).forRequest(overrides).fieldMappings,
          );
  }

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

/// 不覆写判据、只给设置的仓库（= Anki 各后端的形状）。
class _SettingsRepo extends BaseAnkiRepository {
  _SettingsRepo(this.mappings);

  final Map<String, String> mappings;

  @override
  Future<AnkiSettings> loadSettings() async =>
      AnkiSettings(fieldMappings: mappings);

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
