import 'package:fushi/src/media/manga/manga_spread_model.dart';

// 漫画阅读位置的纯函数：spread 表 <-> 落库页码 / 条漫页内滚动比例。进度写入
// （`MangaProgressRecorder`）、开书恢复、跳页与书签都只经这里换算，不另写一份。

/// 纯函数：[spreadIndex] 的首页页码（越界回 0）。
int mangaFirstPageOfSpread(List<MangaSpreadEntry> spreads, int spreadIndex) {
  if (spreadIndex < 0 || spreadIndex >= spreads.length) return 0;
  return spreads[spreadIndex].pageIndices.first;
}

/// 纯函数：包含 [page] 的 spread 序号（无命中回 0）。
int mangaSpreadIndexForPage(List<MangaSpreadEntry> spreads, int page) {
  for (int i = 0; i < spreads.length; i++) {
    if (spreads[i].pageIndices.contains(page)) return i;
  }
  return 0;
}

/// 纯函数：[spreadIndex] 要持久化的 (页码, 页内 fraction)。spread 模式 fraction
/// 钉 0；webtoon 带页内归一化偏移。
(int, double) mangaProgressForSpread(
  List<MangaSpreadEntry> spreads,
  int spreadIndex, {
  required double webtoonFraction,
  required bool isWebtoon,
}) {
  final int page = mangaFirstPageOfSpread(spreads, spreadIndex);
  return (page, isWebtoon ? webtoonFraction : 0.0);
}

/// 纯函数：落库页码 [page] 所在的那一屏是否已经显示到最后一页（「已读完」判据）。
///
/// [mangaProgressForSpread] 落的是 spread **首页**：双页展开的最后一屏是
/// `[n-2, n-1]`，落库页码恒为 `n-2`，旧判据 `page >= n - 1` 永远不成立——读到最后
/// 一页也不写 completedAt，卷一直留在首页「继续阅读」。判据改看这一屏里的页。
/// [spreads] 为空（payload 未就绪）时退回按页码判。
bool mangaSpreadReachesLastPage(
  List<MangaSpreadEntry> spreads,
  int page,
  int pageCount,
) {
  if (pageCount <= 0) return false;
  if (page >= pageCount - 1) return true;
  for (final MangaSpreadEntry s in spreads) {
    if (s.pageIndices.contains(page)) {
      return s.pageIndices.any((int p) => p >= pageCount - 1);
    }
  }
  return false;
}

/// 纯函数：持久化页码 → 恢复的 spread 序号（clamp 越界存档）。
int mangaRestoreSpreadFromProgress(
  List<MangaSpreadEntry> spreads,
  int lastPage,
) {
  if (spreads.isEmpty) return 0;
  final int clamped = lastPage.clamp(0, _mangaMaxPage(spreads));
  return mangaSpreadIndexForPage(spreads, clamped);
}

int _mangaMaxPage(List<MangaSpreadEntry> spreads) {
  int m = 0;
  for (final MangaSpreadEntry s in spreads) {
    for (final int page in s.pageIndices) {
      if (page > m) m = page;
    }
  }
  return m;
}

/// 纯函数：webtoon 页内 fraction（0..1）→ `manga_chapter_states.lastFraction` 千分比
/// 整数（0..1000）。漫画无章内字符偏移，charOffset 被复用为滚动位置存储。
int mangaWebtoonFractionToCharOffset(double fraction) {
  return (fraction.clamp(0.0, 1.0) * 1000).round();
}

/// [mangaWebtoonFractionToCharOffset] 的逆：charOffset（可空/脏值容错）→ fraction。
double mangaCharOffsetToWebtoonFraction(int? charOffset) {
  if (charOffset == null || charOffset <= 0) return 0;
  return (charOffset / 1000).clamp(0.0, 1.0);
}
