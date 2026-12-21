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
