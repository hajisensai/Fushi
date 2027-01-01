/// `epub_books.toc_json` 的**唯一**编解码：`[{title, href, children?}]`。
///
/// 卷下的章在 `children` 里，没有子项就不写这个键；更早导入的书只有顶层，读出来就是一张
/// 平的目录。
library;

import 'dart:convert';

import 'package:fushi_engine/epub/epub_book.dart' show EpubTocItem;

/// 包里没有目录时为 null（列落 NULL，阅读器回落按章节列表）。
String? encodeEpubTocJson(List<EpubTocItem> toc) =>
    toc.isEmpty ? null : jsonEncode(_encode(toc));

List<Map<String, Object?>> _encode(List<EpubTocItem> toc) =>
    <Map<String, Object?>>[
      for (final EpubTocItem e in toc)
        <String, Object?>{
          'title': e.label,
          'href': e.href,
          if (e.children.isNotEmpty) 'children': _encode(e.children),
        },
    ];

/// 没有目录、不是合法 JSON 时为空表；形状不对的项跳过。
List<EpubTocItem> decodeEpubTocJson(String? tocJson) {
  if (tocJson == null) return const <EpubTocItem>[];
  try {
    return _decode(jsonDecode(tocJson));
  } on FormatException {
    return const <EpubTocItem>[];
  }
}

List<EpubTocItem> _decode(Object? value) => <EpubTocItem>[
  if (value is List)
    for (final Object? item in value)
      if (item is Map)
        EpubTocItem(
          label: switch (item['title']) {
            final String title => title,
            _ => '',
          },
          href: switch (item['href']) {
            final String href => href,
            _ => null,
          },
          children: _decode(item['children']),
        ),
];
