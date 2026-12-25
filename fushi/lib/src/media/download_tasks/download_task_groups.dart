import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

// 任务列表的筛选 / 排序 / 分组口径（纯函数）。

enum DownloadTaskSort { created, title, progress, status }

enum DownloadTaskGrouping {
  /// 默认：[DownloadTaskBucket] 四组。
  status,
  collection,
  kind,
  none,
}

/// 按状态分组的四组，按「要用户看的在前」排。
///
/// 与 [DownloadTaskStatus] 不是一一对应：做种中的任务生命周期上已完成，但还占着
/// 上传，和排队、暂停的放一组；用户停下、还能继续的（管线里写作 cancelled）也在这
/// 组；不能再继续的已取消任务归「已完成」（都是跑完的历史）。
enum DownloadTaskBucket { attention, active, waiting, completed }

DownloadTaskBucket downloadTaskBucketOf(DownloadTaskEntry task) =>
    switch (task.status) {
      DownloadTaskStatus.attention => DownloadTaskBucket.attention,
      _ when task.seeding => DownloadTaskBucket.waiting,
      DownloadTaskStatus.active => DownloadTaskBucket.active,
      DownloadTaskStatus.queued ||
      DownloadTaskStatus.paused => DownloadTaskBucket.waiting,
      DownloadTaskStatus.completed => DownloadTaskBucket.completed,
      DownloadTaskStatus.cancelled =>
        task.actions.resume != null
            ? DownloadTaskBucket.waiting
            : DownloadTaskBucket.completed,
    };

String downloadTaskBucketLabel(DownloadTaskBucket bucket) => switch (bucket) {
  DownloadTaskBucket.attention => t.download_task_status_attention,
  DownloadTaskBucket.active => t.download_task_status_active,
  DownloadTaskBucket.waiting => t.download_task_bucket_waiting,
  DownloadTaskBucket.completed => t.download_task_status_completed,
};

String downloadTaskKindLabel(DownloadTaskKind kind) => switch (kind) {
  DownloadTaskKind.video => t.anime_download_kind_video,
  DownloadTaskKind.novel => t.books,
  DownloadTaskKind.audiobook => t.discovery_kind_audiobook,
  DownloadTaskKind.game => t.nav_game,
  DownloadTaskKind.manga => t.manga_library,
  DownloadTaskKind.music => t.nav_music,
  DownloadTaskKind.transcribe => t.download_task_kind_transcribe,
};

String downloadTaskStatusLabel(DownloadTaskStatus status) => switch (status) {
  DownloadTaskStatus.attention => t.download_task_status_attention,
  DownloadTaskStatus.active => t.download_task_status_active,
  DownloadTaskStatus.queued => t.download_status_queued,
  DownloadTaskStatus.paused => t.download_task_status_paused,
  DownloadTaskStatus.completed => t.download_task_status_completed,
  DownloadTaskStatus.cancelled => t.download_status_cancelled,
};

/// 一组任务的整体完成度（0..1）。
///
/// 已完成的任务记满，进度未知的记 0，按组内**全部**任务数取平均。分母刻意不用
/// 「有进度的任务数」——10 条里只有 1 条报了 100%，那样算出来就是 100%，会把刚
/// 开跑的一组说成已经下完。
double downloadGroupProgress(List<DownloadTaskEntry> tasks) {
  if (tasks.isEmpty) return 0;
  double sum = 0;
  for (final DownloadTaskEntry task in tasks) {
    sum += task.status == DownloadTaskStatus.completed
        ? 1
        : (task.progress ?? 0).clamp(0, 1).toDouble();
  }
  return sum / tasks.length;
}

List<DownloadTaskEntry> selectDownloadTasks(
  List<DownloadTaskEntry> tasks, {
  String query = '',
  DownloadTaskKind? kind,
  DownloadTaskStatus? status,
  DownloadTaskSort sort = DownloadTaskSort.created,
  bool reverse = false,
}) {
  final List<DownloadTaskEntry> result = filterByMediaSearch(
    tasks
        .where(
          (DownloadTaskEntry task) =>
              (kind == null || task.kind == kind) &&
              (status == null || task.status == status),
        )
        .toList(),
    query,
    (DownloadTaskEntry task) => <String>[
      task.title,
      if (task.collectionTitle != null) task.collectionTitle!,
      ...task.searchTerms,
    ],
  );
  int compareNullable(num? a, num? b) {
    // Unknown observations stay at the end in either direction.
    if (a == null) return b == null ? 0 : 1;
    if (b == null) return -1;
    return reverse ? a.compareTo(b) : b.compareTo(a);
  }

  result.sort((DownloadTaskEntry a, DownloadTaskEntry b) {
    final int primary = switch (sort) {
      DownloadTaskSort.created => compareNullable(a.createdAt, b.createdAt),
      DownloadTaskSort.progress => compareNullable(a.progress, b.progress),
      DownloadTaskSort.title =>
        (reverse ? -1 : 1) *
            a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      DownloadTaskSort.status =>
        (reverse ? -1 : 1) * a.status.index.compareTo(b.status.index),
    };
    if (primary != 0) return primary;
    final int byTime = (b.createdAt ?? 0).compareTo(a.createdAt ?? 0);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  });
  return result;
}

/// 左栏的「状态」筛选。
///
/// 与 [DownloadTaskStatus] 不是一一对应：「做种中」来自 [DownloadTaskEntry.seeding]
/// （生命周期上它可能是完成也可能还在跑），「进行中」「排队中」不含做种；已暂停 /
/// 已取消只在「全部」里。
enum DownloadTaskStatusFilter {
  all,
  attention,
  active,
  queued,
  seeding,
  completed,
}

bool downloadTaskMatchesStatusFilter(
  DownloadTaskEntry task,
  DownloadTaskStatusFilter filter,
) => switch (filter) {
  DownloadTaskStatusFilter.all => true,
  DownloadTaskStatusFilter.attention =>
    task.status == DownloadTaskStatus.attention,
  DownloadTaskStatusFilter.active =>
    !task.seeding && task.status == DownloadTaskStatus.active,
  DownloadTaskStatusFilter.queued =>
    !task.seeding && task.status == DownloadTaskStatus.queued,
  DownloadTaskStatusFilter.seeding => task.seeding,
  DownloadTaskStatusFilter.completed =>
    task.status == DownloadTaskStatus.completed,
};

String downloadTaskStatusFilterLabel(DownloadTaskStatusFilter filter) =>
    switch (filter) {
      DownloadTaskStatusFilter.all => t.download_task_status_all,
      DownloadTaskStatusFilter.attention => t.download_task_status_attention,
      DownloadTaskStatusFilter.active => t.download_task_status_active,
      DownloadTaskStatusFilter.queued => t.download_status_queued,
      DownloadTaskStatusFilter.seeding => t.download_task_status_seeding,
      DownloadTaskStatusFilter.completed => t.download_task_status_completed,
    };

/// 左栏的「类型」筛选：书与有声书合成一项（同一个书架的东西），其余一类一项。
enum DownloadTaskKindFilter {
  video(<DownloadTaskKind>{DownloadTaskKind.video}),
  books(<DownloadTaskKind>{DownloadTaskKind.novel, DownloadTaskKind.audiobook}),
  manga(<DownloadTaskKind>{DownloadTaskKind.manga}),
  games(<DownloadTaskKind>{DownloadTaskKind.game}),
  music(<DownloadTaskKind>{DownloadTaskKind.music}),
  transcribe(<DownloadTaskKind>{DownloadTaskKind.transcribe});

  const DownloadTaskKindFilter(this.kinds);

  final Set<DownloadTaskKind> kinds;

  bool matches(DownloadTaskEntry task) => kinds.contains(task.kind);
}

String downloadTaskKindFilterLabel(DownloadTaskKindFilter filter) =>
    switch (filter) {
      DownloadTaskKindFilter.books => t.browse_rail_kind_books,
      _ => downloadTaskKindLabel(filter.kinds.first),
    };

IconData downloadTaskStatusFilterIcon(DownloadTaskStatusFilter filter) =>
    switch (filter) {
      DownloadTaskStatusFilter.all => FushiIcons.bulletList,
      DownloadTaskStatusFilter.attention => FushiIcons.warning,
      DownloadTaskStatusFilter.active => FushiIcons.downloading,
      DownloadTaskStatusFilter.queued => FushiIcons.schedule,
      DownloadTaskStatusFilter.seeding => FushiIcons.upload,
      DownloadTaskStatusFilter.completed => FushiIcons.downloadDone,
    };

IconData downloadTaskKindFilterIcon(DownloadTaskKindFilter filter) =>
    switch (filter) {
      DownloadTaskKindFilter.video => FushiIcons.video,
      DownloadTaskKindFilter.books => FushiIcons.books,
      DownloadTaskKindFilter.manga => FushiIcons.manga,
      DownloadTaskKindFilter.games => FushiIcons.game,
      DownloadTaskKindFilter.music => FushiIcons.music,
      DownloadTaskKindFilter.transcribe => FushiIcons.transcribe,
    };
