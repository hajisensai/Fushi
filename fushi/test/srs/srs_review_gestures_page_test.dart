// 「复习选项」→「手势」设置页（MD3 / Apple 两套设计系统）：
//
// - 两面各一组：先一张手势示意图（手势图 + 当前动作），再每个手势一行，副标题是当前动作；
// - 选动作走整页选择，写回 AppModel（映射偏好）；问题面的选项里没有评分，答案面没有
//   「显示答案」；
// - 「只留重来 / 良好」时绑在困难 / 简单上的行注明不生效；
// - 重置回默认（默认时重置键禁用）；
// - 「复习选项」面板里的入口行打开本页。
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_gesture_diagram.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_gestures_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_layout_sheet.dart';
import 'package:fushi/src/srs/srs_review_gestures.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show AdaptiveSettingsSwitchRow;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

/// 手势映射与「只留重来 / 良好」放内存里（不碰数据库）。
class _GesturesApp extends AppModel {
  _GesturesApp({this.hideHardEasy = false}) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  SrsReviewGestureMap map = SrsReviewGestureMap.defaults;
  final bool hideHardEasy;
  bool hideRatingBar = false;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _GesturesAppPrefs
            ? prefsRepo
            : _GesturesAppPrefs(prefsRepo, this),
      );

  /// 覆写版服务改了状态：像生产里的变更转发那样通知本模型的监听者。
  void fakeChanged() => notifyListeners();
}

/// [_GesturesApp] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _GesturesAppPrefs extends PreferencesRepository {
  _GesturesAppPrefs(super.base, this._app) : super.sharing();

  final _GesturesApp _app;

  @override
  bool get srsReviewHideHardEasy => _app.hideHardEasy;

  @override
  bool get srsReviewHideRatingBar => _app.hideRatingBar;

  @override
  Future<void> setSrsReviewHideRatingBar(bool value) async {
    _app.hideRatingBar = value;
    _app.fakeChanged();
  }

  @override
  SrsReviewGestureMap get srsReviewGestures => _app.map;

  @override
  Future<void> setSrsReviewGestures(SrsReviewGestureMap value) async {
    _app.map = value;
    _app.fakeChanged();
  }
}

Future<void> _pump(
  WidgetTester tester,
  _GesturesApp app, {
  required bool apple,
  Widget home = const SrsReviewGesturesPage(),
}) async {
  tester.view.physicalSize = const Size(900, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await ensureMemoryPrefs(app, tester: tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
      child: TranslationProvider(
        child: MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: apple,
          ),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: home,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _row(SrsReviewSide side, SrsReviewGesture g) =>
    find.byKey(ValueKey<String>('srs-gesture-${side.name}-${g.wire}'));

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'MD3';

    testWidgets('[$ds] 两面各一组、每个手势一行，带进场动效；副标题是当前动作', (
      WidgetTester tester,
    ) async {
      await _pump(tester, _GesturesApp(), apple: apple);
      expect(
        find.byKey(const ValueKey<String>('srs-gestures-note')),
        findsOneWidget,
      );
      for (final SrsReviewSide side in SrsReviewSide.values) {
        expect(
          find.byKey(ValueKey<String>('srs-gestures-section-${side.name}')),
          findsOneWidget,
        );
        for (final SrsReviewGesture g in SrsReviewGesture.values) {
          expect(_row(side, g), findsOneWidget, reason: '${side.name} $g');
        }
      }
      expect(find.byType(FushiEntranceScope), findsOneWidget);
      expect(find.byType(FushiStaggeredEntrance), findsNWidgets(3));
      // 默认开启：问题面点左 / 点中间 = 切换顶栏、左滑 = 显示答案；答案面左滑 = 良好；双击不绑。
      expect(
        find.descendant(
          of: _row(SrsReviewSide.front, SrsReviewGesture.tapLeft),
          matching: find.text(t.srs_review_gestures_action_toggle_toolbar),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _row(SrsReviewSide.front, SrsReviewGesture.swipeLeft),
          matching: find.text(t.srs_review_show_answer),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _row(SrsReviewSide.front, SrsReviewGesture.tapCenter),
          matching: find.text(t.srs_review_gestures_action_toggle_toolbar),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _row(SrsReviewSide.back, SrsReviewGesture.swipeLeft),
          matching: find.text(t.srs_rating_good),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _row(SrsReviewSide.back, SrsReviewGesture.doubleTap),
          matching: find.text(t.srs_review_gestures_action_none),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FushiIconButton>(
              find.byKey(const ValueKey<String>('srs-gestures-reset')),
            )
            .enabled,
        isFalse,
        reason: '默认映射时重置键禁用',
      );
    });

    testWidgets('[$ds] 选动作：整页选择写回映射；问题面选项里没有评分，答案面没有显示答案', (
      WidgetTester tester,
    ) async {
      final _GesturesApp app = _GesturesApp();
      await _pump(tester, app, apple: apple);

      await tester.tap(_row(SrsReviewSide.front, SrsReviewGesture.tapLeft));
      await tester.pumpAndSettle();
      expect(find.text(t.srs_rating_good), findsNothing);
      await tester.tap(
        find
            .text(srsReviewGestureActionLabel(SrsReviewGestureAction.undo))
            .last,
      );
      await tester.pumpAndSettle();
      expect(
        app.map.actionFor(SrsReviewSide.front, SrsReviewGesture.tapLeft),
        SrsReviewGestureAction.undo,
      );

      await tester.tap(_row(SrsReviewSide.back, SrsReviewGesture.swipeLeft));
      await tester.pumpAndSettle();
      expect(
        find.text(
          srsReviewGestureActionLabel(SrsReviewGestureAction.showAnswer),
        ),
        findsNothing,
      );
      await tester.tap(find.text(t.srs_rating_hard).last);
      await tester.pumpAndSettle();
      expect(
        app.map.actionFor(SrsReviewSide.back, SrsReviewGesture.swipeLeft),
        SrsReviewGestureAction.rateHard,
      );
      expect(
        find.descendant(
          of: _row(SrsReviewSide.back, SrsReviewGesture.swipeLeft),
          matching: find.text(t.srs_rating_hard),
        ),
        findsOneWidget,
      );
      // 另一面同一手势不受影响。
      expect(
        app.map.actionFor(SrsReviewSide.front, SrsReviewGesture.swipeLeft),
        SrsReviewGestureAction.showAnswer,
      );

      // 重置回默认。
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-gestures-reset')),
      );
      await tester.pumpAndSettle();
      expect(app.map, SrsReviewGestureMap.defaults);
    });

    testWidgets('[$ds] 每面一张手势示意图：标出当前生效的动作，改绑后跟着变', (
      WidgetTester tester,
    ) async {
      final _GesturesApp app = _GesturesApp();
      await _pump(tester, app, apple: apple);
      Finder spot(SrsReviewSide side, SrsReviewGesture g) => find.byKey(
        ValueKey<String>('srs-gesture-diagram-${side.name}-${g.wire}'),
      );
      for (final SrsReviewSide side in SrsReviewSide.values) {
        expect(
          find.byKey(ValueKey<String>('srs-gestures-diagram-${side.name}')),
          findsOneWidget,
        );
        for (final SrsReviewGesture g in SrsReviewGesture.values) {
          expect(spot(side, g), findsOneWidget, reason: '${side.name} $g');
          expect(
            find.descendant(
              of: spot(side, g),
              matching: find.byType(SrsGestureGlyph),
            ),
            findsOneWidget,
            reason: '每个手势都有手势图：${side.name} $g',
          );
        }
      }
      expect(
        find.descendant(
          of: spot(SrsReviewSide.back, SrsReviewGesture.swipeRight),
          matching: find.text(t.srs_rating_again),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: spot(SrsReviewSide.front, SrsReviewGesture.tapCenter),
          matching: find.text(t.srs_review_gestures_action_toggle_toolbar),
        ),
        findsOneWidget,
      );
      // 没绑的手势显示占位，不显示「无」字样。
      expect(
        find.descendant(
          of: spot(SrsReviewSide.front, SrsReviewGesture.doubleTap),
          matching: find.text('—'),
        ),
        findsOneWidget,
      );

      await app.prefsRepo.setSrsReviewGestures(
        app.map.withBinding(
          SrsReviewSide.back,
          SrsReviewGesture.swipeRight,
          SrsReviewGestureAction.flag,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: spot(SrsReviewSide.back, SrsReviewGesture.swipeRight),
          matching: find.text(t.srs_card_flag),
        ),
        findsOneWidget,
      );
    });

    testWidgets('[$ds] 只留重来 / 良好：示意图上被屏蔽的评分显示为不生效', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _GesturesApp(hideHardEasy: true)
          ..map = SrsReviewGestureMap.defaults.withBinding(
            SrsReviewSide.back,
            SrsReviewGesture.swipeUp,
            SrsReviewGestureAction.rateEasy,
          ),
        apple: apple,
      );
      final Finder up = find.byKey(
        const ValueKey<String>('srs-gesture-diagram-back-swipe_up'),
      );
      expect(
        find.descendant(of: up, matching: find.text(t.srs_rating_easy)),
        findsNothing,
      );
      expect(find.descendant(of: up, matching: find.text('—')), findsOneWidget);
    });

    testWidgets('[$ds] 只留重来 / 良好：绑在困难上的行注明不生效', (WidgetTester tester) async {
      final _GesturesApp app = _GesturesApp(hideHardEasy: true)
        ..map = SrsReviewGestureMap.defaults
            .withBinding(
              SrsReviewSide.back,
              SrsReviewGesture.swipeUp,
              SrsReviewGestureAction.rateHard,
            )
            .withBinding(
              SrsReviewSide.back,
              SrsReviewGesture.swipeDown,
              SrsReviewGestureAction.rateAgain,
            );
      await _pump(tester, app, apple: apple);
      final String hidden =
          '${srsReviewGestureActionLabel(SrsReviewGestureAction.rateHard)}'
          ' · ${t.srs_review_gestures_rating_hidden}';
      expect(
        find.descendant(
          of: _row(SrsReviewSide.back, SrsReviewGesture.swipeUp),
          matching: find.text(hidden),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _row(SrsReviewSide.back, SrsReviewGesture.swipeDown),
          matching: find.text(t.srs_rating_again),
        ),
        findsOneWidget,
      );
    });

    testWidgets('[$ds]「复习选项」面板的入口行打开手势页', (WidgetTester tester) async {
      await _pump(
        tester,
        _GesturesApp(),
        apple: apple,
        home: const Scaffold(
          body: SingleChildScrollView(child: SrsReviewLayoutSheet()),
        ),
      );
      final Finder entry = find.byKey(
        const ValueKey<String>('srs-review-layout-gestures'),
      );
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(SrsReviewGesturesPage), findsOneWidget);
    });

    testWidgets('[$ds] 隐藏评分按钮：两档评分手势都绑好才能打开；清掉之后还能关', (
      WidgetTester tester,
    ) async {
      final _GesturesApp app = _GesturesApp()
        ..map = SrsReviewGestureMap.defaults.withBinding(
          SrsReviewSide.back,
          SrsReviewGesture.swipeRight,
          SrsReviewGestureAction.none,
        );
      await _pump(
        tester,
        app,
        apple: apple,
        home: const Scaffold(
          body: SingleChildScrollView(child: SrsReviewLayoutSheet()),
        ),
      );
      final Finder row = find.byKey(
        const ValueKey<String>('srs-review-layout-hide-rating-bar'),
      );
      AdaptiveSettingsSwitchRow widget() =>
          tester.widget<AdaptiveSettingsSwitchRow>(row);
      // 只绑了「良好」：打不开，说明指向手势设置。
      expect(widget().onChanged, isNull);
      expect(widget().subtitle, contains(t.srs_review_gestures_title));

      app
        ..map = SrsReviewGestureMap.defaults
        ..fakeChanged();
      await tester.pumpAndSettle();
      expect(widget().subtitle, t.srs_review_hide_rating_bar_hint);
      widget().onChanged!(true);
      await tester.pumpAndSettle();
      expect(app.hideRatingBar, isTrue);

      app
        ..map = SrsReviewGestureMap.defaults.withBinding(
          SrsReviewSide.back,
          SrsReviewGesture.swipeLeft,
          SrsReviewGestureAction.none,
        )
        ..fakeChanged();
      await tester.pumpAndSettle();
      expect(app.hideRatingBar, isTrue, reason: '意愿不被回写');
      widget().onChanged!(false);
      await tester.pumpAndSettle();
      expect(app.hideRatingBar, isFalse);
      expect(widget().onChanged, isNull);
    });
  }
}
