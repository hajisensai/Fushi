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
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout, shellContentLayoutOf, shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show FushiCoverBlockSize;
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart'
    show SliverFushiCoverBlocks;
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
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';

/// 一台服务器的首页（2026-10 重做）：页头（连接状态点 + 服务器名 + 切换服务器
/// 菜单）→「继续观看」横滚行（16:9 卡 + 进度，Resume ∪ NextUp 去重）→「媒体库」
/// 背景图卡网格 → 每个库一行「该库最新」+ 行尾「查看全部」进库网格。整页在一个
/// 进场窗口里错峰淡入，重试 / 刷新时重开窗口。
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

  Future<void> _load() async {
    final int generation = ++_generation;
    setState(() {
      _libraries = null;
      _librariesError = null;
      _continueWatching = const <MediaServerItem>[];
      _libraryRows.clear();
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
      setState(() => _libraryRows[library.id] = latest);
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
      setState(() => _libraryRows[library.id] = page.items);
    } catch (e) {
      debugPrint('[media-server] library row ${library.name} failed: $e');
    }
  }

  void _openLibrary(MediaServerLibrary library) {
    openMediaServerGrid(
      context,
      widget.session,
      parentId: library.id,
      title: library.name,
      library: library,
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiMotionScheme motion = context.fushiMotion;
    final List<Widget> actions = _headerActions();
    final bool canSwitch =
        widget.onSwitchServer != null && widget.servers.length > 1;
    // 页面外壳自带 Scaffold（Material 祖先）。重设计外壳下是页头大字（服务器名
    // 大字 + 连体动作组，切换服务器菜单并进动作组；连接状态点改在正文顶上的
    // 状态行）；墨水屏照旧 M3E 悬浮页头（随滚动收起）。
    return MediaServerPageShell(
      title: _browser.displayName,
      actions: <Widget>[
        if (canSwitch) _switchServerMenu(const FushiIcon(FushiIcons.swap)),
        ...actions,
      ],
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
      // 骨架 / 错误 / 正文之间交叉淡入（effects 弹簧，不过冲）。页头叠在正文
      // 上：滚动视图把让位加成顶部内边距，错误态整体让开。
      body: (BuildContext context, double top) => AnimatedSwitcher(
        duration: motion.effectsDefault.duration,
        switchInCurve: motion.effectsDefault.curve,
        switchOutCurve: motion.effectsDefault.curve,
        child: _buildBody(top),
      ),
    );
  }

  /// 页头动作：搜索 / 搜索所有服务器（多台时）/ 刷新。两套页头同一组按钮。
  List<Widget> _headerActions() {
    return <Widget>[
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
      if (widget.servers.length > 1)
        FushiIconButton(
          key: const ValueKey<String>('media-server-home-search-all'),
          icon: FushiIcons.travelExplore,
          tooltip: t.media_server_search_all,
          focusId: FushiFocusId('${widget.session.serverId}-home-search-all'),
          onTap: () =>
              openMediaServerAggregateSearch(context, <MediaServerSession>[
                for (final MediaServerBrowser browser in widget.servers)
                  MediaServerSession(
                    browser: browser,
                    play: widget.session.play,
                    library: widget.session.library,
                  ),
              ]),
        ),
      FushiIconButton(
        key: const ValueKey<String>('media-server-home-refresh'),
        icon: FushiIcons.refresh,
        tooltip: t.refresh,
        focusId: FushiFocusId('${widget.session.serverId}-home-refresh'),
        onTap: () => unawaited(_load()),
      ),
    ];
  }

  /// 「切换服务器」菜单（多台服务器时）：原版式挂在页头服务器名旁，页头大字下
  /// 并进动作组。[icon] 是菜单钮的图标。
  Widget _switchServerMenu(Widget icon) {
    final ValueChanged<MediaServerBrowser> onSwitch = widget.onSwitchServer!;
    return FushiPopupMenuButton<String>(
      key: const ValueKey<String>('media-server-home-switch'),
      tooltip: t.media_server_servers_title,
      icon: icon,
      initialValue: _browser.serverId,
      onSelected: (String id) {
        if (id == _browser.serverId) return;
        for (final MediaServerBrowser browser in widget.servers) {
          if (browser.serverId == id) onSwitch(browser);
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        for (final MediaServerBrowser browser in widget.servers)
          CheckedPopupMenuItem<String>(
            value: browser.serverId,
            checked: browser.serverId == _browser.serverId,
            child: Text(
              browser.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }

  /// 重设计外壳下正文顶上的状态行：连接状态点 + 服务器类型 · 地址（原版式里
  /// 状态点在页头服务器名前；页头大字只放纯文字页名）。
  Widget _statusLine(FushiDesignTokens tokens) {
    final MediaServerFamily family = mediaServerFamilyOf(_browser.serverId);
    return Padding(
      key: const ValueKey<String>('media-server-home-status'),
      padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
      child: Row(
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
      ),
    );
  }

  /// 页头标题：状态点 + 服务器名 + 多台服务器时的「切换服务器」菜单钮。
  /// Material（M3E）下整组装进一枚标题胶囊（与其它页头的标题胶囊同形同字阶）；
  /// Apple 是大标题粗体收字距。
  Widget _buildTitle(BuildContext context, FushiDesignTokens tokens) {
    final ValueChanged<MediaServerBrowser>? onSwitch = widget.onSwitchServer;
    final bool canSwitch = onSwitch != null && widget.servers.length > 1;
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
        if (canSwitch)
          _switchServerMenu(
            FushiIcon(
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
            padding: EdgeInsetsDirectional.fromSTEB(
              20,
              4,
              canSwitch ? 4 : 20,
              4,
            ),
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
    final bool blocks = mediaServerBlocksActive(context);
    if (libraries == null) {
      return blocks
          ? _buildBlockSkeleton(tokens, top)
          : _buildSkeleton(tokens, top);
    }
    if (blocks) return _buildBlockContent(libraries, tokens, top);
    final String prefix = widget.session.serverId;
    final double cardHeight = mediaServerRowCardHeight(context);
    return FushiEntranceScope(
      key: ValueKey<String>('media-server-home-content-$_generation'),
      replayKey: _generation,
      child: CustomScrollView(
        key: PageStorageKey<String>('$prefix-home'),
        slivers: <Widget>[
          // 让开叠在上面的页头（内容滚到胶囊底下）。
          SliverToBoxAdapter(child: SizedBox(height: top)),
          // 页头大字（封面网格布局）：连接状态点不在页头里，挂在正文顶上。
          if (shellRedesignActive(context))
            SliverToBoxAdapter(child: _statusLine(tokens)),
          if (_continueWatching.isNotEmpty)
            SliverToBoxAdapter(child: _continueRow(prefix)),
          SliverToBoxAdapter(
            key: const ValueKey<String>('media-server-home-libraries'),
            child: FushiStaggeredEntrance(
              index: 0,
              child: FushiSectionTitle(
                t.media_server_libraries_title,
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.page,
                  tokens.spacing.card,
                  tokens.spacing.page,
                  tokens.spacing.gap,
                ),
              ),
            ),
          ),
          if (libraries.isEmpty)
            SliverToBoxAdapter(
              child: FushiPlaceholderMessage(
                icon: FushiIcons.collection,
                message: t.media_server_items_empty,
              ),
            )
          else
            _librarySliverGrid(libraries, prefix, tokens),
          for (final MediaServerLibrary library in libraries)
            if ((_libraryRows[library.id] ?? const <MediaServerItem>[])
                .isNotEmpty)
              SliverToBoxAdapter(
                child: _itemRow(
                  key: ValueKey<String>('media-server-home-row-${library.id}'),
                  title: library.name,
                  storageKey: '$prefix-home-row-${library.id}',
                  items: _libraryRows[library.id]!,
                  cardHeight: cardHeight,
                  onViewAll: () => _openLibrary(library),
                  viewAllFocusId: FushiFocusId('$prefix-row-all-${library.id}'),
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

  /// 重设计外壳、库页布局为拼贴 / 规整色块时的正文：状态行 →「继续观看」色块
  /// （只排一行：拼贴是首块加大 + 旁边半高卡，不占满半屏）→「媒体库」规整色块
  /// → 每个库一段「该库最新」色块（同样只排一行，行尾「查看全部」进库网格）。
  /// 分区之间只隔卡片级间距；左右页边与库页色块墙一致。
  Widget _buildBlockContent(
    List<MediaServerLibrary> libraries,
    FushiDesignTokens tokens,
    double top,
  ) {
    final String prefix = widget.session.serverId;
    final ShellContentLayout layout = shellContentLayoutOf(context);
    final EdgeInsets inset = EdgeInsets.symmetric(
      horizontal: tokens.spacing.page,
    );
    final String continueKey = '$prefix-home-continue';
    final List<MediaServerItem> continueItems = _continueWatching;
    return FushiEntranceScope(
      key: ValueKey<String>('media-server-home-content-$_generation'),
      replayKey: _generation,
      child: CustomScrollView(
        key: PageStorageKey<String>('$prefix-home'),
        slivers: <Widget>[
          SliverToBoxAdapter(child: SizedBox(height: top)),
          SliverToBoxAdapter(child: _statusLine(tokens)),
          if (continueItems.isNotEmpty) ...<Widget>[
            SliverToBoxAdapter(
              key: const ValueKey<String>('media-server-home-continue'),
              child: MediaServerBlockSectionTitle(t.video_continue_watching),
            ),
            SliverPadding(
              padding: inset,
              sliver: SliverFushiCoverBlocks(
                layout: layout,
                itemCount: continueItems.length,
                maxRows: 1,
                itemBuilder:
                    (
                      BuildContext context,
                      int index,
                      FushiCoverBlockSize size,
                    ) {
                      final MediaServerItem item = continueItems[index];
                      // 菜单要锚在这块色块上：包一层 Builder 取色块自己的 context。
                      return Builder(
                        key: ValueKey<String>('$continueKey-card-${item.id}'),
                        builder: (BuildContext context) => MediaServerItemBlock(
                          browser: _browser,
                          item: item,
                          size: size,
                          resume: true,
                          focusId: FushiFocusId('$continueKey-card-${item.id}'),
                          onTap: () => resumeMediaServerItem(
                            context,
                            widget.session,
                            item,
                            siblings: continueItems,
                          ),
                          onLongPress: () => unawaited(
                            showMediaServerContinueMenu(
                              context,
                              widget.session,
                              item,
                              siblings: continueItems,
                            ),
                          ),
                        ),
                      );
                    },
              ),
            ),
          ],
          SliverToBoxAdapter(
            key: const ValueKey<String>('media-server-home-libraries'),
            child: MediaServerBlockSectionTitle(t.media_server_libraries_title),
          ),
          if (libraries.isEmpty)
            SliverToBoxAdapter(
              child: FushiPlaceholderMessage(
                icon: FushiIcons.collection,
                message: t.media_server_items_empty,
              ),
            )
          else
            SliverPadding(
              padding: inset,
              // 媒体库是入口而不是作品：等尺寸规整色块，不做拼贴首块。
              sliver: SliverFushiCoverBlocks(
                itemCount: libraries.length,
                itemBuilder:
                    (
                      BuildContext context,
                      int index,
                      FushiCoverBlockSize size,
                    ) {
                      final MediaServerLibrary library = libraries[index];
                      return MediaServerLibraryBlock(
                        key: ValueKey<String>(
                          'media-server-library-${library.id}',
                        ),
                        browser: _browser,
                        library: library,
                        size: size,
                        fallbackItems:
                            _libraryRows[library.id] ??
                            const <MediaServerItem>[],
                        focusId: FushiFocusId('$prefix-library-${library.id}'),
                        onTap: () => _openLibrary(library),
                      );
                    },
              ),
            ),
          for (final MediaServerLibrary library in libraries)
            if ((_libraryRows[library.id] ?? const <MediaServerItem>[])
                .isNotEmpty) ...<Widget>[
              SliverToBoxAdapter(
                key: ValueKey<String>('media-server-home-row-${library.id}'),
                child: MediaServerBlockSectionTitle(
                  library.name,
                  onViewAll: () => _openLibrary(library),
                  viewAllFocusId: FushiFocusId('$prefix-row-all-${library.id}'),
                ),
              ),
              SliverPadding(
                padding: inset,
                sliver: _latestBlocks(
                  layout: layout,
                  storageKey: '$prefix-home-row-${library.id}',
                  items: _libraryRows[library.id]!,
                ),
              ),
            ],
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

  /// 一个库的「最新」色块：只排一行（拼贴首块 + 半高卡 / 一行规整块），其余进
  /// 「查看全部」。点按与原海报卡同义（电影 / 剧进详情，集直接播），长按进详情。
  Widget _latestBlocks({
    required ShellContentLayout layout,
    required String storageKey,
    required List<MediaServerItem> items,
  }) {
    return SliverFushiCoverBlocks(
      layout: layout,
      itemCount: items.length,
      maxRows: 1,
      itemBuilder: (BuildContext context, int index, FushiCoverBlockSize size) {
        final MediaServerItem item = items[index];
        return MediaServerItemBlock(
          key: ValueKey<String>('$storageKey-card-${item.id}'),
          browser: _browser,
          item: item,
          size: size,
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

  /// 色块版式的加载骨架：状态行 + 「标题条 + 一行色块」两段，与正文同几何。
  Widget _buildBlockSkeleton(FushiDesignTokens tokens, double top) {
    Widget titleBar() => Padding(
      padding: EdgeInsets.only(
        top: tokens.spacing.card,
        bottom: tokens.spacing.gap,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: FushiSkeleton(
          width: 140,
          height: 22,
          borderRadius: FushiM3eShape.smallRadius,
        ),
      ),
    );
    return Column(
      key: ValueKey<String>('media-server-home-skeleton-$_generation'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(height: top),
        _statusLine(tokens),
        Expanded(
          child: FushiSkeletonShimmer(
            child: ListView(
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                tokens.spacing.page,
                0,
                tokens.spacing.page,
                tokens.spacing.section,
              ),
              children: <Widget>[
                titleBar(),
                const MediaServerBlockSkeleton(),
                titleBar(),
                const MediaServerBlockSkeleton(),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 加载骨架：「媒体库」标题条 + 一排库卡块 + 一条海报横滚行，与正文同几何
  /// （库卡 16:9 外卡、海报 2:3 + 两行文字），数据回来时版面不跳。
  Widget _buildSkeleton(FushiDesignTokens tokens, double top) {
    final double cardHeight = mediaServerRowCardHeight(context);
    final bool narrow = MediaQuery.sizeOf(context).width < 600;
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
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) {
              final double cell = narrow
                  ? kMediaServerLibraryCardWidth
                  : kMediaServerLibraryCardWidth + 80;
              final int columns =
                  ((box.maxWidth + tokens.spacing.card) /
                          (cell + tokens.spacing.card))
                      .ceil()
                      .clamp(1, 6)
                      .toInt();
              return Row(
                children: <Widget>[
                  for (int i = 0; i < columns; i++) ...<Widget>[
                    if (i > 0) SizedBox(width: tokens.spacing.card),
                    const Expanded(child: MediaServerLibraryCardSkeleton()),
                  ],
                ],
              );
            },
          ),
          SizedBox(height: tokens.spacing.section),
          titleBar(),
          SizedBox(height: tokens.spacing.gap),
          SizedBox(
            height: cardHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: 8,
              separatorBuilder: (_, __) => SizedBox(width: tokens.spacing.card),
              itemBuilder: (BuildContext context, int index) => const SizedBox(
                width: kMediaServerRowCardWidth,
                child: MediaServerPosterSkeleton(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 「媒体库」背景图卡网格：列宽上限随窗口（手机两列、桌面 ~300），16:9。
  Widget _librarySliverGrid(
    List<MediaServerLibrary> libraries,
    String prefix,
    FushiDesignTokens tokens,
  ) {
    final bool narrow = MediaQuery.sizeOf(context).width < 600;
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: narrow
              ? kMediaServerLibraryCardWidth
              : kMediaServerLibraryCardWidth + 80,
          childAspectRatio: 16 / 9,
          mainAxisSpacing: tokens.spacing.card,
          crossAxisSpacing: tokens.spacing.card,
        ),
        delegate: SliverChildBuilderDelegate(
          fushiStaggeredItemBuilder((BuildContext context, int index) {
            final MediaServerLibrary library = libraries[index];
            return MediaServerLibraryCard(
              key: ValueKey<String>('media-server-library-${library.id}'),
              browser: _browser,
              library: library,
              // 库自身封面缺失 / 404 时的拼贴素材：就是下面「每库一行」那 20 条最新。
              fallbackItems:
                  _libraryRows[library.id] ?? const <MediaServerItem>[],
              focusId: FushiFocusId('$prefix-library-${library.id}'),
              onTap: () => _openLibrary(library),
            );
          }),
          childCount: libraries.length,
        ),
      ),
    );
  }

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
      itemWidth: kMediaServerContinueCardWidth,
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
