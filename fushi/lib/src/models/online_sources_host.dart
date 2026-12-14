/// 在线源域服务（F7 第二轮：从 AppModel 拆出）：Mihon（漫画 / 视频扩展）与 LNReader（小说插件）
/// 两类扩展宿主的槽位与「在用」登记、两个生态共用的 Mihon 运行时、按运行时分派的在线漫画
/// 书架服务、扩展的后台更新检查（宿主登记表 + 探针表）、视频收藏「跳回原处」的在线源装配。
///
/// 宿主（AppModel）经 [OnlineSourcesContext] 给出这一代的连接 / 偏好 / 生命周期，以及只有它拿得
/// 到的东西：漫画下载队列（订阅自动下载入队）、视频库新集探针（媒体服务器库在 `media/` 层，
/// import 闭包连到 AppModel）、v183 宿主步骤执行器。本文件不 import AppModel
/// （`import_cycle_guard_test`）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:path/path.dart' as path;

import 'package:fushi/src/media/favorites/favorite_video_origin.dart';
import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi/src/media/manga/kavita/kavita_library_adapter.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime_factory.dart';
import 'package:fushi/src/media/manga/web/web_comic_runtime_adapter.dart';
import 'package:fushi/src/media/novel/online/lnreader_cloudflare.dart';
import 'package:fushi/src/media/novel/online/lnreader_fetch_bridge.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_runtime.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi/src/media/online/host/online_host_usage.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/models/app_updates_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/remote_library_cache.dart';
import 'package:fushi/src/updates/update_check_scheduler.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/updates/update_probes.dart';

/// [OnlineSourcesHost] 对宿主（AppModel）的最小接口：每次用到时现读当前这一代的连接、偏好与
/// 生命周期（不在构造时绑定某一代）。
abstract interface class OnlineSourcesContext {
  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 当前这一代的偏好仓库。
  PreferencesRepository get prefsRepo;

  /// 数据库目录（扩展根目录、书架条目旧落盘根都在它下面）。
  Directory get databaseDirectory;

  /// 握这一代连接的对象登记在哪个生命周期上：库开着时是这一代的库会话，没开着时是进程级
  /// 生命周期（见 AppModel 的同名判据）。
  ResourceScope get databaseOwnerScope;

  /// 全局默认内容语言（在线视频字幕语言的回落）。
  String get defaultContentLanguage;

  /// 更新提醒域（书架服务把新章投进更新中心）。
  AppUpdatesHost get appUpdates;

  /// 跑一个 v183 宿主步骤（LNReader 旧状态导入走本代的执行器）。
  Future<void> runHostStep(V183HostStepId id);

  /// 订阅自动下载的生产入队口（漫画下载队列在宿主上）。
  Future<void> enqueueSubscribedMangaChapters(
    OnlineMangaLibraryEntry entry,
    List<OnlineMangaChapter> chapters,
  );

  /// 视频库新集的后台探针（媒体服务器库在 `media/` 层，闭包连到 AppModel，由宿主跑）。
  /// [animeManager] 是已建的视频扩展宿主（不标在用），没建 / 平台门外为 null。
  Future<void> probeVideoLibraryUpdates(
    UpdateFeedService feed, {
    required MihonManager? animeManager,
  });
}

/// 在线源这一域（架构重构 F7 第二轮）。进程级：扩展宿主握这一代的连接，装在
/// [OnlineHostSlot] 里随这一代销毁、下一代按新连接懒建；共用的 Mihon 运行时
/// （[_sharedMihonRuntime]）是进程级的，[dispose] 时关。不广播（原实现从不通知），
/// [onlineSourcesHostProvider] 只在换模型时变。
class OnlineSourcesHost {
  OnlineSourcesHost(this._context);

  final OnlineSourcesContext _context;

  FushiDatabase get _database => _context.database;

  PreferencesRepository get _prefsRepo => _context.prefsRepo;

  Directory get _databaseDirectory => _context.databaseDirectory;

  /// 后台更新检查的探针表（[AppUpdatesHost.startUpdateChecks] 排期）：各探针要不要、怎样
  /// 借用已建的 Mihon / 扩展宿主。
  ///
  /// 扩展两个 probe（漫画 / 视频）在「后台自动更新扩展」开着时，没建 manager 也会
  /// 为已装扩展建一个（见 [_shouldCreateMihonForUpdateCheck]）。
  ///
  /// 漫画两个 probe 都**不主动拉起 Mihon runtime**：`mihonManager` 是懒建的，为了
  /// 后台检查而在启动时拉起一个 sidecar 进程，对没用过在线漫画的用户是纯亏。没起
  /// 来就这一轮跳过，等用户用过一次之后的检查自然会覆盖。
  Map<UpdateFeedKind, UpdateProbe> updateProbes(UpdateFeedService feed) =>
      <UpdateFeedKind, UpdateProbe>{
        UpdateFeedKind.videoEpisode: () => _context.probeVideoLibraryUpdates(
          feed,
          // 不为后台检查拉起 Mihon 宿主（与漫画探针同理）、也不标在用；平台 /
          // 合规门外恒为 null。
          animeManager: OnlineSourceKind.anime.isAvailable
              ? _animeMihonManagerSlot.peekUnmarked
              : null,
        ),
        UpdateFeedKind.mangaChapter: () async {
          // 只用已建的那份、不标在用：经 [onlineMangaLibraryService] 会走用户侧
          // 入口 [mihonManager]，后台追更就把 Mihon 运行时判成「在用」，扩展
          // 自动更新被它自己的探针推迟（扩展探针在启动时为自动更新建过宿主时）。
          final MihonManager? manager = _mihonManagerSlot.peekUnmarked;
          if (manager == null) return;
          await runOnlineMangaUpdateProbe(
            database: _database,
            serviceFor: (OnlineMangaRuntimeKind runtime) =>
                _onlineMangaLibraryServiceOn(runtime, mihon: () => manager),
          );
        },
        // 扩展域按宿主登记表派生（[_extensionHostsForUpdateCheck]）：新宿主
        // 登记一行就有更新提醒与后台自动更新。
        for (final MapEntry<UpdateFeedKind, OnlineHostRegistration> host
            in _extensionHostsForUpdateCheck.entries)
          host.key: () => _runExtensionProbe(feed, host.value),
      };

  /// Mihon 扩展生态宿主（Android 原生 / Windows、macOS 内置 Java sidecar）。
  ///
  /// 与 mokuro 下载队列一样按首次访问懒建：普通书架和 Mokuro 浏览不会启动 JVM，
  /// 只有进入漫画源/漫画扩展/来源设置才读取扩展数据库；桌面 runtime 又会等到
  /// 第一次真正调用扩展时才启动 M-Extension-Server。
  ///
  /// manager 握着这一代的连接（三张扩展表的读写全走它）：随这一代销毁，下一代按新连接
  /// 懒建；共用的运行时（[_sharedMihonRuntime]）是进程级的，不跟着换。
  ///
  /// 槽位只在字段初始化里构造（守卫 online_source_host_guard_test 判）：不留可调用
  /// 的槽位工厂，否则任何成员都能经工厂现建一个槽位再 obtain，多建一份宿主。
  late final OnlineHostSlot<MihonManager> _mihonManagerSlot =
      OnlineHostSlot<MihonManager>(
        label: 'mihonManager',
        runtime: OnlineHostRuntime.mihon,
        usage: _onlineHostUsage,
        scope: () => _context.databaseOwnerScope,
        create: () => _createMihonManager(MihonMediaKind.manga),
        close: (MihonManager manager) => manager.dispose(),
      );

  /// 用户侧取漫画扩展宿主（取即标 Mihon 运行时在用，见 [OnlineHostSlot.obtain]）。
  MihonManager get mihonManager => _mihonManagerSlot.obtain();

  /// 视频（Aniyomi）扩展的 manager：与 [mihonManager] 共用同一个运行时，只是
  /// 三张扩展表按 `media_kind` 分片、默认仓库不同、根目录不同（`mihon_anime/`，
  /// 扩展 APK / 暂存 / 封面缓存各自独立，删一边的缓存不波及另一边）。
  late final OnlineHostSlot<MihonManager> _animeMihonManagerSlot =
      OnlineHostSlot<MihonManager>(
        label: 'animeMihonManager',
        runtime: OnlineHostRuntime.mihon,
        usage: _onlineHostUsage,
        scope: () => _context.databaseOwnerScope,
        create: () => _createMihonManager(MihonMediaKind.anime),
        close: (MihonManager manager) => manager.dispose(),
      );

  /// 用户侧取视频扩展宿主（取即标 Mihon 运行时在用）。
  MihonManager get animeMihonManager => _animeMihonManagerSlot.obtain();

  /// 视频收藏「跳回原处」解析器（`resolveFavoriteVideoOrigin`）的真实来源：收藏夹 /
  /// 首页「收藏句子」与手机遥控跳收藏（原生 / 网页播放页）共用这一处装配。在线源的
  /// 扩展 manager 只在解析器过了 [OnlineSourceKind.anime.isAvailable] 门、真要重建在线集
  /// 时才取（门外取会在 iOS / 没有 Mihon 宿主的平台上起宿主）；字幕语言与在线作品页
  /// 同一条链；[cache] 是库页的远端清单缓存。
  FavoriteVideoOriginSources favoriteVideoOriginSources({
    RemoteLibraryCache? cache,
  }) => FavoriteVideoOriginSources.live(
    database: _database,
    animeManager: () => animeMihonManager,
    subtitleLanguage: () => resolveSubtitleDownloadLanguage(
      explicitSubtitlePreference: _prefsRepo.jimakuDefaultLanguage,
      globalDefaultContentLanguage: _context.defaultContentLanguage,
    ),
    cache: cache,
  );

  /// 扩展后台自动更新的「在用」判据，按宿主运行时登记（见 [OnlineHostUsage]）。
  ///
  /// 宿主都装在 [OnlineHostSlot] 里：用户侧只有 [OnlineHostSlot.obtain]（公开
  /// getter [mihonManager] / [animeMihonManager] / [lnReaderManager]，取即标在用）；
  /// 后台检查的取法由槽位自己产出（[_extensionHostsForUpdateCheck]），本类里
  /// 没有「返回宿主但不标在用」的成员。
  final OnlineHostUsage _onlineHostUsage = OnlineHostUsage();

  /// 没建 Mihon 宿主时，这一轮值不值得为后台扩展检查建一个：只有自动更新开着、
  /// 平台与合规门都过、且库里确有这个生态的已装扩展（建 manager 不起 sidecar，
  /// sidecar 要等真去装时才起）。否则这一轮跳过——与自动更新关着时「没用过在线源
  /// 就不查」的既有行为一致。
  Future<bool> _shouldCreateMihonForUpdateCheck(MihonMediaKind kind) async {
    if (!_prefsRepo.mihonExtensionAutoUpdate ||
        !OnlineSourceKind.ofMihon(kind).isAvailable) {
      return false;
    }
    final List<MangaExtensionRow> installed = await _database
        .getMangaExtensions(mediaKind: kind.dbValue);
    return installed.isNotEmpty;
  }

  /// 为后台检查新建的 Mihon 宿主：构造时已经起了 initialise（读库 + 拉索引），
  /// 等它完成再比版本，否则 installed 还是空表。
  static Future<bool> _prepareMihonForUpdateCheck(MihonManager manager) async {
    await manager.initialise();
    return true;
  }

  /// 扩展宿主登记表：更新域 → 后台检查怎么拿宿主 + 宿主跑在哪个运行时上
  /// （「在用」判据按运行时取）。新增一个在线源宿主只在这里登记一行；每行由
  /// 宿主槽位产出（[OnlineHostSlot.updateCheckRegistration]），取宿主的路径是
  /// 槽位私有的，这里只给「没建时要不要为后台检查建」的条件。
  Map<UpdateFeedKind, OnlineHostRegistration>
  get _extensionHostsForUpdateCheck => <UpdateFeedKind, OnlineHostRegistration>{
    UpdateFeedKind.mangaExtension: _mihonManagerSlot.updateCheckRegistration(
      shouldCreate: () =>
          _shouldCreateMihonForUpdateCheck(MihonMediaKind.manga),
      prepareCreated: _prepareMihonForUpdateCheck,
    ),
    UpdateFeedKind.animeExtension: _animeMihonManagerSlot
        .updateCheckRegistration(
          shouldCreate: () =>
              _shouldCreateMihonForUpdateCheck(MihonMediaKind.anime),
          prepareCreated: _prepareMihonForUpdateCheck,
        ),
    // 小说插件：与 Mihon 同一口径（建 manager 不起插件运行时），建好后确有已装
    // 插件才查。
    UpdateFeedKind.novelExtension: _lnReaderManagerSlot.updateCheckRegistration(
      shouldCreate: () async =>
          _prefsRepo.mihonExtensionAutoUpdate &&
          OnlineSourceKind.novel.isAvailable,
      prepareCreated: (LnReaderManager manager) async {
        await manager.initialise();
        // 导入失败（[LnReaderLoadFailed]）已落进 loadError 由扩展页画「状态读取
        // 失败」，此时没有可信的已装列表，不查更新。
        return switch (manager.state) {
          LnReaderReady(:final List<LnReaderInstalledPlugin> installed) =>
            installed.isNotEmpty,
          LnReaderLoading() || LnReaderLoadFailed() => false,
        };
      },
    ),
  };

  /// 登记了扩展宿主的更新域（更新中心据此认「扩展类」条目）。
  Set<UpdateFeedKind> get extensionUpdateKinds =>
      _extensionHostsForUpdateCheck.keys.toSet();

  /// 一个扩展域的后台检查（三个扩展域同构，走宿主契约）。
  Future<void> _runExtensionProbe(
    UpdateFeedService feed,
    OnlineHostRegistration registration,
  ) async {
    final OnlineSourceHost<Object?, Object?>? host = await registration
        .obtainForUpdateCheck();
    if (host == null) return;
    await runExtensionUpdateProbe(
      feed: feed,
      host: host,
      autoUpdate: _prefsRepo.mihonExtensionAutoUpdate
          ? ExtensionAutoUpdater(
              isIdle: registration.isIdle,
              install: (Set<String> ids, bool Function() isCancelled) {
                // 探针登记成库的后台工作（AppModel 的 `_probesAsDatabaseWork`）：换库 /
                // 关库时和「用户开始用在线源」一样在下一条之前停下，不让关库等整批
                // 下载安装跑完（BUG-5449）。Mihon 升级从不替用户信任新签名。
                final DatabaseWorkToken? work = DatabaseWorkToken.current;
                return host.installUpdates(
                  only: ids,
                  isCancelled: () =>
                      isCancelled() || (work?.isCancelled ?? false),
                );
              },
            )
          : null,
    );
  }

  /// 两个生态共用的扩展宿主：桌面端一个 sidecar JVM（`-Xmx512m`，两个太贵），
  /// Android 原生宿主本来就是进程单例。生命周期归这里管——两个 manager 都以
  /// `ownsRuntime: false` 构造，退出时的 sidecar 关闭由 [_mihonRuntimeExitShutdown]
  /// 登记一次，[dispose] 也只关一次。数据目录沿用漫画那份 `mihon/`（sidecar 的
  /// 偏好 / 日志 / cookie 真值都在那下面，改路径等于让存量用户重新登录源站）。
  MihonRuntime? _mihonRuntime;
  ExitFlushCallback? _mihonRuntimeExitShutdown;
  Future<void>? _mihonRuntimeShutdown;
  MihonRuntime get _sharedMihonRuntime {
    final MihonRuntime? existing = _mihonRuntime;
    if (existing != null) return existing;
    if (!MihonRuntimeFactory.isSupported) {
      throw UnsupportedError(
        'Mihon extensions are unavailable on this platform',
      );
    }
    final MihonRuntime runtime = MihonRuntimeFactory.create(
      Directory(AppStorageArea.mihon.pathUnder(_databaseDirectory.path)),
    );
    _mihonRuntime = runtime;
    if (MihonRuntimeFactory.usesDesktopSidecar) {
      _mihonRuntimeExitShutdown = ExitFlushRegistry.instance.register(
        _shutdownMihonRuntime,
      );
    }
    return runtime;
  }

  Future<void> _shutdownMihonRuntime() => _mihonRuntimeShutdown ??=
      _mihonRuntime?.dispose() ?? Future<void>.value();

  MihonManager _createMihonManager(MihonMediaKind kind) {
    final MihonRuntime runtime = _sharedMihonRuntime;
    final Directory root = Directory(
      switch (kind) {
        MihonMediaKind.manga => AppStorageArea.mihon,
        MihonMediaKind.anime => AppStorageArea.mihonAnime,
      }.pathUnder(_databaseDirectory.path),
    );
    final MihonManager manager = MihonManager(
      database: _database,
      rootDirectory: root,
      runtime: runtime,
      kind: kind,
      ownsRuntime: false,
      coverCacheMaxAge: Duration(days: _prefsRepo.mangaCoverCacheMaxAgeDays),
      // 扩展仓库不内置（2026-10-09）：新装为空，由用户自己添加。
      // 只有真实 app 去拉扩展的公开下载量（一次 5 MB 量级的 GitHub API
      // 请求）；单测构造的 manager 一律不碰外网。
      fetchDownloadCounts: true,
    );
    unawaited(manager.initialise());
    return manager;
  }

  /// 改「封面缓存保留天数」：写偏好，并同步到已建的 Mihon 宿主。只改已建的实例、不建不
  /// 标在用（改偏好不算在用在线源）。
  Future<void> setMangaCoverCacheMaxAgeDays(int value) async {
    await _prefsRepo.setMangaCoverCacheMaxAgeDays(value);
    for (final OnlineHostSlot<MihonManager> slot
        in <OnlineHostSlot<MihonManager>>[
          _mihonManagerSlot,
          _animeMihonManagerSlot,
        ]) {
      slot.peekUnmarked?.coverCache.maxAge = Duration(
        days: _prefsRepo.mangaCoverCacheMaxAgeDays,
      );
    }
  }

  /// 小说在线源（LNReader 插件）管理器。按首次访问懒建，只有进入书的「导入」
  /// 视图在线源三段才会碰；插件运行时（headless WebView）更要等第一次真正调用
  /// 插件才起。平台门在 [OnlineSourceKind.novel.isAvailable]，没过门的平台别来取。
  late final OnlineHostSlot<LnReaderManager> _lnReaderManagerSlot =
      OnlineHostSlot<LnReaderManager>(
        label: 'lnReaderManager',
        runtime: OnlineHostRuntime.lnReader,
        usage: _onlineHostUsage,
        // 状态在主库的 `lnreader_*` 表里（第 3 批 M2b），所以与 [mihonManager] 一样跟着
        // 库的这一代走，换代后按新库重建。
        scope: () => _context.databaseOwnerScope,
        create: _createLnReaderManager,
        close: (LnReaderManager manager) => manager.dispose(),
      );

  /// 用户侧取小说插件宿主（取即标 LNReader 运行时在用）。
  LnReaderManager get lnReaderManager => _lnReaderManagerSlot.obtain();

  LnReaderManager _createLnReaderManager() {
    late final LnReaderManager manager;
    final Directory root = Directory(
      AppStorageArea.lnreader.pathUnder(_databaseDirectory.path),
    );
    // Cloudflare 放行 cookie 落在 LNReader 根目录下（删目录即彻底卸载）。
    final LnReaderCloudflare cloudflare = LnReaderCloudflare(
      MangaCookieJar(File(path.join(root.path, 'cookies.json'))),
    );
    final WebViewLnReaderRuntime runtime = WebViewLnReaderRuntime(
      fetchBridge: LnReaderFetchBridge(
        clientFactory: createAppHttpClient,
        cloudflare: cloudflare,
      ),
      onStoragePersist: (String pluginId, Map<String, Object?> data) =>
          manager.persistStorage(pluginId, data),
    );
    manager = LnReaderManager(
      rootDirectory: root,
      store: LnReaderStateStore(_database),
      // v182 旧状态导入走本代的宿主步骤执行器（与启动表同一个实例、同一份崩溃纪律）。
      ensureImported: () =>
          _context.runHostStep(V183HostStepId.m2LnreaderImport),
      runtime: runtime,
      cloudflare: cloudflare,
      httpClientFactory: createAppHttpClient,
      // 只有真实 app 进页即刷新用户添加的仓库（单测构造的 manager 不碰外网）。
      refreshOnInitialise: true,
      fetchDownloadCounts: true,
    );
    unawaited(manager.initialise());
    return manager;
  }

  /// 在 [manager] 上的 Mihon 书架服务。用户侧经 [onlineMangaLibraryService] 取
  /// （取宿主即标在用）；后台追更探针传已建的那份（不标在用）。
  OnlineMangaLibraryService _mihonLibraryService(MihonManager manager) =>
      OnlineMangaLibraryService(
        database: manager.database,
        rootDirectory: manager.rootDirectory,
        adapter: MihonLibraryAdapter(manager),
        updateFeed: _context.appUpdates.feed,
        autoDownload: _enqueueSubscribedMangaChapters,
      );

  /// 按 runtime 分派在线漫画书架服务。
  ///
  /// 书架条目和作品页手上只有 `bookKey` + 描述符里的 runtime，不知道该找哪个
  /// 运行时；这里是唯一的分派点。
  ///
  /// **旧 Aidoku 分支刻意不碰 [mihonManager]**：Aidoku 宿主已整体移除，这一支只
  /// 服务旧版本留下的书架条目（[LegacyAidokuLibraryAdapter] 一律回报不可用）；
  /// 在没有 Mihon 宿主的 iOS 上去取 mihonManager 会直接抛 `UnsupportedError`，
  /// 把「打开这本书」变成崩溃。
  OnlineMangaLibraryService onlineMangaLibraryService(
    OnlineMangaRuntimeKind runtime,
  ) => _onlineMangaLibraryServiceOn(runtime, mihon: () => mihonManager);

  /// [onlineMangaLibraryService] 的分派本体，Mihon 宿主由调用方给：用户侧给
  /// [mihonManager]（取即标在用），后台追更探针给已建的那份（不标在用）。
  /// [mihon] 只在 Mihon 分支里调，其余运行时不碰它。
  OnlineMangaLibraryService _onlineMangaLibraryServiceOn(
    OnlineMangaRuntimeKind runtime, {
    required MihonManager Function() mihon,
  }) {
    switch (runtime) {
      case OnlineMangaRuntimeKind.mihon:
        return _mihonLibraryService(mihon());
      case OnlineMangaRuntimeKind.aidoku:
        return OnlineMangaLibraryService(
          database: _database,
          rootDirectory: aidokuLibraryRoot,
          adapter: const LegacyAidokuLibraryAdapter(),
          updateFeed: _context.appUpdates.feed,
          autoDownload: _enqueueSubscribedMangaChapters,
        );
      // 互联对端同样不碰 [mihonManager]：它五端都可用，而 mihonManager 在
      // 没有 Mihon 宿主的平台（iOS）上直接抛 UnsupportedError。
      case OnlineMangaRuntimeKind.interconnect:
        return OnlineMangaLibraryService(
          database: _database,
          rootDirectory: interconnectMangaLibraryRoot,
          adapter: const InterconnectLibraryAdapter(),
          autoDownload: _enqueueSubscribedMangaChapters,
        );
      // 网页漫画同样不碰 [mihonManager]（不依赖任何扩展运行时）；iOS 上由
      // 适配器的合规门回报不可用。
      case OnlineMangaRuntimeKind.web:
        return OnlineMangaLibraryService(
          database: _database,
          rootDirectory: webComicLibraryRoot,
          adapter: WebComicLibraryAdapter(
            adFilterEnabled: () => _prefsRepo.webComicAdFilter,
          ),
          autoDownload: _enqueueSubscribedMangaChapters,
        );
      // Kavita 同样五端可用，不碰 [mihonManager]；服务器配置每次现读偏好。
      case OnlineMangaRuntimeKind.kavita:
        return OnlineMangaLibraryService(
          database: _database,
          rootDirectory: kavitaMangaLibraryRoot,
          adapter: KavitaLibraryAdapter(
            servers: () => _prefsRepo.kavitaServers,
          ),
          updateFeed: _context.appUpdates.feed,
          autoDownload: _enqueueSubscribedMangaChapters,
        );
    }
  }

  /// 订阅自动下载的生产入队口（[OnlineMangaLibraryService.autoDownload]）：
  /// 五个运行时的书架服务共用，不管新章是后台探针还是作品页刷出来的都走这里。
  Future<void> _enqueueSubscribedMangaChapters(
    OnlineMangaLibraryEntry entry,
    List<OnlineMangaChapter> chapters,
  ) => _context.enqueueSubscribedMangaChapters(entry, chapters);

  /// 网页漫画书架条目的旧落盘根（只为 [OnlineMangaLibraryService] 的构造参数；
  /// 新条目一律住 `fushi_books`，这里从不写东西）。目录名是持久化名，冻结。
  Directory get webComicLibraryRoot =>
      Directory(AppStorageArea.webComic.pathUnder(_databaseDirectory.path));

  /// Kavita 漫画书架条目的旧式落盘根（新条目住 `<fushi_books>/<bookKey>`，见
  /// [OnlineMangaLibraryService.rootDirectory]）。
  Directory get kavitaMangaLibraryRoot =>
      Directory(AppStorageArea.kavitaManga.pathUnder(_databaseDirectory.path));

  /// 互联漫画源书架条目的本地落盘根（占位 manga.json、封面、章节页缓存）。
  ///
  /// 与 Aidoku 的根平级、各自独立：删一个源的缓存不该波及另一个。
  Directory get interconnectMangaLibraryRoot => Directory(
    AppStorageArea.interconnectManga.pathUnder(_databaseDirectory.path),
  );

  /// 旧 Aidoku 书架条目的本地落盘根（占位 manga.json、封面、已下载章节）。
  ///
  /// Aidoku 宿主已移除，但目录名 `aidoku` 是磁盘持久化名（冻结）：旧条目的封面与
  /// 已下载章节仍在这里，删除条目时也要按它清理。
  Directory get aidokuLibraryRoot =>
      Directory(AppStorageArea.aidoku.pathUnder(_databaseDirectory.path));

  /// 关共用的 Mihon 运行时并注销退出时的关闭登记（宿主槽位里的 manager 随各自那一代收尾）。
  void dispose() {
    final ExitFlushCallback? exitShutdown = _mihonRuntimeExitShutdown;
    _mihonRuntimeExitShutdown = null;
    if (exitShutdown != null) {
      ExitFlushRegistry.instance.unregister(exitShutdown);
    }
    unawaited(_shutdownMihonRuntime());
    _mihonRuntime = null;
  }
}
