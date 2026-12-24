import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_group.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_action_menu.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;

String dictBrowseMatchLabel(HeadwordMatch match) => switch (match) {
  HeadwordMatch.prefix => t.dict_browse_match_prefix,
  HeadwordMatch.exact => t.dict_browse_match_exact,
  HeadwordMatch.suffix => t.dict_browse_match_suffix,
  HeadwordMatch.contains => t.dict_browse_match_contains,
  HeadwordMatch.pattern => t.dict_browse_match_pattern,
};

String dictBrowseScopeLabel(HeadwordScope scope) => switch (scope) {
  HeadwordScope.headword => t.dict_browse_scope_headword,
  HeadwordScope.idiom => t.dict_browse_scope_idiom,
  HeadwordScope.example => t.dict_browse_scope_example,
  HeadwordScope.kanji => t.dict_browse_scope_kanji,
  HeadwordScope.collocation => t.dict_browse_scope_collocation,
  HeadwordScope.meaning => t.dict_browse_scope_meaning,
  HeadwordScope.category => t.dict_browse_scope_category,
  HeadwordScope.fulltext => t.dict_browse_scope_fulltext,
  HeadwordScope.compound => t.dict_browse_scope_compound,
};

/// 放不下就横向滚动的单选分段，选中的那段自己滚进可视区。外观全归
/// [adaptiveSegmentedButton]（M3E 胶囊 / Apple 分段），这里只管滚动。
class DictBrowseScrollingSegments<T extends Object> extends StatelessWidget {
  const DictBrowseScrollingSegments({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.keyOf,
    required this.onSelected,
    super.key,
  });

  final List<T> values;
  final T selected;
  final String Function(T value) labelOf;

  /// 每段文字的 key（测试与焦点定位用）。
  final String Function(T value) keyOf;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => HorizontalDragScrollable(
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: adaptiveSegmentedButton<T>(
        context: context,
        segments: <ButtonSegment<T>>[
          for (final T v in values)
            ButtonSegment<T>(
              value: v,
              label: _RevealWhenSelected(
                key: ValueKey<String>(keyOf(v)),
                selected: v == selected,
                child: Text(labelOf(v), maxLines: 1, softWrap: false),
              ),
            ),
        ],
        selected: <T>{selected},
        onSelectionChanged: (Set<T> v) {
          if (v.isNotEmpty) onSelected(v.first);
        },
      ),
    ),
  );
}

class _RevealWhenSelected extends StatefulWidget {
  const _RevealWhenSelected({
    required this.selected,
    required this.child,
    super.key,
  });

  final bool selected;
  final Widget child;

  @override
  State<_RevealWhenSelected> createState() => _RevealWhenSelectedState();
}

class _RevealWhenSelectedState extends State<_RevealWhenSelected> {
  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 窄屏里候选页被词条页盖着时整页不排版，滚不了。
      final RenderObject? box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      unawaited(FushiFocusScroll.ensureVisible(context));
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.selected) _reveal();
  }

  @override
  void didUpdateWidget(_RevealWhenSelected oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _reveal();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 窄屏顶部的词典分类：「英语・日语 ▾」，点开选。分类名长短差得多、数量不定，窄屏平铺放不下
/// （会被切掉、看不见选中的是哪个），所以只显示当前这一类。只有一类时不画。
class DictBrowseCategoryButton extends StatelessWidget {
  const DictBrowseCategoryButton({
    required this.categories,
    required this.selected,
    required this.onSelected,
    super.key,
  });

  final List<String> categories;
  final String selected;
  final ValueChanged<String> onSelected;

  Future<void> _pick(BuildContext context) async {
    final String? picked = await showFushiActionMenu<String>(
      context: context,
      title: t.dict_browse_category_title,
      actions: <FushiMenuAction<String>>[
        for (final String id in categories)
          FushiMenuAction<String>(
            key: ValueKey<String>('dict_browse_category:$id'),
            value: id,
            icon: id == selected ? FushiIcons.check : FushiIcons.dictionary,
            label: DictBrowseGroups.labelOf(id),
          ),
      ],
    );
    if (picked != null) onSelected(picked);
  }

  @override
  Widget build(BuildContext context) => categories.length < 2
      ? const SizedBox.shrink()
      : FushiTextButton(
          key: const ValueKey<String>('dict_browse_category_button'),
          onPressed: () => unawaited(_pick(context)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Flexible(
                child: Text(
                  DictBrowseGroups.labelOf(selected),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(FushiIcons.expandMore, size: 18),
            ],
          ),
        );
}

/// 检索栏底部条：匹配方式「前方 ▾」+ 检索范围（词头 / 惯用语 / 例句……）+ 收键盘。
/// 当前词典只能检索词头时不画范围。
class DictBrowseSearchBar extends StatelessWidget {
  const DictBrowseSearchBar({required this.controller, super.key});

  final DictBrowseController controller;

  Future<void> _pickMatch(BuildContext context) async {
    final HeadwordMatch? picked = await showFushiActionMenu<HeadwordMatch>(
      context: context,
      title: t.dict_browse_match_title,
      actions: <FushiMenuAction<HeadwordMatch>>[
        for (final HeadwordMatch m in <HeadwordMatch>[
          HeadwordMatch.prefix,
          HeadwordMatch.exact,
          HeadwordMatch.suffix,
          HeadwordMatch.contains,
          HeadwordMatch.pattern,
        ])
          FushiMenuAction<HeadwordMatch>(
            key: ValueKey<String>('dict_browse_match_${m.name}'),
            value: m,
            icon: m == controller.match ? FushiIcons.check : FushiIcons.search,
            label: dictBrowseMatchLabel(m),
          ),
      ],
    );
    if (picked != null) controller.setMatch(picked);
  }

  @override
  Widget build(BuildContext context) {
    final List<HeadwordScope> scopes = controller.availableScopes;
    // 键盘盖着时 Scaffold 已经让出它的高度；这里只看它是不是弹着。
    final bool keyboard =
        MediaQueryData.fromView(View.of(context)).viewInsets.bottom > 0;
    return SafeArea(
      top: false,
      child: Padding(
        key: const ValueKey<String>('dict_browse_search_bar'),
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        // 范围条跟在匹配方式后面；窄栏放不下时整条换到下一行，不截断。
        child: Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            FushiTextButton(
              key: const ValueKey<String>('dict_browse_match_button'),
              onPressed: () => unawaited(_pickMatch(context)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(dictBrowseMatchLabel(controller.match), maxLines: 1),
                  const Icon(FushiIcons.expandMore, size: 18),
                ],
              ),
            ),
            if (scopes.length > 1)
              DictBrowseScrollingSegments<HeadwordScope>(
                key: const ValueKey<String>('dict_browse_scopes'),
                values: scopes,
                selected: controller.scope,
                labelOf: dictBrowseScopeLabel,
                keyOf: (HeadwordScope s) => 'dict_browse_scope_${s.name}',
                onSelected: controller.setScope,
              ),
            if (keyboard)
              FushiIconButton(
                key: const ValueKey<String>('dict_browse_hide_keyboard'),
                icon: FushiIcons.keyboard,
                tooltip: t.lookup_page_hide_keyboard,
                // 只收键盘、不交焦点（同查词页 BUG-2686）。
                onTap: () => unawaited(
                  SystemChannels.textInput.invokeMethod<void>('TextInput.hide'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
