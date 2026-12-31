/// 给字幕书追加一段音频（拍板台 hbULXanwYA）：新音频接在现有音频后面，新那段的字幕挪到全书
/// 时间轴上接在现有字幕后面，合成一份字幕再走 [reimportSrtBook]。
///
/// 为什么合成一份字幕，而不是只往库里加几条 cue：字幕书的正文、cue 与持久目录里那份字幕必须
/// 说的是同一件事——正文按 cue 生成，换音频 / 互联收包 / 导出都会重新解析那份字幕。只加 cue 的
/// 话，下一次重新解析就把追加的那段丢了。合成之后正文重建、书内锚点按句子迁移、听书进度换算
/// 全部沿用同一条写入路径，追加不另立一套。
library;

import 'dart:io';

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show parseCuesForFormat, serializeAudioCuesToSrt, throwIfAlignmentCancelled;
import 'package:fushi_engine/media/audiobook/srt_book_reimport.dart';

/// 追加不了的原因。
enum SrtBookAppendRefusal {
  /// 没有登记本机音频文件（只有字幕、从服务器流式播放、旧版目录模式）：没有可以接在后面的时间轴。
  noLocalAudio,

  /// 现有音频登记着却不在盘上：接上去之后整本仍播不了，先重新定位。
  audioMissing,

  /// 探不出现有音频的时长：不知道新那段从第几毫秒开始，不猜。
  durationUnknown,
}

/// [appendToSrtBook] 的前提不成立；库与磁盘都没动。[fileNames] 是出问题的文件（basename）。
class SrtBookAppendException implements Exception {
  const SrtBookAppendException(
    this.reason, [
    this.fileNames = const <String>[],
  ]);

  final SrtBookAppendRefusal reason;
  final List<String> fileNames;

  @override
  String toString() =>
      'SrtBookAppendException: ${reason.name}'
      '${fileNames.isEmpty ? '' : ' (${fileNames.join(', ')})'}';
}

/// 把 [audioPaths] 接在字幕书 [uid] 现有音频后面，[subtitlePath] 是**只含新增那段**的字幕
/// （时间从新增的第一个文件开头算起；设备端只转录新增文件得到的就是这种）。
///
/// 现有音频原样保留在原处（引用导入的不会被复制进来，听书进度因此照旧）。前提不成立抛
/// [SrtBookAppendException]，字幕解析不出句子抛 [SrtBookReimportEmptyCuesException]，两种都
/// 什么也没动。
Future<SrtBookReimportOutcome> appendToSrtBook({
  required FushiDatabase db,
  required SrtBookRepository repo,
  required String uid,
  required List<String> audioPaths,
  required String subtitlePath,
  SrtBookReimportProgress? onProgress,
  SrtBookReimportMessages messages = const SrtBookReimportMessages(),
  bool Function()? isCancelled,
}) async {
  if (audioPaths.isEmpty) {
    throw ArgumentError.value(audioPaths, 'audioPaths', 'nothing to append');
  }
  throwIfAlignmentCancelled(isCancelled);
  final SrtBook? book = await repo.findByUid(uid);
  if (book == null) {
    throw StateError('appendToSrtBook: no SRT book for uid=$uid');
  }
  onProgress?.call(0.02, messages.parsing);
  final AudiobookPlaybackFiles existing = await resolveAudiobookPlaybackFiles(
    audioPaths: book.audioPaths,
  );
  // 登记过却一个都不在盘上是「文件丢了」，不是「没有本机音频」：要用户做的事不同。
  if (existing.isEmpty) {
    throw const SrtBookAppendException(SrtBookAppendRefusal.noLocalAudio);
  }
  if (!existing.isComplete) {
    throw SrtBookAppendException(SrtBookAppendRefusal.audioMissing, <String>[
      for (final int i in existing.missingIndices)
        p.basename(existing.paths[i]),
    ]);
  }
  final List<String> before = existing.paths;
  final List<int> durationsMs = await AudiobookStorage.probeAudioDurationsMs(
    before,
  );
  final List<String> unknown = <String>[
    for (int i = 0; i < before.length; i++)
      if (durationsMs[i] <= 0) p.basename(before[i]),
  ];
  if (unknown.isNotEmpty) {
    throw SrtBookAppendException(SrtBookAppendRefusal.durationUnknown, unknown);
  }

  final List<AudioCue> added = await parseCuesForFormat(
    File(subtitlePath),
    uid,
    0,
  );
  if (added.isEmpty) throw SrtBookReimportEmptyCuesException(subtitlePath);
  final List<AudioCue> merged = appendCuesOnBookTimeline(
    existing: await repo.cuesFor(uid),
    existingDurationsMs: durationsMs,
    added: added,
  );

  final Directory tmp = await Directory.systemTemp.createTemp(
    'fushi_srt_append',
  );
  try {
    final String stem = p.basenameWithoutExtension(book.srtPath);
    final File subtitle = File(
      p.join(tmp.path, '${stem.isEmpty ? 'subtitles' : stem}.srt'),
    );
    await subtitle.writeAsString(serializeAudioCuesToSrt(merged));
    return await reimportSrtBook(
      db: db,
      repo: repo,
      uid: uid,
      audioPaths: <String>[...before, ...audioPaths],
      keepAudioInPlace: before.toSet(),
      subtitlePath: subtitle.path,
      onProgress: onProgress,
      messages: messages,
      isCancelled: isCancelled,
    );
  } finally {
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // 系统临时目录里的一份字幕，删不掉无妨。
    }
  }
}

/// 现有字幕 [existing]（各自的文件内时间）与新增那段的 [added]（从 0 起的一条时间轴）合成一条
/// 全书时间轴：第 i 个现有文件从前面各文件时长之和开始，新增那段从现有音频的总时长开始。纯函数，
/// 不改传入的 cue。
///
/// 超出现有音频结尾的旧字幕夹回结尾之前——留在外面，按文件切分时就归到新增的文件上了。文件下标
/// 已经越过现有音频的旧字幕不要：上一次追加在复制音频那步失败时留下的，正是这次要重新加的那段。
List<AudioCue> appendCuesOnBookTimeline({
  required List<AudioCue> existing,
  required List<int> existingDurationsMs,
  required List<AudioCue> added,
}) {
  final List<int> starts = <int>[0];
  for (final int d in existingDurationsMs) {
    starts.add(starts.last + d);
  }
  final int total = starts.last;
  AudioCue at(AudioCue cue, int startMs, int endMs) => AudioCue()
    ..bookKey = cue.bookKey
    ..chapterHref = cue.chapterHref
    ..sentenceIndex = cue.sentenceIndex
    ..textFragmentId = ''
    ..text = cue.text
    ..startMs = startMs
    ..endMs = endMs
    ..audioFileIndex = 0;

  final List<AudioCue> out = <AudioCue>[
    for (final AudioCue cue in existing)
      if (cue.audioFileIndex < existingDurationsMs.length)
        at(
          cue,
          (starts[cue.audioFileIndex] + cue.startMs).clamp(0, total - 1),
          (starts[cue.audioFileIndex] + cue.endMs).clamp(0, total),
        ),
  ]..sort((AudioCue a, AudioCue b) => a.startMs.compareTo(b.startMs));
  return <AudioCue>[
    ...out,
    for (final AudioCue cue in added)
      at(cue, total + cue.startMs, total + cue.endMs),
  ];
}
