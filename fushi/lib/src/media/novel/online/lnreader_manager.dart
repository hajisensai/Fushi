import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/novel/online/lnreader_cloudflare.dart';
import 'package:fushi/src/media/novel/online/lnreader_download_counts.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_runtime.dart';
import 'package:fushi/src/media/online/host/online_host_leftovers.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/net/extension_artifact_fetch.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi_engine/utils/net/extension_store_url.dart';

part 'lnreader_source_session.dart';

/// LNReader 官方插件仓库地址。**不再内置**（2026-10-09 用户口径：「扩展仓库内置
/// 仓库全部不内置」）——仓库列表与漫画 / 视频一样从空开始，由用户自己添加。
///
/// 这个常量只服务存量迁移：2026-09-25 ~ 2026-10-09 的版本把它当成运行时合成、
/// 不落盘、不可删的内置项（迁移见 [migrateLegacyBuiltinLnReaderStore]）。
const String kLnReaderLegacyOfficialStoreUrl =
    'https://raw.githubusercontent.com/LNReader/lnreader-plugins/plugins/v3.0.0/.dist/plugins.min.json';

/// `state.json` 里「旧内置仓库迁移已做过」的标记键（持久化名，冻结）。
const String kLnReaderLegacyStoreMigratedKey = 'legacyBuiltinStoreMigrated';

/// 旧内置仓库的迁移判据（纯函数，单测直接钉）：
///
/// - 已迁移过（[migrated]）→ 原样返回。用户迁移后自己删掉这个仓库，下次启动
///   不会被塞回来；
/// - 有已装插件的来源仓库是 [legacyUrl]、而用户仓库里还没有它 → 把它补成一条
///   **普通的**用户仓库（排第一，与旧内置位置一致），已装插件因此继续能检查更新；
/// - 从没装过官方插件 → 不补，旧内置仓库从此不再出现。
List<LnReaderStore> migrateLegacyBuiltinLnReaderStore({
  required List<LnReaderStore> stores,
  required List<LnReaderInstalledPlugin> installed,
  required String legacyUrl,
  required bool migrated,
}) {
  if (migrated) return stores;
  if (stores.any((LnReaderStore store) => store.indexUrl == legacyUrl)) {
    return stores;
  }
  final bool used = installed.any(
    (LnReaderInstalledPlugin plugin) => plugin.storeUrl == legacyUrl,
  );
  if (!used) return stores;
  return <LnReaderStore>[
    LnReaderStore(indexUrl: legacyUrl, name: 'LNReader'),
    ...stores,
  ];
}

/// 小说在线源（LNReader 插件）的仓库 / 安装 / 源设置管理器。
///
/// 与漫画 / 视频的 `MihonManager` 同一职责形态（仓库 → 目录 → 安装 → 在线源），
/// 但 LNReader 一个插件就是一个源、插件是纯 JS 没有签名，所以不共用那套 APK
/// 管线。状态不进 Drift：仓库与已装插件落 `state.json`，插件源码落
/// `plugins/<id>.js`，插件的 `@libs/storage` 落 `storage/<id>.json`——删掉整个
/// [rootDirectory] 就是彻底卸载，不留孤儿行，也不需要 schema 迁移。
class LnReaderManager extends ChangeNotifier
    implements
        DirectInstallSourceHost<LnReaderRepoPlugin, LnReaderInstalledPlugin> {
  LnReaderManager({
    required this.rootDirectory,
    required LnReaderRuntime runtime,
    required HttpClient Function() httpClientFactory,
    this.legacyBuiltinStoreUrl = kLnReaderLegacyOfficialStoreUrl,
    this.refreshOnInitialise = false,
    this.cloudflare,
    this.fetchDownloadCounts = false,
    LnReaderDownloadCountsClient? downloadCountsClient,
    int Function()? clock,
  }) : _runtime = runtime,
       _httpClientFactory = httpClientFactory,
       _downloadCountsClient =
           downloadCountsClient ??
           LnReaderDownloadCountsClient(httpClientFactory: httpClientFactory),
       _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Directory rootDirectory;
  final LnReaderRuntime _runtime;

  /// 插件执行面对外的部分。取目录（热门 / 最新 / 搜索）不在这个类型上，一律经
  /// [LnReaderSourceSession]（架构重构 M3，审计 ops-reimplements-catalog）。
  LnReaderHostRuntime get runtime => _runtime;

  /// 与 [runtime] 的出站桥共用的 Cloudflare 放行状态；页面据此给出「站点验证」。
  /// null = 不支持验证（单测）。
  final LnReaderCloudflare? cloudflare;

  /// 旧版本内置仓库的地址，只用于存量迁移（见
  /// [migrateLegacyBuiltinLnReaderStore]）。生产恒为
  /// [kLnReaderLegacyOfficialStoreUrl]；单测可指向本地服务器。
  final String legacyBuiltinStoreUrl;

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

  List<LnReaderStore> _stores = const <LnReaderStore>[];
  List<LnReaderRepoPlugin> _available = const <LnReaderRepoPlugin>[];
  List<LnReaderInstalledPlugin> _installed = const <LnReaderInstalledPlugin>[];
  final Set<String> _busy = <String>{};
  bool _loading = false;
  Future<void>? _initialising;
  bool _disposed = false;

  /// `state.json` 已经成功读进内存。读不出来（IO 失败）时恒 false：内存里的空
  /// 列表不是真相，任何写盘都会拿它盖掉磁盘上完好的状态。
  bool _stateLoaded = false;

  /// 旧内置仓库的迁移标记还没落盘（读盘时发现缺标记，写盘还没成功）。任何一次
  /// 成功的 [_writeState] 都带标记，所以它成功即清。
  bool _migrationMarkerPending = false;
  Object? _stateError;
  StackTrace? _stateErrorStack;

  /// 最近一次读 `state.json` 的失败（null = 已读到，或还没读过）。此时
  /// [installed] / [stores] 是空的占位而不是真相，所有改动都会被 [ensureReady]
  /// 拒绝；下一次 [initialise] 重读。
  @override
  Object? get loadError => _stateError;

  // ── 宿主契约视图（OnlineSourceHost）────────────────────────────────────

  @override
  UpdateFeedKind get updateFeedKind => UpdateFeedKind.novelExtension;

  late final HostViewCache<LnReaderStore, ExtensionStoreEntry> _storeView =
      HostViewCache<LnReaderStore, ExtensionStoreEntry>(
        (List<LnReaderStore> stores) => <ExtensionStoreEntry>[
          for (final LnReaderStore store in stores)
            ExtensionStoreEntry(
              indexUrl: store.indexUrl,
              name: store.name,
              lastError: store.lastError,
            ),
        ],
      );

  late final HostViewCache<
    LnReaderRepoPlugin,
    ExtensionCatalogEntry<LnReaderRepoPlugin>
  >
  _catalogView =
      HostViewCache<
        LnReaderRepoPlugin,
        ExtensionCatalogEntry<LnReaderRepoPlugin>
      >(
        (List<LnReaderRepoPlugin> plugins) =>
            <ExtensionCatalogEntry<LnReaderRepoPlugin>>[
              for (final LnReaderRepoPlugin plugin in plugins)
                lnReaderCatalogEntry(plugin),
            ],
      );

  late final HostViewCache<
    LnReaderInstalledPlugin,
    InstalledExtensionEntry<LnReaderInstalledPlugin>
  >
  _installedView =
      HostViewCache<
        LnReaderInstalledPlugin,
        InstalledExtensionEntry<LnReaderInstalledPlugin>
      >(
        (List<LnReaderInstalledPlugin> plugins) =>
            <InstalledExtensionEntry<LnReaderInstalledPlugin>>[
              for (final LnReaderInstalledPlugin plugin in plugins)
                InstalledExtensionEntry<LnReaderInstalledPlugin>(
                  raw: plugin,
                  id: plugin.id,
                  name: plugin.name,
                  language: plugin.lang,
                  version: plugin.version,
                  enabled: plugin.enabled,
                  iconUrl: plugin.iconUrl,
                  site: plugin.site,
                  storeUrl: plugin.storeUrl,
                  searchTerms: <String>[plugin.name, plugin.id],
                ),
            ],
      );

  @override
  List<ExtensionStoreEntry> get extensionStores => _storeView.of(_stores);

  @override
  List<ExtensionCatalogEntry<LnReaderRepoPlugin>> get extensionCatalog =>
      _catalogView.of(_available);

  @override
  List<InstalledExtensionEntry<LnReaderInstalledPlugin>>
  get installedExtensions => _installedView.of(_installed);

  @override
  List<ExtensionCatalogEntry<LnReaderRepoPlugin>> get extensionUpdates =>
      <ExtensionCatalogEntry<LnReaderRepoPlugin>>[
        for (final ExtensionCatalogEntry<LnReaderRepoPlugin> entry
            in extensionCatalog)
          if (hasUpdate(entry.raw)) entry,
      ];

  /// 同一个插件出现在多个仓库时取目录里的最后一条（LNReader 没有整数版本号可比；
  /// 与以前 ops `ext install` 的取法相同）。
  @override
  ExtensionCatalogEntry<LnReaderRepoPlugin>? installCandidate(String id) =>
      extensionCatalog
          .where((ExtensionCatalogEntry<LnReaderRepoPlugin> e) => e.id == id)
          .lastOrNull;

  /// 已登记的仓库。
  List<LnReaderStore> get stores => _stores;

  /// 各仓库目录合并后的可装插件（同 id 后面的仓库覆盖前面，与上游 app 同口径）。
  /// 纯内存，进程重启后要刷新仓库才有。
  List<LnReaderRepoPlugin> get available => _available;

  /// 已装插件 = 在线源，按「置顶在前，其余按 sortOrder」排好。
  List<LnReaderInstalledPlugin> get installed => _installed;

  @override
  bool get loading => _loading;

  /// LNReader 的操作失败一律直接抛给调用方（仓库刷新的失败落在各仓库的
  /// [ExtensionStoreEntry.lastError]），没有「只记下不抛」的宿主级错误。
  @override
  String? get error => null;

  /// 测试直接给目录（widget 测试里 HttpClient 是恒 400 的模拟实现，刷不了仓库）。
  @visibleForTesting
  void debugSetAvailable(List<LnReaderRepoPlugin> plugins) {
    _available = plugins;
    _notify();
  }

  @override
  bool isExtensionBusy(String id) => _busy.contains(id);

  /// state.json 已读到，或读失败已落进 [loadError]。
  @override
  bool get isLocalReady => _stateLoaded || _stateError != null;

  File get _stateFile => File(p.join(rootDirectory.path, 'state.json'));

  File pluginFile(String pluginId) =>
      File(p.join(rootDirectory.path, 'plugins', '${_safeName(pluginId)}.js'));

  File _storageFile(String pluginId) => File(
    p.join(rootDirectory.path, 'storage', '${_safeName(pluginId)}.json'),
  );

  /// 插件 id 是仓库给的任意字符串；落盘文件名只留安全字符，杜绝 `../`。
  static String _safeName(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_').replaceAll('..', '_');

  /// 读盘；幂等，页面进来就调。随后后台刷新用户添加的仓库目录。
  ///
  /// **不抛**：页面是 fire-and-forget 调的。读盘失败记在 [loadError] 并写错误
  /// 日志，状态保持「未加载」，且不缓存这次失败——下一次调用重读（一次瞬时 IO
  /// 错误不该让本次进程再也进不去）。要「读不到就失败」的调用方用 [ensureReady]。
  ///
  /// 重试只补没做完的那一步：盘上状态**只读一次**。读到之后内存就是真相（用户
  /// 的改动都落在内存上），再读一遍会拿盘上的旧文件把它盖掉；所以读到之后的
  /// 失败（迁移标记写盘）下一次只补写标记。
  @override
  Future<void> initialise() => _initialising ??= _initialiseOnce();

  /// 读 state.json 就是全部本地状态；不抛（读失败落 [loadError]）。
  @override
  Future<void> ensureLocalReady() => initialise();

  Future<void> _initialiseOnce() async {
    try {
      if (!_stateLoaded) await _loadState();
      _stateError = null;
      _stateErrorStack = null;
      if (_migrationMarkerPending) await _writeState();
    } on Object catch (error, stack) {
      _initialising = null;
      // [loadError] 只表示「没读到」；读到之后的写盘失败只进错误日志。
      if (!_stateLoaded) {
        _stateError = error;
        _stateErrorStack = stack;
      }
      ErrorLogService.instance.log('LnReaderManager.initialise', error, stack);
      _notify();
    }
  }

  /// 状态已从盘上读到才返回；读不到就把那次读盘错误原样抛给调用方。所有会写
  /// `state.json` 的入口先过这里：没读到真相就不许写。
  Future<void> ensureReady() async {
    if (_stateLoaded) return;
    await initialise();
    if (_stateLoaded) return;
    Error.throwWithStackTrace(
      _stateError ?? StateError('LNReader state not loaded'),
      _stateErrorStack ?? StackTrace.current,
    );
  }

  /// 把 `state.json` 读进内存。整个进程只成功一次（见 [initialise]）。
  Future<void> _loadState() async {
    await rootDirectory.create(recursive: true);
    final Map<String, Object?> state = await _readJsonObject(_stateFile);
    final List<LnReaderStore> stored = <LnReaderStore>[
      if (state['stores'] is List)
        for (final Object? raw in state['stores'] as List)
          if (LnReaderStore.tryFromJson(raw) case final LnReaderStore store)
            store,
    ];
    _installed = _sorted(<LnReaderInstalledPlugin>[
      if (state['installed'] is List)
        for (final Object? raw in state['installed'] as List)
          if (LnReaderInstalledPlugin.tryFromJson(raw)
              case final LnReaderInstalledPlugin plugin)
            plugin,
    ]);
    final bool migrated = state[kLnReaderLegacyStoreMigratedKey] == true;
    _stores = migrateLegacyBuiltinLnReaderStore(
      stores: stored,
      installed: _installed,
      legacyUrl: legacyBuiltinStoreUrl,
      migrated: migrated,
    );
    // 迁移只做一次：无论补没补仓库都落一次标记，此后用户删掉它不会被塞回来。
    // 全新安装（没有 state.json、没装过任何插件）不写盘，等第一次真实改动时
    // 由 [_writeState] 一并带上标记。
    _migrationMarkerPending =
        !migrated && (state.isNotEmpty || _stores.isNotEmpty);
    _stateLoaded = true;
    _notify();
    if (refreshOnInitialise) unawaited(refreshStores());
  }

  /// 读一个 JSON 对象文件（`state.json` / 插件存储）。三种结果分开：
  ///
  /// - 文件不存在 → 空（全新安装 / 插件没写过存储）；
  /// - **读不出来**（IO 失败：占用、权限、磁盘错误）→ 抛。文件多半完好，当空
  ///   起的话下一次写盘就把它盖掉；
  /// - 读出来但不是 JSON 对象（坏文件）→ 先把原文件改名留底，再按空起。坏文件
  ///   不该让整个小说源功能进不去，但也不该被静默覆盖。留底失败同样抛。
  Future<Map<String, Object?>> _readJsonObject(File file) async {
    if (!await file.exists()) return <String, Object?>{};
    final Uint8List bytes = await file.readAsBytes();
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException catch (error, stack) {
      await _quarantine(file, error, stack);
      return <String, Object?>{};
    }
    if (decoded is! Map) {
      await _quarantine(
        file,
        FormatException('Not a JSON object', file.path),
        StackTrace.current,
      );
      return <String, Object?>{};
    }
    return decoded.map(
      (Object? key, Object? value) =>
          MapEntry<String, Object?>(key.toString(), value),
    );
  }

  /// 坏文件留底名的前缀：`<原文件名>.corrupt-<时间戳>`。
  static String _corruptPrefix(File file) =>
      '${p.basename(file.path)}.corrupt-';

  /// [name] 是不是 [file] 的留底：前缀之后必须是纯数字时间戳。只比前缀会命中
  /// 别的插件的存储文件（id 为 `a.json.corrupt-x` 的插件，存储文件名正好以
  /// 插件 `a` 的留底前缀开头）。
  static bool _isCorruptBackupName(File file, String name) {
    final String prefix = _corruptPrefix(file);
    return name.startsWith(prefix) &&
        RegExp(r'^\d+$').hasMatch(name.substring(prefix.length));
  }

  Future<void> _quarantine(File file, Object error, StackTrace stack) async {
    final File backup = File(
      p.join(file.parent.path, '${_corruptPrefix(file)}${_clock()}'),
    );
    await file.rename(backup.path);
    ErrorLogService.instance.log(
      'LnReaderManager.corruptFile',
      '${p.basename(file.path)} -> ${p.basename(backup.path)}: $error',
      stack,
    );
  }

  /// [file] 的坏文件留底（[_quarantine] 留下的）。
  Future<List<File>> _corruptBackups(File file) async {
    final Directory parent = file.parent;
    if (!await parent.exists()) return const <File>[];
    return <File>[
      await for (final FileSystemEntity entity in parent.list())
        if (entity is File &&
            _isCorruptBackupName(file, p.basename(entity.path)))
          entity,
    ];
  }

  Future<void> _writeState() async {
    if (!_stateLoaded) {
      throw StateError('LNReader state must be loaded before it is written');
    }
    await rootDirectory.create(recursive: true);
    await _writeAtomically(
      _stateFile,
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'stores': <Object?>[
          for (final LnReaderStore store in _stores) store.toJson(),
        ],
        'installed': <Object?>[
          for (final LnReaderInstalledPlugin plugin in _installed)
            plugin.toJson(),
        ],
        // 能走到写盘说明 initialise 已经跑过迁移判据。
        kLnReaderLegacyStoreMigratedKey: true,
      }),
    );
    _migrationMarkerPending = false;
  }

  /// 每个目标文件一条写入链：同一文件的写按调用顺序串行（审查 B3）。
  ///
  /// 插件连续 `storage.set` 几个键、用户快速连点启用 / 排序，都会并发触发整份
  /// 快照写盘。共用一个 `.part` 时几路写互相覆盖、互相 rename，实测 50 轮里 24 轮
  /// 落下坏 JSON——而读取把坏 JSON 当空状态，结果是所有已装插件、用户仓库或插件
  /// 登录态整份丢失。串行后最后发起的那次写一定最后落盘。
  final Map<String, Future<void>> _writeChains = <String, Future<void>>{};
  int _tempSeq = 0;

  Future<void> _writeAtomically(File target, String contents) {
    final String key = target.path;
    final Future<void> previous = _writeChains[key] ?? Future<void>.value();
    final Future<void> next = () async {
      try {
        await previous;
      } on Object {
        // 前一次写的失败已经交给它自己的调用方；这里只保证顺序，不影响本次写。
      }
      await _writeFile(target, contents);
    }();
    _writeChains[key] = next;
    unawaited(
      next.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_writeChains[key], next)) _writeChains.remove(key);
      }),
    );
    return next;
  }

  Future<void> _writeFile(File target, String contents) async {
    await target.parent.create(recursive: true);
    // 串行之外再给临时文件唯一名：即便将来有别的写入口绕过链，也不会互踩。
    final File temp = File('${target.path}.${++_tempSeq}.part');
    try {
      await temp.writeAsString(contents, flush: true);
      await temp.rename(target.path);
    } on Object {
      await deleteHostLeftover(temp, context: 'LnReaderManager.writeFile');
      rethrow;
    }
  }

  static List<LnReaderInstalledPlugin> _sorted(
    List<LnReaderInstalledPlugin> plugins,
  ) =>
      List<LnReaderInstalledPlugin>.of(plugins)
        ..sort((LnReaderInstalledPlugin a, LnReaderInstalledPlugin b) {
          if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
          final int order = a.sortOrder.compareTo(b.sortOrder);
          return order != 0 ? order : a.name.compareTo(b.name);
        });

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ── 仓库 ────────────────────────────────────────────────────────────────

  /// 仓库地址校验与归一化走全仓唯一判据 [requireExtensionStoreUrl]（与 Mihon
  /// 仓库共用：全角句点 / 表意句号归一化，明文 http 要调用方拿到用户同意后传
  /// [allowInsecure]）。
  @override
  Future<void> addStore(String rawUrl, {bool allowInsecure = false}) async {
    final String url = requireExtensionStoreUrl(
      rawUrl,
      allowInsecure: allowInsecure,
    ).toString();
    await ensureReady();
    if (_stores.any((LnReaderStore store) => store.indexUrl == url)) return;
    _storesGeneration++;
    _stores = <LnReaderStore>[
      ..._stores,
      LnReaderStore(indexUrl: url, name: lnReaderStoreDisplayName(url)),
    ];
    await _writeState();
    _notify();
    await refreshStores();
  }

  /// 把 [fromIndexUrl] 那个仓库的地址改成 [rawUrl]（位置不变）。
  @override
  Future<void> editStore(
    String fromIndexUrl,
    String rawUrl, {
    bool allowInsecure = false,
  }) async {
    final String url = requireExtensionStoreUrl(
      rawUrl,
      allowInsecure: allowInsecure,
    ).toString();
    await ensureReady();
    _storesGeneration++;
    _stores = <LnReaderStore>[
      for (final LnReaderStore existing in _stores)
        if (existing.indexUrl == fromIndexUrl)
          LnReaderStore(indexUrl: url, name: lnReaderStoreDisplayName(url))
        else
          existing,
    ];
    await _writeState();
    _notify();
    await refreshStores();
  }

  @override
  Future<void> removeStore(String indexUrl) async {
    await ensureReady();
    _storesGeneration++;
    _stores = <LnReaderStore>[
      for (final LnReaderStore existing in _stores)
        if (existing.indexUrl != indexUrl) existing,
    ];
    _available = <LnReaderRepoPlugin>[
      for (final LnReaderRepoPlugin plugin in _available)
        if (plugin.storeUrl != indexUrl) plugin,
    ];
    await _writeState();
    _notify();
  }

  /// 重新拉取所有仓库索引。单个仓库失败只记在该仓库上，不影响其它仓库。
  ///
  /// 并发调用共用在途那一轮：以前第二个调用方直接返回，「刷新完再比版本」的
  /// 调用方（更新探针、ops `repo sync`）会拿到刷新前的空目录。
  ///
  /// 刷新期间仓库集合变了（增 / 改 / 删仓库，[_storesGeneration] 前进），同一个
  /// future 里再跑一轮：等待者（如 [addStore] 末尾的 `await refreshStores()`）
  /// 拿到的一定是改动之后的目录，而不是开始那一刻的旧仓库表的结果。
  @override
  Future<void> refreshStores() => _refreshing ??= _refreshUntilStable()
      .whenComplete(() => _refreshing = null);

  Future<void>? _refreshing;

  /// 仓库集合的代际：[addStore] / [editStore] / [removeStore] 每次改动前进一格。
  int _storesGeneration = 0;

  Future<void> _refreshUntilStable() async {
    int generation;
    do {
      generation = _storesGeneration;
      await _refreshStores();
    } while (generation != _storesGeneration && !_disposed);
  }

  Future<void> _refreshStores() async {
    _loading = true;
    _notify();
    try {
      // 遍历开始那一刻的快照；结果按 indexUrl 合并回**当前**的仓库表，不整份
      // 覆盖——刷新期间增删改的仓库不能被这轮的旧结果冲掉。
      final Map<String, String?> errors = <String, String?>{};
      final Map<String, List<LnReaderRepoPlugin>> fetched =
          <String, List<LnReaderRepoPlugin>>{};
      for (final LnReaderStore store in List<LnReaderStore>.of(_stores)) {
        try {
          // 解析在候选循环里跑：镜像回一页 HTML 当场判死、换下一个。
          fetched[store.indexUrl] = await _fetch(
            store.indexUrl,
            (String body) => parseLnReaderIndex(body, storeUrl: store.indexUrl),
            storeUrl: store.indexUrl,
          );
          errors[store.indexUrl] = null;
        } on Object catch (error) {
          errors[store.indexUrl] = '$error';
        }
      }
      final Set<String> current = <String>{
        for (final LnReaderStore store in _stores) store.indexUrl,
      };
      _stores = <LnReaderStore>[
        for (final LnReaderStore store in _stores)
          if (errors.containsKey(store.indexUrl))
            store.withError(errors[store.indexUrl])
          else
            store,
      ];
      final List<LnReaderRepoPlugin> merged = <LnReaderRepoPlugin>[
        for (final String url in current)
          if (fetched[url] case final List<LnReaderRepoPlugin> plugins)
            ...plugins
          // 刷新开始后才加进来的仓库这轮没拉：保留它已有的目录条目（下一轮会
          // 拉它）。这轮拉失败的仓库不贡献条目，与以前一致。
          else if (!errors.containsKey(url))
            for (final LnReaderRepoPlugin plugin in _available)
              if (plugin.storeUrl == url) plugin,
      ];
      final Map<String, LnReaderRepoPlugin> byId =
          <String, LnReaderRepoPlugin>{};
      for (final LnReaderRepoPlugin plugin in merged) {
        // 已装插件只认它来源仓库的条目：否则任意第三方仓库发一个同 id、版本号
        // 更高的条目就会顶掉它，「全部更新」静默把官方插件换成第三方代码。
        final LnReaderInstalledPlugin? installed = installedById(plugin.id);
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

  /// 拉 [url] 并在候选循环内用 [parse] 判「内容可用」：走
  /// [fetchExtensionArtifact]（与 Mihon 仓库 / APK 同一份镜像回退与地址判据，
  /// BUG-1875）。明文同意只继承自来源仓库 [storeUrl]：https 仓库里列的 http 插件
  /// 地址直接拒掉（插件 JS 没有签名，经明文下载等于把执行权交给中间人）。
  Future<T> _fetch<T>(
    String url,
    T Function(String body) parse, {
    required String storeUrl,
  }) {
    final bool allowInsecure = isInsecureExtensionStoreUrl(storeUrl);
    return fetchExtensionArtifact<T>(
      Uri.parse(url),
      (Uri candidate) async =>
          parse(await _getText(candidate, allowInsecure: allowInsecure)),
      allowInsecure: allowInsecure,
    );
  }

  /// 重定向手动跟（最多 [_kMaxRedirects] 跳），每一跳的目标都过同一个地址判据：
  /// 自动跟随会让 https 地址 302 到 http 时悄悄走明文。
  static const int _kMaxRedirects = 5;

  Future<String> _getText(Uri url, {required bool allowInsecure}) async {
    final HttpClient client = _httpClientFactory();
    try {
      Uri target = url;
      HttpClientResponse response;
      int redirects = 0;
      while (true) {
        final HttpClientRequest request = await client.getUrl(target);
        request.followRedirects = false;
        response = await request.close().timeout(const Duration(seconds: 30));
        if (!response.isRedirect) break;
        final String? location = response.headers.value(
          HttpHeaders.locationHeader,
        );
        await response.drain<void>();
        if (location == null || location.isEmpty) {
          throw HttpException('Redirect without location', uri: target);
        }
        if (++redirects > _kMaxRedirects) {
          throw HttpException('Too many redirects', uri: target);
        }
        target = requireExtensionStoreUrl(
          target.resolve(location).toString(),
          allowInsecure: allowInsecure,
        );
      }
      final String body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 60));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}', uri: url);
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }

  // ── 安装 ────────────────────────────────────────────────────────────────

  LnReaderInstalledPlugin? installedById(String pluginId) {
    for (final LnReaderInstalledPlugin plugin in _installed) {
      if (plugin.id == pluginId) return plugin;
    }
    return null;
  }

  /// 目录里的版本比已装的新，且来自已装插件的来源仓库——别的仓库里同 id 的
  /// 条目不是它的更新（插件没有签名，来源仓库是唯一的身份绑定）。
  bool hasUpdate(LnReaderRepoPlugin plugin) {
    final LnReaderInstalledPlugin? installed = installedById(plugin.id);
    return installed != null &&
        plugin.storeUrl == installed.storeUrl &&
        compareLnReaderVersions(plugin.version, installed.version) > 0;
  }

  /// 安装或更新：下载 JS → 原子落盘 → 登记（保留已有的启停 / 排序 / 置顶）。
  @override
  Future<void> install(LnReaderRepoPlugin plugin) async {
    await ensureReady();
    _claim(plugin.id);
    try {
      final String code = await _fetch(plugin.url, (String body) {
        if (!body.contains('exports')) {
          throw FormatException('Not an LNReader plugin', plugin.url);
        }
        return body;
      }, storeUrl: plugin.storeUrl);
      await _writeAtomically(pluginFile(plugin.id), code);
      final LnReaderInstalledPlugin? existing = installedById(plugin.id);
      final int nextOrder = _installed.isEmpty
          ? 0
          : _installed
                    .map((LnReaderInstalledPlugin e) => e.sortOrder)
                    .reduce((int a, int b) => a > b ? a : b) +
                1;
      _installed = _sorted(<LnReaderInstalledPlugin>[
        for (final LnReaderInstalledPlugin other in _installed)
          if (other.id != plugin.id) other,
        existing?.copyWith(metadata: plugin) ??
            LnReaderInstalledPlugin.fromRepo(
              plugin,
              sortOrder: nextOrder,
              installedAt: _clock(),
            ),
      ]);
      await _writeState();
      await runtime.forget(plugin.id);
    } finally {
      _busy.remove(plugin.id);
      _notify();
    }
  }

  /// 卸载：删插件代码与登记。插件的 `@libs/storage`（登录态 / token）默认**保留**，
  /// 重装同一插件即接回——与 Mihon / Aniyomi 卸载默认保留源偏好同一口径（spec
  /// 2026-10-26 §5.2「卸载扩展：保留扩展数据，撤销即重装并接回」）。[clearData]
  /// 为 true 时一并删存储（清数据也有独立入口 [clearData]）。
  @override
  Future<void> uninstallExtension(
    LnReaderInstalledPlugin plugin, {
    bool clearData = false,
  }) async {
    await ensureReady();
    _claim(plugin.id);
    try {
      _installed = <LnReaderInstalledPlugin>[
        for (final LnReaderInstalledPlugin other in _installed)
          if (other.id != plugin.id) other,
      ];
      await _writeState();
      _notify();
      await runtime.forget(plugin.id);
      // 状态已落盘，插件算卸掉了：删代码文件只尽力（下次装同一插件会覆盖），
      // 删不掉也不能跳过用户要的清除数据（登录态 / token）。
      await deleteHostLeftover(
        pluginFile(plugin.id),
        context: 'LnReaderManager.pluginCode',
      );
      if (clearData) await _deleteStorage(plugin.id);
    } finally {
      _busy.remove(plugin.id);
      _notify();
    }
  }

  /// 原子地占住 [id]（同步段内查 + 占，中间没有 await）；已被占着时抛
  /// [ExtensionBusyException]。安装与卸载共用这一把，释放由调用方 finally 做。
  void _claim(String id) {
    if (!_busy.add(id)) throw ExtensionBusyException(id);
    _notify();
  }

  @override
  Future<ExtensionBulkReport> installUpdates({
    Set<String>? only,
    bool Function()? isCancelled,
  }) => installMany(
    extensionUpdateTargets(this, only),
    upgrade: true,
    isCancelled: isCancelled,
  );

  /// 逐条装 [targets]：每条之前读 [isCancelled]（正在下载的那条跑完才停）；
  /// 正被单条流程装着的、[upgrade] 下没有更新的、非 [upgrade] 下已装的都跳过；
  /// 单条失败只进 [ExtensionBulkReport.failed]，不打断同批其它插件。
  @override
  Future<ExtensionBulkReport> installMany(
    List<LnReaderRepoPlugin> targets, {
    bool upgrade = false,
    ExtensionBulkProgress<LnReaderRepoPlugin>? onProgress,
    bool Function()? isCancelled,
  }) async {
    final List<String> installed = <String>[];
    final List<String> skipped = <String>[];
    final Map<String, String> failed = <String, String>{};
    for (int i = 0; i < targets.length; i++) {
      if (isCancelled?.call() ?? false) break;
      final LnReaderRepoPlugin plugin = targets[i];
      onProgress?.call(i, targets.length, plugin);
      final bool skip =
          isExtensionBusy(plugin.id) ||
          (upgrade ? !hasUpdate(plugin) : installedById(plugin.id) != null);
      if (skip) {
        skipped.add(plugin.id);
        continue;
      }
      try {
        await install(plugin);
        installed.add(plugin.id);
      } on ExtensionBusyException {
        // 判空闲之后、真正占用之前被单条流程抢先占住了。
        skipped.add(plugin.id);
      } on Object catch (error) {
        failed[plugin.id] = '$error';
      }
    }
    return ExtensionBulkReport(
      installed: List<String>.unmodifiable(installed),
      skipped: List<String>.unmodifiable(skipped),
      failed: Map<String, String>.unmodifiable(failed),
    );
  }

  @override
  Future<void> setExtensionEnabled(
    LnReaderInstalledPlugin plugin,
    bool enabled,
  ) => _update(
    plugin.id,
    (LnReaderInstalledPlugin p) => p.copyWith(enabled: enabled),
  );

  Future<void> setPinned(LnReaderInstalledPlugin plugin, bool pinned) =>
      _update(
        plugin.id,
        (LnReaderInstalledPlugin p) => p.copyWith(pinned: pinned),
      );

  /// 源级开关「合并段内换行」（拍板台 zCkIxtnwcV）。
  Future<void> setMergeLineBreaks(LnReaderInstalledPlugin plugin, bool merge) =>
      _update(
        plugin.id,
        (LnReaderInstalledPlugin p) => p.copyWith(mergeLineBreaks: merge),
      );

  /// 拖拽重排：按 [orderedIds] 的先后重新连续编号 `sortOrder`（置顶组与普通组
  /// 仍按置顶优先排，组内即给出的顺序）；列表里没有的插件按原相对顺序排在后面。
  Future<void> reorder(List<String> orderedIds) async {
    await ensureReady();
    final Map<String, LnReaderInstalledPlugin> byId =
        <String, LnReaderInstalledPlugin>{
          for (final LnReaderInstalledPlugin plugin in _installed)
            plugin.id: plugin,
        };
    final Set<String> listed = <String>{};
    final List<LnReaderInstalledPlugin> reordered = <LnReaderInstalledPlugin>[
      for (final String id in orderedIds)
        if (byId[id] case final LnReaderInstalledPlugin plugin)
          if (listed.add(id)) plugin,
      for (final LnReaderInstalledPlugin plugin in _installed)
        if (!listed.contains(plugin.id)) plugin,
    ];
    _installed = _sorted(<LnReaderInstalledPlugin>[
      for (int i = 0; i < reordered.length; i++)
        reordered[i].copyWith(sortOrder: i),
    ]);
    await _writeState();
    _notify();
  }

  /// 清掉插件的 `@libs/storage`（登录态 / 缓存的 token 等），并让运行时重新装载。
  Future<void> clearData(LnReaderInstalledPlugin plugin) async {
    await _deleteStorage(plugin.id);
    await runtime.forget(plugin.id);
  }

  /// 删插件存储，连同坏文件留底一起——留底里是同一份登录态 / token，「清除
  /// 数据」不能把它剩在盘上。
  Future<void> _deleteStorage(String pluginId) async {
    final File file = _storageFile(pluginId);
    for (final File target in <File>[
      if (await file.exists()) file,
      ...await _corruptBackups(file),
    ]) {
      await target.delete();
    }
  }

  Future<void> _update(
    String pluginId,
    LnReaderInstalledPlugin Function(LnReaderInstalledPlugin plugin) change,
  ) async {
    await ensureReady();
    _installed = _sorted(<LnReaderInstalledPlugin>[
      for (final LnReaderInstalledPlugin plugin in _installed)
        if (plugin.id == pluginId) change(plugin) else plugin,
    ]);
    await _writeState();
    _notify();
  }

  // ── 运行时接线 ──────────────────────────────────────────────────────────

  /// 装载已安装插件，返回其元数据（筛选器 / 封面请求头等）。
  Future<LnReaderPluginInfo> load(LnReaderInstalledPlugin plugin) =>
      runtime.ensureLoaded(plugin.id, () async {
        final File file = pluginFile(plugin.id);
        if (!await file.exists()) {
          throw LnReaderPluginException('Plugin file missing: ${plugin.id}');
        }
        return (
          code: await file.readAsString(),
          // 读不出来就让这次装载失败：带着空存储起插件的话，它第一次
          // `storage.set` 就把盘上的登录态 / token 整份盖掉。
          storage: await _readJsonObject(_storageFile(plugin.id)),
        );
      });

  /// 运行时回调：插件写了 `@libs/storage`。
  Future<void> persistStorage(
    String pluginId,
    Map<String, Object?> data,
  ) async {
    await _writeAtomically(_storageFile(pluginId), jsonEncode(data));
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(runtime.dispose());
    super.dispose();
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

/// LNReader 目录条目的宿主契约视图。LNReader 没有整数 versionCode：版本号串
/// 本身就是稳定的版本令牌。
ExtensionCatalogEntry<LnReaderRepoPlugin> lnReaderCatalogEntry(
  LnReaderRepoPlugin plugin,
) => ExtensionCatalogEntry<LnReaderRepoPlugin>(
  raw: plugin,
  id: plugin.id,
  name: plugin.name,
  language: plugin.lang,
  version: plugin.version,
  versionKey: plugin.version,
  storeUrl: plugin.storeUrl,
  iconUrl: plugin.iconUrl,
  site: plugin.site,
  downloadCount: plugin.downloadCount,
  searchTerms: <String>[plugin.name, plugin.id, plugin.site],
);
