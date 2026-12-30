import 'dart:async';
import 'dart:math' as math;

import 'package:fushi/src/pages/implementations/discovery/video/video_discovery_labels.dart';
import 'package:fushi/src/utils/components/fushi_load_more_footer.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart'
    as discovery;
import 'package:fushi/src/media/video/airing_calendar_loader.dart';
import 'package:fushi/src/pages/implementations/discovery/airing_today_shelf.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_failure_notice.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_poster_card.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_scroll_top_fade.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_widgets.dart';
import 'package:fushi/src/pages/implementations/discovery/video/video_discovery_filter_sheet.dart';
import 'package:fushi/src/pages/implementations/discovery/video/video_hot_board.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart'
    show FushiRefreshIndicator, FushiSkeletonShimmer;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show
        FushiFloatingChromeInset,
        FushiFloatingChromeInsetSpacer,
        FushiFloatingChromeInsetPadding,
        FushiFloatingChromeOverlay,
        FushiFloatingChromeScope;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/pages/implementations/discovery/apple/apple_discovery_widgets.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellTitleScope;

import 'package:fushi/src/utils/components/settings_shared.dart'
    show AdaptiveSettingsRow, AdaptiveSettingsSection;
import 'package:fushi/src/utils/components/fushi_skin.dart';

part 'discovery/apple/apple_video_discovery.part.dart';

/// Aggregated discovery port consumed by the page. Implementations may fan a
/// request out to TMDB and AniList, but the UI receives one redacted
/// partial-success result and does not depend on provider clients directly.
abstract interface class VideoDiscoveryController {
  /// [onProgress]：部分来源先返回时的合并结果（见 `VideoDiscoveryService.load`）。
  Future<ProviderBatchResult<discovery.VideoDiscoveryPage>> load(
    discovery.VideoDiscoveryRequest request, {
    void Function(ProviderBatchResult<discovery.VideoDiscoveryPage> partial)?
    onProgress,
  });

  /// [ExternalProviderFailure.providerId] -> 用户可见来源名。
  ///
  /// BUG-2430：失败横幅原先直接印 providerId（`mal`），那是接线标识不是品牌名。解析
  /// 放在端口上，页面就不必为了一个名字去依赖 service 具体类型，也不必自己维护一张
  /// id -> 名字的映射表（那种表迟早漏掉新来源）。
  String displayNameFor(String providerId);
}

class EmptyVideoDiscoveryController implements VideoDiscoveryController {
  const EmptyVideoDiscoveryController();

  @override
  String displayNameFor(String providerId) => providerId;

  @override
  Future<ProviderBatchResult<discovery.VideoDiscoveryPage>> load(
    discovery.VideoDiscoveryRequest request, {
    void Function(ProviderBatchResult<discovery.VideoDiscoveryPage> partial)?
    onProgress,
  }) async {
    return ProviderBatchResult<discovery.VideoDiscoveryPage>.success(
      <discovery.VideoDiscoveryPage>[
        discovery.VideoDiscoveryPage(
          items: const <discovery.VideoDiscoveryItem>[],
          page: request.page,
          hasMore: false,
        ),
      ],
    );
  }
}

typedef VideoDiscoveryImageResolver =
    ImageProvider? Function(discovery.VideoDiscoveryItem item, bool landscape);

class VideoDiscoveryPage extends StatefulWidget {
  const VideoDiscoveryPage({
    required this.navigation,
    this.controller,
    this.actions = const VideoDiscoveryActions(),
    this.onOpenItem,
    this.imageResolver,
    this.embedded = false,
    super.key,
  });

  final Widget navigation;
  final VideoDiscoveryController? controller;
  final VideoDiscoveryActions actions;
  final ValueChanged<discovery.VideoDiscoveryItem>? onOpenItem;
  final VideoDiscoveryImageResolver? imageResolver;

  /// 嵌入下载中心资源页时，外层已经提供下载中心页头；隐藏本页自己的视频库
  /// 导航页头，但保留搜索、筛选、发现列表与详情动作。
  final bool embedded;

  @override
  State<VideoDiscoveryPage> createState() => _VideoDiscoveryPageState();
}

class _VideoDiscoveryPageState extends State<VideoDiscoveryPage> {
  /// Apple 画法（part 里的 extension）改页内状态用。
  void _updateState(VoidCallback fn) => setState(fn);

  /// 宽窗筛选下拉的高度：与搜索框同排、同一触控高度。
  static const double _filterControlHeight = 40;

  /// 可选地区（各来源都支持的国别码）。
  static const List<String> _regions = <String>[
    'CN',
    'JP',
    'KR',
    'US',
    'GB',
    'FR',
  ];
  static const int _pageSize = 30;

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(
    debugLabel: 'video-discovery-search',
  );
  final ScrollController _scrollController = ScrollController();

  final DiscoverySearchDebouncer _debounce = DiscoverySearchDebouncer();
  int _generation = 0;
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;

  /// 下一页所有来源都没拿到时的原因（空 = 没失败）：页码不前进，等用户点「重试」，不随滚动反复重发。
  List<ExternalProviderFailure> _loadMoreFailures =
      const <ExternalProviderFailure>[];
  bool _totalFailure = false;

  discovery.VideoDiscoveryCategory? _category;

  /// 用户在排序菜单里显式选的排序；null = 跟随默认（见 [_sort]）。
  discovery.VideoDiscoverySort? _pickedSort;
  int _year = 0;
  String _region = '';
  String _genre = '';

  List<discovery.VideoDiscoveryItem> _popular =
      const <discovery.VideoDiscoveryItem>[];
  List<discovery.VideoDiscoveryItem> _seasonalAnime =
      const <discovery.VideoDiscoveryItem>[];
  List<discovery.VideoDiscoveryItem> _works =
      const <discovery.VideoDiscoveryItem>[];
  List<ExternalProviderFailure> _failures = const <ExternalProviderFailure>[];

  VideoDiscoveryController get _controller =>
      widget.controller ?? const EmptyVideoDiscoveryController();

  bool get _searching => _searchController.text.trim().isNotEmpty;

  /// 没搜索时默认按热度浏览；一旦输入关键词，默认改按相关度——各来源按热度重排
  /// 搜索结果会把「沾边但热门」的作品顶到精确命中前面（AniList 走
  /// `POPULARITY_DESC` 而不是 `SEARCH_MATCH`，TMDB 按 popularity 重排多页结果）。
  /// 相关度只对搜索有意义，清空关键词后自动回落到热度。
  discovery.VideoDiscoverySort get _defaultSort => _searching
      ? discovery.VideoDiscoverySort.relevance
      : discovery.VideoDiscoverySort.popularity;

  discovery.VideoDiscoverySort get _sort {
    final discovery.VideoDiscoverySort? picked = _pickedSort;
    if (picked == null ||
        (picked == discovery.VideoDiscoverySort.relevance && !_searching)) {
      return _defaultSort;
    }
    return picked;
  }

  bool get _hasActiveSearchOrFilter =>
      _searching ||
      _category != null ||
      _sort != discovery.VideoDiscoverySort.popularity ||
      _year != 0 ||
      _region.isNotEmpty ||
      _genre.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant VideoDiscoveryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      unawaited(_reload());
    }
  }

  @override
  void dispose() {
    _debounce.dispose();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _searchFocusNode.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loadMoreFailures.isEmpty &&
        discoveryShouldLoadMore(_scrollController.position)) {
      unawaited(_loadMore());
    }
  }

  void _scheduleSearch(String _) {
    // Invalidate an in-flight response as soon as the input changes. Waiting
    // until the debounce fires would let an older query briefly replace the
    // visible results while the user is already typing the next query.
    _generation += 1;
    _debounce.schedule(() => unawaited(_reload()));
  }

  void _submitSearch(String _) {
    _debounce.cancel();
    unawaited(_reload());
  }

  void _clearSearch() {
    _searchController.clear();
    _debounce.cancel();
    unawaited(_reload());
  }

  void _applyYearFilter(int year) {
    if (!mounted || _year == year) return;
    setState(() => _year = year);
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final int generation = ++_generation;
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    // 每次重载都是新的查询 / 筛选：上一次的列表不属于它，必须立刻撤下，否则
    // 「搜索结果」标题下会继续摆着旧的热门列表，直到最慢的来源返回。
    setState(() {
      _loading = true;
      _loadingMore = false;
      _loadMoreFailures = const <ExternalProviderFailure>[];
      _totalFailure = false;
      _page = 1;
      _works = const <discovery.VideoDiscoveryItem>[];
      _popular = const <discovery.VideoDiscoveryItem>[];
      _seasonalAnime = const <discovery.VideoDiscoveryItem>[];
      _failures = const <ExternalProviderFailure>[];
      _hasMore = false;
    });

    if (_hasActiveSearchOrFilter) {
      final ProviderBatchResult<discovery.VideoDiscoveryPage> result =
          await _safeLoad(
            _request(page: 1),
            onProgress:
                (ProviderBatchResult<discovery.VideoDiscoveryPage> part) {
                  if (!mounted || generation != _generation) return;
                  final _FlattenedDiscoveryBatch flattened = _flatten(part);
                  if (flattened.items.isEmpty) return;
                  setState(() => _works = flattened.items);
                },
          );
      if (!mounted || generation != _generation) return;
      final _FlattenedDiscoveryBatch flattened = _flatten(result);
      setState(() {
        _works = flattened.items;
        _popular = const <discovery.VideoDiscoveryItem>[];
        _seasonalAnime = const <discovery.VideoDiscoveryItem>[];
        _hasMore = flattened.hasMore;
        _failures = result.failures;
        _totalFailure = result.isTotalFailure;
        _loading = false;
      });
      return;
    }

    final List<ProviderBatchResult<discovery.VideoDiscoveryPage>> results =
        await Future.wait(
          <Future<ProviderBatchResult<discovery.VideoDiscoveryPage>>>[
            _safeLoad(
              _request(
                page: 1,
                feed: discovery.VideoDiscoveryFeed.trending,
                pageSize: 12,
              ),
            ),
            _safeLoad(
              _request(
                page: 1,
                category: discovery.VideoDiscoveryCategory.anime,
                feed: discovery.VideoDiscoveryFeed.airing,
                pageSize: 12,
              ),
            ),
            _safeLoad(_request(page: 1)),
          ],
        );
    if (!mounted || generation != _generation) return;
    final _FlattenedDiscoveryBatch popular = _flatten(results[0]);
    final _FlattenedDiscoveryBatch anime = _flatten(results[1]);
    final _FlattenedDiscoveryBatch works = _flatten(results[2]);
    final ProviderBatchResult<discovery.VideoDiscoveryPage> merged =
        ProviderBatchResult.merge<discovery.VideoDiscoveryPage>(results);
    setState(() {
      _popular = popular.items;
      _seasonalAnime = anime.items;
      _works = works.items;
      _hasMore = works.hasMore;
      _failures = merged.failures;
      _totalFailure = merged.isTotalFailure;
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore || _totalFailure) return;
    final int generation = _generation;
    final int nextPage = _page + 1;
    setState(() {
      _loadingMore = true;
      _loadMoreFailures = const <ExternalProviderFailure>[];
    });
    final ProviderBatchResult<discovery.VideoDiscoveryPage> result =
        await _safeLoad(_request(page: nextPage));
    if (!mounted || generation != _generation) return;
    if (result.isTotalFailure) {
      // 没有一个来源答话，说不出「还有没有」：不能当成到底。
      setState(() {
        _loadMoreFailures = result.failures;
        _loadingMore = false;
      });
      return;
    }
    final _FlattenedDiscoveryBatch flattened = _flatten(result);
    setState(() {
      _page = nextPage;
      _works = _deduplicate(<discovery.VideoDiscoveryItem>[
        ..._works,
        ...flattened.items,
      ]);
      _hasMore = flattened.hasMore;
      _failures = deduplicateDiscoveryFailures(<ExternalProviderFailure>[
        ..._failures,
        ...result.failures,
      ]);
      _loadingMore = false;
    });
  }

  discovery.VideoDiscoveryRequest _request({
    required int page,
    discovery.VideoDiscoveryCategory? category,
    discovery.VideoDiscoveryFeed feed = discovery.VideoDiscoveryFeed.popular,
    int pageSize = _pageSize,
  }) {
    return discovery.VideoDiscoveryRequest(
      category: category ?? _category,
      feed: feed,
      query: _searchController.text.trim(),
      page: page,
      pageSize: pageSize,
      sort: _sort,
      year: _year == 0 ? null : _year,
      genre: _genre.isEmpty ? null : _genre,
      region: _region.isEmpty ? null : _region,
    );
  }

  Future<ProviderBatchResult<discovery.VideoDiscoveryPage>> _safeLoad(
    discovery.VideoDiscoveryRequest request, {
    void Function(ProviderBatchResult<discovery.VideoDiscoveryPage> partial)?
    onProgress,
  }) async {
    try {
      return await _controller.load(request, onProgress: onProgress);
    } on Object catch (error) {
      return ProviderBatchResult<discovery.VideoDiscoveryPage>.failure(
        ExternalProviderFailure.fromException(
          providerId: 'discovery',
          operation: request.isSearch ? 'search' : 'discover',
          error: error,
        ),
      );
    }
  }

  _FlattenedDiscoveryBatch _flatten(
    ProviderBatchResult<discovery.VideoDiscoveryPage> result,
  ) {
    return _FlattenedDiscoveryBatch(
      items: _deduplicate(
        result.items
            .expand((discovery.VideoDiscoveryPage page) => page.items)
            .toList(growable: false),
      ),
      hasMore: result.items.any(
        (discovery.VideoDiscoveryPage page) => page.hasMore,
      ),
    );
  }

  List<discovery.VideoDiscoveryItem> _deduplicate(
    Iterable<discovery.VideoDiscoveryItem> items,
  ) {
    final Set<String> seen = <String>{};
    final List<discovery.VideoDiscoveryItem> result =
        <discovery.VideoDiscoveryItem>[];
    for (final discovery.VideoDiscoveryItem item in items) {
      final Set<String> identities = item.reference.identityKeys;
      if (identities.any(seen.contains)) continue;
      seen.addAll(identities);
      result.add(item);
    }
    return List<discovery.VideoDiscoveryItem>.unmodifiable(result);
  }

  @override
  Widget build(BuildContext context) {
    // 库页外壳里（有 [FushiFloatingChromeScope]）：搜索行 / 筛选行与外壳的
    // 页签同一套 M3E 浮动工具区——叠在内容上、跟着同一份显隐收起，正文从
    // 顶端画起、经 [FushiFloatingChromeInset] 让位，滚上去的内容在胶囊背后
    // 可见，顶部只有外壳那段短渐隐。曾经是 Column[页头, 控件, Expanded(正文)]：
    // 控件区是一整块不透明底，加上外壳工具区，往下一滚顶部两三百 px 全白。
    // 不在外壳里时 [FushiFloatingChromeOverlay] 退化成原来的竖排。
    final bool floating = FushiFloatingChromeScope.maybeOf(context) != null;
    final Widget body = _buildBody();
    // 库页材质（2026-10-25 定版）：视频发现的卡片与视频库同为光面海报。
    return ShelfCoverMaterialScope(
      material: ShelfCoverMaterial.glossyPoster,
      child: DesktopContentLayout(
        kind: DesktopContentKind.readerShelf,
        child: FushiFloatingChromeOverlay(
          // Cupertino：分类 pull-down + 外壳玻璃按钮组（part 里的 extension）。
          chrome: FushiSkinSwitch(
            apple: (_) => _buildAppleChrome(),
            material: (_) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (_headerVisible || _actionsInShell) _buildHeader(),
                _buildControls(),
              ],
            ),
          ),
          // 下拉刷新（设计稿 DI15：刷新进「⋯」，同时支持下拉）。指示器从浮动
          // 工具区下沿冒出，不压在搜索行上。
          child: Builder(
            builder: (BuildContext context) => FushiRefreshIndicator(
              edgeOffset: FushiFloatingChromeInset.of(context),
              onRefresh: _reload,
              child: floating ? body : DiscoveryScrollTopFade(child: body),
            ),
          ),
        ),
      ),
    );
  }

  /// 页头只在独立页面（非 embedded）渲染；嵌在浏览页 / 库页外壳里时动作登记进
  /// 外壳顶栏的动作槽。放送日历的入口是正文里的「今日放送」（[AiringTodayShelf]）。
  bool get _headerVisible => !widget.embedded;

  /// 外壳顶栏能不能接本页的动作。
  bool get _actionsInShell =>
      FushiShellTitleScope.maybeActionsSlotOf(context) != null;

  /// 页头动作：平铺「AI 下载」/ 订阅 / 下载中心（**有后台任务时才出现**）/ ⋯
  /// （刷新）；嵌在浏览页时顶栏只平铺 AI，其余收进「⋯」（同一行还有「发现 /
  /// 在线源 / 下载」层级页签）。宿主没给任务信号
  /// （[VideoDiscoveryActions.downloadTasksActive] 为 null）时下载中心照旧常驻——
  /// 判断不了就不藏入口。
  Widget _buildHeader() {
    final ValueListenable<bool>? tasks = widget.actions.downloadTasksActive;
    if (tasks == null) return _buildHeaderWith(downloadsActive: true);
    return ValueListenableBuilder<bool>(
      valueListenable: tasks,
      builder: (BuildContext context, bool active, Widget? _) =>
          _buildHeaderWith(downloadsActive: active),
    );
  }

  Widget _buildHeaderWith({required bool downloadsActive}) {
    final ValueChanged<String?>? onAiAcquire = widget.actions.onAiAcquire;
    final VoidCallback? onOpenDownloads = widget.actions.onOpenDownloads;
    final VoidCallback? onOpenSubscriptions =
        widget.actions.onOpenSubscriptions;
    final bool folded = widget.embedded;
    final List<Widget> actions = <Widget>[
      if (onAiAcquire != null)
        FushiIconButton(
          key: const ValueKey<String>('video-discovery-ai-acquire'),
          icon: FushiIcons.ai,
          tooltip: t.ai_video_acquire_entry,
          label: t.ai_feature_acquire,
          overflowPriority: 2,
          onTap: () => onAiAcquire(_searchController.text),
        ),
      if (!folded && onOpenSubscriptions != null)
        FushiIconButton(
          key: const ValueKey<String>('video-discovery-open-subscriptions'),
          icon: FushiIcons.subscriptions,
          tooltip: t.download_subscriptions_tab,
          label: t.download_subscriptions_tab,
          overflowPriority: 1,
          onTap: onOpenSubscriptions,
        ),
      if (!folded && onOpenDownloads != null && downloadsActive)
        FushiIconButton(
          key: const ValueKey<String>('video-discovery-open-downloads'),
          icon: FushiIcons.download,
          tooltip: t.download_tasks_tab,
          label: t.download_tasks_tab,
          // 只在有任务时出现：亮一枚小圆点说明「正在下」。
          badge: widget.actions.downloadTasksActive != null,
          onTap: onOpenDownloads,
        ),
      FushiOverflowMenu<VoidCallback>(
        key: const ValueKey<String>('video-discovery-more'),
        tooltip: t.common_more_actions,
        onSelected: (VoidCallback action) => action(),
        items: <PopupMenuEntry<VoidCallback>>[
          if (folded && onOpenSubscriptions != null)
            FushiPopupMenuItem<VoidCallback>(
              key: const ValueKey<String>('video-discovery-open-subscriptions'),
              label: t.download_subscriptions_tab,
              icon: FushiIcons.subscriptions,
              value: onOpenSubscriptions,
            ),
          if (folded && onOpenDownloads != null && downloadsActive)
            FushiPopupMenuItem<VoidCallback>(
              key: const ValueKey<String>('video-discovery-open-downloads'),
              label: t.download_tasks_tab,
              icon: FushiIcons.download,
              value: onOpenDownloads,
            ),
          FushiPopupMenuItem<VoidCallback>(
            key: const ValueKey<String>('video-discovery-refresh'),
            label: t.refresh,
            icon: FushiIcons.refresh,
            value: () => unawaited(_reload()),
          ),
        ],
      ),
    ];
    return FushiPageHeader.customTitle(
      title: widget.navigation,
      actions: actions,
    );
  }

  Widget _buildControls() => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) =>
        _buildControlsForWidth(constraints.maxWidth),
  );

  /// 搜索行：宽窗左边搜索框、右边一排无底下拉；窄窗只有搜索框，筛选钮在框内尾部，
  /// 五组条件都在筛选面板里。
  Widget _buildControlsForWidth(double width) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool compact = width * FushiAppUiScale.of(context) < 600;
    // 页头不画、外壳也没有动作槽时，AI 入口留在搜索行——那里是唯一可见的位置。
    final ValueChanged<String?>? onAiAcquire = _headerVisible || _actionsInShell
        ? null
        : widget.actions.onAiAcquire;
    final Widget search = _buildSearchField(compact: compact);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        0,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: Row(
        children: <Widget>[
          if (compact)
            Expanded(child: search)
          else
            SizedBox(width: math.min(460, width * .36), child: search),
          if (onAiAcquire != null) ...<Widget>[
            SizedBox(width: tokens.spacing.gap),
            FushiIconButton(
              key: const ValueKey<String>('video-discovery-ai-acquire'),
              icon: FushiIcons.ai,
              tooltip: t.ai_video_acquire_entry,
              padTouchTarget: true,
              onTap: () => onAiAcquire(_searchController.text),
            ),
          ],
          if (!compact) ...<Widget>[
            SizedBox(width: tokens.spacing.card),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: HorizontalDragScrollable(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _buildCategoryMenu(),
                        _buildYearMenu(),
                        _buildRegionMenu(),
                        _buildGenreMenu(),
                        _buildSortMenu(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchField({required bool compact}) => FushiSearchField(
    fieldKey: const ValueKey<String>('video-discovery-search'),
    clearButtonKey: const ValueKey<String>('video-discovery-search-clear'),
    focusId: const FushiFocusId('video-discovery-search'),
    controller: _searchController,
    focusNode: _searchFocusNode,
    hintText: t.video_discovery_search_hint,
    size: FushiSearchFieldSize.page,
    hideAssistWhenFilled: compact,
    trailing: <Widget>[
      if (compact)
        FushiIconButtonControl(
          key: const ValueKey<String>('video-discovery-open-filters'),
          tooltip: t.game_filter,
          onPressed: _openFilterSheet,
          icon: FushiBadgeControl.count(
            count: _activeFilterCount,
            isLabelVisible: _activeFilterCount > 0,
            child: const FushiIcon(FushiIcons.filter),
          ),
        ),
    ],
    onChanged: _scheduleSearch,
    onSubmitted: _submitSearch,
    onClear: _clearSearch,
  );

  /// 生效中的筛选条件数（窄窗筛选钮的角标）。
  int get _activeFilterCount =>
      (_category != null ? 1 : 0) +
      (_sort != _defaultSort ? 1 : 0) +
      (_year != 0 ? 1 : 0) +
      (_region.isNotEmpty ? 1 : 0) +
      (_genre.isNotEmpty ? 1 : 0);

  /// 窄窗筛选面板：改动先落在草稿上，按「查看结果」才一次应用；划走 / 点遮罩 =
  /// 不改。
  Future<void> _openFilterSheet() async {
    final VideoDiscoveryFilters current = VideoDiscoveryFilters(
      category: _category,
      sort: _sort,
      year: _year,
      region: _region,
      genre: _genre,
    );
    final VideoDiscoveryFilters? next =
        await adaptiveModalSheet<VideoDiscoveryFilters>(
          context: context,
          useSafeArea: true,
          builder: (BuildContext _) => VideoDiscoveryFilterSheet(
            initial: current,
            defaultSort: _defaultSort,
            sorts: _availableSorts,
            regions: _regions,
            genres: _availableGenres,
            categoryLabel: _categoryLabel,
            sortLabel: _sortLabel,
            regionLabel: _regionLabel,
          ),
        );
    if (!mounted || next == null || next == current) return;
    setState(() {
      _category = next.category;
      if (next.sort != current.sort) {
        _pickedSort = next.sort == _defaultSort ? null : next.sort;
      }
      _year = next.year;
      _region = next.region;
      _genre = next.genre;
    });
    unawaited(_reload());
  }

  List<discovery.VideoDiscoverySort> get _availableSorts =>
      <discovery.VideoDiscoverySort>[
        for (final discovery.VideoDiscoverySort sort
            in discovery.VideoDiscoverySort.values)
          if (sort != discovery.VideoDiscoverySort.relevance || _searching)
            sort,
      ];

  void _applyFilter(VoidCallback change) {
    setState(change);
    unawaited(_reload());
  }

  /// 宽窗的一枚筛选下拉：没选时写维度名，选了写当前值（主题色）。
  Widget _filterMenu<T>({
    required String id,
    required String tooltip,
    required String label,
    required bool active,
    required T value,
    required List<PopupMenuEntry<T>> Function() items,
    required ValueChanged<T> onSelected,
  }) => FushiPopupMenuButton<T>(
    key: ValueKey<String>('video-discovery-filter-$id'),
    borderRadius: _kFilterTriggerRadius,
    tooltip: tooltip,
    initialValue: value,
    onSelected: onSelected,
    itemBuilder: (_) => items(),
    child: _filterTrigger(label: label, active: active),
  );

  static const BorderRadius _kFilterTriggerRadius = BorderRadius.all(
    Radius.circular(_filterControlHeight / 2),
  );

  Widget _buildCategoryMenu() => _filterMenu<String>(
    id: 'category',
    tooltip: t.video_discovery_category,
    label: _category == null
        ? t.video_discovery_category
        : _categoryLabel(_category),
    active: _category != null,
    value: _category?.name ?? 'all',
    items: () => <PopupMenuEntry<String>>[
      for (final discovery.VideoDiscoveryCategory? category
          in <discovery.VideoDiscoveryCategory?>[
            null,
            ...discovery.VideoDiscoveryCategory.values,
          ])
        PopupMenuItem<String>(
          key: ValueKey<String>(
            'video-discovery-category-${category?.name ?? 'all'}',
          ),
          value: category?.name ?? 'all',
          child: Text(_categoryLabel(category)),
        ),
    ],
    onSelected: (String name) => _applyFilter(
      () => _category = discovery.VideoDiscoveryCategory.values
          .where((discovery.VideoDiscoveryCategory c) => c.name == name)
          .firstOrNull,
    ),
  );

  Widget _buildYearMenu() => _filterMenu<int>(
    id: 'year',
    tooltip: t.video_filter_year,
    label: _year == 0 ? t.video_filter_year : '$_year',
    active: _year != 0,
    value: _year,
    items: () => <PopupMenuEntry<int>>[
      PopupMenuItem<int>(value: 0, child: Text(t.home_filter_all)),
      for (final int year in videoDiscoveryYears())
        PopupMenuItem<int>(value: year, child: Text('$year')),
    ],
    onSelected: _applyYearFilter,
  );

  Widget _buildRegionMenu() => _filterMenu<String>(
    id: 'region',
    tooltip: t.video_work_countries,
    label: _region.isEmpty ? t.video_work_countries : _regionLabel(_region),
    active: _region.isNotEmpty,
    value: _region,
    items: () => <PopupMenuEntry<String>>[
      PopupMenuItem<String>(value: '', child: Text(t.home_filter_all)),
      for (final String region in _regions)
        PopupMenuItem<String>(value: region, child: Text(_regionLabel(region))),
    ],
    onSelected: (String value) => _applyFilter(() => _region = value),
  );

  Widget _buildGenreMenu() => _filterMenu<String>(
    id: 'genre',
    tooltip: t.video_work_genres,
    label: _genre.isEmpty ? t.video_work_genres : _genre,
    active: _genre.isNotEmpty,
    value: _genre,
    items: () => <PopupMenuEntry<String>>[
      PopupMenuItem<String>(value: '', child: Text(t.home_filter_all)),
      for (final String genre in _availableGenres)
        PopupMenuItem<String>(value: genre, child: Text(genre)),
    ],
    onSelected: (String value) => _applyFilter(() => _genre = value),
  );

  /// 排序恒写当前值（热度 / 搜索时相关度）：它没有「不排」这一档。
  Widget _buildSortMenu() => _filterMenu<discovery.VideoDiscoverySort>(
    id: 'sort',
    tooltip: '${t.sort_by}: ${_sortLabel(_sort)}',
    label: _sortLabel(_sort),
    active: _sort != _defaultSort,
    value: _sort,
    items: () => <PopupMenuEntry<discovery.VideoDiscoverySort>>[
      for (final discovery.VideoDiscoverySort sort in _availableSorts)
        PopupMenuItem<discovery.VideoDiscoverySort>(
          value: sort,
          child: Text(_sortLabel(sort)),
        ),
    ],
    onSelected: (discovery.VideoDiscoverySort value) =>
        _applyFilter(() => _pickedSort = value),
  );

  Widget _filterTrigger({required String label, required bool active}) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color foreground = active ? cs.primary : cs.onSurface;
    return Container(
      height: _filterControlHeight,
      padding: const EdgeInsetsDirectional.only(start: 14, end: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            style: context.fushiType.labelLarge.copyWith(color: foreground),
          ),
          const SizedBox(width: 4),
          FushiIcon(FushiIcons.dropDown, size: 20, color: foreground),
        ],
      ),
    );
  }

  /// 首屏骨架：与真内容同尺寸，数据到达时原地换上。
  Widget _buildSkeleton() {
    if (_hasActiveSearchOrFilter) {
      return CustomScrollView(
        key: const ValueKey<String>('video-discovery-skeleton'),
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        slivers: <Widget>[
          SliverToBoxAdapter(child: _buildWorksHeader(searchMode: true)),
          DiscoveryPosterGrid(
            itemCount: 18,
            itemBuilder: (_, _) => const DiscoveryPosterSkeleton(),
          ),
        ],
      );
    }
    return ListView(
      key: const ValueKey<String>('video-discovery-skeleton'),
      primary: false,
      padding: const EdgeInsets.only(top: 16),
      physics: const NeverScrollableScrollPhysics(),
      children: <Widget>[
        const VideoHotBoardSkeleton(),
        DiscoverySectionHeader(title: t.video_discovery_seasonal_anime),
        DiscoveryPosterRow(
          loading: true,
          itemCount: 0,
          itemBuilder: (_, _) => const SizedBox.shrink(),
        ),
      ],
    );
  }

  /// 「全部作品」/ 搜索结果的标题行；结果已全部到手时才写总数（来源不给总数，
  /// 还能翻页时写出来的只是已加载数）。
  Widget _buildWorksHeader({required bool searchMode}) {
    final String query = _searchController.text.trim();
    return DiscoverySectionHeader(
      title: !searchMode
          ? t.video_discovery_all_works
          : query.isEmpty
          ? t.video_discovery_search_results
          : t.video_discovery_results_for(query: query),
      detail: searchMode && !_loading && !_hasMore && _works.isNotEmpty
          ? t.video_discovery_title_count(count: _works.length)
          : null,
      top: searchMode ? 8 : null,
    );
  }

  Widget _buildBody() {
    if (_loading && _works.isEmpty && _popular.isEmpty) {
      return FushiFloatingChromeInsetPadding(
        child: FushiSkeletonShimmer(child: _buildSkeleton()),
      );
    }
    if (_totalFailure && _works.isEmpty && _popular.isEmpty) {
      return FushiFloatingChromeInsetPadding(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.cloudOff,
          message: t.video_discovery_load_failed,
          action: FushiFilledButton.icon(
            key: const ValueKey<String>('video-discovery-retry'),
            onPressed: () => unawaited(_reload()),
            icon: const FushiIcon(FushiIcons.refresh),
            label: Text(t.retry),
          ),
        ),
      );
    }

    final bool searchMode = _hasActiveSearchOrFilter;
    final AiringCalendarLoader? airingLoader =
        widget.actions.loadAiringCalendar;
    // 搜索 / 筛选态收起推荐段；宿主没接取数端口时不渲染「今日放送」。
    final Widget? airingToday = !searchMode && airingLoader != null
        ? AiringTodayShelf(loader: airingLoader, actions: widget.actions)
        : null;
    return CustomScrollView(
      key: const PageStorageKey<String>('video-discovery-scroll'),
      controller: _scrollController,
      slivers: <Widget>[
        // 让出叠放在上面的浮动工具区（外壳页签 + 本页搜索 / 筛选行）。
        const SliverToBoxAdapter(child: FushiFloatingChromeInsetSpacer()),
        if (_failures.isNotEmpty || _loadMoreFailures.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                discoveryPageInset(context),
                8,
                discoveryPageInset(context),
                0,
              ),
              child: DiscoveryFailureNotice(
                key: const ValueKey<String>('video-discovery-provider-warning'),
                failures: deduplicateDiscoveryFailures(
                  <ExternalProviderFailure>[..._failures, ..._loadMoreFailures],
                ),
                displayNameFor: _controller.displayNameFor,
                // 只有下一页没拿到时续上那一页，不丢掉已经列出来的。
                onRetry: () =>
                    unawaited(_failures.isEmpty ? _loadMore() : _reload()),
              ),
            ),
          ),
        if (!searchMode)
          SliverToBoxAdapter(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) =>
                  _buildRecommended(
                    airingToday,
                    wide:
                        constraints.maxWidth -
                            discoveryPageInset(context) * 2 >=
                        VideoHotBoard.wideMinWidth,
                  ),
            ),
          ),
        SliverToBoxAdapter(child: _buildWorksHeader(searchMode: searchMode)),
        // 已显示先返回的来源，其余来源还在路上。
        if (_loading)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: discoveryPageInset(context),
              ),
              child: const FushiLinearProgressIndicator(
                key: ValueKey<String>('video-discovery-partial-loading'),
              ),
            ),
          ),
        if (_works.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: FushiPlaceholderMessage(
              icon: FushiIcons.searchOff,
              message: t.video_discovery_empty,
            ),
          )
        else
          // 首屏结果卡错峰淡入；翻页补进来的卡在窗口外，瞬间出现。
          FushiEntranceScope(
            child: DiscoveryPosterGrid(
              itemCount: _works.length,
              itemBuilder: (BuildContext context, int index) =>
                  _mediaCard(_works[index]),
            ),
          ),
        // 玻璃设计下首页 extendBody，悬浮导航胶囊的高度并进了 MediaQuery 底部
        // padding：页尾垫到胶囊之上，否则最后几行与「加载更多」被胶囊盖住。
        SliverSafeArea(
          top: false,
          sliver: SliverToBoxAdapter(
            child: FushiLoadMoreFooter(
              status: FushiLoadMoreStatus.of(
                hasMore: _hasMore,
                loading: _loadingMore,
                failed: _loadMoreFailures.isNotEmpty,
              ),
              onLoadMore: () => unawaited(_loadMore()),
            ),
          ),
        ),
      ],
    );
  }

  /// 推荐段：宽窗 = 热门榜（联动特写）→ 今日放送 → 本季动漫 → 其余热门；窄窗把
  /// 今日放送提到最前，热门榜带自己的标题与「查看全部」。
  Widget _buildRecommended(Widget? airingToday, {required bool wide}) {
    final List<discovery.VideoDiscoveryItem> rest = _popular
        .skip(VideoHotBoard.rows)
        .toList(growable: false);
    final Widget? hot = _popular.isEmpty
        ? null
        : KeyedSubtree(
            key: const ValueKey<String>('video-discovery-popular'),
            child: FushiEntranceScope(
              child: VideoHotBoard(
                items: _popular,
                posterOf: _posterOf,
                kindOf: (discovery.VideoDiscoveryItem item) =>
                    _categoryLabel(item.reference.discoveryCategory),
                onOpen: _openItem,
                actions: widget.actions,
              ),
            ),
          );
    final Widget seasonal = _DiscoveryShelf(
      key: const ValueKey<String>('video-discovery-seasonal-anime'),
      title: t.video_discovery_seasonal_anime,
      items: _seasonalAnime,
      itemBuilder: _mediaCard,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (wide) ...<Widget>[
          const SizedBox(height: 16),
          ?hot,
          ?airingToday,
        ] else ...<Widget>[
          ?airingToday,
          if (hot != null) ...<Widget>[
            DiscoverySectionHeader(
              title: t.video_discovery_hot,
              trailing: rest.isEmpty
                  ? null
                  : DiscoverySectionAction(
                      key: const ValueKey<String>(
                        'video-discovery-popular-view-all',
                      ),
                      label: t.manga_discovery_view_all,
                      onPressed: () => _openAll(
                        context,
                        t.video_discovery_hot,
                        _popular,
                        _mediaCard,
                      ),
                    ),
            ),
            hot,
          ],
        ],
        if (_seasonalAnime.isNotEmpty) seasonal,
        if (wide && rest.isNotEmpty)
          _DiscoveryShelf(
            key: const ValueKey<String>('video-discovery-popular-rest'),
            title: t.video_discovery_hot,
            items: rest,
            all: _popular,
            itemBuilder: _mediaCard,
          ),
      ],
    );
  }

  ImageProvider? _posterOf(discovery.VideoDiscoveryItem item) =>
      widget.imageResolver?.call(item, false) ??
      _networkImage(item.posterUrl) ??
      _networkImage(item.backdropUrl);

  Widget _mediaCard(discovery.VideoDiscoveryItem item) {
    final String id =
        'video-discovery-card-${item.reference.canonicalIdentityKey}';
    final double? score = item.score;
    return DiscoveryPosterCard(
      key: ValueKey<String>(id),
      focusId: FushiFocusId(id),
      title: item.reference.title,
      subtitle: <String>[
        if (score != null) score.toStringAsFixed(1),
        if (item.reference.year != null) '${item.reference.year}',
        _categoryLabel(item.reference.discoveryCategory),
      ].join(' · '),
      onTap: () => _openItem(item),
      cover: DiscoveryImageCover(
        image: _posterOf(item),
        placeholderIcon: FushiIcons.video,
      ),
    );
  }

  void _openItem(discovery.VideoDiscoveryItem item) {
    final ValueChanged<discovery.VideoDiscoveryItem>? onOpen =
        widget.onOpenItem;
    if (onOpen != null) {
      onOpen(item);
      return;
    }
    Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) =>
            VideoDiscoveryDetailPage(item: item, actions: widget.actions),
      ),
    );
  }

  List<String> get _availableGenres {
    final List<String> result = <String>{
      'Action',
      'Adventure',
      'Animation',
      'Comedy',
      'Crime',
      'Documentary',
      'Drama',
      'Ecchi',
      'Family',
      'Fantasy',
      'History',
      'Horror',
      'Kids',
      'Mahou Shoujo',
      'Mecha',
      'Music',
      'Mystery',
      'News',
      'Psychological',
      'Reality',
      'Romance',
      'Science Fiction',
      'Slice of Life',
      'Soap',
      'Sports',
      'Supernatural',
      'Talk',
      'Thriller',
      'War',
      'Western',
    }.toList()..sort();
    return result;
  }

  String _regionLabel(String code) => switch (code) {
    'CN' => t.video_discovery_region_cn,
    'JP' => t.video_discovery_region_jp,
    'KR' => t.video_discovery_region_kr,
    'US' => t.video_discovery_region_us,
    'GB' => t.video_discovery_region_gb,
    'FR' => t.video_discovery_region_fr,
    _ => code,
  };

  String _categoryLabel(discovery.VideoDiscoveryCategory? category) =>
      category == null
      ? t.home_filter_all
      : videoDiscoveryCategoryLabel(category);

  String _sortLabel(discovery.VideoDiscoverySort sort) => switch (sort) {
    discovery.VideoDiscoverySort.relevance => t.video_discovery_sort_relevance,
    discovery.VideoDiscoverySort.popularity =>
      t.video_discovery_sort_popularity,
    discovery.VideoDiscoverySort.rating => t.video_discovery_sort_rating,
    discovery.VideoDiscoverySort.releaseDate => t.video_discovery_sort_release,
  };
}

ImageProvider? _networkImage(String? url) {
  final String value = url?.trim() ?? '';
  return value.isEmpty ? null : AppCachedHttpImage(value);
}

typedef _MediaCardBuilder = Widget Function(discovery.VideoDiscoveryItem item);

void _openAll(
  BuildContext context,
  String title,
  List<discovery.VideoDiscoveryItem> items,
  _MediaCardBuilder itemBuilder,
) => unawaited(
  DiscoveryPosterGridPage.open(
    context,
    title: title,
    itemCount: items.length,
    itemBuilder: (BuildContext context, int index) => itemBuilder(items[index]),
  ),
);

/// 一段海报排：标题 +「查看全部」+ 横滑海报。
class _DiscoveryShelf extends StatelessWidget {
  const _DiscoveryShelf({
    required this.title,
    required this.items,
    required this.itemBuilder,
    this.all,
    super.key,
  });

  final String title;
  final List<discovery.VideoDiscoveryItem> items;

  /// 「查看全部」列的整组；null = [items]。
  final List<discovery.VideoDiscoveryItem>? all;
  final _MediaCardBuilder itemBuilder;

  @override
  Widget build(BuildContext context) => FushiEntranceScope(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        DiscoverySectionHeader(
          title: title,
          trailing: DiscoverySectionAction(
            label: t.manga_discovery_view_all,
            onPressed: () =>
                _openAll(context, title, all ?? items, itemBuilder),
          ),
        ),
        DiscoveryPosterRow(
          storageKey: 'video-discovery-shelf-$title',
          itemCount: items.length,
          itemBuilder: (BuildContext context, int index) =>
              itemBuilder(items[index]),
        ),
      ],
    ),
  );
}

class _FlattenedDiscoveryBatch {
  const _FlattenedDiscoveryBatch({required this.items, required this.hasMore});

  final List<discovery.VideoDiscoveryItem> items;
  final bool hasMore;
}
