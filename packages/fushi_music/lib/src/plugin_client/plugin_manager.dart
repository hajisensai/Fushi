import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show MusicPluginLock;

import 'plugin_models.dart';
import 'plugin_result_cache.dart';
import 'plugin_runtime.dart';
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

/// 在线音源插件的使用面：列出可用插件、取某个插件的能力入口（[source]）、结果缓存与上锁判定。
///
/// 本类自己不跑插件：只列、只调经 [relay] 由「我的设备」host 代跑的那些，本机不加载也不执行
/// 任何第三方代码——没有插件宿主的构建（iOS）用的就是它。能在本机装 / 跑插件的平台用
/// `LocalMusicPluginManager`（`package:fushi_music/music_plugin_host.dart`）。
class MusicPluginManager {
  MusicPluginManager({
    required this.rootDir,
    required MusicPluginLogSink log,
    this.relay,
    this.sessionUnlocked,
  }) : _log = log {
    _relayChanges = relay?.changes.listen((_) => _changes.add(null));
  }

  /// 本机没有插件运行时时，经互联用别的设备上的插件（拍板台 wOMR4_Er7s 方案 b）。null =
  /// 只用本机装的。本机已装的同 id 插件优先于中继的。
  final MusicPluginRelay? relay;
  StreamSubscription<void>? _relayChanges;

  /// 插件体系的数据目录（结果缓存、上锁标记；本机装的插件包也在这里）。
  final Directory rootDir;
  final MusicPluginLogSink _log;

  /// 宿主侧给插件日志记一行（[MusicPluginSource] 记缓存读写失败等）。
  void hostLog(String pluginId, String level, String message) =>
      _log(pluginId, level, message);

  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// 可用插件可能变了（安装 / 卸载 / 启停 / 上锁 / 中继目录变化）：设置页与浏览入口据此刷新。
  Stream<void> get changes => _changes.stream;

  /// 触发 [changes]（子类改了插件状态后调；关闭后不再触发）。
  void notifyChanged() {
    if (!_changes.isClosed) _changes.add(null);
  }

  /// 与 Rust `manifest::valid_id` 同一判据：首尾字母或数字、不得有连续的点。
  static final RegExp _idPattern = RegExp(
    r'^(?!.*\.\.)[a-z0-9][a-z0-9._-]{0,62}[a-z0-9]$',
  );

  static bool isValidId(String id) => _idPattern.hasMatch(id);

  /// 缺少会话时一律按已上锁处理。单独的本机标记独立于启停、升级、卸载和包导出，
  /// 避免并发修改启停状态覆盖隐私设置。标记只看是否存在，不依赖解析 JSON。
  final bool Function()? sessionUnlocked;

  /// [id] 的上锁标记文件。
  File lockMarker(String id) => MusicPluginLock.marker(rootDir, id);

  bool isLocked(String id) =>
      isValidId(id) && (lockMarker(id).existsSync() || isGuest(id));

  /// 向别的设备临时借用的上锁插件（[MusicPluginRelay.isGuest]）：在哪都按上锁算，而且本机什么都
  /// 不留（结果缓存、下载、入库、历史）。
  bool isGuest(String id) => relay?.isGuest(id) ?? false;

  /// 此刻藏着（上了锁、本次会话没解锁）：不列出、不开实例。界面上已经画着的来源也
  /// 按它撤下，不另拼一份判据。
  bool isHidden(String id) {
    if (isGuest(id)) return !relay!.isGuestOpen(id);
    return isLocked(id) && sessionUnlocked?.call() != true;
  }

  /// 此刻藏着的全部插件 id（含没装 / 停用的），口径同 [isHidden]。
  Set<String> get hiddenIds => sessionUnlocked?.call() == true
      ? const <String>{}
      : MusicPluginLock.lockedIdsIn(rootDir);

  /// [isHidden] 的插件按「没装」拒绝。
  void requireVisible(String id) {
    if (isHidden(id)) throw _notInstalled(id);
  }

  static MusicPluginUnavailableException _notInstalled(String id) =>
      MusicPluginUnavailableException(
        '插件未安装',
        pluginId: id,
        reason: MusicPluginUnavailableReason.notInstalled,
      );

  /// 解锁会话变了：隐藏 / 重现上锁的插件。
  void sessionChanged() => notifyChanged();

  /// 只读能力结果的磁盘缓存（[MusicPluginSource] 读写；见 [MusicPluginResultCache]）。
  late final MusicPluginResultCache resultCache = MusicPluginResultCache(
    Directory('${rootDir.path}/.cache'),
  );

  /// 列出可用插件（按名字排序）：经 [relay] 可用的音乐 / 歌词插件。
  Future<List<InstalledMusicPlugin>> list() async {
    final Set<String> seen = <String>{};
    final List<InstalledMusicPlugin> out = <InstalledMusicPlugin>[
      for (final MusicPluginRelayedPlugin p
          in await relay?.list() ?? const <MusicPluginRelayedPlugin>[])
        if (isValidId(p.id) && p.info.manifest.isMusic && seen.add(p.id))
          InstalledMusicPlugin(
            id: p.id,
            enabled: true,
            info: p.info,
            relayedVia: p.via,
          ),
    ];
    out.removeWhere((InstalledMusicPlugin p) => isHidden(p.id));
    out.sort(compareByName);
    return out;
  }

  static int compareByName(InstalledMusicPlugin a, InstalledMusicPlugin b) =>
      (a.info?.manifest.name ?? a.id).compareTo(b.info?.manifest.name ?? b.id);

  /// 某插件此刻的可调用实例（经 [relay]）。不可用抛 [MusicPluginUnavailableException]。
  Future<MusicPluginRuntime> runtime(String id) async {
    if (!isValidId(id)) {
      throw MusicPluginException('插件 id 不合法', pluginId: id);
    }
    requireVisible(id);
    final MusicPluginRelay? r = relay;
    if (r == null) throw _notInstalled(id);
    final MusicPluginRuntime opened = await r.open(id);
    requireVisible(id);
    return opened;
  }

  /// 某插件的类型化能力入口。
  MusicPluginSource source(String id) => MusicPluginSource(this, id);

  Future<void> dispose() async {
    await _relayChanges?.cancel();
    await _changes.close();
  }
}
