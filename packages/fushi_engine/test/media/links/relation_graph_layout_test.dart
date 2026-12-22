import 'dart:math';

import 'package:fushi_engine/media/links/relation_graph_layout.dart';
import 'package:test/test.dart';

/// 关系网布局：分组面板、组内阅读顺序、节点 / 标签 / 走线互不重叠、几百节点的耗时。
void main() {
  RelationGraphEdge edge(
    String from,
    String to, {
    String style = 's',
    bool ordered = false,
    bool mainline = false,
    bool wide = false,
  }) => RelationGraphEdge(
    from: from,
    to: to,
    style: style,
    ordered: ordered,
    mainline: mainline,
    labelWidth: wide ? 196 : 156,
    labelHeight: wide ? 48 : 28,
  );

  /// 严格相交（贴边不算）。
  bool overlaps(Rectangle<double> a, Rectangle<double> b) =>
      a.left < b.right - 0.01 &&
      b.left < a.right - 0.01 &&
      a.top < b.bottom - 0.01 &&
      b.top < a.bottom - 0.01;

  Rectangle<double> segmentBounds(Point<double> a, Point<double> b) =>
      Rectangle<double>.fromPoints(a, b);

  void expectClean(RelationGraphLayout l, List<RelationGraphEdge> edges) {
    final Rectangle<double> canvas = Rectangle<double>(0, 0, l.width, l.height);
    final List<MapEntry<String, Rectangle<double>>> nodes = l.nodes.entries
        .toList();
    for (int i = 0; i < nodes.length; i++) {
      expect(canvas.containsRectangle(nodes[i].value), isTrue);
      for (int j = i + 1; j < nodes.length; j++) {
        expect(
          overlaps(nodes[i].value, nodes[j].value),
          isFalse,
          reason: '${nodes[i].key} 压住 ${nodes[j].key}',
        );
      }
    }
    for (int i = 0; i < l.panels.length; i++) {
      for (int j = i + 1; j < l.panels.length; j++) {
        expect(overlaps(l.panels[i].rect, l.panels[j].rect), isFalse);
      }
      for (final MapEntry<String, Rectangle<double>> n in nodes) {
        expect(overlaps(l.panels[i].header, n.value), isFalse);
      }
    }
    expect(l.edges, hasLength(edges.length));
    for (int i = 0; i < l.edges.length; i++) {
      final RelationGraphRoute e = l.edges[i];
      final String name = '${edges[i].from}>${edges[i].to}';
      expect(canvas.containsRectangle(e.label), isTrue, reason: name);
      expect(
        l.nodes[edges[i].from]!.containsPoint(e.points.first),
        isTrue,
        reason: '$name 从 from 出发',
      );
      expect(
        l.nodes[edges[i].to]!.containsPoint(e.points.last),
        isTrue,
        reason: '$name 到 to 结束',
      );
      bool labelOnLine = false;
      for (int k = 0; k + 1 < e.points.length; k++) {
        final Rectangle<double> seg = segmentBounds(
          e.points[k],
          e.points[k + 1],
        );
        labelOnLine = labelOnLine || e.label.intersects(seg);
        for (final MapEntry<String, Rectangle<double>> n in nodes) {
          expect(overlaps(seg, n.value), isFalse, reason: '$name 穿过 ${n.key}');
        }
        for (final RelationGraphPanel p in l.panels) {
          final Rectangle<double> text = Rectangle<double>(
            p.header.left,
            p.header.top,
            RelationGraphMetrics.nodeWidth,
            p.header.height,
          );
          expect(overlaps(seg, text), isFalse, reason: '$name 穿过面板标题');
        }
      }
      expect(labelOnLine, isTrue, reason: '$name 的标签离开了自己的边');
      for (final MapEntry<String, Rectangle<double>> n in nodes) {
        expect(
          overlaps(e.label, n.value),
          isFalse,
          reason: '$name 的标签压住 ${n.key}',
        );
      }
      for (int j = i + 1; j < l.edges.length; j++) {
        expect(
          overlaps(e.label, l.edges[j].label),
          isFalse,
          reason: '$name 的标签压住另一条边的标签',
        );
      }
    }
  }

  ({List<RelationGraphNode> nodes, List<RelationGraphEdge> edges}) randomGraph(
    int nodeCount,
    int edgeCount,
    int seed,
  ) {
    final Random r = Random(seed);
    final List<RelationGraphNode> nodes = <RelationGraphNode>[
      for (int i = 0; i < nodeCount; i++)
        RelationGraphNode(id: 'n$i', group: r.nextInt(6), rank: i == 0 ? 0 : 2),
    ];
    final List<RelationGraphEdge> edges = <RelationGraphEdge>[];
    while (edges.length < edgeCount) {
      final int a = r.nextInt(nodeCount);
      final int b = r.nextInt(nodeCount);
      if (a == b) continue;
      edges.add(
        edge(
          'n$a',
          'n$b',
          style: 's${r.nextInt(5)}',
          ordered: r.nextBool(),
          mainline: r.nextBool(),
          wide: r.nextInt(5) == 0,
        ),
      );
    }
    return (nodes: nodes, edges: edges);
  }

  test('同组进同一面板，面板互不相交；系列主线按前作 → 续作排，汇总节点在最后', () {
    final List<RelationGraphNode> nodes = <RelationGraphNode>[
      const RelationGraphNode(id: 'a-more', group: 2, pinnedLast: true),
      const RelationGraphNode(id: 'a-side', group: 2, rank: 2),
      const RelationGraphNode(id: 's3', group: 2, rank: 2),
      const RelationGraphNode(id: 's2', group: 2),
      const RelationGraphNode(id: 's1', group: 2, rank: 2),
      const RelationGraphNode(id: 'novel', group: 0, rank: 1),
    ];
    final List<RelationGraphEdge> edges = <RelationGraphEdge>[
      edge('s2', 's3', ordered: true, mainline: true),
      edge('s1', 's2', ordered: true, mainline: true),
      edge('s1', 'a-side', ordered: true),
      edge('novel', 's1'),
    ];
    final RelationGraphLayout l = layoutRelationGraph(
      nodes: nodes,
      edges: edges,
      aspect: 1.6,
    );
    expect(l.nodeOrder, <String>[
      'novel',
      's1',
      's2',
      's3',
      'a-side',
      'a-more',
    ]);
    expect(l.panels.map((RelationGraphPanel p) => p.group), <int>[0, 2]);
    for (final RelationGraphNode n in nodes) {
      final RelationGraphPanel panel = l.panels.singleWhere(
        (RelationGraphPanel p) => p.group == n.group,
      );
      expect(panel.rect.containsRectangle(l.nodes[n.id]!), isTrue);
    }
    expectClean(l, edges);
  });

  test('节点输入顺序不影响坐标', () {
    final g = randomGraph(40, 60, 3);
    final RelationGraphLayout a = layoutRelationGraph(
      nodes: g.nodes,
      edges: g.edges,
      aspect: 1.6,
    );
    final RelationGraphLayout b = layoutRelationGraph(
      nodes: g.nodes.reversed.toList(),
      edges: g.edges,
      aspect: 1.6,
    );
    expect(b.nodes, a.nodes);
    expect(b.nodeOrder, a.nodeOrder);
  });

  test('横屏排宽、竖屏排高：不排成一条长龙', () {
    for (final double aspect in <double>[0.55, 1.6]) {
      final RelationGraphLayout l = layoutRelationGraph(
        nodes: <RelationGraphNode>[
          for (int i = 0; i < 60; i++)
            RelationGraphNode(id: 'n$i', group: i % 3),
        ],
        edges: const <RelationGraphEdge>[],
        aspect: aspect,
      );
      expect(l.width / l.height, inInclusiveRange(aspect / 2, aspect * 2));
    }
  });

  test('一个节点挂几十条边（星形、互相全连）也不重叠', () {
    final List<RelationGraphEdge> star = <RelationGraphEdge>[
      for (int i = 0; i < 40; i++)
        i.isEven ? edge('hub', 'n$i', wide: true) : edge('n$i', 'hub'),
    ];
    expectClean(
      layoutRelationGraph(
        nodes: <RelationGraphNode>[
          const RelationGraphNode(id: 'hub', group: 0),
          for (int i = 0; i < 40; i++)
            RelationGraphNode(id: 'n$i', group: i % 4, rank: 1),
        ],
        edges: star,
        aspect: 1.6,
      ),
      star,
    );
    final List<RelationGraphEdge> full = <RelationGraphEdge>[
      for (int i = 0; i < 12; i++)
        for (int j = i + 1; j < 12; j++) edge('n$i', 'n$j', wide: true),
    ];
    expectClean(
      layoutRelationGraph(
        nodes: <RelationGraphNode>[
          for (int i = 0; i < 12; i++)
            RelationGraphNode(id: 'n$i', group: i % 2),
        ],
        edges: full,
        aspect: 0.55,
      ),
      full,
    );
  });

  test('随机图（120 节点 / 200 边）不重叠，两种宽高比', () {
    for (final int seed in <int>[1, 2, 5]) {
      final g = randomGraph(120, 200, seed);
      for (final double aspect in <double>[0.55, 1.6]) {
        expectClean(
          layoutRelationGraph(nodes: g.nodes, edges: g.edges, aspect: aspect),
          g.edges,
        );
      }
    }
  });

  test('系列成环（互为续作）仍各出现一次', () {
    final RelationGraphLayout l = layoutRelationGraph(
      nodes: const <RelationGraphNode>[
        RelationGraphNode(id: 'a', group: 0),
        RelationGraphNode(id: 'b', group: 0),
      ],
      edges: <RelationGraphEdge>[
        edge('a', 'b', ordered: true, mainline: true),
        edge('b', 'a', ordered: true, mainline: true),
      ],
      aspect: 1.6,
    );
    expect(l.nodeOrder, <String>['a', 'b']);
  });

  test('800 节点 / 1600 边的布局耗时', () {
    final g = randomGraph(800, 1600, 9);
    RelationGraphLayout run() =>
        layoutRelationGraph(nodes: g.nodes, edges: g.edges, aspect: 1.6);
    run(); // 预热 JIT
    int best = 1 << 30;
    for (int i = 0; i < 5; i++) {
      final Stopwatch w = Stopwatch()..start();
      final RelationGraphLayout l = run();
      w.stop();
      expect(l.nodes, hasLength(800));
      best = min(best, w.elapsedMicroseconds);
    }
    // 实测毫秒级；上限只拦平方级退化，留足并行机器的余量。
    expect(best, lessThan(200000), reason: '最快一次的微秒数');
  });
}
