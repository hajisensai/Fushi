/// 发现域服务（F7 第二轮：从 AppModel 拆出）：发现源注册表与重建、自配源写回口、BT 站
/// 增删改 / 探测 / 测试搜索、旧内置 BT 站迁移、停用清单、发现直链下载队列与保活、发现下载
/// 落点、发现导入执行器（含有声书转录路由）、Audiobookshelf 共享协议层注册表。
///
/// 宿主（AppModel）经 [DiscoveryContext] 给出这一代的连接 / 偏好 / 生命周期；本文件不
/// import AppModel（`import_cycle_guard_test`）。
library;

import 'dart:async';
import 'dart:io';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/download_center.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_legacy_migration.dart';
import 'package:fushi_engine/media/torrent/bt_site_parser_rule.dart';
import 'package:fushi_engine/media/torrent/bt_site_probe.dart';
import 'package:fushi_engine/media/torrent/bt_site_providers.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_models.dart'
    show AudiobookshelfTokens;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/discovery/direct_link_download.dart';
import 'package:fushi/src/media/discovery/download_gateway_challenge_gate.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_executor.dart';
import 'package:fushi/src/media/download_tasks/download_keep_alive_bindings.dart';
import 'package:fushi/src/media/discovery/import/discovery_import_production.dart';
import 'package:fushi/src/media/discovery/media_discovery_service.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/media/discovery/alist_site_config.dart';
import 'package:fushi/src/media/audiobook/remote/audiobookshelf_api_registry.dart';
import 'package:fushi/src/media/discovery/audiobookshelf_server_config.dart';
import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi/src/media/discovery/sources/alist_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/audiobookshelf_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/core_audio_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/nyaa_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/opds_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/shinnku_discovery_source.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/audiobook/audiobook_auto_transcribe.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart'
    show
        importDiscoveryAudiobook,
        importDiscoverySubtitleAudiobook,
        isDuplicateDiscoveryAudiobookContent;
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi/src/media/audiobook/audiobook_material_service.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/models/store_compliance.dart';

/// [DiscoveryHost] 对宿主（AppModel）的最小接口：每次用到时现读当前这一代（不在构造时绑定）。
abstract interface class DiscoveryContext {
  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 当前这一代的偏好仓库。
  PreferencesRepository get prefsRepo;

  /// 当前这一代的游戏库仓储（发现导入的 galgame 域导入器用）。
  GalgameRepository get galgameRepo;

  /// 懒建的绑库服务登记在哪：有活着的一代登记在它上面，否则登记在宿主自己的生命周期上。
  ResourceScope get ownerScope;

  /// 进程级常驻服务的生命周期（不随换库重建的服务登记在这里）。
  ResourceScope get processLifetime;

  /// 发现源 / BT 站探测用的 HTTP client（跟随下载代理设置）。
  Future<http.Client> createDownloadHttpClient();

  /// 有声书「转录后入库」队列（发现导入的有声书没有文本时排进去）。
  AudiobookTranscribeImportQueue get audiobookTranscribeImportQueue;

  /// 有声书素材库（发现导入的有声书按音频匹配本机素材）。
  AudiobookMaterialService get audiobookMaterialService;

  /// 下载中心（BT 站变更要重建它的流水线运行时；发现下载落点与它同根）。
  DownloadCenter get downloadCenter;
}

/// 发现域服务本体；见文件头。通知接到宿主的全局广播（与拆分前的重建时机一致）。
class DiscoveryHost extends ChangeNotifier {
  DiscoveryHost(this._context);

  final DiscoveryContext _context;

  PreferencesRepository get _prefs => _context.prefsRepo;

  /// 发现页自动导入执行器（懒建；域导入器全接生产原语）。
  /// 域导入器握着这一代的连接与游戏库仓储：随这一代丢弃。
  DiscoveryImportExecutor get discoveryImportExecutor =>
      _discoveryImportExecutorSlot.obtain(
        _context.ownerScope,
        () => DiscoveryImportExecutor(
          // 包里有几份字幕时挑学习语言的那份（全 app 只有日语，与视频 sidecar 同源）。
          subtitleLangCode: kLearningLanguageCode,
          importers: buildProductionDiscoveryImporters(
            db: _context.database,
            srtBookRepo: SrtBookRepository(_context.database),
            audiobookRepo: AudiobookRepository(_context.database),
            galgameRepo: _context.galgameRepo,
            transcribeAudiobook: _transcribeDiscoveryAudiobook,
          ),
        ),
      );
  late final OwnedSlot<DiscoveryImportExecutor> _discoveryImportExecutorSlot =
      OwnedSlot<DiscoveryImportExecutor>(
        'discoveryImportExecutor',
        (DiscoveryImportExecutor _) {},
      );

  /// 导入执行器的 `transcribeAudiobook` 端口：素材库 → 转录队列 → 挡下。
  Future<DiscoveryImportOutcome> _transcribeDiscoveryAudiobook(
    TranscribeAudiobookPlan plan,
  ) {
    final SrtBookRepository srtBookRepo = SrtBookRepository(_context.database);
    return routeTranscribeAudiobookPlan(
      plan,
      asrSupported: isAsrSupported,
      autoTranscribe: _prefs.audiobookAutoTranscribe,
      transcribeWithoutContent: _prefs.audiobookAutoTranscribeWithoutText,
      contentAlreadyInLibrary: (String contentPath) =>
          isDuplicateDiscoveryAudiobookContent(_context.database, contentPath),
      matchMaterials: (List<String> audioPaths, String title) =>
          matchAudiobookMaterialsForAudio(
            _context.audiobookMaterialService,
            audioPaths,
            title,
          ),
      importNow: (DiscoveryImportPlan matched) => switch (matched) {
        AlignAudiobookPlan() => importDiscoveryAudiobook(
          db: _context.database,
          srtBookRepo: srtBookRepo,
          audiobookRepo: AudiobookRepository(_context.database),
          plan: matched,
        ),
        SubtitleAudiobookPlan() => importDiscoverySubtitleAudiobook(
          db: _context.database,
          srtBookRepo: srtBookRepo,
          plan: matched,
        ),
        _ => throw ArgumentError.value(matched, 'matched'),
      },
      enqueue:
          ({
            required List<String> audioPaths,
            String? contentPath,
            required String title,
          }) => _context.audiobookTranscribeImportQueue.enqueue(
            audioPaths: audioPaths,
            contentPath: contentPath,
            title: title,
          ),
    );
  }

  /// 发现页源注册表（懒建，app 生命周期常驻）。内置源在此登记；加源 = 加一个
  /// adapter 实例。Sukebei（18+）默认不进「全部源」聚合，见
  /// [discoveryDisabledSourceIds]。
  ///
  /// 用户自配源来自偏好：发现页与「发现来源」设置区只在初始化完成后的界面里构建，偏好
  /// 此时已装载；没装载就建 = 读偏好直接抛（不再先建一份缺用户源的注册表、装载后再换）。
  MediaDiscoveryService get mediaDiscoveryService => _mediaDiscoveryServiceSlot
      .obtain(_context.ownerScope, _buildMediaDiscoveryService);

  MediaDiscoveryService _buildMediaDiscoveryService() {
    // 两道判据分开登记（判据本身只写在 store_compliance.dart）：
    //  * 内置 / 预置源与用户添加的 BT 站（种子索引，落地只有 torrent）过
    //    [StoreRestrictedCapability.externalDiscovery]——iOS 上一个都不登记；
    //  * 用户自己填地址的服务器（OPDS / AList 站点 / Audiobookshelf）过
    //    [userConfiguredServersAvailable]——iOS 也登记（2026-10-27 用户拍板：
    //    App Store 5.2.3 限制的是未授权第三方来源，连接用户自己的服务器不在此列）。
    //
    // iOS 上没有用户服务器时注册表就是空的，而不是返回 null：设置页的「发现来源」
    // 开关区、停用清单、发现页自身都无条件解引用本 getter，把合规边界做成一条
    // 空指针路径只会换来一批 iOS 专属崩溃。空注册表让这些消费端自然渲染成「没有源」。
    final bool builtInSources =
        StoreRestrictedCapability.externalDiscovery.isAvailable;
    final bool userServerSources = userConfiguredServersAvailable;
    return MediaDiscoveryService(
      sources: <MediaDiscoverySource>[
        if (builtInSources) ..._builtInDiscoverySources(),
        if (userServerSources) ..._userServerDiscoverySources(),
      ],
    );
  }

  /// 内置 / 预置发现源与用户添加的 BT 站（iOS 不登记，见 [mediaDiscoveryService]）。
  List<MediaDiscoverySource> _builtInDiscoverySources() =>
      <MediaDiscoverySource>[
        CoreAudioDiscoverySource(
          httpClientFactory: _context.createDownloadHttpClient,
        ),
        // 用户添加的 BT 站：Nyaa 式站点按各自生效的发现域展开成发现源（一条
        // 配置 = 一个源实例，停用的不登记，同 OPDS / AList 自配源）。没有内置站。
        ...nyaaDiscoverySourcesForBtSites(
          _prefs.btSites,
          // 每次请求按当前偏好取：源实例常驻，偏好可随时改。
          qualityFilter: () =>
              NyaaQualityFilter.fromIndex(_prefs.discoveryNyaaQualityFilter),
        ),
        AListDiscoverySource(
          id: 'alist-erogame',
          displayName: 'erogame.space',
          priority: 20,
          baseUrl: 'https://alist.erogame.space',
          kinds: const <DiscoveryMediaKind>{DiscoveryMediaKind.game},
        ),
        ShinnkuDiscoverySource(),
      ];

  /// 用户自己填地址的服务器展开成的发现源（iOS 也登记，见 [mediaDiscoveryService]）。
  /// 只在偏好就绪后调用。
  List<MediaDiscoverySource> _userServerDiscoverySources() =>
      <MediaDiscoverySource>[
        // 用户自配的 OPDS 服务器：**运行期**由偏好展开，一条配置 = 一个源
        // 实例。停用的条目直接不进注册表（而不是进了再靠停用清单挡）——
        // 源开关列表遍历的就是本注册表，两套「关掉」的语义并存只会让设置页
        // 出现一个既在清单里又被排除的幽灵条目。
        for (final OpdsServerConfig server in _prefs.discoveryOpdsServers)
          if (server.enabled)
            OpdsDiscoverySource(
              config: server,
              // 用户填的是服务端根 / 网页地址、探测打通了真正的目录端点时
              // 写回（BUG-3525）。只落偏好不重建注册表：本实例已在内存里记住
              // 打通的地址，重建只会打断正在进行的浏览。
              onCatalogUrlResolved: (Uri resolved) => unawaited(
                _prefs.setDiscoveryOpdsCatalogUrl(server.id, resolved),
              ),
            ),
        // 用户自配的 AList / OpenList 站点：同上，一条配置 = 一个源实例。
        for (final AListSiteConfig site in _prefs.discoveryAListSites)
          if (site.enabled) AListDiscoverySource.fromConfig(site),
        // 用户自配的 Audiobookshelf 服务器：同上。未登录的不登记——那样的源每次
        // 浏览都必然以「未登录」失败，挂在来源下拉里只是一个必红的徽标。
        for (final AudiobookshelfServerConfig server
            in _prefs.discoveryAudiobookshelfServers)
          if (server.enabled && server.isSignedIn)
            AudiobookshelfDiscoverySource(
              config: server,
              // 共享实例：与书库里的 ABS 标签页、流式播放共用同一份轮换中的令牌。
              sharedApi: audiobookshelfApis.apiFor(server),
            ),
      ];

  /// 注册表的源按这一代的偏好装配，自己还有 HTTP client：本代关闭或配置变更重建时
  /// close 并清槽（不 close 的话每改一次配置就漏一个 client）。它不握连接，库还没开
  /// （偏好未就绪）时也要能建，见 [_context.ownerScope]。
  late final OwnedSlot<MediaDiscoveryService> _mediaDiscoveryServiceSlot =
      OwnedSlot<MediaDiscoveryService>(
        'mediaDiscoveryService',
        (MediaDiscoveryService service) => service.close(),
      );

  /// 重建发现源注册表：用户增删改 OPDS 服务器后必须调。
  ///
  /// 注册表是**构造期快照**（懒建后 app 生命周期常驻），不重建的话新加的服务器
  /// 要等下次冷启动才出现——与视频域资源 provider 同一个坑（[setBtSites] 改完必须
  /// 重建下载流水线运行时）。
  ///
  /// 旧实例先 close 再丢弃，否则每改一次配置就漏一个 HTTP client。
  Future<void> reloadDiscoverySources() async {
    await _mediaDiscoveryServiceSlot.release();
    notifyListeners();
  }

  /// 增删改一台 OPDS 服务器后的统一写回口：落偏好 → 重建注册表。
  ///
  /// 只经这一个入口，免得每个调用点各写一遍「写完别忘了重建」——忘了的那次
  /// 表现为「我明明保存了，发现页里却没有」。
  Future<void> setDiscoveryOpdsServers(
    Iterable<OpdsServerConfig> servers,
  ) async {
    await _prefs.setDiscoveryOpdsServers(servers);
    await reloadDiscoverySources();
  }

  /// 增删改一个 AList / OpenList 站点后的统一写回口（同 [setDiscoveryOpdsServers]）。
  Future<void> setDiscoveryAListSites(Iterable<AListSiteConfig> sites) async {
    await _prefs.setDiscoveryAListSites(sites);
    await reloadDiscoverySources();
  }

  /// 增删改 Audiobookshelf 服务器后的统一写回口（同 [setDiscoveryOpdsServers]）。
  Future<void> setDiscoveryAudiobookshelfServers(
    Iterable<AudiobookshelfServerConfig> servers,
  ) async {
    await _prefs.setDiscoveryAudiobookshelfServers(servers);
    audiobookshelfApis.retainOnly(_prefs.discoveryAudiobookshelfServers);
    await reloadDiscoverySources();
  }

  /// 每台 Audiobookshelf 服务器一个共享协议层实例（令牌轮换不能被多个实例踩）。
  /// 其它地方要访问 ABS 一律经它借，见 [AudiobookshelfApiRegistry]。
  AudiobookshelfApiRegistry get audiobookshelfApis =>
      _audiobookshelfApisSlot.obtain(
        _context.processLifetime,
        () => AudiobookshelfApiRegistry(
          // 调用时现取这一代的偏好仓库（注册表活过换库）。
          persistTokens: (String configId, AudiobookshelfTokens tokens) =>
              _prefs.setDiscoveryAudiobookshelfTokens(configId, tokens),
        ),
      );
  late final OwnedSlot<AudiobookshelfApiRegistry> _audiobookshelfApisSlot =
      OwnedSlot<AudiobookshelfApiRegistry>(
        'audiobookshelfApis',
        (AudiobookshelfApiRegistry registry) => registry.close(),
      );

  /// 「全部源」聚合排除的源 id（用户显式单选某源时不受限）。
  Set<String> get discoveryDisabledSourceIds => <String>{
    for (final String id in _prefs.discoveryDisabledSources.split(','))
      if (id.trim().isNotEmpty) id.trim(),
  };

  /// 旧内置 BT 站的一次性升级迁移（判据与规则见引擎 `bt_site_legacy_migration.dart`）。
  ///
  /// 老用户信号：首页首帧写的 `first_time_setup` / 新手引导写的 `onboarding_completed`
  /// 已落过盘（与 [PreferencesRepository.settleSrsMiningTargetInstallDefault] 同一判据；
  /// 本方法先于首页跑，全新安装此时两者都不存在），或旧内置源的启停偏好、订阅 / 任务
  /// 上引用旧内置 provider id 的数据。iOS 上旧版从没有发现源 / 下载中心，对应的站点不迁。
  Future<void> settleLegacyBuiltinBtSites() async {
    // 偏好在 try 外读：下面的 catch 只兜迁移本身的失败，不兜「偏好没装载」。
    final PreferencesRepository prefs = _prefs;
    bool stored(String key) => prefs.getPref(key, defaultValue: null) != null;
    final bool existingInstall =
        stored('first_time_setup') || stored('onboarding_completed');
    try {
      await runLegacyBuiltinBtSitesMigration(
        prefs,
        existingInstall: existingInstall,
        usage: await scanLegacyBtSourceUsage(_context.database),
        hostHadDiscoverySources:
            StoreRestrictedCapability.externalDiscovery.isAvailable,
        hostHadResourceSearch: StoreRestrictedCapability.downloads.isAvailable,
        onDecodeError: (Object error, StackTrace stack) => ErrorLogService
            .instance
            .log('AppModel.settleLegacyBuiltinBtSites.decode', error, stack),
      );
    } on Object catch (error, stack) {
      // 迁移失败不能拖垮启动；标记没写，下次启动重试。
      ErrorLogService.instance.log(
        'AppModel.settleLegacyBuiltinBtSites',
        error,
        stack,
      );
    }
  }

  /// 增删改 / 启停 / 重新检测 BT 站后的统一写回口：落偏好 → 重建下载流水线
  /// 运行时（资源 provider 是构造期快照）→ 重建发现源注册表 → 唤醒因「没有
  /// 可用 BT 站」暂停的订阅（新站点下一次检查立刻接上，不等节流间隔）。
  Future<void> setBtSites(Iterable<BtSiteConfig> sites) async {
    await _prefs.setBtSites(sites);
    await _context.downloadCenter.reloadVideoDownloadPipelineRuntime();
    await reloadDiscoverySources();
    final VideoDownloadSubscriptionService? subscriptions =
        _context.downloadCenter.full.videoDownloadSubscriptionService;
    if (subscriptions != null) {
      unawaited(
        subscriptions.wakeBtSiteMissingSubscriptions().catchError(
          (Object error, StackTrace stack) => ErrorLogService.instance.log(
            'AppModel.setBtSites.wake',
            error,
            stack,
          ),
        ),
      );
    }
    notifyListeners();
  }

  /// 自动识别一个 BT 站地址是哪种站点（添加 / 重新检测）。失败抛
  /// [BtSiteProbeException]，界面只显示中性提示。给了 [parser]（用户导入的解析
  /// 规则）就不自动识别，改为按规则验证，[cookie] 随请求发给站点。
  Future<BtSiteProbeResult> detectBtSite(
    String url, {
    bool allowInsecureHttp = false,
    BtSiteParserRule? parser,
    String cookie = '',
  }) async {
    final http.Client client = await _context.createDownloadHttpClient();
    try {
      return await probeBtSite(
        url,
        client: client,
        allowInsecureHttp: allowInsecureHttp,
        parser: parser,
        cookie: cookie,
      );
    } finally {
      client.close();
    }
  }

  /// 设置页「测试搜索」：用 [query] 在 [site] 上搜一次它生效的第一个视频域，返回
  /// 条数；失败抛 [ExternalProviderFailure]（或底层异常）。站点没有生效的视频域
  /// 时返回 null（只用于发现页的站点没有资源搜索可测）。
  Future<int?> testBtSiteSearch(
    BtSiteConfig site, {
    String query = 'test',
  }) async {
    final http.Client client = await _context.createDownloadHttpClient();
    final VideoResourceProvider? provider = createBtSiteResourceProvider(
      site.copyWith(enabled: true),
      client,
    );
    if (provider == null) {
      // 没有 provider 接手 client，就没人会关它。
      client.close();
      return null;
    }
    try {
      final VideoDiscoveryCategory category = provider.categories.first;
      final ProviderBatchResult<VideoResourceCandidate> result = await provider
          .search(
            VideoResourceSearchRequest(
              query: query,
              media: VideoMediaReference(
                providerId: 'bt-site-test',
                mediaId: 'bt-site-test',
                mediaKind: category == VideoDiscoveryCategory.movie
                    ? VideoMetadataMediaKind.movie
                    : VideoMetadataMediaKind.tv,
                discoveryCategory: category,
                title: query,
              ),
              limit: 100,
            ),
          );
      if (result.isTotalFailure) throw result.failures.first;
      return result.items.length;
    } finally {
      provider.close();
    }
  }

  /// 开/关一个发现源。停用清单是逗号分隔的字符串，读写都只经这一个入口，
  /// 免得每个调用点各写一份 split/join。
  Future<void> setDiscoverySourceEnabled(String sourceId, bool enabled) async {
    await _prefs.setDiscoveryDisabledSources(
      _toggleDisabledId(discoveryDisabledSourceIds, sourceId, enabled),
    );
    notifyListeners();
  }

  static String _toggleDisabledId(
    Set<String> current,
    String sourceId,
    bool enabled,
  ) {
    final Set<String> next = <String>{...current};
    if (enabled) {
      next.remove(sourceId);
    } else {
      next.add(sourceId);
    }
    final List<String> sorted = next.toList()..sort();
    return sorted.join(',');
  }

  /// 发现页直链下载队列（懒建，app 生命周期常驻——关闭发现页不中断下载，
  /// 语义同 [mangaDownloadService]）。
  DiscoveryDownloadQueue get discoveryDownloadQueue {
    final ResourceScope scope = _context.ownerScope;
    final DiscoveryDownloadQueue queue = _discoveryDownloadQueueSlot.obtain(
      scope,
      _buildDiscoveryDownloadQueue,
    );
    // BUG-2714：队列有未结束任务时挂下载保活（后登记先收：保活先于队列撤）。
    _discoveryDownloadKeepAliveSlot.obtain(
      scope,
      () => DiscoveryDownloadKeepAliveBinding(queue),
    );
    return queue;
  }

  DiscoveryDownloadQueue _buildDiscoveryDownloadQueue() =>
      DiscoveryDownloadQueue(
        resolvePayload: (DiscoveryResourceItem item) {
          // 直链条目（控制通道 `dl add <url>`）没有发现源，payload 入队时已物化。
          final DiscoveryHttpPayload? direct = directLinkPayloadOf(item);
          if (direct != null) return Future<DiscoveryPayload>.value(direct);
          final MediaDiscoverySource? source = mediaDiscoveryService.sourceById(
            item.sourceId,
          );
          if (source == null) {
            throw StateError('unknown discovery source: ${item.sourceId}');
          }
          return source.resolvePayload(item);
        },
        importer: (DiscoveryDownloadTask task, File file) =>
            discoveryImportExecutor.importDownload(task, file),
        // BUG-4354：下载网关回人机验证挑战时弹 WebView 解题（UI 装好解题器前为 null）。
        challengeSolver: DownloadGatewayChallengeGate.solve,
      );

  late final OwnedSlot<DiscoveryDownloadQueue> _discoveryDownloadQueueSlot =
      OwnedSlot<DiscoveryDownloadQueue>(
        'discoveryDownloadQueue',
        (DiscoveryDownloadQueue queue) => queue.dispose(),
      );
  late final OwnedSlot<DiscoveryDownloadKeepAliveBinding>
  _discoveryDownloadKeepAliveSlot =
      OwnedSlot<DiscoveryDownloadKeepAliveBinding>(
        'discoveryDownloadKeepAlive',
        (DiscoveryDownloadKeepAliveBinding binding) => binding.dispose(),
      );

  /// 发现页下载的落盘目录（与 torrent 同根：用户配置的下载根 → 默认根
  /// [downloadDefaultSaveRoot]，再按媒体域分子目录）。
  ///
  /// 默认根与下载中心共用 [_resolveDownloadDefaultSaveRoot] 这一个派生点，但**不**
  /// 依赖下载中心已启动：iOS 没有下载中心却可以从用户自配服务器下载，「浏览」模块
  /// 关掉的桌面 / Android 同理；以前读的是只在下载中心启动时才赋值的字段，这些情况下
  /// 根是空串，落点退化成相对路径 `discovery/<kind>`，任务永远失败。
  Future<String> discoveryDownloadDirFor(DiscoveryMediaKind kind) async =>
      (await _context.downloadCenter.currentDownloadLayout()).discoveryPath(
        kind.name,
      );
}
