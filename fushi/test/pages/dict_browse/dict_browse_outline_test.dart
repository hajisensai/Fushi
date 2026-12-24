import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_outline.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'fake_dict_browse_engine.dart';

const String _about =
    '<div><b><a href="entry://X:99:File:Appendix.plist">Appendices</a></b>'
    '<ul><li>凡例<ul>'
    '<li><a href="entry://X:99:File:HR1.html">編者のことば</a></li>'
    '<li><a href="entry://X:99:File:HR2.html">略号<span>・</span>記号一覧</a></li>'
    '</ul></li><li>索引<ul>'
    '<li><a href="entry://X:99:File:ALPHA">アルファベット索引</a></li>'
    '<li><a href="columns.plist">コラム一覧</a></li>'
    '<li><a href="https://example.com/">外部サイト</a></li>'
    '</ul></li></ul>'
    '<b><a href="entry://X:99:Contents">All pages</a></b></div>';

String _outline(List<DictBrowseOutlineSection> sections) => sections
    .map(
      (DictBrowseOutlineSection s) =>
          '${s.title}[${s.items.map((DictBrowseOutlineItem i) => i.label).join('|')}]',
    )
    .join();

SpecialKeyGroup _group(String key, {bool contents = false}) => SpecialKeyGroup(
  name: key,
  isContents: contents,
  pages: <SpecialKeyPage>[
    SpecialKeyPage(key: key, page: 0, pageCount: 0, recordCount: 1),
  ],
);

Future<DictBrowseController> _open(
  Map<String, String> html,
  List<SpecialKeyGroup> specials,
) async {
  final DictBrowseController c = DictBrowseController(
    engine: FakeDictBrowseEngine(
      <String, List<String>>{
        'D': <String>['あ', '目次', '序文'],
      },
      specials: <String, List<SpecialKeyGroup>>{'D': specials},
      html: html,
    ),
    groupOf: (_) => const <DictBrowseDictionary>[
      DictBrowseDictionary(name: 'D', displayName: 'D', language: 'ja'),
    ],
    hiddenPrefixesOf: (_) => const <String>[],
  );
  addTearDown(c.dispose);
  await c.refreshGroup();
  await pumpEventQueue();
  return c;
}

void main() {
  group('目录页解析', () {
    test('分组标题 + 条目；列表外的链接、不是词条的链接不收（相对链接是词条键）', () {
      final List<DictBrowseOutlineSection> o = parseDictBrowseOutline(_about);
      expect(_outline(o), '凡例[編者のことば|略号・記号一覧]索引[アルファベット索引|コラム一覧]');
      expect(o.first.items.first.key, 'X:99:File:HR1.html');
    });

    test('不分组的列表：一组无标题；重复目标只留第一条；注音不进名字', () {
      expect(
        _outline(
          parseDictBrowseOutline(
            '<h1>付録</h1><ul><li><a href="entry://はじめに">はじめに</a></li>'
            '<li><a href="entry://表"><ruby>表<rt>ひょう</rt></ruby></a></li>'
            '<li><a href="entry://はじめに">また</a></li></ul>',
          ),
        ),
        '[はじめに|表]',
      );
    });

    test('条目自己带着下一层：都列出来，归在同一组', () {
      expect(
        _outline(
          parseDictBrowseOutline(
            '<ul><li><a href="entry://a">A</a><ul>'
            '<li><a href="entry://b">B</a></li></ul></li>'
            '<li><a href="entry://c">C</a></li></ul>',
          ),
        ),
        '[A|B|C]',
      );
    });

    test('没有列表就没有目录', () {
      expect(
        parseDictBrowseOutline('<p><a href="entry://a">a</a></p>'),
        isEmpty,
      );
    });
  });

  group('控制器', () {
    test('有 :about 目录：照目录列、去掉词典里没有的页，标题与上一页 / 下一页都按目录走', () async {
      final DictBrowseController c = await _open(
        <String, String>{
          ':about': _about,
          'X:99:File:HR1.html': '<h2>別の題</h2>',
          'X:99:File:HR2.html': '<p>x</p>',
          'X:99:File:ALPHA': '<p>x</p>',
          'X:99:File:ALPHA--page-2.html': '<h2>アルファベット索引 2</h2>',
        },
        <SpecialKeyGroup>[
          _group(':about'),
          for (int i = 0; i < 3000; i++) _group(':appendix-難読$i'),
        ],
      );
      expect(_outline(c.outline), '凡例[編者のことば|略号・記号一覧]索引[アルファベット索引]');
      await c.openOutlineItem('D', c.outline.first.items.last);
      expect(c.article!.title, '略号・記号一覧');
      expect(c.article!.previous!.label, '編者のことば');
      expect(c.article!.next!.label, 'アルファベット索引');
      await c.goNext();
      expect(c.article!.location.key, 'X:99:File:ALPHA');
      // 正文里翻到第 2 页：键是内部编号，用页面自己的标题。
      await c.openHeadword('D', 'X:99:File:ALPHA--page-2.html');
      expect(c.article!.title, 'アルファベット索引 2');
    });

    test('目录只有一条、指向清单页：展开下两层', () async {
      String list(String title, Map<String, String> items) =>
          '<h2>$title</h2><ul>${<String>[for (final MapEntry<String, String> e in items.entries) '<li><a href="entry://${e.key}">${e.value}</a></li>'].join()}</ul>';
      final DictBrowseController c = await _open(
        <String, String>{
          ':about': list('', <String, String>{'top': 'インデックス'}),
          'top': list('インデックス', <String, String>{
            'a': '親字',
            'b': '付録',
            'c': '解説',
          }),
          'a': list('親字', <String, String>{'a1': '部首', 'a2': '音訓'}),
          'b': list('付録', <String, String>{'b1': '度量衡表'}),
          'c':
              '<h2>解説</h2><p>これは本文であって目録ではない。</p>'
              '${list('', <String, String>{'x': '甲'})}',
          for (final String key in <String>['a1', 'a2', 'b1'])
            key: '<p>$key</p>',
        },
        <SpecialKeyGroup>[_group(':about')],
      );
      expect(_outline(c.outline), '[解説]親字[部首|音訓]付録[度量衡表]');
    });

    test('光秃秃的「目次」：指向付録页才算目录', () async {
      const String toc =
          '<ul><li><a href="entry://序文">序文</a></li>'
          '<li><a href="entry://凡例">凡例</a></li></ul>';
      final DictBrowseController yes = await _open(
        <String, String>{'目次': toc},
        <SpecialKeyGroup>[_group('凡例')],
      );
      expect(_outline(yes.outline), '[序文|凡例]');
      final DictBrowseController no = await _open(
        <String, String>{'目次': toc},
        <SpecialKeyGroup>[_group('索引')],
      );
      expect(no.outline, isEmpty);
    });

    test('叫「付録」的一整页词条索引不是目录', () async {
      final DictBrowseController c = await _open(
        <String, String>{
          '付録':
              '<ul>${<String>[for (int i = 0; i < 500; i++) '<li><a href="entry://w$i">w$i</a></li>'].join()}</ul>',
        },
        <SpecialKeyGroup>[_group('付録', contents: true)],
      );
      expect(c.outline, isEmpty);
    });
  });
}
