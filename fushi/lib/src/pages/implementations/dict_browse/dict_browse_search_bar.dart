import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_group.dart';
import 'package:fushi/src/utils/components/fushi_dropdown.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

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

/// 单选下拉框，只显示当前这一个：选项数量与长短不定、栏又窄，平铺会被切断。外观与展开全归
/// [GamepadMenuDropdown]（两套设计系统各自的样子），这里只配行内高度与读屏名称。宽度由父级给。
class DictBrowseDropdown<T extends Object> extends StatelessWidget {
  const DictBrowseDropdown({
    required this.title,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
    super.key,
  });

  final String title;
  final List<T> values;
  final T selected;
  final String Function(T value) labelOf;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => Semantics(
    label: title,
    child: GamepadMenuDropdown<T>(
      inline: true,
      selected: selected,
      onChanged: onSelected,
      entries: <GamepadDropdownEntry<T>>[
        for (final T v in values) (value: v, label: labelOf(v)),
      ],
    ),
  );
}

/// 窄屏顶部的词典分类下拉框。只有一类时不画。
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

  @override
  Widget build(BuildContext context) => categories.length < 2
      ? const SizedBox.shrink()
      : ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: DictBrowseDropdown<String>(
            key: const ValueKey<String>('dict_browse_category_button'),
            title: t.dict_browse_category_title,
            values: categories,
            selected: selected,
            labelOf: DictBrowseGroups.labelOf,
            onSelected: onSelected,
          ),
        );
}

/// 检索栏底部条：匹配方式 + 检索范围两个下拉框，平分一行 + 收键盘。
/// 当前词典只能检索词头时不画范围。
class DictBrowseSearchBar extends StatelessWidget {
  const DictBrowseSearchBar({required this.controller, super.key});

  final DictBrowseController controller;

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
        child: Row(
          spacing: 8,
          children: <Widget>[
            Expanded(
              child: DictBrowseDropdown<HeadwordMatch>(
                key: const ValueKey<String>('dict_browse_match_button'),
                title: t.dict_browse_match_title,
                values: const <HeadwordMatch>[
                  HeadwordMatch.prefix,
                  HeadwordMatch.exact,
                  HeadwordMatch.suffix,
                  HeadwordMatch.contains,
                  HeadwordMatch.pattern,
                ],
                selected: controller.match,
                labelOf: dictBrowseMatchLabel,
                onSelected: controller.setMatch,
              ),
            ),
            if (scopes.length > 1)
              Expanded(
                child: DictBrowseDropdown<HeadwordScope>(
                  key: const ValueKey<String>('dict_browse_scope_button'),
                  title: t.dict_browse_scope_title,
                  values: scopes,
                  selected: controller.scope,
                  labelOf: dictBrowseScopeLabel,
                  onSelected: controller.setScope,
                ),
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
