/// 合集详情页（书架 / 漫画库 / 游戏库共用的 [MediaCollectionGridDetailPage]）的
/// 成员视图模型与纯函数：排序（卷号 / 添加时间 / 阅读时间 / 手动）、筛选（搜索 /
/// 标签 / 阅读状态）、续读目标、整体进度汇总。
///
/// 详情页是通用的（书 epub / srt、游戏），条目的进度 / 封面 / 读完状态由调用方经
/// [CollectionMemberInfoResolver] 注入；标题与导入时间在页内从四表现查（与「一键
/// 整理」同一份元数据，见 `collection_one_key_sort.dart`）。这里只放与 widget 无关
/// 的纯函数，便于单测。
library;

import 'package:flutter/widgets.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/book_series_key.dart'
    show BookVolumeSortKey, bookVolumeSortKey, compareBookVolumeSortKeys;
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show ShelfReadStatus;

/// 成员区的排序方式。[manual] = 合集自身的 sortIndex（可拖排）；其余是**视图排序**，
/// 不落库（菜单「存为手动顺序」才写穿）。
enum CollectionMemberSort { manual, volume, added, read }

/// 成员区的呈现：封面网格 / 紧凑列表。
enum CollectionMemberViewMode { grid, list }

/// 调用方给的单个成员的展示信息。全部可选：没有的维度对应的排序 / 筛选不出现。
@immutable
class CollectionMemberInfo {
  const CollectionMemberInfo({
    this.title,
    this.cover,
    this.progress,
    this.lastReadAt,
    this.completed = false,
  });

  /// 显示名（改过名的书用显示名）；null = 用页内现查的原名。
  final String? title;

  /// 纯封面（无交互、无角标），hero 堆叠封面与列表行缩略图用。
  final Widget? cover;

  /// 阅读进度 0..1；null = 没有进度真值（纯字幕书 / 远端占位）。
  final double? progress;

  /// 最后阅读时刻（毫秒）；null = 没读过。
  final int? lastReadAt;

  /// 用户标了读完。
  final bool completed;

  /// 是否视为已读完：显式标了读完，或阅读进度已满（≥ 1.0，与
  /// `classifyShelfReadStatus` / `remoteBookMemberInfo` 同口径）。
  bool get isFinished =>
      completed || (progress != null && progress!.isFinite && progress! >= 1.0);

  ShelfReadStatus get readStatus {
    if (isFinished) return ShelfReadStatus.finished;
    if ((progress ?? 0) > 0 || lastReadAt != null) {
      return ShelfReadStatus.reading;
    }
    return ShelfReadStatus.unread;
  }
}

/// 按成员身份取展示信息；返回 null = 调用方不认识这个成员（只显示卡片本身）。
typedef CollectionMemberInfoResolver =
    CollectionMemberInfo? Function(String mediaType, String entryKey);

/// 详情页里的一个成员：合集行 + 现查的标题 / 导入时间 + 调用方信息 + 所挂标签。
@immutable
class CollectionMemberEntry {
  const CollectionMemberEntry({
    required this.row,
    required this.title,
    required this.importedAt,
    this.info,
    this.tagIds = const <int>{},
  });

  final MediaCollectionItemRow row;
  final String title;
  final int importedAt;
  final CollectionMemberInfo? info;
  final Set<int> tagIds;

  String get key => '${row.mediaType}|${row.entryKey}';

  /// 显示名：调用方给的优先（改名后的显示名），否则现查原名。
  String get displayTitle => info?.title ?? title;

  ShelfReadStatus? get readStatus => info?.readStatus;
}

/// 按排序方式与筛选条件排出可见成员（[entries] 是合集手动序）。
///
/// - [CollectionMemberSort.volume]：显示名按卷号（[compareBookVolumeSortKeys]：系列 →
///   卷号 → 话号 → 正篇先于同卷特典册 → natural 书名），平局手动序；
/// - [CollectionMemberSort.added]：导入时刻旧→新，平局手动序；
/// - [CollectionMemberSort.read]：最后阅读时刻新→旧，没读过的排后面（保持手动序）；
/// - 筛选：[query] 按 [matchesMediaSearch] 匹配显示名与原名；[tagIds] 要求成员挂着
///   **全部**所选标签（与库页标签筛选 AND 同语义）；[status] 只留该阅读状态。
List<CollectionMemberEntry> arrangeCollectionMembers(
  List<CollectionMemberEntry> entries, {
  CollectionMemberSort sort = CollectionMemberSort.manual,
  String query = '',
  Set<int> tagIds = const <int>{},
  ShelfReadStatus? status,
}) {
  final List<({CollectionMemberEntry entry, int index})> decorated =
      <({CollectionMemberEntry entry, int index})>[
        for (int i = 0; i < entries.length; i++)
          if (_keep(entries[i], query: query, tagIds: tagIds, status: status))
            (entry: entries[i], index: i),
      ];
  int byIndex(
    ({CollectionMemberEntry entry, int index}) a,
    ({CollectionMemberEntry entry, int index}) b,
  ) => a.index.compareTo(b.index);
  switch (sort) {
    case CollectionMemberSort.manual:
      break;
    case CollectionMemberSort.volume:
      final Map<String, BookVolumeSortKey> keys = <String, BookVolumeSortKey>{
        for (final ({CollectionMemberEntry entry, int index}) d in decorated)
          d.entry.displayTitle: bookVolumeSortKey(d.entry.displayTitle),
      };
      decorated.sort((a, b) {
        final int c = compareBookVolumeSortKeys(
          keys[a.entry.displayTitle]!,
          keys[b.entry.displayTitle]!,
        );
        return c != 0 ? c : byIndex(a, b);
      });
    case CollectionMemberSort.added:
      decorated.sort((a, b) {
        final int c = a.entry.importedAt.compareTo(b.entry.importedAt);
        return c != 0 ? c : byIndex(a, b);
      });
    case CollectionMemberSort.read:
      decorated.sort((a, b) {
        final int? ra = a.entry.info?.lastReadAt;
        final int? rb = b.entry.info?.lastReadAt;
        if (ra == null && rb == null) return byIndex(a, b);
        if (ra == null) return 1;
        if (rb == null) return -1;
        final int c = rb.compareTo(ra);
        return c != 0 ? c : byIndex(a, b);
      });
  }
  return <CollectionMemberEntry>[
    for (final ({CollectionMemberEntry entry, int index}) d in decorated)
      d.entry,
  ];
}

bool _keep(
  CollectionMemberEntry entry, {
  required String query,
  required Set<int> tagIds,
  required ShelfReadStatus? status,
}) {
  if (query.trim().isNotEmpty &&
      !matchesMediaSearch(
        query: query,
        titles: <String>[entry.displayTitle, entry.title],
      )) {
    return false;
  }
  if (tagIds.isNotEmpty && !entry.tagIds.containsAll(tagIds)) return false;
  if (status != null && entry.readStatus != status) return false;
  return true;
}

/// 「继续」按钮的目标（按合集手动序 [entries]）：最近读过且未读完的那本；没有就是
/// 最后读过那本之后的第一本未读完，再没有就是最后读过的那本（即使已读完）；从没读过
/// 才取第一本没读完的；都没有时是第一本。
/// 空合集 null。
CollectionMemberEntry? pickContinueMember(List<CollectionMemberEntry> entries) {
  final int? index = pickContinueIndex<CollectionMemberEntry>(
    entries,
    (CollectionMemberEntry e) => e.info,
  );
  return index == null ? null : entries[index];
}

/// [pickContinueMember] 的判据本体，按下标给出（书架合集卡的封面也用它：系列
/// 封面显示「继续」会打开的那本，而不是恒为首本）。[infoOf] 返回 null 的成员
/// 视为没有进度信息。空列表 null。
///
/// 读完一本后（最近读的那本已读完、没有在读的），目标是**最后读的那本**，不再回落
/// 到首本：此前回落链只看未读完成员，后几卷没有进度信息（未下载 / 远端占位）时
/// 一路落到下标 0，读完第二卷「继续」显示第一卷（iPad 用户实报）。
int? pickContinueIndex<T>(
  List<T> items,
  CollectionMemberInfo? Function(T item) infoOf,
) {
  if (items.isEmpty) return null;
  int? recentUnfinished;
  int recentUnfinishedAt = 0;
  int? recentAny;
  int recentAnyAt = 0;
  int? firstUnfinished;
  for (int i = 0; i < items.length; i++) {
    final CollectionMemberInfo? info = infoOf(items[i]);
    if (info == null) continue;
    final int? at = info.lastReadAt;
    if (at != null && (recentAny == null || at > recentAnyAt)) {
      recentAny = i;
      recentAnyAt = at;
    }
    if (info.isFinished) continue;
    firstUnfinished ??= i;
    if (at != null && (recentUnfinished == null || at > recentUnfinishedAt)) {
      recentUnfinished = i;
      recentUnfinishedAt = at;
    }
  }
  if (recentUnfinished != null) return recentUnfinished;
  if (recentAny != null) {
    // 最近读的那本已读完：接着读的是它**后面**第一本有信息且没读完的（读完 1、2 卷，
    // 第 3 卷已下载未读 → 第 3 卷）；后面都没有信息时才停在读完的那本上。
    for (int i = recentAny + 1; i < items.length; i++) {
      final CollectionMemberInfo? info = infoOf(items[i]);
      if (info != null && !info.isFinished) return i;
    }
    return recentAny;
  }
  return firstUnfinished ?? 0;
}

/// hero 的整体进度：读完数与平均进度（读完按满格），分母是**全部成员**——与 hero
/// 上「已读完 n / 总数」同一个总数。没有进度真值的成员（没信息 / 在读但不知读到哪）
/// 按 0 计入：此前它们被整个剔出分母，2 / 4 读完、另两卷没信息时显示 100%。
/// [counted] = 带信息的成员数；一个都没有时 progress = null（hero 不画进度条）。
({int finished, int counted, double? progress}) summarizeCollectionMembers(
  List<CollectionMemberEntry> entries,
) {
  int finished = 0;
  int counted = 0;
  double sum = 0;
  for (final CollectionMemberEntry e in entries) {
    final CollectionMemberInfo? info = e.info;
    if (info == null) continue;
    counted++;
    if (info.isFinished) {
      finished++;
      sum += 1;
    } else if (info.progress != null) {
      sum += info.progress!.clamp(0.0, 1.0);
    }
  }
  return (
    finished: finished,
    counted: counted,
    progress: counted == 0 ? null : sum / entries.length,
  );
}
