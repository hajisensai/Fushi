/// app 当互联 host 时交给 `FushiSyncServerController` 的服务工厂（架构重构 A4，审计
/// host-assembly-nullable-hooks）。
///
/// 以前控制器有二十多个可空的工厂参数：`AppModel` 漏传一个，对应端点就悄悄 404、能力位悄悄消失，编译器与
/// 测试都看不出来。现在是一个不可变对象，每个工厂都是 required 的 [HostSlot]——`AppModel` 必须逐个明说
/// 「接了 / 不适用 / 未接」，新增一个服务时那里编不过。控制器每次 start 用它拼出引擎的 [FushiHostAssembly]。
/// 没接的槽位由 [AppHostServices.slots] 列出，`docs/agent/server-parity-gaps.md` 里 app 那张钩子表从它生成。
library;

import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/optional_host_modules.dart';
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
import 'package:fushi_engine/sync/local_library_host_service.dart'
    show LibraryHostDependencies;
import 'package:fushi_engine/sync/interconnect_leaderboard_link.dart';
import 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart';
import 'package:fushi_engine/sync/library_host_modules.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
import 'package:fushi_engine/sync/video_remote_service.dart';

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

@hostAssembly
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

  /// 库服务与它的功能模块表（[AppLibraryHost]：宿主可以不给的那几样依赖 + 按次现建库服务的工厂）。
  final HostSlot<AppLibraryHost> libraryFactory;

  /// 互联 host 代跑 OCR（漫画远程 OCR 任务 + 截屏识字共用）。
  final HostSlot<MangaOcrService Function()> mangaOcrServiceFactory;

  /// 对端可点名的 OCR 模型（key → 服务）。
  final HostSlot<Map<String, MangaOcrService> Function()>
  mangaOcrModelServicesFactory;

  /// 通用任务管理器（要 `load()` 磁盘记录，所以是异步工厂；每次 start 新建）。
  final HostSlot<Future<HostJobManager> Function()> hostJobsFactory;

  /// 代下载。
  final HostSlot<InterconnectHostModule Function()> downloadsFactory;

  /// 内容订阅。
  final HostSlot<InterconnectHostModule Function()> subscriptionsFactory;

  /// 把本机 BT 引擎借给已配对设备。
  final HostSlot<PeerTorrentEngineModuleFactory Function()>
  torrentEngineFactory;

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

  /// 全部可以不给的槽位（钩子表与守卫用；字段与这里一一对应，守卫见
  /// `app_host_assembly_parity_doc_test.dart`）。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    HostSlotEntry('app.miningServiceFactory', miningServiceFactory),
    HostSlotEntry('app.videoRemoteServiceFactory', videoRemoteServiceFactory),
    HostSlotEntry('app.videoRemoteStopped', videoRemoteStopped),
    HostSlotEntry('app.historyServiceFactory', historyServiceFactory),
    HostSlotEntry('app.libraryFactory', libraryFactory),
    // 库服务这一层（`library.pdfBooks` 与 `library.deps.*`）：读的是交给库服务的同一份依赖。
    ...?libraryFactory.valueOrNull?.dependencies.slots,
    HostSlotEntry('app.mangaOcrServiceFactory', mangaOcrServiceFactory),
    HostSlotEntry(
      'app.mangaOcrModelServicesFactory',
      mangaOcrModelServicesFactory,
    ),
    HostSlotEntry('app.hostJobsFactory', hostJobsFactory),
    HostSlotEntry('app.downloadsFactory', downloadsFactory),
    HostSlotEntry('app.subscriptionsFactory', subscriptionsFactory),
    HostSlotEntry('app.torrentEngineFactory', torrentEngineFactory),
    HostSlotEntry('app.assistantFactory', assistantFactory),
    HostSlotEntry('app.musicLibraryFactory', musicLibraryFactory),
    HostSlotEntry('app.videoSubtitleBackfill', videoSubtitleBackfill),
    HostSlotEntry('app.hostSelfUpdater', hostSelfUpdater),
    HostSlotEntry('app.leaderboardLinkHost', leaderboardLinkHost),
    HostSlotEntry('app.sourceShareHost', sourceShareHost),
    HostSlotEntry('app.pluginRelayHost', pluginRelayHost),
    HostSlotEntry('app.srsRemoteStore', srsRemoteStore),
    HostSlotEntry('app.srsSync2Joined', srsSync2Joined),
    HostSlotEntry('app.prefsStore', prefsStore),
    HostSlotEntry('app.aiRelaySettings', aiRelaySettings),
  ];
}

/// app 当 host 时的库服务装配：宿主可以不给的那几样依赖（[dependencies]）与按次现建库服务的工厂
/// （[build]）。
///
/// 库服务本身每次 start 从打开着的数据库现建，钩子表拿不到它；但「哪几样依赖接了」不需要开库就说得清。
/// 控制器 start 时调 [start]，把**这一份** [dependencies] 原样交给 [build]——工厂没有别的地方拿依赖，
/// 所以钩子表（[AppHostServices.slots]）列出来的就是库服务真正装上的。
@hostAssembly
final class AppLibraryHost {
  const AppLibraryHost({required this.dependencies, required this.build});

  final LibraryHostDependencies dependencies;
  final LibraryHostModules Function(LibraryHostDependencies dependencies) build;

  /// 现建库服务并交出它的模块表。
  LibraryHostModules start() => build(dependencies);
}
