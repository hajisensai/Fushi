import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart'
    show DownloadTaskTone;
import 'package:fushi/src/media/download_tasks/download_task_entry.dart'
    show DownloadTaskStatus;
import 'package:fushi_core/fushi_core.dart'
    show VideoDownloadJobLifecycle, VideoDownloadJobRow, VideoDownloadJobStage;
import 'package:fushi_engine/media/torrent/torrent_backend.dart';

/// 一条视频下载任务此刻该怎么显示：状态、进度、色调、是否在传输。
///
/// 任务有两个状态来源：持久的 `job.lifecycle`（管线写进 DB 的结论）与下载后端的
/// 实时 [TorrentSnapshot]（引擎此刻的观测）。两者各读各的就会同屏矛盾——
/// BUG-5162 是「完成色 + 下载中 4%」：色调 / 操作读 lifecycle，状态文案 / 进度读
/// 快照，引擎回退时两边各说各的。
///
/// 规则只在 [videoDownloadJobDisplay] 写一次：**lifecycle 说了算**，快照只能在
/// lifecycle 允许的范围里细化（[_phaseAllowedBy]）。卡片、统一任务列表条目、
/// 组头进度都从这一个结论取值，不各自再读 `job.lifecycle` / `snapshot.phase`
/// （守卫：`video_download_job_display_test.dart`）。
///
/// 与设计系统无关：纯数据，不渲染控件。
final class VideoDownloadJobDisplay {
  const VideoDownloadJobDisplay._({
    required this.status,
    required this.phase,
    required this.progress,
    required this.tone,
    required this.transferring,
    required this.seeding,
    required this.backendIncomplete,
  });

  /// 统一任务列表的状态（筛选 / 分组 / 组头进度用）。
  final DownloadTaskStatus status;

  /// 可以直接写成状态文案的后端阶段；null 表示这条任务按 lifecycle 取文案
  /// （快照缺席，或它说的阶段与 lifecycle 不相容）。
  final TorrentPhase? phase;

  /// 0..1。已完成任务恒为 1，不随后端回退。
  final double progress;

  final DownloadTaskTone tone;

  /// 下载流程还在跑（显示下行速度 / 剩余时间）。
  final bool transferring;

  /// 后端此刻在做种。
  final bool seeding;

  /// 任务已完成，但后端里这颗种子的数据并不完整（重新校验后回退、文件被挪走、
  /// 引擎丢了续传数据等）。显示「待校验」，进度仍按完成算。
  final bool backendIncomplete;
}

/// lifecycle 允许快照把状态细化成哪些阶段。不在表里的阶段不上屏，文案回到
/// lifecycle 自己的那一句。
///
/// - 用户暂停（`cancelled`，名为 cancel 实为 pause）：后端只应是暂停态。
/// - 失败 / 需要处理：后端只应是出错态——种子可能还在做种，但任务没成。
/// - 已完成：做种 / 已完成 / 暂停做种 / 排队做种 / 移动 / 校验中；「下载中」
///   「等待资源」之类说明数据不完整，归 [VideoDownloadJobDisplay.backendIncomplete]。
/// - 在跑：全部阶段。
bool _phaseAllowedBy(String lifecycle, TorrentSnapshot snapshot) =>
    switch (lifecycle) {
      VideoDownloadJobLifecycle.cancelled =>
        snapshot.phase == TorrentPhase.paused,
      VideoDownloadJobLifecycle.failed ||
      VideoDownloadJobLifecycle.needsAttention =>
        snapshot.phase == TorrentPhase.error,
      VideoDownloadJobLifecycle.completed =>
        snapshot.phase == TorrentPhase.checking || snapshot.isComplete,
      _ => true,
    };

/// [job] + 后端实时观测 [snapshot] → 显示结论。全仓唯一的合并点。
VideoDownloadJobDisplay videoDownloadJobDisplay(
  VideoDownloadJobRow job,
  TorrentSnapshot? snapshot,
) {
  final String lifecycle = job.lifecycle;
  final TorrentPhase? phase =
      snapshot != null &&
          snapshot.phase != TorrentPhase.unknown &&
          _phaseAllowedBy(lifecycle, snapshot)
      ? snapshot.phase
      : null;
  final bool seeding = snapshot?.phase == TorrentPhase.seeding;
  final double liveProgress =
      snapshot?.progress.clamp(0, 1).toDouble() ??
      job.stageProgress.clamp(0, 1).toDouble();
  switch (lifecycle) {
    case VideoDownloadJobLifecycle.completed:
      final bool incomplete =
          snapshot != null && !_phaseAllowedBy(lifecycle, snapshot);
      return VideoDownloadJobDisplay._(
        status: DownloadTaskStatus.completed,
        // 后端里已经没有这颗种子时，完成就是完成。
        phase: snapshot == null ? TorrentPhase.finished : phase,
        progress: 1,
        tone: incomplete
            ? DownloadTaskTone.warning
            : DownloadTaskTone.completed,
        transferring: false,
        seeding: seeding,
        backendIncomplete: incomplete,
      );
    case VideoDownloadJobLifecycle.cancelled:
      return VideoDownloadJobDisplay._(
        status: DownloadTaskStatus.cancelled,
        phase: phase,
        progress: liveProgress,
        tone: DownloadTaskTone.paused,
        transferring: false,
        seeding: seeding,
        backendIncomplete: false,
      );
    case VideoDownloadJobLifecycle.failed:
    case VideoDownloadJobLifecycle.needsAttention:
      return VideoDownloadJobDisplay._(
        status: DownloadTaskStatus.attention,
        phase: phase,
        progress: liveProgress,
        tone: DownloadTaskTone.error,
        transferring: false,
        seeding: seeding,
        backendIncomplete: false,
      );
  }
  return VideoDownloadJobDisplay._(
    status: switch (phase) {
      TorrentPhase.paused => DownloadTaskStatus.paused,
      TorrentPhase.queued => DownloadTaskStatus.queued,
      TorrentPhase.error => DownloadTaskStatus.attention,
      _ => DownloadTaskStatus.active,
    },
    // 快照还没到：下载阶段的在跑任务就是在下载。
    phase:
        snapshot == null &&
            lifecycle == VideoDownloadJobLifecycle.active &&
            job.stage == VideoDownloadJobStage.download
        ? TorrentPhase.downloading
        : phase,
    progress: liveProgress,
    tone: switch (phase) {
      TorrentPhase.paused => DownloadTaskTone.paused,
      TorrentPhase.error => DownloadTaskTone.error,
      TorrentPhase.seeding ||
      TorrentPhase.finished => DownloadTaskTone.completed,
      _ => DownloadTaskTone.active,
    },
    transferring: lifecycle == VideoDownloadJobLifecycle.active,
    seeding: seeding,
    backendIncomplete: false,
  );
}

/// [display] 的状态文案；null 表示用 lifecycle 自己的文案（调用方有本地化的
/// lifecycle 标签回调，这里不替它决定）。
String? videoDownloadJobDisplayStatusLabel(VideoDownloadJobDisplay display) {
  if (display.backendIncomplete) return t.download_task_status_needs_recheck;
  return switch (display.phase) {
    null || TorrentPhase.unknown => null,
    TorrentPhase.downloading => t.download_task_status_downloading,
    TorrentPhase.seeding => t.download_task_status_seeding,
    TorrentPhase.finished => t.download_task_status_completed,
    TorrentPhase.paused => t.download_task_status_paused,
    TorrentPhase.queued => t.download_task_status_queued,
    TorrentPhase.stalled => t.download_task_status_stalled,
    TorrentPhase.checking => t.download_task_status_checking,
    TorrentPhase.metadata => t.download_task_status_metadata,
    TorrentPhase.moving => t.download_task_status_moving,
    TorrentPhase.error => t.download_task_status_error,
  };
}

/// 管线阶段的用户可见名（本机任务的步骤、互联主机上的任务共用）。
String videoDownloadStageLabel(String stage) => switch (stage) {
  VideoDownloadJobStage.enqueue => t.download_task_stage_enqueue,
  VideoDownloadJobStage.download => t.download_task_stage_download,
  VideoDownloadJobStage.organize => t.download_task_stage_organize,
  VideoDownloadJobStage.subtitle => t.download_task_stage_subtitle,
  VideoDownloadJobStage.import => t.download_task_stage_import,
  VideoDownloadJobStage.scrape => t.download_task_stage_scrape,
  _ => stage,
};
