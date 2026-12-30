/// 三域在线源（小说 LNReader / 漫画 Mihon / 视频 Aniyomi）共用的源浏览页。
///
/// 2026-09-27「浏览」阶段 2：此前 `MihonSourceBrowsePage`、`LnReaderSourceBrowsePage`
/// 与已移除的 Aidoku 源浏览页是三份「形状照抄」的拷贝（注释里各自写着「版式与 Mihon
/// 一致」），每处修复都要改三遍。现在页面只有这一份，差异全部收进
/// [OnlineSourceCatalog] 适配器：
/// - 浏览列表：Mihon / LNReader 是「热门 / 最新」；
/// - 筛选：弹什么框、应用后落到搜索（Mihon）还是回到第一个列表（LNReader 的筛选作用
///   在热门上）；
/// - 封面取图、详情页、Cloudflare 验证入口。
///
/// 交互以视频侧为准：页头搜索框回车搜、筛选按钮；列表分段；2~8 列封面网格；
/// **滚到离底 600 以内自动加载下一页**（视频发现页的口径），末尾那格「加载更多」
/// 保留作键盘 / 手柄可达的兜底。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_load_more_footer.dart';
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';

import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

export 'package:fushi/src/media/online/host/online_source_session.dart';

/// 一个源在浏览页里的 **UI** 差异（架构重构 M3：取数在 [session]，这里只管标题 / 封面 /
/// 筛选弹框 / 跳详情 / 验证入口）。
abstract class OnlineSourceCatalog<T> {
  /// 取数会话：浏览页、AI 操作目录、找片渠道共用同一个实现。
  OnlineSourceSession<T> get session;

  /// 页面标题（源名）。
  String get title;

  /// 搜索框占位。
  String get searchHint;

  /// 控件 key 前缀（`<prefix>_search_field` / `_filters` / `_more` / `_item_<key>`）。
  String get keyPrefix;

  /// 进页准备：解析源上下文、拉筛选定义 / 列表清单。失败直接抛，页面显示错误。
  Future<void> prepare() => session.prepare();

  /// 浏览列表，[prepare] 之后有效。空 = 只能搜索。
  List<OnlineBrowseListing> get listings => session.listings;

  /// 有没有筛选可调（[prepare] 之后有效）。
  bool get hasFilters => session.hasFilters;

  /// 弹筛选框改 [session] 的筛选；返回 null = 取消，否则返回 [session] 的
  /// [OnlineSourceSession.filterTarget]。
  Future<OnlineBrowseFilterTarget?> editFilters(BuildContext context);

  /// 条目的稳定身份（去重、控件 key）。
  String keyOf(T item) => session.keyOf(item);
  String titleOf(T item) => session.titleOf(item);

  /// 封面 widget：交给 [ShelfCoverFrame] 裁圆角并铺满，自己不要再裁圆角；
  /// 图片用 `BoxFit.cover` 填满。
  Widget buildCover(BuildContext context, T item);

  /// 条目材质（2026-10-25 库页定版）：与该域本地库同一种——漫画 / 小说 =
  /// 光面书皮（[ShelfCoverMaterial.glossyBook]），视频 = 光面海报
  /// （[ShelfCoverMaterial.glossyPoster]）。同时决定网格的封面比例。
  ShelfCoverMaterial get coverMaterial;

  /// 点封面进详情；null = 只读（试用预览）。
  void Function(BuildContext context, T item)? get openDetail;

  /// 失败给用户看的一句话（行内错误与 toast 共用）。
  ///
  /// 2026-10 体验优化：原先页面直接 `'$error'`，[buildVerifyAction]
  /// 又把同一个错误再画一遍，同一句话上下出现两次。文案只从这里出，
  /// [buildVerifyAction] 只负责「可点的验证入口」，不再重复画错误文字。
  String describeError(Object error) => describeOnlineSourceError(error);

  /// Cloudflare 等站点验证入口；没有待解挑战时返回空占位即可。不要在这里
  /// 再画错误文字（页面已用 [describeError] 画过一次）。
  Widget buildVerifyAction(
    BuildContext context, {
    required Object? error,
    required Future<void> Function() onVerified,
  });

  /// 结果为空时也给验证入口（LNReader 插件被拦时多半只回空列表、不抛错）。
  bool get verifyOnEmpty => false;

  /// 空搜索词不发请求。
  bool get searchRequiresQuery => false;

  /// 切列表时清空搜索框。
  bool get clearQueryOnListingChange => false;

  /// 源报「还有下一页」时以它为准（且这一页真有新条目）；源不报（
  /// [OnlineSourceSession.reportsHasNextPage] 为 false，如 LNReader 插件）时按「这一页
  /// 有新条目」推断。
  bool resolveHasNextPage({
    required bool reported,
    required bool reset,
    required int received,
    required int added,
  }) => session.reportsHasNextPage
      ? reported && received > 0 && (reset || added > 0)
      : added > 0;

  String get emptyText => t.mihon_source_no_results;

  /// 筛选按钮的提示（各源沿用自己原来的叫法：Mihon 叫「来源偏好」，LNReader 叫
  /// 「筛选」）。
  String get filtersTooltip => t.mihon_source_preferences;

  void dispose() {}
}

/// 离底多少像素开始自动加载下一页（与视频发现页同值）。
const double kOnlineBrowseAutoLoadExtent = 600;

/// 材质对应的封面比例：书皮 = 书架书封 1:1.42，海报 = 2:3，专辑 = 1:1。卡盒只有
/// 游戏库用，在线源没有游戏域，按海报比例处理。
DiscoveryCoverShape onlineBrowseCoverShape(ShelfCoverMaterial material) =>
    switch (material) {
      ShelfCoverMaterial.glossyBook => DiscoveryCoverShape.book,
      ShelfCoverMaterial.glossyAlbum => DiscoveryCoverShape.square,
      ShelfCoverMaterial.glossyPoster ||
      ShelfCoverMaterial.gameCase => DiscoveryCoverShape.portrait,
    };

/// 结果网格的列数（2~8 列，按 180 一列）；骨架与真网格共用。
/// 列数按拼贴规整块的目标宽（与库页同档）排，至少 1 列。
int _onlineBrowseColumns(double width) =>
    fushiCoverBlockColumns(width, kFushiCoverBlockTargetWidthMedia, 12);

/// 网格四周内边距与列间距。
const double _kOnlineBrowseGridPadding = 16;
const double _kOnlineBrowseGridCrossSpacing = 12;

/// 行间比列间多留一点：封面即卡片没有卡底，标题与下一排封面之间要留得开
/// （与库页网格同一口径）。
const double _kOnlineBrowseGridMainSpacing = 16;

class OnlineSourceBrowsePage<T> extends StatefulWidget {
  const OnlineSourceBrowsePage({required this.catalog, super.key, this.footer});

  final OnlineSourceCatalog<T> catalog;

  /// 钉在正文底部的操作条（试用预览的「放弃 / 信任并安装」）。
  ///
  /// BUG-2440：scaffold 的 body 不再扣底部安全区，**底部安全区由 footer 自己套
  /// SafeArea 补**，这里不代劳。
  final Widget? footer;

  @override
  State<OnlineSourceBrowsePage<T>> createState() =>
      _OnlineSourceBrowsePageState<T>();
}

class _OnlineSourceBrowsePageState<T> extends State<OnlineSourceBrowsePage<T>> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  bool _prepared = false;
  List<T> _items = <T>[];
  String? _listingId;
  bool _filtered = false;
  bool _loading = true;
  bool _hasNextPage = false;
  // 输入框只保存草稿。页码、结果与重试都归属于最近一次显式提交。
  late OnlinePageLoader<T> _fetchPage;
  int _page = 0;
  int _generation = 0;
  Object? _error;

  OnlineSourceCatalog<T> get _catalog => widget.catalog;

  @override
  void initState() {
    super.initState();
    unawaited(_initialise());
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    _catalog.dispose();
    super.dispose();
  }

  Future<void> _initialise() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _catalog.prepare();
      if (!mounted) return;
      _prepared = true;
      _listingId = _catalog.listings.isEmpty
          ? null
          : _catalog.listings.first.id;
      await _submit();
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('OnlineSourceBrowse.prepare', error, stack);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error;
        });
      }
    }
  }

  OnlineBrowseQuery _currentQuery() {
    final String? listing = _listingId;
    final OnlineBrowseQuery query = listing == null
        ? OnlineBrowseQuery.search(_searchController.text.trim())
        : OnlineBrowseQuery.listing(listing);
    return _filtered ? query.withFiltered() : query;
  }

  Future<void> _submit() {
    if (!_prepared) return Future<void>.value();
    _fetchPage = _catalog.session.bindQuery(_currentQuery());
    _generation++;
    _autoLoadMaxExtent = null;
    _items = <T>[];
    _page = 0;
    _hasNextPage = false;
    return _load(first: true);
  }

  Future<void> _load({bool first = false}) async {
    if (!mounted || !_prepared) return;
    if (!first && (_loading || !_hasNextPage)) return;
    final int generation = _generation;
    final int requestedPage = _page + 1;
    final bool reset = _page == 0;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final OnlineBrowsePageResult<T> response = await _fetchPage(
        requestedPage,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        final List<T> previous = reset ? <T>[] : _items;
        final Set<String> seen = previous.map(_catalog.keyOf).toSet();
        final List<T> additions = response.items
            .where((T item) => seen.add(_catalog.keyOf(item)))
            .toList(growable: false);
        _items = <T>[...previous, ...additions];
        _page = requestedPage;
        _hasNextPage = _catalog.resolveHasNextPage(
          reported: response.hasNextPage,
          reset: reset,
          received: response.items.length,
          added: additions.length,
        );
        _loading = false;
      });
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('OnlineSourceBrowse.load', error, stack);
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = error;
      });
      // 已有结果时行内错误不出现（只在空列表时画），这里用 toast；两者互斥。
      if (_items.isNotEmpty) {
        FushiToast.show(
          msg: _catalog.describeError(error),
          severity: ToastSeverity.error,
        );
      }
    }
  }

  // 验证页返回时原请求可能已经失效。只重试这次失败的页，不重读输入框。
  Future<void> Function() _retryAction() {
    final int generation = _generation;
    final int page = _page;
    return () async {
      if (!mounted || _loading || _generation != generation || _page != page) {
        return;
      }
      if (!_prepared) {
        await _initialise();
      } else if (_items.isEmpty) {
        _page = 0;
        await _load(first: true);
      } else {
        await _load();
      }
    };
  }

  void _search(String value) {
    if (_catalog.searchRequiresQuery && value.trim().isEmpty) return;
    _listingId = null;
    unawaited(_submit());
  }

  void _selectListing(String id) {
    _listingId = id;
    if (_catalog.clearQueryOnListingChange) _searchController.clear();
    unawaited(_submit());
  }

  Future<void> _showFilters() async {
    final OnlineBrowseFilterTarget? target = await _catalog.editFilters(
      context,
    );
    if (target == null || !mounted) return;
    _filtered = true;
    switch (target) {
      case OnlineBrowseFilterTarget.search:
        _listingId = null;
      case OnlineBrowseFilterTarget.firstListing:
        _searchController.clear();
        _listingId = _catalog.listings.isEmpty
            ? null
            : _catalog.listings.first.id;
    }
    await _submit();
  }

  /// 上一次自动翻页时的可滚动总高度。
  ///
  /// 同一次拖动里后续的滚动通知带的仍是**新页布局前**的度量：源响应很快（命中
  /// 缓存）时 `_loading` 已经回落，这些旧度量照样「离底 < 600」，就会接连再翻一页。
  /// 只有 maxScrollExtent 变了（新一页真的排进了网格）才允许下一次自动翻页。
  double? _autoLoadMaxExtent;

  bool _onScroll(ScrollNotification notification) {
    final ScrollMetrics metrics = notification.metrics;
    if (metrics.axis == Axis.vertical &&
        metrics.extentAfter < kOnlineBrowseAutoLoadExtent &&
        metrics.maxScrollExtent != _autoLoadMaxExtent &&
        _hasNextPage &&
        !_loading) {
      _autoLoadMaxExtent = metrics.maxScrollExtent;
      unawaited(_load());
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final String prefix = _catalog.keyPrefix;
    final List<OnlineBrowseListing> listings = _prepared
        ? _catalog.listings
        : const <OnlineBrowseListing>[];
    // 条目材质由 catalog 决定（漫画 / 小说书皮、视频海报）；骨架与结果网格都在
    // 这一层下面，墨水屏时 [ShelfCoverFrame] 自动退回描边封面框。
    return ShelfCoverMaterialScope(
      material: _catalog.coverMaterial,
      child: FushiPageScaffold(
        title: _catalog.title,
        // 列表分段条与验证入口原本固定在正文顶部：页头浮在正文上之后（脚手架默认
        // extendBodyBehindHeader）会被胶囊盖住，所以随页头一起进 headerBottom，
        // 按「搜索 → 分段 → 验证」纵向堆叠；网格自己让开顶部。
        headerBottom: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: <Widget>[
                  // 共享 M3E 搜索栏（焦点登记 / 回车兜底 / Esc 清空 / 移动端收键盘与
                  // 其它搜索框一致）。仍是「提交才搜」，不挂 onQueryChanged。
                  Expanded(
                    child: FushiSearchBar(
                      fieldKey: ValueKey<String>('${prefix}_search_field'),
                      focusId: FushiFocusId('$prefix-online-browse-search'),
                      controller: _searchController,
                      focusNode: _searchFocus,
                      hintText: _catalog.searchHint,
                      onSubmitted: _search,
                      onClear: () {
                        _searchController.clear();
                        _search('');
                      },
                    ),
                  ),
                  if (_prepared && _catalog.hasFilters) ...<Widget>[
                    const SizedBox(width: 8),
                    FushiIconButtonControl.filledTonal(
                      key: ValueKey<String>('${prefix}_filters'),
                      tooltip: _catalog.filtersTooltip,
                      onPressed: _showFilters,
                      icon: const FushiIcon(FushiIcons.filter),
                    ),
                  ],
                ],
              ),
            ),
            if (listings.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: FushiSegmentedStrip<String>(
                  key: ValueKey<String>('${prefix}_listing'),
                  segments: <ButtonSegment<String>>[
                    for (final OnlineBrowseListing listing in listings)
                      ButtonSegment<String>(
                        value: listing.id,
                        label: Text(listing.label),
                      ),
                  ],
                  // 搜索态没有列表被选中；分段条仍停在最近的列表上，免得一片空白。
                  selected: _listingId ?? listings.first.id,
                  onChanged: _selectListing,
                  alignment: Alignment.centerLeft,
                ),
              ),
            if (_error != null && _items.isNotEmpty)
              _catalog.buildVerifyAction(
                context,
                error: _error,
                onVerified: _retryAction(),
              ),
          ],
        ),
        // 正文用 body 子树里的 context 构建，才读得到脚手架下发的顶部让位。
        body: widget.footer == null
            ? Builder(builder: _buildResults)
            : Column(
                children: <Widget>[
                  // BUG-2440：有 footer 时底部安全区归 footer 自己的 SafeArea 认领，
                  // 先从网格的 MediaQuery 里摘掉，免得两边各补一次。
                  Expanded(
                    child: Builder(
                      builder: (BuildContext context) =>
                          MediaQuery.removePadding(
                            context: context,
                            removeBottom: true,
                            child: Builder(builder: _buildResults),
                          ),
                    ),
                  ),
                  widget.footer!,
                ],
              ),
      ),
    );
  }

  /// 给定可用宽度时一格卡片的高度（封面按材质比例 + 库页同款文字块）。
  double _gridItemExtent(BuildContext context, double maxWidth, int columns) {
    final double width =
        (maxWidth -
            _kOnlineBrowseGridPadding * 2 -
            _kOnlineBrowseGridCrossSpacing * (columns - 1)) /
        columns;
    return DiscoveryCoverCard.extentFor(
      context,
      width: width,
      shape: onlineBrowseCoverShape(_catalog.coverMaterial),
    );
  }

  Widget _buildResults(BuildContext context) {
    // 加载 = 与封面网格同轮廓的骨架；错误 / 空态统一 FushiPlaceholderMessage
    // （错误走 errorContainer 色块）。
    if (_loading && _items.isEmpty) {
      return _buildSkeleton();
    }
    final Object? error = _error;
    if (error != null && _items.isEmpty) {
      return SafeArea(
        bottom: false,
        child: FushiPlaceholderMessage(
          key: ValueKey<String>('${_catalog.keyPrefix}_error'),
          icon: FushiIcons.error,
          tone: FushiPlaceholderTone.error,
          message: _catalog.describeError(error),
          action: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiFilledButton.tonalIcon(
                onPressed: _retryAction(),
                icon: const FushiIcon(FushiIcons.refresh),
                label: Text(t.retry),
              ),
              const SizedBox(height: 8),
              _catalog.buildVerifyAction(
                context,
                error: error,
                onVerified: _retryAction(),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return SafeArea(
        bottom: false,
        child: FushiPlaceholderMessage(
          icon: FushiIcons.searchOff,
          message: _catalog.emptyText,
          action: _catalog.verifyOnEmpty
              ? _catalog.buildVerifyAction(
                  context,
                  error: null,
                  onVerified: _retryAction(),
                )
              : null,
        ),
      );
    }
    final String prefix = _catalog.keyPrefix;
    final void Function(BuildContext, T)? open = _catalog.openDetail;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final int columns = _onlineBrowseColumns(constraints.maxWidth);
        final DiscoveryCoverShape shape = onlineBrowseCoverShape(
          _catalog.coverMaterial,
        );
        final bool paged = _hasNextPage || _loading;
        final EdgeInsets gridPadding = EdgeInsets.fromLTRB(
          _kOnlineBrowseGridPadding,
          _kOnlineBrowseGridPadding + MediaQuery.paddingOf(context).top,
          _kOnlineBrowseGridPadding,
          _kOnlineBrowseGridPadding,
        );
        return NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: FushiEntranceScope(
            child: CustomScrollView(
              slivers: <Widget>[
                SliverPadding(
                  // BUG-2440：scaffold 的 body 不再扣底部安全区，手势条那一段由最后
                  // 一块补：有页尾时是页尾，没有时是网格自己。
                  padding: paged
                      ? gridPadding
                      : withBottomSafeInset(context, gridPadding),
                  sliver: SliverGrid.builder(
                    // 行高 = 封面（材质比例）+ 库页同款文字块，按实际列宽精确给：
                    // 大字体不溢出，也不在卡底空出一截。
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisExtent: _gridItemExtent(
                        context,
                        constraints.maxWidth,
                        columns,
                      ),
                      crossAxisSpacing: _kOnlineBrowseGridCrossSpacing,
                      mainAxisSpacing: _kOnlineBrowseGridMainSpacing,
                    ),
                    itemCount: _items.length,
                    itemBuilder: fushiStaggeredItemBuilder((
                      BuildContext context,
                      int index,
                    ) {
                      final T item = _items[index];
                      // 库页同款封面卡（透明卡壳 + 材质封面 + 两行标题），与发现页同一个
                      // 组件；悬停抬升 / 扫光由它与材质负责。
                      return DiscoveryCoverCard(
                        key: ValueKey<String>(
                          '${prefix}_item_${_catalog.keyOf(item)}',
                        ),
                        title: _catalog.titleOf(item),
                        shape: shape,
                        onTap: open == null ? null : () => open(context, item),
                        cover: _catalog.buildCover(context, item),
                      );
                    }),
                  ),
                ),
                if (paged)
                  SliverPadding(
                    padding: withBottomSafeInset(context, EdgeInsets.zero),
                    sliver: SliverToBoxAdapter(
                      child: FushiLoadMoreFooter(
                        status: FushiLoadMoreStatus.of(
                          hasMore: _hasNextPage,
                          loading: _loading,
                          failed: _error != null,
                        ),
                        buttonKey: ValueKey<String>('${prefix}_more'),
                        retryKey: ValueKey<String>('${prefix}_more'),
                        onLoadMore: () => unawaited(_load()),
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

  /// 首屏加载骨架：与结果网格同列数、同几何的 [DiscoverySkeletonCard]（封面块 +
  /// 两条标题条），数据到达时版面不跳。每张骨架卡自带有界闪光。
  Widget _buildSkeleton() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final int columns = _onlineBrowseColumns(constraints.maxWidth);
        final DiscoveryCoverShape shape = onlineBrowseCoverShape(
          _catalog.coverMaterial,
        );
        return ExcludeSemantics(
          child: GridView.builder(
            key: ValueKey<String>('${_catalog.keyPrefix}_skeleton'),
            primary: false,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              _kOnlineBrowseGridPadding,
              _kOnlineBrowseGridPadding + MediaQuery.paddingOf(context).top,
              _kOnlineBrowseGridPadding,
              _kOnlineBrowseGridPadding,
            ),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisExtent: _gridItemExtent(
                context,
                constraints.maxWidth,
                columns,
              ),
              crossAxisSpacing: _kOnlineBrowseGridCrossSpacing,
              mainAxisSpacing: _kOnlineBrowseGridMainSpacing,
            ),
            itemCount: columns * 3,
            itemBuilder: (BuildContext context, int index) =>
                DiscoverySkeletonCard(shape: shape),
          ),
        );
      },
    );
  }
}
