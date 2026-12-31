import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:fushi_engine/media/video/media_server/media_server_route_failover.dart';

import 'package:fushi/src/media/video/media_server/media_server_config.dart';

/// 媒体服务器线路故障转移器：按服务器（[MediaServerConfig.sourceId]）共享、单飞
/// （拍板台 design-media-server-failover-transport）。
///
/// 协议层（`PlexApi` / `JellyfinApi`）的请求漏斗在传输失败时经 [hookFor] 调到这里
/// （[resolve]），这里决定这台服务器接下来走哪条线路：
///
/// 1. 持久化配置里的当前线路已经不是失败的那条（别处刚换过：另一个浏览器 / 播放页
///    的客户端先撞上并换好了，或用户手动切了）→ 直接给当前线路，不再探测。
/// 2. 同一台服务器已有一次探测在跑 → 等它的结果（单飞：浏览页一屏十几个请求同时
///    失败也只探一次）。
/// 3. 否则在这台服务器已存的线路里探测（`rerouteMediaServerAfterFailure`：Plex 无
///    凭据核对 machineIdentifier，Jellyfin 家族带令牌读一次媒体库），找到另一条可达
///    线路就写回配置，并经 [reroutedSources] 通知清单缓存失效（缓存里的封面 / 流 URL
///    烤着旧线路的 host）。
/// 4. 探过一圈没找到时，同一条失败线路在 [cooldown] 内不再重探：页面上紧接着的
///    一串请求各自超时之后不会一个接一个地再各探一轮。
///
/// 进程里只装一个（[install]，`AppModel.initialise` 打开数据库后装）；没装（测试、
/// 无头服务端）时钩子一律答「不换」，请求按原样报错。
class MediaServerRouteFailover {
  MediaServerRouteFailover({
    required Future<List<MediaServerConfig>> Function() loadConfigs,
    required Future<MediaServerConfig?> Function(
      MediaServerConfig config,
      Object error,
    )
    reroute,
    this.cooldown = const Duration(seconds: 10),
    DateTime Function()? clock,
  }) : _loadConfigs = loadConfigs,
       _reroute = reroute,
       _clock = clock ?? DateTime.now;

  // 接数据库的那一份由 `mediaServerRouteFailoverForRepository`（plex_settings_widget.dart，
  // 与探测 / 写回的 `rerouteMediaServerAfterFailure` 同处）建。本文件被协议客户端
  // （jellyfin_video_client / plex_video_client）与清单缓存 import，处在 SyncRepository
  // 之下，不许反过来 import 设置页 / 仓储——否则 models / utils / storage 整层经
  // sync_repository → jellyfin_video_client 连到 AppModel（import_cycle_guard）。

  final Future<List<MediaServerConfig>> Function() _loadConfigs;
  final Future<MediaServerConfig?> Function(
    MediaServerConfig config,
    Object error,
  )
  _reroute;
  final DateTime Function() _clock;

  /// 探测没找到可达线路之后，同一条失败线路不再重探的时长。
  final Duration cooldown;

  final Map<String, Future<String?>> _inflight = <String, Future<String?>>{};
  final Map<String, DateTime> _cooldownUntil = <String, DateTime>{};

  static MediaServerRouteFailover? _instance;

  /// 当前装着的故障转移器（没装为 null）。
  static MediaServerRouteFailover? get instance => _instance;

  /// 装上（或用 null 卸下）进程里唯一的故障转移器。
  static void install(MediaServerRouteFailover? failover) {
    _instance = failover;
  }

  static final StreamController<String> _rerouted =
      StreamController<String>.broadcast(sync: true);

  /// 自动换了线路的服务器（[MediaServerConfig.sourceId]）。远端清单缓存订阅它失效
  /// 对应的槽（`remoteLibraryCacheProvider`）。同步派发：换线路后的那次重试返回之前
  /// 缓存已经失效。
  static Stream<String> get reroutedSources => _rerouted.stream;

  /// 给 [sourceId] 那台服务器的协议客户端用的钩子。调用时才看装没装，所以客户端比
  /// [install] 先建也能用上。
  static MediaServerRouteFailoverHook hookFor(String sourceId) =>
      (String failedBaseUrl, Object error) async =>
          _instance?.resolve(sourceId, failedBaseUrl, error);

  /// [sourceId] 那台服务器在线路 [failedBaseUrl] 上以 [error] 失败之后该走的线路；
  /// 不换返回 null。见类文档的四条规则。
  Future<String?> resolve(String sourceId, String failedBaseUrl, Object error) {
    final Future<String?>? pending = _inflight[sourceId];
    if (pending != null) {
      return pending.then(
        (String? next) => next == failedBaseUrl ? null : next,
      );
    }
    final String cooldownKey = '$sourceId\n$failedBaseUrl';
    final DateTime? until = _cooldownUntil[cooldownKey];
    if (until != null && _clock().isBefore(until)) {
      return Future<String?>.value();
    }
    final Future<String?> run = _resolve(
      sourceId,
      failedBaseUrl,
      error,
      cooldownKey,
    );
    _inflight[sourceId] = run;
    return run.whenComplete(() {
      if (identical(_inflight[sourceId], run)) _inflight.remove(sourceId);
    });
  }

  Future<String?> _resolve(
    String sourceId,
    String failedBaseUrl,
    Object error,
    String cooldownKey,
  ) async {
    try {
      MediaServerConfig? config;
      for (final MediaServerConfig candidate in await _loadConfigs()) {
        if (candidate.sourceId == sourceId) {
          config = candidate;
          break;
        }
      }
      // 已登出：不探测、不写回（写回会把登出的服务器又加回来）。
      if (config == null) return null;
      final String current = config.effectiveServerUrl;
      if (current != failedBaseUrl) return current;
      final MediaServerConfig? rerouted = await _reroute(config, error);
      if (rerouted == null) {
        _cooldownUntil[cooldownKey] = _clock().add(cooldown);
        return null;
      }
      _cooldownUntil.remove(cooldownKey);
      debugPrint('[media-server-route] $sourceId switched route');
      _rerouted.add(sourceId);
      return rerouted.effectiveServerUrl;
    } on Object catch (e) {
      debugPrint('[media-server-route] $sourceId failover failed: $e');
      return null;
    }
  }

  /// 测试用：卸下装着的故障转移器。
  @visibleForTesting
  static void resetForTesting() {
    _instance = null;
  }
}

/// 播放器报「播完」时离片尾还差这么多，就当作流在播放途中断了
/// （[isInterruptedStreamEnd]）。
const int kInterruptedStreamEndMarginMs = 15000;

/// 播放器报 EOF 时的位置 [positionMs] 离时长 [durationMs] 还差至少
/// [kInterruptedStreamEndMarginMs]：真播完的 EOF 落在片尾，提前很多就是流断了
/// （HTTP 连接掉了，libmpv 把读到的末尾当成文件结束）。时长 / 位置未知时不判。
bool isInterruptedStreamEnd({
  required int? positionMs,
  required int? durationMs,
}) =>
    positionMs != null &&
    durationMs != null &&
    durationMs > kInterruptedStreamEndMarginMs &&
    positionMs >= 0 &&
    positionMs < durationMs - kInterruptedStreamEndMarginMs;

/// 断流后按断点续播的那一程至少要往前播这么多，下一次断流才再续播一次
/// （[shouldReconnectInterruptedStream]）。
const int kInterruptedStreamReconnectMinProgressMs = 15000;

/// 流断了、又没有别的线路可换时，是否在同一线路上按 [positionMs] 重新取流（重连）。
///
/// 流断了不是播完（BUG-6240：Emby 长剧集播到一半断流被当成播完、弹了「下一集」）。
///
/// 这是「重连预算」，不是「临时按住播放后替用户续播」：断流时播放器已经走到 EOF、
/// 没有谁暂停过它，也没有欠下的续播；重连是按断点重新打开这一集的流（与换档、换线路
/// 同一条 `_reloadRemoteEpisode`），所以不经 `PlaybackHoldSet`——查词、进后台等按住
/// 来源照旧在那里记账，与重连互不相干。
/// [lastReconnectAtMs] 是同一集上一次续播的起点（没续播过为 null）：从那之后没往前播出
/// [kInterruptedStreamReconnectMinProgressMs] 就又断，说明这个位置续不上（服务器在这里
/// 一读就断 / 文件本身在这截断），不再续播，交给调用方停在失败态。
bool shouldReconnectInterruptedStream({
  required int? lastReconnectAtMs,
  required int positionMs,
}) =>
    lastReconnectAtMs == null ||
    playedPastInterruption(fromMs: lastReconnectAtMs, toMs: positionMs);

/// 从 [fromMs]（上一次断流 / 续播的位置）播到 [toMs]，算不算越过了那一处：往前播出至少
/// [kInterruptedStreamReconnectMinProgressMs]。续不续播与「画质档是不是断在同一处」
/// 共用这一条。
bool playedPastInterruption({required int fromMs, required int toMs}) =>
    toMs >= fromMs + kInterruptedStreamReconnectMinProgressMs;
