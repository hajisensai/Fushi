import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/online/host/online_host_load_error_notice.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 已装在线源列表一行的上下文：在本组（置顶组 / 其余组）里的位置、能不能拖 / 排，
/// 以及菜单「上移 / 下移」要调用的回调（不可挪时为 null）。
@immutable
class InstalledSourceRowSlot {
  const InstalledSourceRowSlot({
    required this.index,
    required this.count,
    required this.reorderable,
    required this.dragEnabled,
    required this.moveUp,
    required this.moveDown,
  });

  final int index;
  final int count;

  /// 当前是真实顺序（没在搜索 / 筛选）：菜单才出「上移 / 下移」。
  final bool reorderable;
  final bool dragEnabled;
  final VoidCallback? moveUp;
  final VoidCallback? moveDown;

  /// 菜单里的「上移 / 下移」两项（[reorderable] 为 false 时为空）。两种宿主同一
  /// 位置、同一文案。
  List<OnlineSourceMenuAction> get moveActions => <OnlineSourceMenuAction>[
    if (reorderable) ...<OnlineSourceMenuAction>[
      OnlineSourceMenuAction(
        label: t.mihon_source_move_up,
        icon: FushiIcons.expandLess,
        onTap: moveUp,
      ),
      OnlineSourceMenuAction(
        label: t.mihon_source_move_down,
        icon: FushiIcons.expandMore,
        onTap: moveDown,
      ),
    ],
  ];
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

  /// 一个源都没有时的提示；null 不提示（有内置行的域列表不算空）。
  final String? emptyLabel;
  final IconData emptyIcon;
}

/// 已装在线源列表（漫画 / 视频 / 小说共用），**返回 sliver**。
///
/// 顶部一条搜索框（行尾可挂 [searchTrailing]）+ 状态 / 语言筛选 chip，[leading]
/// 是排在宿主源之前的内置行；置顶源单独成组排在上方，两组各自组内可拖拽重排
/// （筛选中不可拖）。读盘中显示骨架，读失败显示 [OnlineHostLoadErrorNotice]。
///
/// 与设计系统无关：只组合已分 M3E / Cupertino 两套的公共组件
/// （[InstalledSourcesGroup]、[FushiSearchBar]、[FushiPlaceholderMessage]…），
/// 进场动效走 [FushiEntranceScope]。
class OnlineInstalledSourcesSection<T, G> extends StatefulWidget {
  const OnlineInstalledSourcesSection({
    required this.host,
    required this.spec,
    super.key,
    this.leading = const <Widget>[],
    this.searchTrailing = const <Widget>[],
    this.onBrowseExtensions,
  });

  final OnlineSourceHost<Object?, Object?> host;
  final InstalledSourcesSpec<T, G> spec;
  final List<Widget> leading;
  final List<Widget> searchTrailing;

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

  Widget _buildSearchRow() {
    final Widget field = FushiSearchBar(
      fieldKey: ValueKey<String>('${_spec.keyPrefix}_sources_search_field'),
      controller: _searchController,
      hintText: t.mihon_sources_search_hint,
      onQueryChanged: (String value) => setState(() => _searchQuery = value),
    );
    if (widget.searchTrailing.isEmpty) return field;
    return Row(
      children: <Widget>[
        Expanded(child: field),
        for (final Widget trailing in widget.searchTrailing) ...<Widget>[
          const SizedBox(width: 8),
          trailing,
        ],
      ],
    );
  }

  InstalledSourceRowBuilder<G> _rowBuilder(
    List<G> group, {
    required bool reorderable,
  }) =>
      (BuildContext context, G row, int index, int count, bool dragEnabled) =>
          _spec.rowBuilder(
            context,
            row,
            InstalledSourceRowSlot(
              index: index,
              count: count,
              reorderable: reorderable,
              dragEnabled: dragEnabled,
              moveUp: index == 0
                  ? null
                  : () => unawaited(_moveWithinGroup(group, index, -1)),
              moveDown: index == count - 1
                  ? null
                  : () => unawaited(_moveWithinGroup(group, index, 1)),
            ),
          );

  String _groupKey(G row) => _spec.keyOf(_spec.membersOf(row).first);

  @override
  Widget build(BuildContext context) {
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
    // 筛选后的顺序不是真实顺序：不可拖、菜单里不出上移 / 下移。
    final bool reorderable = !narrowed;
    final List<String> languages = onlineSourceLanguages(
      all.map(_spec.languageOf),
    );
    final String? emptyLabel = _spec.emptyLabel;
    // 无置顶且没有内置行时整段只有一组，不必再挂「全部来源」小标题。
    final bool showAllHeader = pinned.isNotEmpty || widget.leading.isNotEmpty;
    return FushiEntranceScope(
      replayKey: '${_status.name}|$_language|$_ready',
      child: SliverMainAxisGroup(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _buildSearchRow(),
                if (all.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  OnlineSourcesFilterBar(
                    status: _status,
                    language: _language,
                    languages: languages,
                    onChanged:
                        (OnlineSourceStatusFilter status, String? language) =>
                            setState(() {
                              _status = status;
                              _language = language;
                            }),
                  ),
                  if (narrowed && all.length > 1)
                    const OnlineSourcesReorderDisabledHint(),
                ],
                const SizedBox(height: 12),
                ...widget.leading,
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
          else if (all.isEmpty && emptyLabel != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: FushiPlaceholderMessage(
                  icon: _spec.emptyIcon,
                  message: emptyLabel,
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
            )
          else if (narrowed && all.isNotEmpty && pinned.isEmpty && rest.isEmpty)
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
                header: t.online_sources_pinned_header,
                items: pinned,
                keyOf: _groupKey,
                reorderable: reorderable,
                onReorder: (List<G> reordered) =>
                    unawaited(_reorderGroup(reordered, pinned: true)),
                rowBuilder: _rowBuilder(pinned, reorderable: reorderable),
              ),
            if (rest.isNotEmpty)
              InstalledSourcesGroup<G>(
                key: ValueKey<String>('${prefix}_sources_all_group'),
                header: showAllHeader ? t.online_sources_all_header : null,
                items: rest,
                keyOf: _groupKey,
                reorderable: reorderable,
                entranceOffset: pinned.length,
                onReorder: (List<G> reordered) =>
                    unawaited(_reorderGroup(reordered, pinned: false)),
                rowBuilder: _rowBuilder(rest, reorderable: reorderable),
              ),
          ],
        ],
      ),
    );
  }
}
