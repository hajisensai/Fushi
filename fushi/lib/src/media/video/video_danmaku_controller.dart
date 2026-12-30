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

  /// 请求返回时控制器已释放或当前集已切换，结果作废。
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
/// 切换剧集、手动清空与手动绑定只作废旧代次：在途请求跑完后结果被丢弃，不会覆盖新集；
/// 只有 [dispose] 会真正关闭在途客户端，销毁后不再回调。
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
       _blockRulesText = settings.readBlockRulesText() {
    _blockRules = parseVideoDanmakuBlockRules(_blockRulesText);
  }

  factory VideoDanmakuController.forVideoPage({
    required PreferencesRepository prefs,
    required VideoPlaybackSettingsStore playbackSettings,
  }) => VideoDanmakuController(
    settings: VideoDanmakuSettingsAdapter.fromStores(
      prefs: prefs,
      playbackSettings: playbackSettings,
    ),
  );

  final VideoDanmakuSettingsAdapter _settings;
  final Future<String?> Function(String videoPath) _findSidecar;
  final Future<VideoDanmakuLoadResult> Function(File file) _loadSidecar;
  final Future<bool> Function(String videoPath) _hasLocalSingleFile;
  final Future<DandanplayFileKey?> Function(File file) _localFileKeyOf;
  final DandanplayClient Function() _clientFactory;

  List<VideoDanmakuItem> _items = const <VideoDanmakuItem>[];
  List<VideoDanmakuItem> _visibleItems = const <VideoDanmakuItem>[];
  VideoDanmakuStyle _style;
  String _blockRulesText;
  late VideoDanmakuBlockRules _blockRules;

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

  void _applyItems(List<VideoDanmakuItem> items) {
    _items = items;
    _visibleItems = filterVideoDanmaku(items, _blockRules);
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
    _applyItems(const <VideoDanmakuItem>[]);
    _notify();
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
        _applyItems(local.items);
        _notify();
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
        _applyItems(result.items);
        _notify();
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

  /// 作废一切在途自动加载，把原始全集整体换成 [items] 并按当前规则重筛。
  void replaceItems(List<VideoDanmakuItem> items) {
    if (_disposed) return;
    _loadGeneration++;
    _applyItems(items);
    _notify();
  }

  /// 清空当前弹幕并作废一切在途自动加载。
  void clear() => replaceItems(const <VideoDanmakuItem>[]);

  /// 切换弹幕总开关（关时立刻清空可见集；开时由调用方触发当前视频重载）。
  ///
  /// 本类的写入方法落盘后都按**当前生效值**收尾，不用入参：等待落盘期间配置可能已经
  /// 整体换过，拿入参会把旧配置盖回去。
  Future<void> setEnabled(bool value) async {
    await _settings.writeEnabled(value);
    if (_disposed) return;
    if (!enabled) {
      clear();
    } else {
      _notify();
    }
  }

  /// 切换在线弹幕匹配开关。
  Future<void> setOnlineEnabled(bool value) async {
    await _settings.writeOnlineEnabled(value);
    if (_disposed) return;
    _notify();
  }

  /// 更新同屏最大弹幕数。
  Future<void> setMaxActive(int value) async {
    await _settings.writeMaxActive(value);
    if (_disposed) return;
    _notify();
  }

  /// 拖动中即时预览样式（不落盘），仅更新内存态通知 overlay。
  void previewStyle(VideoDanmakuStyle style) {
    if (_disposed) return;
    _style = style.normalized();
    _notify();
  }

  /// 提交并持久化弹幕样式（拖动结束时）。
  Future<void> commitStyle(VideoDanmakuStyle style) async {
    await _settings.writeStyle(style.normalized());
    syncStyle();
  }

  /// 按当前生效的偏好重读样式（切换配置、或提交后结束预览）；没有变化不通知。
  void syncStyle() {
    if (_disposed) return;
    final VideoDanmakuStyle effective = _settings.readStyle();
    if (effective == _style) return;
    _style = effective;
    _notify();
  }

  /// 保存屏蔽规则原文并重算可见弹幕（即改即生效）。
  Future<void> setBlockRules(String rulesText) async {
    await _settings.writeBlockRulesText(rulesText);
    syncBlockRules();
  }

  /// 按当前生效的偏好重读屏蔽规则，从原始全集重筛（解除屏蔽的弹幕会回来）；规则文本
  /// 没有变化不重筛。
  void syncBlockRules() {
    if (_disposed) return;
    final String rulesText = _settings.readBlockRulesText();
    if (rulesText == _blockRulesText) return;
    _blockRulesText = rulesText;
    _blockRules = parseVideoDanmakuBlockRules(rulesText);
    _applyItems(_items);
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
  Future<VideoDanmakuBindResult> bindEpisode(
    DandanplaySearchEpisode episode, {
    required String episodeUid,
    bool Function()? isCurrent,
  }) async {
    if (_disposed) {
      return const VideoDanmakuBindResult(status: VideoDanmakuBindStatus.stale);
    }
    final DandanplayClient client = _openClient();
    try {
      final DandanplayFetchResult result = await client.fetchCommentsForMatch(
        DandanplayMatch(episodeId: episode.episodeId),
      );
      if (_disposed || (isCurrent != null && !isCurrent())) {
        return const VideoDanmakuBindResult(
          status: VideoDanmakuBindStatus.stale,
        );
      }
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
      if (!enabled) {
        await _settings.writeEnabled(true);
      }
      if (_disposed || (isCurrent != null && !isCurrent())) {
        return const VideoDanmakuBindResult(
          status: VideoDanmakuBindStatus.stale,
        );
      }
      // 让任何在途的自动加载作废，避免覆盖用户手动选定的这一集。
      replaceItems(result.items);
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
      if (_disposed || (isCurrent != null && !isCurrent())) {
        return const VideoDanmakuBindResult(
          status: VideoDanmakuBindStatus.stale,
        );
      }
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
