import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart'
    show BooleanExpressionOperators, OrderingTerm, QueryRow, Value;
import 'package:path/path.dart' as p;

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/collection_section_loader.dart';
import 'package:fushi_engine/media/video/download/downloaded_collection_order.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart'
    show VideoContentFullHashUpgrader;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show PlaylistEntry;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/collection_member_policy.dart'
    show multiMemberCollectionIdByVideoUid;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show isDiscMemberPath;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_disc_outputs.dart'
    show deleteVideoSubtitleDiscOutputs;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show videoSubtitleJobsRootUnder;
import 'package:fushi_engine/media/video/video_local_files.dart';
import 'package:fushi_engine/media/video/video_path_migration.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show
        videoRemoteAudioTrackAtPrefKey,
        videoRemoteAudioTrackPrefKey,
        videoRemoteCompletedAtPrefKey,
        videoRemoteCompletedPrefKey,
        videoRemoteDelayAtPrefKey,
        videoRemoteDelayPrefKey,
        videoRemotePositionAtPrefKey,
        videoRemotePositionPrefKey,
        videoRemoteSecondaryDelayAtPrefKey,
        videoRemoteSecondaryDelayPrefKey;
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';

/// [VideoBookRepository.importSplitPlaylist] 的落库结果。
///
/// * [collectionId] —— playlist 合集 id；`createMediaCollection` 按自然键
///   `(name, collectionType)` 查重复用，所以它**可能是既有合集**。
/// * [episodeUids] —— 各集 uid，有序，长度恒 = 入参 `entries`；复用到的既有 uid 和
///   本次新建的 uid 混在一起，**无法**从这个列表判断新旧。
/// * [createdEpisodeUids] —— **本次调用真新建**的那几集（[episodeUids] 的有序子集）。
///
/// [createdEpisodeUids] 是 `reuseExistingPaths` 复用判据的**唯一真相源**：
/// `importSplitPlaylist` 在事务内按 [normalizeVideoPath] 归一路径判「已在库」，只有
/// 它知道哪几集是这一次插进去的。调用方**不得**在方法外拿路径自己重扫一遍去猜——
/// 那份判据必须与事务内的规则逐字节一致，一旦漂移就会把崩溃重放误判成新增
/// （BUG-1417：番剧下载重放重复记 `added` 活动事件的形状）。
/// `reuseExistingPaths == false` 时每集都是新建，[createdEpisodeUids] 恒等于
/// [episodeUids]。
typedef SplitPlaylistImportResult = ({
  int collectionId,
  List<String> episodeUids,
  List<String> createdEpisodeUids,
});

/// 批量删除里一条视频行删失败的记录（BUG-2754）。
class VideoBookDeleteFailure {
  const VideoBookDeleteFailure({
    required this.bookUid,
    required this.error,
    required this.stackTrace,
  });

  final String bookUid;
  final Object error;
  final StackTrace stackTrace;

  @override
  String toString() => 'VideoBookDeleteFailure($bookUid): $error';
}

/// [VideoBookRepository.deleteVideoBooksAndReclaimAssets] 部分失败时抛出
/// （BUG-2754）：[deletedCount] 条已删完并回收完资产，[failures] 里的行保留在库。
///
/// 抛在**所有尾活之后**——成功的那些照常回收副本 / 删原件 / 压缩，UI 拿到后
/// 退出多选、刷新并如实提示失败条数，而不是半截中断、静默无提示。
class VideoBooksDeleteException implements Exception {
  const VideoBooksDeleteException({
    required this.deletedCount,
    required this.failures,
  });

  final int deletedCount;
  final List<VideoBookDeleteFailure> failures;

  @override
  String toString() =>
      'VideoBooksDeleteException(deleted: $deletedCount, '
      'failed: ${failures.length}, first: ${failures.first})';
}

/// 被删行删前的快照：行一删，封面/字幕/附加图路径就再也推导不出来。
/// 删行之后尾活的阶段（见 [VideoReclaimProgressCallback]，35YfcYO-zR）。
enum VideoReclaimPhase {
  /// 逐本回收：app 副本、内嵌字幕缓存，勾了「同时删除本地文件」（或有选择器
  /// 导入副本）时再加 sidecar 字幕扫描与原件删除。`done` / `total` 有意义。
  reclaiming,

  /// 整库压缩（`wal_checkpoint`，空闲页够多时整库 `VACUUM`）：耗时按整库大小
  /// 走，与删了几条无关，不可细分，进度条应切回不定态。
  compacting,
}

/// 删除后尾活的进度：[VideoReclaimPhase.reclaiming] 时是已完成步数 / 总步数
/// （单调不减，最后一步做完才到 `total`），[VideoReclaimPhase.compacting] 时两数
/// 无意义（见 [VideoBookRepository.deleteVideoBooksAndReclaimAssets] 的
/// `onReclaimProgress`）。
typedef VideoReclaimProgressCallback =
    void Function(VideoReclaimPhase phase, int done, int total);

/// [VideoBookRepository.collectionPlaybackSnapshot] 的结果：播放器剧集面板一次
/// 取齐的合集行、有序视频集行、集级刮削（bookUid → 行）、合集刮削与合集图组。
typedef CollectionPlaybackSnapshot = ({
  MediaCollectionRow? collection,
  List<VideoBookRow> episodes,
  Map<String, VideoScrapeMetaRow> episodeMeta,
  CollectionScrapeMetaRow? collectionMeta,
  List<MediaImageRow> images,

  /// `book_uid → 生效分栏键`（[loadCollectionGroupKeysForVideos]：手动分栏 / 手动
  /// 季集指定优先，否则文件名派生）。剧集面板的季 chip 与合集详情页同口径。
  Map<String, String> sectionKeys,
});

typedef _DeletedVideoSnapshot = ({
  String bookUid,
  String? coverPath,
  String? subtitlePath,
  String? secondarySubtitlePath,
  String videoPath,
  String? playlistJson,
  List<String> imagePaths,
});

/// VideoBooks 仓库：视频元数据 + 进度；字幕 cue 复用 audioCues 表。
class VideoBookRepository {
  const VideoBookRepository(this._db);

  final FushiDatabase _db;

  /// 本仓库读写的库实例。后台写手经它登记后台工作
  /// （[FushiDatabase.runBackgroundWork]，换库的生命周期边界）。
  FushiDatabase get database => _db;

  /// 请求后台把采样指纹（`osh:`）升级成整文件 SHA-256（拍板台
  /// hbk-audit-004-video-move-full-hash，见 [VideoContentFullHashUpgrader]）：搬家只认
  /// 整文件哈希，必须趁文件还在原处算好。在跑就跑完补一轮，立即返回。
  void requestContentFullHashUpgrade() =>
      VideoContentFullHashUpgrader.of(_db).request();

  /// 写入/更新一本视频书。
  ///
  /// TODO-817 M1b：可选 [sourceId] 指向归属的网络/本地来源库（[MediaSources].id）；
  /// 默认 null = 手动导入无来源（向后兼容，现有手动导入调用点一字不改）。只在
  /// [book] 自身没显式设过 sourceId 时才合并进 companion，避免覆盖调用方意图。
  Future<void> saveVideoBook(VideoBooksCompanion book, {int? sourceId}) {
    final VideoBooksCompanion withSource = sourceId == null
        ? book
        : book.copyWith(sourceId: Value(sourceId));
    return _db.upsertVideoBook(withSource);
  }

  /// 复用同路径视频时只回填空的来源归属，不覆盖任何媒体或用户字段。
  Future<bool> assignSourceIfNull(String bookUid, int sourceId) async =>
      await _db.assignVideoBookSourceIfNull(bookUid, sourceId) > 0;

  /// 无条件把视频改归属到 [sourceId]（只写 `source_id`）：文件物理上已经在这个
  /// 来源的根下（扫描认出的搬家改指，BUG-5530），归属必须跟着文件走，否则移除旧源
  /// 会按 `source_id` 连带删掉新源下的集。
  Future<void> assignSource(String bookUid, int sourceId) =>
      _db.assignVideoBookSource(bookUid, sourceId);

  /// 一本视频的历史刮削资料原始行（播放器剧集面板判「真·集级集名」要
  /// `episodeNumber` 列，与合集详情页 `_episodeMetaByUid` 同一判据同一取数口）。
  Future<VideoScrapeMetaRow?> episodeScrapeMeta(String bookUid) =>
      _db.getVideoScrapeMeta(bookUid);

  /// 合集级刮削资料行（播放器剧集面板拿作品名作集名判据）。
  Future<CollectionScrapeMetaRow?> collectionScrapeMeta(int collectionId) =>
      _db.getCollectionScrapeMeta(collectionId);

  /// 合集附加图组（v68：播放器剧集面板的封面回退链——本集无图回落合集
  /// titleCard/backdrop，Jellyfin Episode Primary → Series Thumb 的本仓版）。
  Future<List<MediaImageRow>> collectionMediaImages(int collectionId) =>
      _db.getMediaImagesForCollection(collectionId);

  /// v49：记录一条「added」活动事件，喂首页 Activity 时间轴。**只在用户导入视频
  /// 成功后**调用：[VideoImportDialog] 各路径（单文件 / 文件夹单集 / 播放列表首集 /
  /// 流媒体各调一次；播放列表整本只调一次，title=合集名、mediaKey=首集 uid），以及
  /// 扫描首导的新 playlist 合集（source_library_scanner，BUG-1351：用户把新清单放进
  /// 扫描根就是入库动作，整本 1 条；重扫 reconcile 不 emit）——刻意**不放进
  /// [saveVideoBook]**，让散装文件批量扫描、远端打开（home_video_page，打开≠导入）、
  /// 云同步（local_library_host_service）等路径天然不 emit，避免刷屏或语义错误
  /// （对齐 EpubImporter 只在用户导入管线 emit 的做法）。timestamp/dateKey 用调用
  /// 时刻。best-effort：记账失败只 log，不影响视频已导入。
  Future<void> recordVideoImportActivity({
    required String bookUid,
    required String title,
  }) async {
    try {
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      await _db.addActivityEvent(
        eventType: kActivityAdded,
        mediaType: kActivityMediaVideo,
        // 与 video_books.title 同口径（[FushiDatabase.upsertVideoBook] 写入单点
        // 过 cleanImportedTitle）：活动行的标题快照不带文件名残留的 CRC / 扩展名。
        title: cleanImportedTitle(title),
        mediaKey: bookUid,
        dateKey: FushiTimeFormat.dayKey(
          DateTime.fromMillisecondsSinceEpoch(nowMs),
        ),
        timestampMs: nowMs,
      );
    } catch (e) {
      engineLog.log(
        'VideoBookRepository.recordVideoImportActivity',
        e,
        StackTrace.current,
      );
    }
  }

  /// 按标签名重建视频书标签映射（TODO-1165 跨设备下载后恢复标签）。标签是每设备
  /// 本地数据，只能按名传递：逐名 [FushiDatabase.getOrCreateTagByName] 归一到本机
  /// tag id，再 [FushiDatabase.addTagToVideoBook]（insertOrIgnore 幂等）。只增不删。
  Future<void> applyTagNamesToVideoBook(
    String bookUid,
    List<String> tagNames,
  ) async {
    for (final String name in tagNames) {
      if (name.isEmpty) continue;
      final int tagId = await _db.getOrCreateTagByName(name);
      await _db.addTagToVideoBook(bookUid, tagId);
    }
  }

  /// tags 稳健档 LWW：把远端标签快照（名→加入戳 + 移除墓碑）合并进视频 [bookUid]。
  /// 删除/改名跨端传播、防复活（见 [FushiDatabase.mergeRemoteVideoTags]）。
  Future<void> mergeRemoteVideoTags(
    String bookUid, {
    required Map<String, int> remoteAddedAt,
    Map<String, int> remoteTombstones = const <String, int>{},
  }) => _db.mergeRemoteVideoTags(
    bookUid,
    remoteAddedAt: remoteAddedAt,
    remoteTombstones: remoteTombstones,
  );

  /// 统一合集 Phase 2：把一个多集播放列表拆成 N 条独立 VideoBooks 行 + 一个 playlist
  /// [MediaCollections]（成员按序）。是「导入时拆集」的单一真相源，落库形状沿用已
  /// 删除的 v38 拆集迁移（每集自带 positionMs 进 lastPositionMs；
  /// 每集 uid = coreUniqueVideoBookUid(coreSingleVideoBookUid(path))；playlistJson 不写、
  /// currentEpisode 恒 0；completed_at 不设）。整批包一个事务：全成或全回滚。
  ///
  /// 封面不在此处理（ffmpeg 属 app 层，且需先知集 uid 命名封面文件）——调用方在拿到
  /// [episodeUids] 后自行抽封面并 [updateCover] 到首集。
  ///
  /// [origin] / [organizeKey]：新建合集带的整理身份（原盘入库传 `rule` + 确定性分组键，
  /// 之后改名 / 被整理合并都按键认回；默认 `user`、无键，与既有导入一致）。
  ///
  /// 返回 [SplitPlaylistImportResult]：合集 id + 各集 uid（有序）+ 本次真新建的集。
  Future<SplitPlaylistImportResult> importSplitPlaylist({
    required String collectionName,
    required List<PlaylistEntry> entries,
    int? sourceId,
    bool reuseExistingPaths = false,
    CollectionOrigin origin = CollectionOrigin.user,
    String? organizeKey,
  }) async {
    final List<String> epUids = <String>[];
    final List<String> createdUids = <String>[];
    int collectionId = 0;
    await _db.transaction(() async {
      final List<VideoBookRow> existingBooks = await listAll();
      final Set<String> taken = existingBooks
          .map((VideoBookRow r) => r.bookUid)
          .toSet();
      // 归一路径 → 行，只建一次（与 [reconcileSplitPlaylist] 的 existingByPath
      // 同形）。旧实现对每一集线性扫全库并逐行重算 normalizeVideoPath，几千集的
      // 频道列表 × 几千行视频库是 O(N·M) 次路径归一。同一路径多行时保留**第一行**，
      // 与旧的「扫到第一个就 break」逐字节一致。
      final Map<String, VideoBookRow> existingByPath = <String, VideoBookRow>{};
      if (reuseExistingPaths) {
        for (final VideoBookRow row in existingBooks) {
          existingByPath.putIfAbsent(
            normalizeVideoPath(rootRegistry.readPathOrEmpty(row.videoPath)),
            () => row,
          );
        }
      }
      for (final PlaylistEntry e in entries) {
        if (reuseExistingPaths) {
          final VideoBookRow? existing =
              existingByPath[normalizeVideoPath(e.path)];
          if (existing != null) {
            epUids.add(existing.bookUid);
            if (sourceId != null && existing.sourceId == null) {
              await assignSourceIfNull(existing.bookUid, sourceId);
            }
            continue;
          }
        }
        final String uid = coreUniqueVideoBookUid(
          coreSingleVideoBookUid(e.path),
          taken,
        );
        taken.add(uid);
        epUids.add(uid);
        createdUids.add(uid);
        await saveVideoBook(
          VideoBooksCompanion(
            bookUid: Value(uid),
            title: Value(
              e.title.isNotEmpty ? e.title : p.basenameWithoutExtension(e.path),
            ),
            videoPath: Value(rootRegistry.toStored(e.path)),
            lastPositionMs: Value(e.positionMs),
            embeddedSubtitleTrack: const Value<int?>(0),
            importedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
          sourceId: sourceId,
        );
        if (reuseExistingPaths) {
          // 同一份清单里同一路径出现两次：第二次复用本次刚建的那行。
          final VideoBookRow created = (await _db.getVideoBookByBookUid(uid))!;
          existingByPath.putIfAbsent(
            normalizeVideoPath(rootRegistry.readPathOrEmpty(created.videoPath)),
            () => created,
          );
        }
      }
      collectionId = await _db.createMediaCollection(
        collectionName,
        collectionType: 'playlist',
        origin: origin,
        organizeKey: organizeKey,
      );
      for (final String uid in epUids) {
        await _db.addToCollection(
          collectionId,
          MediaKind.video,
          uid,
          userIntent: false,
        );
      }
    });
    return (
      collectionId: collectionId,
      episodeUids: epUids,
      createdEpisodeUids: createdUids,
    );
  }

  /// Deterministically repairs the episode order of a collection populated by
  /// independent automatic download jobs. Manual playlist imports deliberately
  /// keep their authored order; only the download pipeline calls this method.
  Future<void> reorderDownloadedCollectionEpisodes(int collectionId) async {
    final List<MediaCollectionItemRow> items = await _db.getCollectionItems(
      collectionId,
    );
    if (items.length < 2) return;
    final Map<String, String> videoPathByUid = <String, String>{};
    for (final MediaCollectionItemRow item in items) {
      if (item.mediaType != MediaKind.video.dbValue) continue;
      final VideoBookRow? book = await _db.getVideoBookByBookUid(item.entryKey);
      if (book != null) {
        videoPathByUid[book.bookUid] = rootRegistry.readPathOrEmpty(
          book.videoPath,
        );
      }
    }
    // 与合集同步对 episodeOrdered 条目的合并同一个函数（BUG-2941）：两处口径
    // 不同，同步就会每轮判「本地与合并结果不一致」来回改写。
    await _db.reorderCollectionItemsAutomatically(
      collectionId,
      orderDownloadedCollectionMembers(<CollectionMemberKey>[
        for (final MediaCollectionItemRow item in items)
          (mediaType: item.mediaType, entryKey: item.entryKey),
      ], videoPathByUid: videoPathByUid),
    );
  }

  /// 统一合集：把**已存在**的 playlist 合集 [collectionId] 的成员对齐到当前 m3u8 清单
  /// [entries]（增删差异同步）。补 [importSplitPlaylist] 只在首次导入落库、之后再没有
  /// 任何路径拿「当前清单」对账成员表的缺口（BUG-830：磁盘上编辑 m3u8 增删某集后，
  /// 合集成员永不更新）。
  ///
  /// 对齐以**清单为准**、按集的**稳定基身份** [coreSingleVideoBookUid]（取文件名去
  /// 扩展名、与目录/绝对路径无关，见 fushi_core `video_book_uid`）匹配，**不是**按
  /// 完整 `videoPath`：同一集换目录（相对路径改绝对 / 移动文件夹）基身份不变 → 判为
  /// 「未变」不增删、不误制孤儿行（对齐首导 uid 派生规则与重扫 relocation 幂等契约）。
  /// - 清单有、成员没有的基身份 → 建独立 VideoBook 行（uid 同 [importSplitPlaylist] 去重）
  ///   + `addToCollection`；
  /// - 成员有、清单已删的基身份 → **只 `removeFromCollection` 解绑，不删 VideoBook 本体**
  ///   （保留其观看进度；条目脱离合集后作为独立视频存在，非破坏性）。
  ///
  /// 先加后删：整批替换时先加新集让合集非空，再删旧集，绝不让合集瞬时空掉被
  /// [FushiDatabase.removeFromCollection] 的「移空自删」误删。已在清单里的集不重建
  /// （不重跑 [importSplitPlaylist]，避免 [coreUniqueVideoBookUid] 撞已存在 uid 加后缀
  /// 造重复行——这正是重扫从前整体跳过的原因）。返回 (新增, 移除) 计数。
  Future<({int added, int removed})> reconcileSplitPlaylist({
    required int collectionId,
    required List<PlaylistEntry> entries,
    int? sourceId,
  }) async {
    // 当前成员 bookUid → 其稳定基身份（用于与清单按基身份对齐）。
    final List<MediaCollectionItemRow> items = await _db.getCollectionItems(
      collectionId,
    );
    final Map<String, String> memberBaseByUid = <String, String>{};
    for (final MediaCollectionItemRow item in items) {
      if (item.mediaType != MediaKind.video.dbValue) continue;
      final VideoBookRow? row = await _db.getVideoBookByBookUid(item.entryKey);
      if (row != null) {
        memberBaseByUid[item.entryKey] = coreSingleVideoBookUid(
          rootRegistry.readPathOrEmpty(row.videoPath),
        );
        if (sourceId != null && row.sourceId == null) {
          await assignSourceIfNull(row.bookUid, sourceId);
        }
      }
    }
    final Set<String> memberBases = memberBaseByUid.values.toSet();
    final Set<String> manifestBases = entries
        .map((PlaylistEntry e) => coreSingleVideoBookUid(e.path))
        .toSet();

    int added = 0;
    int removed = 0;
    final List<VideoBookRow> existingBooks = await listAll();
    final Set<String> taken = existingBooks
        .map((VideoBookRow r) => r.bookUid)
        .toSet();
    final Map<String, VideoBookRow> existingByPath = <String, VideoBookRow>{
      for (final VideoBookRow row in existingBooks)
        normalizeVideoPath(rootRegistry.readPathOrEmpty(row.videoPath)): row,
    };
    await _db.transaction(() async {
      // 先加：清单有、成员没有的基身份。
      for (final PlaylistEntry e in entries) {
        final String base = coreSingleVideoBookUid(e.path);
        if (memberBases.contains(base)) continue;
        final VideoBookRow? existing =
            existingByPath[normalizeVideoPath(e.path)];
        if (existing != null) {
          if (sourceId != null && existing.sourceId == null) {
            await assignSourceIfNull(existing.bookUid, sourceId);
          }
          await _db.addToCollection(
            collectionId,
            MediaKind.video,
            existing.bookUid,
            userIntent: false,
          );
          memberBases.add(base);
          added++;
          continue;
        }
        final String uid = coreUniqueVideoBookUid(base, taken);
        taken.add(uid);
        await saveVideoBook(
          VideoBooksCompanion(
            bookUid: Value(uid),
            title: Value(
              e.title.isNotEmpty ? e.title : p.basenameWithoutExtension(e.path),
            ),
            videoPath: Value(rootRegistry.toStored(e.path)),
            lastPositionMs: Value(e.positionMs),
            embeddedSubtitleTrack: const Value<int?>(0),
            importedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
          sourceId: sourceId,
        );
        await _db.addToCollection(
          collectionId,
          MediaKind.video,
          uid,
          userIntent: false,
        );
        memberBases.add(base);
        added++;
      }
      // 后删：成员有、清单已删的基身份（只解绑，保留 VideoBook 本体）。
      for (final MapEntry<String, String> m in memberBaseByUid.entries) {
        if (manifestBases.contains(m.value)) continue;
        await _db.removeFromCollection(
          collectionId,
          MediaKind.video,
          m.key,
          userIntent: false,
        );
        removed++;
      }
    });
    return (added: added, removed: removed);
  }

  Future<VideoBookRow?> getByBookUid(String bookUid) =>
      _db.getVideoBookByBookUid(bookUid);

  /// 按一批 bookUid 取行（不存在的不在结果里，顺序不保证）。批量操作别逐条
  /// [getByBookUid]（BUG-4748：上万条 = 上万次查询）。
  Future<List<VideoBookRow>> getByBookUids(Iterable<String> bookUids) =>
      _db.getVideoBooksByBookUids(bookUids);

  /// 播放器剧集面板（合集里的一集打开时）一次取齐的合集快照（video-5）。
  ///
  /// 旧路径在首帧前逐成员各查一次 `getByBookUid` + `episodeScrapeMeta`（24 集约 50
  /// 次往返，全挡在 `_loadSingle` 之前）。这里语句数与集数无关：合集行 / 成员 /
  /// 合集刮削 / 合集图组四条并发，成员视频行与集级刮削两条批量 `IN` 并发。
  ///
  /// [CollectionPlaybackSnapshot.episodes] 按成员 sortIndex 有序，已滤掉非视频成员
  /// 与孤儿成员（集行已删）——与旧逐条路径的读取期过滤同口径。
  Future<CollectionPlaybackSnapshot> collectionPlaybackSnapshot(
    int collectionId,
  ) async {
    final (
      MediaCollectionRow? collection,
      List<MediaCollectionItemRow> members,
      CollectionScrapeMetaRow? collectionMeta,
      List<MediaImageRow> images,
    ) = await (
      _db.getMediaCollectionById(collectionId),
      _db.getCollectionItems(collectionId),
      _db.getCollectionScrapeMeta(collectionId),
      _db.getMediaImagesForCollection(collectionId),
    ).wait;
    final List<String> videoKeys = <String>[
      for (final MediaCollectionItemRow m in members)
        if (m.mediaType == MediaKind.video.dbValue) m.entryKey,
    ];
    if (videoKeys.isEmpty) {
      return (
        collection: collection,
        episodes: const <VideoBookRow>[],
        episodeMeta: const <String, VideoScrapeMetaRow>{},
        collectionMeta: collectionMeta,
        images: images,
        sectionKeys: const <String, String>{},
      );
    }
    final (
      List<VideoBookRow> rows,
      Map<String, VideoScrapeMetaRow> metas,
    ) = await (
      _db.getVideoBooksByBookUids(videoKeys),
      _db.getVideoScrapeMetaForBooks(videoKeys),
    ).wait;
    final Map<String, VideoBookRow> byUid = <String, VideoBookRow>{
      for (final VideoBookRow r in rows) r.bookUid: r,
    };
    return (
      collection: collection,
      episodes: <VideoBookRow>[
        for (final String key in videoKeys)
          if (byUid[key] case final VideoBookRow r) r,
      ],
      episodeMeta: metas,
      collectionMeta: collectionMeta,
      images: images,
      sectionKeys: await loadCollectionGroupKeysForVideos(_db, rows),
    );
  }

  /// 统一合集：某合集的成员引用行（按 sortIndex 有序）。播放器据此建播放列表兄弟集。
  Future<List<MediaCollectionItemRow>> getCollectionItems(int collectionId) =>
      _db.getCollectionItems(collectionId);

  /// 统一合集：按 id 取合集（播放器取 playlist 合集名做制卡 documentTitle 系列名）。
  Future<MediaCollectionRow?> getMediaCollectionById(int id) =>
      _db.getMediaCollectionById(id);

  /// 统一合集：全部合集（存量子篇海报清理判「哪些合集已有自有封面」用）。
  Future<List<MediaCollectionRow>> getAllMediaCollections() =>
      _db.getAllMediaCollections();

  /// 统一合集：全部合集成员行（按 collectionId、sortIndex 有序）。打开播放页时解析
  /// 「这一集属于哪个系列」用（与视频库折叠归属同一份输入）。
  Future<List<MediaCollectionItemRow>> getAllCollectionItems() =>
      _db.getAllCollectionItems();

  /// 这一部视频自己的合集成员行（它在各合集里的那一行）。打开播放页解析系列归属用，
  /// 不必整表读完再按 uid 过滤。
  Future<List<MediaCollectionItemRow>> memberRowsOfVideo(String bookUid) =>
      (_db.select(_db.mediaCollectionItems)
            ..where(
              (t) =>
                  t.mediaType.equals(MediaKind.video.dbValue) &
                  t.entryKey.equals(bookUid),
            )
            ..orderBy([(t) => OrderingTerm(expression: t.collectionId)]))
          .get();

  /// 按 id 取来源库（视频来源的分组模式决定目录合集是否算系列归属）。
  Future<MediaSourceRow?> getMediaSourceById(int id) =>
      _db.getMediaSourceById(id);

  /// 合集子篇 → 所属多成员合集 id：属于任一**成员数 ≥2** 合集的视频条目。自动
  /// 刮削据此对子篇**不落作品级海报**、并把海报改落到这个 collectionId 上（判据
  /// 与理由见 [multiMemberCollectionIdByVideoUid]）。
  ///
  /// 只覆盖库内视频（调用方只按 `video_books` 行问）：给了 [forVideos] 时只算这几部
  /// 所在的合集，否则算含库内视频的全部合集。不读整张成员表——媒体服务器镜像的
  /// 播放列表成员可达数万行，自动封面刮削一本一问，从前每本都整表读一次。
  Future<Map<String, int>> multiMemberCollectionIds({
    Iterable<String>? forVideos,
  }) async => multiMemberCollectionIdByVideoUid(
    forVideos == null
        ? await _db.getCollectionItemsOfLibraryVideos()
        : await _db.getCollectionItemsOfVideos(forVideos),
  );

  /// 统一合集：写合集**自有**封面绝对路径（`MediaCollections.coverPath`）。
  /// 作品级竖版海报的唯一归宿（用户 2026-08-02）。
  Future<void> updateMediaCollectionCoverPath(int id, String? coverPath) =>
      VideoCoverMutationGate.runExclusive(
        () => _db.updateMediaCollectionCoverPath(
          id,
          rootRegistry.toStoredNullable(coverPath),
        ),
      );

  Future<List<VideoBookRow>> listAll() => _db.allVideoBooks();

  /// 监听视频库行集合（uid）变化，供库页在任意导入路径（页内 / 拖拽 / 外部
  /// 「用 Fushi 打开」/ 远端下载）落库后自动刷新（BUG-793）。
  Stream<List<String>> watchVideoBookUids() => _db.watchVideoBookUids();

  /// 监听视频库观看进度（断点 / 时刻 / 看完标记 / 集指针 / 逐集进度）变化，供库页
  /// 在任何入口播放、同步回灌写下进度后自动重读（BUG-3610，见
  /// [FushiDatabase.watchVideoWatchProgressChanged]）。
  Stream<void> watchVideoWatchProgressChanged() =>
      _db.watchVideoWatchProgressChanged();

  /// 视频库书架展示用列表：在 [listAll] 基础上自愈被数据根迁移遗弃的封面绝对路径
  /// （[_repairMovedCoverPaths]）。**只给展示层用**——删除 GC（[collectReferencedAssetPaths]）
  /// 与去重（[findByVideoPath]）走纯 [listAll]，不引入 path_provider 依赖与写副作用。
  Future<List<VideoBookRow>> listForShelf() =>
      _listForShelfFrom(_db.allVideoBooks);

  /// [listForShelf] 的按 uid 版本（同样自愈封面路径），只取这几行：库页刮削增量
  /// 刷新只换标题 / 封面变了的书架行，不为几行重列整库。不存在的 uid 不在结果里。
  Future<List<VideoBookRow>> listForShelfByUids(Iterable<String> bookUids) =>
      _listForShelfFrom(() => _db.getVideoBooksByBookUids(bookUids));

  Future<List<VideoBookRow>> _listForShelfFrom(
    Future<List<VideoBookRow>> Function() read,
  ) {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    // maintenance 活跃时仍允许纯读展示，但绝不在它结束后拿旧快照做路径自愈写回。
    if (lease == null) return read();
    return _listForShelfUnlocked(read).whenComplete(lease.release);
  }

  /// 书架展示的**读**路径不持 [VideoCoverMutationGate]。
  ///
  /// 这条路径每次库页刷新都会走，而 gate 是一条**进程级全局串行队列**：整段读挂在
  /// 队列上，一是把所有封面写入排到每一次列表加载之后（过度串行），二是这条读的
  /// future 一旦被丢弃（页面销毁、widget 树拆除、测试 zone 结束），队列尾就永远
  /// 不完成，此后全进程的封面写入**全部死锁**。真正需要串行的只有下面
  /// [_repairMovedCoverPaths] 里那次极少发生的指针回写，锁就只加在那里。
  Future<List<VideoBookRow>> _listForShelfUnlocked(
    Future<List<VideoBookRow>> Function() read,
  ) async {
    final List<VideoBookRow> rows = await read();
    return _repairMovedCoverPaths(rows);
  }

  /// TODO-1255：自愈被数据根迁移遗弃的封面绝对路径。
  ///
  /// 视频封面（[extractVideoCover] / 手动设封面）恒落 `<documents>/video_covers`，
  /// DB `cover_path` 存的是**绝对路径**。桌面自定义数据根迁移会把 `video_covers/*`
  /// 物理搬到新根，但历史迁移漏改 `video_books.cover_path`（epub/srt 都改了），使这些
  /// 行的封面路径指向已空的旧 Documents → 书架封面全占位。迁移侧已补 rebase
  /// （[DataRootMigrator]），但**已经迁移过的旧库**里的坏路径无法再靠迁移修复。
  ///
  /// 这里在列出时兜底：某行 `cover_path` 非空且**文件不存在**，但当前
  /// [VideoStorage.coversDir] 里有同名文件（封面文件名由 bookUid 派生、1:1 对应），
  /// 就把 `cover_path` 回写到当前根下的真实位置（幂等、只指向已存在的文件、不搬不删，
  /// 修好后后续 [File.existsSync] 命中不再触发写）。文件名兜底同时也让**未来任何一次
  /// 数据根变动**都能自愈，不依赖迁移逐列覆盖。远端视频（`RemoteVideoInfo`，coverUrl）
  /// 不经本表，天然不受影响。
  Future<List<VideoBookRow>> _repairMovedCoverPaths(
    List<VideoBookRow> rows,
  ) async {
    if (rows.isEmpty) return rows;
    // 封面目录列一次成集合：绝大多数封面都在 coversDir 下（自动抽帧 / 刮削落地），
    // 存在性查集合即可，不再对每一行 `existsSync`——这条读路径每次库页刷新、每次
    // 回填成功都走，几千个视频就是几千次同步 stat 在 UI isolate 上。
    //
    // 目录外的封面（刮削把媒体目录里的 sidecar 海报路径写进 cover_path，常在
    // 网络盘上）也不逐行 stat：自愈的成立条件是「原路径不存在 **且** coversDir
    // 里有同名文件」，后一半查集合即可——没有同名文件就不可能自愈，原路径在不在
    // 都不用问。只有同名文件确实存在的少数行才去问原路径，且走 async
    // [File.exists]，不在 UI isolate 上同步等网络盘。
    //
    // 目录解析失败（无 path_provider 的测试宿主）退回逐行问文件系统，判定结果
    // 与从前一致，只是改成 async。
    final _CoverDirSnapshot? snapshot = await _CoverDirSnapshot.take();
    Directory? coversDir = snapshot?.dir;
    final List<VideoBookRow> out = <VideoBookRow>[];
    final List<String> lostCovers = <String>[];
    for (final VideoBookRow row in rows) {
      final String? cover = rootRegistry.readPathNullable(row.coverPath);
      if (cover == null || cover.isEmpty) {
        out.add(row);
        continue;
      }
      final bool candidateExists;
      final String candidate;
      if (snapshot != null) {
        candidate = p.join(snapshot.dir.path, p.basename(cover));
        candidateExists =
            candidate != cover && snapshot.names.contains(p.basename(cover));
        // 目录内的封面：在集合里就是存在；不在集合里时 candidate 就是它自己
        // （或同一文件的另一种写法），candidateExists 必为 false。
        if (!candidateExists) {
          // 封面在封面目录下、文件却没了（目录被清、被手动删）：报给入库后增强
          // （[VideoShelfCoverSignals]）。目录外的封面这里不逐行 stat（见上），由封面
          // 增强起动时的整库对账兜住。
          if (snapshot.contains(cover) == false) lostCovers.add(row.bookUid);
          out.add(row);
          continue;
        }
        if (snapshot.contains(cover) ?? await File(cover).exists()) {
          out.add(row);
          continue;
        }
      } else {
        // 没有目录快照可查，只能逐行问文件系统——也走 async，不在 UI isolate
        // 上同步 stat。
        if (await File(cover).exists()) {
          out.add(row);
          continue;
        }
        coversDir ??= await VideoStorage.coversDir();
        candidate = p.join(coversDir.path, p.basename(cover));
        candidateExists = candidate != cover && await File(candidate).exists();
      }
      if (candidateExists) {
        // 只有这一次指针回写需要与其他封面写入串行。锁内必须按 bookUid 重读当前
        // cover_path：这批 rows 是进锁前的快照，期间用户可能刚手选了封面，拿旧快照
        // 覆盖等于把手选结果抹掉（正是 gate 当初要防的那个竞态）。
        final bool repaired = await VideoCoverMutationGate.runExclusive(
          () async {
            final VideoBookRow? current = await _db.getVideoBookByBookUid(
              row.bookUid,
            );
            if (current == null ||
                rootRegistry.readPathNullable(current.coverPath) != cover) {
              return false;
            }
            await _db.updateVideoBookCover(
              row.bookUid,
              rootRegistry.toStored(candidate),
            );
            return true;
          },
        );
        out.add(
          repaired
              ? row.copyWith(
                  coverPath: Value<StoredPath?>(
                    rootRegistry.toStoredNullable(candidate),
                  ),
                )
              : row,
        );
      } else {
        // 只有「没有目录快照」这一支走得到这里：原路径不在、封面目录里也没有同名文件。
        lostCovers.add(row.bookUid);
        out.add(row);
      }
    }
    // 读路径不写作业表：只发信号，入列与准入由封面增强的 worker 对账时判。
    if (lostCovers.isNotEmpty) {
      VideoShelfCoverSignals._report(_db, lostCovers.toSet());
    }
    return out;
  }

  /// 写播放断点。[playedAt] 默认取当下（本机播放路径）——断点与「什么时候留下的」
  /// 同一次落库，合集续播才能按「刚才在看哪一集」选集（BUG-1542）。远端进度回灌
  /// 显式传对端时刻，别用默认值。
  Future<void> updatePosition(
    String bookUid,
    int positionMs, {
    int? playedAt,
  }) => _db.updateVideoBookPosition(
    bookUid,
    positionMs,
    playedAt: playedAt ?? DateTime.now().millisecondsSinceEpoch,
  );

  /// 清除观看进度（卡菜单「清除观看进度」）：行级四列归零走
  /// [FushiDatabase.clearVideoBookWatchProgress]，再把互联 LWW 镜像键
  /// `video_remote_position_<uid>` / `_at_` 盖成「位置 0 @ 现在」。
  ///
  /// 为什么必须盖戳：全量同步（sync_orchestrator `_syncVideoProgressLive`）读本地
  /// 进度时位置取行、**时间戳取 `_at_` prefs**，与 host 逐条「严格较新者胜」。只清行
  /// 不盖戳，本地仍是「0 @ 上次播放时刻」，host 那边同一时刻的旧进度至少打平、
  /// 对端后来看过就直接更新——下一次同步把刚清掉的进度原样灌回来，用户清了等于
  /// 没清。盖成 now 后本地严格更新，把「清除」当成一次进度写入推给 host。
  ///
  /// 看完标记同理：行上的 completedAt 一起清，镜像键 `video_remote_completed_` 盖成
  /// 「未看完 @ 现在」，对端的旧「已看」不会被同步回来（[setWatched] 同一纪律）。
  ///
  /// 已知边界：进度 wire 只有 (positionMs, updatedAtMs) 两个字段，host 收到后镜像
  /// 行会写 `lastPlayedAt = now`（BUG-1731 纪律），所以 host 侧这一集会剩「位置 0
  /// 但有时刻」的痕迹——不显示「已看到」徽标，但合集续播锚点仍停在这一集而不是回退。
  /// 要消掉得给 wire 加「清除」语义，超出本方法范围。
  Future<void> clearWatchProgress(String bookUid) => _db.transaction(() async {
    await _db.clearVideoBookWatchProgress(bookUid);
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    await _stampWatchState(
      bookUid,
      positionMs: 0,
      completedAt: null,
      nowMs: nowMs,
    );
  });

  /// 手动「标记已看 / 未看」（视频库卡菜单、合集详情页、CLI / AI 操作共用的唯一
  /// 写入口）：行级 completedAt + 断点归零走
  /// [FushiDatabase.setVideoBooksWatched]，同一事务里给每条存在的行盖互联 LWW 镜像
  /// ——位置 `video_remote_position_` = 「0 @ 现在」、看完标记
  /// `video_remote_completed_` = 「行上的 completedAt @ 现在」。
  ///
  /// 为什么必须盖戳（与 [clearWatchProgress] 同理）：全量同步读本地进度的时间戳取
  /// `_at_` prefs。只清行不盖戳，本地仍是「0 @ 上次播放时刻」，host 上的旧断点至少
  /// 打平——下一次同步把中途断点灌回来，刚标的已看立刻变成「重看到一半」。看完标记
  /// 本身也经播放偏好通道（`VideoPlaybackSyncState.completedAt`）逐字段 LWW，两台
  /// 设备收敛到同一份真相，而不是各留各的。
  ///
  /// [watched] = true 时已看过的行保留原完成时刻。返回 completedAt 真变了的条数与
  /// 写后的行（调用方据此做服务器回写等后续）。
  Future<({int changed, List<VideoBookRow> rows})> setWatched(
    List<String> bookUids, {
    required bool watched,
    DateTime? now,
  }) {
    if (bookUids.isEmpty) {
      return Future<({int changed, List<VideoBookRow> rows})>.value((
        changed: 0,
        rows: const <VideoBookRow>[],
      ));
    }
    final DateTime at = now ?? DateTime.now();
    return _db.transaction(() async {
      final ({int changed, List<VideoBookRow> rows}) result = await _db
          .setVideoBooksWatched(bookUids, watched ? at : null);
      for (final VideoBookRow row in result.rows) {
        await _stampWatchState(
          row.bookUid,
          positionMs: 0,
          completedAt: row.completedAt,
          nowMs: at.millisecondsSinceEpoch,
        );
      }
      return result;
    });
  }

  /// 原样恢复一行的「看完标记 + 断点」（撤销 [setWatched] 用：AI / CLI 写操作必须
  /// 可撤销，取消已看清掉的断点要能还回去）。恢复本身是一次新的本地写入，镜像键
  /// 按「现在」盖戳，对端随下一次同步跟上，而不是被对端旧值盖回去。行不存在时
  /// no-op。
  Future<void> restoreWatchState(
    String bookUid, {
    required DateTime? completedAt,
    required int positionMs,
  }) => _db.transaction(() async {
    if (await _db.getVideoBookByBookUid(bookUid) == null) return;
    await _db.restoreVideoBookWatchState(
      bookUid,
      completedAt: completedAt,
      positionMs: positionMs,
    );
    await _stampWatchState(
      bookUid,
      positionMs: positionMs,
      completedAt: completedAt,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
  });

  /// 给一行的断点与看完标记盖互联 LWW 镜像（值 + `_at_` 戳）。
  Future<void> _stampWatchState(
    String bookUid, {
    required int positionMs,
    required DateTime? completedAt,
    required int nowMs,
  }) async {
    await _db.setPrefTyped<int>(
      videoRemotePositionPrefKey(bookUid),
      positionMs,
    );
    await _db.setPrefTyped<int>(videoRemotePositionAtPrefKey(bookUid), nowMs);
    await _db.setPrefTyped<int>(
      videoRemoteCompletedPrefKey(bookUid),
      completedAt?.millisecondsSinceEpoch ?? 0,
    );
    await _db.setPrefTyped<int>(videoRemoteCompletedAtPrefKey(bookUid), nowMs);
  }

  /// Updates local file paths after app-owned media is relocated.
  ///
  /// Only fields with non-null arguments are written. This keeps progress,
  /// title, playlist state, audio preferences, and statistics untouched.
  Future<void> updateLocalMediaPaths(
    String bookUid, {
    String? videoPath,
    String? subtitleSource,
  }) {
    if (videoPath == null && subtitleSource == null) {
      return Future<void>.value();
    }
    return (_db.update(
      _db.videoBooks,
    )..where((tbl) => tbl.bookUid.equals(bookUid))).write(
      VideoBooksCompanion(
        videoPath: videoPath == null
            ? const Value.absent()
            : Value<StoredPath?>(rootRegistry.toStoredNullable(videoPath)),
        subtitleSource: subtitleSource == null
            ? const Value.absent()
            : Value<String?>(subtitleSource),
      ),
    );
  }

  /// TODO-1961-d：引擎侧改名 / 移动成功之后，把 [relocation] 落进库与下载任务表，
  /// 返回实际改动的**库行**数（UI 提示「迁移了几个条目」）。
  ///
  /// 引擎侧改名 / 移动（TODO-1961-c）之后必须**立刻**调这个 —— 两件事成对完成，
  /// 缺一即断：只改引擎 = 做种保住了但库里全是死路径；只改库 = 库对了但引擎按
  /// 旧路径读盘，做种当场断。
  ///
  /// 判据是「文件是否真的被引擎搬走」（[DownloadRelocation.movedFiles] 逐文件
  /// 全等），不是目录前缀：引擎只搬种子自己的文件，旁边的字幕 sidecar 原地不动，
  /// 按前缀改会把字幕列指到一个没有文件的位置（BUG-3538）。三列各自判断，哨兵值
  /// （`embedded:<n>` / `off:`）与流媒体 URL 一律不动，规则见 [remapVideoBookPaths]。
  ///
  /// 同一事务里还改下载任务表（BUG-3540）——任务与库行之间没有 id 级外键，
  /// 纽带全靠路径：
  /// - `video_download_job_files.final_absolute_path`：被搬走的文件跟着改（下载后
  ///   补抓字幕、库侧删除反查任务都按它与 `videoPath` 相等）；
  /// - 该种子任务行的 `observed_save_path`（后端坐标）：移动后换成新保存位置；
  /// - 改名文件的 `current_relative_path`：换成新的种子内相对路径。
  /// 后两者不跟，任务删除 / 打开位置会把新相对路径拼回旧目录，指向不存在的文件。
  Future<int> applyDownloadRelocation(DownloadRelocation relocation) {
    final int? renamedIndex = relocation.renamedFileIndex;
    final String? renamedPath = relocation.renamedRelativePath?.trim();
    return applyMediaFileMoves(
      moved: relocation.movedFiles,
      relocatedInfoHash: relocation.infoHash,
      newBackendSavePath: relocation.newBackendSavePath,
      torrentRenames: <TorrentFileRenameRecord>[
        if (renamedIndex != null &&
            renamedPath != null &&
            renamedPath.isNotEmpty)
          TorrentFileRenameRecord(
            infoHash: relocation.infoHash,
            fileIndex: renamedIndex,
            newRelativePath: renamedPath,
          ),
      ],
    );
  }

  /// 磁盘上一批文件**已经**改名 / 搬走（[moved]，本机坐标旧 → 新）之后，把库里
  /// 所有按路径关联的列一次事务改过来，返回改动的**库行**（`video_books`）数。
  ///
  /// 下载改名 / 移动（[applyDownloadRelocation]）与视频库「整理文件名」
  /// （反馈 ZDYNkAP3Ln）共用这一处，路径列只在这里枚举一次：
  /// - `video_books`：`videoPath` / 两条字幕源 / `playlistJson` 各集 `path`
  ///   （各集进度在同一 JSON 里，只换 `path` 键）/ `cover_path`（共享目录电影
  ///   的封面就是刮削写在视频旁的 `<stem>-poster.jpg`）；
  /// - 刮削图片的本地落点：`media_collections.cover_path`、`media_images.path`
  ///   （分集缩略图 `<stem>.jpg` 作 titleCard）、`video_metadata_images.local_path`
  ///   （之后的刮削经 existingLocalPaths 沿用）——不跟的话封面 / 缩略图指向不存在
  ///   的文件，而 sidecar 所有权记录已换成新路径，重刮也不会再把封面改回来；
  /// - `video_subtitle_text_overrides.source_key`：外挂字幕的源键只取文件名
  ///   （`file:<文件名>`），字幕一改名旧键就对不上，用户手改的字幕会静默失效
  ///   （范围见 [remapSubtitleOverrideSourceKeys]）；
  /// - `video_download_job_files.final_absolute_path`、
  ///   `video_download_job_subtitles.final_path`（下载补抓的字幕落点）；
  /// - `video_file_specs.file_path`（探测缓存，主键）、
  ///   `anidb_file_identities.file_path`（ED2K 缓存）、
  ///   `video_sidecar_artifacts.path`（刮削写出的 nfo / 图，唯一键）——不跟的话
  ///   改名后会重探测、重哈希，sidecar 所有权记录指着不存在的文件。
  ///
  /// 按 bookUid 关联的（观看进度、统计、制卡出处、合集归属、刮削资料）本就不随
  /// 路径变，不在这里动。
  ///
  /// [torrentRenames] 是下载后端里同步改名的文件：按 (种子, 文件下标) 改任务文件
  /// 行的 `current_relative_path`；[relocatedInfoHash] + [newBackendSavePath] 是
  /// 整个种子换了保存位置（后端坐标），改任务行的 `observed_save_path`。
  Future<int> applyMediaFileMoves({
    required MovedMediaFiles moved,
    Iterable<TorrentFileRenameRecord> torrentRenames =
        const <TorrentFileRenameRecord>[],
    String? relocatedInfoHash,
    String? newBackendSavePath,
  }) async {
    final Map<String, VideoPathRemap> pending = <String, VideoPathRemap>{};
    final Map<String, String> pendingPlaylists = <String, String>{};
    final Map<int, String> pendingJobFiles = <int, String>{};
    final Map<String, String> pendingJobSubtitles = <String, String>{};
    final Map<String, String> pendingSpecs = <String, String>{};
    final Map<String, String> pendingAnidb = <String, String>{};
    final Map<int, String> pendingArtifacts = <int, String>{};
    final Map<String, String> pendingBookCovers = <String, String>{};
    final Map<int, String> pendingCollectionCovers = <int, String>{};
    final Map<int, String> pendingMediaImages = <int, String>{};
    final Map<int, String> pendingMetadataImages = <int, String>{};
    final Map<String, Map<String, String>> pendingOverrideKeys =
        <String, Map<String, String>>{};
    if (!moved.isEmpty) {
      for (final VideoBookRow row in await _db.allVideoBooks()) {
        final VideoPathRemap remap = remapVideoBookPaths(
          videoPath: rootRegistry.readPathNullable(row.videoPath),
          subtitleSource: row.subtitleSource,
          secondarySubtitleSource: row.secondarySubtitleSource,
          moved: moved,
        );
        if (!remap.isEmpty) pending[row.bookUid] = remap;
        final String? playlist = remapPlaylistJson(row.playlistJson, moved);
        if (playlist != null) pendingPlaylists[row.bookUid] = playlist;
        final String? cover = moved.newPathFor(
          rootRegistry.readPathNullable(row.coverPath),
        );
        if (cover != null) pendingBookCovers[row.bookUid] = cover;
        pendingOverrideKeys.addAll(
          remapSubtitleOverrideSourceKeys(
            bookUid: row.bookUid,
            videoPath: rootRegistry.readPathNullable(row.videoPath),
            playlistJson: row.playlistJson,
            subtitleSource: row.subtitleSource,
            secondarySubtitleSource: row.secondarySubtitleSource,
            moved: moved,
          ),
        );
      }
      for (final MediaCollectionRow collection
          in await _db.select(_db.mediaCollections).get()) {
        final String? remapped = moved.newPathFor(
          rootRegistry.readPathNullable(collection.coverPath),
        );
        if (remapped != null) pendingCollectionCovers[collection.id] = remapped;
      }
      for (final MediaImageRow image
          in await _db.select(_db.mediaImages).get()) {
        final String? remapped = moved.newPathFor(
          rootRegistry.readPath(image.path),
        );
        if (remapped != null) pendingMediaImages[image.id] = remapped;
      }
      for (final VideoMetadataImageRow image
          in await _db.select(_db.videoMetadataImages).get()) {
        final String? remapped = moved.newPathFor(
          rootRegistry.readPathNullable(image.localPath),
        );
        if (remapped != null) pendingMetadataImages[image.id] = remapped;
      }
      for (final VideoDownloadJobFileRow file
          in await _db.select(_db.videoDownloadJobFiles).get()) {
        final String? remapped = moved.newPathFor(
          rootRegistry.readPathNullable(file.finalAbsolutePath),
        );
        if (remapped != null) pendingJobFiles[file.id] = remapped;
      }
      for (final VideoDownloadJobSubtitleRow subtitle
          in await _db.select(_db.videoDownloadJobSubtitles).get()) {
        final String? remapped = moved.newPathFor(
          rootRegistry.readPathNullable(subtitle.finalPath),
        );
        if (remapped != null) {
          pendingJobSubtitles[subtitle.subtitleId] = remapped;
        }
      }
      for (final VideoFileSpecRow spec
          in await _db.select(_db.videoFileSpecs).get()) {
        final String? remapped = moved.newPathFor(
          rootRegistry.readPath(spec.filePath),
        );
        if (remapped != null) {
          pendingSpecs[rootRegistry.readPath(spec.filePath)] = remapped;
        }
      }
      for (final AnidbFileIdentityRow identity
          in await _db.select(_db.anidbFileIdentities).get()) {
        final String? remapped = moved.newPathFor(
          rootRegistry.readPathNullable(identity.filePath),
        );
        if (remapped != null) {
          pendingAnidb[rootRegistry.readPath(identity.filePath!)] = remapped;
        }
      }
      for (final VideoSidecarArtifactRow artifact
          in await _db.select(_db.videoSidecarArtifacts).get()) {
        final String? remapped = moved.newPathFor(
          rootRegistry.readPath(artifact.path),
        );
        if (remapped != null) pendingArtifacts[artifact.id] = remapped;
      }
    }
    final String? relocatedHash = relocatedInfoHash?.trim().toLowerCase();
    final Set<String> hashes = <String>{
      if (relocatedHash != null && relocatedHash.isNotEmpty) relocatedHash,
      for (final TorrentFileRenameRecord rename in torrentRenames)
        rename.infoHash.trim().toLowerCase(),
    };
    final Map<String, Set<String>> jobIdsByHash = <String, Set<String>>{};
    if (hashes.isNotEmpty) {
      for (final VideoDownloadJobRow job in await _db.getVideoDownloadJobs()) {
        for (final String? id in <String?>[
          job.backendTaskId?.trim().toLowerCase(),
          job.torrentHash?.trim().toLowerCase(),
        ]) {
          if (id != null && hashes.contains(id)) {
            (jobIdsByHash[id] ??= <String>{}).add(job.jobId);
          }
        }
      }
    }
    final String? newSavePath = newBackendSavePath?.trim();
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final Set<String> touchedBooks = <String>{
      ...pending.keys,
      ...pendingPlaylists.keys,
      ...pendingBookCovers.keys,
    };
    // 覆盖层行先读齐再整批换键（删旧 + 写新）：同一批里若有 a→b、b→a 这类互换，
    // 逐条 UPDATE 会把两组行并成一组。
    final List<VideoSubtitleTextOverrideRow> overrideRows =
        pendingOverrideKeys.isEmpty
        ? const <VideoSubtitleTextOverrideRow>[]
        : await (_db.select(
            _db.videoSubtitleTextOverrides,
          )..where((tbl) => tbl.videoKey.isIn(pendingOverrideKeys.keys))).get();
    await _db.transaction(() async {
      for (final MapEntry<int, String> entry in pendingJobFiles.entries) {
        await (_db.update(
          _db.videoDownloadJobFiles,
        )..where((tbl) => tbl.id.equals(entry.key))).write(
          VideoDownloadJobFilesCompanion(
            finalAbsolutePath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(entry.value),
            ),
            updatedAt: Value<int>(nowMs),
          ),
        );
      }
      for (final MapEntry<String, String> entry
          in pendingJobSubtitles.entries) {
        await (_db.update(
          _db.videoDownloadJobSubtitles,
        )..where((tbl) => tbl.subtitleId.equals(entry.key))).write(
          VideoDownloadJobSubtitlesCompanion(
            finalPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(entry.value),
            ),
            updatedAt: Value<int>(nowMs),
          ),
        );
      }
      if (relocatedHash != null &&
          newSavePath != null &&
          newSavePath.isNotEmpty) {
        for (final String jobId
            in jobIdsByHash[relocatedHash] ?? const <String>{}) {
          await (_db.update(
            _db.videoDownloadJobs,
          )..where((tbl) => tbl.jobId.equals(jobId))).write(
            VideoDownloadJobsCompanion(
              observedSavePath: Value<StoredPath?>(
                rootRegistry.toStoredNullable(newSavePath),
              ),
              updatedAt: Value<int>(nowMs),
            ),
          );
        }
      }
      for (final TorrentFileRenameRecord rename in torrentRenames) {
        final String relative = rename.newRelativePath.trim();
        if (relative.isEmpty) continue;
        for (final String jobId
            in jobIdsByHash[rename.infoHash.trim().toLowerCase()] ??
                const <String>{}) {
          await (_db.update(_db.videoDownloadJobFiles)..where(
                (tbl) =>
                    tbl.jobId.equals(jobId) &
                    tbl.backendFileIndex.equals(rename.fileIndex),
              ))
              .write(
                VideoDownloadJobFilesCompanion(
                  currentRelativePath: Value<String>(relative),
                  updatedAt: Value<int>(nowMs),
                ),
              );
        }
      }
      for (final MapEntry<String, String> entry in pendingSpecs.entries) {
        // 主键列：目标路径上残留的旧探测行先让位（它描述的是已不存在的文件）。
        await (_db.delete(_db.videoFileSpecs)..where(
              (tbl) =>
                  tbl.filePath.equalsValue(rootRegistry.toStored(entry.value)),
            ))
            .go();
        await (_db.update(_db.videoFileSpecs)..where(
              (tbl) =>
                  tbl.filePath.equalsValue(rootRegistry.toStored(entry.key)),
            ))
            .write(
              VideoFileSpecsCompanion(
                filePath: Value<StoredPath>(rootRegistry.toStored(entry.value)),
              ),
            );
      }
      for (final MapEntry<String, String> entry in pendingAnidb.entries) {
        await (_db.update(_db.anidbFileIdentities)..where(
              (tbl) =>
                  tbl.filePath.equalsValue(rootRegistry.toStored(entry.key)),
            ))
            .write(
              AnidbFileIdentitiesCompanion(
                filePath: Value<StoredPath?>(
                  rootRegistry.toStoredNullable(entry.value),
                ),
              ),
            );
      }
      for (final MapEntry<int, String> entry in pendingArtifacts.entries) {
        // 唯一键列：同上，目标路径上的陈旧所有权记录先让位。
        await (_db.delete(_db.videoSidecarArtifacts)..where(
              (tbl) =>
                  tbl.path.equalsValue(rootRegistry.toStored(entry.value)) &
                  tbl.id.equals(entry.key).not(),
            ))
            .go();
        await (_db.update(
          _db.videoSidecarArtifacts,
        )..where((tbl) => tbl.id.equals(entry.key))).write(
          VideoSidecarArtifactsCompanion(
            path: Value<StoredPath>(rootRegistry.toStored(entry.value)),
            updatedAt: Value<int>(nowMs),
          ),
        );
      }
      for (final MapEntry<int, String> entry
          in pendingCollectionCovers.entries) {
        await (_db.update(
          _db.mediaCollections,
        )..where((tbl) => tbl.id.equals(entry.key))).write(
          MediaCollectionsCompanion(
            coverPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(entry.value),
            ),
          ),
        );
      }
      for (final MapEntry<int, String> entry in pendingMediaImages.entries) {
        await (_db.update(
          _db.mediaImages,
        )..where((tbl) => tbl.id.equals(entry.key))).write(
          MediaImagesCompanion(
            path: Value<StoredPath>(rootRegistry.toStored(entry.value)),
          ),
        );
      }
      for (final MapEntry<int, String> entry in pendingMetadataImages.entries) {
        await (_db.update(
          _db.videoMetadataImages,
        )..where((tbl) => tbl.id.equals(entry.key))).write(
          VideoMetadataImagesCompanion(
            localPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(entry.value),
            ),
          ),
        );
      }
      final List<VideoSubtitleTextOverrideRow> rekeyed =
          <VideoSubtitleTextOverrideRow>[];
      for (final VideoSubtitleTextOverrideRow row in overrideRows) {
        final String? newKey =
            pendingOverrideKeys[row.videoKey]?[row.sourceKey];
        if (newKey == null) continue;
        await (_db.delete(_db.videoSubtitleTextOverrides)..where(
              (tbl) =>
                  tbl.videoKey.equals(row.videoKey) &
                  tbl.sourceKey.equals(row.sourceKey) &
                  tbl.startMs.equals(row.startMs) &
                  tbl.originalText.equals(row.originalText),
            ))
            .go();
        rekeyed.add(row.copyWith(sourceKey: newKey));
      }
      for (final VideoSubtitleTextOverrideRow row in rekeyed) {
        // 目标键上残留的旧行（描述的是已不存在的同名旧文件）让位给迁过来的改动。
        await _db
            .into(_db.videoSubtitleTextOverrides)
            .insertOnConflictUpdate(row);
      }
      for (final String bookUid in touchedBooks) {
        final VideoPathRemap remap = pending[bookUid] ?? const VideoPathRemap();
        final String? playlist = pendingPlaylists[bookUid];
        final String? cover = pendingBookCovers[bookUid];
        await (_db.update(
          _db.videoBooks,
        )..where((tbl) => tbl.bookUid.equals(bookUid))).write(
          VideoBooksCompanion(
            videoPath: remap.videoPath == null
                ? const Value.absent()
                : Value<StoredPath?>(
                    rootRegistry.toStoredNullable(remap.videoPath),
                  ),
            subtitleSource: remap.subtitleSource == null
                ? const Value.absent()
                : Value<String?>(remap.subtitleSource),
            secondarySubtitleSource: remap.secondarySubtitleSource == null
                ? const Value.absent()
                : Value<String?>(remap.secondarySubtitleSource),
            playlistJson: playlist == null
                ? const Value.absent()
                : Value<String?>(playlist),
            coverPath: cover == null
                ? const Value.absent()
                : Value<StoredPath?>(rootRegistry.toStoredNullable(cover)),
          ),
        );
      }
    });
    return touchedBooks.length;
  }

  /// 更新播放列表当前集索引（多集导航切集后持久化）。
  Future<void> updateCurrentEpisode(String bookUid, int episodeIndex) =>
      _db.updateVideoBookEpisode(bookUid, episodeIndex);

  /// 回写整段播放列表 JSON（各集 positionMs 改变时持久化每集进度）。
  Future<void> updatePlaylistJson(String bookUid, String playlistJson) =>
      _db.updateVideoBookPlaylistJson(bookUid, playlistJson);

  /// 更新音画延迟（毫秒）：字幕 cue 同步偏移，跨重启保留。
  Future<void> updateDelayMs(String bookUid, int delayMs) =>
      _db.updateVideoBookDelayMs(bookUid, delayMs);

  /// 更新副字幕独立调轴（毫秒，schema v86，TODO-2837）。[secondaryDelayMs] 为
  /// null = 清除独立值（副字幕回到跟随主字幕 [updateDelayMs] 的值）。
  Future<void> updateSecondaryDelayMs(String bookUid, int? secondaryDelayMs) =>
      _db.updateVideoBookSecondaryDelayMs(bookUid, secondaryDelayMs);

  /// 更新用户选中的字幕源（外挂存绝对路径；内嵌存 `embedded:<n>`；用户显式关闭存
  /// `off:` 哨兵 `SubtitleSource.offSentinel`，TODO-818；null=无偏好/从未选过，按
  /// 「自动选默认」恢复，与「显式关闭」区分，勿混用）。
  Future<void> updateSubtitleSource(String bookUid, String? subtitleSource) =>
      _db.updateVideoBookSubtitleSource(bookUid, subtitleSource);

  /// 更新用户选中的副字幕源（TODO-857 视频双字幕 Path A）：与 [updateSubtitleSource]
  /// 同款四态编码（外挂绝对路径 / `embedded:<n>` / `off:` / null）。副字幕由 libmpv
  /// `secondary-sid` 自渲染（不进 cue 流，不可查词），故无 cue，独立于 cue 事务写入。
  Future<void> updateSecondarySubtitleSource(
    String bookUid,
    String? secondarySubtitleSource,
  ) => _db.updateVideoBookSecondarySubtitleSource(
    bookUid,
    secondarySubtitleSource,
  );

  /// 更新用户选中的音轨 id（libmpv `AudioTrack.id`；清除存 null）。
  Future<void> updateAudioTrackId(String bookUid, String? audioTrackId) =>
      _db.updateVideoBookAudioTrackId(bookUid, audioTrackId);

  /// 更新系列（合集）级音轨偏好（schema v52，同系列音轨记忆）。合集内任一集选音轨
  /// 写这里，全系列共享；null=清除（加载回退各集 per-book / libmpv 默认）。
  ///
  /// 互联 LWW 盖戳（播放偏好同步泛化批）：与 [updateCollectionSubtitleDelayMs]
  /// 同纪律，把值 + now 镜像进每个视频成员的 `video_remote_audio_track_` 键对。
  Future<void> updateCollectionAudioTrackId(
    int collectionId,
    String? audioTrackId,
  ) async {
    await _db.updateMediaCollectionAudioTrackId(collectionId, audioTrackId);
    if (audioTrackId == null) return;
    await _stampCollectionMemberPrefs(
      collectionId,
      valueKeyOf: videoRemoteAudioTrackPrefKey,
      atKeyOf: videoRemoteAudioTrackAtPrefKey,
      value: audioTrackId,
    );
  }

  /// 把系列级播放偏好的值 + now 镜像进合集全体视频成员的互联 LWW 键对（内部
  /// 共享骨架；见 [updateCollectionSubtitleDelayMs] 的动机注释）。
  Future<void> _stampCollectionMemberPrefs(
    int collectionId, {
    required String Function(String uid) valueKeyOf,
    required String Function(String uid) atKeyOf,
    required String value,
  }) async {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final MediaCollectionItemRow item in await _db.getCollectionItems(
      collectionId,
    )) {
      if (item.mediaType != MediaKind.video.dbValue) continue;
      await _db.setPrefTyped<String>(valueKeyOf(item.entryKey), value);
      await _db.setPrefTyped<int>(atKeyOf(item.entryKey), nowMs);
    }
  }

  /// 更新系列（合集）级字幕调轴（音画延迟毫秒，schema v52，同系列调轴记忆）。合集内
  /// 任一集调轴写这里，全系列共享；null=清除（加载回退各集 per-book / 0）。
  ///
  /// 互联 LWW 盖戳（BUG-1620 系列级半边）：系列级调轴对**全体成员**生效，故把
  /// 值 + now 镜像进每个视频成员的 `video_remote_delay_` prefs 对——host 侧
  /// getVideoDelay / 清单以带戳值参与「严格较新者胜」，否则对端上报过一次后，本机
  /// 的系列级调轴（col 无戳恒 0）对那台设备永远传不出去。null（清除）只清系列级
  /// 列、不动 prefs（清除语义 = 回退 per-book，成员 prefs 里的历史带戳值仍是
  /// 「最后一次实际调轴」的事实）。
  Future<void> updateCollectionSubtitleDelayMs(
    int collectionId,
    int? delayMs,
  ) async {
    await _db.updateMediaCollectionSubtitleDelayMs(collectionId, delayMs);
    if (delayMs == null) return;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final MediaCollectionItemRow item in await _db.getCollectionItems(
      collectionId,
    )) {
      if (item.mediaType != MediaKind.video.dbValue) continue;
      await _db.setPrefTyped<int>(
        videoRemoteDelayPrefKey(item.entryKey),
        delayMs,
      );
      await _db.setPrefTyped<int>(
        videoRemoteDelayAtPrefKey(item.entryKey),
        nowMs,
      );
    }
  }

  /// 更新系列（合集）级**副字幕**独立调轴（毫秒，schema v86，TODO-2837，同系列
  /// 副轨调轴记忆）。null=清除（加载回退各集 per-book；两层都 null = 跟随主字幕）。
  ///
  /// 互联 LWW 盖戳（播放偏好同步泛化批）：非 null 值镜像进全体视频成员键对；
  /// null（清除回跟随）同样是带戳写（值空 + at=now），清除也跨设备收敛。
  Future<void> updateCollectionSecondarySubtitleDelayMs(
    int collectionId,
    int? delayMs,
  ) async {
    await _db.updateMediaCollectionSecondarySubtitleDelayMs(
      collectionId,
      delayMs,
    );
    await _stampCollectionMemberPrefs(
      collectionId,
      valueKeyOf: videoRemoteSecondaryDelayPrefKey,
      atKeyOf: videoRemoteSecondaryDelayAtPrefKey,
      value: delayMs?.toString() ?? '',
    );
  }

  /// 更新视频封面图绝对路径（书架/视频库长按菜单手动设置封面）。
  Future<void> updateCover(String bookUid, String coverPath) {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) {
      return Future<void>.error(VideoScrapeMaintenanceActiveError());
    }
    return VideoCoverMutationGate.runExclusive(
      () => _db.updateVideoBookCover(bookUid, rootRegistry.toStored(coverPath)),
    ).whenComplete(lease.release);
  }

  /// 清空视频封面图路径（存量子篇作品海报摘除，见 `member_cover_cleanup.dart`）。
  Future<void> clearCover(String bookUid) {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) {
      return Future<void>.error(VideoScrapeMaintenanceActiveError());
    }
    return VideoCoverMutationGate.runExclusive(
      () => _db.clearVideoBookCover(bookUid),
    ).whenComplete(lease.release);
  }

  /// 更新视频/播放列表标题（视频库长按菜单「重命名」）。
  Future<void> updateTitle(String bookUid, String title) =>
      _db.updateVideoBookTitle(bookUid, title);

  /// 删除视频书：DB 行 + 本视频的字幕 cue 行一并删（[FushiDatabase.deleteVideoBook]
  /// 在一个事务里删 videoBooks + audio_cues；标签映射经 FK cascade）。on-disk 的
  /// 封面/字幕副本回收交给调用方的 [VideoStorage.deleteBookAssets]（按被删 book 精确
  /// 删，不全库 sweep，BUG-276）。
  /// [scope]：[DeleteScope.syncEverywhere] 记一条 sync 删除墓碑供同步传播；
  /// [DeleteScope.keepLocalOnly]（默认，含消费远端删除标记路径）只删本机不回写墓碑。
  Future<void> deleteVideoBook(
    String bookUid, {
    DeleteScope scope = DeleteScope.keepLocalOnly,
  }) async {
    await deleteVideoBooks(<String>[bookUid], scope: scope);
  }

  /// 批量删视频书（BUG-2754）：行、cue、shelf entry、标签、规格缓存、本地花絮、
  /// **合集成员**全在 [FushiDatabase.deleteVideoBooks] 的**一个事务**里完成（被清空
  /// 的 playlist 合集随之自删，避免留孤儿成员 / 合集卡数量虚高），不再每条两三个
  /// 独立事务。返回删前快照的行（不存在的 uid 不在其中）。
  ///
  /// 一个事务 = 全有或全无：任何一条违反约束都会让整批回滚。需要「某条失败不拖累
  /// 其余条」的调用方（批量删除 UI）走 [deleteVideoBooksAndReclaimAssets]，那里
  /// 整批失败时退回逐条重试并汇总失败。
  ///
  /// [removeFromCollections] = false 只给「删掉从配对设备下载来的本机副本」用：
  /// 那一集仍在对端、合集成员行的 entryKey 就是对端 id，成员行留着，合集详情页
  /// 下次解析时它退回成远端集（可再流播 / 再下载），合集也不会因此被清空自删。
  Future<List<VideoBookRow>> deleteVideoBooks(
    Iterable<String> bookUids, {
    DeleteScope scope = DeleteScope.keepLocalOnly,
    bool removeFromCollections = true,
  }) async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    if (uids.isEmpty) return const <VideoBookRow>[];
    final List<VideoBookRow> deleted = await _db.deleteVideoBooks(
      uids,
      removeFromCollections: removeFromCollections,
    );
    // keepLocalOnly 不记墓碑，避免删本地→回写墓碑循环。
    if (scope == DeleteScope.syncEverywhere) {
      await _writeVideoDeletionTombstones(uids);
    }
    return deleted;
  }

  /// 删除传播（显式确认式）：仅当用户选「同步删除」才记 sync 删除墓碑，供同步发布
  /// 到远端标记、其他设备逐条确认后也删。best-effort：记账失败不影响视频已删。
  /// 一批键一个 batch（BUG-4748：原来逐条独立提交，上万条要上万次 fsync）。
  Future<void> _writeVideoDeletionTombstones(Iterable<String> bookUids) async {
    try {
      await _db.writeSyncDeletionTombstones(
        SyncTombstoneKind.video.dbValue,
        bookUids,
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e, stack) {
      // best-effort：记账失败不影响视频已删。
      engineLog.log('VideoBookRepository.writeDeletionTombstones', e, stack);
    }
  }

  /// Deletes one video row and then reclaims the app-owned files that can be
  /// proven safe to delete.
  ///
  /// The DB row is read first so cleanup can use the deleted row's `coverPath`,
  /// `subtitleSource`, and `videoPath` after the row is gone. File cleanup and
  /// DB compaction are best-effort and run outside the delete transaction.
  Future<bool> deleteVideoBookAndReclaimAssets(
    String bookUid, {
    DeleteScope scope = DeleteScope.keepLocalOnly,
    bool compactDatabase = true,
    bool deleteLocalFiles = false,
    LocalVideoFileDeleteHooks? localFileHooks,
    Future<void> Function()? afterDeleteBeforeReclaim,
  }) {
    return deleteVideoBooksAndReclaimAssets(
      <String>[bookUid],
      scope: scope,
      compactDatabase: compactDatabase,
      deleteLocalFiles: deleteLocalFiles,
      localFileHooks: localFileHooks,
      afterDeleteBeforeReclaim: afterDeleteBeforeReclaim,
    ).then((int deletedCount) => deletedCount > 0);
  }

  /// Deletes multiple video rows under one operation/mutation boundary.
  ///
  /// [afterDeleteBeforeReclaim] lets UI callers rebuild and release file-backed
  /// widgets after the rows disappear while still preventing scrape maintenance
  /// from entering before every deleted row's app-owned assets are reclaimed.
  ///
  /// [deleteLocalFiles]（删除确认框「同时删除本地文件」）：行删掉、UI 释放句柄之后，
  /// 再把被删行自己的原始视频文件（`videoPath` + 播放列表各集，见
  /// [localVideoFileCandidates]）**以及跟着这些视频走的 sidecar 外挂字幕**（见
  /// [localVideoSidecarSubtitleCandidates]，BUG-2565）从磁盘删掉。护栏：仍被任何
  /// 幸存行引用的视频/字幕文件保留；远端流没有文件；相对路径不删；只删文件不删目录。
  ///
  /// [localFileHooks] 是这条尾活的前后挂钩：删之前先让引用方放手（下载后端把该
  /// 文件标 skip），删之后才做记录对账。本仓库层不认识下载管线（管线依赖仓库，
  /// 反过来会成环），所以这两步都由 `video_library_delete.dart` 在上层接线。
  ///
  /// [onReclaimProgress]：行删掉之后的尾活进度，给大批量删除的进度条用（BUG-4748 /
  /// 35YfcYO-zR）。逐本回收每本两步（app 副本、内嵌字幕缓存）；要删原件 / 选择器
  /// 副本时再加每本两步（sidecar 字幕扫描、原件删除，按实际条数折算）——所以
  /// `total` 是删除条数的 2 或 4 倍，最后一个文件删完才报满。之后若要压缩数据库，
  /// 再报一次 [VideoReclaimPhase.compacting]。
  ///
  /// [keepLocalFiles]：调用方确认已转交给别的库的原始文件，与幸存行引用的文件同等
  /// 进删除护栏（含 iOS 选择器副本的强制回收）。
  Future<int> deleteVideoBooksAndReclaimAssets(
    Iterable<String> bookUids, {
    DeleteScope scope = DeleteScope.keepLocalOnly,
    bool compactDatabase = true,
    bool deleteLocalFiles = false,
    bool removeFromCollections = true,
    LocalVideoFileDeleteHooks? localFileHooks,
    Future<void> Function()? afterDeleteBeforeReclaim,
    Iterable<String> keepLocalFiles = const <String>[],
    VideoReclaimProgressCallback? onReclaimProgress,
  }) {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) {
      return Future<int>.error(VideoScrapeMaintenanceActiveError());
    }
    return VideoCoverMutationGate.runExclusive(
      () => _deleteVideoBooksAndReclaimAssetsUnlocked(
        bookUids,
        scope: scope,
        compactDatabase: compactDatabase,
        deleteLocalFiles: deleteLocalFiles,
        removeFromCollections: removeFromCollections,
        localFileHooks: localFileHooks,
        afterDeleteBeforeReclaim: afterDeleteBeforeReclaim,
        keepLocalFiles: keepLocalFiles,
        onReclaimProgress: onReclaimProgress,
      ),
    ).whenComplete(lease.release);
  }

  Future<int> _deleteVideoBooksAndReclaimAssetsUnlocked(
    Iterable<String> bookUids, {
    required DeleteScope scope,
    required bool compactDatabase,
    required bool deleteLocalFiles,
    required bool removeFromCollections,
    required LocalVideoFileDeleteHooks? localFileHooks,
    required Future<void> Function()? afterDeleteBeforeReclaim,
    required Iterable<String> keepLocalFiles,
    required VideoReclaimProgressCallback? onReclaimProgress,
  }) async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    // v68：附加图行随删行 FK cascade 消失，路径必须删行**前**快照（与 coverPath
    // 同一顺序约束——行一删就再也推导不出来）。全表读一次按 bookUid 分组，
    // 不再每条一次查询（BUG-2754）。
    final Map<String, List<String>> imagePathsByBook = <String, List<String>>{};
    if (uids.isNotEmpty) {
      final Set<String> targets = uids.toSet();
      for (final MediaImageRow row in await _db.getAllMediaImages()) {
        final String? owner = row.bookUid;
        if (owner == null || !targets.contains(owner)) continue;
        (imagePathsByBook[owner] ??= <String>[]).add(
          rootRegistry.readPath(row.path),
        );
      }
    }
    final List<VideoBookDeleteFailure> failures = <VideoBookDeleteFailure>[];
    List<VideoBookRow> deletedRows;
    try {
      // 快路径：整批一个事务（BUG-2754：原来每条 2~3 个独立事务）。
      deletedRows = await deleteVideoBooks(
        uids,
        removeFromCollections: removeFromCollections,
      );
    } catch (batchError, batchStack) {
      // 一个事务全有或全无：任一条违反约束整批回滚。退回逐条删，让坏的那条只
      // 拖累它自己，其余照删；失败条目逐条记下并在尾活跑完后汇总抛出。
      engineLog.log(
        'VideoBookRepository.deleteVideoBooks.batch',
        batchError,
        batchStack,
      );
      deletedRows = <VideoBookRow>[];
      for (final String bookUid in uids) {
        try {
          deletedRows.addAll(
            await deleteVideoBooks(<String>[
              bookUid,
            ], removeFromCollections: removeFromCollections),
          );
        } catch (e, stack) {
          engineLog.log('VideoBookRepository.deleteVideoBooks.row', e, stack);
          failures.add(
            VideoBookDeleteFailure(
              bookUid: bookUid,
              error: e,
              stackTrace: stack,
            ),
          );
        }
      }
    }
    // 墓碑只记真删掉的行（与原逐条路径一致：不存在的 uid 直接跳过、不记账）。
    if (scope == DeleteScope.syncEverywhere) {
      await _writeVideoDeletionTombstones(
        deletedRows.map((VideoBookRow row) => row.bookUid),
      );
    }
    final List<_DeletedVideoSnapshot> deleted = <_DeletedVideoSnapshot>[
      for (final VideoBookRow book in deletedRows)
        (
          bookUid: book.bookUid,
          coverPath: rootRegistry.readPathNullable(book.coverPath),
          subtitlePath: book.subtitleSource,
          secondarySubtitlePath: book.secondarySubtitleSource,
          videoPath: rootRegistry.readPathOrEmpty(book.videoPath),
          playlistJson: book.playlistJson,
          imagePaths: imagePathsByBook[book.bookUid] ?? const <String>[],
        ),
    ];

    try {
      await afterDeleteBeforeReclaim?.call();
    } finally {
      // 幸存行全表只读一次，app 副本回收与原件删除护栏共用（BUG-2754：原来每条
      // 被删行各读一到两次全表 = 全选 O(N²)）。
      final List<VideoBookRow> survivors = deleted.isEmpty
          ? const <VideoBookRow>[]
          : await listAll();
      // 选择器导入副本（iOS 容器 `tmp/` 里 app 拷出来的整份视频，BUG-2863）是 app
      // 自有资产：没勾「同时删除本地文件」也要回收，只是候选限定在副本目录之内，
      // 用户自己的原件仍然只听勾选框的。只是几个目录路径，提到回收之前取，好让
      // 进度总数一开始就把原件删除算进去。
      final List<String> importCopyDirs = deleteLocalFiles || deleted.isEmpty
          ? const <String>[]
          : await _pickerImportCopyDirsBestEffort();
      final bool deletesLocalFiles =
          deleted.isNotEmpty && (deleteLocalFiles || importCopyDirs.isNotEmpty);
      // 进度单位：每本两步回收；要删原件时再加每本两步（sidecar 扫描、原件删除），
      // 这两段的实际条数（视频数 / 候选数）按比例折算进各自 deleted.length 步，
      // 保证进度单调、最后一个文件删完才到 100%（35YfcYO-zR）。
      final int n = deleted.length;
      final int reclaimSteps = n * 2;
      final int total = reclaimSteps + (deletesLocalFiles ? n * 2 : 0);
      void report(int done) =>
          onReclaimProgress?.call(VideoReclaimPhase.reclaiming, done, total);
      int scaled(int done, int count) => count <= 0 ? n : (n * done) ~/ count;
      if (deleted.isNotEmpty) {
        await _reclaimDeletedVideoBooksAssetsUnlocked(
          deleted,
          survivors,
          onProgress: onReclaimProgress == null ? null : report,
        );
      }
      if (deletesLocalFiles) {
        bool selected(String path) =>
            deleteLocalFiles || isPickerImportCopyPath(path, importCopyDirs);
        // 原件删除排在 app 副本回收之后、compact 之前：行早已消失，这里是尾活；
        // 单文件失败逐条回传（[LocalFileDeleteReport]），不翻转删除结果。
        final Set<String> stillReferenced = <String>{
          ...referencedLocalVideoPaths(survivors),
          // 幸存行手动挂着的外挂字幕也进护栏：它可能正躺在被删视频旁边、名字还
          // 对得上（用户给 B.mkv 挂了 A.ja.srt），那也不能删。
          ...referencedLocalSubtitlePaths(survivors),
          // 调用方声明「这些文件已归别处所有」（纯音频搬进音乐库后曲目还指着它，
          // BUG-4175）：iOS 选择器副本也不回收。
          for (final String path in keepLocalFiles) platformPathKey(path),
        };
        final List<String> videoCandidates = <String>[
          for (final snapshot in deleted)
            for (final String path in localVideoFileCandidates(
              videoPath: snapshot.videoPath,
              playlistJson: snapshot.playlistJson,
            ))
              if (selected(path) &&
                  !stillReferenced.contains(platformPathKey(path)))
                path,
        ];
        // 视频旁的外挂字幕跟着视频走（BUG-2565）：勾了「同时删除本地文件」却把
        // `<同名>.ja.srt` 留在用户目录里，下次扫描/导入同一目录还会被当成孤儿
        // 字幕认领。候选只从**已过护栏、确定要删**的视频文件派生——视频本身被
        // 护栏挡下（还有别的行引用同一文件）时，它的字幕当然也一条都不碰。
        final List<String> candidates = <String>[
          ...videoCandidates,
          for (final String path in await localVideoSidecarSubtitleCandidates(
            videoCandidates,
            onVideoDone: onReclaimProgress == null
                ? null
                : (int done) => report(
                    reclaimSteps + scaled(done, videoCandidates.length),
                  ),
          ))
            if (selected(path) &&
                !stillReferenced.contains(platformPathKey(path)))
              path,
        ];
        report(reclaimSteps + n);
        if (candidates.isNotEmpty) {
          // 先让引用方放手，再销毁实体：还在做种的文件必须先在下载后端标 skip，
          // 否则文件一消失，libtorrent / qB 下一次校验就把整个种子停掉。
          await _runLocalFileHook(
            'beforeDelete',
            () => localFileHooks?.beforeDelete?.call(candidates),
          );
          final LocalFileDeleteReport deleteReport =
              await deleteLocalVideoFiles(
                candidates: candidates,
                stillReferenced: stillReferenced,
                onCandidateDone: onReclaimProgress == null
                    ? null
                    : (int done) => report(
                        reclaimSteps + n + scaled(done, candidates.length),
                      ),
              );
          for (final LocalFileDeleteFailure failure in deleteReport.failures) {
            engineLog.log('VideoLocalFileDelete', failure);
          }
          await _runLocalFileHook(
            'afterDelete',
            () => localFileHooks?.afterDelete?.call(deleteReport),
          );
        }
        report(total);
      }
      if (compactDatabase && deleted.isNotEmpty) {
        onReclaimProgress?.call(VideoReclaimPhase.compacting, total, total);
        await compactAfterVideoDeleteBestEffort();
      }
    }
    if (failures.isNotEmpty) {
      // 成功的那些已经删完、回收完；把失败条数交给 UI 如实告知，而不是静默。
      throw VideoBooksDeleteException(
        deletedCount: deleted.length,
        failures: List<VideoBookDeleteFailure>.unmodifiable(failures),
      );
    }
    return deleted.length;
  }

  /// 选择器导入副本目录（[EnginePaths.pickerImportCopyDirectories]）的路径表，连同
  /// 解析符号链接后的真实路径一起给出——iOS 的 `/var` 是 `/private/var` 的链接，
  /// 库里存的路径与 `TMPDIR` 哪一边带 `/private` 不由我们决定。取不到只少回收，
  /// 不翻转「行已删」。
  Future<List<String>> _pickerImportCopyDirsBestEffort() async {
    try {
      final List<String> out = <String>[];
      for (final Directory dir
          in await enginePaths.pickerImportCopyDirectories()) {
        out.add(dir.path);
        try {
          final String resolved = await dir.resolveSymbolicLinks();
          if (resolved != dir.path) out.add(resolved);
        } on FileSystemException {
          // 目录不存在：原路径照样参与比对，里面也不会有文件可删。
        }
      }
      return out;
    } catch (e, stack) {
      engineLog.log(
        'VideoBookRepository.pickerImportCopyDirectories',
        e,
        stack,
      );
      return const <String>[];
    }
  }

  /// 跑一个 [LocalVideoFileDeleteHooks] 挂钩：挂钩失败只记日志，绝不翻转「行已删、
  /// 文件已删」这个既成事实（与本方法其它尾活同一纪律）。
  Future<void> _runLocalFileHook(
    String name,
    Future<void>? Function() run,
  ) async {
    try {
      await run();
    } catch (e, stack) {
      engineLog.log('VideoBookRepository.localFileHook.$name', e, stack);
    }
  }

  /// Reclaims app-owned video assets for a row that has already been deleted.
  ///
  /// Only the deleted row's own cover/subtitle paths are considered, and each
  /// candidate must still live under Fushi's app-owned video asset directory
  /// and be unreferenced by all remaining videos. The embedded subtitle cache is
  /// derived from [deletedVideoPath] and is skipped while another video still
  /// points at the same original path.
  Future<void> reclaimDeletedVideoBookAssets({
    required String deletedBookUid,
    required String? deletedCoverPath,
    required String? deletedSubtitlePath,
    required String deletedVideoPath,
    String? deletedSecondarySubtitlePath,
    List<String> deletedImagePaths = const <String>[],
  }) {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) return Future<void>.value();
    return VideoCoverMutationGate.runExclusive(() async {
      final _DeletedVideoSnapshot snapshot = (
        bookUid: deletedBookUid,
        coverPath: deletedCoverPath,
        subtitlePath: deletedSubtitlePath,
        secondarySubtitlePath: deletedSecondarySubtitlePath,
        videoPath: deletedVideoPath,
        playlistJson: null,
        imagePaths: deletedImagePaths,
      );
      List<VideoBookRow> survivors;
      try {
        survivors = await listAll();
      } catch (e, stack) {
        fushiDebugPrint(
          'VideoBookRepository: video asset cleanup failed: $e\n$stack',
        );
        return;
      }
      await _reclaimDeletedVideoBooksAssetsUnlocked(<_DeletedVideoSnapshot>[
        snapshot,
      ], survivors);
    }).whenComplete(lease.release);
  }

  /// 批量回收一组已删行的 app 副本（BUG-2754）。
  ///
  /// 全表读取与目录遍历**与被删条数无关**：幸存行引用集由调用方传入的
  /// [survivors]（一次 `listAll`）派生，附加图幸存集读一次、`gcOrphanCovers`
  /// 遍历封面目录一次；循环内只做集合查询与被删行自己的文件删除。原实现每条
  /// 被删行各做一遍（全表 listAll ×2、全表附加图、封面目录遍历）——全选删除
  /// 退化成 O(N²)。
  ///
  /// 语义不变：仍被幸存行引用的封面/字幕/附加图/内嵌字幕缓存一律保留。每一步
  /// 单独 best-effort，一步失败不拦后续步骤、不翻转「行已删」。
  ///
  /// [onProgress] 入参是已完成步数，共 `2 * deleted.length` 步（app 副本、内嵌
  /// 字幕缓存各一本一步），每步做完才报。
  Future<void> _reclaimDeletedVideoBooksAssetsUnlocked(
    List<_DeletedVideoSnapshot> deleted,
    List<VideoBookRow> survivors, {
    void Function(int done)? onProgress,
  }) async {
    if (deleted.isEmpty) return;
    final Set<String> deletedUids = <String>{
      for (final _DeletedVideoSnapshot snapshot in deleted) snapshot.bookUid,
    };
    final List<VideoBookRow> others = <VideoBookRow>[
      for (final VideoBookRow row in survivors)
        if (!deletedUids.contains(row.bookUid)) row,
    ];
    final ({Set<String> covers, Set<String> subtitles}) refs =
        referencedAssetPathsOf(others);
    try {
      // 护栏集合只规范化一次（BUG-4748：原来每本各算一遍 = O(删除数 × 幸存数)）。
      await VideoStorage.deleteBooksAssets(
        books: <DeletedVideoAssetPaths>[
          for (final _DeletedVideoSnapshot snapshot in deleted)
            (
              coverPath: snapshot.coverPath,
              subtitlePath: snapshot.subtitlePath,
              secondarySubtitlePath: snapshot.secondarySubtitlePath,
            ),
        ],
        stillReferencedCoverPaths: refs.covers,
        stillReferencedSubtitlePaths: refs.subtitles,
        onBookDone: onProgress,
      );
    } catch (e, stack) {
      fushiDebugPrint(
        'VideoBookRepository: video asset cleanup failed: $e\n$stack',
      );
    }
    onProgress?.call(deleted.length);
    // v68：附加图文件（video_covers/images/，行已 cascade 删除）。护栏：仍被
    // 幸存行引用的路径保留（同名共享理论上不存在——文件名按 bookUid 派生——
    // 但护栏与封面/字幕同纪律，宁可漏删）。
    final List<String> deletedImagePaths = <String>[
      for (final _DeletedVideoSnapshot snapshot in deleted)
        ...snapshot.imagePaths,
    ];
    if (deletedImagePaths.isNotEmpty) {
      try {
        final Set<String> survivingImagePaths = <String>{
          for (final MediaImageRow row in await _db.getAllMediaImages())
            rootRegistry.readPath(row.path),
        };
        await VideoStorage.deleteOwnedImageFiles(
          deletedPaths: deletedImagePaths,
          stillReferencedPaths: survivingImagePaths,
          ownedDir: await VideoStorage.imagesDir(),
        );
      } catch (e, stack) {
        fushiDebugPrint(
          'VideoBookRepository: video image cleanup failed: $e\n$stack',
        );
      }
    }
    try {
      await VideoStorage.gcOrphanCovers(referencedCoverPaths: refs.covers);
    } catch (e, stack) {
      fushiDebugPrint(
        'VideoBookRepository: orphan cover GC failed: $e\n$stack',
      );
    }
    // 与 [isDuplicateVideoPath] 同一比对语义（两侧 [normalizeVideoPath]），只是
    // 幸存路径集算一次、循环内查集合。
    final Set<String> survivingVideoPaths = <String>{
      for (final VideoBookRow row in others)
        normalizeVideoPath(rootRegistry.readPathOrEmpty(row.videoPath)),
    };
    int cacheDone = 0;
    for (final _DeletedVideoSnapshot snapshot in deleted) {
      final String videoPath = snapshot.videoPath;
      final bool stillUsed =
          videoPath.isNotEmpty &&
          survivingVideoPaths.contains(normalizeVideoPath(videoPath));
      if (!stillUsed) {
        try {
          await VideoStorage.deleteEmbeddedSubtitleCacheForVideoPath(videoPath);
        } catch (e, stack) {
          fushiDebugPrint(
            'VideoBookRepository: embedded subtitle cache cleanup failed: '
            '$e\n$stack',
          );
        }
      }
      // 这一本做完才报，最后一本处理完进度才到满（35YfcYO-zR）。
      onProgress?.call(deleted.length + ++cacheDone);
    }
    // 与上面各步同一纪律：单独 best-effort，失败记日志、不翻转「行已删」。
    try {
      await _reclaimDiscSubtitleOutputs(deleted, others);
    } catch (e, stack) {
      engineLog.log('VideoBookRepository.discSubtitleOutputs', e, stack);
    }
  }

  /// 原盘成员（蓝光 title / 分集、DVD title）生成过的字幕在任务根的 `disc_out` 里
  /// （不在盘旁），删行之后没人引用就回收；同一成员仍在幸存行（本体或播放列表）里的
  /// 保留。只有原盘行才有这些目录，普通视频的字幕在视频旁、随原件删除链走。
  Future<void> _reclaimDiscSubtitleOutputs(
    List<_DeletedVideoSnapshot> deleted,
    List<VideoBookRow> others,
  ) async {
    final List<String> members = <String>[
      for (final _DeletedVideoSnapshot snapshot in deleted)
        for (final String path in <String>[
          snapshot.videoPath,
          ...playlistEntryPaths(snapshot.playlistJson),
        ])
          if (isDiscMemberPath(path)) path,
    ];
    if (members.isEmpty) return;
    final Directory jobsRoot = videoSubtitleJobsRootUnder(
      await enginePaths.supportRootDirectory(),
    );
    final List<(String, Object)> failures =
        await deleteVideoSubtitleDiscOutputs(
          jobsRoot: jobsRoot,
          memberPaths: members,
          keepMemberPaths: <String>{
            for (final VideoBookRow row in others)
              for (final String path in <String>[
                rootRegistry.readPathOrEmpty(row.videoPath),
                ...playlistEntryPaths(row.playlistJson),
              ])
                if (isDiscMemberPath(path)) path,
          },
        );
    for (final (String path, Object error) in failures) {
      engineLog.log('VideoBookRepository.discSubtitleOutputs', '$path: $error');
    }
  }

  /// 删视频后的 SQLite 空间回收（best-effort，必须在删除事务之外）。
  ///
  /// 取舍（BUG-2754）：原来每次删除都同步跑整库 `VACUUM`——它按**整库大小**重写
  /// 数据库文件，与删了几条无关；库大了之后删一条视频也要卡几秒，且批量删、同步
  /// 消费删除标记、下载任务删除都会各跑一遍。改为：
  /// - 每次都做 `wal_checkpoint(TRUNCATE)`：把 WAL 折回主库并截断，便宜，删除后
  ///   WAL 不会无限涨；
  /// - 只有空闲页（freelist）占到整库 [kVacuumFreelistRatio] 以上才 `VACUUM`
  ///   （见 [shouldVacuumAfterVideoDelete]）。删得少时空闲页留给后续写入复用，不
  ///   归还磁盘但也不会增长；真删掉一大块（BUG-276「删了占用不降」的场景）时照旧
  ///   归还。小库本来 VACUUM 就快，比例阈值天然放行。
  Future<void> compactAfterVideoDeleteBestEffort() async {
    try {
      final int freelistPages = await _readPragmaInt('freelist_count');
      final int pageCount = await _readPragmaInt('page_count');
      if (shouldVacuumAfterVideoDelete(
        freelistPages: freelistPages,
        pageCount: pageCount,
      )) {
        await _db.customStatement('VACUUM');
      }
      await _db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (e, stack) {
      fushiDebugPrint(
        'VideoBookRepository: compact after video delete failed: $e\n$stack',
      );
    }
  }

  Future<int> _readPragmaInt(String pragma) async {
    final QueryRow row = await _db.customSelect('PRAGMA $pragma').getSingle();
    return row.read<int>(pragma);
  }

  /// 空闲页比例达到多少才值得整库 VACUUM（见 [compactAfterVideoDeleteBestEffort]）。
  static const double kVacuumFreelistRatio = 0.25;

  /// 删除后是否整库 VACUUM：空闲页占整库 [kVacuumFreelistRatio] 及以上。
  static bool shouldVacuumAfterVideoDelete({
    required int freelistPages,
    required int pageCount,
  }) {
    if (pageCount <= 0 || freelistPages <= 0) return false;
    return freelistPages / pageCount >= kVacuumFreelistRatio;
  }

  /// 收集「当前 DB 仍引用的、app 拥有的视频副本路径」，供删除回收做护栏 / 封面历史
  /// GC 用作保留集。
  ///
  /// - `covers`：每本视频的 `coverPath`（落在 `<appDocs>/video_covers/`，文件名由
  ///   bookUid 1:1 派生，引用集对封面完整）。
  /// - `subtitles`：每本视频的 `subtitleSource`（手动导入/Jimaku 下载的外挂字幕落在
  ///   `<appDocs>/video_subtitles/`；sidecar/内嵌源也会被收进来，但它们不在该目录里，
  ///   无害）。**注意**：播放列表只在该列存最后选中那集的字幕路径，其余各集副本不在
  ///   DB，故字幕引用集**不完整**——只可用作删除护栏（命中则保留），不可拿去全库 sweep
  ///   删字幕，否则会误删别集活副本（见 [VideoStorage] 类注释 / BUG-276）。
  ///
  /// [excludeBookUid] 非 null 时跳过该 book 自己的引用（删除时取「全库其余 book」的
  /// 引用集，避免被删 book 自己的路径反而把自己的资产护住不删）。
  Future<({Set<String> covers, Set<String> subtitles})>
  collectReferencedAssetPaths({String? excludeBookUid}) async {
    final List<VideoBookRow> all = await listAll();
    return referencedAssetPathsOf(<VideoBookRow>[
      for (final VideoBookRow row in all)
        if (excludeBookUid == null || row.bookUid != excludeBookUid) row,
    ]);
  }

  /// [collectReferencedAssetPaths] 的纯函数内核：从一份已读好的行列表派生引用集
  /// （批量删除回收时幸存行只读一次、多处复用，BUG-2754）。
  static ({Set<String> covers, Set<String> subtitles}) referencedAssetPathsOf(
    Iterable<VideoBookRow> rows,
  ) {
    final Set<String> covers = <String>{};
    final Set<String> subtitles = <String>{};
    for (final VideoBookRow row in rows) {
      final String? cover = rootRegistry.readPathNullable(row.coverPath);
      if (cover != null && cover.isNotEmpty) covers.add(cover);
      // 主 + 副两条指针都进护栏：同一份 app 字幕副本可以是 A 的主字幕、同时是
      // 幸存行 B 的副字幕，只收主指针会在删 A 时把 B 的副字幕一起删掉。
      for (final String? sub in <String?>[
        row.subtitleSource,
        row.secondarySubtitleSource,
      ]) {
        if (sub != null && sub.isNotEmpty) subtitles.add(sub);
      }
    }
    return (covers: covers, subtitles: subtitles);
  }

  /// 按 `videoPath` 匹配返回第一条引用该物理文件的视频书行；无则 null。
  ///
  /// 比对前两侧都经 [normalizeVideoPath] 归一（统一分隔符 / 去冗余路径段，与
  /// [externalVideoBookUid] 同款语义），因此 Windows 上 `D:\Foo\bar.mkv` 与
  /// `D:/Foo/bar.mkv`（file_picker 原始路径 vs argv 路径分隔符不一致）视为同一
  /// 文件命中同一行——既覆盖新写入行也覆盖存的是未归一路径的旧库内导入行。
  /// 与 [isDuplicateVideoPath] 同一比对语义（后者即据此实现），是「同一物理
  /// 文件是否已入库」的单一真相源。外部「打开方式」入库前用它复用库内已导入的
  /// 同文件 bookUid，避免派生 `video/ext/<sha1>` 第二身份重复插行（TODO-903）。
  ///
  /// [excludeBookUid] 非 null 时跳过该 book 自己（与其余方法一致）。
  ///
  /// 循环里对多个路径逐个判重的调用方改用 [videoPathIndex]：这里每次调用都整表
  /// 读一遍。
  Future<VideoBookRow?> findByVideoPath(
    String videoPath, {
    String? excludeBookUid,
  }) async {
    if (videoPath.isEmpty) return null;
    final String target = normalizeVideoPath(videoPath);
    final List<VideoBookRow> all = await listAll();
    for (final VideoBookRow row in all) {
      if (excludeBookUid != null && row.bookUid == excludeBookUid) continue;
      if (normalizeVideoPath(rootRegistry.readPathOrEmpty(row.videoPath)) ==
          target) {
        return row;
      }
    }
    return null;
  }

  /// 整表读一次，建「归一路径 → 行」的查表，给要对一批路径判重 / 反查的调用方
  /// 用（逐个 [findByVideoPath] 是 N 次整表读 + N×M 次归一）。口径与
  /// [findByVideoPath] 相同：两侧都归一、同一路径多行时取表序第一条。
  ///
  /// 是调用那一刻的快照：调用方在循环里自己新建了行的，要用
  /// [VideoPathIndex.add] 补进去。
  Future<VideoPathIndex> videoPathIndex() async =>
      VideoPathIndex(await listAll());

  Future<bool> isDuplicateVideoPath(
    String videoPath, {
    String? excludeBookUid,
  }) async =>
      (await findByVideoPath(videoPath, excludeBookUid: excludeBookUid)) !=
      null;

  /// 落库只收可读对白：`\p` 绘图事件（[AudioCue.isRenderOnly]）是播放期渲染专用，
  /// 写进 cue 表会在字幕列表 / 制卡里冒出空行。
  static List<AudioCuesCompanion> _persistableCues(List<AudioCue> cues) =>
      <AudioCuesCompanion>[
        for (final AudioCue c in cues)
          if (!c.isRenderOnly) AudioCue.toCompanion(c),
      ];

  Future<void> saveCues({
    required String bookUid,
    required List<AudioCue> cues,
  }) => _db.replaceCuesForBook(bookUid, _persistableCues(cues));

  Future<List<AudioCue>> loadCues(String bookUid) async {
    final List<AudioCueRow> rows = await _db.getCuesForBook(bookUid);
    return rows.map(AudioCue.fromRow).toList();
  }

  /// 原子地写入「选中字幕源 + 解析出的 cue」（BUG-081，单视频用）。两步合进一个
  /// 事务，避免 cue 落库但 source 未更新（或反之）导致下次恢复时显示内容与字幕源
  /// 标签不一致。播放列表不走此路（每集按磁盘动态解析，见 VideoFushiPage）。
  Future<void> saveSubtitleSelection({
    required String bookUid,
    required String? subtitleSource,
    required List<AudioCue> cues,
  }) => _db.transaction(() async {
    await _db.replaceCuesForBook(bookUid, _persistableCues(cues));
    await _db.updateVideoBookSubtitleSource(bookUid, subtitleSource);
  });
}

/// [VideoBookRepository.videoPathIndex] 的结果：归一路径 → 视频行。
class VideoPathIndex {
  VideoPathIndex(Iterable<VideoBookRow> rows) {
    rows.forEach(add);
  }

  final Map<String, VideoBookRow> _byPath = <String, VideoBookRow>{};

  /// 同一归一路径已有行时保留先到的那条（与 [VideoBookRepository.findByVideoPath]
  /// 「表序第一条」一致）。
  void add(VideoBookRow row) => _byPath.putIfAbsent(
    normalizeVideoPath(rootRegistry.readPathOrEmpty(row.videoPath)),
    () => row,
  );

  /// 空路径不匹配任何行。
  VideoBookRow? find(String videoPath) =>
      videoPath.isEmpty ? null : _byPath[normalizeVideoPath(videoPath)];
}

/// 书架列出时看到的「封面指针还在、文件却没了」的行（进程内信号）。
///
/// [VideoBookRepository.listForShelf] 是读路径，不写库：它只把看到的不可用封面报到这里，
/// 入库后增强的封面 handler（`VideoCoverEnrichment`）订阅后在 worker 里对账——确认文件
/// 确实不在、还没有作业的才入列，自动抽帧准入（用户手选 / 刮削来源受保护）在作业里判，
/// 拒绝记成终态 `failed`，不会每次列书架重新入列。
final class VideoShelfCoverSignals {
  VideoShelfCoverSignals._();

  static final StreamController<(FushiDatabase, Set<String>)> _unusable =
      StreamController<(FushiDatabase, Set<String>)>.broadcast();

  static void _report(FushiDatabase db, Set<String> bookUids) {
    if (_unusable.hasListener) _unusable.add((db, bookUids));
  }

  /// [db] 上书架报来的不可用封面（每次一批 `book_uid`）。
  static Stream<Set<String>> unusableCovers(FushiDatabase db) => _unusable
      .stream
      .where(((FushiDatabase, Set<String>) e) => identical(e.$1, db))
      .map(((FushiDatabase, Set<String>) e) => e.$2);
}

/// [VideoStorage.coversDir] 的一次性快照：目录下的文件名集合。
///
/// 给 `_repairMovedCoverPaths` 判断封面存在性用——目录内的封面、以及「目录里
/// 有没有同名文件」都查集合、零系统调用；目录解析失败（测试宿主没有
/// path_provider）时 [take] 返回 null，调用方退回逐个 stat。
class _CoverDirSnapshot {
  const _CoverDirSnapshot(this.dir, this.names);

  final Directory dir;
  final Set<String> names;

  static Future<_CoverDirSnapshot?> take() async {
    final Directory dir;
    try {
      dir = await VideoStorage.coversDir();
    } catch (_) {
      return null;
    }
    final Set<String> names = <String>{};
    try {
      if (dir.existsSync()) {
        // 必须是 listSync，不能是 `await for (… in dir.list())`。
        // 异步目录流的完成事件走真实事件循环，而 widget 测试在 fake-async 里推进
        // 时钟——那个事件永远送不到，`listForShelf()` 的 future 因此永不 resolve，
        // 加载转圈一直排帧，`pumpAndSettle` 必然超时（home_video_page_menu_test
        // 的 5 条用例就是这么红的）。
        // 省掉「每行一次 existsSync」这个收益与同步/异步无关：一次目录列举 vs
        // N 次 stat，listSync 照样是一次。
        for (final FileSystemEntity entity in dir.listSync(
          followLinks: false,
        )) {
          if (entity is File) names.add(p.basename(entity.path));
        }
      }
    } catch (_) {
      return null;
    }
    return _CoverDirSnapshot(dir, names);
  }

  /// [path] 在本目录下时按集合判；否则 null（调用方自己判原路径）。
  bool? contains(String path) {
    if (!p.equals(p.dirname(path), dir.path)) return null;
    return names.contains(p.basename(path));
  }
}
