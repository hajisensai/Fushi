part of 'srs_deck_list_page.dart';

// 复习首页（方案 D「今日计划清单 + 详情双栏」+ 方案 E 的热力图 / 未来 7 天，所有者 2026-11-04 拍板）：
//
// - 顶部「今日计划」条：今天还剩几张、估算时长 / 已完成 / 连续天数、三色分段进度条与图例、「开始复习」；
// - 下面是牌组树（[_DeckList]：缩进、折叠、拖放改父级 / 排序、行菜单、删除进度都在这棵树里，树一直可拖，
//   没有单独的整理模式）；树下是复习热力图与未来 7 天到期两张卡；
// - 宽屏（内容宽 ≥ [_kSrsHomeWideMin]）双栏：右栏是选中牌组的详情（点行 = 选中，点行尾播放 = 复习）；
// - 手机：点行进该牌组的详情页（同右栏内容 + 它的子牌组），返回键 / 顶栏返回回上一层；播放按钮直接复习。

/// 内容区宽于此值：今日计划 + 牌组树在左、选中牌组详情在右。
const double _kSrsHomeWideMin = 840;

/// 宽屏内容限宽（居中），超宽屏不把两栏拉满。
const double _kSrsHomeContentMaxWidth = 1680;

/// 内容宽于此值改三栏：热力图 / 未来 7 天单独成第三栏，不再压在牌组树下面。
const double _kSrsHomeThreeColumnMin = 1320;

/// 顶层牌组徽章的 M3E 形状：按牌组在顶层里的位置轮流取，相邻行不撞形。
final List<RoundedPolygon> _kSrsDeckBadgeShapes = <RoundedPolygon>[
  MaterialShapes.cookie9Sided,
  MaterialShapes.flower,
  MaterialShapes.softBurst,
  MaterialShapes.gem,
  MaterialShapes.clover4Leaf,
  MaterialShapes.sunny,
  MaterialShapes.pentagon,
  MaterialShapes.cookie6Sided,
];

RoundedPolygon _srsDeckBadgeShape(int rootIndex) =>
    _kSrsDeckBadgeShapes[rootIndex % _kSrsDeckBadgeShapes.length];

/// 牌组今天还剩的张数（三种计数之和；父牌组的计数已含子牌组）。
int _srsDeckToday(SrsDeckSummary d) =>
    d.newCount + d.learnCount + d.reviewCount;

/// 牌组今天还有没有活（有剩余，或到期数在等 RWKV）。
bool _srsDeckHasWork(SrsDeckSummary d) => _srsDeckToday(d) > 0 || d.rwkvPending;

/// 「18 待复习 · 2 学习中 · 4 新词」；RWKV 未就绪时到期一项写「准备中」；全零写「今天已完成」，
/// 或归零的原因（[SrsReviewCell.emptyTitle]）。
String _srsDeckMeta(SrsDeckSummary d) {
  final SrsReviewCell review = SrsReviewCell.ofDeck(d);
  final List<String> parts = <String>[
    // 分钟上限决定到期数时（[SrsReviewCell.byMinutes]）：到期数是没用满就不截的全部到期卡，改写今天还剩的复习分钟。
    if (d.reviewCount > 0)
      review.byMinutes
          ? t.srs_home_meta_due_minutes(n: d.reviewMinutesLeft!)
          : _srsDueText(review),
    if (d.rwkvPending) t.srs_home_meta_pending,
    if (d.learnCount > 0) t.srs_home_meta_learning(n: d.learnCount),
    if (d.newCount > 0) t.srs_home_meta_new(n: d.newCount),
  ];
  return parts.isEmpty
      ? review.emptyTitle(t.srs_home_deck_done)
      : parts.join(' · ');
}

/// 「18 待复习」；含 RWKV 牌组的卡时「18 待复习（估计）」。
String _srsDueText(SrsReviewCell review) =>
    review.describe(t.srs_home_meta_due(n: review.due));

/// 牌组名首字（徽章里画）。
String _srsDeckInitial(SrsDeckSummary d) =>
    d.deck.name.characters.isEmpty ? '?' : d.deck.name.characters.first;

/// 顶层牌组在顶层里的序号（徽章形状轮换用）。
int _srsRootIndexOf(List<SrsDeckSummary> decks, SrsDeckSummary root) {
  int i = 0;
  for (final SrsDeckSummary d in decks) {
    if (d.parentId != null) continue;
    if (identical(d, root) || d.deck.id == root.deck.id) return i;
    i++;
  }
  return 0;
}

/// [deck] 所在的顶层牌组（详情面板的徽章跟着它的顶层祖先取形状）。
SrsDeckSummary _srsRootOf(
  SrsDeckSummary deck,
  Map<String, SrsDeckSummary> byId,
) {
  SrsDeckSummary d = deck;
  int guard = 0;
  while (d.parentId != null && guard++ < 64) {
    final SrsDeckSummary? parent = byId[d.parentId];
    if (parent == null) break;
    d = parent;
  }
  return d;
}

/// 今日计划（两套设计系统同）画到的牌组数据：顶层牌组的名字与今日计数（[FushiInputMemo] 的输入）。
List<Object?> _srsTodayInputs(SrsDeckListData data) => <Object?>[
  for (final SrsDeckSummary d in data.decks)
    if (d.depth == 0)
      <Object?>[
        d.deck.id,
        d.fullName,
        d.newCount,
        d.learnCount,
        d.reviewCount,
        d.totalCards > 0,
        d.reviewMinutesLeft,
        d.reviewEligible,
        d.rwkvPending,
        d.rwkvScheduled,
      ],
];

/// 日期格式化：按当前语言，没有该语言的日期数据时退回英文（[srsHomeStatsProvider] 已备好数据）。
String _srsHomeDate(int day, DateFormat Function(String locale) pattern) {
  final DateTime d = srsDayToDate(day);
  try {
    return pattern(LocaleSettings.currentLocale.languageTag).format(d);
  } on ArgumentError {
    return pattern('en').format(d);
  }
}

/// 预测图横轴：今天写「今天」，其余写星期几。
String _srsForecastLabel(int today, int offset) =>
    offset == 0 ? t.stat_today : _srsHomeDate(today + offset, DateFormat.E);

/// 预测图气泡标题：「明天 · 11/5」。
String _srsForecastTitle(int today, int offset) {
  final String when = switch (offset) {
    0 => t.stat_today,
    1 => t.srs_stats_tomorrow,
    _ => t.srs_stats_in_days(n: offset),
  };
  return '$when · ${_srsHomeDate(today + offset, DateFormat.Md)}';
}

String _srsPercent(double v) => '${(v * 100).round()}%';

/// AnimatedSwitcher 的布局：新旧两层顶端对齐叠放（默认居中，高度不同的面板切换时会上下跳）。
Widget _srsTopStackLayout(Widget? current, List<Widget> previous) => Stack(
  alignment: AlignmentDirectional.topCenter,
  children: <Widget>[...previous, ?current],
);

/// 外壳叠在正文右下的悬浮按钮（「后台任务」FAB，同步 / 刷新已配对设备时出现）要让出的高度：
/// 按钮边长 + 离底边距。
final double _kSrsHomeFabClearance =
    fushiFabMetrics(FushiFabSize.regular).extent +
    kFushiFloatingToolbarEdgeMargin;

/// 复习首页各版式列表的底部内边距：分区间距 + 底部浮动工具栏 / 手势区（外壳 `extendBody`
/// 把悬浮底栏的高度并进 MediaQuery 底部 padding，[bottomSafeInsetOf]）+ 悬浮按钮
/// （[_kSrsHomeFabClearance]）。末尾的「已配对设备」行、说明文字与统计卡都能滚到底栏和
/// 按钮之上（设计稿 11-20 #17）。
double srsHomeListBottomPadding(BuildContext context) =>
    FushiDesignTokens.of(context).spacing.section +
    bottomSafeInsetOf(context) +
    _kSrsHomeFabClearance;

/// 宽屏默认显示哪个牌组的详情（两套设计系统同）：有效的选中 → 第一个有活的顶层牌组 → 第一个顶层牌组。
SrsDeckSummary? _srsHomeSelection(
  SrsDeckListData data,
  Map<String, SrsDeckSummary> byId,
  String? selectedId,
) =>
    (selectedId == null ? null : byId[selectedId]) ??
    data.firstRootWithWork ??
    data.decks.where((SrsDeckSummary d) => d.parentId == null).firstOrNull;

/// 牌组详情块画到的、牌组计数之外的数据。
typedef _SrsDetailFacts = ({
  SrsHomeDeckDetail? detail,
  int? today,
  bool isDefault,
  bool canMoveUp,
  bool canMoveDown,
});

/// 牌组详情块（两套设计系统同）：详情统计由内核按这个牌组子树出一份（按牌组记住，切回来不再要），没到之前图表处
/// 留位；换了快照重取期间留着上一份，取回来数没变就不重画。[builder] 另用到的数据放 [extra]。
Widget _srsDeckDetailBlock({
  required SrsDeckListData data,
  required SrsHomeStats? stats,
  required SrsDeckSummary deck,
  required Widget Function(_SrsDetailFacts facts) builder,
  Object? extra,
}) {
  final List<SrsDeckSummary> level = _siblingsOf(data.decks, deck);
  final int i = level.indexWhere(
    (SrsDeckSummary d) => d.deck.id == deck.deck.id,
  );
  return FutureBuilder<SrsHomeDeckDetail>(
    future: stats?.detailFor(
      deck.deck.id,
      srsDeckSubtreeIds(data.decks, deck.deck.id),
    ),
    builder: (BuildContext context, AsyncSnapshot<SrsHomeDeckDetail> s) {
      final _SrsDetailFacts facts = (
        detail: s.data,
        today: stats?.today,
        isDefault: deck.deck.id == data.store.defaultDeckId,
        canMoveUp: i > 0,
        canMoveDown: i >= 0 && i < level.length - 1,
      );
      return FushiInputMemo(
        inputs: <Object?>[
          deck,
          facts.detail?.figures,
          facts.today,
          facts.isDefault,
          facts.canMoveUp,
          facts.canMoveDown,
          extra,
        ],
        builder: (BuildContext context) => builder(facts),
      );
    },
  );
}

/// Material（[_SrsHomeView]）与 Apple（[_AppleSrsHomeView]）复习首页共用的数据、
/// 回调与牌组树构造基类；两套外观的布局与视觉树各自独立实现。
abstract class _SrsHomeViewBase extends StatelessWidget {
  const _SrsHomeViewBase({
    required this.data,
    required this.paired,
    required this.wide,
    required this.focus,
    required this.selectedId,
    required this.stats,
    required this.deleting,
    required this.banners,
    required this.onFocus,
    required this.onSelect,
    required this.onReview,
    required this.onAction,
    required this.onSetCollapsed,
    required this.onPlace,
  });

  final SrsDeckListData data;

  /// 已配对设备（有可用主机时非 null）：根层牌组树下面放「已配对设备」分区。
  final _SrsPairedHosts? paired;

  /// 双栏排法（[_kSrsHomeWideMin]）。
  final bool wide;

  /// 手机：当前打开的牌组详情页；null = 根层。宽屏恒为 null。
  final SrsDeckSummary? focus;

  /// 宽屏：用户选中的牌组 id（失效或 null 时选第一个有活的顶层牌组）。
  final String? selectedId;
  final SrsHomeStats? stats;
  final Map<String, ValueListenable<double?>> deleting;

  /// 同步 / 导入 / 迁移提醒 / 空库等横幅（只在根层显示）。
  final List<Widget> banners;
  final ValueChanged<String?> onFocus;
  final ValueChanged<String> onSelect;
  final void Function(SrsDeckSummary deck) onReview;
  final void Function(SrsDeckSummary deck, _DeckAction action) onAction;
  final Future<int?> Function(SrsDeckSummary deck, bool collapsed)
  onSetCollapsed;
  final _DeckPlace onPlace;

  Widget _tree({
    required String? rootId,
    required List<Widget> header,
    required List<Widget> footer,
    required EdgeInsets padding,
    required void Function(SrsDeckSummary deck) onOpen,
    String? selectedId,
  }) => _DeckList(
    key: ValueKey<String>('srs-tree-${rootId ?? '<root>'}'),
    data: data,
    rootId: rootId,
    selectedId: selectedId,
    stats: stats,
    deleting: deleting,
    header: header,
    footer: footer,
    padding: padding,
    onOpen: onOpen,
    onReview: onReview,
    onAction: onAction,
    onSetCollapsed: onSetCollapsed,
    onPlace: onPlace,
  );
}

/// 复习首页：根层（今日计划 + 牌组树 + 热力图 / 预测），宽屏右栏是选中牌组详情；手机上 [focus]
/// 非 null 时是该牌组的详情页。
class _SrsHomeView extends _SrsHomeViewBase {
  const _SrsHomeView({
    required super.data,
    required super.paired,
    required super.wide,
    required super.focus,
    required super.selectedId,
    required super.stats,
    required super.deleting,
    required super.banners,
    required super.onFocus,
    required super.onSelect,
    required super.onReview,
    required super.onAction,
    required super.onSetCollapsed,
    required super.onPlace,
  });

  Widget _detail(SrsDeckSummary deck, Map<String, SrsDeckSummary> byId) {
    final RoundedPolygon shape = _srsDeckBadgeShape(
      _srsRootIndexOf(data.decks, _srsRootOf(deck, byId)),
    );
    return _srsDeckDetailBlock(
      data: data,
      stats: stats,
      deck: deck,
      extra: shape,
      builder: (_SrsDetailFacts f) => _SrsDeckDetail(
        key: ValueKey<String>('srs-home-detail-${deck.deck.id}'),
        deck: deck,
        detail: f.detail,
        today: f.today,
        shape: shape,
        isDefault: f.isDefault,
        canMoveUp: f.canMoveUp,
        canMoveDown: f.canMoveDown,
        onReview: onReview,
        onAction: onAction,
      ),
    );
  }

  Widget _todayPlan({required bool horizontal}) => FushiInputMemo(
    key: const ValueKey<String>('srs-home-today-memo'),
    inputs: <Object?>[_srsTodayInputs(data), stats?.reviewFigures, horizontal],
    builder: (BuildContext context) => _SrsTodayPlan(
      key: const ValueKey<String>('srs-home-today'),
      data: data,
      stats: stats,
      horizontal: horizontal,
      onReview: onReview,
    ),
  );

  Widget _heatmap(SrsHomeStats s, {bool totals = false}) => FushiInputMemo(
    key: const ValueKey<String>('srs-home-heatmap-memo'),
    inputs: <Object?>[s.reviewFigures, totals],
    builder: (BuildContext context) => _SrsHeatmapCard(
      key: const ValueKey<String>('srs-home-heatmap'),
      stats: s,
      totals: totals,
    ),
  );

  /// 根层树上方的部分：横幅 + 今日计划 + 「牌组 · N 张」。
  List<Widget> _rootHeader({required bool horizontal}) => <Widget>[
    ...banners,
    if (data.totalCards > 0) _todayPlan(horizontal: horizontal),
    if (data.decks.isNotEmpty)
      _SrsHomeSectionHeader(
        key: const ValueKey<String>('srs-home-decks-header'),
        title: t.srs_home_decks_header,
        trailing: t.srs_home_deck_cards(n: data.totalCards),
      ),
  ];

  /// 根层树下面的「已配对设备」分区（没有可用主机时为空）。
  List<Widget> _pairedSection() {
    final _SrsPairedHosts? p = paired;
    return <Widget>[
      if (p != null)
        _SrsPairedDevicesSection(
          key: const ValueKey<String>('srs-home-paired'),
          paired: p,
        ),
    ];
  }

  /// 重设计外壳的宽屏版式（用户 2026-11-13「复习还是有点不协调」）：整页一种色块
  /// 语言、一条滚动——
  ///
  /// - 首行 = 等高三块（[HomePosterRows]，与首页仪表盘同一套按行拉齐的排布，
  ///   底边对齐）：今日计划 · 选中牌组（保持率 + 未来 7 天到期 + 复习 / 浏览 /
  ///   选项）· 连续天数热力图；放不下三列时排成 2 + 1；
  /// - 下面是「牌组」分区标题 + 整宽牌组树（有活的行点行 = 复习；没活的行点行、行菜单
  ///   「牌组详情」、点计数区 = 首行中间那块换成该牌组）。
  ///
  /// 未来 7 天到期只在牌组块里出现一次（单牌组时它就是全库）；「开始复习」只在
  /// 页头主按钮。
  Widget _buildPosterWide(
    BuildContext context,
    Map<String, SrsDeckSummary> byId,
    double top,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsDeckSummary? selected = _srsHomeSelection(data, byId, selectedId);
    final SrsHomeStats? s = stats;
    final Widget? detail = selected == null
        ? null
        : AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.medium),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            // passthrough：行高拉齐的最小高度要传到色块本身，新旧两层都撑满。
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              fit: StackFit.passthrough,
              alignment: AlignmentDirectional.topCenter,
              children: <Widget>[...previous, ?current],
            ),
            child: KeyedSubtree(
              key: ValueKey<String>('srs-home-detail-pane-${selected.deck.id}'),
              child: _detail(selected, byId),
            ),
          );
    final List<Widget> band = <Widget>[
      if (data.totalCards > 0) _todayPlan(horizontal: true),
      ?detail,
      if (s != null) _heatmap(s, totals: true),
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double content = math.min(
          constraints.maxWidth - tokens.spacing.page * 2,
          _kSrsHomeContentMaxWidth,
        );
        final double side = math.max(0, (constraints.maxWidth - content) / 2);
        return _tree(
          rootId: null,
          selectedId: selected?.deck.id,
          header: <Widget>[
            ...banners,
            if (band.isNotEmpty)
              HomePosterRows(
                key: const ValueKey<String>('srs-home-band'),
                gap: kFushiCoverBlockSpacing,
                minColumnWidth: 340,
                children: band,
              ),
            if (data.decks.isNotEmpty)
              _SrsHomeSectionHeader(
                key: const ValueKey<String>('srs-home-decks-header'),
                title: t.srs_home_decks_header,
                trailing: t.srs_home_deck_cards(n: data.totalCards),
              ),
          ],
          footer: _pairedSection(),
          padding: EdgeInsets.fromLTRB(
            side,
            top,
            side,
            srsHomeListBottomPadding(context),
          ),
          onOpen: (SrsDeckSummary d) => onSelect(d.deck.id),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Map<String, SrsDeckSummary> byId = <String, SrsDeckSummary>{
      for (final SrsDeckSummary d in data.decks) d.deck.id: d,
    };
    // 正文滚到浮动页头底下：顶部让出「状态栏 + 页头」。
    final double top = tokens.spacing.gap + MediaQuery.paddingOf(context).top;
    final SrsHomeStats? s = stats;

    if (wide && shellRedesignActive(context)) {
      return _buildPosterWide(context, byId, top);
    }

    if (wide) {
      final SrsDeckSummary? selected = _srsHomeSelection(
        data,
        byId,
        selectedId,
      );
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double content = math.min(
            constraints.maxWidth - tokens.spacing.page * 2,
            _kSrsHomeContentMaxWidth,
          );
          final double side = math.max(
            0,
            (constraints.maxWidth - content) / 2 - tokens.spacing.gap / 2,
          );
          final EdgeInsets columnPadding = EdgeInsets.fromLTRB(
            tokens.spacing.gap / 2,
            top,
            tokens.spacing.gap / 2,
            srsHomeListBottomPadding(context),
          );
          final bool three = content >= _kSrsHomeThreeColumnMin;
          final List<Widget> statCards = <Widget>[
            if (s != null) ...<Widget>[
              _heatmap(s),
              ..._srsHomeDefaultDueCards(s, data),
            ],
          ];
          // 两栏时热力图（宽）跟在树下面，未来 7 天 / RWKV 此刻（窄）跟在详情下面，两栏高度大致平衡；
          // 三栏时两张统计卡自成一栏。
          Widget sideColumn(List<Widget> children) => SingleChildScrollView(
            // 侧栏各自滚动；不接主滚动控制器（主滚动归左栏的树）。
            primary: false,
            padding: columnPadding,
            child: FushiEntranceScope(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacing.gap,
                children: <Widget>[
                  for (int i = 0; i < children.length; i++)
                    FushiStaggeredEntrance(index: i, child: children[i]),
                ],
              ),
            ),
          );
          final Widget detail = AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.medium),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            layoutBuilder: _srsTopStackLayout,
            child: selected == null
                ? const SizedBox.shrink()
                : KeyedSubtree(
                    key: ValueKey<String>(
                      'srs-home-detail-pane-${selected.deck.id}',
                    ),
                    child: _detail(selected, byId),
                  ),
          );
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: side),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: tokens.spacing.gap,
              children: <Widget>[
                Expanded(
                  flex: three ? 10 : 11,
                  child: _tree(
                    rootId: null,
                    selectedId: selected?.deck.id,
                    header: _rootHeader(horizontal: true),
                    footer: <Widget>[
                      ..._pairedSection(),
                      if (!three && statCards.isNotEmpty) statCards.first,
                    ],
                    padding: columnPadding,
                    onOpen: (SrsDeckSummary d) => onSelect(d.deck.id),
                  ),
                ),
                Expanded(
                  flex: three ? 8 : 9,
                  child: sideColumn(<Widget>[
                    detail,
                    if (!three) ...statCards.skip(1),
                  ]),
                ),
                if (three) Expanded(flex: 7, child: sideColumn(statCards)),
              ],
            ),
          );
        },
      );
    }

    final EdgeInsets padding = EdgeInsets.fromLTRB(
      tokens.spacing.page,
      top,
      tokens.spacing.page,
      srsHomeListBottomPadding(context),
    );
    final SrsDeckSummary? focused = focus;
    final Widget body;
    if (focused == null) {
      body = _tree(
        rootId: null,
        header: _rootHeader(horizontal: false),
        footer: <Widget>[
          ..._pairedSection(),
          if (s != null)
            FushiInputMemo(
              key: const ValueKey<String>('srs-home-stats-memo'),
              inputs: <Object?>[
                s.reviewFigures,
                s.dueFigures,
                data.todayReview,
                data.rwkvPending,
              ],
              builder: (BuildContext context) => _SrsHomeStatsPair(
                key: const ValueKey<String>('srs-home-stats'),
                stats: s,
                data: data,
              ),
            ),
        ],
        padding: padding,
        onOpen: (SrsDeckSummary d) => onFocus(d.deck.id),
      );
    } else {
      final bool hasChildren = data.decks.any(
        (SrsDeckSummary d) => d.parentId == focused.deck.id,
      );
      body = _tree(
        rootId: focused.deck.id,
        header: <Widget>[
          _SrsDeckBreadcrumb(
            key: const ValueKey<String>('srs-home-breadcrumb'),
            deck: focused,
            byId: byId,
            onFocus: onFocus,
          ),
          _detail(focused, byId),
          if (hasChildren)
            _SrsHomeSectionHeader(
              key: const ValueKey<String>('srs-home-subdecks-header'),
              title: t.srs_home_subdecks_header,
            ),
        ],
        footer: const <Widget>[],
        padding: padding,
        onOpen: (SrsDeckSummary d) => onFocus(d.deck.id),
      );
    }
    // 进 / 出详情页带淡入淡出；新旧两层的列表同时在树上，见 [_srsHomeSwitchTransition]。
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      transitionBuilder: _srsHomeSwitchTransition,
      child: KeyedSubtree(
        key: ValueKey<String>('srs-home-${focused?.deck.id ?? '<root>'}'),
        child: body,
      ),
    );
  }
}

/// 区块小标题：「牌组 · 1501 张」/「子牌组」。
class _SrsHomeSectionHeader extends StatelessWidget {
  const _SrsHomeSectionHeader({super.key, required this.title, this.trailing});

  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color muted = FushiRoleColors.of(context).secondaryLabel;
    final String? more = trailing;
    if (shellRedesignActive(context)) {
      // 色块版式的分区标题（与书架 / 视频 / 音乐「最近添加」同一款）。
      return Padding(
        padding: EdgeInsetsDirectional.only(
          start: tokens.spacing.gap / 2,
          top: tokens.spacing.gap,
        ),
        child: FushiBlockSectionTitle(more == null ? title : '$title · $more'),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.gap,
        tokens.spacing.gap / 2,
        tokens.spacing.gap,
        0,
      ),
      child: Text(
        more == null ? title : '$title · $more',
        style: context.fushiType.labelLarge.copyWith(color: muted),
      ),
    );
  }
}

/// 今日计划条：「今天还剩 N 张」+「约 X 分钟 · 已完成 Y 张 · 连续 Z 天」+ 三色分段进度条 +
/// 图例 +「开始复习」。全部完成时换成完成态。
///
/// 「开始复习」复习第一个还有活的顶层牌组（与首页 dashboard 复习条同一口径，
/// [SrsDeckListData.firstRootWithWork]），多个顶层牌组有活时注明从哪个开始。
class _SrsTodayPlan extends StatelessWidget {
  const _SrsTodayPlan({
    super.key,
    required this.data,
    required this.stats,
    required this.horizontal,
    required this.onReview,
  });

  final SrsDeckListData data;
  final SrsHomeStats? stats;

  /// 宽屏：按钮在右上；手机：按钮整宽在下。
  final bool horizontal;
  final void Function(SrsDeckSummary deck) onReview;

  /// 卡上前景两套设计系统不成对：Apple 主文字色 + 强调色完成勾 / MD3 主容器上的
  /// 前景色（完成勾同色）。
  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    material: (BuildContext context) {
      final Color onCard = Theme.of(context).colorScheme.onPrimaryContainer;
      return _buildPlan(context, onCard: onCard, doneMark: onCard);
    },
    apple: (BuildContext context) {
      final FushiAppleColors palette = appleColorsOf(context);
      return _buildPlan(
        context,
        onCard: palette.label,
        doneMark: palette.accent,
      );
    },
  );

  Widget _buildPlan(
    BuildContext context, {
    required Color onCard,
    required Color doneMark,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ({Color fresh, Color learn, Color review}) colors = srsCountColors(
      context,
    );
    final int remaining = data.todayNew + data.todayLearn + data.todayReview;
    final bool pending = data.rwkvPending;
    final bool allDone = remaining == 0 && !pending;
    final SrsReviewCell review = SrsReviewCell.ofRoots(data.decks);
    final String? note = review.note;
    final SrsHomeStats? s = stats;
    final int? minutes = s?.minutesFor(remaining);
    final SrsDeckSummary? target = data.firstRootWithWork;
    final int rootsWithWork = data.decks
        .where((SrsDeckSummary d) => d.parentId == null && _srsDeckHasWork(d))
        .length;
    final TextStyle sub = context.fushiType.bodySmall.copyWith(
      color: onCard.withValues(alpha: 0.78),
    );

    // 还有卡要复习时不出大标题：剩余张数图例里已分项列出，再写一遍「今天还剩 N 张」是重复信息。
    final String? title = remaining > 0
        ? null
        : pending
        ? t.srs_home_meta_pending
        : review.emptyTitle(t.srs_home_all_done);
    final List<String> facts = <String>[
      if (minutes != null && !allDone) t.srs_home_minutes(n: minutes),
      if (s != null && s.doneToday > 0) t.srs_home_done_count(n: s.doneToday),
      if (s != null && s.streak > 0) t.srs_home_streak(n: s.streak),
    ];
    final Widget heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: tokens.spacing.gap / 4,
      children: <Widget>[
        if (title != null)
          Row(
            spacing: tokens.spacing.gap,
            children: <Widget>[
              if (allDone)
                FushiIcon(FushiIcons.check, size: 28, color: doneMark),
              Flexible(
                child: Text(
                  title,
                  key: const ValueKey<String>('srs-home-today-title'),
                  style: context.fushiType.headlineSmallEmphasized.copyWith(
                    color: onCard,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        if (facts.isNotEmpty) Text(facts.join(' · '), style: sub),
        if (note != null)
          Text(
            note,
            key: const ValueKey<String>('srs-home-today-review-note'),
            style: sub,
          ),
      ],
    );
    final Widget bar = _SrsTodayBar(
      done: s?.doneToday ?? (allDone ? 1 : 0),
      review: data.todayReview,
      learn: data.todayLearn,
      fresh: data.todayNew,
      doneColor: FushiRoleColors.of(context).accent,
      track: onCard.withValues(alpha: 0.14),
      colors: colors,
    );
    Widget legendItem(Color color, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: <Widget>[
        SizedBox.square(
          dimension: 8,
          child: DecoratedBox(
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
        Text(label, style: sub),
      ],
    );
    final Widget legend = Wrap(
      spacing: tokens.spacing.gap * 1.5,
      runSpacing: tokens.spacing.gap / 2,
      children: <Widget>[
        legendItem(
          colors.review,
          pending && data.todayReview == 0
              ? '${t.srs_home_meta_due(n: 0)} (${t.srs_home_meta_pending})'
              : _srsDueText(review),
        ),
        legendItem(colors.learn, t.srs_home_meta_learning(n: data.todayLearn)),
        legendItem(colors.fresh, t.srs_home_meta_new(n: data.todayNew)),
      ],
    );
    final SrsDeckSummary? go = target;
    final Widget? start = go == null
        ? null
        : FushiPressScale(
            child: FushiFilledButton.icon(
              key: const ValueKey<String>('srs-home-start'),
              size: FushiButtonSize.m,
              onPressed: () => onReview(go),
              icon: const FushiIcon(FushiIcons.play),
              label: Text(t.srs_home_start),
            ),
          );
    final Widget? from = go != null && rootsWithWork > 1
        ? Text(t.srs_home_start_from(name: go.deck.name), style: sub)
        : null;

    if (shellRedesignActive(context)) {
      return _SrsTodayPoster(
        remaining: remaining,
        pending: pending,
        allDone: allDone,
        title: title,
        minutes: minutes != null && !allDone
            ? t.srs_home_minutes(n: minutes)
            : null,
        startFrom: go != null && rootsWithWork > 1
            ? t.srs_home_start_from(name: go.deck.name)
            : null,
        data: data,
        review: review,
        stats: s,
        target: go,
        horizontal: horizontal,
      );
    }

    return FushiCard(
      tone: FushiCardTone.primary,
      pressScale: false,
      stateLayer: false,
      padding: EdgeInsets.all(tokens.spacing.page),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: tokens.spacing.gap * 1.5,
        children: <Widget>[
          if (horizontal)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacing.gap * 1.5,
              children: <Widget>[
                Expanded(child: heading),
                if (start != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    spacing: tokens.spacing.gap / 2,
                    children: <Widget>[start, ?from],
                  ),
              ],
            )
          else
            heading,
          if (!allDone || (s?.doneToday ?? 0) > 0) bar,
          if (!allDone) legend,
          if (!horizontal && start != null) ...<Widget>[
            start,
            if (from != null) Center(child: from),
          ],
        ],
      ),
    );
  }
}

/// 重设计外壳的今日计划（复习页首块）：按「从哪个牌组开始」取色的海报色块（与
/// 首页仪表盘复习块同色）。左上是事实 chip（约几分钟 / 多个顶层牌组有活时「从
/// 哪个开始」），右上是今日进度圆环（已完成 ÷ 已完成 + 剩余，中间带 %），正下方
/// 一行「已完成 N 张」点明圆环的含义；正中是今天还剩的张数大字（全部完成 / 准备
/// 中时换成状态大字），下面到期 / 学习中 / 新卡三个计数 chip；块底是近 7 天复习量
/// （[_SrsRecentReviews]，同一行被拉高时贴底，见 [HomePosterSpread]）。
///
/// 不画水印（用户 2026-11-13：被块裁掉半个字、压在内容上），也不放「开始复习」：
/// 页头主按钮（[FushiMastheadCtaButton]，同一口径 [SrsDeckListData.firstRootWithWork]）
/// 是这页唯一的开始入口；未来 7 天到期归牌组色块 / 窄屏的到期块，这里不再重复。
class _SrsTodayPoster extends StatelessWidget {
  const _SrsTodayPoster({
    required this.remaining,
    required this.pending,
    required this.allDone,
    required this.title,
    required this.minutes,
    required this.startFrom,
    required this.data,
    required this.review,
    required this.stats,
    required this.target,
    required this.horizontal,
  });

  final int remaining;
  final bool pending;
  final bool allDone;

  /// 没有剩余时的大字文案（「准备中」/「今天全部完成」/ 归零的原因）。
  final String? title;

  /// 「约 N 分钟」；算不出或全部完成时为 null。
  final String? minutes;

  /// 多个顶层牌组有活时「从「X」开始」；否则 null。
  final String? startFrom;
  final SrsDeckListData data;

  /// 全部顶层牌组合计的到期一格。
  final SrsReviewCell review;
  final SrsHomeStats? stats;

  /// 页头「开始复习」从哪个顶层牌组开始（取色用）；null = 今天没有活。
  final SrsDeckSummary? target;
  final bool horizontal;

  @override
  Widget build(BuildContext context) {
    final SrsDeckSummary? go = target;
    final FushiCoverBlockColors colors = fushiPosterColors(
      context,
      fushiPosterHue(go?.deck.id ?? 'srs-today'),
    );
    final int done = stats?.doneToday ?? 0;
    final int total = done + remaining;
    final double ratio = total == 0 ? (allDone ? 1 : 0) : done / total;
    final TextStyle base =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final TextStyle caption = FushiPosterText.caption
        .on(base)
        .copyWith(color: colors.onContainer.withValues(alpha: 0.85));
    final String? headline = title;
    final String? note = review.note;
    final Widget figure = headline != null
        ? Text(
            headline,
            key: const ValueKey<String>('srs-home-today-title'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style:
                (horizontal
                        ? FushiPosterText.display
                        : FushiPosterText.headline)
                    .on(base)
                    .copyWith(color: colors.accent),
          )
        : FushiPosterFigure(
            value: review.mark(remaining),
            unit: t.widget_settings_unit_cards,
            colors: colors,
            size: horizontal
                ? FushiPosterFigureSize.large
                : FushiPosterFigureSize.regular,
          );
    final List<String> facts = <String>[?minutes, ?startFrom];
    final String doneLabel = t.srs_home_done_count(n: done);
    final SrsHomeStats? s = stats;
    final List<Widget> top = <Widget>[
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: <Widget>[
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                FushiPosterChip(
                  colors: colors,
                  icon: FushiIcons.repeat,
                  label: t.stat_today,
                ),
                for (final String fact in facts)
                  FushiPosterChip(colors: colors, label: fact),
              ],
            ),
          ),
          Semantics(
            key: const ValueKey<String>('srs-home-today-ring'),
            container: true,
            label: '$doneLabel · ${_srsPercent(ratio)}',
            excludeSemantics: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: <Widget>[
                FushiPosterRing(
                  value: ratio,
                  colors: colors,
                  size: horizontal ? 72 : 60,
                ),
                Text(doneLabel, maxLines: 1, style: caption),
              ],
            ),
          ),
        ],
      ),
      figure,
      if (!allDone)
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            FushiPosterChip(
              colors: colors,
              solid: true,
              label: pending && data.todayReview == 0
                  ? '${t.srs_home_meta_due(n: 0)} '
                        '(${t.srs_home_meta_pending})'
                  : _srsDueText(review),
            ),
            FushiPosterChip(
              colors: colors,
              label: t.srs_home_meta_learning(n: data.todayLearn),
            ),
            FushiPosterChip(
              colors: colors,
              label: t.srs_home_meta_new(n: data.todayNew),
            ),
          ],
        ),
      if (note != null)
        Text(
          note,
          key: const ValueKey<String>('srs-home-today-review-note'),
          style: caption,
        ),
    ];
    return FushiPosterBlock(
      key: const ValueKey<String>('srs-home-today-poster'),
      watermark: '',
      colors: colors,
      // 块里没有点按目标（开始入口在页头），不随悬停抬升。
      hoverEnabled: false,
      // 同一行被「正在背」拉高时，近 7 天贴块底，空出来的高度落在大数字和它之间。
      stretchContent: true,
      child: HomePosterSpread(
        split: top.length,
        children: <Widget>[
          for (final Widget w in top)
            Align(alignment: AlignmentDirectional.centerStart, child: w),
          // 只在宽屏首行（与牌组色块同行拉齐）加：手机上一列竖排，没有空可填，
          // 加了只会把牌组树往下推。
          if (s != null && horizontal)
            _SrsRecentReviews(
              key: const ValueKey<String>('srs-home-today-recent'),
              stats: s,
              colors: colors,
            ),
        ],
      ),
    );
  }
}

/// 「今日」色块底部的近 7 天复习量：标题 + 日均、逐日柱（今天实色，悬停看当天次数）、
/// 星期刻度。数据是全部历史的 [SrsHomeStats.countsByDay]，纯 RWKV 牌组也有。
class _SrsRecentReviews extends StatelessWidget {
  const _SrsRecentReviews({
    super.key,
    required this.stats,
    required this.colors,
  });

  final SrsHomeStats stats;
  final FushiCoverBlockColors colors;

  @override
  Widget build(BuildContext context) {
    final TextStyle base =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final TextStyle caption = FushiPosterText.caption
        .on(base)
        .copyWith(color: colors.onContainer.withValues(alpha: 0.85));
    final TextStyle tick = FushiPosterText.badge
        .on(base)
        .copyWith(color: colors.onContainer.withValues(alpha: 0.7));
    final List<int> days = stats.recentCounts();
    final int last = days.length - 1;
    final int sum = days.fold<int>(0, (int a, int n) => a + n);
    final String average =
        '${t.srs_stats_avg_per_day} '
        '${days.isEmpty ? 0 : (sum / days.length).round()}';
    return Semantics(
      container: true,
      label:
          '${t.srs_stats_period_week} · '
          '${t.srs_stats_reviews_count(n: sum)} · $average',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: <Widget>[
          ExcludeSemantics(
            child: Row(
              spacing: 8,
              children: <Widget>[
                Expanded(
                  child: Text(
                    t.srs_stats_period_week,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: caption,
                  ),
                ),
                Text(average, maxLines: 1, style: caption),
              ],
            ),
          ),
          FushiPosterBars(
            values: days,
            colors: colors,
            highlightIndex: last,
            height: 56,
            labels: <String>[
              for (int i = 0; i < days.length; i++)
                '${_srsHomeDate(stats.today - last + i, DateFormat.MMMd)} · '
                    '${t.srs_stats_reviews_count(n: days[i])}',
            ],
          ),
          ExcludeSemantics(
            child: Row(
              spacing: 5,
              children: <Widget>[
                for (int i = 0; i < days.length; i++)
                  Expanded(
                    child: Text(
                      _srsForecastLabel(stats.today, i - last),
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      textAlign: TextAlign.center,
                      style: tick,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 今日计划条的分段进度条：今日已完成一段 + 剩余按到期 / 学习中 / 新卡三色分段，总长 = 已完成 + 剩余。
class _SrsTodayBar extends StatelessWidget {
  const _SrsTodayBar({
    required this.done,
    required this.review,
    required this.learn,
    required this.fresh,
    required this.doneColor,
    required this.track,
    required this.colors,
  });

  final int done;
  final int review;
  final int learn;
  final int fresh;
  final Color doneColor;
  final Color track;
  final ({Color fresh, Color learn, Color review}) colors;

  static const double _height = 10;
  static const double _gap = 2;

  @override
  Widget build(BuildContext context) {
    final List<(int, Color)> parts = <(int, Color)>[
      (done, doneColor),
      // 剩余三段用浅一档的同色，和「已完成」那段（实色）拉开层次。
      (review, colors.review.withValues(alpha: 0.45)),
      (learn, colors.learn.withValues(alpha: 0.45)),
      (fresh, colors.fresh.withValues(alpha: 0.45)),
    ];
    final int total = parts.fold<int>(0, (int a, (int, Color) p) => a + p.$1);
    final Duration duration = fushiMotionDuration(context, FushiMotion.long);
    return Semantics(
      label: t.srs_home_done_count(n: done),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_height / 2),
        child: SizedBox(
          height: _height,
          child: DecoratedBox(
            decoration: BoxDecoration(color: track),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) {
                final int shown = parts
                    .where(((int, Color) p) => p.$1 > 0)
                    .length;
                // 段间距只加在「后面还有非空段」的段上，最后一段不带，免得总宽溢出。
                final int lastShown = parts.lastIndexWhere(
                  ((int, Color) p) => p.$1 > 0,
                );
                final double room = math.max(
                  0,
                  box.maxWidth - math.max(0, shown - 1) * _gap,
                );
                return Row(
                  children: <Widget>[
                    for (int i = 0; i < parts.length; i++)
                      AnimatedContainer(
                        duration: duration,
                        curve: FushiMotion.enter,
                        width: total == 0 ? 0 : room * parts[i].$1 / total,
                        margin: EdgeInsetsDirectional.only(
                          end: parts[i].$1 > 0 && i < lastShown ? _gap : 0,
                        ),
                        color: parts[i].$2,
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 牌组行的细进度条（今天的完成度，口径见 [srsTodayProgress]）。
class _SrsDeckProgress extends StatelessWidget {
  const _SrsDeckProgress({super.key, required this.value});

  static const double _height = 4;

  final double value;

  /// 轨道色两套设计系统不成对：Apple 三级填充 / MD3 最高容器色。
  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    material: (BuildContext context) => _buildBar(
      context,
      track: Theme.of(context).colorScheme.surfaceContainerHighest,
    ),
    apple: (BuildContext context) =>
        _buildBar(context, track: appleColorsOf(context).tertiaryFill),
  );

  Widget _buildBar(BuildContext context, {required Color track}) {
    final Color fill = FushiRoleColors.of(context).accent;
    return ClipRRect(
      borderRadius: BorderRadius.circular(_height / 2),
      child: SizedBox(
        height: _height,
        child: DecoratedBox(
          decoration: BoxDecoration(color: track),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0, end: value.clamp(0, 1)),
              duration: fushiMotionDuration(context, FushiMotion.long),
              curve: FushiMotion.enter,
              builder: (BuildContext context, double f, Widget? _) =>
                  FractionallySizedBox(
                    widthFactor: f,
                    heightFactor: 1,
                    child: ColoredBox(color: fill),
                  ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 行尾的小号 tonal 播放按钮：直接复习这个牌组。
class _SrsDeckPlayButton extends StatelessWidget {
  const _SrsDeckPlayButton({super.key, required this.onTap});

  final VoidCallback onTap;

  /// 两套设计系统的 tonal 配色不成对：Apple 强调色 + 15% 着色底 / MD3 次容器。
  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    material: (BuildContext context) {
      final ColorScheme scheme = Theme.of(context).colorScheme;
      return _buildButton(
        ink: scheme.onSecondaryContainer,
        fill: scheme.secondaryContainer,
      );
    },
    apple: (BuildContext context) {
      final Color accent = appleColorsOf(context).accent;
      return _buildButton(ink: accent, fill: accent.withValues(alpha: 0.15));
    },
  );

  Widget _buildButton({required Color ink, required Color fill}) {
    return FushiPressScale(
      child: FushiIconButton(
        icon: FushiIcons.play,
        tooltip: t.srs_home_review_deck,
        backgroundColor: fill,
        enabledColor: ink,
        size: 20,
        onTap: onTap,
      ),
    );
  }
}

/// M3E 形状徽章（Apple：圆角方块）。
class _SrsDeckBadge extends StatelessWidget {
  const _SrsDeckBadge({
    required this.shape,
    required this.size,
    required this.label,
    this.done = false,
    this.fill,
    this.ink,
  });

  final RoundedPolygon shape;
  final double size;

  /// 色块里的徽章：底色 / 字色取块的配色（不传 = 主题色）。
  final Color? fill;
  final Color? ink;

  /// 徽章里的字（牌组名首字）。
  final String label;

  /// 今天这里没事做了：徽章换成弱化色。
  final bool done;

  /// 两套设计系统的徽章不成对：Apple 圆角方块 + 强调色着色 / MD3 M3E 形状 + 主容器
  /// （做完了换弱化色）。块里的徽章传了 [fill] / [ink] 时两套都用块的配色。
  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    material: (BuildContext context) {
      final ColorScheme scheme = Theme.of(context).colorScheme;
      return _buildBadge(
        context,
        fill:
            fill ??
            (done ? scheme.surfaceContainerHighest : scheme.primaryContainer),
        ink:
            ink ?? (done ? scheme.onSurfaceVariant : scheme.onPrimaryContainer),
        border: MaterialShapeBorder(shape: shape),
      );
    },
    apple: (BuildContext context) {
      final Color accent = appleColorsOf(context).accent;
      return _buildBadge(
        context,
        fill: fill ?? accent.withValues(alpha: done ? 0.08 : 0.18),
        ink: ink ?? accent,
        border: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(size / 4),
        ),
      );
    },
  );

  Widget _buildBadge(
    BuildContext context, {
    required Color fill,
    required Color ink,
    required ShapeBorder border,
  }) {
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: ShapeDecoration(color: fill, shape: border),
          child: Center(
            child: Text(
              label,
              style:
                  (size >= 48
                          ? context.fushiType.titleLargeEmphasized
                          : context.fushiType.titleSmallEmphasized)
                      .copyWith(color: ink, height: 1),
            ),
          ),
        ),
      ),
    );
  }
}

/// 选中牌组的详情（宽屏右栏 / 手机详情页）：形状徽章 + 名字 + 张数统计、未来 7 天到期柱状图、
/// 保持率，按钮「复习这个牌组」「浏览卡片」「选项」。
class _SrsDeckDetail extends StatelessWidget {
  const _SrsDeckDetail({
    super.key,
    required this.deck,
    required this.detail,
    required this.today,
    required this.shape,
    required this.isDefault,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onReview,
    required this.onAction,
  });

  final SrsDeckSummary deck;

  /// 该牌组（含子牌组）的统计；统计还没读完时为 null（图表处留位）。
  final SrsHomeDeckDetail? detail;

  /// 统计日序号（预测图横轴）；统计还没读完时为 null。
  final int? today;
  final RoundedPolygon shape;
  final bool isDefault;
  final bool canMoveUp;
  final bool canMoveDown;
  final void Function(SrsDeckSummary deck) onReview;
  final void Function(SrsDeckSummary deck, _DeckAction action) onAction;

  @override
  Widget build(BuildContext context) {
    if (shellRedesignActive(context)) {
      return _SrsDeckPoster(
        deck: deck,
        detail: detail,
        today: today,
        shape: shape,
        isDefault: isDefault,
        canMoveUp: canMoveUp,
        canMoveDown: canMoveDown,
        onReview: onReview,
        onAction: onAction,
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color muted = FushiRoleColors.of(context).secondaryLabel;
    final TextStyle small = context.fushiType.bodySmall.copyWith(color: muted);
    final SrsHomeDeckDetail? d = detail;
    final int? day = today;
    final bool work = _srsDeckHasWork(deck);
    // 纯 RWKV 的牌组没有到期日预测（恒为空），不画那张图，改画「RWKV 此刻」。
    final bool showForecast = d == null || d.showsForecast;
    final List<int>? forecast = d?.forecast;
    final SrsRwkvNow? rwkvNow = d?.rwkvNow;

    final Widget head = Row(
      spacing: tokens.spacing.gap * 1.5,
      children: <Widget>[
        _SrsDeckBadge(
          shape: shape,
          size: 52,
          label: _srsDeckInitial(deck),
          done: !work,
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: 2,
            children: <Widget>[
              FushiTooltip(
                message: deck.fullName,
                child: Text(
                  deck.deck.name,
                  key: ValueKey<String>('srs-home-detail-name-${deck.deck.id}'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.titleLargeEmphasized,
                ),
              ),
              Text(
                d == null
                    ? t.srs_home_deck_cards(n: deck.totalCards)
                    : t.srs_home_deck_card_counts(
                        n: deck.totalCards,
                        fresh: d.newCards,
                        mature: d.matureCards,
                      ),
                style: small,
              ),
              Text(_srsDeckMeta(deck), style: small),
              if (SrsReviewCell.ofDeck(deck).note case final String note)
                Text(
                  note,
                  key: const ValueKey<String>('srs-home-detail-review-note'),
                  style: small,
                ),
            ],
          ),
        ),
      ],
    );

    final Widget chart = forecast == null || day == null
        ? const SizedBox(height: _SrsForecastChart.height)
        : _SrsForecastChart(values: forecast, today: day);

    final Widget actions = Wrap(
      spacing: tokens.spacing.gap,
      runSpacing: tokens.spacing.gap,
      children: <Widget>[
        FushiPressScale(
          child: FushiFilledButton.icon(
            key: const ValueKey<String>('srs-home-detail-review'),
            onPressed: work ? () => onReview(deck) : null,
            icon: const FushiIcon(FushiIcons.play),
            label: Text(t.srs_home_review_deck),
          ),
        ),
        FushiPressScale(
          child: FushiFilledButton.tonalIcon(
            key: const ValueKey<String>('srs-home-detail-browse'),
            onPressed: () => onAction(deck, _DeckAction.browse),
            icon: const FushiIcon(FushiIcons.search),
            label: Text(t.srs_home_browse_cards),
          ),
        ),
        Builder(
          builder: (BuildContext anchor) {
            void open() => unawaited(
              _showDeckMenu(
                anchor,
                deck: deck,
                isDefault: isDefault,
                canMoveUp: canMoveUp,
                canMoveDown: canMoveDown,
                onAction: onAction,
              ),
            );
            return FushiMenuPressHold(
              onOpen: open,
              child: FushiPressScale(
                child: FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>('srs-home-detail-options'),
                  onPressed: open,
                  icon: const FushiIcon(FushiIcons.settings),
                  label: Text(t.srs_home_deck_options),
                ),
              ),
            );
          },
        ),
      ],
    );

    final double? retention = d?.retention;
    final double? target = d?.desiredRetention;
    final Widget retentionCard = FushiCard(
      key: const ValueKey<String>('srs-home-detail-retention'),
      pressScale: false,
      stateLayer: false,
      padding: EdgeInsets.all(tokens.spacing.page),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: tokens.spacing.gap / 2,
        children: <Widget>[
          Text(t.srs_home_retention_title, style: small),
          if (d == null)
            const SizedBox(height: 32)
          else if (retention == null)
            Text(t.srs_home_retention_none, style: small)
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: tokens.spacing.gap * 1.5,
              children: <Widget>[
                Text(
                  _srsPercent(retention),
                  style: context.fushiType.headlineMediumEmphasized.copyWith(
                    height: 1,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
                Flexible(
                  child: Text(
                    t.srs_home_retention_detail(
                      target: target == null ? '—' : _srsPercent(target),
                      n: d.reviewsRecent,
                    ),
                    style: small,
                  ),
                ),
              ],
            ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: tokens.spacing.gap * 1.5,
      children: <Widget>[
        FushiCard(
          pressScale: false,
          stateLayer: false,
          padding: EdgeInsets.all(tokens.spacing.page),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: tokens.spacing.gap,
            children: <Widget>[
              head,
              SizedBox(height: tokens.spacing.gap / 2),
              if (showForecast) ...<Widget>[
                Text(t.srs_home_forecast_title, style: small),
                chart,
                if (forecast != null && forecast.length > 1)
                  Text(
                    t.srs_home_forecast_tomorrow(n: forecast[1]),
                    style: small,
                  ),
              ],
              if (rwkvNow != null) ...<Widget>[
                Text(t.srs_stats_rwkv_now_title, style: small),
                _SrsRwkvNowView(
                  key: const ValueKey<String>('srs-home-detail-rwkv'),
                  now: rwkvNow,
                  target: d?.desiredRetention,
                  queued: srsHomeRwkvQueued(
                    reviewCount: deck.reviewCount,
                    hasDueDateCards: d?.hasDueDateCards ?? true,
                    rwkvPending: deck.rwkvPending,
                  ),
                ),
              ],
              SizedBox(height: tokens.spacing.gap / 2),
              actions,
            ],
          ),
        ),
        retentionCard,
      ],
    );
  }
}

/// 重设计外壳的牌组详情（宽屏首行中间那块 / 手机牌组详情页）：按牌组 id 取色的
/// 海报色块，信息与 [_SrsDeckDetail] 的卡片形态一一对应——形状徽章 + 名字 + 张数
/// 统计；保持率大字（原来孤零零的「保持率」小卡并进来）；未来 7 天逐日到期的小柱
/// （悬停看当天张数）+「明天 N 张」；按钮「复习这个牌组」「浏览卡片」「选项」，
/// 配色取块自己的取色方案。不画水印。
class _SrsDeckPoster extends StatelessWidget {
  const _SrsDeckPoster({
    required this.deck,
    required this.detail,
    required this.today,
    required this.shape,
    required this.isDefault,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onReview,
    required this.onAction,
  });

  final SrsDeckSummary deck;
  final SrsHomeDeckDetail? detail;
  final int? today;
  final RoundedPolygon shape;
  final bool isDefault;
  final bool canMoveUp;
  final bool canMoveDown;
  final void Function(SrsDeckSummary deck) onReview;
  final void Function(SrsDeckSummary deck, _DeckAction action) onAction;

  @override
  Widget build(BuildContext context) {
    // 与牌组树里这个牌组的色块同色（[_srsDeckBandColors]，按牌组全名取色相）。
    final FushiCoverBlockColors colors = _srsDeckBandColors(context, deck);
    final TextStyle base =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final TextStyle caption = FushiPosterText.caption
        .on(base)
        .copyWith(color: colors.onContainer.withValues(alpha: 0.85));
    final TextStyle tick = FushiPosterText.badge
        .on(base)
        .copyWith(color: colors.onContainer.withValues(alpha: 0.7));
    final SrsHomeDeckDetail? d = detail;
    final int? day = today;
    final bool work = _srsDeckHasWork(deck);
    final List<int>? days = d?.forecast;
    final double? retention = d?.retention;
    final double? target = d?.desiredRetention;
    // 纯 RWKV 的牌组没有到期日预测（恒为空），不画那排柱，改画「RWKV 此刻」。
    final bool showForecast = d == null || d.showsForecast;
    final SrsRwkvNow? rwkvNow = d?.rwkvNow;

    final Widget head = Row(
      spacing: 14,
      children: <Widget>[
        _SrsDeckBadge(
          shape: shape,
          size: 52,
          label: _srsDeckInitial(deck),
          fill: colors.accent,
          ink: colors.container,
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: 2,
            children: <Widget>[
              FushiTooltip(
                message: deck.fullName,
                child: Text(
                  deck.deck.name,
                  key: ValueKey<String>('srs-home-detail-name-${deck.deck.id}'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: FushiPosterText.name
                      .on(base)
                      .copyWith(color: colors.onContainer),
                ),
              ),
              Text(
                d == null
                    ? t.srs_home_deck_cards(n: deck.totalCards)
                    : t.srs_home_deck_card_counts(
                        n: deck.totalCards,
                        fresh: d.newCards,
                        mature: d.matureCards,
                      ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: caption,
              ),
              Text(
                _srsDeckMeta(deck),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: caption,
              ),
              if (SrsReviewCell.ofDeck(deck).note case final String note)
                Text(
                  note,
                  key: const ValueKey<String>('srs-home-detail-review-note'),
                  style: caption,
                ),
            ],
          ),
        ),
      ],
    );

    final Widget retentionPart;
    if (d == null) {
      retentionPart = const SizedBox(height: 56);
    } else if (retention == null) {
      retentionPart = Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          FushiPosterChip(colors: colors, label: t.srs_home_retention_title),
          Text(t.srs_home_retention_none, style: caption),
        ],
      );
    } else {
      retentionPart = Semantics(
        container: true,
        label: '${t.srs_home_retention_title} ${_srsPercent(retention)}',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: <Widget>[
            ExcludeSemantics(
              child: FushiPosterFigure(
                value: _srsPercent(retention),
                unit: t.srs_home_retention_title,
                colors: colors,
                size: FushiPosterFigureSize.compact,
              ),
            ),
            Text(
              t.srs_home_retention_detail(
                target: target == null ? '—' : _srsPercent(target),
                n: d.reviewsRecent,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: caption,
            ),
          ],
        ),
      );
    }

    final Widget forecastPart;
    if (days == null || day == null || days.isEmpty) {
      forecastPart = const SizedBox(height: 46);
    } else {
      forecastPart = Semantics(
        container: true,
        label: days.length > 1
            ? '${t.srs_home_forecast_title} · '
                  '${t.srs_home_forecast_tomorrow(n: days[1])}'
            : t.srs_home_forecast_title,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: <Widget>[
            ExcludeSemantics(
              child: Row(
                spacing: 8,
                children: <Widget>[
                  Expanded(
                    child: Text(
                      t.srs_home_forecast_title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: caption,
                    ),
                  ),
                  if (days.length > 1)
                    Text(
                      t.srs_home_forecast_tomorrow(n: days[1]),
                      maxLines: 1,
                      style: caption,
                    ),
                ],
              ),
            ),
            FushiPosterBars(
              values: days,
              colors: colors,
              labels: <String>[
                for (int i = 0; i < days.length; i++)
                  '${_srsForecastTitle(day, i)} · '
                      '${t.srs_home_deck_cards(n: days[i])}',
              ],
            ),
            ExcludeSemantics(
              child: Row(
                spacing: 5,
                children: <Widget>[
                  for (int i = 0; i < days.length; i++)
                    Expanded(
                      child: Text(
                        _srsForecastLabel(day, i),
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        textAlign: TextAlign.center,
                        style: tick,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final Widget actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        FushiPressScale(
          child: FushiFilledButton.icon(
            key: const ValueKey<String>('srs-home-detail-review'),
            style: fushiPosterButtonStyle(colors),
            onPressed: work ? () => onReview(deck) : null,
            icon: const FushiIcon(FushiIcons.play),
            label: Text(t.srs_home_review_deck),
          ),
        ),
        FushiPressScale(
          child: FushiFilledButton.tonalIcon(
            key: const ValueKey<String>('srs-home-detail-browse'),
            style: fushiPosterButtonStyle(colors, tonal: true),
            onPressed: () => onAction(deck, _DeckAction.browse),
            icon: const FushiIcon(FushiIcons.search),
            label: Text(t.srs_home_browse_cards),
          ),
        ),
        Builder(
          builder: (BuildContext anchor) {
            void open() => unawaited(
              _showDeckMenu(
                anchor,
                deck: deck,
                isDefault: isDefault,
                canMoveUp: canMoveUp,
                canMoveDown: canMoveDown,
                onAction: onAction,
              ),
            );
            return FushiMenuPressHold(
              onOpen: open,
              child: FushiPressScale(
                child: FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>('srs-home-detail-options'),
                  style: fushiPosterButtonStyle(colors, tonal: true),
                  onPressed: open,
                  icon: const FushiIcon(FushiIcons.settings),
                  label: Text(t.srs_home_deck_options),
                ),
              ),
            );
          },
        ),
      ],
    );

    return FushiPosterBlock(
      key: const ValueKey<String>('srs-home-deck-poster'),
      watermark: '',
      colors: colors,
      // 块里有自己的按钮，整块不是点按目标，不随悬停抬升。
      hoverEnabled: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 16,
        children: <Widget>[
          head,
          KeyedSubtree(
            key: const ValueKey<String>('srs-home-detail-retention'),
            child: retentionPart,
          ),
          if (showForecast) forecastPart,
          if (rwkvNow != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: <Widget>[
                Text(t.srs_stats_rwkv_now_title, style: caption),
                _SrsRwkvNowView(
                  key: const ValueKey<String>('srs-home-detail-rwkv'),
                  now: rwkvNow,
                  target: target,
                  queued: srsHomeRwkvQueued(
                    reviewCount: deck.reviewCount,
                    hasDueDateCards: d?.hasDueDateCards ?? true,
                    rwkvPending: deck.rwkvPending,
                  ),
                  poster: colors,
                ),
              ],
            ),
          actions,
        ],
      ),
    );
  }
}

/// 未来几天逐日到期的小柱状图（复用统计页的 [SrsBarChart]：点按 / 悬停看当天张数）。
class _SrsForecastChart extends StatelessWidget {
  const _SrsForecastChart({required this.values, required this.today});

  static const double height = 120;

  /// 第 0 天 = 今天（含已逾期）。
  final List<int> values;
  final int today;

  @override
  Widget build(BuildContext context) {
    final SrsStatColors colors = SrsStatColors.of(context);
    return SrsBarChart(
      height: height,
      showTotalInTooltip: false,
      bars: <SrsBarDatum>[
        for (int i = 0; i < values.length; i++)
          SrsBarDatum(
            label: _srsForecastLabel(today, i),
            title: _srsForecastTitle(today, i),
            values: <int>[values[i]],
          ),
      ],
      series: <SrsChartSeries>[
        SrsChartSeries(t.srs_home_forecast_title, colors.young),
      ],
      scaleOf: statCountAxisScale,
      valueText: (int v) => '$v',
    );
  }
}

/// 复习热力图卡：「连续 N 天 · 最长 M 天」+ 统计页同款日历热力图。
class _SrsHeatmapCard extends ConsumerWidget {
  const _SrsHeatmapCard({super.key, required this.stats, this.totals = false});

  final SrsHomeStats stats;

  /// 色块底部加累计统计（[_SrsStudyTotals]）：只有宽屏首行（与牌组色块同行拉齐、
  /// 有空可填）给 true；手机树下的那张不加，免得把页面拉长。
  final bool totals;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget heatmap = SrsCalendarHeatmap(
      countsByDay: stats.countsByDay,
      today: stats.today,
      calendar: ref.watch(activeStatCalendarProvider),
      dayLabel: (int day) => _srsHomeDate(day, DateFormat.yMd),
      monthLabel: (int day) => _srsHomeDate(day, DateFormat.MMM),
    );
    if (shellRedesignActive(context)) {
      // 「连续天数」色块：连续天数大字 + 最长连续 + 统计页同款热力图。不画水印
      // （用户 2026-11-13：裁成半个字、压在内容上）。
      final FushiCoverBlockColors colors = fushiPosterColors(
        context,
        fushiPosterHue('srs-home-heatmap'),
      );
      final TextStyle base =
          Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
      final List<Widget> top = <Widget>[
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FushiPosterChip(
            colors: colors,
            icon: FushiIcons.streak,
            label: t.stat_streak,
          ),
        ),
        Semantics(
          label: t.srs_home_streak_longest(
            n: stats.streak,
            m: stats.longestStreak,
          ),
          excludeSemantics: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: 12,
            children: <Widget>[
              FushiPosterFigure(
                value: '${stats.streak}',
                unit: t.widget_label_streak_days,
                colors: colors,
                size: FushiPosterFigureSize.compact,
              ),
              Expanded(
                child: Text(
                  '${t.srs_stats_streak_longest} · '
                  '${stats.longestStreak} ${t.widget_label_streak_days}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: FushiPosterText.caption
                      .on(base)
                      .copyWith(
                        color: colors.onContainer.withValues(alpha: 0.85),
                      ),
                ),
              ),
            ],
          ),
        ),
        heatmap,
      ];
      // 同一行被「正在背」拉高时，累计统计贴块底，空出来的高度落在热力图和它之间。
      return FushiPosterBlock(
        watermark: '',
        colors: colors,
        hoverEnabled: false,
        stretchContent: true,
        child: HomePosterSpread(
          split: top.length,
          children: <Widget>[
            ...top,
            if (totals)
              _SrsStudyTotals(
                key: const ValueKey<String>('srs-home-heatmap-totals'),
                stats: stats,
                colors: colors,
              ),
          ],
        ),
      );
    }
    return FushiHoverLift(
      builder: (BuildContext context, bool _) => FushiCard(
        pressScale: false,
        stateLayer: false,
        padding: EdgeInsets.all(tokens.spacing.page),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            Text(
              t.srs_home_streak_longest(
                n: stats.streak,
                m: stats.longestStreak,
              ),
              style: context.fushiType.titleSmallEmphasized,
            ),
            heatmap,
          ],
        ),
      ),
    );
  }
}

/// 「连续天数」色块底部的累计统计：学习天数 / 复习量 / 学习日日均（全部历史，与统计页
/// 「复习量」同一套标签）。
class _SrsStudyTotals extends StatelessWidget {
  const _SrsStudyTotals({super.key, required this.stats, required this.colors});

  final SrsHomeStats stats;
  final FushiCoverBlockColors colors;

  @override
  Widget build(BuildContext context) {
    final TextStyle base =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final TextStyle value = FushiPosterText.name
        .on(base)
        .copyWith(
          color: colors.accent,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        );
    final TextStyle caption = FushiPosterText.caption
        .on(base)
        .copyWith(color: colors.onContainer.withValues(alpha: 0.85));
    final NumberFormat number = NumberFormat.decimalPattern(
      LocaleSettings.currentLocale.languageTag,
    );
    final int studied = stats.studiedDays;
    final int total = stats.totalReviews;
    final List<(String, String)> items = <(String, String)>[
      (t.srs_stats_calendar_days_studied, t.srs_stats_days(n: studied)),
      (t.srs_stats_reviews_title, number.format(total)),
      (
        t.srs_stats_avg_studied_day,
        studied == 0 ? '—' : number.format((total / studied).round()),
      ),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: <Widget>[
        for (final (String label, String text) in items)
          Expanded(
            child: Semantics(
              container: true,
              label: '$label $text',
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: <Widget>[
                  Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: value,
                  ),
                  Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: caption,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 全库未来 7 天到期卡：柱状图 + 「明天 N 张」。
class _SrsForecastCard extends StatelessWidget {
  const _SrsForecastCard({super.key, required this.stats});

  final SrsHomeStats stats;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color muted = FushiRoleColors.of(context).secondaryLabel;
    final List<int> forecast = stats.forecast;
    if (shellRedesignActive(context)) {
      // 全库未来 7 天（只在窄屏根层出现；宽屏由牌组色块带这张图，不重复）：
      // 「明日到期」大字 + 逐日柱状图（点按 / 悬停看张数）。不画水印。
      final FushiCoverBlockColors colors = fushiPosterColors(
        context,
        fushiPosterHue('srs-home-forecast'),
      );
      return FushiPosterBlock(
        watermark: '',
        colors: colors,
        hoverEnabled: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: <Widget>[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FushiPosterChip(
                colors: colors,
                icon: FushiIcons.calendar,
                label: t.srs_home_forecast_title,
              ),
            ),
            if (forecast.length > 1)
              Semantics(
                label: t.srs_home_forecast_tomorrow(n: forecast[1]),
                child: ExcludeSemantics(
                  child: FushiPosterFigure(
                    value: '${forecast[1]}',
                    unit: t.widget_label_due_tomorrow,
                    colors: colors,
                    size: FushiPosterFigureSize.compact,
                  ),
                ),
              ),
            if (forecast.isNotEmpty)
              _SrsForecastChart(values: forecast, today: stats.today),
          ],
        ),
      );
    }
    return FushiHoverLift(
      builder: (BuildContext context, bool _) => FushiCard(
        pressScale: false,
        stateLayer: false,
        padding: EdgeInsets.all(tokens.spacing.page),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            Text(
              t.srs_home_forecast_title,
              style: context.fushiType.titleSmallEmphasized,
            ),
            if (forecast.isNotEmpty)
              _SrsForecastChart(values: forecast, today: stats.today),
            if (forecast.length > 1)
              Text(
                t.srs_home_forecast_tomorrow(n: forecast[1]),
                style: context.fushiType.bodySmall.copyWith(color: muted),
              ),
          ],
        ),
      ),
    );
  }
}

/// 手机树下的两张小卡：热力图 + 未来 7 天，一律上下排（用户 2026-11-06：窄屏并排时
/// 热力图只剩三个月、到期图横轴挤掉一半星期，两张都读不清）。
class _SrsHomeStatsPair extends StatelessWidget {
  const _SrsHomeStatsPair({super.key, required this.stats, required this.data});

  final SrsHomeStats stats;

  /// 全库牌组计数（「RWKV 此刻」与头部「N 到期」对账用）。
  final SrsDeckListData data;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        _SrsHeatmapCard(
          key: const ValueKey<String>('srs-home-heatmap'),
          stats: stats,
        ),
        ..._srsHomeDefaultDueCards(stats, data),
      ],
    );
  }
}

/// 面包屑：全部牌组 › 祖先… › 当前。点哪一级回到哪一级（手机详情页）。
class _SrsDeckBreadcrumb extends StatelessWidget {
  const _SrsDeckBreadcrumb({
    super.key,
    required this.deck,
    required this.byId,
    required this.onFocus,
  });

  final SrsDeckSummary deck;
  final Map<String, SrsDeckSummary> byId;
  final ValueChanged<String?> onFocus;

  @override
  Widget build(BuildContext context) {
    final List<SrsDeckSummary> chain = <SrsDeckSummary>[deck];
    String? p = deck.parentId;
    int guard = 0;
    while (p != null && guard++ < 64) {
      final SrsDeckSummary? parent = byId[p];
      if (parent == null) break;
      chain.insert(0, parent);
      p = parent.parentId;
    }
    final Color muted = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget sep() => FushiIcon(FushiIcons.chevronRight, size: 16, color: muted);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 2,
      runSpacing: 2,
      children: <Widget>[
        FushiTextButton(
          key: const ValueKey<String>('srs-home-crumb-root'),
          onPressed: () => onFocus(null),
          child: Text(t.srs_home_all_decks),
        ),
        for (final SrsDeckSummary d in chain) ...<Widget>[
          sep(),
          if (identical(d, deck))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                d.deck.name,
                style: context.fushiType.labelLargeEmphasized,
              ),
            )
          else
            FushiTextButton(
              key: ValueKey<String>('srs-home-crumb-${d.deck.id}'),
              onPressed: () => onFocus(d.deck.id),
              child: Text(d.deck.name),
            ),
        ],
      ],
    );
  }
}

/// 牌组菜单项（牌组行、详情面板「选项」共用一份）。
///
/// [details]：第一项放「牌组详情」（牌组行的菜单；有活的行点行是复习，看详情走这里）。
List<PopupMenuEntry<_DeckAction>> _deckMenuItems({
  required bool isDefault,
  required bool canMoveUp,
  required bool canMoveDown,
  bool remote = false,
  bool details = false,
}) => <PopupMenuEntry<_DeckAction>>[
  if (details)
    PopupMenuItem<_DeckAction>(
      key: const ValueKey<String>('srs-deck-menu-details'),
      value: _DeckAction.details,
      child: Text(t.srs_deck_details),
    ),
  ..._deckActionMenuItems(
    isDefault: isDefault,
    canMoveUp: canMoveUp,
    canMoveDown: canMoveDown,
    remote: remote,
  ),
];

List<PopupMenuEntry<_DeckAction>> _deckActionMenuItems({
  required bool isDefault,
  required bool canMoveUp,
  required bool canMoveDown,
  required bool remote,
}) => remote
    // 已配对设备上的牌组：只有在主机库上能做、且不改牌组结构的几项（改名 / 移动 / 删除留给主机自己）。
    ? <PopupMenuEntry<_DeckAction>>[
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.customStudy,
          child: Text(t.srs_custom_study_title),
        ),
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.browse,
          child: Text(t.srs_deck_browse_cards),
        ),
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.settings,
          child: Text(t.srs_deck_settings),
        ),
      ]
    : <PopupMenuEntry<_DeckAction>>[
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.customStudy,
          child: Text(t.srs_custom_study_title),
        ),
        // 默认牌组同样可用：批量移动 / 删除错导的卡从这里进（反馈 SSfSHb5JNt）。
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.browse,
          child: Text(t.srs_deck_browse_cards),
        ),
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.addChild,
          child: Text(t.srs_deck_new_child),
        ),
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.rename,
          child: Text(t.srs_deck_rename),
        ),
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.move,
          child: Text(t.srs_deck_move),
        ),
        if (canMoveUp)
          PopupMenuItem<_DeckAction>(
            value: _DeckAction.moveUp,
            child: Text(t.srs_deck_move_up),
          ),
        if (canMoveDown)
          PopupMenuItem<_DeckAction>(
            value: _DeckAction.moveDown,
            child: Text(t.srs_deck_move_down),
          ),
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.settings,
          child: Text(t.srs_deck_settings),
        ),
        PopupMenuItem<_DeckAction>(
          value: _DeckAction.fillWordAudio,
          child: Text(t.srs_word_audio_backfill_title),
        ),
        // 只导出这个牌组的子树（拍板台 5h2vW-kVi3）；整库导出仍在牌组列表 ⋯「导出（.apkg）」。
        PopupMenuItem<_DeckAction>(
          key: const ValueKey<String>('srs-deck-menu-export'),
          value: _DeckAction.export,
          child: Text(t.srs_deck_export),
        ),
        if (!isDefault)
          PopupMenuItem<_DeckAction>(
            value: _DeckAction.delete,
            child: Text(t.srs_deck_delete),
          ),
      ];

/// 在 [anchorContext] 的位置弹出牌组菜单，选中后交给 [onAction]。
///
/// 右键经 [contextMenuInvoker] 同步派发到这里时，菜单贴着按下点弹出（M3 / 桌面右键
/// 菜单的约定，反馈 Ne6WHI9TYE）；长按 / 菜单键 / 「选项」按钮没有按下坐标，贴在
/// [anchorContext] 的右端。
///
/// [onDetails] 非 null 时菜单第一项是「牌组详情」，选它调 [onDetails]（不经 [onAction]）。
Future<void> _showDeckMenu(
  BuildContext anchorContext, {
  required SrsDeckSummary deck,
  required bool isDefault,
  required bool canMoveUp,
  required bool canMoveDown,
  required void Function(SrsDeckSummary deck, _DeckAction action) onAction,
  bool remote = false,
  VoidCallback? onDetails,
}) async {
  // 必须在第一个 await 之前读：只在右键回调同步执行期间非空。
  final Offset? pointer = activeContextMenuAnchor;
  // 右键 = 按下点；否则锚在行的右缘。换算到菜单路由的 Overlay 由 showFushiMenu
  // 做（全局 UI 缩放下 Overlay 与窗口坐标不同尺度，BUG-781 同族）。
  final PopupMenuPositionBuilder position = pointer != null
      ? fushiMenuPointerPosition(pointer)
      : fushiMenuAnchorPosition(
          anchorContext,
          rect: (Size size) => Rect.fromLTWH(size.width, 0, 0, size.height),
        );
  Future<_DeckAction?> show(List<PopupMenuEntry<_DeckAction>> items) =>
      showFushiMenu<_DeckAction>(
        context: anchorContext,
        positionBuilder: position,
        semanticLabel: t.srs_deck_menu,
        items: items,
      );
  final _DeckAction? picked = await fushiPresentBySkin<_DeckAction?>(
    anchorContext,
    material: () => show(
      _deckMenuItems(
        isDefault: isDefault,
        canMoveUp: canMoveUp,
        canMoveDown: canMoveDown,
        remote: remote,
        details: onDetails != null,
      ),
    ),
    // Apple：带图标、删除单独一节红字的系统菜单（srs/apple/，同项同序）。
    apple: () => show(
      _appleDeckMenuItems(
        anchorContext,
        isDefault: isDefault,
        canMoveUp: canMoveUp,
        canMoveDown: canMoveDown,
        remote: remote,
        details: onDetails != null,
      ),
    ),
  );
  if (picked == null) return;
  if (picked == _DeckAction.details) {
    onDetails?.call();
  } else {
    onAction(deck, picked);
  }
}

/// 牌组页的横幅（导入任务 / Lapis 迁移提醒 / 空库）：首页根层树的最前面。
List<Widget> _srsDeckBanners(
  BuildContext context, {
  required SrsDeckListData data,
  required bool showImportTasks,
  required int lapisPending,
  bool joinProvisional = false,
  required VoidCallback onMigrateLapis,
  required VoidCallback onDismissLapisReminder,
  required VoidCallback onStarterPacks,
  required VoidCallback onAddFirst,
  int legacyLimitUnitDecks = 0,
  VoidCallback? onKeepLegacyLimitCards,
  VoidCallback? onAcceptLimitAnswers,
}) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  return <Widget>[
    // 后台导入任务（BUG-3549）：有任务时排在最前。
    if (showImportTasks)
      const SrsImportTasksBar(key: ValueKey<String>('srs-import-tasks')),
    if (lapisPending > 0)
      FushiCard(
        key: const ValueKey<String>('srs-lapis-migration-reminder'),
        tone: FushiCardTone.primary,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            Row(
              spacing: tokens.spacing.gap * 1.5,
              children: <Widget>[
                const FushiIcon(FushiIcons.swap),
                Expanded(
                  child: Text(
                    t.srs_lapis_migration_reminder_title,
                    style: context.fushiType.titleMediumEmphasized,
                  ),
                ),
              ],
            ),
            Text(t.srs_lapis_migration_entry_summary(n: lapisPending)),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              children: <Widget>[
                FushiPressScale(
                  child: FushiTextButton(
                    key: const ValueKey<String>(
                      'srs-lapis-migration-reminder-dismiss',
                    ),
                    onPressed: onDismissLapisReminder,
                    child: Text(t.srs_lapis_migration_reminder_dismiss),
                  ),
                ),
                FushiPressScale(
                  child: FushiFilledButton.icon(
                    key: const ValueKey<String>(
                      'srs-lapis-migration-reminder-open',
                    ),
                    onPressed: onMigrateLapis,
                    icon: const FushiIcon(FushiIcons.swap),
                    label: Text(t.srs_lapis_migration_migrate),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    // 每日上限单位的缺省从「卡片数」改成「作答次数」（拍板台 pr3460）：没写过单位的存量牌组提醒一次，
    // 「保持按卡片数」写 cards，「按作答次数」写 reviews；不回应时照缺省按作答次数计（[SrsDbStore.limitUnitLegacyDecks]）。
    if (legacyLimitUnitDecks > 0)
      FushiCard(
        key: const ValueKey<String>('srs-limit-unit-notice'),
        tone: FushiCardTone.primary,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            Row(
              spacing: tokens.spacing.gap * 1.5,
              children: <Widget>[
                const FushiIcon(FushiIcons.info),
                Expanded(
                  child: Text(
                    t.srs_limit_unit_notice_title,
                    style: context.fushiType.titleMediumEmphasized,
                  ),
                ),
              ],
            ),
            Text(t.srs_limit_unit_notice_body(n: legacyLimitUnitDecks)),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              children: <Widget>[
                FushiPressScale(
                  child: FushiTextButton(
                    key: const ValueKey<String>('srs-limit-unit-keep-cards'),
                    onPressed: onKeepLegacyLimitCards,
                    child: Text(t.srs_limit_unit_notice_keep_cards),
                  ),
                ),
                FushiPressScale(
                  child: FushiFilledButton(
                    key: const ValueKey<String>('srs-limit-unit-accept'),
                    onPressed: onAcceptLimitAnswers,
                    child: Text(t.srs_limit_unit_notice_accept),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    // 先加入、后写入没赶上（离线 / 超时）：这台设备的复习数据暂时自成一份，下次同步连上时与已有的数据合并。不挡使用。
    if (joinProvisional)
      FushiCard(
        key: const ValueKey<String>('srs-join-provisional'),
        child: Row(
          spacing: tokens.spacing.gap * 1.5,
          children: <Widget>[
            const FushiIcon(FushiIcons.cloudSync),
            Expanded(child: Text(t.srs_sync_join_provisional_hint)),
          ],
        ),
      ),
    if (data.totalCards == 0)
      FushiCard(
        key: const ValueKey<String>('srs-empty'),
        tone: FushiCardTone.primary,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            Text(
              t.srs_empty_title,
              style: context.fushiType.titleMediumEmphasized,
            ),
            Text(t.srs_empty_body),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: tokens.spacing.gap,
                runSpacing: tokens.spacing.gap,
                children: <Widget>[
                  FushiPressScale(
                    child: FushiFilledButton.tonalIcon(
                      key: const ValueKey<String>('srs-starter-packs'),
                      onPressed: onStarterPacks,
                      icon: const FushiIcon(FushiIcons.cloudDownload),
                      label: Text(t.srs_starter_title),
                    ),
                  ),
                  FushiPressScale(
                    child: FushiFilledButton.icon(
                      key: const ValueKey<String>('srs-add-first'),
                      onPressed: onAddFirst,
                      icon: const FushiIcon(FushiIcons.add),
                      label: Text(t.srs_empty_action),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
  ];
}

/// 手机首页根层 ↔ 牌组详情页切换的淡入淡出。
///
/// 切换时新旧两层同时在树上；Home tab 外层的 [PrimaryScrollController] 全平台继承，
/// 两层的列表会一起挂上同一个控制器（Scrollbar 断言）。退场那层改成不继承，
/// 主滚动只归入场那层。
Widget _srsHomeSwitchTransition(Widget child, Animation<double> animation) =>
    FadeTransition(
      opacity: animation,
      child: _SrsSwitchPrimaryScope(animation: animation, child: child),
    );

class _SrsSwitchPrimaryScope extends StatefulWidget {
  const _SrsSwitchPrimaryScope({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  State<_SrsSwitchPrimaryScope> createState() => _SrsSwitchPrimaryScopeState();
}

class _SrsSwitchPrimaryScopeState extends State<_SrsSwitchPrimaryScope>
    with StateResourceScope<_SrsSwitchPrimaryScope> {
  @override
  void initState() {
    super.initState();
    _listenStatus();
  }

  void _listenStatus() {
    final Animation<double> animation = widget.animation;
    animation.addStatusListener(_onStatus);
    onTeardown(() => animation.removeStatusListener(_onStatus), slot: #status);
  }

  @override
  void didUpdateWidget(_SrsSwitchPrimaryScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _listenStatus();
    }
  }

  void _onStatus(AnimationStatus _) => setState(() {});

  @override
  Widget build(BuildContext context) {
    final ScrollController? primary = PrimaryScrollController.maybeOf(context);
    if (primary == null) return widget.child;
    final AnimationStatus status = widget.animation.status;
    final bool leaving =
        status == AnimationStatus.reverse ||
        status == AnimationStatus.dismissed;
    return PrimaryScrollController(
      controller: primary,
      automaticallyInheritForPlatforms: leaving
          ? const <TargetPlatform>{}
          : TargetPlatform.values.toSet(),
      child: widget.child,
    );
  }
}
