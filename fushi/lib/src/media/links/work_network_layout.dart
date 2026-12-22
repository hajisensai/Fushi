/// 关系网页的布局：把 [WorkNetworkPlan] 交给引擎的 [layoutRelationGraph]，结果换成
/// `dart:ui` 的几何类型。算法（分组面板、走线、标签槽位）全在引擎侧，这里只决定哪些
/// 节点同组、谁排前面、标签多大。
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:fushi/src/media/links/work_graph_store.dart';
import 'package:fushi/src/media/links/work_plans.dart';
import 'package:fushi_engine/media/links/relation_graph_layout.dart';
import 'package:fushi_engine/media/links/work_graph.dart';

/// 一个媒体分组的面板；[header] 是面板里标题那一条。
typedef WorkNetworkPanel = ({
  WorkMediaGroup group,
  int count,
  Rect rect,
  Rect header,
});

/// 一条边的几何：从起点到终点的折线（只走节点之间的缝）与标签框。
typedef WorkNetworkEdgeGeometry = ({List<Offset> points, Rect label});

/// 布局结果。
final class WorkNetworkLayout {
  const WorkNetworkLayout({
    required this.size,
    required this.panels,
    required this.nodes,
    required this.nodeOrder,
    required this.edges,
  });

  /// 画布大小（含四周留白）。
  final Size size;

  /// 媒体分组面板，按 [WorkMediaGroup] 顺序。
  final List<WorkNetworkPanel> panels;

  /// 节点 id → 节点框。
  final Map<String, Rect> nodes;

  /// 节点的阅读顺序（逐面板、面板内逐行）：错峰入场与焦点遍历都按它。
  final List<String> nodeOrder;

  /// 与 [WorkNetworkPlan.edges] 一一对应。
  final List<WorkNetworkEdgeGeometry> edges;
}

/// 标签框大小。
abstract final class WorkNetworkMetrics {
  /// 已生效边的标签框（「同一作品 · AI 关联」放得下）。
  static const Size labelSize = Size(156, 28);

  /// 建议态边的标签框（文字 + 确认 / 否决两个 48dp 按钮）。
  static const Size suggestedLabelSize = Size(196, 48);
}

/// 布局按哪种视口宽高比排。只分几档：拖窗口边时节点不会每帧换位置，横竖屏切换才
/// 重排。
double workNetworkAspectBucket(Size viewport) {
  final double aspect = viewport.width / math.max(1, viewport.height);
  return switch (aspect) {
    < 0.8 => 0.6,
    < 1.3 => 1,
    < 2 => 1.6,
    _ => 2.4,
  };
}

int _nodeRank(WorkNetworkNodeSpec n) {
  if (n.isSelf) return 0;
  if (n.original) return 1;
  return switch (n.role) {
    WorkNetworkRole.member => 2,
    WorkNetworkRole.series => 3,
    WorkNetworkRole.satellite => 4,
    WorkNetworkRole.suggested => 5,
  };
}

/// 算 [plan] 的布局；[aspect] 取自 [workNetworkAspectBucket]。
WorkNetworkLayout layoutWorkNetwork(
  WorkNetworkPlan plan, {
  double aspect = 1.6,
}) {
  final Map<WorkMediaGroup, int> counts = <WorkMediaGroup, int>{};
  for (final WorkNetworkNodeSpec n in plan.nodes) {
    counts[n.group] = (counts[n.group] ?? 0) + 1;
  }
  final RelationGraphLayout graph = layoutRelationGraph(
    aspect: aspect,
    nodes: <RelationGraphNode>[
      for (final WorkNetworkNodeSpec n in plan.nodes)
        RelationGraphNode(
          id: n.id,
          group: n.group.index,
          rank: _nodeRank(n),
          pinnedLast: n.moreCount > 0,
        ),
    ],
    edges: <RelationGraphEdge>[
      for (final WorkNetworkEdgeSpec e in plan.edges)
        () {
          final Size label = e.suggested
              ? WorkNetworkMetrics.suggestedLabelSize
              : WorkNetworkMetrics.labelSize;
          return RelationGraphEdge(
            from: e.from,
            to: e.to,
            style: '${e.relationKey}|${e.suggested}',
            ordered: e.seriesKind?.directed ?? false,
            mainline: e.seriesKind == WorkSeriesKind.sequel,
            labelWidth: label.width,
            labelHeight: label.height,
          );
        }(),
    ],
  );
  Rect rect(math.Rectangle<double> r) =>
      Rect.fromLTWH(r.left, r.top, r.width, r.height);
  return WorkNetworkLayout(
    size: Size(graph.width, graph.height),
    panels: <WorkNetworkPanel>[
      for (final RelationGraphPanel p in graph.panels)
        (
          group: WorkMediaGroup.values[p.group],
          count: counts[WorkMediaGroup.values[p.group]]!,
          rect: rect(p.rect),
          header: rect(p.header),
        ),
    ],
    nodes: <String, Rect>{
      for (final MapEntry<String, math.Rectangle<double>> n
          in graph.nodes.entries)
        n.key: rect(n.value),
    },
    nodeOrder: graph.nodeOrder,
    edges: <WorkNetworkEdgeGeometry>[
      for (final RelationGraphRoute e in graph.edges)
        (
          points: <Offset>[
            for (final math.Point<double> p in e.points) Offset(p.x, p.y),
          ],
          label: rect(e.label),
        ),
    ],
  );
}
