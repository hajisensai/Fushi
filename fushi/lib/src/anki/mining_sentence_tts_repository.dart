/// 制卡链上的一层：来源没有原声时，用所选的例句声音给这张卡生成句子音频。
///
/// 放在链上而不是各个制卡页里：小说、PDF、漫画、查词浮窗、收藏批量、CLI 都经同一条链落卡，
/// 「有没有原声、落点要不要句子音频、合成失败怎么说」只判一次。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show WordAudioUnavailable;

typedef _SentenceVoice = Future<File?> Function(String text);

/// [MiningSentenceTtsRepository] 的依赖。
final class MiningSentenceTtsDeps {
  const MiningSentenceTtsDeps({
    required this.synthesizer,
    required this.reportFailure,
  });

  /// 此刻的例句合成函数（每次制卡现读）；null = 用户没选例句声音。
  final Future<File?> Function(String text)? Function() synthesizer;

  /// 合成失败的上报。[notify]：制卡结果带不出原因（进了队列），要当场提示。
  final void Function(
    WordAudioUnavailable error,
    StackTrace stack, {
    required bool notify,
  })
  reportFailure;
}

/// 这张卡能不能用合成的例句音频：手上没有原声，来源也不是自带声音的媒体。
///
/// 视频 / 音乐 / 游戏的句子本来就有人声：没截到是采集的问题，不拿合成音盖过去（BUG-172）；
/// 有声书等没取到原声的卡由来源自己标 [AnkiMiningContext.originalSentenceAudioMissed]。
bool sentenceTtsAppliesTo(AnkiMiningContext context) {
  if (context.sentence.trim().isEmpty ||
      (context.sentenceAudioPath ?? '').isNotEmpty ||
      context.synchronizedVideo ||
      context.originalSentenceAudioMissed ||
      context.sourceLink?.kind == CardSourceKind.game) {
    return false;
  }
  return switch (context.source) {
    AnkiMiningSource.video ||
    AnkiMiningSource.music ||
    AnkiMiningSource.game => false,
    AnkiMiningSource.book || AnkiMiningSource.manga || null => true,
  };
}

/// 新建与覆写都补：刚制的卡再点一次 ✓ 覆写时，不补会把上一次生成的音频写空。
class MiningSentenceTtsRepository extends DelegatingAnkiRepository {
  MiningSentenceTtsRepository({required super.inner, required this.deps});

  final MiningSentenceTtsDeps deps;

  // 「未选择」也要固定，不能在落卡时改用后来选的声音。
  _SentenceVoice? get _selectedVoice {
    final frozen =
        AnkiMiningSettings.forLayer(this) as ({_SentenceVoice? voice})?;
    return frozen == null ? deps.synthesizer() : frozen.voice;
  }

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => _withSentenceAudio(
    rawPayloadJson: rawPayloadJson,
    context: context,
    write: (AnkiMiningContext prepared) =>
        inner.mineEntry(rawPayloadJson: rawPayloadJson, context: prepared),
  );

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => _withSentenceAudio(
    rawPayloadJson: rawPayloadJson,
    context: context,
    into: ExistingNoteTarget.note(note),
    write: (AnkiMiningContext prepared) => inner.updateMinedNote(
      note: note,
      rawPayloadJson: rawPayloadJson,
      context: prepared,
    ),
  );

  Future<MineOutcome> _withSentenceAudio({
    required String rawPayloadJson,
    required AnkiMiningContext context,
    required Future<MineOutcome> Function(AnkiMiningContext prepared) write,
    ExistingNoteTarget? into,
  }) async {
    final _SentenceVoice? synthesize = sentenceTtsAppliesTo(context)
        ? _selectedVoice
        : null;
    if (synthesize == null ||
        !await inner.wantsSentenceAudio(
          overrides: _overridesOf(rawPayloadJson),
          into: into,
        )) {
      return write(context);
    }
    final File? audio;
    try {
      audio = await synthesize(
        context.sentence.replaceAll(RegExp(r'\s+'), ' ').trim(),
      );
    } on WordAudioUnavailable catch (error, stack) {
      final MineOutcome outcome = await write(context);
      final bool success = outcome.result == MineResult.success;
      deps.reportFailure(
        error,
        stack,
        notify: outcome.result == MineResult.queued,
      );
      return success && outcome.audioWarning == null
          ? outcome.withAudioWarning(error.reason)
          : outcome;
    }
    return write(
      audio == null
          ? context
          : context.withMediaRefs(
              coverRef: context.coverPath,
              sentenceAudioRef: audio.path,
            ),
    );
  }

  /// 坏载荷由落卡那一层报错，这里只当没有覆盖项。
  static MiningRequestOverrides? _overridesOf(String rawPayloadJson) {
    try {
      final Object? json = jsonDecode(rawPayloadJson);
      return json is Map<String, dynamic>
          ? MiningRequestOverrides.readFrom(json)
          : null;
    } on Exception {
      return null;
    }
  }
}
