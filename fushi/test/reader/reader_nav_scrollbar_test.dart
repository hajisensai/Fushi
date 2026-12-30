import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart';
import 'package:fushi/src/media/audiobook/reader_quick_settings_sheet.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/reader/reader_navigation_widgets.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// 反馈 xwKQQxssPi：章节多的书在目录里要滑很久。导航侧板的每一页（目录 / 收藏 / 搜索）
/// 都有自己的滚动条：滚动时出现、停下后淡出、手指能拖；短目录不出现。
void main() {
  Future<void> pumpNav(
    WidgetTester tester, {
    required int chapters,
    int current = 0,
    bool apple = false,
  }) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final ThemeNotifier themeNotifier = ThemeNotifier(
      db,
      () => const TextTheme(),
    )..loadFromPrefsSnapshot(<String, String>{});
    final AppModel model = AppModel(testPlatformServices())
      ..themeNotifier = themeNotifier;
    final ReaderSettings? previous = ReaderFushiSource.readerSettings;
    ReaderFushiSource.readerSettings = ReaderSettings(db)
      ..applyPrefsSnapshot(const <String, String>{});
    addTearDown(() async {
      ReaderFushiSource.readerSettings = previous;
      themeNotifier.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => model),
        ],
        child: MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.android,
            extensions: <ThemeExtension<dynamic>>[
              FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
            ],
          ),
          home: Scaffold(
            body: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) =>
                  ReaderQuickSettingsSheet(
                    controller: null,
                    toc: <TtuTocEntry>[
                      for (int i = 0; i < chapters; i++)
                        TtuTocEntry(index: i, label: '第$i話'),
                    ],
                    readerProgress: (current, chapters),
                    onJumpSection: (_, __) async {},
                    onExitReader: () {},
                    ref: ref,
                    isFushiReader: true,
                    presentation:
                        ReaderQuickSettingsPresentation.sideSheetNavigation,
                    onStyleChanged: () async {},
                    onThemeChanged: () async {},
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder bar(String tab) =>
      find.byKey(ValueKey<String>('fushi_nav_scrollbar_$tab'));

  ScrollPosition position(WidgetTester tester, String tab) =>
      tester.widget<FushiScrollbar>(bar(tab)).controller.position;

  RawScrollbarState<RawScrollbar> state(WidgetTester tester, String tab) =>
      tester.state<RawScrollbarState<RawScrollbar>>(
        find
            .descendant(
              of: bar(tab),
              matching: find.byWidgetPredicate((Widget w) => w is RawScrollbar),
            )
            .first,
      );

  double opacity(WidgetTester tester, String tab) =>
      state(tester, tab).scrollbarPainter.fadeoutOpacityAnimation.value;

  for (final bool apple in <bool>[false, true]) {
    testWidgets('长目录：滚动时出现、停下后淡出，手指一拖到底（apple=$apple）', (
      WidgetTester tester,
    ) async {
      await pumpNav(tester, chapters: 300, apple: apple);
      expect(position(tester, 'contents').maxScrollExtent, greaterThan(5000));
      expect(opacity(tester, 'contents'), 0, reason: '没滚动时不占眼');

      await tester.drag(find.text('第2話'), const Offset(0, -120));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(opacity(tester, 'contents'), 1, reason: '滚动时出现');

      final Rect rect = tester.getRect(bar('contents'));
      final TestGesture gesture = await tester.startGesture(
        Offset(rect.right - 4, rect.top + 20),
        kind: PointerDeviceKind.touch,
      );
      // 触摸拖拇指按住即拖（RawScrollbar 的触摸手势是长按识别，时长 0）。
      await tester.pump(const Duration(milliseconds: 200));
      await gesture.moveBy(Offset(0, rect.height));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      final ScrollPosition p = position(tester, 'contents');
      expect(p.pixels, closeTo(p.maxScrollExtent, 1));
      expect(find.text('第299話'), findsOneWidget);
      expect(tester.getRect(find.text('第299話')).bottom, lessThan(rect.bottom));

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(opacity(tester, 'contents'), 0, reason: '停下后淡出');
    });
  }

  testWidgets('拇指只画在页右边距里，不压行尾', (WidgetTester tester) async {
    await pumpNav(tester, chapters: 300);
    final double barRight = tester.getRect(bar('contents')).right;
    final double rowRight = tester
        .getRect(find.byType(ReaderTocRow).first)
        .right;
    final ScrollbarPainter painter = state(tester, 'contents').scrollbarPainter;
    expect(
      barRight - rowRight,
      greaterThanOrEqualTo(painter.thickness + painter.crossAxisMargin),
    );
  });

  testWidgets('打开仍滚到当前章；切页回来位置还在；短目录没有拇指', (WidgetTester tester) async {
    await pumpNav(tester, chapters: 300, current: 200);
    final double opened = position(tester, 'contents').pixels;
    expect(opened, greaterThan(1000));
    expect(find.text('第200話').hitTestable(), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('reader-nav-tab-favorites')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('reader-nav-tab-contents')),
    );
    await tester.pumpAndSettle();
    expect(position(tester, 'contents').pixels, closeTo(opened, 1));

    // 侧板关掉后各页的控制器都释放（再用就抛）。
    final ScrollController controller = tester
        .widget<FushiScrollbar>(bar('contents'))
        .controller;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(() => controller.addListener(() {}), throwsFlutterError);
  });

  testWidgets('短目录滚不动，滚动条不出现', (WidgetTester tester) async {
    await pumpNav(tester, chapters: 3);
    expect(position(tester, 'contents').maxScrollExtent, 0);
    await tester.drag(find.text('第1話'), const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(tester, 'contents'), 0);
    await tester.pumpAndSettle();
  });
}
