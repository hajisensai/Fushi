library;

export 'package:fushi_engine/media/video/metadata/video_local_extra_classifier.dart';

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' show min;

import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdate, Value;
import 'package:fushi_engine/foundation/isolating_commit.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi_engine/media/video/bluray/bluray_disc_extras.dart';
import 'package:fushi_engine/media/video/bluray/bluray_library_title.dart';
import 'package:fushi_engine/media/video/bluray/bluray_source.dart'
    show blurayDiscRootForPlaylistPath, isBlurayPlaylistPath;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show isDiscMemberPath;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_local_extra_classifier.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_nfo_reader.dart';
import 'package:fushi_engine/media/video/metadata/video_sidecar_artifact_store.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_scope.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart'
    show
        VideoNameInfo,
        directorySeasonOfVideoPath,
        parseVideoFilename,
        parseVideoFilenames;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

/// NFO 探测 / XML 解析 / 占位分集批量解析切入后台 isolate（`computeWithRoots`）的路径数门槛。
const int _kBackgroundWorkThreshold = 32;

typedef _NfoProbeTarget = ({String sourceRoot, List<String> videoPaths});

typedef _NfoProbeInput = ({
  List<_NfoProbeTarget> works,
  List<String>? knownExistingNfoPaths,
});

typedef _NfoProbeOutput = ({
  List<int?> newestModifiedMs,
  List<String> existingNfoPaths,
});

_NfoProbeOutput _probeWorksNfoState(_NfoProbeInput input) =>
    VideoNfoReader.probeWorksNfoStateSync(
      input.works,
      knownExistingNfoPaths: input.knownExistingNfoPaths,
    );

typedef _NfoReadWorkInput = ({
  String sourceRoot,
  String fallbackTitle,
  List<String> videoPaths,
  Map<String, int> assignedSeasonByPath,
});

typedef _NfoReadBatchInput = ({
  List<_NfoReadWorkInput> works,
  Map<String, String> generatedSha256ByKey,
});

List<VideoMetadataWork?> _readWorksNfoBatch(_NfoReadBatchInput input) =>
    <VideoMetadataWork?>[
      for (final _NfoReadWorkInput work in input.works)
        VideoNfoReader.readForPathsSync(
          sourceRoot: work.sourceRoot,
          fallbackTitle: work.fallbackTitle,
          videoPaths: work.videoPaths,
          assignedSeasonByPath: work.assignedSeasonByPath,
          generatedSha256ByKey: input.generatedSha256ByKey,
        ),
    ];

typedef _ProvisionalMemberInput = ({
  String bookUid,
  String namingText,
  int? directorySeason,
});

String _decodedNamingBasename(String path) {
  final List<String> segments = path
      .split(RegExp(r'[\\/]+'))
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .toList(growable: false);
  final String last = segments.isEmpty ? path : segments.last;
  if (!path.startsWith('http://') && !path.startsWith('https://')) {
    return last;
  }
  try {
    return Uri.decodeComponent(last);
  } catch (_) {
    return last;
  }
}

/// 顶层纯函数：为占位作品成员批量计算 `(season, episode)?`，与 [localEpisodeKeyFor]
/// 在无单集 pin 时的口径完全等价，且把文件名规则解析合并成一次 FFI 调用（大库跑在后台 isolate）。
Map<String, (int, int)?> _computeProvisionalEpisodeKeys(
  List<_ProvisionalMemberInput> members,
) {
  if (members.isEmpty) return const <String, (int, int)?>{};
  final List<String> basenames = <String>[
    for (final _ProvisionalMemberInput member in members)
      _decodedNamingBasename(member.namingText),
  ];
  final List<VideoNameInfo> parsed = parseVideoFilenames(basenames);
  final Map<String, (int, int)?> result = <String, (int, int)?>{};
  for (int i = 0; i < members.length; i++) {
    final _ProvisionalMemberInput member = members[i];
    final VideoNameInfo info = parsed[i];
    final int? episode = info.episode;
    if (episode == null) {
      result[member.bookUid] = null;
      continue;
    }
    if (member.directorySeason case final int dirSeason) {
      result[member.bookUid] = (dirSeason, episode);
      continue;
    }
    if (info.season case final int fileSeason) {
      result[member.bookUid] = (fileSeason, episode);
      continue;
    }
    final int season = directorySeasonOfVideoPath(member.namingText) ?? 1;
    result[member.bookUid] = (season, episode);
  }
  return result;
}

/// 一条本地特典该挂到哪部作品。只带键：标题、封面与「还在不在」写入时现读。
typedef _LocalExtraBinding = ({String bookUid, int workId, String kind});

typedef _SettledNfoCheck = ({
  String sourceRoot,
  List<String> videoPaths,
  int updatedAt,
});

/// 某个来源（或无来源范围）最近一次收敛无写入时的稳态快照。
class _SettledVideoIndexScope {
  const _SettledVideoIndexScope({
    required this.dbGeneration,
    required this.dataVersion,
    required this.rootPath,
    required this.videoGroupingMode,
    required this.nfoChecks,
    required this.totalVideoPaths,
  });

  final int dbGeneration;
  final int dataVersion;
  final String rootPath;
  final String videoGroupingMode;
  final List<_SettledNfoCheck> nfoChecks;
  final int totalVideoPaths;
}

/// 按 [FushiDatabase] 实例跟踪与本地视频作品索引相关的表写入代次：
/// - 只要相关表未变、外部 SQLite 连接未推进 `PRAGMA data_version`、来源根与分组模式
///   未变、且磁盘上没有比作品 `updatedAt` 更新的 NFO，即可直接跳过全表读取、作品规划与
///   NFO 解析。
/// - 刻意不监听 `media_sources`（扫描收尾会写 `lastScannedAt` / `mediaCount`，与索引
///   结果无关）；`rootPath` 与 `videoGroupingMode` 直接同传入的 `source` 核对。
class _VideoMetadataIndexTracker {
  _VideoMetadataIndexTracker._(this._database) {
    VideoLibraryProjection.rowsTouched(
      _database,
      alsoTables: <ResultSetImplementation<dynamic, dynamic>>[
        _database.mediaCollections,
        _database.mediaCollectionItems,
        _database.videoMetadataWorks,
        _database.videoMetadataSeasons,
        _database.videoMetadataEpisodes,
        _database.videoMetadataProviderIdentities,
        _database.videoMetadataExtras,
        _database.videoScrapeMeta,
        _database.collectionScrapeMeta,
        _database.videoDirectorySeasons,
        _database.videoEpisodeBindingOverrides,
        _database.videoSidecarArtifacts,
      ],
    ).listen((Set<TableUpdate> _) => _dbGeneration++);
  }

  static final Expando<_VideoMetadataIndexTracker> _byDatabase =
      Expando<_VideoMetadataIndexTracker>('VideoMetadataIndexTracker');

  static _VideoMetadataIndexTracker of(FushiDatabase database) =>
      _byDatabase[database] ??= _VideoMetadataIndexTracker._(database);

  final FushiDatabase _database;
  int _dbGeneration = 0;
  final Map<int, _SettledVideoIndexScope> _settled =
      <int, _SettledVideoIndexScope>{};

  int get dbGeneration => _dbGeneration;

  _SettledVideoIndexScope? settledFor(int scopeId) => _settled[scopeId];

  void markSettled(int scopeId, _SettledVideoIndexScope state) {
    _settled[scopeId] = state;
  }

  void invalidate(int scopeId) {
    _settled.remove(scopeId);
  }

  Future<int> readDataVersion() async =>
      (await _database
              .customSelect(
                'SELECT data_version AS v FROM pragma_data_version()',
              )
              .getSingle())
          .read<int>('v');
}

/// 扫描完成后的本地作品索引：即使尚未联网刮削，也建立可展示的规范作品；同时绑定
/// 唯一可判定归属的本地预告/花絮。
///
/// 索引的单位是刮削范围（`video_scrape_scope.dart`）：已登记的本机视频来源，或
/// 无来源范围 [sourcelessLocalVideoScrapeScope]（「导入文件夹（仅此一次）」扫完删掉
/// 临时来源行后、手动导入的单文件、来源被移除后留下的视频）。无来源范围与刮削链
/// 同口径：成员按 [videoBookInScrapeScope] 取，NFO / 作品根的边界按
/// [videoScrapeRootFor] 现算（BUG-5418：修前只认来源行，一次性导入的视频永远没有
/// 本地作品与特典绑定，`SPs\` 里的特典在系列墙上各自成卡）。
class VideoSourceMetadataIndexer {
  const VideoSourceMetadataIndexer(this.database);

  final FushiDatabase database;

  /// 返回这一轮有没有真的写库（新建 / 重写作品、绑定 / 解绑特典）。
  ///
  /// 启动时对每个来源都跑一遍（HomePage 回填），所以「什么都没变」必须是零写入、
  /// 零 NFO 解析：旧实现对每个带 NFO 的已有作品都整部 `apply` 重写、对每个特典
  /// 都删一次插一次，调用方再无条件整页刷新视频库——每次打开 app 都像在重新
  /// 加载资料。
  ///
  /// [scannedNfoPaths]：调用方（如刚完整递归列完本机目录树的 `SourceLibraryScanner`）
  /// 已掌握来源根目录下的全部 `.nfo` 路径时传入，已建档的作品据此免去列目录（空列表连
  /// stat 都不做）。省略（null）时按目录探测磁盘 NFO。
  ///
  /// 这份清单是列目录那一刻的快照，到索引时中间隔着整个导入过程，期间落盘的 NFO 不在
  /// 里面。已建档的作品漏看一轮没关系：那份 NFO 仍比作品行的 `updatedAt` 新，下一轮会
  /// 读到。还没建档的作品漏看就是永久的——占位资料的 `updatedAt` 晚于它，以后都当成
  /// 已经吃进去——所以那些作品建档前一律现探磁盘，不看清单。
  Future<bool> index(SourceLibraryRow source, {List<String>? scannedNfoPaths}) {
    if (source.mediaKind != SourceLibraryKind.video.dbValue ||
        source.transport != 'local' ||
        source.videoGroupingMode == 'folder' ||
        // 一次性导入的临时行扫完即删：在它上面建的绑定没有意义，行删掉后由无来源
        // 范围（调用方在删行后索引 [sourcelessLocalVideoScrapeScope]）接手。
        isOneShotImportSource(source)) {
      return Future<bool>.value(false);
    }
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) return Future<bool>.value(false);
    // 门只挡 maintenance：在线刮削、别端同步、删视频都能与本轮并行改作品行。判「还没
    // 建档」因此一律在写入的那个事务里现读（[_settle]）。
    return _indexUnlocked(
      source,
      scannedNfoPaths: scannedNfoPaths,
    ).whenComplete(lease.release);
  }

  /// 一次建档 / 取作品行的作品部数。
  static const int _blockSize = 100;

  static Future<_NfoProbeOutput> _probeNfoState(
    List<_NfoProbeTarget> targets, {
    required int totalVideoPaths,
    List<String>? scannedNfoPaths,
  }) async {
    if (targets.isEmpty) {
      return (
        newestModifiedMs: const <int?>[],
        existingNfoPaths: const <String>[],
      );
    }
    if (scannedNfoPaths != null && scannedNfoPaths.isEmpty) {
      return (
        newestModifiedMs: List<int?>.filled(targets.length, null),
        existingNfoPaths: const <String>[],
      );
    }
    final _NfoProbeInput input = (
      works: targets,
      knownExistingNfoPaths: scannedNfoPaths,
    );
    if (totalVideoPaths >= _kBackgroundWorkThreshold ||
        scannedNfoPaths == null) {
      return computeWithRoots(
        _probeWorksNfoState,
        input,
        debugName: 'video-nfo-probe',
      );
    }
    return _probeWorksNfoState(input);
  }

  /// 一块作品的 NFO 状态，与 [targets] 同序。[scannedNfoPaths] 只对已建档
  /// （[established]）的作品作数，其余现探磁盘（理由见 [index]）。
  static Future<_NfoProbeOutput> _probeBlockNfoState(
    List<_NfoProbeTarget> targets, {
    required List<bool> established,
    required int totalVideoPaths,
    List<String>? scannedNfoPaths,
  }) async {
    if (scannedNfoPaths == null || !established.contains(false)) {
      return _probeNfoState(
        targets,
        totalVideoPaths: totalVideoPaths,
        scannedNfoPaths: scannedNfoPaths,
      );
    }
    final List<int?> newest = List<int?>.filled(targets.length, null);
    final Set<String> existing = <String>{};
    for (final bool known in const <bool>[true, false]) {
      final List<int> indices = <int>[
        for (int i = 0; i < targets.length; i++)
          if (established[i] == known) i,
      ];
      final _NfoProbeOutput part = await _probeNfoState(
        <_NfoProbeTarget>[for (final int i in indices) targets[i]],
        totalVideoPaths: totalVideoPaths,
        scannedNfoPaths: known ? scannedNfoPaths : null,
      );
      for (int k = 0; k < indices.length; k++) {
        newest[indices[k]] = part.newestModifiedMs[k];
      }
      existing.addAll(part.existingNfoPaths);
    }
    return (
      newestModifiedMs: newest,
      existingNfoPaths: existing.toList(growable: false),
    );
  }

  Future<bool> _indexUnlocked(
    SourceLibraryRow source, {
    List<String>? scannedNfoPaths,
  }) async {
    final _VideoMetadataIndexTracker tracker = _VideoMetadataIndexTracker.of(
      database,
    );
    // 先 await 一次 data_version 查询，确保前面紧挨着执行的写库产生的 Drift tableUpdates
    // 微任务已完成投递，再读取 dbGeneration。
    final int startDataVersion = await tracker.readDataVersion();
    final int startGen = tracker.dbGeneration;
    final _SettledVideoIndexScope? settled = tracker.settledFor(source.id);
    if (settled != null &&
        settled.dbGeneration == startGen &&
        settled.dataVersion == startDataVersion &&
        settled.rootPath == source.rootPath &&
        settled.videoGroupingMode == source.videoGroupingMode) {
      if (settled.nfoChecks.isEmpty ||
          (scannedNfoPaths != null && scannedNfoPaths.isEmpty)) {
        return false;
      }
      final _NfoProbeOutput probe = await _probeNfoState(
        <_NfoProbeTarget>[
          for (final _SettledNfoCheck check in settled.nfoChecks)
            (sourceRoot: check.sourceRoot, videoPaths: check.videoPaths),
        ],
        totalVideoPaths: settled.totalVideoPaths,
        scannedNfoPaths: scannedNfoPaths,
      );
      bool hasNewerNfo = false;
      for (int i = 0; i < settled.nfoChecks.length; i++) {
        final int? newestMs = probe.newestModifiedMs[i];
        if (newestMs != null && newestMs > settled.nfoChecks[i].updatedAt) {
          hasNewerNfo = true;
          break;
        }
      }
      if (!hasNewerNfo && tracker.dbGeneration == startGen) {
        return false;
      }
      tracker.invalidate(source.id);
    } else if (settled != null) {
      tracker.invalidate(source.id);
    }

    // 认领孤儿蓝光标题要把它们挂到一个真实来源行上；无来源范围没有扫描根、也没有
    // 可写的来源 id，不认领（它们本身就落在无来源范围里，下面照常索引）。
    bool changed =
        !isSourcelessVideoScrapeScope(source) &&
        await _adoptOrphanBlurayTitles(source);
    bool hadUnsettled = false;

    final VideoLibraryPlanSnapshot snapshot =
        await VideoLibraryPlanSnapshot.load(database);
    final List<VideoBookRow> sourceBooks = snapshot.books
        .where((VideoBookRow row) => videoBookInScrapeScope(row, source))
        .toList(growable: false);
    final AssignedDirectorySeasons directorySeasons =
        await AssignedDirectorySeasons.load(database);
    final Map<String, (int, int?)> assignedDirectories;
    if (directorySeasons.isEmpty || sourceBooks.isEmpty) {
      assignedDirectories = const <String, (int, int?)>{};
    } else {
      final Map<String, int> seasons = directorySeasons.seasonsOf(sourceBooks);
      if (seasons.isEmpty) {
        assignedDirectories = const <String, (int, int?)>{};
      } else {
        final Map<String, (int, int)> pins = await database
            .getPinnedVideoEpisodes(seasons.keys);
        assignedDirectories = <String, (int, int?)>{
          for (final MapEntry<String, int> entry in seasons.entries)
            entry.key: pins[entry.key] ?? (entry.value, null),
        };
      }
    }

    bool hasDiscMembers = false;
    bool hasUnresolvedPaths = false;
    final List<String> sourceBookPaths = List<String>.filled(
      sourceBooks.length,
      '',
    );
    for (int i = 0; i < sourceBooks.length; i++) {
      final String localPath = rootRegistry.localPathOrEmpty(
        sourceBooks[i].videoPath,
      );
      sourceBookPaths[i] = localPath;
      if (localPath.isEmpty) {
        hasUnresolvedPaths = true;
      } else if (isDiscMemberPath(localPath)) {
        hasDiscMembers = true;
      }
    }
    final Map<String, String> discExtras = hasDiscMembers
        ? await discMemberExtras(sourceBookPaths)
        : const <String, String>{};

    final List<VideoSourceScrapeWork> allWorks =
        await VideoSourceWorkPlanner(database).plan(
          source,
          snapshot: snapshot,
          discExtras: discExtras,
          assignedDirectories: assignedDirectories,
        );
    final List<VideoSourceScrapeWork> works = <VideoSourceScrapeWork>[
      for (final VideoSourceScrapeWork work in allWorks)
        if (work.members.any(
          (VideoBookRow member) =>
              classifyLocalVideoExtra(
                rootRegistry.localPathOrEmpty(member.videoPath),
              ) ==
              null,
        ))
          work,
    ];
    final VideoMetadataDatabaseStore store = VideoMetadataDatabaseStore(
      database,
    );
    final Map<int, _IndexedWorkRoot> indexed = <int, _IndexedWorkRoot>{};
    final List<_SettledNfoCheck> settledNfoChecks = <_SettledNfoCheck>[];
    int totalSettledVideoPaths = 0;
    for (int start = 0; start < works.length; start += _blockSize) {
      final List<VideoSourceScrapeWork> block = works.sublist(
        start,
        min(start + _blockSize, works.length),
      );
      final _KnownWorks known = await _knownWorks(block);
      final List<List<String>> blockVideoPaths = <List<String>>[];
      final List<String> blockScopeRoots = <String>[];
      final List<_NfoProbeTarget> probeTargets = <_NfoProbeTarget>[];
      int totalBlockPaths = 0;
      for (final VideoSourceScrapeWork work in block) {
        final List<String> videoPaths = <String>[
          for (final VideoBookRow member in work.members)
            rootRegistry.localPathOrEmpty(member.videoPath),
        ];
        final String scopeRoot = videoScrapeRootFor(source, videoPaths);
        blockVideoPaths.add(videoPaths);
        blockScopeRoots.add(scopeRoot);
        probeTargets.add((sourceRoot: scopeRoot, videoPaths: videoPaths));
        totalBlockPaths += videoPaths.length;
      }

      final _NfoProbeOutput probe = await _probeBlockNfoState(
        probeTargets,
        established: <bool>[
          for (final VideoSourceScrapeWork work in block)
            known.of(work) != null,
        ],
        totalVideoPaths: totalBlockPaths,
        scannedNfoPaths: scannedNfoPaths,
      );

      final List<
        ({
          VideoSourceScrapeWork work,
          String scopeRoot,
          List<String> videoPaths,
          DateTime? nfoModifiedAt,
          bool needsNfoRead,
        })
      >
      pendingUnsettled =
          <
            ({
              VideoSourceScrapeWork work,
              String scopeRoot,
              List<String> videoPaths,
              DateTime? nfoModifiedAt,
              bool needsNfoRead,
            })
          >[];
      final List<_NfoReadWorkInput> nfoReadInputs = <_NfoReadWorkInput>[];
      final List<int> nfoReadPendingIndices = <int>[];
      int totalNfoReadPaths = 0;

      for (int i = 0; i < block.length; i++) {
        final VideoSourceScrapeWork work = block[i];
        final VideoMetadataWorkRow? existing = known.of(work);
        final List<String> videoPaths = blockVideoPaths[i];
        final String scopeRoot = blockScopeRoots[i];
        final int? nfoModifiedMs = probe.newestModifiedMs[i];
        if (existing != null) {
          // 已建档作品：NFO 自作品行上次落库后没改过（或根本没有 NFO），这次读到的
          // 内容上次已经吃进去了（在线刮削也经 mergeNfoAuthority 合并过），下面的
          // 分支必然保留现行——直接跳过，不解析 NFO。
          if (nfoModifiedMs == null || nfoModifiedMs <= existing.updatedAt) {
            indexed[existing.id] = _indexedRoot(existing.id, work, scopeRoot);
            settledNfoChecks.add((
              sourceRoot: scopeRoot,
              videoPaths: videoPaths,
              updatedAt: existing.updatedAt,
            ));
            totalSettledVideoPaths += videoPaths.length;
            continue;
          }
        }
        hadUnsettled = true;
        final bool needsNfoRead = nfoModifiedMs != null;
        final int pendingIndex = pendingUnsettled.length;
        pendingUnsettled.add((
          work: work,
          scopeRoot: scopeRoot,
          videoPaths: videoPaths,
          nfoModifiedAt: existing != null && nfoModifiedMs != null
              ? DateTime.fromMillisecondsSinceEpoch(nfoModifiedMs)
              : null,
          needsNfoRead: needsNfoRead,
        ));
        if (needsNfoRead) {
          final Map<String, int> assignedSeasonByPath = <String, int>{};
          if (!directorySeasons.isEmpty) {
            for (final String path in videoPaths) {
              final int? season = directorySeasons.seasonOfLocal(path);
              if (season != null) assignedSeasonByPath[path] = season;
            }
          }
          nfoReadInputs.add((
            sourceRoot: scopeRoot,
            fallbackTitle: work.title,
            videoPaths: videoPaths,
            assignedSeasonByPath: assignedSeasonByPath,
          ));
          nfoReadPendingIndices.add(pendingIndex);
          totalNfoReadPaths += videoPaths.length;
        }
      }

      if (pendingUnsettled.isEmpty) continue;

      final List<VideoMetadataWork?> nfoMetadataByPending =
          List<VideoMetadataWork?>.filled(pendingUnsettled.length, null);
      if (nfoReadInputs.isNotEmpty) {
        final Map<String, String> generatedSha256ByKey = <String, String>{};
        for (final String nfoPath in probe.existingNfoPaths) {
          final String norm = p.normalize(p.absolute(nfoPath));
          final VideoSidecarArtifactRow? artifact = await database
              .getVideoSidecarArtifactByPath(rootRegistry.toStored(norm));
          if (artifact != null) {
            final String key = Platform.isWindows ? norm.toLowerCase() : norm;
            generatedSha256ByKey[key] = artifact.sha256.toLowerCase();
          }
        }
        final _NfoReadBatchInput readInput = (
          works: nfoReadInputs,
          generatedSha256ByKey: generatedSha256ByKey,
        );
        final List<VideoMetadataWork?> readResults =
            totalNfoReadPaths >= _kBackgroundWorkThreshold
            ? await computeWithRoots(
                _readWorksNfoBatch,
                readInput,
                debugName: 'video-nfo-read',
              )
            : _readWorksNfoBatch(readInput);
        for (int k = 0; k < nfoReadPendingIndices.length; k++) {
          nfoMetadataByPending[nfoReadPendingIndices[k]] = readResults[k];
        }
      }

      final List<_WorkToSettle> unsettled = <_WorkToSettle>[
        for (int i = 0; i < pendingUnsettled.length; i++)
          _WorkToSettle(
            work: pendingUnsettled[i].work,
            scopeRoot: pendingUnsettled[i].scopeRoot,
            nfoModifiedAt: pendingUnsettled[i].nfoModifiedAt,
            nfoMetadata: nfoMetadataByPending[i],
          ),
      ];

      // 占位作品的成员 (季, 集) 键批量在后台 isolate 算好，避免写事务里逐文件跨 FFI。
      final List<_ProvisionalMemberInput> provisionalMembers =
          <_ProvisionalMemberInput>[];
      final Set<String> seenProvisionalUids = <String>{};
      for (final _WorkToSettle item in unsettled) {
        if (item.nfoMetadata != null) continue;
        for (final VideoBookRow member in item.work.members) {
          if (!seenProvisionalUids.add(member.bookUid)) continue;
          provisionalMembers.add((
            bookUid: member.bookUid,
            namingText: storedPathNamingText(member.videoPath),
            directorySeason: directorySeasons.seasonOf(member.videoPath),
          ));
        }
      }
      final Map<String, (int, int)?> precomputedLocalKeys =
          provisionalMembers.isEmpty
          ? const <String, (int, int)?>{}
          : provisionalMembers.length >= _kBackgroundWorkThreshold
          ? await computeWithRoots(
              _computeProvisionalEpisodeKeys,
              provisionalMembers,
              debugName: 'video-provisional-keys',
            )
          : _computeProvisionalEpisodeKeys(provisionalMembers);

      final List<({int? workId, bool written})> settledBlock =
          await commitInBlocks(
            unsettled,
            commit: (List<_WorkToSettle> part) => database.transaction(
              () => _settle(
                part,
                store,
                snapshotDirectorySeasons: directorySeasons,
                precomputedLocalKeys: precomputedLocalKeys,
              ),
            ),
            blockSize: _blockSize,
          );
      for (int i = 0; i < unsettled.length; i++) {
        final (:int? workId, :bool written) = settledBlock[i];
        if (workId == null) continue;
        if (written) changed = true;
        indexed[workId] = _indexedRoot(
          workId,
          unsettled[i].work,
          unsettled[i].scopeRoot,
        );
      }
    }

    final Set<String> discExtraUids = <String>{};
    final List<_LocalExtraBinding> bindings = <_LocalExtraBinding>[];
    for (int i = 0; i < sourceBooks.length; i++) {
      final VideoBookRow book = sourceBooks[i];
      final String localPath = sourceBookPaths[i];
      final VideoLocalExtraMatch? match = classifyLocalVideoExtra(localPath);
      final String? discMain = discExtras.isEmpty
          ? null
          : discExtras[normalizeVideoPath(localPath)];
      final _IndexedWorkRoot? owner;
      if (match != null) {
        owner = _ownerByDirectory(indexed.values, localPath);
      } else if (discMain != null) {
        discExtraUids.add(book.bookUid);
        // 蓝光特典挂在同盘父标题的作品下：同一个 PLAYLIST 目录里可能并排着几条
        // 正片级标题，按目录就近会二义，按「含父标题那条 .mpls 的作品」才唯一。
        // 正片不在库时父标题是顶上来的最长特典，它自己进了计划、有作品
        // （[discMemberExtras]）。
        final String main = normalizeVideoPath(discMain);
        final List<_IndexedWorkRoot> candidates = <_IndexedWorkRoot>[
          for (final _IndexedWorkRoot value in indexed.values)
            if (value.memberPaths.contains(main)) value,
        ];
        owner = candidates.length == 1 ? candidates.single : null;
      } else {
        continue;
      }
      if (owner == null) continue;
      bindings.add((
        bookUid: book.bookUid,
        workId: owner.workId,
        kind: _kindName(match?.kind ?? VideoMetadataExtraKind.extra),
      ));
    }
    if (await _dropStaleDiscExtraEpisodes(discExtraUids)) changed = true;
    if (await _bindLocalExtras(bindings)) changed = true;

    if (!changed && !hadUnsettled && !hasDiscMembers && !hasUnresolvedPaths) {
      final int endDataVersion = await tracker.readDataVersion();
      if (tracker.dbGeneration == startGen &&
          endDataVersion == startDataVersion) {
        tracker.markSettled(
          source.id,
          _SettledVideoIndexScope(
            dbGeneration: startGen,
            dataVersion: startDataVersion,
            rootPath: source.rootPath,
            videoGroupingMode: source.videoGroupingMode,
            nfoChecks: settledNfoChecks,
            totalVideoPaths: totalSettledVideoPaths,
          ),
        );
      }
    }
    return changed;
  }

  /// 没有身份可以重刮的 [works] 按现在的季号更新绑定。目录指定变了之后用：[index] 不动已建档的
  /// 作品。[changedBooks] 是季号变了的文件。
  ///
  /// 从没认出过的重建本地资料（外部 NFO，没有就是占位）；资料来自停用的资料源的，资料留着，只
  /// 重排 [changedBooks]。
  Future<void> rebuildUnidentified(
    SourceLibraryRow source,
    List<VideoSourceScrapeWork> works, {
    required Set<String> changedBooks,
  }) async {
    final VideoMetadataDatabaseStore store = VideoMetadataDatabaseStore(
      database,
    );
    final VideoNfoReader nfoReader = VideoNfoReader(
      generatedArtifactChecker: DatabaseSidecarGeneratedArtifactChecker(
        database,
      ),
    );
    final AssignedDirectorySeasons directorySeasons =
        await AssignedDirectorySeasons.load(database);
    for (final VideoSourceScrapeWork work in works) {
      final List<String> videoPaths = <String>[
        for (final VideoBookRow member in work.members)
          rootRegistry.localPathOrEmpty(member.videoPath),
      ];
      final VideoMetadataWork? nfo = await nfoReader.readForPaths(
        sourceRoot: videoScrapeRootFor(source, videoPaths),
        fallbackTitle: work.title,
        videoPaths: videoPaths,
        directorySeasons: directorySeasons,
      );
      await database.transaction(() async {
        // 读 NFO 期间可能已有新的指定或作品身份。过期的重建不能盖掉更新一轮的结果。
        if (await store.reusableLookup(work) != null) return;
        if (await store.confirmedLookup(work) != null) {
          await store.rebindMovedBooks(work, changedBooks);
          return;
        }
        final AssignedDirectorySeasons current =
            await AssignedDirectorySeasons.load(database);
        if (work.members.any(
          (VideoBookRow member) =>
              current.seasonOf(member.videoPath) !=
              directorySeasons.seasonOf(member.videoPath),
        )) {
          return;
        }
        // 逐文件指定的集也要出现在占位卡片里，否则指定不会有落点。
        final VideoMetadataWork metadata =
            nfo ??
            _provisional(
              work,
              current,
              pins: await database.getPinnedVideoEpisodes(
                work.members.map((VideoBookRow member) => member.bookUid),
              ),
            );
        await store.apply(
          work,
          metadata,
          preserveExistingLegacyProjection: true,
          seasonEpisodesAuthoritative: metadata.seasons.isNotEmpty,
        );
      });
    }
  }

  /// 把 [works] 建档：已有作品行的保留，没有的写 NFO 资料或占位，返回同序的作品行 id；
  /// 合集或全部成员在规划之后被删掉的作品不建，id 为 null。
  /// 调用方已开事务——「有没有作品行」在同一个事务里现读，别的写手在读 NFO 的那段时间里
  /// 刮好的作品不会被占位资料顶掉。
  Future<List<({int? workId, bool written})>> _settle(
    List<_WorkToSettle> planned,
    VideoMetadataDatabaseStore store, {
    AssignedDirectorySeasons? snapshotDirectorySeasons,
    Map<String, (int, int)?>? precomputedLocalKeys,
  }) async {
    final List<_WorkToSettle?> present = await _stillPresent(planned);
    final List<_WorkToSettle> works = present.nonNulls.toList(growable: false);
    final Iterator<({int workId, bool written})> settled =
        (await _settlePresent(
          works,
          store,
          snapshotDirectorySeasons: snapshotDirectorySeasons,
          precomputedLocalKeys: precomputedLocalKeys,
        )).iterator;
    return <({int? workId, bool written})>[
      for (final _WorkToSettle? w in present)
        if (w != null && settled.moveNext())
          settled.current
        else
          (workId: null, written: false),
    ];
  }

  /// [planned] 去掉规划之后被删掉的成员；合集没了、或一个成员都不剩的为 null。
  Future<List<_WorkToSettle?>> _stillPresent(
    List<_WorkToSettle> planned,
  ) async {
    final Map<String, VideoBookRow> books = await database
        .videoBooksByUids(<String>{
          for (final _WorkToSettle w in planned)
            for (final VideoBookRow member in w.work.members) member.bookUid,
        });
    final Map<int, MediaCollectionRow> collections = await database
        .getMediaCollectionsByIds(<int>{
          for (final _WorkToSettle w in planned) ?w.work.collection?.id,
        });
    return <_WorkToSettle?>[
      for (final _WorkToSettle w in planned)
        w.withMembers(
          w.work.collection == null ||
                  collections.containsKey(w.work.collection!.id)
              ? <VideoBookRow>[
                  for (final VideoBookRow member in w.work.members)
                    if (books.containsKey(member.bookUid)) member,
                ]
              : const <VideoBookRow>[],
        ),
    ];
  }

  Future<List<({int workId, bool written})>> _settlePresent(
    List<_WorkToSettle> works,
    VideoMetadataDatabaseStore store, {
    AssignedDirectorySeasons? snapshotDirectorySeasons,
    Map<String, (int, int)?>? precomputedLocalKeys,
  }) async {
    final _KnownWorks known = await _knownWorks(<VideoSourceScrapeWork>[
      for (final _WorkToSettle w in works) w.work,
    ]);
    final List<({int workId, bool written})?> settled =
        List<({int workId, bool written})?>.filled(works.length, null);
    final List<int> placeholders = <int>[];
    for (int i = 0; i < works.length; i++) {
      final _WorkToSettle w = works[i];
      final VideoMetadataWorkRow? existing = known.of(w.work);
      if (existing == null) {
        if (w.nfoMetadata == null) placeholders.add(i);
        continue;
      }
      // A source rescan never replaces an established AniDB identity (or
      // its TMDB cross references) from a sidecar snapshot. With no external
      // NFO it also preserves pre-AniDB metadata and historical identities;
      // the canonical scrape path can migrate those only after AniDB has
      // resolved successfully instead of erasing them during local indexing.
      //
      // [_WorkToSettle.nfoModifiedAt] 为空 = 预取时还没有作品行，这一行是读 NFO 期间别的
      // 写手刚写的；有值则按此刻的 updatedAt 再比一次，期间被重写过的也算吃进去了。
      final DateTime? nfoModifiedAt = w.nfoModifiedAt;
      if (w.nfoMetadata == null ||
          nfoModifiedAt == null ||
          nfoModifiedAt.millisecondsSinceEpoch <= existing.updatedAt ||
          (await store.confirmedLookup(w.work))?.provider ==
              VideoMetadataProviderKind.anidb) {
        settled[i] = (workId: existing.id, written: false);
      }
    }
    if (placeholders.isNotEmpty) {
      final AssignedDirectorySeasons directorySeasons =
          await AssignedDirectorySeasons.load(database);
      final bool precomputedValid =
          precomputedLocalKeys != null &&
          snapshotDirectorySeasons != null &&
          !placeholders.any(
            (int i) => works[i].work.members.any(
              (VideoBookRow member) =>
                  directorySeasons.seasonOf(member.videoPath) !=
                  snapshotDirectorySeasons.seasonOf(member.videoPath),
            ),
          );
      final Map<String, (int, int)?>? usableKeys = precomputedValid
          ? precomputedLocalKeys
          : null;
      final List<int> ids = await store.applyPlaceholders(
        <({VideoSourceScrapeWork work, VideoMetadataWork metadata})>[
          for (final int i in placeholders)
            (
              work: works[i].work,
              metadata: _provisional(
                works[i].work,
                directorySeasons,
                precomputedLocalKeys: usableKeys,
              ),
            ),
        ],
        precomputedLocalKeys: usableKeys,
      );
      for (int k = 0; k < placeholders.length; k++) {
        settled[placeholders[k]] = (workId: ids[k], written: true);
      }
    }
    for (int i = 0; i < works.length; i++) {
      if (settled[i] != null) continue;
      final VideoMetadataWork metadata = works[i].nfoMetadata!;
      // 有季因为手动指定落不下去：整份先不落，作品行的 updatedAt 不动，指定清除或改过之后
      // 下一次索引还会读到它。落一半会每次启动都重写一遍。
      if (known.of(works[i].work) case final VideoMetadataWorkRow existing) {
        final Set<int> unclear = await store.unclearSeasons(
          works[i].work,
          metadata,
        );
        if (unclear.isNotEmpty) {
          await store.recordSkippedSeasons(metadata.title, unclear);
          settled[i] = (workId: existing.id, written: false);
          continue;
        }
      }
      settled[i] = (
        workId: (await store.apply(
          works[i].work,
          metadata,
          seasonEpisodesAuthoritative: metadata.seasons.isNotEmpty,
        )).workId,
        written: true,
      );
    }
    return settled.nonNulls.toList();
  }

  /// 把本地特典绑到各自的作品，返回有没有写库。绑定没变的不写，免得每次启动都刷新
  /// updatedAt、触发展示层整页重载。
  ///
  /// [bindings] 是按索引开头的快照配出来的，规划、探测、建档期间视频和作品都可能被删。
  /// 视频行与作品行因此在写入的事务里现读，少了任何一头的不绑；标题、封面也取现读的。
  Future<bool> _bindLocalExtras(List<_LocalExtraBinding> bindings) async {
    if (bindings.isEmpty) return false;
    return database.transaction(() async {
      final Map<String, VideoBookRow> books = await database.videoBooksByUids(
        <String>{for (final _LocalExtraBinding b in bindings) b.bookUid},
      );
      final Set<int> workIds = <int>{
        for (final VideoMetadataWorkRow row in await database.videoWorksByIds(
          <int>{for (final _LocalExtraBinding b in bindings) b.workId},
        ))
          row.id,
      };
      final List<({VideoBookRow book, int workId, String kind})> live =
          <({VideoBookRow book, int workId, String kind})>[
            for (final (:String bookUid, :int workId, :String kind) in bindings)
              if (books[bookUid] case final VideoBookRow book
                  when workIds.contains(workId))
                (book: book, workId: workId, kind: kind),
          ];
      if (live.isEmpty) return false;
      final List<String> uids = <String>[
        for (final (:VideoBookRow book, workId: _, kind: _) in live)
          book.bookUid,
      ];
      final Map<String, VideoMetadataExtraRow> current = await database
          .getVideoMetadataExtrasByBooks(uids);
      final int now = DateTime.now().millisecondsSinceEpoch;
      final List<VideoMetadataExtrasCompanion> rows =
          <VideoMetadataExtrasCompanion>[
            for (final (:VideoBookRow book, :int workId, :String kind) in live)
              if (current[book.bookUid] case final VideoMetadataExtraRow row
                  when row.extraKey == 'local:${book.bookUid}' &&
                      row.workId == workId &&
                      row.kind == kind &&
                      row.sourceKind == 'local' &&
                      row.title == book.title &&
                      row.thumbnailPath == book.coverPath &&
                      row.sortOrder == 0)
                ...const <VideoMetadataExtrasCompanion>[]
              else
                VideoMetadataExtrasCompanion.insert(
                  extraKey: 'local:${book.bookUid}',
                  workId: workId,
                  bookUid: Value<String?>(book.bookUid),
                  kind: kind,
                  sourceKind: 'local',
                  title: book.title,
                  thumbnailPath: Value<StoredPath?>(book.coverPath),
                  sortOrder: const Value<int>(0),
                  updatedAt: now,
                ),
          ];
      // 旧版本把 NCOP/NCED 当独立电影建立过 book-owned work。现在已能唯一绑定
      // 父作品时原地清掉这份错误规范实体；VideoBook 本身不删，仍留在“全部视频”。
      final bool ownsWorks = (await database.getVideoMetadataWorksFor(
        collectionIds: const <int>[],
        bookUids: uids,
      )).isNotEmpty;
      final int removed = ownsWorks
          ? await database.deleteVideoMetadataWorksOfBooks(uids)
          : 0;
      await database.upsertVideoMetadataExtras(rows);
      return removed > 0 || rows.isNotEmpty;
    });
  }

  /// 原盘特典 [bookUids] 身上残留的刮削身份：选片判据改过之前它被选成盘标题、进了盘
  /// 合集，刮削按合集顺序给了它集号（《ぼっち・ざ・ろっく！》BD 每卷的采访被编成
  /// 第 3 集，集名、剧照都是「馳せサンズ」），或者单独成过一部作品（临时资料行顶着
  /// 「BOCCHI THE ROCK! 6 - 03」）。特典不进刮削计划，重刮不会再写它，这些行只会
  /// 一直顶着正片的集名 / 剧照。结构上已确证它是特典：删掉它的刮削行、解开分集
  /// 绑定——用户手动钉死的绑定（[kUserVerifiedMatchRating]）除外。有改动时返回 true。
  Future<bool> _dropStaleDiscExtraEpisodes(Set<String> bookUids) async {
    if (bookUids.isEmpty) return false;
    final int dropped = await database.deleteVideoScrapeMetas(bookUids);
    final int unbound = await database.unbindVideoMetadataEpisodes(
      bookUids,
      keepMatchRating: kUserVerifiedMatchRating,
    );
    return dropped > 0 || unbound > 0;
  }

  _IndexedWorkRoot _indexedRoot(
    int workId,
    VideoSourceScrapeWork work,
    String scopeRoot,
  ) => _IndexedWorkRoot(
    workId: workId,
    root: _workRoot(work.members, scopeRoot),
    memberPaths: _memberPaths(work),
    episodic: work.isEpisodic,
  );

  /// [works] 在库里已有的作品行：合集作品按合集 id，单条作品按 `book_uid`。
  Future<_KnownWorks> _knownWorks(List<VideoSourceScrapeWork> works) async {
    final List<VideoMetadataWorkRow> rows = await database
        .getVideoMetadataWorksFor(
          collectionIds: <int>[
            for (final VideoSourceScrapeWork w in works)
              if (w.collection case final MediaCollectionRow c) c.id,
          ],
          bookUids: <String>[
            for (final VideoSourceScrapeWork w in works)
              if (w.collection == null) w.members.single.bookUid,
          ],
        );
    return _KnownWorks(
      byCollection: <int, VideoMetadataWorkRow>{
        for (final VideoMetadataWorkRow row in rows)
          if (row.collectionId case final int id) id: row,
      },
      byBook: <String, VideoMetadataWorkRow>{
        for (final VideoMetadataWorkRow row in rows)
          if (row.bookUid case final String uid) uid: row,
      },
    );
  }

  /// 认领本来源目录下没有来源的蓝光盘标题（BUG-3231 / 3233）。
  ///
  /// 原盘菜单首版从菜单进入特典时当场手写建行：没有来源、名字是「盘目录名 ·
  /// MPLS 号」。没有来源的行不在任何来源的计划与索引里，所以它既刮不到、也挂不到
  /// 正片作品下，只能当一张孤零零的卡片留在库首层。这一步按入库规则
  /// （[ensureBlurayTitleInLibrary]）补来源、把首版自动名改回盘名，接下来的索引就把
  /// 它当特典挂到正片下。启动回填对每个来源都跑这里，旧版本留下的行开一次 app 就
  /// 自愈；没有孤儿时零写入。
  Future<bool> _adoptOrphanBlurayTitles(SourceLibraryRow source) async {
    final String root = p.normalize(p.absolute(source.rootPath));
    // 按盘归组：一张盘读一次、一个事务认领完（[ensureBlurayDiscTitlesInLibrary]）。
    final Map<String, List<String>> orphansByDisc = <String, List<String>>{};
    final Map<String, String> discRootOf = <String, String>{};
    for (final VideoBookRow row in await (database.select(
      database.videoBookEntries,
    )..where((t) => t.sourceId.isNull())).get()) {
      if (!isBlurayPlaylistPath(rootRegistry.localPathOrEmpty(row.videoPath))) {
        continue;
      }
      if (!p.isWithin(
        root,
        p.normalize(p.absolute(rootRegistry.localPathOrEmpty(row.videoPath))),
      )) {
        continue;
      }
      final String? discRoot = blurayDiscRootForPlaylistPath(
        rootRegistry.localPathOrEmpty(row.videoPath),
      );
      if (discRoot == null) continue;
      final String key = normalizeVideoPath(discRoot);
      discRootOf.putIfAbsent(key, () => discRoot);
      orphansByDisc
          .putIfAbsent(key, () => <String>[])
          .add(rootRegistry.localPathOrEmpty(row.videoPath));
    }
    bool changed = false;
    for (final MapEntry<String, List<String>> entry in orphansByDisc.entries) {
      final List<VideoBookRow> adopted = await ensureBlurayDiscTitlesInLibrary(
        database,
        discRoot: discRootOf[entry.key]!,
        playlistPaths: entry.value,
        sourceId: source.id,
      );
      if (adopted.any((VideoBookRow row) => row.sourceId != null)) {
        changed = true;
      }
    }
    return changed;
  }

  static VideoMetadataWork _provisional(
    VideoSourceScrapeWork work,
    AssignedDirectorySeasons directorySeasons, {
    Map<String, (int, int)> pins = const <String, (int, int)>{},
    Map<String, (int, int)?>? precomputedLocalKeys,
  }) {
    final Map<int, List<VideoMetadataEpisode>> episodes =
        <int, List<VideoMetadataEpisode>>{};
    for (final VideoBookRow member in work.members) {
      final (int, int)? key;
      if (pins.containsKey(member.bookUid)) {
        key = pins[member.bookUid];
      } else if (precomputedLocalKeys != null &&
          precomputedLocalKeys.containsKey(member.bookUid)) {
        key = precomputedLocalKeys[member.bookUid];
      } else {
        key = localEpisodeKeyFor(member, pins, directorySeasons)?.key;
      }
      if (key == null) continue;
      final (int season, int episode) = key;
      episodes
          .putIfAbsent(season, () => <VideoMetadataEpisode>[])
          .add(
            VideoMetadataEpisode(
              seasonNumber: season,
              episodeNumber: episode,
              title: member.title,
            ),
          );
    }
    final bool episodic = work.isEpisodic || episodes.isNotEmpty;
    return VideoMetadataWork(
      provider: VideoMetadataProviderKind.local,
      kind: episodic ? VideoMetadataMediaKind.tv : VideoMetadataMediaKind.movie,
      title: work.title,
      seasons: <VideoMetadataSeason>[
        for (final MapEntry<int, List<VideoMetadataEpisode>> entry
            in episodes.entries)
          VideoMetadataSeason(
            seasonNumber: entry.key,
            title: 'Season ${entry.key}',
            episodeCount: entry.value.length,
            episodes: entry.value
              ..sort(
                (VideoMetadataEpisode a, VideoMetadataEpisode b) =>
                    a.episodeNumber.compareTo(b.episodeNumber),
              ),
          ),
      ],
    );
  }

  static Set<String> _memberPaths(VideoSourceScrapeWork work) => <String>{
    for (final VideoBookRow member in work.members)
      normalizeVideoPath(rootRegistry.localPathOrEmpty(member.videoPath)),
  };

  /// 路径型特典（NCOP / 预告 / Kodi extras 目录）的父作品：根目录离它最近的那一层
  /// 作品里唯一的一部；那一层有好几部时，其中**唯一的剧集作品**（多集合集）认领。
  ///
  /// 反馈 yMd0aT-fLN：BD 发布目录里正片 26 集旁并排着 `[OVA01]`～`[OVA06]`。OVA 解不出
  /// 集号，计划器把它们各自立成单部作品，作品根与正片相同；发布目录的特典属于那部剧集。
  ///
  /// 没有剧集作品、或有两部以上时（两部剧场版的合集盘放在一个目录里，BUG-7046）看文件名与
  /// 目录名的证据（[_ownerByName]）；都没有证据的（互不相干的影片堆在一个目录里）不绑，
  /// 不随便挑一个。
  static _IndexedWorkRoot? _ownerByDirectory(
    Iterable<_IndexedWorkRoot> indexed,
    String videoPath,
  ) {
    final String directory = p.dirname(p.normalize(p.absolute(videoPath)));
    final List<_IndexedWorkRoot> enclosing = indexed
        .where(
          (_IndexedWorkRoot value) =>
              p.equals(value.root, directory) ||
              p.isWithin(value.root, directory),
        )
        .toList(growable: false);
    if (enclosing.isEmpty) return null;
    final int nearest = enclosing
        .map((_IndexedWorkRoot value) => value.root.length)
        .reduce((int a, int b) => a > b ? a : b);
    final List<_IndexedWorkRoot> tier = <_IndexedWorkRoot>[
      for (final _IndexedWorkRoot value in enclosing)
        if (value.root.length == nearest) value,
    ];
    if (tier.length == 1) return tier.single;
    final List<_IndexedWorkRoot> series = <_IndexedWorkRoot>[
      for (final _IndexedWorkRoot value in tier)
        if (value.episodic) value,
    ];
    if (series.length == 1) return series.single;
    return _ownerByName(series.isEmpty ? tier : series, videoPath);
  }

  /// 同一层并排的几部作品 [candidates] 里，特典 [videoPath] 归哪一部：
  ///
  /// 1. 特典文件名与作品文件名开头相同的词最多的那部（[_ReleaseName.sharedWith]）；
  /// 2. 并列、或谁的名字都对不上时，文件名就是目录名的那部——目录以它命名
  ///    （`片名 (2024)/片名 (2024).mkv`），是这个目录的正片；
  /// 3. 名字对得上却仍并列：特典本来就是这几部共用的，归文件名自然序最前的一部，每次
  ///    索引结果一致。删掉那一部时特典留下、改挂给其余的（`videoWorkDeletionPlan`）。
  static _IndexedWorkRoot? _ownerByName(
    List<_IndexedWorkRoot> candidates,
    String videoPath,
  ) {
    final _ReleaseName extra = _ReleaseName.ofPath(videoPath);
    int best = 0;
    List<_IndexedWorkRoot> named = <_IndexedWorkRoot>[];
    for (final _IndexedWorkRoot value in candidates) {
      final int shared = value.releaseNames
          .map((_ReleaseName name) => name.sharedWith(extra))
          .reduce((int a, int b) => a > b ? a : b);
      if (shared == 0 || shared < best) continue;
      if (shared > best) named = <_IndexedWorkRoot>[];
      best = shared;
      named.add(value);
    }
    if (named.length == 1) return named.single;
    final List<_IndexedWorkRoot> titled = <_IndexedWorkRoot>[
      for (final _IndexedWorkRoot value in named.isEmpty ? candidates : named)
        if (value.namesItsDirectory) value,
    ];
    if (titled.length == 1) return titled.single;
    if (named.isEmpty) return null;
    return named.reduce(
      (_IndexedWorkRoot a, _IndexedWorkRoot b) =>
          naturalCompare(a.memberPaths.first, b.memberPaths.first) <= 0 ? a : b,
    );
  }

  static String _workRoot(List<VideoBookRow> members, String sourceRoot) {
    List<String> parts = p.split(
      p.dirname(
        p.normalize(
          p.absolute(rootRegistry.localPathOrEmpty(members.first.videoPath)),
        ),
      ),
    );
    for (final VideoBookRow member in members.skip(1)) {
      final List<String> other = p.split(
        p.dirname(
          p.normalize(
            p.absolute(rootRegistry.localPathOrEmpty(member.videoPath)),
          ),
        ),
      );
      int length = 0;
      while (length < parts.length &&
          length < other.length &&
          parts[length].toLowerCase() == other[length].toLowerCase()) {
        length++;
      }
      parts = parts.take(length).toList(growable: false);
    }
    String root = p.joinAll(parts);
    if (RegExp(
      r'^(season|s)\s*\d+|specials$',
      caseSensitive: false,
    ).hasMatch(p.basename(root))) {
      root = p.dirname(root);
    }
    final String source = p.normalize(p.absolute(sourceRoot));
    return p.isWithin(source, root) ? root : source;
  }

  static String _kindName(VideoMetadataExtraKind kind) => switch (kind) {
    VideoMetadataExtraKind.behindTheScenes => 'behind_the_scenes',
    VideoMetadataExtraKind.deletedScene => 'deleted_scene',
    _ => kind.name,
  };
}

/// 一批作品在库里已有的作品行。
class _KnownWorks {
  const _KnownWorks({required this.byCollection, required this.byBook});

  final Map<int, VideoMetadataWorkRow> byCollection;
  final Map<String, VideoMetadataWorkRow> byBook;

  VideoMetadataWorkRow? of(VideoSourceScrapeWork work) =>
      switch (work.collection) {
        final MediaCollectionRow collection => byCollection[collection.id],
        null => byBook[work.members.single.bookUid],
      };
}

/// 预取时还没建档、或 NFO 比作品行新的一部，等着在事务里落定。
class _WorkToSettle {
  const _WorkToSettle({
    required this.work,
    required this.scopeRoot,
    required this.nfoModifiedAt,
    required this.nfoMetadata,
  });

  final VideoSourceScrapeWork work;
  final String scopeRoot;

  /// 已建档作品的 NFO 最新修改时刻；预取时没有作品行为 null。
  final DateTime? nfoModifiedAt;
  final VideoMetadataWork? nfoMetadata;

  /// 成员换成 [members]；一个都没有为 null。
  _WorkToSettle? withMembers(List<VideoBookRow> members) {
    if (members.isEmpty) return null;
    if (members.length == work.members.length) return this;
    return _WorkToSettle(
      work: VideoSourceScrapeWork(
        source: work.source,
        collection: work.collection,
        title: work.title,
        members: members,
      ),
      scopeRoot: scopeRoot,
      nfoModifiedAt: nfoModifiedAt,
      nfoMetadata: nfoMetadata,
    );
  }
}

/// 发布文件名拆成归一化的词，用来比较两个文件是不是同一部作品的。
class _ReleaseName {
  _ReleaseName._(this.words, this._titleLength);

  factory _ReleaseName.ofPath(String path) {
    final String stem = p.basenameWithoutExtension(path);
    final String titled = stem.replaceFirst(_leadingGroup, '');
    return _ReleaseName._(
      wordsOf(titled),
      wordsOf(parseVideoFilename(p.basename(path)).series).join().length,
    );
  }

  final List<String> words;

  /// 作品名部分（去掉发布组 / 画质 / 集号）的字数。
  final int _titleLength;

  /// 行首的发布组标签（`[VCB-Studio] `）：同组的不同作品都带它，不算证据。整个名字都写在
  /// 方括号里时后面还有别的块，同样只去掉第一个。
  static final RegExp _leadingGroup = RegExp(r'^\s*\[[^\]]*\]\s*(?=\S)');
  static final RegExp _separators = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  static List<String> wordsOf(String text) => TitleNormalizer.normalize(text)
      .split(_separators)
      .where((String word) => word.isNotEmpty)
      .toList(growable: false);

  /// 与 [extra] 开头连续相同的词数。相同的部分不到这部作品名的一半时为 0：只有一个 `The`
  /// 相同不说明是同一部。
  int sharedWith(_ReleaseName extra) {
    int count = 0;
    int length = 0;
    while (count < words.length &&
        count < extra.words.length &&
        words[count] == extra.words[count]) {
      length += words[count].length;
      count++;
    }
    return length * 2 >= _titleLength ? count : 0;
  }
}

class _IndexedWorkRoot {
  _IndexedWorkRoot({
    required this.workId,
    required this.root,
    required this.memberPaths,
    required this.episodic,
  });
  final int workId;
  final String root;

  /// 剧集作品（多集合集，[VideoSourceScrapeWork.isEpisodic]）。同一层根目录上并排
  /// 几部作品时，路径型特典归其中唯一的剧集作品（[VideoSourceMetadataIndexer._ownerByDirectory]）。
  final bool episodic;

  /// 作品成员的归一路径（蓝光特典按「含同盘正片」认父作品）。
  final Set<String> memberPaths;

  /// 各成员的文件名；只在同一层并排着几部作品时才用得上。
  late final List<_ReleaseName> releaseNames = <_ReleaseName>[
    for (final String path in memberPaths) _ReleaseName.ofPath(path),
  ];

  /// 单片作品的文件名就是所在目录的名字。
  late final bool namesItsDirectory =
      memberPaths.length == 1 &&
      _ReleaseName.wordsOf(
            p.basenameWithoutExtension(memberPaths.single),
          ).join(' ') ==
          _ReleaseName.wordsOf(
            p.basename(p.dirname(memberPaths.single)),
          ).join(' ');
}
