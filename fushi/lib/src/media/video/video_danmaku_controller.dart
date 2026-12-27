import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/video/dandanplay_client.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_danmaku_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';

/// 弹幕控制器依赖的持久化读写契约（全局偏好 + 逐集弹弹play 匹配记忆）。
///
/// 生产通过 [VideoDanmakuSettingsAdapter.fromStores] 接 [PreferencesRepository] 与
/// [VideoPlaybackSettingsStore]；单测可直接注入内存桩，不依赖数据库或页面树。
class VideoDanmakuSettingsAdapter {
  const VideoDanmakuSettingsAdapter({
    required this.readEnabled,
    required this.writeEnabled,
    required this.readOnlineEnabled,
    required this.writeOnlineEnabled,
    required this.readMaxActive,
    required this.writeMaxActive,
    required this.readStyle,
    required this.writeStyle,
    required this.readBlockRulesText,
    required this.writeBlockRulesText,
    required this.readEpisodeId,
    required this.writeEpisodeId,
  });

  factory VideoDanmakuSettingsAdapter.fromStores({
    required PreferencesRepository prefs,
    required VideoPlaybackSettingsStore playbackSettings,
  }) => VideoDanmakuSettingsAdapter(
    readEnabled: () => prefs.videoDanmakuEnabled,
    writeEnabled: prefs.setVideoDanmakuEnabled,
    readOnlineEnabled: () => prefs.videoDanmakuOnlineEnabled,
    writeOnlineEnabled: prefs.setVideoDanmakuOnlineEnabled,
    readMaxActive: () => prefs.videoDanmakuMaxActive,
    writeMaxActive: prefs.setVideoDanmakuMaxActive,
    readStyle: () => prefs.videoDanmakuStyle,
    writeStyle: prefs.setVideoDanmakuStyle,
    readBlockRulesText: () => prefs.videoDanmakuBlockRulesText,
    writeBlockRulesText: prefs.setVideoDanmakuBlockRulesText,
    readEpisodeId: playbackSettings.danmakuEpisodeId,
    writeEpisodeId: playbackSettings.setDanmakuEpisodeId,
  );

  final bool Function() readEnabled;
  final Future<void> Function(bool value) writeEnabled;
  final bool Function() readOnlineEnabled;
  final Future<void> Function(bool value) writeOnlineEnabled;
  final int Function() readMaxActive;
  final Future<void> Function(int value) writeMaxActive;
  final VideoDanmakuStyle Function() readStyle;
  final Future<void> Function(VideoDanmakuStyle style) writeStyle;
  final String Function() readBlockRulesText;
  final Future<void> Function(String rulesText) writeBlockRulesText;
  final Future<int?> Function(String episodeUid) readEpisodeId;
  final Future<void> Function(String episodeUid, int episodeId) writeEpisodeId;
}

/// 手动绑定某集弹幕的结果状态，供播放页决定提示文案与是否收起侧栏。
enum VideoDanmakuBindStatus {
  /// 绑定并拉取成功（[VideoDanmakuBindResult.commentCount] 可能为 0）。
  bound,

  /// 网络错误（未持久化 episodeId，保持侧栏打开）。
  networkError,

  /// 服务端非 2xx / 匹配异常（未持久化 episodeId，保持侧栏打开）。
  serverError,

  /// 捕获到未预期异常（未持久化 episodeId，保持侧栏打开）。
  exception,

  /// 结果不上屏：控制器已释放（什么都没记），或弹幕拉到了但已换到别的集
  /// （选择已记到发起绑定的那一集，当前画面不动）。
  stale,
}

/// [VideoDanmakuController.bindEpisode] 的返回载荷。
@immutable
class VideoDanmakuBindResult {
  const VideoDanmakuBindResult({required this.status, this.commentCount = 0});

  final VideoDanmakuBindStatus status;
  final int commentCount;
}

/// 视频播放页的独立弹幕控制器（#5572 Batch 1）。
///
/// 独立持有原始弹幕全集（[items]）、屏蔽过滤后的可见弹幕（[visibleItems]）、
/// 当前样式（[style]）、屏蔽规则（[blockRules]）以及全部在途加载代次与网络客户端。
/// 各 setter 只写偏好；内存态只由 [syncPrefs] 跟随生效值，面板操作、切配置和作品层进出
/// 走同一条路。
/// 切换剧集、手动清空、手动绑定与 [dispose] 均递增内部代次并关闭在途客户端，杜绝并发
/// 竞态覆盖新集或销毁后回调泄漏。
class VideoDanmakuController extends ChangeNotifier {
  VideoDanmakuController({
    required VideoDanmakuSettingsAdapter settings,
    Future<String?> Function(String videoPath)? findSidecar,
    Future<VideoDanmakuLoadResult> Function(File file)? loadSidecar,
    Future<bool> Function(String videoPath)? hasLocalSingleFile,
    Future<DandanplayFileKey?> Function(File file)? localFileKeyOf,
    DandanplayClient Function()? clientFactory,
  }) : _settings = settings,
       _findSidecar = findSidecar ?? findDanmakuSidecar,
       _loadSidecar = loadSidecar ?? loadDanmakuSidecarFile,
       _hasLocalSingleFile = hasLocalSingleFile ?? hasLocalSingleMediaFile,
       _localFileKeyOf = localFileKeyOf ?? dandanplayFileKeyOf,
       _clientFactory = clientFactory ?? DandanplayClient.new,
       _style = settings.readStyle(),
       _blockRules = parseVideoDanmakuBlockRules(settings.readBlockRulesText());

  factory VideoDanmakuController.forVideoPage({
    required PreferencesRepository prefs,
    required VideoPlaybackSettingsStore playbackSettings,
  }) => VideoDanmakuController(
    settings: VideoDanmakuSettingsAdapter.fromStores(
      prefs: prefs,
      playbackSettings: playbackSettings,
    ),
  );

  static const String enabledPrefKey = 'video_danmaku_enabled';
  static const String _onlineEnabledPrefKey = 'video_danmaku_online_enabled';
  static const String _maxActivePrefKey = 'video_danmaku_max_active';
  static const String _stylePrefKey = 'video_danmaku_style';
  static const String _blockRulesPrefKey = 'video_danmaku_block_rules';

  /// [syncPrefs] 响应的偏好键。
  static const Set<String> prefKeys = <String>{
    enabledPrefKey,
    _onlineEnabledPrefKey,
    _maxActivePrefKey,
    _stylePrefKey,
    _blockRulesPrefKey,
  };

  final VideoDanmakuSettingsAdapter _settings;
  final Future<String?> Function(String videoPath) _findSidecar;
  final Future<VideoDanmakuLoadResult> Function(File file) _loadSidecar;
  final Future<bool> Function(String videoPath) _hasLocalSingleFile;
  final Future<DandanplayFileKey?> Function(File file) _localFileKeyOf;
  final DandanplayClient Function() _clientFactory;

  List<VideoDanmakuItem> _items = const <VideoDanmakuItem>[];
  List<VideoDanmakuItem> _visibleItems = const <VideoDanmakuItem>[];
  VideoDanmakuStyle _style;
  VideoDanmakuBlockRules _blockRules;

  int _loadGeneration = 0;
  bool _disposed = false;
  final Set<DandanplayClient> _activeClients = <DandanplayClient>{};

  /// 原始弹幕全集（未经过屏蔽规则过滤）。
  List<VideoDanmakuItem> get items => _items;

  /// 屏蔽规则过滤后、真正送进 overlay 的可见弹幕（缓存，避免每帧重算）。
  List<VideoDanmakuItem> get visibleItems => _visibleItems;

  /// 当前生效样式（拖动预览期与持久化的值可能暂时不同）。
  VideoDanmakuStyle get style => _style;

  /// 当前生效屏蔽规则。
  VideoDanmakuBlockRules get blockRules => _blockRules;

  /// 弹幕总开关。
  bool get enabled => _settings.readEnabled();

  /// 是否允许在线匹配（弹弹play）。
  bool get onlineEnabled => _settings.readOnlineEnabled();

  /// 同屏最大弹幕数。
  int get maxActive => _settings.readMaxActive();

  /// 控制器是否已释放。
  bool get isDisposed => _disposed;

  /// 当前活跃在途客户端数（供生命周期单测断言释放干净）。
  @visibleForTesting
  int get debugActiveClientCount => _activeClients.length;

  /// 把弹幕全集换成 [items]，按当前屏蔽规则重筛并通知。加载、绑定、清空都走这里。
  void applyItems(List<VideoDanmakuItem> items) {
    _items = items;
    _visibleItems = filterVideoDanmaku(items, _blockRules);
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  bool _isStillCurrent(int generation, bool Function()? isCurrent) =>
      !_disposed &&
      generation == _loadGeneration &&
      (isCurrent == null || isCurrent());

  DandanplayClient _openClient() {
    final DandanplayClient client = _clientFactory();
    _activeClients.add(client);
    return client;
  }

  void _closeClient(DandanplayClient client) {
    if (_activeClients.remove(client)) {
      client.close();
    }
  }

  void _closeAllActiveClients() {
    if (_activeClients.isEmpty) return;
    final List<DandanplayClient> snapshot = _activeClients.toList(
      growable: false,
    );
    _activeClients.clear();
    for (final DandanplayClient client in snapshot) {
      client.close();
    }
  }

  /// 为当前视频加载弹幕（先本地 sidecar，再按需回落弹弹play 在线匹配）。
  ///
  /// 每次调用递增内部代次，立即清空上一集弹幕并作废在途加载。远端流播传入
  /// `videoPath: null` 与 [remoteKeyOf]。
  Future<void> loadForVideo({
    required String? videoPath,
    required String episodeUid,
    Future<DandanplayFileKey?> Function()? remoteKeyOf,
    bool Function()? isCurrent,
  }) async {
    if (_disposed) return;
    final int generation = ++_loadGeneration;
    applyItems(const <VideoDanmakuItem>[]);
    if (!enabled) return;

    if (videoPath == null) {
      if (remoteKeyOf == null || !onlineEnabled) return;
      await _loadOnline(
        generation,
        episodeUid: episodeUid,
        keyOf: remoteKeyOf,
        isCurrent: isCurrent,
      );
      return;
    }

    final String? sidecarPath = await _findSidecar(videoPath);
    if (!_isStillCurrent(generation, isCurrent)) return;
    if (sidecarPath != null) {
      final VideoDanmakuLoadResult local = await _loadSidecar(
        File(sidecarPath),
      );
      if (!_isStillCurrent(generation, isCurrent)) return;
      if (local.tooLarge) {
        debugPrint(
          '[VideoDanmaku] local sidecar too large: ${local.sourcePath}',
        );
      } else if (local.items.isNotEmpty) {
        applyItems(local.items);
        debugPrint(
          '[VideoDanmaku] loaded ${local.items.length} local comments '
          'from ${local.sourcePath}',
        );
        return;
      } else if (local.error != null) {
        debugPrint('[VideoDanmaku] local sidecar parse failed: ${local.error}');
      }
    }

    if (!onlineEnabled) return;
    // 弹幕指纹读的是媒体文件头 16 MiB：原盘成员 / 网络流没有这样一个单文件。
    // async：视频可能在网络盘上，同步 stat 会冻结 UI isolate（BUG-3756）。
    if (!await _hasLocalSingleFile(videoPath)) return;
    if (!_isStillCurrent(generation, isCurrent)) return;
    final File file = File(videoPath);
    await _loadOnline(
      generation,
      episodeUid: episodeUid,
      keyOf: () => _localFileKeyOf(file),
      isCurrent: isCurrent,
    );
  }

  /// 弹弹play 在线弹幕：先试记住的那一集，没有 / 记错了再按文件指纹 [keyOf] 匹配。
  Future<void> _loadOnline(
    int generation, {
    required String episodeUid,
    required Future<DandanplayFileKey?> Function() keyOf,
    bool Function()? isCurrent,
  }) async {
    final DandanplayClient client = _openClient();
    Future<DandanplayFetchResult> matchByKey() async {
      final DandanplayFileKey? key = await keyOf();
      if (key == null) {
        return const DandanplayFetchResult(
          status: DandanplayFetchStatus.noMatch,
        );
      }
      return client.fetchBestDanmakuForKey(key);
    }

    try {
      DandanplayFetchResult result;
      final int? savedEpisodeId = await _settings.readEpisodeId(episodeUid);
      if (!_isStillCurrent(generation, isCurrent)) return;
      if (savedEpisodeId != null) {
        final DandanplayFetchResult cached = await client.fetchCommentsForMatch(
          DandanplayMatch(episodeId: savedEpisodeId),
        );
        if (!_isStillCurrent(generation, isCurrent)) return;
        // 只有「记住的这一集有效、但确实 0 条弹幕」才退回整文件匹配（多半是记错了集）；
        // 网络/服务器失败退回去走的是同一条链路，只会白算一次 16MiB 文件 hash 再失败一遍
        // （BUG-1057）。
        result =
            cached.status == DandanplayFetchStatus.hit && cached.items.isEmpty
            ? await matchByKey()
            : cached;
      } else {
        result = await matchByKey();
      }
      if (!_isStillCurrent(generation, isCurrent)) return;
      if (result.status == DandanplayFetchStatus.hit &&
          result.items.isNotEmpty) {
        final int? episodeId = result.match?.episodeId;
        if (episodeId != null) {
          await _settings.writeEpisodeId(episodeUid, episodeId);
        }
        if (!_isStillCurrent(generation, isCurrent)) return;
        applyItems(result.items);
        debugPrint(
          '[VideoDanmaku] loaded ${result.items.length} Dandanplay comments '
          'episode=${episodeId ?? savedEpisodeId}',
        );
      } else {
        debugPrint(
          '[VideoDanmaku] online fallback: ${result.status} '
          'matches=${result.matches.length}',
        );
      }
    } on Exception catch (e) {
      debugPrint('[VideoDanmaku] online load failed: $e');
    } finally {
      _closeClient(client);
    }
  }

  /// 清空当前弹幕并作废一切在途自动加载。
  void clear() {
    _loadGeneration++;
    applyItems(const <VideoDanmakuItem>[]);
  }

  /// 生效偏好变了（[keys]）：重读对应的内存态并通知。两个开关同一批变化只算一次。
  ///
  /// 返回 true 表示要按当前视频重新加载：开关关着时弹幕没有取过，变成开不能只重建叠层；
  /// 「当前视频是哪个」只有播放页知道，由调用方接着调 [loadForVideo]。
  bool syncPrefs(Set<String> keys) {
    if (_disposed || !keys.any(prefKeys.contains)) return false;
    if (keys.contains(_stylePrefKey)) _style = _settings.readStyle();
    if (keys.contains(_blockRulesPrefKey)) {
      _blockRules = parseVideoDanmakuBlockRules(_settings.readBlockRulesText());
      _visibleItems = filterVideoDanmaku(_items, _blockRules);
    }
    final bool toggled = keys.contains(enabledPrefKey);
    if (toggled && !enabled) {
      clear();
      return false;
    }
    _notify();
    return enabled && (toggled || keys.contains(_onlineEnabledPrefKey));
  }

  /// 写弹幕总开关。
  Future<void> setEnabled(bool value) => _settings.writeEnabled(value);

  /// 写在线弹幕匹配开关。
  Future<void> setOnlineEnabled(bool value) =>
      _settings.writeOnlineEnabled(value);

  /// 写同屏最大弹幕数。
  Future<void> setMaxActive(int value) => _settings.writeMaxActive(value);

  /// 写屏蔽规则原文。
  Future<void> setBlockRules(String rulesText) =>
      _settings.writeBlockRulesText(rulesText);

  /// 拖动中即时预览样式（不落盘），仅更新内存态通知 overlay。
  void previewStyle(VideoDanmakuStyle style) {
    if (_disposed) return;
    _style = style.normalized();
    _notify();
  }

  /// 提交并持久化弹幕样式（拖动结束时）。
  Future<void> commitStyle(VideoDanmakuStyle style) async {
    await _settings.writeStyle(style.normalized());
    if (_disposed) return;
    // 预览后又提交原值时偏好没有变化，[syncPrefs] 不会来，仍要退出预览。以生效值为准，
    // 不把等待落盘期间已经换过的配置覆盖回去。
    final VideoDanmakuStyle effective = _settings.readStyle();
    if (_style == effective) return;
    _style = effective;
    _notify();
  }

  /// 手动搜索候选集（弹弹play `searchEpisodes`），独立客户端用完即关。
  Future<DandanplaySearchResult> searchEpisodes(String keyword) async {
    final DandanplayClient client = _openClient();
    try {
      return await client.searchEpisodes(keyword);
    } finally {
      _closeClient(client);
    }
  }

  /// 用户手动选定某集 → 拉该集弹幕、校验状态、持久化 episodeId 并覆盖当前弹幕。
  ///
  /// 「记住选择」与「画到当前画面」是两件事：[episodeUid] 是发起绑定时那一集的键，拉到
  /// 弹幕就按它落库，与之后有没有换集无关；[isCurrent]（那一集是不是仍在播）只决定要不要
  /// 动当前画面和总开关。拉取失败恒照实回传——用户的选择没有记住，要让他知道。
  Future<VideoDanmakuBindResult> bindEpisode(
    DandanplaySearchEpisode episode, {
    required String episodeUid,
    bool Function()? isCurrent,
  }) async {
    const VideoDanmakuBindResult stale = VideoDanmakuBindResult(
      status: VideoDanmakuBindStatus.stale,
    );
    bool onScreen() => !_disposed && (isCurrent == null || isCurrent());
    if (_disposed) return stale;
    final DandanplayClient client = _openClient();
    try {
      final DandanplayFetchResult result = await client.fetchCommentsForMatch(
        DandanplayMatch(episodeId: episode.episodeId),
      );
      if (_disposed) return stale;
      if (result.status != DandanplayFetchStatus.hit) {
        // BUG-1057：拉弹幕失败时不得持久化 episodeId，并按失败类型回传供页面提示。
        debugPrint(
          '[VideoDanmaku] manual bind failed: episode=${episode.episodeId} '
          'status=${result.status} error=${result.error}',
        );
        return VideoDanmakuBindResult(
          status: result.status == DandanplayFetchStatus.networkError
              ? VideoDanmakuBindStatus.networkError
              : VideoDanmakuBindStatus.serverError,
        );
      }
      await _settings.writeEpisodeId(episodeUid, episode.episodeId);
      if (!onScreen()) return stale;
      // 总开关管的是当前画面，已换到别的集时不替它打开。
      if (!enabled) {
        await _settings.writeEnabled(true);
        if (!onScreen()) return stale;
      }
      // 让任何在途的自动加载作废，避免覆盖用户手动选定的这一集。上面打开总开关时
      // [syncPrefs] 会让播放页起一次自动加载，所以必须排在写开关之后。
      _loadGeneration++;
      applyItems(result.items);
      debugPrint(
        '[VideoDanmaku] manual bind episode=${episode.episodeId} '
        'comments=${result.items.length}',
      );
      return VideoDanmakuBindResult(
        status: VideoDanmakuBindStatus.bound,
        commentCount: result.items.length,
      );
    } on Exception catch (e) {
      debugPrint('[VideoDanmaku] manual bind failed: $e');
      if (_disposed) return stale;
      return const VideoDanmakuBindResult(
        status: VideoDanmakuBindStatus.exception,
      );
    } finally {
      _closeClient(client);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _loadGeneration++;
    _closeAllActiveClients();
    _items = const <VideoDanmakuItem>[];
    _visibleItems = const <VideoDanmakuItem>[];
    super.dispose();
  }
}
