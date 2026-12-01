import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/novel/online/lnreader_cloudflare.dart';
import 'package:fushi/src/media/novel/online/lnreader_download_counts.dart';
import 'package:fushi/src/media/novel/online/lnreader_legacy_state.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_runtime.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 小说在线源（LNReader 插件）的仓库 / 安装 / 源设置管理器。
///
/// 与漫画 / 视频的 `MihonManager` 同一职责形态（仓库 → 目录 → 安装 → 在线源），
/// 但 LNReader 一个插件就是一个源、插件是纯 JS 没有签名，所以不共用那套 APK
/// 管线。
///
/// 状态在 Drift（第 3 批 M2b）：仓库、已装插件、插件的 `@libs/storage` 三张
/// `lnreader_*` 表，读写只经 [LnReaderStateStore]。仓库 / 已装插件列表是表的内存
/// 副本、每次写后从表重读，改动是逐行 SQL——不再整份快照写盘。插件源码仍落
/// `plugins/<安全名>.js`，Cloudflare / 登录 cookie 落 `cookies.json`（都在
/// [rootDirectory] 下）。
///
/// v182 留下的 `state.json` / `storage/*.json` 由宿主步骤 `m2/lnreader_import`
/// 导入一次（`ensureImported`，app 里接 `HostStepRunner.runStep`——与启动表同一个
/// 执行器）。列表**只能**从 [LnReaderReady] 上取（[state] / [requireReady]）：导入
/// 没完成时根本拿不到列表，不可能把「没读出来」当成「没有源」——UI 按 [state]
/// 画加载 / 「状态读取失败」/ 列表，非 UI 调用方（ctl、获取后端）经 [requireReady]
/// 拿到类型化的 [LnReaderStateUnavailable]。写入口与插件装载同样先过这道闸。
class LnReaderManager extends ChangeNotifier {
  LnReaderManager({
    required this.rootDirectory,
    required this.store,
    required this.runtime,
    required HttpClient Function() httpClientFactory,
    required Future<void> Function() ensureImported,
    this.refreshOnInitialise = false,
    this.cloudflare,
    this.fetchDownloadCounts = false,
    LnReaderDownloadCountsClient? downloadCountsClient,
    int Function()? clock,
  }) : _httpClientFactory = httpClientFactory,
       _ensureImported = ensureImported,
       _downloadCountsClient =
           downloadCountsClient ??
           LnReaderDownloadCountsClient(httpClientFactory: httpClientFactory),
       _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// 插件源码与 cookie jar 的目录（`<support>/lnreader`）。
  final Directory rootDirectory;

  /// 三张 `lnreader_*` 表的唯一读写入口。
  final LnReaderStateStore store;
  final LnReaderRuntime runtime;

  /// 跑宿主步骤 `m2/lnreader_import`（账本已记完成时是空操作）；失败抛。
  final Future<void> Function() _ensureImported;

  /// 与 [runtime] 的出站桥共用的 Cloudflare 放行状态；页面据此给出「站点验证」。
  /// null = 不支持验证（单测）。
  final LnReaderCloudflare? cloudflare;

  /// 初始化后是否立即后台刷新目录。只有真实 app 开（见 AppModel），别改成默认
  /// true——那会让每个构造 manager 的单测都去拉真实网络索引（与
  /// `MihonManager.fetchDownloadCounts` 同一纪律）。
  final bool refreshOnInitialise;

  /// 目录刷新后是否去拉插件的公开下载量（见 `lnreader_download_counts.dart`）。
  /// 只有真实 app 开，与 `MihonManager.fetchDownloadCounts` 同一纪律：单测构造的
  /// manager 不碰外网。
  final bool fetchDownloadCounts;
  final LnReaderDownloadCountsClient _downloadCountsClient;

  /// 插件地址 → 下载量。进程内缓存：每次刷新仓库都重拉统计没有意义（季度口径，
  /// 小时级不会有可见变化），只为新出现的地址补拉。
  final Map<String, int> _downloadCounts = <String, int>{};

  Future<void>? _downloadCountsInFlight;
  final HttpClient Function() _httpClientFactory;
  final int Function() _clock;

  List<LnReaderStore> _storeRows = const <LnReaderStore>[];

  /// 仓库地址 → 最近一次刷新的错误（null = 成功）。只在内存里。
  final Map<String, String?> _storeErrors = <String, String?>{};
  List<LnReaderRepoPlugin> _available = const <LnReaderRepoPlugin>[];
  List<LnReaderInstalledPlugin> _installed = const <LnReaderInstalledPlugin>[];
  final Set<String> _busy = <String>{};
  bool _loading = false;
  Future<void>? _initialising;
  bool _disposed = false;
  Exception? _loadError;
  StackTrace? _loadErrorStack;

  bool _ready = false;
  late final LnReaderReady _readyView = LnReaderReady._(this);

  /// 当前状态：还在导入 / 读表、导入失败、已就绪。一旦就绪就一直就绪（导入只做
  /// 一次，此后只有本 manager 写表）。
  LnReaderState get state {
    if (_ready) return _readyView;
    final Exception? error = _loadError;
    if (error != null) {
      return LnReaderLoadFailed._(
        LnReaderStateUnavailable(error),
        _loadErrorStack ?? StackTrace.empty,
      );
    }
    return const LnReaderLoading._();
  }

  /// 非 UI 调用方（ctl、获取后端、写入口）的唯一入口：等导入与首次读表完成，
  /// 返回就绪视图；导入失败抛 [LnReaderStateUnavailable]（带原始栈）。每次调用
  /// 都会在失败后重跑导入（[initialise] 不缓存失败）。
  Future<LnReaderReady> requireReady() async {
    await initialise();
    return switch (state) {
      final LnReaderReady ready => ready,
      LnReaderLoadFailed(:final LnReaderStateUnavailable error, :final stack) =>
        Error.throwWithStackTrace(error, stack),
      // initialise() 返回时不是就绪就是失败。
      LnReaderLoading() => throw StateError('LnReaderManager not initialised'),
    };
  }

  /// 各仓库目录合并后的可装插件（同 id 后面的仓库覆盖前面，与上游 app 同口径）。
  /// 纯内存，进程重启后要刷新仓库才有；没就绪时恒空（刷新要先就绪）。
  List<LnReaderRepoPlugin> get available => _available;

  bool get loading => _loading;

  /// 测试直接给目录（widget 测试里 HttpClient 是恒 400 的模拟实现，刷不了仓库）。
  @visibleForTesting
  void debugSetAvailable(List<LnReaderRepoPlugin> plugins) {
    _available = plugins;
    _notify();
  }

  bool isBusy(String pluginId) => _busy.contains(pluginId);

  File pluginFile(String pluginId) => File(
    p.join(
      rootDirectory.path,
      'plugins',
      '${lnReaderPluginFileStem(pluginId)}.js',
    ),
  );

  /// 确保旧状态已导入，并开始跟随两张表；幂等，页面进来就调。随后后台刷新用户
  /// 添加的仓库目录。返回时 [stores] / [installed] 已是表的当前内容。
  ///
  /// 导入 / 读表抛 [Exception]（IO 失败等可重试的失败）时**不抛**：页面是
  /// fire-and-forget 调的，失败落成 [LnReaderLoadFailed] 并写错误日志，且不缓存这次
  /// 失败——下一次调用（页面上的「重试」）从头再跑导入。[Error] 是编程错误，照常上抛。
  Future<void> initialise() => _initialising ??= _initialiseOnce();

  Future<void> _initialiseOnce() async {
    try {
      await _ensureImported();
      await _reload();
    } on Exception catch (error, stack) {
      // 只接 Exception（读旧文件 / 读表的 IO 失败）：可重试，显示「状态读取失败」。
      // Error 是编程错误（如本进程没有宿主步骤执行器），照常上抛，不包装成重试按钮。
      _initialising = null;
      _loadError = error;
      _loadErrorStack = stack;
      ErrorLogService.instance.log('LnReaderManager.initialise', error, stack);
      _notify();
      return;
    }
    _loadError = null;
    _loadErrorStack = null;
    _ready = true;
    _notify();
    if (refreshOnInitialise) unawaited(refreshStores());
  }

  /// 从表重读两份列表。只有本 manager 写这三张表（导入在 [initialise] 里先于
  /// 首次重读完成），所以每次自己的写之后重读一次就始终与表一致，调用方
  /// `await` 写入口返回时看到的就是写后的列表。
  Future<void> _reload() async {
    final List<LnReaderStore> stores = await store.readStores();
    final List<LnReaderInstalledPlugin> plugins = await store.readPlugins();
    // 不可变副本：[LnReaderReady] 把它们交给调用方，外部改不动 manager 的副本。
    _storeRows = List<LnReaderStore>.unmodifiable(stores);
    _installed = List<LnReaderInstalledPlugin>.unmodifiable(plugins);
    _notify();
  }

  /// 写入口与插件装载的唯一闸：旧状态没导入就抛 [LnReaderStateUnavailable]。
  Future<void> _requireImported() => requireReady();

  /// 已装插件（按 id，直接查表）；没装返回 null。旧状态没导入时抛
  /// [LnReaderStateUnavailable]——不能把「没读到」报成「插件没装」。
  Future<LnReaderInstalledPlugin?> findInstalled(String pluginId) async {
    await _requireImported();
    return store.plugin(pluginId);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ── 仓库 ────────────────────────────────────────────────────────────────

  /// 规范化并校验仓库地址；非 http(s) 返回 null。
  static String? normaliseStoreUrl(String raw) {
    final String value = raw.trim();
    final Uri? uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'https' && uri.scheme != 'http') return null;
    return uri.toString();
  }

  Future<void> addStore(String rawUrl) async {
    final String? url = normaliseStoreUrl(rawUrl);
    if (url == null) throw FormatException('Invalid repository URL', rawUrl);
    await _requireImported();
    await store.addStore(
      indexUrl: url,
      name: lnReaderStoreDisplayName(url),
      addedAt: _clock(),
    );
    await _reload();
    await refreshStores();
  }

  /// 把 [existing] 的地址改成 [rawUrl]，位置不变。
  Future<void> editStore(LnReaderStore existing, String rawUrl) async {
    final String? url = normaliseStoreUrl(rawUrl);
    if (url == null) throw FormatException('Invalid repository URL', rawUrl);
    await _requireImported();
    await store.replaceStoreUrl(
      from: existing.indexUrl,
      to: url,
      name: lnReaderStoreDisplayName(url),
    );
    _storeErrors.remove(existing.indexUrl);
    await _reload();
    await refreshStores();
  }

  Future<void> removeStore(LnReaderStore existing) async {
    await _requireImported();
    await store.removeStore(existing.indexUrl);
    _storeErrors.remove(existing.indexUrl);
    _available = <LnReaderRepoPlugin>[
      for (final LnReaderRepoPlugin plugin in _available)
        if (plugin.storeUrl != existing.indexUrl) plugin,
    ];
    await _reload();
  }

  /// 重新拉取所有仓库索引。单个仓库失败只记在该仓库上，不影响其它仓库。
  /// 没就绪时是空操作：仓库列表还不是真相（UI 那时显示的是加载 / 读取失败，
  /// ctl 在 [requireReady] 就已经拿到错误）。
  Future<void> refreshStores() async {
    if (!_ready || _loading) return;
    _loading = true;
    _notify();
    try {
      final List<LnReaderRepoPlugin> merged = <LnReaderRepoPlugin>[];
      for (final LnReaderStore repo in _storeRows) {
        try {
          final List<LnReaderRepoPlugin> plugins = parseLnReaderIndex(
            await _getText(repo.indexUrl),
            storeUrl: repo.indexUrl,
          );
          merged.addAll(plugins);
          _storeErrors[repo.indexUrl] = null;
        } on Object catch (error) {
          _storeErrors[repo.indexUrl] = '$error';
        }
      }
      final Map<String, LnReaderRepoPlugin> byId =
          <String, LnReaderRepoPlugin>{};
      for (final LnReaderRepoPlugin plugin in merged) {
        // 已装插件只认它来源仓库的条目：否则任意第三方仓库发一个同 id、版本号
        // 更高的条目就会顶掉它，「全部更新」静默把官方插件换成第三方代码。
        final LnReaderInstalledPlugin? installed = _installedById(plugin.id);
        final LnReaderRepoPlugin? kept = byId[plugin.id];
        if (installed != null &&
            kept != null &&
            kept.storeUrl == installed.storeUrl &&
            plugin.storeUrl != installed.storeUrl) {
          continue;
        }
        byId.remove(plugin.id);
        byId[plugin.id] = plugin;
      }
      _available = _withDownloadCounts(byId.values.toList(growable: false));
    } finally {
      _loading = false;
      _notify();
    }
    // 下载量在目录出来之后后台补：统计接口在部分网络下要等到超时，不能让它
    // 拖住加载条。
    if (fetchDownloadCounts) unawaited(refreshDownloadCounts());
  }

  List<LnReaderRepoPlugin> _withDownloadCounts(
    List<LnReaderRepoPlugin> plugins,
  ) => <LnReaderRepoPlugin>[
    for (final LnReaderRepoPlugin plugin in plugins)
      plugin.downloadCount == _downloadCounts[plugin.url]
          ? plugin
          : plugin.withDownloadCount(_downloadCounts[plugin.url]),
  ];

  /// 为目录里还没有下载量的插件补拉一次，拿到后回填 [available] 并通知。
  /// 并发调用合并成一次；失败只是「没有数据」，不抛。
  Future<void> refreshDownloadCounts() =>
      _downloadCountsInFlight ??= _refreshDownloadCounts().whenComplete(
        () => _downloadCountsInFlight = null,
      );

  Future<void> _refreshDownloadCounts() async {
    final List<String> missing = <String>[
      for (final LnReaderRepoPlugin plugin in _available)
        if (!_downloadCounts.containsKey(plugin.url)) plugin.url,
    ];
    // 非 GitHub 托管的地址客户端直接判无数据、不发请求；拉失败的下次刷新再试。
    if (missing.isEmpty) return;
    final Map<String, int> fetched = await _downloadCountsClient.fetch(missing);
    if (_disposed || fetched.isEmpty) return;
    _downloadCounts.addAll(fetched);
    _available = _withDownloadCounts(_available);
    _notify();
  }

  Future<String> _getText(String url) async {
    final HttpClient client = _httpClientFactory();
    try {
      final HttpClientRequest request = await client.getUrl(Uri.parse(url));
      final HttpClientResponse response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      final String body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 60));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}', uri: Uri.parse(url));
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }

  // ── 安装 ────────────────────────────────────────────────────────────────

  LnReaderInstalledPlugin? _installedById(String pluginId) {
    for (final LnReaderInstalledPlugin plugin in _installed) {
      if (plugin.id == pluginId) return plugin;
    }
    return null;
  }

  /// 安装或更新：下载 JS → 原子落盘 → 登记（更新保留已有的启停 / 排序 / 置顶 /
  /// 换行合并开关与安装时刻，新装排在最后）。
  Future<void> install(LnReaderRepoPlugin plugin) async {
    await _requireImported();
    if (!_busy.add(plugin.id)) return;
    _notify();
    try {
      final String code = await _getText(plugin.url);
      if (!code.contains('exports')) {
        throw FormatException('Not an LNReader plugin', plugin.url);
      }
      await writeTextFileAtomically(pluginFile(plugin.id), code);
      await store.upsertPlugin(plugin, installedAt: _clock());
      await runtime.forget(plugin.id);
      await _reload();
    } finally {
      _busy.remove(plugin.id);
      _notify();
    }
  }

  /// 卸载：删插件代码与登记。插件的 `@libs/storage`（登录态 / token）默认**保留**，
  /// 重装同一插件即接回——与 Mihon / Aniyomi 卸载默认保留源偏好同一口径（spec
  /// 2026-10-26 §5.2「卸载扩展：保留扩展数据，撤销即重装并接回」）。[clearData]
  /// 为 true 时同一个事务里一并删存储行，并删掉盘上的旧存储副本（同 [clearData]；
  /// 清数据也有独立入口）。
  Future<void> uninstall(
    LnReaderInstalledPlugin plugin, {
    bool clearData = false,
  }) async {
    await _requireImported();
    if (clearData) {
      await purgeLnReaderLegacyStorageCopies(rootDirectory, plugin.id);
    }
    await store.deletePlugin(plugin.id, clearStorage: clearData);
    await _reload();
    await runtime.forget(plugin.id);
    final File code = pluginFile(plugin.id);
    if (await code.exists()) await code.delete();
  }

  Future<void> setEnabled(LnReaderInstalledPlugin plugin, bool enabled) =>
      _update(() => store.setEnabled(plugin.id, enabled));

  Future<void> setPinned(LnReaderInstalledPlugin plugin, bool pinned) =>
      _update(() => store.setPinned(plugin.id, pinned));

  /// 源级开关「合并段内换行」（拍板台 zCkIxtnwcV）。
  Future<void> setMergeLineBreaks(LnReaderInstalledPlugin plugin, bool merge) =>
      _update(() => store.setMergeLineBreaks(plugin.id, merge));

  /// 与相邻源交换位置（[delta] = -1 上移 / +1 下移）。
  Future<void> move(LnReaderInstalledPlugin plugin, int delta) async {
    await _requireImported();
    final List<String> ids = <String>[
      for (final LnReaderInstalledPlugin e in _installed) e.id,
    ];
    final int index = ids.indexOf(plugin.id);
    final int target = index + delta;
    if (index < 0 || target < 0 || target >= ids.length) return;
    ids.insert(target, ids.removeAt(index));
    await reorder(ids);
  }

  /// 拖拽重排：按 [orderedIds] 的先后重新连续编号 `sortOrder`（置顶组与普通组
  /// 仍按置顶优先排，组内即给出的顺序）；列表里没有的插件按原相对顺序排在后面。
  Future<void> reorder(List<String> orderedIds) async {
    await _requireImported();
    final Set<String> known = <String>{
      for (final LnReaderInstalledPlugin plugin in _installed) plugin.id,
    };
    final Set<String> listed = <String>{};
    final List<String> ordered = <String>[
      for (final String id in orderedIds)
        if (known.contains(id) && listed.add(id)) id,
      for (final LnReaderInstalledPlugin plugin in _installed)
        if (!listed.contains(plugin.id)) plugin.id,
    ];
    await store.renumberPlugins(ordered);
    await _reload();
  }

  /// 清掉插件的 `@libs/storage`（登录态 / 缓存的 token 等），并让运行时重新装载。
  ///
  /// 存储行与盘上的 v182 旧副本（导入后的 `storage.imported-v183/` 留底、坏文件
  /// 留底、改名没成功时的原名文件）是同一份 token，一起删
  /// （[purgeLnReaderLegacyStorageCopies]）。先删文件：删不掉就抛、行还在，用户
  /// 重试即可，不会出现「显示已清除、盘上还有 token」。
  Future<void> clearData(LnReaderInstalledPlugin plugin) async {
    await _requireImported();
    await purgeLnReaderLegacyStorageCopies(rootDirectory, plugin.id);
    await store.clearStorage(plugin.id);
    await runtime.forget(plugin.id);
  }

  Future<void> _update(Future<void> Function() write) async {
    await _requireImported();
    await write();
    await _reload();
  }

  // ── 运行时接线 ──────────────────────────────────────────────────────────

  /// 装载已安装插件，返回其元数据（筛选器 / 封面请求头等）。
  ///
  /// 旧状态没导入时不装：插件的存储还在旧文件里，带着空存储起插件的话，它第一次
  /// `storage.set` 就把登录态 / token 整份盖掉。
  Future<LnReaderPluginInfo> load(LnReaderInstalledPlugin plugin) =>
      runtime.ensureLoaded(plugin.id, () async {
        await _requireImported();
        final String? code = await readAtomicallyWrittenTextFileIfExists(
          pluginFile(plugin.id),
        );
        if (code == null) {
          throw LnReaderPluginException('Plugin file missing: ${plugin.id}');
        }
        return (code: code, storage: await store.readStorage(plugin.id));
      });

  /// 运行时回调：插件写了 `@libs/storage`（整份快照），一个事务替换该插件的存储行。
  Future<void> persistStorage(
    String pluginId,
    Map<String, Object?> data,
  ) async {
    await _requireImported();
    await store.replaceStorage(pluginId, data, updatedAt: _clock());
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(runtime.dispose());
    super.dispose();
  }
}

/// LNReader 状态读不出来（旧状态导入 `m2/lnreader_import` 没完成）：类型化的
/// 「状态读取失败」，不是空态。[cause] 是导入抛出的原始错误。
final class LnReaderStateUnavailable implements Exception {
  const LnReaderStateUnavailable(this.cause);

  final Exception cause;

  @override
  String toString() => 'LNReader state unavailable: $cause';
}

/// [LnReaderManager.state] 的三种形态。仓库 / 已装插件列表只在 [LnReaderReady]
/// 上，从类型上杜绝「导入没完成却把空列表当真相」。
sealed class LnReaderState {
  const LnReaderState();
}

/// 还在导入 / 首次读表。
final class LnReaderLoading extends LnReaderState {
  const LnReaderLoading._();
}

/// 导入失败；页面画「状态读取失败」+ 重试（[LnReaderManager.initialise] 重跑）。
final class LnReaderLoadFailed extends LnReaderState {
  const LnReaderLoadFailed._(this.error, this.stack);

  final LnReaderStateUnavailable error;
  final StackTrace stack;
}

/// 已就绪：列表是表的当前内容（活视图，随 manager 的每次写更新；就绪后不会再
/// 退回别的状态）。
final class LnReaderReady extends LnReaderState {
  LnReaderReady._(this._manager);

  final LnReaderManager _manager;

  /// 产出本视图的 manager（写入口、装载、目录都在它上面）。
  LnReaderManager get manager => _manager;

  /// 已登记的仓库（按登记顺序），带最近一次刷新的错误。
  List<LnReaderStore> get stores => <LnReaderStore>[
    for (final LnReaderStore store in _manager._storeRows)
      store.withError(_manager._storeErrors[store.indexUrl]),
  ];

  /// 已装插件 = 在线源，按「置顶在前，其余按 sortOrder」排好。
  List<LnReaderInstalledPlugin> get installed => _manager._installed;

  LnReaderInstalledPlugin? installedById(String pluginId) =>
      _manager._installedById(pluginId);

  /// 目录里的版本比已装的新，且来自已装插件的来源仓库——别的仓库里同 id 的
  /// 条目不是它的更新（插件没有签名，来源仓库是唯一的身份绑定）。
  bool hasUpdate(LnReaderRepoPlugin plugin) {
    final LnReaderInstalledPlugin? installed = installedById(plugin.id);
    return installed != null &&
        plugin.storeUrl == installed.storeUrl &&
        compareLnReaderVersions(plugin.version, installed.version) > 0;
  }
}

/// 解析仓库索引（`plugins.min.json`：顶层数组）。不是数组直接抛——那不是
/// LNReader 仓库（最常见：填成了仓库主页地址）。
List<LnReaderRepoPlugin> parseLnReaderIndex(
  String body, {
  required String storeUrl,
}) {
  final Object? decoded = jsonDecode(body);
  if (decoded is! List) {
    throw const FormatException('Not an LNReader plugin index');
  }
  return <LnReaderRepoPlugin>[
    for (final Object? raw in decoded)
      if (LnReaderRepoPlugin.tryParse(raw, storeUrl: storeUrl)
          case final LnReaderRepoPlugin plugin)
        plugin,
  ];
}

/// 按点分数字段比较版本号（`1.10.0` > `1.9.3`）；非数字段按字符串比。
int compareLnReaderVersions(String a, String b) {
  final List<String> left = a.split('.');
  final List<String> right = b.split('.');
  final int length = left.length > right.length ? left.length : right.length;
  for (int i = 0; i < length; i++) {
    final String x = i < left.length ? left[i] : '0';
    final String y = i < right.length ? right[i] : '0';
    final int? nx = int.tryParse(x);
    final int? ny = int.tryParse(y);
    final int result = nx != null && ny != null
        ? nx.compareTo(ny)
        : x.compareTo(y);
    if (result != 0) return result;
  }
  return 0;
}
