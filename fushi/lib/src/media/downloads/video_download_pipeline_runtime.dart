import 'dart:async';

import 'package:fushi/src/media/downloads/video_download_keep_alive.dart';
import 'package:fushi/src/media/download_tasks/download_keep_alive_bindings.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/download_runtime.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';

/// 下载流水线运行时的外部来源（资源站 / 字幕站的 client）：异步准备出来的那一半。
///
/// 它们不握数据库连接，但握着 http client：准备好之后要么交进
/// [VideoDownloadPipelineRuntime]（随运行时一起关），要么当场 [close]——准备途中这一代
/// 开始关闭、或者同一代里已有一套运行时的时候。
final class VideoDownloadProviderSet {
  VideoDownloadProviderSet({required this.resources, required this.subtitles});

  final VideoResourceRegistry resources;
  final VideoSubtitleRegistry subtitles;

  void close() {
    resources.close();
    subtitles.close();
  }
}

/// 流水线向后端投任务时用的后端连接：每种后端（`embedded` / `qbittorrent` / `fushi_host`）
/// 各留一个，按配置 + 实例指纹缓存，同一种后端的配置变了就换掉它。`auto` 下已有任务各留
/// 在自己的后端上（[TorrentBackendFactory.claim]），两种后端的任务交替认领时不来回重建
/// 连接。配置已容不下的那几种（例如从互联设备换到 qB）在下一次取后端时就关掉
/// （[retainOnly]），不等运行时收尾。属于它所在的那套运行时，随运行时关。
final class VideoDownloadBackendCache {
  final Map<String, ({String key, TorrentBackend backend})> _byKind =
      <String, ({String key, TorrentBackend backend})>{};
  bool _closed = false;

  /// [kind] 这种后端在 [cacheKey] 下的连接；与上次不同就关掉旧的、用 [create] 建新的。
  /// 运行时收尾之后不再建（null）。
  TorrentBackend? resolve(
    String kind,
    String cacheKey,
    TorrentBackend Function() create,
  ) {
    if (_closed) return null;
    final ({String key, TorrentBackend backend})? cached = _byKind[kind];
    if (cached != null && cached.key == cacheKey) return cached.backend;
    cached?.backend.close();
    final TorrentBackend backend = create();
    _byKind[kind] = (key: cacheKey, backend: backend);
    return backend;
  }

  /// 只留 [kinds] 这几种后端的连接，其余的关掉（配置已容不下它们）。
  void retainOnly(Set<String> kinds) {
    _byKind.removeWhere((
      String kind,
      ({String key, TorrentBackend backend}) entry,
    ) {
      if (kinds.contains(kind)) return false;
      entry.backend.close();
      return true;
    });
  }

  void close() {
    _closed = true;
    for (final ({String key, TorrentBackend backend}) entry in _byKind.values) {
      entry.backend.close();
    }
    _byKind.clear();
  }
}

/// 通用视频下载闭环的整套运行时（schema v78）：握着某一代主库连接的那几样东西是**一个**
/// 值——流水线、订阅、保活观察者、刮削协调、刮削后补字幕、两个来源注册表、后端连接、
/// 缺字幕重试定时器。
///
/// 只在 `OwnedSlot.obtain` 的工厂里整体构造（先登记后构造），整体收尾（[dispose]）；
/// 没有「建了一半」「有的字段是上一代的」这种中间状态。设置变更后的重建 = 收掉这一个、
/// 再建一个新的。
final class VideoDownloadPipelineRuntime {
  VideoDownloadPipelineRuntime({
    required this.downloads,
    required this.keepAlive,
    required this.subtitleBackfill,
    required this.providers,
    required this.scrape,
    required this.backend,
    required Timer subtitleRetryTimer,
    required Duration? Function() drainTimeout,
  }) : _subtitleRetryTimer = subtitleRetryTimer,
       _drainTimeout = drainTimeout;

  /// 管线 + 订阅（引擎 [DownloadRuntime] 组装，与无头服务端同一份）。
  final DownloadRuntime downloads;
  VideoDownloadPipelineService get pipeline => downloads.pipeline;
  VideoDownloadSubscriptionService get subscriptions => downloads.subscriptions;

  /// BUG-2714：内置引擎有活动任务时挂下载保活。
  final VideoDownloadJobsKeepAliveBinding keepAlive;

  /// 刮削后自动补字幕（BUG-1698）；控制通道的 `video sub-*` 用的也是它。
  final VideoSubtitleBackfillService subtitleBackfill;
  final VideoDownloadProviderSet providers;
  final VideoSourceScrapeCoordinator scrape;
  final VideoDownloadBackendCache backend;

  /// 下载后缺字幕的定期重试，与流水线同起停。
  final Timer _subtitleRetryTimer;

  /// 流水线排空的上限，收尾时现读：只有退出路径给（`DatabaseSession.drainTimeout`），
  /// 迁移导入 / 备份导入 / 数据根迁移与本代内的重建都等到真收尾（BUG-1505）。
  final Duration? Function() _drainTimeout;

  /// 停下全部写手并释放连接。顺序：先停进料（定时器、保活、订阅），再排空流水线，最后关
  /// 它们用的来源 client 与后端。
  Future<void> dispose() async {
    _subtitleRetryTimer.cancel();
    await keepAlive.dispose();
    await downloads.dispose(drainTimeout: _drainTimeout());
    providers.close();
    scrape.close();
    backend.close();
  }
}
