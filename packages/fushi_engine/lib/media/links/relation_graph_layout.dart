/// 关系网的分组正交布局（纯函数，无 Flutter 依赖）。
///
/// - 节点按分组（动画 / 漫画 / 小说…）收进各自的面板；所有面板落在同一张全局网格
///   上，面板的列数与摆法按 [layoutRelationGraph] 的 `aspect` 挑，让整张图缩进视口时
///   尽量大。
/// - 组内沿系列边（前作 → 续作优先，其后外传等）排阅读顺序，逐行填格。
/// - 连线只走列缝与行缝，永远不穿过节点；标签放在度数较小那一端的专用槽位里，槽位
///   互不相交、也不压节点。一个节点一侧的槽位放不下时，那一行跟着长高——「不重叠」
///   由构造保证，不靠搜索空位。
///
/// 同一份输入（与顺序无关的节点集合、同序的边）永远得到同一组坐标，时间与节点数、
/// 边数近似线性。
library;

import 'dart:math';

/// 输入：一个节点。
final class RelationGraphNode {
  const RelationGraphNode({
    required this.id,
    required this.group,
    this.rank = 0,
    this.pinnedLast = false,
  });

  final String id;

  /// 分组序号：同值进同一面板，面板按它升序摆。
  final int group;

  /// 组内优先级，小的在前（同值按 [id]）。
  final int rank;

  /// 恒在组内最后（「另有 N 部」这类汇总节点）。
  final bool pinnedLast;
}

/// 输入：一条边。
final class RelationGraphEdge {
  const RelationGraphEdge({
    required this.from,
    required this.to,
    required this.style,
    required this.labelWidth,
    required this.labelHeight,
    this.ordered = false,
    this.mainline = false,
  });

  final String from;
  final String to;

  /// 画法标识（颜色 / 虚实）：同一节点同一画法的边共用主干，不同画法各走一条线。
  final String style;
  final double labelWidth;
  final double labelHeight;

  /// 系列边：组内阅读顺序里 [from] 排在 [to] 前面。
  final bool ordered;

  /// 系列主线（续作）：先于同一节点的其余系列边展开。
  final bool mainline;
}

/// 一个分组面板。
typedef RelationGraphPanel = ({
  int group,
  Rectangle<double> rect,
  Rectangle<double> header,
});

/// 一条边的几何：从 `from` 到 `to` 的折线与标签框。
typedef RelationGraphRoute = ({
  List<Point<double>> points,
  Rectangle<double> label,
});

/// 布局结果（画布坐标，原点在左上）。
final class RelationGraphLayout {
  const RelationGraphLayout({
    required this.width,
    required this.height,
    required this.panels,
    required this.nodes,
    required this.nodeOrder,
    required this.edges,
  });

  final double width;
  final double height;

  /// 按分组序号升序。
  final List<RelationGraphPanel> panels;
  final Map<String, Rectangle<double>> nodes;

  /// 阅读顺序：逐面板、面板内逐行。
  final List<String> nodeOrder;

  /// 与输入的边一一对应。
  final List<RelationGraphRoute> edges;
}

/// 布局尺寸。
abstract final class RelationGraphMetrics {
  static const double nodeWidth = 160;

  /// 封面 + 三行标题 + 种类小标。
  static const double nodeHeight = 268;

  /// 画布四周留白。
  static const double margin = 12;

  /// 面板边到里面节点的距离。
  static const double panelPadding = 12;

  /// 面板标题占的高度。
  static const double headerHeight = 40;

  /// 标签与节点之间的收束段：槽位高度与节点上的接线点在这一段里对齐。
  static const double fan = 28;

  /// 标签槽位之间的空。
  static const double slotGap = 8;

  /// 平行走线的间距与一条缝里走线带的上限（再多就排密，不再加宽）。
  static const double trackGap = 8;
  static const double maxTrackBand = 96;
}

const double _trunkSlot = 14;

/// 挑面板摆法时估算的一格大小。列缝多宽取决于标签落在哪几侧，摆好之前不知道，所以
/// 按窄 / 中 / 宽三种列宽各摆一次，取真实尺寸最合视口的一份。
const List<double> _cellWidthEstimates = <double>[210, 330, 450];
const double _cellHeightEstimate = 340;

/// 算布局。[aspect] = 视口宽 / 高；边的端点必须都在 [nodes] 里。
RelationGraphLayout layoutRelationGraph({
  required List<RelationGraphNode> nodes,
  required List<RelationGraphEdge> edges,
  required double aspect,
}) {
  final Map<int, List<String>> groups = _orderGroups(nodes, edges);
  RelationGraphLayout? best;
  double bestScale = -1;
  for (final double cellWidth in _cellWidthEstimates) {
    final RelationGraphLayout candidate = _layoutBlocks(
      groups: groups,
      edges: edges,
      aspect: aspect,
      cellWidth: cellWidth,
    );
    final double scale = min(aspect / candidate.width, 1 / candidate.height);
    if (scale > bestScale) {
      bestScale = scale;
      best = candidate;
    }
  }
  return best!;
}

/// 按列宽估计 [cellWidth] 摆好面板，再算出全部坐标与走线。
RelationGraphLayout _layoutBlocks({
  required Map<int, List<String>> groups,
  required List<RelationGraphEdge> edges,
  required double aspect,
  required double cellWidth,
}) {
  const double pad = RelationGraphMetrics.panelPadding;
  const double nodeW = RelationGraphMetrics.nodeWidth;
  const double nodeH = RelationGraphMetrics.nodeHeight;
  const double fan = RelationGraphMetrics.fan;

  final List<int> groupIds = groups.keys.toList()..sort();
  final List<_Block> blocks = _packGroups(<int>[
    for (final int g in groupIds) groups[g]!.length,
  ], aspect / cellWidth);

  final Map<String, _Cell> cells = <String, _Cell>{};
  final List<String> order = <String>[];
  int colCount = 0;
  int rowCount = 0;
  final Set<int> headerRows = <int>{};
  for (int gi = 0; gi < groupIds.length; gi++) {
    final _Block b = blocks[gi];
    final List<String> ids = groups[groupIds[gi]]!;
    for (int i = 0; i < ids.length; i++) {
      cells[ids[i]] = (col: b.col + i % b.cols, row: b.row + i ~/ b.cols);
    }
    order.addAll(ids);
    headerRows.add(b.row);
    colCount = max(colCount, b.col + b.cols);
    rowCount = max(rowCount, b.row + b.rows);
  }

  // --- 每条边：主干端（度数大）→ 标签端（度数小），两端各从哪一侧进出 ---
  final Map<String, int> degree = <String, int>{};
  for (final RelationGraphEdge e in edges) {
    degree[e.from] = (degree[e.from] ?? 0) + 1;
    degree[e.to] = (degree[e.to] ?? 0) + 1;
  }
  final Map<_Side, List<_Slot>> labelSlots = <_Side, List<_Slot>>{};
  final Set<_Side> trunkSides = <_Side>{};
  final List<_Wire> wires = <_Wire>[];
  final List<double> rightLabel = List<double>.filled(colCount, 0);
  final List<double> leftLabel = List<double>.filled(colCount, 0);
  final List<Map<String, int>> colTracks = <Map<String, int>>[
    for (int i = 0; i < colCount; i++) <String, int>{},
  ];
  final List<Map<String, int>> rowTracks = <Map<String, int>>[
    for (int i = 0; i <= rowCount; i++) <String, int>{},
  ];
  int track(Map<String, int> tracks, String key) =>
      tracks.putIfAbsent(key, () => tracks.length);

  for (int i = 0; i < edges.length; i++) {
    final RelationGraphEdge e = edges[i];
    final bool labelAtTo = degree[e.to]! <= degree[e.from]!;
    final String trunk = labelAtTo ? e.from : e.to;
    final String leaf = labelAtTo ? e.to : e.from;
    final _Cell a = cells[trunk]!;
    final _Cell b = cells[leaf]!;
    final _Side trunkSide = (id: trunk, right: b.col >= a.col);
    final _Side leafSide = (id: leaf, right: b.col <= a.col);
    final int trunkGutter = trunkSide.right ? a.col : a.col - 1;
    final int leafGutter = leafSide.right ? b.col : b.col - 1;
    final String key = '$trunk\u0000${e.style}';
    track(colTracks[trunkGutter], key);
    int? lane;
    if (trunkGutter != leafGutter) {
      lane = b.row > a.row ? a.row + 1 : a.row;
      track(rowTracks[lane], key);
      track(colTracks[leafGutter], key);
    }
    trunkSides.add(trunkSide);
    (labelSlots[leafSide] ??= <_Slot>[]).add(
      _Slot(i, e.labelHeight + RelationGraphMetrics.slotGap, a),
    );
    final List<double> zone = leafSide.right ? rightLabel : leftLabel;
    zone[b.col] = max(zone[b.col], e.labelWidth);
    wires.add((
      trunk: trunkSide,
      leaf: leafSide,
      trunkGutter: trunkGutter,
      leafGutter: leafGutter,
      lane: lane,
      key: key,
      labelAtTo: labelAtTo,
    ));
  }

  // --- 槽位：一侧的标签按对端位置自上而下排，主干口插在中间 ---
  final List<double> rowHeights = List<double>.filled(rowCount, nodeH);
  final Map<_Side, double> trunkOffset = <_Side, double>{};
  final List<double> slotOffset = List<double>.filled(edges.length, 0);
  final Map<_Side, double> slotTotal = <_Side, double>{};
  for (final _Side side in <_Side>{...labelSlots.keys, ...trunkSides}) {
    final List<_Slot> slots = <_Slot>[...?labelSlots[side]]
      ..sort((_Slot x, _Slot y) {
        final int byRow = x.other.row.compareTo(y.other.row);
        if (byRow != 0) return byRow;
        final int byCol = x.other.col.compareTo(y.other.col);
        return byCol != 0 ? byCol : x.edge.compareTo(y.edge);
      });
    if (trunkSides.contains(side)) {
      slots.insert(slots.length ~/ 2, const _Slot.trunk());
    }
    final double total = slots.fold(0, (double s, _Slot x) => s + x.height);
    double y = -total / 2;
    for (final _Slot s in slots) {
      final double center = y + s.height / 2;
      if (s.edge < 0) {
        trunkOffset[side] = center;
      } else {
        slotOffset[s.edge] = center;
      }
      y += s.height;
    }
    slotTotal[side] = total;
    final int row = cells[side.id]!.row;
    rowHeights[row] = max(rowHeights[row], total);
  }

  // --- 坐标 ---
  final List<double> colLeft = List<double>.filled(colCount, 0);
  final List<double> trackLeft = List<double>.filled(colCount, 0);
  final List<double> colBand = <double>[
    for (final Map<String, int> t in colTracks) _trackBand(t.length),
  ];
  double labelZone(double width) => width == 0 ? 0 : width + fan - pad;
  double x = RelationGraphMetrics.margin + pad;
  double width = x;
  for (int c = 0; c < colCount; c++) {
    colLeft[c] = x;
    final double right = x + nodeW + pad;
    trackLeft[c] = right + labelZone(rightLabel[c]) + 8;
    final bool used = colTracks[c].isNotEmpty;
    width = used ? trackLeft[c] + colBand[c] + 8 : right;
    if (c + 1 < colCount) {
      x = trackLeft[c] + colBand[c] + 8 + labelZone(leftLabel[c + 1]) + pad;
    }
  }
  width += RelationGraphMetrics.margin;

  final List<double> rowTop = List<double>.filled(rowCount, 0);
  final List<double> laneTop = List<double>.filled(rowCount, 0);
  double y = RelationGraphMetrics.margin;
  for (int r = 0; r < rowCount; r++) {
    final double lanes = _trackBand(rowTracks[r].length);
    final bool used = rowTracks[r].isNotEmpty;
    // 上一行的面板底边 → 走线带 → 本行面板标题。
    laneTop[r] = y + 6;
    y += used ? lanes + 12 : (r == 0 ? 0 : 12);
    if (headerRows.contains(r)) y += RelationGraphMetrics.headerHeight;
    rowTop[r] = y;
    y += rowHeights[r] + pad;
  }
  final double height = y + RelationGraphMetrics.margin;

  final Map<String, Rectangle<double>> rects = <String, Rectangle<double>>{
    for (final String id in order)
      id: Rectangle<double>(
        colLeft[cells[id]!.col],
        rowTop[cells[id]!.row] + (rowHeights[cells[id]!.row] - nodeH) / 2,
        nodeW,
        nodeH,
      ),
  };

  final List<RelationGraphPanel> panels = <RelationGraphPanel>[
    for (int gi = 0; gi < groupIds.length; gi++)
      () {
        final _Block b = blocks[gi];
        final double left = colLeft[b.col];
        final double right = colLeft[b.col + b.cols - 1] + nodeW;
        final double top = rowTop[b.row] - RelationGraphMetrics.headerHeight;
        final int last = b.row + b.rows - 1;
        final double bottom = rowTop[last] + rowHeights[last] + pad;
        return (
          group: groupIds[gi],
          rect: Rectangle<double>(
            left - pad,
            top,
            right - left + pad * 2,
            bottom - top,
          ),
          header: Rectangle<double>(
            left,
            top,
            right - left,
            RelationGraphMetrics.headerHeight,
          ),
        );
      }(),
  ];

  // --- 走线 ---
  double centerY(_Side s) => rects[s.id]!.top + nodeH / 2;

  /// 槽位偏移 → 节点边上的接线点：槽位比节点高时等比收进节点。
  double port(_Side s, double offset) {
    final double total = slotTotal[s]!;
    const double usable = nodeH - 32;
    return centerY(s) + (total <= usable ? offset : offset * usable / total);
  }

  double edgeX(_Side s) =>
      s.right ? rects[s.id]!.left + nodeW : rects[s.id]!.left;
  double trackX(int gutter, String key) =>
      trackLeft[gutter] +
      _trackOffset(colTracks[gutter][key]!, colTracks[gutter].length);

  final List<RelationGraphRoute> routes = <RelationGraphRoute>[];
  for (int i = 0; i < edges.length; i++) {
    final _Wire w = wires[i];
    final double trunkY = centerY(w.trunk) + trunkOffset[w.trunk]!;
    final double labelY = centerY(w.leaf) + slotOffset[i];
    final double x1 = trackX(w.trunkGutter, w.key);
    final double x2 = trackX(w.leafGutter, w.key);
    final double leafX = edgeX(w.leaf);
    final double trunkX = edgeX(w.trunk);
    final double fanX = w.leaf.right ? leafX + fan : leafX - fan;
    final int? lane = w.lane;
    final List<Point<double>> points = <Point<double>>[
      Point<double>(trunkX, port(w.trunk, trunkOffset[w.trunk]!)),
      Point<double>(w.trunk.right ? trunkX + fan : trunkX - fan, trunkY),
      Point<double>(x1, trunkY),
      if (lane != null) ...<Point<double>>[
        Point<double>(
          x1,
          laneTop[lane] +
              _trackOffset(rowTracks[lane][w.key]!, rowTracks[lane].length),
        ),
        Point<double>(
          x2,
          laneTop[lane] +
              _trackOffset(rowTracks[lane][w.key]!, rowTracks[lane].length),
        ),
      ],
      Point<double>(x2, labelY),
      Point<double>(fanX, labelY),
      Point<double>(leafX, port(w.leaf, slotOffset[i])),
    ];
    final double lw = edges[i].labelWidth;
    final double lh = edges[i].labelHeight;
    routes.add((
      points: w.labelAtTo ? points : points.reversed.toList(),
      label: Rectangle<double>(
        w.leaf.right ? fanX : fanX - lw,
        labelY - lh / 2,
        lw,
        lh,
      ),
    ));
  }

  return RelationGraphLayout(
    width: width,
    height: height,
    panels: panels,
    nodes: rects,
    nodeOrder: order,
    edges: routes,
  );
}

typedef _Cell = ({int col, int row});
typedef _Side = ({String id, bool right});
typedef _Block = ({int col, int row, int cols, int rows});
typedef _Wire = ({
  _Side trunk,
  _Side leaf,
  int trunkGutter,
  int leafGutter,
  int? lane,
  String key,
  bool labelAtTo,
});

/// 节点一侧的一个槽位：一条边的标签，或主干口（[edge] < 0）。
final class _Slot {
  const _Slot(this.edge, this.height, this.other);
  const _Slot.trunk()
    : edge = -1,
      height = _trunkSlot,
      other = const (col: 0, row: 0);

  final int edge;
  final double height;
  final _Cell other;
}

double _trackBand(int count) => count <= 1
    ? 0
    : min(
        (count - 1) * RelationGraphMetrics.trackGap,
        RelationGraphMetrics.maxTrackBand,
      );

double _trackOffset(int index, int count) =>
    count <= 1 ? 0 : _trackBand(count) * index / (count - 1);

/// 各组的阅读顺序。
Map<int, List<String>> _orderGroups(
  List<RelationGraphNode> nodes,
  List<RelationGraphEdge> edges,
) {
  final Map<String, RelationGraphNode> byId = <String, RelationGraphNode>{
    for (final RelationGraphNode n in nodes) n.id: n,
  };
  int compare(String a, String b) {
    final int byRank = byId[a]!.rank.compareTo(byId[b]!.rank);
    return byRank != 0 ? byRank : a.compareTo(b);
  }

  final Map<String, List<({String to, bool mainline})>> next =
      <String, List<({String to, bool mainline})>>{};
  final Set<String> hasPrevious = <String>{};
  final Map<String, String> parent = <String, String>{};
  String find(String id) {
    String root = id;
    while (parent[root] != null) {
      root = parent[root]!;
    }
    while (id != root) {
      final String up = parent[id]!;
      parent[id] = root;
      id = up;
    }
    return root;
  }

  for (final RelationGraphEdge e in edges) {
    if (!e.ordered || e.from == e.to) continue;
    if (byId[e.from]!.group != byId[e.to]!.group) continue;
    (next[e.from] ??= <({String to, bool mainline})>[]).add((
      to: e.to,
      mainline: e.mainline,
    ));
    hasPrevious.add(e.to);
    final String a = find(e.from);
    final String b = find(e.to);
    if (a == b) continue;
    // 根恒取优先级最高的节点：连通块之间按根排序。
    if (compare(a, b) <= 0) {
      parent[b] = a;
    } else {
      parent[a] = b;
    }
  }
  // 栈里后进先出：先压支线、后压主线，同类倒序压。
  for (final List<({String to, bool mainline})> out in next.values) {
    out.sort((({String to, bool mainline}) a, ({String to, bool mainline}) b) {
      if (a.mainline != b.mainline) return a.mainline ? 1 : -1;
      return compare(b.to, a.to);
    });
  }

  final Map<int, List<String>> pinned = <int, List<String>>{};
  final Map<int, Map<String, List<String>>> blocks =
      <int, Map<String, List<String>>>{};
  for (final RelationGraphNode n in nodes) {
    if (n.pinnedLast) {
      (pinned[n.group] ??= <String>[]).add(n.id);
    } else {
      ((blocks[n.group] ??= <String, List<String>>{})[find(n.id)] ??=
              <String>[])
          .add(n.id);
    }
  }

  final Map<int, List<String>> result = <int, List<String>>{};
  for (final int group in <int>{...blocks.keys, ...pinned.keys}) {
    final Map<String, List<String>> components =
        blocks[group] ?? const <String, List<String>>{};
    final Set<String> seen = <String>{...?pinned[group]};
    final List<String> out = <String>[];
    for (final String root in components.keys.toList()..sort(compare)) {
      final List<String> members = components[root]!..sort(compare);
      // 先从没有前作的节点展开；剩下的（成环）按优先级补。
      for (final String start in <String>[
        for (final String id in members)
          if (!hasPrevious.contains(id)) id,
        ...members,
      ]) {
        final List<String> stack = <String>[start];
        while (stack.isNotEmpty) {
          final String id = stack.removeLast();
          if (!seen.add(id)) continue;
          out.add(id);
          for (final ({String to, bool mainline}) n
              in next[id] ?? const <({String to, bool mainline})>[]) {
            if (!seen.contains(n.to)) stack.add(n.to);
          }
        }
      }
    }
    out.addAll((pinned[group] ?? <String>[])..sort(compare));
    result[group] = out;
  }
  return result;
}

/// 把各组（给定节点数）摆成若干行面板：枚举总列数与面板行数上限，取整张图缩进
/// 视口时缩放比最大的摆法。[aspectPerCell] = 视口宽高比 / 估计列宽。
List<_Block> _packGroups(List<int> counts, double aspectPerCell) {
  final int total = counts.fold(0, (int a, int b) => a + b);
  final int limit = min(total, max(6, (3 * sqrt(total)).ceil()));
  final int tallest = counts.fold(1, max);
  List<_Block> best = const <_Block>[];
  double bestScale = -1;
  for (int width = 1; width <= limit; width++) {
    for (int depth = 1; depth <= min(tallest, limit); depth++) {
      final List<_Block> blocks = <_Block>[];
      int col = 0;
      int row = 0;
      int shelf = 0;
      int used = 0;
      for (final int n in counts) {
        final int cols = min(width, (n / depth).ceil());
        final int rows = (n / cols).ceil();
        if (col > 0 && col + cols > width) {
          row += shelf;
          col = 0;
          shelf = 0;
        }
        blocks.add((col: col, row: row, cols: cols, rows: rows));
        col += cols;
        used = max(used, col);
        shelf = max(shelf, rows);
      }
      final double scale = min(
        aspectPerCell / used,
        1 / ((row + shelf) * _cellHeightEstimate),
      );
      if (scale > bestScale + 1e-12) {
        bestScale = scale;
        best = blocks;
      }
    }
  }
  return best;
}
