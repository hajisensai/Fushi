/// 语音转录稿（`<数据根>/asr_jobs/<任务>/transcript.srt`）的外部 AI 读写：找稿、逐行判定、
/// 写回、撤销。判定用三种稿共用的 [planTranscriptEdits]，写文件用
/// `asr_transcript_proofreader.dart` 里 AI 校对的同一份实现。
///
/// **能写哪些文件**：只认 `asr_jobs` 下带着「已完成」`state.json` 的 `transcript.srt`——
/// 那是 Fushi 自己写的任务产物。用户自带的字幕没有这份任务记录，永远定位不到。
library;

import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show AsrCue, AsrJobFiles, AsrJobState;
import 'package:fushi_engine/asr/asr_transcript_proofreader.dart';
import 'package:fushi_engine/asr/asr_transcript_write_lock.dart';
import 'package:fushi_engine/asr/transcript_line_edit.dart';
import 'package:fushi_engine/foundation/file_set_commit.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:path/path.dart' as p;

/// `asr_jobs` 下一份已完成的转录稿。
class AsrTranscriptJob {
  const AsrTranscriptJob({required this.directory, required this.state});

  final Directory directory;
  final AsrJobState state;

  /// 任务目录名，也是对外的转录稿 id。
  String get id => p.basename(directory.path);

  String get srtPath => p.join(directory.path, AsrJobFiles.srt);
}

/// [directory] 里的已完成转录稿；没有、没完成、任务记录坏了都是 null。
Future<AsrTranscriptJob?> openAsrTranscriptJob(Directory directory) async {
  await settleAsrTranscript(p.join(directory.path, AsrJobFiles.srt));
  final File state = File(p.join(directory.path, AsrJobFiles.state));
  if (!await state.exists() ||
      !await File(p.join(directory.path, AsrJobFiles.srt)).exists()) {
    return null;
  }
  try {
    final Object? decoded = jsonDecode(await state.readAsString());
    if (decoded is! Map || decoded['audioPaths'] is! List) return null;
    final AsrJobState parsed = AsrJobState.fromJson(
      decoded.cast<String, Object?>(),
    );
    return parsed.finished
        ? AsrTranscriptJob(directory: directory, state: parsed)
        : null;
  } on FormatException {
    return null;
  }
}

/// 按 id（任务目录名）找。id 里带路径分隔符 / `..` 的一律当作不存在。
Future<AsrTranscriptJob?> asrTranscriptJobById(
  Directory asrJobsRoot,
  String id,
) async => RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)
    ? openAsrTranscriptJob(Directory(p.join(asrJobsRoot.path, id)))
    : null;

/// 全部已完成的转录稿，最近写过的在前。
Future<List<AsrTranscriptJob>> listAsrTranscriptJobs(
  Directory asrJobsRoot,
) async {
  if (!await asrJobsRoot.exists()) return const <AsrTranscriptJob>[];
  final List<(AsrTranscriptJob, DateTime)> found =
      <(AsrTranscriptJob, DateTime)>[];
  await for (final FileSystemEntity e in asrJobsRoot.list(followLinks: false)) {
    if (e is! Directory) continue;
    final AsrTranscriptJob? job = await openAsrTranscriptJob(e);
    if (job != null) found.add((job, await File(job.srtPath).lastModified()));
  }
  found.sort(((AsrTranscriptJob, DateTime) a, (AsrTranscriptJob, DateTime) b) {
    final int byTime = b.$2.compareTo(a.$2);
    return byTime != 0 ? byTime : a.$1.id.compareTo(b.$1.id);
  });
  return <AsrTranscriptJob>[for (final (AsrTranscriptJob j, _) in found) j];
}

/// 转录这一组音频（同一顺序）得来的稿；换语言 / 换模型转过几份时取最近写的。
Future<AsrTranscriptJob?> asrTranscriptJobForAudio(
  Directory asrJobsRoot,
  List<String> audioPaths,
) async => (await listAsrTranscriptJobs(asrJobsRoot)).firstWhereOrNull(
  (AsrTranscriptJob j) =>
      const ListEquality<String>().equals(j.state.audioPaths, audioPaths),
);

/// 内容与 [copyPath] 逐字节相同的稿（视频「语音转录」把转录稿拷进字幕目录再选中）。只认那样拷
/// 出来的（[asrTranscriptCopies]）：别处内容恰好相同的是用户自己的文件，不跟着改。
/// 用户改过那份拷贝、或它本来就不是转录稿时对不上，返回 null。
Future<AsrTranscriptJob?> asrTranscriptJobMatchingCopy(
  Directory asrJobsRoot,
  String copyPath,
) async {
  if (await asrTranscriptCopies.resolve(copyPath) == null) return null;
  // 先列稿子：上次写到一半的会在这里接着做完，拷贝也可能跟着换掉。
  final List<AsrTranscriptJob> jobs = await listAsrTranscriptJobs(asrJobsRoot);
  final File copy = File(copyPath);
  if (!await copy.exists()) return null;
  final int length = await copy.length();
  List<int>? bytes;
  for (final AsrTranscriptJob job in jobs) {
    final File srt = File(job.srtPath);
    if (await srt.length() != length) continue;
    bytes ??= await copy.readAsBytes();
    if (const ListEquality<int>().equals(await srt.readAsBytes(), bytes)) {
      return job;
    }
  }
  return null;
}

String asrTranscriptRevision(List<AsrCue> cues) => transcriptTimelineRevision(
  <(int, int)>[for (final AsrCue c in cues) (c.startMs, c.endMs)],
);

/// 一行的文字是 [text] 时给外部 AI 的指纹（[transcriptLineRev]）。
String asrTranscriptLineRev(
  String text,
  SettingMap settings,
  PrivateFingerprint fingerprint,
) => transcriptLineRev(
  text,
  settings: settings,
  fingerprint: fingerprint,
  normalize: normalizedTranscriptLine,
);

/// 判定外部 AI 对 [cues] 的提交：逐行收，没交的行就是不用改。内置 AI 校对要一批交齐是为了
/// 认出串行的回复；这里每一行自带读到时的指纹，串了行就对不上。
TranscriptEditPlan planAsrTranscriptEdits(
  List<AsrCue> cues,
  List<TranscriptLineEdit> edits, {
  required PrivateFingerprint fingerprint,
  SettingMap settings = SettingMap.empty,
}) => planTranscriptEdits(
  <String>[for (final AsrCue c in cues) c.text],
  edits,
  settings: settings,
  fingerprint: fingerprint,
  normalize: normalizedTranscriptLine,
  accept: (String masked, String text) =>
      settings.keepsMarkers(masked, text) ? text : null,
);

/// 改字后撤销要放回的一行：原文与它的逐 token 时间（改字时按新字重建过，原样留着才能
/// 逐字放回）。
class AsrTranscriptUndoLine {
  const AsrTranscriptUndoLine({
    required this.id,
    required this.before,
    required this.after,
  });

  factory AsrTranscriptUndoLine.fromJson(Map<String, Object?> json) {
    List<int>? ints(Object? v) => v is List
        ? <int>[for (final Object? n in v) (n! as num).toInt()]
        : null;
    final int startMs = (json['startMs']! as num).toInt();
    return AsrTranscriptUndoLine(
      id: (json['id']! as num).toInt(),
      before: AsrCue(
        startMs: startMs,
        endMs: (json['endMs']! as num).toInt(),
        text: json['before']! as String,
        audioFileIndex: 0,
        tokens: <String>[
          for (final Object? t in json['tokens']! as List<Object?>)
            t! as String,
        ],
        tokenOffsetsMs: ints(json['starts'])!,
        tokenEndOffsetsMs: ints(json['ends']),
      ),
      after: json['after']! as String,
    );
  }

  final int id;
  final AsrCue before;
  final String after;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'startMs': before.startMs,
    'endMs': before.endMs,
    'before': before.text,
    'after': after,
    'tokens': before.tokens,
    'starts': before.tokenOffsetsMs,
    if (before.tokenEndOffsetsMs != null) 'ends': before.tokenEndOffsetsMs,
  };
}

/// [copyPath] 在动手之前已经不是 [srtPath] 的拷贝：一方被改过，不覆盖它。
class AsrTranscriptCopyChanged implements Exception {
  const AsrTranscriptCopyChanged();
}

/// 占着这份稿（[AsrTranscriptWriteLock]）读出现稿、交给 [plan] 判定、写回：写下去的一定是
/// 对着现稿判定的，不会盖掉判定之后别处写的字。[plan] 抛出的原样带出，什么都没写；
/// [dryRun] 只判定。返回判定与撤销凭据（没写时为空表）。
///
/// [copyPath] 是与它逐字节相同的拷贝，一起换；已经不同了抛 [AsrTranscriptCopyChanged]。
/// 正在 AI 校对时抛 [AsrTranscriptBusy]。
Future<({TranscriptEditPlan plan, List<AsrTranscriptUndoLine> undo})>
editAsrTranscript(
  String srtPath, {
  required TranscriptEditPlan Function(AsrTranscriptContent content) plan,
  String? copyPath,
  bool dryRun = false,
}) => _exclusive(srtPath, () async {
  final AsrTranscriptContent content = await readAsrTranscript(srtPath);
  final TranscriptEditPlan judged = plan(content);
  if (dryRun || judged.changes.isEmpty) {
    return (plan: judged, undo: const <AsrTranscriptUndoLine>[]);
  }
  try {
    return (
      plan: judged,
      undo: await _apply(srtPath, content, judged.changes, copyPath: copyPath),
    );
  } on FileSetConflict {
    throw const AsrTranscriptCopyChanged();
  }
});

Future<T> _exclusive<T>(String srtPath, Future<T> Function() body) async {
  if (AsrTranscriptWriteLock.isProofreading(srtPath)) {
    throw const AsrTranscriptBusy();
  }
  return AsrTranscriptWriteLock.run(srtPath, body);
}

/// 第一次写之前留原稿备份（弹层「还原原稿」用的同一份）。
Future<List<AsrTranscriptUndoLine>> _apply(
  String srtPath,
  AsrTranscriptContent content,
  List<TranscriptLineChange> changes, {
  String? copyPath,
}) async {
  await backUpAsrTranscriptOriginal(srtPath);
  final List<AsrCue> next = List<AsrCue>.of(content.cues);
  final List<AsrTranscriptUndoLine> undo = <AsrTranscriptUndoLine>[
    for (final TranscriptLineChange c in changes)
      AsrTranscriptUndoLine(
        id: c.id,
        before: content.cues[c.id],
        after: c.after,
      ),
  ];
  for (final TranscriptLineChange c in changes) {
    next[c.id] = asrCueWithProofreadText(content.cues[c.id], c.after);
  }
  await writeAsrTranscript(srtPath, content.withCues(next), copyPath: copyPath);
  return undo;
}

/// 撤销一次写回：时间轴没变、这些行仍是那次写下的字、[copyPath] 仍与稿子相同才放回，
/// 否则返回 false、什么都不写。别的行之后改成什么都保留。正在 AI 校对时抛
/// [AsrTranscriptBusy]。
Future<bool> restoreAsrTranscriptChanges(
  String srtPath, {
  required String revision,
  required List<AsrTranscriptUndoLine> lines,
  String? copyPath,
}) => _exclusive(srtPath, () async {
  if (!await File(srtPath).exists()) return false;
  final AsrTranscriptContent content = await readAsrTranscript(srtPath);
  if (asrTranscriptRevision(content.cues) != revision) return false;
  final List<AsrCue> next = List<AsrCue>.of(content.cues);
  for (final AsrTranscriptUndoLine line in lines) {
    if (line.id < 0 ||
        line.id >= next.length ||
        next[line.id].text != line.after) {
      return false;
    }
    next[line.id] = line.before;
  }
  try {
    await writeAsrTranscript(
      srtPath,
      content.withCues(next),
      copyPath: copyPath,
    );
    return true;
  } on FileSetConflict {
    return false;
  }
});
