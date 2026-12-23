import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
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
  groupOf: (_) => const <DictBrowseDictionary>[_daijirin, _koujien],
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
    test('Yomitan 站内链接 ?query=：取查询词', () {
      expect(
        DictBrowseLink.parse('?query=%E3%81%8D%E3%81%8F&wildcards=off'),
        const DictBrowseEntryLink('きく'),
      );
      expect(
        DictBrowseLink.parse('?wildcards=off&query=give+up'),
        const DictBrowseEntryLink('give up'),
      );
      expect(DictBrowseLink.parse('?wildcards=off'), isNull);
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
        groupOf: (_) => const <DictBrowseDictionary>[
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
      expect(
        c.article!.title,
        t.dict_browse_appendix_page_label(name: '季語 冬', page: '1'),
      );
      expect(c.article!.previous, isNull);
      expect(
        c.article!.next!.label,
        t.dict_browse_appendix_page_label(name: '季語 冬', page: '2'),
      );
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
      // 索引栏的取数（description 等）与检索交错，只看检索那条。
      expect(
        e.log.lastWhere((String l) => l.startsWith('search:')),
        'search:き:prefix:DAIJIRIN',
      );
    });
  });

  // ── 审查补测：时序（延迟 / 乱序 / 取代 / 销毁）、出错兜底、后退栈、隐藏前缀、词典变更 ──
  group('DictBrowseController 时序与出错', () {
    late FakeDictBrowseEngine engine;
    late List<DictBrowseDictionary> group;
    late Map<String, List<String>> hidden;

    DictBrowseController make({void Function(HeadwordMatch)? onMatchChanged}) {
      final DictBrowseController c = DictBrowseController(
        engine: engine,
        groupOf: (_) => group,
        hiddenPrefixesOf: (String d) => hidden[d] ?? const <String>[],
        onMatchChanged: onMatchChanged,
      );
      addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      engine = FakeDictBrowseEngine(<String, List<String>>{
        'DAIJIRIN': <String>['あ', 'きか', 'きく', 'きく【菊】', 'きけ'],
        'KOUJIEN': <String>['きく', 'きこう'],
      });
      group = <DictBrowseDictionary>[_daijirin, _koujien];
      hidden = <String, List<String>>{};
    });

    test('快速连续输入：先发的检索晚到（被取代）不覆盖后发的结果', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      engine.hold('search:き');
      c.setQuery('き');
      c.setQuery('きく');
      await pumpEventQueue();
      expect(c.searching, isFalse);
      expect(
        c.groups.expand((HeadwordGroup g) => g.rows).map((r) => r.key),
        <String>['きく', 'きく【菊】', 'きく'],
      );
      engine.release('search:き');
      await pumpEventQueue();
      expect(
        c.groups.expand((HeadwordGroup g) => g.rows).map((r) => r.key),
        <String>['きく', 'きく【菊】', 'きく'],
        reason: '晚到的「き」不能把结果换回去',
      );
      expect(c.query, 'きく');
    });

    test('回车（submitQuery）等这个词的检索落定，不拿上一次的结果', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      c.setQuery('あ');
      await pumpEventQueue();
      expect(c.groups.first.rows.first.key, 'あ');
      engine.hold('search:きこ');
      final Future<(String, HeadwordRow)?> first = c.submitQuery('きこ');
      await pumpEventQueue();
      engine.release('search:きこ');
      final (String, HeadwordRow)? hit = await first;
      expect((hit?.$1, hit?.$2.key), ('KOUJIEN', 'きこう'));
    });

    test('销毁期间才返回的检索 / 词条不再通知、不抛错', () async {
      final DictBrowseController c = DictBrowseController(
        engine: engine,
        groupOf: (_) => group,
        hiddenPrefixesOf: (_) => const <String>[],
      );
      await c.refreshGroup();
      int notified = 0;
      c.addListener(() => notified++);
      engine.hold('search:きく');
      engine.hold('records:DAIJIRIN:きか');
      c.setQuery('きく');
      final Future<void> opening = c.openHeadword('DAIJIRIN', 'きか');
      await pumpEventQueue();
      final int before = notified;
      c.dispose();
      engine.release('search:きく');
      engine.release('records:DAIJIRIN:きか');
      await opening;
      await pumpEventQueue();
      expect(notified, before);
      expect(engine.cancelled, contains(HeadwordSearchChannel.browse));
    });

    test('乱序打开：先发的词条晚到不覆盖后发的；后退栈不压重复项', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'あ');
      engine.hold('records:DAIJIRIN:きか');
      final Future<void> slow = c.openHeadword('DAIJIRIN', 'きか');
      await c.openHeadword('DAIJIRIN', 'きく');
      engine.release('records:DAIJIRIN:きか');
      await slow;
      expect(c.article!.location.key, 'きく');
      await c.back();
      expect(c.article!.location.key, 'あ');
      expect(c.canGoBack, isFalse, reason: '被取代的打开不压栈：栈里只有一份「あ」');
    });

    test('被取代的后退不丢栈顶', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'あ');
      await c.openHeadword('DAIJIRIN', 'きか');
      engine.hold('records:DAIJIRIN:あ');
      final Future<void> back = c.back();
      await c.openHeadword('DAIJIRIN', 'きく');
      engine.release('records:DAIJIRIN:あ');
      await back;
      expect(c.article!.location.key, 'きく');
      await c.back();
      expect(c.article!.location.key, 'きか');
      await c.back();
      expect(c.article!.location.key, 'あ', reason: '「あ」仍在栈里');
      expect(c.canGoBack, isFalse);
    });

    test('检索出错：退出加载态、给错误状态，重试恢复', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      engine.fail = (String id) => id.startsWith('search:');
      c.setQuery('きく');
      await pumpEventQueue();
      expect(c.searching, isFalse);
      expect(c.searchFailed, isTrue);
      engine.fail = null;
      c.retrySearch();
      await pumpEventQueue();
      expect(c.searchFailed, isFalse);
      expect(c.groups, isNotEmpty);
    });

    test('「还有 N 条」再取出错：该组标记失败、原结果保留', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      c.setQuery('き');
      await pumpEventQueue();
      final int rows = c.groups.first.rows.length;
      engine.fail = (String id) => id.startsWith('search:');
      await c.expandGroup('DAIJIRIN');
      expect(c.expandFailed('DAIJIRIN'), isTrue);
      expect(c.groups.first.rows.length, rows);
      engine.fail = null;
      await c.expandGroup('DAIJIRIN');
      expect(c.expandFailed('DAIJIRIN'), isFalse);
    });

    test('索引出错：indexLoading 复位、给错误状态，重试恢复', () async {
      engine.fail = (String id) => id == 'sections:DAIJIRIN';
      final DictBrowseController c = make();
      await c.refreshGroup();
      await pumpEventQueue();
      expect(c.indexLoading, isFalse);
      expect(c.indexFailed, isTrue);
      engine.fail = null;
      c.retryIndex();
      await pumpEventQueue();
      expect(c.indexFailed, isFalse);
      expect(c.sections, isNotEmpty);
    });

    test('分段列表取页出错：给重试，重试接着取', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await pumpEventQueue();
      engine.fail = (String id) => id == 'window:DAIJIRIN';
      await c.openIndexSection(c.sections.first);
      expect(c.sectionFailed, isTrue);
      expect(c.sectionRows, isEmpty);
      engine.fail = null;
      await c.retrySectionRows();
      expect(c.sectionFailed, isFalse);
      expect(c.sectionRows.map((HeadwordRow r) => r.key).first, 'あ');
    });

    test('打开词条出错：articleLoading 复位、给错误状态，重试打开', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      engine.fail = (String id) => id == 'records:DAIJIRIN:きく';
      await c.openHeadword('DAIJIRIN', 'きく');
      expect(c.articleLoading, isFalse);
      expect(c.articleFailed, isTrue);
      engine.fail = null;
      await c.retryArticle();
      expect(c.articleFailed, isFalse);
      expect(c.article!.location.key, 'きく');
    });

    test('BUG-6309：前进跳转失败后 retryArticle 照样把原位置压入后退栈', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'あ');
      expect(c.canGoBack, isFalse);
      engine.fail = (String id) => id == 'records:DAIJIRIN:きく';
      await c.openHeadword('DAIJIRIN', 'きく');
      expect(c.articleFailed, isTrue);
      expect(c.canGoBack, isFalse);
      engine.fail = null;
      await c.retryArticle();
      expect(c.articleFailed, isFalse);
      expect(c.article!.location.key, 'きく');
      expect(c.canGoBack, isTrue);
      await c.back();
      expect(c.article!.location.key, 'あ');
      expect(c.canGoBack, isFalse);
    });

    test('BUG-6309：后退失败后 retryArticle 照样弹出后退栈顶、不残留', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'あ');
      await c.openHeadword('DAIJIRIN', 'きく');
      expect(c.canGoBack, isTrue);
      engine.fail = (String id) => id == 'records:DAIJIRIN:あ';
      await c.back();
      expect(c.articleFailed, isTrue);
      expect(c.canGoBack, isTrue);
      engine.fail = null;
      await c.retryArticle();
      expect(c.articleFailed, isFalse);
      expect(c.article!.location.key, 'あ');
      expect(c.canGoBack, isFalse);
    });

    test('链接解析出错：退回可见文字查词', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'きく');
      engine.fail = (String id) => id.startsWith('records:');
      expect(
        await c.followLink('entry://きこう'),
        isA<DictBrowseLinkUnresolved>(),
      );
    });

    test('改匹配方式的入口都回调 onMatchChanged（openFromLookup / 多候选链接）', () async {
      final List<HeadwordMatch> changes = <HeadwordMatch>[];
      final DictBrowseController c = make(onMatchChanged: changes.add);
      await c.refreshGroup();
      c.setMatch(HeadwordMatch.exact);
      await c.openFromLookup('DAIJIRIN', 'きく');
      expect(changes, <HeadwordMatch>[
        HeadwordMatch.exact,
        HeadwordMatch.prefix,
      ]);
      expect(
        await c.followLink('entry://きく'),
        isA<DictBrowseLinkOpened>(),
        reason: '同键：不动匹配方式',
      );
      await c.openHeadword('DAIJIRIN', 'あ');
      expect(await c.followLink('entry://きこう'), isA<DictBrowseLinkOpened>());
      // 当前词典（大辞林）没有、广辞苑里有两条完全一致 → 候选，匹配方式切到完全一致。
      engine.keys['KOUJIEN']!.addAll(<String>['みる', 'みる']);
      await c.openHeadword('DAIJIRIN', 'あ');
      expect(await c.followLink('entry://みる'), isA<DictBrowseLinkCandidates>());
      expect(changes.last, HeadwordMatch.exact);
    });

    test('隐藏前缀变了：当前词条的上一条 / 下一条按新前缀重取', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'きか');
      await pumpEventQueue();
      expect(c.article!.previous!.label, 'あ');
      hidden = <String, List<String>>{
        'DAIJIRIN': <String>['あ'],
      };
      await c.reloadAfterHiddenPrefixesChanged();
      expect(c.article!.previous, isNull);
      expect(c.article!.next!.label, 'きく');
    });

    test('词典被删 / 不再可翻阅：阅读区、后退栈与检索结果里不再留着它', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await c.openHeadword('KOUJIEN', 'きく');
      await c.openHeadword('DAIJIRIN', 'きか');
      c.setQuery('きく');
      await pumpEventQueue();
      expect(c.groups.length, 2);
      group = <DictBrowseDictionary>[_koujien];
      engine.keys.remove('DAIJIRIN');
      await c.refreshGroup();
      await pumpEventQueue();
      expect(c.article, isNull);
      expect(c.groups.map((HeadwordGroup g) => g.dictionaryName), <String>[
        'KOUJIEN',
      ]);
      await c.back();
      expect(c.article!.dictionary, 'KOUJIEN');
      engine.log.clear();
      group = <DictBrowseDictionary>[];
      await c.refreshGroup();
      await c.back();
      expect(
        engine.log.where((String l) => l.contains('DAIJIRIN')),
        isEmpty,
        reason: '已删的词典不再被拿去调引擎',
      );
    });

    test('读状态失败：保留上一次的组、阅读位置、后退栈与检索结果，标出错；重试恢复', () async {
      final DictBrowseController c = make();
      await c.refreshGroup();
      await c.openHeadword('KOUJIEN', 'きく');
      await c.openHeadword('DAIJIRIN', 'きか');
      c.setQuery('きく');
      await pumpEventQueue();
      expect(c.groups.length, 2);
      engine.fail = (String id) => id == 'states';
      expect(await c.refreshGroup(), isFalse);
      expect(c.groupFailed, isTrue);
      expect(c.groupLoaded, isTrue, reason: '之前读到过，那一份照用');
      expect(
        c.readyDictionaries.map((DictBrowseDictionary d) => d.name),
        <String>['DAIJIRIN', 'KOUJIEN'],
      );
      expect(c.article?.dictionary, 'DAIJIRIN', reason: '一次读失败不丢阅读位置');
      expect(c.canGoBack, isTrue, reason: '后退栈不清');
      expect(c.groups.length, 2, reason: '检索结果不清');
      engine.fail = null;
      expect(await c.retryGroup(), isTrue);
      expect(c.groupFailed, isFalse);
      expect(c.article?.dictionary, 'DAIJIRIN');
    });

    test('首次读状态就失败：不算「没有词典」，标出错等重试', () async {
      final DictBrowseController c = make();
      engine.fail = (String id) => id == 'states';
      expect(await c.refreshGroup(), isFalse);
      expect(c.groupLoaded, isFalse);
      expect(c.groupFailed, isTrue);
      expect(c.readyDictionaries, isEmpty);
    });

    test('重读乱序：只应用最后一次发起的结果，先发的晚到不覆盖', () async {
      final _QueuedStatesEngine queued = _QueuedStatesEngine(engine.keys);
      final DictBrowseController c = DictBrowseController(
        engine: queued,
        groupOf: (_) => group,
        hiddenPrefixesOf: (_) => const <String>[],
      );
      addTearDown(c.dispose);
      final Future<bool> first = c.refreshGroup();
      final Future<bool> second = c.refreshGroup();
      expect(queued.pending, hasLength(2));
      queued.pending[1].complete(<String, HeadwordIndexState>{
        'DAIJIRIN': HeadwordIndexState.ready,
        'KOUJIEN': HeadwordIndexState.ready,
      });
      expect(await second, isTrue);
      queued.pending[0].complete(<String, HeadwordIndexState>{
        'DAIJIRIN': HeadwordIndexState.missing,
        'KOUJIEN': HeadwordIndexState.unsupported,
      });
      expect(await first, isFalse, reason: '被后一次取代');
      expect(
        c.readyDictionaries.map((DictBrowseDictionary d) => d.name),
        <String>['DAIJIRIN', 'KOUJIEN'],
      );
    });

    test('组由本次状态定：candidatesOf 一次问齐，groupOf 拿到的就是这次的结果', () async {
      final List<Map<String, HeadwordIndexState>> seen =
          <Map<String, HeadwordIndexState>>[];
      engine.stateOverrides['KOUJIEN'] = HeadwordIndexState.unsupported;
      final DictBrowseController c = DictBrowseController(
        engine: engine,
        candidatesOf: () => <String>['DAIJIRIN', 'KOUJIEN'],
        groupOf: (Map<String, HeadwordIndexState> states) {
          seen.add(states);
          return <DictBrowseDictionary>[
            for (final DictBrowseDictionary d in group)
              if (states[d.name] != HeadwordIndexState.unsupported) d,
          ];
        },
        hiddenPrefixesOf: (_) => const <String>[],
      );
      addTearDown(c.dispose);
      await c.refreshGroup();
      expect(engine.statesCalls, 1);
      expect(
        seen.single.keys,
        unorderedEquals(<String>['DAIJIRIN', 'KOUJIEN']),
      );
      expect(c.group.map((DictBrowseDictionary d) => d.name), <String>[
        'DAIJIRIN',
      ]);
      expect(c.stateOf('KOUJIEN'), HeadwordIndexState.unsupported);
    });
  });

  group('付録与带读音的词典', () {
    FakeDictBrowseEngine engine() => FakeDictBrowseEngine(
      <String, List<String>>{
        'DAIJIRIN': <String>['きか', 'きく'],
      },
      specials: <String, List<SpecialKeyGroup>>{
        'DAIJIRIN': <SpecialKeyGroup>[
          for (final String name in <String>['凡例', '活用表'])
            SpecialKeyGroup(
              name: name,
              pages: <SpecialKeyPage>[
                SpecialKeyPage(
                  key: '$name（付録）',
                  page: 0,
                  pageCount: 0,
                  recordCount: 1,
                ),
              ],
            ),
        ],
      },
    );

    test('正文链接指到付録页（键名没有特殊开头）：按付録打开，能翻到下一页', () async {
      final DictBrowseController c = _controller(engine());
      addTearDown(c.dispose);
      await c.refreshGroup();
      await c.openHeadword('DAIJIRIN', 'きく');
      expect(
        await c.followLink('?query=${Uri.encodeComponent('凡例（付録）')}'),
        isA<DictBrowseLinkOpened>(),
      );
      expect(c.article!.location.kind, DictBrowseArticleKind.special);
      expect(c.article!.title, '凡例');
      expect(c.article!.next!.label, '活用表');
      await c.back();
      expect(c.article!.location.key, 'きく');
      expect(c.canGoBack, isFalse);
    });

    test('一行带读音：标题与位置都带上它，同表记的另一读音是另一个位置', () async {
      final DictBrowseController c = _controller(engine());
      addTearDown(c.dispose);
      await c.refreshGroup();
      HeadwordRow row(String reading) => HeadwordRow(
        key: 'きく',
        reading: reading,
        rank: 1,
        canonicalRank: null,
        recordCount: 1,
        isAlias: false,
        foldFallback: false,
        viaAlias: null,
      );
      expect(row('なま').label, 'なま【きく】');
      final Future<void> opening = c.openRow('DAIJIRIN', row('なま'));
      await opening;
      expect(c.article!.location.reading, 'なま');
      await c.openRow('DAIJIRIN', row('き'));
      expect(c.canGoBack, isTrue);
      await c.back();
      expect(c.article!.location.reading, 'なま');
    });
  });
}

/// 每次 [states] 都挂起、由用例按序完成（测重读乱序）。
class _QueuedStatesEngine extends FakeDictBrowseEngine {
  _QueuedStatesEngine(super.keys);

  final List<Completer<Map<String, HeadwordIndexState>>> pending =
      <Completer<Map<String, HeadwordIndexState>>>[];

  @override
  Future<Map<String, HeadwordIndexState>> states(List<String> dictionaries) {
    final Completer<Map<String, HeadwordIndexState>> c =
        Completer<Map<String, HeadwordIndexState>>();
    pending.add(c);
    return c.future;
  }
}
