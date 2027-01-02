part of 'home_dashboard_page.dart';

/// 首页小组件网格（spec 2026-11-15）每一格的内容。
///
/// 格子尺寸由网格给定（[HomeWidgetGrid] 紧约束），尺寸是连续可调的（每种组件一段
/// 范围），所以内容一律按格子的**实际宽高**（LayoutBuilder）排版，不按尺寸档
/// switch：格子越大放得越多（更多条目 / 封面行、更高的柱条、更多行文字），任何
/// 允许的尺寸都不溢出、不留大片空白。外框一律走 [HomeWidgetFrame]。
/// 首页不读库页布局（拼贴 / 封面网格）：两种布局下同一份版式，也不套用会跟着库页
/// 布局换版式的共用组件（`FushiContinueSpotlight` 只在墨水屏分支用）。数据全部来自本页已有的快照（继续条目、统计行、追踪快照），
/// 不新增查询。
extension _HomeWidgetCells on _HomeDashboardPageState {
  /// [item] 这一格的内容。
  Widget _buildWidgetCell({
    required FushiDesignTokens tokens,
    required AppModel appModel,
    required List<_ContinueEntry> entries,
    required List<MediaItem> books,
    required HomeWidgetItem item,
  }) {
    return switch (item.kind) {
      HomeWidgetKind.continueHero => _continueHeroCell(
        tokens,
        appModel,
        entries,
      ),
      HomeWidgetKind.continueReading ||
      HomeWidgetKind.continueWatching ||
      HomeWidgetKind.continuePlaying =>
        _continueKindCell(tokens, appModel, item.kind, <_ContinueEntry>[
          for (final _ContinueEntry e in entries)
            if (homeWidgetContinueKindOf(
                  isBook: e.isBook,
                  isAudiobook: e.isAudiobook,
                  isVideo: e.isVideo,
                  isGame: e.isGame,
                ) ==
                item.kind)
              e,
        ]),
      HomeWidgetKind.today => _todayCell(tokens),
      HomeWidgetKind.week => _weekCell(),
      HomeWidgetKind.srsReview => HomeSrsPanel(
        key: const ValueKey<String>('home-srs-card'),
        onOpenDecks: () => _goToTab(HomeTab.srs),
        onStartReview: _startSrsReview,
      ),
      HomeWidgetKind.recentlyAdded => _recentCell(tokens, appModel, books),
      HomeWidgetKind.tracking => _trackingCell(appModel, books),
      HomeWidgetKind.aiAgent => HomeAiAgentPanel(
        key: const ValueKey<String>('home-ai-agent-card'),
      ),
      HomeWidgetKind.panorama => HomePanoramaPanel(
        key: const ValueKey<String>('home-panorama-card'),
        onOpen: _openPanoramaWork,
      ),
      HomeWidgetKind.languageGoals => _languageGoalsCell(tokens, item),
      HomeWidgetKind.favorites => HomeFavoritesCard(
        key: const ValueKey<String>('home-favorites-card'),
        database: appModel.database,
        todayKey: () => statTodayKey(ref.read(activeStatCalendarProvider)),
        titleOf: _homeFavoriteTitle,
        onOpenCollections: _openFavoriteSentences,
        canOpenFavorite: (FavoriteSentence f) =>
            favoriteSentenceOriginReachable(f, appModel.moduleVisibility),
        onOpenFavorite: (HomeFavoriteEntry e) =>
            FavoriteOriginNavigator.openFavoriteSentence(
              context: context,
              ref: ref,
              appModel: appModel,
              favorite: e.favorite,
              displayTitle: e.title,
            ),
        onCreateCards: favoriteBatchMiningAvailable(appModel)
            ? (List<FavoriteSentence> favorites) => unawaited(
                showFavoriteBatchMining(context, <FavoriteMiningItem>[
                  for (final FavoriteSentence f in favorites)
                    ?favoriteMiningItemOfSentence(f),
                ]),
              )
            : null,
      ),
      HomeWidgetKind.pendingCards => HomePendingCardsCard(
        key: const ValueKey<String>('home-pending-cards-card'),
        onOpen: () => openPendingMinesPage(Navigator.of(context)),
      ),
    };
  }

  // ── 继续 ────────────────────────────────────────────────────────────────

  /// 「继续」主角：半栏（宽 < [kHomeWidgetWideWidth]）走 [_continueHeroNarrow]；
  /// 否则 [_continueHeroFull]。
  Widget _continueHeroCell(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<_ContinueEntry> entries,
  ) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints c) =>
        entries.isNotEmpty && !homeWidgetIsWide(c.maxWidth)
        ? _continueHeroNarrow(tokens, appModel, entries)
        : _continueHeroFull(tokens, appModel, entries),
  );

  /// 半栏（1 列宽）的「继续」主角：主卡 / 封面行在 1 列宽里排不开，改成条目小行
  /// 一列（小封面 + 两行标题，高度够再挂进度），放得下几条放几条，最近一条在最上。
  Widget _continueHeroNarrow(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<_ContinueEntry> entries,
  ) => HomeWidgetFrame(
    key: const ValueKey<String>('home-continue-card'),
    title: t.home_continue,
    icon: FushiIcons.playCircle,
    dense: false,
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) => _widgetMiniList(
        tokens: tokens,
        appModel: appModel,
        key: const ValueKey<String>('home-continue-list'),
        keyPrefix: 'home-continue-item',
        entries: entries,
        area: box.biggest,
        subtitleOf: (_ContinueEntry e) => e.badgeLabel ?? _continueMetaLine(e),
      ),
    ),
  );

  /// 「继续」主角（够宽时）：最近一条放大；格子够大再挂其余条目——横向够宽（宽 ≥ 460 且
  /// 宽高比 ≥ 1.5）挂在主卡旁，否则高度够时挂在主卡下（[_continueSplitFor]）。
  /// 其余条目那一段按实际大小排：只放得下一行时横滑（全部条目可达），放得下多行时
  /// 铺成多行多列（格子越大条目越多）。没有条目时是首载骨架 / 空库引导。
  Widget _continueHeroFull(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<_ContinueEntry> entries, {
    _ContinueHost? host,
  }) {
    host ??= (
      id: 'continue',
      title: t.home_continue,
      icon: FushiIcons.playCircle,
    );
    final _ContinueHost frame = host;
    if (entries.isEmpty) {
      return HomeWidgetFrame(
        key: ValueKey<String>('home-${frame.id}-card'),
        title: frame.title,
        icon: frame.icon,
        dense: false,
        child: HomeWidgetOverflowClip(
          child: _initialLoadDone
              ? _continueEmptyState(appModel)
              : HomeContinueRowSkeleton(
                  coverHeight: _HomeDashboardPageState._kContinueCoverHeight,
                ),
        ),
      );
    }
    final double gap = tokens.spacing.gap;
    // 内容层（[FushiContentSkinSwitch]）：Fushi 设计也是 Apple 的「继续」大卡，只有
    // 墨水屏走下面的 M3E 分区卡（2026-12-15 用户）。
    return FushiContentSkinSwitch(
      apple: (BuildContext context) =>
          _continueHeroApple(tokens, appModel, entries, frame),
      material: (BuildContext context) {
        return HomeWidgetFrame(
          key: ValueKey<String>('home-${frame.id}-card'),
          title: frame.title,
          icon: frame.icon,
          dense: false,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) {
              Widget hero(double height) {
                final double cover = math.max(60, height - gap * 3);
                return HomeWidgetOverflowClip(
                  child: FushiContinueOrientedEntry(
                    entry: _continueMainEntry(tokens, appModel, entries.first),
                    builder: (FushiContinueEntry main) {
                      final Widget spotlight = FushiContinueSpotlight(
                        main: main,
                        heroCoverHeight: cover,
                        soloCoverHeight: cover,
                        // 整块由网格错峰进场。
                        staggerEntrance: false,
                      );
                      if (!main.still) return spotlight;
                      // 剧照主卡（16:9）按格子高定宽：共享组件按宽定高（窄档封顶
                      // 300），在定高的格子里会把底部的片名 / 进度叠层裁掉。
                      return Align(
                        alignment: AlignmentDirectional.topStart,
                        child: SizedBox(
                          width: height * 16 / 9,
                          child: spotlight,
                        ),
                      );
                    },
                  ),
                );
              }

              final _ContinueSplit split = _continueSplitFor(
                c.biggest,
                entries.length,
                minSide: _kContinueMiniSideMin,
              );
              if (split == _ContinueSplit.none) return hero(c.maxHeight);
              final bool sideways = split == _ContinueSplit.side;
              return _heroWithSide(
                area: c.biggest,
                sideways: sideways,
                hero: hero,
                side: (Size area) => _continueCardSide(
                  tokens,
                  appModel,
                  entries,
                  area,
                  sideways,
                ),
              );
            },
          ),
        );
      },
    );
  }

  /// 「继续」主角（设计稿 2026-12-22，Cupertino 内容层，两套设计系统同一份）：外面
  /// 是和其他小组件同一张中性卡，里面主条目（[HomeContinueHeroCard]）带大封面，其余
  /// 条目列在旁边（宽格）或下面（窄格，一行横滑）。
  Widget _continueHeroApple(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<_ContinueEntry> entries,
    _ContinueHost frame,
  ) => HomeWidgetFrame(
    key: ValueKey<String>('home-${frame.id}-card'),
    title: frame.title,
    icon: frame.icon,
    dense: false,
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final _ContinueEntry first = entries.first;
        final FushiContinueEntry portrait = _continueMainEntry(
          tokens,
          appModel,
          first,
        );
        Widget hero(FushiContinueEntry main) => HomeContinueHeroCard(
          entry: main,
          actionLabel: _resumeActionLabel(first),
          actionIcon: FushiIcons.play,
        );
        final _ContinueSplit split = _continueSplitFor(
          c.biggest,
          entries.length,
          minSide: _kContinueMiniSideMin,
        );
        // 封面横竖决定主卡占多宽，所以朝向探测包在分割外面。
        return FushiContinueOrientedEntry(
          entry: portrait,
          builder: (FushiContinueEntry main) {
            if (split == _ContinueSplit.none) return hero(main);
            return _heroWithSide(
              area: c.biggest,
              sideways: split == _ContinueSplit.side,
              heroWidth: main.still
                  ? null
                  : homeContinueHeroPortraitWidth(
                      context,
                      height: c.maxHeight,
                      coverAspectRatio: main.coverAspectRatio,
                    ),
              hero: (double _) => hero(main),
              side: (Size area) =>
                  _miniListRows(area.height, min: _kContinueSideRowMin) == 1
                  ? _continueMiniRow(tokens, appModel, entries, area.height)
                  : _widgetMiniList(
                      tokens: tokens,
                      appModel: appModel,
                      key: ValueKey<String>('home-${frame.id}-list'),
                      keyPrefix: 'home-${frame.id}-item',
                      indexOffset: 1,
                      entries: entries.sublist(1),
                      area: area,
                      rowMin: _kContinueSideRowMin,
                      showProgress: true,
                      subtitleOf: (_ContinueEntry e) =>
                          e.badgeLabel ?? _continueMetaLine(e),
                    ),
            );
          },
        );
      },
    ),
  );

  /// 主卡 + 其余条目两段的分割：[sideways] 时左右（主卡占约 55%），否则上下（主卡占
  /// 约 60%）。[heroWidth] 是左右分时主卡想要的宽度，夹在两档占比之间；null 取默认
  /// 占比。[hero] 拿到主卡那段的高度，[side] 拿到其余条目那段的尺寸。
  Widget _heroWithSide({
    required Size area,
    required bool sideways,
    required Widget Function(double height) hero,
    required Widget Function(Size area) side,
    double? heroWidth,
  }) {
    const double gap = kFushiCoverBlockSpacing;
    if (sideways) {
      final double room = area.width - gap;
      heroWidth = (heroWidth ?? room * _kContinueHeroShare).clamp(
        room * _kContinueHeroShareMin,
        room * _kContinueHeroShareMax,
      );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(width: heroWidth, child: hero(area.height)),
          const SizedBox(width: gap),
          Expanded(
            child: side(Size(area.width - heroWidth - gap, area.height)),
          ),
        ],
      );
    }
    final double heroHeight = (area.height - gap) * _kContinueHeroStackShare;
    final double sideHeight = area.height - heroHeight - gap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(height: heroHeight, child: hero(heroHeight)),
        const SizedBox(height: gap),
        Expanded(child: side(Size(area.width, sideHeight))),
      ],
    );
  }

  /// 墨水屏「继续」其余条目：
  /// - 主卡旁（[sideways]）不太高时：库页同款封面卡横滑，与主卡等高；
  /// - 主卡下只放得下一行时：条目小行横滑（手机 2×3 只剩约 80 高，封面卡放不下）；
  /// - 放得下多行时（更高 / 主卡旁很高）：条目小行铺成多行多列，格子越大条目越多。
  Widget _continueCardSide(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<_ContinueEntry> entries,
    Size area,
    bool sideways,
  ) {
    if (sideways && area.height < _kContinueCoverRowMax) {
      return _continueCoverRow(tokens, appModel, entries, area.height);
    }
    final List<_ContinueEntry> rest = entries.sublist(1);
    final int rows = _miniListRows(area.height);
    if (rows == 1) {
      return _continueMiniRow(tokens, appModel, entries, area.height);
    }
    return _widgetMiniList(
      tokens: tokens,
      appModel: appModel,
      key: const ValueKey<String>('home-continue-list'),
      keyPrefix: 'home-continue-item',
      indexOffset: 1,
      entries: rest,
      area: area,
      subtitleOf: (_ContinueEntry e) => e.badgeLabel ?? _continueMetaLine(e),
    );
  }

  /// 墨水屏「继续」其余条目：库页同款封面卡（封面 + 标题 + 进度）横滑。
  Widget _continueCoverRow(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<_ContinueEntry> entries,
    double height,
  ) {
    const FushiContinueSideMeta meta = FushiContinueSideMeta.full;
    final double metaHeight = meta.heightFor(context);
    // 与共享封面行（FushiContinueSpotlight._sideRow）同一套悬停余量：卡 × 放大倍数
    // + 上下材质上抬 = 行高，悬停放大 / 上抬不被横滚视口截平。
    const double scale = kFushiHoverLiftScale;
    const double rise = kShelfMaterialHoverRise * scale;
    final double coverHeight = math.max(
      48,
      (height - 2 * rise) / scale - metaHeight,
    );
    final List<FushiContinueEntry> side = <FushiContinueEntry>[
      for (int i = 1; i < entries.length; i++)
        _continueSideEntry(tokens, appModel, entries[i], i),
    ];
    final double widest =
        coverHeight *
        side.fold<double>(
          0,
          (double m, FushiContinueEntry e) => math.max(m, e.layoutAspectRatio),
        );
    return SectionSwipeCascade(
      child: HorizontalDragScrollable(
        child: ListView.separated(
          key: const ValueKey<String>('home-continue-row'),
          scrollDirection: Axis.horizontal,
          physics: desktopAwareScrollPhysics(),
          padding: EdgeInsets.symmetric(
            horizontal: widest * (scale - 1) / 2,
            vertical: math.max(0, (height - coverHeight - metaHeight) / 2),
          ),
          itemCount: side.length,
          separatorBuilder: (BuildContext _, int _) =>
              SizedBox(width: tokens.spacing.gap),
          itemBuilder: (BuildContext _, int i) => FushiContinueOrientedEntry(
            entry: side[i],
            builder: (FushiContinueEntry e) => FushiContinueSideTile(
              entry: e,
              coverHeight: coverHeight,
              meta: meta,
              metaHeight: metaHeight,
            ),
          ),
        ),
      ),
    );
  }

  /// 主卡下面的其余条目只放得下一行时（如手机 2×3）：条目小行横滑，每块约八成
  /// 格宽（露出下一块提示能滑），行高 = 那段的高度。
  Widget _continueMiniRow(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<_ContinueEntry> entries,
    double height,
  ) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints c) {
      final double width = math.min(260, c.maxWidth * 0.8);
      return FushiShadowBleedViewport(
        bleed: _homeRowBleed(context, tokens, c.maxWidth),
        builder: (BuildContext _, EdgeInsets padding) => SectionSwipeCascade(
          child: HorizontalDragScrollable(
            child: ListView.separated(
              key: const ValueKey<String>('home-continue-row'),
              scrollDirection: Axis.horizontal,
              physics: desktopAwareScrollPhysics(),
              padding: padding,
              itemCount: entries.length - 1,
              separatorBuilder: (BuildContext _, int _) =>
                  SizedBox(width: tokens.spacing.gap),
              itemBuilder: (BuildContext _, int i) {
                final _ContinueEntry e = entries[i + 1];
                return SizedBox(
                  width: width,
                  child: _widgetMiniTile(
                    tokens: tokens,
                    appModel: appModel,
                    key: ValueKey<String>('home-continue-item/${i + 1}'),
                    entry: e,
                    height: height,
                    subtitle: e.badgeLabel ?? _continueMetaLine(e),
                    progress: e.progress,
                  ),
                );
              },
            ),
          ),
        ),
      );
    },
  );

  /// 首页横滑行的左右外扩：格子占满整个页宽时正好扩到屏幕边（条目从屏幕边滑出，
  /// 不在离边几像素处被截断）；旁边还有别的格子时不外扩。
  EdgeInsets _homeRowBleed(
    BuildContext context,
    FushiDesignTokens tokens,
    double width, {
    double vertical = 0,
  }) {
    final double page = tokens.spacing.page;
    final bool full =
        width >= MediaQuery.sizeOf(context).width - page * 2 - 0.5;
    return EdgeInsets.symmetric(
      horizontal: full ? page : 0,
      vertical: vertical,
    );
  }

  /// 空库引导：一句说明 + 去书架 / 去媒体库（首页不会是一片空白）。
  Widget _continueEmptyState(AppModel appModel) {
    final ModuleVisibility visibility = appModel.moduleVisibility;
    return HomeEmptyState(
      icon: FushiIcons.playCircle,
      message: t.home_continue_empty,
      actions: <Widget>[
        for (final HomeTab tab in const <HomeTab>[HomeTab.books, HomeTab.video])
          if (isHomeTabVisible(tab, visibility))
            FushiFilledButton.tonalIcon(
              key: ValueKey<String>('home-empty-go-${tab.name}'),
              onPressed: () => _goToTab(tab),
              icon: FushiIcon(homeNavItemFor(tab).icon),
              label: Text(homeNavItemFor(tab).label),
            ),
      ],
    );
  }

  /// 「继续阅读 / 观看 / 游玩」：同一份继续条目按类型筛出来，按格子实际大小放
  /// 条目小行——放得下几行几列放几行几列（[_widgetMiniList]）。矮格（窄网格一行
  /// 高）只放最近一条，不画小标题行，组件名改作条目的眉标；够大时是「继续」同一张
  /// 大卡（[_continueHeroFull]）。
  Widget _continueKindCell(
    FushiDesignTokens tokens,
    AppModel appModel,
    HomeWidgetKind kind,
    List<_ContinueEntry> list,
  ) {
    final String title = homeWidgetLabel(kind);
    final IconData icon = switch (kind) {
      HomeWidgetKind.continueWatching => FushiIcons.play,
      HomeWidgetKind.continuePlaying => FushiIcons.games,
      _ => FushiIcons.books,
    };
    String subtitleOf(_ContinueEntry e) => e.badgeLabel ?? _continueMetaLine(e);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final bool dense = homeWidgetIsDense(c.maxHeight);
        final bool headerless = dense && list.isNotEmpty;
        // 够大的格子（或只有一条）：与「继续」同一张大卡，不拿几条小行撑一大块。
        if (list.isNotEmpty &&
            c.maxHeight >= _kContinueKindHeroMinHeight &&
            (c.maxWidth >= _kContinueKindHeroMinWidth ||
                (list.length == 1 && homeWidgetIsWide(c.maxWidth)))) {
          return _continueHeroFull(
            tokens,
            appModel,
            list,
            host: (id: kind.id, title: title, icon: icon),
          );
        }
        return HomeWidgetFrame(
          key: ValueKey<String>('home-${kind.id}-card'),
          title: title,
          icon: icon,
          dense: dense,
          showHeader: !headerless,
          child: list.isEmpty
              ? _widgetEmptyLine(
                  icon,
                  _initialLoadDone ? t.home_continue_empty : '',
                )
              : LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints box) {
                    final bool single =
                        _miniListRows(box.maxHeight) == 1 &&
                        _miniListColumns(box.maxWidth) == 1;
                    if (single) {
                      return _widgetMiniTile(
                        tokens: tokens,
                        appModel: appModel,
                        key: ValueKey<String>('home-${kind.id}-item/0'),
                        entry: list.first,
                        height: box.maxHeight,
                        subtitle: subtitleOf(list.first),
                        eyebrow: headerless ? title : null,
                      );
                    }
                    return _widgetMiniList(
                      tokens: tokens,
                      appModel: appModel,
                      keyPrefix: 'home-${kind.id}-item',
                      entries: list,
                      area: box.biggest,
                      subtitleOf: subtitleOf,
                    );
                  },
                ),
        );
      },
    );
  }

  /// [height] 高的区域里放几行条目小行（行高至少 [_kMiniRowMin]）。
  int _miniListRows(double height, {double min = _kMiniRowMin}) =>
      math.max(1, ((height + _kMiniGap) / (min + _kMiniGap)).floor());

  /// [width] 宽的区域里放几列条目小行（每列至少 [_kMiniTileMinWidth]）。
  int _miniListColumns(double width) => math.max(
    1,
    ((width + _kMiniColumnGap) / (_kMiniTileMinWidth + _kMiniColumnGap))
        .floor(),
  );

  /// 条目小行铺满 [area]：行数按高度、列数按宽度算（[_miniListRows] /
  /// [_miniListColumns]），行高在 [_kMiniRowMin]…[_kMiniRowMax] 之间撑满，放得下
  /// 几条放几条——格子越大条目越多。[indexOffset] 是条目 key 的起始序号。
  Widget _widgetMiniList({
    required FushiDesignTokens tokens,
    required AppModel appModel,
    required String keyPrefix,
    required List<_ContinueEntry> entries,
    required Size area,
    required String Function(_ContinueEntry entry) subtitleOf,
    int indexOffset = 0,
    double rowMin = _kMiniRowMin,
    bool showProgress = false,
    Key? key,
  }) {
    // 先往下排满再加列：列数取放得下全部条目的最少列（放不下时用满列数），行高
    // 平分高度，条目少时也不在下面留空。
    final int fits = _miniListRows(area.height, min: rowMin);
    final int columns = math.min(
      _miniListColumns(area.width),
      math.max(1, (entries.length / fits).ceil()),
    );
    final int rows = math.min(
      fits,
      math.max(1, (entries.length / columns).ceil()),
    );
    final double rowHeight = math.min(
      _kMiniRowMax,
      (area.height - _kMiniGap * (rows - 1)) / rows,
    );
    final List<_ContinueEntry> shown = entries.take(rows * columns).toList();
    final double width =
        (area.width - _kMiniColumnGap * (columns - 1)) / columns;
    // 迷你列表（分区卡里的「继续」/「最近」行）：Apple 按 inset grouped 列表口径
    // 排——行与行之间一条 hairline，从文字起始处缩进（封面列不画线），最后一行
    // 下面不画，分隔线占原行距那一段，不改行高（Apple 首页恒为分区卡）；M3E 行间
    // 只留间距。按内容层分派：Fushi 设计也是 Apple 迷你列表，墨水屏走 M3E。
    return FushiContentSkinSwitch(
      apple: (BuildContext context) {
        final int lastRow = (shown.length - 1) ~/ columns;
        return Wrap(
          key: key,
          spacing: _kMiniColumnGap,
          children: <Widget>[
            for (int i = 0; i < shown.length; i++)
              SizedBox(
                width: width,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _widgetMiniTile(
                      tokens: tokens,
                      appModel: appModel,
                      key: ValueKey<String>('$keyPrefix/${i + indexOffset}'),
                      entry: shown[i],
                      height: rowHeight,
                      subtitle: subtitleOf(shown[i]),
                      progress: showProgress ? shown[i].progress : null,
                    ),
                    if (i ~/ columns < lastRow)
                      SizedBox(
                        height: _kMiniGap,
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: Padding(
                            padding: EdgeInsetsDirectional.only(
                              start:
                                  rowHeight *
                                      homeContinuePortraitAspect(
                                        _continueMaterial(shown[i]),
                                      ) +
                                  10,
                            ),
                            child: SizedBox(
                              height:
                                  1 / MediaQuery.devicePixelRatioOf(context),
                              width: double.infinity,
                              child: ColoredBox(
                                color: appleColorsOf(context).separator,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
      material: (_) => Wrap(
        key: key,
        spacing: _kMiniColumnGap,
        runSpacing: _kMiniGap,
        children: <Widget>[
          for (int i = 0; i < shown.length; i++)
            SizedBox(
              width: width,
              child: _widgetMiniTile(
                tokens: tokens,
                appModel: appModel,
                key: ValueKey<String>('$keyPrefix/${i + indexOffset}'),
                entry: shown[i],
                height: rowHeight,
                subtitle: subtitleOf(shown[i]),
              ),
            ),
        ],
      ),
    );
  }

  /// 条目小行：小封面 +（眉标）标题 + 副行，点按续开 / 打开。文字配色跟外框走。
  Widget _widgetMiniTile({
    required FushiDesignTokens tokens,
    required AppModel appModel,
    required Key key,
    required _ContinueEntry entry,
    required double height,
    required String subtitle,
    String? eyebrow,
    double? progress,
  }) {
    final ShelfCoverMaterial material = _continueMaterial(entry);
    final String title = _continueDisplayTitle(entry);
    void open() => unawaited(_openContinueEntry(appModel, entry));
    return Builder(
      builder: (BuildContext context) {
        final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
        final Color fg = style?.foreground ?? tokens.surfaces.onSurface;
        final Color muted = style?.muted ?? tokens.surfaces.onVariant;
        final String? brow = eyebrow;
        return FushiPressScale(
          child: Semantics(
            container: true,
            button: true,
            label: <String>[
              title,
              if (subtitle.isNotEmpty) subtitle,
            ].join(' · '),
            onTap: open,
            excludeSemantics: true,
            child: _miniTapTarget(
              context,
              key: key,
              onTap: open,
              child: SizedBox(
                height: height,
                child: Row(
                  children: <Widget>[
                    // 剧照画成 16:9（与竖封面同高会挤掉标题，宽度封顶、上下居中）。
                    HomeCoverOrientation(
                      image: _videoCoverImage(entry),
                      builder: (BuildContext context, bool landscape) {
                        final double width = landscape
                            ? math.min(
                                height * kHomeStillAspect,
                                _kMiniStillMaxWidth,
                              )
                            : height * homeContinuePortraitAspect(material);
                        return SizedBox(
                          width: width,
                          height: landscape ? width / kHomeStillAspect : height,
                          child: ShelfCoverMaterialScope(
                            material: material,
                            child: ShelfCoverFrame(
                              density: ShelfCoverDensity.compact,
                              child: _continueCover(
                                tokens,
                                appModel,
                                entry,
                                landscape: landscape,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (BuildContext context, BoxConstraints box) {
                          final FushiAppleMetrics? am = _DashboardSkin.of(
                            context,
                          ).miniRowSystemMetrics(context);
                          final TextStyle titleStyle = am != null
                              ? appleTextStyle(
                                  context,
                                  size: (am.desktop ? 13 : 15) * am.scale,
                                  weight: FontWeight.w600,
                                  color: fg,
                                )
                              : tokens.type.listTitle.copyWith(color: fg);
                          final TextStyle metaStyle = am != null
                              ? appleTextStyle(
                                  context,
                                  size: (am.desktop ? 11 : 13) * am.scale,
                                  height: 1.3,
                                  color: muted,
                                )
                              : tokens.type.metadata.copyWith(color: muted);
                          final TextStyle browStyle = context
                              .fushiType
                              .labelSmall
                              .copyWith(
                                color: muted,
                                fontWeight: FontWeight.w600,
                              );
                          // 按可用高度挑放哪几行（标题优先），整行放得下才放，
                          // 不出半行字；半栏窄格（文字区 < 120）标题放两行。
                          // 有进度时先留出进度条那几像素，再排文字。
                          final double? bar = progress;
                          final _MiniTileLines lines = _miniTileLines(
                            height:
                                box.maxHeight -
                                (bar == null ? 0 : _kMiniProgressExtent),
                            narrow: box.maxWidth < _kMiniNarrowTextWidth,
                            titleLine: _lineHeight(context, titleStyle),
                            metaLine: _lineHeight(context, metaStyle),
                            browLine: _lineHeight(context, browStyle),
                            hasSubtitle: subtitle.isNotEmpty,
                            hasEyebrow: brow != null,
                          );
                          return _fitCenter(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (brow != null && lines.eyebrow)
                                  Text(
                                    brow,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: browStyle,
                                  ),
                                Text(
                                  title,
                                  maxLines: lines.title,
                                  overflow: TextOverflow.ellipsis,
                                  style: titleStyle,
                                ),
                                if (lines.subtitle)
                                  Text(
                                    subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: metaStyle,
                                  ),
                                if (bar != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: SizedBox(
                                      width: box.maxWidth,
                                      child: HomeProgressBar(
                                        value: bar,
                                        height: 3,
                                        color:
                                            style?.accent ??
                                            tokens.surfaces.primary,
                                        track: muted.withValues(alpha: 0.22),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 条目小行的点按面：Apple 是 [FushiPlainButton]（按下变淡、悬停 tertiaryFill、
  /// 焦点强调色描边），M3E 是 [InkWell]。
  Widget _miniTapTarget(
    BuildContext context, {
    required Key key,
    required VoidCallback onTap,
    required Widget child,
  }) {
    return _DashboardSkin.of(
      context,
    ).miniTapTarget(context, key: key, onTap: onTap, child: child);
  }

  /// 组件里没东西时的一行说明（格子保留，只收内容）。
  Widget _widgetEmptyLine(IconData icon, String text) => text.isEmpty
      ? const SizedBox.shrink()
      : HomeWidgetEmpty(icon: icon, text: text);

  /// 自然高度的内容在格子里竖向居中，放不下的部分裁掉（不抛溢出）。
  Widget _fitCenter(Widget child) => ClipRect(
    child: OverflowBox(
      alignment: AlignmentDirectional.centerStart,
      minHeight: 0,
      maxHeight: double.infinity,
      child: child,
    ),
  );

  // ── 今日 / 近 7 天 ──────────────────────────────────────────────────────

  /// 「今日」：按格子实际大小排——
  /// - 主体：窄格是今日字数大字（不矮时再挂时长 / 目标进度一行）；宽格是
  ///   目标环 + 大字 + 一行「目标 · 时长」；
  /// - 内容区够宽（≥ [_kTodayBarsSideWidth]）时结束侧再挂近 7 天柱条，不够宽但够高
  ///   （≥ [_kTodayBarsBelowHeight]）时柱条挂在主体下面——格子变大不留空。
  /// 整块点按改目标（与原目标行同一个 key `home-goal-row`）。
  Widget _todayCell(FushiDesignTokens tokens) {
    // 没有目标 / 只有一条全部语言的每日字数目标 = 原「今日」外观（点按开目标面板）；
    // 其余 → 目标翻页，点按进「目标」设置子页。
    final bool classic = _todayClassic;
    final WidgetGoalsInput goalsInput = _studyGoalsInput();
    // 总览版式列出全部目标（主目标 / 左右滑范围只管聚焦版式）。
    final bool overview =
        !classic &&
        ref.read(preferencesRepositoryProvider).homeTodayLayout ==
            StudyGoalTodayLayout.overview;
    final List<StudyGoalProgress> goals = !_initialLoadDone || classic
        ? const <StudyGoalProgress>[]
        : overview
        ? _studyGoalProgress(goalsInput)
        : _todayGoals(goalsInput);
    // 柱条跟着翻页当前那条目标走（滑动写当前页偏好 → 重建到这里）。
    final StudyGoalProgress? shown = goals.isEmpty
        ? null
        : goals[_todayGoalIndex(goals)];
    void editGoal() =>
        unawaited(classic ? _editGoal() : _openStudyGoalsSettings());
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final bool dense = homeWidgetIsDense(c.maxHeight);
        final bool wide = homeWidgetIsWide(c.maxWidth);
        final Widget main;
        if (!_initialLoadDone) {
          main = const HomeWidgetOverflowClip(child: HomeGoalSkeleton());
        } else if (overview) {
          main = _todayOverview(tokens, goals, goalsInput);
        } else if (!classic) {
          main = _todayGoalsPager(tokens, goals, goalsInput, dense: dense);
        } else {
          main = _todayFigure(tokens, wide: wide, dense: dense);
        }
        return HomeWidgetFrame(
          key: const ValueKey<String>('home-study-card'),
          // 总览里混了每周 / 每月目标时不叫「今日目标」（与系统小组件同一规则）。
          title: !overview
              ? shown?.id == StudyGoalId.booksCompleted
                    ? t.home_language_goals_mixed_title
                    : t.stat_today
              : goals.every(
                  (StudyGoalProgress g) =>
                      g.goal.period == StudyGoalPeriod.daily,
                )
              ? t.home_today_goals_title
              : t.home_language_goals_mixed_title,
          icon: FushiIcons.barChart,
          dense: dense,
          // 宽的矮格：头部行自己就写着今日时长与目标，不再占一行小标题。
          showHeader: !(dense && wide),
          onTap: editGoal,
          tapKey: const ValueKey<String>('home-goal-row'),
          child: !_initialLoadDone || overview
              ? main
              : LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints box) {
                    Widget bars(double height) => Builder(
                      builder: (BuildContext context) {
                        // 周 / 月目标：本周生效日柱条 + 每天份额（设计 B）。
                        if (shown != null && shown.splitsPeriod) {
                          return KeyedSubtree(
                            key: const ValueKey<String>('home-today-week'),
                            child: _buildGoalDayStrip(
                              shown,
                              goalsInput,
                              height: height,
                            ),
                          );
                        }
                        return KeyedSubtree(
                          key: const ValueKey<String>('home-today-week'),
                          child: _buildWeekBars(
                            height: height,
                            goal: shown,
                            input: goalsInput,
                          ),
                        );
                      },
                    );
                    // 首页已经有「过去一周」时不再画同一份近 7 天柱条，空位换成
                    // 当天的明细（用户 2026-12-23）；周 / 月目标的本周进度条是另一份
                    // 数据，照画。
                    final bool details =
                        _weekWidgetShown && !(shown?.splitsPeriod ?? false);
                    // 够高时一律上下排：柱条占满整宽，不缩在角上留一片空。
                    if (box.maxWidth >= _kTodayBarsSideWidth &&
                        box.maxHeight < _kTodayStackMinHeight) {
                      if (details) {
                        return Row(
                          spacing: 16,
                          children: <Widget>[
                            Expanded(
                              // 明细里已经逐项写了时长，这半边只写目标。
                              child: classic
                                  ? _todayFigure(
                                      tokens,
                                      wide: wide,
                                      dense: dense,
                                      showTime: false,
                                    )
                                  : main,
                            ),
                            SizedBox(
                              width: math.min(
                                box.maxWidth - _kTodayMainMinWidth - 16,
                                box.maxWidth * 0.58,
                              ),
                              height: math.min(
                                box.maxHeight,
                                _kTodayDetailsMaxHeight,
                              ),
                              child: _todayDetails(),
                            ),
                          ],
                        );
                      }
                      // 细柱（设计稿 11-20 #12「宁可把柱状图变小」）：柱状图只占卡宽
                      // 约 20%、最多 7 根 12px 细柱的宽，省出的宽度给左边的大字与
                      // 副行，卡片尺寸不变。
                      // 再窄也先保证副行（目标 · 时长）写得全，剩下的才给柱条。
                      final double barsWidth = math.min(
                        math.min(
                          math.max(
                            _kTodayBarsMinWidth,
                            box.maxWidth * _kTodayBarsWidthShare,
                          ),
                          _kTodayBarsMaxWidth,
                        ),
                        box.maxWidth -
                            12 -
                            (classic
                                ? _todayFigureMinWidth(
                                    context,
                                    tokens,
                                    dense: dense,
                                  )
                                : _kTodayMainMinWidth),
                      );
                      if (barsWidth < _kTodayBarsLeastWidth) return main;
                      return Row(
                        children: <Widget>[
                          Expanded(child: main),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: barsWidth,
                            child: HomeWidgetOverflowClip(
                              child: bars(math.max(16, box.maxHeight)),
                            ),
                          ),
                        ],
                      );
                    }
                    if (box.maxHeight >= _kTodayBarsBelowHeight) {
                      final double mainHeight = math.min(
                        classic
                            ? _kTodayMainMaxHeight
                            : _kTodayGoalsMainMaxHeight,
                        box.maxHeight * 0.5,
                      );
                      const double gap = 8;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          SizedBox(height: mainHeight, child: main),
                          const SizedBox(height: gap),
                          Expanded(
                            child: details
                                ? _todayDetails()
                                : HomeWidgetOverflowClip(
                                    child: bars(
                                      math.max(
                                        16,
                                        box.maxHeight - mainHeight - gap,
                                      ),
                                    ),
                                  ),
                          ),
                        ],
                      );
                    }
                    return main;
                  },
                ),
        );
      },
    );
  }

  /// 「今日」格的当天明细：阅读 / 观看 / 游戏时长、制卡、已复习、连续天数。有数的排前面，
  /// 放不下时先省掉还是 0 的。
  Widget _todayDetails() => Consumer(
    builder: (BuildContext context, WidgetRef ref, Widget? _) {
      final String today = _statWindow.todayKey;
      final (
        readMs: int readMs,
        watchMs: int watchMs,
        gameMs: int gameMs,
        streak: int streak,
      ) = _todayDetailFigures;
      final int mined = _minedByDay[today] ?? 0;
      final int reviewed = _srsWidgetAvailable
          ? ref.watch(homeSrsTodayReviewsProvider).valueOrNull?.count ?? 0
          : 0;
      // 关掉的模块不列它的时长，与同一模块的小组件同一判据（[homeWidgetAvailable]）。
      bool shown(HomeWidgetKind kind) => _widgetAvailableKinds.contains(kind);
      ({int n, String value, String label}) time(int ms, String label) =>
          (n: ms, value: formatStatTime(ms), label: label);

      final List<({int n, String value, String label})> all =
          <({int n, String value, String label})>[
            if (shown(HomeWidgetKind.continueReading))
              time(readMs, t.home_filter_read),
            if (shown(HomeWidgetKind.continueWatching))
              time(watchMs, t.home_filter_watch),
            (n: mined, value: '$mined', label: t.stat_mined),
            if (_srsWidgetAvailable)
              (n: reviewed, value: '$reviewed', label: t.nav_srs),
            (
              n: streak,
              value: t.stat_format_days(n: streak),
              label: t.stat_streak,
            ),
            if (shown(HomeWidgetKind.continuePlaying))
              time(gameMs, t.home_filter_game),
          ];
      return HomeWidgetStatGrid(
        key: const ValueKey<String>('home-today-details'),
        nonZeroCount: all.where((e) => e.n > 0).length,
        stats: <({String value, String label})>[
          for (final bool some in <bool>[true, false])
            for (final ({int n, String value, String label}) e in all)
              if ((e.n > 0) == some) (value: e.value, label: e.label),
        ],
      );
    },
  );

  /// 「今日」格追踪了非字数目标时：每个目标一页（从主目标那页开始），页上是环 +
  /// 大字 + 「已完成 / 目标」；格子够高时下面再列其余目标的进度行。滑到哪页就把它
  /// 记成主目标。
  Widget _todayGoalsPager(
    FushiDesignTokens tokens,
    List<StudyGoalProgress> goals,
    WidgetGoalsInput input, {
    required bool dense,
  }) {
    final AppModel appModel = ref.read(appProvider);
    return Builder(
      builder: (BuildContext context) {
        final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
        final Color strong = style?.foreground ?? tokens.surfaces.onSurface;
        return HomeTodayGoalPager(
          key: const ValueKey<String>('home-today-goal-pager'),
          count: goals.length,
          page: _todayGoalIndex(goals),
          dotColor: strong,
          dotLabel: (int i) => t.home_today_goal_page(
            goal: studyGoalSemanticsLabel(
              goals[i],
              studyGoalProgressLabel(goals[i], input),
            ),
          ),
          // 滑动只记「停在哪页」，不改主目标：页集合（含周 / 月主目标）不随手势变。
          onPageChanged: (int i) {
            final String id = goals[i].goal.id;
            if (id != appModel.prefsRepo.homeTodayPageGoal) {
              unawaited(appModel.prefsRepo.setHomeTodayPageGoal(id));
            }
          },
          pageBuilder: (BuildContext context, int i) => _todayGoalPage(
            tokens,
            goals[i],
            <StudyGoalProgress>[
              for (final StudyGoalProgress g in goals)
                if (g.goal.id != goals[i].goal.id) g,
            ],
            input,
            dense: dense,
          ),
        );
      },
    );
  }

  /// 「今日」目标翻页的一页（聚焦版式）：[goal] 是大环 + 「数值 / 目标」大字，上面
  /// 一行「语言 · 度量 · 周期」，下面一行状态（「还差 400」「已完成」「+4.8K」
  /// 「休息日」）；[others] 在格子够高时列成小行（与总览同一种行）。
  Widget _todayGoalPage(
    FushiDesignTokens tokens,
    StudyGoalProgress goal,
    List<StudyGoalProgress> others,
    WidgetGoalsInput input, {
    required bool dense,
  }) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
        final Color muted = style?.muted ?? tokens.surfaces.onVariant;
        final Color strong = style?.foreground ?? tokens.surfaces.onSurface;
        final TextStyle caption = tokens.type.metadata.copyWith(color: muted);
        final double ringSize = dense
            ? 40
            : box.maxHeight >= 96
            ? 64
            : 52;
        final StudyGoalCompactText text = studyGoalCompactText(
          goal,
          unitChoice: input.unitChoice,
        );
        final String title = _todayGoalTitle(text, showLanguage: true);
        // 周 / 月目标（设计 A）：大字 = 今天「12 / 20 今天」，小字 = 周期一行
        // 「本周 99 / 100 · 还剩 3 天」；今天没有份额（休息日 / 周期已达成）时大字
        // 回到周期数值，小字写「休息日 · 落后 40」/「本周已完成」。
        final bool split = goal.splitsPeriod;
        final bool hasShare = split && goal.todayShare > 0;
        final bool reached = split
            ? goal.todayState.reached
            : goal.state.reached;
        final bool books = goal.id == StudyGoalId.booksCompleted;
        final String figureValue = books
            ? studyGoalValueLabel(goal, input)
            : hasShare
            ? text.todayValue
            : text.value;
        final String? figureUnit = books
            ? null
            : hasShare
            ? '/ ${text.todayShare} ${t.study_goal_today_word}'
            : '/ ${text.target}';
        // 小格（矮于 96）放不下柱条：小字换成进度差（设计 C）「落后 11.3K · 还剩 3 天」。
        final String statusLine = !split
            ? text.status
            : !hasShare
            ? text.todayLine
            : dense
            ? text.pace
            : box.maxHeight < 96
            ? '${text.pace} · ${text.daysLeft}'
            : text.periodLine;
        // 窄格（1 列宽）只留环 + 大字：整块等比缩小后小字读不清。
        final bool lines = !dense && box.maxWidth >= _kTodayGoalLabelMinWidth;
        // 矮格（一行高）只留环 + 大字；周 / 月目标在够宽时仍带一行进度差（设计 C：
        // 大字已是「12 / 20 今天」，小字「按计划」）。
        final bool paceOnly =
            !lines &&
            (split || books) &&
            box.maxWidth >= _kTodayGoalLabelMinWidth;
        final Widget head = Semantics(
          key: ValueKey<String>('home-today-goal-${goal.goal.id}'),
          container: true,
          label: studyGoalSemanticsLabel(
            goal,
            studyGoalProgressLabel(goal, input),
          ),
          excludeSemantics: true,
          child: Row(
            children: <Widget>[
              // 双环只在放得下柱条的高格里画；矮格整块会被等比缩小，两圈分不清。
              _studyGoalRingFor(
                context,
                goal,
                size: box.maxHeight < 96 ? math.min(ringSize, 40) : ringSize,
                dual: true,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (lines)
                      Text(
                        title,
                        key: const ValueKey<String>('home-today-goal-title'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: caption.copyWith(fontWeight: FontWeight.w600),
                      ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: HomeWidgetFigure(
                        value: figureValue,
                        unit: figureUnit,
                        large: !dense,
                      ),
                    ),
                    if (lines || paceOnly)
                      Text(
                        statusLine,
                        key: const ValueKey<String>('home-today-goal-status'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: caption.copyWith(
                          color: reached ? strong : muted,
                          fontWeight: reached ? FontWeight.w700 : null,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
        // 主目标下面放得下几行其余目标就列几行（其余目标是小行，行高随 textScaler）。
        final double goalRowHeight = math.max(
          _kTodayGoalRowHeight,
          homeWidgetLineExtent(context, caption).ceilToDouble() + 4,
        );
        final int rows = dense
            ? 0
            : math.min(
                others.length,
                ((box.maxHeight - _kTodayGoalHeadHeight) / goalRowHeight)
                    .floor(),
              );
        // 只有主目标：整块等比缩到格子里（矮格不裁掉大字 / 环）。
        if (rows <= 0) {
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(width: box.maxWidth, child: head),
          );
        }
        final bool showLanguage =
            studyGoalsSharedLanguage(<StudyGoalProgress>[goal, ...others]) ==
            null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            head,
            const SizedBox(height: 6),
            for (final StudyGoalProgress g in others.take(rows))
              SizedBox(
                height: goalRowHeight,
                child: _todayGoalRow(
                  tokens,
                  g,
                  input,
                  keyPrefix: 'home-today-goal-row',
                  showLanguage: showLanguage,
                  bar: false,
                ),
              ),
          ],
        );
      },
    );
  }

  /// 一条目标的标题：「中文 · Reading」「日本語 · Characters · Week」（每日目标不写
  /// 周期；[showLanguage] 为 false 或不分语言的度量不写语言）。
  String _todayGoalTitle(
    StudyGoalCompactText text, {
    required bool showLanguage,
  }) {
    final String language = showLanguage ? text.language : '';
    return language.isEmpty ? text.caption : '$language · ${text.caption}';
  }

  /// 目标环（[StudyGoalRing]，带完成状态）：分区卡外观用目标语言的颜色，色块外观用
  /// 色块的强调色 / 前景色。首页各格共用。
  Widget _studyGoalRingFor(
    BuildContext context,
    StudyGoalProgress? goal, {
    required double size,
    bool showPercent = true,
    String? language,
    bool dual = false,
  }) {
    final StudyGoalColors goalColors = studyGoalColorsOf(
      context,
      language: goal?.goal.language ?? language,
      metric: goal?.goal.metric,
    );
    final Color color = goalColors.ring;
    final Color track = goalColors.track;
    if (goal == null) {
      return StudyGoalRing(
        fraction: 0,
        color: color,
        track: track,
        size: size,
        showPercent: false,
      );
    }
    if (dual && goal.splitsPeriod && size < _kDualRingMinSize) {
      // 小环里两圈分不清：只画今天这一圈（周期数值在旁边的文字里）。
      return StudyGoalRing(
        key: const ValueKey<String>('home-today-goal-today-ring'),
        fraction: goal.todayFraction,
        color: color,
        track: track,
        size: size,
        showPercent: showPercent,
        state: goal.todayState,
      );
    }
    if (dual && goal.splitsPeriod) {
      return StudyGoalDualRing(
        key: const ValueKey<String>('home-today-goal-dual-ring'),
        progress: goal,
        color: color,
        track: track,
        size: size,
      );
    }
    return StudyGoalRing.progress(
      goal,
      color: color,
      track: track,
      size: size,
      showPercent: showPercent,
    );
  }

  /// 「今日」格的一行目标（总览版式的行、聚焦版式主目标下面的小行）：起始侧语言色点 +
  /// 标题（[_todayGoalTitle]），结束侧「数值 / 目标」（达成时前面一个对勾、超出时
  /// 再带「+4.8K」，休息日写「休息日」）；[bar] 时下面一条进度条。
  Widget _todayGoalRow(
    FushiDesignTokens tokens,
    StudyGoalProgress g,
    WidgetGoalsInput input, {
    required String keyPrefix,
    required bool showLanguage,
    required bool bar,
  }) {
    return Builder(
      builder: (BuildContext context) {
        final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
        final Color muted = style?.muted ?? tokens.surfaces.onVariant;
        final Color strong = style?.foreground ?? tokens.surfaces.onSurface;
        final StudyGoalColors goalColors = studyGoalColorsOf(
          context,
          language: g.goal.language,
          metric: g.goal.metric,
        );
        final Color accent = goalColors.ring;
        final Color track = goalColors.track;
        final StudyGoalCompactText text = studyGoalCompactText(
          g,
          unitChoice: input.unitChoice,
        );
        // 周 / 月目标（设计 C）：行尾写今天「12 / 20 今天 · 按计划」（休息日 / 周期
        // 已达成换成状态），进度条仍是整个周期。
        final bool split = g.splitsPeriod;
        final StudyGoalState state = split ? g.todayState : g.state;
        final bool rest = state == StudyGoalState.restDay;
        final String value = g.id == StudyGoalId.booksCompleted
            ? studyGoalBookProgressLabel(g)
            : split
            ? text.todayLine
            : switch (state) {
                StudyGoalState.restDay => text.status,
                StudyGoalState.exceeded =>
                  '${text.value} / ${text.target} · ${text.status}',
                _ => '${text.value} / ${text.target}',
              };
        final TextStyle caption = tokens.type.metadata.copyWith(
          color: rest ? muted : strong,
        );
        final Widget line = Row(
          children: <Widget>[
            SizedBox.square(
              dimension: 8,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: rest ? accent.withValues(alpha: 0.45) : accent,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _todayGoalTitle(text, showLanguage: showLanguage),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: caption.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 8),
            if (state.reached) ...<Widget>[
              FushiIcon(FushiIcons.check, size: 14, color: accent),
              const SizedBox(width: 2),
            ],
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: caption.copyWith(
                  fontWeight: state.reached ? FontWeight.w700 : null,
                ),
              ),
            ),
          ],
        );
        return Semantics(
          key: ValueKey<String>('$keyPrefix-${g.goal.id}'),
          container: true,
          label: studyGoalSemanticsLabel(g, studyGoalProgressLabel(g, input)),
          excludeSemantics: true,
          child: !bar
              ? line
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    line,
                    const SizedBox(height: 5),
                    StudyGoalProgressBar(
                      progress: g,
                      color: accent,
                      track: track,
                    ),
                  ],
                ),
        );
      },
    );
  }

  /// 「今日」格的总览版式（设置 › 目标 › 「今日」格 › 版式 = 总览）：全部目标一条一行
  /// （[_todayGoalRow]，带进度条），按目标列表的顺序；格子矮时行去掉进度条，仍放
  /// 不下就只列前几条 + 末行「还有 N 个」（不悄悄少画）。
  Widget _todayOverview(
    FushiDesignTokens tokens,
    List<StudyGoalProgress> goals,
    WidgetGoalsInput input,
  ) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
        final Color muted = style?.muted ?? tokens.surfaces.onVariant;
        final double height = box.maxHeight;
        final double lineExtent = homeWidgetLineExtent(
          context,
          tokens.type.metadata,
        ).ceilToDouble();
        final double overviewRowHeight = math.max(
          _kTodayOverviewRowHeight,
          lineExtent + 14,
        );
        final double goalRowHeight = math.max(
          _kTodayGoalRowHeight,
          lineExtent + 4,
        );
        final double moreHeight = math.max(
          _kTodayOverviewMoreHeight,
          lineExtent + 2,
        );
        // 至少两行（或仅有的一行）带进度条、连同「还有 N 个」放得下才带条；否则
        // 去掉进度条多列几行（只剩一行 + 「还有 7 个」读不出全貌）。
        final bool bar =
            height >=
            overviewRowHeight * math.min(goals.length, 2) +
                (goals.length > 2 ? moreHeight : 0);
        final double rowHeight = bar ? overviewRowHeight : goalRowHeight;
        int shown = goals.length;
        if (goals.length * rowHeight > height) {
          shown = math.max(1, ((height - moreHeight) / rowHeight).floor());
        }
        final int more = goals.length - shown;
        final bool showLanguage = studyGoalsSharedLanguage(goals) == null;
        return ClipRect(
          child: Column(
            key: const ValueKey<String>('home-today-overview'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int i = 0; i < shown; i++)
                SizedBox(
                  height: rowHeight,
                  child: FushiStaggeredEntrance(
                    index: i,
                    child: _todayGoalRow(
                      tokens,
                      goals[i],
                      input,
                      keyPrefix: 'home-today-overview-row',
                      showLanguage: showLanguage,
                      bar: bar,
                    ),
                  ),
                ),
              if (more > 0)
                SizedBox(
                  height: moreHeight,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      t.widget_label_goals_more(n: more),
                      key: const ValueKey<String>('home-today-overview-more'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.type.metadata.copyWith(
                        color: muted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// 宽格 [_todayFigure] 副行的目标半边。副行只写目标（设计稿 11-20 #12）：大字已经是
  /// 今日字数，副行再写一遍「800 / 1000 字」只会把时长挤成省略号；读到多少由起始侧的
  /// 目标环给。经典外观只承载一条每日字数目标，所以只有「目标 N」一种写法。
  String _todayGoalLine() {
    final int goal = _classicCharsGoal?.target ?? 0;
    return goal > 0
        ? t.home_today_goal_target(goal: formatStatCharsAxis(goal))
        : t.stat_goal_set;
  }

  String _todayTimeText() => formatStatTime(_todayTotals.ms);

  static double _todayRingSize({required bool dense}) => dense ? 40 : 56;

  /// 宽格 [_todayFigure] 副行一个字不省要多宽（目标环 + 「目标 N · 时长」）。
  double _todayFigureMinWidth(
    BuildContext context,
    FushiDesignTokens tokens, {
    required bool dense,
  }) {
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: '${_todayGoalLine()} · ${_todayTimeText()}',
        style: DefaultTextStyle.of(context).style.merge(tokens.type.metadata),
      ),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final double line = painter.width;
    painter.dispose();
    return _todayRingSize(dense: dense) +
        _kTodayRingGap +
        line +
        _kTodayTimeIconExtent +
        // 三段文字各自取整，最多多出几个像素。
        4;
  }

  /// 「今日」的大字版：今日字数；内容区放得下时下面一行是目标进度（没设目标时是时长，
  /// [HomeWidgetFigureWithLine]）；
  /// [wide] 时起始侧再挂目标环。
  Widget _todayFigure(
    FushiDesignTokens tokens, {
    required bool wide,
    required bool dense,
    bool showTime = true,
  }) {
    final AppModel appModel = ref.read(appProvider);
    // 经典外观只在「没有目标 / 一条全部语言的每日字数目标」时出现（[_todayClassic]），
    // 环的分子是今日学习字数（全部语言）。
    final StudyGoal? classicGoal = _classicCharsGoal;
    final int goal = classicGoal?.target ?? 0;
    final StudyGoalUnit unit = classicGoal == null
        ? StudyGoalUnit.chars
        : studyGoalUnitOf(classicGoal, appModel.prefsRepo.readingGoalTextUnit);
    final int todayChars = _todayTotals.chars;
    // 环是目标进度，按全量算；大字与时长不含上锁作品。
    final int goalChars = _todayGoalChars;
    final bool hasGoal = goal > 0;
    final String todayTime = _todayTimeText();
    final String goalLine = _todayGoalLine();
    return Builder(
      builder: (BuildContext context) {
        final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
        final Color muted = style?.muted ?? tokens.surfaces.onVariant;
        final TextStyle caption = tokens.type.metadata.copyWith(color: muted);
        final Widget figure = Semantics(
          label: formatStatChars(todayChars),
          excludeSemantics: true,
          child: HomeWidgetFigure(
            value: formatStatCharsAxis(todayChars),
            unit: statGoalUnitLabel(unit),
            large: !dense,
          ),
        );
        final Widget time = Semantics(
          key: const ValueKey<String>('home-today-time'),
          container: true,
          label: '${t.stat_today} · $todayTime',
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIcon(FushiIcons.schedule, size: 13, color: muted),
              const SizedBox(width: _kTodayTimeIconExtent - 13),
              Text(todayTime, maxLines: 1, style: caption),
            ],
          ),
        );
        // 宽格有目标时目标进度与今日时长同一行：时长不让位，目标文字放不下才省略。
        final Widget line = wide
            ? Row(
                children: <Widget>[
                  Flexible(
                    child: Text(
                      goalLine,
                      key: const ValueKey<String>('home-today-goal-line'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: caption,
                    ),
                  ),
                  if (showTime) ...<Widget>[
                    Text(' · ', maxLines: 1, style: caption),
                    time,
                  ],
                ],
              )
            : time;
        // TinO49VcdQ：挂不挂副行、大字多大按内容区实际高度定（整格高度减掉卡头后
        // 更矮），副行完整画出，不再竖向居中裁掉下半截。
        final Widget column = HomeWidgetFigureWithLine(
          figure: figure,
          line: line,
          lineStyle: caption,
          // 带环的宽格整组居中；窄格大数字贴着小标题排（各卡间距一致）。
          alignment: wide
              ? AlignmentDirectional.centerStart
              : _DashboardSkin.of(context).figureAlignmentInSectionCard,
        );
        if (!wide) return column;
        return Row(
          children: <Widget>[
            ExcludeSemantics(
              child: HomeGoalRing(
                fraction: hasGoal ? (goalChars / goal).clamp(0.0, 1.0) : null,
                size: _todayRingSize(dense: dense),
              ),
            ),
            const SizedBox(width: _kTodayRingGap),
            Expanded(child: column),
          ],
        );
      },
    );
  }

  /// 近 7 天的学习时长（毫秒），与「今日」时长同一份日面行。
  int _weekStudyMs() {
    final Set<String> days = _statWindow.lastDayKeys(7).toSet();
    int ms = 0;
    for (final StatFact f in _dailyRows) {
      if (days.contains(f.dateKey)) ms += f.ms;
    }
    return ms;
  }

  /// 「近 7 天」学习字数柱条（今天在最后），柱高 = 格子内容区的实际高度（格子越高
  /// 柱越高），点块进统计中心。
  Widget _weekCell() => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints c) => HomeWidgetFrame(
      key: const ValueKey<String>('home-week-card'),
      title: t.stat_week_past,
      icon: FushiIcons.barChart,
      dense: homeWidgetIsDense(c.maxHeight),
      onTap: _openStatisticsCenter,
      tapKey: const ValueKey<String>('home-week-open'),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          final double height = math.max(16, box.maxHeight);
          // 够高时柱子上面先给七天合计；整周没学习时也看得出是 0，不是空卡。
          final double figureHeight = MediaQuery.textScalerOf(
            context,
          ).scale(_kWeekFigureExtent);
          final bool below = height >= figureHeight + 8 + 72;
          // 矮而宽的格子：合计放起始侧，柱子在它旁边。
          final bool beside =
              !below &&
              height >= figureHeight &&
              box.maxWidth >= _kTodayBarsSideWidth;
          if (!_initialLoadDone || !(below || beside)) {
            return HomeWidgetOverflowClip(
              child: _buildWeekBars(height: height),
            );
          }
          final _WeekBarsData week = _weekBarsData();
          final int total = week.values.fold<int>(
            0,
            (int sum, int v) => sum + v,
          );
          final Widget figure = SizedBox(
            height: figureHeight,
            child: HomeWidgetFigure(
              key: const ValueKey<String>('home-week-total'),
              value: week.time
                  ? formatStatTime(total)
                  : formatStatCharsAxis(total),
              unit: week.time ? null : statGoalUnitLabel(StudyGoalUnit.chars),
            ),
          );
          if (beside) {
            return HomeWidgetOverflowClip(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  figure,
                  const SizedBox(width: 24),
                  Expanded(child: _buildWeekBars(height: height)),
                ],
              ),
            );
          }
          return HomeWidgetOverflowClip(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(child: figure),
                    // 日均和总时长按自然宽度排，至少给合计留下一列。
                    // 一周只有几分钟时日均取整是 0，不写。
                    if (box.maxWidth >= kHomeWidgetWideWidth &&
                        (!week.time || total >= 7 * 60000))
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: box.maxWidth * (week.time ? 1 / 2 : 2 / 3),
                          maxHeight: figureHeight,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 20,
                            children: <Widget>[
                              HomeWidgetStat(
                                key: const ValueKey<String>(
                                  'home-week-average',
                                ),
                                value: week.time
                                    ? formatStatTime((total / 7).round())
                                    : formatStatCharsAxis((total / 7).round()),
                                label: t.stat_daily_average,
                              ),
                              if (!week.time)
                                HomeWidgetStat(
                                  key: const ValueKey<String>('home-week-time'),
                                  value: formatStatTime(_weekStudyMs()),
                                  label: t.stat_metric_time,
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: _buildWeekBars(height: height - figureHeight - 8),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );

  // ── 语言目标 ────────────────────────────────────────────────────────────

  /// 「语言目标」格（设计 A，mockup 第三屏）：[item] 那种语言（null = 全部语言）的
  /// 目标环（[studyGoalRingSlots]：每个周期至多一条时固定日 / 周 / 月三格，空周期是
  /// 空环 +「—」；有年目标时只画有目标的环，每页最多三个），底下一行
  /// 是「今日 6.2k / 10k」（第一条目标）。一行高、或矮到环不足
  /// [_kLanguageGoalsMinRing] 时换成紧凑样子：每条目标一个小环 + 数值 / 目标 + 度量，并排放不下才分页。整块是这种语言的颜色（色块外观的底色、分区卡外观的环色，
  /// [studyGoalHue]），标题「日本語 目标」。没有这种语言的目标时是「为 X 添加目标」，
  /// 点按开目标面板并预填该语言；有目标时点按进「目标」设置子页。
  ///
  /// 用户在编辑态挑了目标（[HomeWidgetItem.goals]）时只画挑的那几条、照挑的顺序
  /// （[studyGoalPickedRingSlots]）；挑的目标语言都相同时标题是那种语言，否则是「目标」。
  /// 挑的记录都删了就回到自动。
  Widget _languageGoalsCell(FushiDesignTokens tokens, HomeWidgetItem item) {
    final WidgetGoalsInput input = _studyGoalsInput();
    final List<StudyGoalProgress> all = _initialLoadDone
        ? _studyGoalProgress(input)
        : const <StudyGoalProgress>[];
    final List<StudyGoalProgress> picked = studyGoalPickedProgress(
      all,
      item.goals,
    );
    final ({String? language})? shared = picked.isEmpty
        ? (language: item.language)
        : studyGoalsSharedLanguage(picked);
    final String? language = shared == null ? item.language : shared.language;
    final String languageLabel = studyGoalLanguageLabel(language);
    final List<StudyGoalProgress> mine = picked.isNotEmpty
        ? picked
        : <StudyGoalProgress>[
            for (final StudyGoalProgress p in all)
              if (studyGoalSameLanguage(p.goal.language, item.language)) p,
          ];
    final bool empty = _initialLoadDone && mine.isEmpty;
    final String slotKey = item.language ?? 'all';
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final bool dense = homeWidgetIsDense(c.maxHeight);
        final Widget child;
        if (!_initialLoadDone) {
          child = const HomeWidgetOverflowClip(child: HomeGoalSkeleton());
        } else if (empty) {
          child = _fitCenter(
            Builder(
              builder: (BuildContext context) {
                final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
                final Color muted = style?.muted ?? tokens.surfaces.onVariant;
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    FushiIcon(FushiIcons.add, size: 16, color: muted),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        t.home_language_goals_empty(
                          language: studyGoalLanguageLabel(item.language),
                        ),
                        key: const ValueKey<String>(
                          'home-language-goals-empty',
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.type.metadata.copyWith(color: muted),
                      ),
                    ),
                  ],
                );
              },
            ),
          );
        } else {
          child = _languageGoalsRings(
            tokens,
            mine,
            input,
            language: language,
            dense: dense,
            oneRow: item.size.rows <= 1,
            picked: picked.isNotEmpty,
            slotKey: slotKey,
          );
        }
        return HomeWidgetFrame(
          key: ValueKey<String>('home-language-goals-card/$slotKey'),
          title: shared == null
              ? t.home_language_goals_mixed_title
              : t.home_language_goals_title(language: languageLabel),
          icon: FushiIcons.language,
          dense: dense,
          onTap: () => unawaited(
            empty ? _addLanguageGoal(item.language) : _openStudyGoalsSettings(),
          ),
          tapKey: ValueKey<String>('home-language-goals-open/$slotKey'),
          child: child,
        );
      },
    );
  }

  /// 「语言目标」格的环 + 底行（mockup `.rings3` + `.mini`）；环位见
  /// [studyGoalRingSlots]。一行高（[oneRow]）或环小于 [_kLanguageGoalsMinRing] 时是
  /// 紧凑样子（[_languageGoalsCompact]）；用户挑了几条目标（[picked]）时紧凑样子是
  /// 一组可滑的页（与「今日」格同一个 [HomeTodayGoalPager]），一条目标一页。
  Widget _languageGoalsRings(
    FushiDesignTokens tokens,
    List<StudyGoalProgress> goals,
    WidgetGoalsInput input, {
    required String? language,
    required bool dense,
    required bool oneRow,
    required bool picked,
    required String slotKey,
  }) {
    final List<StudyGoalRingSlot> slots = _languageGoalsSlots(
      picked
          ? studyGoalPickedRingSlots(goals, input)
          : studyGoalRingSlots(goals, input),
      input,
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
        final Color muted = style?.muted ?? tokens.surfaces.onVariant;
        final Color strong = style?.foreground ?? tokens.surfaces.onSurface;
        final TextStyle caption = tokens.type.metadata.copyWith(color: muted);
        // 环色跟各自目标的语言（挑的目标可以混语言），带完成状态（[StudyGoalRing]）；
        // 环够大时环心写百分数。
        Widget ring(StudyGoalProgress? g, double size) => _studyGoalRingFor(
          context,
          g,
          size: size,
          showPercent: size >= 44,
          language: language,
          // 周 / 月目标：一行高的小环画今天的份额（与旁边「x / y 今天」同一个数）；
          // 两行起的大环照旧是周期进度（环下另写今天一行）。
          dual: size < _kDualRingMinSize,
        );

        // 大环与紧凑行共用翻页逻辑。年目标排在月目标之后，不能被三环上限截掉。
        List<StudyGoalProgress> occupied(List<StudyGoalRingSlot> entries) =>
            <StudyGoalProgress>[
              for (final StudyGoalRingSlot slot in entries) ?slot.progress,
            ];
        Widget paged(
          List<StudyGoalRingSlot> entries,
          int perPage,
          Widget Function(List<StudyGoalRingSlot>, BoxConstraints) row,
        ) {
          if (entries.length <= perPage) return row(entries, box);
          final int pages = (entries.length / perPage).ceil();
          final int page = (_languageGoalsPage[slotKey] ?? 0).clamp(
            0,
            pages - 1,
          );
          List<StudyGoalRingSlot> part(int i) =>
              entries.skip(i * perPage).take(perPage).toList();
          return HomeTodayGoalPager(
            key: ValueKey<String>('home-language-goals-pager/$slotKey'),
            count: pages,
            page: page,
            dotColor: strong,
            dotLabel: (int i) => t.home_today_goal_page(
              goal: <String>[
                for (final StudyGoalProgress g in occupied(part(i)))
                  studyGoalProgressLabel(g, input),
              ].join(', '),
            ),
            onPageChanged: (int i) => _languageGoalsPage[slotKey] = i,
            pageBuilder: (BuildContext context, int i) => LayoutBuilder(
              builder: (BuildContext context, BoxConstraints pageBox) =>
                  row(part(i), pageBox),
            ),
          );
        }

        final List<StudyGoalProgress> shown = occupied(slots);
        // 环的大小随格子：等分的宽与（扣掉环下标签、底行后的）高里取小的。
        const double labelExtent = 18;
        const double lineExtent = 22;
        final int columns = math.min(slots.length, kStudyGoalRingSlots);
        final double byWidth = (box.maxWidth - 8.0 * (columns + 1)) / columns;
        final double byHeight =
            box.maxHeight - labelExtent - (dense ? 0 : lineExtent);
        final double fitted = math.min(byWidth, byHeight);
        // 窄而高（1 列 × 2 行）：三个环并排时标签全成省略号，改成一行一条目标。
        if (!oneRow &&
            slots.length == columns &&
            columns > 1 &&
            box.maxWidth / columns < _kLanguageGoalsRingColumn) {
          if (box.maxHeight >= shown.length * _kLanguageGoalsRowMin) {
            final double rowHeight = math.min(
              box.maxHeight / shown.length,
              _kLanguageGoalsRowMax,
            );
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                for (final StudyGoalProgress g in shown)
                  SizedBox(
                    height: rowHeight,
                    child: _languageGoalsCompact(
                      context,
                      <StudyGoalProgress>[g],
                      input,
                      ring: ring,
                      box: BoxConstraints(
                        maxWidth: box.maxWidth,
                        maxHeight: rowHeight - 14,
                      ),
                      showLanguage: studyGoalsSharedLanguage(shown) == null,
                    ),
                  ),
              ],
            );
          }
        }
        // 一行高的格子或环放不下 → 紧凑样子。顺序与大环相同，只跳过空环。
        if (oneRow || fitted < _kLanguageGoalsMinRing) {
          final bool showLanguage = studyGoalsSharedLanguage(shown) == null;
          final int perPage = (box.maxWidth / _kLanguageGoalsCompactMinWidth)
              .floor()
              .clamp(1, kStudyGoalRingSlots);
          return paged(
            slots.where((StudyGoalRingSlot s) => s.progress != null).toList(),
            perPage,
            (List<StudyGoalRingSlot> part, BoxConstraints rowBox) =>
                _languageGoalsCompact(
                  context,
                  occupied(part),
                  input,
                  ring: ring,
                  box: rowBox,
                  showLanguage: showLanguage,
                ),
          );
        }
        // 大格里环跟着放大（环下最多三行字），不缩在一大块中间。
        final double ringSize = math.max(
          math.min(fitted, 64),
          math.min(
            math.min(byWidth, _kLanguageGoalsMaxRing),
            box.maxHeight -
                MediaQuery.textScalerOf(context).scale(_kLanguageGoalsCaption),
          ),
        );

        Widget slotView(StudyGoalRingSlot slot) {
          final StudyGoalProgress? g = slot.progress;
          final bool done = g?.state.reached ?? false;
          return Semantics(
            key: ValueKey<String>('home-language-goals-ring-${slot.key}'),
            container: true,
            label: g == null
                ? '${studyGoalPeriodShortLabel(StudyGoalPeriod.fromWire(slot.key))} · —'
                : studyGoalSemanticsLabel(g, studyGoalProgressLabel(g, input)),
            excludeSemantics: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Opacity(
                  opacity: g == null ? 0.45 : 1,
                  child: ring(g, ringSize),
                ),
                const SizedBox(height: 3),
                Text(
                  slot.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: caption.copyWith(
                    color: done ? strong : muted,
                    fontWeight: done ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
                // 每个环自己的「已完成 / 目标」（旧版只有一条底行写第一条目标，摆在别的环
                // 下面容易看成那个环的数）。
                if (g != null && !dense)
                  Text(
                    _studyGoalPairText(g),
                    key: ValueKey<String>(
                      'home-language-goals-pair-${slot.key}',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: caption.copyWith(
                      color: strong,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if (g != null && !dense && g.id == StudyGoalId.booksCompleted)
                  Text(
                    studyGoalStatusLabel(g),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: caption,
                  ),
                // 周 / 月目标：今天的份额（「12 / 20 今天」/「休息日」/「本周已完成」）。
                if (g != null && !dense && g.splitsPeriod)
                  Text(
                    studyGoalTodayText(g).short,
                    key: ValueKey<String>(
                      'home-language-goals-today-${slot.key}',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: caption,
                  ),
              ],
            ),
          );
        }

        return paged(
          slots,
          kStudyGoalRingSlots,
          (List<StudyGoalRingSlot> part, BoxConstraints rowBox) => FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(
              width: rowBox.maxWidth,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (final StudyGoalRingSlot slot in part)
                    Flexible(child: slotView(slot)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 「数值 / 目标」紧凑写法（[studyGoalCompactPair]，与系统小组件、设置行同一个
  /// 格式化：「3.7K / 10K」「24m / 30m」）。
  String _studyGoalPairText(StudyGoalProgress g) {
    final ({String value, String target}) pair = studyGoalCompactPair(
      g.value,
      g.target,
      isTime: g.id.isTime,
    );
    return '${pair.value} / ${pair.target}';
  }

  /// 环位标签补度量名：固定「日 / 周 / 月」三环（每个周期至多一条目标）时环下只写
  /// 周期，三条目标度量不同（中文：每日字数 + 每周观看）时认不出哪个环是什么——
  /// 这时写成「字数 · 日」「观看 · 周」。度量都相同、或一条目标一环（标签本来就是
  /// 度量）时原样。
  List<StudyGoalRingSlot> _languageGoalsSlots(
    List<StudyGoalRingSlot> slots,
    WidgetGoalsInput input,
  ) {
    final List<StudyGoalProgress> present = <StudyGoalProgress>[
      for (final StudyGoalRingSlot slot in slots) ?slot.progress,
    ];
    final bool byPeriod = slots.every(
      (StudyGoalRingSlot slot) =>
          StudyGoalPeriod.values.any((StudyGoalPeriod p) => p.wire == slot.key),
    );
    final bool mixedMetrics =
        present.map((StudyGoalProgress g) => g.goal.metric).toSet().length > 1;
    if (!byPeriod || !mixedMetrics) return slots;
    return <StudyGoalRingSlot>[
      for (final StudyGoalRingSlot slot in slots)
        slot.progress == null
            ? slot
            : StudyGoalRingSlot(
                key: slot.key,
                caption:
                    '${studyGoalMetricShortLabel(slot.progress!.goal.metric, unit: input.unitOf(slot.progress!.goal))}'
                    ' · ${studyGoalPeriodAbbrLabel(slot.progress!.goal.period)}',
                progress: slot.progress,
              ),
    ];
  }

  /// 「语言目标」格矮的时候（一行高）：[goals] 并排，每条是起始侧一个环 + 「已完成 /
  /// 目标」+ 度量（「Watching · Today」「Chars / wk」；语言不全相同时 [showLanguage]
  /// 带语言名）。用户 2026-11 反馈：只有环和「0 分钟」看不出是哪个目标、离目标多远。
  Widget _languageGoalsCompact(
    BuildContext context,
    List<StudyGoalProgress> goals,
    WidgetGoalsInput input, {
    required Widget Function(StudyGoalProgress? goal, double size) ring,
    required BoxConstraints box,
    required bool showLanguage,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final HomeWidgetStyle? style = HomeWidgetStyle.maybeOf(context);
    final Color muted = style?.muted ?? tokens.surfaces.onVariant;
    final double ringSize = box.maxHeight.clamp(22.0, 40.0);
    Widget entry(StudyGoalProgress goal) {
      final ({String value, String? unit}) figure = studyGoalFigure(
        goal,
        input,
      );
      final StudyGoal labelled = showLanguage
          ? goal.goal
          : goal.goal.copyWith(language: () => null);
      final String metric = studyGoalShortLabel(
        labelled,
        unitChoice: input.unitChoice,
      );
      // 周 / 月目标（设计 C）：大字是今天「12 / 20」，小字「度量 · 今天 · 按计划」；
      // 今天没有份额（休息日 / 周期已达成）时大字回到周期数值、小字写状态。
      final StudyGoalTodayText? today = goal.splitsPeriod
          ? studyGoalTodayText(goal)
          : null;
      final bool todayFigure = today != null && goal.todayShare > 0;
      return Semantics(
        key: ValueKey<String>('home-language-goals-compact/${goal.goal.id}'),
        container: true,
        label: studyGoalSemanticsLabel(
          goal,
          studyGoalProgressLabel(goal, input),
        ),
        excludeSemantics: true,
        child: Row(
          children: <Widget>[
            ring(goal, ringSize),
            const SizedBox(width: 10),
            Expanded(
              // 数值缩放着放得下；度量那行保持可读字号，放不下就省略。格子矮于两行字时
              // 整块等比缩小（不溢出）。
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints text) =>
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: SizedBox(
                        width: text.maxWidth,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: AlignmentDirectional.centerStart,
                              child: HomeWidgetFigure(
                                value: todayFigure
                                    ? '${today.value} / ${today.share}'
                                    : _studyGoalPairText(goal),
                                // 周 / 月目标的今天份额：单位处写「今天」（「1.2K / 7K
                                // 今天」），小字只剩度量与进度。
                                unit: todayFigure
                                    ? t.study_goal_today_word
                                    : goal.id.isTime
                                    ? null
                                    : figure.unit,
                              ),
                            ),
                            Text(
                              today != null
                                  ? todayFigure
                                        ? '$metric · ${today.pace}'
                                        : '$metric · ${today.short}'
                                  : goal.restDay && !goal.state.reached
                                  ? '$metric · ${t.study_goal_status_rest_day}'
                                  : goal.goal.period == StudyGoalPeriod.daily
                                  ? '$metric · ${t.stat_today}'
                                  : metric,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.type.metadata.copyWith(
                                color: muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
              ),
            ),
          ],
        ),
      );
    }

    return KeyedSubtree(
      key: const ValueKey<String>('home-language-goals-compact'),
      child: Row(
        children: <Widget>[
          for (int i = 0; i < goals.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: 12),
            Expanded(child: entry(goals[i])),
          ],
        ],
      ),
    );
  }

  // ── 最近添加 / 追踪 ──────────────────────────────────────────────────────

  /// 「最近添加」（设计稿 2026-12-22）：封面立着直接摆在页面上，不套底色——
  /// - 够宽时是封面架（[_recentShelf]）：封面 + 标题一行 + 副行一行；
  /// - 1 列宽的窄格、或矮得放不下封面时：分区卡里的条目小行（[_widgetMiniList]）。
  /// 同一合集已在数据层合成一项（扇形 + 卷数）；「继续」里已有的去重。
  Widget _recentCell(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<MediaItem> books,
  ) {
    final List<_ContinueEntry> list = _initialLoadDone
        ? _recentlyAddedEntries(appModel, books)
        : const <_ContinueEntry>[];
    final DateTime now = DateTime.now();
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final bool shelf =
            list.isNotEmpty &&
            homeWidgetIsWide(c.maxWidth) &&
            c.maxHeight >= _kRecentShelfMinHeight;
        return HomeWidgetFrame(
          key: const ValueKey<String>('home-recent-card'),
          title: t.home_recently_added,
          icon: FushiIcons.schedule,
          dense: false,
          bare: shelf,
          titleInset: shelf && _editingWidgets ? 20 : 0,
          child: list.isEmpty
              ? _widgetEmptyLine(
                  FushiIcons.schedule,
                  _initialLoadDone ? t.home_widget_recent_empty : '',
                )
              : LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints box) => shelf
                      ? _recentShelf(tokens, appModel, list, box.biggest, now)
                      : _widgetMiniList(
                          tokens: tokens,
                          appModel: appModel,
                          key: const ValueKey<String>('home-recent-list'),
                          keyPrefix: 'home-recent-item',
                          entries: list,
                          area: box.biggest,
                          subtitleOf: (_ContinueEntry e) =>
                              _recentSubtitle(e, now),
                        ),
                ),
        );
      },
    );
  }

  /// 封面架：宽格铺成整齐的几行几列（列数按高度限出的封面宽取整，封面宽撑满一行），
  /// 窄格（手机）一行横滑、封面按高度撑满，全部条目可达。
  Widget _recentShelf(
    FushiDesignTokens tokens,
    AppModel appModel,
    List<_ContinueEntry> list,
    Size area,
    DateTime now,
  ) {
    const double gap = 16;
    const double textGap = 8;
    final FushiAppleMetrics m = FushiAppleMetrics.of(context);
    final TextStyle title = appleTextStyle(
      context,
      size: 13 * m.scale,
      weight: FontWeight.w600,
      height: 1.3,
      color: tokens.surfaces.onSurface,
    );
    final TextStyle meta = appleTextStyle(
      context,
      size: 11 * m.scale,
      height: 1.35,
      color: tokens.surfaces.onVariant,
    );
    final double textExtent =
        textGap +
        homeWidgetLineExtent(context, title) +
        homeWidgetLineExtent(context, meta);
    Widget tile(int i, double coverWidth, double coverHeight, bool landscape) =>
        SizedBox(
          width: coverWidth,
          child: FushiStaggeredEntrance(
            index: i,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: coverWidth,
                  height: coverHeight,
                  child: _recentCover(
                    tokens,
                    appModel,
                    list[i],
                    i,
                    landscape: landscape,
                  ),
                ),
                const SizedBox(height: textGap),
                Text(
                  list[i].collectionName ?? list[i].title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: title,
                ),
                Text(
                  _recentSubtitle(list[i], now),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: meta,
                ),
              ],
            ),
          ),
        );
    // 窄而高：横滑一行会让一张封面占满整格，改成多行封面墙。
    final double rowMin = area.width < _kRecentGridMinWidth
        ? _kRecentNarrowRowMin
        : _kRecentRowMin;
    final int fits = math.max(
      1,
      ((area.height + gap) / (rowMin + gap)).floor(),
    );
    if (area.width < _kRecentGridMinWidth && fits == 1) {
      final double cover = math.max(60, area.height - textExtent);
      return FushiShadowBleedViewport(
        bleed: _homeRowBleed(context, tokens, area.width, vertical: 12),
        builder: (BuildContext _, EdgeInsets padding) => SectionSwipeCascade(
          child: HorizontalDragScrollable(
            child: ListView.separated(
              key: const ValueKey<String>('home-recent-shelf'),
              scrollDirection: Axis.horizontal,
              physics: desktopAwareScrollPhysics(),
              padding: padding,
              itemCount: list.length,
              separatorBuilder: (BuildContext _, int _) =>
                  const SizedBox(width: 12),
              itemBuilder: (BuildContext _, int i) => HomeCoverOrientation(
                image: _videoCoverImage(list[i]),
                builder: (BuildContext _, bool landscape) => tile(
                  i,
                  cover * (landscape ? kHomeStillAspect : _kRecentPosterAspect),
                  cover,
                  landscape,
                ),
              ),
            ),
          ),
        ),
      );
    }
    double coverHeightFor(int rows) =>
        math.max(60, (area.height - gap * (rows - 1)) / rows - textExtent);
    // 再多也放不下的不探测：按最窄的竖封面估上限。
    final int most = math.min(
      list.length,
      fits *
          (area.width / (coverHeightFor(fits) * _kRecentPosterAspect * 0.7))
              .ceil(),
    );
    return HomeCoverOrientations(
      images: <ImageProvider?>[
        for (int i = 0; i < most; i++) _videoCoverImage(list[i]),
      ],
      builder: (BuildContext context, List<bool> landscape) {
        final List<double> aspects = <double>[
          for (final bool still in landscape)
            still ? kHomeStillAspect : _kRecentPosterAspect,
        ];
        return Column(
          key: const ValueKey<String>('home-recent-shelf'),
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: gap,
          children: <Widget>[
            for (final HomeShelfRow row in packHomeShelfToFill(
              aspects,
              width: area.width,
              coverHeightFor: coverHeightFor,
              maxRows: fits,
              gap: gap,
            ))
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: gap,
                children: <Widget>[
                  for (int i = row.start; i < row.start + row.count; i++)
                    tile(
                      i,
                      // 浮点余量：整行加起来不能比格子宽。
                      (row.coverHeight * aspects[i] * row.stretch * 100)
                              .floor() /
                          100,
                      row.coverHeight,
                      landscape[i],
                    ),
                ],
              ),
          ],
        );
      },
    );
  }

  /// 封面架上的一本：与书架同一套封面材质；合集项把另外几本叠在后面。
  Widget _recentCover(
    FushiDesignTokens tokens,
    AppModel appModel,
    _ContinueEntry entry,
    int index, {
    required bool landscape,
  }) {
    final ShelfCoverMaterial material = _continueMaterial(entry);
    final List<Widget> behind = <Widget>[
      for (final MediaItem book in entry.seriesBooks)
        _continueCover(
          tokens,
          appModel,
          _ContinueEntry(
            kind: _bookMediaKind(book),
            title: ReaderFushiSource.instance.getDisplayTitleFromMediaItem(
              book,
            ),
            recentMs: 0,
            book: book,
          ),
        ),
    ];
    return FushiHoverLift(
      builder: (BuildContext context, bool _) => shelfCoverCard(
        key: ValueKey<String>('home-recent-block/$index'),
        borderRadius: shelfCoverRadius(context),
        onTap: () => unawaited(_openContinueEntry(appModel, entry)),
        child: ShelfCoverMaterialScope(
          material: material,
          child: ShelfCoverFrame(
            stackedCovers: behind.isEmpty ? null : behind,
            child: _continueCover(
              tokens,
              appModel,
              entry,
              landscape: landscape,
            ),
          ),
        ),
      ),
    );
  }

  /// 媒体追踪同步状态（模块门控在可用性判据里）。没有挡路的问题且发过 / 正在发
  /// 更新时画「最近同步」（[HomeTrackingFeedCard]，1×1～6×2 按格子实际大小排版）；
  /// 否则（要重新登录 / 待关联 / 从未发过）是 [HomeTrackingPanel]。
  Widget _trackingCell(AppModel appModel, List<MediaItem> books) {
    final HomeTrackingSummary summary = HomeTrackingSummary.of(_tracking);
    // 没有挡路的问题（要重新登录 / 待关联）时显示「最近同步」：最新一条发送打头，
    // 格子越大带出越多（home_tracking_feed.dart）。
    final HomeTrackingFeed? feed = HomeTrackingFeed.of(
      _tracking,
      summary,
      DateTime.now(),
    );
    if (feed != null) {
      return HomeTrackingFeedCard(
        key: const ValueKey<String>('home-tracking-card'),
        feed: feed,
        coverOf: (MediaTrackingRecentSend send) => _trackingCoverOf(
          appModel,
          books,
          mediaType: send.mediaType,
          mediaKey: send.mediaKey,
          title: send.mediaTitle,
          volumeBookKey: _tracking.seriesVolumeBookOf(send),
        ),
        onOpen: () => _openTrackingPage(
          summary,
          tab: feed.state == HomeTrackingFeedState.failed
              ? TrackingPageTab.attention
              : TrackingPageTab.activity,
        ),
      );
    }
    return HomeTrackingPanel(
      key: const ValueKey<String>('home-tracking-card'),
      summary: summary,
      todos: homeTrackingTodos(_tracking),
      coverOf: (HomeTrackingTodo todo) => _trackingCoverOf(
        appModel,
        books,
        mediaType: todo.mediaType,
        mediaKey: todo.mediaKey,
        title: todo.title,
      ),
      onOpen: () => _openTrackingPage(summary),
    );
  }
}

// ── 按实际尺寸排版的阈值（逻辑像素） ──────────────────────────────────────

/// 「最近添加」竖封面的宽高比。
const double _kRecentPosterAspect = 1 / 1.5;

/// 条目小行里剧照的最大宽度。
const double _kMiniStillMaxWidth = 84;

/// 「继续」主卡在左右分割里占的宽度比例 / 上下分割里占的高度比例。
const double _kContinueHeroShare = 0.55;
const double _kContinueHeroShareMin = 0.45;
const double _kContinueHeroShareMax = 0.64;
const double _kContinueHeroStackShare = 0.6;

/// 「继续」上下分割时主卡至少多高（再矮就只放主卡）。
const double _kContinueHeroMinHeight = 100;

/// 「继续」左右分割的最小格宽与最小宽高比（其余条目那段至少约 200 宽）。
const double _kContinueSideMinWidth = 460;

/// 「继续阅读 / 观看 / 游玩」改用大卡的下限（整格尺寸）。
const double _kContinueKindHeroMinWidth = 560;
const double _kContinueKindHeroMinHeight = 200;
const double _kContinueSideMinAspect = 1.5;

/// 「继续」上下分割时其余条目那段的最小高度。
const double _kContinueMiniSideMin = 64;

/// 主卡旁「继续」其余条目一行至少多高（比卡内条目小行宽松，封面看得清）。
const double _kContinueSideRowMin = 60;

/// 「最近添加」封面架：整格至少多高（再矮退回条目小行）、一行至少多高、多宽起铺成
/// 几行几列（更窄是一行横滑）。
const double _kRecentShelfMinHeight = 170;
const double _kRecentRowMin = 200;
const double _kRecentNarrowRowMin = 170;
const double _kRecentGridMinWidth = 560;

/// 墨水屏主卡旁的封面卡横滑行最高多高；更高就改铺条目小行（封面放大没有意义，
/// 多列条目更有用）。
const double _kContinueCoverRowMax = 300;

/// 「过去一周」合计大字那一行的高（默认字号；随文字缩放）。
const double _kWeekFigureExtent = 44;

/// 条目小行：行高范围、每列最小宽、间距。
const double _kMiniRowMin = 52;
const double _kMiniRowMax = 120;
const double _kMiniTileMinWidth = 220;
const double _kMiniGap = 8;

/// 条目小行两列之间的间距：比行距宽，前一列的标题 / 进度条不贴着后一列的封面。
const double _kMiniColumnGap = 20;

/// 条目小行里进度条占的高度（上间距 6 + 条 3）。
const double _kMiniProgressExtent = 9;

/// 「今日」内容区够宽时柱条挂在结束侧、够高时挂在下面；挂在下面时主体最多占多高。
const double _kTodayBarsSideWidth = 300;
const double _kTodayBarsBelowHeight = 130;

/// 「今日」宽格从这么高起也改成上下排（两行高的格子）。
const double _kTodayStackMinHeight = 160;

/// 当天明细摆在大字旁边时：大字至少留这么宽，明细至多这么高。
const double _kTodayMainMinWidth = 170;
const double _kTodayDetailsMaxHeight = 104;
const double _kTodayMainMaxHeight = 72;

/// 「今日」目标翻页：主体要多高（柱条挂下面时）、主目标头部约占多高、其余目标每行多高。
const double _kTodayGoalsMainMaxHeight = 140;
const double _kTodayGoalHeadHeight = 82;
const double _kTodayGoalRowHeight = 20;

/// 「今日」目标翻页的一页窄于它时不写「标签 · 进度」小字行。
const double _kTodayGoalLabelMinWidth = 150;

/// 「今日」格总览版式：带进度条的一行高、末行「还有 N 个」的高。
const double _kTodayOverviewRowHeight = 32;
const double _kTodayOverviewMoreHeight = 18;

/// 「语言目标」格的环小于它（一行高的格子）就换紧凑样子：一个环 + 数值。
const double _kLanguageGoalsMinRing = 32;

/// 三环并排时每环至少这么宽才写得下标签；更窄时一行一条目标，行高在下面两档之间。
const double _kLanguageGoalsRingColumn = 84;
const double _kLanguageGoalsRowMin = 38;
const double _kLanguageGoalsRowMax = 72;

/// 大格三环的环径上限，与环下三行字占的高（默认字号）。
const double _kLanguageGoalsMaxRing = 128;
const double _kLanguageGoalsCaption = 72;

/// 周 / 月目标的双环（里圈今天、外圈周期）至少这么大才画两圈；更小只画今天一圈。
const double _kDualRingMinSize = 48;

/// 一行高「语言目标」格里并排的一条目标至少要这么宽（环 + 「800 / 1K 字」+ 度量）。
const double _kLanguageGoalsCompactMinWidth = 170;

/// 「今日」结束侧近 7 天柱条占内容宽的比例，与上限（7 根 12px 细柱 + 6 道 5px 间隔）。
const double _kTodayBarsWidthShare = 0.2;
const double _kTodayBarsMinWidth = 88;

/// 让位后还剩不到这么宽就不画柱条（7 根柱挤成线看不出高低）。
const double _kTodayBarsLeastWidth = 48;

/// 「今日」目标环与文字的间距；副行时长前的时钟图标连同间距占多宽。
const double _kTodayRingGap = 14;
const double _kTodayTimeIconExtent = 17;
const double _kTodayBarsMaxWidth = 7 * 12 + 6 * 5;

/// 「继续」主角怎么分：只放主卡 / 其余条目挂在主卡旁 / 挂在主卡下。
enum _ContinueSplit { none, side, below }

/// [area] 大小的「继续」主角格子怎么分（[count] 条条目；[minSide] = 上下分割时
/// 其余条目那段的最小高度）。纯函数。
_ContinueSplit _continueSplitFor(
  Size area,
  int count, {
  required double minSide,
}) {
  if (count < 2) return _ContinueSplit.none;
  if (area.width >= _kContinueSideMinWidth &&
      area.width / math.max(1, area.height) >= _kContinueSideMinAspect) {
    return _ContinueSplit.side;
  }
  const double gap = kFushiCoverBlockSpacing;
  final double hero = (area.height - gap) * _kContinueHeroStackShare;
  final double side = area.height - gap - hero;
  if (hero >= _kContinueHeroMinHeight && side >= minSide) {
    return _ContinueSplit.below;
  }
  return _ContinueSplit.none;
}

/// 条目小行文字区里文字区宽于它才放单行标题；更窄（半栏 1 列）时标题放两行。
const double _kMiniNarrowTextWidth = 120;

/// 条目小行的文字区放哪几行：标题行数、放不放副行 / 眉标。
typedef _MiniTileLines = ({int title, bool subtitle, bool eyebrow});

/// 按 [height] 挑条目小行放哪几行（纯函数）：先放一行标题；[narrow] 时再放第二行
/// 标题；剩下的高度够一整行才放副行（进度），再够才放眉标——放不下的整行不放，
/// 不会裁出半行字。
_MiniTileLines _miniTileLines({
  required double height,
  required bool narrow,
  required double titleLine,
  required double metaLine,
  required double browLine,
  required bool hasSubtitle,
  required bool hasEyebrow,
}) {
  double left = height - titleLine;
  int title = 1;
  if (narrow && left >= titleLine) {
    title = 2;
    left -= titleLine;
  }
  final bool subtitle = hasSubtitle && left >= metaLine;
  if (subtitle) left -= metaLine;
  final bool eyebrow = hasEyebrow && left >= browLine;
  return (title: title, subtitle: subtitle, eyebrow: eyebrow);
}

/// [style] 一行字的实际高度（含系统字号缩放）。
double _lineHeight(BuildContext context, TextStyle style) {
  final TextPainter painter = TextPainter(
    text: TextSpan(text: 'Ag漢', style: style),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final double h = painter.height;
  painter.dispose();
  return h;
}

/// 首页「收藏句子」一句的来源作品显示名（与收藏夹 `_displayBookTitleFor` 同口径）：
/// 视频按库行（[videoRow]）现取（改名直写行），网页收藏标题快照即网页名，其余按
/// bookKey 过 override 门面。
String _homeFavoriteTitle(FavoriteSentence f, VideoBookRow? videoRow) {
  final String raw = f.bookTitle;
  final String? key = f.bookKey;
  if (key == null || key.isEmpty) return raw;
  if (f.source == kFavoriteSentenceSourceWeb) return raw.isEmpty ? key : raw;
  if (f.source == kFavoriteSentenceSourceVideo) {
    return videoRow != null ? displayTitleForVideo(videoRow) : raw;
  }
  final String display = displayTitleForBook(bookKey: key, rawTitle: raw);
  return display.isEmpty ? raw : display;
}

/// 首页「待发卡片」小组件的 Riverpod 装配（放在首页这边：小组件本体只管画，不连制卡链）：订阅待发队列张数
/// （[pendingMineCountProvider]，队列表一变就重读），画 [HomePendingCardsPanel]。
class HomePendingCardsCard extends ConsumerWidget {
  const HomePendingCardsCard({super.key, required this.onOpen});

  /// 点块本身：进待发卡片列表。
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return HomePendingCardsPanel(
      count: ref.watch(pendingMineCountProvider).valueOrNull,
      recent:
          ref.watch(pendingMineRecentProvider).valueOrNull ??
          const <PendingMineRow>[],
      onOpen: onOpen,
    );
  }
}

/// 首页顶部「有卡还没发到 Anki」提醒的 Riverpod 装配：订阅待发队列张数，画 [HomePendingCardsNotice]。
class HomePendingCardsNoticeSlot extends ConsumerWidget {
  const HomePendingCardsNoticeSlot({
    super.key,
    required this.widgetPlaced,
    required this.onOpen,
  });

  /// 首页这份布局里已经有「待发卡片」小组件：不再提醒第二遍。
  final bool widgetPlaced;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) => HomePendingCardsNotice(
    count: ref.watch(pendingMineCountProvider).valueOrNull,
    widgetPlaced: widgetPlaced,
    onOpen: onOpen,
  );
}
