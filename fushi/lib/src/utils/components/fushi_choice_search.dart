/// 选择对话框 / 长列表的即时搜索：匹配与排序的纯逻辑（与设计系统无关，不渲染）。
///
/// 归一口径与库页搜索相同（[foldMediaTitle]：全半角、大小写、片假名 / 平假名、标点），
/// 但查询按空白拆成多个词、每个词都要命中——`hori mother` 能找到「Hori's mother」。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi_core/fushi_core.dart' show foldMediaTitle;

/// 可搜的条目达到这个数才显示搜索框；再少一眼就能看完。
const int kFushiChoiceSearchMinOptions = 8;

/// 选择对话框的搜索文案；给了它，条目够多时对话框就带搜索框。
@immutable
class FushiChoiceSearch {
  const FushiChoiceSearch({required this.hintText, required this.emptyText});

  /// 搜索框占位字。
  final String hintText;

  /// 一条都没命中时的说明。
  final String emptyText;
}

/// 选择对话框的分组方式；条目带 `group` 时按组折叠显示。
@immutable
class FushiChoiceGroups {
  const FushiChoiceGroups({required this.otherLabel, this.preferred});

  /// 没有分组的条目归到这个标题下（有别的组时才出现，排最后）。
  final String otherLabel;

  /// 排最前且默认展开的组（如当前作品的声音）。
  final bool Function(String group)? preferred;
}

/// 分好的一段：组名（空串 = 未分组）+ 条目。
typedef FushiChoiceGroup<T> = ({String group, List<T> items});

/// 把 [items] 按 [groupOf] 分段：[preferred] 的组在前，其余按第一次出现的顺序，没有
/// 分组的（空串）排最后。全都没有分组时返回空（不分段）。
List<FushiChoiceGroup<T>> groupChoices<T>(
  List<T> items, {
  required String Function(T item) groupOf,
  bool Function(String group)? preferred,
}) {
  final Map<String, List<T>> byGroup = <String, List<T>>{};
  for (final T item in items) {
    byGroup.putIfAbsent(groupOf(item), () => <T>[]).add(item);
  }
  final List<T>? other = byGroup.remove('');
  if (byGroup.isEmpty) return <FushiChoiceGroup<T>>[];
  bool first(String group) => preferred?.call(group) ?? false;
  return <FushiChoiceGroup<T>>[
    for (final MapEntry<String, List<T>> e in byGroup.entries)
      if (first(e.key)) (group: e.key, items: e.value),
    for (final MapEntry<String, List<T>> e in byGroup.entries)
      if (!first(e.key)) (group: e.key, items: e.value),
    if (other != null) (group: '', items: other),
  ];
}

final RegExp _whitespace = RegExp(r'\s+');
final RegExp _wordBreak = RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true);

/// 按 [query] 过滤并排序 [items]；空查询原样返回。
///
/// 查询的每个词都要出现在 [labelOf] 或 [termsOf]（引擎名等附加词）里。标签里有整词
/// 命中的排在前面：搜 `hori` 时「Hori (Horimiya)」先于「Miyamura (Horimiya)」。同档
/// 保持原顺序。
List<T> searchChoices<T>(
  List<T> items,
  String query, {
  required String Function(T item) labelOf,
  required Iterable<String> Function(T item) termsOf,
}) {
  final List<String> needles = <String>[
    for (final String word in query.split(_whitespace))
      if (foldMediaTitle(word) case final String folded when folded.isNotEmpty)
        folded,
  ];
  if (needles.isEmpty) return items;
  final List<T> exact = <T>[];
  final List<T> rest = <T>[];
  for (final T item in items) {
    final String label = labelOf(item);
    final List<String> haystacks = <String>[
      foldMediaTitle(label),
      for (final String term in termsOf(item)) foldMediaTitle(term),
    ];
    if (!needles.every(
      (String n) => haystacks.any((String h) => h.contains(n)),
    )) {
      continue;
    }
    final Set<String> words = <String>{
      for (final String word in label.split(_wordBreak)) foldMediaTitle(word),
    };
    (needles.any(words.contains) ? exact : rest).add(item);
  }
  return <T>[...exact, ...rest];
}
