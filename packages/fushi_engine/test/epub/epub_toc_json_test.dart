import 'dart:convert';

import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_toc_json.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart';
import 'package:test/test.dart';

void main() {
  List<Object?> shape(List<EpubTocItem> toc) => <Object?>[
    for (final EpubTocItem e in toc)
      <Object?>[e.label, e.href, shape(e.children)],
  ];

  test('卷下的章写进 children，读回来一样', () {
    final List<EpubTocItem> toc = <EpubTocItem>[
      EpubTocItem(label: '序', href: 'a.xhtml'),
      EpubTocItem(
        label: '第一卷',
        href: 'b.xhtml',
        children: <EpubTocItem>[
          EpubTocItem(
            label: '第一部',
            children: <EpubTocItem>[
              EpubTocItem(label: '第1章', href: 'c.xhtml#x'),
            ],
          ),
        ],
      ),
    ];
    final String json = encodeEpubTocJson(toc)!;
    expect(shape(decodeEpubTocJson(json)), shape(toc));
    // 旧版本只读每项的 title / href：顶层与它写的一模一样，多出来的键不认识就跳过。
    final List<Object?> top = jsonDecode(json) as List<Object?>;
    expect(top.first, <String, Object?>{'title': '序', 'href': 'a.xhtml'});
    expect((top.last! as Map<String, Object?>)['title'], '第一卷');
  });

  test('旧的平目录照读；没有目录 / 坏数据是空表，坏项跳过', () {
    expect(
      shape(
        decodeEpubTocJson(
          '[{"title":"一","href":"a"},{"title":"二","href":null}]',
        ),
      ),
      <Object?>[
        <Object?>['一', 'a', <Object?>[]],
        <Object?>['二', null, <Object?>[]],
      ],
    );
    expect(encodeEpubTocJson(const <EpubTocItem>[]), isNull);
    for (final String? bad in <String?>[null, '', 'x', '{}', '[]', '[1,"a"]']) {
      expect(decodeEpubTocJson(bad), isEmpty, reason: '$bad');
    }
    expect(shape(decodeEpubTocJson('[{"title":1,"children":{}},3]')), <Object?>[
      <Object?>['', null, <Object?>[]],
    ]);
  });

  test('超深的目录：多出来的层并到最后一层，条目与顺序都不丢', () {
    const int levels = 5000;
    List<String> labels(List<EpubTocItem> toc) => <String>[
      for (final EpubTocItem e in toc) ...<String>[
        e.label,
        ...labels(e.children),
      ],
    ];
    int depthOf(List<EpubTocItem> toc) => toc.isEmpty
        ? 0
        : 1 +
              toc
                  .map((EpubTocItem e) => depthOf(e.children))
                  .reduce((int a, int b) => a > b ? a : b);
    List<EpubTocItem> toc = <EpubTocItem>[];
    String json = '[]';
    for (int i = levels - 1; i >= 0; i--) {
      toc = <EpubTocItem>[EpubTocItem(label: '$i', children: toc)];
      json = '[{"title":"$i","children":$json}]';
    }
    final List<String> all = <String>[for (int i = 0; i < levels; i++) '$i'];
    for (final List<EpubTocItem> read in <List<EpubTocItem>>[
      decodeEpubTocJson(encodeEpubTocJson(toc)),
      decodeEpubTocJson(json),
    ]) {
      expect(labels(read), all);
      expect(depthOf(read), kMaxEpubTocDepth);
    }
  });

  group('追踪的话数', () {
    final String chapters = jsonEncode(<Object?>[
      for (int i = 0; i < 6; i++) <String, String>{'href': '$i.xhtml'},
    ]);
    int count(List<EpubTocItem> toc, {required int section}) =>
        estimateCompletedBookChapters(
          chaptersJson: chapters,
          tocJson: encodeEpubTocJson(toc),
          sectionIndex: section,
          sectionCompleted: false,
          bookCompleted: false,
          fallbackProgress: 99,
        );
    List<EpubTocItem> leaves(List<(String, String)> items) => <EpubTocItem>[
      for (final (String label, String href) in items)
        EpubTocItem(label: label, href: href),
    ];

    test('卷不算一话，数卷下面的章', () {
      final List<EpubTocItem> toc = <EpubTocItem>[
        EpubTocItem(
          label: '第一卷 门内',
          href: '0.xhtml',
          children: leaves(<(String, String)>[
            ('第1章', '1.xhtml'),
            ('第2章', '2.xhtml'),
          ]),
        ),
        EpubTocItem(
          label: '第二卷',
          href: '3.xhtml',
          children: leaves(<(String, String)>[('第3章', '4.xhtml')]),
        ),
      ];
      expect(count(toc, section: 2), 1);
      expect(count(toc, section: 5), 3);
    });

    test('章下面的小节不算一话', () {
      final List<EpubTocItem> toc = <EpubTocItem>[
        EpubTocItem(
          label: '第一章',
          href: '0.xhtml',
          children: leaves(<(String, String)>[
            ('一', '1.xhtml'),
            ('二', '2.xhtml'),
          ]),
        ),
        EpubTocItem(label: '第二章', href: '3.xhtml'),
      ];
      expect(count(toc, section: 3), 1);
      expect(count(toc, section: 5), 2);
    });
  });
}
