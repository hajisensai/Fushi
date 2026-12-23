// 复习首页是保活页：切走 tab、上面盖着复习页时它还在树上。看不见时每次写库都不该替它重读
// 十几条查询、重建整页（实测一条笔记 15 条以上查询、一万多个组件）；回到屏上必须补上期间的
// 变化，弹窗盖着时照常刷新。断言只数重建与查询，不看耗时。
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_static_masthead.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import 'srs_test_support.dart';

/// 只有首页的数据来源会读的查询（建牌组这一步自己不读它们）。
const Set<String> _homeOnlyReads = <String>{
  'core:read:deck_tree',
  'core:stats_report',
  'core:read:note_type_counts',
  'core:read:attention',
  'core:scrub_state',
  'core:binding_get',
};

/// 上次 [SrsOpLedger.reset] 以来首页的数据来源重读了哪些。
Set<String> _homeReads() =>
    SrsOpLedger.debugWindow().keys.toSet().intersection(_homeOnlyReads);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  /// [act] 期间 [SrsDeckListPage] 自己重建了几次。
  Future<int> countHomeBuilds(
    WidgetTester tester,
    Future<void> Function() act,
  ) async {
    int builds = 0;
    debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
      if (element.widget is SrsDeckListPage) builds++;
    };
    try {
      await act();
      await srsSettle(tester);
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return builds;
  }

  /// [act] 期间首页内容（[SrsDeckListPage] 之下的布局骨架）重建了几次。
  Future<int> countHomeContentBuilds(
    WidgetTester tester,
    Future<void> Function() act,
  ) async {
    int builds = 0;
    debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
      if (element.widget is FushiPageScaffold) builds++;
    };
    try {
      await act();
      await srsSettle(tester);
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return builds;
  }

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'M3E';

    /// 复习首页挂在 [TickerMode] 可开关的保活格子里（同 HomePage 的保活 tab）。
    Future<
      ({
        SrsDbStore store,
        ValueNotifier<bool> onScreen,
        GlobalKey<NavigatorState> navigator,
      })
    >
    pumpHome(WidgetTester tester) async {
      final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
        openSrsTestStore,
      ))!;
      addTearDown(() => tester.runAsync(db.close));
      final ValueNotifier<bool> onScreen = ValueNotifier<bool>(true);
      addTearDown(onScreen.dispose);
      final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
      final SrsTestAppModel app = SrsTestAppModel();
      await ensureMemoryPrefs(app, tester: tester);
      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => app),
            ...srsTestDonationOverrides,
            srsStoreProvider.overrideWith((Ref ref) async => store),
            srsRwkvServiceProvider.overrideWith((Ref ref) async => null),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navigator,
              theme: buildFushiThemeData(
                scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                textTheme: Typography.material2021().black,
                glass: FushiGlassMaterial.off,
                glassDesign: apple,
              ),
              builder: (BuildContext context, Widget? child) =>
                  FushiGlassScope(child: child!),
              home: ValueListenableBuilder<bool>(
                valueListenable: onScreen,
                child: const SrsDeckListPage(),
                builder: (BuildContext context, bool on, Widget? child) =>
                    Offstage(
                      offstage: !on,
                      child: TickerMode(enabled: on, child: child!),
                    ),
              ),
            ),
          ),
        ),
      );
      await srsSettle(tester);
      return (store: store, onScreen: onScreen, navigator: navigator);
    }

    testWidgets('[$ds] tab 藏着时写库不重读、不重建；切回来看到期间的变化', (
      WidgetTester tester,
    ) async {
      final home = await pumpHome(tester);
      home.onScreen.value = false;
      await srsSettle(tester);
      SrsOpLedger.reset();

      final int builds = await countHomeBuilds(
        tester,
        () => tester.runAsync(() => home.store.createDeck('HiddenDeck')),
      );
      expect(builds, 0);
      expect(_homeReads(), isEmpty);

      home.onScreen.value = true;
      await srsSettle(tester);
      expect(find.text('HiddenDeck'), findsWidgets);

      // 期间没有变化的切走切回：还是原来那份画面。
      final int recycled = await countHomeContentBuilds(tester, () async {
        home.onScreen.value = false;
        await srsSettle(tester);
        home.onScreen.value = true;
      });
      expect(recycled, 0);

      // 回来之后重新订阅：再写一次照常刷新。
      await tester.runAsync(() => home.store.createDeck('AfterReturn'));
      await srsSettle(tester);
      expect(find.text('AfterReturn'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('[$ds] 整页路由盖着时不重读，返回后是新数据；弹窗盖着时照常刷新', (
      WidgetTester tester,
    ) async {
      final home = await pumpHome(tester);
      home.navigator.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => const Scaffold(),
        ),
      );
      await srsSettle(tester);
      SrsOpLedger.reset();
      final int builds = await countHomeBuilds(
        tester,
        () => tester.runAsync(() => home.store.createDeck('Covered')),
      );
      expect(builds, 0);
      expect(_homeReads(), isEmpty);
      home.navigator.currentState!.pop();
      await srsSettle(tester);
      expect(find.text('Covered'), findsWidgets);

      showDialog<void>(
        context: home.navigator.currentContext!,
        builder: (BuildContext context) => const Dialog(child: Text('dialog')),
      ).ignore();
      await srsSettle(tester);
      expect(find.text('dialog'), findsOneWidget);
      await tester.runAsync(() => home.store.createDeck('UnderDialog'));
      await srsSettle(tester);
      expect(find.text('UnderDialog'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('[$ds] 在屏上时写一次库只为变了的结果重建', (WidgetTester tester) async {
      final home = await pumpHome(tester);
      SrsOpLedger.reset();
      final int builds = await countHomeBuilds(
        tester,
        () => tester.runAsync(() => home.store.createDeck('Visible')),
      );
      expect(find.text('Visible'), findsWidgets);
      expect(_homeReads(), _homeOnlyReads, reason: '对照：在屏上时这些都重读');
      // 只有牌组列表与统计两份数据换了；修前每个来源开始重读 / 读完各重建一次（十几次）。
      expect(builds, inInclusiveRange(1, 2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('[$ds] 在屏上时记一条笔记：只重建它的牌组与祖先，每种内核读取最多一遍', (
      WidgetTester tester,
    ) async {
      final home = await pumpHome(tester);
      final SrsDbStore store = home.store;
      Future<void> addNote(String deckId, String word) => store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        deckId: deckId,
        fieldsById: <String, String>{
          srsLapisFieldId(store.profileUid, 'Expression'): word,
        },
      );
      late final String parent;
      late final String child;
      late final String other;
      await tester.runAsync(() async {
        parent = await store.createDeck('Parent');
        child = await store.createDeck('Child', parentId: parent);
        other = await store.createDeck('Other');
        await addNote(child, '猫');
        await addNote(other, '犬');
      });
      await srsSettle(tester);

      final Map<String, int> rows = <String, int>{};
      int heatmaps = 0;
      int mastheads = 0;
      Future<void> count(Future<void> Function() act) async {
        rows.clear();
        heatmaps = 0;
        mastheads = 0;
        debugOnRebuildDirtyWidget = (Element element, bool _) {
          final Widget w = element.widget;
          switch ('${w.runtimeType}') {
            case '_DeckRow':
              // 行是首页库里的私有组件，只能按名字认、动态取它的牌组。
              final SrsDeckSummary deck =
                  // ignore: avoid_dynamic_calls
                  (w as dynamic).deck as SrsDeckSummary;
              rows.update(deck.deck.id, (int n) => n + 1, ifAbsent: () => 1);
            case '_SrsHeatmapCard' || '_AppleSrsStreakCard':
              heatmaps++;
          }
          if (w is FushiStaticMasthead) mastheads++;
        };
        try {
          await tester.runAsync(act);
          await srsSettle(tester);
        } finally {
          debugOnRebuildDirtyWidget = null;
        }
      }

      SrsOpLedger.reset();
      await count(() => addNote(child, '鳥'));
      expect(rows, <String, int>{parent: 1, child: 1});
      expect(heatmaps, 0, reason: '新笔记不改逐日复习数');
      expect(mastheads, 0);
      // 统计按范围各一条：全库一条、详情里的牌组一条。
      final Iterable<String> twice = SrsOpLedger.debugWindow().keys.where(
        (String op) =>
            op.startsWith('core:read:') &&
            SrsOpLedger.debugWindow()[op]!.count > 1,
      );
      expect(twice, isEmpty);
      expect(SrsOpLedger.debugWindow()['core:stats_report']!.count, 2);
      expect(find.textContaining('3 '), findsWidgets, reason: '张数合计跟着变');

      // 沿用的行不许旧：设置（名字）、作答、收起各自照常反映出来。
      await count(
        () => store.editField(
          SrsEntityKind.deck,
          other,
          SrsFieldKeys.name,
          'Other 2',
        ),
      );
      expect(find.text('Other 2'), findsWidgets);
      expect(rows.keys, <String>[other]);

      final String card = (await tester.runAsync(
        () => store.cardIdsInDecks(<String>{other}),
      ))!.single;
      await count(() => store.answer(card, 3));
      // 学完后默认选中的牌组换成下一个有活的顶层牌组，那一行的高亮跟着变。
      expect(rows.keys.toSet(), <String>{other, parent});
      expect(heatmaps, greaterThan(0), reason: '复习一次，热力图要变');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
