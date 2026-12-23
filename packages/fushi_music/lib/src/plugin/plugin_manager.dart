import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show MusicPluginLock;

import 'plugin_ffi.dart';
import 'plugin_instance.dart';
import 'plugin_models.dart';
import 'plugin_result_cache.dart';
import 'plugin_net_guard.dart';
import 'plugin_runtime.dart';
import 'plugin_package_pack.dart';
import 'plugin_source.dart';

/// 一个已安装插件：校验摘要 + 启用状态；[error] 非空表示已装文件校验失败（被改过 / 不完整）。
class InstalledMusicPlugin {
  const InstalledMusicPlugin({
    required this.id,
    required this.enabled,
    this.info,
    this.error,
    this.relayedVia,
  });

  final String id;
  final bool enabled;
  final MusicPluginPackageInfo? info;
  final String? error;

  /// 经互联中继用的插件（本机没装，由这台设备代跑）：值是那台设备的展示名。本机已装的为 null。
  /// 中继插件不能在本机启停 / 卸载 / 打包，管理页只列本机已装的。
  final String? relayedVia;

  bool get isRelayed => relayedVia != null;

  bool get usable => enabled && info != null;

  /// 可作为音乐来源（搜索 / 首页 / 曲库入口）：可用且声明了歌词来源以外的能力。
  /// 纯歌词插件为 false。
  bool get isMusicSource => usable && info!.manifest.providesMusicSource;

  /// 可作为歌词来源（可用且声明了 `lyricsSearch` + `lyricsFetch`）。
  bool get isLyricsSource => usable && info!.manifest.providesLyricsSource;
}

/// 插件目录管理：安装 / 启停 / 卸载 / 按需开实例（docs/specs/2026-10-28-music-plugins.md §5）。
///
/// 目录布局（全部在 [rootDir] 下，不进 Drift——删掉整个目录就是彻底卸载）：
/// - `<id>/`：已安装的插件包（含 `files.json` / `signature.json`）；
/// - `.storage/<id>.json`：插件的 `fushi.storage`；
/// - `.state.json`：`{"enabled": {"<id>": bool}}`（缺省启用）。
class MusicPluginManager {
  MusicPluginManager({
    required this.rootDir,
    required void Function(String what) ensureWritable,
    required MusicPluginHttpClientFactory httpClientFactory,
    required MusicPluginLogSink log,
    this.budgetMs = 2000,
    MusicPluginVaultKeyProvider? vaultKey,
    MusicPluginHttpPerformer? httpPerformer,
    MusicPluginResolver? resolver,
    MusicPluginAddressBlocker? addressBlocker,
    MusicPluginMediaProbe? mediaProbe,
    this.relay,
    this.sessionUnlocked,
    this.onLockChanged,
  }) : _ensureWritable = ensureWritable,
       _vaultKey = vaultKey,
       _httpClientFactory = httpClientFactory,
       _httpPerformer = httpPerformer,
       _resolver = resolver,
       _addressBlocker = addressBlocker,
       _mediaProbe = mediaProbe,
       _log = log {
    _relayChanges = relay?.changes.listen((_) => _changes.add(null));
  }

  /// 本机没有插件运行时时，经互联用别的设备上的插件（拍板台 wOMR4_Er7s 方案 b）。null =
  /// 只用本机装的。本机已装的同 id 插件优先于中继的。
  final MusicPluginRelay? relay;
  StreamSubscription<void>? _relayChanges;

  final Directory rootDir;

  /// 插件目录是宿主数据目录里的受管文件：安装 / 启停 / 卸载在动手之前调它（宿主的存储
  /// 只读门；只读时抛，本类不认识那个异常类型，原样上抛）。
  final void Function(String what) _ensureWritable;
  final MusicPluginHttpClientFactory _httpClientFactory;
  final MusicPluginLogSink _log;

  /// 宿主侧给插件日志记一行（[MusicPluginSource] 记缓存读写失败等）。
  void hostLog(String pluginId, String level, String message) =>
      _log(pluginId, level, message);
  final MusicPluginHttpPerformer? _httpPerformer;

  /// 凭据保险库数据密钥来源（见 [MusicPluginVaultKeyProvider]）。
  final MusicPluginVaultKeyProvider? _vaultKey;

  /// 出站解析 / 私网判据 / 媒体探测的注入点（测试用；缺省走系统 DNS 与真实探测）。
  final MusicPluginResolver? _resolver;
  final MusicPluginAddressBlocker? _addressBlocker;
  final MusicPluginMediaProbe? _mediaProbe;
  final int budgetMs;

  final Map<String, Future<MusicPluginInstance>> _instances =
      <String, Future<MusicPluginInstance>>{};
  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// 安装 / 卸载 / 启停后触发（设置页与浏览入口据此刷新）。
  Stream<void> get changes => _changes.stream;

  /// 本平台是否带插件运行时。
  static bool get isSupported => MusicPluginNative.isSupported;

  /// 与 Rust `manifest::valid_id` 同一判据：首尾字母或数字、不得有连续的点。
  static final RegExp _idPattern = RegExp(
    r'^(?!.*\.\.)[a-z0-9][a-z0-9._-]{0,62}[a-z0-9]$',
  );

  /// 缺少会话时一律按已上锁处理。单独的本机标记独立于启停、升级、卸载和包导出，
  /// 避免并发修改启停状态覆盖隐私设置。标记只看是否存在，不依赖解析 JSON。
  final bool Function()? sessionUnlocked;
  final void Function()? onLockChanged;

  File _marker(String id) => MusicPluginLock.marker(rootDir, id);

  bool isLocked(String id) =>
      _idPattern.hasMatch(id) && _marker(id).existsSync();

  /// 此刻藏着（上了锁、本次会话没解锁）：不列出、不开实例。界面上已经画着的来源也
  /// 按它撤下，不另拼一份判据。
  bool isHidden(String id) => isLocked(id) && sessionUnlocked?.call() != true;

  /// 此刻藏着的全部插件 id（含没装 / 停用的），口径同 [isHidden]。
  Set<String> get hiddenIds => sessionUnlocked?.call() == true
      ? const <String>{}
      : MusicPluginLock.lockedIdsIn(rootDir);

  void _requireVisible(String id) {
    if (isHidden(id)) {
      throw MusicPluginUnavailableException(
        '插件未安装',
        pluginId: id,
        reason: MusicPluginUnavailableReason.notInstalled,
      );
    }
  }

  Future<void> setLocked(String id, bool locked) async {
    if (!_idPattern.hasMatch(id)) throw ArgumentError.value(id);
    if (!locked && sessionUnlocked?.call() != true) {
      throw StateError('请先解锁');
    }
    _ensureWritable('music plugin privacy');
    if (isLocked(id) == locked) return;
    // 标记变更与会话检查间不得让出执行权。
    if (locked) {
      _marker(id).createSync(recursive: true);
    } else {
      _marker(id).deleteSync();
    }
    onLockChanged?.call();
    _changes.add(null);
    if (locked) await _dropInstance(id);
  }

  void sessionChanged() {
    if (_changes.isClosed) return;
    for (final String id in _instances.keys.toList()) {
      if (isHidden(id)) unawaited(_dropInstance(id));
    }
    _changes.add(null);
  }

  File get _stateFile => File('${rootDir.path}/.state.json');

  File storageFileFor(String id) => File('${rootDir.path}/.storage/$id.json');

  /// 只读能力结果的磁盘缓存（[MusicPluginSource] 读写；见 [MusicPluginResultCache]）。
  late final MusicPluginResultCache resultCache = MusicPluginResultCache(
    Directory('${rootDir.path}/.cache'),
  );

  /// 启停状态的内存副本（首次读盘后常驻；[setEnabled] / [uninstall] 先改它再写盘，
  /// [instance] 据此同步判可用，不会在读盘的空档里放过刚停用的插件）。
  ///
  /// 存的是「读盘的 Future」而不是读完的 Map：首读是单飞的，所有并发的首读调用方
  /// 拿到同一个 Map 对象。以前是 `_cache ??= await _readEnabled()`，`??=` 在 await
  /// 之前判空，并发首读各读一份、各拿自己的 Map，后完成的覆盖缓存，先完成那份上的
  /// 停用就丢了（BUG-4240）。
  Future<Map<String, bool>>? _enabledLoad;

  /// 正在卸载的插件：卸载期间（删目录前后）不再开实例。
  final Set<String> _uninstalling = <String>{};
  int _stateWrites = 0;

  // 不同插件共用同一份 .state.json。安装、卸载、UI 启停与条件恢复都走这条
  // 写队列，否则即使比较了内存状态，后一次磁盘 rename 仍可把较旧状态写回。
  Future<void> _mutation = Future<void>.value();

  Future<T> _mutate<T>(Future<T> Function() action) {
    final Future<void> previous = _mutation;
    final Completer<void> done = Completer<void>();
    _mutation = done.future;
    return previous.then((_) => action()).whenComplete(done.complete);
  }

  Future<Map<String, bool>> _enabledState() =>
      _enabledLoad ??= _readEnabled().catchError((Object e, StackTrace st) {
        // 读盘意外失败（IO / 格式错误已在 _readEnabled 里按空状态处理，这里只剩
        // 结构不符之类）：不把失败缓存成永久状态，错误照常抛给调用方，下次重读。
        _enabledLoad = null;
        Error.throwWithStackTrace(e, st);
      });

  Future<Map<String, bool>> _readEnabled() async {
    try {
      final Map<Object?, Object?> j =
          jsonDecode(await _stateFile.readAsString()) as Map<Object?, Object?>;
      final Map<Object?, Object?> e =
          (j['enabled'] as Map<Object?, Object?>?) ??
          const <Object?, Object?>{};
      return <String, bool>{
        for (final MapEntry<Object?, Object?> x in e.entries)
          if (x.value is bool) '${x.key}': x.value! as bool,
      };
    } on FileSystemException {
      return <String, bool>{};
    } on FormatException {
      return <String, bool>{};
    }
  }

  Future<void> _writeEnabled(Map<String, bool> enabled) async {
    await rootDir.create(recursive: true);
    final File tmp = File('${_stateFile.path}.$pid.${++_stateWrites}.tmp');
    await tmp.writeAsString(jsonEncode(<String, Object?>{'enabled': enabled}));
    await tmp.rename(_stateFile.path);
  }

  /// 列出可用插件：本机已装的（逐个重新哈希校验），再加上经 [relay] 可用、本机没装的。
  Future<List<InstalledMusicPlugin>> list() async {
    final List<InstalledMusicPlugin> local = await listInstalled();
    final MusicPluginRelay? r = relay;
    if (r == null) {
      return local.where((InstalledMusicPlugin p) => !isHidden(p.id)).toList();
    }
    final Set<String> mine = <String>{
      for (final InstalledMusicPlugin p in local) p.id,
    };
    final List<InstalledMusicPlugin> out = <InstalledMusicPlugin>[
      ...local,
      for (final MusicPluginRelayedPlugin p in await r.list())
        if (_idPattern.hasMatch(p.id) &&
            p.info.manifest.isMusic &&
            mine.add(p.id))
          InstalledMusicPlugin(
            id: p.id,
            enabled: true,
            info: p.info,
            relayedVia: p.via,
          ),
    ];
    out.removeWhere((InstalledMusicPlugin p) => isHidden(p.id));
    out.sort(_byName);
    return out;
  }

  static int _byName(InstalledMusicPlugin a, InstalledMusicPlugin b) =>
      (a.info?.manifest.name ?? a.id).compareTo(b.info?.manifest.name ?? b.id);

  /// 只列本机已安装的插件（管理页、来源共享打包用；不含中继的）。
  Future<List<InstalledMusicPlugin>> listInstalled() async {
    if (!rootDir.existsSync()) return const <InstalledMusicPlugin>[];
    // 与 [instance] 同一份内存真相源：写盘进行中也不会读到旧状态。
    final Map<String, bool> enabled = await _enabledState();
    final List<InstalledMusicPlugin> out = <InstalledMusicPlugin>[];
    for (final FileSystemEntity e in rootDir.listSync()) {
      if (e is! Directory) continue;
      final String id = e.uri.pathSegments
          .where((String s) => s.isNotEmpty)
          .last;
      if (!_idPattern.hasMatch(id) || isHidden(id)) continue;
      final Map<String, Object?> r = await MusicPluginNativeAsync.verify(
        e.path,
      );
      final Object? error = r['error'];
      final MusicPluginPackageInfo? info = error == null
          ? MusicPluginPackageInfo.fromJson(r)
          : null;
      // 别的插件体系（追踪插件）的包不属于音乐宿主：不列出，也就不会被打开。
      if (info != null && !info.manifest.isMusic) continue;
      out.add(
        InstalledMusicPlugin(
          id: id,
          enabled: enabled[id] ?? true,
          info: info,
          error: error is String ? error : null,
        ),
      );
    }
    out.removeWhere((InstalledMusicPlugin p) => isHidden(p.id));
    out.sort(_byName);
    return out;
  }

  /// 校验一个待安装包（不写盘），供确认弹窗展示。坏包、不是音乐插件的包抛
  /// [MusicPluginException]。
  Future<MusicPluginPackageInfo> inspect(Uint8List zip) async {
    final Map<String, Object?> r = await MusicPluginNativeAsync.inspect(zip);
    if (r['error'] case final String e) throw MusicPluginException(e);
    return _requireMusic(MusicPluginPackageInfo.fromJson(r));
  }

  /// 音乐宿主只装 / 开音乐插件：别的种类（追踪插件）在这里拒掉。
  static MusicPluginPackageInfo _requireMusic(MusicPluginPackageInfo info) {
    if (info.manifest.isMusic) return info;
    throw MusicPluginException(
      '这不是音乐插件（kind: ${info.manifest.kind}），不能装进音乐插件',
      pluginId: info.manifest.id,
    );
  }

  /// 待装包 [info] 与已装的同 id 插件是否换了签名者（含「有签名 ↔ 无签名」、已装包校验失败）。
  /// 没装过同 id 插件时为 false。换了签名者的包按新插件处理：[install] 会清掉旧插件的
  /// 登录凭据与存储，不让别人用同一个 id 继承用户的登录态。
  Future<bool> signerChanged(MusicPluginPackageInfo info) async {
    final String id = info.manifest.id;
    if (!_idPattern.hasMatch(id)) return false;
    final Directory dir = Directory('${rootDir.path}/$id');
    if (!dir.existsSync()) return false;
    final Map<String, Object?> r = await MusicPluginNativeAsync.verify(
      dir.path,
    );
    if (r['error'] != null) return true;
    return MusicPluginPackageInfo.fromJson(r).signer != info.signer;
  }

  /// 安装用户确认过的包（[digest] 来自 [inspect]）。同 id 覆盖升级，旧实例关闭；签名者变了
  /// （[signerChanged]）时清掉旧插件的凭据与存储，按新插件处理。
  Future<MusicPluginPackageInfo> install(Uint8List zip, String digest) =>
      _mutate(() => _install(zip, digest));

  Future<MusicPluginPackageInfo> _install(Uint8List zip, String digest) async {
    _ensureWritable('music plugin install');
    final MusicPluginPackageInfo pending = await inspect(zip);
    final String id = pending.manifest.id;
    _requireVisible(id);
    final bool reset = await signerChanged(pending);
    _requireVisible(id);
    if (reset) _uninstalling.add(id);
    try {
      if (reset) await _dropInstance(id);
      final Map<String, Object?> r = await MusicPluginNativeAsync.install(
        zip,
        rootDir.path,
        digest,
      );
      if (r['error'] case final String e) throw MusicPluginException(e);
      final MusicPluginPackageInfo info = MusicPluginPackageInfo.fromJson(r);
      await _dropInstance(info.manifest.id);
      // 新版本插件的返回内容可能不同：旧结果作废。
      await resultCache.clear(info.manifest.id);
      if (reset) {
        _log(id, 'warn', '签名者与已安装版本不同：按新插件处理，已清除旧凭据与存储');
        await _clearData(id);
      }
      _changes.add(null);
      return info;
    } finally {
      if (reset) _uninstalling.remove(id);
    }
  }

  /// 清掉插件的 `fushi.storage` 与加密凭据（卸载 / 换签名者覆盖安装）。
  Future<void> _clearData(String id) async {
    final File storage = storageFileFor(id);
    if (storage.existsSync()) await storage.delete();
    await resultCache.clear(id);
    final Map<String, Object?> r = await MusicPluginNativeAsync.vault(
      rootDir.path,
      <String, Object?>{'op': 'clear', 'plugin': id},
    );
    if (r['error'] case final String e) {
      throw MusicPluginException('清除插件凭据失败：$e', pluginId: id);
    }
  }

  Future<void> setEnabled(String id, bool enabled) =>
      _mutate(() => _setEnabled(id, enabled));

  /// 按写入当时的实际状态返回前值。恢复时还要匹配包摘要，避免操作同名新版本。
  Future<InstalledMusicPlugin?> changeInstalledEnabled(
    String id,
    bool enabled, {
    bool? expected,
    String? expectedDigest,
  }) => _mutate(() async {
    final InstalledMusicPlugin? plugin = (await listInstalled())
        .where((InstalledMusicPlugin p) => p.id == id)
        .firstOrNull;
    if (plugin == null ||
        (expected != null &&
            (plugin.enabled != expected ||
                plugin.info?.digest != expectedDigest))) {
      return null;
    }
    if (plugin.enabled != enabled) await _setEnabled(id, enabled);
    return plugin;
  });

  Future<void> _setEnabled(String id, bool enabled) async {
    _ensureWritable('music plugin enable $id');
    final Map<String, bool> state = await _enabledState();
    _requireVisible(id);
    state[id] = enabled;
    await _writeEnabled(state);
    if (!enabled) await _dropInstance(id);
    _changes.add(null);
  }

  /// 已装插件 [id] 打回安装包（互联「来源共享」用）。只含包目录：插件存储与加密凭据在
  /// 包目录之外，不随包出去。没装返回 null。
  Future<Uint8List?> exportPackage(String id) async {
    if (!_idPattern.hasMatch(id) || isLocked(id)) return null;
    final Uint8List? zip = await packInstalledPluginDirectory(
      Directory('${rootDir.path}/$id'),
    );
    return isLocked(id) ? null : zip;
  }

  /// 卸载：删包、插件存储与加密凭据。
  Future<void> uninstall(String id) => _mutate(() => _uninstall(id));

  Future<void> _uninstall(String id) async {
    if (!_idPattern.hasMatch(id)) return;
    _requireVisible(id);
    _ensureWritable('music plugin uninstall $id');
    _uninstalling.add(id);
    try {
      await _dropInstance(id);
      final Directory dir = Directory('${rootDir.path}/$id');
      if (dir.existsSync()) await dir.delete(recursive: true);
      await _clearData(id);
      final Map<String, bool> state = await _enabledState()
        ..remove(id);
      await _writeEnabled(state);
    } finally {
      _uninstalling.remove(id);
    }
    _changes.add(null);
  }

  /// 取（必要时打开）某插件的实例。已作废的实例自动重建。没装 / 已停用 / 正在卸载抛
  /// [MusicPluginUnavailableException]（不碰插件代码）。
  Future<MusicPluginInstance> instance(String id) async {
    if (!_idPattern.hasMatch(id)) {
      throw MusicPluginException('插件 id 不合法', pluginId: id);
    }
    final Map<String, bool> enabled = await _enabledState();
    while (true) {
      _requireUsable(id, enabled);
      final Future<MusicPluginInstance>? existing = _instances[id];
      if (existing == null) break;
      try {
        final MusicPluginInstance inst = await existing;
        // 等待期间可能被停用 / 卸载（那时实例已被 _dropInstance 关掉，这里不会是活的）。
        if (inst.isAlive) {
          _requireUsable(id, enabled);
          return inst;
        }
      } on MusicPluginException {
        // 上次打开失败：重开（用户可能刚重装）。
      }
      // 只移除自己看到的那一个：别的调用方可能已经换上了新开的实例，不能把它摘掉
      // （摘掉 = 下一个调用方再开一份，前一份永远没人关）。
      if (identical(_instances[id], existing)) {
        _instances.remove(id);
        break;
      }
    }
    // 从这里到登记新实例之间没有 await：判定与登记对其它调用方是原子的。
    _requireUsable(id, enabled);
    final Future<MusicPluginInstance> opening = _openMusic(id);
    _instances[id] = opening;
    final MusicPluginInstance opened = await opening;
    _requireVisible(id);
    return opened;
  }

  /// 打开已装插件 [id]；目录里若是别的种类（追踪插件）的包，先校验出来、不建实例就拒。
  Future<MusicPluginInstance> _openMusic(String id) async {
    final String dir = '${rootDir.path}/$id';
    final Map<String, Object?> v = await MusicPluginNativeAsync.verify(dir);
    // 与 [MusicPluginInstance.open] 打开失败时同样的异常形态（校验失败的文案也相同）。
    if (v['error'] case final String e) throw MusicPluginException(e);
    _requireMusic(MusicPluginPackageInfo.fromJson(v));
    final MusicPluginInstance inst = await MusicPluginInstance.open(
      dir: dir,
      storageFile: storageFileFor(id),
      httpClientFactory: _httpClientFactory,
      log: (String plugin, String level, String message) {
        if (!isLocked(id)) _log(plugin, level, message);
      },
      vaultRoot: rootDir.path,
      vaultKey: _vaultKey,
      budgetMs: budgetMs,
      httpPerformer: _httpPerformer,
      resolver: _resolver,
      addressBlocker: _addressBlocker,
      mediaProbe: _mediaProbe,
    );
    // 校验与打开之间目录可能被整个换掉：以打开时的摘要为准再核一次。
    if (!inst.info.manifest.isMusic) {
      await inst.close();
      _requireMusic(inst.info);
    }
    return inst;
  }

  void _requireUsable(String id, Map<String, bool> enabled) {
    _requireVisible(id);
    if (_uninstalling.contains(id) ||
        !Directory('${rootDir.path}/$id').existsSync()) {
      throw MusicPluginUnavailableException(
        '插件未安装',
        pluginId: id,
        reason: MusicPluginUnavailableReason.notInstalled,
      );
    }
    if (enabled[id] == false) {
      throw MusicPluginUnavailableException(
        '插件已停用',
        pluginId: id,
        reason: MusicPluginUnavailableReason.disabled,
      );
    }
  }

  /// 某插件此刻的可调用实例：本机装了就开本机的（[instance]），否则经 [relay]。
  Future<MusicPluginRuntime> runtime(String id) async {
    _requireVisible(id);
    final MusicPluginRelay? r = relay;
    if (r != null &&
        _idPattern.hasMatch(id) &&
        !_uninstalling.contains(id) &&
        !Directory('${rootDir.path}/$id').existsSync()) {
      final MusicPluginRuntime opened = await r.open(id);
      _requireVisible(id);
      return opened;
    }
    return instance(id);
  }

  /// 某插件的类型化能力入口。
  MusicPluginSource source(String id) => MusicPluginSource(this, id);

  Future<void> _dropInstance(String id) async {
    final Future<MusicPluginInstance>? f = _instances.remove(id);
    if (f == null) return;
    try {
      await (await f).close();
    } on MusicPluginException {
      // 打开就失败的实例没有东西要关。
    }
  }

  Future<void> dispose() async {
    await _relayChanges?.cancel();
    for (final String id in _instances.keys.toList()) {
      await _dropInstance(id);
    }
    await _changes.close();
  }
}
