import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart' show SrtBookRepository;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show WidgetRef;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/tts_services.dart'
    show TtsServices;
import 'package:fushi/src/media/metadata/book_art_store.dart' show BookArtStore;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_merge.dart'
    show GalgameCustomData;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/video/video_library_delete.dart'
    show VideoLibraryDeleteResult, deleteVideoBooksWithDecision;
import 'package:fushi/src/media/video/video_cover_meta_loader.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart'
    show releaseAutoFrameVideoCover;
import 'package:fushi_engine/media/video/video_book_repository.dart'
    show VideoBookRepository;
import 'package:fushi_engine/sync/deletion_propagation.dart'
    show DeleteDecision, DeleteScope;
import 'package:fushi_engine/sync/interconnect_file_box_prune.dart'
    show InterconnectSyncDataUsage, pruneDeadInterconnectFileBox;
import 'package:fushi_engine/tts/local/gpt_sovits_local_engine.dart'
    show GptSovitsLocalEngine;
import 'package:fushi_engine/tts/local/irodori_local_engine.dart'
    show IrodoriLocalEngine;
import 'package:fushi_engine/tts/local/voicevox_local_engine.dart'
    show VoicevoxLocalEngine;
import 'package:fushi/src/media/video/video_shader_downloader.dart'
    show deleteAnime4kPresetFiles;
import 'package:fushi/src/pages/implementations/tag_filter_sheet.dart'
    show bookTagMapProvider, srtBookTagMapProvider;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/storage_owners.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';
import 'package:fushi/i18n/strings.g.dart';

export 'package:fushi/src/settings/storage_owners.dart';

/// 设置 →「存储」页的取数与删除原语接线：页面（`StorageUsageView`）与控制通道
/// （`ops/settings_flow_ops_storage.dart`）共用同一份。各域既有的删除链（书
/// `ReaderFushiSource.deleteBook`、纯字幕书 `SrtBookRepository.delete`、词典
/// `DictionaryMaintenanceService.deleteDictionary`、主库快照 `deleteDatabaseSnapshotFiles`…）在这里接成
/// 所有者（[owners]，见 `storage_owners.dart`）：扫描器向它们要条目，页面与控制通道
/// 经条目上的所有者删除，不再按条目种类分流（Anime4K 预设也只是着色器类目里的一条
/// 聚合明细，[Anime4kPresetsStorageOwner]）。
class StorageUsageActions {
  const StorageUsageActions({
    required this.booksProvider,
    required this.dictionaryNamesProvider,
    required this.deleteBook,
    required this.deleteSrtBook,
    required this.deleteDictionary,
    required this.deleteDatabaseSnapshots,
    required this.deleteFiles,
    this.dictionaryDisplayNamesProvider,
    this.videosProvider,
    this.deleteVideo,
    this.deleteAnime4kPresets = deleteAnime4kPresetFiles,
    this.pruneInterconnectFileBox = pruneDeadInterconnectFileBox,
    this.measureInterconnectSyncData,
    this.interconnectHostRunning,
    this.subsystemOwners = const <StorageAreaOwner>[],
    this.coverOwners = const <CoverStorageOwner>[],
  });

  /// 真实接线：设置页与控制通道的设置路由从 [SettingsContext] 取。
  factory StorageUsageActions.of(SettingsContext c) =>
      StorageUsageActions.forApp(c.appModel, c.ref);

  /// 真实接线（原 `settings_schema_storage.dart` 里的闭包）。没有设置上下文的
  /// 调用点（`/api/admin/storage/usage`）直接用它，不另拼一份所有者。
  factory StorageUsageActions.forApp(
    AppModel appModel,
    WidgetRef ref,
  ) => StorageUsageActions(
    // 「旧版残留」清理只在互联 host 停着时可用：状态直接读 host 控制器（它就是
    // ChangeNotifier，起停都 notify），不另存一份。
    interconnectHostRunning: ObservedCondition(
      isActive: () => appModel.syncHost.syncServerController.isRunning,
      changes: appModel.syncHost.syncServerController,
    ),
    booksProvider: () => loadStorageBookRefs(appModel.database),
    dictionaryNamesProvider: () async => <String>[
      for (final Dictionary d in appModel.dictRepo.dictionaries) d.name,
    ],
    // 只翻译明细行的 label；真名列表照旧驱动目录扫描与删除路由。
    dictionaryDisplayNamesProvider: () async =>
        appModel.dictRepo.displayNameOverrides,
    deleteBook: (String bookKey) async {
      final DeleteBookResult result = await ReaderFushiSource.instance
          .deleteBook(
            db: appModel.database,
            bookKey: bookKey,
            thumbnailsDirectory: appModel.thumbnailsDirectory,
          );
      if (result.deleted) {
        // 与书架删除路径同款缓存失效（books.part.dart）。invalidate 整个
        // family，不假设学习语言。
        ref.invalidate(fushiBooksProvider);
        ref.invalidate(bookTagMapProvider);
        ref.invalidate(srtBookTagMapProvider);
      }
      return result.deleted ? null : result.failureReason;
    },
    // BUG-1893：standalone 字幕书没有 EpubBooks 行，删除原语是
    // SrtBookRepository.delete（连带持久目录 + cue）。行本来就不在 = 目标状态
    // 已达成，按成功处理。
    deleteSrtBook: (String uid) async {
      await SrtBookRepository(appModel.database).delete(uid);
      ref.invalidate(fushiBooksProvider);
      ref.invalidate(srtBookTagMapProvider);
      return null;
    },
    // BUG-1870：主库快照残留的删除原语在 fushi_core（与扫描侧识别口径同源）。
    videosProvider: () => loadStorageVideoRefs(appModel.database),
    // 视频库自己的删除链（与视频页单删、下载中心「删除（连同文件）」同一条）：
    // 放播放器句柄 → 下载任务标 skip → 删行 + app 副本 → 删文件 → 对账下载任务。
    // 只删本机（不立跨端墓碑）、不动统计——这里是「腾空间」，不是「从库里抹掉」。
    deleteVideo: (String bookUid) async {
      final FushiDatabase db = appModel.database;
      final VideoLibraryDeleteResult result =
          await deleteVideoBooksWithDecision(
            repo: VideoBookRepository(db),
            database: db,
            pipeline: appModel.downloadCenter.videoDownloadPipelineService,
            bookUids: <String>[bookUid],
            decision: const DeleteDecision(
              scope: DeleteScope.keepLocalOnly,
              deleteLocalFiles: true,
            ),
          );
      return storageVideoDeleteFailureReason(result);
    },
    deleteDatabaseSnapshots: () async =>
        deleteDatabaseSnapshotFiles(await AppPaths.supportRootDirectory()),
    subsystemOwners: _subsystemOwnersFor(appModel),
    coverOwners: coverOwnersFor(
      appModel.database,
      thumbnailsDirectory: appModel.thumbnailsDirectory,
      reloadGames: () async {
        await appModel.galgameRepo.load();
      },
    ),
    deleteFiles: deleteStorageDerivedFiles,
    deleteDictionary: (String name) async {
      // DictionaryMaintenanceService.deleteDictionary 内部 catch-all 不上抛，「无异常」不等于成功——
      // 以「删除后该名是否仍在词典表」为准回报（审查 M1）。找不到该名 = 目标
      // 状态已达成，按成功处理。
      for (final Dictionary d in appModel.dictRepo.dictionaries) {
        if (d.name == name) {
          await appModel.dictionaryMaintenance.deleteDictionary(d);
          final bool stillPresent = appModel.dictRepo.dictionaries.any(
            (Dictionary x) => x.name == name,
          );
          return stillPresent ? t.storage_dictionary_delete_incomplete : null;
        }
      }
      return null;
    },
  );

  /// 书籍清单取数（真实现读 `epub_books` + `srt_books` + `audiobooks`）。
  final Future<List<StorageBookRef>> Function() booksProvider;

  /// 词典名清单取数（真实现读 `AppModel.dictionaries`）。
  final Future<List<String>> Function() dictionaryNamesProvider;

  /// 词典真名 -> 显示名（只含改过名的）；null = 按真名显示。
  final Future<Map<String, String>> Function()? dictionaryDisplayNamesProvider;

  /// 视频库行取数（真实现读 `video_books` + 合集成员表）。null = 不列视频明细
  /// （测试 seam / 旧调用点）。
  final Future<List<StorageVideoRef>> Function()? videosProvider;

  /// 删一条视频（行 + 文件）。null = 视频明细不可删。
  final Future<String?> Function(String bookUid)? deleteVideo;

  /// 返回 null = 成功，非 null = 失败原因（下同）。
  final Future<String?> Function(String bookKey) deleteBook;
  final Future<String?> Function(String uid) deleteSrtBook;
  final Future<String?> Function(String name) deleteDictionary;
  final Future<DatabaseSnapshotDeletionResult> Function()
  deleteDatabaseSnapshots;

  /// 「删除 = 删路径」的原语（没有专门所有者的磁盘子项、备份包）。
  final Future<String?> Function(List<String> paths) deleteFiles;

  /// Anime4K 预设文件的删除原语（默认着色器模块的 [deleteAnime4kPresetFiles]）。
  final Future<String?> Function(List<String> paths) deleteAnime4kPresets;

  /// 清掉互联 host 同步数据里的「旧版残留」书文件夹（BUG-4991；参数是
  /// `<sync-data>` 目录）。真实现 fushi_engine `pruneDeadInterconnectFileBox`：识别口径
  /// 与扫描侧同源，单个目录删不掉只记日志、不抛，返回删掉的目录名。
  final Future<List<String>> Function(String syncDataDir)
  pruneInterconnectFileBox;

  /// 互联 host 此刻是否在运行，连同起停通知（真实现读 / 听
  /// `FushiSyncServerController`）。运行中不清理「旧版残留」：在跑的旧版本客户端可能
  /// 正往这些书文件夹里写（用户 2026-11-21 拍板）。null = 视为没在运行。
  final ObservedCondition? interconnectHostRunning;

  /// 互联同步数据按用途归类的量法；null = 默认（后台 isolate 跑 fushi_engine
  /// `measureInterconnectSyncData`）。widget 测试注假实现。
  final Future<InterconnectSyncDataUsage> Function(String syncDataDir)?
  measureInterconnectSyncData;

  /// 各子系统自己声明的所有者（朗读合成缓存、本地语音合成引擎…）：条目枚举、条目级
  /// 可删性、运行中的拦截与删除原语都在所有者里，这里只是把它们接上真实对象。
  final List<StorageAreaOwner> subsystemOwners;

  /// 各媒体岛的封面所有者（按来源放开逐条删除，见 [CoverStorageOwner]）。还认不出来源的
  /// 封面区域在 [kCoverAreasWithoutRecordedOrigin] 里写明原因，整区只读。
  final List<CoverStorageOwner> coverOwners;

  /// 真实接线的封面岛（守卫用同一个工厂核对「每个封面区域要么有岛、要么写明原因」）。
  /// [thumbnailsDirectory] 是书籍缩略图根（刮削层 [BookArtStore] 按它取单例）；
  /// [reloadGames] 在删掉一张游戏封面后让游戏库缓存重读（仓储缓存整库，不监听库）。
  static List<CoverStorageOwner> coverOwnersFor(
    FushiDatabase db, {
    required Directory thumbnailsDirectory,
    Future<void> Function()? reloadGames,
  }) {
    // 按书删要撤掉本层贴在书背景图上的横幅（item_images），所以绑上库。
    final BookArtStore bookArt = BookArtStore.of(
      thumbnailsDirectory,
      database: db,
    );
    return <CoverStorageOwner>[
      VideoCoverStorageOwner(
        rows: db.allVideoBookCoverPaths,
        coverMeta: () => loadVideoCoverMetaByUid('storage_usage_cover_meta'),
        releaseCover: (String bookUid, String coverPath) =>
            releaseAutoFrameVideoCover(
              db,
              bookUid: bookUid,
              coverPath: coverPath,
            ),
      ),
      MusicCoverStorageOwner(
        rows: db.allMusicAlbumCoverPaths,
        releaseCover: (String coverPath) =>
            releaseGeneratedMusicCoverFile(db, coverPath),
      ),
      GameCoverStorageOwner(
        rows: () async => <StorageGameCoverRow>[
          for (final ({
                String id,
                String name,
                String? customDataJson,
                String coverPath,
                GalgameCoverOrigin? origin,
              })
              row
              in await db.allGalgameCoverRows())
            (
              gameId: row.id,
              title: switch (GalgameCustomData.decode(
                row.customDataJson,
              ).name) {
                final String custom when custom.isNotEmpty => custom,
                _ => row.name,
              },
              coverPath: row.coverPath,
              origin: row.origin,
            ),
        ],
        releaseCover: (String gameId, String coverPath) =>
            releaseGeneratedGameCoverFile(
              db,
              gameId: gameId,
              coverPath: coverPath,
              onReleased: reloadGames,
            ),
      ),
      BookArtStorageOwner(
        layers: bookArt.layers,
        layerAt: bookArt.layerAt,
        removeLayer: bookArt.remove,
        titles: () async => <String, String>{
          for (final EpubBookRow book in await db.getAllEpubBooks())
            book.bookKey: book.title,
        },
      ),
    ];
  }

  static List<StorageAreaOwner> _subsystemOwnersFor(AppModel appModel) {
    TtsServices tts() => TtsServices.of(appModel.prefsRepo);
    return <StorageAreaOwner>[
      TtsCacheStorageOwner(
        clear: () async => (await tts().cache()).clear(),
        // 这次运行里没人开过缓存，就不可能有句子被钉着。
        inUse: () => TtsServices.existing?.openedCache?.hasPins ?? false,
        inUseChanges: () => tts().cacheUsageChanges,
      ),
      LocalTtsEnginesStorageOwner(
        engines: () {
          final TtsServices services = tts();
          final GptSovitsLocalEngine gpt = services.localGptSovits;
          final IrodoriLocalEngine irodori = services.localIrodori;
          return <LocalTtsEngineRef>[
            LocalTtsEngineRef(
              label: 'GPT-SoVITS',
              installDir: () => gpt.settings.dir,
              canDeleteFiles: () => gpt.canDeleteFiles,
              isBusy: () => gpt.server.isRunning || gpt.installer.isBusy,
              busyChanges: () =>
                  notifierChanges(gpt.addListener, gpt.removeListener),
              remove: () => gpt.remove(deleteFiles: true),
            ),
            LocalTtsEngineRef(
              label: 'Irodori-TTS',
              installDir: () => irodori.settings.dir,
              canDeleteFiles: () => irodori.canDeleteFiles,
              isBusy: () =>
                  irodori.server.isRunning || irodori.installer.isBusy,
              busyChanges: () =>
                  notifierChanges(irodori.addListener, irodori.removeListener),
              remove: () => irodori.remove(deleteFiles: true),
            ),
            for (final (String label, VoicevoxLocalEngine engine)
                in <(String, VoicevoxLocalEngine)>[
                  ('VOICEVOX', services.localVoicevox),
                  ('AivisSpeech', services.localAivisSpeech),
                ])
              LocalTtsEngineRef(
                label: label,
                installDir: () => engine.settings.dir,
                canDeleteFiles: () => engine.canDeleteFiles,
                isBusy: () => engine.server.isRunning || engine.isInstalling,
                busyChanges: () =>
                    notifierChanges(engine.addListener, engine.removeListener),
                remove: () => engine.remove(deleteFiles: true),
              ),
          ];
        },
      ),
    ];
  }

  /// 这份接线装配出来的所有者。新增一种可清理的数据 = 往这里加一个所有者。
  StorageOwners get owners {
    final StorageFilesOwner files = StorageFilesOwner(deleteFiles: deleteFiles);
    final Future<List<StorageVideoRef>> Function()? videos = videosProvider;
    final Future<InterconnectSyncDataUsage> Function(String syncDataDir)?
    measure = measureInterconnectSyncData;
    return StorageOwners(
      files: files,
      areaOwners: <StorageAreaOwner>[
        BookStorageOwner(
          books: booksProvider,
          deleteBook: deleteBook,
          deleteSrtBook: deleteSrtBook,
        ),
        DictionaryStorageOwner(
          names: dictionaryNamesProvider,
          displayNames: dictionaryDisplayNamesProvider,
          deleteDictionary: deleteDictionary,
        ),
        if (videos != null)
          VideoStorageOwner(videos: videos, deleteVideo: deleteVideo),
        DatabaseSnapshotsOwner(deleteSnapshots: deleteDatabaseSnapshots),
        measure == null
            ? InterconnectSyncDataOwner(
                prune: pruneInterconnectFileBox,
                hostRunning: interconnectHostRunning,
              )
            : InterconnectSyncDataOwner(
                prune: pruneInterconnectFileBox,
                measure: measure,
                hostRunning: interconnectHostRunning,
              ),
        BackupArchivesOwner(deleteFiles: deleteFiles),
        SubtitleJobsStorageOwner(files: files),
        // 不依赖任何 app 对象，恒接：缓存有自己的锁协议，没有「没接所有者」这种形态。
        const EpubImageIndexStorageOwner(),
        // 同上：在用的进程会话必须只读，没有「没接所有者」这种形态。
        const ScratchSessionsOwner(),
        Anime4kPresetsStorageOwner(deletePresetFiles: deleteAnime4kPresets),
        ...coverOwners,
        // 还原点只读、不依赖 app 对象，恒接（删除 / 回滚归还原点自己的流程）。
        const RestorePointsStorageOwner(),
        ...subsystemOwners,
      ],
    );
  }
}

/// 一次视频删除的失败摘要：行没删掉 / 文件没删掉都算失败（文件留在盘上，用户
/// 以为腾了空间其实没有）；全成功 → null。
String? storageVideoDeleteFailureReason(VideoLibraryDeleteResult result) {
  if (result.failed.isNotEmpty) {
    return '${result.failed.first.error}';
  }
  if (result.localFiles.failures.isNotEmpty) {
    final LocalFileDeleteFailure first = result.localFiles.failures.first;
    return '${p.basename(first.path)}: ${first.error}';
  }
  return null;
}

/// 类目显示名（页面与控制通道共用）。
String storageCategoryTitle(StorageCategoryId id) => switch (id) {
  StorageCategoryId.books => t.storage_category_books,
  StorageCategoryId.dictionaries => t.storage_category_dictionaries,
  StorageCategoryId.videoDownloads => t.storage_category_video_downloads,
  StorageCategoryId.covers => t.storage_category_covers,
  StorageCategoryId.subtitles => t.storage_category_subtitles,
  StorageCategoryId.subtitleJobs => t.storage_category_subtitle_jobs,
  StorageCategoryId.shaders => t.storage_category_shaders,
  StorageCategoryId.customFonts => t.storage_category_custom_fonts,
  StorageCategoryId.web => t.storage_category_web,
  StorageCategoryId.exports => t.storage_category_exports,
  StorageCategoryId.backups => t.storage_category_backups,
  StorageCategoryId.database => t.storage_category_database,
  StorageCategoryId.ocrModels => t.storage_category_ocr_models,
  StorageCategoryId.models => t.storage_category_models,
  StorageCategoryId.cache => t.storage_category_cache,
  StorageCategoryId.other => t.storage_category_other,
};

/// 一键清缓存的计划：按类目分组的待删明细（确认框据此逐类列出名称与大小）。
class StorageCacheClearPlan {
  const StorageCacheClearPlan({required this.categories});

  /// 只含有 [StorageEntryDeletability.cacheBulk] 明细的类目，按体积降序。
  final List<StorageCategoryUsage> categories;

  int get bytes => categories.fold<int>(
    0,
    (int sum, StorageCategoryUsage u) =>
        sum +
        u.entries.fold<int>(0, (int s, StorageEntryUsage e) => s + e.bytes),
  );

  List<StorageEntryUsage> get entries => <StorageEntryUsage>[
    for (final StorageCategoryUsage u in categories) ...u.entries,
  ];

  bool get isEmpty => entries.isEmpty;
}

/// 从扫描结果里挑出一键清缓存要删的明细（反馈 jg3XoDVISk）：只取标成
/// [StorageEntryDeletability.cacheBulk] 的明细——**只收纯缓存**：没有任何 DB 行 /
/// 配置 / 用户产物指着，删掉后各自的生产方会按需重新生成或重新拉取，系统本身也随时
/// 可能清掉它（iOS `Library/Caches`、沙盒 `tmp`）。
///
/// cacheBulk 只有两个出处，都在登记表里：缓存区域（[StorageAreaRegistry] 构造期拒绝
/// 非缓存区域声明它）和整根都是缓存的根（[StorageRootId.wholeRootIsCache]，登记表拒绝
/// 往这种根下挂非缓存区域）。扫描器自己不写可删性。条目这一侧，[StorageEntryUsage]
/// 构造时拒绝「删除不是删路径」的所有者带 cacheBulk（真校验，不是 assert），而清理
/// 本身也经条目的所有者执行（[clearStorageCache]）——所以它在结构上绕不过书 / 词典 /
/// 视频各自的删除链。
StorageCacheClearPlan buildStorageCacheClearPlan(
  Iterable<StorageCategoryUsage> usage,
) {
  final List<StorageCategoryUsage> categories = <StorageCategoryUsage>[
    for (final StorageCategoryUsage u in usage)
      StorageCategoryUsage(
        id: u.id,
        bytes: u.bytes,
        entries: <StorageEntryUsage>[
          for (final StorageEntryUsage e in u.entries)
            if (e.deletability == StorageEntryDeletability.cacheBulk) e,
        ],
      ),
  ]..removeWhere((StorageCategoryUsage u) => u.entries.isEmpty);
  categories.sort((StorageCategoryUsage a, StorageCategoryUsage b) {
    final int byBytes = b.bytes.compareTo(a.bytes);
    return byBytes != 0 ? byBytes : a.id.index.compareTo(b.id.index);
  });
  return StorageCacheClearPlan(categories: categories);
}

/// 一键清缓存的结果。[failures] 为空 = 全部清掉；[freedBytes] 只算成功删掉的明细。
class StorageCacheClearOutcome {
  const StorageCacheClearOutcome({
    required this.freedBytes,
    required this.failures,
    required this.changed,
  });

  final int freedBytes;

  /// 删不掉的明细（显示名 → 原因）。被占用的临时文件（例如正在进行的导入）
  /// 删不掉是正常的，逐条报出，不中断其余明细的清理。
  final Map<String, String> failures;

  /// 磁盘确实变了（至少删掉了一条）→ 调用方需要重扫。
  final bool changed;
}

/// 按 [plan] 逐条删除（确认由调用方负责），每条交给它自己的所有者。每条明细独立：
/// 一条删不掉不影响其余，失败原因逐条汇总进 [StorageCacheClearOutcome.failures]，
/// 本函数自身不抛。
Future<StorageCacheClearOutcome> clearStorageCache(
  StorageUsageService service,
  StorageCacheClearPlan plan,
) async {
  int freed = 0;
  bool changed = false;
  final Map<String, String> failures = <String, String>{};
  for (final StorageEntryUsage entry in plan.entries) {
    String? failure;
    try {
      failure = (await service.deleteEntry(entry)).failure;
    } catch (e) {
      // 不吞：记成这一条的失败原因逐条报给用户；不中断其余明细（与页面单删
      // `_deleteEntry` 同口径，任何异常都转成失败原因）。
      failure = '$e';
    }
    if (failure == null) {
      freed += entry.bytes;
      changed = true;
    } else {
      failures[entry.title] = failure;
    }
  }
  return StorageCacheClearOutcome(
    freedBytes: freed,
    failures: failures,
    changed: changed,
  );
}

/// 一键清缓存的失败摘要：全成功 → null；否则「第一条: 原因 (+还有几条)」。
String? storageCacheClearFailureReason(StorageCacheClearOutcome outcome) {
  if (outcome.failures.isEmpty) return null;
  final MapEntry<String, String> first = outcome.failures.entries.first;
  final int rest = outcome.failures.length - 1;
  final String head = '${first.key}: ${first.value}';
  return rest > 0 ? '$head (+$rest)' : head;
}
