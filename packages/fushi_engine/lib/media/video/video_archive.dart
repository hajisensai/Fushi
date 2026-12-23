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
/// 那份文件不要了）。没有本机原件可删的行（远端流）不归档。
///
/// ## 原盘
///
/// 原盘标题归档 = 删掉整张盘的**码流**（蓝光 `BDMV/STREAM/*.m2ts` 与 `SSIF/*.ssif`、DVD
/// `VIDEO_TS/*.VOB`，见 `disc/disc_streams.dart`），别的一律不碰：盘内的 PLAYLIST /
/// CLIPINF / META / IFO（库里的封面、盘面图还引用着其中的文件）、`STREAM` 目录本身、盘外的
/// CD / 扫图 / 字幕都留着。镜像形态的盘就是一个 `.iso`，删的是它本身。
///
/// - **以整张盘为单位**：同盘的标题、特典共用码流。只有盘上所有未归档的条目都在本次请求
///   里才删，否则这些行不删、不标，报 [VideoArchiveResult.discsInUse]；音乐库把这张盘的
///   章节导成了曲目时同样不删。界面用 [planVideoArchive] 先把同盘的条目补齐。
/// - 码流常带着从光盘拷来的只读属性，只对它们去掉只读再删。
/// - 归档后重扫不会把盘认回来：扫描器读得出盘、但按「片段在不在」选不出标题，整盘跳过。
///   码流拷回来后重扫 / 重新导入照常取消归档（`video_library_intake.dart` 按码流在不在判）。
///
/// 「删除条目 + 同时删除本地文件」对原盘仍然什么都不删（[videoBookHasLocalFiles] 的语义
/// 不变）：那里没有逐盘确认，条目删掉后也没有记录说明盘为什么只剩空壳。
///
/// 标记默认只在本机；调用方传 `shareMark`（用户选了「同步到其他设备」）时另记进同步账本
/// （`video_archive_sync.dart`），那只同步标记，不删其他设备上的文件。
library;

import 'dart:io';

import 'package:drift/drift.dart'
    show
        BooleanExpressionOperators,
        Expression,
        StringExpressionOperators,
        TypedResult;
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/disc/disc_streams.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart';
import 'package:fushi_engine/media/video/video_work_companions.dart'
    show videoWorkCompanionBookUids;

/// 一张盘没归档，因为它还被别的东西用着。
class VideoArchiveDiscUse {
  const VideoArchiveDiscUse({
    this.otherEntries = const <String>[],
    this.musicTracks = 0,
  });

  /// 同一张盘上不在本次请求里、也没归档的条目。
  final List<String> otherEntries;

  /// 从这张盘的章节导进音乐库的曲目数。
  final int musicTracks;
}

/// 一次归档的结果。
class VideoArchiveResult {
  const VideoArchiveResult({
    this.archived = const <String>[],
    this.alreadyArchived = const <String>[],
    this.notArchivable = const <String>[],
    this.filesRemain = const <String>[],
    this.discsInUse = const <String, VideoArchiveDiscUse>{},
    this.localFiles = const LocalFileDeleteReport(),
  });

  /// 这次标成已归档的行。
  final List<String> archived;

  /// 之前就已归档的行（原样不动）。
  final List<String> alreadyArchived;

  /// 不在库里、或没有本机原件可删（远端流）的请求。
  final List<String> notArchivable;

  /// 原件没删干净（删除失败，或仍被别的在库条目引用而保留）的行：没有标归档。
  final List<String> filesRemain;

  /// 所在的盘还被别的条目 / 音乐曲目用着的原盘标题 → 用着它的是谁：什么都没删、没标归档。
  final Map<String, VideoArchiveDiscUse> discsInUse;

  /// 本机原件的逐条删除结果。
  final LocalFileDeleteReport localFiles;

  Map<String, Object?> toJson() => <String, Object?>{
    'archived': archived,
    if (alreadyArchived.isNotEmpty) 'alreadyArchived': alreadyArchived,
    if (notArchivable.isNotEmpty) 'notArchivable': notArchivable,
    if (filesRemain.isNotEmpty) 'filesRemain': filesRemain,
    if (discsInUse.isNotEmpty)
      'discsInUse': <Map<String, Object?>>[
        for (final MapEntry<String, VideoArchiveDiscUse> e
            in discsInUse.entries)
          <String, Object?>{
            'entry': e.key,
            if (e.value.otherEntries.isNotEmpty)
              'otherEntries': e.value.otherEntries,
            if (e.value.musicTracks > 0) 'musicTracks': e.value.musicTracks,
          },
      ],
    'removedFiles': localFiles.removed.length,
    if (localFiles.failures.isNotEmpty)
      'fileFailures': <String>[
        for (final LocalFileDeleteFailure f in localFiles.failures) f.path,
      ],
  };
}

/// 这一行的全部本机成员路径（`videoPath` + 播放列表各集）。
Iterable<String> _memberPaths(VideoBookRow row) => <String>[
  rootRegistry.localPathOrEmpty(row.videoPath),
  ...playlistEntryPaths(row.playlistJson),
].where(isLocalVideoFilePath);

/// 这一行的原盘标题成员所在的盘（键 → 盘）；账本独占的导入副本不是用户的原件，不算
/// （与普通文件同一口径，[isLedgerOwnedVideoCopy]）。
Map<String, DiscUnit> _titleDiscs(VideoBookRow row) => <String, DiscUnit>{
  for (final String path in _memberPaths(row))
    if (!isLedgerOwnedVideoCopy(path))
      if (discUnitForMemberPath(path) case final DiscUnit disc)
        discUnitKey(disc): disc,
};

/// 这一行用着哪些盘的码流：标题成员所在的盘，加上直接指着码流文件 / 镜像文件的成员所在的盘。
Set<String> _discsUsedBy(VideoBookRow row) => <String>{
  ..._titleDiscs(row).keys,
  for (final String path in _memberPaths(row))
    if (discUnitForStreamFilePath(path) case final DiscUnit disc)
      discUnitKey(disc),
};

/// 这一行能不能归档：在库、还没归档、有本机原件可删（普通文件，或原盘标题所在的盘）。
bool videoBookArchivable(VideoBookRow row) =>
    row.archivedAt == null &&
    (videoBookHasLocalFiles(row) || _titleDiscs(row).isNotEmpty);

/// 这一行的本机原件（普通文件，或原盘标题所在盘的码流）此刻还有没有在盘上的。盘列不出时
/// 按「还在」答：说不清就不能当成没了。
Future<bool> videoBookFilesOnDisk(
  VideoBookRow row, {
  bool Function(String path) fileExists = _fileExistsSync,
}) async {
  if (localVideoFileCandidates(
    videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
    playlistJson: row.playlistJson,
  ).any(fileExists)) {
    return true;
  }
  for (final DiscUnit disc in _titleDiscs(row).values) {
    if ((await listDiscStreamFiles(disc))?.isNotEmpty ?? true) return true;
  }
  return false;
}

/// 归档一批条目前要告诉用户的事。
class VideoArchivePlan {
  const VideoArchivePlan({
    required this.bookUids,
    required this.sameDisc,
    required this.hasDiscs,
    required this.hasFiles,
  });

  /// 要归档的全部条目：请求的那些，加上与它们同一张盘的。
  final List<String> bookUids;

  /// 因为与请求的条目同一张盘而一起归档的行（请求里没有的）。
  final List<VideoBookRow> sameDisc;

  /// 这批里有原盘标题。
  final bool hasDiscs;

  /// 这批里有普通视频文件。
  final bool hasFiles;
}

/// 把 [bookUids] 扩成能整张盘归档的集合：盘上没归档的条目一起带上（盘合集不收特典，从合集
/// 或单张卡片发起时请求里天然缺一部分），跟着作品走的附属行（[videoWorkCompanionBookUids]）
/// 也算进来，直到不再变大。只读，不动任何文件；删之前 [archiveVideoBooks] 会再核一遍。
Future<VideoArchivePlan> planVideoArchive({
  required FushiDatabase database,
  required Iterable<String> bookUids,
}) async {
  final Set<String> requested = bookUids.toSet();
  final List<VideoBookRow> library = await VideoBookRepository(
    database,
  ).listAll();
  final Map<String, VideoBookRow> byUid = <String, VideoBookRow>{
    for (final VideoBookRow row in library) row.bookUid: row,
  };
  final Set<String> uids = <String>{...requested};
  final Set<String> sameDisc = <String>{};
  int before;
  do {
    before = uids.length;
    uids.addAll(await videoWorkCompanionBookUids(database, uids));
    final Set<String> discs = <String>{
      for (final String uid in uids)
        if (byUid[uid] case final VideoBookRow row when row.archivedAt == null)
          ..._titleDiscs(row).keys,
    };
    if (discs.isEmpty) continue;
    for (final VideoBookRow row in library) {
      if (row.archivedAt != null || requested.contains(row.bookUid)) continue;
      if (_discsUsedBy(row).any(discs.contains)) {
        uids.add(row.bookUid);
        sameDisc.add(row.bookUid);
      }
    }
  } while (uids.length > before);
  final List<VideoBookRow> targets = <VideoBookRow>[
    for (final String uid in uids)
      if (byUid[uid] case final VideoBookRow row when videoBookArchivable(row))
        row,
  ];
  return VideoArchivePlan(
    bookUids: uids.toList(growable: false),
    sameDisc: <VideoBookRow>[for (final String uid in sameDisc) byUid[uid]!],
    hasDiscs: targets.any((VideoBookRow row) => _titleDiscs(row).isNotEmpty),
    hasFiles: targets.any(videoBookHasLocalFiles),
  );
}

/// 音乐库里指着原盘标题的曲目，按盘计数。
Future<Map<String, int>> _musicTracksByDisc(FushiDatabase db) async {
  final $MusicTracksTable t = db.musicTracks;
  final List<TypedResult> rows =
      await (db.selectOnly(t)
            ..addColumns(<Expression<Object>>[t.path])
            ..where(t.path.like('%.mpls') | t.path.like('%.dvdtitle')))
          .get();
  final Map<String, int> out = <String, int>{};
  for (final TypedResult row in rows) {
    final StoredPath? stored = row.readWithConverter<StoredPath?, String>(
      t.path,
    );
    if (stored == null) continue;
    final DiscUnit? disc = discUnitForMemberPath(
      rootRegistry.localPathOrEmpty(stored),
    );
    if (disc == null) continue;
    out.update(discUnitKey(disc), (int n) => n + 1, ifAbsent: () => 1);
  }
  return out;
}

/// 从 [targets] 里拿掉所在的盘还被别人用着的行，返回它们各自被谁用着。拿掉的行自己又成了
/// 「还在用盘」的条目，可能再挡住别的盘，所以做到不再变化为止。
Future<Map<String, VideoArchiveDiscUse>> _withholdSharedDiscs(
  FushiDatabase db,
  List<VideoBookRow> targets,
  List<VideoBookRow> library,
) async {
  final Map<String, VideoArchiveDiscUse> withheld =
      <String, VideoArchiveDiscUse>{};
  if (!targets.any((VideoBookRow row) => _titleDiscs(row).isNotEmpty)) {
    return withheld;
  }
  final Map<String, int> music = await _musicTracksByDisc(db);
  int before;
  do {
    before = targets.length;
    final Set<String> targetUids = <String>{
      for (final VideoBookRow row in targets) row.bookUid,
    };
    final Map<String, List<String>> usedBy = <String, List<String>>{};
    for (final VideoBookRow row in library) {
      if (row.archivedAt != null || targetUids.contains(row.bookUid)) continue;
      for (final String disc in _discsUsedBy(row)) {
        (usedBy[disc] ??= <String>[]).add(row.bookUid);
      }
    }
    targets.removeWhere((VideoBookRow row) {
      final Set<String> others = <String>{};
      int tracks = 0;
      for (final String disc in _titleDiscs(row).keys) {
        others.addAll(usedBy[disc] ?? const <String>[]);
        tracks += music[disc] ?? 0;
      }
      if (others.isEmpty && tracks == 0) return false;
      withheld[row.bookUid] = VideoArchiveDiscUse(
        otherEntries: others.toList(growable: false),
        musicTracks: tracks,
      );
      return true;
    });
  } while (targets.length < before);
  return withheld;
}

/// 归档 [bookUids]（见库文档）。[localFileHooks] 由上层接线（engine 不认识播放器与下载
/// 管线）；[now] 是归档时刻（测试注入）。[shareMark] = 把「已归档」标记同步到其他设备：这次
/// 归档的行与请求里之前就已归档的行都算（只补同步、不必重来一遍归档）。
Future<VideoArchiveResult> archiveVideoBooks({
  required FushiDatabase database,
  required Iterable<String> bookUids,
  LocalVideoFileDeleteHooks? localFileHooks,
  bool Function(String path) fileExists = _fileExistsSync,
  DateTime Function() now = DateTime.now,
  bool shareMark = false,
}) async {
  final VideoBookRepository repo = VideoBookRepository(database);
  final List<String> requested = bookUids.toSet().toList(growable: false);
  final List<VideoBookRow> library = await repo.listAll();
  final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
    for (final VideoBookRow row in library) row.bookUid: row,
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
    } else if (!videoBookArchivable(row)) {
      notArchivable.add(uid);
    } else {
      targets.add(row);
    }
  }
  final Map<String, VideoArchiveDiscUse> discsInUse =
      await _withholdSharedDiscs(database, targets, library);
  if (targets.isEmpty) {
    if (shareMark && already.isNotEmpty) {
      await database.markVideoBooksArchived(
        already,
        now().millisecondsSinceEpoch,
        share: true,
      );
    }
    return VideoArchiveResult(
      alreadyArchived: already,
      notArchivable: notArchivable,
      discsInUse: discsInUse,
    );
  }
  final Set<String> targetUids = <String>{
    for (final VideoBookRow row in targets) row.bookUid,
  };
  // 留下来的原盘标题还要播：直接指着码流 / 镜像文件的目标行不能把它的盘删掉。
  final Set<String> keptDiscs = <String>{
    for (final VideoBookRow row in library)
      if (row.archivedAt == null && !targetUids.contains(row.bookUid))
        ..._titleDiscs(row).keys,
  };
  final Map<String, List<String>> ownFiles = <String, List<String>>{
    for (final VideoBookRow row in targets)
      row.bookUid: localVideoFileCandidates(
        videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
        playlistJson: row.playlistJson,
      ),
  };
  final Set<String> stillReferenced = <String>{
    ...await repo.protectedLocalFilePaths(archiving: targetUids),
    for (final List<String> files in ownFiles.values)
      for (final String path in files)
        if (discUnitForStreamFilePath(path) case final DiscUnit disc
            when keptDiscs.contains(discUnitKey(disc)))
          platformPathKey(path),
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
  final Map<String, DiscUnit> discs = <String, DiscUnit>{
    for (final VideoBookRow row in targets) ..._titleDiscs(row),
  };
  final Set<String> candidateKeys = candidates.map(platformPathKey).toSet();
  final List<String> discStreams = <String>[
    for (final DiscUnit disc in discs.values)
      for (final String path
          in await listDiscStreamFiles(disc) ?? const <String>[])
        if (!stillReferenced.contains(platformPathKey(path)) &&
            candidateKeys.add(platformPathKey(path)))
          path,
  ];
  LocalFileDeleteReport report = const LocalFileDeleteReport();
  if (candidates.isNotEmpty || discStreams.isNotEmpty) {
    await _runHook(
      'beforeDelete',
      () => localFileHooks?.beforeDelete?.call(<String>[
        ...candidates,
        ...discStreams,
      ]),
    );
    report = await deleteLocalVideoFiles(
      candidates: candidates,
      stillReferenced: stillReferenced,
    );
    report = report.merge(
      await deleteLocalVideoFiles(
        candidates: discStreams,
        stillReferenced: stillReferenced,
        clearReadOnly: true,
      ),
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
    final bool remains = await videoBookFilesOnDisk(
      row,
      fileExists: fileExists,
    );
    (remains ? filesRemain : archived).add(row.bookUid);
  }
  final List<String> marking = <String>[...archived, if (shareMark) ...already];
  if (marking.isNotEmpty) {
    await database.markVideoBooksArchived(
      marking,
      now().millisecondsSinceEpoch,
      share: shareMark,
    );
  }
  return VideoArchiveResult(
    archived: archived,
    alreadyArchived: already,
    notArchivable: notArchivable,
    filesRemain: filesRemain,
    discsInUse: discsInUse,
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
