// 复习卡片浏览页：搜索（语法 / 按字段）、多选 + 批量 + 撤销、预览（窄屏预览页 / 宽屏分栏 +
// 键盘），MD3 与 Apple 两套设计系统。
//
// 内存库 + 确定性假排程内核；卡面经 srsCardFaceBuilderProvider 换成纯文本实现。
// 数据库读写一律放 tester.runAsync（fake zone 里 await 真异步会挂死）。
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_views.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/adaptive/page_backdrop_style.dart';
import 'package:fushi/src/utils/components/fushi_backdrop_frost.dart'
    show FushiBackdropFrostPlate;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiCard, kFushiHeaderOverflowMenuKey;
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart'
    show FushiCheckbox, FushiFilledButton;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiGroupedListItem;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_browse.dart' show srsDeckQuery;
import 'package:fushi_engine/srs/srs_browse_ops.dart'
    show srsBatchMoveCards, srsBatchSetDue, srsBatchSetSuspended;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show
        FushiFsrs,
        SrsEntityKind,
        SrsFieldKeys,
        SrsNoteView,
        SrsCustomStudyMode,
        SrsCustomStudyState,
        SrsDeckTree,
        SrsSourceRef,
        SrsTemplateDef;
import 'package:material_ui/material_ui.dart';

import 'srs_test_support.dart';
import 'support/srs_write_settle.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/shortcut_scope.dart';

/// 每个测试一个可拨的时钟：笔记的新建时间确定、互不相同（默认排序按它）。
SrsTestClock _clock = SrsTestClock();

Future<SrsDbStore> _openStore(WidgetTester tester) async {
  _clock = SrsTestClock();
  final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
    () => openSrsTestStore(clock: _clock),
  ))!;
  addTearDown(() => tester.runAsync(db.close));
  return store;
}

Future<String> _add(
  WidgetTester tester,
  SrsDbStore store,
  String expression,
  String definition,
) async {
  final String id = (await tester.runAsync(
    () => store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): expression,
        srsLapisFieldId(kSrsTestProfile, 'MainDefinition'): definition,
      },
    ),
  ))!;
  _clock.advance(const Duration(seconds: 1));
  return id;
}

Future<void> _settle(WidgetTester tester, {int rounds = 12}) async {
  await srsSettle(tester, minRounds: rounds);
}

/// 加一条带出处的 Lapis 笔记。
Future<String> _addSourced(
  WidgetTester tester,
  SrsDbStore store,
  String expression,
  String definition,
  SrsSourceRef? source, {
  String? deckId,
}) async {
  final String id = (await tester.runAsync(
    () => store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      deckId: deckId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): expression,
        srsLapisFieldId(kSrsTestProfile, 'MainDefinition'): definition,
      },
      source: source,
    ),
  ))!;
  _clock.advance(const Duration(seconds: 1));
  return id;
}

SrsSourceRef _book(String key, String title) => SrsSourceRef.book(
  bookKey: key,
  sectionIndex: 0,
  charStart: 0,
  title: title,
);

/// 双击（两次点击之间留出双击识别的间隔）。
Future<void> _doubleTap(WidgetTester tester, Finder f) async {
  await tester.tap(f);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(f);
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _pump(
  WidgetTester tester, {
  required SrsDbStore store,
  bool apple = false,
  Size size = const Size(500, 900),
  Widget page = const SrsBrowsePage(),
  AppModel? app,
  List<Override> overrides = const <Override>[],
  bool backdrop = false,
  GlobalKey<NavigatorState>? navigatorKey,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final AppModel appModel = app ?? SrsTestAppModel();
  await ensureMemoryPrefs(appModel, tester: tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => appModel),
        ...srsTestDonationOverrides,
        srsStoreProvider.overrideWith((Ref ref) async => store),
        ...overrides,
        srsCardFaceBuilderProvider.overrideWithValue(
          (BuildContext context, SrsCardFace face) =>
              SrsPlainCardFace(face: face),
        ),
      ],
      child: TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            navigatorKey: navigatorKey,
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: apple,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            // backdrop：像路由层那样垫页面背景（背景图 / 形状），页底换成透明。
            home: backdrop ? FushiPageBackdrop(child: page) : page,
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

Future<List<SrsCardCacheRow>> _cards(
  WidgetTester tester,
  SrsDbStore store,
) async => (await tester.runAsync(store.allCardRows))!;

/// 点批量菜单里的一项：菜单比屏幕高，靠下的项先滚进来。
Future<void> _tapBatchItem(WidgetTester tester, String label) async {
  final Finder item = find.text(label).last;
  await tester.ensureVisible(item);
  await _settle(tester, rounds: 3);
  await tester.tap(item);
}

/// 含 [text] 的那一行的勾选框（多选态才有）。
Finder _checkOf(String text) => find.descendant(
  of: find.ancestor(
    of: _row(text),
    matching: find.byWidgetPredicate(
      (Widget w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('srs-browse-row-'),
    ),
  ),
  matching: find.byType(FushiCheckbox),
);

Finder _row(String text) => find.descendant(
  of: find.byWidgetPredicate(
    (Widget w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('srs-browse-row-'),
  ),
  matching: find.text(text),
);

Future<void> _search(WidgetTester tester, String query) async {
  await tester.enterText(
    find.descendant(
      of: find.byKey(const ValueKey<String>('srs-browse-search')),
      matching: find.byType(EditableText),
    ),
    query,
  );
  await tester.pump(const Duration(milliseconds: 250));
  await _settle(tester, rounds: 3);
}

/// 在 [deckId] 牌组里加一条 Lapis 笔记（null = 默认牌组）。
Future<String> _addIn(
  WidgetTester tester,
  SrsDbStore store,
  String expression, {
  String? deckId,
}) async {
  final String id = (await tester.runAsync(
    () => store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      deckId: deckId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): expression,
        srsLapisFieldId(kSrsTestProfile, 'MainDefinition'): 'x',
      },
    ),
  ))!;
  _clock.advance(const Duration(seconds: 1));
  return id;
}

void _expectNativeSearch() => FushiFsrs.instance;

/// 浏览页每条用例都开一本真库、真渲染整页，合在一个文件里要两分钟，分成两个测试文件跑。
enum SrsBrowsePart {
  /// 两套外观各跑一遍的用例：搜索、多选、牌组菜单、重新定位、拖动连选。
  both,

  /// 只跑一套外观的用例：预览、检查器、表格、选列、健康条。
  single,
}

/// 两套外观各跑一遍的用例：搜索、多选、牌组菜单、重新定位、拖动连选。
void main() => srsBrowsePageTests(SrsBrowsePart.both);

void srsBrowsePageTests(SrsBrowsePart part) {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  if (part == SrsBrowsePart.both) {
    for (final bool apple in <bool>[false, true]) {
      final String ds = apple ? 'Apple' : 'MD3';

      testWidgets('[$ds] 搜索：字段限定语法、按字段的关键字搜索、语法错误给出提示', (
        WidgetTester tester,
      ) async {
        // 搜索求值只有 Rust 实现（native/fushi_fsrs/src/search.rs）：库缺失直接判红，不 skip。
        FushiFsrs.instance;
        final SrsDbStore store = await _openStore(tester);
        await _add(tester, store, '食べる', 'to eat');
        await _add(tester, store, '飲む', 'to drink');
        await _pump(tester, store: store, apple: apple);
        expect(_row('食べる'), findsOneWidget);
        expect(_row('飲む'), findsOneWidget);

        await _search(tester, 'MainDefinition:*drink*');
        expect(_row('飲む'), findsOneWidget);
        expect(_row('食べる'), findsNothing);

        await _search(tester, '(broken');
        expect(
          find.byKey(const ValueKey<String>('srs-browse-search-error')),
          findsOneWidget,
        );

        // 不记语法：搜索范围选 MainDefinition，再输关键字。
        await tester.tap(
          find.byKey(const ValueKey<String>('srs-browse-field')),
        );
        await _settle(tester, rounds: 4);
        await tester.tap(find.text('MainDefinition').last);
        await _settle(tester, rounds: 4);
        await _search(tester, 'EAT');
        expect(_row('食べる'), findsOneWidget);
        expect(_row('飲む'), findsNothing);
        await _unmount(tester);
      });

      testWidgets('[$ds] 多选（长按）→ 批量暂停 → 撤销', (WidgetTester tester) async {
        final SrsDbStore store = await _openStore(tester);
        await _add(tester, store, '食べる', 'to eat');
        await _add(tester, store, '飲む', 'to drink');
        await _add(tester, store, '走る', 'to run');
        await _pump(tester, store: store, apple: apple);

        await tester.longPress(_row('食べる'));
        await _settle(tester, rounds: 3);
        await tester.tap(_row('飲む'));
        await _settle(tester, rounds: 3);
        expect(find.text(t.srs_browse_selected_count(n: 2)), findsWidgets);

        // 窄窗下「撤销」可能收在页头「⋯」里（Apple iOS 档顶栏最多平铺 3 颗）。它
        // 在哪由宽度与优先级定，不随启用 / 禁用变：写入前（禁用）与写入后（启用）
        // 必须在同一处，不能一启用就跳进「⋯」。
        const ValueKey<String> undoKey = ValueKey<String>('srs_browse_undo');
        const ValueKey<String> batchKey = ValueKey<String>('srs_browse_batch');
        final bool undoInlineBefore = find.byKey(undoKey).evaluate().isNotEmpty;

        await tester.tap(find.byKey(batchKey).first);
        await _settle(tester, rounds: 4);
        await srsUntilWritten(
          tester,
          () => tester.tap(find.text(t.srs_browse_toggle_suspend).last),
          // 写入流程走完（不再置忙）：撤销平铺时等它可按；收在「⋯」里时看不到它，
          // 等同一忙态门控的「批量操作」（选中态恒外露）重新可按。
          until: () => srsToolbarItemEnabled(
            tester,
            find.byKey(undoKey).evaluate().isNotEmpty ? undoKey : batchKey,
          ),
        );
        expect(
          find.byKey(undoKey).evaluate().isNotEmpty,
          undoInlineBefore,
          reason: '撤销的摆放不随启用态变',
        );
        final List<SrsCardCacheRow> after = await _cards(tester, store);
        expect(after.where((SrsCardCacheRow c) => c.suspended), hasLength(2));

        await srsUntilWritten(tester, () async {
          if (undoInlineBefore) {
            await tester.tap(find.byKey(undoKey).first);
            return;
          }
          await tester.tap(find.byKey(kFushiHeaderOverflowMenuKey).first);
          await _settle(tester, rounds: 4);
          // 收进「⋯」的动作按 label ?? tooltip 出菜单项（Apple 菜单不保留 key）。
          await tester.tap(find.text('${t.undo} (Ctrl+Z)').last);
        });
        final List<SrsCardCacheRow> undone = await _cards(tester, store);
        expect(undone.where((SrsCardCacheRow c) => c.suspended), isEmpty);
        await _unmount(tester);
      });
      testWidgets('[$ds] 牌组菜单「浏览此牌组的卡片」：宽屏「⋯」与窄屏长按（含默认牌组）带 deck: 查询打开浏览页', (
        WidgetTester tester,
      ) async {
        _expectNativeSearch();
        final SrsDbStore store = await _openStore(tester);
        final String jp = (await tester.runAsync(
          () => store.ensureDeckPath('JP'),
        ))!;
        final String n3 = (await tester.runAsync(
          () => store.ensureDeckPath('JP::N3'),
        ))!;
        await _addIn(tester, store, '食べる');
        await _addIn(tester, store, '飲む', deckId: jp);
        await _addIn(tester, store, '走る', deckId: n3);

        // 宽屏：右键牌组行（行尾不放「⋯」；右栏详情也有同名，按行取）。
        await _pump(
          tester,
          store: store,
          apple: apple,
          size: const Size(1100, 900),
          page: const SrsDeckListPage(),
        );
        // 复习主页的色块头部（PR #3397）比旧头部高：牌组行可能排在首屏底边外，
        // 像用户一样先滚进视口再右键。
        // 排在视口外的行算 offstage，滚之前按 skipOffstage: false 找。
        final Finder jpRow = find.descendant(
          of: find.byKey(ValueKey<String>('srs-deck-$jp'), skipOffstage: false),
          matching: find.text('JP', skipOffstage: false),
        );
        await tester.ensureVisible(jpRow);
        await _settle(tester);
        await tester.tap(jpRow, buttons: kSecondaryButton);
        await _settle(tester, rounds: 4);
        expect(find.text(t.srs_deck_browse_cards), findsOneWidget);
        // Apple 菜单按 value / child 重建菜单项（不保留 key），按文案点。
        await tester.tap(find.text(t.srs_deck_browse_cards));
        await _settle(tester);
        final SrsBrowsePage page = tester.widget<SrsBrowsePage>(
          find.byType(SrsBrowsePage),
        );
        expect(page.initialQuery, srsDeckQuery('JP'));
        expect(page.initialQuery, 'deck:"JP"');
        // 含子牌组（Anki deck: 语义），不含默认牌组的卡。
        expect(_row('飲む'), findsOneWidget);
        expect(_row('走る'), findsOneWidget);
        expect(_row('食べる'), findsNothing);
        await _unmount(tester);

        // 窄屏：长按默认牌组行弹同一份菜单，默认牌组同样可用。
        await _pump(
          tester,
          store: store,
          apple: apple,
          size: const Size(412, 915),
          page: const SrsDeckListPage(),
        );
        await tester.ensureVisible(find.text('Default', skipOffstage: false));
        await _settle(tester);
        await tester.longPress(find.text('Default'));
        await _settle(tester, rounds: 4);
        expect(find.text(t.srs_deck_browse_cards), findsOneWidget);
        await tester.tap(find.text(t.srs_deck_browse_cards));
        await _settle(tester);
        expect(
          tester.widget<SrsBrowsePage>(find.byType(SrsBrowsePage)).initialQuery,
          'deck:"Default"',
        );
        expect(_row('食べる'), findsOneWidget);
        expect(_row('飲む'), findsNothing);
        await _unmount(tester);
      });

      testWidgets('[$ds] BUG-5920：宽屏检查器编辑页签的字段坐在卡上，不直接压在页底（背景图）上', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await _add(tester, store, '素人', 'amateur');
        await _pump(
          tester,
          store: store,
          apple: apple,
          size: const Size(1300, 900),
        );

        // Apple 的分段控件按文字重建分段（不带 Text 的 key）：两套都按页签文字点。
        await tester.tap(
          find
              .descendant(
                of: find.byKey(const ValueKey<String>('srs-browse-inspector')),
                matching: find.text(t.srs_browse_tab_edit),
              )
              .first,
        );
        await _settle(tester, rounds: 6);

        final Finder panel = find.byKey(
          const ValueKey<String>('srs-browse-edit-panel'),
        );
        expect(panel, findsOneWidget);
        expect(tester.widget(panel), isA<FushiCard>());
        // 字段列表与字段编辑器（含字段名、提示小字）都在卡里（列表是懒构建，
        // 末尾的标签框在这个窗口高度下还没建出来，由列表在卡里间接保证）。
        for (final String key in <String>[
          'srs-browse-edit-fields',
          'srs-browse-field-Expression',
          'srs-browse-field-MainDefinition',
        ]) {
          expect(
            find.descendant(
              of: panel,
              matching: find.byKey(ValueKey<String>(key)),
            ),
            findsOneWidget,
            reason: '$key 不在编辑页签的卡里',
          );
        }
        // 卡占满检查器的内容区：卡下沿之下没有露在页底上的字段。
        final Rect card = tester.getRect(panel);
        final Rect list = tester.getRect(
          find.byKey(const ValueKey<String>('srs-browse-edit-fields')),
        );
        expect(card.contains(list.topLeft), isTrue);
        expect(card.contains(list.bottomRight - const Offset(1, 1)), isTrue);
        await _unmount(tester);
      });

      testWidgets('[$ds] BUG-5920：自定义背景图下检查器三个页签直接压在页底上的说明字与按钮行都垫毛玻璃，评分记录成组', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String noteId = await _add(tester, store, '素人', 'amateur');
        await tester.runAsync(() async {
          final String cardId = (await store.cardsOfNote(noteId)).first.id;
          await store.answer(cardId, 3);
          await store.answer(cardId, 1);
        });
        final PageBackdropSettings saved = pageBackdropSettings.value;
        addTearDown(() => pageBackdropSettings.value = saved);
        // 不存在的文件：图片层画空，这里只验「页底是自定义图片」这条分支。
        pageBackdropSettings.value = const PageBackdropSettings(
          preset: PageBackdropPreset.custom,
          landscapeImagePath: 'missing-wallpaper.png',
        );
        await _pump(
          tester,
          store: store,
          apple: apple,
          size: const Size(1300, 900),
          backdrop: true,
        );
        Finder plateIn(String key) => find.descendant(
          of: find.byKey(ValueKey<String>(key)),
          matching: find.byType(FushiBackdropFrostPlate),
        );
        Future<void> openTab(String label) async {
          await tester.tap(
            find
                .descendant(
                  of: find.byKey(
                    const ValueKey<String>('srs-browse-inspector'),
                  ),
                  matching: find.text(label),
                )
                .first,
          );
          await _settle(tester, rounds: 6);
        }

        // 预览：卡面上方的说明行、卡面下的按钮行、三页共用的底栏。
        expect(plateIn('srs-browse-preview-caption'), findsOneWidget);
        expect(plateIn('srs-browse-preview-controls'), findsOneWidget);
        expect(plateIn('srs-browse-inspector-actions'), findsOneWidget);

        // 历史：「添加于」小字垫毛玻璃；两次评分读作一组分段卡。
        await openTab(t.srs_browse_tab_history);
        expect(plateIn('srs-browse-history-added'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('srs-browse-history')),
            matching: find.byType(FushiGroupedListItem),
          ),
          findsNWidgets(2),
        );

        // 编辑：字段坐在卡上。
        await openTab(t.srs_browse_tab_edit);
        expect(
          tester.widget(
            find.byKey(const ValueKey<String>('srs-browse-edit-panel')),
          ),
          isA<FushiCard>(),
        );
        expect(plateIn('srs-browse-inspector-actions'), findsOneWidget);
        await _unmount(tester);
      });
    }
  }

  if (part == SrsBrowsePart.single) {
    test('srsDeckQuery：通配符 / 反斜杠 / 引号转义成字面量，层级 :: 原样保留', () {
      expect(srsDeckQuery('A::B c'), 'deck:"A::B c"');
      expect(srsDeckQuery(r'x_y*z"q\w'), r'deck:"x\_y\*z\"q\\w"');
    });

    testWidgets('BUG-3617：牌组已不存在的卡在浏览页归默认牌组，deck:Default 筛得到', (
      WidgetTester tester,
    ) async {
      _expectNativeSearch();
      final SrsDbStore store = await _openStore(tester);
      final String jp = (await tester.runAsync(
        () => store.ensureDeckPath('JP'),
      ))!;
      await _addIn(tester, store, '食べる');
      final String orphan = await _addIn(tester, store, '飲む');
      await _addIn(tester, store, '走る', deckId: jp);
      // 卡片指向一个本机不存在的牌组（别的设备删了牌组 / 移动先于牌组同步到）。
      final List<String> orphanCards = <String>[
        for (final SrsCardCacheRow c in await _cards(tester, store))
          if (c.noteId == orphan) c.id,
      ];
      await tester.runAsync(
        () => srsBatchMoveCards(store, orphanCards, 'deck-gone-elsewhere'),
      );
      expect(
        (await _cards(tester, store))
            .where((SrsCardCacheRow c) => c.noteId == orphan)
            .map((SrsCardCacheRow c) => c.deckId),
        everyElement('deck-gone-elsewhere'),
      );

      await _pump(
        tester,
        store: store,
        page: SrsBrowsePage(initialQuery: srsDeckQuery('Default')),
      );
      expect(_row('食べる'), findsOneWidget);
      expect(_row('飲む'), findsOneWidget, reason: '孤儿卡归默认牌组');
      expect(_row('走る'), findsNothing);
      expect(
        find.descendant(
          of: find.byWidgetPredicate(
            (Widget w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith(
                  'srs-browse-row-',
                ),
          ),
          matching: find.textContaining('Default'),
        ),
        findsNWidgets(2),
        reason: '孤儿卡的牌组名显示为默认牌组（以前是空）',
      );
      await _unmount(tester);
    });

    testWidgets('批量删除需要确认；全选 + 改旗标', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      await _add(tester, store, '食べる', 'to eat');
      await _add(tester, store, '飲む', 'to drink');
      await _pump(tester, store: store);

      await tester.tap(find.byKey(const ValueKey<String>('srs_browse_select')));
      await _settle(tester, rounds: 3);
      await tester.tap(
        find.byKey(const ValueKey<String>('srs_browse_select_all')),
      );
      await _settle(tester, rounds: 3);
      await tester.tap(find.byKey(const ValueKey<String>('srs_browse_batch')));
      await _settle(tester, rounds: 4);
      await tester.tap(find.text(t.srs_card_flag).last);
      await _settle(tester, rounds: 4);
      await srsUntilWritten(
        tester,
        () => tester.tap(find.text(t.srs_flag_blue).last),
        until: () => srsToolbarItemEnabled(
          tester,
          const ValueKey<String>('srs_browse_undo'),
        ),
      );
      expect(
        (await _cards(tester, store)).every((SrsCardCacheRow c) => c.flag == 4),
        isTrue,
      );

      await tester.tap(find.byKey(const ValueKey<String>('srs_browse_batch')));
      await _settle(tester, rounds: 4);
      await _tapBatchItem(tester, t.srs_browse_delete_notes);
      await _settle(tester, rounds: 4);
      expect(find.text(t.srs_browse_delete_confirm(n: 2)), findsOneWidget);
      await tester.tap(find.text(t.cancel).last);
      await _settle(tester, rounds: 4);
      expect((await tester.runAsync(store.listNotes))!, hasLength(2));

      await tester.tap(find.byKey(const ValueKey<String>('srs_browse_batch')));
      await _settle(tester, rounds: 4);
      await _tapBatchItem(tester, t.srs_browse_delete_notes);
      await _settle(tester, rounds: 4);
      await srsUntilWritten(
        tester,
        () => tester.tap(find.text(t.srs_note_delete).last),
      );
      expect((await tester.runAsync(store.listNotes))!, isEmpty);
      await _unmount(tester);
    });

    testWidgets('窄屏：点一行进预览页，翻面、下一张', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      await _add(tester, store, '食べる', 'to eat');
      await _add(tester, store, '飲む', 'to drink');
      await _pump(tester, store: store);
      // 默认按新建时间降序：飲む 在前。
      await tester.tap(_row('飲む'));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('srs-face-question')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('srs-preview-flip')));
      await _settle(tester, rounds: 4);
      expect(
        find.byKey(const ValueKey<String>('srs-face-answer')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('srs-preview-next')));
      await _settle(tester);
      final Text question = tester.widget<Text>(
        find.byKey(const ValueKey<String>('srs-face-question')),
      );
      expect(question.data, contains('食べる'));
      await _unmount(tester);
    });

    testWidgets('宽屏：列表 + 预览分栏；↓ 换卡、Enter 翻面、Ctrl+A 全选、Esc 取消', (
      WidgetTester tester,
    ) async {
      final SrsDbStore store = await _openStore(tester);
      await _add(tester, store, '食べる', 'to eat');
      await _add(tester, store, '飲む', 'to drink');
      await _pump(tester, store: store, size: const Size(1300, 900));
      expect(
        find.byKey(const ValueKey<String>('srs-browse-preview')),
        findsOneWidget,
      );
      String question() => tester
          .widget<Text>(find.byKey(const ValueKey<String>('srs-face-question')))
          .data!;
      expect(question(), contains('飲む'));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await _settle(tester);
      expect(question(), contains('食べる'));

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester, rounds: 4);
      expect(
        find.byKey(const ValueKey<String>('srs-face-answer')),
        findsOneWidget,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _settle(tester, rounds: 3);
      expect(find.text(t.srs_browse_selected_count(n: 2)), findsWidgets);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester, rounds: 3);
      expect(find.text(t.srs_browse_selected_count(n: 2)), findsNothing);
      await _unmount(tester);
    });

    testWidgets('排序：切到「排序字段」升序，再切升降序', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      await _add(tester, store, 'b', 'x');
      await _add(tester, store, 'a', 'y');
      await _add(tester, store, 'c', 'z');
      await _pump(tester, store: store);
      double y(String text) => tester.getTopLeft(_row(text)).dy;

      await tester.tap(find.byKey(const ValueKey<String>('srs-browse-sort')));
      await _settle(tester, rounds: 4);
      await tester.tap(find.text(t.srs_browse_sort_sort_field).last);
      await _settle(tester, rounds: 4);
      // 默认降序。
      expect(y('c') < y('b') && y('b') < y('a'), isTrue);
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-direction')),
      );
      await _settle(tester, rounds: 4);
      expect(y('a') < y('b') && y('b') < y('c'), isTrue);
      await _unmount(tester);
    });
  }

  if (part == SrsBrowsePart.both) {
    for (final bool apple in <bool>[false, true]) {
      testWidgets(
        '[${apple ? 'Apple' : 'MD3'}] 重新定位新卡：按位置排、改选项实时预览、确认只写位置、Ctrl+Z 撤销',
        (WidgetTester tester) async {
          final SrsDbStore store = await _openStore(tester);
          for (final String w in <String>['一', '二', '三']) {
            await _add(tester, store, w, 'x');
          }
          await _pump(tester, store: store, apple: apple);
          // 默认按新建时间降序（三、二、一）：重新定位按这个顺序编号。
          await tester.longPress(_row('三'));
          await _settle(tester, rounds: 3);
          await tester.tap(_row('一'));
          await _settle(tester, rounds: 3);
          await tester.tap(
            find.byKey(const ValueKey<String>('srs_browse_batch')).first,
          );
          await _settle(tester, rounds: 4);
          await _tapBatchItem(tester, t.srs_browse_reposition);
          await _settle(tester);
          // 牌组缺省按词频出新卡：说明位置在那里不起作用。
          expect(
            find.text(t.srs_browse_reposition_by_frequency(n: 2)),
            findsOneWidget,
          );
          await tester.enterText(
            find.descendant(
              of: find.byKey(const ValueKey<String>('srs-reposition-start')),
              matching: find.byType(EditableText),
            ),
            '5',
          );
          await _settle(tester, rounds: 3);
          expect(find.text('— → 5'), findsOneWidget);
          expect(find.text('— → 6'), findsOneWidget);
          final Finder preview = find.byKey(
            const ValueKey<String>('srs-reposition-preview'),
          );
          expect(
            find.descendant(of: preview, matching: find.text('三')),
            findsOneWidget,
          );
          await srsUntilWritten(
            tester,
            () => tester.tap(
              find.byKey(const ValueKey<String>('srs-reposition-apply')),
            ),
          );
          await _settle(tester);
          List<int?> positions(List<SrsCardCacheRow> rows) =>
              <int?>[for (final SrsCardCacheRow c in rows) c.newPosition]
                ..sort((int? a, int? b) => (a ?? 99).compareTo(b ?? 99));
          expect(positions(await _cards(tester, store)), <int?>[5, 6, null]);
          expect(
            find.textContaining(t.srs_browse_position(n: 5)),
            findsOneWidget,
          );

          // 按位置查看：选「新卡位置」直接是从前往后，没排过的在最后。
          await tester.tap(
            find.byKey(const ValueKey<String>('srs-browse-sort')),
          );
          await _settle(tester, rounds: 4);
          await tester.ensureVisible(
            find.text(t.srs_browse_sort_position).last,
          );
          await tester.tap(find.text(t.srs_browse_sort_position).last);
          await _settle(tester);
          double y(String text) => tester.getTopLeft(_row(text)).dy;
          expect(y('三') < y('一') && y('一') < y('二'), isTrue);

          await srsUntilWritten(tester, () async {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          });
          expect(positions(await _cards(tester, store)), <int?>[
            null,
            null,
            null,
          ]);
          await _unmount(tester);
        },
      );
    }

    for (final bool apple in <bool>[false, true]) {
      testWidgets(
        '[${apple ? 'Apple' : 'MD3'}] 拖动连选：勾选框竖拖加选 / 取消、拖回恢复、松手报数；行上竖滑照常滚动',
        (WidgetTester tester) async {
          final SrsDbStore store = await _openStore(tester);
          for (int i = 0; i < 14; i++) {
            await _add(tester, store, 'w${i.toString().padLeft(2, '0')}', 'x');
          }
          // 提示画在应用的 overlay 上：装上 navigator key 才看得到。
          final GlobalKey<NavigatorState> navigator =
              GlobalKey<NavigatorState>();
          FushiToast.navigatorKey = navigator;
          addTearDown(FushiToast.debugReset);
          await _pump(
            tester,
            store: store,
            apple: apple,
            navigatorKey: navigator,
          );
          // 长按进多选（选中这一行），再点掉它：从一条没选开始。
          await tester.longPress(_row('w13'));
          await _settle(tester);
          await tester.tap(_row('w13'));
          await _settle(tester);
          Finder check(String word) => _checkOf(word);
          bool on(String word) =>
              tester.widget<FushiCheckbox>(check(word)).value ?? false;

          // 新的在上：w13、w12、w11、w10……
          TestGesture g = await tester.startGesture(
            tester.getCenter(check('w13')),
          );
          await g.moveTo(tester.getCenter(check('w10')));
          await _settle(tester, rounds: 3);
          expect(
            <bool>[
              for (final String w in <String>['w13', 'w12', 'w11', 'w10'])
                on(w),
            ],
            <bool>[true, true, true, true],
          );
          await g.moveTo(tester.getCenter(check('w11')));
          await g.up();
          await _settle(tester);
          expect(on('w11'), isTrue);
          expect(on('w10'), isFalse, reason: '拖回来：离开范围的行恢复原状');
          // 标题一处 + 松手的提示一处。
          expect(
            find.text(t.srs_browse_selected_count(n: 3)),
            findsAtLeastNWidgets(2),
          );
          FushiToast.debugReset();
          await _settle(tester, rounds: 3);

          // 从已选中的行起手 = 一路取消。
          g = await tester.startGesture(tester.getCenter(check('w12')));
          await g.moveTo(tester.getCenter(check('w11')));
          await g.up();
          await _settle(tester);
          expect(
            <bool>[on('w13'), on('w12'), on('w11')],
            <bool>[true, false, false],
          );

          // 多选中，从行的文字上竖滑仍是滚动。
          final double y = tester.getTopLeft(_row('w11')).dy;
          await tester.drag(find.text('w11').first, const Offset(0, -80));
          await _settle(tester);
          expect(tester.getTopLeft(_row('w11')).dy, lessThan(y - 20));
          expect(on('w13') || on('w12') || on('w11'), isTrue);
          expect(
            find.text(t.srs_browse_selected_count(n: 1)),
            findsAtLeastNWidgets(1),
          );
          await _unmount(tester);
        },
      );
    }
  }

  if (part == SrsBrowsePart.single) {
    testWidgets('拖动连选：靠边一直滚到底，跨页（行还没取）的也选上', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      for (int i = 0; i < 90; i++) {
        await _add(tester, store, 'w${i.toString().padLeft(2, '0')}', 'x');
      }
      await _pump(tester, store: store);
      await tester.tap(
        find.byKey(const ValueKey<String>('srs_browse_select')).first,
      );
      await _settle(tester);
      final TestGesture g = await tester.startGesture(
        tester.getCenter(_checkOf('w88')),
      );
      await g.moveTo(const Offset(30, 896));
      for (int i = 0; i < 200 && _row('w00').evaluate().isEmpty; i++) {
        // 自动滚动期间每帧都排着下一帧。
        await srsSettle(tester, minRounds: 6, untilFramesIdle: false);
      }
      await _settle(tester);
      await g.up();
      await _settle(tester);
      expect(_row('w00'), findsOneWidget);
      expect(
        find.text(t.srs_browse_selected_count(n: 89)),
        findsAtLeastNWidgets(1),
      );
      await _unmount(tester);
    });

    testWidgets('拖动连选（宽屏表格）：鼠标按住拖过几行', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      for (int i = 0; i < 6; i++) {
        await _add(tester, store, 'w$i', 'x');
      }
      await _pump(tester, store: store, size: const Size(1500, 1000));
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-layout-table')).first,
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('srs_browse_select')).first,
      );
      await _settle(tester);
      final TestGesture g = await tester.startGesture(
        tester.getCenter(find.text('w4').first),
        kind: PointerDeviceKind.mouse,
      );
      await g.moveTo(tester.getCenter(find.text('w1').first));
      await g.up();
      await _settle(tester);
      expect(
        find.text(t.srs_browse_selected_count(n: 4)),
        findsAtLeastNWidgets(1),
      );
      await _unmount(tester);
    });

    testWidgets('更改笔记类型：没有接线时不出现；接上后传入所选笔记', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      final String n1 = await _add(tester, store, '食べる', 'to eat');
      List<String>? got;
      await _pump(
        tester,
        store: store,
        page: SrsBrowsePage(
          onChangeNoteType: (BuildContext context, List<String> ids) async {
            got = ids;
          },
        ),
      );
      await tester.longPress(_row('食べる'));
      await _settle(tester, rounds: 3);
      await tester.tap(find.byKey(const ValueKey<String>('srs_browse_batch')));
      await _settle(tester, rounds: 4);
      await _tapBatchItem(tester, t.srs_browse_change_note_type);
      await _settle(tester);
      expect(got, <String>[n1]);
      await _unmount(tester);

      await _pump(tester, store: store);
      await tester.longPress(_row('食べる'));
      await _settle(tester, rounds: 3);
      await tester.tap(find.byKey(const ValueKey<String>('srs_browse_batch')));
      await _settle(tester, rounds: 4);
      expect(find.text(t.srs_browse_change_note_type), findsNothing);
      await _unmount(tester);
    });

    testWidgets('积木：回车把草稿拆成积木，草稿空时退格删掉最后一块', (WidgetTester tester) async {
      _expectNativeSearch();
      final SrsDbStore store = await _openStore(tester);
      await _add(tester, store, '食べる', 'to eat');
      await _add(tester, store, '飲む', 'to drink');
      await _pump(tester, store: store);

      await _search(tester, 'MainDefinition:*eat*');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester, rounds: 4);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-chip-0')),
        findsOneWidget,
      );
      final EditableText editor = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('srs-browse-search')),
          matching: find.byType(EditableText),
        ),
      );
      expect(editor.controller.text, isEmpty);
      expect(_row('食べる'), findsOneWidget);
      expect(_row('飲む'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await _settle(tester, rounds: 4);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-chip-0')),
        findsNothing,
      );
      expect(_row('飲む'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('快捷视图：带计数，点一下套用、再点撤掉', (WidgetTester tester) async {
      _expectNativeSearch();
      final SrsDbStore store = await _openStore(tester);
      await _add(tester, store, '食べる', 'to eat');
      await _add(tester, store, '飲む', 'to drink');
      final String suspended = (await _cards(
        tester,
        store,
      )).firstWhere((SrsCardCacheRow c) => true).id;
      await tester.runAsync(
        () => srsBatchSetSuspended(store, <String>[suspended], suspended: true),
      );
      await _pump(tester, store: store);
      final Finder chip = find.byKey(
        const ValueKey<String>('srs-browse-view-suspended'),
      );
      expect(
        find.descendant(
          of: chip,
          matching: find.text('${t.srs_browse_quick_suspended} · 1'),
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(chip);
      await tester.pump();
      await tester.tap(chip);
      await _settle(tester, rounds: 6);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-chip-0')),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (Widget w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value == 'srs-browse-row-$suspended',
        ),
        findsOneWidget,
      );
      expect(_row('食べる').evaluate().length + _row('飲む').evaluate().length, 1);
      await tester.ensureVisible(chip);
      await tester.pump();
      await tester.tap(chip);
      await _settle(tester, rounds: 6);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-chip-0')),
        findsNothing,
      );
      expect(_row('食べる'), findsOneWidget);
      expect(_row('飲む'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('宽屏检查器：编辑页签停笔自动保存（可撤销），历史页签', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      final String noteId = await _add(tester, store, '食べる', 'to eat');
      await _pump(tester, store: store, size: const Size(1300, 900));

      await tester.tap(find.text(t.srs_browse_tab_history));
      await _settle(tester, rounds: 6);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-history')),
        findsOneWidget,
      );

      await tester.tap(find.text(t.srs_browse_tab_edit));
      await _settle(tester, rounds: 6);
      final Finder field = find.descendant(
        of: find.byKey(
          const ValueKey<String>('srs-browse-field-MainDefinition'),
        ),
        matching: find.byType(EditableText),
      );
      expect(field, findsOneWidget);
      // 字段编辑器是富文本：存进去的是 HTML（空格会变 &nbsp;），这里用不带空格的值。
      // 停笔 800 ms 后自动存：推过这段假时间触发保存，再等它落库。
      await srsUntilWritten(
        tester,
        () async {
          await tester.enterText(field, 'consume');
          await tester.pump(const Duration(milliseconds: 900));
        },
        until: () => srsToolbarItemEnabled(
          tester,
          const ValueKey<String>('srs_browse_undo'),
        ),
      );
      final SrsNoteView? saved = await tester.runAsync<SrsNoteView?>(
        () => store.note(noteId),
      );
      expect(
        saved!.field(srsLapisFieldId(kSrsTestProfile, 'MainDefinition')),
        'consume',
      );

      // 编辑框持焦时 Ctrl+Z 归文本框：点撤销按钮。
      await srsUntilWritten(
        tester,
        () => tester.tap(
          find.byKey(const ValueKey<String>('srs_browse_undo')).first,
        ),
      );
      final SrsNoteView? undone = await tester.runAsync<SrsNoteView?>(
        () => store.note(noteId),
      );
      expect(
        undone!.field(srsLapisFieldId(kSrsTestProfile, 'MainDefinition')),
        'to eat',
      );
      await _unmount(tester);
    });

    testWidgets('健康条：按笔记计数（多卡笔记算一条），「查看」只把条件套成积木、不删任何笔记', (
      WidgetTester tester,
    ) async {
      _expectNativeSearch();
      final SrsDbStore store = await _openStore(tester);
      // Lapis 加两个只用释义字段的模板：主字段为空的笔记照样生成 2 张卡——卡片模式数出来不是 1。
      final String def = srsLapisFieldId(kSrsTestProfile, 'MainDefinition');
      await tester.runAsync(
        () => store.editFields(
          SrsEntityKind.noteType,
          store.lapisNoteTypeId,
          <String, Object?>{
            for (final int i in <int>[1, 2])
              SrsFieldKeys.templateDef('browse-def-$i'): SrsTemplateDef(
                id: 'browse-def-$i',
                name: 'Def $i',
                ord: 10 + i,
                front: '{{fld:$def}}',
                back: '{{fld:$def}}',
              ).toValue(),
          },
        ),
      );
      final String keep = await _add(tester, store, '食べる', 'to eat');
      final String empty = await _add(tester, store, '<br>', 'blank front');
      expect(
        (await _cards(
          tester,
          store,
        )).where((SrsCardCacheRow c) => c.noteId == empty).length,
        greaterThanOrEqualTo(2),
        reason: 'precondition: the empty-front note has several cards',
      );
      await _pump(tester, store: store, size: const Size(1300, 900));

      // 列表是卡片模式，健康条照样按笔记数：1 条，不是卡片数。
      expect(find.text(t.srs_browse_health_empty_notes(n: 1)), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-health-empty-fix')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-browse-chip-0')),
        findsNothing,
      );
      // 卡片模式：「食べる」这条笔记有 3 张卡（Lapis 本身 + 两个释义模板），各占一行。
      expect(_row('食べる'), findsWidgets);

      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-health-empty-view')),
      );
      await _settle(tester, rounds: 4);
      // 套成一块积木（用户可以自己删掉），列表只剩主字段为空的那条。
      expect(
        find.byKey(const ValueKey<String>('srs-browse-chip-0')),
        findsOneWidget,
      );
      expect(_row('食べる'), findsNothing);
      // 没有任何写入：两条笔记都还在。
      expect(
        <String>{
          for (final SrsNoteCacheRow n in (await tester.runAsync(
            store.listNotes,
          ))!)
            n.id,
        },
        <String>{keep, empty},
      );
      await _unmount(tester);
    });

    testWidgets('宽屏检查器：标签与字段同一套保存（失焦落库、换卡前落库）', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      final String a = await _add(tester, store, '食べる', 'to eat');
      final String b = await _add(tester, store, '飲む', 'to drink');
      await _pump(tester, store: store, size: const Size(1300, 900));
      await tester.tap(find.text(t.srs_browse_tab_edit));
      await _settle(tester, rounds: 6);

      Finder tagsBox() => find.descendant(
        of: find.byKey(const ValueKey<String>('srs-browse-edit-tags')),
        matching: find.byType(EditableText),
      );
      Future<Map<String, List<String>>> tagsByNote() async =>
          <String, List<String>>{
            for (final String id in <String>[a, b])
              id: (await tester.runAsync<SrsNoteView?>(
                () => store.note(id),
              ))!.tags,
          };

      // 标签框在字段列表末尾（列表懒构建）：先滚到它。
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('srs-browse-edit-tags')),
        200,
        // 字段编辑器里还有自己的滚动区：取最外层（列表本身）那个。
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey<String>('srs-browse-edit-fields')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pump();

      // 失焦：改完标签不按回车，焦点离开输入框。
      await srsUntilWritten(tester, () async {
        await tester.enterText(tagsBox(), 'alpha beta');
        await tester.pump();
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
      });
      final Map<String, List<String>> afterBlur = await tagsByNote();
      final String edited = afterBlur[a]!.isNotEmpty ? a : b;
      final String other = edited == a ? b : a;
      expect(afterBlur[edited], unorderedEquals(<String>['alpha', 'beta']));
      expect(afterBlur[other], isEmpty);

      // 换卡：改完标签直接点另一行，检查器换笔记前落库。
      await tester.enterText(tagsBox(), 'alpha beta gamma');
      await tester.pump();
      await srsUntilWritten(
        tester,
        () => tester.tap(_row(other == a ? '食べる' : '飲む')),
      );
      final Map<String, List<String>> afterSwitch = await tagsByNote();
      expect(
        afterSwitch[edited],
        unorderedEquals(<String>['alpha', 'beta', 'gamma']),
      );
      expect(afterSwitch[other], isEmpty);
      await _unmount(tester);
    });

    testWidgets('表格：按出处分组（组头是作品名，没有出处的一组在最后）；双击字段摘要格原地改原值，Enter 存并跳到下一行', (
      WidgetTester tester,
    ) async {
      _expectNativeSearch();
      final SrsDbStore store = await _openStore(tester);
      final String eat = await _addSourced(
        tester,
        store,
        '食べる',
        '<b>to eat</b>',
        _book('bk-a', 'Book A'),
      );
      await _addSourced(tester, store, '走る', 'to run', null);
      await _addSourced(
        tester,
        store,
        '飲む',
        'to drink',
        _book('bk-b', 'Book B'),
      );
      await _pump(tester, store: store, size: const Size(1300, 900));
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-layout-table')),
      );
      await _settle(tester, rounds: 6);
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-group-button')),
      );
      await _settle(tester, rounds: 4);
      await tester.tap(find.text(t.srs_browse_table_group_source).last);
      await _settle(tester);

      String header(int index) => tester
          .widget<Text>(find.byKey(ValueKey<String>('srs-browse-group-$index')))
          .data!;
      expect(header(0), 'Book A');
      expect(header(1), 'Book B');
      expect(header(2), t.srs_browse_source_none);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-group-3')),
        findsNothing,
      );

      // 双击第一行的字段摘要格：编辑框是笔记里的原值（带 HTML），不是摘要。
      await _doubleTap(
        tester,
        find.byKey(const ValueKey<String>('srs-browse-cell-0-field1')),
      );
      await _settle(tester, rounds: 6);
      Finder editor() => find.descendant(
        of: find.byKey(const ValueKey<String>('srs-browse-cell-editor')),
        matching: find.byType(EditableText),
      );
      expect(
        tester.widget<EditableText>(editor()).controller.text,
        '<b>to eat</b>',
      );
      await srsUntilWritten(
        tester,
        () async {
          await tester.enterText(editor(), 'to consume');
          await tester.testTextInput.receiveAction(TextInputAction.done);
        },
        until: () => srsToolbarItemEnabled(
          tester,
          const ValueKey<String>('srs_browse_undo'),
        ),
      );
      final SrsNoteView? saved = await tester.runAsync<SrsNoteView?>(
        () => store.note(eat),
      );
      expect(
        saved!.field(srsLapisFieldId(kSrsTestProfile, 'MainDefinition')),
        'to consume',
      );
      // Enter 之后接着改下一行同一格；Esc 取消、不写。
      expect(tester.widget<EditableText>(editor()).controller.text, 'to drink');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester, rounds: 4);
      expect(editor(), findsNothing);

      // 改字段进撤销栈。
      await srsUntilWritten(
        tester,
        () => tester.tap(
          find.byKey(const ValueKey<String>('srs_browse_undo')).first,
        ),
      );
      final SrsNoteView? undone = await tester.runAsync<SrsNoteView?>(
        () => store.note(eat),
      );
      expect(
        undone!.field(srsLapisFieldId(kSrsTestProfile, 'MainDefinition')),
        '<b>to eat</b>',
      );
      await _unmount(tester);
    });

    testWidgets('表格选列存进 profile 偏好，重开页面照旧；标签格原地改，Tab 存并跳到下一格', (
      WidgetTester tester,
    ) async {
      _expectNativeSearch();
      expect(decodeSrsBrowseColumns(''), kSrsBrowseDefaultColumns);
      expect(decodeSrsBrowseColumns('bogus,tags,tags'), <SrsBrowseTableColumn>[
        SrsBrowseTableColumn.front,
        SrsBrowseTableColumn.tags,
      ]);
      final SrsDbStore store = await _openStore(tester);
      final String eat = await _add(tester, store, '食べる', 'to eat');
      final AppModel app = SrsTestAppModel();
      await _pump(tester, store: store, size: const Size(1300, 900), app: app);
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-layout-table')),
      );
      await _settle(tester, rounds: 6);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-cell-0-tags')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-columns-button')),
      );
      await _settle(tester, rounds: 6);
      final Finder tagsRow = find.byKey(
        const ValueKey<String>('srs-browse-column-tags'),
      );
      // 列面板的列表懒构建：滚到「标签」那一行。
      await tester.scrollUntilVisible(
        tagsRow,
        60,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey<String>('srs-browse-columns')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pump();
      await tester.tap(
        find.descendant(of: tagsRow, matching: find.byType(FushiCheckbox)),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-columns-apply')),
      );
      await _settle(tester);
      final String columns = app.prefsRepo.srsBrowseTableColumns;
      expect(
        columns,
        encodeSrsBrowseColumns(<SrsBrowseTableColumn>[
          ...kSrsBrowseDefaultColumns,
          SrsBrowseTableColumn.tags,
        ]),
      );
      await _unmount(tester);

      // 重开：选的列从偏好读回来（ProviderScope 卸载时 dispose 了上一个 AppModel，换一个接上同样的偏好）。
      final AppModel reopened = SrsTestAppModel();
      final FushiDatabase prefsDb = await openLoadedMemoryDb(tester: tester);
      await wireMemoryPrefs(reopened, tester: tester, db: prefsDb);
      await switchProfilePrefs(reopened.prefsRepo, prefsDb, <String, Object>{
        'srs_browse_table_columns': columns,
      }, tester: tester);
      await _pump(
        tester,
        store: store,
        size: const Size(1300, 900),
        app: reopened,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-layout-table')),
      );
      await _settle(tester, rounds: 6);
      final Finder tagsCell = find.byKey(
        const ValueKey<String>('srs-browse-cell-0-tags'),
      );
      expect(tagsCell, findsOneWidget);

      // 页面开着时切配置：列当场换成新配置的。
      Future<void> switchColumns(String value) async {
        await switchProfilePrefs(reopened.prefsRepo, prefsDb, <String, Object>{
          'srs_browse_table_columns': value,
        }, tester: tester);
        await tester.pump();
      }

      await switchColumns('front');
      expect(tagsCell, findsNothing);
      await switchColumns(columns);
      expect(tagsCell, findsOneWidget);
      await _doubleTap(tester, tagsCell);
      await _settle(tester, rounds: 6);
      Finder editor() => find.descendant(
        of: find.byKey(const ValueKey<String>('srs-browse-cell-editor')),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(editor()).controller.text, '');
      await tester.enterText(editor(), 'n5  grammar n5');
      await srsUntilWritten(
        tester,
        () => tester.sendKeyEvent(LogicalKeyboardKey.tab),
      );
      final SrsNoteView? saved = await tester.runAsync<SrsNoteView?>(
        () => store.note(eat),
      );
      expect(saved!.tags, unorderedEquals(<String>['n5', 'grammar']));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester, rounds: 4);
      await _unmount(tester);
    });

    testWidgets('出处视图「只复习这一作」：在作品各卡牌组的公共祖先上开只出这部作品到期卡的自定义学习', (
      WidgetTester tester,
    ) async {
      _expectNativeSearch();
      final SrsDbStore store = await _openStore(tester);
      final (String works, String a, String b, String other) = (await tester
          .runAsync(() async {
            final String a = await store.ensureDeckPath('Works::A');
            final String b = await store.ensureDeckPath('Works::B');
            final String other = await store.ensureDeckPath('Other');
            final SrsDeckTree tree = await store.deckTree();
            return (tree.parentOf(a)!, a, b, other);
          }))!;
      final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
      expect(srsCommonDeckAncestor(tree, <String>[a, b]), works);
      expect(srsCommonDeckAncestor(tree, <String>[a, a]), a);
      expect(srsCommonDeckAncestor(tree, <String>[a, other]), isNull);
      expect(srsTopLevelDecks(tree, <String>[a, b, other]), <String>[
        works,
        other,
      ]);

      final String due = await _addSourced(
        tester,
        store,
        '食べる',
        'to eat',
        _book('bk-a', 'Book A'),
        deckId: a,
      );
      await _addSourced(
        tester,
        store,
        '飲む',
        'to drink',
        _book('bk-a', 'Book A'),
        deckId: b,
      );
      await _addSourced(
        tester,
        store,
        '走る',
        'to run',
        _book('bk-b', 'Book B'),
        deckId: other,
      );
      final String dueCard = (await tester.runAsync(
        () => store.cardsOfNote(due),
      ))!.single.id;
      await tester.runAsync(
        () => srsBatchSetDue(store, <String>[dueCard], from: 0, to: 0),
      );
      // 窗口放高：三组都在首屏里构建（出处列表是懒构建的）。
      await _pump(
        tester,
        store: store,
        size: const Size(1300, 2400),
        // 测试环境没有应用支持目录：媒体库给 null（出处磁贴不显示缩略图），不让取目录的异常把整个出处视图清空。
        overrides: <Override>[
          srsMediaStoreProvider.overrideWith((Ref ref) async => null),
        ],
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-browse-layout-sources')),
      );
      await _settle(tester);
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('srs-browse-sources')),
        findsOneWidget,
      );

      // 今天没有到期卡的作品不给开。
      final Finder idle = find.byKey(
        const ValueKey<String>('srs-browse-source-review-book:bk-b'),
      );
      expect(idle, findsOneWidget);
      expect(tester.widget<FushiFilledButton>(idle).onPressed, isNull);

      final Finder review = find.byKey(
        const ValueKey<String>('srs-browse-source-review-book:bk-a'),
      );
      await tester.ensureVisible(review);
      await tester.pump();
      await tester.tap(review);
      await _settle(tester);
      final SrsReviewPage page = tester.widget<SrsReviewPage>(
        find.byType(SrsReviewPage),
      );
      expect(page.deckId, works);
      expect(page.custom?.mode, SrsCustomStudyMode.filter);
      expect(page.custom?.source, 'book:bk-a');
      expect(page.custom?.states, <SrsCustomStudyState>{
        SrsCustomStudyState.due,
        SrsCustomStudyState.learning,
      });
      // 内核按这一轮的条件出卡：只出这部作品今天到期的那张。
      final SrsStudyState? state = await tester.runAsync<SrsStudyState?>(
        () => store.studyState(works, custom: page.custom),
      );
      expect(state?.next, dueCard);
      expect(state?.after, isNull);
      await _unmount(tester);
    });
  }
}
