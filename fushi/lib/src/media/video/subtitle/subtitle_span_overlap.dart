/// 字幕时间区间的重叠配对：主轨每一句与副轨哪些句同时显示（BUG-5935）。
///
/// 双语字幕列表、字幕工作台的逐句表格、图形字幕时间表合并都要回答「这一句与另一条轨
/// 哪些句时间重叠」。逐句拿另一整条轨去比是 O(主 × 副)：两条各一千多句的轨就是上百万
/// 次比较，遥控手机每次重建都跑一遍会卡成幻灯片。这里是唯一实现：两条轨各按起点排序
/// 后单趟扫描，O((主 + 副) log 副 + 输出)。纯计算，与设计系统无关。
library;

/// 一段字幕时间区间（毫秒，半开区间 `[startMs, endMs)`）。
typedef SubtitleTimeSpan = ({int startMs, int endMs});

/// **纯函数**：[primary] 每一项与 [secondary] 里哪些项时间重叠，返回与 [primary]
/// 等长、按下标对齐的副轨下标表。
///
/// 重叠判据是半开区间相交：`副.start < 主.end && 主.start < 副.end`（首尾相接不算；
/// 零长区间只与严格跨过它的区间相交）。每张表按副轨起点升序，起点相同按副轨下标升序，
/// 所以拼出来的文字顺序与字幕在时间轴上的顺序一致。两边都不要求预先排序。
List<List<int>> overlappingSubtitleSpans({
  required List<SubtitleTimeSpan> primary,
  required List<SubtitleTimeSpan> secondary,
}) {
  final List<List<int>> result = List<List<int>>.generate(
    primary.length,
    (_) => const <int>[],
    growable: false,
  );
  if (primary.isEmpty || secondary.isEmpty) return result;

  int byStart(List<SubtitleTimeSpan> spans, int a, int b) {
    final int c = spans[a].startMs.compareTo(spans[b].startMs);
    return c != 0 ? c : a.compareTo(b);
  }

  final List<int> sOrder = List<int>.generate(secondary.length, (int i) => i)
    ..sort((int a, int b) => byStart(secondary, a, b));
  final List<int> pOrder = List<int>.generate(primary.length, (int i) => i)
    ..sort((int a, int b) => byStart(primary, a, b));

  // 扫描线：主轨按起点递增处理。`active` 收「起点早于当前主句起点、还没结束」的副句
  // （按副轨顺序追加，天然有序）；当前主句起点只增不减，结束了的副句踢出后永不回来。
  final List<int> active = <int>[];
  int next = 0;
  for (final int p in pOrder) {
    final int start = primary[p].startMs;
    final int end = primary[p].endMs;
    while (next < sOrder.length && secondary[sOrder[next]].startMs < start) {
      active.add(sOrder[next++]);
    }
    active.removeWhere((int s) => secondary[s].endMs <= start);
    // 留在 active 里的都满足 副.start < 主.start ≤ 主.end 且 副.end > 主.start：全重叠。
    final List<int> hits = <int>[...active];
    // 起点落在 [主.start, 主.end) 内的副句：副.end > 副.start ≥ 主.start 即重叠，
    // 只有恰好卡在主句起点的零长副句不算。
    for (
      int k = next;
      k < sOrder.length && secondary[sOrder[k]].startMs < end;
      k++
    ) {
      final int s = sOrder[k];
      if (secondary[s].endMs > start) hits.add(s);
    }
    if (hits.isNotEmpty) result[p] = List<int>.unmodifiable(hits);
  }
  return result;
}
