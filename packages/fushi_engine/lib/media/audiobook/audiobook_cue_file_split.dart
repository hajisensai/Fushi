/// 「一份单时间轴字幕 + 多个音频文件」的 cue 归文件：所有导入 / 重新导入路径共用
/// 的唯一入口（BUG-4279）。
///
/// SRT / VTT / ASS / SSA / LRC 只有一条从全书开头算起的时间轴，解析器把每条 cue 都
/// 放在第 0 个文件上；播放器按 `audioFileIndex` + 文件内时间找句子，于是第 2 个文件
/// 起的句子全部对不上。按实测的每个文件时长把 cue 切回各自文件
/// （[reindexCuesByFileBoundaries]）。以前只有 app 的「给已有书导入有声书」对话框做
/// 这一步，服务端库根、发现页下载、转录入库、书 + 字幕 + 音频一起导入、独立字幕书
/// 都没做。
///
/// BUG-5957：结果是显式的 [CueFileSplitOutcome]（不需要切 / 切好了 / 切不了），切不了
/// 时 cue 原样留在第 0 个文件。cue 只能从各分支取，调用方必须穷举 switch，不能把
/// 「切不了」当成功落库；EPUB 有声书经 [healthWithCueFileSplit] 把它记进健康度。
library;

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/audiobook/audiobook_subtitle_formats.dart';

/// [subtitlePath] 的格式是不是单时间轴字幕（需要按文件时长切 cue 的那一类）。
/// SMIL / JSON 对齐自带文件映射，不算。
bool isSingleTimelineSubtitle(String subtitlePath) {
  final String ext = p.extension(subtitlePath);
  return ext.isNotEmpty && isAudiobookSubtitleExtension(ext);
}

/// [splitSingleTimelineCuesAcrossAudioFiles] 的结果。cue 不放在基类上：调用方只能
/// 穷举各分支取 cue，「切不了」这一支没法被顺手忽略。
sealed class CueFileSplitOutcome {
  const CueFileSplitOutcome();
}

/// 不需要切：不到 2 个音频文件、没有 cue、不是单时间轴字幕，或 cue 已经分过文件。
/// [cues] 原样。
final class CueFileSplitNotNeeded extends CueFileSplitOutcome {
  const CueFileSplitNotNeeded(this.cues);

  final List<AudioCue> cues;
}

/// 按各文件实测时长切好了：[cues] 的 `audioFileIndex` 与时间已改成文件内的。
final class CueFileSplitDone extends CueFileSplitOutcome {
  const CueFileSplitDone({required this.cues, required this.fileDurationsMs});

  final List<AudioCue> cues;

  /// 各文件实测时长（毫秒，与音频顺序一致），全部 > 0。
  final List<int> fileDurationsMs;
}

/// 需要切但切不了：有文件探不出时长。[cues] 原样（全在第 0 个文件、全书时间），从
/// 第 2 个文件起的句子播放 / 跳转都对不上。不猜时长，交调用方报给用户。
final class CueFileSplitFailed extends CueFileSplitOutcome {
  const CueFileSplitFailed({
    required this.cues,
    required this.audioPaths,
    required this.unprobedAudioPaths,
  });

  final List<AudioCue> cues;

  /// 这本书的全部音频（播放顺序）。
  final List<String> audioPaths;

  /// 其中探不出时长的文件（非空）。
  final List<String> unprobedAudioPaths;

  /// 探不出时长的文件名（basename，给提示与日志用）。
  List<String> get unprobedFileNames => <String>[
    for (final String path in unprobedAudioPaths) p.basename(path),
  ];

  /// 给日志 / 健康度 reason / 服务端结果用的一句英文说明（与 matcher 的 reason 同为
  /// 不翻译的诊断文本；给用户看的提示由 app 按 [unprobedFileNames] 本地化）。
  String get reason =>
      'subtitle cues not split across ${audioPaths.length} audio files: '
      'no duration for ${unprobedFileNames.join(', ')}';
}

/// 把刚从 [subtitlePath] 解析出来的全书时间轴 [cues] 按 [audioPaths]（播放顺序）
/// 的实测时长分到各文件，并把时间改成文件内时间（原地改）。
///
/// 时长走 [AudiobookStorage.probeAudioDurationsMs]（app：just_audio，探不出再用
/// ffmpeg；服务端：ffprobe；没装配时全 0）。任何一个文件探不出时长就返回
/// [CueFileSplitFailed]，不猜。
@useResult
Future<CueFileSplitOutcome> splitSingleTimelineCuesAcrossAudioFiles({
  required List<AudioCue> cues,
  required String subtitlePath,
  required List<String> audioPaths,
}) async {
  if (audioPaths.length <= 1 ||
      cues.isEmpty ||
      !isSingleTimelineSubtitle(subtitlePath) ||
      cues.any((AudioCue c) => c.audioFileIndex != 0)) {
    return CueFileSplitNotNeeded(cues);
  }
  final List<int> durationsMs = await AudiobookStorage.probeAudioDurationsMs(
    audioPaths,
  );
  final List<String> unprobed = <String>[
    for (int i = 0; i < audioPaths.length; i++)
      if (durationsMs[i] <= 0) audioPaths[i],
  ];
  if (unprobed.isNotEmpty) {
    return CueFileSplitFailed(
      cues: cues,
      audioPaths: List<String>.unmodifiable(audioPaths),
      unprobedAudioPaths: List<String>.unmodifiable(unprobed),
    );
  }
  return CueFileSplitDone(
    cues: reindexCuesByFileBoundaries(cues: cues, fileDurationsMs: durationsMs),
    fileDurationsMs: List<int>.unmodifiable(durationsMs),
  );
}

/// [health]（matcher 算出的对齐健康度）叠上 cue 归文件的结果：切不了时这本书不能
/// 报成健康——[HealthKind.ok] 降成 [HealthKind.partial]（匹配率照留），
/// partial / failed 保持，其余（notApplicable / unrun / running）也记成 partial；
/// reason 追加 [CueFileSplitFailed.reason]。
///
/// 不新增 [HealthKind]：`healthKindRaw` 是落库并经互联同步的冻结名，旧版本 / 对端
/// 读到不认识的值会退回 unrun（不显示角标），反而把问题藏起来。
AudiobookHealth healthWithCueFileSplit(
  AudiobookHealth health,
  CueFileSplitOutcome split,
) {
  switch (split) {
    case CueFileSplitNotNeeded():
    case CueFileSplitDone():
      return health;
    case CueFileSplitFailed(:final String reason):
      final HealthKind kind = switch (health.kind) {
        HealthKind.partial || HealthKind.failed => health.kind,
        HealthKind.ok ||
        HealthKind.notApplicable ||
        HealthKind.unrun ||
        HealthKind.running => HealthKind.partial,
      };
      final String? previous = health.reason;
      return AudiobookHealth(
        kind: kind,
        ratePct: health.ratePct,
        reason: previous == null || previous.isEmpty
            ? reason
            : '$previous; $reason',
        measuredAt: health.measuredAt,
      );
  }
}

/// 已登记的有声书（[bookKey] 下有 audiobooks 行）因 cue 没能分到各音频文件而降级健康度
/// （[healthWithCueFileSplit]）；没登记就什么都不做。只改既有行的健康度，不新建行——
/// 字幕书的音频写入仍只走 `SrtBookRepository.replaceAudio`
/// （`fushi/test/pages/srt_book_audio_import_route_guard_test.dart`）。在调用方的事务里跑。
Future<void> degradeRegisteredAudiobookHealthForCueSplit(
  FushiDatabase db, {
  required String bookKey,
  required CueFileSplitFailed failure,
}) async {
  final AudiobookRepository audiobooks = AudiobookRepository(db);
  final Audiobook? ab = await audiobooks.registrationForBook(bookKey);
  if (ab == null) return;
  await audiobooks.writeHealth(
    bookKey: bookKey,
    health: healthWithCueFileSplit(AudiobookHealth.fromAudiobook(ab), failure),
  );
}
