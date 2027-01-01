import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_user_data_refresh.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_aggregate_search_view.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_routes.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_session.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_widgets.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_grid_view.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInset;
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_error_detail.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart';
import 'package:fushi/src/utils/components/fushi_page_masthead.dart'
    show fushiPageTitleTextStyle;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';

/// 一台服务器的首页（2027-01 重设计，用户按设计稿定）：页头是服务器名，点它出
/// 菜单（切换服务器 / 切换线路 / 搜索所有服务器 / 管理服务器），宽屏右侧常驻
/// 搜索框；左栏是「首页」+ 按电影 / 剧集分组的媒体库（[BrowseRailScaffold]，窄屏
/// 横滑 chip、Apple 系统分段），右侧首页是「继续观看」横滚行 + 每个库一行「该库
/// 最新」。点左栏的库，右侧就地换成那个库的片单
/// （[MediaServerGridView.embedded]），不跳页；输入搜索词同样就地出结果。
///
/// **每库一行取的是 `/Items/Latest?ParentId=<库>`（剧按系列聚合）**，与 Emby /
/// Jellyfin 官方及主流第三方客户端的首页同形：一行海报，剧卡带未看数角标。此前取
/// 的是库的直接子级（`/Items?ParentId=<库>`），按文件夹组织的库（「动漫」库下面是
/// 「完结动漫 / 新番完结」几个物理文件夹）一行全是灰色文件夹卡。只有服务器没有
/// Latest 端点（飞牛等兼容层，装饰行失败即空）时才退回直接子级。没有单独的全服
/// 「最近添加」行：它就是各库最新行的并集，重复一遍只多一发请求。
///
/// [MediaServerBrowser.listLibraries] 是主干：失败整页错误 + 重试，同时决定页头
/// 的连接状态点。其余都是装饰行：失败即空、该行不显示（契约文档的两档失败语义）。
class MediaServerHomeView extends StatefulWidget {
  const MediaServerHomeView({
    required this.session,
    this.showBackButton = false,
    this.servers = const <MediaServerBrowser>[],
    this.onSwitchServer,
    this.routeUrls = const <String>[],
    this.onSwitchRoute,
    this.onManageServers,
    super.key,
  });

  final MediaServerSession session;

  /// 多台服务器时首页压在服务器列表之上，页头给一个返回箭头；单台直进时列表在
  /// 返回时才出现，箭头同样有效（嵌套栈底下就是列表）。
  final bool showBackButton;

  /// 全部已登录服务器（含当前这台）。多于一台且给了 [onSwitchServer] 时，页头
  /// 服务器名旁出「切换服务器」菜单，不必先退回列表。
  final List<MediaServerBrowser> servers;

  /// 切到另一台服务器（由列表视图把本页替换成那台的首页）。
  final ValueChanged<MediaServerBrowser>? onSwitchServer;

  /// 这台服务器的全部访问地址；多于一条且给了 [onSwitchRoute] 时菜单里列出其余
  /// 几条。当前线路是 [MediaServerBrowser.serverUrl]。
  final List<String> routeUrls;

  /// 切线路（由列表视图写配置、按新线路重建浏览器后把本页换掉）。`home` 是本页的
  /// context，用来找到要换掉的那条路由。
  final void Function(BuildContext home, String url)? onSwitchRoute;

  /// 打开服务器设置（增删改服务器）。
  final VoidCallback? onManageServers;

  @override
  State<MediaServerHomeView> createState() => _MediaServerHomeViewState();
}

class _MediaServerHomeViewState extends State<MediaServerHomeView>
    with StateResourceScope<MediaServerHomeView>, MediaServerUserDataRefresh {
  List<MediaServerLibrary>? _libraries;
  Object? _librariesError;
  List<MediaServerItem> _continueWatching = const <MediaServerItem>[];

  /// 每个库一行的最新 20 条；缺项 = 还没回来或失败（失败的行不显示）。
  final Map<String, List<MediaServerItem>> _libraryRows =
      <String, List<MediaServerItem>>{};

  /// 重试 +1；旧一轮的响应回来时丢掉。也是进场窗口的 replayKey。
  int _generation = 0;

  /// 首页行已经有结果（有条目 / 空 / 失败）的库；全部落定前没有任何一行时画骨架。
  final Set<String> _settledRows = <String>{};

  /// 左栏选中的库；null = 首页。
  String? _libraryId;

  /// 页头搜索框里生效的词；非空时右侧是整台服务器的搜索结果。
  String _query = '';

  /// 刷新当前片单 +1（片单自己持有分页状态，换 key 重建）。
  int _paneEpoch = 0;

  final TextEditingController _searchController = TextEditingController();
  late final FocusNode _searchFocusNode = FocusNode(
    debugLabel: 'media-server-home-search-${widget.session.serverId}',
  );
  final GlobalKey<PopupMenuButtonState<VoidCallback>> _menuKey =
      GlobalKey<PopupMenuButtonState<VoidCallback>>();

  MediaServerBrowser get _browser => widget.session.browser;

  MediaServerConnectionStatus get _status {
    if (_librariesError != null) return MediaServerConnectionStatus.offline;
    if (_libraries == null) return MediaServerConnectionStatus.connecting;
    return MediaServerConnectionStatus.online;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _searchFocusNode.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final int generation = ++_generation;
    setState(() {
      _libraries = null;
      _librariesError = null;
      _continueWatching = const <MediaServerItem>[];
      _libraryRows.clear();
      _settledRows.clear();
    });
    // 主干与装饰行并行；装饰行各自吞错，不拖累主干。
    unawaited(_loadContinueWatching(generation));
    List<MediaServerLibrary> libraries;
    try {
      libraries = await _browser.listLibraries();
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() => _librariesError = e);
      return;
    }
    if (!mounted || generation != _generation) return;
    setState(() => _libraries = libraries);
    for (final MediaServerLibrary library in libraries) {
      unawaited(_loadLibraryRow(generation, library));
    }
  }

  @override
  String get userDataServerId => widget.session.serverId;

  /// 服务器上的已播放 / 断点变了：「继续观看」与各库行原地重拉（不清空、不出
  /// 骨架）。媒体库清单本身没变，不重取；还没取到媒体库时首屏本来就在拉新数据。
  @override
  Future<void> refreshUserDataInPlace() async {
    final List<MediaServerLibrary>? libraries = _libraries;
    if (libraries == null) return;
    final int generation = _generation;
    await Future.wait(<Future<void>>[
      _loadContinueWatching(generation),
      for (final MediaServerLibrary library in libraries)
        _loadLibraryRow(generation, library),
    ]);
  }

  Future<List<MediaServerItem>> _decor(
    String what,
    Future<List<MediaServerItem>> Function() fetch,
  ) async {
    try {
      return await fetch();
    } catch (e) {
      debugPrint('[media-server] $what failed: $e');
      return const <MediaServerItem>[];
    }
  }

  Future<void> _loadContinueWatching(int generation) async {
    final List<List<MediaServerItem>> both = await Future.wait(
      <Future<List<MediaServerItem>>>[
        _decor('resume', _browser.listResume),
        _decor('next-up', _browser.listNextUp),
      ],
    );
    if (!mounted || generation != _generation) return;
    // Resume 在前（有断点的优先），NextUp 补上没断点的下一集；同 id 去重。
    final Set<String> seen = <String>{};
    final List<MediaServerItem> merged = <MediaServerItem>[
      for (final List<MediaServerItem> list in both)
        for (final MediaServerItem item in list)
          if (item.isPlayable && seen.add(item.id)) item,
    ];
    setState(() => _continueWatching = merged);
  }

  /// 一个库的首页行：先要该库最新（剧按系列聚合）；拿不到（端点缺失 / 失败 /
  /// 空）才退回库的直接子级。
  Future<void> _loadLibraryRow(
    int generation,
    MediaServerLibrary library,
  ) async {
    final List<MediaServerItem> latest = await _decor(
      'latest ${library.name}',
      () => _browser.listLatest(
        libraryId: library.id,
        limit: kMediaServerRowLimit,
      ),
    );
    if (!mounted || generation != _generation) return;
    if (latest.isNotEmpty) {
      setState(() {
        _libraryRows[library.id] = latest;
        _settledRows.add(library.id);
      });
      return;
    }
    try {
      final MediaServerBrowser browser = _browser;
      final MediaServerPage page = browser is MediaServerLibraryItems
          ? await (browser as MediaServerLibraryItems).listLibraryItems(
              library: library,
              limit: kMediaServerRowLimit,
            )
          : await browser.listChildren(
              parentId: library.id,
              limit: kMediaServerRowLimit,
            );
      if (!mounted || generation != _generation) return;
      setState(() {
        _libraryRows[library.id] = page.items;
        _settledRows.add(library.id);
      });
    } catch (e) {
      debugPrint('[media-server] library row ${library.name} failed: $e');
      if (!mounted || generation != _generation) return;
      setState(() => _settledRows.add(library.id));
    }
  }

  /// 左栏选中一项（null = 首页）：同时退出搜索。
  void _select(String? libraryId) {
    _searchController.clear();
    setState(() {
      _query = '';
      _libraryId = libraryId;
    });
  }

  void _setQuery(String value) {
    final String query = value.trim();
    if (query == _query) return;
    setState(() => _query = query);
  }

  /// 刷新眼前这一块：在某个库 / 搜索结果里只重拉片单，在首页重拉整页。
  void _refresh() {
    if (_query.isNotEmpty || _selectedLibrary != null) {
      setState(() => _paneEpoch += 1);
      return;
    }
    unawaited(_load());
  }

  MediaServerLibrary? get _selectedLibrary {
    final String? id = _libraryId;
    if (id == null) return null;
    for (final MediaServerLibrary library
        in _libraries ?? const <MediaServerLibrary>[]) {
      if (library.id == id) return library;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiSkinSwitch(
      // Apple 导航栏不画徽标：状态与地址排在大标题下一行，菜单并进动作组。
      apple: (BuildContext context) => _page(
        context,
        subtitle: _statusLine(tokens),
        actions: <Widget>[
          if (_hasMenu) _serverMenu(icon: const FushiIcon(FushiIcons.swap)),
          ..._headerActions(searchButton: true),
        ],
      ),
      material: (BuildContext context) {
        // 搜索框与左栏同一断点出现：窄屏 / 墨水屏仍是一枚搜索图标。
        final bool field =
            shellRedesignActive(context) &&
            MediaQuery.sizeOf(context).width >= kBrowseRailBreakpoint;
        return _page(
          context,
          trailingField: field ? _searchField() : null,
          actions: _headerActions(searchButton: !field),
        );
      },
    );
  }

  /// 两套外观共用的页面骨架；页头里放什么由 [build] 按外观给。
  Widget _page(
    BuildContext context, {
    required List<Widget> actions,
    Widget? subtitle,
    Widget? trailingField,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool menu = _hasMenu;
    return MediaServerPageShell(
      title: _browser.displayName,
      badge: (BuildContext context, bool _, double _) => _titleBadge(menu),
      onTitleTap: menu ? () => _menuKey.currentState?.showButtonMenu() : null,
      trailingField: trailingField,
      subtitle: subtitle,
      actions: actions,
      legacyHeader: FushiPageHeader.customTitle(
        title: _buildTitle(context, tokens),
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          tokens.spacing.gap,
          tokens.spacing.page,
          tokens.spacing.gap,
        ),
        leading: widget.showBackButton
            ? FushiRouteBackButton(
                onPressed: () => Navigator.of(context).maybePop(),
              )
            : null,
        actions: actions,
      ),
      body: (BuildContext context, double top) => FushiFloatingChromeInset(
        top: top,
        child: BrowseRailScaffold(
          // 库条目的 key = `media-server-rail-library-<库 id>`（集成测试按它找库）。
          focusIdPrefix: 'media-server-rail',
          sections: _railSections(),
          child: Builder(builder: _buildPane),
        ),
      ),
    );
  }

  /// 左栏：首页 + 按类型分组的媒体库。整页错误时不画（只剩一个「首页」没有意义）。
  List<BrowseRailSection> _railSections() {
    if (_librariesError != null) return const <BrowseRailSection>[];
    final List<MediaServerLibrary> libraries =
        _libraries ?? const <MediaServerLibrary>[];
    final bool browsing = _query.isEmpty;
    final String? selected = _selectedLibrary?.id;
    return <BrowseRailSection>[
      BrowseRailSection(
        id: 'home',
        items: <BrowseRailItem>[
          BrowseRailItem(
            id: 'home',
            title: t.nav_home,
            icon: FushiIcons.home,
            selected: browsing && selected == null,
            onSelect: () => _select(null),
          ),
        ],
      ),
      for (final MediaServerLibraryKind kind in MediaServerLibraryKind.values)
        BrowseRailSection(
          id: kind.name,
          title: switch (kind) {
            MediaServerLibraryKind.movies => t.video_discovery_category_movie,
            MediaServerLibraryKind.tvShows => t.video_discovery_category_tv,
            MediaServerLibraryKind.mixed => t.discovery_rail_other,
          },
          items: <BrowseRailItem>[
            for (final MediaServerLibrary library in libraries)
              if (library.kind == kind)
                BrowseRailItem(
                  id: 'library-${library.id}',
                  title: library.name,
                  image: MediaServerLibraryThumb(
                    browser: _browser,
                    library: library,
                    fallbackItems:
                        _libraryRows[library.id] ?? const <MediaServerItem>[],
                  ),
                  imageIsCover: true,
                  selected: browsing && selected == library.id,
                  onSelect: () => _select(library.id),
                ),
          ],
        ),
    ];
  }

  /// 右侧：搜索结果 / 选中库的片单 / 首页（骨架、错误、正文）。切换时交叉淡入
  /// （effects 弹簧，不过冲）。
  Widget _buildPane(BuildContext context) {
    final FushiMotionScheme motion = context.fushiMotion;
    final MediaServerLibrary? library = _selectedLibrary;
    final Widget pane;
    if (_query.isNotEmpty) {
      pane = MediaServerGridView.embedded(
        key: ValueKey<(String, int)>(('search', _paneEpoch)),
        session: widget.session,
        parentId: null,
        title: t.search,
        query: _query,
      );
    } else if (library != null) {
      pane = MediaServerGridView.embedded(
        key: ValueKey<(String, int)>(('library-${library.id}', _paneEpoch)),
        session: widget.session,
        parentId: library.id,
        title: library.name,
        library: library,
      );
    } else {
      pane = _buildBody(FushiFloatingChromeInset.of(context));
    }
    return AnimatedSwitcher(
      duration: motion.effectsDefault.duration,
      switchInCurve: motion.effectsDefault.curve,
      switchOutCurve: motion.effectsDefault.curve,
      child: pane,
    );
  }

  Widget _searchField() => FushiSearchBar(
    fieldKey: const ValueKey<String>('media-server-home-search-field'),
    focusId: FushiFocusId('${widget.session.serverId}-home-search'),
    controller: _searchController,
    focusNode: _searchFocusNode,
    hintText: t.media_server_search_hint,
    debounce: const Duration(milliseconds: 350),
    onQueryChanged: _setQuery,
  );

  /// 页头动作：搜索（没有常驻搜索框时）/ 刷新。
  List<Widget> _headerActions({required bool searchButton}) {
    return <Widget>[
      if (searchButton)
        FushiIconButton(
          key: const ValueKey<String>('media-server-home-search'),
          icon: FushiIcons.search,
          tooltip: t.search,
          label: t.search,
          focusId: FushiFocusId('${widget.session.serverId}-home-search'),
          onTap: () => openMediaServerGrid(
            context,
            widget.session,
            parentId: null,
            title: t.search,
          ),
        ),
      FushiIconButton(
        key: const ValueKey<String>('media-server-home-refresh'),
        icon: FushiIcons.refresh,
        tooltip: t.refresh,
        focusId: FushiFocusId('${widget.session.serverId}-home-refresh'),
        onTap: _refresh,
      ),
    ];
  }

  bool get _canSwitchServer =>
      widget.onSwitchServer != null && widget.servers.length > 1;

  bool get _canSwitchRoute =>
      widget.onSwitchRoute != null && widget.routeUrls.length > 1;

  bool get _hasMenu =>
      _canSwitchServer ||
      _canSwitchRoute ||
      widget.servers.length > 1 ||
      widget.onManageServers != null;

  /// 服务器菜单：各台服务器 → 其余线路 → 搜索所有服务器 / 管理服务器。从触发钮
  /// 下沿弹出，不盖住服务器名。菜单项的值就是要做的事。
  Widget _serverMenu({Widget? icon, Widget? child}) {
    return KeyedSubtree(
      key: const ValueKey<String>('media-server-home-switch'),
      child: FushiPopupMenuButton<VoidCallback>(
        key: _menuKey,
        tooltip: t.media_server_servers_title,
        position: PopupMenuPosition.under,
        icon: icon,
        onSelected: (VoidCallback action) => action(),
        itemBuilder: _menuItems,
        child: child,
      ),
    );
  }

  List<PopupMenuEntry<VoidCallback>> _menuItems(BuildContext _) {
    final List<PopupMenuEntry<VoidCallback>> servers =
        <PopupMenuEntry<VoidCallback>>[
          if (_canSwitchServer)
            for (final MediaServerBrowser browser in widget.servers)
              FushiPopupMenuItem<VoidCallback>(
                label: browser.displayName,
                detail: browser.serverUrl,
                selected: browser.serverId == _browser.serverId,
                value: () {
                  if (browser.serverId != _browser.serverId) {
                    widget.onSwitchServer!(browser);
                  }
                },
              ),
        ];
    final List<PopupMenuEntry<VoidCallback>> routes =
        <PopupMenuEntry<VoidCallback>>[
          if (_canSwitchRoute)
            for (final String url in widget.routeUrls)
              if (url != _browser.serverUrl)
                FushiPopupMenuItem<VoidCallback>(
                  label: t.media_server_route_switch,
                  detail: url,
                  icon: FushiIcons.swap,
                  value: () => widget.onSwitchRoute!(context, url),
                ),
        ];
    final VoidCallback? manage = widget.onManageServers;
    final List<PopupMenuEntry<VoidCallback>> rest =
        <PopupMenuEntry<VoidCallback>>[
          if (widget.servers.length > 1)
            FushiPopupMenuItem<VoidCallback>(
              key: const ValueKey<String>('media-server-home-search-all'),
              label: t.media_server_search_all,
              icon: FushiIcons.travelExplore,
              value: _searchAll,
            ),
          if (manage != null)
            FushiPopupMenuItem<VoidCallback>(
              key: const ValueKey<String>('media-server-home-manage'),
              label: t.media_server_manage,
              icon: FushiIcons.settingsGear,
              value: manage,
            ),
        ];
    return <PopupMenuEntry<VoidCallback>>[
      for (final List<PopupMenuEntry<VoidCallback>> group
          in <List<PopupMenuEntry<VoidCallback>>>[servers, routes, rest].where(
            (List<PopupMenuEntry<VoidCallback>> group) => group.isNotEmpty,
          )) ...<PopupMenuEntry<VoidCallback>>[
        if (!identical(group, servers) &&
            (servers.isNotEmpty ||
                (identical(group, rest) && routes.isNotEmpty)))
          const PopupMenuDivider(),
        ...group,
      ],
    ];
  }

  void _searchAll() {
    openMediaServerAggregateSearch(context, <MediaServerSession>[
      for (final MediaServerBrowser browser in widget.servers)
        MediaServerSession(
          browser: browser,
          play: widget.session.play,
          library: widget.session.library,
        ),
    ]);
  }

  /// 服务器名后面的连接状态点 + 菜单箭头（M3E 页头）。
  Widget _titleBadge(bool menu) {
    final Widget dot = MediaServerStatusDot(status: _status);
    if (!menu) return dot;
    return _serverMenu(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: kMinInteractiveDimension,
          minHeight: kMinInteractiveDimension,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: <Widget>[
            dot,
            FushiIcon(
              FushiIcons.expandMore,
              color: FushiRoleColors.of(context).secondaryLabel,
            ),
          ],
        ),
      ),
    );
  }

  /// Apple 大标题下一行：连接状态点 + 服务器类型 · 地址。
  Widget _statusLine(FushiDesignTokens tokens) {
    final MediaServerFamily family = mediaServerFamilyOf(_browser.serverId);
    return Row(
      key: const ValueKey<String>('media-server-home-status'),
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        MediaServerStatusDot(status: _status),
        SizedBox(width: tokens.spacing.gap),
        Flexible(
          child: Text(
            '${mediaServerFamilyLabel(family)} · ${_browser.serverUrl}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.type.metadata.copyWith(
              color: tokens.surfaces.onVariant,
            ),
          ),
        ),
      ],
    );
  }

  /// 墨水屏的页头标题：状态点 + 服务器名 + 服务器菜单钮。
  /// Material（M3E）下整组装进一枚标题胶囊（与其它页头的标题胶囊同形同字阶）；
  /// Apple 是大标题粗体收字距。
  Widget _buildTitle(BuildContext context, FushiDesignTokens tokens) {
    final bool menu = _hasMenu;
    Widget row(TextStyle style, MainAxisSize size) => Row(
      mainAxisSize: size,
      children: <Widget>[
        MediaServerStatusDot(status: _status),
        SizedBox(width: tokens.spacing.gap + 2),
        Flexible(
          child: Text(
            _browser.displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        if (menu)
          _serverMenu(
            icon: FushiIcon(
              FushiIcons.expandMore,
              color: FushiRoleColors.of(context).secondaryLabel,
            ),
          ),
      ],
    );
    return FushiSkinSwitch(
      // Apple：大标题粗体收字距，不套胶囊。
      // 页名叠上用户的页面标题样式（拍板台 DN2p82rNPg）。
      apple: (BuildContext _) => row(
        fushiPageTitleTextStyle(
          context,
          tokens.type.pageTitle.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
          ),
        ),
        MainAxisSize.max,
      ),
      material: (BuildContext _) {
        final TextStyle style = FushiPageChromeTitle.titleStyleOf(context);
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: FushiPageChromeCapsule(
            padding: EdgeInsetsDirectional.fromSTEB(20, 4, menu ? 4 : 20, 4),
            child: DefaultTextStyle.merge(
              style: style,
              child: row(style, MainAxisSize.min),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBody(double top) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Object? error = _librariesError;
    if (error != null) {
      return Padding(
        key: ValueKey<String>('media-server-home-error-$_generation'),
        padding: EdgeInsets.only(top: top),
        child: FushiPlaceholderMessage(
          icon: FushiIcons.cloudOff,
          tone: FushiPlaceholderTone.error,
          message: t.jellyfin_libraries_load_failed,
          detail: mediaServerErrorDetail(error),
          action: FushiFilledButton.icon(
            key: const ValueKey<String>('media-server-home-retry'),
            onPressed: () => unawaited(_load()),
            icon: const FushiIcon(FushiIcons.refresh),
            label: Text(t.retry),
          ),
        ),
      );
    }
    final List<MediaServerLibrary>? libraries = _libraries;
    if (libraries == null) return _buildSkeleton(tokens, top);
    final String prefix = widget.session.serverId;
    final double cardHeight = mediaServerRowCardHeight(context);
    final List<MediaServerLibrary> rows = <MediaServerLibrary>[
      for (final MediaServerLibrary library in libraries)
        if (_libraryRows[library.id]?.isNotEmpty ?? false) library,
    ];
    final bool pending = _settledRows.length < libraries.length;
    return FushiEntranceScope(
      key: ValueKey<String>('media-server-home-content-$_generation'),
      replayKey: _generation,
      child: CustomScrollView(
        key: PageStorageKey<String>('$prefix-home'),
        slivers: <Widget>[
          // 让开叠在上面的页头（内容滚到页头底下）。
          SliverToBoxAdapter(child: SizedBox(height: top)),
          if (_continueWatching.isNotEmpty)
            SliverToBoxAdapter(child: _continueRow(prefix)),
          for (final MediaServerLibrary library in rows)
            SliverToBoxAdapter(
              child: _itemRow(
                key: ValueKey<String>('media-server-home-row-${library.id}'),
                title: library.name,
                storageKey: '$prefix-home-row-${library.id}',
                items: _libraryRows[library.id]!,
                cardHeight: cardHeight,
                onViewAll: () => _select(library.id),
                viewAllFocusId: FushiFocusId('$prefix-row-all-${library.id}'),
              ),
            ),
          if (rows.isEmpty && pending)
            SliverToBoxAdapter(
              child: FushiSkeletonShimmer(
                child: Padding(
                  padding: EdgeInsets.all(tokens.spacing.page),
                  child: _skeletonRow(
                    tokens,
                    width: kMediaServerRowCardWidth,
                    height: cardHeight,
                    child: const MediaServerPosterSkeleton(),
                  ),
                ),
              ),
            )
          else if (rows.isEmpty && _continueWatching.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: FushiPlaceholderMessage(
                icon: FushiIcons.collection,
                message: t.media_server_items_empty,
              ),
            ),
          SliverSafeArea(
            top: false,
            sliver: SliverToBoxAdapter(
              child: SizedBox(height: tokens.spacing.section),
            ),
          ),
        ],
      ),
    );
  }

  /// 加载骨架：「继续观看」横卡一行 + 海报一行，与正文同几何，数据回来时版面不跳。
  Widget _buildSkeleton(FushiDesignTokens tokens, double top) {
    Widget titleBar() => Align(
      alignment: AlignmentDirectional.centerStart,
      child: FushiSkeleton(
        width: 120,
        height: 18,
        borderRadius: FushiM3eShape.smallRadius,
      ),
    );
    return FushiSkeletonShimmer(
      key: ValueKey<String>('media-server-home-skeleton-$_generation'),
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          top + tokens.spacing.card,
          tokens.spacing.page,
          tokens.spacing.section,
        ),
        children: <Widget>[
          titleBar(),
          SizedBox(height: tokens.spacing.gap),
          _skeletonRow(
            tokens,
            width: mediaServerContinueCardWidth(context),
            height: mediaServerContinueCardWidth(context) * 9 / 16,
            child: const FushiSkeleton(),
          ),
          SizedBox(height: tokens.spacing.section * 2),
          titleBar(),
          SizedBox(height: tokens.spacing.gap),
          _skeletonRow(
            tokens,
            width: kMediaServerRowCardWidth,
            height: mediaServerRowCardHeight(context),
            child: const MediaServerPosterSkeleton(),
          ),
        ],
      ),
    );
  }

  Widget _skeletonRow(
    FushiDesignTokens tokens, {
    required double width,
    required double height,
    required Widget child,
  }) => SizedBox(
    height: height,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: 10,
      separatorBuilder: (_, __) => SizedBox(width: tokens.spacing.card),
      itemBuilder: (_, __) => SizedBox(width: width, child: child),
    ),
  );

  /// 「继续观看」行：16:9 横卡（视频是横屏的，且要看得出停在哪一集、还剩多少），
  /// 不与下面几行共用 2:3 海报竖卡。
  Widget _continueRow(String prefix) {
    final String storageKey = '$prefix-home-continue';
    final List<MediaServerItem> items = _continueWatching;
    return MediaServerRow(
      key: const ValueKey<String>('media-server-home-continue'),
      title: t.video_continue_watching,
      storageKey: storageKey,
      itemCount: items.length,
      itemWidth: mediaServerContinueCardWidth(context),
      rowHeight: mediaServerContinueCardHeight(context),
      itemBuilder: (BuildContext context, int index) {
        final MediaServerItem item = items[index];
        // 菜单要锚在这张卡上：行的 itemBuilder 拿到的是列表 sliver 的 context
        // （render object 是 sliver，不是卡），所以在卡外包一层 Builder 取卡自己的。
        return Builder(
          builder: (BuildContext context) => MediaServerContinueCard(
            key: ValueKey<String>('$storageKey-card-${item.id}'),
            browser: _browser,
            item: item,
            focusId: FushiFocusId('$storageKey-card-${item.id}'),
            onTap: () => resumeMediaServerItem(
              context,
              widget.session,
              item,
              siblings: items,
            ),
            // 长按 / 右键：菜单给「继续播放 / 打开详情」（a-XEzglLaq：想从这里
            // 去看同一部的其它集）。点按仍直接续播。
            onLongPress: () => unawaited(
              showMediaServerContinueMenu(
                context,
                widget.session,
                item,
                siblings: items,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _itemRow({
    required Key key,
    required String title,
    required String storageKey,
    required List<MediaServerItem> items,
    required double cardHeight,
    VoidCallback? onViewAll,
    FushiFocusId? viewAllFocusId,
  }) {
    return MediaServerRow(
      key: key,
      title: title,
      storageKey: storageKey,
      itemCount: items.length,
      itemWidth: kMediaServerRowCardWidth,
      rowHeight: cardHeight,
      onViewAll: onViewAll,
      viewAllFocusId: viewAllFocusId,
      itemBuilder: (BuildContext context, int index) {
        final MediaServerItem item = items[index];
        return MediaServerItemCard(
          key: ValueKey<String>('$storageKey-card-${item.id}'),
          browser: _browser,
          item: item,
          focusId: FushiFocusId('$storageKey-card-${item.id}'),
          onTap: () => openMediaServerItem(
            context,
            widget.session,
            item,
            siblings: items,
          ),
          onLongPress: () =>
              openMediaServerItemDetail(context, widget.session, item),
        );
      },
    );
  }
}
