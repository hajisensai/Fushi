import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;
import 'package:fushi_engine/models/dictionary_directory.dart';
import 'package:fushi_engine/models/local_audio_db_entry.dart';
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
    show AudioCue, AudiobookStorage, readTextWithEncoding;
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart'
    show isStandaloneSubtitleBook, srtBookHasGeneratedBody;
import 'package:fushi_engine/media/media_pref_keys.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:fushi_engine/media/video/anime_source_video_path.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show PlaylistEntry;
import 'package:fushi_engine/media/video/strm_file.dart'
    show isNetworkOnlyVideoPath, isStrmPath, lacksLocalMediaFile;
import 'package:fushi_engine/media/video/dandanplay_file_key.dart'
    show DandanplayFileKey, dandanplayFileKeyOf;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show isImportedExternalSubtitlePath;
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart'
    show VideoPendingScrapeWork, planScrapeWorksForCollection;
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_locked_fields.dart';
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
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/video_metadata_work_target.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/media/video/stream_video_sync.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show videoBookDiscTitlePath, videoBookEpisodePath;
import 'package:fushi_engine/media/video/video_member_file.dart'
    show hasLocalMediaFile;
import 'package:fushi_engine/media/video/series_playback_prefs.dart'
    show
        effectiveSeriesAudioTrackId,
        effectiveSeriesDelayMs,
        effectiveSeriesSecondaryDelayMs;
import 'package:fushi_engine/sync/online_novel_book.dart';
import 'package:fushi_engine/sync/ttu_filename.dart' show sanitizeTtuFilename;
import 'package:fushi_engine/sync/online_manga_host_reader.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart'
    show hasExportableMangaContent, kMangaPackageMarker, repackageMangaBook;
import 'package:fushi_engine/sync/pdf_sync_package.dart'
    show hasExportablePdfContentAsync, isPdfFile, pdfBookFilePath;
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/sync/override_title_lookup.dart';
import 'package:fushi_engine/sync/aggregate_sync_owner.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/host_background_io.dart';
import 'package:fushi_engine/sync/host_manifest_bodies.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi_engine/sync/tag_sync.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/audiobook_content_revision.dart';
import 'package:fushi_engine/sync/collection_sync_baseline.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart';
import 'package:fushi_engine/sync/epub_repackage.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show extractAudioSegmentViaFfmpeg;
import 'package:fushi_engine/media/video/video_clip_exporter.dart'
    show exportVideoClipSourceSegmentViaFfmpeg;
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/collections/book_series_grouper.dart';
import 'package:fushi_engine/media/collections/collection_season_groups.dart'
    show CollectionSectionResolution, collectionGroupKeysForPaths;
import 'package:fushi_engine/media/collections/collection_section_loader.dart';
import 'package:fushi_engine/dictionary/dictionary_engine_hooks.dart';
import 'package:fushi_engine/sync/override_title_db.dart';
import 'package:fushi_engine/media/manga/manga_chapter_storage.dart'
    show
        isMangaChapterDigest,
        mangaChapterDigest,
        mangaChapterDirectoryByDigest,
        mangaChapterImagesDirectory,
        mangaChapterJsonFile,
        mangaChapterSourcePageKey,
        mangaChapterSourcePagesFile,
        readDownloadedChapterPayload,
        readMangaChapterSourcePages,
        MangaChapterSourcePage;
import 'package:fushi_engine/media/manga/manga_storage.dart' show MangaStorage;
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

/// 没接全局语言时的读数（空串 = 没设）。
String _noVideoSubtitleLanguage() => '';

Directory _partialUnwiredDir(String name) => Directory(
  p.join(Directory.systemTemp.path, 'fushi_library_host_unwired', name),
);

HostSlot<T> _partialSlot<T extends Object>(T? value) =>
    value == null ? HostNotApplicable<T>('测试没装') : HostProvided<T>(value);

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
      name.contains('..')) {
    throw ArgumentError.value(name, 'name', 'unsafe dictionary name');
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

/// [LocalLibraryHostService] 的抽象骨架：宣告全部 host 接口，并把具体类的注入字段以抽象私有
/// getter 暴露给各域 mixin（`mixin _X on _Base` 只能看到 `on` 类型声明的成员）。
/// 库私有，包外不可见；接口成员由各域 mixin 逐字实现（B4 按域拆分）。
abstract class _LocalLibraryHostBase
    implements
        FushiLibraryHostService,
        LibraryHostModuleSource,
        BookProgressBatchHost,
        MangaLibraryHost,
        MangaChapterProgressHost,
        LivePositionWriteHost,
        PdfBookImportHost,
        DeletionTombstoneHost,
        PeerPushDeletionGate,
        VideoDeletionHost,
        VideoPlaybackSyncHost,
        VideoDanmakuKeyHost,
        VideoDiscShareHost,
        VideoClipExportHost,
        VideoDiscTitleAudioHost,
        AudiobookDelayHost,
        AudiobookSubtitleHost,
        AudiobookContentRevisionHost,
        VideoSubtitleDefaultHost,
        VideoSubtitleClearHost,
        VideoSidecarSubtitleListHost,
        VideoSidecarAudioListHost,
        InterconnectServiceConfigHost,
        InterconnectProfileHost,
        VideoMetadataHost,
        VideoMetadataOrderingHost,
        TagSyncHost,
        MediaLinkSyncHost,
        HostManifestBodyHost,
        StreamVideoSyncHost,
        OnlineLibrarySyncHost {
  FushiDatabase get _db;
  Directory get _dictionaryResourceRoot;
  SyncAssetPackageService get _packages;
  Future<void> Function() get _refreshDictionaryCache;
  Future<void> Function(Future<void> Function() body) get _runExclusive;
  Future<void> Function(Future<void> Function() body)
  get _runSyncStateExclusive;
  Future<bool> Function() get _isProfileTransferEnabled;
  Future<String> Function() get _exportActiveProfileJson;
  Future<String> Function(String json) get _importProfileJson;
  LibraryOverrideTitleAdopter get _adoptOverrideTitle;
  Future<String?> Function(File epubFile) get _importBookFromFile;
  LibraryPdfBookImporter? get _importPdfBookFromFile;
  LibraryBookDiskCleanup? get _cleanupBookOnDisk;
  List<LocalAudioDbEntry> get _localAudioEntries;
  Directory get _localAudioStagingDir;
  Future<void> Function(LocalAudioPackageContents) get _onLocalAudioImported;
  Directory get _audioDatabaseRoot;
  Future<void> Function(String contentId) get _removeLocalAudioEntry;
  String Function() get _videoSubtitleExplicitLanguage;
  String Function() get _videoDefaultContentLanguage;
  Directory get _uploadedVideoRoot;
  Directory? get _videoCoversDirectory;
  LibraryVideoCoverExtractor? get _extractVideoCover;
  LibraryScrapeControllerResolver? get _scrapeController;
  OnlineMangaHostReader? get _onlineMangaReader;
  OnlineLibraryHostEndpoint get _onlineLibrary;
}

/// 库锁：在互斥里跑 [body]。
typedef LibraryExclusiveRunner =
    Future<void> Function(Future<void> Function() body);

/// 把对端推来的 PDF 原件导入书库，返回落地后的 bookKey。
typedef LibraryPdfBookImporter =
    Future<String?> Function(File pdfFile, String title);

/// 对端删书时清掉 DB 行以外的东西（有声书 / 配对字幕书目录、override 书名与封面）。
typedef LibraryBookDiskCleanup =
    Future<void> Function(EpubBookRow row, String? pairedSrtUid);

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

/// 取本机的视频刮削控制器（此刻没有回 null）。
typedef LibraryScrapeControllerResolver =
    Future<VideoSourceScrapeTaskController?> Function();

/// 用真实 Fushi 库（Drift DB + [SyncAssetPackageService]）实现 host 库服务。
///
/// 库变动经注入的 [runExclusive] 串行（app 传 `runExclusiveWithSync`），
/// 并经 [refreshDictionaryCache] 刷新内存词典缓存。
/// 抽象不直接依赖 AppModel，便于测试用内存 DB 注入。
///
/// ## 装配（架构重构 A3）
///
/// 主构造器的每个参数都是 required、没有缺省值：装配期依赖不齐就构造不出来，没有「接口实现了、
/// 回调却是 null，请求到了才抛 `UnsupportedError`」这种中间态（BUG-2815、BUG-714 都是它）。宿主确实
/// 可以没有的那几样是 required 的 [HostSlot]——装配方必须明说「接了 / 不适用 / 未接」，它们连同
/// 模块表一起列进 `docs/agent/server-parity-gaps.md` 的钩子表：
///
/// | 槽位 | 没接时 |
/// |---|---|
/// | [pdfBookImporter] | 不给 `pdfBooks` 模块，能力位 `liveLibrary.pdfBooks=false`，client 不推 PDF |
/// | [bookDiskCleanup] | 删书只删 DB 行 |
/// | [videoCoverExtractor] | 上传的视频没有封面占位 |
/// | [scrapeController] | 远程刮削的候选回空、重刮回 notPlanned |
/// | [onlineMangaReader] | 只供 host 已下载的章 |
/// | [onlineLibraryParticipant] | 在线书架只当信箱 |
///
/// 守卫见 `local_library_host_assembly_guard_test.dart`：主构造器里出现可空类型或缺省值即红。
class LocalLibraryHostService extends _LocalLibraryHostBase
    with
        _LocalLibraryHostShared,
        _LocalLibraryHostDictionaries,
        _LocalLibraryHostBooks,
        _LocalLibraryHostManga,
        _LocalLibraryHostLocalAudio,
        _LocalLibraryHostAudiobooks,
        _LocalLibraryHostVideos,
        _LocalLibraryHostVideoMetadata,
        _LocalLibraryHostSyncState {
  LocalLibraryHostService({
    required FushiDatabase Function() database,
    required Directory dictionaryResourceRoot,
    required Future<void> Function() refreshDictionaryCache,
    required LibraryExclusiveRunner runExclusive,
    required LibraryExclusiveRunner runSyncStateExclusive,
    required Future<String?> Function(File epubFile) importBookFromFile,
    required LibraryOverrideTitleAdopter adoptOverrideTitle,
    required HostSlot<LibraryPdfBookImporter> pdfBookImporter,
    required HostSlot<LibraryBookDiskCleanup> bookDiskCleanup,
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
    required HostSlot<LibraryVideoCoverExtractor> videoCoverExtractor,
    required HostSlot<LibraryScrapeControllerResolver> scrapeController,
    required HostSlot<OnlineMangaHostReader> onlineMangaReader,
    required HostSlot<OnlineLibraryParticipant> onlineLibraryParticipant,
  }) : this._(
         database: database,
         dictionaryResourceRoot: dictionaryResourceRoot,
         refreshDictionaryCache: refreshDictionaryCache,
         runExclusive: runExclusive,
         runSyncStateExclusive: runSyncStateExclusive,
         importBookFromFile: importBookFromFile,
         adoptOverrideTitle: adoptOverrideTitle,
         pdfBookImporter: pdfBookImporter,
         bookDiskCleanup: bookDiskCleanup,
         localAudioEntries: localAudioEntries,
         localAudioStagingDir: localAudioStagingDir,
         onLocalAudioImported: onLocalAudioImported,
         removeLocalAudioEntry: removeLocalAudioEntry,
         audioDatabaseRoot: audioDatabaseRoot,
         isProfileTransferEnabled: isProfileTransferEnabled,
         exportActiveProfileJson: exportActiveProfileJson,
         importProfileJson: importProfileJson,
         videoSubtitleExplicitLanguage: videoSubtitleExplicitLanguage,
         videoDefaultContentLanguage: videoDefaultContentLanguage,
         uploadedVideoRoot: uploadedVideoRoot,
         videoCoversDirectory: null,
         videoCoverExtractor: videoCoverExtractor,
         scrapeController: scrapeController,
         onlineMangaReader: onlineMangaReader,
         onlineLibraryParticipant: onlineLibraryParticipant,
       );

  /// 测试用：只给用得到的那几样。没给的回调换成到调用时才抛 [UnsupportedError] 的桩（档案传输三样
  /// 缺一即按「开关关着」），没给的目录落到系统临时目录下一个固定的「没装」目录，没给的槽位记
  /// 「测试没装」。生产装配（app 的 `AppModel`、无头端的 `headless_host.dart`）只用主构造器。
  /// 是生成式构造器而不是工厂：测试里有继承本类的计数替身。
  @visibleForTesting
  LocalLibraryHostService.partial({
    required FushiDatabase Function() database,
    required Directory dictionaryResourceRoot,
    required Future<void> Function() refreshDictionaryCache,
    required LibraryExclusiveRunner runExclusive,
    LibraryExclusiveRunner? runSyncStateExclusive,
    Future<String?> Function(File epubFile)? importBookFromFile,
    LibraryPdfBookImporter? importPdfBookFromFile,
    LibraryBookDiskCleanup? cleanupBookOnDisk,
    List<LocalAudioDbEntry> localAudioEntries = const <LocalAudioDbEntry>[],
    List<LocalAudioDbEntry> Function()? localAudioEntriesProvider,
    Directory? localAudioStagingDir,
    Future<void> Function(LocalAudioPackageContents)? onLocalAudioImported,
    Directory? audioDatabaseRoot,
    Future<void> Function(String contentId)? removeLocalAudioEntry,
    Future<bool> Function()? isProfileTransferEnabled,
    Future<String> Function()? exportActiveProfileJson,
    Future<String> Function(String json)? importProfileJson,
    LibraryOverrideTitleAdopter? adoptOverrideTitle,
    String Function()? videoSubtitleExplicitLanguage,
    String Function()? videoDefaultContentLanguage,
    Directory? uploadedVideoRoot,
    Directory? videoCoversDirectory,
    LibraryVideoCoverExtractor? extractVideoCover,
    LibraryScrapeControllerResolver? scrapeController,
    OnlineMangaHostReader? onlineMangaReader,
    OnlineLibraryParticipant? onlineLibraryParticipant,
  }) : this._(
         database: database,
         dictionaryResourceRoot: dictionaryResourceRoot,
         refreshDictionaryCache: refreshDictionaryCache,
         runExclusive: runExclusive,
         runSyncStateExclusive: runSyncStateExclusive ?? runExclusive,
         importBookFromFile:
             importBookFromFile ??
             (File _) => throw UnsupportedError('测试没装 importBookFromFile'),
         adoptOverrideTitle:
             adoptOverrideTitle ??
             ({
               required String bookKey,
               required String title,
               required int updatedAt,
             }) => adoptOverrideTitleInDb(
               database(),
               bookKey: bookKey,
               title: title,
               updatedAt: updatedAt,
             ),
         pdfBookImporter: _partialSlot<LibraryPdfBookImporter>(
           importPdfBookFromFile,
         ),
         bookDiskCleanup: _partialSlot<LibraryBookDiskCleanup>(
           cleanupBookOnDisk,
         ),
         localAudioEntries:
             localAudioEntriesProvider ?? () => localAudioEntries,
         localAudioStagingDir: localAudioStagingDir ?? Directory.systemTemp,
         onLocalAudioImported:
             onLocalAudioImported ??
             (LocalAudioPackageContents _) =>
                 throw UnsupportedError('测试没装 onLocalAudioImported'),
         removeLocalAudioEntry: removeLocalAudioEntry ?? (String _) async {},
         audioDatabaseRoot:
             audioDatabaseRoot ?? _partialUnwiredDir('audiobooks'),
         isProfileTransferEnabled:
             (exportActiveProfileJson != null && importProfileJson != null
                 ? isProfileTransferEnabled
                 : null) ??
             () async => false,
         exportActiveProfileJson:
             exportActiveProfileJson ??
             () => throw UnsupportedError('测试没装 exportActiveProfileJson'),
         importProfileJson:
             importProfileJson ??
             (String _) => throw UnsupportedError('测试没装 importProfileJson'),
         videoSubtitleExplicitLanguage:
             videoSubtitleExplicitLanguage ?? _noVideoSubtitleLanguage,
         videoDefaultContentLanguage:
             videoDefaultContentLanguage ?? _noVideoSubtitleLanguage,
         uploadedVideoRoot:
             uploadedVideoRoot ?? _partialUnwiredDir('remote_videos'),
         videoCoversDirectory: videoCoversDirectory,
         videoCoverExtractor: _partialSlot<LibraryVideoCoverExtractor>(
           extractVideoCover,
         ),
         scrapeController: _partialSlot<LibraryScrapeControllerResolver>(
           scrapeController,
         ),
         onlineMangaReader: _partialSlot<OnlineMangaHostReader>(
           onlineMangaReader,
         ),
         onlineLibraryParticipant: _partialSlot<OnlineLibraryParticipant>(
           onlineLibraryParticipant,
         ),
       );

  LocalLibraryHostService._({
    required FushiDatabase Function() database,
    required Directory dictionaryResourceRoot,
    required Future<void> Function() refreshDictionaryCache,
    required LibraryExclusiveRunner runExclusive,
    required LibraryExclusiveRunner runSyncStateExclusive,
    required Future<String?> Function(File epubFile) importBookFromFile,
    required LibraryOverrideTitleAdopter adoptOverrideTitle,
    required HostSlot<LibraryPdfBookImporter> pdfBookImporter,
    required HostSlot<LibraryBookDiskCleanup> bookDiskCleanup,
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
    required Directory? videoCoversDirectory,
    required HostSlot<LibraryVideoCoverExtractor> videoCoverExtractor,
    required HostSlot<LibraryScrapeControllerResolver> scrapeController,
    required HostSlot<OnlineMangaHostReader> onlineMangaReader,
    required HostSlot<OnlineLibraryParticipant> onlineLibraryParticipant,
  }) : _database = database,
       _dictionaryResourceRoot = dictionaryResourceRoot,
       _packages = SyncAssetPackageService.live(database),
       _refreshDictionaryCache = refreshDictionaryCache,
       _runExclusive = runExclusive,
       _runSyncStateExclusive = runSyncStateExclusive,
       _importBookFromFile = importBookFromFile,
       _adoptOverrideTitle = adoptOverrideTitle,
       _pdfBookImporter = pdfBookImporter,
       _bookDiskCleanup = bookDiskCleanup,
       _localAudioEntriesProvider = localAudioEntries,
       _localAudioStagingDir = localAudioStagingDir,
       _onLocalAudioImported = onLocalAudioImported,
       _removeLocalAudioEntry = removeLocalAudioEntry,
       _audioDatabaseRoot = audioDatabaseRoot,
       _isProfileTransferEnabled = isProfileTransferEnabled,
       _exportActiveProfileJson = exportActiveProfileJson,
       _importProfileJson = importProfileJson,
       _videoSubtitleExplicitLanguage = videoSubtitleExplicitLanguage,
       _videoDefaultContentLanguage = videoDefaultContentLanguage,
       _uploadedVideoRoot = uploadedVideoRoot,
       _videoCoversDirectory = videoCoversDirectory,
       _videoCoverExtractor = videoCoverExtractor,
       _scrapeControllerSlot = scrapeController,
       _onlineMangaReaderSlot = onlineMangaReader,
       _onlineLibraryParticipant = onlineLibraryParticipant,
       _onlineLibrary = OnlineLibraryHostEndpoint(
         database: database,
         runExclusive: runSyncStateExclusive,
         participant: onlineLibraryParticipant.valueOrNull,
       );

  /// 每个请求现取连接，不在构造时绑死：互联 host 起来之后库会换代（切档案 / 恢复备份 / 迁移数据
  /// 目录），绑死的那条连接此后要么已关、要么是旧库。资产包服务与在线书架信箱取的是同一个口。
  final FushiDatabase Function() _database;
  @override
  FushiDatabase get _db => _database();
  @override
  final Directory _dictionaryResourceRoot;
  @override
  final SyncAssetPackageService _packages;
  @override
  final Future<void> Function() _refreshDictionaryCache;
  @override
  final Future<void> Function(Future<void> Function() body) _runExclusive;

  /// 同步状态域（聚合快照折叠 / 合集清单合并 / 对端进度与播放位置的读-比较-写）
  /// 专用的**窄**互斥（BUG-2717）。
  ///
  /// 这两个对端写只是本机 DB 的读-改-写，唯一需要互斥的对象是「同一批表上的其它
  /// 本地 apply 步骤」——包括本机自己作为 client 出站同步时的聚合 / 合集落库。它们
  /// 不该排在 [_runExclusive] 后面：app 里那把是**整个自动同步轮**的互斥，本机跑一轮
  /// （含云备份）动辄几分钟，对端 15s 内拿不到响应头就判超时。
  ///
  /// app 传只包住本地落库步骤的窄锁；出站同步在自己的 apply 步骤上持同一把
  /// （见 AggregateSyncService.localApplyLock）。无头服务端传自己的同步状态锁。
  @override
  final Future<void> Function(Future<void> Function() body)
  _runSyncStateExclusive;

  /// 互联「配置文件」（Profile）搬运的三个依赖（注入回调而不是把 ProfileRepository 的构造依赖
  /// 整条拖进来）。开关是运行时状态，每个请求现读。
  @override
  final Future<bool> Function() _isProfileTransferEnabled;
  @override
  final Future<String> Function() _exportActiveProfileJson;
  @override
  final Future<String> Function(String json) _importProfileJson;

  /// 推送方随书带来的显示名 → host 本机 override（LWW）。app 注入
  /// `ReaderFushiSource.adoptOverrideTitleIfNewer`（要写穿 MediaSource 内存缓存）；
  /// 无头服务端注入只写 DB 的实现（`adoptOverrideTitleInDb`）。
  @override
  final LibraryOverrideTitleAdopter _adoptOverrideTitle;

  /// 书籍导入回调。BUG-1503：返回落地后的真实 bookKey（重名加 `(2)` 后缀会改变派生键），
  /// 供 [importBook] 把推送方随行的显示名挂到正确的书上。
  @override
  final Future<String?> Function(File epubFile) _importBookFromFile;

  /// PDF 书导入（反馈 Jq1_ujHa4t）。[importBook] 嗅探到 PDF 原件时调用，`title` = 推送方 URL 里的
  /// 书名（host 端 bookKey 由它派生，与 EPUB / 漫画同口径）。没接 = 本 host 没有 PDF 引擎（无头
  /// 服务端）：[modules] 不给 `pdfBooks` 模块，能力位据此不对外宣称。
  final HostSlot<LibraryPdfBookImporter> _pdfBookImporter;
  @override
  LibraryPdfBookImporter? get _importPdfBookFromFile =>
      _pdfBookImporter.valueOrNull;

  final HostSlot<LibraryBookDiskCleanup> _bookDiskCleanup;
  final HostSlot<LibraryVideoCoverExtractor> _videoCoverExtractor;
  final HostSlot<LibraryScrapeControllerResolver> _scrapeControllerSlot;
  final HostSlot<OnlineMangaHostReader> _onlineMangaReaderSlot;
  final HostSlot<OnlineLibraryParticipant> _onlineLibraryParticipant;

  /// 本服务的功能模块表：服务器只读它，不对本对象做类型探测（[LibraryHostModules]）。装配期依赖不齐的
  /// 模块不给——目前是 PDF 书导入（要 PDF 引擎）。宿主可以不给的那几样依赖一并列进去，钩子表里看得到。
  @override
  late final LibraryHostModules modules = LibraryHostModules(
    library: this,
    hostDependencies: <HostSlotEntry>[
      HostSlotEntry('library.deps.bookDiskCleanup', _bookDiskCleanup),
      HostSlotEntry('library.deps.videoCoverExtractor', _videoCoverExtractor),
      HostSlotEntry('library.deps.scrapeController', _scrapeControllerSlot),
      HostSlotEntry('library.deps.onlineMangaReader', _onlineMangaReaderSlot),
      HostSlotEntry(
        'library.deps.onlineLibraryParticipant',
        _onlineLibraryParticipant,
      ),
    ],
    bookProgressBatch: HostProvided<BookProgressBatchHost>(this),
    manga: HostProvided<MangaLibraryHost>(this),
    mangaChapterProgress: HostProvided<MangaChapterProgressHost>(this),
    livePositionWrite: HostProvided<LivePositionWriteHost>(this),
    pdfBooks: _pdfBookImporter.map<PdfBookImportHost>(
      (LibraryPdfBookImporter _) => this,
    ),
    tombstones: HostProvided<DeletionTombstoneHost>(this),
    peerPushDeletionGate: HostProvided<PeerPushDeletionGate>(this),
    videoDeletion: HostProvided<VideoDeletionHost>(this),
    videoPlaybackSync: HostProvided<VideoPlaybackSyncHost>(this),
    videoDanmakuKey: HostProvided<VideoDanmakuKeyHost>(this),
    discShare: HostProvided<VideoDiscShareHost>(this),
    videoClipExport: HostProvided<VideoClipExportHost>(this),
    videoDiscTitleAudio: HostProvided<VideoDiscTitleAudioHost>(this),
    audiobookDelay: HostProvided<AudiobookDelayHost>(this),
    audiobookSubtitles: HostProvided<AudiobookSubtitleHost>(this),
    audiobookContentRevision: HostProvided<AudiobookContentRevisionHost>(this),
    videoSubtitleDefault: HostProvided<VideoSubtitleDefaultHost>(this),
    videoSubtitleClear: HostProvided<VideoSubtitleClearHost>(this),
    videoSidecarSubtitles: HostProvided<VideoSidecarSubtitleListHost>(this),
    videoSidecarAudio: HostProvided<VideoSidecarAudioListHost>(this),
    serviceConfig: HostProvided<InterconnectServiceConfigHost>(this),
    profile: HostProvided<InterconnectProfileHost>(this),
    videoMetadata: HostProvided<VideoMetadataHost>(this),
    videoMetadataOrdering: HostProvided<VideoMetadataOrderingHost>(this),
    tags: HostProvided<TagSyncHost>(this),
    mediaLinks: HostProvided<MediaLinkSyncHost>(this),
    manifestBodies: HostProvided<HostManifestBodyHost>(this),
    streamVideos: HostProvided<StreamVideoSyncHost>(this),
    onlineItems: HostProvided<OnlineLibrarySyncHost>(this),
  );

  /// 书籍磁盘清理回调（没接时只执行 DB 删除，跳过 AudiobookStorage/SrtBook 清理）。
  /// 删行成功后才调；`pairedSrtUid` 是删行前取到的配对字幕书 uid（没有为 null）。
  /// app 传 `ReaderFushiSource.cleanupBookFilesForHostDelete`。
  @override
  LibraryBookDiskCleanup? get _cleanupBookOnDisk =>
      _bookDiskCleanup.valueOrNull;

  // ── 本地音频（T3.1）──────────────────────────────────────────────────────

  /// 当前已注册的本地音频来源列表，**每次现读**（BUG-2815：host 服务在互联启动时只构造一次，
  /// 传快照会让之后新增 / 删除的库在清单与导出里都看不见）。
  @override
  List<LocalAudioDbEntry> get _localAudioEntries =>
      _localAudioEntriesProvider();

  final List<LocalAudioDbEntry> Function() _localAudioEntriesProvider;

  /// importLocalAudio 解包用临时目录。
  @override
  final Directory _localAudioStagingDir;

  /// 本地音频包解包后的注册回调。app 传 AppModel.importSyncedLocalAudioDb，服务端传
  /// `LocalAudioLibraryStore.importPackage`。
  @override
  final Future<void> Function(LocalAudioPackageContents) _onLocalAudioImported;

  // ── 有声书（T3.1）────────────────────────────────────────────────────────

  /// importAudiobook 音频文件落盘根目录。
  @override
  final Directory _audioDatabaseRoot;

  /// deleteLocalAudio 回调。参数是要删的库的**内容身份**（HBK-AUDIT-022：不再按显示名删），
  /// 回调删掉所有身份等于它的登记。app 传 AppModel 的实现，服务端传 `LocalAudioLibraryStore.remove`。
  @override
  final Future<void> Function(String contentId) _removeLocalAudioEntry;

  // ── 视频（P4-1）──────────────────────────────────────────────────────────────

  /// 全局显式字幕语言（现读，空串 = 没设）。每个视频挑 sidecar 的目标语言按
  /// `resolveVideoSubtitleLanguageTarget` 逐个解析（合集系列字幕语言 > 本项 > 本视频
  /// 语言 > 刮削原语言 > [_videoDefaultContentLanguage]），不再是一个全库固定的码。
  @override
  final String Function() _videoSubtitleExplicitLanguage;

  /// 全局默认内容语言（现读，空串 = 没设）。
  @override
  final String Function() _videoDefaultContentLanguage;

  /// client→host 上传视频的落盘根目录。生产传 `<documents>/remote_videos`
  /// （[AppPaths.remoteVideosDirectory] 同目录，与 client 下载远端视频落点一致）。
  @override
  final Directory _uploadedVideoRoot;

  /// 封面目录的测试缝；生产恒为 null（用 `VideoStorage.coversDir()`）。
  @override
  final Directory? _videoCoversDirectory;

  /// 上传视频后的封面抽取回调（best-effort；没接时上传的视频无封面占位）。
  /// 生产传 `extractVideoCover`（桌面 ffmpeg 抽帧；移动端无 ffmpeg 返 null 留空占位）。
  @override
  LibraryVideoCoverExtractor? get _extractVideoCover =>
      _videoCoverExtractor.valueOrNull;

  /// 7a 远程刮削用的 host 刮削控制器解析器。控制器归 UI 层（HomePage）
  /// 持有并按偏好重建，host 不自造第二个协调器（两个协调器会各自抢
  /// `VideoScrapeOperationGate`），只在请求到来时取一次。没接 / 解析出 null →
  /// candidates 回空、scrape 回 notPlanned。
  @override
  LibraryScrapeControllerResolver? get _scrapeController =>
      _scrapeControllerSlot.valueOrNull;

  /// 在线漫画按需取页（app 装配；没接 = 只供 host 已下载的章，无头服务端即此）。
  @override
  OnlineMangaHostReader? get _onlineMangaReader =>
      _onlineMangaReaderSlot.valueOrNull;

  /// 在线源条目清单（拍板台 mY5VWg1nD-）：信箱恒有；app 装配传参与方
  /// （`onlineLibraryParticipant`），无头服务端不传、只当信箱。
  @override
  final OnlineLibraryHostEndpoint _onlineLibrary;
}

/// 跨域共享的查询 helper（书 / 视频 / 有声书都用）：主合集归属一趟映射、可导出有声书键集。
/// 方法逐字搬自 LocalLibraryHostService；各域 mixin 以 `on _LocalLibraryHostBase, _LocalLibraryHostShared` 取用。
mixin _LocalLibraryHostShared on _LocalLibraryHostBase {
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
  Future<Set<String>> _srtBackedAudiobookKeys() async {
    // 一趟取 SrtBooks 的 bookKey 集合（与逐条 getSrtBookByBookKey 同判据：该 bookKey
    // 有任一 SrtBooks 行），不再按有声书逐本查。
    final Set<String> srtBookKeys = <String>{
      for (final SrtBookRow s in await _db.getAllSrtBooks()) s.bookKey,
    };
    return <String>{
      for (final AudiobookRow r in await _db.getAllAudiobooks())
        if (srtBookKeys.contains(r.bookKey)) r.bookKey,
    };
  }

  /// 独立字幕书由 cue 生成的正文 EPUB 的 bookKey（BUG-4197）。[listBooks] 给这些
  /// 书标 `subtitleBookBody`：那本字幕书走有声书清单（按 uid），正文由收端按 cue
  /// 再生成，不是一本单独可下的书。
  Future<Set<String>> _standaloneSubtitleBodyKeys() async {
    final Set<String> audiobookKeys = <String>{
      for (final AudiobookRow r in await _db.getAllAudiobooks()) r.bookKey,
    };
    return <String>{
      for (final SrtBookRow s in await _db.getAllSrtBooks())
        if (srtBookHasGeneratedBody(uid: s.uid, bookKey: s.bookKey) &&
            isStandaloneSubtitleBook(
              uid: s.uid,
              bookKey: s.bookKey,
              audiobookKeys: audiobookKeys,
            ))
          s.bookKey,
    };
  }
}
