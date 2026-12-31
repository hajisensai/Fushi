/// 互联 host 的**测试装配夹具**：三个包（fushi_engine / fushi_server / fushi）的测试共用。
///
/// 生产装配只有逐个明说的主构造器（`FushiHostAssembly`、`LocalLibraryHostService`、`FushiSyncServer`）。
/// 测试只关心其中几样，这里按「只给用得到的」补齐其余：没给的服务 / 钩子记成 `测试没装` 的槽位，没给的
/// 回调是到调用时才抛 [UnsupportedError] 的桩，没给的目录是**每次调用各不相同**、用到才会被创建的临时
/// 路径（测试之间不共用落点）。这些便利形状只存在于测试目录，`lib` 里没有对应的入口
/// （守卫 `host_assembly_shape_guard_test.dart`）。
///
/// 钩子在 server 构造时定死：要换钩子就传一个闭包（闭包里读测试自己的可变变量），或者重建 server。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/sync/optional_host_modules.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine_routes.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_module.dart';
import 'package:fushi_engine/sync/downloads/host_download_routes.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/host/engine_music_library_host.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart'
    show VideoSourceScrapeTaskController;
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/models/local_audio_db_entry.dart';
import 'package:fushi_engine/sync/device_backup_scope.dart'
    show kDeviceBackupQuotaBytes;
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/extension_popup_appearance.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/override_title_db.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/video/video_source_fingerprint.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/bluray_clip_relay_pool.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_manga_ocr_host.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/fushi_screen_ocr_host.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_service.dart';
import 'package:fushi_engine/sync/graphic_subtitle_track_export.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/sync/host_manifest_bodies.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:fushi_engine/sync/interconnect_leaderboard_link.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi_engine/sync/online_manga_host_reader.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_module.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
import 'package:fushi_engine/sync/video_remote_service.dart';

const String kTestNotWired = '测试没装';

HostSlot<T> testSlot<T extends Object>(T? value) => value == null
    ? HostNotApplicable<T>(kTestNotWired)
    : HostProvided<T>(value);

/// 测试替身的模块表：按替身实现了哪些可选接口探测（没实现的记「测试替身没实现」）。真实的
/// [LocalLibraryHostService] 不走探测，用它自己按装配期依赖给出的那张表。
LibraryHostModules probeLibraryModules(FushiLibraryHostService library) =>
    library is LocalLibraryHostService ? library.modules : _probed(library);

LibraryHostModules _probed(FushiLibraryHostService library) =>
    LibraryHostModules(
      library: library,
      generation: const _FakeLibraryGeneration(),
      hostDependencies: const <HostSlotEntry>[],
      bookProgressBatch: _probe<BookProgressBatchHost>(library),
      manga: _probe<MangaLibraryHost>(library),
      mangaChapterProgress: _probe<MangaChapterProgressHost>(library),
      livePositionWrite: _probe<LivePositionWriteHost>(library),
      progressOnly: _probe<ProgressOnlyHost>(library),
      progressOnlyMangaChapters: _probe<ProgressOnlyMangaChapterHost>(library),
      pdfBooks: _probe<PdfBookImportHost>(library),
      tombstones: _probe<DeletionTombstoneHost>(library),
      peerPushDeletionGate: _probe<PeerPushDeletionGate>(library),
      videoDeletion: _probe<VideoDeletionHost>(library),
      videoPlaybackSync: _probe<VideoPlaybackSyncHost>(library),
      videoDanmakuKey: _probe<VideoDanmakuKeyHost>(library),
      videoLocalFiles: _probe<VideoLocalFilesHost>(library),
      discShare: _probe<VideoDiscShareHost>(library),
      videoClipExport: _probe<VideoClipExportHost>(library),
      videoDiscTitleAudio: _probe<VideoDiscTitleAudioHost>(library),
      audiobookDelay: _probe<AudiobookDelayHost>(library),
      audiobookSubtitles: _probe<AudiobookSubtitleHost>(library),
      audiobookContentRevision: _probe<AudiobookContentRevisionHost>(library),
      audiobookPartialPackage: _probe<AudiobookPartialPackageHost>(library),
      videoSubtitleDefault: _probe<VideoSubtitleDefaultHost>(library),
      videoSubtitleClear: _probe<VideoSubtitleClearHost>(library),
      videoSidecarSubtitles: _probe<VideoSidecarSubtitleListHost>(library),
      videoSidecarAudio: _probe<VideoSidecarAudioListHost>(library),
      serviceConfig: _probe<InterconnectServiceConfigHost>(library),
      profile: _probe<InterconnectProfileHost>(library),
      videoMetadata: _probe<VideoMetadataHost>(library),
      videoMetadataOrdering: _probe<VideoMetadataOrderingHost>(library),
      tags: _probe<TagSyncHost>(library),
      mediaLinks: _probe<MediaLinkSyncHost>(library),
      bookFinishMarks: _probe<BookFinishMarkSyncHost>(library),
      noticeStates: _probe<NoticeStateSyncHost>(library),
      videoArchiveMarks: _probe<VideoArchiveMarkSyncHost>(library),
      manifestBodies: _probe<HostManifestBodyHost>(library),
      streamVideos: _probe<StreamVideoSyncHost>(library),
      onlineItems: _probe<OnlineLibrarySyncHost>(library),
    );

const String _kNotOnFake = '测试替身没实现';

/// 测试替身背后没有库连接：身份恒定、从不换代。
final class _FakeLibraryGeneration implements LibraryGeneration {
  const _FakeLibraryGeneration();

  @override
  Object get connectionIdentity => this;
}

HostSlot<T> _probe<T extends Object>(FushiLibraryHostService library) =>
    switch (library) {
      final T module => HostProvided<T>(module),
      _ => HostNotApplicable<T>(_kNotOnFake),
    };

/// 只给用得到的那几样的 [FushiHostAssembly]，其余一律记「测试没装」。
FushiHostAssembly partialHostAssembly({
  FushiRemoteLookupService? remoteLookupService,
  FushiRemoteMiningService? miningService,
  FushiRemoteHistoryService? historyService,
  FushiLibraryHostService? libraryService,
  LibraryHostModules? libraryModules,
  MangaOcrHostJobManager? mangaOcrJobs,
  ScreenOcrHost? screenOcr,
  HostJobManager? hostJobs,
  HostSubscriptionHost? subscriptions,
  HostDownloadHost? downloads,
  HostTorrentEngine? torrentEngine,
  HostAssistantProvider? assistant,
  EngineMusicLibraryHost? musicLibrary,
  FushiRemoteGameStreamService? gameStreamService,
  VideoRemoteService? videoRemoteService,
  PrefStore? prefs,
  HostDictionaryMediaProvider? dictionaryMediaProvider,
  HostDictionaryStylesProvider? dictionaryStylesProvider,
  ExtensionPopupAppearance? extensionPopupAppearance,
  HostPairApproval? onPairRequest,
  HostPairPinSupplier? onPairPinGenerated,
  HostLanRequiresPin? lanRequiresPinProvider,
  HostTrustedProxies? trustedProxiesProvider,
  HostPairSessionResolved? onPairSessionResolved,
  HostPeerPaired? onPeerPaired,
  HostPairedPeerTokens? pairedPeerTokensProvider,
  HostPairedPeerCredentials? pairedPeerCredentialsProvider,
  HostClientWrite? onClientWrite,
  HostClientUpload? onClientUpload,
  HostSrsSync2Joined? srsSync2Joined,
  HostSrsRemoteStore? srsRemoteStoreProvider,
  InterconnectLeaderboardLinkHost? leaderboardLinkHost,
  InterconnectSourceShareHost? sourceShareHost,
  InterconnectPluginRelayHost? pluginRelayHost,
  HostAiRelaySettings? aiRelaySettings,
  HostAiRelayClientFactory? aiRelayClientFactory,
  String? hostId,
  VideoSubtitleBackfillRunner? videoSubtitleBackfill,
  GraphicSubtitleTrackExporter? graphicSubtitleTrackExporter,
  HostSelfUpdater? hostSelfUpdater,
  RemoteDebugHost? remoteDebug,
  HostPublicUrls? publicUrlsProvider,
  HostExtraAddresses? extraAddressesProvider,
  bool loopbackPeerIsLan = true,
  bool pinApprovalIsManual = true,
  List<InterconnectHostModule> modules = const <InterconnectHostModule>[],
}) => FushiHostAssembly(
  remoteLookupService: testSlot<FushiRemoteLookupService>(remoteLookupService),
  miningService: testSlot<FushiRemoteMiningService>(miningService),
  historyService: testSlot<FushiRemoteHistoryService>(historyService),
  library: testSlot<LibraryHostModules>(
    libraryModules ??
        (libraryService == null ? null : probeLibraryModules(libraryService)),
  ),
  mangaOcrJobs: testSlot<MangaOcrHostJobManager>(mangaOcrJobs),
  screenOcr: testSlot<ScreenOcrHost>(screenOcr),
  hostJobs: testSlot<HostJobManager>(hostJobs),
  subscriptions: testSlot<InterconnectHostModule>(
    subscriptions == null
        ? null
        : HostSubscriptionsInterconnectModule(subscriptions),
  ),
  downloads: testSlot<InterconnectHostModule>(
    downloads == null ? null : HostDownloadsInterconnectModule(downloads),
  ),
  torrentEngine: testSlot<PeerTorrentEngineModuleFactory>(
    torrentEngine == null
        ? null
        : HostTorrentEngineInterconnectModule.factoryFor(torrentEngine),
  ),
  assistant: testSlot<HostAssistantProvider>(assistant),
  musicLibrary: testSlot<EngineMusicLibraryHost>(musicLibrary),
  gameStreamService: testSlot<FushiRemoteGameStreamService>(gameStreamService),
  videoRemoteService: testSlot<VideoRemoteService>(videoRemoteService),
  prefs: testSlot<PrefStore>(prefs),
  dictionaryMediaProvider: testSlot<HostDictionaryMediaProvider>(
    dictionaryMediaProvider,
  ),
  dictionaryStylesProvider: testSlot<HostDictionaryStylesProvider>(
    dictionaryStylesProvider,
  ),
  extensionPopupAppearance: testSlot<ExtensionPopupAppearance>(
    extensionPopupAppearance,
  ),
  onPairRequest: testSlot<HostPairApproval>(onPairRequest),
  onPairPinGenerated: testSlot<HostPairPinSupplier>(onPairPinGenerated),
  lanRequiresPinProvider: testSlot<HostLanRequiresPin>(lanRequiresPinProvider),
  trustedProxiesProvider: testSlot<HostTrustedProxies>(trustedProxiesProvider),
  onPairSessionResolved: testSlot<HostPairSessionResolved>(
    onPairSessionResolved,
  ),
  onPeerPaired: testSlot<HostPeerPaired>(onPeerPaired),
  pairedPeerTokensProvider: testSlot<HostPairedPeerTokens>(
    pairedPeerTokensProvider,
  ),
  pairedPeerCredentialsProvider: testSlot<HostPairedPeerCredentials>(
    pairedPeerCredentialsProvider,
  ),
  onClientWrite: testSlot<HostClientWrite>(onClientWrite),
  onClientUpload: testSlot<HostClientUpload>(onClientUpload),
  srsSync2Joined: testSlot<HostSrsSync2Joined>(srsSync2Joined),
  srsRemoteStoreProvider: testSlot<HostSrsRemoteStore>(srsRemoteStoreProvider),
  leaderboardLinkHost: testSlot<InterconnectLeaderboardLinkHost>(
    leaderboardLinkHost,
  ),
  sourceShareHost: testSlot<InterconnectSourceShareHost>(sourceShareHost),
  pluginRelayHost: testSlot<InterconnectPluginRelayHost>(pluginRelayHost),
  aiRelaySettings: testSlot<HostAiRelaySettings>(aiRelaySettings),
  aiRelayClientFactory: testSlot<HostAiRelayClientFactory>(
    aiRelayClientFactory,
  ),
  hostId: testSlot<String>(hostId),
  videoSubtitleBackfill: testSlot<VideoSubtitleBackfillRunner>(
    videoSubtitleBackfill,
  ),
  graphicSubtitleTrackExporter: testSlot<GraphicSubtitleTrackExporter>(
    graphicSubtitleTrackExporter,
  ),
  hostSelfUpdater: testSlot<HostSelfUpdater>(hostSelfUpdater),
  remoteDebug: testSlot<RemoteDebugHost>(remoteDebug),
  publicUrlsProvider: testSlot<HostPublicUrls>(publicUrlsProvider),
  extraAddressesProvider: testSlot<HostExtraAddresses>(extraAddressesProvider),
  loopbackPeerIsLan: loopbackPeerIsLan,
  pinApprovalIsManual: pinApprovalIsManual,
  modules: modules,
);

/// 只给用得到的服务 / 钩子的 [FushiSyncServer]，监听范围默认只回环。
FushiSyncServer partialSyncServer({
  required String syncDataDir,
  required int port,
  required String token,
  bool allowLan = false,
  FushiListenScope? listenScope,
  FushiRemoteLookupService? remoteLookupService,
  FushiRemoteMiningService? miningService,
  FushiRemoteHistoryService? historyService,
  FushiLibraryHostService? libraryService,
  LibraryHostModules? libraryModules,
  MangaOcrHostJobManager? mangaOcrJobs,
  ScreenOcrHost? screenOcr,
  HostJobManager? hostJobs,
  HostSubscriptionHost? subscriptions,
  HostDownloadHost? downloads,
  HostTorrentEngine? torrentEngine,
  HostAssistantProvider? assistant,
  EngineMusicLibraryHost? musicLibrary,
  PrefStore? prefs,
  HostDictionaryMediaProvider? dictionaryMediaProvider,
  HostDictionaryStylesProvider? dictionaryStylesProvider,
  ExtensionPopupAppearance? extensionPopupAppearance,
  FushiRemoteGameStreamService? gameStreamService,
  VideoRemoteService? videoRemoteService,
  HostPairApproval? onPairRequest,
  HostPairPinSupplier? onPairPinGenerated,
  HostLanRequiresPin? lanRequiresPinProvider,
  HostTrustedProxies? trustedProxiesProvider,
  HostPairSessionResolved? onPairSessionResolved,
  HostPeerPaired? onPeerPaired,
  HostClientWrite? onClientWrite,
  HostClientUpload? onClientUpload,
  HostSrsSync2Joined? srsSync2Joined,
  HostPairedPeerTokens? pairedPeerTokensProvider,
  HostPairedPeerCredentials? pairedPeerCredentialsProvider,
  InterconnectLeaderboardLinkHost? leaderboardLinkHost,
  InterconnectSourceShareHost? sourceShareHost,
  InterconnectPluginRelayHost? pluginRelayHost,
  HostSrsRemoteStore? srsRemoteStoreProvider,
  HostAiRelaySettings? aiRelaySettings,
  HostAiRelayClientFactory? aiRelayClientFactory,
  String? hostId,
  VideoSubtitleBackfillRunner? videoSubtitleBackfill,
  GraphicSubtitleTrackExporter? graphicSubtitleTrackExporter,
  HostSelfUpdater? hostSelfUpdater,
  RemoteDebugHost? remoteDebug,
  HostPublicUrls? publicUrlsProvider,
  HostExtraAddresses? extraAddressesProvider,
  bool loopbackPeerIsLan = true,
  bool pinApprovalIsManual = true,
  List<InterconnectHostModule> modules = const <InterconnectHostModule>[],
  SecurityContext? securityContext,
  String? hostFingerprint,
  String? deviceName,
  DateTime Function()? now,
  BlurayClipRelayPool? blurayClipRelays,
  Duration videoFingerprintWarmDelay = const Duration(minutes: 1),
  VideoSourceFingerprint? videoFingerprints,
  Future<List<NetworkInterface>> Function()? interfaceLister,
  int deviceBackupQuotaBytes = kDeviceBackupQuotaBytes,
}) => FushiSyncServer(
  syncDataDir: syncDataDir,
  port: port,
  token: token,
  listenScope:
      listenScope ??
      (allowLan
          ? const FushiListenScope.lan()
          : const FushiListenScope.loopbackV4()),
  host: partialHostAssembly(
    remoteLookupService: remoteLookupService,
    miningService: miningService,
    historyService: historyService,
    libraryService: libraryService,
    libraryModules: libraryModules,
    mangaOcrJobs: mangaOcrJobs,
    screenOcr: screenOcr,
    hostJobs: hostJobs,
    subscriptions: subscriptions,
    downloads: downloads,
    torrentEngine: torrentEngine,
    assistant: assistant,
    musicLibrary: musicLibrary,
    prefs: prefs,
    dictionaryMediaProvider: dictionaryMediaProvider,
    dictionaryStylesProvider: dictionaryStylesProvider,
    extensionPopupAppearance: extensionPopupAppearance,
    gameStreamService: gameStreamService,
    videoRemoteService: videoRemoteService,
    onPairRequest: onPairRequest,
    onPairPinGenerated: onPairPinGenerated,
    lanRequiresPinProvider: lanRequiresPinProvider,
    trustedProxiesProvider: trustedProxiesProvider,
    onPairSessionResolved: onPairSessionResolved,
    onPeerPaired: onPeerPaired,
    onClientWrite: onClientWrite,
    onClientUpload: onClientUpload,
    srsSync2Joined: srsSync2Joined,
    pairedPeerTokensProvider: pairedPeerTokensProvider,
    pairedPeerCredentialsProvider: pairedPeerCredentialsProvider,
    leaderboardLinkHost: leaderboardLinkHost,
    sourceShareHost: sourceShareHost,
    pluginRelayHost: pluginRelayHost,
    srsRemoteStoreProvider: srsRemoteStoreProvider,
    aiRelaySettings: aiRelaySettings,
    aiRelayClientFactory: aiRelayClientFactory,
    hostId: hostId,
    videoSubtitleBackfill: videoSubtitleBackfill,
    graphicSubtitleTrackExporter: graphicSubtitleTrackExporter,
    hostSelfUpdater: hostSelfUpdater,
    remoteDebug: remoteDebug,
    publicUrlsProvider: publicUrlsProvider,
    extraAddressesProvider: extraAddressesProvider,
    loopbackPeerIsLan: loopbackPeerIsLan,
    pinApprovalIsManual: pinApprovalIsManual,
    modules: modules,
  ),
  transport: securityContext == null
      ? const FushiHostPlainHttp()
      : FushiHostHttps(
          securityContext: securityContext,
          // 真实宿主的指纹恒随证书来；只给了证书的测试拿一个固定的。
          fingerprint: hostFingerprint ?? 'te:st',
        ),
  deviceName: deviceName ?? '',
  internals: FushiHostInternals(
    now: now ?? DateTime.now,
    blurayClipRelays: blurayClipRelays ?? BlurayClipRelayPool(),
    videoFingerprints: videoFingerprints ?? VideoSourceFingerprint.instance,
    videoFingerprintWarmDelay: videoFingerprintWarmDelay,
    listNetworkInterfaces:
        interfaceLister ??
        FushiHostInternals.production().listNetworkInterfaces,
    deviceBackupQuotaBytes: deviceBackupQuotaBytes,
  ),
);

int _unwiredSeq = 0;

/// 没给的目录：每次调用一个新路径，不创建——被测代码真写进去才会出现。
Directory _unwiredDir(String name) => Directory(
  p.join(
    Directory.systemTemp.path,
    'fushi_library_host_test_${pid}_${_unwiredSeq++}',
    name,
  ),
);

/// 只给用得到的那几样的 [LocalLibraryHostService]（真实实现 + 测试桩依赖）。没给的回调换成到调用时才
/// 抛 [UnsupportedError] 的桩（档案传输三样缺一即按「开关关着」），没给的槽位记「测试没装」。
LocalLibraryHostService partialLibraryHost({
  required FushiDatabase Function() database,
  required Directory dictionaryResourceRoot,
  required Future<void> Function() refreshDictionaryCache,
  required LibraryExclusiveRunner runExclusive,
  LibraryExclusiveRunner? runSyncStateExclusive,
  LibraryBookImporter? importBookFromFile,
  LibraryPdfBookImporter? importPdfBookFromFile,
  LibraryBookDiskCleanup? cleanupBookOnDisk,
  LibraryDictionaryDeletedCleanup? dictionaryDeletedCleanup,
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
}) => LocalLibraryHostService(
  database: database,
  dictionaryResourceRoot: dictionaryResourceRoot,
  refreshDictionaryCache: refreshDictionaryCache,
  runExclusive: runExclusive,
  runSyncStateExclusive: runSyncStateExclusive ?? runExclusive,
  importBookFromFile:
      importBookFromFile ??
      (File _, {String? title}) =>
          throw UnsupportedError('测试没装 importBookFromFile'),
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
  hostDependencies: LibraryHostDependencies(
    pdfBookImporter: testSlot<LibraryPdfBookImporter>(importPdfBookFromFile),
    bookDiskCleanup: testSlot<LibraryBookDiskCleanup>(cleanupBookOnDisk),
    dictionaryDeletedCleanup: testSlot<LibraryDictionaryDeletedCleanup>(
      dictionaryDeletedCleanup,
    ),
    onlineMangaReader: testSlot<OnlineMangaHostReader>(onlineMangaReader),
    onlineLibraryParticipant: testSlot<OnlineLibraryParticipant>(
      onlineLibraryParticipant,
    ),
  ),
  localAudioEntries: localAudioEntriesProvider ?? () => localAudioEntries,
  localAudioStagingDir: localAudioStagingDir ?? Directory.systemTemp,
  onLocalAudioImported:
      onLocalAudioImported ??
      (LocalAudioPackageContents _) =>
          throw UnsupportedError('测试没装 onLocalAudioImported'),
  removeLocalAudioEntry: removeLocalAudioEntry ?? (String _) async {},
  audioDatabaseRoot: audioDatabaseRoot ?? _unwiredDir('audiobooks'),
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
  videoSubtitleExplicitLanguage: videoSubtitleExplicitLanguage ?? () => '',
  videoDefaultContentLanguage: videoDefaultContentLanguage ?? () => '',
  uploadedVideoRoot: uploadedVideoRoot ?? _unwiredDir('remote_videos'),
  videoCoversDirectory: videoCoversDirectory == null
      ? VideoStorage.coversDir
      : () async => videoCoversDirectory,
  videoCoverExtractor:
      extractVideoCover ??
      ({required String videoPath, required String bookUid}) async => null,
  scrapeController:
      scrapeController ?? () async => null as VideoSourceScrapeTaskController?,
);

/// [base] 换掉个别模块后的模块表（测试给真实库服务的某个模块套一层计数 / 闸门替身用）。
LibraryHostModules replaceLibraryModules(
  LibraryHostModules base, {
  FushiLibraryHostService? library,
  HostSlot<LivePositionWriteHost>? livePositionWrite,
  HostSlot<HostManifestBodyHost>? manifestBodies,
}) => LibraryHostModules(
  library: library ?? base.library,
  generation: base.generation,
  hostDependencies: base.hostDependencies,
  bookProgressBatch: base.bookProgressBatch,
  manga: base.manga,
  mangaChapterProgress: base.mangaChapterProgress,
  livePositionWrite: livePositionWrite ?? base.livePositionWrite,
  progressOnly: base.progressOnly,
  progressOnlyMangaChapters: base.progressOnlyMangaChapters,
  pdfBooks: base.pdfBooks,
  tombstones: base.tombstones,
  peerPushDeletionGate: base.peerPushDeletionGate,
  videoDeletion: base.videoDeletion,
  videoPlaybackSync: base.videoPlaybackSync,
  videoDanmakuKey: base.videoDanmakuKey,
  videoLocalFiles: base.videoLocalFiles,
  discShare: base.discShare,
  videoClipExport: base.videoClipExport,
  videoDiscTitleAudio: base.videoDiscTitleAudio,
  audiobookDelay: base.audiobookDelay,
  audiobookSubtitles: base.audiobookSubtitles,
  audiobookContentRevision: base.audiobookContentRevision,
  audiobookPartialPackage: base.audiobookPartialPackage,
  videoSubtitleDefault: base.videoSubtitleDefault,
  videoSubtitleClear: base.videoSubtitleClear,
  videoSidecarSubtitles: base.videoSidecarSubtitles,
  videoSidecarAudio: base.videoSidecarAudio,
  serviceConfig: base.serviceConfig,
  profile: base.profile,
  videoMetadata: base.videoMetadata,
  videoMetadataOrdering: base.videoMetadataOrdering,
  tags: base.tags,
  mediaLinks: base.mediaLinks,
  bookFinishMarks: base.bookFinishMarks,
  noticeStates: base.noticeStates,
  videoArchiveMarks: base.videoArchiveMarks,
  manifestBodies: manifestBodies ?? base.manifestBodies,
  streamVideos: base.streamVideos,
  onlineItems: base.onlineItems,
);

/// 把主契约的每个方法原样转给 [inner] 的替身骨架：测试继承它、只覆盖要计数 / 挂住的那几个方法。
class DelegatingLibraryHostService implements FushiLibraryHostService {
  DelegatingLibraryHostService(this.inner);

  final FushiLibraryHostService inner;

  @override
  Future<List<RemoteDictionaryInfo>> listDictionaries() =>
      inner.listDictionaries();

  @override
  Future<File> exportDictionary(String name) => inner.exportDictionary(name);

  @override
  Future<void> importDictionary(File packageFile) =>
      inner.importDictionary(packageFile);

  @override
  Future<void> deleteDictionary(String name) => inner.deleteDictionary(name);

  @override
  Future<List<RemoteBookInfo>> listBooks() => inner.listBooks();

  @override
  Future<File> exportBook(String title) => inner.exportBook(title);

  @override
  Future<void> importBook(
    File epubFile, {
    String? title,
    String? displayTitle,
    int displayTitleAt = 0,
  }) => inner.importBook(
    epubFile,
    title: title,
    displayTitle: displayTitle,
    displayTitleAt: displayTitleAt,
  );

  @override
  Future<void> deleteBook(String title) => inner.deleteBook(title);

  @override
  Future<RemoteBookProgress> getBookProgress(String bookKey) =>
      inner.getBookProgress(bookKey);

  @override
  Future<void> putBookProgress(String bookKey, RemoteBookProgress progress) =>
      inner.putBookProgress(bookKey, progress);

  @override
  Future<String?> bookCoverPath(String id) => inner.bookCoverPath(id);

  @override
  Future<List<RemoteLocalAudioInfo>> listLocalAudio() => inner.listLocalAudio();

  @override
  Future<File> exportLocalAudio(String key) => inner.exportLocalAudio(key);

  @override
  Future<void> importLocalAudio(File packageFile) =>
      inner.importLocalAudio(packageFile);

  @override
  Future<void> deleteLocalAudio(String key) => inner.deleteLocalAudio(key);

  @override
  Future<List<RemoteAudiobookInfo>> listAudiobooks() => inner.listAudiobooks();

  @override
  Future<File> exportAudiobook(String bookKey) =>
      inner.exportAudiobook(bookKey);

  @override
  Future<bool> audiobookExists(String bookKey) =>
      inner.audiobookExists(bookKey);

  @override
  Future<void> importAudiobook(File packageFile, {String? bookKeyOverride}) =>
      inner.importAudiobook(packageFile, bookKeyOverride: bookKeyOverride);

  @override
  Future<void> deleteAudiobook(String bookKey) =>
      inner.deleteAudiobook(bookKey);

  @override
  Future<({int positionMs, int updatedAtMs})> getAudiobookPosition(
    String bookKey,
  ) => inner.getAudiobookPosition(bookKey);

  @override
  Future<void> putAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  ) => inner.putAudiobookPosition(bookKey, positionMs, updatedAtMs);

  @override
  Future<List<RemoteVideoInfo>> listVideos() => inner.listVideos();

  @override
  Future<bool> videoExists(String id, {int episodeIndex = 0}) =>
      inner.videoExists(id, episodeIndex: episodeIndex);

  @override
  Future<void> importVideo(
    File videoFile, {
    required String id,
    required String title,
    String? originalFileName,
  }) => inner.importVideo(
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
  }) => inner.importVideoSubtitle(subtitleFile, id: id, suffix: suffix);

  @override
  Future<File?> resolveVideoFile(String id, {int episodeIndex = 0}) =>
      inner.resolveVideoFile(id, episodeIndex: episodeIndex);

  @override
  Future<String?> videoCoverPath(String id) => inner.videoCoverPath(id);

  @override
  Future<File?> resolveVideoSubtitle(
    String id, {
    String langCode = '',
    int episodeIndex = 0,
  }) => inner.resolveVideoSubtitle(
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
  }) => inner.clipVideoAudio(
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
  }) => inner.getVideoPosition(id, episodeIndex: episodeIndex);

  @override
  Future<void> putVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
  }) => inner.putVideoPosition(
    id,
    positionMs,
    updatedAtMs,
    episodeIndex: episodeIndex,
  );

  @override
  Future<List<RemoteActivityEvent>> listActivityEvents({int limit = 100}) =>
      inner.listActivityEvents(limit: limit);

  @override
  Future<Uint8List> getAggregateBody() => inner.getAggregateBody();

  @override
  Future<bool> applyAggregateBody(Uint8List body) =>
      inner.applyAggregateBody(body);

  @override
  Future<CollectionManifest> getCollectionManifest() =>
      inner.getCollectionManifest();

  @override
  Future<CollectionManifest> mergeCollectionManifest(
    CollectionManifest incoming,
  ) => inner.mergeCollectionManifest(incoming);
}

/// [LivePositionWriteHost] 的转发骨架，用法同 [DelegatingLibraryHostService]。
class DelegatingLivePositionWriteHost implements LivePositionWriteHost {
  DelegatingLivePositionWriteHost(this.inner);

  final LivePositionWriteHost inner;

  @override
  Future<LivePositionWriteOutcome> putVideoPositionChecked(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
    List<int>? expectedPositionsMs,
    bool createProgressOnly = false,
  }) => inner.putVideoPositionChecked(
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
  }) => inner.putAudiobookPositionChecked(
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
  }) => inner.putBookProgressChecked(
    bookKey,
    progress,
    expected: expected,
    createProgressOnly: createProgressOnly,
  );
}
