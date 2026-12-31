/// 三域在线源（小说 LNReader / 漫画 Mihon / 视频 Aniyomi）共用的源浏览页。
///
/// 2026-09-27「浏览」阶段 2：此前 `MihonSourceBrowsePage`、`LnReaderSourceBrowsePage`
/// 与已移除的 Aidoku 源浏览页是三份「形状照抄」的拷贝（注释里各自写着「版式与 Mihon
/// 一致」），每处修复都要改三遍。现在页面只有这一份，差异全部收进
/// [OnlineSourceCatalog] 适配器：
/// - 浏览列表：Mihon / LNReader 是「热门 / 最新」；
/// - 筛选：字段怎么来（[OnlineFilterDraft]）、应用后落到搜索（Mihon）还是回到第一个
///   列表（LNReader 的筛选作用在热门上）；
/// - 封面取图、详情页、登录 / Cloudflare 验证、来源设置。
///
/// 版式（2026-12-25 重设计，板 s4 / q3）：宽屏「热门 / 最新」在标题行右侧、筛选固定在
/// 右侧一栏；窄屏「热门 / 最新」是搜索框下的一行、筛选收进搜索框尾的图标打开的面板。
///
/// 交互：搜索框回车搜；封面网格；
/// **滚到离底 600 以内自动加载下一页**（视频发现页的口径），末尾那格「加载更多」
/// 保留作键盘 / 手柄可达的兜底。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_load_more_footer.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';

import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/media/online/host/online_source_attention.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/media/online/online_source_filters.dart';
import 'package:fushi/src/media/online/online_work_card.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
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
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/components/fushi_header_more_button.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:url_launcher/url_launcher.dart';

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

  /// 从 [session] 现在的筛选开一份草稿；没有筛选（[hasFilters] 为 false）时不会被调。
  OnlineFilterDraft createFilterDraft();

  // ── 来源自己的事（登录 / 验证 / 设置）──────────────────────────────

  /// 这个源在 [attentionBoard] 里的身份；空 = 不记（试用预览）。
  String get sourceKey => '';

  /// 语言（宿主给的原值），全源搜索的行说明用。
  String get language => '';

  OnlineSourceAttentionBoard? get attentionBoard => null;

  /// [error]（null = 取数没抛错）说明这个源此刻要用户做什么；null = 不需要。
  OnlineSourceAttention? attentionOf(Object? error) => null;

  /// 带用户去做 [attention] 要的事；做完返回 true（调用方据此重新加载）。
  Future<bool> resolveAttention(
    BuildContext context,
    OnlineSourceAttention attention,
  ) async => false;

  /// 一次取数的结果记进 [attentionBoard]，已装来源列表据此把「登录 / 去验证」放到这一
  /// 行。与登录、验证无关的失败（超时、断网）不动已有的记录。
  void reportOutcome(Object? error) {
    final OnlineSourceAttentionBoard? board = attentionBoard;
    if (board == null || sourceKey.isEmpty) return;
    final OnlineSourceAttention? attention = attentionOf(error);
    if (attention != null) {
      board.raise(sourceKey, attention);
    } else if (error == null) {
      board.clear(sourceKey);
    }
  }

  /// 源站首页，「在网站打开」用；null 不给入口。
  Uri? get website => null;

  /// 在 app 里登录这个源；返回是否登好了。null = 登录不了，不给入口。
  Future<bool> Function(BuildContext context)? get login => null;

  /// 打开来源设置；null = 这个源没有设置。
  void Function(BuildContext context)? get openSettings => null;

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

  /// [openDetail] 的调用口。目录被当成 `OnlineSourceCatalog<Object?>` 用时（全源搜索）
  /// 不能直接读 [openDetail]：函数的参数类型是逆变的，读出来就撞运行时类型检查。
  void open(BuildContext context, T item) => openDetail?.call(context, item);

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

/// 结果网格的列数：宽屏约 150 一列、手机 3 列，至少 2 列；骨架与真网格共用。
int _onlineBrowseColumns(double width) {
  final double target = width < 600 ? 104 : 144;
  final int columns =
      ((width + _kOnlineBrowseGridCrossSpacing) /
              (target + _kOnlineBrowseGridCrossSpacing))
          .floor();
  return columns < 2 ? 2 : columns;
}

/// 网格的列间距；四周内边距 = 页边。
const double _kOnlineBrowseGridCrossSpacing = 14;

const double _kOnlineBrowseGridMainSpacing = 16;

/// 内容区至少这么宽才把筛选固定在右侧。
const double kOnlineBrowsePanelBreakpoint = 900;

/// 右侧筛选栏的宽。
const double kOnlineBrowsePanelWidth = 300;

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

  /// 右侧固定面板的草稿；准备好且有筛选时才有。
  OnlineFilterDraft? _draft;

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
    _draft?.dispose();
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
      _renewDraft();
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

  void _renewDraft() {
    _draft?.dispose();
    _draft = _catalog.hasFilters ? _catalog.createFilterDraft() : null;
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
      _catalog.reportOutcome(null);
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
      _catalog.reportOutcome(error);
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

  /// 把 [draft] 写进会话并按它重新取数。
  Future<void> _applyFilters(OnlineFilterDraft draft) async {
    final OnlineBrowseFilterTarget target = draft.apply();
    // 改列表 / 清搜索词都算一次新提交，同步重建分段与草稿。
    setState(() {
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
    });
    await _submit();
  }

  /// 窄屏：面板改的是一份新草稿，关掉不应用就什么都不变。
  Future<void> _showFilterSheet() async {
    final OnlineFilterDraft draft = _catalog.createFilterDraft();
    final bool? applied = await adaptiveModalSheet<bool>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        top: false,
        child: OnlineFilterPanel(
          draft: draft,
          keyPrefix: _catalog.keyPrefix,
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
          inSheet: true,
          onApply: () => Navigator.of(sheetContext).pop(true),
        ),
      ),
    );
    if (applied == true && mounted) {
      final Future<void> loading = _applyFilters(draft);
      _renewDraft();
      await loading;
    }
    // 弹层退场动画期间还画着它。
    WidgetsBinding.instance.addPostFrameCallback((_) => draft.dispose());
  }

  Future<void> _openWebsite(Uri url) async {
    try {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('OnlineSourceBrowse.website', error, stack);
      FushiToast.show(
        msg: describeOnlineSourceError(error),
        severity: ToastSeverity.error,
      );
    }
  }

  Future<void> _login(Future<bool> Function(BuildContext) login) async {
    if (!await login(context) || !mounted) return;
    _catalog.attentionBoard?.clear(_catalog.sourceKey);
    await _reload();
  }

  /// 「⋯ › 刷新」：按最近一次提交重新取第一页；还没准备好就从头来。
  Future<void> _reload() {
    if (_loading) return Future<void>.value();
    return _prepared ? _submit() : _initialise();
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

  Widget _searchField({List<Widget> trailing = const <Widget>[]}) {
    final String prefix = _catalog.keyPrefix;
    // 共享搜索栏（焦点登记 / 回车兜底 / Esc 清空 / 移动端收键盘与其它搜索框一致）。
    // 仍是「提交才搜」，不挂 onQueryChanged。
    return FushiSearchBar(
      fieldKey: ValueKey<String>('${prefix}_search_field'),
      focusId: FushiFocusId('$prefix-online-browse-search'),
      size: FushiSearchFieldSize.page,
      controller: _searchController,
      focusNode: _searchFocus,
      hintText: _catalog.searchHint,
      trailing: trailing,
      onSubmitted: _search,
      onClear: () {
        _searchController.clear();
        _search('');
      },
    );
  }

  List<OnlineBrowseListing> get _listings =>
      _prepared ? _catalog.listings : const <OnlineBrowseListing>[];

  /// 宽屏标题行右侧的「热门 / 最新」分段。
  Widget _listingSegments() => IntrinsicWidth(
    child: FushiSegmentedStrip<String>(
      key: ValueKey<String>('${_catalog.keyPrefix}_listing'),
      segments: <ButtonSegment<String>>[
        for (final OnlineBrowseListing listing in _listings)
          ButtonSegment<String>(value: listing.id, label: Text(listing.label)),
      ],
      // 搜索态没有列表被选中；分段条仍停在最近的列表上，免得一片空白。
      selected: _listingId ?? _listings.first.id,
      onChanged: _selectListing,
    ),
  );

  /// 窄屏搜索框下的「热门 / 最新」一行：搜索态哪个都不亮。
  Widget _listingChips() => HorizontalDragScrollable(
    child: SingleChildScrollView(
      key: ValueKey<String>('${_catalog.keyPrefix}_listing'),
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: <Widget>[
          for (final OnlineBrowseListing listing in _listings)
            FushiFlatChip(
              label: listing.label,
              selected: listing.id == _listingId,
              onTap: () => _selectListing(listing.id),
            ),
        ],
      ),
    ),
  );

  List<Widget> _actions(BuildContext context, {required bool wide}) {
    final String prefix = _catalog.keyPrefix;
    final Uri? website = _catalog.website;
    final Future<bool> Function(BuildContext)? login = _catalog.login;
    final void Function(BuildContext)? settings = _catalog.openSettings;
    return <Widget>[
      if (wide && _listings.isNotEmpty) _listingSegments(),
      if (website != null)
        FushiIconButton(
          key: ValueKey<String>('${prefix}_website'),
          tooltip: t.mihon_source_website_open,
          onTap: () => unawaited(_openWebsite(website)),
          icon: FushiIcons.globe,
        ),
      FushiHeaderMoreButton(
        buttonKey: ValueKey<String>('${prefix}_menu'),
        keepEntriesInMenu: true,
        entries: <FushiHeaderMoreEntry>[
          FushiHeaderMoreEntry(
            key: ValueKey<String>('${prefix}_refresh'),
            label: t.refresh,
            icon: FushiIcons.refresh,
            enabled: !_loading,
            onSelected: _reload,
          ),
          if (settings != null)
            FushiHeaderMoreEntry(
              key: ValueKey<String>('${prefix}_settings'),
              label: t.mihon_source_preferences,
              icon: FushiIcons.settings,
              onSelected: () => settings(context),
            ),
          if (login != null)
            FushiHeaderMoreEntry(
              key: ValueKey<String>('${prefix}_login'),
              label: t.mihon_source_login,
              icon: FushiIcons.login,
              onSelected: () => _login(login),
            ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => ShelfCoverMaterialScope(
    // 条目材质由 catalog 决定（漫画 / 小说书皮、视频海报）；骨架与结果网格都在
    // 这一层下面，墨水屏时 [ShelfCoverFrame] 自动退回描边封面框。
    material: _catalog.coverMaterial,
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => _buildPage(
        context,
        wide: constraints.maxWidth >= kOnlineBrowsePanelBreakpoint,
      ),
    ),
  );

  Widget _buildPage(BuildContext context, {required bool wide}) {
    final Widget? verify = _error != null && _items.isNotEmpty
        ? _catalog.buildVerifyAction(
            context,
            error: _error,
            onVerified: _retryAction(),
          )
        : null;
    final Widget? footer = widget.footer;
    return FushiPageScaffold(
      title: _catalog.title,
      actions: _actions(context, wide: wide),
      // 窄屏：搜索、列表、验证入口随页头一起浮在网格上（脚手架默认
      // extendBodyBehindHeader，正文顶部会被页头盖住）；宽屏它们在正文左列里。
      headerBottom: wide
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _searchField(
                    trailing: <Widget>[
                      if (_prepared && _catalog.hasFilters)
                        FushiIconButton(
                          key: ValueKey<String>(
                            '${_catalog.keyPrefix}_filters',
                          ),
                          icon: FushiIcons.settings,
                          size: 20,
                          tooltip: t.novel_source_filters_title,
                          enabledColor: _filtered
                              ? Theme.of(context).colorScheme.primary
                              : null,
                          onTap: () => unawaited(_showFilterSheet()),
                        ),
                    ],
                  ),
                ),
                if (_listings.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _listingChips(),
                  ),
                ?verify,
              ],
            ),
      // 正文用 body 子树里的 context 构建，才读得到脚手架下发的顶部让位。
      body: Builder(
        builder: (BuildContext context) {
          Widget results(BuildContext context) =>
              wide ? _buildWideBody(context, verify) : _buildResults(context);
          if (footer == null) return results(context);
          return Column(
            children: <Widget>[
              // BUG-2440：有 footer 时底部安全区归 footer 自己的 SafeArea 认领，
              // 先从网格的 MediaQuery 里摘掉，免得两边各补一次。
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeBottom: true,
                  child: Builder(builder: results),
                ),
              ),
              footer,
            ],
          );
        },
      ),
    );
  }

  /// 宽屏正文：左列搜索框 + 网格，右侧固定筛选。
  Widget _buildWideBody(BuildContext context, Widget? verify) {
    final double top = MediaQuery.paddingOf(context).top;
    final double bottom = MediaQuery.paddingOf(context).bottom;
    final double page = FushiDesignTokens.of(context).spacing.page;
    final OnlineFilterDraft? draft = _prepared ? _draft : null;
    return Padding(
      padding: EdgeInsets.only(top: top + 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: page),
                  child: _searchField(),
                ),
                if (verify != null)
                  Padding(
                    padding: EdgeInsets.fromLTRB(page, 8, page, 0),
                    child: verify,
                  ),
                Expanded(
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    child: Builder(builder: _buildResults),
                  ),
                ),
              ],
            ),
          ),
          if (draft != null)
            SizedBox(
              width: kOnlineBrowsePanelWidth + page,
              child: Padding(
                padding: EdgeInsetsDirectional.only(
                  end: page,
                  bottom: 16 + bottom,
                ),
                child: FushiCard(
                  key: ValueKey<String>('${_catalog.keyPrefix}_filter_panel'),
                  padding: EdgeInsets.zero,
                  borderRadius: const BorderRadius.all(Radius.circular(24)),
                  child: OnlineFilterPanel(
                    draft: draft,
                    keyPrefix: _catalog.keyPrefix,
                    onApply: () => unawaited(_applyFilters(draft)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  double get _coverAspect =>
      onlineBrowseCoverShape(_catalog.coverMaterial).aspectRatio;

  /// 给定可用宽度时一格卡片的高度（封面按材质比例 + 库页同款文字块）。
  double _gridItemExtent(BuildContext context, double maxWidth, int columns) {
    final double width =
        (maxWidth -
            FushiDesignTokens.of(context).spacing.page * 2 -
            _kOnlineBrowseGridCrossSpacing * (columns - 1)) /
        columns;
    return OnlineWorkCard.heightFor(
      context,
      width: width,
      aspectRatio: _coverAspect,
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
        final double page = FushiDesignTokens.of(context).spacing.page;
        final int columns = _onlineBrowseColumns(
          constraints.maxWidth - page * 2,
        );
        final bool paged = _hasNextPage || _loading;
        final EdgeInsets gridPadding = EdgeInsets.fromLTRB(
          page,
          16 + MediaQuery.paddingOf(context).top,
          page,
          16,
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
                      return OnlineWorkCard(
                        key: ValueKey<String>(
                          '${prefix}_item_${_catalog.keyOf(item)}',
                        ),
                        title: _catalog.titleOf(item),
                        aspectRatio: _coverAspect,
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

  /// 首屏加载骨架：与结果网格同列数、同几何的封面块，数据到达时版面不跳。
  Widget _buildSkeleton() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double page = FushiDesignTokens.of(context).spacing.page;
        final int columns = _onlineBrowseColumns(
          constraints.maxWidth - page * 2,
        );
        return ExcludeSemantics(
          child: GridView.builder(
            key: ValueKey<String>('${_catalog.keyPrefix}_skeleton'),
            primary: false,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              page,
              16 + MediaQuery.paddingOf(context).top,
              page,
              16,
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
            itemBuilder: (BuildContext context, int index) => Align(
              alignment: Alignment.topCenter,
              child: AspectRatio(
                aspectRatio: _coverAspect,
                child: const FushiSkeletonShimmer(
                  child: FushiSkeleton(
                    borderRadius: BorderRadius.all(Radius.circular(12)),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
