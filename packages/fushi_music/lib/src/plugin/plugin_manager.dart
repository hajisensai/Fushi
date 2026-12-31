import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../plugin_client/plugin_manager.dart';
import '../plugin_client/plugin_models.dart';
import '../plugin_client/plugin_runtime.dart';
import 'plugin_ffi.dart';
import 'plugin_instance.dart';
import 'plugin_net_guard.dart';
import 'plugin_package_pack.dart';

/// 本机跑插件的 [MusicPluginManager]：安装 / 启停 / 卸载 / 按需开实例
/// （docs/specs/2026-10-28-music-plugins.md §5）。商店受限实现，不进 iOS 二进制
/// （docs/agent/ios-store-split.md）。
///
/// 目录布局（全部在 [rootDir] 下，不进 Drift——删掉整个目录就是彻底卸载）：
/// - `<id>/`：已安装的插件包（含 `files.json` / `signature.json`）；
/// - `.storage/<id>.json`：插件的 `fushi.storage`；
/// - `.state.json`：`{"enabled": {"<id>": bool}}`（缺省启用）。
class LocalMusicPluginManager extends MusicPluginManager {
  LocalMusicPluginManager({
    required super.rootDir,
    required void Function(String what) ensureWritable,
    required MusicPluginHttpClientFactory httpClientFactory,
    required super.log,
    this.budgetMs = 2000,
    MusicPluginVaultKeyProvider? vaultKey,
    MusicPluginHttpPerformer? httpPerformer,
    MusicPluginResolver? resolver,
    MusicPluginAddressBlocker? addressBlocker,
    MusicPluginMediaProbe? mediaProbe,
    super.relay,
    super.sessionUnlocked,
    this.onLockChanged,
  }) : _ensureWritable = ensureWritable,
       _vaultKey = vaultKey,
       _httpClientFactory = httpClientFactory,
       _httpPerformer = httpPerformer,
       _resolver = resolver,
       _addressBlocker = addressBlocker,
       _mediaProbe = mediaProbe;

  /// 插件目录是宿主数据目录里的受管文件：安装 / 启停 / 卸载在动手之前调它（宿主的存储
  /// 只读门；只读时抛，本类不认识那个异常类型，原样上抛）。
  final void Function(String what) _ensureWritable;
  final MusicPluginHttpClientFactory _httpClientFactory;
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

  /// 本平台是否带插件运行时。
  static bool get isSupported => MusicPluginNative.isSupported;

  /// 上锁状态变了（宿主据此让依赖隐私标记的查询重跑）。
  final void Function()? onLockChanged;

  Future<void> setLocked(String id, bool locked) async {
    if (!MusicPluginManager.isValidId(id)) throw ArgumentError.value(id);
    if (!locked && sessionUnlocked?.call() != true) {
      throw StateError('请先解锁');
    }
    _ensureWritable('music plugin privacy');
    // 只看本机的标记：借来的插件不是本机的，没有锁可改。
    if (lockMarker(id).existsSync() == locked) return;
    // 标记变更与会话检查间不得让出执行权。
    if (locked) {
      lockMarker(id).createSync(recursive: true);
    } else {
      lockMarker(id).deleteSync();
      _dropGuestMarker(id);
    }
    onLockChanged?.call();
    notifyChanged();
    if (locked) await _dropInstance(id);
  }

  /// 主人允许「我的设备」凭媒体口令临时借用上锁的 [id]（拍板台 tDyEtCXue1）。与上锁标记一样是
  /// 单独的本机文件：不进设置同步，免得把上锁插件的名字带出去。取消上锁 / 卸载即作废。
  File _guestMarker(String id) => File('${rootDir.path}/.guest-$id');

  void _dropGuestMarker(String id) {
    final File f = _guestMarker(id);
    if (f.existsSync()) f.deleteSync();
  }

  bool isGuestAllowed(String id) =>
      MusicPluginManager.isValidId(id) &&
      lockMarker(id).existsSync() &&
      _guestMarker(id).existsSync();

  Future<void> setGuestAllowed(String id, bool allowed) async {
    if (!MusicPluginManager.isValidId(id)) throw ArgumentError.value(id);
    requireVisible(id);
    if (!lockMarker(id).existsSync()) throw StateError('插件没有上锁');
    _ensureWritable('music plugin privacy');
    if (allowed) {
      _guestMarker(id).createSync();
    } else {
      _dropGuestMarker(id);
    }
    notifyChanged();
  }

  /// 允许借用的上锁插件（不看本机这会儿有没有解锁：借用由对方输的口令授权）。
  Future<List<InstalledMusicPlugin>> listGuestAllowed() =>
      _scan((String id) => isGuestAllowed(id));

  @override
  void sessionChanged() {
    for (final String id in _instances.keys.toList()) {
      if (isHidden(id)) unawaited(_dropInstance(id));
    }
    super.sessionChanged();
  }

  File get _stateFile => File('${rootDir.path}/.state.json');

  File storageFileFor(String id) => File('${rootDir.path}/.storage/$id.json');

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
  @override
  Future<List<InstalledMusicPlugin>> list() async {
    final List<InstalledMusicPlugin> out = List<InstalledMusicPlugin>.of(
      await listInstalled(),
    );
    if (relay != null) {
      final Set<String> mine = <String>{
        for (final InstalledMusicPlugin p in out) p.id,
      };
      for (final InstalledMusicPlugin p in await super.list()) {
        if (mine.add(p.id)) out.add(p);
      }
      out.sort(MusicPluginManager.compareByName);
    }
    out.removeWhere((InstalledMusicPlugin p) => isHidden(p.id));
    return out;
  }

  /// 只列本机已安装的插件（管理页、来源共享打包用；不含中继的）。
  Future<List<InstalledMusicPlugin>> listInstalled() =>
      _scan((String id) => !isHidden(id));

  Future<List<InstalledMusicPlugin>> _scan(
    bool Function(String id) show,
  ) async {
    if (!rootDir.existsSync()) return const <InstalledMusicPlugin>[];
    // 与 [instance] 同一份内存真相源：写盘进行中也不会读到旧状态。
    final Map<String, bool> enabled = await _enabledState();
    final List<InstalledMusicPlugin> out = <InstalledMusicPlugin>[];
    for (final FileSystemEntity e in rootDir.listSync()) {
      if (e is! Directory) continue;
      final String id = e.uri.pathSegments
          .where((String s) => s.isNotEmpty)
          .last;
      if (!MusicPluginManager.isValidId(id) || !show(id)) continue;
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
    out.removeWhere((InstalledMusicPlugin p) => !show(p.id));
    out.sort(MusicPluginManager.compareByName);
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
    if (!MusicPluginManager.isValidId(id)) return false;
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
    requireVisible(id);
    final bool reset = await signerChanged(pending);
    requireVisible(id);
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
        hostLog(id, 'warn', '签名者与已安装版本不同：按新插件处理，已清除旧凭据与存储');
        await _clearData(id);
      }
      notifyChanged();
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
    requireVisible(id);
    state[id] = enabled;
    await _writeEnabled(state);
    if (!enabled) await _dropInstance(id);
    notifyChanged();
  }

  /// 已装插件 [id] 打回安装包（互联「来源共享」用）。只含包目录：插件存储与加密凭据在
  /// 包目录之外，不随包出去。没装返回 null。
  Future<Uint8List?> exportPackage(String id) async {
    if (!MusicPluginManager.isValidId(id) || isLocked(id)) return null;
    final Uint8List? zip = await packInstalledPluginDirectory(
      Directory('${rootDir.path}/$id'),
    );
    return isLocked(id) ? null : zip;
  }

  /// 卸载：删包、插件存储与加密凭据。
  Future<void> uninstall(String id) => _mutate(() => _uninstall(id));

  Future<void> _uninstall(String id) async {
    if (!MusicPluginManager.isValidId(id)) return;
    requireVisible(id);
    _ensureWritable('music plugin uninstall $id');
    _uninstalling.add(id);
    try {
      await _dropInstance(id);
      final Directory dir = Directory('${rootDir.path}/$id');
      if (dir.existsSync()) await dir.delete(recursive: true);
      _dropGuestMarker(id);
      await _clearData(id);
      final Map<String, bool> state = await _enabledState()
        ..remove(id);
      await _writeEnabled(state);
    } finally {
      _uninstalling.remove(id);
    }
    notifyChanged();
  }

  /// 取（必要时打开）某插件的实例。已作废的实例自动重建。没装 / 已停用 / 正在卸载抛
  /// [MusicPluginUnavailableException]（不碰插件代码）。
  Future<MusicPluginInstance> instance(String id) =>
      _instance(id, requireVisible);

  /// 借用的那一面：只开主人允许借用的，与本机共用同一个实例。
  Future<MusicPluginInstance> guestInstance(String id) =>
      _instance(id, (String id) {
        if (isGuestAllowed(id)) return;
        throw MusicPluginUnavailableException(
          '插件未安装',
          pluginId: id,
          reason: MusicPluginUnavailableReason.notInstalled,
        );
      });

  Future<MusicPluginInstance> _instance(
    String id,
    void Function(String id) admit,
  ) async {
    if (!MusicPluginManager.isValidId(id)) {
      throw MusicPluginException('插件 id 不合法', pluginId: id);
    }
    final Map<String, bool> enabled = await _enabledState();
    while (true) {
      _requireUsable(id, enabled, admit);
      final Future<MusicPluginInstance>? existing = _instances[id];
      if (existing == null) break;
      try {
        final MusicPluginInstance inst = await existing;
        // 等待期间可能被停用 / 卸载（那时实例已被 _dropInstance 关掉，这里不会是活的）。
        if (inst.isAlive) {
          _requireUsable(id, enabled, admit);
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
    _requireUsable(id, enabled, admit);
    final Future<MusicPluginInstance> opening = _openMusic(id);
    _instances[id] = opening;
    final MusicPluginInstance opened = await opening;
    admit(id);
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
        if (!isLocked(id)) hostLog(plugin, level, message);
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

  void _requireUsable(
    String id,
    Map<String, bool> enabled,
    void Function(String id) admit,
  ) {
    admit(id);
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
  @override
  Future<MusicPluginRuntime> runtime(String id) async {
    requireVisible(id);
    if (relay != null &&
        MusicPluginManager.isValidId(id) &&
        !_uninstalling.contains(id) &&
        !Directory('${rootDir.path}/$id').existsSync()) {
      return super.runtime(id);
    }
    return instance(id);
  }

  Future<void> _dropInstance(String id) async {
    final Future<MusicPluginInstance>? f = _instances.remove(id);
    if (f == null) return;
    try {
      await (await f).close();
    } on MusicPluginException {
      // 打开就失败的实例没有东西要关。
    }
  }

  @override
  Future<void> dispose() async {
    for (final String id in _instances.keys.toList()) {
      await _dropInstance(id);
    }
    await super.dispose();
  }
}
