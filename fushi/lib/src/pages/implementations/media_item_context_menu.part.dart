part of 'media_item_dialog_page.dart';

// ---------------------------------------------------------------------------
// 条目菜单：右键菜单、窄屏抽屉、宽屏面板（2027-01-01 设计稿）
// ---------------------------------------------------------------------------
//
// 三种形态共用 [_ItemMenuModel] 分好的段与次序，只有排版不同：
//
//   快捷动作（至多 3 个）· 内容（有声 / 字幕 / 识别文字……）
//   整理（「编辑信息 ›」· 平铺项 · 「排序 ›」）· 隐私 · 其它（「更多 ›」）· 删除
//
// 键盘：菜单与抽屉里 ↑ / ↓ 逐行走、→ / Enter 进二级菜单、← / Esc 返回；面板是两列
// 卡片，方向键按位置走、Enter 进、Esc 返回。右键菜单的二级菜单浮在行旁，其余形态
// （以及旁边放不下时）在原处换成那一页，外框高度不变。

/// 菜单的三种形态（对应 [MediaItemActionsLayout]）。
enum _ItemMenuForm { menu, sheet, panel }

/// 一行：普通动作，或一组收起来的动作（[children] 非空）。
@immutable
class _ItemMenuEntry {
  const _ItemMenuEntry.action(DialogAction this.action)
    : key = null,
      icon = null,
      label = null,
      children = const <DialogAction>[];

  const _ItemMenuEntry.cluster({
    required String this.key,
    required IconData this.icon,
    required String this.label,
    required this.children,
  }) : action = null;

  /// 一组动作：没有就不占行，只有一个就直接画那一个。
  static List<_ItemMenuEntry> collapse(
    String key,
    IconData icon,
    String label,
    List<DialogAction> children,
  ) => switch (children) {
    <DialogAction>[] => const <_ItemMenuEntry>[],
    <DialogAction>[final DialogAction only] => <_ItemMenuEntry>[
      _ItemMenuEntry.action(only),
    ],
    _ => <_ItemMenuEntry>[
      _ItemMenuEntry.cluster(
        key: key,
        icon: icon,
        label: label,
        children: children,
      ),
    ],
  };

  final DialogAction? action;
  final String? key;
  final IconData? icon;
  final String? label;
  final List<DialogAction> children;
}

/// 分好段的菜单数据，三种形态共用。
class _ItemMenuModel {
  _ItemMenuModel._({
    required this.quick,
    required this.content,
    required this.organize,
    required this.privacy,
    required this.tail,
    required this.danger,
  });

  factory _ItemMenuModel.of(MediaItemDialogFrame frame, _ItemMenuForm form) {
    final List<DialogAction> all = <DialogAction>[
      ...frame.quickActions,
      ...frame.listActions,
    ];
    List<DialogAction> inSlot(ItemMenuSlot slot) =>
        all.where((DialogAction a) => a.menuSlot == slot).toList();
    final List<DialogAction> primary = inSlot(ItemMenuSlot.primary);
    final List<DialogAction> quick = primary
        .take(MediaItemDialogFrame.primaryMax)
        .toList();
    final List<DialogAction> plain = inSlot(ItemMenuSlot.organize);
    // 抽屉与面板的快捷动作一排三格：差一个时由「整理」的头一项（加入合集）补上。
    if (form != _ItemMenuForm.menu &&
        quick.length == MediaItemDialogFrame.primaryMax - 1 &&
        plain.isNotEmpty) {
      quick.add(plain.removeAt(0));
    }
    final List<_ItemMenuEntry> edit = _ItemMenuEntry.collapse(
      'item_menu_edit_group',
      FushiIcons.edit,
      t.dialog_edit_info,
      inSlot(ItemMenuSlot.edit),
    );
    final List<_ItemMenuEntry> sort = _ItemMenuEntry.collapse(
      'item_menu_sort_group',
      FushiIcons.swapVert,
      t.item_menu_sort_group,
      inSlot(ItemMenuSlot.sort),
    );
    final int room = math.max(
      0,
      MediaItemDialogFrame.organizeMaxRows - edit.length - sort.length,
    );
    final List<DialogAction> overflow = <DialogAction>[
      ...primary.skip(MediaItemDialogFrame.primaryMax),
      ...plain.skip(room),
      ...inSlot(ItemMenuSlot.more),
    ];
    // 「更多」里按分组排：整理 → 内容 → 进度 → 设置，同组保持原顺序。
    final List<DialogAction> more = <DialogAction>[
      for (final DialogActionGroup group in DialogActionGroup.values)
        ...overflow.where((DialogAction a) => a.group == group),
    ];
    final List<DialogAction> content = inSlot(ItemMenuSlot.workbench);
    final List<DialogAction> aside = <DialogAction>[];
    if (form == _ItemMenuForm.panel) {
      // 面板放得下更多行：内容卡补到三行，再把一个低频项摆到「更多」旁边。
      for (final DialogAction action in more.toList()) {
        if (content.length >= _panelContentRows) break;
        if (action.group != DialogActionGroup.content) continue;
        content.add(action);
        more.remove(action);
      }
      for (final DialogAction action in more) {
        if (action.slot != ItemMenuSlot.more) continue;
        aside.add(action);
        more.remove(action);
        break;
      }
    }
    return _ItemMenuModel._(
      quick: quick,
      content: <_ItemMenuEntry>[
        for (final DialogAction action in content)
          if (action is DialogWorkbenchAction && action.children.isNotEmpty)
            ..._ItemMenuEntry.collapse(
              'item_menu_workbench',
              action.icon,
              action.label,
              action.children,
            )
          else
            _ItemMenuEntry.action(action),
      ],
      organize: <_ItemMenuEntry>[
        ...edit,
        for (final DialogAction action in plain.take(room))
          _ItemMenuEntry.action(action),
        ...sort,
      ],
      privacy: <_ItemMenuEntry>[
        for (final DialogAction action in inSlot(ItemMenuSlot.toggle))
          _ItemMenuEntry.action(action),
      ],
      tail: <_ItemMenuEntry>[
        for (final DialogAction action in aside) _ItemMenuEntry.action(action),
        ..._ItemMenuEntry.collapse(
          'item_menu_more',
          FushiIcons.moreHoriz,
          t.item_menu_more,
          more,
        ),
      ],
      danger: <_ItemMenuEntry>[
        for (final DialogDangerAction action in frame.dangerActions)
          _ItemMenuEntry.action(action),
      ],
    );
  }

  static const int _panelContentRows = 3;

  final List<DialogAction> quick;
  final List<_ItemMenuEntry> content;
  final List<_ItemMenuEntry> organize;
  final List<_ItemMenuEntry> privacy;
  final List<_ItemMenuEntry> tail;
  final List<_ItemMenuEntry> danger;

  /// 右键菜单用分隔线隔开的几段。
  List<List<_ItemMenuEntry>> get menuSections =>
      _nonEmpty(<List<_ItemMenuEntry>>[
        content,
        organize,
        privacy,
        <_ItemMenuEntry>[...tail, ...danger],
      ]);

  /// 抽屉里的几张卡。
  List<List<_ItemMenuEntry>> get sheetCards => _nonEmpty(<List<_ItemMenuEntry>>[
    content,
    <_ItemMenuEntry>[...organize, ...privacy, ...tail],
    danger,
  ]);

  /// 面板里的几张卡（删除在底部，不在卡里）。
  List<List<_ItemMenuEntry>> get panelCards =>
      _nonEmpty(<List<_ItemMenuEntry>>[content, organize, privacy, tail]);

  static List<List<_ItemMenuEntry>> _nonEmpty(
    List<List<_ItemMenuEntry>> sections,
  ) => sections.where((List<_ItemMenuEntry> s) => s.isNotEmpty).toList();
}

/// 打开一组收起来的动作；[origin] 是打开它的那一行，返回时把焦点还给它。
typedef _OpenItemMenuPage =
    void Function(String title, List<DialogAction> actions, FocusNode origin);

/// 在原处换上的二级页。
class _ItemMenuPage {
  const _ItemMenuPage({
    required this.title,
    required this.actions,
    required this.origin,
  });

  final String title;
  final List<DialogAction> actions;
  final FocusNode origin;
}

/// 行的密度：鼠标点的 40，手指点的 48；面板与抽屉的图标用主色，菜单里是中性色。
class _ItemMenuRowStyle extends InheritedWidget {
  const _ItemMenuRowStyle({
    required this.minHeight,
    required this.accentIcons,
    required super.child,
  });

  final double minHeight;
  final bool accentIcons;

  static ({double minHeight, bool accentIcons}) of(BuildContext context) {
    final _ItemMenuRowStyle? style = context
        .dependOnInheritedWidgetOfExactType<_ItemMenuRowStyle>();
    return (
      minHeight: style?.minHeight ?? 40,
      accentIcons: style?.accentIcons ?? false,
    );
  }

  @override
  bool updateShouldNotify(_ItemMenuRowStyle oldWidget) =>
      oldWidget.minHeight != minHeight || oldWidget.accentIcons != accentIcons;
}

/// 条目菜单本体，按 [form] 排版。[flyout] = 二级菜单浮在行旁（鼠标、且旁边放得下），
/// 否则在原处换页。
class _ItemMenuPanel extends StatefulWidget {
  const _ItemMenuPanel({
    required this.frame,
    required this.aspect,
    required this.flyout,
    required this.form,
  });

  final MediaItemDialogFrame frame;
  final double? aspect;
  final bool flyout;
  final _ItemMenuForm form;

  /// 右键菜单的宽度。
  static const double width = 324;

  /// 主菜单旁边摆得下二级菜单的最小窗口宽度。
  static const double flyoutMinWidth =
      width +
      _ItemSubmenuRowState._width +
      _ItemSubmenuRowState._gap +
      2 * _SubmenuLayout._margin;

  @override
  State<_ItemMenuPanel> createState() => _ItemMenuPanelState();
}

class _ItemMenuPanelState extends State<_ItemMenuPanel> {
  _ItemMenuPage? _page;
  final FocusNode _pageNode = FocusNode(
    debugLabel: 'item_menu_page',
    skipTraversal: true,
  );

  MediaItemDialogFrame get _frame => widget.frame;

  @override
  void dispose() {
    _pageNode.dispose();
    super.dispose();
  }

  void _openPage(String title, List<DialogAction> actions, FocusNode origin) {
    // Apple 的行是库组件，不收外部焦点节点：返回时还给打开它的那个焦点。
    final FocusNode back = origin.context != null
        ? origin
        : FocusManager.instance.primaryFocus ?? origin;
    setState(
      () => _page = _ItemMenuPage(title: title, actions: actions, origin: back),
    );
    // 面板装不下时由对话框滚动：换页后从头看起。
    if (widget.form == _ItemMenuForm.panel) {
      Scrollable.maybeOf(context)?.position.jumpTo(0);
    }
    _focusAfterBuild(() {
      for (final FocusNode node in _pageNode.traversalDescendants) {
        return node;
      }
      return null;
    });
  }

  void _closePage() {
    final _ItemMenuPage? page = _page;
    if (page == null) return;
    setState(() => _page = null);
    _focusAfterBuild(() => page.origin);
  }

  /// 换页这一帧焦点的可用性才变，等它落定再移焦点。
  void _focusAfterBuild(FocusNode? Function() target) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) target()?.requestFocus();
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (_page == null || event is KeyUpEvent) return KeyEventResult.ignored;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        (key == LogicalKeyboardKey.arrowLeft &&
            widget.form != _ItemMenuForm.panel)) {
      _closePage();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final _ItemMenuModel model = _ItemMenuModel.of(_frame, widget.form);
    final bool panel = widget.form == _ItemMenuForm.panel;
    final Widget content = switch (widget.form) {
      _ItemMenuForm.menu => _buildMenu(context, model),
      _ItemMenuForm.sheet => _buildSheet(context, model),
      _ItemMenuForm.panel => _buildPanel(context, model),
    };
    final Widget body = _ItemMenuRowStyle(
      minHeight: widget.flyout ? 40 : 48,
      accentIcons: widget.form != _ItemMenuForm.menu,
      child: Focus(
        skipTraversal: true,
        canRequestFocus: false,
        onKeyEvent: _onKey,
        child: Shortcuts(
          shortcuts: panel
              ? const <ShortcutActivator, Intent>{}
              : const <ShortcutActivator, Intent>{
                  SingleActivator(LogicalKeyboardKey.arrowDown):
                      NextFocusIntent(),
                  SingleActivator(LogicalKeyboardKey.arrowUp):
                      PreviousFocusIntent(),
                },
          child: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(),
            child: FushiEntranceScope(child: content),
          ),
        ),
      ),
    );
    return body;
  }

  /// [main] 与换上来的二级页叠在一起：主页保持挂载与占位（外框高度不变，行的焦点
  /// 节点也还在），只是不画、不接收输入。
  Widget _withPage(Widget main, Widget Function(_ItemMenuPage page) build) {
    final _ItemMenuPage? page = _page;
    return Stack(
      children: <Widget>[
        Visibility(
          visible: page == null,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: ExcludeFocus(excluding: page != null, child: main),
        ),
        if (page != null)
          Positioned.fill(
            child: Focus(
              focusNode: _pageNode,
              child: FushiEntranceScope(
                key: ValueKey<String>('item_menu_page_${page.title}'),
                child: SingleChildScrollView(child: build(page)),
              ),
            ),
          ),
      ],
    );
  }

  Widget _row(_ItemMenuEntry entry) => _ItemMenuEntryRow(
    entry: entry,
    flyout: widget.flyout,
    opensWithArrow: widget.form != _ItemMenuForm.panel,
    onOpenPage: _openPage,
  );

  Widget _card(List<Widget> rows) => _ItemMenuCard(rows: rows);

  Widget _launchButton({required double height}) {
    return SizedBox(
      width: double.infinity,
      child: FushiFilledButton.icon(
        key: const ValueKey<String>('item_menu_launch'),
        onPressed: _frame.onLaunch,
        style: FilledButton.styleFrom(
          minimumSize: Size(0, height),
          textStyle: Theme.of(context).textTheme.titleMedium,
        ),
        icon: const FushiIcon(FushiIcons.play, size: 20, fill: 1),
        label: Text(
          _frame.launchLabel!,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  /// 换上来的那一页：返回行 + 各项。[columns] 列并排（宽屏面板一屏看得全）。
  Widget _pageCards(_ItemMenuPage page, {int columns = 1}) {
    Widget rowOf(DialogAction action) => _ItemActionRow(action: action);
    final Widget back = _ItemMenuBackRow(
      title: page.title,
      onPressed: _closePage,
    );
    if (columns == 1) {
      return FushiStaggeredEntrance(
        index: 0,
        child: _card(<Widget>[back, ...page.actions.map(rowOf)]),
      );
    }
    final int half = (page.actions.length + 1) ~/ 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiStaggeredEntrance(index: 0, child: back),
        const SizedBox(height: _cardGap),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: _cardGap,
          children: <Widget>[
            for (final (int i, Iterable<DialogAction> part)
                in <Iterable<DialogAction>>[
                  page.actions.take(half),
                  page.actions.skip(half),
                ].indexed)
              Expanded(
                child: FushiStaggeredEntrance(
                  index: i + 1,
                  child: _card(part.map(rowOf).toList()),
                ),
              ),
          ],
        ),
      ],
    );
  }

  static const double _cardGap = 12;

  // -- 右键菜单 ---------------------------------------------------------------

  Widget _buildMenu(BuildContext context, _ItemMenuModel model) {
    final bool launch = _frame._hasLaunch && _frame.launchInMenu;
    int index = 0;
    Widget enter(Widget child) =>
        FushiStaggeredEntrance(index: index++, child: child);
    const EdgeInsets padding = EdgeInsets.all(10);
    final Widget main = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        enter(_ItemMenuHeader(frame: _frame, aspect: widget.aspect)),
        if (launch || model.quick.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: enter(
              _ItemQuickActions(
                launchLabel: launch ? _frame.launchLabel : null,
                onLaunch: launch ? _frame.onLaunch : null,
                actions: model.quick,
                gap: 6,
              ),
            ),
          ),
        for (final (int i, List<_ItemMenuEntry> section)
            in model.menuSections.indexed) ...<Widget>[
          if (i > 0) const _MenuDivider(),
          for (final _ItemMenuEntry entry in section) enter(_row(entry)),
        ],
      ],
    );
    return SizedBox(
      width: _ItemMenuPanel.width,
      child: _ItemMenuSurface(
        child: _withPage(
          SingleChildScrollView(
            child: Padding(padding: padding, child: main),
          ),
          (_ItemMenuPage page) => Padding(
            padding: padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                FushiStaggeredEntrance(
                  index: 0,
                  child: _ItemMenuBackRow(
                    title: page.title,
                    onPressed: _closePage,
                  ),
                ),
                const _MenuDivider(),
                for (final (int i, DialogAction action) in page.actions.indexed)
                  FushiStaggeredEntrance(
                    index: i + 1,
                    child: _ItemActionRow(action: action),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // -- 窄屏抽屉 ---------------------------------------------------------------

  Widget _buildSheet(BuildContext context, _ItemMenuModel model) {
    const EdgeInsets padding = EdgeInsets.fromLTRB(16, 4, 16, 16);
    return _withPage(
      SingleChildScrollView(
        child: Padding(
          padding: padding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _stackedBody(model, model.sheetCards),
          ),
        ),
      ),
      (_ItemMenuPage page) =>
          Padding(padding: padding, child: _pageCards(page)),
    );
  }

  /// 单栏排法：头部、主动作、快捷动作、分组卡依次往下。抽屉与窄面板共用。
  List<Widget> _stackedBody(
    _ItemMenuModel model,
    List<List<_ItemMenuEntry>> cards,
  ) {
    final List<Widget> blocks = <Widget>[
      _ItemStackedHeader(frame: _frame, aspect: widget.aspect),
      if (_frame._hasLaunch) _launchButton(height: 52),
      if (model.quick.isNotEmpty) _ItemQuickActions(actions: model.quick),
      for (final List<_ItemMenuEntry> card in cards)
        _card(card.map(_row).toList()),
    ];
    return <Widget>[
      for (final (int i, Widget block) in blocks.indexed)
        Padding(
          padding: EdgeInsets.only(
            bottom: i == blocks.length - 1 ? 0 : (i == 0 ? 16 : 10),
          ),
          child: FushiStaggeredEntrance(index: i, child: block),
        ),
    ];
  }

  // -- 宽屏面板 ---------------------------------------------------------------

  /// 左右两栏至少要这么宽，窄于它按单栏排。
  static const double _panelSplitMinWidth = 440;
  static const double _panelCoverWidth = 264;
  static const double _panelCoverHeight = 374;

  Widget _buildPanel(BuildContext context, _ItemMenuModel model) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool roomy = constraints.maxWidth >= 700;
        final double pad = roomy ? 28 : 20;
        final double gap = roomy ? 32 : 20;
        final double inner = constraints.maxWidth - pad * 2;
        final bool cover = _frame.cover != null;
        final bool split = cover && inner >= _panelSplitMinWidth;
        final double coverWidth = (inner * 0.33).clamp(160, _panelCoverWidth);
        final Widget body;
        if (cover && !split) {
          body = _withPage(
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _stackedBody(model, <List<_ItemMenuEntry>>[
                ...model.panelCards,
                if (model.danger.isNotEmpty) model.danger,
              ]),
            ),
            _pageCards,
          );
        } else {
          final Widget detail = _buildPanelDetail(
            context,
            model,
            width: split ? inner - coverWidth - gap : inner,
          );
          body = split
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(
                      width: coverWidth,
                      child: FushiStaggeredEntrance(
                        index: 0,
                        child: _buildPanelCover(context, coverWidth),
                      ),
                    ),
                    SizedBox(width: gap),
                    Expanded(child: detail),
                  ],
                )
              : detail;
        }
        return Stack(
          children: <Widget>[
            Padding(padding: EdgeInsets.all(pad), child: body),
            PositionedDirectional(
              top: pad - 12,
              end: pad - 12,
              child: FushiIconButton(
                icon: FushiIcons.close,
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onTap: () => Navigator.of(context).maybePop(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPanelCover(BuildContext context, double width) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Center(
        child: _frame._buildCoverCard(
          context,
          aspect: widget.aspect,
          maxWidth: width,
          maxHeight: math.min(
            _panelCoverHeight,
            MediaQuery.sizeOf(context).height * 0.5,
          ),
          radius: 6,
        ),
      ),
      if (_frame._hasProgress) ...<Widget>[
        const SizedBox(height: 18),
        _ItemProgress(frame: _frame),
      ],
    ],
  );

  Widget _buildPanelDetail(
    BuildContext context,
    _ItemMenuModel model, {
    required double width,
  }) {
    final FushiRoleColors colors = FushiRoleColors.of(context);
    final TextTheme text = Theme.of(context).textTheme;
    final String? author = _frame.author;
    // 两列放得下「图标 + 文字 + 开关」才分列；放大字号后按字宽退回一列。
    final int columns =
        (width - _cardGap) / 2 >=
            MediaQuery.textScalerOf(context).scale(1) * 196
        ? 2
        : 1;
    final bool launch = _frame._hasLaunch;
    final bool footer = launch || model.danger.isNotEmpty;
    final List<Widget> danger = <Widget>[
      for (final _ItemMenuEntry entry in model.danger)
        _ItemDangerButton(action: entry.action! as DialogDangerAction),
    ];
    final Widget main = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (model.quick.isNotEmpty) ...<Widget>[
          FushiStaggeredEntrance(
            index: 1,
            child: _ItemQuickActions(actions: model.quick),
          ),
          const SizedBox(height: 16),
        ],
        _buildPanelCards(model.panelCards, columns: columns),
        if (footer) ...<Widget>[
          const SizedBox(height: _cardGap),
          FushiStaggeredEntrance(
            index: 2 + model.panelCards.length,
            child: width >= 380 || !launch
                ? Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: danger,
                        ),
                      ),
                      if (launch) ...<Widget>[
                        const SizedBox(width: _cardGap),
                        SizedBox(
                          width: math.min(230, width * 0.55),
                          child: _launchButton(height: 48),
                        ),
                      ],
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[_launchButton(height: 48), ...danger],
                  ),
          ),
        ],
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiStaggeredEntrance(
          index: 0,
          child: Padding(
            // 让开右上角的关闭按钮。
            padding: const EdgeInsetsDirectional.only(end: 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // 菜单是卡片长标题「看全名」的去处，不截断（TODO-2490）。
                Text(
                  _frame.title,
                  key: const ValueKey<String>('item_menu_title'),
                  style: (text.headlineSmall ?? const TextStyle()).copyWith(
                    color: colors.label,
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                  ),
                ),
                if (author != null && author.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    author,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: (text.bodyMedium ?? const TextStyle()).copyWith(
                      color: colors.secondaryLabel,
                    ),
                  ),
                ],
                if (_frame.cover == null && _frame._hasProgress) ...<Widget>[
                  const SizedBox(height: 12),
                  _ItemProgress(frame: _frame),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        _withPage(
          main,
          (_ItemMenuPage page) =>
              _pageCards(page, columns: page.actions.length > 4 ? columns : 1),
        ),
      ],
    );
  }

  /// 分组卡按次序放进当前较短的那一列。
  Widget _buildPanelCards(
    List<List<_ItemMenuEntry>> cards, {
    required int columns,
  }) {
    final List<List<Widget>> lanes = List<List<Widget>>.generate(
      columns,
      (_) => <Widget>[],
    );
    final List<int> rows = List<int>.filled(columns, 0);
    for (final (int i, List<_ItemMenuEntry> card) in cards.indexed) {
      int lane = 0;
      for (int c = 1; c < columns; c++) {
        if (rows[c] < rows[lane]) lane = c;
      }
      rows[lane] += card.length;
      if (lanes[lane].isNotEmpty) {
        lanes[lane].add(const SizedBox(height: _cardGap));
      }
      lanes[lane].add(
        FushiStaggeredEntrance(
          index: i + 2,
          child: _card(card.map(_row).toList()),
        ),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: _cardGap,
      children: <Widget>[
        for (final List<Widget> lane in lanes)
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: lane,
            ),
          ),
      ],
    );
  }
}

/// 面板底部的删除类按钮；此刻不可用时灰掉并在下面写明原因。
class _ItemDangerButton extends StatelessWidget {
  const _ItemDangerButton({required this.action});

  final DialogDangerAction action;

  @override
  Widget build(BuildContext context) {
    final Widget button = FushiTextButton.icon(
      onPressed: action.enabled ? action.onPressed : null,
      destructive: !action.muted,
      icon: FushiIcon(action.icon, size: 20),
      label: Text(action.label, maxLines: 2, overflow: TextOverflow.ellipsis),
    );
    if (action.enabled) return button;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        button,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: _DangerActionDisabledNote(action: action),
        ),
      ],
    );
  }
}

/// 进度：左文字、右补充，下面一条进度条；没有的数据不画。
class _ItemProgress extends StatelessWidget {
  const _ItemProgress({required this.frame});

  final MediaItemDialogFrame frame;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors colors = FushiRoleColors.of(context);
    final TextStyle style =
        Theme.of(context).textTheme.bodySmall ?? const TextStyle();
    final String? detail = frame.progressDetail;
    final double? progress = frame.progress;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          spacing: 8,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Flexible(
              child: Text(
                frame.progressLabel ?? '',
                key: const ValueKey<String>('item_menu_progress'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: style.copyWith(
                  color: colors.label,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (detail != null)
              Flexible(
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(color: colors.secondaryLabel),
                ),
              ),
          ],
        ),
        if (progress != null) ...<Widget>[
          const SizedBox(height: 7),
          FushiLinearProgressIndicator(
            key: const ValueKey<String>('item_menu_progress_bar'),
            value: progress.clamp(0, 1),
            minHeight: 5,
            wavy: false,
          ),
        ],
      ],
    );
  }
}

/// 抽屉 / 窄面板的头部：小封面 + 全名 + 作者 + 进度。
class _ItemStackedHeader extends StatelessWidget {
  const _ItemStackedHeader({required this.frame, required this.aspect});

  final MediaItemDialogFrame frame;
  final double? aspect;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors colors = FushiRoleColors.of(context);
    final TextTheme text = Theme.of(context).textTheme;
    final String? author = frame.author;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: <Widget>[
          if (frame.cover != null) ...<Widget>[
            frame._buildCoverCard(
              context,
              aspect: aspect,
              maxWidth: (aspect ?? 0) > 1 ? 104 : 64,
              maxHeight: 91,
              radius: 6,
            ),
            const SizedBox(width: 16),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  frame.title,
                  key: const ValueKey<String>('item_menu_title'),
                  style: (text.titleMedium ?? const TextStyle()).copyWith(
                    color: colors.label,
                    fontWeight: FontWeight.w800,
                    height: 1.35,
                  ),
                ),
                if (author != null && author.isNotEmpty)
                  Text(
                    author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: (text.bodySmall ?? const TextStyle()).copyWith(
                      color: colors.secondaryLabel,
                    ),
                  ),
                if (frame._hasProgress) ...<Widget>[
                  const SizedBox(height: 8),
                  _ItemProgress(frame: frame),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 右键菜单与二级菜单的面板。Apple 的右键菜单由库自己画（[_AppleItemMenu]）；墨水屏
/// 没有投影和灰阶，靠一圈描边分出边界。
class _ItemMenuSurface extends StatelessWidget {
  const _ItemMenuSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    return Material(
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(24)),
        side: eink ? BorderSide(color: scheme.outline) : BorderSide.none,
      ),
      elevation: eink ? 0 : 8,
      shadowColor: Colors.black.withValues(alpha: 0.5),
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// 面板与抽屉里的一张分组卡：几行叠在一块实色圆角底上，行间从文字左缘起一条细线。
class _ItemMenuCard extends StatelessWidget {
  const _ItemMenuCard({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final _ItemMenuFill style = _ItemMenuFill.of(context);
    return Material(
      color: style.card,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(20)),
        side: style.side,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final (int i, Widget row) in rows.indexed) ...<Widget>[
              if (i > 0) const _MenuDivider(vertical: 0, start: 46),
              row,
            ],
          ],
        ),
      ),
    );
  }
}

/// 分组卡与快捷动作块的底：Fushi 与墨水屏取 surfaceContainerHighest（墨水屏描边），
/// Apple 取二级分组底 / 次级填充。
@immutable
class _ItemMenuFill implements FushiSkinStyle {
  const _ItemMenuFill({
    required this.card,
    required this.tile,
    required this.tileSelected,
    required this.tileRadius,
    this.side = BorderSide.none,
  });

  factory _ItemMenuFill.of(BuildContext context) =>
      fushiStyleBySkin<_ItemMenuFill>(
        context,
        material: () {
          final ColorScheme scheme = Theme.of(context).colorScheme;
          return _ItemMenuFill(
            card: scheme.surfaceContainerHighest,
            tile: scheme.surfaceContainerHighest,
            tileSelected: scheme.secondaryContainer,
            tileRadius: 16,
            side: isEinkTheme(context)
                ? BorderSide(color: scheme.outline)
                : BorderSide.none,
          );
        },
        apple: () {
          final FushiAppleColors palette = appleColorsOf(context);
          return _ItemMenuFill(
            card: palette.secondaryGroupedBackground,
            tile: palette.secondaryFill,
            tileSelected: palette.fill,
            tileRadius: 12,
          );
        },
      );

  final Color card;
  final Color tile;
  final Color tileSelected;
  final double tileRadius;
  final BorderSide side;
}

/// Apple 的条目右键菜单：同一份 [_ItemMenuModel]，整张菜单是库的 `GlassMenu`，
/// 二级菜单是库的层叠子菜单。动作行自己决定关不关菜单（多数先 `Navigator.pop`），
/// 所以一律不交给库收。
class _AppleItemMenu extends StatelessWidget {
  const _AppleItemMenu({required this.frame, required this.aspect});

  final MediaItemDialogFrame frame;
  final double? aspect;

  @override
  Widget build(BuildContext context) {
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    return SizedBox.square(
      dimension: 1,
      child: DefaultTextStyle(
        style: Theme.of(context).textTheme.bodyLarge ?? const TextStyle(),
        child: FushiGlassMenu(
          route: route is FushiGlassMenuRouteMixin<Object?> ? route : null,
          focusFirst: true,
          constraints: const BoxConstraints(minWidth: 300, maxWidth: 320),
          semanticLabel: frame.title,
          items: _items,
        ),
      ),
    );
  }

  List<Widget> _items(BuildContext context) {
    final _ItemMenuModel model = _ItemMenuModel.of(frame, _ItemMenuForm.menu);
    final List<List<_ItemMenuEntry>> sections = model.menuSections;
    final bool checks = sections.any(
      (List<_ItemMenuEntry> section) => section.any((_ItemMenuEntry entry) {
        final DialogAction? action = entry.action;
        return action is DialogToggleAction || (action?.selected ?? false);
      }),
    );
    final bool launch = frame._hasLaunch && frame.launchInMenu;
    final bool stacked = _ItemQuickActions.stacks(
      context,
      width: 300,
      count: model.quick.length,
    );
    return <Widget>[
      fushiGlassMenuContent(
        height:
            18 + math.max(60, MediaQuery.textScalerOf(context).scale(1) * 56),
        child: _ItemMenuHeader(frame: frame, aspect: aspect),
      ),
      if (launch || model.quick.isNotEmpty)
        fushiGlassMenuContent(
          height:
              6 +
              (launch ? _ItemQuickActions.heightOf(context) : 0) +
              (launch && model.quick.isNotEmpty ? 6 : 0) +
              (model.quick.isEmpty
                  ? 0
                  : _ItemQuickActions.heightOf(context, stacked: stacked)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
            child: _ItemQuickActions(
              launchLabel: launch ? frame.launchLabel : null,
              onLaunch: launch ? frame.onLaunch : null,
              actions: model.quick,
              gap: 6,
              labelLines: 1,
              stacked: stacked,
            ),
          ),
        ),
      for (final (int i, List<_ItemMenuEntry> section)
          in sections.indexed) ...<Widget>[
        if (i > 0) const GlassMenuDivider(),
        for (final _ItemMenuEntry entry in section)
          _item(context, entry, checks: checks),
      ],
    ];
  }

  Widget _item(
    BuildContext context,
    _ItemMenuEntry entry, {
    required bool checks,
  }) {
    final DialogAction? action = entry.action;
    if (action == null) {
      final bool column = entry.children.any((DialogAction a) => a.selected);
      return fushiGlassMenuRow(
        context,
        key: ValueKey<String>(entry.key!),
        icon: entry.icon,
        label: entry.label!,
        checkColumn: checks,
        onTap: null,
        submenu: <Widget>[
          for (final DialogAction child in entry.children)
            _plain(context, child, checks: column),
        ],
      );
    }
    if (action is DialogToggleAction) {
      return fushiGlassMenuContent(
        height: fushiGlassMenuRow(
          context,
          label: action.label,
          onTap: null,
        ).height,
        child: _ItemToggleRow(
          key: ValueKey<String>(action.label),
          action: action,
        ),
      );
    }
    return _plain(context, action, checks: checks);
  }

  Widget _plain(
    BuildContext context,
    DialogAction action, {
    required bool checks,
  }) {
    final DialogDangerAction? danger = action is DialogDangerAction
        ? action
        : null;
    final bool enabled = danger?.enabled ?? true;
    return fushiGlassMenuKeepOpen(
      fushiGlassMenuRow(
        context,
        key: action is DialogWorkbenchAction
            ? const ValueKey<String>('item_menu_workbench')
            : null,
        icon: action.icon,
        label: action.label,
        // 只有「为什么点不了」写出来，其余说明不占第二行。
        subtitle: danger?.disabledReason,
        checkColumn: checks,
        checked: action.selected,
        destructive: danger != null && enabled && !danger.muted,
        trailing: action is DialogWorkbenchAction
            ? FushiIcon(
                FushiIcons.chevronRight,
                size: 16,
                color: appleColorsOf(context).tertiaryLabel,
              )
            : null,
        onTap: enabled ? action.onPressed : null,
      ),
    );
  }
}

/// 右键菜单头部：小封面 + 标题（两行）+ 进度。
class _ItemMenuHeader extends StatelessWidget {
  const _ItemMenuHeader({required this.frame, required this.aspect});

  final MediaItemDialogFrame frame;
  final double? aspect;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors colors = FushiRoleColors.of(context);
    final TextTheme text = Theme.of(context).textTheme;
    final String? line = frame.progressLabel ?? frame.author;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 12),
      child: Row(
        children: <Widget>[
          if (frame.cover != null) ...<Widget>[
            frame._buildCoverCard(
              context,
              aspect: aspect,
              maxWidth: (aspect ?? 0) > 1 ? 72 : 42,
              maxHeight: 60,
              radius: 4,
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                FushiTooltip(
                  message: frame.title,
                  child: Text(
                    frame.title,
                    key: const ValueKey<String>('item_menu_title'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: (text.titleSmall ?? const TextStyle()).copyWith(
                      color: colors.label,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (line != null && line.isNotEmpty)
                  Text(
                    line,
                    key: const ValueKey<String>('item_menu_progress'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: (text.bodySmall ?? const TextStyle()).copyWith(
                      color: colors.secondaryLabel,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 快捷动作一排（至多三格），右键菜单里上面还可以有一条主动作。格子够宽时图标与
/// 文字并排，不够宽时图标在上、文字在下。行内 ← / → 左右移动焦点。
class _ItemQuickActions extends StatelessWidget {
  const _ItemQuickActions({
    required this.actions,
    this.launchLabel,
    this.onLaunch,
    this.gap = 8,
    this.labelLines = 2,
    this.stacked,
  });

  final List<DialogAction> actions;
  final String? launchLabel;
  final VoidCallback? onLaunch;
  final double gap;

  /// 文字最多几行；高度定死的地方（Apple 菜单）只给一行。
  final int labelLines;

  /// 图标在上、文字在下；null = 按实际宽度自己定。外面要先算高度的（Apple 菜单）传
  /// 算高度时用的那个结论，两边才对得上。
  final bool? stacked;

  /// [count] 格平分 [width] 后，文字是否得放到图标下面。
  static bool stacks(
    BuildContext context, {
    required double width,
    required int count,
  }) =>
      count > 0 &&
      (width - 8 * (count - 1)) / count <
          MediaQuery.textScalerOf(context).scale(1) * 136;

  /// 一格在只有一行字时的高度。
  static double heightOf(BuildContext context, {bool stacked = false}) {
    final double scale = MediaQuery.textScalerOf(context).scale(1);
    return stacked
        ? math.max(60, 32 + 22 * scale)
        : math.max(44, 16 + 22 * scale);
  }

  @override
  Widget build(BuildContext context) {
    final String? launch = launchLabel;
    final VoidCallback? onLaunch = this.onLaunch;
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.arrowRight): NextFocusIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): PreviousFocusIntent(),
      },
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final bool stacked =
              this.stacked ??
              stacks(
                context,
                width: constraints.maxWidth,
                count: actions.length,
              );
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap,
            children: <Widget>[
              if (launch != null && onLaunch != null)
                ConstrainedBox(
                  constraints: BoxConstraints(minHeight: heightOf(context)),
                  child: _ItemQuickButton(
                    key: const ValueKey<String>('item_menu_launch'),
                    icon: FushiIcons.play,
                    label: launch,
                    onPressed: onLaunch,
                    filled: true,
                    labelLines: 1,
                  ),
                ),
              if (actions.isNotEmpty)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: gap,
                    children: <Widget>[
                      for (final DialogAction action in actions)
                        Expanded(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: heightOf(context, stacked: stacked),
                            ),
                            child: _ItemQuickButton(
                              icon: action.icon,
                              label: action.label,
                              onPressed: action.onPressed,
                              selected: action.selected,
                              stacked: stacked,
                              labelLines: labelLines,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ItemQuickButton extends StatelessWidget {
  const _ItemQuickButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.labelLines,
    this.filled = false,
    this.selected = false,
    this.stacked = false,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final int labelLines;

  /// 主动作：主色实心。Apple 菜单里不着强调色（iOS 菜单顶部那排动作的样式）。
  final bool filled;
  final bool selected;

  /// 图标在上、文字在下。
  final bool stacked;

  @override
  Widget build(BuildContext context) => FushiTooltip(
    message: label,
    child: FushiSkinSwitch(apple: _buildApple, material: _buildMaterial),
  );

  Widget _buildApple(BuildContext context) {
    final _ItemMenuFill fill = _ItemMenuFill.of(context);
    final Color color = FushiRoleColors.of(context).label;
    return FushiPlainButton(
      onPressed: onPressed,
      fill: selected ? fill.tileSelected : fill.tile,
      borderRadius: BorderRadius.all(Radius.circular(fill.tileRadius)),
      child: _semantics(
        button: false,
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: _content(context, icon: color, text: color),
        ),
      ),
    );
  }

  Widget _buildMaterial(BuildContext context) {
    final _ItemMenuFill fill = _ItemMenuFill.of(context);
    final FushiRoleColors colors = FushiRoleColors.of(context);
    return FushiPressScale(
      child: Material(
        color: filled
            ? colors.accent
            : (selected ? fill.tileSelected : fill.tile),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(fill.tileRadius)),
          side: filled ? BorderSide.none : fill.side,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          hoverColor: _ItemMenuStateLayer.hover(context),
          focusColor: _ItemMenuStateLayer.focus(context),
          child: _semantics(
            button: true,
            child: _content(
              context,
              icon: filled ? colors.onAccent : colors.accent,
              text: filled ? colors.onAccent : colors.label,
            ),
          ),
        ),
      ),
    );
  }

  Widget _semantics({required bool button, required Widget child}) => Semantics(
    button: button,
    selected: selected,
    label: label,
    excludeSemantics: true,
    child: child,
  );

  Widget _content(
    BuildContext context, {
    required Color icon,
    required Color text,
  }) {
    final TextTheme theme = Theme.of(context).textTheme;
    final Widget caption = Text(
      label,
      maxLines: labelLines,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style:
          ((stacked ? theme.labelMedium : theme.labelLarge) ??
                  const TextStyle())
              .copyWith(color: text, fontWeight: FontWeight.w700),
    );
    final Widget glyph = FushiIcon(
      this.icon,
      size: 20,
      color: icon,
      fill: filled || selected ? 1 : null,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: stacked
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              spacing: 3,
              children: <Widget>[glyph, caption],
            )
          : Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: <Widget>[
                glyph,
                Flexible(child: caption),
              ],
            ),
    );
  }
}

/// 悬停 / 聚焦的中性状态层：不铺主色调容器。
abstract final class _ItemMenuStateLayer {
  static Color hover(BuildContext context) =>
      FushiRoleColors.of(context).label.withValues(alpha: 0.06);

  static Color focus(BuildContext context) =>
      FushiRoleColors.of(context).label.withValues(alpha: 0.14);
}

/// 一行：按 [entry] 画普通动作、子菜单或删除项。
class _ItemMenuEntryRow extends StatelessWidget {
  const _ItemMenuEntryRow({
    required this.entry,
    required this.flyout,
    required this.opensWithArrow,
    required this.onOpenPage,
  });

  final _ItemMenuEntry entry;
  final bool flyout;
  final bool opensWithArrow;
  final _OpenItemMenuPage onOpenPage;

  @override
  Widget build(BuildContext context) {
    final DialogAction? action = entry.action;
    if (action != null) return _ItemActionRow(action: action);
    return _ItemSubmenuRow(
      key: ValueKey<String>(entry.key!),
      icon: entry.icon!,
      label: entry.label!,
      actions: entry.children,
      flyout: flyout,
      opensWithArrow: opensWithArrow,
      onOpenPage: onOpenPage,
    );
  }
}

/// 一个动作的行，按动作种类挑样子。
class _ItemActionRow extends StatelessWidget {
  const _ItemActionRow({required this.action});

  final DialogAction action;

  @override
  Widget build(BuildContext context) => switch (action) {
    final DialogToggleAction toggle => _ItemToggleRow(
      key: ValueKey<String>(toggle.label),
      action: toggle,
    ),
    final DialogWorkbenchAction workbench => _ItemWorkbenchRow(
      action: workbench,
    ),
    DialogDangerAction(enabled: false) => _ContextMenuDisabledRow(
      action: action as DialogDangerAction,
    ),
    _ => _ContextMenuRow(
      icon: action.icon,
      label: action.label,
      hint: action.subtitle,
      onPressed: action.onPressed,
      selected: action.selected,
      destructive: switch (action) {
        DialogDangerAction(:final bool muted) => !muted,
        _ => false,
      },
    ),
  };
}

/// 菜单、抽屉与面板共用的一行：图标 + 文字 + 行尾。Apple 走库的菜单行。
class _ContextMenuRow extends StatelessWidget {
  const _ContextMenuRow({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.trailing,
    this.selected = false,
    this.destructive = false,
    this.emphasized = false,
    this.focusNode,
    this.onHover,
    this.hint,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final Widget? trailing;

  /// 开着：行尾一个勾，不给整行上色。
  final bool selected;
  final bool destructive;
  final bool emphasized;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onHover;

  /// 补充说明：只进悬停提示与读屏。
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final Widget row = FushiSkinSwitch(
      apple: (BuildContext context) => MouseRegion(
        onEnter: (_) => onHover?.call(true),
        onExit: (_) => onHover?.call(false),
        child: fushiGlassMenuRow(
          context,
          icon: icon,
          label: label,
          onTap: onPressed,
          destructive: destructive,
          checked: selected,
          trailing: trailing,
        ),
      ),
      // 勾只是画出来的，读屏要另给选中态（Apple 的行由库给）。
      material: (BuildContext context) => selected
          ? Semantics(selected: true, child: _buildMaterial(context))
          : _buildMaterial(context),
    );
    final String? hint = this.hint;
    return hint == null ? row : FushiTooltip(message: hint, child: row);
  }

  Widget _buildMaterial(BuildContext context) {
    final ({double minHeight, bool accentIcons}) style = _ItemMenuRowStyle.of(
      context,
    );
    final FushiRoleColors colors = FushiRoleColors.of(context);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        focusNode: focusNode,
        onHover: onHover,
        onTap: onPressed,
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        hoverColor: _ItemMenuStateLayer.hover(context),
        focusColor: _ItemMenuStateLayer.focus(context),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: style.minHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: <Widget>[
                FushiIcon(
                  icon,
                  size: 20,
                  color: destructive
                      ? colors.destructive
                      : (style.accentIcons
                            ? colors.accent
                            : colors.secondaryLabel),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        (Theme.of(context).textTheme.bodyMedium ??
                                const TextStyle())
                            .copyWith(
                              color: destructive
                                  ? colors.destructive
                                  : colors.label,
                              fontWeight: emphasized
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                  ),
                ),
                if (selected && trailing == null)
                  FushiIcon(FushiIcons.check, size: 18, color: colors.accent),
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: 8),
                  trailing!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 工作台入口：普通一行 + 行尾箭头。状态先取同步给的 [DialogAction.subtitle]，
/// [DialogWorkbenchAction.loadStatus] 回来后换成真实进度，写进悬停提示与读屏。
class _ItemWorkbenchRow extends StatefulWidget {
  const _ItemWorkbenchRow({required this.action});

  final DialogWorkbenchAction action;

  @override
  State<_ItemWorkbenchRow> createState() => _ItemWorkbenchRowState();
}

class _ItemWorkbenchRowState extends State<_ItemWorkbenchRow> {
  String? _status;

  @override
  void initState() {
    super.initState();
    _status = widget.action.subtitle;
    final Future<String?> Function()? load = widget.action.loadStatus;
    if (load != null) unawaited(_load(load));
  }

  Future<void> _load(Future<String?> Function() load) async {
    final String? status;
    try {
      status = await load();
    } on Object catch (error, stack) {
      // 状态只是补充说明：读不到就保留同步文案，但要留痕，不静默。
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'item menu',
          context: ErrorDescription('loading workbench status'),
        ),
      );
      return;
    }
    if (status != null && mounted) setState(() => _status = status);
  }

  @override
  Widget build(BuildContext context) => _ContextMenuRow(
    key: const ValueKey<String>('item_menu_workbench'),
    icon: widget.action.icon,
    label: widget.action.label,
    // 没有状态时提示就是名称本身：状态异步回来不增减外层，行的按压与焦点不断。
    hint: _status ?? widget.action.label,
    onPressed: widget.action.onPressed,
    trailing: const _ItemMenuChevron(),
  );
}

class _ItemMenuChevron extends StatelessWidget {
  const _ItemMenuChevron();

  @override
  Widget build(BuildContext context) => FushiIcon(
    FushiIcons.chevronRight,
    size: 18,
    color: FushiRoleColors.of(context).menuChevron,
  );
}

/// 开关行（私密 / NSFW）：打开时读当前有效状态，点一下直接拨动并落库，菜单
/// 不关；状态来自继承（合集 / 来源库）拨不掉时，点行打开完整的说明对话框。
class _ItemToggleRow extends StatefulWidget {
  const _ItemToggleRow({required this.action, super.key});

  final DialogToggleAction action;

  @override
  State<_ItemToggleRow> createState() => _ItemToggleRowState();
}

class _ItemToggleRowState extends State<_ItemToggleRow> {
  ItemMenuToggleState? _state;
  bool _writing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final ItemMenuToggleState state;
    try {
      state = await widget.action.loadState();
    } on Object catch (error, stack) {
      // 读不到当前状态：开关保持未知（不可拨），点行改走完整对话框（它会明示
      // 读取失败并给重试）。
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'item menu',
          context: ErrorDescription('loading ${widget.action.label} state'),
        ),
      );
      return;
    }
    if (mounted) setState(() => _state = state);
  }

  Future<void> _toggle() async {
    final ItemMenuToggleState? state = _state;
    if (state == null || state.locked) {
      widget.action.onPressed();
      return;
    }
    if (_writing) return;
    final bool next = !state.value;
    setState(() {
      _writing = true;
      _state = (value: next, locked: false);
    });
    try {
      await widget.action.onChanged(next);
    } on Object {
      // 写失败：onChanged 自己给了错误提示，这里把开关拨回去。
      if (mounted) setState(() => _state = state);
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ItemMenuToggleState? state = _state;
    final bool on = state?.value ?? false;
    return FushiSkinSwitch(
      // iOS 菜单的开关项：行首 ✓ 表示开着，不放开关控件。
      apple: (BuildContext context) => fushiGlassMenuRow(
        context,
        key: ValueKey<String>('item_menu_toggle_${widget.action.label}'),
        icon: widget.action.icon,
        label: widget.action.label,
        checkColumn: true,
        checked: on,
        onTap: () => unawaited(_toggle()),
      ),
      material: (BuildContext context) {
        return Semantics(
          toggled: state == null ? null : on,
          child: _ContextMenuRow(
            icon: widget.action.icon,
            label: widget.action.label,
            onPressed: () => unawaited(_toggle()),
            trailing: ExcludeFocus(
              child: IgnorePointer(
                child: SizedBox(
                  height: 26,
                  child: FittedBox(
                    child: FushiSwitch(
                      key: ValueKey<String>(
                        'item_menu_toggle_${widget.action.label}',
                      ),
                      value: on,
                      onChanged: state == null || state.locked ? null : (_) {},
                    ),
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

/// 下钻页顶部的返回行。
class _ItemMenuBackRow extends StatelessWidget {
  const _ItemMenuBackRow({required this.title, required this.onPressed});

  final String title;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return _ContextMenuRow(
      key: const ValueKey<String>('item_menu_back'),
      icon: FushiIcons.chevronLeft,
      label: title,
      onPressed: onPressed,
      emphasized: true,
    );
  }
}

/// 子菜单行（「更多 ›」「编辑信息 ›」「排序 ›」、带子项的工作台）。
///
/// [flyout]：悬停、点按、Enter 或 → 打开紧贴本行的浮出二级菜单（右侧放不下时
/// 翻到左侧，纵向夹在屏幕内），焦点移进二级菜单首项；← / Esc 收起并把焦点还给
/// 本行。否则（抽屉、面板、窄窗口）点了在原处换页。
class _ItemSubmenuRow extends StatefulWidget {
  const _ItemSubmenuRow({
    required this.icon,
    required this.label,
    required this.actions,
    required this.flyout,
    required this.onOpenPage,
    this.opensWithArrow = true,
    super.key,
  });

  final IconData icon;
  final String label;
  final List<DialogAction> actions;
  final bool flyout;
  final _OpenItemMenuPage onOpenPage;

  /// → 也打开它。两列卡片里 → 要留给左右移动。
  final bool opensWithArrow;

  @override
  State<_ItemSubmenuRow> createState() => _ItemSubmenuRowState();
}

class _ItemSubmenuRowState extends State<_ItemSubmenuRow> {
  final OverlayPortalController _portal = OverlayPortalController();
  late final FocusNode _rowFocus = FocusNode(
    debugLabel: 'item_menu_submenu_row ${widget.label}',
  );
  final FocusScopeNode _menuScope = FocusScopeNode(
    debugLabel: 'item_menu_submenu',
  );
  bool _hoverRow = false;
  bool _hoverMenu = false;

  static const double _width = 248;

  /// 二级菜单与本行的水平间隙。这条缝算在二级菜单的悬停区里（见
  /// [_buildPositionedSubmenu] 里包住二级菜单的 [MouseRegion]），指针从行横移到二级菜单全程至少落在其中一块上。
  static const double _gap = 4;

  /// 二级菜单的内边距：首项与本行顶边对齐，所以整体上提这么多。
  static const double _padding = 6;

  @override
  void dispose() {
    _rowFocus.dispose();
    _menuScope.dispose();
    super.dispose();
  }

  void _activate() {
    if (!widget.flyout) {
      widget.onOpenPage(widget.label, widget.actions, _rowFocus);
      return;
    }
    _open(focusFirst: true);
  }

  void _open({bool focusFirst = false}) {
    if (!_portal.isShowing) setState(_portal.show);
    if (focusFirst) {
      // 二级菜单这一帧才挂进 Overlay：等它建好再把焦点移进去。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _menuScope.requestFocus();
        _menuScope.nextFocus();
      });
    }
  }

  void _close({bool refocusRow = false}) {
    if (_portal.isShowing) setState(_portal.hide);
    if (refocusRow) _rowFocus.requestFocus();
  }

  void _syncHover() {
    // 行与二级菜单的悬停区首尾相接（缝归二级菜单），但同一次指针移动里「离开行」
    // 与「进入二级菜单」是先后两个回调：等这一帧的进出事件都到齐再判。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_hoverRow || _hoverMenu) {
        _open();
      } else if (!_menuScope.hasFocus) {
        _close();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _onHoverRow(bool hovering) {
    if (!widget.flyout) return;
    _hoverRow = hovering;
    _syncHover();
  }

  /// 本行在 Overlay 坐标系里的矩形（二级菜单据此定位）。
  Rect? _rowRect(BuildContext overlayContext) {
    final RenderObject? row = context.findRenderObject();
    final RenderObject? overlay = Overlay.of(
      context,
    ).context.findRenderObject();
    if (row is! RenderBox || !row.hasSize || overlay is! RenderBox) {
      return null;
    }
    return row.localToGlobal(Offset.zero, ancestor: overlay) & row.size;
  }

  @override
  Widget build(BuildContext context) {
    final Widget anchored = Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        if (widget.opensWithArrow)
          const SingleActivator(LogicalKeyboardKey.arrowRight):
              const ActivateIntent(),
      },
      child: _ContextMenuRow(
        icon: widget.icon,
        label: widget.label,
        focusNode: _rowFocus,
        onPressed: _activate,
        onHover: _onHoverRow,
        trailing: const _ItemMenuChevron(),
      ),
    );
    if (!widget.flyout) return anchored;
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (BuildContext overlayContext) {
        final Rect? rect = _rowRect(overlayContext);
        if (rect == null) return const SizedBox.shrink();
        final EdgeInsets safe = MediaQuery.paddingOf(overlayContext);
        return LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) =>
              _buildPositionedSubmenu(
                overlayContext,
                rect,
                safe,
                _SubmenuLayout.opensLeft(
                  row: rect,
                  overlay: constraints.biggest,
                  padding: safe,
                  width: _width + _gap,
                ),
              ),
        );
      },
      child: anchored,
    );
  }

  /// 按 [flip] 摆好的二级菜单（含悬停区与键盘导航）。
  Widget _buildPositionedSubmenu(
    BuildContext overlayContext,
    Rect rect,
    EdgeInsets safe,
    bool flip,
  ) {
    return CustomSingleChildLayout(
      delegate: _SubmenuLayout(
        row: rect,
        padding: safe,
        flip: flip,
        inset: _padding,
      ),
      // 二级菜单离本行留 [_gap] 的缝，但这条缝必须仍是二级菜单的悬停区：缝若
      // 落在悬停区外，指针横移时只要有一次事件落进缝里，行与二级菜单就都判为
      // 未悬停，二级菜单被收起、再也移不进去（反馈 iEhadpzweB，BUG-4926）。
      // 所以缝做成二级菜单 [MouseRegion] 里朝向本行的透明内边距，定位时二级
      // 菜单与本行首尾相接。
      child: MouseRegion(
        hitTestBehavior: HitTestBehavior.opaque,
        onEnter: (_) {
          _hoverMenu = true;
          _syncHover();
        },
        onExit: (_) {
          _hoverMenu = false;
          _syncHover();
        },
        child: Shortcuts(
          shortcuts: const <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.arrowDown): NextFocusIntent(),
            SingleActivator(LogicalKeyboardKey.arrowUp): PreviousFocusIntent(),
            SingleActivator(LogicalKeyboardKey.arrowLeft): DismissIntent(),
            SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
          },
          child: Actions(
            actions: <Type, Action<Intent>>{
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (DismissIntent intent) {
                  _close(refocusRow: true);
                  return null;
                },
              ),
            },
            child: Padding(
              padding: EdgeInsets.only(
                left: flip ? 0 : _gap,
                right: flip ? _gap : 0,
              ),
              child: FocusScope(
                node: _menuScope,
                child: _buildSubmenu(overlayContext),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSubmenu(BuildContext context) {
    return SizedBox(
      key: ValueKey<String>('item_menu_submenu_${widget.label}'),
      width: _width,
      child: _ItemMenuSurface(
        child: SingleChildScrollView(
          child: FushiEntranceScope(
            child: Padding(
              padding: const EdgeInsets.all(_padding),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (int i = 0; i < widget.actions.length; i++)
                    FushiStaggeredEntrance(
                      index: i,
                      child: _ItemActionRow(action: widget.actions[i]),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 二级菜单定位：默认贴在本行右侧、首项与本行顶边对齐；右侧放不下翻到左侧
/// （[opensLeft]）；纵向夹在屏幕安全区内（放不下时整体上移，而不是伸出屏幕外），
/// 高度上限是安全区高度（极端情况下二级菜单自己滚动）。子节点与本行首尾相接，
/// 视觉上的缝由子节点自己朝向本行的内边距给出（缝要算进二级菜单的悬停区）。
class _SubmenuLayout extends SingleChildLayoutDelegate {
  const _SubmenuLayout({
    required this.row,
    required this.padding,
    required this.flip,
    required this.inset,
  });

  final Rect row;
  final EdgeInsets padding;

  /// 翻到本行左侧（由 [opensLeft] 判定）。
  final bool flip;
  final double inset;

  static const double _margin = 8;

  /// 宽 [width]（含缝）的二级菜单贴本行右侧放不下、要翻到左侧时为真。
  static bool opensLeft({
    required Rect row,
    required Size overlay,
    required EdgeInsets padding,
    required double width,
  }) => row.right + width > overlay.width - padding.right - _margin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final double height =
        constraints.maxHeight - padding.vertical - _margin * 2;
    return BoxConstraints(maxHeight: math.max(0, height));
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double left = padding.left + _margin;
    final double top = padding.top + _margin;
    final double bottom = size.height - padding.bottom - _margin;
    final double x = flip
        ? math.max(left, row.left - childSize.width)
        : row.right;
    final double y = (row.top - inset).clamp(
      top,
      math.max(top, bottom - childSize.height),
    );
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_SubmenuLayout oldDelegate) =>
      row != oldDelegate.row ||
      padding != oldDelegate.padding ||
      flip != oldDelegate.flip;
}
