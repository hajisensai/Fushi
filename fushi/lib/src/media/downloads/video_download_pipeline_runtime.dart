import 'dart:async';

import 'package:fushi/src/media/downloads/download_keep_alive_bindings.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/download_runtime.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry.dart';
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

/// 流水线向后端投任务时用的那一个后端连接（按配置 + 实例指纹缓存，配置变了换一个）。
/// 属于它所在的那套运行时，随运行时关。
final class VideoDownloadBackendCache {
  TorrentBackend? _backend;
  String? _cacheKey;
  bool _closed = false;

  /// [cacheKey] 对应的后端；与上次不同就关掉旧的、用 [create] 建新的（[create] 返回 null =
  /// 没有可用后端，同样记住，直到 key 变）。运行时收尾之后不再建。
  TorrentBackend? resolve(String cacheKey, TorrentBackend? Function() create) {
    if (_closed) return null;
    if (_backend == null || _cacheKey != cacheKey) {
      _backend?.close();
      _backend = create();
      _cacheKey = cacheKey;
    }
    return _backend;
  }

  void close() {
    _closed = true;
    _backend?.close();
    _backend = null;
    _cacheKey = null;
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
