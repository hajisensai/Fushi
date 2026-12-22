// 复习卡、首页卡片与统计图表在窄屏 / 系统大字号下文字不裁切（PR #5431）。
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_srs_panel.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_html_card_view.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart'
    show SrsRatingTone;
import 'package:fushi/src/pages/implementations/srs_stat_charts.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_html_card.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart' show StatCalendar;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

class _StubAppModel extends AppModel {
  _StubAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _StubPrefs ? prefsRepo : _StubPrefs(prefsRepo),
      );
}

class _StubPrefs extends PreferencesRepository {
  _StubPrefs(super.base) : super.sharing();

  @override
  SrsCardAppearance get srsCardAppearance =>
      const SrsCardAppearance(designSkin: true);
}

class _FakeSrsDbStore implements SrsDbStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

ThemeData _testTheme() => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: FushiGlassMaterial.off,
  glassDesign: false,
);

Widget _testApp({required Widget home, Size? size, TextScaler? textScaler}) =>
    MaterialApp(
      theme: _testTheme(),
      builder: (BuildContext context, Widget? child) {
        final Widget scoped = FushiGlassScope(child: child!);
        if (size == null && textScaler == null) return scoped;
        final MediaQueryData base = MediaQuery.of(context);
        return MediaQuery(
          data: base.copyWith(size: size, textScaler: textScaler),
          child: scoped,
        );
      },
      home: home,
    );

SrsDeckSummary _fakeDeckSummary() {
  final SrsDeckView deck = SrsDeckView(
    id: 'deck-1',
    name: 'Japanese',
    parentId: null,
    ownParams: true,
    newPerDay: 20,
    reviewsPerDay: 200,
    learnSteps: SrsDeckView.defaultLearnSteps,
    relearnSteps: SrsDeckView.defaultRelearnSteps,
    desiredRetention: 0.9,
    algorithmWire: 'fsrs6',
    algorithmAuto: false,
    fsrs6: null,
    fsrs7: null,
    autoOptimize: false,
    maxIntervalDays: 36500,
    optimizeBaselineAt: null,
    optimizeBaselineCount: null,
    deletedAt: null,
    builtinKey: null,
    createdAt: 0,
    edits: SrsEntityEdits.empty(),
  );
  return SrsDeckSummary(
    deck: deck,
    fullName: 'Japanese',
    depth: 0,
    newCount: 12,
    learnCount: 5,
    reviewCount: 48,
    newBudget: const SrsNewCardBudget(
      limit: 20,
      allowed: 20,
      reviewBudget: 200,
      reason: null,
    ),
    totalCards: 200,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(
    'D3: SRS rating buttons @360dp & SrsHtmlCardView pre/nowrap/flex/ruby',
    () {
      testWidgets('4 SrsRatingButtons fit on 360dp narrow screen with long '
          'German/Japanese labels', (WidgetTester tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _testApp(
            home: Scaffold(
              body: SizedBox(
                width: 360,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    spacing: 4,
                    children: <Widget>[
                      Expanded(
                        child: SrsRatingButton(
                          tone: SrsRatingTone.again,
                          interval: '10 min',
                          label: 'もう一度',
                          onPressed: () {},
                        ),
                      ),
                      Expanded(
                        child: SrsRatingButton(
                          tone: SrsRatingTone.hard,
                          interval: '12 Std.',
                          label: 'Difficile',
                          onPressed: () {},
                        ),
                      ),
                      Expanded(
                        child: SrsRatingButton(
                          tone: SrsRatingTone.good,
                          interval: '4 Tage',
                          label: 'Gut',
                          onPressed: () {},
                        ),
                      ),
                      Expanded(
                        child: SrsRatingButton(
                          tone: SrsRatingTone.easy,
                          interval: '14 Tage',
                          label: 'Sehr leicht',
                          onPressed: () {},
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        for (final String text in <String>[
          'もう一度',
          'Difficile',
          'Gut',
          'Sehr leicht',
        ]) {
          expect(find.text(text), findsOneWidget);
          expect(
            find.ancestor(
              of: find.text(text),
              matching: find.byType(FittedBox),
            ),
            findsWidgets,
          );
        }
      });

      testWidgets('SrsHtmlCardView renders <pre>, nowrap, flex & wide <ruby> '
          'without horizontal overflow', (WidgetTester tester) async {
        const String css = '''
.card { font-size: 20px; }
.flex-row { display: flex; gap: 12px; align-items: center; }
.grow { flex-grow: 1; }
.nowrap-box { white-space: nowrap; }
.badge { display: inline-block; white-space: nowrap; padding: 2px 6px; background: #ddd; }
''';
        const String html = '''
<div>
  <pre>const veryLongUnbrokenCodeLine = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";</pre>
  <div class="nowrap-box">Unwrapped long sentence that must scroll horizontally instead of clipping on 320px</div>
  <div class="flex-row">
    <div class="grow">Growing main content</div>
    <div>VeryLongNonGrowingSiblingBadgeThatWouldOverflowARigidRow</div>
  </div>
  <span class="badge">nowrap inline badge</span>
  <ruby><rb>超長複合熟語漢字表記例</rb><rt>ちょうちょうふくごうじゅくごかんじひょうきれい</rt></ruby>
</div>
''';
        final SrsHtmlCard card = srsHtmlCardOf(
          question: html,
          answer: html,
          css: css,
          languageCode: 'ja',
        )!;
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final ColorScheme scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              appProvider.overrideWith((Ref _) => _StubAppModel()),
              srsMediaStoreProvider.overrideWith((Ref _) async => null),
            ],
            child: TranslationProvider(
              child: MaterialApp(
                theme: buildFushiThemeData(
                  scheme: scheme,
                  textTheme: Typography.material2021().black,
                  glass: FushiGlassMaterial.off,
                  glassDesign: false,
                ),
                builder: (BuildContext context, Widget? child) =>
                    FushiGlassScope(child: child!),
                home: Scaffold(
                  body: SrsHtmlCardView(
                    face: SrsCardFace(
                      cardId: 'c-clip',
                      showingAnswer: false,
                      bodyHtml: '',
                      css: '',
                      languageCode: 'ja',
                      onBridgeKey: (_) {},
                    ),
                    source: card.question,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(tester.takeException(), isNull);
        final Iterable<SingleChildScrollView> horizontalScrollers = tester
            .widgetList<SingleChildScrollView>(
              find.byType(SingleChildScrollView),
            )
            .where(
              (SingleChildScrollView s) => s.scrollDirection == Axis.horizontal,
            );
        expect(horizontalScrollers.length, greaterThanOrEqualTo(2));
      });
    },
  );

  group('D3: Statistics charts topPadding & SrsCalendarHeatmap @1.5x', () {
    test(
      'statChartAxisInsets reserves topPadding > 0 and scales with 1.5x',
      () {
        const TextStyle style = TextStyle(fontSize: 12);
        final StatChartAxisInsets normal = statChartAxisInsets(
          yLabels: const <String>['0', '100', '200'],
          yStyle: style,
          minLeftPadding: 32,
          textScaler: TextScaler.noScaling,
        );
        final StatChartAxisInsets scaled = statChartAxisInsets(
          yLabels: const <String>['0', '100', '200'],
          yStyle: style,
          minLeftPadding: 32,
          textScaler: const TextScaler.linear(1.5),
        );

        expect(normal.top, greaterThan(0));
        expect(scaled.top, greaterThan(normal.top));
        expect(scaled.bottom, greaterThan(normal.bottom));
        expect(scaled.left, greaterThanOrEqualTo(normal.left));

        final ui.PictureRecorder rec = ui.PictureRecorder();
        final Canvas canvas = Canvas(rec);
        StatBarChartPainter(
          data: <StatDayData>[
            StatDayData(dateKey: '2026-10-01')..chars = 1000,
            StatDayData(dateKey: '2026-10-02')..chars = 2500,
          ],
          barColor: Colors.blue,
          barRadius: const Radius.circular(4),
          labelColor: Colors.black,
          labelStyle: style,
          textScaler: const TextScaler.linear(1.5),
        ).paint(canvas, const Size(300, 160));
        StatLineChartPainter(
          series: const <StatLineSeries>[
            StatLineSeries(
              values: <double>[100, 250, 400],
              color: Colors.green,
            ),
          ],
          xLabels: const <String>['01', '02', '03'],
          anomalies: const <bool>[false, false, false],
          anomalyColor: Colors.red,
          labelColor: Colors.black,
          labelStyle: style,
          labelFormatter: formatStatCphAxis,
          textScaler: const TextScaler.linear(1.5),
        ).paint(canvas, const Size(300, 160));
        rec.endRecording().dispose();
      },
    );

    testWidgets('SrsCalendarHeatmap scales month label strip height at 1.5x', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _testApp(
          size: const Size(420, 400),
          textScaler: const TextScaler.linear(1.5),
          home: Scaffold(
            body: SizedBox(
              width: 380,
              child: SrsCalendarHeatmap(
                countsByDay: const <int, int>{20700: 15, 20701: 40},
                today: 20710,
                calendar: const StatCalendar(dayResetHour: 0, weekStartDay: 1),
                dayLabel: (int d) => 'D$d',
                monthLabel: (int d) => 'M${d % 12 + 1}',
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      final Finder monthPositioned = find.descendant(
        of: find.byType(SrsCalendarHeatmap),
        matching: find.byType(Positioned),
      );
      expect(monthPositioned, findsWidgets);
      final SizedBox monthStrip = tester.widget<SizedBox>(
        find
            .ancestor(
              of: monthPositioned.first,
              matching: find.byType(SizedBox),
            )
            .first,
      );
      expect(monthStrip.height, greaterThan(16));
    });
  });

  group('D3: HomeWidgetFrame & HomeSrsPanel @textScaler 2.0', () {
    testWidgets('HomeWidgetFrame header expands above 18dp at textScaler 2.0', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _testApp(
          size: const Size(400, 300),
          textScaler: const TextScaler.linear(2.0),
          home: Scaffold(
            body: SizedBox(
              width: 260,
              height: 160,
              child: HomeWidgetFrame(
                title: 'Past week',
                icon: Icons.bar_chart,
                hueKey: 'week',
                poster: true,
                dense: false,
                child: const HomeWidgetFigure(value: '42', unit: 'cards'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      final Rect headerRect = tester.getRect(find.text('Past week'));
      expect(headerRect.height, greaterThan(kHomeWidgetHeaderHeight));
    });

    testWidgets('HomeSrsPanel in compact 104px cell at textScaler 2.0 keeps '
        'primary due count visible without overflow', (
      WidgetTester tester,
    ) async {
      final SrsDeckListData deckData = SrsDeckListData(
        store: _FakeSrsDbStore(),
        decks: <SrsDeckSummary>[_fakeDeckSummary()],
      );
      const SrsTodayReviewSummary today = SrsTodayReviewSummary(
        count: 35,
        durationMs: 600000,
        again: 3,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            homeSrsDeckListProvider.overrideWithValue(
              AsyncValue<SrsDeckListData?>.data(deckData),
            ),
            homeSrsTodayReviewsProvider.overrideWithValue(
              const AsyncValue<SrsTodayReviewSummary?>.data(today),
            ),
            homeSrsDueCostProvider.overrideWithValue(
              const AsyncValue<SrsDueCosts?>.data(null),
            ),
          ],
          child: TranslationProvider(
            child: _testApp(
              size: const Size(480, 400),
              textScaler: const TextScaler.linear(2.0),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    height: 104,
                    child: HomeSrsPanel(
                      onOpenDecks: () {},
                      onStartReview: (_) {},
                      poster: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      // 104px 高格子在 2.0× 字号下自动让出底部两行汇总，优先保住主计数与开始按钮。
      expect(
        find.byKey(const ValueKey<String>('home-srs-panel-today')),
        findsNothing,
      );
      expect(find.byType(HomeWidgetFigure), findsOneWidget);
      final Rect figRect = tester.getRect(find.byType(HomeWidgetFigure));
      expect(figRect.height, greaterThan(0));
    });
  });
}
