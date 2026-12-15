import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';

void main() {
  group('automatic UI scale calculation', () {
    test('defaults to phone-sized scale on a regular mobile viewport', () {
      final double scale = FushiAppUiScale.automaticScaleForViewport(
        viewport: const Size(390, 844),
        platform: TargetPlatform.android,
      );

      expect(scale, closeTo(1.0, 0.001));
    });

    test('shrinks cramped mobile viewports but grows tablet viewports', () {
      final double smallPhone = FushiAppUiScale.automaticScaleForViewport(
        viewport: const Size(320, 568),
        platform: TargetPlatform.android,
      );
      final double tablet = FushiAppUiScale.automaticScaleForViewport(
        viewport: const Size(768, 1024),
        platform: TargetPlatform.android,
      );

      expect(smallPhone, lessThan(1.0));
      expect(smallPhone, greaterThanOrEqualTo(0.92));
      expect(tablet, greaterThan(1.0));
      expect(tablet, lessThanOrEqualTo(1.12));
    });

    test('uses desktop window size as a continuous input', () {
      final double compactWindow = FushiAppUiScale.automaticScaleForViewport(
        viewport: const Size(800, 600),
        platform: TargetPlatform.windows,
      );
      final double fullHdWindow = FushiAppUiScale.automaticScaleForViewport(
        viewport: const Size(1920, 1080),
        platform: TargetPlatform.windows,
      );
      final double largeWindow = FushiAppUiScale.automaticScaleForViewport(
        viewport: const Size(3840, 2160),
        platform: TargetPlatform.windows,
      );

      expect(compactWindow, lessThan(1.0));
      expect(fullHdWindow, greaterThan(1.0));
      expect(largeWindow, greaterThan(fullHdWindow));
      expect(largeWindow, lessThanOrEqualTo(1.16));
    });

    test('falls back to defaultScale for invalid viewport sizes', () {
      expect(
        FushiAppUiScale.automaticScaleForViewport(
          viewport: Size.zero,
          platform: TargetPlatform.android,
        ),
        FushiAppUiScale.defaultScale,
      );
      expect(
        FushiAppUiScale.automaticScaleForViewport(
          viewport: const Size(double.nan, 800),
          platform: TargetPlatform.windows,
        ),
        FushiAppUiScale.defaultScale,
      );
    });
  });

  testWidgets('整体缩放：固定尺寸子节点视觉尺寸按 scale 放大', (WidgetTester tester) async {
    const Key boxKey = Key('scaled-box');
    await tester.pumpWidget(
      MaterialApp(
        builder: (BuildContext context, Widget? child) => FushiAppUiScale(
          scale: 2.0,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            key: boxKey,
            width: 100,
            height: 100,
            child: ColoredBox(color: Color(0xFF000000)),
          ),
        ),
      ),
    );

    final Size logical = tester.getSize(find.byKey(boxKey));
    final Rect visual = tester.getRect(find.byKey(boxKey));
    expect(logical.width, 100);
    expect(visual.width, 200);
    expect(visual.height, 200);
  });

  testWidgets('整体缩放：不再改写 textScaler（系统字号缩放原样透传）', (WidgetTester tester) async {
    late double textScale;
    await tester.pumpWidget(
      MaterialApp(
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.2)),
          child: FushiAppUiScale(
            scale: 2.0,
            child: child ?? const SizedBox.shrink(),
          ),
        ),
        home: Builder(
          builder: (BuildContext context) {
            textScale = MediaQuery.textScalerOf(context).scale(1);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(textScale, closeTo(1.2, 0.001));
  });

  testWidgets('缩小 (scale<1)：屏幕底部按钮仍可命中点击（无 OverflowBox 死区）', (
    WidgetTester tester,
  ) async {
    bool bottomTapped = false;
    bool topTapped = false;
    await tester.pumpWidget(
      MaterialApp(
        builder: (BuildContext context, Widget? child) => FushiAppUiScale(
          scale: 0.5,
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(
          body: Stack(
            children: <Widget>[
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 80,
                  height: 40,
                  child: GestureDetector(
                    onTap: () => topTapped = true,
                    child: const ColoredBox(color: Color(0xFF0000FF)),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 120,
                  height: 48,
                  child: GestureDetector(
                    onTap: () => bottomTapped = true,
                    child: const ColoredBox(color: Color(0xFFFF0000)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byType(GestureDetector).first); // top-left
    await tester.tap(find.byType(GestureDetector).last); // bottom-center
    await tester.pump();

    expect(topTapped, isTrue, reason: '左上控件应可点击');
    expect(bottomTapped, isTrue, reason: '缩小后底栏控件不应落入命中死区');
  });

  testWidgets('scale==1.0 走快路径：不插入 Transform，无额外变换', (
    WidgetTester tester,
  ) async {
    const Key boxKey = Key('unscaled-box');
    await tester.pumpWidget(
      MaterialApp(
        builder: (BuildContext context, Widget? child) => FushiAppUiScale(
          scale: 1.0,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            key: boxKey,
            width: 100,
            height: 100,
            child: ColoredBox(color: Color(0xFF000000)),
          ),
        ),
      ),
    );
    final Rect visual = tester.getRect(find.byKey(boxKey));
    expect(visual.width, 100);
  });

  // BUG-3773：宽松约束（Stack 非定位子 / Align 下）时 RenderFittedBox 曾把自己缩成
  // 子树尺寸 canvas = view/s，变换比例退化成 1：既不缩放，层又被撑成 canvas 大小。
  testWidgets('宽松约束下照样按 scale 缩放、层占满 view', (WidgetTester tester) async {
    const Key boxKey = Key('loose-box');
    const Key layerKey = Key('loose-layer');
    await tester.binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(
        home: Stack(
          children: <Widget>[
            FushiAppUiScale(
              key: layerKey,
              scale: 2.0,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  key: boxKey,
                  width: 100,
                  height: 100,
                  child: ColoredBox(color: Color(0xFF000000)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    expect(tester.getSize(find.byKey(layerKey)), const Size(800, 600));
    final Rect visual = tester.getRect(find.byKey(boxKey));
    expect(visual.width, 200);
    expect(visual.height, 200);
  });

  group('maxScaleForViewport（反馈 j4a5o-RX_W：缩放不得把界面锁死）', () {
    test('手机视口封顶，缩放后画布短边不低于下限', () {
      for (final Size v in const <Size>[
        Size(360, 800),
        Size(411, 891),
        Size(320, 568),
        Size(800, 360),
      ]) {
        final double max = FushiAppUiScale.maxScaleForViewport(v);
        final double shortest = v.shortestSide;
        expect(max, lessThan(FushiAppUiScale.maxScale), reason: '$v');
        expect(max, greaterThanOrEqualTo(FushiAppUiScale.defaultScale));
        expect(
          shortest / max,
          greaterThanOrEqualTo(FushiAppUiScale.minCanvasShortSide - 1e-6),
          reason: '$v',
        );
      }
      expect(FushiAppUiScale.maxScaleForViewport(const Size(360, 800)), 1.5);
    });

    test('大屏恢复到 300% 上限，极小视口也至少 100%', () {
      expect(
        FushiAppUiScale.maxScaleForViewport(const Size(1920, 1080)),
        FushiAppUiScale.maxScale,
      );
      expect(
        FushiAppUiScale.maxScaleForViewport(const Size(100, 100)),
        FushiAppUiScale.defaultScale,
      );
    });

    test('视口未知时不设限', () {
      expect(
        FushiAppUiScale.maxScaleForViewport(Size.zero),
        FushiAppUiScale.maxScale,
      );
    });
  });
}
