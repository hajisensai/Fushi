part of '../../browse_page.dart';

/// 「浏览」页的 Apple（Cupertino，iOS 27 / macOS 27）外壳（2026-11-24 用户拍板：
/// 「cupertino 窄屏模式下窄屏用大标题菜单『发现 ⌄』。宽屏跟横滑货架那样吧」，
/// 设计稿 `build/browse_cupertino_design/index.html`）。业务状态、页签控制器与各页签
/// 的生产页面全在 [_BrowsePageState]（同一份），这里只换外壳画法：
///
/// - **一级（发现 / 在线源 / 下载）**：iOS 档（窄屏）大标题本身是 pull-down 菜单
///   （「发现 ⌄」，[AppleLibraryTitleMenu]，与库页同一个件）；macOS 档宽窗由侧栏把
///   「浏览」展开成三个子项（[AppleSidebarLibraryHost]，与库页方案 A 一致），大标题
///   写当前一级名；侧栏收成顶部标签栏时回到标题菜单。独立 push 进来（有返回键、
///   外壳不画大标题）时一级是导航栏里的 Apple 分段。
/// - **二级**（内容域 / 任务·订阅）：macOS 档与大标题同一行的分段，iOS 档是大标题下
///   铺满整行的 scope bar；再往下是各页签的左栏条目画成的分段（[BrowseRailScaffold]，
///   2026-12-25 重设计）。
/// - **切换动效**：iOS 档保留横滑与越界接力（[_handOffFrom]）；macOS 档不横滑，
///   一级与 scope 切换都是交叉淡入 + 4pt 上移（[FushiMotion.medium]）。
/// - 动作（AI 找资源 / ⋯ / 添加任务 / 下载设置）照旧登记进 [_actionsSlot]，由
///   导航栏右侧玻璃按钮组画出。
extension _AppleBrowseLayout on _BrowsePageState {
  IconData _appleTabIcon(BrowseTab tab) => switch (tab) {
    BrowseTab.discover => FushiIcons.travelExplore,
    BrowseTab.sources || BrowseTab.extensions => FushiIcons.globe,
    BrowseTab.downloads => FushiIcons.download,
  };

  /// 下载页签的顶栏动作（添加任务 + 下载设置）：与 M3E 顶栏同一组动作。
  void _appleClaimActions(BrowseTab current, {required bool mac}) {
    if (current != BrowseTab.downloads) {
      _actionsSlot.release(this);
      return;
    }
    _actionsSlot.claim(
      this,
      visible: true,
      actions: FushiShellHeaderActions(
        actions: <Widget>[
          FushiIconButton(
            icon: FushiIcons.add,
            tooltip: t.download_task_add,
            label: mac ? t.download_task_add : null,
            onTap: _openManualTaskDialog,
          ),
          FushiIconButton(
            key: const ValueKey<String>('browse-download-settings'),
            icon: FushiIcons.settings,
            tooltip: t.download_settings,
            onTap: _openDownloadSettings,
          ),
        ],
      ),
    );
  }

  /// 侧栏子项（macOS 档）：每个一级一行。
  List<AppleSidebarLibraryRow> _appleSidebarRows(
    List<BrowseTab> tabs,
    TabController controller, {
    required bool mac,
  }) => <AppleSidebarLibraryRow>[
    for (int i = 0; i < tabs.length; i++)
      AppleSidebarLibraryRow(
        id: 'browse-tab-${tabs[i].name}',
        label: _tabLabel(tabs[i]),
        icon: _appleTabIcon(tabs[i]),
        selected: controller.index == i,
        count: tabs[i] == BrowseTab.downloads ? _unfinished.value : 0,
        onTap: () => _selectTab(controller, i, slide: !mac),
      ),
  ];

  Widget _buildApple(List<BrowseTab> tabs, TabController controller) {
    final bool mac = fushiAppleUsesMacMetrics(context);
    final AppleSidebarLibraryHost? host = AppleSidebarLibraryScope.maybeOf(
      context,
    );
    final bool sidebarHosts = appleSidebarHostsLibrarySections(
      host: host,
      macMetrics: mac,
      groupCount: 1,
    );
    if (_appleSidebarHost != host) _appleSidebarHost?.publish(this, null);
    _appleSidebarHost = host;
    final bool showBackButton = ModalRoute.of(context)?.isFirst == false;
    return FushiFileDropTarget(
      debugLabel: 'downloads',
      onDrop: _handleDownloadsDrop,
      child: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[controller, _unfinished]),
        builder: (BuildContext context, Widget? _) {
          final BrowseTab current =
              tabs[controller.index.clamp(0, tabs.length - 1)];
          _appleClaimActions(current, mac: mac);
          host?.publish(
            this,
            SectionVisibility.of(context)
                ? _appleSidebarRows(tabs, controller, mac: mac)
                : null,
          );
          final bool titleMenu = !showBackButton && !sidebarHosts;
          Widget wrapTitle(
            BuildContext context,
            Widget title,
            TextStyle style,
          ) => AppleLibraryTitleMenu(
            title: title,
            titleStyle: style,
            focusIdPrefix: 'browse',
            entries: <AppleLibraryTitleMenuEntry>[
              for (int i = 0; i < tabs.length; i++)
                AppleLibraryTitleMenuEntry(
                  label: tabs[i] == BrowseTab.downloads && _unfinished.value > 0
                      ? '${_tabLabel(tabs[i])}  ${_unfinished.value}'
                      : _tabLabel(tabs[i]),
                  icon: _appleTabIcon(tabs[i]),
                  selected: i == controller.index,
                  onSelect: () => _selectTab(controller, i, slide: !mac),
                ),
            ],
          );
          final bool tierInBar = showBackButton && tabs.length > 1;
          final Widget chrome = FushiShellTitleScope(
            title: _tabLabel(current),
            actionsSlot: _actionsSlot,
            child: FushiFloatingChromeBar(
              slot: _actionsSlot,
              titleWrapper: titleMenu && tabs.length > 1 ? wrapTitle : null,
              leading: showBackButton
                  ? FushiRouteBackButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                    )
                  : null,
              // 独立 push 进来（外壳不画大标题）时一级是导航栏里的分段，二级落到下面。
              tabs: tierInBar
                  ? _tierTabs(controller, tabs, slide: !mac)
                  : mac
                  ? _appleScopeBar(current) ?? const SizedBox.shrink()
                  : const SizedBox.shrink(),
              secondary: tierInBar || !mac ? _appleScopeBar(current) : null,
            ),
          );
          return Scaffold(
            resizeToAvoidBottomInset: current != BrowseTab.downloads,
            body: SafeArea(
              bottom: false,
              child: FushiFloatingChromeScope(
                controller: _chrome,
                child: FushiFloatingChromeOverlay(
                  masthead: true,
                  chrome: chrome,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: mac
                        ? _AppleBrowseFadeStack<BrowseTab>(
                            values: tabs,
                            selected: current,
                            builder: _buildTabBody,
                          )
                        : TabBarView(
                            key: ValueKey<String>(
                              tabs.map((BrowseTab tab) => tab.name).join(','),
                            ),
                            controller: controller,
                            children: <Widget>[
                              for (final BrowseTab tab in tabs)
                                _BrowseTabKeepAlive(
                                  key: ValueKey<BrowseTab>(tab),
                                  active: current == tab,
                                  child: _buildTabBody(tab),
                                ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 当前一级的二级分段（内容域 / 任务·订阅）；只有一段时不画。
  Widget? _appleScopeBar(BrowseTab current) {
    final _BrowseTitleTabs? title = _titleTabs(current);
    if (title == null || title.tabs.length < 2) return null;
    return KeyedSubtree(
      key: const ValueKey<String>('browse-apple-scope-bar'),
      child: LibrarySectionTabs<Object>(
        key: title.key,
        tabs: title.tabs,
        selected: title.selected,
        onChanged: title.onSelect,
        focusIdPrefix: title.focusIdPrefix,
      ),
    );
  }
}

/// Apple 外观的同级页面切换：macOS 档没有横滑手势，用交叉淡入
/// （[_AppleBrowseFadeStack]）；iPhone / iPad 档交回可横滑的 [pagerBuilder]。
class _AppleBrowseSections<T extends Object> extends StatelessWidget {
  const _AppleBrowseSections({
    required this.values,
    required this.selected,
    required this.pageBuilder,
    required this.pagerBuilder,
  });

  final List<T> values;
  final T selected;
  final Widget Function(T value) pageBuilder;
  final WidgetBuilder pagerBuilder;

  @override
  Widget build(BuildContext context) => fushiAppleUsesMacMetrics(context)
      ? _AppleBrowseFadeStack<T>(
          values: values,
          selected: selected,
          builder: pageBuilder,
        )
      : pagerBuilder(context);
}

/// macOS 档的切换：访问过的页面保活叠放（离屏的关焦点 / ticker、各给一份主滚动
/// 控制器，同 [_BrowseTabKeepAlive]），选中页交叉淡入 + 4pt 上移
/// （[FushiMotion.medium]；减弱动效下瞬间到位）。
class _AppleBrowseFadeStack<T extends Object> extends StatefulWidget {
  const _AppleBrowseFadeStack({
    required this.values,
    required this.selected,
    required this.builder,
  });

  final List<T> values;
  final T selected;
  final Widget Function(T value) builder;

  @override
  State<_AppleBrowseFadeStack<T>> createState() =>
      _AppleBrowseFadeStackState<T>();
}

class _AppleBrowseFadeStackState<T extends Object>
    extends State<_AppleBrowseFadeStack<T>> {
  final Set<T> _visited = <T>{};

  @override
  Widget build(BuildContext context) {
    _visited
      ..removeWhere((T v) => !widget.values.contains(v))
      ..add(widget.selected);
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        for (final T value in widget.values)
          if (_visited.contains(value))
            KeyedSubtree(
              key: ValueKey<T>(value),
              child: Offstage(
                offstage: value != widget.selected,
                child: TickerMode(
                  enabled: value == widget.selected,
                  child: ExcludeFocus(
                    excluding: value != widget.selected,
                    child: SectionVisibilityScope(
                      visible: value == widget.selected,
                      child: SectionPrimaryScrollScope(
                        child: _AppleFadeIn(
                          active: value == widget.selected,
                          duration: duration,
                          child: widget.builder(value),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
      ],
    );
  }
}

/// 由不选中变为选中时播一次淡入 + 4pt 上移；子树结构恒定（不按选中态增删包装层，
/// 保活页面的状态不丢）。纯动效层，与设计系统无关。
class _AppleFadeIn extends StatefulWidget {
  const _AppleFadeIn({
    required this.active,
    required this.duration,
    required this.child,
  });

  final bool active;
  final Duration duration;
  final Widget child;

  @override
  State<_AppleFadeIn> createState() => _AppleFadeInState();
}

class _AppleFadeInState extends State<_AppleFadeIn>
    with SingleTickerProviderStateMixin {
  /// 静止在终态（value 1）；只在 didUpdateWidget 里按门控后的时长重放。
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 1,
  );

  @override
  void didUpdateWidget(_AppleFadeIn oldWidget) {
    super.didUpdateWidget(oldWidget);
    final Duration duration = fushiMotionDuration(context, widget.duration);
    _controller.duration = duration;
    if (widget.active && !oldWidget.active) {
      if (duration == Duration.zero) {
        _controller.value = 1;
      } else {
        _controller.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double t = FushiMotion.standard.transform(_controller.value);
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 4 * (1 - t)),
            child: child,
          ),
        );
      },
    );
  }
}
