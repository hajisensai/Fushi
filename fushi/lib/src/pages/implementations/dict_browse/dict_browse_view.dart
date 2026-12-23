import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_engine.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_group.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_presentation.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_reader.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_widgets.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_action_menu.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 窄屏翻阅流里推入的层：候选页（检索 / 索引）→ 词条页。
enum DictBrowseCompactDepth { none, list, article }

/// 词典页里翻阅的全部状态（控制器、词典组、窄屏推入层、宽屏展开）。生命周期跟词典 tab
/// （tab 保活时保留）；`HomeDictionaryPage` 只持有它、把搜索词交接过来（spec §7.1）。
class DictBrowseSession extends ChangeNotifier {
  DictBrowseSession({
    required this.prefs,
    required List<Dictionary> Function() dictionaries,
    required DictionarySelection Function() selection,
    DictBrowseEngine? engine,
    List<Listenable> refreshOn = const <Listenable>[],
  }) : _refreshOn = refreshOn,
       groups = DictBrowseGroups(
         dictionaries: dictionaries,
         selection: selection,
       ),
       engine = engine ?? const FushiDictsBrowseEngine() {
    controller = DictBrowseController(
      engine: this.engine,
      candidatesOf: groups.termDictionaryNames,
      groupOf: groups.resolve,
      hiddenPrefixesOf: prefs.dictBrowseHiddenKeyPrefixesOf,
      match: prefs.dictBrowseMatchMode,
      defaultDictionary: () {
        final String name = prefs.dictBrowseDefaultDictionary;
        return name.isEmpty ? null : name;
      },
      onMatchChanged: (HeadwordMatch m) =>
          unawaited(prefs.setDictBrowseMatchMode(m)),
    );
  }

  final PreferencesRepository prefs;
  final DictBrowseEngine engine;

  /// 词典表变更、后台补建键表完成等：翻阅已开始后，任何一个通知都重读词典组与各本状态
  /// （停在翻阅页上也就地生效，见 [refresh]）。
  final List<Listenable> _refreshOn;
  final DictBrowseGroups groups;
  late final DictBrowseController controller;

  /// 宽屏会话内记住上次的模式（D15：只记本次运行，不落偏好）。
  static DictionaryPageMode lastWideMode = DictionaryPageMode.lookup;

  DictionaryPageMode get wideMode => lastWideMode;

  void setWideMode(DictionaryPageMode mode) {
    if (mode == DictionaryPageMode.browse) {
      ensureStarted();
      wideViewMounted = true;
    }
    if (lastWideMode == mode) return;
    lastWideMode = mode;
    notifyListeners();
  }

  /// 宽屏翻阅三栏已经挂过（之后切回查词也保活，只藏起来，见词典页 `_buildContentLayout`）。
  bool wideViewMounted = lastWideMode == DictionaryPageMode.browse;

  /// 窄屏转宽屏（旋转 / 拉宽窗口）：窄屏推入层不再有意义——正在翻阅的话宽屏直接进翻阅
  /// 三栏（停在同一条），推入层清零，系统返回不再被它吃掉。
  void adoptWideLayout() {
    if (_depth == DictBrowseCompactDepth.none) return;
    _depth = DictBrowseCompactDepth.none;
    lastWideMode = DictionaryPageMode.browse;
    wideViewMounted = true;
    notifyListeners();
  }

  /// 窄屏偏好「打开词典页时 = 翻阅」：候选页就是根，从词条页返回直接回到根（没有另外
  /// 推入的候选页可退）。由窄屏翻阅流同步。
  bool browseRoot = false;

  /// 宽屏「展开阅读区」（收起左两栏）。
  bool readerExpanded = false;

  void toggleReaderExpanded() {
    readerExpanded = !readerExpanded;
    notifyListeners();
  }

  DictBrowseCompactDepth _depth = DictBrowseCompactDepth.none;
  DictBrowseCompactDepth get compactDepth => _depth;

  void _setDepth(DictBrowseCompactDepth depth) {
    if (_depth == depth) return;
    _depth = depth;
    notifyListeners();
  }

  bool _started = false;
  bool _disposed = false;
  bool _refreshScheduled = false;
  String _hiddenSnapshot = '';

  /// 词典组每重读一次 +1（词典页据此刷新查词弹窗里的「在 X 中翻阅」桥）。
  int groupRevision = 0;

  /// 进入翻阅（每个入口都调）：重读词典组与各本状态（`headwordStates` 很便宜，不缓存）。
  /// 第一次进入后订阅 [_refreshOn]，停在翻阅页上时词典变更也就地生效。
  void ensureStarted() {
    if (!_started) {
      _started = true;
      // 快照取偏好原值，与词典组无关：组此时可能还没读到（BUG：组为空时取的快照让第一次
      // 任何偏好变动——比如改字号——都被当成「隐藏前缀变了」）。
      _hiddenSnapshot = prefs.dictBrowseHiddenKeyPrefixesRaw;
      prefs.addListener(_onPrefs);
      for (final Listenable l in _refreshOn) {
        l.addListener(_scheduleRefresh);
      }
    }
    unawaited(refresh());
  }

  /// 重读词典组与各本状态（只经 [DictBrowseController.refreshGroup] 问一次引擎：全部可见
  /// 词条词典的状态先把不能翻阅的排出词典组，再分可翻阅 / 建索引中）。应用了新结果才
  /// [groupRevision] +1 并通知；读失败由控制器保留上一次的结果并标 `groupFailed`。
  Future<void> refresh() async {
    final bool applied = await controller.refreshGroup();
    if (_disposed || !applied) return;
    groupRevision++;
    notifyListeners();
  }

  /// 查词结果里可以「在 X 中翻阅」的词典：全部可见词条词典（不分组的语言）里索引就绪的，
  /// 按查词顺序。读的是最近一次 [refresh] 的状态，不另问引擎。
  List<DictBrowseDictionary> get bridgeDictionaries => <DictBrowseDictionary>[
    for (final DictBrowseDictionary d in groups.allVisible())
      if (controller.stateOf(d.name) == HeadwordIndexState.ready) d,
  ];

  /// 同一轮里的多个变更（删词典会连发几次）只重读一次。
  void _scheduleRefresh() {
    if (_refreshScheduled || _disposed) return;
    _refreshScheduled = true;
    scheduleMicrotask(() {
      _refreshScheduled = false;
      if (!_disposed) unawaited(refresh());
    });
  }

  /// 词典设置里改了隐藏前缀：索引分段、检索与当前词条的邻条按新前缀重取。其他偏好
  /// （字号、竖排……）不动这些。
  void _onPrefs() {
    final String now = prefs.dictBrowseHiddenKeyPrefixesRaw;
    if (now == _hiddenSnapshot) return;
    _hiddenSnapshot = now;
    unawaited(controller.reloadAfterHiddenPrefixesChanged());
  }

  /// 窄屏：查词页「翻阅 ↗」——带当前词推入候选页。
  void openCompactList({String? query}) {
    ensureStarted();
    if (query != null && query.trim().isNotEmpty) {
      controller.setPanel(DictBrowsePanel.search);
      controller.setQuery(query.trim());
    }
    _setDepth(DictBrowseCompactDepth.list);
  }

  /// 窄屏：从候选 / 索引打开词条，推入词条页。
  void openCompactArticle() => _setDepth(DictBrowseCompactDepth.article);

  /// 查词结果里的桥（在 X 中翻阅 / 本词典还有）：带（词典, 键）进翻阅并定位。
  /// [compact]：窄屏推入候选页 + 词条页两层（返回先回候选）。
  Future<void> openFromLookup(
    String dictionary,
    String key, {
    required bool compact,
  }) async {
    ensureStarted();
    if (compact) {
      _setDepth(DictBrowseCompactDepth.article);
    } else {
      setWideMode(DictionaryPageMode.browse);
    }
    await controller.openFromLookup(dictionary, key);
  }

  /// 窄屏返回：先退一层推入页。返回 true = 吃掉了这次返回（画面一定变了）。
  /// [browseRoot] 时候选页就是根，词条页直接退回根；根上的返回交给页面（不吃）。
  bool popCompact() {
    switch (_depth) {
      case DictBrowseCompactDepth.article:
        _setDepth(
          browseRoot
              ? DictBrowseCompactDepth.none
              : DictBrowseCompactDepth.list,
        );
        return true;
      case DictBrowseCompactDepth.list:
        _setDepth(DictBrowseCompactDepth.none);
        return true;
      case DictBrowseCompactDepth.none:
        return false;
    }
  }

  /// 页脚「日语 · 9 本 ▾」：在已装可见词典的语言之间换组。
  Future<void> pickGroup(BuildContext context) async {
    final List<String> langs = <String>[
      ...groups.languages(),
      DictBrowseGroups.allLanguages,
    ];
    final String current = groups.language;
    final String? picked = await showFushiActionMenu<String>(
      context: context,
      title: t.dict_browse_group_title,
      actions: <FushiMenuAction<String>>[
        for (final String lang in langs)
          FushiMenuAction<String>(
            key: ValueKey<String>('dict_browse_group:$lang'),
            value: lang,
            icon: lang == current ? FushiIcons.check : FushiIcons.language,
            label: DictBrowseGroups.languageLabel(lang),
          ),
      ],
    );
    if (picked == null || picked == current) return;
    groups.chosenLanguage = picked;
    await refresh();
  }

  String get groupLabel => groups.label(
    controller.readyDictionaries.length +
        controller.buildingDictionaries.length,
  );

  @override
  void dispose() {
    _disposed = true;
    if (_started) {
      prefs.removeListener(_onPrefs);
      for (final Listenable l in _refreshOn) {
        l.removeListener(_scheduleRefresh);
      }
    }
    controller.dispose();
    super.dispose();
  }
}

/// 宽屏翻阅三栏（spec §7.1、设计稿 ②③）：左栏功能入口 + 词典组、中栏索引 / 检索、右栏
/// 阅读区。「展开阅读区」收起左两栏。
class DictBrowseWideView extends StatefulWidget {
  const DictBrowseWideView({
    required this.session,
    required this.host,
    super.key,
    this.readerKey,
  });

  final DictBrowseSession session;
  final DictBrowseReaderHost host;
  final GlobalKey<DictBrowseReaderState>? readerKey;

  @override
  State<DictBrowseWideView> createState() => _DictBrowseWideViewState();
}

class _DictBrowseWideViewState extends State<DictBrowseWideView>
    with StateResourceScope<DictBrowseWideView> {
  static const Object _sessionSlot = #dictBrowseWideSession;
  static const Object _controllerSlot = #dictBrowseWideController;

  void _listenSession() {
    listenTo(widget.session, _changed, slot: _sessionSlot);
    listenTo(widget.session.controller, _changed, slot: _controllerSlot);
  }

  @override
  void initState() {
    super.initState();
    _listenSession();
    widget.session.ensureStarted();
  }

  @override
  void didUpdateWidget(DictBrowseWideView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      _listenSession();
      widget.session.ensureStarted();
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final DictBrowseSession s = widget.session;
    final DictBrowseController c = s.controller;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    final BorderSide divider = BorderSide(
      color: scheme.outlineVariant,
      width: 0.5,
    );
    final bool expanded = s.readerExpanded;
    // 翻阅层与查词层在宽屏上同时挂着，tab 的主滚动控制器归查词左栏（BUG-6051）；这里整层
    // 隔开，候选、索引（含切换时两者并存的那几帧）各用自己的控制器。
    return PrimaryScrollController.none(
      child: Row(
        key: const ValueKey<String>('dict_browse_wide'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AnimatedContainer(
            duration: duration,
            curve: FushiMotion.standard,
            width: expanded ? 0 : 184,
            decoration: BoxDecoration(border: Border(right: divider)),
            child: ClipRect(
              child: OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                minWidth: 184,
                maxWidth: 184,
                child: ExcludeFocus(
                  excluding: expanded,
                  child: DictBrowseSidebar(
                    panel: c.panel,
                    onPanel: c.setPanel,
                    groupLabel: s.groupLabel,
                    onPickGroup: () => unawaited(s.pickGroup(context)),
                  ),
                ),
              ),
            ),
          ),
          AnimatedContainer(
            duration: duration,
            curve: FushiMotion.standard,
            width: expanded ? 0 : 300,
            decoration: BoxDecoration(border: Border(right: divider)),
            child: ClipRect(
              child: OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                minWidth: 300,
                maxWidth: 300,
                child: ExcludeFocus(
                  excluding: expanded,
                  child: AnimatedSwitcher(
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    child: c.panel == DictBrowsePanel.search
                        ? DictBrowseSearchPane(
                            key: const ValueKey<String>(
                              'dict_browse_pane_search',
                            ),
                            controller: c,
                            onOpen: (String d, HeadwordRow k) =>
                                unawaited(c.openRow(d, k)),
                          )
                        : DictBrowseIndexPane(
                            key: const ValueKey<String>(
                              'dict_browse_pane_index',
                            ),
                            controller: c,
                            onOpenHeadword: (String d, HeadwordRow k) =>
                                unawaited(c.openRow(d, k)),
                            onOpenSpecial: (String d, SpecialKeyPage p) =>
                                unawaited(c.openSpecial(d, p)),
                            onOpenAbout: (String d) =>
                                unawaited(c.openAbout(d)),
                          ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: DictBrowseReader(
              key: widget.readerKey,
              controller: c,
              host: widget.host,
              prefs: s.prefs,
              expanded: expanded,
              onToggleExpanded: s.toggleReaderExpanded,
            ),
          ),
        ],
      ),
    );
  }
}

/// 窄屏翻阅流（spec §7.1）：词典 tab 里的嵌套导航——根是查词页或翻阅候选页（偏好
/// 「打开词典页时」），其上推入候选页、词条页。嵌套在 tab 里而不是推根路由：查词浮层
/// 跟着词典页路由走（BUG-3685），推根路由会让划词弹窗停靠屏外。
class DictBrowseCompactFlow extends StatefulWidget {
  const DictBrowseCompactFlow({
    required this.session,
    required this.host,
    required this.root,
    required this.browseRoot,
    super.key,
    this.readerKey,
  });

  final DictBrowseSession session;
  final DictBrowseReaderHost host;

  /// 查词页本身（[browseRoot] 为 false 时是根）。
  final Widget root;

  /// 偏好「打开词典页时 = 翻阅」：根换成候选页。
  final bool browseRoot;
  final GlobalKey<DictBrowseReaderState>? readerKey;

  @override
  State<DictBrowseCompactFlow> createState() => _DictBrowseCompactFlowState();
}

class _DictBrowseCompactFlowState extends State<DictBrowseCompactFlow>
    with StateResourceScope<DictBrowseCompactFlow> {
  static const Object _sessionSlot = #dictBrowseCompactSession;

  @override
  void initState() {
    super.initState();
    listenTo(widget.session, _changed, slot: _sessionSlot);
    widget.session.browseRoot = widget.browseRoot;
    if (widget.browseRoot) widget.session.ensureStarted();
  }

  @override
  void didUpdateWidget(DictBrowseCompactFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool sessionChanged = !identical(oldWidget.session, widget.session);
    if (sessionChanged) {
      listenTo(widget.session, _changed, slot: _sessionSlot);
    }
    widget.session.browseRoot = widget.browseRoot;
    if (widget.browseRoot && (sessionChanged || !oldWidget.browseRoot)) {
      widget.session.ensureStarted();
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final DictBrowseSession s = widget.session;
    final DictBrowseCompactDepth depth = s.compactDepth;
    final bool showList =
        widget.browseRoot || depth != DictBrowseCompactDepth.none;
    return Navigator(
      key: const ValueKey<String>('dict_browse_compact_navigator'),
      pages: <Page<void>>[
        MaterialPage<void>(
          key: const ValueKey<String>('dict_browse_compact_root'),
          child: widget.browseRoot
              ? DictBrowseCompactListPage(session: s, isRoot: true)
              : widget.root,
        ),
        if (showList && !widget.browseRoot)
          MaterialPage<void>(
            key: const ValueKey<String>('dict_browse_compact_list'),
            child: DictBrowseCompactListPage(session: s, isRoot: false),
          ),
        if (depth == DictBrowseCompactDepth.article)
          MaterialPage<void>(
            key: const ValueKey<String>('dict_browse_compact_article'),
            child: DictBrowseCompactArticlePage(
              session: s,
              host: widget.host,
              readerKey: widget.readerKey,
            ),
          ),
      ],
      onDidRemovePage: (Page<Object?> page) {
        final Object? key = page.key;
        if (key == const ValueKey<String>('dict_browse_compact_article') &&
            s.compactDepth == DictBrowseCompactDepth.article) {
          s.popCompact();
        } else if (key == const ValueKey<String>('dict_browse_compact_list') &&
            s.compactDepth == DictBrowseCompactDepth.list) {
          s.popCompact();
        }
      },
    );
  }
}

/// 窄屏候选页：顶部「索引 / 检索」分段 + 对应内容 + 底部词典组（设计稿 ④-①）。
class DictBrowseCompactListPage extends StatefulWidget {
  const DictBrowseCompactListPage({
    required this.session,
    required this.isRoot,
    super.key,
  });

  final DictBrowseSession session;
  final bool isRoot;

  @override
  State<DictBrowseCompactListPage> createState() =>
      _DictBrowseCompactListPageState();
}

class _DictBrowseCompactListPageState extends State<DictBrowseCompactListPage>
    with StateResourceScope<DictBrowseCompactListPage> {
  static const Object _controllerSlot = #dictBrowseCompactListController;

  @override
  void initState() {
    super.initState();
    listenTo(widget.session.controller, _changed, slot: _controllerSlot);
    widget.session.ensureStarted();
  }

  @override
  void didUpdateWidget(DictBrowseCompactListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      listenTo(widget.session.controller, _changed, slot: _controllerSlot);
      widget.session.ensureStarted();
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _open(Future<void> Function() open) {
    widget.session.openCompactArticle();
    unawaited(open());
  }

  @override
  Widget build(BuildContext context) {
    final DictBrowseSession s = widget.session;
    final DictBrowseController c = s.controller;
    return Material(
      key: const ValueKey<String>('dict_browse_compact_list_page'),
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
              child: Row(
                children: <Widget>[
                  if (!widget.isRoot)
                    FushiIconButton(
                      key: const ValueKey<String>('dict_browse_compact_back'),
                      icon: FushiIcons.back,
                      tooltip: t.back,
                      onTap: s.popCompact,
                    )
                  else
                    const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: adaptiveSegmentedButton<DictBrowsePanel>(
                        context: context,
                        segments: <ButtonSegment<DictBrowsePanel>>[
                          ButtonSegment<DictBrowsePanel>(
                            value: DictBrowsePanel.search,
                            label: Text(t.dict_browse_nav_search),
                          ),
                          ButtonSegment<DictBrowsePanel>(
                            value: DictBrowsePanel.catalog,
                            label: Text(t.dict_browse_nav_index),
                          ),
                        ],
                        selected: <DictBrowsePanel>{c.panel},
                        onSelectionChanged: (Set<DictBrowsePanel> v) {
                          if (v.isNotEmpty) c.setPanel(v.first);
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                child: c.panel == DictBrowsePanel.search
                    ? DictBrowseSearchPane(
                        key: const ValueKey<String>('dict_browse_pane_search'),
                        controller: c,
                        onOpen: (String d, HeadwordRow k) =>
                            _open(() => c.openRow(d, k)),
                      )
                    : DictBrowseIndexPane(
                        key: const ValueKey<String>('dict_browse_pane_index'),
                        controller: c,
                        onOpenHeadword: (String d, HeadwordRow k) =>
                            _open(() => c.openRow(d, k)),
                        onOpenSpecial: (String d, SpecialKeyPage p) =>
                            _open(() => c.openSpecial(d, p)),
                        onOpenAbout: (String d) => _open(() => c.openAbout(d)),
                      ),
              ),
            ),
            SafeArea(
              top: false,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: DictBrowseGroupFooter(session: s),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 窄屏页脚的词典组按钮（与宽屏左栏底部同一个）。
class DictBrowseGroupFooter extends StatelessWidget {
  const DictBrowseGroupFooter({required this.session, super.key});

  final DictBrowseSession session;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: DictBrowseGroupButton(
        label: session.groupLabel,
        onPick: () => unawaited(session.pickGroup(context)),
      ),
    );
  }
}

/// 窄屏词条页：阅读区 + 左右滑翻条（设计稿 ④-①）。
class DictBrowseCompactArticlePage extends StatelessWidget {
  const DictBrowseCompactArticlePage({
    required this.session,
    required this.host,
    super.key,
    this.readerKey,
  });

  final DictBrowseSession session;
  final DictBrowseReaderHost host;
  final GlobalKey<DictBrowseReaderState>? readerKey;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey<String>('dict_browse_compact_article_page'),
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        bottom: false,
        child: DictBrowseReader(
          key: readerKey,
          controller: session.controller,
          host: host,
          prefs: session.prefs,
          swipeNavigation: true,
          onShowCandidates: session.popCompact,
          leading: FushiIconButton(
            key: const ValueKey<String>('dict_browse_compact_article_close'),
            icon: FushiIcons.close,
            tooltip: t.back,
            onTap: session.popCompact,
          ),
        ),
      ),
    );
  }
}

/// 查词结果里「本词典还有」的候选：查词结果渲染**之后**单独检索（spec §7.2），绝不拖慢
/// 查词本身。返回 popup.js `__fushiSetBrowseCandidates` 的入参（键 = 词头 + `\u0000` +
/// 词典真名）。候选去掉卡片已展示的那个键。
Future<Map<String, Object?>> fetchDictBrowseBridgeCandidates({
  required DictBrowseEngine engine,
  required List<String> expressions,
  required List<String> dictionaries,
  required List<String> Function(String dictionary) hiddenPrefixesOf,
  int rows = 4,
}) async {
  final Map<String, Object?> out = <String, Object?>{};
  if (dictionaries.isEmpty) return out;
  final Map<String, List<String>> hidden = <String, List<String>>{
    for (final String d in dictionaries)
      if (hiddenPrefixesOf(d) case final List<String> p when p.isNotEmpty) d: p,
  };
  for (final String expression in expressions.take(4)) {
    if (expression.trim().isEmpty) continue;
    final HeadwordSearchResult result = await engine.search(
      expression,
      dictionaries: dictionaries,
      match: HeadwordMatch.prefix,
      rowsPerDictionary: rows + 1,
      hiddenKeyPrefixes: hidden,
      channel: HeadwordSearchChannel.lookupBridge,
    );
    if (result.superseded) return out;
    for (final HeadwordGroup g in result.groups) {
      final List<String> keys = <String>[
        for (final HeadwordRow r in g.rows)
          if (r.key != expression) r.key,
      ];
      // 同一表记的几个读音是几行，卡片上只列表记。
      final List<String> distinct = <String>{...keys}.toList();
      final int shown = distinct.length > rows ? rows : distinct.length;
      final int remaining = g.total - (g.rows.length - distinct.length) - shown;
      if (keys.isEmpty) continue;
      out['$expression\u0000${g.dictionaryName}'] = <String, Object?>{
        'rows': distinct.take(rows).toList(),
        'more': remaining > 0 ? remaining : 0,
      };
    }
  }
  return out;
}

/// 查词结果区的翻阅桥数据：可翻阅（索引就绪）的词典 + 按钮文案。[ready] 取
/// [DictBrowseSession.bridgeDictionaries]（会话最近一次读到的状态，不另问引擎）；
/// 空 = 没有可翻阅的词典，不画桥。
DictionaryBrowseBridge? dictBrowseBridgeFor(List<DictBrowseDictionary> ready) {
  if (ready.isEmpty) return null;
  return DictionaryBrowseBridge(
    dictionaries: <String>[for (final DictBrowseDictionary d in ready) d.name],
    displayNames: <String, String>{
      for (final DictBrowseDictionary d in ready) d.name: d.displayName,
    },
    openLabel: t.dict_browse_open_in(name: '{name}'),
    openShortLabel: t.dict_browse_open_short,
    alsoHereLabel: t.dict_browse_also_here,
    moreLabel: t.dict_browse_more_candidates(count: '{count}'),
  );
}
