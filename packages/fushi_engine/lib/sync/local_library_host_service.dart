import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdate, TableUpdateQuery, Value;
import 'package:fushi_engine/dictionary/dictionary_edition.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/models/dictionary_directory.dart';
import 'package:fushi_engine/models/local_audio_db_entry.dart';
import 'package:fushi_engine/models/local_audio_library_health.dart';
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/media/video/video_library_import.dart'
    show parseSubtitleCues;
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show
        SidecarAudioTrackFile,
        defaultSidecarSubtitleSuffix,
        discoverSidecarAudioTrackFiles,
        findSidecarSubtitle,
        isSidecarSubtitleSuffix,
        listSidecarSubtitles,
        ownedSidecarSuffix,
        pickSidecar,
        sidecarNamesDisplacedBy;
import 'package:fushi_engine/media/video/subtitle/video_subtitle_language_resolver.dart'
    show VideoSubtitleLanguageEvidence;
import 'package:fushi_audio/fushi_audio_core.dart'
    show
        AdoptedProgressWrite,
        AudioCue,
        AudiobookIdentity,
        AudiobookIdentityRows,
        AudiobookRepository,
        BookTextBinding,
        DecidedAgainst,
        ReaderCharAnchor,
        ReaderPosition,
        ReaderProgressAligned,
        ReaderProgressGuard,
        ReaderProgressKept,
        ReaderProgressOutcome,
        ReaderProgressStore,
        ReaderProgressWritten,
        SourceNewer,
        StandaloneSrtTextBinding,
        loadAllAudiobookIdentityRows,
        loadAudiobookIdentityRowsByWireIdentity,
        readTextWithEncoding;
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart'
    show srtBookHasGeneratedBody;
import 'package:fushi_engine/media/media_pref_keys.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:fushi_engine/media/video/anime_source_video_path.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart'
    show playlistEpisodeCount;
import 'package:fushi_engine/media/video/strm_file.dart'
    show isNetworkOnlyVideoPath, isStrmPath, lacksLocalMediaFile;
import 'package:fushi_engine/media/video/dandanplay_file_key.dart'
    show DandanplayFileKey, dandanplayFileKeyOf;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show SubtitleTrackFile, SubtitleTrackFileFormat;
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart'
    show VideoPendingScrapeWork, planScrapeWorksForCollection;
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataMediaKind, VideoMetadataProviderKind, VideoMetadataWork;
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart'
    show VideoMetadataEpisodeGroupSummary, VideoMetadataLookup;
import 'package:fushi_engine/media/video/metadata/video_metadata_work_loader.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart'
    show
        SourceScrapeReport,
        VideoSourceScrapeConfirmationCandidate,
        VideoSourceScrapeTaskController;
import 'package:fushi_engine/media/video/metadata/video_scrape_scope.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart'
    show SourceLibraryRow;
import 'package:fushi_engine/sync/library_host_modules.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:fushi_engine/sync/video_metadata_host_listing.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/video_metadata_work_target.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/media/video/stream_video_sync.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show
        VideoLibraryFileReferences,
        deleteLocalVideoFiles,
        localVideoSidecarSubtitleCandidates,
        videoBookDiscTitlePath,
        videoBookEpisodePath;
import 'package:fushi_engine/media/video/video_member_file.dart'
    show hasLocalMediaFile, hasLocalSingleMediaFile, videoMemberPresencePath;
import 'package:fushi_engine/sync/online_novel_book.dart';
import 'package:fushi_engine/sync/ttu_filename.dart' show sanitizeTtuFilename;
import 'package:fushi_engine/sync/online_manga_host_reader.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart'
    show hasExportableMangaContent, kMangaPackageMarker, repackageMangaBook;
import 'package:fushi_engine/sync/pdf_sync_package.dart'
    show hasExportablePdfContentAsync, pdfBookFilePath;
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/sync/override_title_lookup.dart';
import 'package:fushi_engine/sync/aggregate_sync_owner.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/body_delta.dart';
import 'package:fushi_engine/sync/host_background_io.dart';
import 'package:fushi_engine/sync/host_manifest_bodies.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart'
    show CanonicalJsonManifest;
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/media/video/video_archive_sync.dart';
import 'package:fushi_engine/sync/book_finish_mark_sync.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/notice_state_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi_engine/sync/tag_sync.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/peer_delete_operation.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/audiobook_content_revision.dart';
import 'package:fushi_engine/sync/audiobook_content_fingerprint.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/audiobook_position_layout.dart';
import 'package:fushi_engine/sync/collection_sync_baseline.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart';
import 'package:fushi_engine/sync/epub_repackage.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart'
    show kMangaAlignmentFormat;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show copyFileAtomically;
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show extractAudioSegmentViaFfmpeg;
import 'package:fushi_engine/media/video/video_clip_exporter.dart'
    show exportVideoClipSourceSegmentViaFfmpeg;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:fushi_engine/sync/register/register_semantics.dart'
    show registerLwwReplaces;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/collections/book_series_grouper.dart';
import 'package:fushi_engine/media/collections/collection_season_groups.dart'
    show CollectionSectionResolution, collectionGroupKeysForPaths;
import 'package:fushi_engine/media/collections/collection_section_loader.dart';
import 'package:fushi_engine/dictionary/dictionary_engine_hooks.dart';
import 'package:fushi_engine/media/manga/manga_chapter_storage.dart'
    show
        isMangaChapterDigest,
        mangaChapterDigest,
        mangaChapterDirectoryByDigest,
        mangaChapterImagesDirectory,
        mangaChapterJsonFile,
        mangaChapterSourcePageKey,
        mangaChapterSourcePagesFile,
        readDownloadedChapterDocument,
        readDownloadedChapterPayload,
        readMangaChapterSourcePages,
        MangaChapterSourcePage;
import 'package:fushi_engine/media/manga/manga_json_document.dart'
    show MangaJsonDocument;
import 'package:fushi_engine/media/manga/manga_storage.dart' show MangaStorage;
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart'
    show MokuroImage, MokuroPayload;

part 'local_library_host_service/dictionaries.part.dart';
part 'local_library_host_service/books.part.dart';
part 'local_library_host_service/manga.part.dart';
part 'local_library_host_service/local_audio.part.dart';
part 'local_library_host_service/audiobooks.part.dart';
part 'local_library_host_service/videos.part.dart';
part 'local_library_host_service/video_metadata.part.dart';
part 'local_library_host_service/sync_state.part.dart';
part 'local_library_host_service/progress_only.part.dart';

// ── 跨域共享的顶层 helper（原 LocalLibraryHostService 的 private static；mixin 体内看不到宿主类
//    的 static，故提到库顶层——对包外零可见性变化）。

/// 校验词典名称不含路径穿越字符。
///
/// 名称为空、或含 `/`、`\`、`..` 时抛 [ArgumentError]，
/// 确保服务层自身也防御路径穿越，不依赖上层端点网关的单点防护。
void _assertSafeName(String name) {
  if (name.isEmpty ||
      name.contains('/') ||
      name.contains('\\') ||
      hasParentSegment(name)) {
    throw ArgumentError.value(name, 'name', 'unsafe dictionary name');
  }
}

/// 校验书名。书名是用户数据，可以含 `/` 与 `\`（`12/12 第一卷`）：它只用来查库，磁盘目录
/// 取自行里的 `extractDir`。仍拒空名与 `..` 段。
void _assertBookTitle(String title) {
  if (title.isEmpty || hasParentSegment(title)) {
    throw ArgumentError.value(title, 'title', 'unsafe book title');
  }
}

/// [path] 指向的文件存在则原样返回，否则 null。async：host 跑在 app 主 isolate 上，路径可能落在网络盘
/// （rclone / SMB 挂载）上，同步 existsSync 冷目录时会冻结整条 isolate（BUG-3756）。
Future<String?> _existingFilePathAsync(String? path) async {
  if (path == null || path.isEmpty) return null;
  try {
    return await File(path).exists() ? path : null;
  } on FileSystemException {
    return null;
  }
}

/// 库锁：在互斥里跑 [body]。
typedef LibraryExclusiveRunner =
    Future<void> Function(Future<void> Function() body);

/// 把对端推来的书包（EPUB / 漫画包）导入书库，返回落地后的真实 bookKey。
///
/// [title] 是对端请求里的原始书名（不含扩展名）；磁盘上的 [bookFile] 使用固定安全临时名，
/// 不得从 [bookFile.path] 反推书名（Windows 上书名可含 `?` / `:` 等非法字符）。
typedef LibraryBookImporter =
    Future<String?> Function(File bookFile, {String? title});

/// 把对端推来的 PDF 原件导入书库，返回落地后的 bookKey。
typedef LibraryPdfBookImporter =
    Future<String?> Function(File pdfFile, String title);

/// 对端删书时清掉 DB 行以外、只有宿主知道放在哪的东西（override 书名与封面）。书的解压
/// 目录、有声书 / 配对字幕书持久目录是那些行的受管文件，删行后由回收器删（BUG-5825），
/// 不归这个钩子。
typedef LibraryBookDiskCleanup = Future<void> Function(EpubBookRow row);

/// 一本词典删掉之后，清它在 DB 行与资源目录以外、只有宿主知道放在哪的附属数据（app 的词典
/// 脚本存储）。是「删词典」这件事本身的一部分：宿主本机删除与对端经互联删除调同一个实现，
/// 不各写一份。覆盖导入 / 更新不是删除，不调它。
typedef LibraryDictionaryDeletedCleanup =
    Future<void> Function(String dictionaryName);

/// 推送方随书带来的显示名 → 本机 override（LWW），返回是否采纳。
typedef LibraryOverrideTitleAdopter =
    Future<bool> Function({
      required String bookKey,
      required String title,
      required int updatedAt,
    });

/// 给上传的视频抽一张封面，返回封面路径（抽不出来回 null）。
typedef LibraryVideoCoverExtractor =
    Future<String?> Function({
      required String videoPath,
      required String bookUid,
    });

/// 取本机的视频刮削控制器（此刻没有回 null：app 里它归 UI 层持有并按偏好重建）。
typedef LibraryScrapeControllerResolver =
    Future<VideoSourceScrapeTaskController?> Function();

/// 视频封面目录（现取：目录跟着数据根走）。
typedef LibraryVideoCoversDirectory = Future<Directory> Function();

/// 库服务里「宿主可以不给」的那几样装配期依赖（架构重构 A4 返修）。
///
/// 单独成一个对象，是为了让宿主**不打开数据库**也能说清楚它接了哪几样：装配期依赖本身都是闭包，只在
/// 请求到了才读库，所以 app 能在启动前（测试里不开库）就把它交给钩子表，与真正装进
/// [LocalLibraryHostService] 的是同一个对象。以前这四样是库服务构造器上的四个参数，app 的那份只在
/// 「打开着的数据库上现建库服务」时才存在，钩子表里看不到，改成「不适用」没有任何东西会红。
@hostAssembly
final class LibraryHostDependencies {
  const LibraryHostDependencies({
    required this.pdfBookImporter,
    required this.bookDiskCleanup,
    required this.dictionaryDeletedCleanup,
    required this.onlineMangaReader,
    required this.onlineLibraryParticipant,
  });

  /// PDF 书导入器；没接就没有 `pdfBooks` 模块（能力位 `liveLibrary.pdfBooks=false`）。
  final HostSlot<LibraryPdfBookImporter> pdfBookImporter;

  /// 删书后的磁盘清理；没接时删书只删 DB 行。
  final HostSlot<LibraryBookDiskCleanup> bookDiskCleanup;

  /// 删词典后的附属数据清理；没接时删词典只删 DB 行与资源目录。
  final HostSlot<LibraryDictionaryDeletedCleanup> dictionaryDeletedCleanup;

  /// 在线漫画现取；没接时只供 host 已下载的章。
  final HostSlot<OnlineMangaHostReader> onlineMangaReader;

  /// 在线书架的本机参与方；没接时只当信箱。
  final HostSlot<OnlineLibraryParticipant> onlineLibraryParticipant;

  /// 只随这几样依赖变化的那几行钩子表：`library.pdfBooks`（模块在不在 = 导入器接没接，没接的原因原样
  /// 带过去）与 `library.deps.*`。[LocalLibraryHostService] 的其余模块恒为已接，所以它的
  /// `modules.slots` 里没接的行与这里没接的行逐条相同（守卫见 `local_library_host_assembly_guard_test.dart`）。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    HostSlotEntry('library.pdfBooks', pdfBookImporter),
    ...dependencySlots,
  ];

  /// `library.deps.*` 各行（[LibraryHostModules.hostDependencies]）。
  List<HostSlotEntry> get dependencySlots => <HostSlotEntry>[
    HostSlotEntry('library.deps.bookDiskCleanup', bookDiskCleanup),
    HostSlotEntry(
      'library.deps.dictionaryDeletedCleanup',
      dictionaryDeletedCleanup,
    ),
    HostSlotEntry('library.deps.onlineMangaReader', onlineMangaReader),
    HostSlotEntry(
      'library.deps.onlineLibraryParticipant',
      onlineLibraryParticipant,
    ),
  ];
}

/// 各域库模块共用的上下文：数据库连接、资产包服务与两把锁。只有这三样是所有模块都要的；其余装配期
/// 依赖归用它的那个模块自己持有（架构重构 A3）。
@hostAssembly
final class LibraryHostContext implements LibraryGeneration {
  LibraryHostContext({
    required FushiDatabase Function() database,
    required this.runExclusive,
    required this.runSyncStateExclusive,
  }) : _database = database,
       packages = SyncAssetPackageService.live(database);

  /// 每个请求现取连接，不在构造时绑死：互联 host 起来之后库会换代（切档案 / 恢复备份 / 迁移数据
  /// 目录），绑死的那条连接此后要么已关、要么是旧库。资产包服务与在线书架信箱取的是同一个口。
  final FushiDatabase Function() _database;
  FushiDatabase get db => _database();

  /// 库换代是这个上下文的一等概念：连接身份就是当前连接（[LibraryGeneration]），模块里凡是从库派生、
  /// 跨请求存活的状态都经 [bind] 建，连接一换就收掉重建（`library_generation.dart`）。
  @override
  FushiDatabase get connectionIdentity => _database();

  /// 建一份按连接身份失效的派生状态：[build] 拿到的是建它时的那条连接，状态里的订阅 / 读都只对着它。
  LibraryBound<FushiDatabase, T> bind<T extends Object>({
    required T Function(FushiDatabase db) build,
    required void Function(T stale) retire,
  }) => LibraryBound<FushiDatabase, T>(
    connection: _database,
    build: build,
    retire: retire,
  );

  /// 资产打包 / 解包（词典、有声书、本地音频）。
  final SyncAssetPackageService packages;

  /// 库锁：库变动经它串行（app 传 `runExclusiveWithSync`）。
  final LibraryExclusiveRunner runExclusive;

  /// 同步状态域（聚合快照折叠 / 合集清单合并 / 对端进度与播放位置的读-比较-写）
  /// 专用的**窄**互斥（BUG-2717）。
  ///
  /// 这两个对端写只是本机 DB 的读-改-写，唯一需要互斥的对象是「同一批表上的其它
  /// 本地 apply 步骤」——包括本机自己作为 client 出站同步时的聚合 / 合集落库。它们
  /// 不该排在 [runExclusive] 后面：app 里那把是**整个自动同步轮**的互斥，本机跑一轮
  /// （含云备份）动辄几分钟，对端 15s 内拿不到响应头就判超时。
  ///
  /// app 传只包住本地落库步骤的窄锁；出站同步在自己的 apply 步骤上持同一把
  /// （见 AggregateSyncService.localApplyLock）。无头服务端传自己的同步状态锁。
  final LibraryExclusiveRunner runSyncStateExclusive;
}

/// 各域模块类的骨架：只带 [LibraryHostContext]，把它的四样东西以库内私有名暴露给模块体。
abstract class _LibraryHostModule {
  _LibraryHostModule(this._context);

  final LibraryHostContext _context;
  FushiDatabase get _db => _context.db;
  SyncAssetPackageService get _packages => _context.packages;
  LibraryExclusiveRunner get _runExclusive => _context.runExclusive;
  LibraryExclusiveRunner get _runSyncStateExclusive =>
      _context.runSyncStateExclusive;

  /// 进入库锁前捕获请求，避免宿主排队跨 zone。回执与删除必须在同一事务落地，
  /// 连「已经不在库」也要记账，否则下一次同键重新入库会被旧请求删掉。
  Future<void> _runDeletion(
    Future<void> Function(PeerDeleteOperation? operation) delete, {
    LibraryExclusiveRunner? guard,
    Future<void> Function()? afterCommit,
  }) {
    final PeerDeleteOperation? operation = PeerDeleteOperation.current;
    Future<void> execute() async {
      if (operation == null) {
        await delete(null);
      } else {
        final FushiDatabase db = _db;
        const String dimension = 'deletion.received';
        await db.transaction(() async {
          if (await db.getSyncBaseline(operation.id, dimension) != null) return;
          await delete(operation);
          await db.setSyncBaseline(operation.id, dimension, operation.cutoff);
        });
      }
      await afterCommit?.call();
    }

    // 维持原来的库锁 → 媒体锁 → 数据库顺序，不能持库事务等待封面写入。
    return _runExclusive(() => guard == null ? execute() : guard(execute));
  }

  /// 在同步状态窄锁内跑 [body] 并取回它的值（[LibraryExclusiveRunner] 只收 `void` 体）。
  Future<T> _syncStateLocked<T>(Future<T> Function() body) async {
    late T result;
    await _runSyncStateExclusive(() async => result = await body());
    return result;
  }
}

/// 用真实 Fushi 库（Drift DB + [SyncAssetPackageService]）装出来的 host 库服务。
///
/// ## 装配（架构重构 A3）
///
/// 本类只做两件事：把装配期依赖分给各域的模块类，以及把主契约 [FushiLibraryHostService] 的每个方法
/// 转给对应域的模块。真正的实现在模块类里，**每个模块自己持有自己的依赖**：
///
/// | 模块 | 依赖 |
/// |---|---|
/// | [dictionaries] | 词典资源根、词典缓存刷新 |
/// | [books] | EPUB 导入器、显示名采纳、删书后的磁盘清理、在线漫画取页 |
/// | [pdfBooks] | PDF 导入器——**没给就没有这个模块** |
/// | [manga] | 在线漫画取页 |
/// | [localAudio] | 本地音频登记表的读 / 写 / 删、解包暂存目录 |
/// | [audiobooks] | 有声书落盘根 |
/// | [videos] | 上传落盘根、封面目录、封面抽帧、两个字幕语言偏好 |
/// | [videoMetadata] | 刮削控制器 |
/// | [syncState] | —（只用上下文） |
/// | [progressOnly] | —（只用上下文；书 / 有声书 / 视频 / 漫画四个模块持有它） |
/// | [profile] | 档案传输的开关 / 导出 / 导入 |
/// | [onlineItems] | 在线书架参与方 |
///
/// 构造器的每个参数都是 required、没有缺省值、没有可空类型：依赖不齐就构造不出来，没有「接口实现了、
/// 回调却是 null，请求到了才抛 `UnsupportedError`」这种中间态（BUG-2815、BUG-714 都是它）。宿主确实
/// 可以没有的那几样是 required 的 [HostSlot]，装配方必须明说「接了 / 不适用 / 未接」，它们连同模块表
/// 一起列进 `docs/agent/server-parity-gaps.md` 的钩子表：
///
/// | 槽位（[LibraryHostDependencies]） | 没接时 |
/// |---|---|
/// | `pdfBookImporter` | 没有 `pdfBooks` 模块：能力位 `liveLibrary.pdfBooks=false`，推来的 PDF 被服务器拒收 |
/// | `bookDiskCleanup` | 删书只删 DB 行 |
/// | `dictionaryDeletedCleanup` | 删词典只删 DB 行与资源目录 |
/// | `onlineMangaReader` | 只供 host 已下载的章 |
/// | `onlineLibraryParticipant` | 在线书架只当信箱 |
///
/// 守卫见 `host_assembly_shape_guard_test.dart`（装配类的构造器形状）与
/// `local_library_host_assembly_guard_test.dart`（模块体里没有请求期的「没接」兜底）。
@hostAssembly
final class LocalLibraryHostService implements FushiLibraryHostService {
  LocalLibraryHostService({
    required FushiDatabase Function() database,
    required Directory dictionaryResourceRoot,
    required Future<void> Function() refreshDictionaryCache,
    required LibraryExclusiveRunner runExclusive,
    required LibraryExclusiveRunner runSyncStateExclusive,
    required LibraryBookImporter importBookFromFile,
    required LibraryOverrideTitleAdopter adoptOverrideTitle,
    required this.hostDependencies,
    required List<LocalAudioDbEntry> Function() localAudioEntries,
    required Directory localAudioStagingDir,
    required Future<void> Function(LocalAudioPackageContents)
    onLocalAudioImported,
    required Future<void> Function(String contentId) removeLocalAudioEntry,
    required Directory audioDatabaseRoot,
    required Future<bool> Function() isProfileTransferEnabled,
    required Future<String> Function() exportActiveProfileJson,
    required Future<String> Function(String json) importProfileJson,
    required String Function() videoSubtitleExplicitLanguage,
    required String Function() videoDefaultContentLanguage,
    required Directory uploadedVideoRoot,
    required LibraryVideoCoversDirectory videoCoversDirectory,
    required LibraryVideoCoverExtractor videoCoverExtractor,
    required LibraryScrapeControllerResolver scrapeController,
  }) : context = LibraryHostContext(
         database: database,
         runExclusive: runExclusive,
         runSyncStateExclusive: runSyncStateExclusive,
       ) {
    progressOnly = LocalProgressOnlyHost(context: context);
    dictionaries = LocalDictionaryLibraryHost(
      context: context,
      dictionaryResourceRoot: dictionaryResourceRoot,
      refreshDictionaryCache: refreshDictionaryCache,
      deletedCleanup: hostDependencies.dictionaryDeletedCleanup,
    );
    books = LocalBookLibraryHost(
      context: context,
      importBookFromFile: importBookFromFile,
      adoptOverrideTitle: adoptOverrideTitle,
      bookDiskCleanup: hostDependencies.bookDiskCleanup,
      onlineMangaReader: hostDependencies.onlineMangaReader,
      progressOnly: progressOnly,
    );
    pdfBooks = hostDependencies.pdfBookImporter.map<PdfBookImportHost>(
      (LibraryPdfBookImporter importer) => LocalPdfBookImportHost(
        context: context,
        importer: importer,
        books: books,
      ),
    );
    manga = LocalMangaLibraryHost(
      context: context,
      onlineMangaReader: hostDependencies.onlineMangaReader,
      progressOnly: progressOnly,
    );
    localAudio = LocalAudioSourceLibraryHost(
      context: context,
      localAudioEntries: localAudioEntries,
      localAudioStagingDir: localAudioStagingDir,
      onLocalAudioImported: onLocalAudioImported,
      removeLocalAudioEntry: removeLocalAudioEntry,
    );
    audiobooks = LocalAudiobookLibraryHost(
      context: context,
      audioDatabaseRoot: audioDatabaseRoot,
      progressOnly: progressOnly,
    );
    videos = LocalVideoLibraryHost(
      context: context,
      uploadedVideoRoot: uploadedVideoRoot,
      videoCoversDirectory: videoCoversDirectory,
      videoCoverExtractor: videoCoverExtractor,
      videoSubtitleExplicitLanguage: videoSubtitleExplicitLanguage,
      videoDefaultContentLanguage: videoDefaultContentLanguage,
      progressOnly: progressOnly,
    );
    videoMetadata = LocalVideoMetadataHost(
      context: context,
      scrapeController: scrapeController,
    );
    syncState = LocalLibrarySyncStateHost(context: context);
    profile = LocalProfileTransferHost(
      context: context,
      isProfileTransferEnabled: isProfileTransferEnabled,
      exportActiveProfileJson: exportActiveProfileJson,
      importProfileJson: importProfileJson,
    );
    onlineItems = OnlineLibraryHostEndpoint(
      database: database,
      runExclusive: runSyncStateExclusive,
      participant: hostDependencies.onlineLibraryParticipant,
    );
    livePositions = LocalLivePositionWriteHost(
      books: books,
      audiobooks: audiobooks,
      videos: videos,
    );
  }

  /// 各模块共用的连接与锁。
  final LibraryHostContext context;

  /// 宿主可以不给的那几样依赖（[LibraryHostDependencies]）：宿主不开库也能把它交给钩子表。
  final LibraryHostDependencies hostDependencies;

  /// progress-only 记录：host 库里没有的书 / 有声书 / 视频的进度与在线源漫画的章状态（书 / 有声书 /
  /// 视频 / 漫画四个模块的写入路径共用它的「建不建、写记录」判定）。
  late final LocalProgressOnlyHost progressOnly;

  /// 词典。
  late final LocalDictionaryLibraryHost dictionaries;

  /// 书（EPUB）、阅读进度。
  late final LocalBookLibraryHost books;

  /// 收下对端推来的 PDF 书；宿主装配没接 PDF 导入器就没有这个模块。
  late final HostSlot<PdfBookImportHost> pdfBooks;

  /// 漫画书架与章级进度（含 host 书库里没有的在线源漫画的章状态记录）。
  late final LocalMangaLibraryHost manga;

  /// 本地音频库。
  late final LocalAudioSourceLibraryHost localAudio;

  /// 有声书包。
  late final LocalAudiobookLibraryHost audiobooks;

  /// 视频。
  late final LocalVideoLibraryHost videos;

  /// 视频元数据与远程刮削。
  late final LocalVideoMetadataHost videoMetadata;

  /// 活动流、聚合快照、各清单（合集 / 标签 / 作品图谱 / 墓碑）、service-config。
  late final LocalLibrarySyncStateHost syncState;

  /// 档案（Profile）搬运。
  late final LocalProfileTransferHost profile;

  /// 在线书架清单：信箱恒有；app 装配带参与方，无头服务端只当信箱（拍板台 mY5VWg1nD-）。
  late final OnlineLibraryHostEndpoint onlineItems;

  /// live 位置写入的结果回执（BUG-4431）：三种媒体各归各的模块，对端看到的是一个能力。
  late final LocalLivePositionWriteHost livePositions;

  /// 本服务的功能模块表：服务器只读它，不对任何对象做类型探测（[LibraryHostModules]）。装配期依赖
  /// 不齐的模块不给——目前是 PDF 书导入（要 PDF 引擎）。宿主可以不给的那几样依赖一并列进去，钩子表里
  /// 看得到。
  late final LibraryHostModules modules = LibraryHostModules(
    library: this,
    generation: context,
    hostDependencies: hostDependencies.dependencySlots,
    bookProgressBatch: HostProvided<BookProgressBatchHost>(books),
    manga: HostProvided<MangaLibraryHost>(manga),
    mangaChapterProgress: HostProvided<MangaChapterProgressHost>(manga),
    livePositionWrite: HostProvided<LivePositionWriteHost>(livePositions),
    progressOnly: HostProvided<ProgressOnlyHost>(progressOnly),
    progressOnlyMangaChapters: HostProvided<ProgressOnlyMangaChapterHost>(
      manga,
    ),
    pdfBooks: pdfBooks,
    tombstones: HostProvided<DeletionTombstoneHost>(syncState),
    peerPushDeletionGate: HostProvided<PeerPushDeletionGate>(syncState),
    videoDeletion: HostProvided<VideoDeletionHost>(videos),
    videoPlaybackSync: HostProvided<VideoPlaybackSyncHost>(videos),
    videoDanmakuKey: HostProvided<VideoDanmakuKeyHost>(videos),
    videoLocalFiles: HostProvided<VideoLocalFilesHost>(videos),
    discShare: HostProvided<VideoDiscShareHost>(videos),
    videoClipExport: HostProvided<VideoClipExportHost>(videos),
    videoDiscTitleAudio: HostProvided<VideoDiscTitleAudioHost>(videos),
    audiobookDelay: HostProvided<AudiobookDelayHost>(audiobooks),
    audiobookSubtitles: HostProvided<AudiobookSubtitleHost>(audiobooks),
    audiobookContentRevision: HostProvided<AudiobookContentRevisionHost>(
      audiobooks,
    ),
    audiobookPartialPackage: HostProvided<AudiobookPartialPackageHost>(
      audiobooks,
    ),
    videoSubtitleDefault: HostProvided<VideoSubtitleDefaultHost>(videos),
    videoSubtitleClear: HostProvided<VideoSubtitleClearHost>(videos),
    videoSidecarSubtitles: HostProvided<VideoSidecarSubtitleListHost>(videos),
    videoSidecarAudio: HostProvided<VideoSidecarAudioListHost>(videos),
    serviceConfig: HostProvided<InterconnectServiceConfigHost>(syncState),
    profile: HostProvided<InterconnectProfileHost>(profile),
    videoMetadata: HostProvided<VideoMetadataHost>(videoMetadata),
    videoMetadataOrdering: HostProvided<VideoMetadataOrderingHost>(
      videoMetadata,
    ),
    tags: HostProvided<TagSyncHost>(syncState),
    mediaLinks: HostProvided<MediaLinkSyncHost>(syncState),
    bookFinishMarks: HostProvided<BookFinishMarkSyncHost>(syncState),
    noticeStates: HostProvided<NoticeStateSyncHost>(syncState),
    videoArchiveMarks: HostProvided<VideoArchiveMarkSyncHost>(syncState),
    manifestBodies: HostProvided<HostManifestBodyHost>(syncState),
    streamVideos: HostProvided<StreamVideoSyncHost>(videos),
    onlineItems: HostProvided<OnlineLibrarySyncHost>(onlineItems),
  );

  // ── 主契约：逐个转给对应域的模块 ─────────────────────────────────────────────

  @override
  Future<List<RemoteDictionaryInfo>> listDictionaries() =>
      dictionaries.listDictionaries();

  @override
  Future<File> exportDictionary(String name) =>
      dictionaries.exportDictionary(name);

  @override
  Future<void> importDictionary(File packageFile) =>
      dictionaries.importDictionary(packageFile);

  @override
  Future<void> deleteDictionary(String name) =>
      dictionaries.deleteDictionary(name);

  @override
  Future<List<RemoteBookInfo>> listBooks() => books.listBooks();

  @override
  Future<File> exportBook(String title) => books.exportBook(title);

  @override
  Future<void> importBook(
    File epubFile, {
    String? title,
    String? displayTitle,
    int displayTitleAt = 0,
  }) => books.importBook(
    epubFile,
    title: title,
    displayTitle: displayTitle,
    displayTitleAt: displayTitleAt,
  );

  @override
  Future<void> deleteBook(String title) => books.deleteBook(title);

  @override
  Future<RemoteBookProgress> getBookProgress(String bookKey) =>
      books.getBookProgress(bookKey);

  @override
  Future<void> putBookProgress(String bookKey, RemoteBookProgress progress) =>
      books.putBookProgress(bookKey, progress);

  @override
  Future<String?> bookCoverPath(String id) => books.bookCoverPath(id);

  @override
  Future<List<RemoteLocalAudioInfo>> listLocalAudio() =>
      localAudio.listLocalAudio();

  @override
  Future<File> exportLocalAudio(String key) => localAudio.exportLocalAudio(key);

  @override
  Future<void> importLocalAudio(File packageFile) =>
      localAudio.importLocalAudio(packageFile);

  @override
  Future<void> deleteLocalAudio(String key) => localAudio.deleteLocalAudio(key);

  @override
  Future<List<RemoteAudiobookInfo>> listAudiobooks() =>
      audiobooks.listAudiobooks();

  @override
  Future<File> exportAudiobook(String bookKey) =>
      audiobooks.exportAudiobook(bookKey);

  @override
  Future<bool> audiobookExists(String bookKey) =>
      audiobooks.audiobookExists(bookKey);

  @override
  Future<void> importAudiobook(File packageFile, {String? bookKeyOverride}) =>
      audiobooks.importAudiobook(packageFile, bookKeyOverride: bookKeyOverride);

  @override
  Future<void> deleteAudiobook(String bookKey) =>
      audiobooks.deleteAudiobook(bookKey);

  @override
  Future<({int positionMs, int updatedAtMs})> getAudiobookPosition(
    String bookKey,
  ) => audiobooks.getAudiobookPosition(bookKey);

  @override
  Future<void> putAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  ) => audiobooks.putAudiobookPosition(bookKey, positionMs, updatedAtMs);

  @override
  Future<List<RemoteVideoInfo>> listVideos() => videos.listVideos();

  @override
  Future<bool> videoExists(String id, {int episodeIndex = 0}) =>
      videos.videoExists(id, episodeIndex: episodeIndex);

  @override
  Future<void> importVideo(
    File videoFile, {
    required String id,
    required String title,
    String? originalFileName,
  }) => videos.importVideo(
    videoFile,
    id: id,
    title: title,
    originalFileName: originalFileName,
  );

  @override
  Future<void> importVideoSubtitle(
    File subtitleFile, {
    required String id,
    required String suffix,
  }) => videos.importVideoSubtitle(subtitleFile, id: id, suffix: suffix);

  @override
  Future<File?> resolveVideoFile(String id, {int episodeIndex = 0}) =>
      videos.resolveVideoFile(id, episodeIndex: episodeIndex);

  @override
  Future<String?> videoCoverPath(String id) => videos.videoCoverPath(id);

  @override
  Future<File?> resolveVideoSubtitle(
    String id, {
    String langCode = '',
    int episodeIndex = 0,
  }) => videos.resolveVideoSubtitle(
    id,
    langCode: langCode,
    episodeIndex: episodeIndex,
  );

  @override
  Future<File?> clipVideoAudio(
    String id, {
    required int startMs,
    required int endMs,
    int episodeIndex = 0,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
  }) => videos.clipVideoAudio(
    id,
    startMs: startMs,
    endMs: endMs,
    episodeIndex: episodeIndex,
    audioStreamIndex: audioStreamIndex,
    audioStreamCount: audioStreamCount,
    audioChannels: audioChannels,
    audioBitrate: audioBitrate,
  );

  @override
  Future<({int positionMs, int updatedAtMs})> getVideoPosition(
    String id, {
    int episodeIndex = 0,
  }) => videos.getVideoPosition(id, episodeIndex: episodeIndex);

  @override
  Future<void> putVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
  }) => videos.putVideoPosition(
    id,
    positionMs,
    updatedAtMs,
    episodeIndex: episodeIndex,
  );

  @override
  Future<List<RemoteActivityEvent>> listActivityEvents({int limit = 100}) =>
      syncState.listActivityEvents(limit: limit);

  @override
  Future<Uint8List> getAggregateBody() => syncState.getAggregateBody();

  @override
  Future<bool> applyAggregateBody(Uint8List body) =>
      syncState.applyAggregateBody(body);

  @override
  Future<CollectionManifest> getCollectionManifest() =>
      syncState.getCollectionManifest();

  @override
  Future<CollectionManifest> mergeCollectionManifest(
    CollectionManifest incoming,
  ) => syncState.mergeCollectionManifest(incoming);
}

/// live 位置写入的结果回执（[LivePositionWriteHost]）：三种媒体的「带前置条件的写」各在自己的模块里，
/// 这里只把它们合成对端看到的那一个能力。
@hostAssembly
final class LocalLivePositionWriteHost implements LivePositionWriteHost {
  LocalLivePositionWriteHost({
    required LocalBookLibraryHost books,
    required LocalAudiobookLibraryHost audiobooks,
    required LocalVideoLibraryHost videos,
  }) : _books = books,
       _audiobooks = audiobooks,
       _videos = videos;

  final LocalBookLibraryHost _books;
  final LocalAudiobookLibraryHost _audiobooks;
  final LocalVideoLibraryHost _videos;

  @override
  Future<LivePositionWriteOutcome> putVideoPositionChecked(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
    List<int>? expectedPositionsMs,
    bool createProgressOnly = false,
  }) => _videos.putVideoPositionChecked(
    id,
    positionMs,
    updatedAtMs,
    episodeIndex: episodeIndex,
    expectedPositionsMs: expectedPositionsMs,
    createProgressOnly: createProgressOnly,
  );

  @override
  Future<LivePositionWriteOutcome> putAudiobookPositionChecked(
    String identity,
    int positionMs,
    int updatedAtMs, {
    List<int>? expectedPositionsMs,
    bool createProgressOnly = false,
  }) => _audiobooks.putAudiobookPositionChecked(
    identity,
    positionMs,
    updatedAtMs,
    expectedPositionsMs: expectedPositionsMs,
    createProgressOnly: createProgressOnly,
  );

  @override
  Future<LiveBookProgressWriteOutcome> putBookProgressChecked(
    String bookKey,
    RemoteBookProgress progress, {
    List<BookProgressBaseline>? expected,
    bool createProgressOnly = false,
  }) => _books.putBookProgressChecked(
    bookKey,
    progress,
    expected: expected,
    createProgressOnly: createProgressOnly,
  );
}

/// 收下对端推来的 PDF 书（反馈 Jq1_ujHa4t）。只有接了 PDF 导入器的宿主才构造得出这个模块（app 与
/// 无头服务端都接引擎的 `PdfImporter.importPushed`）。
@hostAssembly
final class LocalPdfBookImportHost implements PdfBookImportHost {
  LocalPdfBookImportHost({
    required LibraryHostContext context,
    required LibraryPdfBookImporter importer,
    required LocalBookLibraryHost books,
  }) : _context = context,
       _importer = importer,
       _books = books;

  final LibraryHostContext _context;
  final LibraryPdfBookImporter _importer;
  final LocalBookLibraryHost _books;

  @override
  Future<void> importPdfBook(
    File pdfFile, {
    required String title,
    required String? displayTitle,
    required int displayTitleAt,
  }) async {
    String? bookKey;
    await _context.runExclusive(() async {
      bookKey = await _importer(pdfFile, title);
    });
    await _books._adoptPushedDisplayTitle(
      bookKey: bookKey,
      displayTitle: displayTitle,
      displayTitleAt: displayTitleAt,
    );
  }
}

/// 档案（Profile）搬运（[InterconnectProfileHost]）。三样依赖是注入回调而不是把 ProfileRepository 的
/// 构造依赖整条拖进来；开关是运行时状态，每个请求现读。
@hostAssembly
final class LocalProfileTransferHost implements InterconnectProfileHost {
  LocalProfileTransferHost({
    required LibraryHostContext context,
    required Future<bool> Function() isProfileTransferEnabled,
    required Future<String> Function() exportActiveProfileJson,
    required Future<String> Function(String json) importProfileJson,
  }) : _context = context,
       _isProfileTransferEnabled = isProfileTransferEnabled,
       _exportActiveProfileJson = exportActiveProfileJson,
       _importProfileJson = importProfileJson;

  final LibraryHostContext _context;
  final Future<bool> Function() _isProfileTransferEnabled;
  final Future<String> Function() _exportActiveProfileJson;
  final Future<String> Function(String json) _importProfileJson;

  @override
  Future<bool> isInterconnectProfileTransferEnabled() =>
      _isProfileTransferEnabled();

  /// 导出**也**要串行：激活 Profile 的导出会先 `snapshotCurrentSettings()`，
  /// 那是一次写库 —— 一个远端 GET 就能和正在跑的备份恢复 / 集合同步交错。
  @override
  Future<String> exportInterconnectProfile() async {
    late final String json;
    await _context.runExclusive(() async {
      json = await _exportActiveProfileJson();
    });
    return json;
  }

  /// 导入必须串行：底下的 `importProfileFromJson` 是跨三个 await 的
  /// check-then-act（算唯一名 → 建 Profile → 写设置）。两个并发对端（或一个对端
  /// 重试）会算出**同一个名字**，而且在建行与写设置之间存在一个「有名字、零设置」
  /// 的半成品 Profile 对本机 UI 可见。client 侧的 `_busy` 只挡本机重复点击，挡不
  /// 住并发对端 —— 串行锁得由 host 侧兜。
  @override
  Future<String> importInterconnectProfile(String json) async {
    late final String name;
    await _context.runExclusive(() async {
      name = await _importProfileJson(json);
    });
    return name;
  }
}

/// 跨域共享的查询 helper（书 / 视频 / 有声书都用）：主合集归属一趟映射、可导出有声书键集。
/// 用到的模块类 `with` 它。
mixin _LocalLibraryHostShared on _LibraryHostModule {
  /// host 端删除资产后记同步删除墓碑（BUG-2945），让其它已配对设备经
  /// `/api/tombstones` 拉到并删掉本地副本。best-effort：墓碑写失败不该把已
  /// 完成的删除变成 HTTP 500。
  ///
  /// [cloudFolderName]：书墓碑的云盘书文件夹名（`sanitizeTtuFilename(书名)`），host
  /// 自己的云通道发布墓碑时据此删掉云盘上的书文件夹；其它资产留 null。
  Future<void> _writeHostSyncTombstone(
    SyncTombstoneKind kind,
    String itemKey, {
    String? cloudFolderName,
  }) async {
    try {
      await _db.writeSyncDeletionTombstone(
        kind.dbValue,
        itemKey,
        DateTime.now().millisecondsSinceEpoch,
        cloudFolderName: cloudFolderName,
      );
    } catch (e, stack) {
      engineLog.log('LocalLibraryHostService.writeHostSyncTombstone', e, stack);
    }
  }

  /// `'<mediaType>|<entryKey>'` → 该条目的**主合集归属**（多端库联合视图 §2.3
  /// 任务5.1）的一趟映射。归属跟随 [FushiDatabase.getPrimaryCollectionIdByEntry] 的
  /// 「最小 collectionId」折叠语义：一条目属多合集时只带它折进的那一张，与库网格
  /// 折叠 / UI 占位卡归行一致。孤儿引用（合集已删）跳过 = 无归属（散卡）。
  ///
  /// 只含本机库里存在的条目（视频 bookUid / EPUB uid 与 bookKey / SRT uid）——消费方
  /// [listBooks] / [listVideos] 也只按这几种键查。
  Future<Map<String, RemoteCollectionMembership>>
  _primaryCollectionMembership() async =>
      (await _primaryCollectionData()).membership;

  /// [_primaryCollectionMembership] 的富版本：同一趟查询顺带产出
  /// `'<mediaType>|<entryKey>'` → 主归属合集**行**（[MediaCollectionRow]）的映射，
  /// 供 listVideos 解析系列级播放偏好（`subtitleDelayMs` / `audioTrackId`，schema
  /// v52「同系列共享」——此前清单只读 row 级值，host 在合集里调的轴/选的音轨
  /// 远端永远看不到）。
  Future<
    ({
      Map<String, RemoteCollectionMembership> membership,
      Map<String, MediaCollectionRow> collectionByEntry,
    })
  >
  _primaryCollectionData() async {
    // 一趟 SQL 收窄到本机条目（[FushiDatabase.getLocalPrimaryCollectionMembership]，
    // 与 getPrimaryCollectionIdByEntry 同一 MIN(collection_id) 折叠口径并带回组内
    // sortIndex）。旧实现全表 GROUP BY 后按主归属合集逐个 getCollectionItems：
    // 成员表远大于本机库（在线源 / 播放列表合集挂着成千上万本机不存在的集数），
    // 3000+ 合集的 host 每次出清单就是 3000+ 次跨 isolate 查询 + 8 万行搬运，
    // `/api/library/books` 与 `/api/library/videos` 秒级的主因。
    final Map<String, ({int collectionId, int sortIndex})> primaryByEntry =
        await _db.getLocalPrimaryCollectionMembership();
    if (primaryByEntry.isEmpty) {
      return (
        membership: const <String, RemoteCollectionMembership>{},
        collectionByEntry: const <String, MediaCollectionRow>{},
      );
    }
    final Map<int, MediaCollectionRow> collectionsById =
        <int, MediaCollectionRow>{
          for (final MediaCollectionRow c in await _db.getAllMediaCollections())
            c.id: c,
        };
    final Map<String, RemoteCollectionMembership> out =
        <String, RemoteCollectionMembership>{};
    final Map<String, MediaCollectionRow> rowByEntry =
        <String, MediaCollectionRow>{};
    for (final MapEntry<String, ({int collectionId, int sortIndex})> e
        in primaryByEntry.entries) {
      final MediaCollectionRow? col = collectionsById[e.value.collectionId];
      if (col == null) continue; // 孤儿引用：归属合集已删 → 该条目退化散卡。
      // v83：epub 成员行 entryKey = 本机 epub_books.uid（透传行 = 对端 bookKey），
      // 本 map 键随成员表面貌走——bookKey 侧消费方（listBooks）负责先换到 uid。
      out[e.key] = RemoteCollectionMembership(
        collectionName: col.name,
        collectionType: col.collectionType,
        sortIndex: e.value.sortIndex,
      );
      rowByEntry[e.key] = col;
    }
    return (membership: out, collectionByEntry: rowByEntry);
  }

  // ── 有声书包（T3.1）────────────────────────────────────────────────────────

  /// 既有 Audiobooks 行又有 SrtBooks 行的 bookKey 集合——即真正可经 live-sync
  /// 导出的有声书（[exportAudiobook] 要求两表齐备，缺一即抛 StateError → 404）。
  ///
  /// [listBooks] 的 `hasAudiobook` 徽章、[listAudiobooks] 清单、orchestrator
  /// sweep 三处判据全部走此单一派生逻辑，确保徽章/清单/导出契约完全同源（TODO-778）。
  Future<Set<String>> _srtBackedAudiobookKeys() async => <String>{
    for (final AudiobookIdentityRows rows in await loadAllAudiobookIdentityRows(
      _db,
    ))
      // 种类看身份绑定（正文书的配音），两表齐备看行级 [AudiobookIdentityRows.exists]
      // （正文书绑定 = 有 audiobooks 行）+ 配对行。
      if (rows.identity.binding case BookTextBinding(
        :final String bookKey,
      ) when rows.exists && rows.srtBook != null)
        bookKey,
  };

  /// 独立字幕书由 cue 生成的正文 EPUB 的 bookKey（BUG-4197）。[listBooks] 给这些
  /// 书标 `subtitleBookBody`：那本字幕书走有声书清单（按 uid），正文由收端按 cue
  /// 再生成，不是一本单独可下的书。
  Future<Set<String>> _standaloneSubtitleBodyKeys() async => <String>{
    for (final AudiobookIdentityRows rows in await loadAllAudiobookIdentityRows(
      _db,
    ))
      if (rows.identity.binding is StandaloneSrtTextBinding &&
          rows.srtBook != null &&
          srtBookHasGeneratedBody(
            uid: rows.srtBook!.uid,
            bookKey: rows.srtBook!.bookKey,
          ))
        rows.srtBook!.bookKey,
  };
}
