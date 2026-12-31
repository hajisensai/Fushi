// 例句声音（反馈 GcPCDbTp6W）：没有原声的内容制卡时，用所选语音生成句子音频。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/mining_loudness.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/anki/popup_mining_settings.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show WordAudioUnavailable;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';

const AnkiNoteHandle _note = AnkiNoteHandle(collection: 'c', noteId: 7);

String _payload({MiningRequestOverrides? overrides}) =>
    jsonEncode(<String, Object?>{
      'expression': '偶然',
      'reading': 'ぐうぜん',
      if (overrides != null) MiningRequestOverrides.wireKey: overrides.toJson(),
    });

void main() {
  late _Backend backend;
  late List<String> spoken;
  late List<bool> reported;
  WordAudioUnavailable? failure;
  bool selected = true;

  setUp(() {
    backend = _Backend();
    spoken = <String>[];
    reported = <bool>[];
    failure = null;
    selected = true;
  });

  MiningSentenceTtsRepository repo() => MiningSentenceTtsRepository(
    inner: backend,
    deps: MiningSentenceTtsDeps(
      synthesizer: () => selected
          ? (String text) async {
              spoken.add(text);
              final WordAudioUnavailable? error = failure;
              if (error != null) throw error;
              return File('/tts/sentence.mp3');
            }
          : null,
      reportFailure:
          (WordAudioUnavailable e, StackTrace st, {required bool notify}) =>
              reported.add(notify),
    ),
  );

  Future<MineOutcome> mine(
    AnkiMiningContext context, {
    MiningRequestOverrides? overrides,
  }) => repo().mineEntry(
    rawPayloadJson: _payload(overrides: overrides),
    context: context,
  );

  test('弹窗交接后换声音或切换配置不改变本次设置', () async {
    int reads = 0;
    final MiningLoudnessRepository chain = MiningLoudnessRepository(
      inner: repo(),
      policy: () {
        reads++;
        return const MiningAudioPolicy(
          target: 0,
          format: SentenceAudioFormat.aac,
          tier: 0,
        );
      },
    );
    for (final bool enabled in <bool>[true, false]) {
      selected = enabled;
      await withPopupMiningSettings(
        chain,
        () {
          expect(reads, 1);
          selected = !enabled;
          return chain.mineEntry(
            rawPayloadJson: _payload(),
            context: const AnkiMiningContext(sentence: '会った。'),
          );
        },
        overwrite: false,
        suppressAcceptance: () => fail('unexpected rejection'),
      );
      expect(reads, 1);
      expect(
        backend.last!.sentenceAudioPath,
        enabled ? '/tts/sentence.mp3' : null,
      );
      reads = 0;
    }
  });

  test('小说 / 漫画 / 无来源：没有原声就用所选语音生成，封面照带', () async {
    for (final AnkiMiningSource? source in <AnkiMiningSource?>[
      AnkiMiningSource.book,
      AnkiMiningSource.manga,
      null,
    ]) {
      await mine(
        AnkiMiningContext(
          sentence: '散歩の途中で\n 会った。',
          coverPath: '/cover.png',
          source: source,
        ),
      );
      expect(backend.last!.sentenceAudioPath, '/tts/sentence.mp3');
      expect(backend.last!.coverPath, '/cover.png');
    }
    expect(spoken, List<String>.filled(3, '散歩の途中で 会った。'));
  });

  test('覆写刚制的卡同样生成，不把上一次的例句音频写空', () async {
    await repo().updateMinedNote(
      note: _note,
      rawPayloadJson: _payload(),
      context: const AnkiMiningContext(
        sentence: '会った。',
        source: AnkiMiningSource.book,
      ),
    );
    expect(backend.updated, _note);
    expect(backend.last!.sentenceAudioPath, '/tts/sentence.mp3');
  });

  test('已有原声原样保留，不合成', () async {
    await mine(
      const AnkiMiningContext(
        sentence: '会った。',
        sentenceAudioPath: '/original.aac',
        source: AnkiMiningSource.book,
      ),
    );
    expect(backend.last!.sentenceAudioPath, '/original.aac');
    expect(spoken, isEmpty);
  });

  test('有原声没取到、自带声音的媒体、空句子：不拿合成音顶替', () async {
    final List<AnkiMiningContext> contexts = <AnkiMiningContext>[
      const AnkiMiningContext(
        sentence: 'a',
        source: AnkiMiningSource.book,
        originalSentenceAudioMissed: true,
      ),
      for (final AnkiMiningSource source in <AnkiMiningSource>[
        AnkiMiningSource.video,
        AnkiMiningSource.music,
        AnkiMiningSource.game,
      ])
        AnkiMiningContext(sentence: 'a', source: source),
      AnkiMiningContext(
        sentence: 'a',
        source: AnkiMiningSource.book,
        sourceLink: CardSourceLink.tryGame(gameId: 'g1'),
      ),
      const AnkiMiningContext(sentence: ' \n', source: AnkiMiningSource.book),
    ];
    for (final AnkiMiningContext context in contexts) {
      await mine(context);
      expect(backend.last!.sentenceAudioPath, isNull);
    }
    expect(spoken, isEmpty);
  });

  test('没选例句声音、「不要音频」、落点没有字段要：不合成', () async {
    const AnkiMiningContext context = AnkiMiningContext(
      sentence: 'a',
      source: AnkiMiningSource.book,
    );
    selected = false;
    await mine(context);
    selected = true;
    await mine(
      context,
      overrides: const MiningRequestOverrides(omitAudio: true),
    );
    backend.mappings = const <String, String>{'Sentence': '{sentence}'};
    await mine(context);
    expect(spoken, isEmpty);
    expect(backend.last!.sentenceAudioPath, isNull);
  });

  test('合成失败：卡照常落下，原因跟着结果走；进队列时当场提示', () async {
    failure = const WordAudioUnavailable('服务没起');
    const AnkiMiningContext context = AnkiMiningContext(
      sentence: 'a',
      source: AnkiMiningSource.book,
    );
    final MineOutcome landed = await mine(context);
    expect(landed.result, MineResult.success);
    expect(landed.deckName, 'Deck');
    expect(landed.audioWarning, '服务没起');
    expect(backend.last!.sentenceAudioPath, isNull);

    backend.outcome = const MineOutcome.queued();
    expect((await mine(context)).result, MineResult.queued);
    expect(reported, <bool>[false, true]);
  });
}

class _Backend extends BaseAnkiRepository {
  Map<String, String> mappings = const <String, String>{
    'SentenceAudio': '{sentence-audio}',
  };
  MineOutcome outcome = const MineOutcome.success(deckName: 'Deck');
  AnkiMiningContext? last;
  AnkiNoteHandle? updated;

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
  }) async {
    last = context;
    return outcome;
  }

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    updated = note;
    last = context;
    return outcome;
  }

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => true;

  @override
  Future<bool> createDeck(String name) async => true;
}
