/// app 当互联 host 时交给 `FushiSyncServerController` 的服务工厂（架构重构 A4，审计
/// host-assembly-nullable-hooks）。
///
/// 以前控制器有二十多个可空的工厂参数：`AppModel` 漏传一个，对应端点就悄悄 404、能力位悄悄消失，编译器与
/// 测试都看不出来。现在是一个不可变对象，每个工厂都是 required 的 [HostSlot]——`AppModel` 必须逐个明说
/// 「接了 / 不适用 / 未接」，新增一个服务时那里编不过。控制器每次 start 用它拼出引擎的 [FushiHostAssembly]。
library;

import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/music/host/engine_music_library_host.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:fushi_engine/sync/interconnect_leaderboard_link.dart';
import 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart';
import 'package:fushi_engine/sync/library_host_modules.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
import 'package:fushi_engine/sync/video_remote_service.dart';
import 'package:meta/meta.dart';

// 装配方（AppModel）逐个明说槽位时要用到的类型，一并带出去。
export 'package:fushi_engine/ai/ai_settings.dart';
export 'package:fushi_engine/foundation/pref_store.dart';
export 'package:fushi_engine/media/music/host/engine_music_library_host.dart';
export 'package:fushi_engine/ocr/manga_ocr_service.dart';
export 'package:fushi_engine/srs/srs_remote_store.dart';
export 'package:fushi_engine/sync/assistant/host_assistant.dart';
export 'package:fushi_engine/sync/downloads/host_download_host.dart';
export 'package:fushi_engine/sync/fushi_library_host_service.dart';
export 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
export 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
export 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
export 'package:fushi_engine/sync/interconnect_leaderboard_link.dart';
export 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
export 'package:fushi_engine/sync/interconnect_source_share.dart';
export 'package:fushi_engine/sync/library_host_modules.dart';
export 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
export 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
export 'package:fushi_engine/sync/video_remote_service.dart';

final class AppHostServices {
  const AppHostServices({
    required this.remoteLookupServiceFactory,
    required this.miningServiceFactory,
    required this.videoRemoteServiceFactory,
    required this.videoRemoteStopped,
    required this.historyServiceFactory,
    required this.libraryFactory,
    required this.mangaOcrServiceFactory,
    required this.mangaOcrModelServicesFactory,
    required this.hostJobsFactory,
    required this.downloadsFactory,
    required this.subscriptionsFactory,
    required this.torrentEngineFactory,
    required this.assistantFactory,
    required this.musicLibraryFactory,
    required this.videoSubtitleBackfill,
    required this.hostSelfUpdater,
    required this.leaderboardLinkHost,
    required this.sourceShareHost,
    required this.pluginRelayHost,
    required this.srsRemoteStore,
    required this.srsSync2Joined,
    required this.prefsStore,
    required this.aiRelaySettings,
  });

  /// 测试用：只给用得到的那几样，其余一律记「测试没装」。生产装配（`AppModel`）只用主构造器。
  @visibleForTesting
  factory AppHostServices.partial({
    required FushiRemoteLookupService Function() remoteLookupServiceFactory,
    FushiRemoteMiningService Function()? miningServiceFactory,
    VideoRemoteService Function()? videoRemoteServiceFactory,
    Future<void> Function()? videoRemoteStopped,
    FushiRemoteHistoryService Function()? historyServiceFactory,
    FushiLibraryHostService Function()? libraryServiceFactory,
    MangaOcrService Function()? mangaOcrServiceFactory,
    Map<String, MangaOcrService> Function()? mangaOcrModelServicesFactory,
    Future<HostJobManager> Function()? hostJobsFactory,
    HostDownloadHost Function()? downloadsFactory,
    HostSubscriptionHost Function()? subscriptionsFactory,
    HostTorrentEngine Function()? torrentEngineFactory,
    HostAssistantProvider Function()? assistantFactory,
    EngineMusicLibraryHost Function()? musicLibraryFactory,
    VideoSubtitleBackfillRunner? videoSubtitleBackfill,
    HostSelfUpdater Function()? hostSelfUpdater,
    InterconnectLeaderboardLinkHost Function()? leaderboardLinkHost,
    InterconnectSourceShareHost Function()? sourceShareHost,
    InterconnectPluginRelayHost? Function()? pluginRelayHost,
    SrsRemoteStoreService? Function()? srsRemoteStore,
    bool Function()? srsSync2Joined,
    PrefStore Function()? prefsStore,
    AiSettingsSource Function()? aiRelaySettings,
  }) => AppHostServices(
    remoteLookupServiceFactory: remoteLookupServiceFactory,
    miningServiceFactory: _testSlot<FushiRemoteMiningService Function()>(
      miningServiceFactory,
    ),
    videoRemoteServiceFactory: _testSlot<VideoRemoteService Function()>(
      videoRemoteServiceFactory,
    ),
    videoRemoteStopped: _testSlot<Future<void> Function()>(videoRemoteStopped),
    historyServiceFactory: _testSlot<FushiRemoteHistoryService Function()>(
      historyServiceFactory,
    ),
    libraryFactory: _testSlot<LibraryHostModules Function()>(
      libraryServiceFactory == null
          ? null
          // ignore: invalid_use_of_visible_for_testing_member
          : () => LibraryHostModules.probe(libraryServiceFactory()),
    ),
    mangaOcrServiceFactory: _testSlot<MangaOcrService Function()>(
      mangaOcrServiceFactory,
    ),
    mangaOcrModelServicesFactory:
        _testSlot<Map<String, MangaOcrService> Function()>(
          mangaOcrModelServicesFactory,
        ),
    hostJobsFactory: _testSlot<Future<HostJobManager> Function()>(
      hostJobsFactory,
    ),
    downloadsFactory: _testSlot<HostDownloadHost Function()>(downloadsFactory),
    subscriptionsFactory: _testSlot<HostSubscriptionHost Function()>(
      subscriptionsFactory,
    ),
    torrentEngineFactory: _testSlot<HostTorrentEngine Function()>(
      torrentEngineFactory,
    ),
    assistantFactory: _testSlot<HostAssistantProvider Function()>(
      assistantFactory,
    ),
    musicLibraryFactory: _testSlot<EngineMusicLibraryHost Function()>(
      musicLibraryFactory,
    ),
    videoSubtitleBackfill: _testSlot<VideoSubtitleBackfillRunner>(
      videoSubtitleBackfill,
    ),
    hostSelfUpdater: _testSlot<HostSelfUpdater Function()>(hostSelfUpdater),
    leaderboardLinkHost: _testSlot<InterconnectLeaderboardLinkHost Function()>(
      leaderboardLinkHost,
    ),
    sourceShareHost: _testSlot<InterconnectSourceShareHost Function()>(
      sourceShareHost,
    ),
    pluginRelayHost: _testSlot<InterconnectPluginRelayHost? Function()>(
      pluginRelayHost,
    ),
    srsRemoteStore: _testSlot<SrsRemoteStoreService? Function()>(
      srsRemoteStore,
    ),
    srsSync2Joined: _testSlot<bool Function()>(srsSync2Joined),
    prefsStore: _testSlot<PrefStore Function()>(prefsStore),
    aiRelaySettings: _testSlot<AiSettingsSource Function()>(aiRelaySettings),
  );

  /// 查词（没有它就没有互联 host）。
  final FushiRemoteLookupService Function() remoteLookupServiceFactory;

  /// 远程制卡。
  final HostSlot<FushiRemoteMiningService Function()> miningServiceFactory;

  /// 视频遥控。
  final HostSlot<VideoRemoteService Function()> videoRemoteServiceFactory;

  /// 互联服务停下时让视频遥控松开它占着的播放控制器。
  final HostSlot<Future<void> Function()> videoRemoteStopped;

  /// 查词历史。
  final HostSlot<FushiRemoteHistoryService Function()> historyServiceFactory;

  /// 库服务与它的功能模块表。
  final HostSlot<LibraryHostModules Function()> libraryFactory;

  /// 互联 host 代跑 OCR（漫画远程 OCR 任务 + 截屏识字共用）。
  final HostSlot<MangaOcrService Function()> mangaOcrServiceFactory;

  /// 对端可点名的 OCR 模型（key → 服务）。
  final HostSlot<Map<String, MangaOcrService> Function()>
  mangaOcrModelServicesFactory;

  /// 通用任务管理器（要 `load()` 磁盘记录，所以是异步工厂；每次 start 新建）。
  final HostSlot<Future<HostJobManager> Function()> hostJobsFactory;

  /// 代下载。
  final HostSlot<HostDownloadHost Function()> downloadsFactory;

  /// 内容订阅。
  final HostSlot<HostSubscriptionHost Function()> subscriptionsFactory;

  /// 把本机 BT 引擎借给已配对设备。
  final HostSlot<HostTorrentEngine Function()> torrentEngineFactory;

  /// AI 助手会话。
  final HostSlot<HostAssistantProvider Function()> assistantFactory;

  /// 互联共享音乐库（每次 start 新建）。
  final HostSlot<EngineMusicLibraryHost Function()> musicLibraryFactory;

  /// 「立即给这个视频补字幕」。
  final HostSlot<VideoSubtitleBackfillRunner> videoSubtitleBackfill;

  /// 远程更新本机 app。
  final HostSlot<HostSelfUpdater Function()> hostSelfUpdater;

  /// 已配对设备跟随本机账户自动登录。
  final HostSlot<InterconnectLeaderboardLinkHost Function()>
  leaderboardLinkHost;

  /// 来源共享。
  final HostSlot<InterconnectSourceShareHost Function()> sourceShareHost;

  /// 插件中继（本机此刻跑不了插件时回 null）。
  final HostSlot<InterconnectPluginRelayHost? Function()> pluginRelayHost;

  /// 远程复习库，按请求现取（复习模块关着时回 null）。
  final HostSlot<SrsRemoteStoreService? Function()> srsRemoteStore;

  /// 本机此刻是否已加入复习同步 v2（BUG-4320）。
  final HostSlot<bool Function()> srsSync2Joined;

  /// host 偏好读侧。
  final HostSlot<PrefStore Function()> prefsStore;

  /// 「互联主机」AI 提供商的本机设置。
  final HostSlot<AiSettingsSource Function()> aiRelaySettings;
}

HostSlot<T> _testSlot<T extends Object>(T? value) =>
    value == null ? HostNotApplicable<T>('测试没装') : HostProvided<T>(value);
