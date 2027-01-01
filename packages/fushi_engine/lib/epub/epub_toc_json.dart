/// `epub_books.toc_json` 的**唯一**编解码：`[{title, href, children?}]`。
///
/// 卷下的章在 `children` 里，没有子项就不写这个键；更早导入的书只有顶层，读出来就是一张
/// 平的目录。
library;

import 'dart:convert';

import 'package:fushi_engine/epub/epub_book.dart' show EpubTocItem;

/// 目录最多几层。真书到不了；再深的是坏包 / 坏数据，那些项按顺序并到最后一层，一条不丢，
/// 也不会把按层递归的读者撑爆。
const int kMaxEpubTocDepth = 16;

/// 包里没有目录时为 null（列落 NULL，阅读器回落按章节列表）。
String? encodeEpubTocJson(List<EpubTocItem> toc) => toc.isEmpty
    ? null
    : jsonEncode(
        _build<EpubTocItem, Map<String, Object?>>(
          toc,
          childrenOf: (EpubTocItem e) => e.children,
          node: (EpubTocItem e, List<Map<String, Object?>> children) =>
              <String, Object?>{
                'title': e.label,
                'href': e.href,
                if (children.isNotEmpty) 'children': children,
              },
        ),
      );

/// 没有目录、不是合法 JSON 时为空表；形状不对的项跳过。
List<EpubTocItem> decodeEpubTocJson(String? tocJson) {
  if (tocJson == null) return const <EpubTocItem>[];
  final Object? decoded;
  try {
    decoded = jsonDecode(tocJson);
  } on FormatException {
    return const <EpubTocItem>[];
  }
  return _build<Map<Object?, Object?>, EpubTocItem>(
    _itemsIn(decoded),
    childrenOf: (Map<Object?, Object?> item) => _itemsIn(item['children']),
    node: (Map<Object?, Object?> item, List<EpubTocItem> children) =>
        EpubTocItem(
          label: switch (item['title']) {
            final String title => title,
            _ => '',
          },
          href: switch (item['href']) {
            final String href => href,
            _ => null,
          },
          children: children,
        ),
  );
}

List<Map<Object?, Object?>> _itemsIn(Object? value) => <Map<Object?, Object?>>[
  if (value is List)
    for (final Object? item in value)
      if (item is Map) item,
];

/// 逐层转换；到了 [kMaxEpubTocDepth] 层，更深的项先序排在自己的祖先后面。
List<T> _build<S, T>(
  List<S> items, {
  required List<S> Function(S) childrenOf,
  required T Function(S item, List<T> children) node,
  int depth = 1,
}) {
  if (depth < kMaxEpubTocDepth) {
    return <T>[
      for (final S item in items)
        node(
          item,
          _build<S, T>(
            childrenOf(item),
            childrenOf: childrenOf,
            node: node,
            depth: depth + 1,
          ),
        ),
    ];
  }
  final List<T> flat = <T>[];
  final List<S> pending = items.reversed.toList();
  while (pending.isNotEmpty) {
    final S item = pending.removeLast();
    flat.add(node(item, <T>[]));
    pending.addAll(childrenOf(item).reversed);
  }
  return flat;
}
