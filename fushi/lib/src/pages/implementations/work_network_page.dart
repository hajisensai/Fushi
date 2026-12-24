import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/links/media_link_editor_dialog.dart';
import 'package:fushi/src/media/links/media_link_entries.dart';
import 'package:fushi/src/media/links/media_link_removal_notice.dart';
import 'package:fushi/src/media/links/theme_song/theme_song_plan.dart'
    show ThemeSongRole;
import 'package:fushi/src/media/links/work_graph_store.dart';
import 'package:fushi/src/media/links/work_network_layout.dart';
import 'package:fushi/src/media/links/work_network_viewport.dart';
import 'package:fushi/src/media/links/work_plans.dart';
import 'package:fushi/src/media/video/cover_ui/portrait_cover_image.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/cover_image.dart'
    show kLocalCoverDecodePixelWidth, resizedFileImage;
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiCardTone;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/links/work_graph.dart';
import 'package:material_ui/material_ui.dart';

/// 关系网页（AI 库管家 spec `docs/specs/2026-11-18-ai-library-curator-design.md`
/// §4.4）：一部作品的成员、卫星（主题曲 / 原声 / 配音）与它们之间的全部连接。
///
/// - 布局：[layoutWorkNetwork] 把节点按媒体（小说 / 漫画 / 动画…）分进各自的面板，
///   连线只走节点之间的缝。连线由 [CustomPainter] 画，按关系类型取主题色板着色并带
///   文字标签，有方向的关系（改编、主题曲…）带箭头；建议态节点与边画虚线。
/// - 画布 [WorkNetworkViewport]：缩放 / 拖动 / 焦点跟随 / 回到全貌，首屏自动适配；下方
///   图例列出出现的媒体分组与关系。
/// - 节点 = 封面 + 标题 + 种类小标，同一系列合集的各卷折成一个节点。可聚焦，Enter /
///   点击经 [onOpen] 打开条目（详情页注入，与「同一作品」区块同一出口）。
/// - 建议态的边带「确认」/「不相关」两键，动作与区块建议卡同一套
///   （[confirmMediaLinks] / [rejectMediaLinks]）。
/// - 系列：刮削源的续作 / 前传 / 外传 / 剧场版（`collection_relations`）与手动的
///   续作 / 外传连接；已入库的可点开，未入库的画成灰节点（标题 + 本机封面），超出上限
///   的折成「另有 N 部」（见 [planWorkNetwork]）。
/// - 顶栏常驻「添加相关条目」（[showMediaLinkEditorDialog]，任意本机条目、含续作 /
///   外传关系）与「查找相关作品」（[onInfer]）；空态的两个按钮保留。
/// - 数据取进程级 [WorkGraphStore]，随连接 / 合集 / 相关作品变更自动刷新。
/// - MD3 与 Apple 两套：页面壳 [FushiPageScaffold]、节点 [FushiCard]、按钮
///   [FushiIconButtonControl] 都是设计系统分派件；动效走错峰入场 + 悬停抬升 + 按压
///   缩放（[FushiCard] 自带），时长只取 [FushiMotion]。
class WorkNetworkPage extends StatefulWidget {
  const WorkNetworkPage({
    required this.database,
    required this.endpoint,
    required this.onOpen,
    this.onInfer,
    super.key,
  });

  final FushiDatabase database;

  /// 关系网从哪个端点展开（它所在的作品）。
  final MediaLinkEndpoint endpoint;

  /// 打开一个节点对应的条目。
  final void Function(MediaLinkEntry entry) onOpen;

  /// 「查找相关作品」（顶栏与空态）；null = 不显示。
  final Future<int> Function()? onInfer;

  @override
  State<WorkNetworkPage> createState() => _WorkNetworkPageState();
}

/// 一次加载的结果。
class _NetworkData {
  const _NetworkData({
    required this.plan,
    required this.entries,
    required this.edgeRows,
  });

  final WorkNetworkPlan plan;

  /// 节点 id → 展示信息。
  final Map<String, MediaLinkEntry> entries;

  /// 与 [WorkNetworkPlan.edges] 一一对应：折进这条边的落库行（取主题曲角色、AI 来源）。
  final List<List<MediaLinkRow>> edgeRows;
}

class _WorkNetworkPageState extends State<WorkNetworkPage>
    with StateResourceScope<WorkNetworkPage> {
  late final WorkGraphStore _store = WorkGraphStore.of(widget.database);
  Future<_NetworkData?>? _data;
  bool _inferring = false;

  /// 整页 key sink：焦点在页头按钮、节点还是工具栏上，画布快捷键都有效。
  final FocusNode _keys = FocusNode(
    debugLabel: 'work-network-keys',
    skipTraversal: true,
  );
  final GlobalKey<WorkNetworkViewportState> _viewport =
      GlobalKey<WorkNetworkViewportState>();

  /// 最近一次布局：同一份数据、同一档宽高比不重算。
  ({WorkNetworkPlan plan, double aspect, WorkNetworkLayout layout})? _laidOut;

  @override
  void initState() {
    super.initState();
    listenTo(_store, _reload);
    _data = _load();
    // 建议边确认 / 否决后，图要等 store 去抖重建；边上的 AI 标识等行级信息先跟上。
    ownSubscription(
      widget.database
          .tableUpdates(TableUpdateQuery.onTable(widget.database.mediaLinks))
          .listen((_) => _reload()),
    );
  }

  @override
  void dispose() {
    _keys.dispose();
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _data = _load();
    });
  }

  Future<_NetworkData?> _load() async {
    final WorkGraphSnapshot? snapshot = _store.value;
    if (snapshot == null) return null;
    final FushiDatabase db = widget.database;
    final WorkNetworkPlan plan = planWorkNetwork(snapshot, widget.endpoint);
    final Map<String, MediaLinkEntry> entries = <String, MediaLinkEntry>{};
    for (final WorkNetworkNodeSpec n in plan.nodes) {
      final MediaLinkEndpoint? target = n.target;
      if (target == null) continue; // 未入库 / 「另有 N 部」节点不解析本机条目
      final MediaLinkEntry entry = await resolveMediaLinkEntry(db, target);
      final WorkSeriesInfo? series = n.series;
      entries[n.id] = series == null || series.name.isEmpty
          ? entry
          : MediaLinkEntry(
              endpoint: entry.endpoint,
              title: series.name,
              inLibrary: entry.inLibrary,
              coverPath: entry.coverPath,
            );
    }
    final Map<MediaLinkId, MediaLinkRow> links = await db.mediaLinksByIds(
      plan.edges.expand((WorkNetworkEdgeSpec e) => e.ids),
    );
    final List<List<MediaLinkRow>> edgeRows = <List<MediaLinkRow>>[
      for (final WorkNetworkEdgeSpec e in plan.edges)
        <MediaLinkRow>[for (final MediaLinkId id in e.ids) ?links[id]],
    ];
    return _NetworkData(plan: plan, entries: entries, edgeRows: edgeRows);
  }

  Future<void> _infer() async {
    final Future<int> Function()? infer = widget.onInfer;
    if (infer == null || _inferring) return;
    setState(() => _inferring = true);
    try {
      final int added = await infer();
      FushiToast.show(
        msg: added > 0
            ? t.media_link_infer_found(count: added)
            : t.media_link_infer_none,
        severity: ToastSeverity.info,
      );
    } finally {
      if (mounted) setState(() => _inferring = false);
    }
  }

  void _addRelated(BuildContext context) => unawaited(
    showMediaLinkEditorDialog(
      context: context,
      database: widget.database,
      self: widget.endpoint,
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _keys,
      autofocus: true,
      onKeyEvent: (FocusNode node, KeyEvent event) =>
          _viewport.currentState?.handleKey(node, event) ??
          KeyEventResult.ignored,
      child: _buildPage(context),
    );
  }

  Widget _buildPage(BuildContext context) {
    return FushiPageScaffold(
      masthead: true,
      title: t.media_link_network_title,
      // 两个动作常驻顶栏（不只在空态出现）：任何时候都能往关系网里加本机条目。
      actions: <Widget>[
        FushiIconButton(
          key: const ValueKey<String>('work-network-action-add'),
          tooltip: t.media_link_network_add_related,
          icon: FushiIcons.link,
          onTap: () => _addRelated(context),
        ),
        if (widget.onInfer != null)
          FushiIconButton(
            key: const ValueKey<String>('work-network-action-infer'),
            tooltip: t.media_link_infer_action,
            icon: FushiIcons.manageSearch,
            enabled: !_inferring,
            onTap: _inferring ? null : () => unawaited(_infer()),
          ),
      ],
      body: Builder(
        builder: (BuildContext context) {
          // 页头浮在正文上：顶部让位从 body 子树里的 context 读。
          final double topInset = MediaQuery.paddingOf(context).top;
          return FutureBuilder<_NetworkData?>(
            future: _data,
            builder: (BuildContext context, AsyncSnapshot<_NetworkData?> snap) {
              final _NetworkData? data = snap.data;
              if (data == null) {
                return Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: const Center(child: FushiCircularProgressIndicator()),
                );
              }
              if (data.plan.nodes.length <= 1) {
                return Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: _buildEmpty(context),
                );
              }
              return Padding(
                padding: EdgeInsets.only(
                  top: topInset,
                  bottom: MediaQuery.paddingOf(context).bottom,
                ),
                child: FushiEntranceScope(
                  replayKey: widget.endpoint,
                  child: WorkNetworkViewport(
                    key: _viewport,
                    legend: _NetworkLegend(plan: data.plan),
                    contentBuilder:
                        (
                          BuildContext context,
                          Size viewport,
                          WorkNetworkView view,
                        ) {
                          final WorkNetworkLayout layout = _layoutFor(
                            data.plan,
                            workNetworkAspectBucket(viewport),
                          );
                          return (
                            size: layout.size,
                            child: _buildNetwork(context, data, layout, view),
                          );
                        },
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    return Center(
      key: const ValueKey<String>('work-network-empty'),
      child: FushiPlaceholderMessage(
        icon: FushiIcons.hub,
        message: t.media_link_network_empty,
        action: Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: <Widget>[
            if (widget.onInfer != null)
              FushiTextButton(
                key: const ValueKey<String>('work-network-infer'),
                onPressed: _inferring ? null : _infer,
                child: Text(t.media_link_infer_action),
              ),
            FushiTextButton(
              key: const ValueKey<String>('work-network-add'),
              onPressed: () => _addRelated(context),
              child: Text(t.media_link_add),
            ),
          ],
        ),
      ),
    );
  }

  WorkNetworkLayout _layoutFor(WorkNetworkPlan plan, double aspect) {
    final ({WorkNetworkPlan plan, double aspect, WorkNetworkLayout layout})?
    last = _laidOut;
    if (last != null && identical(last.plan, plan) && last.aspect == aspect) {
      return last.layout;
    }
    final WorkNetworkLayout layout = layoutWorkNetwork(plan, aspect: aspect);
    _laidOut = (plan: plan, aspect: aspect, layout: layout);
    return layout;
  }

  Widget _buildNetwork(
    BuildContext context,
    _NetworkData data,
    WorkNetworkLayout layout,
    WorkNetworkView view,
  ) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Map<String, WorkNetworkNodeSpec> nodeById =
        <String, WorkNetworkNodeSpec>{
          for (final WorkNetworkNodeSpec n in data.plan.nodes) n.id: n,
        };
    final List<Widget> children = <Widget>[
      for (final WorkNetworkPanel panel in layout.panels)
        Positioned.fromRect(
          rect: panel.rect,
          child: _GroupPanel(
            key: ValueKey<String>('work-network-group-${panel.group.name}'),
            panel: panel,
          ),
        ),
      Positioned.fill(
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: 1),
          duration: fushiMotionDuration(context, FushiMotion.long),
          curve: FushiMotion.enter,
          builder: (BuildContext context, double opacity, Widget? _) =>
              CustomPaint(
                key: const ValueKey<String>('work-network-edges'),
                painter: WorkNetworkEdgePainter(
                  edges: <WorkNetworkPaintedEdge>[
                    for (int i = 0; i < data.plan.edges.length; i++)
                      (
                        geometry: layout.edges[i],
                        color: workNetworkEdgeColor(scheme, data.plan.edges[i]),
                        dashed: data.plan.edges[i].suggested,
                        directed: data.plan.edges[i].directed,
                      ),
                  ],
                  opacity: opacity,
                ),
              ),
        ),
      ),
      for (int i = 0; i < layout.nodeOrder.length; i++)
        Positioned.fromRect(
          rect: layout.nodes[layout.nodeOrder[i]]!,
          child: FushiStaggeredEntrance(
            index: i,
            child: view.follow(
              rect: layout.nodes[layout.nodeOrder[i]]!,
              child: _nodeFor(
                nodeById[layout.nodeOrder[i]]!,
                data.entries[layout.nodeOrder[i]],
                () => view.show(layout.nodes[layout.nodeOrder[i]]!),
              ),
            ),
          ),
        ),
      for (int i = 0; i < data.plan.edges.length; i++)
        Positioned.fromRect(
          rect: layout.edges[i].label,
          child: view.follow(
            rect: layout.edges[i].label,
            child: _EdgeLabel(
              edge: data.plan.edges[i],
              rows: data.edgeRows[i],
              onConfirm: () =>
                  confirmMediaLinks(widget.database, data.plan.edges[i].ids),
              onReject: () => removeMediaLinksWithUndo(
                context,
                widget.database,
                data.plan.edges[i].ids,
              ),
            ),
          ),
        ),
    ];
    return RepaintBoundary(
      child: FocusTraversalGroup(child: Stack(children: children)),
    );
  }

  Widget _nodeFor(
    WorkNetworkNodeSpec spec,
    MediaLinkEntry? entry,
    VoidCallback onShow,
  ) {
    if (spec.moreCount > 0) return _SeriesMoreNode(spec: spec, onShow: onShow);
    final WorkNetworkWebItem? web = spec.web;
    if (web != null || entry == null) {
      return _WebNode(spec: spec, web: web, onShow: onShow);
    }
    return _NetworkNode(
      spec: spec,
      entry: entry,
      onOpen: widget.onOpen,
      onShow: onShow,
    );
  }
}

/// 媒体分组的图标（面板标题与图例同一份）。
IconData workMediaGroupIcon(WorkMediaGroup group) => switch (group) {
  WorkMediaGroup.novel => FushiIcons.books,
  WorkMediaGroup.manga => FushiIcons.manga,
  WorkMediaGroup.anime => FushiIcons.video,
  WorkMediaGroup.game => FushiIcons.game,
  WorkMediaGroup.audiobook => FushiIcons.audiobook,
  WorkMediaGroup.music => FushiIcons.music,
};

/// 媒体分组的底色（面板淡染与图例色块同一份，只取主题色板）。
Color workMediaGroupColor(ColorScheme scheme, WorkMediaGroup group) =>
    switch (group) {
      WorkMediaGroup.novel => scheme.primaryContainer,
      WorkMediaGroup.manga => scheme.tertiaryContainer,
      WorkMediaGroup.anime => scheme.secondaryContainer,
      WorkMediaGroup.game => scheme.errorContainer,
      WorkMediaGroup.audiobook => scheme.inversePrimary,
      WorkMediaGroup.music => scheme.outlineVariant,
    };

/// 一个媒体分组的面板：淡染底 + 标题（图标、分组名、节点数）。
class _GroupPanel extends StatelessWidget {
  const _GroupPanel({required this.panel, super.key});

  final WorkNetworkPanel panel;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color color = workMediaGroupColor(scheme, panel.group);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.35),
        borderRadius: FushiBorderRadius.group,
        border: Border.all(color: color),
      ),
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          height: panel.header.height,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: panel.header.left - panel.rect.left,
            ),
            child: Row(
              children: <Widget>[
                FushiIcon(
                  workMediaGroupIcon(panel.group),
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${workMediaGroupLabel(panel.group)} · ${panel.count}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 图例：图里出现的媒体分组（色块 + 图标）与关系（线色、虚实）。
class _NetworkLegend extends StatelessWidget {
  const _NetworkLegend({required this.plan});

  final WorkNetworkPlan plan;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextStyle? style = theme.textTheme.labelMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final Set<WorkMediaGroup> groups = <WorkMediaGroup>{
      for (final WorkNetworkNodeSpec n in plan.nodes) n.group,
    };
    final Map<String, Color> relations = <String, Color>{};
    bool suggested = false;
    for (final WorkNetworkEdgeSpec e in plan.edges) {
      final WorkSeriesKind? kind = e.seriesKind;
      relations[kind != null
          ? workSeriesKindLabel(kind)
          : mediaLinkRelationLabel(e.relation!)] = workNetworkEdgeColor(
        scheme,
        e,
      );
      suggested = suggested || e.suggested;
    }
    Widget item(Widget mark, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        mark,
        const SizedBox(width: 6),
        Flexible(child: Text(label, style: style)),
      ],
    );
    Widget line(Color color, {bool dashed = false}) => CustomPaint(
      size: const Size(22, 12),
      painter: _LegendLinePainter(color: color, dashed: dashed),
    );
    return Semantics(
      key: const ValueKey<String>('work-network-legend'),
      container: true,
      label: t.media_link_network_legend,
      child: Wrap(
        spacing: 14,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          for (final WorkMediaGroup g in WorkMediaGroup.values)
            if (groups.contains(g))
              item(
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: workMediaGroupColor(scheme, g),
                    borderRadius: FushiBorderRadius.chip,
                  ),
                  child: FushiIcon(
                    workMediaGroupIcon(g),
                    size: 14,
                    color: scheme.onSurface,
                  ),
                ),
                workMediaGroupLabel(g),
              ),
          for (final MapEntry<String, Color> r in relations.entries)
            item(line(r.value), r.key),
          if (suggested)
            item(
              line(scheme.outline, dashed: true),
              t.media_link_suggestions_title,
            ),
        ],
      ),
    );
  }
}

/// 图例里的一小段线（与画布连线同一粗细 / 虚线）。
class _LegendLinePainter extends CustomPainter {
  _LegendLinePainter({required this.color, required this.dashed});

  final Color color;
  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    final Path line = Path()
      ..moveTo(0, size.height / 2)
      ..lineTo(size.width, size.height / 2);
    canvas.drawPath(
      dashed ? WorkNetworkEdgePainter._dashed(line) : line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = dashed ? 1.5 : 2
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_LegendLinePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.dashed != dashed;
}

/// 关系类型 → 连线颜色。只取主题色板，深浅两套主题下都与 surface 有对比。
Color workNetworkRelationColor(
  ColorScheme scheme,
  MediaLinkRelation relation,
) => switch (relation) {
  MediaLinkRelation.adaptation => scheme.primary,
  // Apple 主题的 secondary 与 primary 同色，和「改编」分不开，取中性色。
  MediaLinkRelation.sameWork => scheme.onSurfaceVariant,
  MediaLinkRelation.themeSong => scheme.tertiary,
  MediaLinkRelation.soundtrack => scheme.onTertiaryContainer,
  MediaLinkRelation.cast => scheme.outline,
  MediaLinkRelation.sequel => workNetworkSeriesColor(
    scheme,
    WorkSeriesKind.sequel,
  ),
  MediaLinkRelation.sideStory => workNetworkSeriesColor(
    scheme,
    WorkSeriesKind.sideStory,
  ),
};

/// 系列边种类 → 连线颜色（手动的续作 / 外传连接与刮削的同种关系同色）。
Color workNetworkSeriesColor(ColorScheme scheme, WorkSeriesKind kind) =>
    switch (kind) {
      WorkSeriesKind.sequel => scheme.onPrimaryContainer,
      WorkSeriesKind.sideStory => scheme.onSecondaryContainer,
      WorkSeriesKind.movie => scheme.error,
      WorkSeriesKind.spinOff => scheme.onErrorContainer,
      WorkSeriesKind.other => scheme.outline,
    };

/// 一条（折叠后的）边的颜色：系列边按种类，其余按关系。
Color workNetworkEdgeColor(ColorScheme scheme, WorkNetworkEdgeSpec edge) {
  final WorkSeriesKind? kind = edge.seriesKind;
  return kind != null
      ? workNetworkSeriesColor(scheme, kind)
      : workNetworkRelationColor(scheme, edge.relation!);
}

/// 边的标签文字：主题曲按角色细分（OP / ED / 插入曲 / 主题曲），其余取关系名。
String workNetworkEdgeLabel(
  MediaLinkRelation relation,
  List<MediaLinkRow> rows,
) {
  if (relation == MediaLinkRelation.themeSong) {
    final List<ThemeSongRole> roles = <ThemeSongRole>[
      for (final ThemeSongRole r in ThemeSongRole.values)
        if (rows.any(
          (MediaLinkRow row) => ThemeSongRole.tryParse(row.role) == r,
        ))
          r,
    ];
    if (roles.isNotEmpty) {
      return roles.map(mediaLinkThemeSongRoleLabel).join(' / ');
    }
  }
  return mediaLinkRelationLabel(relation);
}

/// 画布上的一条边（几何 + 样式）。
typedef WorkNetworkPaintedEdge = ({
  WorkNetworkEdgeGeometry geometry,
  Color color,
  bool dashed,
  bool directed,
});

/// 连线画家：圆角折线，建议态虚线，有方向的关系在终点画箭头。
class WorkNetworkEdgePainter extends CustomPainter {
  WorkNetworkEdgePainter({required this.edges, required this.opacity});

  final List<WorkNetworkPaintedEdge> edges;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    for (final WorkNetworkPaintedEdge e in edges) {
      final WorkNetworkEdgeGeometry g = e.geometry;
      final Color color = e.color.withValues(
        alpha: e.color.a * opacity * (e.dashed ? 0.8 : 1),
      );
      final Paint stroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = e.dashed ? 1.5 : 2
        ..strokeCap = StrokeCap.round;
      final Path path = _rounded(g.points);
      canvas.drawPath(e.dashed ? _dashed(path) : path, stroke);
      if (e.directed) _arrow(canvas, g, color);
    }
  }

  /// 折线，拐角倒圆（短边上圆角跟着收小）。
  static Path _rounded(List<Offset> points) {
    const double radius = 12;
    final Path path = Path()..moveTo(points.first.dx, points.first.dy);
    for (int i = 1; i + 1 < points.length; i++) {
      final Offset before = points[i - 1] - points[i];
      final Offset after = points[i + 1] - points[i];
      final double r = math.min(
        radius,
        math.min(before.distance, after.distance) / 2,
      );
      if (r < 0.5) {
        path.lineTo(points[i].dx, points[i].dy);
        continue;
      }
      final Offset a = points[i] + before / before.distance * r;
      final Offset b = points[i] + after / after.distance * r;
      path
        ..lineTo(a.dx, a.dy)
        ..quadraticBezierTo(points[i].dx, points[i].dy, b.dx, b.dy);
    }
    return path..lineTo(points.last.dx, points.last.dy);
  }

  static Path _dashed(Path source) {
    const double dash = 7;
    const double gap = 5;
    final Path out = Path();
    for (final PathMetric metric in source.computeMetrics()) {
      double d = 0;
      while (d < metric.length) {
        out.addPath(
          metric.extractPath(d, math.min(d + dash, metric.length)),
          Offset.zero,
        );
        d += dash + gap;
      }
    }
    return out;
  }

  static void _arrow(Canvas canvas, WorkNetworkEdgeGeometry g, Color color) {
    final Offset dir = g.points.last - g.points[g.points.length - 2];
    if (dir.distance < 0.001) return;
    final Offset u = dir / dir.distance;
    final Offset n = Offset(-u.dy, u.dx);
    const double length = 10;
    const double half = 5;
    final Offset tip = g.points.last;
    final Offset base = tip - u * length;
    canvas.drawPath(
      Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo((base + n * half).dx, (base + n * half).dy)
        ..lineTo((base - n * half).dx, (base - n * half).dy)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(WorkNetworkEdgePainter oldDelegate) =>
      oldDelegate.opacity != opacity || oldDelegate.edges != edges;
}

/// 一个节点：封面 + 标题 + 种类小标。建议态描虚线边，本条目用强调色底。
class _NetworkNode extends StatelessWidget {
  const _NetworkNode({
    required this.spec,
    required this.entry,
    required this.onOpen,
    required this.onShow,
  });

  final WorkNetworkNodeSpec spec;
  final MediaLinkEntry entry;
  final void Function(MediaLinkEntry entry) onOpen;

  /// 本机没有这个条目、打不开时：放大看这张卡（键盘 / 手柄因此也走得到它）。
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool missing = !entry.inLibrary;
    final String kindLabel =
        spec.series != null && spec.series!.endpoint == null
        ? '${workMediaGroupLabel(spec.group)} · '
              '${t.media_link_series_volumes(count: spec.series!.volumeCount)}'
        : workMediaGroupLabel(spec.group);
    final List<String> tags = <String>[
      kindLabel,
      if (spec.original) t.media_link_role_original,
      if (spec.isSelf) t.media_link_network_self,
      if (missing) t.media_link_not_in_library,
    ];
    final Widget card = FushiCard(
      key: ValueKey<String>('work-network-node-${spec.id}'),
      padding: const EdgeInsets.all(8),
      tone: spec.isSelf ? FushiCardTone.primary : FushiCardTone.neutral,
      onTap: missing ? onShow : () => onOpen(entry),
      child: Opacity(
        opacity: missing ? 0.55 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: 2 / 3,
                  child: ClipRRect(
                    borderRadius: FushiBorderRadius.card,
                    child: _cover(context),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              entry.title,
              // 三行：前編 / 後編、第 2 期这类区别常在标题末尾（布局按三行留了高）。
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Row(
              children: <Widget>[
                FushiIcon(
                  mediaLinkKindIcon(entry.endpoint.kind),
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    tags.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final Widget bordered = spec.role == WorkNetworkRole.suggested
        ? CustomPaint(
            foregroundPainter: _DashedBorderPainter(
              color: scheme.outline,
              radius: FushiBorderRadius.card,
            ),
            child: card,
          )
        : card;
    return Semantics(
      container: true,
      label: '${entry.title}, ${tags.join(', ')}',
      child: FushiTooltip(
        message: entry.title,
        child: FushiHoverLift(
          enabled: !missing,
          builder: (BuildContext context, bool _) => bordered,
        ),
      ),
    );
  }

  Widget _cover(BuildContext context) {
    // 与区块同一口径（本机封面文件按库页解码上限缩放）；不经 `media_cover_source`
    // ——那里为书架远端封面依赖 AppModel，会把本页拖进 import 大环。
    final String? path = entry.coverPath;
    final ImageProvider? local =
        mediaKindOfLinkKind(entry.endpoint.kind) == null ||
            path == null ||
            path.isEmpty
        ? null
        : resizedFileImage(File(path), width: kLocalCoverDecodePixelWidth);
    final Widget placeholder = ShelfCoverPlaceholder(
      icon: mediaLinkKindIcon(entry.endpoint.kind),
      iconSize: 28,
      backgroundColor: FushiDesignTokens.of(context).surfaces.overlay,
    );
    if (local == null) return placeholder;
    return PortraitCoverImage(
      image: local,
      errorBuilder: (BuildContext _) => placeholder,
    );
  }
}

/// 边的标签：关系名（+ AI 来源）；建议态再带「确认」/「不相关」两键。
class _EdgeLabel extends StatelessWidget {
  const _EdgeLabel({
    required this.edge,
    required this.rows,
    required this.onConfirm,
    required this.onReject,
  });

  final WorkNetworkEdgeSpec edge;
  final List<MediaLinkRow> rows;
  final Future<void> Function() onConfirm;
  final Future<void> Function() onReject;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color color = workNetworkEdgeColor(scheme, edge);
    final bool ai = rows.any(mediaLinkIsAiEffective);
    final WorkSeriesKind? seriesKind = edge.seriesKind;
    final String label = <String>[
      if (seriesKind != null)
        workSeriesKindLabel(seriesKind)
      else
        workNetworkEdgeLabel(edge.relation!, rows),
      if (ai) t.media_link_ai_linked,
    ].join(' · ');
    final Widget text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurface),
    );
    final Widget chip = DecoratedBox(
      decoration: BoxDecoration(
        color: FushiDesignTokens.of(context).surfaces.search,
        borderRadius: FushiBorderRadius.card,
        border: Border.all(color: color, width: edge.suggested ? 1 : 1.5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: <Widget>[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Expanded(child: text),
            if (edge.suggested) ...<Widget>[
              FushiIconButtonControl(
                key: ValueKey<String>(
                  'work-network-confirm-${edge.from}-${edge.to}',
                ),
                tooltip: t.media_link_suggestion_confirm,
                icon: const FushiIcon(FushiIcons.check, size: 20),
                onPressed: () => unawaited(onConfirm()),
              ),
              FushiIconButtonControl(
                key: ValueKey<String>(
                  'work-network-reject-${edge.from}-${edge.to}',
                ),
                tooltip: t.media_link_suggestion_reject,
                icon: const FushiIcon(FushiIcons.close, size: 20),
                onPressed: () => unawaited(onReject()),
              ),
            ],
          ],
        ),
      ),
    );
    return Semantics(
      key: ValueKey<String>(
        'work-network-edge-${edge.from}-${edge.relationKey}-${edge.to}',
      ),
      container: true,
      label: label,
      child: chip,
    );
  }
}

/// 未入库的相关作品节点（纯刮削的 `collection_relations` 行）：标题 + 本机封面
/// （有才显示）+ 来源，半透明；本机没有可打开的条目，激活它只放大看这张卡。
class _WebNode extends StatelessWidget {
  const _WebNode({required this.spec, required this.web, required this.onShow});

  final WorkNetworkNodeSpec spec;
  final WorkNetworkWebItem? web;
  final VoidCallback onShow;

  static String _sourceLabel(String source) => switch (source) {
    'anidb' => 'AniDB',
    'mal' => 'MAL',
    'tmdb' => 'TMDB',
    'bangumi' => 'Bangumi',
    _ => source,
  };

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String title = web?.title ?? '';
    final List<String> tags = <String>[
      workMediaGroupLabel(spec.group),
      if (web != null) _sourceLabel(web!.source),
      t.media_link_not_in_library,
    ];
    final String? path = web?.coverPath;
    final Widget placeholder = ShelfCoverPlaceholder(
      icon: FushiIcons.video,
      iconSize: 28,
      backgroundColor: FushiDesignTokens.of(context).surfaces.overlay,
    );
    final Widget cover = path == null || path.isEmpty
        ? placeholder
        : PortraitCoverImage(
            image: resizedFileImage(
              File(path),
              width: kLocalCoverDecodePixelWidth,
            ),
            errorBuilder: (BuildContext _) => placeholder,
          );
    return Semantics(
      container: true,
      label: '$title, ${tags.join(', ')}',
      child: FushiTooltip(
        message: title,
        child: FushiCard(
          key: ValueKey<String>('work-network-node-${spec.id}'),
          padding: const EdgeInsets.all(8),
          onTap: onShow,
          child: Opacity(
            opacity: 0.55,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: ClipRRect(
                        borderRadius: FushiBorderRadius.card,
                        child: cover,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  tags.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 系列超出上限折成的「另有 N 部」。
class _SeriesMoreNode extends StatelessWidget {
  const _SeriesMoreNode({required this.spec, required this.onShow});

  final WorkNetworkNodeSpec spec;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String label = t.media_link_series_more(count: spec.moreCount);
    return Semantics(
      container: true,
      label: label,
      child: FushiCard(
        key: ValueKey<String>('work-network-node-${spec.id}'),
        padding: const EdgeInsets.all(8),
        onTap: onShow,
        child: Center(
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// 建议态节点的虚线圆角边框。
class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter({required this.color, required this.radius});

  final Color color;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final Path border = Path()
      ..addRRect(radius.toRRect(Offset.zero & size).deflate(0.75));
    canvas.drawPath(
      WorkNetworkEdgePainter._dashed(border),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_DashedBorderPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
