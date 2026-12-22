import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_status_footer.dart';
import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_audio/fushi_audio.dart' show StudySessionTotals;
import 'package:material_ui/material_ui.dart';

/// 手动暂停统计时阅读页常驻一个小暂停图标，点它恢复计时（拍板 AlLTnbhJ1o-hint）。
///
/// 此前暂停后阅读页没有任何标记：控制栏收起、或关了「显示阅读计时器」时，只有打开统计
/// 面板才看得到「已暂停」。
void main() {
  const StudySessionTotals stopped = (
    durationMs: 61000,
    chars: 900,
    active: false,
  );

  Widget app(Widget child, {bool apple = false}) => MaterialApp(
    theme: apple
        ? buildFushiThemeData(
            scheme: const ColorScheme.light(),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.minimal,
            glassDesign: true,
          ).copyWith(platform: TargetPlatform.windows)
        : null,
    home: Scaffold(
      body: Align(alignment: Alignment.bottomRight, child: child),
    ),
  );

  Widget footer({
    required bool paused,
    bool showTimer = true,
    bool showProgress = true,
    ({String? start, String? center, String? end})? slots,
    double width = 700,
    VoidCallback? onToggle,
    VoidCallback? onTap,
  }) => SizedBox(
    width: width,
    child: ReaderStatusFooter(
      sessionTotals: () => stopped,
      currentChars: 64988,
      totalChars: 123962,
      showTimer: showTimer,
      showProgress: showProgress,
      showChars: false,
      showSpeed: false,
      slotTexts: slots,
      textColor: Colors.black,
      backgroundColor: Colors.white,
      statsPaused: paused,
      onTapTracker: onToggle,
      onTap: onTap,
    ),
  );

  const Key inRow = ValueKey<String>('fushi_status_paused');

  testWidgets(
    'the readouts carry the badge only while paused; tapping resumes',
    (WidgetTester tester) async {
      await tester.pumpWidget(app(footer(paused: false)));
      expect(find.byType(ReaderStatsPausedBadge), findsNothing);

      int toggles = 0;
      int chrome = 0;
      await tester.pumpWidget(
        app(
          footer(
            paused: true,
            onToggle: () => toggles++,
            onTap: () => chrome++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Rect badge = tester.getRect(find.byKey(inRow));
      final Rect progress = tester.getRect(
        find.byKey(const ValueKey<String>('fushi_status_progress_track')),
      );
      expect(badge.right, lessThan(progress.left), reason: '在进度信息旁、排在最前');
      expect(
        tester.getRect(find.byType(ReaderStatusFooter)).height,
        kReaderStatusFooterHeight,
        reason: '暂停不改行高，正文不重排',
      );
      await tester.tap(find.byKey(inRow));
      expect(toggles, 1);
      expect(chrome, 0, reason: '点提示是恢复计时，不是唤出控制栏');
    },
  );

  testWidgets('the badge does not depend on the readout switches', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(app(footer(paused: true, showTimer: false)));
    expect(find.byKey(inRow), findsOneWidget);
    // 四个读数全关、页脚只放了自定义内容：提示仍在右端。
    await tester.pumpWidget(
      app(
        footer(
          paused: true,
          showTimer: false,
          showProgress: false,
          slots: (start: '12:00', center: null, end: null),
        ),
      ),
    );
    expect(find.byKey(inRow), findsOneWidget);
    // 窄窗：给提示让出宽度后读数降级，不溢出。
    await tester.pumpWidget(app(footer(paused: true, width: 150)));
    expect(find.byKey(inRow), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('playback bar readouts carry the badge too', (
    WidgetTester tester,
  ) async {
    int toggles = 0;
    await tester.pumpWidget(
      app(
        SizedBox(
          width: 400,
          height: 56,
          child: ReaderStatusInline(
            sessionTotals: () => stopped,
            currentChars: 1,
            totalChars: 10,
            showTimer: false,
            showProgress: true,
            showChars: false,
            showSpeed: false,
            textColor: Colors.black,
            statsPaused: true,
            onToggleTimer: () => toggles++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_bar_status_paused')),
    );
    expect(toggles, 1);
  });

  for (final bool apple in <bool>[false, true]) {
    testWidgets('standalone badge has a 48 px target, a label and an entrance '
        '(${apple ? 'Apple' : 'MD3'})', (WidgetTester tester) async {
      int taps = 0;
      await tester.pumpWidget(
        app(
          ReaderStatsPausedBadge(
            color: Colors.black,
            size: kReaderStatsPausedBadgeStandaloneSize,
            iconSize: 20,
            onPressed: () => taps++,
          ),
          apple: apple,
        ),
      );
      expect(tester.binding.hasScheduledFrame, isTrue, reason: '缩放淡入');
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(ReaderStatsPausedBadge)),
        const Size.square(48),
      );
      expect(
        find.byIcon(
          apple
              ? CupertinoIcons.pause_circle_fill
              : FushiIcons.filled(FushiIcons.pauseCircle),
        ),
        findsOneWidget,
      );
      // Apple 分支不画 Material Tooltip，按共用按钮组件的 tooltip 参数断言。
      expect(
        tester
            .widget<FushiIconButtonControl>(find.byType(FushiIconButtonControl))
            .tooltip,
        'Reading stats paused. Tap to resume',
      );
      await tester.tap(find.byType(ReaderStatsPausedBadge));
      expect(taps, 1);
    });
  }

  test('standalone exactly when no readout row can carry it', () {
    bool standalone({
      bool paused = true,
      bool loaded = true,
      bool footer = false,
      bool inline = false,
    }) => readerStatsPausedBadgeStandalone(
      paused: paused,
      hasEverLoaded: loaded,
      footerVisible: footer,
      inlineStatusPainted: inline,
    );
    expect(standalone(), isTrue, reason: '控制栏收起 / 读数全关');
    expect(standalone(footer: true), isFalse);
    expect(standalone(inline: true), isFalse);
    expect(standalone(paused: false), isFalse);
    expect(standalone(loaded: false), isFalse);
  });

  test('only a pause that needs a manual resume is announced', () {
    ReaderStudyClockStartGate gate(ReaderStudyClockStartMode mode) =>
        ReaderStudyClockStartGate(mode);
    final ReaderStudyClockStartGate open = gate(
      ReaderStudyClockStartMode.onOpen,
    );
    expect(open.needsManualResume, isFalse);
    open.toggleManualPause();
    expect(open.needsManualResume, isTrue);
    // 自动恢复不做：翻页不清手动暂停。
    expect(
      open.noteUnitArrival(previous: (0, 100), start: 100, end: 200),
      isFalse,
    );
    expect(open.needsManualResume, isTrue);
    open.toggleManualPause();
    expect(open.needsManualResume, isFalse);

    final ReaderStudyClockStartGate turn = gate(
      ReaderStudyClockStartMode.onPageTurn,
    );
    expect(turn.needsManualResume, isFalse, reason: '首次翻页会自己起表');
    turn.toggleManualPause();
    turn.toggleManualPause();
    expect(turn.needsManualResume, isTrue);
    expect(gate(ReaderStudyClockStartMode.manual).needsManualResume, isTrue);
  });
}
