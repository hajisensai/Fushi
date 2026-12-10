import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_entry_link.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'fake_dict_browse_engine.dart';

const DictBrowseDictionary _daijirin = DictBrowseDictionary(
  name: 'DAIJIRIN',
  displayName: '大辞林',
  language: 'ja',
);
const DictBrowseDictionary _koujien = DictBrowseDictionary(
  name: 'KOUJIEN',
  displayName: '広辞苑',
  language: 'ja',
);

DictBrowseController _controller(
  FakeDictBrowseEngine engine, {
  Map<String, List<String>> hidden = const <String, List<String>>{},
}) => DictBrowseController(
  engine: engine,
  groupOf: () => const <DictBrowseDictionary>[_daijirin, _koujien],
  hiddenPrefixesOf: (String d) => hidden[d] ?? const <String>[],
);

void main() {
  group('DictBrowseLink.parse（spec §6.2 的各种 entry:// 形态）', () {
    test('entry:// 键 + 锚点，百分号解码', () {
      expect(
        DictBrowseLink.parse('entry://%E3%81%8D%E3%81%8F【菊】#mk80-1'),
        const DictBrowseEntryLink('きく【菊】', anchor: 'mk80-1'),
      );
    });
    test('斜杠个数与大小写不限；bword 同义；裸键是相对键', () {
      for (final String href in <String>[
        'entry://きく',
        'entry:きく',
        'ENTRY:/きく',
        'entry:///きく',
        'bword://きく',
        'きく',
      ]) {
        expect(
          DictBrowseLink.parse(href),
          const DictBrowseEntryLink('きく'),
          reason: href,
        );
      }
    });
    test('只有锚点 = 页内跳', () {
      expect(
        DictBrowseLink.parse('entry://#a1'),
        const DictBrowseAnchorLink('a1'),
      );
      expect(DictBrowseLink.parse('#a1'), const DictBrowseAnchorLink('a1'));
    });
    test('特殊键原样保留冒号', () {
      expect(
        DictBrowseLink.parse('entry://:monokakido-search'),
        const DictBrowseEntryLink(':monokakido-search'),
      );
    });
    test('别的 scheme 不归翻阅', () {
      for (final String href in <String>[
        'https://example.com',
        'sound://a.mp3',
        'javascript:alert(1)',
        '',
      ]) {
        expect(DictBrowseLink.parse(href), isNull, reason: href);
      }
    });
  });

  group('DictBrowseController', () {
    late FakeDictBrowseEngine engine;

    setUp(() {
      engine = FakeDictBrowseEngine(<String, List<String>>{
        'DAIJIRIN': <String>['きか', 'きく', 'きく【菊】', 'きけ', '090きんゆう'],
        'KOUJIEN': <String>['きく', 'きこう'],
      });
    });

    test('检索按词典分组，带当前组的隐藏前缀', () async {
      final DictBrowseController c = _controller(
        engine,
        hidden: <String, List<String>>{
          'DAIJIRIN': <String>['090'],
        },
      );
      addTearDown(c.dispose);
      await c.refreshGroup();
      c.setQuery('きく');
      await pumpEventQueue();
      expect(c.groups.map((HeadwordGroup g) => g.dictionaryName), <String>[
        'DAIJIRIN',
        'KOUJIEN',
      ]);
      expect(c.groups.first.rows.map((HeadwordRow r) => r.key), <String>[
        'きく',
        'きく【菊】',
      ]);
      expect(engine.searchHidden.last['DAIJIRIN'], <String>['090']);
    });

    test('打开词条后上一条 / 下一条按键表邻接；后退栈不含翻条', () async {
      final DictBrowseController c = _controller(engine);
      addTearDown(c.dispose);
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'きく');
      expect(c.article!.previous!.label, 'きか');
      expect(c.article!.next!.label, 'きく【菊】');
      await c.goNext();
      expect(c.article!.location.key, 'きく【菊】');
      expect(c.article!.next!.label, 'きけ');
      expect(c.canGoBack, isFalse, reason: '翻条不压后退栈');
      await c.openHeadword('KOUJIEN', 'きこう');
      expect(c.canGoBack, isTrue);
      await c.back();
      expect(c.article!.location.key, 'きく【菊】');
    });

    test('entry:// 路由：同键 → 滚锚点；本词典有 → 打开；组里唯一 → 打开；多个 → 候选；都没有 → 退回', () async {
      final DictBrowseController c = _controller(engine);
      addTearDown(c.dispose);
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'きく');

      expect(
        await c.followLink('entry://%E3%81%8D%E3%81%8F#s2'),
        const DictBrowseLinkScroll('s2'),
      );

      expect(await c.followLink('entry://きけ#x'), isA<DictBrowseLinkOpened>());
      expect(c.article!.location.key, 'きけ');
      expect(c.takePendingAnchor(), 'x');

      // 当前词典没有「きこう」，组里只有広辞苑有 → 直接打开。
      expect(await c.followLink('bword://きこう'), isA<DictBrowseLinkOpened>());
      expect(c.article!.dictionary, 'KOUJIEN');

      // 広辞苑里点「きか」：本词典没有，组里只有大辞林 → 打开。
      expect(await c.followLink('きか'), isA<DictBrowseLinkOpened>());
      expect(c.article!.dictionary, 'DAIJIRIN');

      // 「きく」在当前词典（大辞林）就有 → 打开当前词典的。
      await c.openHeadword('KOUJIEN', 'きこう');
      expect(await c.followLink('entry://きく'), isA<DictBrowseLinkOpened>());

      expect(
        await c.followLink('entry://存在しない'),
        isA<DictBrowseLinkUnresolved>(),
      );
      expect(await c.followLink('https://x'), isA<DictBrowseLinkUnresolved>());
    });

    test('多个完全一致命中 → 检索栏换成候选', () async {
      final FakeDictBrowseEngine e = FakeDictBrowseEngine(
        <String, List<String>>{
          'DAIJIRIN': <String>['い'],
          'KOUJIEN': <String>['い'],
          'OTHER': <String>['う'],
        },
      );
      final DictBrowseController c = DictBrowseController(
        engine: e,
        groupOf: () => const <DictBrowseDictionary>[
          _daijirin,
          _koujien,
          DictBrowseDictionary(name: 'OTHER', displayName: '他'),
        ],
        hiddenPrefixesOf: (_) => const <String>[],
      );
      addTearDown(c.dispose);
      await c.refreshGroup();
      await c.openHeadword('OTHER', 'う');
      expect(await c.followLink('entry://い'), isA<DictBrowseLinkCandidates>());
      expect(c.panel, DictBrowsePanel.search);
      expect(c.query, 'い');
      expect(c.match, HeadwordMatch.exact);
      expect(c.groups.map((HeadwordGroup g) => g.dictionaryName), <String>[
        'DAIJIRIN',
        'KOUJIEN',
      ]);
      expect(c.article!.location.key, 'う', reason: '阅读区不动，等用户选');
    });

    test('openFromLookup 带键进检索、定位到那一条', () async {
      final DictBrowseController c = _controller(engine);
      addTearDown(c.dispose);
      await c.refreshGroup();
      await c.openFromLookup('DAIJIRIN', 'きく【菊】');
      await pumpEventQueue();
      expect(c.panel, DictBrowsePanel.search);
      expect(c.query, 'きく【菊】');
      expect(c.match, HeadwordMatch.prefix);
      expect(c.article!.location.key, 'きく【菊】');
      expect(c.article!.previous!.label, 'きく');
    });

    test('付録：特殊键页之间上一页 / 下一页，标题带页码', () async {
      final FakeDictBrowseEngine e = FakeDictBrowseEngine(
        <String, List<String>>{
          'DAIJIRIN': <String>['あ'],
        },
        specials: <String, List<SpecialKeyGroup>>{
          'DAIJIRIN': <SpecialKeyGroup>[
            const SpecialKeyGroup(
              name: '季語 冬',
              pages: <SpecialKeyPage>[
                SpecialKeyPage(
                  key: ':appendix-kigo-01',
                  page: 1,
                  pageCount: 2,
                  recordCount: 1,
                ),
                SpecialKeyPage(
                  key: ':appendix-kigo-02',
                  page: 2,
                  pageCount: 2,
                  recordCount: 1,
                ),
              ],
            ),
          ],
        },
      );
      final DictBrowseController c = _controller(e);
      addTearDown(c.dispose);
      await c.refreshGroup();
      await pumpEventQueue();
      final SpecialKeyGroup g = c.specialKeys.single;
      await c.openSpecial('DAIJIRIN', g.pages.first);
      expect(c.article!.title, '季語 冬（1）');
      expect(c.article!.previous, isNull);
      expect(c.article!.next!.label, '季語 冬（2）');
      await c.goNext();
      expect(c.article!.location.key, ':appendix-kigo-02');
    });

    test('「关于」：存量词典没有说明时记录为空（界面画「重新导入后可见」）', () async {
      final DictBrowseController c = _controller(engine);
      addTearDown(c.dispose);
      await c.refreshGroup();
      await c.openAbout('DAIJIRIN');
      expect(c.article!.location.kind, DictBrowseArticleKind.about);
      expect(c.article!.records, isEmpty);
    });

    test('离开（dispose）取消翻阅通道的在途检索', () async {
      final DictBrowseController c = _controller(engine);
      await c.refreshGroup();
      c.dispose();
      expect(engine.cancelled, contains(HeadwordSearchChannel.browse));
    });

    test('正在建索引的词典不参与检索，单独列出', () async {
      final FakeDictBrowseEngine e = FakeDictBrowseEngine(
        <String, List<String>>{
          'DAIJIRIN': <String>['きく'],
        },
        states: <String, HeadwordIndexState>{
          'KOUJIEN': HeadwordIndexState.missing,
        },
      );
      final DictBrowseController c = _controller(e);
      addTearDown(c.dispose);
      await c.refreshGroup();
      expect(
        c.readyDictionaries.map((DictBrowseDictionary d) => d.name),
        <String>['DAIJIRIN'],
      );
      expect(
        c.buildingDictionaries.map((DictBrowseDictionary d) => d.name),
        <String>['KOUJIEN'],
      );
      c.setQuery('き');
      await pumpEventQueue();
      expect(e.log.last, 'search:き:prefix:DAIJIRIN');
    });
  });
}
