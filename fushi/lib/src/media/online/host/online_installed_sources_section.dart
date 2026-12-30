import 'dart:async';

import 'package:flutter/rendering.dart' show SliverConstraints;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/online/host/online_host_load_error_notice.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiSearchFieldSize;
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 已装在线源列表一行的上下文：在本组（置顶组 / 其余组，含不靠宿主的行）里的显示位置、能不能排，
/// 以及菜单「上移 / 下移」要调用的回调（不可挪时为 null）。
@immutable
class InstalledSourceRowSlot {
  const InstalledSourceRowSlot({
    required this.index,
    required this.count,
    required this.reorderable,
    required this.moveUp,
    required this.moveDown,
  });

  final int index;
  final int count;

  /// 当前是真实顺序（没在搜索 / 筛选）：菜单才出「上移 / 下移」。
  final bool reorderable;
  final VoidCallback? moveUp;
  final VoidCallback? moveDown;

  /// 菜单里的「上移 / 下移」两项（[reorderable] 为 false 时为空）。两种宿主同一
  /// 位置、同一文案。
  List<FushiFlatMenuAction> get moveActions => <FushiFlatMenuAction>[
    if (reorderable) ...<FushiFlatMenuAction>[
      FushiFlatMenuAction(
        label: t.mihon_source_move_up,
        icon: FushiIcons.expandLess,
        onTap: moveUp,
      ),
      FushiFlatMenuAction(
        label: t.mihon_source_move_down,
        icon: FushiIcons.expandMore,
        onTap: moveDown,
      ),
    ],
  ];
}

/// 排在「其他」最前、不靠扩展宿主的来源（漫画：用户填了地址的 Mokuro 目录）。它不在扩展宿主里，不能置顶 / 拖排，
/// 但同样参与搜索与状态 / 语言筛选。
@immutable
class BuiltinOnlineSource {
  const BuiltinOnlineSource({
    required this.name,
    required this.language,
    required this.enabled,
    required this.builder,
  });

  final String name;
  final String language;
  final bool enabled;
  final InstalledBuiltinRowBuilder builder;
}

/// 列表级的一个动作（「按下载量排序」）：宽屏是分组标题行尾的文字，窄屏在搜索框尾。
@immutable
class InstalledSourcesAction {
  const InstalledSourcesAction({
    required this.key,
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final Key key;
  final String label;
  final IconData icon;
  final VoidCallback onTap;
}

/// 已装在线源列表的宿主描述：宿主只回答「有哪些行、行长什么样、怎么排」，
/// 搜索 / 状态与语言筛选 / 置顶分组 / 乐观拖拽重排 / 上移下移 / 空态 / 读失败态
/// 这些列表机制全在 [OnlineInstalledSourcesSection] 里只写一份（以前 Mihon 与
/// LNReader 各一份，HBK-AUDIT-016 的乐观排序修复、BUG-4364 的懒建都要两边各改）。
///
/// [T] 是宿主的一个源（启停 / 置顶 / 排序的单位），[G] 是显示的一行（Mihon 把
/// 同扩展同名的多语言源合成一行；LNReader 一个插件一行，`G == T`）。
@immutable
class InstalledSourcesSpec<T, G> {
  const InstalledSourcesSpec({
    required this.keyPrefix,
    required this.rows,
    required this.keyOf,
    required this.isPinned,
    required this.isEnabled,
    required this.languageOf,
    required this.searchTermsOf,
    required this.group,
    required this.membersOf,
    required this.reorder,
    required this.rowBuilder,
    required this.emptyIcon,
    this.emptyLabel,
  });

  /// 键前缀（`mihon` / `novel`）：搜索框、分组、空态按钮的 key 都由它派生。
  final String keyPrefix;

  /// 宿主当前顺序的全部源（置顶在前）。
  final List<T> Function() rows;
  final String Function(T source) keyOf;
  final bool Function(T source) isPinned;
  final bool Function(T source) isEnabled;
  final String Function(T source) languageOf;

  /// 搜索可匹配的字段（走全应用统一的归一化，不用裸 contains）。
  final List<String> Function(T source) searchTermsOf;

  /// 把（筛过的）源合成显示行，保持先后顺序。
  final List<G> Function(List<T> sources) group;
  final List<T> Function(G row) membersOf;

  /// 把完整新顺序（置顶组在前）批量回写。
  final Future<void> Function(List<T> ordered) reorder;

  final Widget Function(
    BuildContext context,
    G row,
    InstalledSourceRowSlot slot,
  )
  rowBuilder;

  /// 一个源都没有时的提示；null 不提示（有不靠宿主的行时列表不算空）。
  final String? emptyLabel;
  final IconData emptyIcon;
}

/// 已装在线源列表（漫画 / 视频 / 小说共用），**返回 sliver**。
///
/// 顶部一行搜索框 + 状态 / 语言下拉 + 「搜全部来源」（窄屏筛选收进面板）；置顶源单独
/// 成组排在上方，不靠宿主的源（[builtins]）排在「其他」最前，两组各自组内可拖拽重排（筛选中
/// 不可拖）。宿主的 [OnlineSourceHost.attention] 变了也重建：要登录 / 要验证直接写在行上。
///读盘中显示骨架，读失败显示 [OnlineHostLoadErrorNotice]。
///
/// 与设计系统无关：只组合已分 M3E / Cupertino 两套的公共组件
/// （[InstalledSourcesGroup]、[FushiSearchBar]、[FushiPlaceholderMessage]…），
/// 进场动效走 [FushiEntranceScope]。
class OnlineInstalledSourcesSection<T, G> extends StatefulWidget {
  const OnlineInstalledSourcesSection({
    required this.host,
    required this.spec,
    super.key,
    this.builtins = const <BuiltinOnlineSource>[],
    this.action,
    this.onSearchAll,
    this.onBrowseExtensions,
  });

  final OnlineSourceHost<Object?, Object?> host;
  final InstalledSourcesSpec<T, G> spec;
  final List<BuiltinOnlineSource> builtins;
  final InstalledSourcesAction? action;

  /// 「搜全部来源」；null 不画。
  final VoidCallback? onSearchAll;

  /// 空态上「浏览扩展」按钮的去向；null 不画按钮。
  final VoidCallback? onBrowseExtensions;

  @override
  State<OnlineInstalledSourcesSection<T, G>> createState() =>
      _OnlineInstalledSourcesSectionState<T, G>();
}

class _OnlineInstalledSourcesSectionState<T, G>
    extends State<OnlineInstalledSourcesSection<T, G>>
    with StateResourceScope<OnlineInstalledSourcesSection<T, G>> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  /// 状态 / 语言筛选（只影响显示）。
  OnlineSourceStatusFilter _status = OnlineSourceStatusFilter.all;
  String? _language;

  /// 拖拽落点后、回写完成前的乐观顺序（[InstalledSourcesSpec.keyOf]）；null =
  /// 用宿主的。
  List<String>? _pendingOrder;

  /// 每次提交排序意图 +1：只有最新一次意图结束时才撤掉乐观顺序
  /// （HBK-AUDIT-016：先前的保存先完成时不能把显示弹回中间态）。
  int _reorderGeneration = 0;

  /// 宿主本地状态读完之前列表恒空：显示骨架而不是空态。
  bool _ready = false;

  InstalledSourcesSpec<T, G> get _spec => widget.spec;

  @override
  void initState() {
    super.initState();
    listenTo(widget.host, _changed, slot: #host);
    listenTo(widget.host.attention, _changed, slot: #attention);
    _awaitReady();
  }

  void _awaitReady() {
    // 宿主早已就绪（再次进页、AppModel 早早建好的宿主）：同步定下来，不闪骨架。
    if (widget.host.isLocalReady) {
      _ready = true;
      return;
    }
    // 读失败照样结束骨架：错误由宿主自己记（loadError / 错误日志），这里只管
    // 「不再显示加载中」。
    unawaited(
      widget.host
          .ensureLocalReady()
          .then<void>((_) {}, onError: (Object _) {})
          .whenComplete(() {
            if (mounted) setState(() => _ready = true);
          }),
    );
  }

  @override
  void didUpdateWidget(covariant OnlineInstalledSourcesSection<T, G> old) {
    super.didUpdateWidget(old);
    if (identical(old.host, widget.host)) return;
    listenTo(widget.host, _changed, slot: #host);
    listenTo(widget.host.attention, _changed, slot: #attention);
    _ready = false;
    _awaitReady();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _showError(Object error, StackTrace stack) {
    if (!mounted) return;
    FushiToast.show(
      msg: describeOnlineSourceError(
        error,
        logTag: 'OnlineInstalledSources.${_spec.keyPrefix}',
        stackTrace: stack,
      ),
      severity: ToastSeverity.error,
    );
  }

  /// 当前显示用的完整顺序：拖拽落点后、宿主回写完成前先按用户排出的顺序显示
  /// （避免松手后先弹回旧序再跳到新序）。
  List<T> _ordered() {
    final List<T> rows = _spec.rows();
    final List<String>? pending = _pendingOrder;
    if (pending == null) return rows;
    final Map<String, T> byKey = <String, T>{
      for (final T row in rows) _spec.keyOf(row): row,
    };
    final Set<String> listed = pending.toSet();
    return <T>[
      for (final String key in pending)
        if (byKey[key] case final T row) row,
      for (final T row in rows)
        if (!listed.contains(_spec.keyOf(row))) row,
    ];
  }

  /// 把一组（置顶组 / 其余组）的新顺序拼回完整列表（置顶组在前）并批量回写。
  /// 合成一行的源按成员原顺序整体挪动。
  Future<void> _reorderGroup(List<G> rows, {required bool pinned}) async {
    final List<T> group = <T>[
      for (final G row in rows) ..._spec.membersOf(row),
    ];
    final List<T> others = <T>[
      for (final T source in _ordered())
        if (_spec.isPinned(source) != pinned) source,
    ];
    final List<T> full = pinned
        ? <T>[...group, ...others]
        : <T>[...others, ...group];
    final int generation = ++_reorderGeneration;
    setState(() {
      _pendingOrder = <String>[
        for (final T source in full) _spec.keyOf(source),
      ];
    });
    try {
      await _spec.reorder(full);
    } on Object catch (error, stack) {
      _showError(error, stack);
    } finally {
      if (mounted && generation == _reorderGeneration) {
        setState(() => _pendingOrder = null);
      }
    }
  }

  /// 菜单里的「上移 / 下移」：与拖拽同一条回写路径，只在本组内挪一格。
  Future<void> _moveWithinGroup(List<G> group, int index, int delta) async {
    final int target = index + delta;
    if (index < 0 || target < 0 || target >= group.length) return;
    final List<G> reordered = List<G>.of(group);
    final G moved = reordered.removeAt(index);
    reordered.insert(target, moved);
    await _reorderGroup(
      reordered,
      pinned: _spec.isPinned(_spec.membersOf(moved).first),
    );
  }

  bool get _narrowed =>
      _searchQuery.trim().isNotEmpty ||
      _status != OnlineSourceStatusFilter.all ||
      _language != null;

  List<T> _visible(List<T> rows) =>
      filterByMediaSearch<T>(rows, _searchQuery, _spec.searchTermsOf)
          .where(
            (T source) => matchesOnlineSourceFilter(
              enabled: _spec.isEnabled(source),
              language: _spec.languageOf(source),
              status: _status,
              languageFilter: _language,
            ),
          )
          .toList();

  /// 搜索框 + 筛选 + 「搜全部来源」。
  Widget _buildToolbar(List<String> languages, {required bool hasSources}) {
    final InstalledSourcesAction? action = widget.action;
    final VoidCallback? searchAll = widget.onSearchAll;
    final Key searchAllKey = ValueKey<String>(
      '${_spec.keyPrefix}_sources_search_all',
    );
    String? language;
    for (final String value in languages) {
      if (value.toLowerCase() == _language?.toLowerCase()) language = value;
    }
    return FushiFilterToolbar(
      filterButtonKey: const ValueKey<String>('online_sources_filters'),
      searchBuilder: (List<Widget> trailing) => FushiSearchBar(
        fieldKey: ValueKey<String>('${_spec.keyPrefix}_sources_search_field'),
        size: FushiSearchFieldSize.page,
        controller: _searchController,
        hintText: t.online_sources_search_hint,
        trailing: trailing,
        onQueryChanged: (String value) => setState(() => _searchQuery = value),
      ),
      filters: <FushiInlineFilter>[
        if (hasSources)
          FushiInlineFilter(
            key: const ValueKey<String>('online_sources_filter_status'),
            title: t.browse_rail_status,
            allLabel: t.online_sources_filter_all,
            allKey: const ValueKey<String>('online_sources_filter_all'),
            options: <FushiInlineFilterOption>[
              FushiInlineFilterOption(
                key: const ValueKey<String>('online_sources_filter_enabled'),
                value: OnlineSourceStatusFilter.enabled.name,
                label: t.online_sources_filter_enabled,
              ),
              FushiInlineFilterOption(
                key: const ValueKey<String>('online_sources_filter_disabled'),
                value: OnlineSourceStatusFilter.disabled.name,
                label: t.online_sources_filter_disabled,
              ),
            ],
            value: _status == OnlineSourceStatusFilter.all
                ? null
                : _status.name,
            onChanged: (String? value) => setState(
              () => _status = value == null
                  ? OnlineSourceStatusFilter.all
                  : OnlineSourceStatusFilter.values.byName(value),
            ),
          ),
        // 只有一种语言时筛语言没有意义。
        if (languages.length > 1)
          FushiInlineFilter(
            key: const ValueKey<String>('online_sources_filter_language'),
            title: t.mihon_extension_language_filter,
            allLabel: t.mihon_extension_language_all,
            allKey: const ValueKey<String>('online_sources_filter_lang_all'),
            options: <FushiInlineFilterOption>[
              for (final String value in languages)
                FushiInlineFilterOption(
                  key: ValueKey<String>(
                    'online_sources_filter_lang_${value.toLowerCase()}',
                  ),
                  value: value,
                  label: onlineSourceLanguageLabel(value),
                ),
            ],
            value: language,
            onChanged: (String? value) => setState(() => _language = value),
          ),
      ],
      trailing: <Widget>[
        if (searchAll != null)
          SizedBox(
            height: kFushiFlatToolbarHeight,
            child: FushiFilledButton.tonalIcon(
              key: searchAllKey,
              onPressed: searchAll,
              icon: const FushiIcon(FushiIcons.travelExplore, size: 20),
              label: Text(t.manga_global_search_title),
            ),
          ),
      ],
      compactTrailing: <Widget>[
        if (action != null && hasSources)
          FushiIconButton(
            key: action.key,
            icon: action.icon,
            size: 20,
            tooltip: action.label,
            onTap: action.onTap,
          ),
        if (searchAll != null)
          FushiIconButton(
            key: searchAllKey,
            icon: FushiIcons.travelExplore,
            size: 20,
            tooltip: t.manga_global_search_title,
            onTap: searchAll,
          ),
      ],
    );
  }

  InstalledSourceRowBuilder<G> _rowBuilder(
    List<G> group, {
    required bool reorderable,
  }) =>
      (BuildContext context, G row, int index, InstalledRowPlace place) =>
          _spec.rowBuilder(
            context,
            row,
            InstalledSourceRowSlot(
              index: place.index,
              count: place.count,
              reorderable: reorderable,
              moveUp: index == 0
                  ? null
                  : () => unawaited(_moveWithinGroup(group, index, -1)),
              moveDown: index == group.length - 1
                  ? null
                  : () => unawaited(_moveWithinGroup(group, index, 1)),
            ),
          );

  String _groupKey(G row) => _spec.keyOf(_spec.membersOf(row).first);

  bool _builtinVisible(BuiltinOnlineSource source) =>
      matchesOnlineSourceFilter(
        enabled: source.enabled,
        language: source.language,
        status: _status,
        languageFilter: _language,
      ) &&
      filterByMediaSearch<BuiltinOnlineSource>(
        <BuiltinOnlineSource>[source],
        _searchQuery,
        (BuiltinOnlineSource source) => <String>[source.name, source.language],
      ).isNotEmpty;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (BuildContext context, SliverConstraints constraints) =>
        _buildSection(context, narrow: constraints.crossAxisExtent < 560),
  );

  Widget _buildSection(BuildContext context, {required bool narrow}) {
    final String prefix = _spec.keyPrefix;
    final List<T> all = _ordered();
    final bool narrowed = _narrowed;
    final List<T> pinnedAll = <T>[
      for (final T source in all)
        if (_spec.isPinned(source)) source,
    ];
    final List<T> restAll = <T>[
      for (final T source in all)
        if (!_spec.isPinned(source)) source,
    ];
    // 先筛后合：语言筛选只留匹配的语言版本。
    final List<G> pinned = _spec.group(
      narrowed ? _visible(pinnedAll) : pinnedAll,
    );
    final List<G> rest = _spec.group(narrowed ? _visible(restAll) : restAll);
    final List<BuiltinOnlineSource> builtins = <BuiltinOnlineSource>[
      for (final BuiltinOnlineSource source in widget.builtins)
        if (_builtinVisible(source)) source,
    ];
    // 筛选后的顺序不是真实顺序：不可拖、菜单里不出上移 / 下移。
    final bool reorderable = !narrowed;
    final List<String> languages = onlineSourceLanguages(<String>[
      for (final BuiltinOnlineSource source in widget.builtins) source.language,
      for (final T source in all) _spec.languageOf(source),
    ]);
    final bool hasSources = all.isNotEmpty || widget.builtins.isNotEmpty;
    final String? emptyLabel = _spec.emptyLabel;
    final InstalledSourcesAction? action = widget.action;
    final List<FushiFlatHeaderAction> headerActions = <FushiFlatHeaderAction>[
      if (action != null && all.length > 1)
        FushiFlatHeaderAction(
          key: action.key,
          label: action.label,
          onTap: action.onTap,
        ),
    ];
    final bool emptyResult =
        narrowed &&
        hasSources &&
        pinned.isEmpty &&
        rest.isEmpty &&
        builtins.isEmpty;
    // 「其他」组：没有置顶时整段只有一组，除非有列表级动作要挂，否则不必再挂标题。
    final bool restHeader =
        !narrow && (pinned.isNotEmpty || headerActions.isNotEmpty);
    return FushiEntranceScope(
      replayKey: '${_status.name}|$_language|$_ready',
      child: SliverMainAxisGroup(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _buildToolbar(languages, hasSources: hasSources),
                if (narrowed && all.length > 1)
                  const OnlineSourcesReorderDisabledHint(),
                if (narrow || !(pinned.isNotEmpty || restHeader))
                  const SizedBox(height: 16),
              ],
            ),
          ),
          if (widget.host.loadError != null)
            // 没读出来：列表是空占位，不是「还没有源」。
            SliverToBoxAdapter(
              child: OnlineHostLoadErrorNotice(host: widget.host),
            )
          else if (all.isEmpty && !_ready)
            const SliverToBoxAdapter(child: InstalledSourcesSkeleton())
          else if (emptyResult)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: FushiPlaceholderMessage(
                  icon: FushiIcons.searchOff,
                  message: t.no_search_results,
                ),
              ),
            )
          else ...<Widget>[
            if (pinned.isNotEmpty)
              InstalledSourcesGroup<G>(
                key: ValueKey<String>('${prefix}_sources_pinned_group'),
                header: narrow
                    ? null
                    : FushiFlatGroupHeader(
                        title: t.online_sources_pinned_header,
                        note: reorderable && pinned.length > 1
                            ? t.music_queue_reorder
                            : null,
                        first: true,
                        actions: rest.isEmpty && builtins.isEmpty
                            ? headerActions
                            : const <FushiFlatHeaderAction>[],
                      ),
                items: pinned,
                keyOf: _groupKey,
                reorderable: reorderable,
                onReorder: (List<G> reordered) =>
                    unawaited(_reorderGroup(reordered, pinned: true)),
                rowBuilder: _rowBuilder(pinned, reorderable: reorderable),
              ),
            if (rest.isNotEmpty || builtins.isNotEmpty)
              InstalledSourcesGroup<G>(
                key: ValueKey<String>('${prefix}_sources_all_group'),
                header: restHeader
                    ? FushiFlatGroupHeader(
                        title: pinned.isEmpty
                            ? t.online_sources_all_header
                            : t.online_sources_rest_header,
                        first: pinned.isEmpty,
                        actions: headerActions,
                      )
                    : null,
                leading: <InstalledBuiltinRowBuilder>[
                  for (final BuiltinOnlineSource source in builtins)
                    source.builder,
                ],
                items: rest,
                keyOf: _groupKey,
                reorderable: reorderable,
                entranceOffset: pinned.length,
                onReorder: (List<G> reordered) =>
                    unawaited(_reorderGroup(reordered, pinned: false)),
                rowBuilder: _rowBuilder(rest, reorderable: reorderable),
              ),
            // 一个扩展来源都没有：有不靠宿主的行时照样告诉用户去哪装更多。
            if (all.isEmpty && emptyLabel != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: FushiPlaceholderMessage(
                    icon: _spec.emptyIcon,
                    message: t.online_sources_empty_title,
                    detail: emptyLabel,
                    detailMaxLines: null,
                    action: switch (widget.onBrowseExtensions) {
                      final VoidCallback onTap => FushiFilledButton.icon(
                        key: ValueKey<String>(
                          '${prefix}_sources_browse_extensions',
                        ),
                        onPressed: onTap,
                        icon: const FushiIcon(FushiIcons.browserExtension),
                        label: Text(t.online_sources_browse_extensions),
                      ),
                      null => null,
                    },
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
