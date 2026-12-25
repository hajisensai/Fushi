import 'dart:async';

import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi/src/media/discovery/user_servers/opds_discovery_source.dart';
import 'package:fushi/src/media/manga/discovery/manga_discovery_source_feeds.dart';
import 'package:fushi/src/media/manga/discovery/manga_source_catalog_section.dart';
import 'package:fushi/src/media/manga/manga_global_search_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_enabled_sources.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_catalog_view.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_source_row.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_cover_tile.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_failure_notice.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_source_rail.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_widgets.dart';
import 'package:fushi/src/pages/implementations/discovery_manage_sources_action.dart';
import 'package:fushi/src/pages/implementations/media_discovery_page.dart';
import 'package:fushi/src/pages/implementations/media_library_shell.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_sliver_width_builder.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellTitleScope;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInsetSpacer, FushiFloatingChromeOverlay;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';

/// 漫画库「发现」视图：**漫画唯一的发现入口**。
///
/// 左栏是用户自己启用的来源（[mangaDiscoveryRailSections]），正文只由它们构成：
///
/// - 全部来源：每个在线源一行「热门」横滑（[MangaDiscoverySourceRow]），行头带
///   「查看全部」直达该源目录；
/// - 选中一个来源：它的热门**网格**（[MangaDiscoverySourceGrid]，自动翻页）——只看
///   一个源时一条横滑行浪费了整屏宽度；
/// - mokuro.moe 与 OPDS 服务器没有热门行，在左栏里点一下直接打开目录。
///
/// 一个来源都没有时整页换成引导空态。热门行拉取失败不静默：左栏那一行写「无法连接」
/// 并能只重试它，正文顶上一条提示；全部失败换成可重试的整块提示。
///
/// 此前页首是 MAL（经 Jikan）的趋势 / 热门 / 高分 / 最新完结四条元数据行，点开
/// 再在已启用来源里按标题猜可读条目。那条链路整体移除：Jikan 频繁 5xx / 限流
/// 让页首常年是一块失败牌坊，而且元数据条目本身不能读、标题匹配又常常猜不中，
/// 用户点进去多半是「没有找到可读来源」。现在页面上的每一张卡片都来自真实来源，
/// 点开即可读。
///
/// 注意 `OnlineSourcesHost.mihonManager` 在不支持的平台上会抛 [UnsupportedError]，所以任何
/// 读它的路径都必须先过 [OnlineSourceKind.manga] 的 [OnlineSourceKind.isAvailable] 这道门。
///
/// 首次切到本视图才发请求（库页壳惰性构建），结果保活在各行 State 里（壳
/// Offstage 保活），切走切回不重抓；显式刷新走页头按钮。
class MangaDiscoveryPage extends ConsumerStatefulWidget {
  const MangaDiscoveryPage({
    super.key,
    this.navigation,
    this.embedded = false,
    this.onOpenSources,
    this.onAiAcquire,
    this.sourceFeedsOverride,
    this.catalogOverride,
  });

  /// 库页视图导航条（由 `MediaLibraryShell` 传入，作为页头主内容）。
  final Widget? navigation;

  /// 嵌入「浏览 › 发现」时，外层已经提供页头，这里不再画一行「发现」；页面动作
  /// 登记进外壳的动作槽，没有外壳时排在搜索行末尾。
  final bool embedded;

  /// 「管理来源」的去处（空态与全源搜索页的引导按钮）。嵌在浏览页时由宿主给出
  /// （切到「来源 › 漫画」）；为 null 时退回库页壳的「来源」视图，都没有就只给
  /// 文案不给按钮。
  final VoidCallback? onOpenSources;

  /// 「AI 下载」入口（参数 = 搜索框当前文字）；null = 宿主没接线，按钮不渲染。
  final ValueChanged<String>? onAiAcquire;

  /// 测试注入：给定时跳过平台来源发现，直接渲染这些来源热门行。
  final List<MangaDiscoverySourceFeed>? sourceFeedsOverride;

  /// 测试注入：给定时跳过平台来源发现，直接用这份清单渲染来源左栏。
  final MangaSourceCatalog? catalogOverride;

  @override
  ConsumerState<MangaDiscoveryPage> createState() => _MangaDiscoveryPageState();
}

class _MangaDiscoveryPageState extends ConsumerState<MangaDiscoveryPage>
    with StateResourceScope<MangaDiscoveryPage> {
  MihonManager? _mihonManager;
  final MihonSourceImageLoadQueue _imageQueue = MihonSourceImageLoadQueue(
    maxConcurrent: 4,
  );

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  /// 当前选中的来源；[kDiscoveryAllSourcesId] = 全部来源。
  String _selectedSourceId = kDiscoveryAllSourcesId;

  /// 刷新代数：并进各热门行/网格的 key，递增即整批重新挂载、重新拉取。
  int _generation = 0;

  /// 「全部来源」下各热门行最近一次的拉取失败（feed id → 错误），喂页首横幅。
  ///
  /// 刷新与切换来源时清空：行随之重新挂载、重新拉取，旧失败不该挂在新一轮上。
  final Map<String, Object> _rowFailures = <String, Object>{};

  /// 单独重试过的来源各重试了几次：并进那一行的 key，只重新挂载、重新拉取它。
  final Map<String, int> _retries = <String, int>{};

  /// 测试注入模式：**任一** override 给定就整条平台发现路径都不走。
  ///
  /// 只关掉一半会得到「feed 是假的、来源清单却去读 AppModel」这种半真状态——
  /// widget 测试立刻退化成在测环境。两个 override 因此共用同一道门。
  bool get _injected =>
      widget.sourceFeedsOverride != null || widget.catalogOverride != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 监听 manager：来源装载/启停后热门行与来源清单跟着变。
    if (_injected) return;
    if (!OnlineSourceKind.manga.isAvailable) return;
    final MihonManager manager = ref
        .read(onlineSourcesHostProvider)
        .mihonManager
        .manager;
    if (identical(manager, _mihonManager)) return;
    _mihonManager = manager;
    listenTo(manager, _managerChanged, slot: #manager);
  }

  void _managerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _refresh() {
    setState(() {
      _generation++;
      _rowFailures.clear();
    });
  }

  void _selectSource(String id) {
    if (id == _selectedSourceId) return;
    setState(() {
      _selectedSourceId = id;
      _rowFailures.clear();
    });
  }

  /// 只重试一个连不上的来源，别的行不动。
  void _retrySource(String id) => setState(() {
    _retries[id] = (_retries[id] ?? 0) + 1;
    _rowFailures.remove(id);
  });

  void _retryFailed() => setState(() {
    for (final String id in _rowFailures.keys) {
      _retries[id] = (_retries[id] ?? 0) + 1;
    }
    _rowFailures.clear();
  });

  void _setPinned(MangaOnlineSourceRow source, {required bool pinned}) {
    final MihonManager? manager = _mihonManager;
    if (manager == null) return;
    unawaited(manager.updateSourceSettings(source, pinned: pinned));
  }

  /// 热门行拉取结束的回报：[error] 为 null = 成功。晚到的旧一代回报直接丢弃。
  void _onRowResult(int generation, String feedId, Object? error) {
    if (!mounted || generation != _generation) return;
    if (error == null) {
      if (!_rowFailures.containsKey(feedId)) return;
      setState(() => _rowFailures.remove(feedId));
      return;
    }
    setState(() => _rowFailures[feedId] = error);
  }

  /// 来源热门行清单：测试注入优先，否则按平台从 Mihon 宿主取。
  List<MangaDiscoverySourceFeed> _sourceFeeds() {
    if (_injected) {
      return widget.sourceFeedsOverride ?? const <MangaDiscoverySourceFeed>[];
    }
    final MihonManager? manager = _mihonManager;
    if (manager == null) return const <MangaDiscoverySourceFeed>[];
    return mihonDiscoverySourceFeeds(manager: manager, imageQueue: _imageQueue);
  }

  /// 当前可浏览来源快照。**只能在 build 里调**（内含 `ref.watch`）。
  MangaSourceCatalog _catalog() {
    if (_injected) return widget.catalogOverride ?? const MangaSourceCatalog();
    final MihonManager? manager = _mihonManager;
    // watch（不是 read）：mokuro.moe 开关经 PreferencesRepository -> AppModel 转发
    // 过来，本页在库页壳里是 Offstage 保活的，不 watch 就永远停在旧值上
    // （BUG-1431 同因：「来源」里关掉的源必须立刻从这里消失）。
    return MangaSourceCatalog(
      mokuroEnabled: ref.watch(
        appProvider.select((AppModel m) => isMokuroMoeSourceEnabled(m)),
      ),
      mihonSources: manager == null
          ? const <MangaOnlineSourceRow>[]
          : enabledMangaOnlineSources(manager),
      // 同上 watch 的理由：设置里增删/停用 OPDS 服务器后本节要立刻跟着变，
      // 而本页在库页壳里是 Offstage 保活的。
      opdsServers: _opdsServers()
          .where((OpdsServerConfig server) => server.enabled)
          .toList(growable: false),
    );
  }

  /// 配置没有值相等，按编码订阅：清单没变就不重建。
  List<OpdsServerConfig> _opdsServers() {
    ref.watch(
      preferencesRepositoryProvider.select(
        (PreferencesRepository p) =>
            encodeOpdsServerConfigs(p.discoveryOpdsServers),
      ),
    );
    return ref.read(preferencesRepositoryProvider).discoveryOpdsServers;
  }

  /// 「去『来源』装来源」的去处：宿主给的 [MangaDiscoveryPage.onOpenSources]
  /// 优先（浏览页不是库页壳，壳作用域在那里不存在）；否则问库页壳。都没有时为
  /// null，空态只给文案不给按钮。
  ///
  /// 壳的判据是「壳**有**在线来源视图」而不是「壳在」：[MediaLibraryShellScope.select]
  /// 对不存在的视图静默忽略，拿后者当判据就会渲染一个点了什么都不发生的按钮。
  /// 去处是漫画库的「来源」（[MediaLibraryViewKind.onlineSources]，Mihon 源 +
  /// mokuro.moe），不是「导入」——导入页只有本地来源，装不了在线源。
  VoidCallback? _openSourcesAction() =>
      widget.onOpenSources ??
      MediaLibraryShellScope.maybeOf(
        context,
      )?.actionFor(MediaLibraryViewKind.onlineSources);

  /// 「连接服务器」的去处：「设置 › 在线服务」（OPDS / Komga 都在那里）。测试注入模式
  /// 下没有真实 AppModel，不给。
  VoidCallback? _connectServerAction() => _injected
      ? null
      : discoveryManageSourcesAction(
          context: context,
          appModel: ref.read(appProvider),
        );

  void _openMokuro() {
    final AppModel appModel = ref.read(appProvider);
    Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => FushiPageScaffold(
          masthead: true,
          title: t.mihon_source_browse_mokuro,
          // 不叠放：MokuroMoeCatalogView 是「固定搜索行 / 卷选择头 + 网格 / 列表
          // + 底部动作行」的竖排正文，搜索行嵌在视图状态里、挪不进 headerBottom，
          // 叠到页头底下会被胶囊盖住。
          extendBodyBehindHeader: false,
          body: MokuroMoeCatalogView(db: appModel.database, embedded: true),
        ),
      ),
    );
  }

  void _openMihonSource(MangaOnlineSourceRow source) {
    final MihonManager? manager = _mihonManager;
    if (manager == null) return;
    Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => MihonSourceBrowsePage(
          manager: manager,
          target: MihonInstalledTarget(source),
        ),
      ),
    );
  }

  /// 打开一台 OPDS 服务器的漫画目录。
  ///
  /// 复用统一发现页（`MediaDiscoveryPage`）而不是另写一个浏览页：OPDS 的目录
  /// 下钻、搜索、下载入队、下载后自动入库整条链路在那边已经是通的，漫画域
  /// 只是同一条链路的另一个 `DiscoveryMediaKind`。
  ///
  /// 单域传入 → 那页不出媒体类型分段条；`initialSourceId` 让它直接落在这台
  /// 服务器上，跳过「先挑来源」的引导态。外面套 FushiPageScaffold（M3E 浮动页头）是因为该页设计为
  /// 嵌在库页壳里（`navigation == null` 时它自己不出 header），pushed route
  /// 需要一个返回入口。
  void _openOpdsServer(OpdsServerConfig server) {
    Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => FushiPageScaffold(
          masthead: true,
          title: server.displayName,
          // 不叠放：MediaDiscoveryPage 自带 FushiFloatingChromeOverlay 搜索 /
          // 面包屑工具区，脚手架不下发浮动工具区作用域时它退化成竖排，叠到页头
          // 底下工具区会被胶囊盖住。
          extendBodyBehindHeader: false,
          body: MediaDiscoveryPage(
            kinds: const <DiscoveryMediaKind>[DiscoveryMediaKind.manga],
            initialSourceId: opdsSourceIdFor(server.id),
          ),
        ),
      ),
    );
  }

  /// 搜索提交：按左栏选中的来源决定搜哪些源。
  ///
  /// 漫画发现页**只在提交时搜**，不跟视频发现页做 350ms 输入防抖：这里的搜索是
  /// push 一张全源聚合搜索页（每个源各打一次网络），防抖触发就等于用户每停顿一下
  /// 就被推进一张新页面、再给所有来源各发一轮请求。视频发现页防抖成立，是因为它在
  /// 本页原地刷新结果。
  ///
  /// mokuro.moe 不在聚合搜索的源模型里（`online_sources_search_runner` 只认 Mihon
  /// 在线源），左栏点它直接进目录页，那里有站内搜索。
  void _submitSearch(
    String rawQuery,
    MangaSourceCatalog catalog,
    String selected,
  ) {
    final String query = rawQuery.trim();
    if (query.isEmpty) return;
    final MangaSourceCatalog scope = catalog.filterById(selected);
    // 一个源都没有时搜索页的空态要能把用户带去「来源」视图装来源：去处由库页壳
    // 提供（[_openSourcesAction]），弹掉搜索页也由壳自己做。
    final VoidCallback? openSources = _openSourcesAction();
    Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => MangaGlobalSearchPage(
          mihonManager: _mihonManager,
          mihonSources: scope.mihonSources,
          initialQuery: query,
          onOpenSources: openSources,
        ),
      ),
    );
  }

  /// 页面动作：AI 找资源、刷新、「⋯」（管理来源 / 连接服务器）。在库页 / 浏览外壳里
  /// 登记进外壳的动作槽；不在外壳里时排在搜索行末尾。
  List<Widget> _buildActions() {
    final VoidCallback? manage = _openSourcesAction();
    final VoidCallback? connect = _connectServerAction();
    return <Widget>[
      if (widget.onAiAcquire case final ValueChanged<String> onAi)
        DiscoveryAiAcquireButton(
          key: const ValueKey<String>('manga-discovery-ai-acquire'),
          onPressed: () => onAi(_searchController.text),
        ),
      FushiIconButton(
        key: const ValueKey<String>('manga_discovery_refresh'),
        tooltip: t.refresh,
        onTap: _refresh,
        icon: FushiIcons.refresh,
      ),
      if (manage != null || connect != null)
        FushiOverflowMenu<VoidCallback>(
          key: const ValueKey<String>('manga_discovery_more_menu'),
          tooltip: t.common_more_actions,
          onSelected: (VoidCallback action) => action(),
          items: <PopupMenuEntry<VoidCallback>>[
            if (manage != null)
              FushiPopupMenuItem<VoidCallback>(
                key: const ValueKey<String>('manga_discovery_manage_sources'),
                label: t.manga_discovery_empty_action,
                icon: FushiIcons.settings,
                value: manage,
              ),
            if (connect != null)
              FushiPopupMenuItem<VoidCallback>(
                key: const ValueKey<String>('manga_discovery_connect_server'),
                label: t.discovery_guide_connect_server,
                icon: FushiIcons.storage,
                value: connect,
              ),
          ],
        ),
    ];
  }

  /// 页头：库页壳给了导航条就用它，独立使用时是页面标题，嵌在浏览页里只登记动作。
  Widget _buildHeader({required bool actionsInShell}) {
    final List<Widget> actions = actionsInShell
        ? _buildActions()
        : const <Widget>[];
    final Widget? navigation = widget.navigation;
    if (navigation != null || widget.embedded) {
      if (navigation == null && !actionsInShell) return const SizedBox.shrink();
      return FushiPageHeader.customTitle(
        title: navigation ?? const SizedBox.shrink(),
        actions: actions,
      );
    }
    return FushiPageHeader(title: t.library_view_discover, actions: actions);
  }

  Widget _buildSearch(
    MangaSourceCatalog catalog,
    String selected, {
    required bool actionsInShell,
  }) {
    MangaCatalogSourceEntry? source;
    for (final MangaCatalogSourceEntry e in catalog.entries) {
      if (e.id == selected) source = e;
    }
    final MangaCatalogSourceEntry? scoped = source;
    final int count = catalog.mihonSources.length;
    return Row(
      spacing: 8,
      children: <Widget>[
        Expanded(
          child: FushiSearchBar(
            fieldKey: const ValueKey<String>('discovery_search_field'),
            clearButtonKey: const ValueKey<String>('discovery_search_clear'),
            focusId: const FushiFocusId('manga-discovery-search'),
            size: FushiSearchFieldSize.page,
            controller: _searchController,
            focusNode: _searchFocusNode,
            hintText: scoped != null
                ? t.discovery_search_hint_source(source: scoped.name)
                : count > 0
                ? t.discovery_search_hint_manga(n: count)
                : t.manga_global_search_hint,
            onSubmitted: (String query) =>
                _submitSearch(query, catalog, selected),
          ),
        ),
        if (!actionsInShell) ..._buildActions(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // 「⋯ › 连接服务器」随在线服务模块开关出现 / 消失。
    if (!_injected) {
      ref.watch(appProvider.select((AppModel m) => m.moduleVisibility));
    }
    final MangaSourceCatalog catalog = _catalog();
    final List<MangaDiscoverySourceFeed> feeds = _sourceFeeds();
    // 选中的来源被停用/卸载后自动回落到「全部来源」：把它算成派生值而不是在
    // setState 里纠正，选中项就不可能停在一个已经不存在的 id 上。
    final String selected =
        feeds.any((MangaDiscoverySourceFeed f) => f.id == _selectedSourceId)
        ? _selectedSourceId
        : kDiscoveryAllSourcesId;
    final bool empty = catalog.isEmpty && feeds.isEmpty;
    final bool actionsInShell =
        FushiShellTitleScope.maybeActionsSlotOf(context) != null;
    // 库页材质（2026-10-25 定版）：漫画发现的封面与漫画书架同为光面书皮。
    return ShelfCoverMaterialScope(
      material: ShelfCoverMaterial.glossyBook,
      child: DesktopContentLayout(
        kind: DesktopContentKind.readerShelf,
        child: FushiFloatingChromeOverlay(
          chrome: _buildHeader(actionsInShell: actionsInShell),
          child: BrowseRailScaffold(
            focusIdPrefix: 'manga-source',
            compactStyle: BrowseRailCompactStyle.glyph,
            sections: empty
                ? const <BrowseRailSection>[]
                : mangaDiscoveryRailSections(
                    catalog: catalog,
                    selectedId: selected,
                    onSelect: _selectSource,
                    onOpen: (MangaCatalogSourceEntry e) => _openEntry(e)(),
                    failedIds: _rowFailures.keys.toSet(),
                    onRetry: _retrySource,
                    onSetPinned: _mihonManager == null ? null : _setPinned,
                    onAdd: _openSourcesAction() ?? _connectServerAction(),
                  ),
            headerBuilder: empty
                ? null
                : (BuildContext context, {required bool rail}) => _buildSearch(
                    catalog,
                    selected,
                    actionsInShell: actionsInShell,
                  ),
            child: Builder(
              builder: (BuildContext context) => empty
                  ? _buildEmpty()
                  : selected == kDiscoveryAllSourcesId
                  ? _buildAllSources(feeds)
                  : _buildSelectedSource(catalog, feeds, selected),
            ),
          ),
        ),
      ),
    );
  }

  /// 滚动视图最前面两段：让出浮动工具区 + 宽屏的搜索框。
  List<Widget> _leadSlivers(BuildContext context) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    return <Widget>[
      const SliverToBoxAdapter(child: FushiFloatingChromeInsetSpacer()),
      SliverToBoxAdapter(
        key: const ValueKey<String>('manga_discovery_search_slot'),
        child: BrowseRailHeaderSlot(
          padding: EdgeInsets.fromLTRB(page, 8, page, 0),
        ),
      ),
    ];
  }

  /// 选中单个来源：它的热门网格（自带翻页页尾）+「打开完整目录」。
  Widget _buildSelectedSource(
    MangaSourceCatalog catalog,
    List<MangaDiscoverySourceFeed> feeds,
    String selected,
  ) {
    VoidCallback? open;
    for (final MangaCatalogSourceEntry e in catalog.entries) {
      if (e.id == selected) open = _openEntry(e);
    }
    return CustomScrollView(
      key: PageStorageKey<String>('manga-discovery-scroll-$selected'),
      slivers: <Widget>[
        ..._leadSlivers(context),
        for (final MangaDiscoverySourceFeed feed in feeds)
          if (feed.id == selected)
            MangaDiscoverySourceGrid(
              key: ValueKey<String>(
                'manga_discovery_grid_${feed.id}#$_generation',
              ),
              feed: feed,
              onOpen: open,
            ),
        const SliverSafeArea(
          top: false,
          sliver: SliverToBoxAdapter(child: SizedBox.shrink()),
        ),
      ],
    );
  }

  /// 打开一个来源的完整目录（按来源种类）。
  VoidCallback _openEntry(MangaCatalogSourceEntry entry) =>
      switch (entry.kind) {
        MangaCatalogSourceKind.mokuro => _openMokuro,
        MangaCatalogSourceKind.mihon => () => _openMihonSource(entry.mihon!),
        MangaCatalogSourceKind.opds => () => _openOpdsServer(entry.opds!),
      };

  Widget _buildAllSources(List<MangaDiscoverySourceFeed> feeds) {
    final Map<String, MangaDiscoverySourceFeed> feedsById =
        <String, MangaDiscoverySourceFeed>{
          for (final MangaDiscoverySourceFeed feed in feeds) feed.id: feed,
        };
    // 已停用 / 卸载的来源不再有行，它的旧失败也不该留着。
    final List<ExternalProviderFailure> failures = <ExternalProviderFailure>[
      for (final MapEntry<String, Object> failure in _rowFailures.entries)
        if (feedsById.containsKey(failure.key))
          ExternalProviderFailure.fromException(
            providerId: failure.key,
            operation: 'popular',
            error: failure.value,
          ),
    ];
    String displayNameFor(String feedId) =>
        feedsById[feedId]?.displayName ?? feedId;
    final bool allFailed = feeds.isNotEmpty && failures.length == feeds.length;
    final int generation = _generation;
    final double page = FushiDesignTokens.of(context).spacing.page;
    return CustomScrollView(
      key: const PageStorageKey<String>('manga-discovery-scroll'),
      slivers: <Widget>[
        ..._leadSlivers(context),
        // 槽位恒在（只换内容）：增删这一个 sliver 会让下面的热门行错位重挂、
        // 重新拉取。
        SliverToBoxAdapter(
          key: const ValueKey<String>('manga_discovery_notice_slot'),
          child: failures.isEmpty || allFailed
              ? const SizedBox.shrink()
              : Padding(
                  padding: EdgeInsets.fromLTRB(page, 16, page, 0),
                  child: DiscoveryFailureNotice(
                    key: const ValueKey<String>(
                      'manga_discovery_provider_warning',
                    ),
                    failures: failures,
                    displayNameFor: displayNameFor,
                    onRetry: _retryFailed,
                  ),
                ),
        ),
        // 条目直接来自已启用来源，点开即可读。空行、失败行整行收起。
        //
        // 一个 SliverList 懒建（只建可见范围 + 缓存区）：每行挂载即拉该源第 1 页，
        // 一行一个 SliverToBoxAdapter 会在进入本页时把全部来源的行一次性建出来，
        // 对二十几个源同时并发 loadPopular（PR #1707 审查）。
        SliverList.list(
          key: const ValueKey<String>('manga_discovery_rows'),
          children: <Widget>[
            for (final MangaDiscoverySourceFeed feed in feeds)
              MangaDiscoverySourceRow(
                key: ValueKey<String>(
                  'manga_discovery_source_${feed.id}'
                  '#$generation.${_retries[feed.id] ?? 0}',
                ),
                feed: feed,
                onResult: (Object? error) =>
                    _onRowResult(generation, feed.id, error),
              ),
          ],
        ),
        // 只有 mokuro / 服务器、没有在线源：没有热门行可列，说明从左栏点开。
        if (feeds.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: FushiPlaceholderMessage(
              key: const ValueKey<String>('manga_discovery_catalog_only'),
              icon: FushiIcons.travelExplore,
              message: t.discovery_source_pick_hint,
            ),
          ),
        if (allFailed)
          SliverFillRemaining(
            hasScrollBody: false,
            child: DiscoveryAllSourcesFailed(
              key: const ValueKey<String>('manga_discovery_feeds_failed'),
              names: <String>{
                for (final MangaDiscoverySourceFeed feed in feeds)
                  feed.displayName,
              },
              retryKey: const ValueKey<String>('manga_discovery_retry_all'),
              onRetry: _refresh,
            ),
          ),
        const SliverSafeArea(
          top: false,
          sliver: SliverToBoxAdapter(
            child: DiscoveryLoadMoreFooter(loading: false),
          ),
        ),
      ],
    );
  }

  /// 一个来源都没有：整页引导。装扩展只在有扩展宿主的平台说（iOS 等本来就装不了）；
  /// 按钮只在真有去处时出现（宿主给了 [MangaDiscoveryPage.onOpenSources]，或库页壳
  /// 真有「来源」视图）。
  Widget _buildEmpty() {
    final bool extensions = OnlineSourceKind.manga.isAvailable;
    final VoidCallback? openSources = _openSourcesAction();
    final VoidCallback? connect = _connectServerAction();
    return CustomScrollView(
      slivers: <Widget>[
        const SliverToBoxAdapter(child: FushiFloatingChromeInsetSpacer()),
        SliverFillRemaining(
          hasScrollBody: false,
          child: FushiPlaceholderMessage(
            key: const ValueKey<String>('manga_discovery_empty'),
            icon: FushiIcons.travelExplore,
            message: t.discovery_no_sources_title_manga,
            detail: extensions
                ? t.discovery_no_sources_hint_manga
                : t.discovery_no_sources_hint,
            action: openSources == null && connect == null
                ? null
                : Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: <Widget>[
                      if (openSources != null)
                        FushiFilledButton.icon(
                          key: const ValueKey<String>(
                            'manga_discovery_open_sources',
                          ),
                          onPressed: openSources,
                          icon: const FushiIcon(FushiIcons.libraryAdd),
                          label: Text(
                            extensions
                                ? t.discovery_install_extension
                                : t.manga_discovery_empty_action,
                          ),
                        ),
                      if (connect != null)
                        FushiFilledButton.tonalIcon(
                          key: const ValueKey<String>(
                            'manga_discovery_empty_connect',
                          ),
                          onPressed: connect,
                          icon: const FushiIcon(FushiIcons.storage),
                          label: Text(t.discovery_guide_connect_server),
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

/// 一格来源条目：封面 + 两行标题，点开即可读。行与网格共用。
class _SourceItemTile extends StatelessWidget {
  const _SourceItemTile({required this.item});

  final MangaDiscoverySourceItem item;

  @override
  Widget build(BuildContext context) => DiscoveryCoverTile(
    title: item.title,
    cover: item.buildCover(context),
    onTap: () => item.open(context),
  );
}

/// 一条「来源热门」横滑行（[DiscoveryCoverStrip]）；空 / 失败整行收起。
///
/// 首次挂载才拉第 1 页（发现视图本身已惰性构建，不会因页面存在就打请求风暴）。
/// 失败不在行内立牌坊，而是经 [onResult] 报给页面，汇总进页首横幅——二十几个源
/// 各自一块错误卡片会把真正拉到内容的行挤出屏幕，但完全静默又让用户以为那个源
/// 什么都没有。
///
/// 加载中渲染的是**带源名的行头 + 同几何封面骨架**，加载完成那一刻不会凭空插入一整条
/// 卡片高度，行整体高度在 pending → done 之间不变。
class MangaDiscoverySourceRow extends StatefulWidget {
  const MangaDiscoverySourceRow({required this.feed, this.onResult, super.key});

  final MangaDiscoverySourceFeed feed;

  /// 拉取结束回报：null = 成功，否则是失败原因。
  final ValueChanged<Object?>? onResult;

  @override
  State<MangaDiscoverySourceRow> createState() =>
      _MangaDiscoverySourceRowState();
}

class _MangaDiscoverySourceRowState extends State<MangaDiscoverySourceRow> {
  List<MangaDiscoverySourceItem>? _items;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final List<MangaDiscoverySourceItem> loaded = await widget.feed
          .loadPopular();
      if (!mounted) return;
      setState(() => _items = loaded);
      widget.onResult?.call(null);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _failed = true);
      widget.onResult?.call(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const SizedBox.shrink();
    final List<MangaDiscoverySourceItem>? loaded = _items;
    if (loaded != null && loaded.isEmpty) return const SizedBox.shrink();
    final MangaDiscoverySourceFeed feed = widget.feed;
    final void Function(BuildContext context)? openCatalog = feed.openCatalog;
    return DiscoveryCoverStrip(
      title: feed.displayName,
      caption: t.mihon_source_popular,
      storageKey: 'manga-discovery-shelf-${feed.id}',
      trailing: openCatalog == null
          ? null
          : DiscoveryViewAllButton(
              key: ValueKey<String>('manga_discovery_view_all_${feed.id}'),
              onPressed: () => openCatalog(context),
            ),
      itemCount: loaded?.length,
      itemBuilder: (BuildContext context, int index) =>
          _SourceItemTile(item: loaded![index]),
    );
  }
}

/// 选中单个来源时的热门网格（sliver）：按宽度自适应列数，滚到离底
/// [kDiscoveryAutoLoadExtent] 以内自动翻下一页（来源给了
/// [MangaDiscoverySourceFeed.loadPopularPage] 时）。
///
/// 与横滑行不同，这里失败**不收起**：用户已经明确只看这一个源，整块消失会让
/// 页面看起来像「这个源什么都没有」，所以给失败提示 + 重试。翻页失败保留已有
/// 条目，页尾换成重试按钮，且不再自动重试（否则每滚一下就重打一次坏掉的页）。
class MangaDiscoverySourceGrid extends StatefulWidget {
  const MangaDiscoverySourceGrid({required this.feed, this.onOpen, super.key});

  final MangaDiscoverySourceFeed feed;

  /// 「打开完整目录」的去处；null = 用 [MangaDiscoverySourceFeed.openCatalog]。
  final VoidCallback? onOpen;

  @override
  State<MangaDiscoverySourceGrid> createState() =>
      _MangaDiscoverySourceGridState();
}

class _MangaDiscoverySourceGridState extends State<MangaDiscoverySourceGrid>
    with StateResourceScope<MangaDiscoverySourceGrid> {
  List<MangaDiscoverySourceItem>? _items;
  bool _failed = false;
  int _page = 1;
  bool _hasMore = false;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;

  /// 竞态哨兵：重试 / 首页重拉后，晚到的旧翻页结果不许接到新列表尾部。
  int _seq = 0;

  ScrollPosition? _position;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFirst());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _position)) return;
    _position = position;
    if (position != null) {
      listenTo(position, _onScroll, slot: #position);
    } else {
      onTeardown(() {}, slot: #position);
    }
  }

  void _onScroll() {
    final ScrollPosition? position = _position;
    if (position == null || !position.hasContentDimensions) return;
    if (discoveryShouldLoadMore(position)) unawaited(_loadMore());
  }

  /// 首页内容不够撑满视口时没有滚动事件可等：画完这一帧再判一次。
  void _checkFillAfterFrame() {
    schedulePostFrame((_) {
      if (mounted) _onScroll();
    });
  }

  Future<void> _loadFirst() async {
    final int seq = ++_seq;
    if (_items != null || _failed) {
      setState(() {
        _items = null;
        _failed = false;
        _page = 1;
        _hasMore = false;
        _loadingMore = false;
        _loadMoreFailed = false;
      });
    }
    try {
      final Future<MangaDiscoverySourcePage> Function(int page)? loadPage =
          widget.feed.loadPopularPage;
      final MangaDiscoverySourcePage page = loadPage != null
          ? await loadPage(1)
          : MangaDiscoverySourcePage(
              items: await widget.feed.loadPopular(),
              hasMore: false,
            );
      if (!mounted || seq != _seq) return;
      setState(() {
        _items = page.items;
        _hasMore = page.hasMore;
      });
      _checkFillAfterFrame();
    } on Object {
      if (!mounted || seq != _seq) return;
      setState(() => _failed = true);
    }
  }

  Future<void> _loadMore() async {
    final Future<MangaDiscoverySourcePage> Function(int page)? loadPage =
        widget.feed.loadPopularPage;
    final List<MangaDiscoverySourceItem>? current = _items;
    if (loadPage == null ||
        current == null ||
        !_hasMore ||
        _loadingMore ||
        _loadMoreFailed) {
      return;
    }
    final int seq = _seq;
    final int nextPage = _page + 1;
    setState(() => _loadingMore = true);
    try {
      final MangaDiscoverySourcePage page = await loadPage(nextPage);
      if (!mounted || seq != _seq) return;
      setState(() {
        _items = <MangaDiscoverySourceItem>[...current, ...page.items];
        _page = nextPage;
        _hasMore = page.hasMore;
        _loadingMore = false;
      });
      _checkFillAfterFrame();
    } on Object {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _retryLoadMore() {
    setState(() => _loadMoreFailed = false);
    unawaited(_loadMore());
  }

  @override
  Widget build(BuildContext context) {
    final List<MangaDiscoverySourceItem>? loaded = _items;
    final Widget body;
    if (_failed) {
      body = SliverToBoxAdapter(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.cloudOff,
          tone: FushiPlaceholderTone.error,
          message: t.manga_discovery_load_failed,
          // 2026-10 体验优化：重试按钮统一 FilledButton.icon(refresh_rounded)。
          action: FushiFilledButton.icon(
            key: const ValueKey<String>('manga_discovery_retry'),
            onPressed: () => unawaited(_loadFirst()),
            icon: const FushiIcon(FushiIcons.refresh),
            label: Text(t.retry),
          ),
        ),
      );
    } else if (loaded == null) {
      // 首页未到：同几何骨架网格占位。
      body = _coverGrid(
        itemCount: 12,
        itemBuilder: (BuildContext context, int index) =>
            const DiscoveryCoverTileSkeleton(),
      );
    } else if (loaded.isEmpty) {
      body = SliverToBoxAdapter(
        child: FushiPlaceholderMessage(
          key: const ValueKey<String>('manga_discovery_grid_empty'),
          icon: FushiIcons.searchOff,
          message: t.discovery_empty,
        ),
      );
    } else {
      // 2026-10 动效重做：首屏结果卡错峰淡入，翻页补进来的卡瞬间出现。
      body = FushiEntranceScope(
        child: _coverGrid(
          itemCount: loaded.length,
          itemBuilder: (BuildContext context, int index) =>
              FushiStaggeredEntrance(
                index: index,
                child: _SourceItemTile(item: loaded[index]),
              ),
        ),
      );
    }
    final Widget footer;
    if (_loadMoreFailed) {
      footer = Center(
        child: FushiTextButton.icon(
          key: const ValueKey<String>('manga_discovery_load_more_retry'),
          onPressed: _retryLoadMore,
          icon: const FushiIcon(FushiIcons.refresh),
          label: Text(t.retry),
        ),
      );
    } else if (_hasMore && !_loadingMore && loaded != null) {
      // 自动翻页的键盘 / 手柄兜底：焦点走到页尾也能手动拉下一页。
      footer = Center(
        child: FushiTextButton(
          key: const ValueKey<String>('manga_discovery_load_more'),
          onPressed: () => unawaited(_loadMore()),
          child: Text(t.discovery_load_more),
        ),
      );
    } else {
      footer = DiscoveryLoadMoreFooter(loading: _loadingMore);
    }
    final double page = FushiDesignTokens.of(context).spacing.page;
    final void Function(BuildContext context)? catalog =
        widget.feed.openCatalog;
    final VoidCallback? open =
        widget.onOpen ?? (catalog == null ? null : () => catalog(context));
    return SliverMainAxisGroup(
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(page, 16, page, 12),
            child: DiscoveryBlockHeader(
              title: t.mihon_source_popular,
              trailing: open == null
                  ? null
                  : FushiTextButton.icon(
                      key: const ValueKey<String>('manga-source-selected-open'),
                      onPressed: open,
                      icon: const FushiIcon(FushiIcons.openInNew),
                      label: Text(t.discovery_open_catalog),
                    ),
            ),
          ),
        ),
        body,
        SliverToBoxAdapter(child: footer),
      ],
    );
  }
}

/// 封面网格：列数随宽度（窄屏 3 列，宽屏一格约 175）。
Widget _coverGrid({
  required int itemCount,
  required IndexedWidgetBuilder itemBuilder,
}) => FushiSliverWidthBuilder(
  builder: (BuildContext context, double width) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    final double content = width - page * 2;
    final int columns = discoveryCoverGridColumns(content);
    final double gap = content < 600 ? 12 : kDiscoveryCoverGap;
    final double tile = (content - gap * (columns - 1)) / columns;
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: page),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: gap,
          mainAxisSpacing: 20,
          mainAxisExtent: discoveryCoverTileHeight(context, tile),
        ),
        itemCount: itemCount,
        itemBuilder: itemBuilder,
      ),
    );
  },
);
