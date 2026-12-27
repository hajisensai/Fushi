import 'package:fushi/src/platform/widget_progress.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';

/// 引擎此刻的快照 → 桌面小组件的词汇。
WidgetDownloadLiveState widgetDownloadLiveStateOf(TorrentSnapshot snapshot) =>
    WidgetDownloadLiveState(
      listed: widgetDownloadStateOfPhase(snapshot.phase),
      progress: snapshot.progress,
      downRateBps: snapshot.downRateBps,
    );

/// 种子阶段 → 小组件状态；null = 不列（下完 / 只在做种）。
WidgetDownloadState? widgetDownloadStateOfPhase(TorrentPhase phase) =>
    switch (phase) {
      TorrentPhase.paused => WidgetDownloadState.paused,
      TorrentPhase.queued => WidgetDownloadState.queued,
      TorrentPhase.error => WidgetDownloadState.failed,
      TorrentPhase.seeding || TorrentPhase.finished => null,
      _ => WidgetDownloadState.active,
    };
