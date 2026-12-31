import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/foundation.dart'
    show debugPrint, mapEquals, setEquals, visibleForTesting;
import 'package:fushi/src/sync/shared_plugin_store.dart';
import 'package:fushi/src/sync/interconnect_role.dart'
    show kInterconnectClientApplicability, loadSyncApplicabilityInputs;
import 'package:fushi/src/anki/pending_mining/pending_mine_relay.dart';
import 'package:fushi/src/epub/book_css_repository.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/media/video/stream_video_sync.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show listSidecarSubtitles;
import 'package:fushi/src/dictionary/dictionary_file_health.dart'
    show LocalDictionaryFileStates, localDictionaryFileStates;
import 'package:fushi/src/models/dictionary_repository.dart'
    show DictionaryRepository;
import 'package:fushi/src/models/local_audio_manager.dart';
import 'package:fushi/src/sync/peer_book_tombstone_alias.dart';
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/models/local_audio_library_health.dart';
import 'package:fushi_engine/dictionary/dictionary_edition.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/audiobook_position_layout.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_settled_tombstones.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/video_metadata_pull_ledger.dart';
import 'package:fushi_engine/sync/video_metadata_work_target.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart'
    show
        hasExportableMangaContent,
        importMangaPackageFile,
        isMangaPackage,
        repackageMangaBook;
import 'package:fushi_engine/sync/pdf_sync_package.dart'
    show hasExportablePdfContent, pdfBookFilePath;
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/sync/tag_sync.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/media/video/video_archive_sync.dart'
    show VideoArchiveMarkManifest;
import 'package:fushi_engine/sync/book_finish_mark_sync.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi_engine/sync/deletion_tombstone_bundle.dart';
import 'package:fushi/src/sync/book_change_gate.dart';
import 'package:fushi/src/sync/book_content_recovery.dart';
import 'package:fushi/src/sync/cloud_book_content_names.dart';
import 'package:fushi/src/sync/cloud_dictionaries.dart';
import 'package:fushi/src/sync/deletion_push_ledger.dart';
import 'package:fushi/src/sync/font_sync.dart';
import 'package:fushi/src/sync/host_keyed_scope.dart';
import 'package:fushi/src/sync/online_library_items.dart';
import 'package:fushi_engine/sync/notice_state_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi/src/sync/interconnect_book_progress_sync.dart';
import 'package:fushi/src/sync/progress_only_eligibility.dart';
import 'package:fushi/src/sync/interconnect_manga_chapter_sync.dart';
import 'package:fushi/src/sync/interconnect_playback_position_sync.dart';
import 'package:fushi/src/sync/interconnect_source_share_kinds.dart'
    show sourceSharePluginStores, sourceSharePrefWriter;
import 'package:fushi/src/sync/interconnect_source_share_sync.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:fushi/src/sync/sync_audiobook_pull_tasks.dart';
import 'package:fushi/src/sync/remote_audiobook_fetch.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart'
    show
        RemoteAudiobookRevisionRecord,
        RemoteAudiobookUpdate,
        decideRemoteAudiobookUpdate,
        remoteAudiobookRevisionKeyForBook;
import 'package:fushi/src/sync/remote_audiobook_revision_store.dart'
    show
        LocalAudiobookContent,
        RemoteAudiobookRevisionStore,
        localAudiobookContent,
        localAudiobookContentRevision,
        recordRemoteAudiobookAdopted,
        recordRemoteAudiobookConflict,
        recordRemoteAudiobookPackageDownload,
        recordRemoteAudiobookPush,
        remoteAudiobookRevisionSource;
import 'package:fushi_engine/sync/override_title_lookup.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/peer_delete_operation.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart'
    show kMangaChapterProgressCapability;
import 'package:fushi/src/sync/sync_peer_gap.dart';
import 'package:fushi/src/sync/sync_failure.dart';
import 'package:fushi/src/sync/remote_dictionary_catalog_service.dart'
    show RemoteDictionaryCatalogService;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/sync/aggregate_peer_snapshot_cache.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart'
    show CanonicalJsonManifest;
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_plan.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi/src/sync/sync_round_abort.dart';
import 'package:fushi/src/sync/sync_baseline_scope.dart'
    show SyncRemoteIdentityUnavailableError, progressBaselineStorageFor;
import 'package:fushi/src/sync/sync_remote_listing.dart';
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/sync/sync_module_gate.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi/src/sync/sync_progress.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_resource_locks.dart';
import 'package:fushi/src/sync/sync_state_apply_lock.dart';
import 'package:fushi/src/sync/sync_truncated_package.dart';
import 'package:fushi_engine/sync/sync_reserved_namespaces.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_engine/sync/online_novel_book.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_folder_recovery.dart';
import 'package:fushi/src/sync/video_manifest.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show
        FavoriteSentence,
        FavoriteSentenceRepository,
        loadAudiobookIdentityRowsByWireIdentity,
        ownsSrtbookTombstone;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/storage/app_storage_areas.dart';

// 报告里的「对端缺能力」类型随 SyncRunReport 一起给到消费方。
export 'package:fushi/src/sync/sync_peer_gap.dart';
export 'package:fushi/src/sync/sync_failure.dart';
export 'package:fushi/src/sync/sync_round_abort.dart';

part 'sync_orchestrator/aggregate.part.dart';
part 'sync_orchestrator/manifest_sync.part.dart';
part 'sync_orchestrator/video_metadata.part.dart';
part 'sync_orchestrator/tombstones.part.dart';
part 'sync_orchestrator/books.part.dart';
part 'sync_orchestrator/book_change.part.dart';
part 'sync_orchestrator/book_recovery_cloud.part.dart';
part 'sync_orchestrator/videos.part.dart';
part 'sync_orchestrator/stream_videos.part.dart';
part 'sync_orchestrator/audiobooks.part.dart';
part 'sync_orchestrator/dictionaries.part.dart';
part 'sync_orchestrator/local_audio.part.dart';
part 'sync_orchestrator/settings.part.dart';
part 'sync_orchestrator/peer_gaps.part.dart';
part 'sync_orchestrator/stage_runner.part.dart';

/// Reserved top-level folder (under the backend root) that holds dictionary
/// packages. It lives alongside the per-book folders, so every place that
/// treats root children as *books* must skip it ([isReservedSyncFolderName]).
const String kSyncDictionaryNamespace = '__dictionaries__';

/// Asset file name (inside a book's folder) holding the audiobook package
/// (audio + subtitles + cues + alignment), produced by
/// [SyncAssetPackageService.exportAudioDatabasePackage].
const String kSyncAudiobookAssetName = 'audiobook.fushiaudio';

/// Hibiki 时代写下的同一资产名（W9-4 改名前）。**只读不写**——见
/// [kLegacyCloudDictionarySuffix] 的完整理由。
const String kLegacySyncAudiobookAssetName = 'audiobook.hibikiaudio';

/// Reserved top-level folder holding local-audio source packages (pronunciation
/// DB + config manifest), alongside the dictionary namespace and per-book
/// folders. Must be filtered from any listing that treats root children as
/// books ([isReservedSyncFolderName]).
const String kSyncLocalAudioNamespace = '__local_audio__';

const String _localAudioAssetSuffix = '.fushiaudiolib';

/// Hibiki 时代写下的同一后缀（W9-4 改名前）。**只读不写**——理由同
/// [kLegacyCloudDictionarySuffix]。
const String _legacyLocalAudioAssetSuffix = '.hibikiaudiolib';

/// 该资产名是否是（新或旧）本地音源包。
bool _isLocalAudioAsset(String name) =>
    name.endsWith(_localAudioAssetSuffix) ||
    name.endsWith(_legacyLocalAudioAssetSuffix);

/// 音频库显示名在云端的资产基名。显示名里的分隔符转义成字面文本（与书的云端文件夹名同一套
/// [sanitizeTtuFilename]）：它在网盘 / FTP 上会被当成子目录。不含分隔符的名字原样，与旧版本
/// 传的资产名一致；真名随包内清单走，不从资产名还原。
String _localAudioAssetBase(String displayName) =>
    displayName.contains('/') || displayName.contains(r'\')
    ? sanitizeTtuFilename(displayName)
    : displayName;

/// 剥掉（新或旧）本地音源包后缀；两种后缀都不匹配时原样返回。
String _stripLocalAudioAssetSuffix(String name) {
  if (name.endsWith(_localAudioAssetSuffix)) {
    return name.substring(0, name.length - _localAudioAssetSuffix.length);
  }
  if (name.endsWith(_legacyLocalAudioAssetSuffix)) {
    return name.substring(0, name.length - _legacyLocalAudioAssetSuffix.length);
  }
  return name;
}

/// 本地音源库包的**身份旁注**后缀（拍板 pr3481）：`<base>~<contentId>` + 本后缀，
/// 空文件，只用文件名承载 `<base>.fushiaudiolib` 的内容身份。
const String _localAudioIdentityMarkerSuffix = '.fushiaudioid';

/// 库包基名 [base]（资产名去掉 `.fushiaudiolib`）的身份旁注资产名。
@visibleForTesting
String localAudioIdentityMarkerName(String base, String contentId) =>
    '$base~$contentId$_localAudioIdentityMarkerSuffix';

/// 解析身份旁注资产名，得到 `(库包基名, contentId)`；不是旁注 / 身份格式不对
/// 返回 null。基名里本身可以有 `~`：按最后一个 `~` 切。
({String base, String contentId})? _parseLocalAudioIdentityMarker(String name) {
  if (!name.endsWith(_localAudioIdentityMarkerSuffix)) return null;
  final String stem = name.substring(
    0,
    name.length - _localAudioIdentityMarkerSuffix.length,
  );
  final int cut = stem.lastIndexOf('~');
  if (cut <= 0) return null;
  final String id = stem.substring(cut + 1);
  if (!isLocalAudioContentId(id)) return null;
  return (base: stem.substring(0, cut), contentId: id);
}

/// 云上一个本地音源库包：资产、基名（去掉库包后缀，= 推送端的显示名或撞名后
/// 另起的名）、身份旁注给出的内容身份（旧版本传的包没有旁注 → null）。
class _CloudLocalAudio {
  const _CloudLocalAudio({
    required this.asset,
    required this.base,
    required this.contentId,
  });

  final AssetEntry asset;
  final String base;
  final String? contentId;
}

/// 清单类种类（合集 / 标签 / 作品图谱 / 在线源条目，`kinds/manifest_kind.dart`）在文件箱上
/// 共住的保留目录：各种类各设备各写各的 `<fileStem>-<deviceId>.json`（合集另有 per-device
/// 布局前的旧单文件 `collections.json`，读到即并入、本端文件落地后删掉）。不得被当成书
/// 列出（[isReservedSyncFolderName]）。
const String kSyncCollectionsNamespace = '__collections__';

/// Reserved top-level folder holding uploaded video files + their directory
/// manifest (`videos.json`) for cloud video asset sync (多端库联合视图 §2.6).
/// Populated only when the "上传视频文件" switch is on. Must be filtered from any
/// listing that treats root children as books ([isReservedSyncFolderName]).
const String kSyncVideosNamespace = '__videos__';

/// The single shared video directory manifest asset inside
/// [kSyncVideosNamespace]（读-合并-写；格式见 RemoteVideoManifest）。
const String kSyncVideosManifestName = 'videos.json';

/// True for reserved folder names that are NOT books and must be filtered from
/// any listing of book folders (compare dialog, remote-book import).
///
/// 保留命名空间的判据只在引擎的 [isReservedSyncNamespaceName] 写一次（互联 host 的文件箱
/// 清理用同一个）；此前这里逐个列名，漏了 `__settings__` 与 `fushi-srs`，云盘上这两个
/// 共享目录被当成只剩元数据的远端书列进对比弹窗、可被「删远端」整个删掉（BUG-5007）。
///
/// An empty / whitespace-only name is also reserved: it is never a real book
/// folder (a book's folder name is a non-empty sanitized title), and treating it
/// as one would import the sync root itself or an orphan collapsed onto the root
/// (BUG-619, TODO-1329).
bool isReservedSyncFolderName(String name) =>
    name.trim().isEmpty || isReservedSyncNamespaceName(name);

/// 云墓碑消费每轮至多 GET 多少条**未被合并清单覆盖**的逐条标记（SDbJAx1Db6）。
///
/// 稳态下逐条标记几乎全被清单按指纹覆盖、一条都不读；这个上限只在「新设备首次同步 /
/// 旧客户端一次写了大批标记」时生效，把一次性的大批读摊到几轮，单轮耗时有上界。超出的
/// 推迟到下轮，本轮按不完整观测处理（不推进消费基线，BUG-1934）。
const int kDeletionTombstoneMarkerReadsPerRound = 200;

/// 云墓碑消费每轮容忍的传输层读失败（抛 / 读回 null）次数，到了就停读剩下的逐条标记。
/// 连接已坏（TLS 握手连环失败）时继续逐条撞只会把整轮拖长，剩下的下轮再读。
const int kDeletionTombstoneReadFailureBudget = 3;

/// 云墓碑一次扫描的结果（`SyncOrchestrator` 云通道）：[remote] = mediaType → itemKey →
/// deletedAt；[complete] = 本轮是否完整读到了全部远端标记（不完整时不许推进消费基线，
/// BUG-1934）；[nextBaseline] = 本轮开始时刻（基线钳制用）。
typedef CloudDeletionTombstoneScan = ({
  DeletionTombstoneEntries remote,
  bool complete,
  int nextBaseline,
});

/// 递归删掉云盘上一本书的文件夹（[folderId] = 书文件夹定位符），再逐出书名→folderId
/// 缓存并写回持久层（BUG-202：陈旧映射会让下次上传打向已删的文件夹）。
///
/// 两个调用点：书架「同时从远端删除」（`CloudRemoteBookClient.deleteRemoteBook`）与
/// 云通道发布「从所有设备删除」墓碑（[SyncOrchestrator] 墓碑扫描）。两处都**先**写
/// 墓碑、**再**调本函数：墓碑没写成就什么都不删；本函数失败时墓碑已在，可重试。
Future<void> deleteCloudBookFolder({
  required SyncBackend backend,
  required FushiDatabase db,
  required String folderId,
}) async {
  await backend.deleteAsset(folderId, isFolder: true);
  backend.evictFolderId(folderId);
  await SyncRepository(
    db,
  ).setFolderCache(syncChannelScopeOf(backend), backend.cachedFolderIds);
}

/// One sync item judged a genuine fork (both sides moved off the common-ancestor
/// baseline) and therefore skipped instead of auto-resolved. Carries everything
/// a later resolution prompt needs, including both versions so [fingerprint] can
/// dedup re-surfacing of the same conflict.
class SyncConflict {
  SyncConflict({
    required this.assetKey,
    required this.dimension,
    required this.title,
    this.localVersion,
    this.remoteVersion,
  });

  final String assetKey;
  final String dimension;
  final String title;
  final int? localVersion;
  final int? remoteVersion;

  /// 去重指纹：资产+维度+两端版本。两端任一版本变化即视为新冲突。
  String get fingerprint => '$assetKey|$dimension|$localVersion|$remoteVersion';
}

/// Tally of what one orchestrated run transferred. `errors` collects per-item
/// failures that were skipped without aborting the whole run. `conflicts`
/// collects items judged a genuine fork and skipped without auto-resolving —
/// they are neither failures nor transfers, so they never feed `booksImported`
/// nor `errors`.
class SyncRunReport {
  /// [onError]：每记下一条 [errors] 就同步回调一次（同步任务面板据此实时显示每项的
  /// 失败，反馈 kM-Gb_Xnu-）。不论错误是经 [noteError] 还是直接 `errors.add` 进来的
  /// 都会回调——观察点在列表本身，漏不掉。回调拿到的是结构化的 [SyncFailure]
  /// （反馈 L60rttoC0U：面板要据此本地化、合并同因，而不是把日志行原样上屏）。
  SyncRunReport({void Function(SyncFailure failure)? onError})
    : errors = _ObservedErrorList(onError);

  /// 与 [errors] 一一对应的结构化形态（同序同长）。
  List<SyncFailure> get failures => (errors as _ObservedErrorList).failures;

  int booksImported = 0;

  /// Existing shelf rows whose missing content was restored on disk.
  int booksRecovered = 0;
  int dictionariesImported = 0;
  int dictionariesExported = 0;

  /// 两边都有、内容不同、又分不出哪边新的词典名（[DictionaryEditionOrder.undecided]）：
  /// 两边都没动。
  final List<String> dictionariesUndecided = <String>[];
  int audiobooksImported = 0;
  int audiobooksExported = 0;
  int localAudioImported = 0;
  int localAudioExported = 0;

  /// 字体同步：本轮下载落地 / 上传的字体文件数（按内容去重后的实传数）。字体落地后
  /// 当场注册（见 [FontSyncLocal]），不经库页刷新，故不计入 [needsLocalLibraryRefresh]。
  int fontsImported = 0;
  int fontsExported = 0;

  /// 本轮推到云 `__videos__/` 命名空间的视频文件数（多端库联合视图 §2.6）。上传语义
  /// （export-only），不产生本地导入，故不计入 [needsLocalLibraryRefresh]——与
  /// [audiobooksExported] / [dictionariesExported] 同律。
  int videosExported = 0;

  /// Book reading positions pulled from the interconnect host into this device's
  /// local `reader_positions` this run (host→local, newer-wins). A progress-only
  /// pull writes no *content*, so it never bumps [booksImported]; yet the shelf's
  /// cached `fushiBooksProvider` still holds the pre-sync progress and must be
  /// invalidated. Otherwise synced book progress lands in the DB but stays
  /// invisible on the shelf until app restart (BUG-686: user saw "book progress
  /// didn't sync" while audiobook resume worked — resume re-reads its pref at
  /// play time, whereas the shelf progress bar is a cached snapshot of
  /// reader_positions).
  int localBookProgressPulled = 0;

  /// 本轮互联进度 / 断点 sweep 里**位置真的挪动了**的条目数，按种类、按方向
  /// （BUG-4302）。`*Received` = host 的位置落到了本机（applyRemote 落地），
  /// `*Sent` = 本机的位置推给了 host（pushLocal）。两端位置相同、只对齐时间戳的
  /// 条目不计——那不是一次「变化」。
  ///
  /// 此前报告只有内容 / 文件传输的计数，进度类改动不进任何计数，于是一轮只同步了
  /// 播放断点 / 阅读进度的手动同步摘要显示「无变化」。[localBookProgressPulled] 是
  /// 书架刷新信号（含只对齐时间戳的情形），不能拿来当摘要计数。
  int bookProgressReceived = 0;
  int bookProgressSent = 0;
  int videoPositionsReceived = 0;
  int videoPositionsSent = 0;
  int audiobookPositionsReceived = 0;
  int audiobookPositionsSent = 0;

  /// 记一次播放断点落到本机（[received] = true）或推给 host（false）。
  void notePlaybackPositionMoved(
    PlaybackPositionKind kind, {
    required bool received,
  }) {
    switch (kind) {
      case PlaybackPositionKind.video:
        if (received) {
          videoPositionsReceived++;
        } else {
          videoPositionsSent++;
        }
      case PlaybackPositionKind.audiobook:
        if (received) {
          audiobookPositionsReceived++;
        } else {
          audiobookPositionsSent++;
        }
    }
  }

  /// Per-book metadata/cover files that had spilled directly into the sync root
  /// and were swept back out this run (BUG-619 re-report / TODO-1340). Purely a
  /// cleanup counter — spill removal is neither an import nor a failure, so it
  /// never feeds [needsLocalLibraryRefresh] nor [errors].
  int rootSpillFilesRemoved = 0;

  /// 本轮合集同步在本地应用了变更的合集数（多端库联合视图 §2.3：成员并集/墓碑/
  /// 手动序 LWW 落进本地 DB 的合集条目数）。>0 时书架合集行/详情页需要刷新，
  /// 故计入 [needsLocalLibraryRefresh]。
  int collectionsUpdated = 0;

  /// 本轮互联标签同步在本地改动了标签的宿主数（书 / 漫画 / 字幕书 / 视频 / 合集 /
  /// 游戏，`tag_sync.dart`）。>0 时各库页的标签筛选与卡片标签要刷新，计入
  /// [needsLocalLibraryRefresh]。
  int tagsUpdated = 0;

  /// 本轮互联作品图谱同步在本地改动的连接行数（`media_link_sync.dart`）。详情页
  /// 「同一作品」区块自己监听 `media_links` 表变更刷新，所以不计入
  /// [needsLocalLibraryRefresh]。
  int mediaLinksUpdated = 0;

  /// 本轮在线源条目同步在本机新建 / 改动的条目数（`online_library_items.dart`，
  /// 拍板台 mY5VWg1nD-）。新落的漫画 / 小说 / 视频行要库页刷新，计入
  /// [needsLocalLibraryRefresh]。
  int onlineLibraryItemsApplied = 0;

  /// 本轮从对端落到本机的书「读完标记」数（标记或取消标记，BUG-5948，
  /// `book_finish_mark_sync.dart`）。书架的「已读完」角标 / 筛选与首页要刷新，计入
  /// [needsLocalLibraryRefresh]。落地不报给追番（那是对端标记时已报过的事）。
  int bookFinishMarksApplied = 0;

  /// 本轮从对端收下的通知已读 / 清除状态数（反馈 Zb7o3jYFLb，`notice_state_sync.dart`）。
  /// 更新中心与红点自己监听条目表刷新，所以不计入 [needsLocalLibraryRefresh]。
  int noticeStatesApplied = 0;

  /// 本轮收下的视频归档标记数 + 据此改到的条目数（标成已归档或清掉，拍板台
  /// design-video-archive-sync-ask1，`video_archive_sync.dart`）。视频库的「已归档」标记与
  /// 筛选要刷新，计入 [needsLocalLibraryRefresh]。
  int videoArchiveMarksApplied = 0;

  /// 7c：本轮从互联 host 落到本地的视频刮削元数据作品数（`applyRemoteVideoMetadata`）。
  /// >0 时合集详情页 / 视频卡的简介、评分、分集名会变，计入 [needsLocalLibraryRefresh]。
  int videoMetadataUpdated = 0;

  /// 本轮从互联 host 落到本机的流媒体书（「粘贴 URL 导入」/ 网页视频站，拍板台
  /// Z2OhxAjKVv）。视频库多出新行，计入 [needsLocalLibraryRefresh]。
  int streamVideosPulled = 0;

  /// 本轮注册到互联 host 的流媒体书（只推元数据，不传字节；export-only，不计入
  /// [needsLocalLibraryRefresh]）。
  int streamVideosPushed = 0;

  /// Host-owned external-service preferences imported over the authenticated
  /// interconnect channel. These require an AppModel preference-cache refresh
  /// even though no media row was imported.
  int serviceConfigsImported = 0;

  /// 互联「来源共享」本轮在本机新增 / 更新 / 删除的服务器来源与插件条数
  /// （`interconnect_source_share_sync.dart`）。与 [serviceConfigsImported] 同理要刷新偏好缓存。
  int sourcesShared = 0;

  /// 来源共享里签名者变了、没有自动更新、等用户在本机确认的插件名。
  final List<String> sourceShareSignerChanged = <String>[];

  /// 本轮从别的设备采纳、写进本机的可移植设置项数（反馈 AWp-0BtDDv，「同步设置」）。
  /// 与 [serviceConfigsImported] 同理：没有媒体行变化，但 AppModel 的偏好缓存要刷新。
  int settingsImported = 0;

  /// 本轮本机改过、随本机设置快照发给其它设备的设置项数（BUG-4501）。只进手动同步
  /// 摘要，不触发本地刷新。
  int settingsExported = 0;

  /// 本机（落地设备）经跨设备中转新收到、待交给 Anki 的卡数。
  int pendingMinesReceived = 0;

  final List<String> errors;

  /// XVEF3huDTF：本轮各阶段耗时（毫秒，按执行顺序）。慢同步的反馈只附带错误日志，
  /// 看不出时间花在哪一步；[SyncOrchestrator.run] 跑完把它连同最慢的几本书写进
  /// 诊断日志（见 [describeTiming]），下一份反馈就能直接定位。
  final Map<String, int> phaseMs = <String, int>{};

  /// 书阶段的书级变更筛选（wiO0nN8aiG）：null = 本轮没有筛选（互联 / 无设备 id /
  /// 认不出远端），否则是 `snapshot` / `manifest`，manifest 模式触发全扫时带原因。
  String? bookChangeMode;

  /// 本轮真正进了逐本阶段的书数（有筛选时）。
  int booksChecked = 0;

  /// 本轮判定「未变」、没进逐本阶段的书数。
  int booksUnchanged = 0;

  /// 「阅读数据」阶段里每本书的耗时（毫秒），只留最慢的 [_slowBookKeep] 本。
  final List<({String title, int ms})> slowestBooks =
      <({String title, int ms})>[];

  static const int _slowBookKeep = 5;

  /// 记一本书在阅读数据阶段的耗时，只保留最慢的几本。
  void noteBookDuration(String title, int ms) {
    slowestBooks
      ..add((title: title, ms: ms))
      ..sort((a, b) => b.ms.compareTo(a.ms));
    if (slowestBooks.length > _slowBookKeep) {
      slowestBooks.removeRange(_slowBookKeep, slowestBooks.length);
    }
  }

  /// 一行可读的耗时摘要：`total=…ms; phase=…ms, …; slowest books: …=…ms, …`。
  String describeTiming({required int totalMs}) {
    final StringBuffer out = StringBuffer('total=${totalMs}ms; ')
      ..write(
        <String>[
          for (final MapEntry<String, int> e in phaseMs.entries)
            '${e.key}=${e.value}ms',
        ].join(', '),
      );
    final String? mode = bookChangeMode;
    if (mode != null) {
      out.write(
        '; books: $mode checked=$booksChecked unchanged=$booksUnchanged',
      );
    }
    if (slowestBooks.isNotEmpty) {
      out
        ..write('; slowest books: ')
        ..write(
          <String>[
            for (final ({String title, int ms}) b in slowestBooks)
              '${b.title}=${b.ms}ms',
          ].join(', '),
        );
    }
    return out.toString();
  }

  /// 本轮遇到的**鉴权类**失败，带类型（去重后）。BUG-1324。
  ///
  /// [errors] 是扇平成字符串的日志行：异常一旦拼进去，「凭据真的不对」和
  /// 「服务端因别的原因拒绝」就再也分不出来了；而 UI 只数了个
  /// `errors.length` 就变成「N 项失败」，等于把两件事押成同一句废话。
  /// 本列表把类型保留到 UI，与 [errors] **并存**（日志行一字不变）。
  final List<SyncAuthFailure> authFailures = <SyncAuthFailure>[];

  /// 本轮因对端版本过旧 / 不支持而没同步、或降级同步的维度（拍板
  /// other-sync-peer-version-errors），每维度至多一条。与 [authFailures] 同理：
  /// [errors] 里有同一句的日志行，这里把类型留给 UI（手动同步摘要据此提示升级对端）。
  final List<SyncPeerGap> peerGaps = <SyncPeerGap>[];

  /// 记一条「对端缺能力」：本轮该维度已记过就不再记（每轮每维度最多一条），否则
  /// 进 [peerGaps] 并往 [errors] 写一行 [SyncPeerGap.message]。各维度统一走这里，
  /// 不再各写各的提示句。
  void notePeerGap(SyncPeerGapDimension dimension, {required bool outdated}) {
    if (hasPeerGap(dimension)) return;
    final SyncPeerGap gap = SyncPeerGap(
      dimension: dimension,
      outdated: outdated,
    );
    peerGaps.add(gap);
    (errors as _ObservedErrorList).addFailure(SyncFailure.peerGap(gap));
  }

  /// 本轮是否已记过 [dimension] 的「对端缺能力」。
  bool hasPeerGap(SyncPeerGapDimension dimension) =>
      peerGaps.any((SyncPeerGap g) => g.dimension == dimension);

  /// 本轮 host 以「progress-only 记录已满」拒建过记录（`progressOnlyLimitReached`，设计稿
  /// 2026-11-28 progress-only §6.3）。类型留给 UI：手动同步摘要据此提示去 host 清理。
  bool progressOnlyLimitReached = false;

  /// 记一次「host 的 progress-only 记录已满」：每轮只记一条 [errors] 行
  /// （[kSyncProgressOnlyLimitReachedMessage]，任务面板经 `localizedSyncTaskError`
  /// 换成本地化说明）。
  void noteProgressOnlyLimitReached() {
    if (progressOnlyLimitReached) return;
    progressOnlyLimitReached = true;
    (errors as _ObservedErrorList).addFailure(
      const SyncFailure.raw(kSyncProgressOnlyLimitReachedMessage),
    );
  }

  /// 本轮已经按能力位判过的维度——不论判下来记没记、能力表读没读到。同一维度在
  /// 一轮里可能走不通很多次（删除推送逐条墓碑），判定与「能力表读不到」的错误行
  /// 每轮每维度都只该出一次（`_notePeerGapLive`）。
  final Set<SyncPeerGapDimension> _peerGapsJudged = <SyncPeerGapDimension>{};

  /// 本轮对 host `/api/capabilities` 的那一次读取（连同它挂在哪个 backend 上）。各维度、
  /// PDF 推送、本地音频身份判定共用，**每轮至多一次请求**；读取失败也复用同一个失败，
  /// 不再为每个调用点重发。按轮持有、不跨轮：报告就是一轮的生命周期（host 换成老版本
  /// 后下一轮必须重新读到）。
  ({InterconnectSyncBackend backend, Future<HostCapabilities> read})?
  _hostCapabilities;

  final List<SyncConflict> conflicts = <SyncConflict>[];

  /// 本轮消费远端删除标记算出的 deleteLocal 候选（远端已删 ∧ 本地仍在库，且
  /// deletedAt > 本设备删除墓碑消费基线）。orchestrator 无 BuildContext 不直接删，
  /// 塞进本列表经 onReport 回调（`SyncHostAssembly.presentDeletionCandidates`）弹逐条确认框，
  /// 用户勾选后才删本地。与 [conflicts] 同律：既非导入也非失败，不进任何计数。
  final List<DeletionPropagationCandidate> deletionCandidates =
      <DeletionPropagationCandidate>[];

  /// 与候选同批、按通道逐条携带。UI 复核后只提交这些版本。
  final List<DeletionReview> deletionReviews = <DeletionReview>[];

  /// 本轮呈现的删除候选里最大的远端 deletedAt，**按通道分开记**（BUG-1579）。
  ///
  /// 仅供旧调用方和诊断使用，不能认定更早发生、尚未发布的删除也已经复核。
  ///
  /// 为什么是 map 而不是一个 int：手动同步会把两条通道的报告 [mergeFrom] 成一份，
  /// 一个标量在那一刻就把「这个时刻是相对哪个远端的」丢了——推进任一通道的基线都
  /// 会用另一条通道的时刻去压制自己还没复核过的删除。
  final Map<String, int> deletionTombstonesHighWaterMsByScope = <String, int>{};

  /// 记一条通道本轮复核到的删除时刻（取该通道的 max）。
  ///
  /// 调用方**必须**先确认本轮完整读到了该通道的全部远端墓碑：这个值一旦落地就成了
  /// 「此刻之前的删除都已复核」的断言，而没读到的那些标记会被它连坐压制（BUG-1934）。
  void noteDeletionHighWater(SyncChannelScope scope, int deletedAt) {
    final int? prev = deletionTombstonesHighWaterMsByScope[scope.id];
    if (prev == null || deletedAt > prev) {
      deletionTombstonesHighWaterMsByScope[scope.id] = deletedAt;
    }
  }

  /// True when the run imported data into this device's local library caches or
  /// visible shelves. Export-only runs mutate the remote side and do not need a
  /// local refresh.
  bool get needsLocalLibraryRefresh =>
      booksImported > 0 ||
      booksRecovered > 0 ||
      dictionariesImported > 0 ||
      audiobooksImported > 0 ||
      localAudioImported > 0 ||
      localBookProgressPulled > 0 ||
      collectionsUpdated > 0 ||
      tagsUpdated > 0 ||
      videoMetadataUpdated > 0 ||
      streamVideosPulled > 0 ||
      onlineLibraryItemsApplied > 0 ||
      bookFinishMarksApplied > 0 ||
      videoArchiveMarksApplied > 0 ||
      serviceConfigsImported > 0 ||
      sourcesShared > 0 ||
      settingsImported > 0;

  /// 合并另一条通道的报告到本报告（option B 双通道：云备份 + 互联并行各跑一轮后，
  /// 汇总成单一报告返回）。累加所有计数、拼接错误与冲突列表。
  void mergeFrom(SyncRunReport other) {
    booksImported += other.booksImported;
    booksRecovered += other.booksRecovered;
    dictionariesImported += other.dictionariesImported;
    dictionariesExported += other.dictionariesExported;
    for (final String name in other.dictionariesUndecided) {
      if (!dictionariesUndecided.contains(name)) {
        dictionariesUndecided.add(name);
      }
    }
    audiobooksImported += other.audiobooksImported;
    audiobooksExported += other.audiobooksExported;
    localAudioImported += other.localAudioImported;
    localAudioExported += other.localAudioExported;
    fontsImported += other.fontsImported;
    fontsExported += other.fontsExported;
    videosExported += other.videosExported;
    localBookProgressPulled += other.localBookProgressPulled;
    bookProgressReceived += other.bookProgressReceived;
    bookProgressSent += other.bookProgressSent;
    videoPositionsReceived += other.videoPositionsReceived;
    videoPositionsSent += other.videoPositionsSent;
    audiobookPositionsReceived += other.audiobookPositionsReceived;
    audiobookPositionsSent += other.audiobookPositionsSent;
    rootSpillFilesRemoved += other.rootSpillFilesRemoved;
    collectionsUpdated += other.collectionsUpdated;
    tagsUpdated += other.tagsUpdated;
    mediaLinksUpdated += other.mediaLinksUpdated;
    onlineLibraryItemsApplied += other.onlineLibraryItemsApplied;
    bookFinishMarksApplied += other.bookFinishMarksApplied;
    noticeStatesApplied += other.noticeStatesApplied;
    videoArchiveMarksApplied += other.videoArchiveMarksApplied;
    videoMetadataUpdated += other.videoMetadataUpdated;
    streamVideosPulled += other.streamVideosPulled;
    streamVideosPushed += other.streamVideosPushed;
    serviceConfigsImported += other.serviceConfigsImported;
    sourcesShared += other.sourcesShared;
    sourceShareSignerChanged.addAll(other.sourceShareSignerChanged);
    settingsImported += other.settingsImported;
    settingsExported += other.settingsExported;
    // 带结构合并：只拼字符串会把对端那份的维度 / 原因丢掉。
    final _ObservedErrorList mine = errors as _ObservedErrorList;
    other.failures.forEach(mine.addFailure);
    for (final SyncAuthFailure f in other.authFailures) {
      _addAuthFailure(f);
    }
    // 日志行已随 errors 拼过来，这里只补类型（同维度不重复）。
    for (final SyncPeerGap g in other.peerGaps) {
      if (!hasPeerGap(g.dimension)) peerGaps.add(g);
    }
    progressOnlyLimitReached =
        progressOnlyLimitReached || other.progressOnlyLimitReached;
    conflicts.addAll(other.conflicts);
    deletionCandidates.addAll(other.deletionCandidates);
    deletionReviews.addAll(other.deletionReviews);
    // 逐槽位取 max：两条通道的复核时刻各归各的轴，绝不折成一个标量（那会用一条
    // 通道的时刻去推进另一条通道的基线）。
    other.deletionTombstonesHighWaterMsByScope.forEach((
      String scopeId,
      int at,
    ) {
      final int? prev = deletionTombstonesHighWaterMsByScope[scopeId];
      if (prev == null || at > prev) {
        deletionTombstonesHighWaterMsByScope[scopeId] = at;
      }
    });
  }

  /// 记一条维度/条目级失败。
  ///
  /// 字符串照旧进 [errors]（`'$label: $error'` —— 与改动前逐字相同，
  /// 既有日志/断言一行不变）；它若是 [SyncAuthError]，**额外**在
  /// [authFailures] 里留一份带类型的。信息只增不减。
  void noteError(String label, Object error) {
    (errors as _ObservedErrorList).addFailure(SyncFailure.of(label, error));
    if (error is! SyncAuthError) return;
    _addAuthFailure(
      SyncAuthFailure(
        label: label,
        kind: error.kind,
        message: error.message,
        serverReason: error.serverReason,
      ),
    );
  }

  /// 按（kind, message, serverReason）去重：一次 401 会让一轮里几百本书逐本
  /// 失败，用户只需要知道「凭据被拒了」一次。label 不进去重键（它只是
  /// 第一个撞上的现场），否则去重就形同虚设。
  void _addAuthFailure(SyncAuthFailure failure) {
    final bool seen = authFailures.any(
      (SyncAuthFailure f) =>
          f.kind == failure.kind &&
          f.message == failure.message &&
          f.serverReason == failure.serverReason,
    );
    if (!seen) authFailures.add(failure);
  }
}

/// 一次鉴权类同步失败，带着它的真实语义（BUG-1324）。
///
/// 与 [SyncAuthError] 同形，但是一个**值**：它要跨 orchestrator → 报告 → UI
/// 三层活下来，而异常在第一个 catch 里就死了。
class SyncAuthFailure {
  const SyncAuthFailure({
    required this.label,
    required this.kind,
    required this.message,
    this.serverReason,
  });

  /// 出错的维度/条目标签，与 [SyncRunReport.errors] 里那一行同前缀。
  final String label;

  final SyncAuthFailureKind kind;
  final String message;

  /// 服务端给出的拒绝原因原文（只有 403 常带）。
  final String? serverReason;

  /// 服务端按策略拒绝（403），而不是凭据不被接受（401）。
  bool get isForbidden => kind == SyncAuthFailureKind.forbidden;
}

/// 一次资产传输的方向。
///
/// 方向以前是**隐含**的：一个 `sync_*_enabled` 开关开着就双向 union，关着就完全不
/// 传，用户没法表达「现在把本机词典推上去」这种一次性意图。词典 / 本地音频源数据库
/// 改成显式的上传 / 下载动作后，方向成了调用点必须携带的数据，而不是从开关反推出
/// 来的行为。
///
/// [both] 是编排器 [SyncOrchestrator.syncDictionary] 打开时的双向 union。生产侧的
/// 自动 sweep 已不再打开它（两条通道的词典都只剩显式动作，BUG-2762），它留作编排器
/// 自身的能力与测试入口。
enum SyncAssetDirection {
  /// 只把本端独有的资产推给远端。
  upload,

  /// 只把远端独有的资产拉到本端。
  download,

  /// 双向 union（自动同步路径）。
  both;

  /// 本方向是否包含「拉远端独有」。
  bool get pulls => this != SyncAssetDirection.upload;

  /// 本方向是否包含「推本端独有」。
  bool get pushes => this != SyncAssetDirection.download;
}

/// 按 host 的单本词典传输（[SyncOrchestrator.runSingleDictionaryTransfer]）的结局。
enum SingleDictionaryTransferOutcome {
  /// 传完了（推送：host 已导入；下载：本机已导入）。
  transferred,

  /// 目标一侧已有同名词典，什么都没传（下载 = 本机已装；推送 = host 已有）。
  alreadyPresent,

  /// 来源一侧没有这本（下载 = host 清单里没有；推送 = 本机没装）。
  notFound,
}

/// 显式传输的资产类别（[SyncOrchestrator.runAssetTransferOnly]）。
enum SyncAssetKind {
  /// 词典包（含导入的词典资源）。
  dictionary,

  /// 本地音频来源数据库（`.db` + 来源配置）。
  localAudio,

  /// 用户导入的字体文件 + 字体相关配置（字体库目录、各用途的选用顺序与开关）。
  fonts,
}

/// Orchestrates sync across any [SyncRemote].
///
/// Layers the three previously-missing capabilities on top of the existing
/// per-book [SyncManager] (progress / stats / content / audiobook position),
/// which is left unchanged:
///   1. upload local book files when enabled;
///   2. dictionary packages (push/pull in the `__dictionaries__` namespace);
///   3. sync local audiobook packages when enabled (interconnect: bidirectional,
///      see [_syncAudiobooksLive]; cloud backend: upload-only).
///
/// Book content switches are upload-only: remote-only EPUBs stay remote until the
/// user explicitly downloads them from the compare or interconnect UI. Audiobooks
/// over the interconnect live API are bidirectional (TODO-809) but pull only into
/// books the device already owns (no orphan audiobook rows; remote audiobooks for
/// unknown books still wait for manual download). Deletes are never propagated.
/// 词典与本地音频源数据库**不再随自动同步跑**：它们改由设置页的显式「上传 /
/// 下载」动作驱动（[runAssetTransferOnly]），方向由用户在点击时给出，而不是从一个
/// 开关反推。互联通道的词典也一样：原来的「上传词典到互联对端」自动 union 开关已删除
/// （BUG-2762）。
/// [SyncRunReport.errors] 的实现：普通列表，外加「每加一条就回调」，并在旁边留一份
/// 结构化的 [failures]（同序同长）。
class _ObservedErrorList extends ListBase<String> {
  _ObservedErrorList(this._onAdd);

  final void Function(SyncFailure failure)? _onAdd;
  final List<String> _items = <String>[];
  final List<SyncFailure> failures = <SyncFailure>[];

  /// 记一条带结构的失败：日志行进列表，结构进 [failures]，回调拿结构。
  void addFailure(SyncFailure failure) {
    _items.add(failure.message);
    failures.add(failure);
    _onAdd?.call(failure);
  }

  @override
  int get length => _items.length;

  @override
  set length(int value) {
    _items.length = value;
    failures.length = value;
  }

  @override
  String operator [](int index) => _items[index];

  @override
  void operator []=(int index, String value) {
    _items[index] = value;
    failures[index] = SyncFailure.raw(value);
  }

  @override
  void add(String element) => addFailure(SyncFailure.raw(element));

  @override
  void addAll(Iterable<String> iterable) {
    for (final String e in iterable) {
      add(e);
    }
  }
}

/// 编排器各维度 / 条目 catch 块记失败的唯一入口（反馈 L60rttoC0U）。
///
/// [SyncPeerUnreachableError] = 所有候选地址都探不到对端，是**通道级**事实，不是这一个
/// 维度的失败：此前它被各维度的 catch-all 逐个吞成报告行，后面每个维度再各自把全部
/// 候选串行探一遍、各记一条一模一样的失败（任务面板「全量同步 7 项失败」，7 行都是
/// `No reachable Fushi server address`），自动 sweep 也因此绕过了 BUG-5368 「对端离线
/// 不算失败、只推进退避」的通道级判定。这里把它原样抛出本轮，交给通道层统一处理：
/// 自动 sweep 记 peerOffline，手动同步报一条通道级的本地化失败。
///
/// 「哪些错误必须中止整轮」只在 [syncErrorAbortsRound] 判一次（BUG-5614）；各维度的
/// catch 不再各写各的 `on X { rethrow; }`。
///
/// [Error]（断言 / 状态 / 类型错误）不是「这一项同步失败」，是程序写错了：原样抛出，
/// 不进报告——各处的 `catch (e)` 因此不会把 bug 吞成一行「同步错误」。
void _noteDimensionError(SyncRunReport report, String label, Object error) {
  _rethrowIfAbortsRound(error);
  report.noteError(label, error);
}

/// 尽力而为、失败不进报告的 catch（只 `debugPrint` 或置标志位）也先过这一道：
/// 取消 / 凭据失效 / 对端离线照样冲出本轮，不被「尽力而为」吞掉（BUG-5614）。
void _rethrowIfAbortsRound(Object error) {
  // 程序错误不归同步的错误边界管。
  if (error is Error) throw error;
  // 中止类错误全是 [Exception]（判据里三种类型都是），`is` 只为让类型收窄成可抛的。
  if (error is Exception && syncErrorAbortsRound(error)) throw error;
}

/// 远端文件的本机镜像，落在同步缓存区的 [folder] 下（各用途各一个目录）。
AggregatePeerSnapshotCache _syncCacheMirror(String folder) =>
    DirectoryAggregatePeerSnapshotCache(
      () async => Directory(
        p.join(
          AppStorageArea.syncCache.pathUnder(
            (await enginePaths.supportRootDirectory()).path,
          ),
          folder,
        ),
      ),
    );

class SyncOrchestrator {
  SyncOrchestrator({
    required FushiDatabase db,
    required SyncRemote backend,
    Directory? dictionaryResourceRoot,
    Directory? audioDatabaseRoot,
    Directory? tempDir,
    this.deviceId = '',
    required Set<SyncToggle> enabled,
    this.localAudioEntries = const <LocalAudioDbEntry>[],
    this.onLocalAudioImported,
    this.onDictionaryReplaced,
    this.fontSync,
    this.statsSyncMode = StatisticsSyncMode.merge,
    this.onProgress,
    this.onError,
    this.pendingMineRelay,
    this.cancellation = SyncCancellation.never,
    this.audiobookPullTasks,
    this.audiobookPlayback,
    AggregatePeerSnapshotCache? remoteManifestMirror,
  }) : _db = db,
       _manifestMirror = remoteManifestMirror ?? _syncCacheMirror('manifests'),
       _backend = backend,
       _channel = SyncRemoteChannel.of(backend),
       enabled = Set<SyncToggle>.unmodifiable(enabled),
       _dictionaryResourceRootOrNull = dictionaryResourceRoot,
       _audioDatabaseRootOrNull = audioDatabaseRoot,
       _tempDirOrNull = tempDir,
       _scope = syncChannelScopeOf(backend),
       _packages = SyncAssetPackageService(db: db, playback: audiobookPlayback);

  final FushiDatabase _db;
  final SyncRemote _backend;

  /// 本轮编排跑的是哪条通道（BUG-1579 / BUG-1580）。合集因果基线、删除墓碑消费
  /// 基线、整轮冷却戳、聚合快照哈希都是「本端相对**某一个远端**」的账，双通道并存
  /// 时共用一份键就会互相覆盖/互相压制，故一律按槽位分开记。
  final SyncChannelScope _scope;

  /// 这条通道按同步语义分出的形态（互联 host / 文件箱），按通道分叉的地方对它做穷尽
  /// `switch`。
  final SyncRemoteChannel _channel;

  /// 本轮放行的同步项（用户开关）。全量 sweep 的计划按它筛种类（[SyncPlan.sweep]）；
  /// 阶段内部再按具体开关裁剪。显式动作（[runKinds]）不看它。
  final Set<SyncToggle> enabled;

  /// 同步拉取换掉了本机一本旧词典之后立刻调用：换的时候引擎放开了全部映射，这里从库重载
  /// 词典并装回引擎，不等整轮跑完。没换成（回滚）也调。
  final Future<void> Function()? onDictionaryReplaced;

  // 三个本机目录只有用到它们的阶段才需要（词典 / 本地音频 / 大文件的临时落点）。轻量
  // 路径（只同步合集）不传；没传而某个阶段要用，是调用方装配错了，直接报出来。
  final Directory? _dictionaryResourceRootOrNull;
  final Directory? _audioDatabaseRootOrNull;
  final Directory? _tempDirOrNull;

  Directory get _dictionaryResourceRoot =>
      _dictionaryResourceRootOrNull ??
      (throw StateError(
        'this sync run needs dictionaryResourceRoot, which was not provided',
      ));

  Directory get _audioDatabaseRoot =>
      _audioDatabaseRootOrNull ??
      (throw ContractError(
        'this sync run needs audioDatabaseRoot, which was not provided',
      ));

  Directory get _tempDir =>
      _tempDirOrNull ??
      (throw ContractError(
        'this sync run needs tempDir, which was not provided',
      ));
  final SyncAssetPackageService _packages;

  /// 各设备 per-device 清单（删除墓碑合并清单 / 合集清单 / 作品图谱清单 / 云视频
  /// 目录清单）的本地镜像，按资产 id + [AssetEntry.revision] 命中（jHQpTfjrNB）。
  ///
  /// 这些清单每轮都要**全部**折叠一遍（合并语义要求如此，见聚合快照缓存同一段
  /// 论证），但没变的那几份没有理由每轮整份重下：旧实现 N 台设备就是每轮 N 次
  /// GET × 4 类清单，远端一字未变也照下。命中条件是远端报告的内容版本与上次下载
  /// 时一致，此时镜像与远端逐字节同源，折叠结果与重新下载完全相同；后端给不出
  /// 版本标记（revision 为 null）时不缓存，行为与改动前一致。
  final AggregatePeerSnapshotCache _manifestMirror;

  /// 读一份 per-device 清单并按 [parse] 解析：版本没变读镜像，否则下载并更新镜像。
  /// 下载失败 / 读回 null 的语义与 `readJsonAsset` 完全相同（照抛 / 照返 null）；
  /// 形状不符 → [FormatException]（[parseRemoteJson]）。
  ///
  /// 镜像存的是 UTF-8 JSON 字节（[AggregatePeerSnapshotCache] 是字节级的）；清单是
  /// 每台设备一份的小文件，这里仍走 JSON 资产读取，命中时就地解码。镜像解不开
  /// （坏文件）当未命中，照常下载覆盖。
  Future<T?> _readManifestJson<T extends Object>(
    String family,
    AssetEntry entry,
    T Function(Object? json) parse,
  ) async {
    final String channel = '${_scope.id}.$family';
    final String context = '$family manifest ${entry.name}';
    final Uint8List? mirrored = await _manifestMirror.read(channel, entry);
    if (mirrored != null) {
      Object? json;
      try {
        json = jsonDecode(utf8.decode(mirrored));
      } on FormatException {
        json = null; // 坏镜像：下面重新下载并覆盖。
      }
      if (json != null) return parseRemoteJson(context, json, parse);
    }
    Uint8List? fresh;
    final T? value = await _backend.readJsonAsset(entry.id, (Object? json) {
      fresh = utf8.encode(jsonEncode(json));
      return parse(json);
    });
    final Uint8List? bytes = fresh;
    if (bytes != null) await _manifestMirror.write(channel, entry, bytes);
    return value;
  }

  /// 删掉 [family] 下远端已不存在的清单镜像。
  Future<void> _retainManifestMirror(
    String family,
    Iterable<AssetEntry> live,
  ) => _manifestMirror.retainOnly('${_scope.id}.$family', <String>{
    for (final AssetEntry e in live) e.name,
  });

  /// This device's stable id (SyncRepository.getOrCreateDeviceId). Names this
  /// device's own snapshot asset in the cloud `__aggregate__` namespace so two
  /// devices never clobber each other's aggregate snapshot (TODO-1056 phase B).
  /// Defaults to '' for callers that do not sync the aggregate dimension (e.g.
  /// tests of other dimensions); an empty id skips aggregate sync as a no-op.
  final String deviceId;

  bool get syncStats => enabled.contains(SyncToggle.statistics);

  /// 待发制卡的跨设备中转（见 [PendingMineRelay]）。null = 本轮不跑（轻量路径、
  /// 测试构造）。
  final PendingMineRelay? pendingMineRelay;

  /// 本轮的取消信号（「同步与备份 + 互联」模块途中被关掉，`sync_module_gate.dart`）。
  final SyncCancellation cancellation;

  /// sweep 补拉有声书接进 app 级下载任务表的端口（[SyncAudiobookPullTasks]，
  /// B5trcDxSnf）：拉之前跳过已有在跑任务的书、自己登记成任务。null = 不登记
  /// （测试 / 无界面宿主），行为与从前一致。
  final SyncAudiobookPullTasks? audiobookPullTasks;

  /// sweep 拉有声书覆盖本机这份之前问「这本书在不在播放器里」的端口
  /// （[SyncAudiobookPlayback]，BUG-6374）：在播的这一轮不拉，下一轮再拉。null = 没有
  /// 在播的书（测试 / 无界面宿主）。
  final SyncAudiobookPlayback? audiobookPlayback;

  /// 安全检查点：已取消则抛 [SyncCancelledException]。
  ///
  /// 只放在「上一项已完整落地、下一项还没开始」的位置——阶段之间、逐项循环的循环头
  /// （在逐项 try 之外，不会被逐项 catch 吞掉）。中止留下的状态与网络失败在同一处
  /// 抛错同形：锁与临时文件由各自的 finally 收拾，冷却戳 `lastSyncMs` 只在整轮
  /// 跑完才写。整段 try/catch 吞错的阶段经 [_noteDimensionError] /
  /// [_rethrowIfAbortsRound] 放行它（判据 [syncErrorAbortsRound]，BUG-5614），否则
  /// 取消会被记成一条阶段错误、流水线接着往下跑。
  void _checkpoint() => cancellation.throwIfCancelled();

  /// 收藏词 / 收藏句是否参与聚合同步（BUG-2421 起云通道与互联通道均与 [syncStats]
  /// 互相独立，见 [ChannelSyncFlags.syncFavorites]）。
  /// 默认 true：省略该参数的既有调用点行为不变。
  bool get syncFavorites => enabled.contains(SyncToggle.favorites);

  /// 浏览器历史是否参与聚合同步（设备级「同步浏览历史」，两条通道共用，见
  /// `kSyncWebHistoryPrefKey`）。默认 false：历史不跟收藏走，省略该参数即不外流。
  bool get syncWebHistory => enabled.contains(SyncToggle.webHistory);

  /// 可移植偏好设置是否参与本轮同步（设备级「同步设置」，两条通道共用，见
  /// `settings_sync.dart`）。默认 false：省略该参数即不碰设置。
  bool get syncSettings => enabled.contains(SyncToggle.settings);
  bool get syncAudioBookPosition =>
      enabled.contains(SyncToggle.audiobookPosition);

  /// 「上传书籍文件」：EPUB 等非漫画格式的书文件是否上传（漫画看 [syncMangaContent]）。
  bool get syncContent => enabled.contains(SyncToggle.bookFiles);

  /// 「上传漫画文件」：漫画（[BookFormat.manga]）书文件是否上传，与 [syncContent]
  /// 互不牵连（所有者 2026-10-21：书籍和漫画分开）。
  bool get syncMangaContent => enabled.contains(SyncToggle.mangaFiles);
  bool get syncAudioBookFiles => enabled.contains(SyncToggle.audiobookFiles);

  /// 是否把本地视频文件上传到云 `__videos__/` 命名空间（多端库联合视图 §2.6）。默认
  /// false：视频体积大，须用户显式 opt-in。仅云后端生效（互联走 host API，暂不接线）。
  bool get syncVideoFiles => enabled.contains(SyncToggle.videoFiles);

  bool get syncDictionary => enabled.contains(SyncToggle.dictionaries);

  /// 本地音频来源（DB 文件 + 配置）传输所需的数据。orchestrator 不依赖 AppModel：
  /// 导出用的条目列表由 [localAudioEntries] 注入，导入注册经 [onLocalAudioImported]
  /// 回调。这一维度不再随自动同步跑，只由 [runAssetTransferOnly] 的显式上传 / 下载
  /// 驱动。
  final List<LocalAudioDbEntry> localAudioEntries;
  final Future<void> Function(LocalAudioPackageContents)? onLocalAudioImported;

  /// 字体同步读写本机字体库的接口（[SyncAssetKind.fonts]）。null = 本轮不同步字体
  /// （全量 sweep 与测试构造都不带它：字体只走显式的上传 / 下载动作）。
  final FontSyncLocal? fontSync;

  final StatisticsSyncMode statsSyncMode;

  /// Optional progress sink (manual sync only). Null for background auto-sync,
  /// which keeps its old silent behaviour.
  final SyncProgressCallback? onProgress;

  /// 本轮每记下一条失败就回调一次（见 [SyncRunReport.new] 的 onError）。
  final void Function(SyncFailure failure)? onError;

  void _emit(
    SyncPhase phase, {
    required int itemIndex,
    required int itemTotal,
    String? title,
    double? fileFraction,
    int? fileBytes,
    SyncItemKind? itemKind,
  }) {
    final cb = onProgress;
    if (cb == null) return;
    cb(
      SyncProgress(
        phase: phase,
        itemIndex: itemIndex,
        itemTotal: itemTotal,
        title: title,
        itemKind: itemKind,
        fileFraction: fileFraction,
        bytesPerSecond: fileBytes == null
            ? null
            : _rateMeter.sample((phase, itemIndex, title), fileBytes),
      ),
    );
  }

  /// 宣告进入一个没有条目计数（或计数尚未算出）的阶段：`itemTotal == 0` 让 UI 只显示
  /// 阶段名并画不确定进度条。
  ///
  /// 进度行一直显示**最后一次** tick，直到整轮结束（`syncProgress` 不会自己清）。
  /// 一个阶段若不发 tick，界面就停在上一阶段最后一本书上——反馈里「最后一本像卡死」
  /// 的那 10–20 秒，正是有声书阶段之后统计 / 合集 / 墓碑这串收尾步骤在静默跑
  /// （DRXb43v3fA / y3tzvcnrPU）。每个会走网络的阶段开工前都要发这一下。
  void _emitPhaseStart(SyncPhase phase) =>
      _emit(phase, itemIndex: 0, itemTotal: 0);

  /// One meter for the whole run: per-file byte counts fold into its running
  /// total, so the rate carries across files and phases instead of restarting.
  final TransferRateMeter _rateMeter = TransferRateMeter();

  int _tmpCounter = 0;

  File _tmpFile(String suffix) {
    _tmpCounter++;
    return File(p.join(_tempDir.path, 'fushi_sync_$_tmpCounter$suffix'));
  }

  /// 互联 live 拉取用的**稳定**临时文件：同一 ([kind], [name]) 每一轮都落在同一路径。
  ///
  /// Sn4fYseBt4：下载器的断点（`<dest>.part` + `.part.etag` 侧车）挂在目标路径上，
  /// 而 [_tmpFile] 每次给新序号——上一轮断在 90% 的本地音频库，下一轮换了个名字，
  /// 断点永远对不上号，只能从 0 重来。换成按内容身份定名后，下一轮同一项直接带
  /// `If-Range` 续上；host 那份字节变了（ETag 不符）时 host 回 200，下载器丢弃旧
  /// 断点重下，不会拼错。成功后 finally 照旧删掉成品；失败只留 `.part` 供续传。
  @visibleForTesting
  File resumableTmpFile(String kind, String name, String suffix) {
    final String id = sha1
        .convert(utf8.encode('$kind\u0000$name'))
        .toString()
        .substring(0, 24);
    return File(p.join(_tempDir.path, 'fushi_sync_pull_$id$suffix'));
  }

  /// Runs the full sweep. File-content switches are upload-only: remote-only
  /// books/audiobooks stay remote until the user explicitly downloads them.
  /// Existing local books still go through [SyncManager], so progress,
  /// statistics, and audiobook-position conflicts remain visible.
  Future<SyncRunReport> run() async {
    final SyncRunReport report = SyncRunReport(onError: onError);
    final SyncStageRunner runner = SyncStageRunner._(
      this,
      report: report,
      failurePolicy: SyncStageFailurePolicy.recordAndContinue,
      announcePhases: true,
    );
    await runner.execute(
      SyncPlan.sweep(channel: _channel.semantics, enabled: enabled),
    );

    // TODO-1332: 只有整轮 sweep 完整跑完（每个阶段都跑到了自己的结尾、未被异常 / app
    // 退出 / 进程终止打断）才记录同步冷却时间戳。否则 lastSyncMs 保持不变，使下次
    // app-open 自动同步不被冷却窗（[_syncCooldownMs]）压制、整轮重试——即「同步没完成
    // 就丢弃中间态、下次启动再同步」。
    // - 中止整轮的错误（取消、通道级鉴权失败、基础设施阶段失败）直接冲出 [run]，到不了
    //   这里；
    // - 某个阶段没跑完（[SyncStageOutcome.aborted]，错误已记进报告、其余阶段照跑）且它
    //   声明了没跑完要压冷却戳（[_SyncStageSpec.abortBlocksCooldown]）：这一轮同样不算
    //   跑完。条目级失败（partial）不压，判据见 [SyncStageRunner.cooldownBlocked]。
    // 模块途中被关掉的一轮不算跑完：最后一道检查点必须在写冷却戳之前。
    _checkpoint();
    if (!runner.cooldownBlocked) {
      await SyncRepository(
        _db,
      ).setLastSyncMs(_scope, DateTime.now().millisecondsSinceEpoch);
    }

    final int totalMs = runner.elapsedMs;
    if (totalMs >= slowRunDiagnosticThreshold.inMilliseconds) {
      final String channelName = switch (_channel) {
        LiveHostChannel() => 'interconnect',
        FileStoreChannel() => 'cloud',
      };
      engineLog.logDiagnostic(
        'SyncRunReport.timing',
        '$channelName: ${report.describeTiming(totalMs: totalMs)}',
      );
    }
    return report;
  }

  /// 在 [report] 上跑一份**显式选集**：选了就跑，不看开关；阶段顺序与全量 sweep 同出一张
  /// 登记表（[SyncPlan.build]）。这条通道不同步的种类直接跳过。阶段抛出的错误原样抛给
  /// 调用方（[SyncStageFailurePolicy.propagate]）——显式动作的失败就是这次动作的结果。
  ///
  /// **不写** lastSyncMs 冷却戳：那是完整 sweep 的语义（TODO-1332）。
  Future<void> runKinds(
    SyncRunReport report,
    Set<SyncKindId> kinds, {
    SyncAssetDirection direction = SyncAssetDirection.both,
  }) => SyncStageRunner._(
    this,
    report: report,
    failurePolicy: SyncStageFailurePolicy.propagate,
    direction: direction,
  ).execute(SyncPlan.build(channel: _channel.semantics, kinds: kinds));

  /// [_manifestMirror] 的家族名（各占一个镜像通道，互不串）。
  static const String _kTombstoneBundleMirror = 'tombstone_bundles';
  static const String _kVideoManifestMirror = 'videos';
  static const String _kBookManifestMirror = 'book_manifests';

  /// 整轮超过这么久才把分阶段耗时写进诊断日志（快的同步每分钟都可能跑一次，
  /// 不该刷屏；慢到用户会来反馈的那种一定留下记录）。
  static const Duration slowRunDiagnosticThreshold = Duration(seconds: 30);

  /// 互联视频：文件阶段取的 host 清单最多带到进度阶段多久，见
  /// [kHostVideoListReuseMaxAge]。测试改它来走「清单放久了」那一支。
  @visibleForTesting
  Duration hostVideoListReuseMaxAge = kHostVideoListReuseMaxAge;

  /// 只跑合集维度的轻量同步（合集变更防抖触发用，见 sync_auto_trigger 的
  /// `installCollectionsSyncWatcher`）。
  ///
  /// 与 [run] 的合集段完全同路（同一个清单内核，`manifest_sync.part.dart`）；阶段失败
  /// 记进 [SyncRunReport.errors]、其余阶段照跑。**不写** lastSyncMs 冷却戳——那是完整
  /// sweep 的语义（TODO-1332），轻量路径不得压制下一次 app-open 全量同步。
  Future<SyncRunReport> runCollectionsOnly() async {
    final SyncRunReport report = SyncRunReport(onError: onError);
    await SyncStageRunner._(
      this,
      report: report,
      failurePolicy: SyncStageFailurePolicy.recordAndContinue,
    ).execute(
      SyncPlan.build(channel: _channel.semantics, kinds: collectionsOnlyKinds),
    );
    return report;
  }

  /// [runCollectionsOnly] 的选集：合集 + 标签 + 作品图谱 + 书的读完标记 + 通知状态 + 视频的归档标记
  /// （这些改动由同一个观察者触发，见 installCollectionsSyncWatcher）。刮削元数据整库拉取留给完整 sweep
  /// （审查 #4）。
  static const Set<SyncKindId> collectionsOnlyKinds = <SyncKindId>{
    SyncKindId.collections,
    SyncKindId.tags,
    SyncKindId.mediaLinks,
    SyncKindId.bookFinishMarks,
    SyncKindId.noticeStates,
    SyncKindId.videoArchiveMarks,
  };

  /// 只跑**一类资产、一个方向**的轻量传输 —— 设置页「词典 / 本地音频数据库」两行
  /// 的显式上传 / 下载动作走这条路。
  ///
  /// 与 [runCollectionsOnly] 同范式：**不写** lastSyncMs 冷却戳（那是完整 sweep 的
  /// 语义），不碰任何其它维度，内部逐项错误自己进 [SyncRunReport.errors] 不中断。
  ///
  /// 云路径的 `ensureNamespace` 依赖同步根已解析（与 [run] 开头一致），故先
  /// [SyncRemote.findOrCreateRootFolder]；互联 live 路径直打对端端点不需要根，
  /// 也就不为它多跑一次网络往返。
  Future<SyncRunReport> runAssetTransferOnly({
    required SyncAssetKind kind,
    required SyncAssetDirection direction,
  }) async {
    final SyncRunReport report = SyncRunReport(onError: onError);
    await runKinds(report, <SyncKindId>{
      switch (kind) {
        SyncAssetKind.dictionary => SyncKindId.dictionaries,
        SyncAssetKind.localAudio => SyncKindId.localAudio,
        SyncAssetKind.fonts => SyncKindId.fonts,
      },
    }, direction: direction);
    return report;
  }

  /// 字体文件 + 字体配置的显式上传 / 下载（见 [FontSyncService]）。
  ///
  /// 单项失败（某个字体传不动、某个字体超限没传）进 [SyncRunReport.errors]，不拦其余；
  /// 清单读不出来这种整体失败直接抛，由阶段执行器记进报告、把阶段记成没跑完。
  Future<void> syncFonts(
    SyncRunReport report, {
    required SyncAssetDirection direction,
  }) async {
    final FontSyncLocal? local = fontSync;
    if (local == null) throw StateError('font sync not wired');
    final FontSyncService service = FontSyncService(
      store: _backend,
      local: local,
      tempDir: _tempDir,
    );
    if (direction.pushes) {
      _emit(SyncPhase.fonts, itemIndex: 0, itemTotal: 1);
      final FontSyncReport r = await service.upload();
      report.fontsExported += r.filesUploaded;
      _noteFontIssues(report, r);
    }
    if (direction.pulls) {
      _emit(SyncPhase.fonts, itemIndex: 0, itemTotal: 1);
      final FontSyncReport r = await service.download();
      report.fontsImported += r.filesDownloaded;
      _noteFontIssues(report, r);
    }
  }

  void _noteFontIssues(SyncRunReport report, FontSyncReport r) {
    for (final String name in r.skippedOversize) {
      _noteDimensionError(
        report,
        'font "$name"',
        'larger than ${kFontSyncMaxFileBytes ~/ (1024 * 1024)} MB, skipped',
      );
    }
    for (final String line in r.errors) {
      _noteDimensionError(report, 'font', line);
    }
  }

  /// 删除墓碑同步（云后端通道，显式确认式删除传播 Phase C/D）。
  ///
  /// **发布**：把本机未发布墓碑（remotePublishedAt==0）写成远端 `__tombstones__/`
  /// 标记文件（[deletionTombstoneAssetName] / [deletionTombstoneJson]），并
  /// [markSyncDeletionPublished] 防每轮重发。
  ///
  /// **消费**：读命名空间下全部远端标记 → 与本地在库键求交（[computeDeletionPropagation]
  /// 的 deleteLocal 方向）→ 按通道、资产身份和版本跳过已复核项，交 UI 逐条确认。
  /// [SyncRunReport.deletionReviews] 仅在用户提交选择后写入，关窗 / 杀进程都不算。
  ///
  /// 不自动 GC 远端标记：本设备仍持有该资产且 deletedAt <= 基线时，无法区分「保留」与
  /// 「删后重加」，误删标记会破坏其它设备的删除传播——书/视频不自动重导入，标记长存只是
  /// 极小的存储/新设备重弹成本，GC 留待 Phase F。整段 try/catch，错误进 report.errors。
  ///
  /// 仅完整观测时向旧报告暴露标量高水位（BUG-1934）。新报告按实际展示的条目记账，
  /// 未列出的离线删除和本轮没读到的标记都不会被连带抑制。
  Future<void> syncDeletionTombstones(SyncRunReport report) async {
    final CloudDeletionTombstoneScan scan = await _scanCloudDeletionTombstones(
      report,
    );
    await _consumeCloudDeletionTombstones(report, scan);
  }

  /// [syncDeletionTombstones] 的前半：发布本机未发布墓碑、读回远端全部墓碑（合并清单 +
  /// 未覆盖的逐条标记）、写回本机清单。不碰本地库存，也不产删除候选。
  ///
  /// 单独拆出来是为了让云通道在**书阶段之前**就拿到远端墓碑（[run] 里的推送否决，
  /// 反馈 R8duEiqRuy）：书阶段对每本本地书都 `ensureBookFolder`，不先看墓碑就会把
  /// 被「从远端删除」/「从所有设备删除」的书文件夹重新建回云盘。读失败直接抛，由
  /// [SyncStageRunner.execute] 裁决。
  Future<CloudDeletionTombstoneScan> _scanCloudDeletionTombstones(
    SyncRunReport report,
  ) async {
    final String ns = await _backend.ensureNamespace(kSyncTombstonesNamespace);
    final int nextBaseline = DateTime.now().millisecondsSinceEpoch;

    // ── 发布：本机未发布墓碑 → 远端逐条标记（旧客户端只认它）+ 并入本机合并清单 ──
    // 本机全部（逐条发布语义的）墓碑都进自己的清单：清单是读侧的粗粒度对象，对端
    // 一次 GET 就拿到本机的全部删除，不用逐条读本机发布过的标记（SDbJAx1Db6）。
    final List<SyncDeletionTombstoneRow> localRows = await _db
        .getSyncDeletionTombstones();
    final List<SyncDeletionTombstoneRow> ownRows = <SyncDeletionTombstoneRow>[];
    // 云盘书文件夹清单，有书文件夹要处置时才列一次（本轮删掉的随手移出）。
    List<SyncFileRef>? cloudBookFolders;
    for (final SyncDeletionTombstoneRow row in localRows) {
      // v128：浏览器历史 / 书签的墓碑只随聚合快照走，不发布逐条标记（一次「清除浏览
      // 数据」可能上千条，且没有逐条确认语义），也不进清单。
      if (SyncTombstoneKind.tryParse(
            row.mediaType,
          )?.propagatesViaAggregateSnapshotOnly ??
          false) {
        continue;
      }
      ownRows.add(row);
      final bool needsPublish = row.remotePublishedAt == 0;
      // 「从所有设备删除」一本书：墓碑写上之后，把云盘上它的书文件夹也删掉（所有者
      // 2026-10-31 拍板，不再只写墓碑留残留；顺序与失败语义同「同时从远端删除」）。
      // 文件夹只按删除时记下的文件夹名找（v142 `cloudFolderName` =
      // sanitizeTtuFilename(当时的书名)）：墓碑键是 bookKey / 对端键 / 别名，不一定
      // 等于文件夹名，拿它去比会静默找不到。没记下文件夹名的（v142 之前的墓碑）不碰
      // 任何文件夹，状态保持未处置、书架继续藏。已发布但文件夹还没处置的（书架直删时
      // 删文件夹失败）也在这里重试。
      final String? folderName = row.cloudFolderName;
      final bool needsFolder =
          row.mediaType == SyncTombstoneKind.book.dbValue &&
          folderName != null &&
          !TombstoneCloudFolderState.fromDb(row.cloudFolderState).resolved;
      if (!needsPublish && !needsFolder) continue;
      if (needsPublish) {
        await _backend.putJsonAsset(
          ns,
          deletionTombstoneAssetName(row.mediaType, row.itemKey),
          deletionTombstoneJson(row.mediaType, row.itemKey, row.deletedAt),
        );
      }
      if (needsFolder) {
        // 删失败就什么都不标：下一轮重写同一条墓碑（幂等）并重试删文件夹；在那之前
        // 书架照旧藏着这份残留（`loadPendingRemoteDeletionKeys`）。
        try {
          final List<SyncFileRef> folders = cloudBookFolders ??=
              List<SyncFileRef>.of(
                await _fileStore.listBooks(
                  await _backend.findOrCreateRootFolder(),
                ),
              );
          final List<SyncFileRef> matches = <SyncFileRef>[
            for (final SyncFileRef f in folders)
              if (f.name == folderName) f,
          ];
          for (final SyncFileRef f in matches) {
            await deleteCloudBookFolder(
              backend: _fileStore,
              db: _db,
              folderId: f.id,
            );
            folders.remove(f);
          }
          // 明确区分「删掉了」与「云盘上本就没有」：后者没删任何东西，但同样说明
          // 此后出现的同名文件夹是新上传的。
          await _db.markSyncDeletionCloudFolderState(
            row.mediaType,
            row.itemKey,
            matches.isEmpty
                ? TombstoneCloudFolderState.absent
                : TombstoneCloudFolderState.deleted,
          );
        } catch (err) {
          _noteDimensionError(
            report,
            'deletion tombstone: cloud book folder "$folderName" '
            'not deleted, retried next sync',
            err,
          );
          continue;
        }
      }
      if (needsPublish) {
        await _db.markSyncDeletionPublished(
          row.mediaType,
          row.itemKey,
          nextBaseline,
        );
      }
    }

    // ── 消费：读合并清单 + 未被清单覆盖的逐条标记 → deleteLocal 候选（过基线守卫）──
    // itemKey → deletedAt（同资产多标记取较新；理论上主键唯一，防御性取 max）。
    final DeletionTombstoneEntries remoteTombstones =
        <String, Map<String, int>>{};
    void addRemote(String mediaType, String itemKey, int deletedAt) {
      final Map<String, int> byKey = remoteTombstones.putIfAbsent(
        mediaType,
        () => <String, int>{},
      );
      final int? prev = byKey[itemKey];
      if (prev == null || deletedAt > prev) byKey[itemKey] = deletedAt;
    }

    // 本轮是否**完整**观测了远端标记集合：列出来了却没读成的每一条（含清单、含因上限
    // 推迟到下轮的逐条标记）都置假。基线的语义是「已复核到此时刻的删除」，只有完整
    // 观测撑得起这句话（BUG-1934，见下方推进点的长注释）。
    bool scanComplete = true;
    // 本轮传输层读失败次数（抛 / 读回 null）。到 [kDeletionTombstoneReadFailureBudget]
    // 就停读剩下的逐条标记：连接已坏时继续逐条撞握手只会把整轮拖到几分钟（SDbJAx1Db6
    // 日志里一轮几十条 HandshakeException），剩下的下轮再读。
    int readFailures = 0;
    final List<AssetEntry> children = await _backend.listChildren(ns);

    // 1) 合并清单：`_bundles/` 下每台设备一个对象。
    AssetEntry? bundlesDir;
    for (final AssetEntry e in children) {
      if (e.isFolder && e.name == kDeletionTombstoneBundlesFolder) {
        bundlesDir = e;
        break;
      }
    }
    final String ownBundleName = deviceId.isEmpty
        ? ''
        : deletionTombstoneBundleNameFor(deviceId);
    DeletionTombstoneBundle? ownPrev;
    // 自己那份清单列出来了却没读成：本轮不重写它（否则会用残缺内容覆盖掉里面记着的
    // 逐条标记指纹，下轮又要全量重读）。
    bool ownBundleWritable = true;
    final List<DeletionTombstoneBundle> bundles = <DeletionTombstoneBundle>[];
    if (bundlesDir != null) {
      final List<AssetEntry> bundleEntries = <AssetEntry>[
        for (final AssetEntry b in await _backend.listChildren(bundlesDir.id))
          if (!b.isFolder) b,
      ];
      await _retainManifestMirror(_kTombstoneBundleMirror, bundleEntries);
      for (final AssetEntry b in bundleEntries) {
        final bool isOwn = b.name == ownBundleName;
        ({DeletionTombstoneBundle? bundle})? read;
        try {
          read = await _readManifestJson(
            _kTombstoneBundleMirror,
            b,
            (Object? json) => (bundle: DeletionTombstoneBundle.tryParse(json)),
          );
          if (read == null) {
            _noteDimensionError(
              report,
              'deletion tombstone bundle "${b.name}" unreadable',
              'empty response',
            );
          }
        } catch (err) {
          read = null;
          _noteDimensionError(
            report,
            'deletion tombstone bundle "${b.name}" unreadable',
            err,
          );
        }
        if (read == null) {
          scanComplete = false;
          readFailures++;
          if (isOwn) ownBundleWritable = false;
          continue;
        }
        final DeletionTombstoneBundle? parsed = read.bundle;
        if (parsed == null) {
          // 永久坏文件（同逐条标记的 malformed 口径：不扣基线）。自己的那份坏了就由
          // 本轮重写覆盖。
          _noteDimensionError(
            report,
            'deletion tombstone bundle "${b.name}" malformed',
            'skipped',
          );
          continue;
        }
        bundles.add(parsed);
        if (isOwn) ownPrev = parsed;
        for (final DeletionTombstoneBundleEntry t in parsed.entries.values) {
          addRemote(t.mediaType, t.itemKey, t.deletedAt);
        }
      }
    }
    final DeletionTombstoneBundle ownNext =
        ownPrev?.copy() ?? DeletionTombstoneBundle();
    for (final SyncDeletionTombstoneRow row in ownRows) {
      ownNext.add(
        row.mediaType,
        row.itemKey,
        row.deletedAt,
        assetName: deletionTombstoneAssetName(row.mediaType, row.itemKey),
      );
    }

    // 2) 逐条标记（旧格式 / 旧客户端写的）：同名 + 同内容指纹已在某份清单里的免读；
    // 其余逐个 GET，每轮至多 [kDeletionTombstoneMarkerReadsPerRound] 条。
    final Map<String, Set<String>> covered = deletionTombstoneBundleCoverage(
      bundles,
    );
    int markerReads = 0;
    int deferred = 0;
    for (final AssetEntry e in children) {
      if (e.isFolder) continue;
      final String? rev = e.revision;
      if (rev != null && (covered[e.name]?.contains(rev) ?? false)) continue;
      if (markerReads >= kDeletionTombstoneMarkerReadsPerRound ||
          readFailures >= kDeletionTombstoneReadFailureBudget) {
        deferred++;
        continue;
      }
      markerReads++;
      ({({String mediaType, String itemKey, int deletedAt})? parsed})? read;
      try {
        read = await _backend.readJsonAsset(
          e.id,
          (Object? json) => (parsed: parseDeletionTombstoneJson(json)),
        );
      } catch (err) {
        scanComplete = false;
        readFailures++;
        _noteDimensionError(
          report,
          'deletion tombstone "${e.name}" unreadable',
          err,
        );
        continue;
      }
      if (read == null) {
        // listChildren 刚列到它、读回来却是空：要么本轮被对端删了（下轮不再列出，
        // 自愈），要么后端把读失败映射成了 null 而不是抛（[SftpSyncBackend
        // .getJsonAsset] 就是这样吞 SyncBackendError 的）。两种都不是「已观测」，
        // 按不完整处理——静默 continue 会让后者变成一次无声的永久压制。
        scanComplete = false;
        readFailures++;
        _noteDimensionError(
          report,
          'deletion tombstone "${e.name}" unreadable',
          'empty response',
        );
        continue;
      }
      final ({String mediaType, String itemKey, int deletedAt})? parsed =
          read.parsed;
      if (parsed == null) {
        // 读到了但内容不合法（截断上传 / 非本协议文件）。这是**永久**状态，重试不会
        // 变好，故不置 scanComplete=false（否则基线被一个坏文件永久钉死，用户每轮
        // 重看同一批确认框）。如实记一条；有指纹就记进清单，同一份坏内容不再每轮重下。
        _noteDimensionError(
          report,
          'deletion tombstone "${e.name}" malformed',
          'skipped',
        );
        if (rev != null) ownNext.malformed[e.name] = rev;
        continue;
      }
      addRemote(parsed.mediaType, parsed.itemKey, parsed.deletedAt);
      if (rev != null) {
        ownNext.add(
          parsed.mediaType,
          parsed.itemKey,
          parsed.deletedAt,
          assetName: e.name,
          revision: rev,
        );
      }
    }
    if (deferred > 0) {
      scanComplete = false;
      report.errors.add(
        'deletion tombstones: $deferred marker(s) deferred to next sync '
        '(per-round read cap $kDeletionTombstoneMarkerReadsPerRound, '
        'read failures $readFailures)',
      );
    }

    // 3) 写回本机清单（内容没变不写）。失败只记错误，不影响本轮消费。
    if (ownBundleName.isNotEmpty &&
        ownBundleWritable &&
        !(ownPrev != null && ownNext.sameContentAs(ownPrev)) &&
        (ownNext.entries.isNotEmpty || ownNext.malformed.isNotEmpty)) {
      try {
        final String dirId =
            bundlesDir?.id ??
            await _backend.ensureFolder(ns, kDeletionTombstoneBundlesFolder);
        await _backend.putJsonAsset(
          dirId,
          ownBundleName,
          ownNext.toJson(deviceId),
        );
      } catch (err) {
        _noteDimensionError(report, 'deletion tombstone bundle write', err);
      }
    }

    return (
      remote: remoteTombstones,
      complete: scanComplete,
      nextBaseline: nextBaseline,
    );
  }

  /// 云通道书阶段要跳过的本地书（bookKey）：云盘墓碑管得着它（删除发生在本机拥有它
  /// 之后，判据与删除确认候选同源，[peerTombstoneVetoesPush]）。删除**之后**才在本机
  /// 重新加入的书不跳过——那是新的加入意图。对端键与本机键不同的书按别名换算
  /// （[aliasPeerBookTombstones]，在副本上做，不改 [remote]）。
  Future<Set<String>> _cloudPushVetoedBookKeys(
    DeletionTombstoneEntries remote,
  ) async {
    if (remote[SyncTombstoneKind.book.dbValue]?.isEmpty ?? true) {
      return const <String>{};
    }
    final DeletionTombstoneEntries tombstones = <String, Map<String, int>>{
      for (final MapEntry<String, Map<String, int>> e in remote.entries)
        e.key: Map<String, int>.of(e.value),
    };
    final List<EpubBookRow> books = await _db.getAllEpubBooks();
    aliasPeerBookTombstones(tombstones, <String, Map<String, int?>>{
      SyncTombstoneKind.book.dbValue: <String, int?>{
        for (final EpubBookRow b in books) b.bookKey: null,
      },
    }, peerToLocalBookKey: await _db.getPeerToLocalBookKeys());
    return <String>{
      for (final EpubBookRow b in books)
        if (peerTombstoneVetoesPush(
          peerTombstones: tombstones,
          mediaTypes: <String>[SyncTombstoneKind.book.dbValue],
          itemKeys: <String>{b.bookKey, sanitizeTtuFilename(b.title)},
          presentSinceAt: b.localAddedAt,
        ))
          b.bookKey,
    };
  }

  /// [syncDeletionTombstones] 的后半：拿 [scan] 与本地在库键求交，产 deleteLocal 候选
  /// （过因果基线守卫），完整观测时登记基线高水位。
  Future<void> _consumeCloudDeletionTombstones(
    SyncRunReport report,
    CloudDeletionTombstoneScan scan,
  ) async {
    final SyncRepository repo = SyncRepository(_db);
    final DeletionTombstoneEntries remoteTombstones = scan.remote;
    final bool scanComplete = scan.complete;
    final int nextBaseline = scan.nextBaseline;
    final DeletionPresentEntries present = await _collectPresentDeletionKeys();
    aliasPeerBookTombstones(
      remoteTombstones,
      present,
      peerToLocalBookKey: await _db.getPeerToLocalBookKeys(),
    );
    // 旧版复核记录仅作迁移下限，新版不再推进这个标量。
    final String reviewDimension = deletionReviewDimension(_scope);
    final Map<String, int> reviewed = await _db.getSyncBaselinesForDimension(
      reviewDimension,
    );
    int baseline = await repo.getDeletionTombstonesBaselineMs(_scope);
    if (baseline > nextBaseline) baseline = nextBaseline; // 时钟回拨钳制。
    bool heldBaseline = false;

    // deleteLocal 方向：远端有标记 ∧ 本地在库 ∧ 该标记管得着本地这条
    // （BUG-2044 的存在起始时刻仲裁在 [computeDeletionPropagation] 内统一做）。
    // localTombstones/remotePresent 传空 ⇒ 只产 deleteLocal，不产 deleteRemote
    // （本设备的删除靠发布标记让对端各自消费）。
    final List<DeletionPropagationCandidate> raw = computeDeletionPropagation(
      localTombstones: const <String, Map<String, int>>{},
      remoteTombstones: remoteTombstones,
      localPresent: present,
      remotePresent: const <String, Map<String, int?>>{},
    );
    for (final DeletionPropagationCandidate c in raw) {
      if (c.direction != DeletionPropagationDirection.deleteLocal) continue;
      final int? at = remoteTombstones[c.mediaType]?[c.itemKey];
      if (at == null || at <= baseline) continue; // 旧闻 / 已处理，不再弹。
      final String asset = deletionReviewAsset(c.mediaType, c.itemKey);
      if ((reviewed[asset] ?? 0) >= at) continue;
      report.deletionReviews.add((
        dimension: reviewDimension,
        asset: asset,
        version: at,
      ));
      report.deletionCandidates.add(c);
      // BUG-1934：读失败的标记必须挡住基线推进。基线是**标量**，UI 复核完这批就把它
      // 推到本轮最大 deletedAt，于是任何 deletedAt 更小、本轮恰好没读出来的标记，下轮
      // 就落进上面那句 `at <= baseline` 的旧闻分支——永久不再弹，用户在对端删掉的东西
      // 在本机静默留存。触发它只要一次 TLS 握手失败（HandshakeException）。候选照常
      // 上报（该弹的还得弹），只是不认领「已复核到此刻」这个断言，下轮读全了再推进。
      // 互联通道无需同样处理：它一次 GET 取回全部墓碑，失败即整体抛出，无部分观测。
      if (scanComplete) {
        report.noteDeletionHighWater(_scope, at);
      } else {
        heldBaseline = true;
      }
    }
    if (heldBaseline) {
      report.errors.add(
        'deletion tombstones scan incomplete; '
        'consumption baseline held until a complete read',
      );
    }
  }

  /// 云视频资产同步（多端库联合视图 §2.6 / 任务12，云后端通道）。
  ///
  /// 仅云后端 + `sync_video_files` 开启时由 [run] 调用。把本地 `VideoBooks` 里的
  /// **本地单文件**视频（流媒体 URL / 多集播放列表跳过——它们没有可上传的单个本地
  /// 字节，见 [_isUploadableLocalVideo]）推到 sync 根 `__videos__/` 命名空间：
  /// - 资产名按 bookUid 安全编码 + 原扩展名（[videoAssetName]）；
  /// - 远端已存在**同尺寸**跳过（upload-only，删除不传播——远端不删本地、本地删除
  ///   也不删远端，与书内容 [_syncBooksContentLive] / 有声书包同律）；
  /// - 封面（若有本地文件）作独立资产一并上传（[videoCoverAssetName]）。
  ///
  /// 同时维护 `__videos__/videos.json` 目录清单（[RemoteVideoManifest]）：读远端清单
  /// → 合本地在库视频条目（本地覆盖同 uid，远端独有 uid 保留——知识的并集）→ 字节
  /// 有变才回写（确定性排序 ⇒ 内容相等即字节相等，避免每轮写放大）。供其它端渲染
  /// 云视频占位卡 + 按 uid 下载（[CloudRemoteVideoClient]）。
  ///
  /// 整段 try/catch，逐项 + 整体错误进 [report.errors] 不中断整体 sweep（与其它维度
  /// 同纪律）。删除不跨端传播；[report.videosExported] 计上传数（跳过不计）。
  Future<void> syncVideoAssets(SyncRunReport report) async {
    final String ns = await _backend.ensureNamespace(kSyncVideosNamespace);

    // 远端既有资产（名 -> 大小），用于「同尺寸跳过」与「封面是否已上传」判定。
    final List<AssetEntry> children = await _backend.listChildren(ns);
    final Map<String, int?> remoteSizeByName = <String, int?>{
      for (final AssetEntry e in children)
        if (!e.isFolder) e.name: e.sizeBytes,
    };

    // 远端既有清单（无则空，首轮优雅退化为「只上传本机视频」）。清单就在刚列出的
    // 命名空间条目里，不再单独 HEAD 一次（jHQpTfjrNB）。
    AssetEntry? manifestAsset;
    for (final AssetEntry e in children) {
      if (!e.isFolder && e.name == kSyncVideosManifestName) {
        manifestAsset = e;
        break;
      }
    }
    await _retainManifestMirror(_kVideoManifestMirror, <AssetEntry>[
      if (manifestAsset != null) manifestAsset,
    ]);
    RemoteVideoManifest remote = RemoteVideoManifest.empty;
    String? remoteCanonical;
    if (manifestAsset != null) {
      final RemoteVideoManifest? read = await _readManifestJson(
        _kVideoManifestMirror,
        manifestAsset,
        RemoteVideoManifest.fromJson,
      );
      if (read == null) {
        // 清单资产存在但读不出（getJsonAsset 返 null = 下载失败/损坏）：本轮**跳过
        // 视频上传 + 清单回写**并 return（finding 3）。若照传：远端 = 空清单 →
        // priorEntry 恒 null → 每个视频每轮都判「远端无同尺寸」全量重传（无幂等判据的
        // 死循环，视频体积大代价惨重）；若回写：空清单覆盖抹掉他端全部条目。无法判幂等
        // 就不传，下轮下载成功即自愈。
        report.errors.add(
          'video manifest present but unreadable; skipping '
          'video upload + manifest writeback this run (retried next run)',
        );
        return;
      }
      remote = read;
      remoteCanonical = remote.canonicalJson();
    }

    // 合并清单起点 = 远端既有条目（按 uid 索引；本地在库的 uid 下面覆盖，远端独有
    // 的 uid 原样保留——upload-only 并集，绝不因本地缺这条而从清单里抹掉它）。
    final Map<String, RemoteVideoManifestEntry> byUid =
        <String, RemoteVideoManifestEntry>{
          for (final RemoteVideoManifestEntry e in remote.videos) e.uid: e,
        };

    // 稳定顺序（uid 升序）遍历本地可上传视频，进度分母 = 可上传视频数。
    final List<VideoBookRow> localVideos = <VideoBookRow>[
      for (final VideoBookRow v in await _db.allVideoBooks())
        if (_isUploadableLocalVideo(v)) v,
    ]..sort((VideoBookRow a, VideoBookRow b) => a.bookUid.compareTo(b.bookUid));
    final int total = localVideos.length;
    int index = 0;
    // 远端已有本体的本地视频的条目（标签时钟在循环后统一并入）。
    final List<RemoteVideoManifestEntry> present = <RemoteVideoManifestEntry>[];

    for (final VideoBookRow v in localVideos) {
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.videos,
        itemIndex: index,
        itemTotal: total,
        title: v.title,
      );
      try {
        // async 判存在：视频常在网络盘上，同步 stat 冷目录时会冻结主 isolate
        // （BUG-3756）。下面按字节上传，只认路径本身装着全部媒体字节的单文件
        // （video_member_file.dart 第 3 种问法）：网络流 / `.strm` / 原盘成员一律
        // 按缺失处理。
        if (!await hasLocalSingleMediaFile(
          rootRegistry.localPathOrEmpty(v.videoPath),
        )) {
          report.errors.add(
            'video "${v.title}": local file missing: '
            '${rootRegistry.tryResolveNullable(v.videoPath)}',
          );
          index++;
          continue;
        }
        final File file = File(rootRegistry.localPathOrEmpty(v.videoPath));
        final int size = await file.length();
        final String assetName = videoAssetName(
          v.bookUid,
          rootRegistry.localPathOrEmpty(v.videoPath),
        );

        // 封面（可选、独立资产）：本地有文件且远端尚无同名资产才上传。
        String? coverAsset;
        final String? coverPath = rootRegistry.tryResolveNullable(v.coverPath);
        if (coverPath != null &&
            coverPath.isNotEmpty &&
            await File(coverPath).exists()) {
          coverAsset = videoCoverAssetName(v.bookUid, coverPath);
          if (!remoteSizeByName.containsKey(coverAsset)) {
            await _backend.putAsset(ns, coverAsset, File(coverPath));
            remoteSizeByName[coverAsset] = await File(coverPath).length();
          }
        }

        // 视频文件：远端已存在同尺寸跳过（upload-only 幂等）。跳过判据**不能**用
        // 远端资产的物理尺寸——`resolveSyncBackend` 无条件包 ObfuscatingSyncBackend，
        // 上传体 = 8 字节 magic + XOR 正文（远端尺寸 = 明文 + 8，永不等于本地明文
        // size），且 Dropbox/FTP 的 listChildren 根本不报 sizeBytes（null）。
        // 改用清单记录的**明文尺寸**（跨后端可靠）：远端按名存在 && 合并清单里该 uid
        // 条目 videoAsset 同名 && 记录的明文尺寸 == 本地明文尺寸 ⇒ 跳过。
        final RemoteVideoManifestEntry? priorEntry = byUid[v.bookUid];
        final bool remoteHasByName = remoteSizeByName.containsKey(assetName);
        final bool manifestSameSize =
            priorEntry != null &&
            priorEntry.videoAsset == assetName &&
            priorEntry.sizeBytes == size;
        if (!(remoteHasByName && manifestSameSize)) {
          await _backend.putAsset(
            ns,
            assetName,
            file,
            onProgress: (double f, [int? b]) => _emit(
              SyncPhase.videos,
              itemIndex: index,
              itemTotal: total,
              title: v.title,
              fileFraction: f,
              fileBytes: b,
            ),
          );
          remoteSizeByName[assetName] = size;
          report.videosExported++;
        }

        // 无论是否跳过上传，都刷新清单条目（保证同尺寸跳过时清单仍有此 uid）。
        // coverAsset 回退保留 byUid 既有值：本地封面文件丢失 ≠ 远端没有封面，绝不
        // 把已发布的 coverAsset 抹成 null。
        present.add(
          RemoteVideoManifestEntry(
            uid: v.bookUid,
            title: v.title,
            videoAsset: assetName,
            sizeBytes: size,
            importedAtMs: v.importedAt ?? 0,
            coverAsset: coverAsset ?? priorEntry?.coverAsset,
          ),
        );
      } catch (e) {
        _noteDimensionError(report, 'video "${v.title}"', e);
      }
      index++;
    }

    // tags 稳健档：清单条目累积「知识的并集」——本地标签 LWW 时钟与既有条目（他端
    // 已发布）取 max 并集，使单一共享清单文件不因后写覆盖丢掉他端标签知识；下载端按
    // max(add) vs max(removed) 逐名解析。删除靠墓碑跨端传播、防复活。
    // 两张表在全部上传结束后各读一次：上传可能持续很久，此刻读到的才是要发布的。读不出
    // = 清单发布不了，是整段失败，直接抛给阶段执行器（不写冷却戳，下一轮就重试）。
    if (present.isNotEmpty) {
      final Map<String, Map<String, int>> addedAt = await _db
          .allVideoTagAddedAtByName();
      final Map<String, Map<String, int>> tombstones = await _db
          .allTagTombstonesByName(MediaKind.video);
      for (final RemoteVideoManifestEntry e in present) {
        final RemoteVideoManifestEntry? prior = byUid[e.uid];
        byUid[e.uid] = RemoteVideoManifestEntry(
          uid: e.uid,
          title: e.title,
          videoAsset: e.videoAsset,
          sizeBytes: e.sizeBytes,
          importedAtMs: e.importedAtMs,
          coverAsset: e.coverAsset,
          tagsAddedAt: _unionMaxIntMap(
            addedAt[e.uid] ?? const <String, int>{},
            prior?.tagsAddedAt ?? const <String, int>{},
          ),
          tagTombstones: _unionMaxIntMap(
            tombstones[e.uid] ?? const <String, int>{},
            prior?.tagTombstones ?? const <String, int>{},
          ),
        );
      }
    }

    // 回写门槛：字节有变才写；远端本无清单且合并结果为空（零视频库）不无中生有
    // 地创建空文件。（清单损坏已在上方 return，走不到这里。）
    final RemoteVideoManifest merged = RemoteVideoManifest(
      videos: byUid.values.toList(),
    );
    final bool nothingToPublish =
        manifestAsset == null && merged.videos.isEmpty;
    if (!nothingToPublish && merged.canonicalJson() != remoteCanonical) {
      await _backend.putJsonAsset(ns, kSyncVideosManifestName, merged.toJson());
    }
  }

  /// Folds the per-book sweep results into [SyncRunReport.conflicts]. Only
  /// [SyncResult.conflict] rows are collected; everything else (imported /
  /// exported / synced / skipped) is left to the existing per-phase tallies
  /// and is NOT counted here. A conflict carries the four fields filled by
  /// [SyncManager] when it detects a genuine three-way fork.
  void _collectConflicts(List<SyncBookResult> results, SyncRunReport report) {
    for (final SyncBookResult result in results) {
      if (result.direction != SyncResult.conflict) continue;
      report.conflicts.add(
        SyncConflict(
          assetKey: result.conflictAssetKey!,
          dimension: result.conflictDimension!,
          title: result.title,
          localVersion: result.conflictLocalVersion,
          remoteVersion: result.conflictRemoteVersion,
        ),
      );
    }
  }

  /// Imports remote-only books for explicit/manual download flows.
  ///
  /// Automatic sync deliberately does not call this method: the
  /// `syncContent` setting is "upload book files", not "pull remote-only
  /// books". Remote folders still need a `.epub` content asset; folders
  /// without one are skipped.
  Future<void> importRemoteBooks(String root, SyncRunReport report) async {
    final List<SyncFileRef> remoteFolders = await _fileStore.listBooks(root);
    final Set<String> localKeys = <String>{
      for (final EpubBookRow b in await _db.getAllEpubBooks())
        sanitizeTtuFilename(b.title),
    };

    // Resolve the remote-only set first so progress has a real denominator.
    final List<SyncFileRef> toImport = <SyncFileRef>[
      for (final SyncFileRef folder in remoteFolders)
        if (!isReservedSyncFolderName(folder.name) &&
            !isReservedSyncFolderName(sanitizeTtuFilename(folder.name)) &&
            !localKeys.contains(sanitizeTtuFilename(folder.name)))
          folder,
    ];
    final int total = toImport.length;

    for (int i = 0; i < total; i++) {
      final SyncFileRef folder = toImport[i];
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.books,
        itemIndex: i,
        itemTotal: total,
        title: folder.name,
      );
      try {
        if (await importRemoteBookFolder(
          db: _db,
          backend: _backend,
          folderId: folder.id,
          tempDir: _tempDir,
          // 下载远端书文件夹时一并补下其有声书包（修复云有声书「只上传拿不回」缺口）。
          audioDatabaseRoot: _audioDatabaseRoot,
          onProgress: (double f, [int? b]) => _emit(
            SyncPhase.books,
            itemIndex: i,
            itemTotal: total,
            title: folder.name,
            fileFraction: f,
            fileBytes: b,
          ),
        )) {
          report.booksImported++;
        }
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (e) {
        _noteDimensionError(report, 'import book "${folder.name}"', e);
      }
    }
  }

  /// 按 host 的单本词典传输（词典管理页「推送到 <服务器>」/「下载到本机」）。
  ///
  /// 与词典同步阶段同一份包代码（[_pullLiveDictionary] / [_pushLiveDictionary]）
  /// 与同一个后端：本编排器必须建在 [InterconnectSyncBackend.scopedToHost] 上，选
  /// 哪台 host 由后端的候选筛选决定，这里不再选路。[direction] 只能是
  /// [SyncAssetDirection.upload] 或 [SyncAssetDirection.download]。
  ///
  /// 先读两边清单：同名且不比来源旧的已在目标一侧 →
  /// [SingleDictionaryTransferOutcome.alreadyPresent]（来源是新版时换掉旧版），来源一侧没有 →
  /// [SingleDictionaryTransferOutcome.notFound]。「本机有」按 [localDictionaryFileStates]
  /// 判：文件丢了、只剩元数据的那本下载时照拉（恢复，保住本机的顺序 / 开关 / 改名），推送时
  /// 当本机没有（反馈 ujt4V8GdT8）。传完后把这台 host 的清单对账进
  /// 服务器词典目录（推送后重新取一次清单），管理页的行随之从「本机」/「服务器」
  /// 翻成「两者」。导入计数写进 [report]，调用方的同步后置钩子据此重载词典与引擎。
  /// 传输失败原样抛出；对账失败只记进 [report]（词典已经传成了）。
  Future<SingleDictionaryTransferOutcome> runSingleDictionaryTransfer({
    required String name,
    required SyncAssetDirection direction,
    required SyncRunReport report,
    void Function()? onImporting,
  }) async {
    assert(
      direction != SyncAssetDirection.both,
      'single dictionary transfer has one direction',
    );
    final InterconnectSyncBackend b = switch (_channel) {
      LiveHostChannel(:final InterconnectSyncBackend host) => host,
      FileStoreChannel() => throw StateError(
        'single dictionary transfer needs an interconnect host',
      ),
    };
    final _LocalDictionaries local = await _localDictionaries();
    List<RemoteDictionaryInfo> remote = await b.listRemoteDictionaries();
    final bool onHost = remote.any((RemoteDictionaryInfo d) => d.name == name);
    final DictionaryEditionOrder? hostOrder = _hostEditionOrder(
      name,
      local,
      remote,
    );
    final SingleDictionaryTransferOutcome outcome;
    if (direction == SyncAssetDirection.download) {
      if (!onHost) {
        outcome = local.has(name)
            ? SingleDictionaryTransferOutcome.alreadyPresent
            : SingleDictionaryTransferOutcome.notFound;
      } else if (local.has(name) && hostOrder != DictionaryEditionOrder.newer) {
        outcome = SingleDictionaryTransferOutcome.alreadyPresent;
      } else {
        // 本机这份接替管理页上那条服务器行的位置与开关：在 [_pullLiveDictionary] 里
        // 做（整轮同步的拉取同一条路径）。
        await _pullLiveDictionary(
          b,
          name,
          itemIndex: 0,
          itemTotal: 1,
          onImporting: onImporting,
        );
        report.dictionariesImported++;
        outcome = SingleDictionaryTransferOutcome.transferred;
      }
    } else {
      if (!local.canPush(name)) {
        outcome = SingleDictionaryTransferOutcome.notFound;
      } else if (onHost &&
          (hostOrder != DictionaryEditionOrder.older ||
              !await _hostTakesDictionaryUpdates(report, b))) {
        outcome = SingleDictionaryTransferOutcome.alreadyPresent;
      } else {
        await _pushLiveDictionary(b, name, itemIndex: 0, itemTotal: 1);
        report.dictionariesExported++;
        outcome = SingleDictionaryTransferOutcome.transferred;
      }
    }
    try {
      if (direction == SyncAssetDirection.upload &&
          outcome == SingleDictionaryTransferOutcome.transferred) {
        remote = await b.listRemoteDictionaries();
      }
      await SyncRepository(_db).updateHostKeyedState(
        await b.connectedHostIdentity(),
        (HostKeyedScope scope) => RemoteDictionaryCatalogService.reconcileHost(
          scope,
          infos: remote,
          now: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    } catch (e) {
      _noteDimensionError(report, 'refresh server dictionary catalog', e);
    }
    return outcome;
  }

  /// Union-syncs dictionaries. 互联（InterconnectSyncBackend）→ 直读对端实时库（无暂存）；
  /// 云后端 → 走现有 __dictionaries__ 暂存路径（不变）。无旧设备故无能力探测。
  Future<void> syncDictionaries(
    SyncRunReport report, {
    required SyncAssetDirection direction,
  }) async {
    await runKinds(report, const <SyncKindId>{
      SyncKindId.dictionaries,
    }, direction: direction);
  }

  /// 本地音频源数据库的通道分派（与 [syncDictionaries] 同形）：互联走 live 端点，
  /// 云后端走 `__local_audio__` 暂存命名空间。
  Future<void> syncLocalAudioSources(
    SyncRunReport report, {
    required SyncAssetDirection direction,
  }) async {
    await runKinds(report, const <SyncKindId>{
      SyncKindId.localAudio,
    }, direction: direction);
  }

  /// Union-syncs local audio source DBs in the `__local_audio__` namespace.
  ///
  /// 身份是库的**内容身份** contentId（拍板 pr3481，见
  /// `local_audio_content_id.dart`），不再是 displayName：同一份库在各端名字不同
  /// （`android.db` / 按子来源起的名 / 推荐包的 Japanese audio）也不再各传一份。
  ///
  /// 云盘只能列文件名，contentId 写在**身份旁注**的文件名里：每个库包
  /// `<base>.fushiaudiolib` 旁边放一个空的 `<base>~<contentId>.fushiaudioid`
  /// （[localAudioIdentityMarkerName]）。列一次目录就拿到全部身份，不必下载 GB
  /// 级的包；旁注各写各的，没有共享清单的读-改-写竞态；旧版本只认库包后缀，
  /// 看不见旁注。没有旁注的库包（旧版本传的）退回按 displayName 认；本端拉下来
  /// 之后知道了它的身份，就替它补上旁注，云盘逐步收敛到全部可按内容认。
  Future<void> syncLocalAudioPackages(
    SyncRunReport report, {
    required SyncAssetDirection direction,
  }) async {
    final String ns = await _backend.ensureNamespace(kSyncLocalAudioNamespace);
    final List<AssetEntry> remote = await _backend.listChildren(ns);

    final Map<String, String> remoteIds = <String, String>{};
    for (final AssetEntry e in remote) {
      if (e.isFolder) continue;
      final ({String base, String contentId})? marker =
          _parseLocalAudioIdentityMarker(e.name);
      if (marker != null) remoteIds[marker.base] = marker.contentId;
    }
    final List<_CloudLocalAudio> remoteLibs = <_CloudLocalAudio>[
      for (final AssetEntry e in remote)
        if (!e.isFolder && _isLocalAudioAsset(e.name))
          _CloudLocalAudio(
            asset: e,
            base: _stripLocalAudioAssetSuffix(e.name),
            contentId: remoteIds[_stripLocalAudioAssetSuffix(e.name)],
          ),
    ];
    // 「本端有」只认库文件真在本机的条目（同 _syncLocalAudioLive，BUG-3702）：
    // 文件不在本机、或残缺（BUG-6481）的同名引用不能挡住远端那份被拉下来。
    final List<({LocalAudioDbEntry entry, String? contentId})> locals =
        <({LocalAudioDbEntry entry, String? contentId})>[
          for (final LocalAudioDbEntry d in localAudioEntries)
            if (await hasLocalAudioLibrary(d.path))
              (entry: d, contentId: await resolveLocalAudioContentId(d)),
        ];
    bool same(
      ({LocalAudioDbEntry entry, String? contentId}) l,
      _CloudLocalAudio r,
    ) => isSameLocalAudioLibrary(
      nameA: _localAudioAssetBase(l.entry.displayName),
      contentIdA: l.contentId,
      nameB: _localAudioAssetBase(r.base),
      contentIdB: r.contentId,
    );

    // Resolve both sides' work first so progress has a real denominator.
    final List<({LocalAudioDbEntry entry, String? contentId})> toPush =
        <({LocalAudioDbEntry entry, String? contentId})>[
          if (direction.pushes)
            for (final ({LocalAudioDbEntry entry, String? contentId}) l
                in locals)
              if (!remoteLibs.any((_CloudLocalAudio r) => same(l, r))) l,
        ];
    // 云上有、但只有半个的库包（旧版本 SFTP / FTP 传一半断线留下的，BUG-6811）按原名重传。
    final Map<LocalAudioDbEntry, _CloudLocalAudio> toRepair =
        <LocalAudioDbEntry, _CloudLocalAudio>{};
    if (direction.pushes) {
      for (final ({LocalAudioDbEntry entry, String? contentId}) l in locals) {
        for (final _CloudLocalAudio r in remoteLibs) {
          if (!same(l, r)) continue;
          try {
            if (!await isTruncatedRemotePackage(
              _backend,
              assetId: r.asset.id,
              remoteBytes: r.asset.sizeBytes,
              storedBytes: await File(l.entry.path).length(),
            )) {
              continue;
            }
          } catch (e) {
            // 查不了的（没有读权限等）记这一个、按完好算，其余库包照常。
            _noteDimensionError(
              report,
              'verify remote package "${r.asset.name}"',
              e,
            );
            continue;
          }
          toPush.add(l);
          toRepair[l.entry] = r;
          break;
        }
      }
    }
    final List<_CloudLocalAudio> toPull = <_CloudLocalAudio>[
      if (direction.pulls)
        for (final _CloudLocalAudio r in remoteLibs)
          if (!locals.any(
            (({LocalAudioDbEntry entry, String? contentId}) l) => same(l, r),
          ))
            r,
    ];
    final int total = toPush.length + toPull.length;
    int index = 0;
    // 已占用的资产基名：内容不同的库撞了显示名，资产名必须另起，否则覆盖云上
    // 那份别的库。
    final Set<String> takenBases = <String>{
      for (final _CloudLocalAudio r in remoteLibs) r.base,
    };

    // Push local-only.
    for (final ({LocalAudioDbEntry entry, String? contentId}) l in toPush) {
      final LocalAudioDbEntry d = l.entry;
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.localAudio,
        itemIndex: index,
        itemTotal: total,
        title: d.displayName,
      );
      final File dbFile = File(d.path);
      File? tmp;
      try {
        final _CloudLocalAudio? broken = toRepair[d];
        final String base =
            broken?.base ??
            uniqueLocalAudioDisplayName(
              _localAudioAssetBase(d.displayName),
              takenBases,
            );
        takenBases.add(base);
        tmp = _tmpFile(_localAudioAssetSuffix);
        await _packages.exportLocalAudioPackage(
          displayName: d.displayName,
          enabled: d.enabled,
          sources: d.sources,
          dbFile: dbFile,
          outputFile: tmp,
          contentId: l.contentId,
        );
        await _backend.putAsset(
          ns,
          broken?.asset.name ?? '$base$_localAudioAssetSuffix',
          tmp,
          onProgress: (double f, [int? b]) => _emit(
            SyncPhase.localAudio,
            itemIndex: index,
            itemTotal: total,
            title: d.displayName,
            fileFraction: f,
            fileBytes: b,
          ),
        );
        report.localAudioExported++;
        await _writeLocalAudioIdentityMarker(ns, base, l.contentId, report);
      } catch (e) {
        _noteDimensionError(report, 'export local audio "${d.displayName}"', e);
      } finally {
        _safeDelete(tmp);
      }
      index++;
    }

    // Pull remote-only.
    for (final _CloudLocalAudio r in toPull) {
      final AssetEntry e = r.asset;
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.localAudio,
        itemIndex: index,
        itemTotal: total,
        title: e.name,
      );
      File? tmp;
      // Staging .db extracted from the package. AppModel.importSyncedLocalAudioDb
      // *copies* it into the library dir (never moves), so the staging copy
      // (potentially hundreds of MB) must be deleted here — otherwise every
      // pulled library leaks one .db into the OS temp dir.
      File? stagingDb;
      try {
        tmp = _tmpFile(_localAudioAssetSuffix);
        await _backend.getAsset(
          e.id,
          tmp,
          onProgress: (double f, [int? b]) => _emit(
            SyncPhase.localAudio,
            itemIndex: index,
            itemTotal: total,
            title: e.name,
            fileFraction: f,
            fileBytes: b,
          ),
        );
        final LocalAudioPackageContents contents = await _packages
            .importLocalAudioPackage(packageFile: tmp, stagingDir: _tempDir);
        stagingDb = contents.dbFile;
        if (onLocalAudioImported != null) {
          await onLocalAudioImported!(contents);
          report.localAudioImported++;
        }
        // 旧版本传的库包没有旁注：拉下来就知道了它的身份，替它补上。
        if (r.contentId == null) {
          await _writeLocalAudioIdentityMarker(
            ns,
            r.base,
            contents.contentId,
            report,
          );
        }
      } catch (err) {
        _noteDimensionError(report, 'import local audio "${e.name}"', err);
      } finally {
        _safeDelete(tmp);
        _safeDelete(stagingDb);
      }
      index++;
    }
  }

  /// 写库包 [base] 的身份旁注（[localAudioIdentityMarkerName]）。[contentId] 读不出
  /// 时不写（该库包照旧按名认）。旁注写失败只记一条错误：库包本身已经落地，下轮
  /// 这份库按名认、不会重复上传。
  Future<void> _writeLocalAudioIdentityMarker(
    String ns,
    String base,
    String? contentId,
    SyncRunReport report,
  ) async {
    if (!isLocalAudioContentId(contentId)) return;
    try {
      await _backend.putJsonAsset(
        ns,
        localAudioIdentityMarkerName(base, contentId!),
        const <String, Object?>{},
      );
    } catch (e) {
      _noteDimensionError(report, 'write local audio identity "$base"', e);
    }
  }

  /// Uploads the audiobook package (`audiobook.fushiaudio`) inside each
  /// book's folder. A book with a local audiobook absent remotely is pushed;
  /// a remote package for a local book without audiobook is left untouched for
  /// explicit manual download flows.
  ///
  /// 这条通道是 upload-only，所以**工作集只由本地 DB 决定**：本端确有完整有声书
  /// （Audiobooks + SrtBooks 行在、音频文件没断链）的书（DRXb43v3fA / y3tzvcnrPU）。
  /// 此前循环遍历 `getAllEpubBooks()` 全表——漫画与没有有声书的书也在这张表里——
  /// 每本都发一次「有声书 (k/N)」进度、每本都无条件 `ensureBookFolder` +
  /// 两次 `findAsset`（Drive 上每本最多三次网络往返），算出的 `hasLocal` 却只在
  /// 最后决定传不传。于是 1 本有声书显示成「有声书 (k/全部书数)」、逐本走过漫画，
  /// 远端慢时整段像卡死。远端状态只对工作集里的书才需要问。
  ///
  /// [bookFolderNames] 是同轮书阶段对各书文件夹列举所见（jHQpTfjrNB）：里面已经有
  /// 包名（新名或 Hibiki 旧名）的书直接跳过，不再每本每轮 1–2 次 HEAD；没列过 /
  /// 没看见的照旧实时探针确认后再决定上传。列举看见、但只有半个的包按原名重传
  /// （旧版本 SFTP / FTP 传一半断线留下的，BUG-6811）。
  Future<void> syncAudiobookPackages(
    String root,
    SyncRunReport report, {
    BookFolderListingObservations? bookFolderNames,
  }) async {
    // 立刻换掉上一阶段最后一本书的进度行：建工作集要读 DB 与探音频文件。
    _emitPhaseStart(SyncPhase.audiobooks);
    final List<({EpubBookRow book, SrtBookRow srt, AudiobookRow audiobook})>
    work = await _localAudiobookPushSet(report);
    final int total = work.length;
    for (int i = 0; i < total; i++) {
      final EpubBookRow book = work[i].book;
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.audiobooks,
        itemIndex: i,
        itemTotal: total,
        title: book.title,
      );
      try {
        final bool pushed = await withBookFolder(
          _fileStore,
          SyncRepository(_db),
          bookTitle: book.title,
          rootFolderId: root,
          op: (String folderId) => _pushAudiobookPackage(
            work[i],
            folderId: folderId,
            bookFolderNames: bookFolderNames,
            onProgress: (double f, [int? b]) => _emit(
              SyncPhase.audiobooks,
              itemIndex: i,
              itemTotal: total,
              title: book.title,
              fileFraction: f,
              fileBytes: b,
            ),
          ),
        );
        if (pushed) report.audiobooksExported++;
      } catch (e) {
        _noteDimensionError(report, 'audiobook "${book.title}"', e);
      }
    }
  }

  /// 把一本有声书包传进书文件夹 [folderId]；远端已有完整的包时不传、返回 false。
  Future<bool> _pushAudiobookPackage(
    ({EpubBookRow book, SrtBookRow srt, AudiobookRow audiobook}) item, {
    required String folderId,
    required BookFolderListingObservations? bookFolderNames,
    required SyncTransferProgress onProgress,
  }) async {
    // 先认新名，再回落 Hibiki 时代的旧名：漏认旧名会把「云上已有有声书」
    // 判成没有，于是重新上传一份新名资产，同一本书在云上留下两份包。
    final Set<String>? seen = bookFolderNames?.namesOf(folderId);
    String assetName = kSyncAudiobookAssetName;
    if (seen != null &&
        (seen.contains(kSyncAudiobookAssetName) ||
            seen.contains(kLegacySyncAudiobookAssetName))) {
      if (!seen.contains(assetName)) {
        assetName = kLegacySyncAudiobookAssetName;
      }
      if (!await isTruncatedRemotePackage(
        _backend,
        assetId: '$folderId/$assetName',
        remoteBytes: bookFolderNames?.sizeOf(folderId, assetName),
        storedBytes: await _audiobookAudioBytes(item.audiobook),
      )) {
        return false;
      }
    } else {
      final AssetEntry? existing =
          await _backend.findAsset(folderId, kSyncAudiobookAssetName) ??
          await _backend.findAsset(folderId, kLegacySyncAudiobookAssetName);
      if (existing != null) return false;
    }

    final File tmp = _tmpFile('.fushiaudio');
    try {
      await _packages.exportAudioDatabasePackage(
        bookKey: item.book.bookKey,
        srtBookUid: item.srt.uid,
        outputFile: tmp,
      );
      await _backend.putAsset(folderId, assetName, tmp, onProgress: onProgress);
    } finally {
      _safeDelete(tmp);
    }
    bookFolderNames?.noteUploaded(folderId, assetName);
    return true;
  }

  /// [audiobook] 会原样（不压缩）存进有声书包的音频总字节数。
  Future<int> _audiobookAudioBytes(AudiobookRow audiobook) async {
    int total = 0;
    for (final String path in await resolveAudiobookAudioFiles(
      audioPathsJson: audiobook.audioPathsJson,
      audioRoot: rootRegistry.tryResolveNullable(audiobook.audioRoot),
    )) {
      total += await File(path).length();
    }
    return total;
  }

  /// [syncAudiobookPackages] 的工作集：本地书架上确有完整有声书、可以打包上传的书，
  /// 按 `getAllEpubBooks()` 的顺序。纯本地判定，不碰远端。
  ///
  /// - 空 bookKey 的书排除（BUG-619 / TODO-1329：bookKey == 规范化标题，空 key 会让
  ///   `ensureBookFolder` 塌到同步根，把包撒进 fushi-data/）。
  /// - 只看行在不在会把音频已断链的有声书打成零音频包推上云，之后远端「已有」，
  ///   这本书永远不再补传（与互联 BUG-2551 同判据），所以还要探音频文件。
  Future<List<({EpubBookRow book, SrtBookRow srt, AudiobookRow audiobook})>>
  _localAudiobookPushSet(SyncRunReport report) async {
    final Map<String, AudiobookRow> audiobookByKey = <String, AudiobookRow>{
      for (final AudiobookRow ab in await _db.getAllAudiobooks())
        if (ab.bookKey.isNotEmpty) ab.bookKey: ab,
    };
    final List<({EpubBookRow book, SrtBookRow srt, AudiobookRow audiobook})>
    work = <({EpubBookRow book, SrtBookRow srt, AudiobookRow audiobook})>[];
    if (audiobookByKey.isEmpty) return work;
    for (final EpubBookRow book in await _db.getAllEpubBooks()) {
      final AudiobookRow? ab = audiobookByKey[book.bookKey];
      if (ab == null) continue;
      try {
        final SrtBookRow? srt = (await loadAudiobookIdentityRowsByWireIdentity(
          _db,
          book.bookKey,
        ))?.srtBook;
        if (srt == null) continue;
        if (!await audiobookAudioIsIntact(
          audioPathsJson: ab.audioPathsJson,
          audioRoot: rootRegistry.tryResolveNullable(ab.audioRoot),
        )) {
          continue;
        }
        work.add((book: book, srt: srt, audiobook: ab));
      } catch (e) {
        _noteDimensionError(report, 'audiobook "${book.title}"', e);
      }
    }
    return work;
  }

  /// Deletes per-book metadata/cover files that spilled directly into the sync
  /// [root] (BUG-619 re-report / TODO-1340).
  ///
  /// A `progress_1_6_*` / `statistics_1_6_*` / `audioBook_1_6_*` / `cover_1_6.*`
  /// file must ALWAYS live inside its book folder `<root>/<sanitizedTitle>/`;
  /// one sitting as a direct child of the root is orphaned spill from the old
  /// empty-title `ensureBookFolder('')` collapse. TODO-1329 blocked new spills
  /// but never cleaned the residue, and the churning timestamp filenames plus
  /// the single-file `findSyncFileByPrefix` dedup let those copies pile up into
  /// many (`丢很多份`). Delete EVERY matching file, not just one.
  ///
  /// Only non-folder direct children are touched, so book folders and the
  /// reserved `__dictionaries__` / `__local_audio__` / `__aggregate__`
  /// namespaces (all folders) are never removed, and nothing legitimately
  /// writes a bare file into the root. Best-effort: a listing or per-file delete
  /// failure is recorded but never aborts the sweep.
  @visibleForTesting
  Future<void> pruneRootSpill(String root, SyncRunReport report) async {
    final List<AssetEntry> children;
    children = await _backend.listChildren(root);
    for (final AssetEntry e in children) {
      if (e.isFolder || !isTtuPerBookFileName(e.name)) continue;
      try {
        await _backend.deleteAsset(e.id);
        report.rootSpillFilesRemoved++;
      } catch (err) {
        _noteDimensionError(report, 'prune root spill "${e.name}"', err);
      }
    }
  }

  void _safeDelete(File? f) {
    if (f == null) return;
    try {
      if (f.existsSync()) f.deleteSync();
    } catch (_) {
      // Best-effort temp cleanup.
    }
  }
}

/// 下载远端书文件夹 [folderId] 里的书内容资产（`.manga.zip` 或 `.epub`）并导入为
/// 本地书。资产**内容**可以是 EPUB，也可以是漫画书目录整树包（新版名 `.manga.zip`，
/// 旧版同名 `.epub`，见下方内容嗅探分流）。返回 true=导入成功；false=该文件夹没有
/// 内容资产（发送方关了内容同步，跳过）。
/// 传输/导入失败时抛出，交调用方决定如何提示。临时文件用后即删。
Future<bool> importRemoteBookFolder({
  required FushiDatabase db,
  required SyncRemote backend,
  required String folderId,
  required Directory tempDir,
  Directory? audioDatabaseRoot,
  void Function(double fraction)? onProgress,
}) async {
  final List<AssetEntry> children = await backend.listChildren(folderId);
  // 内容资产：漫画包新名 `<title>.manga.zip` 或 `<title>.epub`（EPUB / 旧版漫画包），
  // 判据与写入方共用 [pickRemoteBookContentEntry]。
  final AssetEntry? epub = pickRemoteBookContentEntry<AssetEntry>(
    children.where((AssetEntry e) => !e.isFolder),
    (AssetEntry e) => e.name,
  );
  if (epub == null) return false;

  tempDir.createSync(recursive: true);
  final File tmp = File(
    p.join(
      tempDir.path,
      'fushi_remote_${DateTime.now().microsecondsSinceEpoch}.epub',
    ),
  );
  try {
    await backend.getAsset(
      epub.id,
      tmp,
      onProgress: syncTransferFractionOnly(onProgress),
    );
    // 漫画包可能是新名 `.manga.zip`，也可能是旧版本传的同名 `<title>.epub`，故按
    // **内容**嗅探分流：zip 根含 manga.json = 漫画书目录整树包，走 MangaImporter
    // 的既有两遍式校验落库；否则按 EPUB。与互联通道（host importBookFromFile /
    // 书架 RemoteBookDownloader）逐字同语义。标题用远端资产名去扩展名
    // （= sanitizeTtuFilename(title)，bookKey 由它派生），不用本地临时文件名
    // （带时间戳，会让每次下载漂成一本新书）。
    final String importedBookKey = (await isMangaPackage(tmp))
        ? await importMangaPackageFile(
            db: db,
            file: tmp,
            // `.manga.zip` 是双段后缀，basenameWithoutExtension 只去一层。
            title: remoteBookContentBaseName(epub.name),
          )
        : await EpubImporter.importFromPath(
            db: db,
            filePath: tmp.path,
            fileName: epub.name,
          );
    // TODO-1165：按标签名重建云盘书标签映射（sidecar 由 push 侧写在同文件夹，只增
    // 不删）。复用已列出的 children，不再多发一次 listChildren。
    await _applyRemoteBookFolderTags(db, backend, children, importedBookKey);
    // 云后端有声书 pull：下载远端书文件夹时若带 `audiobook.fushiaudio`（push 侧
    // syncAudiobookPackages 写在同文件夹），且调用方注入了 [audioDatabaseRoot]，一并
    // 补下音频包。修复历史缺口——此前 syncAudiobookPackages 是 upload-only、
    // importRemoteBookFolder 只找 `.epub`，导致云有声书「只上传拿不回」。best-effort：
    // 音频补下失败不影响 EPUB 已成功导入。
    if (audioDatabaseRoot != null) {
      await _pullRemoteFolderAudiobook(
        db: db,
        backend: backend,
        children: children,
        bookKey: importedBookKey,
        audioDatabaseRoot: audioDatabaseRoot,
        tempDir: tempDir,
      );
    }
    // per-book 自定义 CSS：LWW 合并同文件夹 book_css.json，把较新内容写穿 extractDir。
    await _applyRemoteBookFolderCss(db, backend, children, importedBookKey);
    await _applyRemoteMangaReaderOverride(
      db,
      backend,
      children,
      importedBookKey,
    );
    return true;
  } finally {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } catch (_) {
      // best-effort temp cleanup
    }
  }
}

/// 若远端书文件夹 [children] 里存在 `audiobook.fushiaudio`（[kSyncAudiobookAssetName]）
/// 或 Hibiki 时代的 `audiobook.hibikiaudio`（[kLegacySyncAudiobookAssetName]），
/// 下载并用本地刚导入 EPUB 的 [bookKey] 作 `bookKeyOverride` 解包落盘（修复云后端有声书
/// 「只上传拿不回」缺口）。无音频资产是常态（普通书）——静默返回。best-effort：下载/
/// 解包失败仅吞掉（EPUB 已成功导入，不因音频回退整本失败）。
Future<void> _pullRemoteFolderAudiobook({
  required FushiDatabase db,
  required SyncRemote backend,
  required List<AssetEntry> children,
  required String bookKey,
  required Directory audioDatabaseRoot,
  required Directory tempDir,
}) async {
  AssetEntry? audioAsset;
  for (final AssetEntry e in children) {
    if (!e.isFolder &&
        (e.name == kSyncAudiobookAssetName ||
            e.name == kLegacySyncAudiobookAssetName)) {
      audioAsset = e;
      break;
    }
  }
  if (audioAsset == null) return;

  final File tmp = File(
    p.join(
      tempDir.path,
      'fushi_remote_audio_${DateTime.now().microsecondsSinceEpoch}.fushiaudio',
    ),
  );
  try {
    await backend.getAsset(audioAsset.id, tmp);
    await SyncAssetPackageService(db: db).importAudioDatabasePackage(
      packageFile: tmp,
      audioDatabaseRoot: audioDatabaseRoot,
      bookKeyOverride: bookKey,
    );
  } catch (e) {
    _rethrowIfAbortsRound(e);
    // best-effort：音频补下失败不影响 EPUB 已成功导入。
  } finally {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } catch (_) {
      // best-effort temp cleanup
    }
  }
}

/// 读取云盘书文件夹里的标签 sidecar（[kSyncBookTagsAssetName]）并 LWW-element-set 合并进
/// [bookKey] 本地标签（TODO-1165 / tags 稳健档）。[children] 复用 [importRemoteBookFolder]
/// 已列出的目录项。缺 sidecar（旧端未写）安全降级为不动本地。v2 sidecar 带 tagsAddedAt +
/// tagTombstones → 按名 max(add) vs max(removed) 裁决（删除/改名传播、防复活）；v1 旧
/// sidecar 只有 tags 名单 → 合成 addedAt=1，退化为「只增且尊重本地移除墓碑」（向后兼容）。
Future<void> _applyRemoteBookFolderTags(
  FushiDatabase db,
  SyncRemote backend,
  List<AssetEntry> children,
  String bookKey,
) async {
  AssetEntry? sidecar;
  for (final AssetEntry e in children) {
    if (!e.isFolder && e.name == kSyncBookTagsAssetName) {
      sidecar = e;
      break;
    }
  }
  if (sidecar == null) return;
  final ({Map<String, int> addedAt, Map<String, int> tombstones})? parsed =
      await backend.readJsonAsset(sidecar.id, parseTagSidecar);
  if (parsed == null) return;
  if (parsed.addedAt.isEmpty && parsed.tombstones.isEmpty) return;
  await db.mergeRemoteBookTags(
    bookKey,
    remoteAddedAt: parsed.addedAt,
    remoteTombstones: parsed.tombstones,
  );
}

/// 读取云盘书文件夹里的 CSS sidecar（[kSyncBookCssAssetName]）并 LWW 合并进 [bookKey]：
/// 按 relativePath 取 updatedAt 较新，把内容/重置写穿书的 extractDir（磁盘是渲染真相源，
/// DB 只是时间戳载体）。缺 sidecar / 本书无对应 CSS 文件 / 反查不到 extractDir 一律安全跳过。
Future<void> _applyRemoteBookFolderCss(
  FushiDatabase db,
  SyncRemote backend,
  List<AssetEntry> children,
  String bookKey,
) async {
  AssetEntry? sidecar;
  for (final AssetEntry e in children) {
    if (!e.isFolder && e.name == kSyncBookCssAssetName) {
      sidecar = e;
      break;
    }
  }
  if (sidecar == null) return;
  final Map<String, ({String content, bool deleted, int updatedAt})>? remote =
      await backend.readJsonAsset(sidecar.id, parseBookCssSidecar);
  if (remote == null || remote.isEmpty) return;
  // v82：DB 键 = 书 uid（云端文件夹身份仍是 title 派生 bookKey）。书不在库
  // （wire 有 sidecar 但本地没这本书）安全跳过——沿用「反查不到就不落」语义。
  final EpubBookRow? book = await db.getEpubBook(bookKey);
  if (book == null || book.uid.isEmpty) return;
  final List<({String relativePath, String content, bool deleted})> changed =
      await db.mergeRemoteBookCss(book.uid, remote);
  if (changed.isEmpty) return;
  final String extractDir = rootRegistry.localPathOrEmpty(book.extractDir);
  if (extractDir.isEmpty) return;
  final BookCssRepository repo = BookCssRepository(extractDir);
  final Map<String, CssFileEntry> byRel = <String, CssFileEntry>{
    for (final CssFileEntry e in repo.discoverCssFiles()) e.relativePath: e,
  };
  for (final ({String relativePath, String content, bool deleted}) c
      in changed) {
    final CssFileEntry? entry = byRel[c.relativePath];
    if (entry == null) continue; // 本书无此 CSS 文件（版本差异）→ 跳过
    try {
      if (c.deleted) {
        repo.resetFile(entry);
      } else {
        repo.saveCss(entry, c.content);
      }
    } catch (_) {
      // best-effort：单个 CSS 写盘失败不影响其余（磁盘/权限异常）。
    }
  }
}

Future<void> _applyRemoteMangaReaderOverride(
  FushiDatabase db,
  SyncRemote backend,
  List<AssetEntry> children,
  String bookKey,
) async {
  AssetEntry? sidecar;
  for (final AssetEntry e in children) {
    if (!e.isFolder && e.name == kSyncMangaReaderAssetName) {
      sidecar = e;
      break;
    }
  }
  if (sidecar == null) return;
  final ({String overridesJson, int updatedAt, bool deleted})? parsed =
      await backend.readJsonAsset(sidecar.id, parseMangaReaderSidecar);
  if (parsed == null || parsed.updatedAt < 0) return;
  final EpubBookRow? book = await db.getEpubBook(bookKey);
  if (book == null ||
      book.uid.isEmpty ||
      book.format != BookFormat.manga.dbValue) {
    return;
  }
  await db.mergeMangaReaderOverride(
    book.uid,
    overridesJson: parsed.overridesJson,
    updatedAt: parsed.updatedAt,
    deleted: parsed.deleted,
  );
}

///
/// 覆写表对同步层是不透明载荷（键值只由漫画阅读器自己按键校验着读），这里把它定型成
/// 规范化的 JSON 对象文本 `overridesJson`（空值键已剔除）带出形状边界，不带出原始
/// JSON `Map`（fushi_lints `fushi_remote_json_parse`）。
@visibleForTesting
({String overridesJson, int updatedAt, bool deleted}) parseMangaReaderSidecar(
  Object? json,
) {
  if (json is! Map) {
    return (overridesJson: '{}', updatedAt: -1, deleted: false);
  }
  final String overridesJson = canonicalMangaReaderOverridesJson(
    json['overrides'],
  );
  final Object? rawAt = json['updatedAt'];
  final int updatedAt = rawAt is int
      ? rawAt
      : rawAt is num
      ? rawAt.toInt()
      : int.tryParse(rawAt?.toString() ?? '') ?? -1;
  return (
    overridesJson: overridesJson,
    updatedAt: updatedAt,
    deleted: json['deleted'] == true,
  );
}

/// 解析 CSS sidecar JSON 为 LWW 输入：`{files:{relativePath:{content,deleted,updatedAt}}}`。
/// 非 Map / 缺 updatedAt / 坏字段一律安全跳过，绝不抛 FormatException。测试可见。
@visibleForTesting
Map<String, ({String content, bool deleted, int updatedAt})>
parseBookCssSidecar(Object? json) {
  if (json is! Map) {
    return const <String, ({String content, bool deleted, int updatedAt})>{};
  }
  final Object? files = json['files'];
  if (files is! Map) {
    return const <String, ({String content, bool deleted, int updatedAt})>{};
  }
  final Map<String, ({String content, bool deleted, int updatedAt})> out =
      <String, ({String content, bool deleted, int updatedAt})>{};
  files.forEach((Object? k, Object? v) {
    final String rel = k?.toString() ?? '';
    if (rel.isEmpty || v is! Map) return;
    final Object? updatedAt = v['updatedAt'];
    final int? ms = updatedAt is int
        ? updatedAt
        : (updatedAt is num
              ? updatedAt.toInt()
              : int.tryParse(updatedAt?.toString() ?? ''));
    if (ms == null) return;
    out[rel] = (
      content: v['content']?.toString() ?? '',
      deleted: v['deleted'] == true,
      updatedAt: ms,
    );
  });
  return out;
}

/// 解析标签 sidecar JSON 为 LWW 输入（tags 稳健档）。v2 带 `tagsAddedAt` / `tagTombstones`
/// （名→毫秒戳）直接用；否则 v1 只有 `tags` 名单 → 合成 addedAt=1（正数，胜过缺席但输给
/// 任何本地墓碑，保持「只增 + 尊重本地移除」的旧语义）。非 Map / 坏字段一律安全降级为空，
/// 绝不抛 FormatException。测试可见。
@visibleForTesting
({Map<String, int> addedAt, Map<String, int> tombstones}) parseTagSidecar(
  Object? json,
) {
  if (json is! Map) {
    return (addedAt: <String, int>{}, tombstones: <String, int>{});
  }
  final Map<String, int> addedAt = _parseNameIntMap(json['tagsAddedAt']);
  final Map<String, int> tombstones = _parseNameIntMap(json['tagTombstones']);
  if (addedAt.isNotEmpty || tombstones.isNotEmpty) {
    return (addedAt: addedAt, tombstones: tombstones);
  }
  final Map<String, int> v1 = <String, int>{
    for (final String name in _bookTagNamesFromSidecar(json))
      if (name.isNotEmpty) name: 1,
  };
  return (addedAt: v1, tombstones: <String, int>{});
}

/// 从标签 sidecar JSON 解析非空标签名列表（v1 兼容）。非 Map / `tags` 非 List / 缺键
/// 一律返回空列表——向后兼容旧格式，绝不对缺字段抛 FormatException。
List<String> _bookTagNamesFromSidecar(Object? json) {
  if (json is! Map) return const <String>[];
  final Object? raw = json['tags'];
  if (raw is! List) return const <String>[];
  return <String>[
    for (final Object? item in raw)
      if (item != null && item.toString().isNotEmpty) item.toString(),
  ];
}

/// 解析 `{name: ms}` 映射（值容忍 int / num / 数字串）。非 Map / 空名 / 非数值值跳过。
Map<String, int> _parseNameIntMap(Object? raw) {
  if (raw is! Map) return <String, int>{};
  final Map<String, int> out = <String, int>{};
  raw.forEach((Object? k, Object? v) {
    final String name = k?.toString() ?? '';
    if (name.isEmpty) return;
    final int? ms = v is int
        ? v
        : (v is num ? v.toInt() : int.tryParse(v?.toString() ?? ''));
    if (ms != null) out[name] = ms;
  });
  return out;
}

/// 两个 `{name: ms}` 时钟按名取 max 并集（tags 稳健档：视频清单条目累积他端知识）。
Map<String, int> _unionMaxIntMap(Map<String, int> a, Map<String, int> b) {
  final Map<String, int> out = <String, int>{...a};
  for (final MapEntry<String, int> e in b.entries) {
    out[e.key] = out.containsKey(e.key)
        ? (out[e.key]! > e.value ? out[e.key]! : e.value)
        : e.value;
  }
  return out;
}
