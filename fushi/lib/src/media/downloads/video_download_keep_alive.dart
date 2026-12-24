import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_keep_alive_bindings.dart'
    show downloadKeepAliveText;
import 'package:fushi/src/platform/mobile/android_download_keep_alive.dart';
import 'package:fushi/src/platform/mobile/download_keep_alive_hub.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';

/// 这条持久视频下载任务此刻是否要靠**本进程**活着才能推进。
///
/// 只认 `active` 生命周期（`cancelled` 即用户暂停，不算）。内置引擎
/// （`packages/fushi_torrent`，libtorrent 经 FFI 加载进 app 进程）的任务整条都
/// 跑在本进程里，进程被杀下载就停；外接 qBittorrent 的字节在 qB 进程里下，
/// 本进程死了不影响，不为它挂前台服务。
bool videoDownloadJobNeedsKeepAlive(VideoDownloadJobRow job) =>
    job.lifecycle == VideoDownloadJobLifecycle.active &&
    job.backendKind == QbConnectionConfig.backendEmbedded;

/// 视频下载管线（torrent）的保活观察者：订阅任务表，按
/// [videoDownloadJobNeedsKeepAlive] 汇总。
class VideoDownloadJobsKeepAliveBinding {
  VideoDownloadJobsKeepAliveBinding(
    Stream<List<VideoDownloadJobRow>> jobs, {
    DownloadKeepAlive? keepAlive,
  }) : _keepAlive = keepAlive ?? downloadKeepAliveHub.lease('video') {
    _subscription = jobs.listen(
      _sync,
      onError: (Object error, StackTrace stack) {
        // 任务表订阅断了（通常是关库）：保活宁可撤掉也不能悬空。
        debugPrint('[DownloadKeepAlive] video jobs stream failed: $error');
        _stop();
      },
    );
  }

  final DownloadKeepAlive _keepAlive;
  late final StreamSubscription<List<VideoDownloadJobRow>> _subscription;
  bool _active = false;
  bool _disposed = false;

  void _sync(List<VideoDownloadJobRow> rows) {
    if (_disposed) return;
    final List<VideoDownloadJobRow> working = <VideoDownloadJobRow>[
      for (final VideoDownloadJobRow row in rows)
        if (videoDownloadJobNeedsKeepAlive(row)) row,
    ];
    if (working.isEmpty) {
      _stop();
      return;
    }
    int? percent;
    if (working.length == 1) {
      final VideoDownloadJobRow only = working.single;
      if (only.stage == VideoDownloadJobStage.download) {
        percent = (only.stageProgress.clamp(0.0, 1.0) * 100).floor();
      }
    }
    _active = true;
    unawaited(
      _keepAlive.update(
        title: working.length == 1
            ? working.single.title
            : t.download_keep_alive_multiple_title(count: working.length),
        text: downloadKeepAliveText(percent),
        percent: percent,
      ),
    );
  }

  void _stop() {
    if (!_active) return;
    _active = false;
    unawaited(_keepAlive.stop());
  }

  /// 管线 runtime 销毁时调用：退订任务表并撤保活。
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription.cancel();
    if (_active) {
      _active = false;
      await _keepAlive.stop();
    }
  }
}
