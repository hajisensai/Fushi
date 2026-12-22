import 'package:fushi_anki/fushi_anki.dart';

/// 只记下最后一次写卡请求的 Anki 后端。
class RecordingAnkiRepository extends BaseAnkiRepository {
  AnkiMiningContext? last;

  /// 最后一次写的是覆写时为那张卡的句柄，新建为 null。
  AnkiNoteHandle? updated;

  @override
  Future<AnkiSettings> loadSettings() async => const AnkiSettings(
    fieldMappings: <String, String>{'SentenceAudio': '{sentence-audio}'},
  );

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('unused');

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    updated = null;
    last = context;
    return const MineOutcome.success(deckName: 'Deck');
  }

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    updated = note;
    last = context;
    return const MineOutcome.success(deckName: 'Deck');
  }

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => true;

  @override
  Future<bool> createDeck(String name) async => true;
}
