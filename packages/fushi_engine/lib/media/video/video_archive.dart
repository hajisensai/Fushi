/// 视频「删除文件，保留记录与封面」（归档，用户 2026-12-17）：删掉本机原件（视频本体 +
/// 播放列表各集 + 跟着它走的 sidecar 外挂字幕），条目连同封面、刮削资料、观看记录、统计、
/// 合集成员关系原样留下，并标成「已归档」（`video_books.archived_at`）。
///
/// 与「删除条目」（[VideoBookRepository.deleteVideoBooksAndReclaimAssets]）共用同一套原件
/// 判据与护栏——[localVideoFileCandidates]、[localVideoSidecarSubtitleCandidates]、
/// [referencedLocalVideoPaths] / [referencedLocalSubtitlePaths]、[deleteLocalVideoFiles]——以及
/// 同一对前后挂钩（[LocalVideoFileDeleteHooks]：先让播放器放句柄、让做种任务把文件标
/// skip，删完再对账下载任务），不另写一套删文件的规则。区别只在行不删、受管副本（封面等）
/// 不回收。
///
/// 标记只落在「原件此刻确实都不在盘上」的行：删除失败（句柄占用等）或原件仍被别的在库
/// 条目引用（护栏挡下、没删）的行不标，如实报回；本来就丢了文件的行可以直接标（用户确认
/// 那份文件不要了）。没有本机原件可删的行（远端流、原盘标题——盘结构不能拆）不归档。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';

/// 一次归档的结果。
class VideoArchiveResult {
  const VideoArchiveResult({
    this.archived = const <String>[],
    this.alreadyArchived = const <String>[],
    this.notArchivable = const <String>[],
    this.filesRemain = const <String>[],
    this.localFiles = const LocalFileDeleteReport(),
  });

  /// 这次标成已归档的行。
  final List<String> archived;

  /// 之前就已归档的行（原样不动）。
  final List<String> alreadyArchived;

  /// 不在库里、或没有本机原件可删（远端流 / 原盘标题）的请求。
  final List<String> notArchivable;

  /// 原件没删干净（删除失败，或仍被别的在库条目引用而保留）的行：没有标归档。
  final List<String> filesRemain;

  /// 本机原件的逐条删除结果。
  final LocalFileDeleteReport localFiles;

  Map<String, Object?> toJson() => <String, Object?>{
    'archived': archived,
    if (alreadyArchived.isNotEmpty) 'alreadyArchived': alreadyArchived,
    if (notArchivable.isNotEmpty) 'notArchivable': notArchivable,
    if (filesRemain.isNotEmpty) 'filesRemain': filesRemain,
    'removedFiles': localFiles.removed.length,
    if (localFiles.failures.isNotEmpty)
      'fileFailures': <String>[
        for (final LocalFileDeleteFailure f in localFiles.failures) f.path,
      ],
  };
}

/// 这一行能不能归档：在库、还没归档、有本机原件可删。
bool videoBookArchivable(VideoBookRow row) =>
    row.archivedAt == null && videoBookHasLocalFiles(row);

/// 归档 [bookUids]（见库文档）。[localFileHooks] 由上层接线（engine 不认识播放器与下载
/// 管线）；[now] 是归档时刻（测试注入）。
Future<VideoArchiveResult> archiveVideoBooks({
  required FushiDatabase database,
  required Iterable<String> bookUids,
  LocalVideoFileDeleteHooks? localFileHooks,
  bool Function(String path) fileExists = _fileExistsSync,
  DateTime Function() now = DateTime.now,
}) async {
  final VideoBookRepository repo = VideoBookRepository(database);
  final List<String> requested = bookUids.toSet().toList(growable: false);
  final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
    for (final VideoBookRow row in await repo.getByBookUids(requested))
      row.bookUid: row,
  };
  final List<String> already = <String>[];
  final List<String> notArchivable = <String>[];
  final List<VideoBookRow> targets = <VideoBookRow>[];
  for (final String uid in requested) {
    final VideoBookRow? row = rows[uid];
    if (row == null) {
      notArchivable.add(uid);
    } else if (row.archivedAt != null) {
      already.add(uid);
    } else if (!videoBookHasLocalFiles(row)) {
      notArchivable.add(uid);
    } else {
      targets.add(row);
    }
  }
  if (targets.isEmpty) {
    return VideoArchiveResult(
      alreadyArchived: already,
      notArchivable: notArchivable,
    );
  }
  final Set<String> targetUids = <String>{
    for (final VideoBookRow row in targets) row.bookUid,
  };
  // 护栏：仍被别的**在用**条目引用的原件 / 外挂字幕不删。已归档的条目不算在用——它们
  // 的原件本来就该没了，同路径的另一行要归档时不该被它挡住。
  final List<VideoBookRow> survivors = <VideoBookRow>[
    for (final VideoBookRow row in await repo.listAll())
      if (!targetUids.contains(row.bookUid) && row.archivedAt == null) row,
  ];
  final Map<String, VideoPlaybackSettingsRow> survivorSettings =
      await VideoPlaybackSettingsStore(
        database,
      ).rows(<String>[for (final VideoBookRow row in survivors) row.bookUid]);
  final Set<String> stillReferenced = <String>{
    ...referencedLocalVideoPaths(survivors),
    ...referencedLocalSubtitlePaths(survivors, survivorSettings),
  };
  final Map<String, List<String>> ownFiles = <String, List<String>>{
    for (final VideoBookRow row in targets)
      row.bookUid: localVideoFileCandidates(
        videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
        playlistJson: row.playlistJson,
      ),
  };
  final List<String> videoCandidates = <String>[
    for (final List<String> files in ownFiles.values)
      for (final String path in files)
        if (!stillReferenced.contains(platformPathKey(path))) path,
  ];
  final List<String> candidates = <String>[
    ...videoCandidates,
    for (final String path in await localVideoSidecarSubtitleCandidates(
      videoCandidates,
    ))
      if (!stillReferenced.contains(platformPathKey(path))) path,
  ];
  LocalFileDeleteReport report = const LocalFileDeleteReport();
  if (candidates.isNotEmpty) {
    await _runHook(
      'beforeDelete',
      () => localFileHooks?.beforeDelete?.call(candidates),
    );
    report = await deleteLocalVideoFiles(
      candidates: candidates,
      stillReferenced: stillReferenced,
    );
    for (final LocalFileDeleteFailure failure in report.failures) {
      engineLog.log('VideoArchive.deleteLocalFile', failure);
    }
    await _runHook(
      'afterDelete',
      () => localFileHooks?.afterDelete?.call(report),
    );
  }
  // 标记以盘上实况为准：这一行自己的原件一个都不在了才算归档。
  final List<String> archived = <String>[];
  final List<String> filesRemain = <String>[];
  for (final VideoBookRow row in targets) {
    final bool gone = ownFiles[row.bookUid]!.every(
      (String path) => !fileExists(path),
    );
    (gone ? archived : filesRemain).add(row.bookUid);
  }
  if (archived.isNotEmpty) {
    await database.markVideoBooksArchived(
      archived,
      now().millisecondsSinceEpoch,
    );
  }
  return VideoArchiveResult(
    archived: archived,
    alreadyArchived: already,
    notArchivable: notArchivable,
    filesRemain: filesRemain,
    localFiles: report,
  );
}

bool _fileExistsSync(String path) => File(path).existsSync();

/// 挂钩失败只记日志：文件已删是既成事实，不让对账失败把它翻成「没归档」。
Future<void> _runHook(String name, Future<void>? Function() run) async {
  try {
    await run();
  } catch (e, stack) {
    engineLog.log('VideoArchive.localFileHook.$name', e, stack);
  }
}
