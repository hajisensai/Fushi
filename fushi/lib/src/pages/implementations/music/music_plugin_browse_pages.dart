part of 'music_plugin_pages.dart';

// 插件原生浏览（能力 `browse`，docs/specs/2026-10-28-music-plugins.md §4 / §5）：
// - 可点标签（[MusicPluginTagChips]）：作品行显示前几个，专辑详情显示全部；点了进带这个条件的列表；
// - 带条件的作品列表（[MusicPluginBrowseListPage]）：顶部是当前条件（可移除 / 追加）、开关、
//   单选筛选与排序，按插件的 hasMore 续载（空页不当到头，见 [MusicPluginPager]），下一批失败
//   保留已有结果并给重试；列表页留在路由栈里，
//   从作品详情返回时条件、排序与滚动位置原样都在；
// - 分类目录（[MusicPluginCatalogPage]）：标签 / 声优 / 社团……用户打开时才分页取；
// - 音源推荐页顶部的浏览入口（[MusicPluginBrowseBar]）：全部作品 + 各分类目录。

/// 筛选项定义缓存：按插件 id + 版本记（插件更新后换键重取）。只缓存取到的值、不缓存在途
/// Future（取失败下次重取；Future 绑定创建它的 zone，跨 zone 复用会卡住等待方）。
final Map<String, MusicPluginBrowseSchema> _browseSchemaCache =
    <String, MusicPluginBrowseSchema>{};

Future<MusicPluginBrowseSchema> _browseSchemaOf(
  AppModel app,
  MusicPluginManifest manifest,
) async {
  final String key = '${manifest.id}@${manifest.version}';
  final MusicPluginBrowseSchema? cached = _browseSchemaCache[key];
  if (cached != null) return cached;
  final MusicPluginBrowseSchema schema = await app.musicHost.musicPluginManager
      .source(manifest.id)
      .browseSchema();
  return _browseSchemaCache[key] = schema;
}

/// 打开带 [query] 条件的作品列表。[title] 缺省按条件生成。
Future<void> openMusicPluginBrowseList(
  BuildContext context, {
  required MusicPluginManifest manifest,
  required MusicPluginBrowseQuery query,
  String? title,
}) => _push(
  context,
  MusicPluginBrowseListPage(
    manifest: manifest,
    initialQuery: query,
    title: title,
  ),
);

/// 点一个标签 / 声优 / 社团：进只带这一个条件的作品列表。
Future<void> openMusicPluginTag(
  BuildContext context,
  MusicPluginManifest manifest,
  MusicPluginTag tag,
) => openMusicPluginBrowseList(
  context,
  manifest: manifest,
  query: MusicPluginBrowseQuery(filters: <MusicPluginTag>[tag]),
);

/// 「加载更多」：上一页没带来新条目（[MusicPluginPager.stalled]）时由用户显式续页。
Widget _browseLoadMoreButton(VoidCallback onLoadMore, String keyPrefix) =>
    FushiPressScale(
      child: FushiOutlinedButton.icon(
        key: ValueKey<String>('$keyPrefix-load-more'),
        onPressed: onLoadMore,
        icon: const FushiIcon(FushiIcons.expandMore),
        label: Text(t.music_plugin_browse_load_more),
      ),
    );

/// 列表为空时的占位；插件说还有下一页（空页不等于到头）时附「加载更多」。
Widget _browseEmpty(
  BuildContext context, {
  required String message,
  required MusicPluginPager<Object?> pager,
  required VoidCallback onLoadMore,
  required String keyPrefix,
}) => Center(
  child: FushiPlaceholderMessage(
    icon: FushiIcons.searchOff,
    message: message,
    action: pager.hasMore ? _browseLoadMoreButton(onLoadMore, keyPrefix) : null,
  ),
);

/// 分页列表底部：加载中转圈，下一批失败时一行「重试」（已有结果保留）；上一页没带来新条目
/// 但插件说还有下一页时给「加载更多」（不自动续，插件一直回空页也不会无限请求）。
Widget? _browseFooter(
  BuildContext context, {
  required bool loading,
  required MusicPluginPager<Object?> pager,
  required Object? error,
  required VoidCallback onRetry,
  required VoidCallback onLoadMore,
  required String keyPrefix,
}) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  if (error != null && !loading) {
    return Padding(
      padding: EdgeInsets.all(tokens.spacing.gap),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: tokens.spacing.gap,
        children: <Widget>[
          Flexible(
            child: Text(
              t.music_plugin_browse_label_value(
                label: t.music_plugin_browse_load_more_failed,
                value: musicPluginErrorText(error),
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.bodySmall,
            ),
          ),
          FushiPressScale(
            child: FushiOutlinedButton.icon(
              key: ValueKey<String>('$keyPrefix-retry'),
              onPressed: onRetry,
              icon: const FushiIcon(FushiIcons.refresh),
              label: Text(t.retry),
            ),
          ),
        ],
      ),
    );
  }
  if (!loading && pager.stalled) {
    return Padding(
      padding: EdgeInsets.all(tokens.spacing.gap),
      child: Center(child: _browseLoadMoreButton(onLoadMore, keyPrefix)),
    );
  }
  if (loading || pager.hasMore) {
    return Padding(
      padding: EdgeInsets.all(tokens.spacing.gap),
      child: const FushiLinearProgressIndicator(),
    );
  }
  return null;
}

/// 作品列表条目的身份（同一列表内唯一，跨页去重用）。
String _browseItemKey(Object item) => switch (item) {
  MusicPluginTrack t => 't:${t.id}',
  MusicPluginPlaylist p => 'p:${p.id}',
  MusicPluginAlbum a => 'a:${a.id}',
  _ => 'o:${identityHashCode(item)}',
};

/// 滚到离底部不远、或首屏内容不够一屏时取下一批（下一批失败后不自动重试，等用户点重试）。
bool _nearEnd(Notification n) {
  final ScrollMetrics? m = switch (n) {
    ScrollNotification(:final ScrollMetrics metrics) => metrics,
    ScrollMetricsNotification(:final ScrollMetrics metrics) => metrics,
    _ => null,
  };
  return m != null && m.axis == Axis.vertical && m.extentAfter < 600;
}

/// 一组可点标签。插件声明了 `browse` 时每个标签可点（进带这个条件的列表），否则只是文字。
/// [maxCollapsed] 非空时先只显示这么多个；[expandable] 时末尾给「全部 N 个标签」/「收起」。
class MusicPluginTagChips extends StatefulWidget {
  const MusicPluginTagChips({
    super.key,
    required this.manifest,
    required this.tags,
    this.maxCollapsed,
    this.expandable = true,
    this.singleLine = false,
  });

  final MusicPluginManifest manifest;
  final List<MusicPluginTag> tags;
  final int? maxCollapsed;
  final bool expandable;

  /// 排成一行（宽卡片的固定高度标签行）：放不下的横向滚，不换行、不折叠；与
  /// [expandable] 互斥（一行里没有「全部 N 个」入口，调用方只给想露出的几个）。
  final bool singleLine;

  @override
  State<MusicPluginTagChips> createState() => _MusicPluginTagChipsState();
}

class _MusicPluginTagChipsState extends State<MusicPluginTagChips> {
  bool _expanded = false;

  /// 一个标签：插件声明了 `browse` 时可点（进带这个条件的列表），否则只是文字。
  Widget _chip(BuildContext context, MusicPluginTag tag, bool linkable) {
    final Key key = ValueKey<String>('music-plugin-tag-${tag.facet}-${tag.id}');
    if (!linkable) return FushiChip(key: key, label: Text(tag.name));
    return FushiPressScale(
      child: FushiInputChip(
        key: key,
        dense: true,
        label: Text(tag.name),
        onPressed: () =>
            unawaited(openMusicPluginTag(context, widget.manifest, tag)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<MusicPluginTag> tags = widget.tags;
    final int? max = widget.maxCollapsed;
    final bool collapsible = max != null && tags.length > max;
    final List<MusicPluginTag> shown = collapsible && !_expanded
        ? tags.take(max).toList()
        : tags;
    final bool linkable = widget.manifest.can(MusicPluginCapability.browse);
    if (widget.singleLine) {
      return HorizontalDragScrollable(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: tokens.spacing.gap / 2,
            children: <Widget>[
              for (final MusicPluginTag tag in shown)
                _chip(context, tag, linkable),
            ],
          ),
        ),
      );
    }
    return FushiAnimatedSize(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      alignment: AlignmentDirectional.topStart,
      child: Wrap(
        spacing: tokens.spacing.gap / 2,
        runSpacing: tokens.spacing.gap / 2,
        children: <Widget>[
          for (final MusicPluginTag tag in shown) _chip(context, tag, linkable),
          if (collapsible && widget.expandable)
            FushiPressScale(
              child: FushiActionChipControl(
                key: const ValueKey<String>('music-plugin-tags-toggle'),
                avatar: FushiIcon(
                  _expanded ? FushiIcons.expandLess : FushiIcons.expandMore,
                ),
                label: Text(
                  _expanded
                      ? t.music_plugin_description_less
                      : t.music_plugin_tags_show_all(count: tags.length),
                ),
                onPressed: () => setState(() => _expanded = !_expanded),
              ),
            ),
        ],
      ),
    );
  }
}

/// 带条件的作品列表：条件栏（当前条件可移除 / 追加、开关、单选、排序）+ 续载列表。
class MusicPluginBrowseListPage extends ConsumerWidget {
  const MusicPluginBrowseListPage({
    super.key,
    required this.manifest,
    this.initialQuery = const MusicPluginBrowseQuery(),
    this.title,
  });

  final MusicPluginManifest manifest;
  final MusicPluginBrowseQuery initialQuery;

  /// 页名（推荐段的「查看全部」给段名）；null 按条件生成。
  final String? title;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MusicPluginPageGuard(
    manager: ref.read(musicHostProvider).musicPluginManager,
    pluginId: manifest.id,
    child: _MusicPluginBrowseListPageBody(this),
  );
}

class _MusicPluginBrowseListPageBody extends ConsumerStatefulWidget {
  const _MusicPluginBrowseListPageBody(this.page);
  final MusicPluginBrowseListPage page;

  @override
  ConsumerState<_MusicPluginBrowseListPageBody> createState() =>
      _MusicPluginBrowseListPageState();
}

class _MusicPluginBrowseListPageState
    extends ConsumerState<_MusicPluginBrowseListPageBody> {
  static const int _pageSize = 30;

  late MusicPluginBrowseQuery _query = widget.page.initialQuery;
  MusicPluginBrowseSchema _schema = const MusicPluginBrowseSchema();
  final List<Object> _items = <Object>[];
  MusicPluginHomeKind _kind = MusicPluginHomeKind.albums;
  MusicPluginPager<Object> _pager = MusicPluginPager<Object>(_browseItemKey);
  bool _loading = false;
  Object? _error;

  /// 条件代次：改条件后，在途的旧请求结果丢弃。
  int _generation = 0;

  /// 每次改条件换一个滚动身份：新条件的结果从顶部开始（返回详情时同一条件的位置不动）。
  int _queryRevision = 0;

  MusicPluginSource get _source => ref
      .read(musicHostProvider)
      .musicPluginManager
      .source(widget.page.manifest.id);

  @override
  void initState() {
    super.initState();
    unawaited(_loadSchema());
    unawaited(_loadMore());
  }

  Future<void> _loadSchema() async {
    try {
      final MusicPluginBrowseSchema s = await _browseSchemaOf(
        ref.read(appProvider),
        widget.page.manifest,
      );
      if (mounted) setState(() => _schema = s);
    } on Object {
      // 筛选项取不到只是少了条件控件，列表照常（列表自己的错误另行显示）。
    }
  }

  void _apply(MusicPluginBrowseQuery q) {
    _generation++;
    setState(() {
      _query = q;
      _queryRevision++;
      _items.clear();
      _pager = MusicPluginPager<Object>(_browseItemKey);
      _error = null;
      _loading = false;
    });
    unawaited(_loadMore());
  }

  /// 取下一页；[resume] 为用户点了「加载更多」（解除无进展暂停）。
  Future<void> _loadMore({bool resume = false}) async {
    if (_loading || !_pager.hasMore) return;
    if (resume) _pager.resume();
    final int gen = _generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final MusicPluginBrowseResult r = await _source.browseList(
        _query,
        page: _pager.nextPage,
        pageSize: _pageSize,
      );
      if (!mounted || gen != _generation) return;
      setState(() {
        if (!_pager.started) _kind = r.kind;
        // 续页的种类与首页不同（插件 bug）时丢掉这一批，不混排（这一页算没有进展）。
        _items.addAll(
          _pager.accept(
            r.kind == _kind ? r.items : const <Object>[],
            hasMore: r.hasMore,
          ),
        );
      });
    } on Object catch (e) {
      if (mounted && gen == _generation) setState(() => _error = e);
    } finally {
      if (mounted && gen == _generation) setState(() => _loading = false);
    }
  }

  void _maybeLoadMore(Notification n) {
    if (_pager.canAutoLoad && !_loading && _error == null && _nearEnd(n)) {
      unawaited(_loadMore());
    }
  }

  Future<void> _addFilter(MusicPluginBrowseOption facet) async {
    final MusicPluginTag? tag = await Navigator.of(context)
        .push<MusicPluginTag>(
          adaptivePageRoute<MusicPluginTag>(
            context: context,
            builder: (_) => MusicPluginCatalogPage(
              manifest: widget.page.manifest,
              facet: facet,
              pick: true,
            ),
          ),
        );
    if (tag != null && mounted) _apply(_query.withFilter(tag));
  }

  String get _title {
    final String? given = widget.page.title;
    if (given != null) return given;
    if (_query.filters.isEmpty) return t.music_plugin_browse_all_works;
    return _query.filters.map((MusicPluginTag f) => f.name).join(' · ');
  }

  MusicViewKind get _viewKind => switch (_kind) {
    MusicPluginHomeKind.tracks => MusicViewKind.tracks,
    MusicPluginHomeKind.playlists => MusicViewKind.playlists,
    MusicPluginHomeKind.albums => MusicViewKind.albums,
  };

  /// 菜单触发器（单选 / 排序）：外层菜单接管点击，按钮自身 onPressed 为 null。
  Widget _menuTrigger(IconData icon, String label) => FushiOutlinedButton.icon(
    onPressed: null,
    style: kFushiMenuTriggerButtonStyle,
    icon: FushiIcon(icon, size: 18),
    label: Text(label),
  );

  Widget _conditions(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicPluginBrowseSchema schema = _schema;
    String chipLabel(MusicPluginTag f) => switch (schema.facetLabel(f.facet)) {
      final String facet => t.music_plugin_browse_label_value(
        label: facet,
        value: f.name,
      ),
      null => f.name,
    };
    final List<Widget> chips = <Widget>[
      for (final MusicPluginTag f in _query.filters)
        FushiPressScale(
          child: FushiInputChip(
            key: ValueKey<String>(
              'music-plugin-browse-filter-${f.facet}-${f.id}',
            ),
            label: Text(chipLabel(f)),
            onDeleted: () => _apply(_query.withoutFilter(f)),
            deleteButtonTooltipMessage: t.music_plugin_browse_remove_filter(
              name: f.name,
            ),
          ),
        ),
      if (schema.facets.isNotEmpty)
        FushiOverflowMenu<String>(
          key: const ValueKey<String>('music-plugin-browse-add-filter'),
          tooltip: t.music_plugin_browse_add_filter,
          onSelected: (String id) {
            final MusicPluginBrowseOption facet = schema.facets.firstWhere(
              (MusicPluginBrowseOption f) => f.id == id,
            );
            unawaited(_addFilter(facet));
          },
          items: <PopupMenuEntry<String>>[
            for (final MusicPluginBrowseOption f in schema.facets)
              FushiPopupMenuItem<String>(value: f.id, label: f.label),
          ],
          child: _menuTrigger(FushiIcons.add, t.music_plugin_browse_add_filter),
        ),
      for (final MusicPluginBrowseOption o in schema.toggles)
        FushiPressScale(
          child: FushiFilterChip(
            key: ValueKey<String>('music-plugin-browse-toggle-${o.id}'),
            label: Text(o.label),
            selected: _query.toggles.contains(o.id),
            onSelected: (bool on) => _apply(_query.withToggle(o.id, on: on)),
          ),
        ),
      for (final MusicPluginBrowseChoice c in schema.choices)
        FushiOverflowMenu<String>(
          key: ValueKey<String>('music-plugin-browse-choice-${c.id}'),
          tooltip: c.label,
          // 「不限」用空串作值（选项 id 都是非空串）。
          onSelected: (String v) =>
              _apply(_query.withChoice(c.id, v.isEmpty ? null : v)),
          items: <PopupMenuEntry<String>>[
            FushiPopupMenuItem<String>(
              value: '',
              label: t.music_plugin_browse_any,
              selected: !_query.choices.containsKey(c.id),
            ),
            for (final MusicPluginBrowseOption v in c.values)
              FushiPopupMenuItem<String>(
                value: v.id,
                label: v.label,
                selected: _query.choices[c.id] == v.id,
              ),
          ],
          child: _menuTrigger(
            FushiIcons.filterList,
            t.music_plugin_browse_label_value(
              label: c.label,
              value:
                  c.values
                      .where(
                        (MusicPluginBrowseOption v) =>
                            v.id == _query.choices[c.id],
                      )
                      .firstOrNull
                      ?.label ??
                  t.music_plugin_browse_any,
            ),
          ),
        ),
      if (schema.sorts.isNotEmpty)
        FushiOverflowMenu<String>(
          key: const ValueKey<String>('music-plugin-browse-sort'),
          tooltip: t.sort_by,
          onSelected: (String id) => _apply(_query.withSort(id)),
          items: <PopupMenuEntry<String>>[
            for (final MusicPluginBrowseOption s in schema.sorts)
              FushiPopupMenuItem<String>(
                value: s.id,
                label: s.label,
                selected: _query.sort == s.id,
              ),
          ],
          child: _menuTrigger(
            FushiIcons.sort,
            schema.sorts
                    .where((MusicPluginBrowseOption s) => s.id == _query.sort)
                    .firstOrNull
                    ?.label ??
                t.sort_by,
          ),
        ),
    ];
    if (chips.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: tokens.spacing.gap / 2,
      runSpacing: tokens.spacing.gap / 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: chips,
    );
  }

  /// 页头的「宽卡片」开关：与「色块 / 行」正交，只管 [MusicViewKind.pluginWorks]
  /// 这一维的开（[MusicViewStyle.wide]）与关（清键，不写死当时的专辑样式，这页
  /// 继续跟专辑共用的色块 / 行选择走）。
  FushiToolbarItem _wideCardsToggle(bool on) {
    return FushiToolbarItem(
      key: const ValueKey<String>('music-plugin-wide-cards-toggle'),
      icon: FushiIcons.image,
      label: t.music_plugin_view_wide_cards,
      selected: on,
      onPressed: () => unawaited(
        on
            ? MusicViewStyleStore.instance.clear(MusicViewKind.pluginWorks)
            : MusicViewStyleStore.instance.set(
                MusicViewKind.pluginWorks,
                MusicViewStyle.wide,
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: MusicViewStyleStore.instance,
    builder: (BuildContext context, Widget? _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicViewKind viewKind = _viewKind;
    // 缺省单列行：作品行带作品编号 / 字幕状态与可点标签（色块只露第一个标签），
    // 按标签发现同类是这一页的主要用途。
    final MusicViewStyle baseStyle = musicViewStyleOf(
      context,
      viewKind,
      MusicViewStyle.list,
    );
    // 作品（专辑）列表另可选 4:3 宽卡片：单独一份记忆，没选过跟专辑样式走。
    final bool wideCapable = _kind == MusicPluginHomeKind.albums;
    final bool wideOn =
        wideCapable &&
        musicViewStyleOf(context, MusicViewKind.pluginWorks, baseStyle) ==
            MusicViewStyle.wide;
    final MusicViewStyle style = wideOn ? MusicViewStyle.wide : baseStyle;
    final bool masthead = shellRedesignActive(context);
    final Widget header = _conditions(context);
    final Widget results;
    if (_error != null && _items.isEmpty) {
      results = musicBrowseErrorView(
        context,
        musicPluginErrorText(_error!),
        () => unawaited(_loadMore()),
      );
    } else if (_items.isEmpty && (_loading || !_pager.started)) {
      results = const FushiLoadingView();
    } else if (_items.isEmpty) {
      results = _browseEmpty(
        context,
        message: t.music_plugin_browse_empty,
        pager: _pager,
        onLoadMore: () => unawaited(_loadMore(resume: true)),
        keyPrefix: 'music-plugin-browse',
      );
    } else {
      final bool covers = _kind != MusicPluginHomeKind.tracks;
      final Widget? footer = _browseFooter(
        context,
        loading: _loading,
        pager: _pager,
        error: _error,
        onRetry: () => unawaited(_loadMore()),
        onLoadMore: () => unawaited(_loadMore(resume: true)),
        keyPrefix: 'music-plugin-browse',
      );
      results = NotificationListener<Notification>(
        onNotification: (Notification n) {
          _maybeLoadMore(n);
          return false;
        },
        child: FushiSkinSwitch(
          // Cupertino：作品 / 专辑 / 歌单是平封面网格，曲目是 Apple 曲目行。
          apple: (BuildContext context) => AppleMusicCollectionView(
            scrollKey: ValueKey<String>(
              'music-plugin-browse-${widget.page.manifest.id}-$_queryRevision',
            ),
            topInset: false,
            itemCount: _items.length,
            tileBuilder: covers
                ? (BuildContext context, int i) => _PluginGridCard(
                    manifest: widget.page.manifest,
                    item: _items[i],
                  )
                : null,
            rowBuilder: (BuildContext context, int i) => musicPluginItemTile(
              context,
              ref,
              widget.page.manifest,
              _items,
              i,
            ),
            footer: footer,
          ),
          material: (BuildContext context) => MusicStyledCollection(
            scrollKey: ValueKey<String>(
              'music-plugin-browse-${widget.page.manifest.id}-$_queryRevision',
            ),
            style: style,
            itemCount: _items.length,
            padding: withBottomSafeInset(
              context,
              EdgeInsets.fromLTRB(
                tokens.spacing.page,
                tokens.spacing.gap,
                tokens.spacing.page,
                tokens.spacing.section,
              ),
            ),
            gridMaterial: covers ? ShelfCoverMaterial.glossyAlbum : null,
            wideCardBuilder: wideCapable
                ? (BuildContext context, int i) => _PluginWideCard(
                    manifest: widget.page.manifest,
                    item: _items[i],
                  )
                : null,
            wideDelegate: wideCapable ? musicPluginWideGridDelegate : null,
            gridDelegate: covers ? musicAlbumGridDelegate : null,
            gridCardBuilder: covers
                ? (BuildContext context, int i) => _PluginGridCard(
                    manifest: widget.page.manifest,
                    item: _items[i],
                  )
                : null,
            rowBuilder: (BuildContext context, int i) => musicPluginItemTile(
              context,
              ref,
              widget.page.manifest,
              _items,
              i,
            ),
            blockBuilder:
                (BuildContext context, int i, FushiCoverBlockSize size) =>
                    musicPluginItemBlock(
                      context,
                      ref,
                      widget.page.manifest,
                      _items,
                      i,
                      size,
                    ),
            footer: footer,
          ),
        ),
      );
    }
    Widget scaffold(BuildContext context, List<FushiToolbarItem> actions) =>
        musicBrowseScaffold(
          context,
          title: _title,
          actions: actions,
          mastheadBottom: masthead ? header : null,
          body: (BuildContext context) => Padding(
            padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (!masthead)
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacing.page,
                        vertical: tokens.spacing.gap,
                      ),
                      child: header,
                    ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: fushiMotionDuration(
                        context,
                        FushiMotion.medium,
                      ),
                      child: KeyedSubtree(
                        key: ValueKey<int>(_queryRevision),
                        child: results,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
    return FushiSkinSwitch(
      // Apple 版结果（平封面网格 / Apple 曲目行）不切视图样式，顶栏不放切换。
      apple: (BuildContext context) =>
          scaffold(context, const <FushiToolbarItem>[]),
      material: (BuildContext context) => scaffold(context, <FushiToolbarItem>[
        if (musicViewStyleSwitchable(context)) ...<FushiToolbarItem>[
          // 色块 / 行切换键永远作用于共用的 [viewKind]；宽卡片开着时它没有可见效果，
          // 隐藏（文案与动作才不会不一致）。
          if (!wideOn) musicViewStyleToggle(viewKind, baseStyle),
          if (wideCapable) _wideCardsToggle(wideOn),
        ],
      ]),
    );
  }
}

/// 一个分类目录（标签 / 声优 / 社团……）：可按名字过滤、分页续载。[pick] 时点一项把它
/// 作为条件交回上一页（列表页的「添加条件」），否则进带这个条件的作品列表。
class MusicPluginCatalogPage extends ConsumerWidget {
  const MusicPluginCatalogPage({
    super.key,
    required this.manifest,
    required this.facet,
    this.pick = false,
  });

  final MusicPluginManifest manifest;
  final MusicPluginBrowseOption facet;
  final bool pick;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MusicPluginPageGuard(
    manager: ref.read(musicHostProvider).musicPluginManager,
    pluginId: manifest.id,
    child: _MusicPluginCatalogPageBody(this),
  );
}

class _MusicPluginCatalogPageBody extends ConsumerStatefulWidget {
  const _MusicPluginCatalogPageBody(this.page);
  final MusicPluginCatalogPage page;

  @override
  ConsumerState<_MusicPluginCatalogPageBody> createState() =>
      _MusicPluginCatalogPageState();
}

class _MusicPluginCatalogPageState
    extends ConsumerState<_MusicPluginCatalogPageBody> {
  static const int _pageSize = 60;

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  String _filter = '';
  final List<MusicPluginCatalogEntry> _items = <MusicPluginCatalogEntry>[];
  MusicPluginPager<MusicPluginCatalogEntry> _pager = _catalogPager();
  bool _loading = false;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMore());
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _restart(String filter) {
    _generation++;
    setState(() {
      _filter = filter;
      _items.clear();
      _pager = _catalogPager();
      _error = null;
      _loading = false;
    });
    unawaited(_loadMore());
  }

  static MusicPluginPager<MusicPluginCatalogEntry> _catalogPager() =>
      MusicPluginPager<MusicPluginCatalogEntry>(
        (MusicPluginCatalogEntry e) => e.tag.id,
      );

  /// 取下一页；[resume] 为用户点了「加载更多」（解除无进展暂停）。
  Future<void> _loadMore({bool resume = false}) async {
    if (_loading || !_pager.hasMore) return;
    if (resume) _pager.resume();
    final int gen = _generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final MusicPluginPage<MusicPluginCatalogEntry> p = await ref
          .read(musicHostProvider)
          .musicPluginManager
          .source(widget.page.manifest.id)
          .browseCatalog(
            widget.page.facet.id,
            query: _filter,
            page: _pager.nextPage,
            pageSize: _pageSize,
          );
      if (!mounted || gen != _generation) return;
      setState(() => _items.addAll(_pager.accept(p.items, hasMore: p.hasMore)));
    } on Object catch (e) {
      if (mounted && gen == _generation) setState(() => _error = e);
    } finally {
      if (mounted && gen == _generation) setState(() => _loading = false);
    }
  }

  void _open(MusicPluginTag tag) {
    if (widget.page.pick) {
      Navigator.of(context).pop(tag);
      return;
    }
    unawaited(openMusicPluginTag(context, widget.page.manifest, tag));
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool masthead = shellRedesignActive(context);
    final Widget search = FushiSearchField(
      key: const ValueKey<String>('music-plugin-catalog-search'),
      controller: _controller,
      focusNode: _focus,
      hintText: t.music_plugin_browse_catalog_hint,
      onChanged: (String v) {
        // 清空即回到完整目录；有字时等回车再搜（目录可能很大，不逐字请求）。
        if (v.trim().isEmpty && _filter.isNotEmpty) _restart('');
      },
      onSubmitted: (String v) {
        if (v.trim() != _filter) _restart(v.trim());
      },
    );
    final Widget body;
    if (_error != null && _items.isEmpty) {
      body = musicBrowseErrorView(
        context,
        musicPluginErrorText(_error!),
        () => unawaited(_loadMore()),
      );
    } else if (_items.isEmpty && (_loading || !_pager.started)) {
      body = const FushiLoadingView();
    } else if (_items.isEmpty) {
      body = _browseEmpty(
        context,
        message: t.music_server_search_empty,
        pager: _pager,
        onLoadMore: () => unawaited(_loadMore(resume: true)),
        keyPrefix: 'music-plugin-catalog',
      );
    } else {
      final Widget? footer = _browseFooter(
        context,
        loading: _loading,
        pager: _pager,
        error: _error,
        onRetry: () => unawaited(_loadMore()),
        onLoadMore: () => unawaited(_loadMore(resume: true)),
        keyPrefix: 'music-plugin-catalog',
      );
      body = NotificationListener<Notification>(
        onNotification: (Notification n) {
          if (_pager.canAutoLoad &&
              !_loading &&
              _error == null &&
              _nearEnd(n)) {
            unawaited(_loadMore());
          }
          return false;
        },
        child: FushiSkinSwitch(
          // Cupertino：彩色渐变分类块网格（Apple Music「按类别浏览」）；挑条件
          // 时点块即交回，角上是「添加」。
          apple: (BuildContext context) => AppleMusicCategoryGrid(
            key: ValueKey<String>(
              'music-plugin-catalog-${widget.page.facet.id}-$_filter',
            ),
            topInset: false,
            itemCount: _items.length,
            footer: footer,
            itemBuilder: (BuildContext context, int i) {
              final MusicPluginCatalogEntry e = _items[i];
              return AppleMusicCategoryTile(
                key: ValueKey<String>('music-plugin-catalog-entry-${e.tag.id}'),
                label: e.tag.name,
                seed: e.tag.id,
                subtitle: e.count == null
                    ? null
                    : t.music_plugin_browse_catalog_count(count: e.count!),
                icon: widget.page.pick ? FushiIcons.add : FushiIcons.tag,
                onTap: () => _open(e.tag),
              );
            },
          ),
          material: (BuildContext context) => FushiEntranceScope(
            child: ListView.builder(
              key: ValueKey<String>(
                'music-plugin-catalog-${widget.page.facet.id}-$_filter',
              ),
              padding: withBottomSafeInset(
                context,
                EdgeInsets.fromLTRB(
                  tokens.spacing.page,
                  tokens.spacing.gap,
                  tokens.spacing.page,
                  tokens.spacing.section,
                ),
              ),
              itemCount: _items.length + (footer == null ? 0 : 1),
              itemBuilder: fushiStaggeredItemBuilder((
                BuildContext context,
                int i,
              ) {
                if (i >= _items.length) return footer!;
                final MusicPluginCatalogEntry e = _items[i];
                return FushiPressScale(
                  child: FushiGroupedListItem(
                    key: ValueKey<String>(
                      'music-plugin-catalog-entry-${e.tag.id}',
                    ),
                    index: i,
                    count: _items.length,
                    onTap: () => _open(e.tag),
                    child: FushiListItem(
                      leading: const FushiIcon(FushiIcons.tag),
                      title: Text(
                        e.tag.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: e.count == null
                          ? null
                          : Text(
                              t.music_plugin_browse_catalog_count(
                                count: e.count!,
                              ),
                            ),
                      trailing: FushiIcon(
                        widget.page.pick
                            ? FushiIcons.add
                            : FushiIcons.chevronRight,
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      );
    }
    return musicBrowseScaffold(
      context,
      title: widget.page.facet.label,
      mastheadBottom: masthead ? search : null,
      body: (BuildContext context) => Padding(
        padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (!masthead)
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.spacing.page,
                    vertical: tokens.spacing.gap,
                  ),
                  child: search,
                ),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }
}

/// 音源推荐页顶部的浏览入口（插件声明了 `browse` 才出现）：「全部作品」+ 各分类目录。
/// 筛选项取不到时只留「全部作品」。
class MusicPluginBrowseBar extends ConsumerStatefulWidget {
  const MusicPluginBrowseBar({super.key, required this.manifest});

  final MusicPluginManifest manifest;

  @override
  ConsumerState<MusicPluginBrowseBar> createState() =>
      _MusicPluginBrowseBarState();
}

class _MusicPluginBrowseBarState extends ConsumerState<MusicPluginBrowseBar> {
  late final Future<MusicPluginBrowseSchema> _schema = _browseSchemaOf(
    ref.read(appProvider),
    widget.manifest,
  );

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FutureBuilder<MusicPluginBrowseSchema>(
      future: _schema,
      builder: (BuildContext context, AsyncSnapshot<MusicPluginBrowseSchema> s) {
        final List<MusicPluginBrowseOption> facets =
            s.data?.facets ?? const <MusicPluginBrowseOption>[];
        return Padding(
          padding: EdgeInsets.only(bottom: tokens.spacing.gap),
          child: FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            alignment: AlignmentDirectional.topStart,
            child: Wrap(
              spacing: tokens.spacing.gap / 2,
              runSpacing: tokens.spacing.gap / 2,
              children: <Widget>[
                FushiPressScale(
                  child: FushiActionChipControl(
                    key: ValueKey<String>(
                      'music-plugin-browse-all-${widget.manifest.id}',
                    ),
                    avatar: const FushiIcon(FushiIcons.gridView),
                    label: Text(t.music_plugin_browse_all_works),
                    onPressed: () => unawaited(
                      openMusicPluginBrowseList(
                        context,
                        manifest: widget.manifest,
                        query: const MusicPluginBrowseQuery(),
                      ),
                    ),
                  ),
                ),
                for (final MusicPluginBrowseOption f in facets)
                  FushiPressScale(
                    child: FushiActionChipControl(
                      key: ValueKey<String>(
                        'music-plugin-browse-facet-${widget.manifest.id}-${f.id}',
                      ),
                      avatar: const FushiIcon(FushiIcons.tag),
                      label: Text(f.label),
                      onPressed: () => unawaited(
                        _push(
                          context,
                          MusicPluginCatalogPage(
                            manifest: widget.manifest,
                            facet: f,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 宽卡片的封面宽高比（4:3 横向，尽量完整保留横版原图）。
const double kMusicPluginWideCardAspect = 4 / 3;

/// 宽卡片网格的列宽上限。
const double kMusicPluginWideCardMaxExtent = 320;

/// 标签行的固定高度（容得下 dense 的输入芯片）。
const double _kWideCardTagRowHeight = 32;

/// 宽卡片封面下文字块的高度：标题两行 + 编号 / 语言一行 + 标签行，随文字缩放。
double _wideCardMetaHeight(BuildContext context) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final double line = textLineHeight(context, tokens.type.metadata);
  final double gap = tokens.spacing.gap;
  return gap * 0.75 +
      line * 2 +
      kTextBlockSlack +
      gap / 2 +
      line +
      gap / 2 +
      _kWideCardTagRowHeight +
      gap / 2;
}

/// 宽卡片网格的列数与行高：窄窗口自动减列；列宽按 [kMusicPluginWideCardMaxExtent]
/// 的 MaxCrossAxisExtent 公式，行高 = 4:3 封面 + [_wideCardMetaHeight]。[width] 是
/// 滚动视口宽，左右各让一个页边。
SliverGridDelegate musicPluginWideGridDelegate(
  BuildContext context,
  double width,
) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final double spacing = tokens.spacing.gap * 1.5;
  final double available = math.max(1, width - tokens.spacing.page * 2);
  final int columns = (available / (kMusicPluginWideCardMaxExtent + spacing))
      .ceil()
      .clamp(1, 1 << 10);
  final double cardWidth = (available - (columns - 1) * spacing) / columns;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    mainAxisSpacing: spacing,
    crossAxisSpacing: spacing,
    mainAxisExtent:
        cardWidth / kMusicPluginWideCardAspect + _wideCardMetaHeight(context),
  );
}

/// 作品时长的时钟写法：`1:15:04` / `15:04`。
String musicPluginWideClock(int ms) {
  final Duration d = Duration(milliseconds: ms);
  final String mm = d.inMinutes.remainder(60).toString();
  final String ss = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return d.inHours > 0 ? '${d.inHours}:${mm.padLeft(2, '0')}:$ss' : '$mm:$ss';
}

/// 宽卡片封面右下角的标记：「字幕 · 1:15:04」；没有字幕或时长时省略对应部分，
/// 都没有返回 null。只读列表里已有的字段，不为补全另外请求详情。
String? musicPluginWideBadge(MusicPluginAlbum album) {
  final List<String> parts = <String>[
    if (album.hasSubtitles == true) t.music_plugin_wide_card_subtitles,
    if (album.durationMs case final int ms when ms > 0)
      musicPluginWideClock(ms),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 作品列表的「宽卡片」：4:3 封面（右下角字幕 / 时长标记）→ 最多两行标题 → 作品编号 ·
/// 语言 → 一行可点标签（前三个；标签、声优、社团同属插件给的可点条件，点了进对应筛选
/// 列表，列表页留在路由栈里，返回时条件与滚动位置原样都在）。点封面 / 标题进详情。
/// 评分目前没有现成字段，不显示。
class _PluginWideCard extends ConsumerWidget {
  const _PluginWideCard({required this.manifest, required this.item});

  final MusicPluginManifest manifest;
  final Object item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Object it = item;
    if (it is! MusicPluginAlbum) return const SizedBox.shrink();
    final MusicPluginAlbum album = it;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String info = <String>[?album.code, ?album.language].join(' · ');
    final String? badge = musicPluginWideBadge(album);
    final TextStyle titleStyle = tokens.type.metadata.copyWith(
      color: tokens.surfaces.onSurface,
      fontWeight: FontWeight.w500,
    );
    return musicWithContextMenu(
      musicPluginEntityMenu(context, ref, manifest, album),
      FushiHoverLift(
        key: ValueKey<String>('music-plugin-wide-card-${album.id}'),
        scale: kMusicHoverLiftScale,
        builder: (BuildContext context, bool _) => shelfCoverCard(
          onTap: () => unawaited(
            _push(
              context,
              MusicPluginCollectionPage.album(manifest: manifest, album: album),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              ClipRRect(
                borderRadius: tokens.radii.cardRadius,
                child: ColoredBox(
                  color: scheme.surfaceContainerHighest,
                  child: Stack(
                    children: <Widget>[
                      MusicCover(
                        coverPath: album.coverUrl,
                        title: album.title,
                        aspectRatio: kMusicPluginWideCardAspect,
                        fit: BoxFit.contain,
                      ),
                      if (badge != null)
                        PositionedDirectional(
                          end: tokens.spacing.gap / 2,
                          bottom: tokens.spacing.gap / 2,
                          child: DecoratedBox(
                            key: ValueKey<String>(
                              'music-plugin-wide-badge-${album.id}',
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.65),
                              borderRadius: FushiBorderRadius.chip,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              child: Text(
                                badge,
                                maxLines: 1,
                                style: tokens.type.metadata.copyWith(
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(top: tokens.spacing.gap * 0.75),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        album.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                      SizedBox(height: tokens.spacing.gap / 2),
                      Text(
                        info,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.type.metadata,
                      ),
                      SizedBox(height: tokens.spacing.gap / 2),
                      SizedBox(
                        height: _kWideCardTagRowHeight,
                        child: album.tags.isEmpty
                            ? null
                            : MusicPluginTagChips(
                                manifest: manifest,
                                tags: album.tags,
                                maxCollapsed: 3,
                                expandable: false,
                                singleLine: true,
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
