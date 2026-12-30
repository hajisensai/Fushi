// 「隐藏评分按钮」（反馈 J-jvP-LvwN）：只在不靠按钮也评得了的时候才藏，任何情况下都还有
// 办法评分。
//
// - 手势够评「重来 / 良好」才藏；手势被清掉，按钮当场回来；
// - 桌面上滑动用鼠标做不出来：还要有鼠标能做的手势或快捷键；
// - 读屏开着时按钮照常显示；
// - 藏着时手势、键盘都照常评分，滑动提示带下次间隔。
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_review_gestures.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';
import 'support/srs_write_settle.dart';

final StateProvider<SrsReviewGestureMap> _gestures =
    StateProvider<SrsReviewGestureMap>(
      (Ref ref) => SrsReviewGestureMap.defaults,
    );

SrsReviewGestureMap _without(SrsReviewGesture g) => SrsReviewGestureMap.defaults
    .withBinding(SrsReviewSide.back, g, SrsReviewGestureAction.none);

SrsReviewGestureMap _back(
  Map<SrsReviewGesture, SrsReviewGestureAction> bindings,
) {
  SrsReviewGestureMap m = SrsReviewGestureMap.defaults;
  for (final SrsReviewGesture g in SrsReviewGesture.values) {
    m = m.withBinding(
      SrsReviewSide.back,
      g,
      bindings[g] ?? SrsReviewGestureAction.none,
    );
  }
  return m;
}

Future<SrsDbStore> _openStore(WidgetTester tester) async {
  final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
    () => openSrsTestStore(),
  ))!;
  addTearDown(() => tester.runAsync(db.close));
  for (final String word in <String>['図書館', '区別']) {
    await tester.runAsync(
      () => store.createNote(
        noteTypeId: store.fushiCardNoteTypeId,
        fieldsById: <String, String>{
          srsFushiCardFieldId(kSrsTestProfile, 'Expression'): word,
          srsFushiCardFieldId(kSrsTestProfile, 'MainDefinition'): 'x',
        },
      ),
    );
  }
  return store;
}

Future<ProviderContainer> _pumpAnswer(
  WidgetTester tester,
  SrsDbStore store, {
  required bool apple,
  required bool eink,
  bool accessible = false,
}) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final AppModel app = AppModel(testPlatformServices())
    ..shortcutRegistry.loadDefaults(TargetPlatform.windows);
  await ensureMemoryDictionaries(app, tester: tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => app),
        srsStoreProvider.overrideWith((Ref ref) async => store),
        srsMediaStoreProvider.overrideWith(
          (Ref ref) async => null as SrsMediaStore?,
        ),
        srsCardFaceBuilderProvider.overrideWithValue(
          (BuildContext context, SrsCardFace face) =>
              SrsPlainCardFace(face: face),
        ),
        srsReviewGesturesProvider.overrideWith(
          (Ref ref) => ref.watch(_gestures),
        ),
        srsReviewHideHardEasyProvider.overrideWithValue(false),
        srsReviewHideRatingBarProvider.overrideWithValue(true),
        ...srsTestRatingGuideSeenOverrides,
      ],
      child: TranslationProvider(
        child: MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: apple,
            eink: eink,
          ),
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(accessibleNavigation: accessible),
            child: FushiGlassScope(child: child!),
          ),
          home: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
        ),
      ),
    ),
  );
  await srsSettle(tester, minRounds: 12);
  await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
  await srsSettle(tester, minRounds: 12);
  expect(find.byKey(const ValueKey<String>('srs-answer-bar')), findsOneWidget);
  return ProviderScope.containerOf(tester.element(find.byType(SrsReviewPage)));
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

final Finder _good = find.byKey(const ValueKey<String>('srs-rate-3'));
final Finder _showAnswer = find.byKey(
  const ValueKey<String>('srs-show-answer'),
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('手势够不够评分：两档都要有；鼠标口径不算滑动与长按', () {
    final SrsReviewGestureMap m = SrsReviewGestureMap.defaults;
    expect(m.canRateByGesture(hideHardEasy: false), isTrue);
    expect(m.canRateByGesture(hideHardEasy: true), isTrue);
    expect(m.canRateByGesture(hideHardEasy: false, mouseOnly: true), isFalse);
    expect(
      _without(
        SrsReviewGesture.swipeLeft,
      ).canRateByGesture(hideHardEasy: false),
      isFalse,
    );
    // 只绑了「困难 / 简单」不算能评。
    expect(
      _back(<SrsReviewGesture, SrsReviewGestureAction>{
        SrsReviewGesture.swipeLeft: SrsReviewGestureAction.rateHard,
        SrsReviewGesture.swipeRight: SrsReviewGestureAction.rateEasy,
      }).canRateByGesture(hideHardEasy: false),
      isFalse,
    );
    expect(
      _back(<SrsReviewGesture, SrsReviewGestureAction>{
        SrsReviewGesture.tapLeft: SrsReviewGestureAction.rateAgain,
        SrsReviewGesture.doubleTap: SrsReviewGestureAction.rateGood,
      }).canRateByGesture(hideHardEasy: false, mouseOnly: true),
      isTrue,
    );
  });

  // 只有 provider、没有界面：不走 testWidgets，重算排的零时长定时器由真实事件循环收走。
  test('桌面：只有滑动时靠快捷键；快捷键清掉就不许藏', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final AppModel app = AppModel(testPlatformServices())
        ..shortcutRegistry.loadDefaults(TargetPlatform.windows);
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => app),
          srsReviewGesturesProvider.overrideWith(
            (Ref ref) => ref.watch(_gestures),
          ),
          srsReviewHideHardEasyProvider.overrideWithValue(false),
        ],
      );
      addTearDown(c.dispose);
      expect(c.read(srsReviewRatingBarHideableProvider), isTrue);
      app.shortcutRegistry.updateBinding(
        ShortcutAction.srsReviewAgain,
        const ShortcutBindingSet(),
      );
      expect(c.read(srsReviewRatingBarHideableProvider), isFalse);
      // 鼠标能做的手势补上就又可以藏。
      c
          .read(_gestures.notifier)
          .state = _back(<SrsReviewGesture, SrsReviewGestureAction>{
        SrsReviewGesture.tapLeft: SrsReviewGestureAction.rateAgain,
        SrsReviewGesture.tapRight: SrsReviewGestureAction.rateGood,
      });
      expect(c.read(srsReviewRatingBarHideableProvider), isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final ({String name, bool apple, bool eink}) look
      in <({String name, bool apple, bool eink})>[
        (name: 'Fushi', apple: false, eink: false),
        (name: 'Apple', apple: true, eink: false),
        (name: '墨水屏', apple: false, eink: true),
      ]) {
    testWidgets('${look.name}：手势够用时藏起来、底栏不占地；手势清掉按钮当场回来', (
      WidgetTester tester,
    ) async {
      final SrsDbStore store = await _openStore(tester);
      final ProviderContainer c = await _pumpAnswer(
        tester,
        store,
        apple: look.apple,
        eink: look.eink,
      );
      for (int rating = 1; rating <= 4; rating++) {
        expect(find.byKey(ValueKey<String>('srs-rate-$rating')), findsNothing);
      }
      expect(
        tester
            .getSize(
              find.byKey(const ValueKey<String>('srs-review-bottom-bar')),
            )
            .height,
        0,
      );

      c.read(_gestures.notifier).state = _without(SrsReviewGesture.swipeRight);
      await srsSettle(tester, minRounds: 12);
      expect(_good, findsOneWidget);
      await srsUntilStoreWritten(
        tester,
        store,
        () => tester.tap(_good),
        until: () => _showAnswer.evaluate().isNotEmpty,
        settleRounds: 20,
      );
      expect(_showAnswer, findsOneWidget);
      await _unmount(tester);
    });
  }

  testWidgets('藏着时：滑动提示带下次间隔，松手评分；键盘照样评分', (WidgetTester tester) async {
    final SrsDbStore store = await _openStore(tester);
    await _pumpAnswer(tester, store, apple: false, eink: false);
    final Rect card = tester.getRect(
      find.byKey(const ValueKey<String>('srs-card-surface')),
    );
    final Offset from = Offset(card.right - 40, card.bottom - 120);
    final TestGesture g = await tester.startGesture(from);
    for (int i = 1; i <= 10; i++) {
      await g.moveTo(from + Offset(-20.0 * i, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      find.byKey(const ValueKey<String>('srs-swipe-hint-rate_good')),
      findsOneWidget,
    );
    final Text interval = tester.widget<Text>(
      find.byKey(const ValueKey<String>('srs-swipe-hint-interval')),
    );
    expect(interval.data, isNotEmpty);
    await srsUntilStoreWritten(
      tester,
      store,
      () => g.up(),
      until: () => _showAnswer.evaluate().isNotEmpty,
      settleRounds: 20,
    );
    expect(_showAnswer, findsOneWidget);

    await tester.tap(_showAnswer);
    await srsSettle(tester, minRounds: 12);
    await srsUntilStoreWritten(
      tester,
      store,
      () => tester.sendKeyEvent(LogicalKeyboardKey.digit3),
      until: () => find
          .byKey(const ValueKey<String>('srs-answer-bar'))
          .evaluate()
          .isEmpty,
      settleRounds: 20,
    );
    expect(find.byKey(const ValueKey<String>('srs-answer-bar')), findsNothing);
    await _unmount(tester);
  });

  testWidgets('读屏开着时按钮照常显示（手势归读屏）', (WidgetTester tester) async {
    final SrsDbStore store = await _openStore(tester);
    await _pumpAnswer(
      tester,
      store,
      apple: false,
      eink: false,
      accessible: true,
    );
    expect(_good, findsOneWidget);
    await _unmount(tester);
  });
}
