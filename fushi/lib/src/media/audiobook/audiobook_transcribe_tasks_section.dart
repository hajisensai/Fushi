import 'package:fushi/src/media/audiobook/live_transcript.dart';
import 'package:fushi/src/media/audiobook/live_transcript_reader.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show AudiobookAlignmentStep;
import 'package:fushi_engine/media/audiobook/audiobook_text_coverage.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/audiobook/asr_pipeline_progress.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/engine_listenable.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';

/// 「下载」页任务 tab 的有声书「转录后入库」区：把
/// [AudiobookTranscribeImportQueue] 的任务接进统一任务列表，与 torrent / 直链 /
/// 漫画任务并列（同 `DiscoveryDownloadTasksSection` 的范式：队列是唯一真相源，
/// 这里只监听、不另存）。
///
/// 动作：未结束的可取消（转录进度保留，重试从断点接着跑）；失败 / 已取消的可
/// 重试；已结束的可移出列表（只动清单，不碰书库与文件）。
class AudiobookTranscribeTasksSection extends ConsumerWidget {
  const AudiobookTranscribeTasksSection({
    super.key,
    required this.tasksBuilder,
    this.queueOverride,
  });

  final DownloadTasksBuilder tasksBuilder;

  /// 测试注入队列（null = 取 [AppModel.audiobookTranscribeImportQueue]）。
  final AudiobookTranscribeImportQueue? queueOverride;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AudiobookTranscribeImportQueue? queue =
        queueOverride ?? appQueue(ref.read(appProvider));
    if (queue == null) {
      return tasksBuilder(context, const <DownloadTaskEntry>[]);
    }
    return ListenableBuilder(
      listenable: EngineListenable(queue),
      builder: (BuildContext context, Widget? _) =>
          tasksBuilder(context, entriesOf(queue)),
    );
  }

  /// 队列此刻的任务 → 统一任务列表条目。下载页与侧栏下载速览共用这一份映射
  /// （见 `download_task_sources.dart`）。
  static List<DownloadTaskEntry> entriesOf(
    AudiobookTranscribeImportQueue queue,
  ) => <DownloadTaskEntry>[
    for (final AudiobookTranscribeJob job in queue.jobs)
      _buildEntry(queue, job),
  ];

  static DownloadTaskEntry _buildEntry(
    AudiobookTranscribeImportQueue queue,
    AudiobookTranscribeJob job,
  ) {
    final String id = 'audiobook-transcribe:${job.id}';
    final bool retryable =
        job.status == AudiobookTranscribeJobStatus.failed ||
        job.status == AudiobookTranscribeJobStatus.cancelled;
    final double? progress = job.status == AudiobookTranscribeJobStatus.done
        ? 1
        : job.progress;
    final String status = audiobookTranscribeJobStatusLabel(job);
    return DownloadTaskEntry(
      id: id,
      title: job.title,
      createdAt: job.createdAt,
      kind: DownloadTaskKind.transcribe,
      status: switch (job.status) {
        AudiobookTranscribeJobStatus.queued => DownloadTaskStatus.queued,
        AudiobookTranscribeJobStatus.running => DownloadTaskStatus.active,
        AudiobookTranscribeJobStatus.done => DownloadTaskStatus.completed,
        AudiobookTranscribeJobStatus.failed => DownloadTaskStatus.attention,
        AudiobookTranscribeJobStatus.cancelled => DownloadTaskStatus.cancelled,
      },
      progress: progress,
      subtitle: t.audiobook_transcribe_task_subtitle,
      searchTerms: <String>[job.title],
      // 单跑道队列：没有暂停态、没有调度优先级（同直链队列）。
      actions: DownloadTaskActions(
        cancel: job.isTerminal ? null : () => queue.cancel(job.id),
        retry: retryable ? () => queue.retry(job.id) : null,
        clear: job.isTerminal ? () => queue.remove(job.id) : null,
      ),
      builder: (BuildContext context) => DownloadTaskCard(
        key: ValueKey<String>(id),
        taskId: id,
        title: job.title,
        // 卡片自己会在状态后拼进度百分比，覆盖率在摘要槽的着色标签里，这里都
        // 不再带一份。
        status: audiobookTranscribeJobStatusLabel(job, compact: true),
        subtitle: t.audiobook_transcribe_task_subtitle,
        progress: progress,
        quickAction: switch (LiveTranscript.forJob(job)) {
          final LiveTranscript live when live.count > 0 =>
            DownloadTaskQuickAction(
              key: ValueKey<String>('$id-read'),
              icon: FushiIcons.books,
              tooltip: t.audiobook_transcribe_read,
              onPressed: () => showLiveTranscript(context, live),
            ),
          _ => null,
        },
        summary: _buildSummary(job),
        tone: switch (job.status) {
          AudiobookTranscribeJobStatus.queued => DownloadTaskTone.neutral,
          AudiobookTranscribeJobStatus.running => DownloadTaskTone.active,
          AudiobookTranscribeJobStatus.done => DownloadTaskTone.completed,
          AudiobookTranscribeJobStatus.failed => DownloadTaskTone.error,
          AudiobookTranscribeJobStatus.cancelled => DownloadTaskTone.paused,
        },
        problem: job.status == AudiobookTranscribeJobStatus.failed
            ? status
            : null,
        leading: const FushiIcon(FushiIcons.voice),
        // 带细分步骤 / 覆盖率的完整一句；失败原因已经写在上面。
        details: job.status == AudiobookTranscribeJobStatus.failed
            ? null
            : Text(status),
      ),
    );
  }

  /// 详情里进度条下的摘要：阶段轨（下载模型 → 加载模型 → 转录 → 匹配正文 →
  /// 入库）+ 完成后的覆盖情况。失败 / 取消时不知道停在哪一步（阶段已清掉），
  /// 阶段轨不画。
  static Widget? _buildSummary(AudiobookTranscribeJob job) {
    final List<AsrStageState>? rails = asrPipelineStatesForJob(job);
    final AudiobookTextCoverage? coverage =
        job.status == AudiobookTranscribeJobStatus.done ? job.coverage : null;
    if (rails == null && coverage == null) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: <Widget>[
        if (rails != null) AsrPipelineStageRail(states: rails, compact: true),
        if (coverage != null) AsrCoverageSummary(coverage: coverage),
      ],
    );
  }

  /// 生产队列。与直链区同一道门：数据库没开（轻量 widget 测试 / 桩）不去拉
  /// 组装点；本机没有 ASR 的平台不建这条队列。
  /// app 持有的转录入库队列；库没就绪或本平台不支持 ASR 时为 null。
  static AudiobookTranscribeImportQueue? appQueue(AppModel appModel) {
    if (!appModel.isDatabaseReady || !isAsrSupported) return null;
    return appModel.audiobookTranscribeImportQueue;
  }
}

/// 任务行的状态一句话（纯函数，供测试直接断言）。运行中带当前步骤与百分比
/// （百分比原样取引擎；匹配正文 / 入库没有数值进度，带细分步骤而不估百分比）；
/// 完成时区分「已入库」与「同名书已在库被跳过」，有正文时附覆盖情况；失败带
/// 错误原文。[compact] 给任务卡标题行用：卡片自己拼百分比、覆盖率另有着色
/// 标签，两样都不带。
String audiobookTranscribeJobStatusLabel(
  AudiobookTranscribeJob job, {
  bool compact = false,
}) {
  switch (job.status) {
    case AudiobookTranscribeJobStatus.queued:
      return t.download_status_queued;
    case AudiobookTranscribeJobStatus.running:
      final String step = switch (job.phase) {
        null || AudiobookTranscribeJobPhase.preparing =>
          t.audiobook_transcribe_status_preparing,
        AudiobookTranscribeJobPhase.downloadingModel =>
          t.audiobook_transcribe_status_downloading_model,
        AudiobookTranscribeJobPhase.loadingModel =>
          t.audiobook_transcribe_status_loading_model,
        AudiobookTranscribeJobPhase.transcribing =>
          t.audiobook_transcribe_status_transcribing,
        AudiobookTranscribeJobPhase.matching =>
          t.audiobook_transcribe_status_matching,
        AudiobookTranscribeJobPhase.importing =>
          t.audiobook_transcribe_status_importing,
      };
      final double? progress = job.progress;
      if (progress != null) {
        return compact ? step : '$step · ${formatAsrPercent(progress)}';
      }
      final AudiobookAlignmentStep? detail = job.alignmentStep;
      return detail == null ? step : '$step · ${asrAlignmentStepLabel(detail)}';
    case AudiobookTranscribeJobStatus.done:
      if (job.resultKey == null) return t.audiobook_transcribe_status_skipped;
      final AudiobookTextCoverage? coverage = job.coverage;
      return coverage == null || compact
          ? t.audiobook_transcribe_status_done
          : '${t.audiobook_transcribe_status_done} · '
                '${asrCoverageSentence(coverage)}';
    case AudiobookTranscribeJobStatus.failed:
      return '${t.manga_online_failed}: ${job.error ?? ''}';
    case AudiobookTranscribeJobStatus.cancelled:
      return t.download_status_cancelled;
  }
}
