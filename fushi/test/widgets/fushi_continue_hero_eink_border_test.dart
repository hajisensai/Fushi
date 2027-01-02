import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/fushi_card.dart';
import 'package:fushi/src/utils/components/fushi_continue_hero.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

ThemeData _einkTheme() => buildFushiThemeData(
  scheme: buildEinkColorScheme(Brightness.light),
  textTheme: Typography.material2021().black,
  eink: true,
  shell: const FushiShellTheme(contentLayout: ShellContentLayout.grid),
);

Future<Uint8List> _captureRgba(
  WidgetTester tester,
  GlobalKey boundaryKey,
) async {
  final RenderRepaintBoundary boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ui.Image? image = await tester.runAsync<ui.Image>(
    () => boundary.toImage(pixelRatio: 1),
  );
  addTearDown(image!.dispose);
  final ByteData? data = await tester.runAsync<ByteData?>(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  return data!.buffer.asUint8List();
}

int _pixelAt(Uint8List rgba, int width, int x, int y) {
  final int i = (y * width + x) * 4;
  return (rgba[i + 3] << 24) |
      (rgba[i] << 16) |
      (rgba[i + 1] << 8) |
      (rgba[i + 2]);
}

Future<void> _expectFourSolidBorders(
  WidgetTester tester, {
  required GlobalKey boundaryKey,
  required Rect cardRect,
  required Color expectedColor,
  String? reason,
}) async {
  final Rect boundaryRect = tester.getRect(find.byKey(boundaryKey));
  final Uint8List rgba = await _captureRgba(tester, boundaryKey);
  final int width = boundaryRect.width.round();
  final int midX = (cardRect.center.dx - boundaryRect.left).round();
  final int topY = (cardRect.top - boundaryRect.top).round();
  final int bottomY = (cardRect.bottom - boundaryRect.top).round() - 1;
  final int leftX = (cardRect.left - boundaryRect.left).round();
  final int rightX = (cardRect.right - boundaryRect.left).round() - 1;
  final int midY = (cardRect.center.dy - boundaryRect.top).round();
  final int expected = expectedColor.toARGB32();
  expect(_pixelAt(rgba, width, midX, topY), expected, reason: '$reason top');
  expect(
    _pixelAt(rgba, width, midX, bottomY),
    expected,
    reason: '$reason bottom',
  );
  expect(_pixelAt(rgba, width, leftX, midY), expected, reason: '$reason left');
  expect(
    _pixelAt(rgba, width, rightX, midY),
    expected,
    reason: '$reason right',
  );
}

void main() {
  for (final ({
        String label,
        Size viewport,
        double width,
        double heroHeight,
        double textScale,
      })
      scenario
      in <
        ({
          String label,
          Size viewport,
          double width,
          double heroHeight,
          double textScale,
        })
      >[
        (
          label: '窄屏 2×3 长标题 + 双元信息（heroHeight=120）',
          viewport: const Size(390, 844),
          width: 350,
          heroHeight: 120,
          textScale: 1.0,
        ),
        (
          label: '窄屏矮格（heroHeight=80，小于 60 + 24）',
          viewport: const Size(390, 844),
          width: 350,
          heroHeight: 80,
          textScale: 1.0,
        ),
        (
          label: '窄屏大字号（heroHeight=120, textScale=1.5）',
          viewport: const Size(390, 844),
          width: 350,
          heroHeight: 120,
          textScale: 1.5,
        ),
        (
          label: '宽卡 roomy 分支（width=800, heroHeight=120）',
          viewport: const Size(900, 600),
          width: 800,
          heroHeight: 120,
          textScale: 1.0,
        ),
      ]) {
    testWidgets('首页墨水屏「继续」主卡四边边框完整：${scenario.label}', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = scenario.viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final GlobalKey boundaryKey = GlobalKey();
      final ThemeData theme = _einkTheme();
      final double frameHeight = scenario.heroHeight + 16 * 2 + 18 + 6;
      const ValueKey<String> cardKey = ValueKey<String>('eink-hero-card');
      const ValueKey<String> slotKey = ValueKey<String>('eink-hero-slot');

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: MediaQuery(
            data: MediaQueryData(
              size: scenario.viewport,
              textScaler: TextScaler.linear(scenario.textScale),
            ),
            child: Scaffold(
              body: RepaintBoundary(
                key: boundaryKey,
                child: Center(
                  child: SizedBox(
                    width: scenario.width,
                    height: frameHeight,
                    child: HomeWidgetFrame(
                      title: '继续',
                      icon: FushiIcons.playCircle,
                      dense: false,
                      child: SizedBox(
                        key: slotKey,
                        height: scenario.heroHeight,
                        child: Builder(
                          builder: (BuildContext context) {
                            final double gap = FushiDesignTokens.of(
                              context,
                            ).spacing.gap;
                            final double cover = (scenario.heroHeight - gap * 3)
                                .clamp(0.0, double.infinity);
                            return FushiContinueSpotlight(
                              main: FushiContinueEntry(
                                key: cardKey,
                                cover: const ColoredBox(
                                  color: Color(0xFFCCCCCC),
                                ),
                                eyebrow: '2 分钟前',
                                title: '这是一个在手机窄屏上会换行到两行的长书名标题示例',
                                metaLines: const <String>['阅读 · 第一卷', '尚未关联追踪'],
                                progress: 0.42,
                                progressLabel: '42%',
                                onOpen: () {},
                              ),
                              heroCoverHeight: cover,
                              soloCoverHeight: cover,
                              staggerEntrance: false,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final Rect slotRect = tester.getRect(find.byKey(slotKey));
      final Rect cardRect = tester.getRect(find.byKey(cardKey));
      expect(
        cardRect.bottom,
        lessThanOrEqualTo(slotRect.bottom + 0.01),
        reason: scenario.label,
      );
      await _expectFourSolidBorders(
        tester,
        boundaryKey: boundaryKey,
        cardRect: cardRect,
        expectedColor: theme.colorScheme.outline,
        reason: scenario.label,
      );
    });
  }

  testWidgets('墨水屏剧照主卡（FushiContinueStillCard）四边边框不被封面盖住', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final GlobalKey boundaryKey = GlobalKey();
    final ThemeData theme = _einkTheme();

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: RepaintBoundary(
            key: boundaryKey,
            child: Center(
              child: SizedBox(
                width: 240,
                height: 136,
                child: FushiContinueStillCard(
                  entry: FushiContinueEntry(
                    key: const ValueKey<String>('eink-still'),
                    cover: const ColoredBox(color: Color(0xFFFFFFFF)),
                    coverAspectRatio: 16 / 9,
                    eyebrow: '第 1 集',
                    title: '剧照标题',
                    progress: 0.5,
                    onOpen: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final Rect cardRect = tester.getRect(find.byType(FushiCard));
    await _expectFourSolidBorders(
      tester,
      boundaryKey: boundaryKey,
      cardRect: cardRect,
      expectedColor: theme.colorScheme.outline,
      reason: 'still card',
    );
  });

  testWidgets('墨水屏剧照小卡（FushiContinueSideTile）四边边框不被封面盖住', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final GlobalKey boundaryKey = GlobalKey();
    final ThemeData theme = _einkTheme();

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: RepaintBoundary(
            key: boundaryKey,
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Builder(
                  builder: (BuildContext context) {
                    const FushiContinueSideMeta meta =
                        FushiContinueSideMeta.stillTitleOnly;
                    return FushiContinueSideTile(
                      entry: FushiContinueEntry(
                        key: const ValueKey<String>('eink-still-tile'),
                        cover: const ColoredBox(color: Color(0xFFFFFFFF)),
                        coverAspectRatio: 16 / 9,
                        subtitle: '第 2 集',
                        title: '剧照小卡标题',
                        progress: 0.5,
                        onOpen: () {},
                      ),
                      coverHeight: 90,
                      meta: meta,
                      metaHeight: meta.heightFor(context),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final Rect cardRect = tester.getRect(
      find.byKey(const ValueKey<String>('eink-still-tile')),
    );
    await _expectFourSolidBorders(
      tester,
      boundaryKey: boundaryKey,
      cardRect: cardRect,
      expectedColor: theme.colorScheme.outline,
      reason: 'still tile',
    );
  });
}
