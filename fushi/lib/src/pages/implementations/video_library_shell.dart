import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/library_landing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/drag_drop/drop_surface_scope.dart';
import 'package:fushi_core/fushi_core.dart'
    show MediaKind, StoredPath, rootRegistry;
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/youtube_metadata_backfill.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/pages/implementations/youtube_subscriptions_page.dart';
import 'package:fushi/src/pages/implementations/video_library_drop_port.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/media/media_cover_source.dart';
import 'package:fushi/src/media/video/iptv_playlist_import_dialog.dart';
import 'package:fushi/src/pages/implementations/iptv_library_page.dart';
import 'package:fushi/src/pages/implementations/library_online_sources_view.dart';
import 'package:fushi/src/pages/implementations/media_library_shell.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_browse_page.dart';
import 'package:fushi/src/pages/implementations/video_import_page.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart';
import 'package:fushi/src/pages/implementations/video_discovery_page.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/pages/shared/fushi_header_search_keys.dart';
import 'package:fushi/src/utils/components/fushi_header_search.dart'
    show fushiVisibleHeaderSearch;
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/pages/implementations/library_layout/library_chrome_spec.dart';
import 'package:fushi/src/pages/implementations/library_layout/library_layout.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi/src/utils/components/section_swipe_navigator.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';

/// 视频专用分区壳。
///
/// 首页、系列和全部视频共用一个 [HomeVideoPage] State；IPTV、媒体服务器、发现、在线来源、
/// 扩展、导入和设置各自惰性构建并保活，避免视频页挂载时就触发在线请求，也保证切换
/// 分区后搜索词和滚动位置不丢失。
///
/// 发现 / 订阅 / 来源 / 扩展与顶层「浏览」模块是同一组组件（2026-10-01 用户拍板加回库页
/// 子标签），各自过 iOS 合规门 / 视频源宿主门。
///
/// 顶部是 M3 Expressive 浮动工具栏（2026-10-05「视频库页面也用浮动工具栏统一」，
/// [FushiFloatingChromeBar]）：左边分区页签胶囊，右边是当前分区页头动作的悬浮
/// 按钮组。各分区页面照旧用 [FushiPageHeader] 声明自己的动作，壳在这里挂一个
/// 自己的 [FushiShellActionsSlot]，页头把动作登记进来、由浮动动作组画出（于是
/// 首页外壳大标题条右侧不再收视频库的动作）。往下滚收起、往上滚 / 回顶 / 切分区 /
/// 焦点走进工具栏时弹回（[FushiFloatingChromeController]）。
///
/// 不放 FAB：视频库没有「一屏只此一个」的主创建动作——导入是独立分区（还有拖放），
/// 「继续观看」是首页 hero 内容本身而不是动作；而手机底部已有应用导航栏与多选
/// 批量栏，再叠一枚 FAB 只会互相遮挡。M3E 规范里 FAB 只给屏幕唯一的主动作。
class VideoLibraryShell extends StatefulWidget {
  const VideoLibraryShell({
    required this.repository,
    required this.libraryRefreshSignal,
    required this.scrapeTaskController,
    required this.onScrapeAll,
    required this.onClearAllScrapeRecords,
    required this.onScrapeSource,
    required this.onVideoScanCompleted,
    required this.onOpenScrapeTasks,
    required this.onLibraryChanged,
    this.loadPendingScrapeWorks,
    this.refreshPendingScrapeWorks,
    this.pendingScrapeChangedSignal,
    this.localLibraryPageBuilder,
    this.mediaServerServersLoader,
    this.mediaServerPageBuilder,
    this.discoveryController,
    this.discoveryActions = const VideoDiscoveryActions(),
    this.systemBackActive = true,
    super.key,
  });

  final VideoBookRepository repository;
  final Listenable libraryRefreshSignal;
  final VideoSourceScrapeTaskController scrapeTaskController;
  final Future<void> Function() onScrapeAll;
  final Future<void> Function() onClearAllScrapeRecords;
  final Future<void> Function(SourceLibraryRow source) onScrapeSource;
  final Future<void> Function(
    SourceLibraryRow source,
    SourceScanSummary summary,
  )
  onVideoScanCompleted;
  final VoidCallback onOpenScrapeTasks;
  final VoidCallback onLibraryChanged;

  /// 跑一轮库内自动补刮并回传当前待确认作品清单（见 [HomeVideoPage]）。
  /// null = 不接线（宿主测试），视频页的待确认提醒条静默不显示。
  final Future<List<VideoPendingScrapeWork>> Function()? loadPendingScrapeWorks;

  /// 刮削结果变化后只读重算待确认清单（见 [HomeVideoPage]，BUG-3072）。
  final Future<List<VideoPendingScrapeWork>> Function()?
  refreshPendingScrapeWorks;

  /// 待确认清单在刮削之外变了（忽略 / 撤销忽略，见 [HomeVideoPage]）。
  final Listenable? pendingScrapeChangedSignal;

  /// 允许宿主测试替换本地库叶子；生产环境保持 null，使用 [HomeVideoPage]。
  final Widget Function(
    BuildContext context,
    Widget navigation,
    VideoLibrarySection section,
  )?
  localLibraryPageBuilder;

  /// 「媒体服务器」分区的已登录服务器清单（生产由 HomePage 从 SyncRepository
  /// 装配）。null = 未接线（宿主测试），分区呈现空态。
  final Future<List<MediaServerEntry>> Function()? mediaServerServersLoader;

  /// 仅供宿主定制或 widget 测试注入媒体服务器页，不改变惰性构建/保活语义。
  final Widget Function(BuildContext context, Widget navigation)?
  mediaServerPageBuilder;

  /// 「发现」分区的搜索端口；与浏览页签共用 HomePage 的同一个生产实例。
  /// null = 未接线（宿主测试），发现页回落到空控制器。
  final VideoDiscoveryController? discoveryController;

  /// 「发现」分区的详情 / 下载 / 订阅回调；与浏览页签共用同一份。
  final VideoDiscoveryActions discoveryActions;

  /// 视频 tab 此刻是否是 HomePage 看得见的那个 tab。媒体服务器分区的嵌套栈靠
  /// [NavigatorPopHandler] 接系统返回，而它登记在 HomePage 根路由上、不随
  /// IndexedStack/Offstage 失效；宿主必须把可见性传进来，否则用户切去词典/设置 tab
  /// 按 Android 返回会静默 pop 一层看不见的分区栈（见 [MediaServerBrowsePage.systemBackActive]）。
  final bool systemBackActive;

  @override
  State<VideoLibraryShell> createState() => _VideoLibraryShellState();
}

class _VideoLibraryShellState extends State<VideoLibraryShell> {
  static const List<VideoLibrarySection> _restorable = <VideoLibrarySection>[
    VideoLibrarySection.home,
    VideoLibrarySection.series,
    VideoLibrarySection.iptv,
    VideoLibrarySection.allVideos,
    VideoLibrarySection.mediaServers,
  ];
  @override
  void initState() {
    super.initState();
    _section = _librarySection = LibrarySectionHistory.restore(
      LibraryLanding.video,
      _restorable,
      VideoLibrarySection.home,
    );
    _mediaServersVisited = _section == VideoLibrarySection.mediaServers;
    _iptvVisited = _section == VideoLibrarySection.iptv;
    if (_showsLocalLibrary) _localSection = _section;
  }

  VideoLibrarySection _section = VideoLibrarySection.home;
  VideoLibrarySection _localSection = VideoLibrarySection.home;

  /// 「媒体库」组上次停留的分区（首页 / 系列 / IPTV / 全部视频 / 媒体服务器），点组
  /// 页签回到这里。
  VideoLibrarySection _librarySection = VideoLibrarySection.home;

  /// 「在线」组上次停留的分区（发现 / 订阅 / 来源 / 扩展），点组页签回到这里；null =
  /// 还没进过，取组内第一个。网页视频站点 2026-10-19 搬去「网页」模块
  /// （`WebHubPage`）。
  VideoLibrarySection? _onlineSection;

  /// 进导入页之前停留的分区：再点一次导入钮回到这里。
  VideoLibrarySection _beforeImport = VideoLibrarySection.home;
  bool _mediaServersVisited = false;
  bool _iptvVisited = false;
  bool _sourcesVisited = false;

  /// 发现 / 订阅 / 在线来源 / 扩展四个分区的已访问集合（惰性构建 + 保活）。
  final Set<VideoLibrarySection> _onlineVisited = <VideoLibrarySection>{};

  /// 每个保活页面**各自一份**浮动工具栏状态（显隐、页头大字的折叠进度、内容
  /// 是否滚到工具区底下），按页面存（BUG-4897，与 `MediaLibraryShell` 同一做法）。
  ///
  /// 页面是保活的，各自的滚动位置切走再切回原样还在；工具栏状态若全壳共用一份，
  /// 切分区时只能「重置成顶部」——切回一个滚到中段的页面，第一帧是展开的大号
  /// 页头压在按旧滚动位置画的内容上，等内容发来版面通知才缩回。现在作用域里挂的
  /// 是当前页面自己的 controller，切换即换成该页面停下时的那份状态。
  ///
  /// 首页 / 系列 / 全部视频共用同一个 [HomeVideoPage]（同一个滚动视图），所以
  /// 共用一份（[_VideoShellPage.local]）。页面集合是有限枚举，controller 只在壳
  /// 卸载时统一释放。
  final Map<_VideoShellPage, FushiFloatingChromeController> _chromes =
      <_VideoShellPage, FushiFloatingChromeController>{};

  FushiFloatingChromeController _chromeFor(_VideoShellPage page) =>
      _chromes.putIfAbsent(page, FushiFloatingChromeController.new);

  /// 把 [child] 里的滚动 / 版面通知喂给 [page] 自己的 controller（隐藏的保活页面
  /// 只改自己那一份，不碰当前页面的工具栏）。
  Widget _chromeFeed(_VideoShellPage page, Widget child) {
    final FushiFloatingChromeController chrome = _chromeFor(page);
    return NotificationListener<ScrollNotification>(
      onNotification: chrome.handleScrollNotification,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: chrome.handleScrollMetricsNotification,
        child: child,
      ),
    );
  }

  /// 分区页头登记动作的槽：由浮动动作组画出（见类注释）。
  final FushiShellActionsSlot _actionsSlot = FushiShellActionsSlot();

  /// 「导入」视图整页落点 → 库页（[HomeVideoPage]）拖放分发的端口（BUG-4857）。
  final VideoLibraryDropPort _importDropPort = VideoLibraryDropPort();

  @override
  void dispose() {
    for (final FushiFloatingChromeController chrome in _chromes.values) {
      chrome.dispose();
    }
    _actionsSlot.dispose();
    super.dispose();
  }

  void _select(VideoLibrarySection value) {
    if (value == _section) return;
    final bool wasLocalLibrary = _showsLocalLibrary;
    final _VideoShellPage target = _VideoShellPage.of(value);
    if (target == _VideoShellPage.of(_section)) {
      // 同一个页面里换分区（首页 / 系列 / 全部视频共用 [HomeVideoPage]）：内容
      // 整个换掉、从顶部重排，工具栏跟着回到顶部状态。
      _chromeFor(target).resetToTop();
    } else {
      // 换到另一个保活页面：沿用它自己的折叠进度 / 遮罩状态（与它保留的滚动
      // 位置一致），只把工具栏亮出来——用户刚在工具栏上点了切换。
      _chromeFor(target).show();
    }
    setState(() {
      if (value == VideoLibrarySection.sources) _beforeImport = _section;
      switch (_groupOf(value)) {
        case LibrarySectionGroup.library:
          _librarySection = value;
        case LibrarySectionGroup.online:
          _onlineSection = value;
        case null:
          break;
      }
      _section = value;
      if (value == VideoLibrarySection.home ||
          value == VideoLibrarySection.series ||
          value == VideoLibrarySection.allVideos) {
        _localSection = value;
      }
      if (value == VideoLibrarySection.mediaServers) {
        _mediaServersVisited = true;
      }
      if (value == VideoLibrarySection.iptv) _iptvVisited = true;
      if (value == VideoLibrarySection.sources) _sourcesVisited = true;
      if (value == VideoLibrarySection.subscriptions ||
          value == VideoLibrarySection.discover ||
          value == VideoLibrarySection.onlineSources ||
          value == VideoLibrarySection.extensions) {
        _onlineVisited.add(value);
      }
    });
    if (!wasLocalLibrary && _showsLocalLibrary) {
      YoutubeMetadataBackfill.of(widget.repository.database).trigger();
    }
  }

  /// 顶栏某组页签此刻代表的分区：组内上次停留的那个（还没进过或已下线时取组内
  /// 第一个）。
  VideoLibrarySection _activeSectionOf(
    LibrarySectionGroup group,
    List<LibrarySectionTab<VideoLibrarySection>> members,
  ) {
    final VideoLibrarySection? last = switch (group) {
      LibrarySectionGroup.library => _librarySection,
      LibrarySectionGroup.online => _onlineSection,
    };
    return members.any(
          (LibrarySectionTab<VideoLibrarySection> tab) => tab.value == last,
        )
        ? last!
        : members.first.value;
  }

  String _groupLabel(
    LibrarySectionGroup group,
    List<LibrarySectionTab<VideoLibrarySection>> members,
  ) => switch (group) {
    LibrarySectionGroup.library => t.library_view_media,
    LibrarySectionGroup.online =>
      members.length == 1 ? members.single.label : t.library_view_online,
  };

  /// 导入钮：不在导入页时进去，在导入页时回到进来前的分区。
  void _toggleImport() => _select(
    _section == VideoLibrarySection.sources
        ? _beforeImport
        : VideoLibrarySection.sources,
  );

  bool get _showsLocalLibrary => switch (_section) {
    VideoLibrarySection.home ||
    VideoLibrarySection.series ||
    VideoLibrarySection.allVideos => true,
    VideoLibrarySection.iptv ||
    VideoLibrarySection.mediaServers ||
    VideoLibrarySection.subscriptions ||
    VideoLibrarySection.discover ||
    VideoLibrarySection.onlineSources ||
    VideoLibrarySection.extensions ||
    VideoLibrarySection.sources => false,
  };

  /// 分区页面页头的标题位：页签已在壳顶部的浮动工具栏里（整个壳只有这一份，
  /// 切分区时指示条在同一个 [TabController] 上从旧分区滑到新分区），页面页头只
  /// 留一个空标题位来登记自己的动作。
  Widget _navigationFor(bool active, Widget navigation) =>
      const SizedBox.shrink();

  /// 给一个保活子视图套上拖放作用域。
  ///
  /// [Offstage] 只关掉 Flutter 自己的 hitTest；desktop_drop 是进程级全局广播，
  /// 只按各 drop target 的 `RenderBox.paintBounds` 过滤，而隐藏的子视图仍以完整
  /// 约束布局（全屏大小），于是**每个访问过的子视图都会收到同一次 OS drop**。
  /// 外层 home-shell 的作用域只回答「视频 tab 可见吗」，答案在用户停在发现/来源/
  /// 设置分区时同样是 true —— 于是拖一个文件夹进窗口会被隐藏的 [HomeVideoPage]
  /// 接走、直接往 media_sources 插一条常驻扫描根并跑全量扫描。
  ///
  /// [visible] 是回调而不是 bool：拖放判定只发生在事件到达的瞬间，判据与上面
  /// `offstage:` 用的是同一个表达式，保证「看得见的那个」与「接拖放的那个」
  /// 永远是同一个。
  ///
  /// 同时给分区一份自己的主滚动控制器（[SectionPrimaryScrollScope]）：保活分区
  /// 同时挂在树上，共用外壳那一个会让多个主滚动视图附着同一控制器、Scrollbar 断言。
  Widget _dropScoped(bool Function() visible, Widget child) => DropSurfaceScope(
    isActive: visible,
    child: SectionPrimaryScrollScope(child: child),
  );

  @override
  Widget build(BuildContext context) {
    // 页签与横滑切区（[SectionSwipeNavigator]）共用同一份序：加减分区只改这里。
    final bool online = OnlineSourceKind.anime.isDomainAvailable;
    final List<LibrarySectionTab<VideoLibrarySection>> tabs =
        <LibrarySectionTab<VideoLibrarySection>>[
          LibrarySectionTab<VideoLibrarySection>(
            value: VideoLibrarySection.home,
            label: t.nav_home,
          ),
          LibrarySectionTab<VideoLibrarySection>(
            value: VideoLibrarySection.series,
            label: t.series,
          ),
          // 直播频道与剧集并列：导入的频道不在「系列」里一组组翻，进来直接选台。
          LibrarySectionTab<VideoLibrarySection>(
            value: VideoLibrarySection.iptv,
            label: t.video_iptv_title,
          ),
          LibrarySectionTab<VideoLibrarySection>(
            value: VideoLibrarySection.allVideos,
            label: t.video_library_all_videos,
          ),
          // 媒体服务器是用户自己的远端库，归「媒体库」组、排在本地视图之后；
          // 发现 / 订阅 / 来源 / 扩展归「在线」组；导入是工具栏右端的按钮。
          LibrarySectionTab<VideoLibrarySection>(
            value: VideoLibrarySection.mediaServers,
            label: t.video_library_media_servers,
          ),
          if (StoreRestrictedCapability.externalDiscovery.isAvailable)
            LibrarySectionTab<VideoLibrarySection>(
              value: VideoLibrarySection.discover,
              label: t.library_view_discover,
            ),
          if (StoreRestrictedCapability.onlineVideoSource.isAvailable)
            LibrarySectionTab<VideoLibrarySection>(
              value: VideoLibrarySection.subscriptions,
              label: t.video_youtube_subscriptions,
            ),
          if (online)
            LibrarySectionTab<VideoLibrarySection>(
              value: VideoLibrarySection.onlineSources,
              label: t.library_view_sources,
            ),
          if (online)
            LibrarySectionTab<VideoLibrarySection>(
              value: VideoLibrarySection.extensions,
              label: t.media_import_segment_extensions,
            ),
          LibrarySectionTab<VideoLibrarySection>(
            value: VideoLibrarySection.sources,
            label: t.library_view_import,
          ),
        ];
    // 顶栏只放两组（2026-10-30 用户拍板方案 D，见 [LibrarySectionGroup]）：
    // 媒体库 = 首页 / 系列 / IPTV / 全部视频 / 媒体服务器，在线 = 发现 / 订阅 / 来源 / 扩展，
    // 组内由二级分区切换；导入是工具栏右端的按钮。每组的代表值就是该组「当前 /
    // 上次停留」的分区，点组即回到组内上次的位置，选中判据仍是 `_section`，横滑
    // 顺序仍是上面的扁平分区表。外壳怎么画由 [LibraryLayout] 按设计系统分派。
    final LibrarySectionGroup? currentGroup = _groupOf(_section);
    final List<LibraryChromeGroup<VideoLibrarySection>> groups =
        <LibraryChromeGroup<VideoLibrarySection>>[];
    for (final LibrarySectionGroup group in LibrarySectionGroup.values) {
      final List<LibrarySectionTab<VideoLibrarySection>> members =
          <LibrarySectionTab<VideoLibrarySection>>[
            for (final LibrarySectionTab<VideoLibrarySection> tab in tabs)
              if (_groupOf(tab.value) == group) tab,
          ];
      if (members.isEmpty) continue;
      groups.add(
        LibraryChromeGroup<VideoLibrarySection>(
          group: group,
          label: _groupLabel(group, members),
          value: currentGroup == group
              ? _section
              : _activeSectionOf(group, members),
          members: members,
          subFocusIdPrefix: 'video-library-subview',
          // 反馈 ndQ5eXLcqp：自定义页签顺序落在组内的二级分区上（一级恒为两组）。
          orderKey: 'video-${group.name}',
        ),
      );
    }
    final LibraryChromeSpec<VideoLibrarySection> spec =
        LibraryChromeSpec<VideoLibrarySection>(
          title: FushiShellTitleScope.maybeTitleOf(context) ?? t.nav_video,
          groups: groups,
          selected: _section,
          currentGroup: currentGroup,
          // 停在导入页时「媒体库」高亮只是视觉锚点、不是当前视图：点它 / 方向键
          // 落到它照常切回（BUG-4706）。
          selectedIsCurrent: currentGroup != null,
          onSelect: (VideoLibrarySection value) {
            if (_restorable.contains(value)) {
              LibrarySectionHistory.remember(LibraryLanding.video, value);
            }
            _select(value);
          },
          focusIdPrefix: 'video-library-view',
          // 一级只剩一组（iOS 合规门下没有在线分区）时改放该组名的标题（媒体库）。
          soloTitle: groups.isEmpty ? '' : groups.first.label,
          import: LibraryChromeImport(
            selected: _section == VideoLibrarySection.sources,
            onTap: _toggleImport,
            focusIdPrefix: 'video-library-view',
          ),
          actionsSlot: _actionsSlot,
          chrome: _chromeFor(_VideoShellPage.of(_section)),
          // 导入不是页签，只在停在导入页时留在序里（从它滑回相邻分区）。
          swipe: LibraryChromeSwipe<VideoLibrarySection>(
            sections: <VideoLibrarySection>[
              for (final LibrarySectionTab<VideoLibrarySection> tab in tabs)
                if (tab.value != VideoLibrarySection.sources ||
                    _section == VideoLibrarySection.sources)
                  tab.value,
            ],
          ),
          // M3E：横滑区域包住二级页签行（与改造前一致）。
          swipeCoversSubNavigation: true,
          iconOf: _iconOf,
        );
    // 保留外壳给本 tab 的页面名（页头据它判断「标题已由外壳画出」），只把动作槽
    // 换成壳自己的，动作改由浮动动作组画。
    //
    // 对子树暴露与通用库页壳同一个「切到某视图」能力：「来源」空态的「浏览扩展」
    // 经它就地切到本页「扩展」，而不是再 push 一页。只声明本壳真有的在线分区。
    return MediaLibraryShellScope(
      kinds: <MediaLibraryViewKind>{
        if (online) MediaLibraryViewKind.onlineSources,
        if (online) MediaLibraryViewKind.extensions,
      },
      select: _selectViewKind,
      child: FushiShellTitleScope(
        title: FushiShellTitleScope.maybeTitleOf(context) ?? t.nav_video,
        actionsSlot: _actionsSlot,
        child: FushiHeaderSearchKeys(
          // Ctrl+F / `/` 展开当前视图的页头搜索，展开时 Esc 先清空再收起
          // （焦点在页签、动作或内容上都认）。
          resolve: () => fushiVisibleHeaderSearch(_actionsSlot),
          child: LibraryLayout<VideoLibrarySection>(
            spec: spec,
            body: _buildSections(const SizedBox.shrink()),
          ),
        ),
      ),
    );
  }

  /// 分区的侧栏图标（Apple macOS 档侧栏子项）。
  static IconData _iconOf(VideoLibrarySection section) => switch (section) {
    VideoLibrarySection.home => FushiIcons.home,
    VideoLibrarySection.series => FushiIcons.collections,
    VideoLibrarySection.iptv => FushiIcons.tv,
    VideoLibrarySection.allVideos => FushiIcons.video,
    VideoLibrarySection.mediaServers => FushiIcons.server,
    VideoLibrarySection.discover => FushiIcons.globe,
    VideoLibrarySection.subscriptions => FushiIcons.subscriptions,
    VideoLibrarySection.onlineSources => FushiIcons.cloud,
    VideoLibrarySection.extensions => FushiIcons.apps,
    VideoLibrarySection.sources => FushiIcons.libraryAdd,
  };

  /// [MediaLibraryShellScope.select] 的落地：库页视图种类 → 本壳分区。只认本壳
  /// 声明进 `kinds` 的在线分区，其它种类静默忽略（与通用壳同一契约）。
  void _selectViewKind(MediaLibraryViewKind kind) {
    switch (kind) {
      case MediaLibraryViewKind.onlineSources:
        _select(VideoLibrarySection.onlineSources);
      case MediaLibraryViewKind.extensions:
        _select(VideoLibrarySection.extensions);
      default:
        break;
    }
  }

  Widget _buildSections(Widget navigation) {
    return Stack(
      children: <Widget>[
        Offstage(
          offstage: !_showsLocalLibrary,
          child: SectionVisibilityScope(
            visible: _showsLocalLibrary,
            child: TickerMode(
              enabled: _showsLocalLibrary,
              child: _dropScoped(
                () => _showsLocalLibrary,
                _chromeFeed(
                  _VideoShellPage.local,
                  _insetPadded(
                        widget.localLibraryPageBuilder?.call(
                          context,
                          _navigationFor(_showsLocalLibrary, navigation),
                          _localSection,
                        ),
                      ) ??
                      // 主滚动视图自己把工具栏高度加成顶部内边距（内容滚到工具栏底下）。
                      HomeVideoPage(
                        repo: widget.repository,
                        navigation: _navigationFor(
                          _showsLocalLibrary,
                          navigation,
                        ),
                        section: _localSection,
                        libraryRefreshSignal: widget.libraryRefreshSignal,
                        onOpenScrapeTasks: widget.onOpenScrapeTasks,
                        scrapeTaskController: widget.scrapeTaskController,
                        loadPendingScrapeWorks: widget.loadPendingScrapeWorks,
                        refreshPendingScrapeWorks:
                            widget.refreshPendingScrapeWorks,
                        pendingScrapeChangedSignal:
                            widget.pendingScrapeChangedSignal,
                        onOpenSources: () =>
                            _select(VideoLibrarySection.sources),
                        importDropPort: _importDropPort,
                      ),
                ),
              ),
            ),
          ),
        ),
        if (_mediaServersVisited)
          Offstage(
            offstage: _section != VideoLibrarySection.mediaServers,
            child: SectionVisibilityScope(
              visible: _section == VideoLibrarySection.mediaServers,
              child: TickerMode(
                enabled: _section == VideoLibrarySection.mediaServers,
                child: _dropScoped(
                  () => _section == VideoLibrarySection.mediaServers,
                  // 媒体服务器页头自己叠进浮动工具区、正文自己让位
                  // （[MediaServerPageFrame]），不再整体下移。
                  _chromeFeed(
                    _VideoShellPage.mediaServers,
                    widget.mediaServerPageBuilder?.call(
                          context,
                          _navigationFor(
                            _section == VideoLibrarySection.mediaServers,
                            navigation,
                          ),
                        ) ??
                        MediaServerBrowsePage(
                          navigation: _navigationFor(
                            _section == VideoLibrarySection.mediaServers,
                            navigation,
                          ),
                          systemBackActive:
                              widget.systemBackActive &&
                              _section == VideoLibrarySection.mediaServers,
                          repo: widget.repository,
                          loadServers:
                              widget.mediaServerServersLoader ??
                              () async => const <MediaServerEntry>[],
                        ),
                  ),
                ),
              ),
            ),
          ),
        if (_iptvVisited)
          _keepAlive(VideoLibrarySection.iptv, navigation, _buildIptvSection),
        for (final VideoLibrarySection section in <VideoLibrarySection>[
          VideoLibrarySection.discover,
          if (StoreRestrictedCapability.onlineVideoSource.isAvailable)
            VideoLibrarySection.subscriptions,
          VideoLibrarySection.onlineSources,
          VideoLibrarySection.extensions,
        ])
          if (_onlineVisited.contains(section))
            _keepAlive(section, navigation, _buildOnlineSection),
        if (_sourcesVisited)
          Offstage(
            offstage: _section != VideoLibrarySection.sources,
            child: SectionVisibilityScope(
              visible: _section == VideoLibrarySection.sources,
              child: TickerMode(
                enabled: _section == VideoLibrarySection.sources,
                child: _dropScoped(
                  () => _section == VideoLibrarySection.sources,
                  // 导入页的滚动视图自己让出工具区高度（收起后不留空白）。
                  _chromeFeed(
                    _VideoShellPage.sources,
                    VideoImportPage(
                      navigation: _navigationFor(
                        _section == VideoLibrarySection.sources,
                        navigation,
                      ),
                      onScrapeAll: widget.onScrapeAll,
                      onClearAllScrapeRecords: widget.onClearAllScrapeRecords,
                      onScrapeSource: widget.onScrapeSource,
                      onVideoScanCompleted: widget.onVideoScanCompleted,
                      scrapeTaskController: widget.scrapeTaskController,
                      onOpenScrapeTasks: widget.onOpenScrapeTasks,
                      onLibraryChanged: widget.onLibraryChanged,
                      onDrop: _importDropPort.drop,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 测试替身页面不会自己加顶部内边距：整体让开叠放的工具栏。
  Widget? _insetPadded(Widget? page) =>
      page == null ? null : FushiFloatingChromeInsetPadding(child: page);

  /// 一个惰性保活分区：与上面各分区同一套 Offstage / ExcludeFocus / TickerMode /
  /// 拖放作用域，判据都是「[section] 是当前分区」。
  Widget _keepAlive(
    VideoLibrarySection section,
    Widget navigation,
    Widget Function(VideoLibrarySection section, Widget navigation) build,
  ) {
    final bool active = _section == section;
    return Offstage(
      offstage: !active,
      child: SectionVisibilityScope(
        visible: active,
        child: TickerMode(
          enabled: active,
          child: _dropScoped(
            () => _section == section,
            // 来源 / 扩展 / 发现的主滚动视图都自己把工具区高度加成顶部内边距
            // （发现页的搜索 / 筛选行也叠进浮动工具区，见 [VideoDiscoveryPage]），
            // 工具区收起后不留空白、内容在胶囊背后可见。
            _chromeFeed(
              _VideoShellPage.of(section),
              build(section, _navigationFor(active, navigation)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIptvSection(VideoLibrarySection section, Widget navigation) =>
      Consumer(
        builder: (BuildContext context, WidgetRef ref, Widget? _) =>
            IptvLibraryPage(
              repository: widget.repository,
              prefs: ref.watch(preferencesRepositoryProvider),
              openChannel: openLocalVideoBook,
              channelLogo: (StoredPath? coverPath) => resolveMediaCoverImage(
                kind: MediaKind.video,
                localPath: rootRegistry.tryResolveNullable(coverPath),
              ),
              onImport: () async {
                if (await runIptvPlaylistImport(context, widget.repository)) {
                  widget.onLibraryChanged();
                }
              },
              navigation: navigation,
            ),
      );

  Widget _buildOnlineSection(VideoLibrarySection section, Widget navigation) =>
      switch (section) {
        VideoLibrarySection.subscriptions => Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? _) =>
              YoutubeSubscriptionsPage(
                repository: widget.repository,
                prefs: ref.watch(preferencesRepositoryProvider),
                openVideoBook: openLocalVideoBook,
                navigation: navigation,
              ),
        ),
        VideoLibrarySection.discover => VideoDiscoveryPage(
          key: const ValueKey<String>('video-library-discovery'),
          navigation: navigation,
          controller: widget.discoveryController,
          actions: widget.discoveryActions,
        ),
        VideoLibrarySection.extensions => LibraryOnlineSourcesView(
          domain: OnlineSourceKind.anime,
          section: OnlineSourcesSection.extensions,
          navigation: navigation,
        ),
        _ => LibraryOnlineSourcesView(
          domain: OnlineSourceKind.anime,
          section: OnlineSourcesSection.sources,
          navigation: navigation,
        ),
      };
}

/// 视频分区所属的一级分组（见 [LibrarySectionGroup]）；导入不属于任何组。
LibrarySectionGroup? _groupOf(VideoLibrarySection section) => switch (section) {
  VideoLibrarySection.home ||
  VideoLibrarySection.series ||
  VideoLibrarySection.iptv ||
  VideoLibrarySection.allVideos ||
  VideoLibrarySection.mediaServers => LibrarySectionGroup.library,
  VideoLibrarySection.subscriptions ||
  VideoLibrarySection.discover ||
  VideoLibrarySection.onlineSources ||
  VideoLibrarySection.extensions => LibrarySectionGroup.online,
  VideoLibrarySection.sources => null,
};

/// 视频库壳里各自保活、各有滚动位置的页面（[_VideoLibraryShellState._chromes]
/// 按它分工具栏状态）。首页 / 系列 / 全部视频共用一个 [HomeVideoPage]。
enum _VideoShellPage {
  local,
  iptv,
  mediaServers,
  discover,
  subscriptions,
  onlineSources,
  extensions,
  sources;

  static _VideoShellPage of(VideoLibrarySection section) => switch (section) {
    VideoLibrarySection.home ||
    VideoLibrarySection.series ||
    VideoLibrarySection.allVideos => local,
    VideoLibrarySection.iptv => iptv,
    VideoLibrarySection.mediaServers => mediaServers,
    VideoLibrarySection.discover => discover,
    VideoLibrarySection.subscriptions => subscriptions,
    VideoLibrarySection.onlineSources => onlineSources,
    VideoLibrarySection.extensions => extensions,
    VideoLibrarySection.sources => sources,
  };
}
