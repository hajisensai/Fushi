import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_search_bar.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_widgets.dart';
import 'package:fushi/src/utils/components/fushi_deferred_loading.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 检索：搜索框 + 按词典分组的候选 + 底部条（匹配方式、检索范围）。
class DictBrowseSearchPane extends StatefulWidget {
  const DictBrowseSearchPane({
    required this.controller,
    required this.onOpen,
    super.key,
    this.autofocus = false,
  });

  final DictBrowseController controller;

  /// 点了候选：（词典真名, 行）。
  final void Function(String dictionary, HeadwordRow row) onOpen;
  final bool autofocus;

  @override
  State<DictBrowseSearchPane> createState() => _DictBrowseSearchPaneState();
}

class _DictBrowseSearchPaneState extends State<DictBrowseSearchPane>
    with StateResourceScope<DictBrowseSearchPane> {
  static const Object _controllerSlot = #dictBrowseSearchPaneController;

  late final TextEditingController _text = TextEditingController(
    text: widget.controller.query,
  );
  final FocusNode _focus = FocusNode(debugLabel: 'dict-browse-search');

  @override
  void initState() {
    super.initState();
    listenTo(widget.controller, _onController, slot: _controllerSlot);
  }

  @override
  void didUpdateWidget(DictBrowseSearchPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      listenTo(widget.controller, _onController, slot: _controllerSlot);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onController() {
    if (!mounted) return;
    // 控制器的检索词被外部改了（查词页带词进来、桥定位）：同步进输入框。
    if (_text.text != widget.controller.query) {
      _text.value = TextEditingValue(
        text: widget.controller.query,
        selection: TextSelection.collapsed(
          offset: widget.controller.query.length,
        ),
      );
    }
    setState(() {});
  }

  /// 回车：等这个词的检索落定再开第一条（不拿上一次检索的结果，L1）；期间又输了别的
  /// 就作罢。
  Future<void> _submit(String value) async {
    final (String, HeadwordRow)? first = await widget.controller.submitQuery(
      value,
    );
    if (!mounted || first == null || _text.text != value) return;
    widget.onOpen(first.$1, first.$2);
  }

  @override
  Widget build(BuildContext context) {
    final DictBrowseController c = widget.controller;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double pad = tokens.spacing.gap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(pad, pad, pad, pad / 2),
          child: FushiSearchField(
            fieldKey: const ValueKey<String>('dict_browse_search_field'),
            controller: _text,
            focusNode: _focus,
            hintText: c.match == HeadwordMatch.pattern
                ? t.dict_browse_match_pattern_hint
                : c.scope == HeadwordScope.headword
                ? t.dict_browse_search_hint
                : dictBrowseScopeLabel(c.scope),
            autofocus: widget.autofocus,
            onChanged: c.setQuery,
            onSubmitted: (String value) => unawaited(_submit(value)),
            onClear: () => c.setQuery(''),
          ),
        ),
        if (c.buildingDictionaries.isNotEmpty) const DictBrowseBuildingNotice(),
        Expanded(
          child: DictBrowseResults(controller: c, onOpen: widget.onOpen),
        ),
        DictBrowseSearchBar(controller: c),
      ],
    );
  }
}

/// 检索结果：按词典分组的候选；词典多时右侧一列小方标，点了跳到那本。
class DictBrowseResults extends StatefulWidget {
  const DictBrowseResults({
    required this.controller,
    required this.onOpen,
    super.key,
  });

  final DictBrowseController controller;
  final void Function(String dictionary, HeadwordRow row) onOpen;

  @override
  State<DictBrowseResults> createState() => _DictBrowseResultsState();
}

class _DictBrowseResultsState extends State<DictBrowseResults> {
  /// 至少这么多本词典有结果才画跳转列（少的时候滚两下就到，不占宽度）。
  static const int _jumpThreshold = 3;

  final ScrollController _scroll = ScrollController();
  final GlobalKey _listKey = GlobalKey(debugLabel: 'dict-browse-results');

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 跳到第 [index] 项。列表是懒加载的，没排到的行不知道多高：按已排出的行估着跳过去，
  /// 每跳一次离目标更近，直到目标那一行排出来、位置是准的。
  Future<void> _jumpTo(int index) async {
    for (int attempt = 0; attempt < 12; attempt++) {
      final RenderObject? render = _listKey.currentContext?.findRenderObject();
      if (!mounted ||
          !_scroll.hasClients ||
          render is! RenderSliverMultiBoxAdaptor) {
        return;
      }
      final RenderBox? first = render.firstChild;
      final RenderBox? last = render.lastChild;
      if (first == null || last == null) return;
      final int from = render.indexOf(first);
      final int to = render.indexOf(last);
      final double start = render.childScrollOffset(first) ?? 0;
      final double end =
          (render.childScrollOffset(last) ?? 0) + last.size.height;
      double? target;
      for (
        RenderBox? child = first;
        child != null;
        child = render.childAfter(child)
      ) {
        if (render.indexOf(child) == index) {
          target = render.childScrollOffset(child);
        }
      }
      final bool exact = target != null;
      final double average = (end - start) / (to - from + 1);
      target ??= index < from
          ? start - (from - index) * average
          : end + (index - to - 1) * average;
      _scroll.jumpTo(
        target.clamp(0, _scroll.position.maxScrollExtent).toDouble(),
      );
      if (exact) return;
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  @override
  Widget build(BuildContext context) {
    final DictBrowseController c = widget.controller;
    // 词典组读失败且手上没有可用的词典（首次就失败）：给错误与重试，不当作「没有词典」。
    // 之前读到过的话保留那一份接着用（读失败不清阅读位置，见 groupFailed）。
    if (c.groupFailed && c.readyDictionaries.isEmpty) {
      return DictBrowseErrorState(
        key: const ValueKey<String>('dict_browse_group_error'),
        onRetry: () => unawaited(c.retryGroup()),
      );
    }
    if (c.groupLoaded && c.readyDictionaries.isEmpty) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.books,
          message: c.buildingDictionaries.isEmpty
              ? t.dict_browse_no_dictionaries
              : t.dict_browse_index_building,
        ),
      );
    }
    if (c.query.trim().isEmpty) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.search,
          message: c.scope == HeadwordScope.headword
              ? t.dict_browse_search_prompt
              : t.dict_browse_search_prompt_scope(
                  scope: dictBrowseScopeLabel(c.scope),
                ),
        ),
      );
    }
    if (c.searchFailed) {
      return DictBrowseErrorState(
        key: const ValueKey<String>('dict_browse_search_error'),
        onRetry: c.retrySearch,
      );
    }
    final List<HeadwordGroup> groups = <HeadwordGroup>[
      for (final HeadwordGroup g in c.groups)
        if (g.rows.isNotEmpty) g,
    ];
    if (groups.isEmpty) {
      return Stack(
        children: <Widget>[
          if (!c.searching)
            Center(
              child: FushiPlaceholderMessage(
                icon: FushiIcons.searchOff,
                message: t.dict_browse_no_matches,
              ),
            ),
          Positioned.fill(child: FushiDeferredLoading(active: c.searching)),
        ],
      );
    }
    // 拍平成「组头 + 行 + 更多」的序列，交给懒加载列表与错峰进场。
    final List<Widget Function(BuildContext)> items =
        <Widget Function(BuildContext)>[];
    final List<int> heads = <int>[];
    for (final HeadwordGroup g in groups) {
      heads.add(items.length);
      _addGroup(items, g);
    }
    final bool jumps = groups.length >= _jumpThreshold;
    return Stack(
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: FushiEntranceScope(
                replayKey: '${c.scope.name}:${c.query}',
                child: CustomScrollView(
                  key: const ValueKey<String>('dict_browse_results'),
                  controller: _scroll,
                  slivers: <Widget>[
                    SliverList.builder(
                      key: _listKey,
                      itemCount: items.length,
                      itemBuilder: fushiStaggeredItemBuilder(
                        (BuildContext context, int i) => items[i](context),
                      ),
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 16)),
                  ],
                ),
              ),
            ),
            if (jumps)
              _JumpColumn(
                groups: groups,
                displayNameOf: c.displayNameOf,
                onJump: (int group) => unawaited(_jumpTo(heads[group])),
              ),
          ],
        ),
        Positioned.fill(child: FushiDeferredLoading(active: c.searching)),
      ],
    );
  }

  void _addGroup(List<Widget Function(BuildContext)> items, HeadwordGroup g) {
    final DictBrowseController c = widget.controller;
    final DictBrowseLocation? current = c.article?.location;
    items.add(
      (BuildContext context) => DictBrowseGroupHeader(
        dictionaryName: g.dictionaryName,
        displayName: c.displayNameOf(g.dictionaryName),
        count: g.total,
        capped: g.totalCapped,
      ),
    );
    for (final (int i, HeadwordRow row) in g.rows.indexed) {
      final String? text = row.text;
      final bool selected =
          current != null &&
          current.dictionary == g.dictionaryName &&
          current.key == row.key &&
          (text == null || current.anchor == row.anchor);
      items.add(
        (BuildContext context) => DictBrowseRowTile(
          // 一个词条里可以有几条命中（几个例句），按词头取的 key 会重。
          key: ValueKey<String>(
            text == null
                ? 'dict_browse_row:${g.dictionaryName}:${row.key}'
                : 'dict_browse_row:${g.dictionaryName}:${row.key}:$i',
          ),
          label: text ?? row.label,
          subtitle: text == null || text == row.label ? null : row.label,
          selected: selected,
          onTap: () => widget.onOpen(g.dictionaryName, row),
        ),
      );
    }
    final int more = g.total - g.rows.length;
    if (more <= 0) return;
    items.add(
      (BuildContext context) => Align(
        alignment: AlignmentDirectional.centerStart,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 8, bottom: 4),
          child: FushiTextButton(
            key: ValueKey<String>('dict_browse_more:${g.dictionaryName}'),
            onPressed: () => unawaited(c.expandGroup(g.dictionaryName)),
            // 再取失败：同一颗按钮显示「加载失败，请重试」，点它重取。
            child: Text(
              c.expandFailed(g.dictionaryName)
                  ? t.dict_browse_load_failed
                  : t.dict_browse_more_rows(
                      count: g.totalCapped ? '$more+' : '$more',
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 结果右侧的词典跳转列：每本有结果的词典一块小方标，悬停看全名。
class _JumpColumn extends StatelessWidget {
  const _JumpColumn({
    required this.groups,
    required this.displayNameOf,
    required this.onJump,
  });

  final List<HeadwordGroup> groups;
  final String Function(String dictionary) displayNameOf;
  final ValueChanged<int> onJump;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey<String>('dict_browse_jump'),
      width: 40,
      child: Center(
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final (int i, HeadwordGroup g) in groups.indexed)
                FushiTooltip(
                  message: displayNameOf(g.dictionaryName),
                  child: Semantics(
                    button: true,
                    label: displayNameOf(g.dictionaryName),
                    excludeSemantics: true,
                    child: FushiCard(
                      key: ValueKey<String>(
                        'dict_browse_jump:${g.dictionaryName}',
                      ),
                      color: Colors.transparent,
                      // 卡片默认内边距比这一列还宽，会把方标挤没。
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      onTap: () => onJump(i),
                      child: DictBrowseBadge(
                        dictionaryName: g.dictionaryName,
                        displayName: displayNameOf(g.dictionaryName),
                        size: 24,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
