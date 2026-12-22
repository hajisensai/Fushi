import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// BUG-3631：iPhone（402 pt 宽）上 Apple 设计系统的分段条放不下时右侧被裁、
/// 横拖也滚不动——[FushiAppleSegmentedControl] 的滑块横拖识别器在手势竞技里
/// 先于外层横向滚动区过 slop，整条分段条上的横拖全被它吃掉。
///
/// 现在：放不下时控件收到视口宽、由库的可滚动分段在控件里横滚；从选中滑块起手的
/// 横拖拖滑块，其余横拖滚动（触屏与鼠标都行）；放得下时横拖任意位置拖滑块。宿主
/// 形态照词典页 `_buildCategorySelector`（HorizontalDragScrollable + 横向
/// SingleChildScrollView + minWidth 撑满）。
void main() {
  const List<String> labels = <String>[
    'Term 5',
    'Kanji dictionaries 1',
    'Frequency 2',
    'Pitch accent 0',
  ];

  ThemeData theme({required bool glass}) => buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: Typography.material2021().black,
    glass: FushiGlassMaterial.off,
    glassDesign: glass,
  );

  Future<void> pumpStrip(
    WidgetTester tester, {
    required bool glass,
    required Size logicalSize,
    required ValueGetter<int> selected,
    required ValueChanged<int> onSelected,
    bool scrollHost = true,
  }) async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = logicalSize * 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme(glass: glass),
        home: FushiGlassScope(
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  final Widget button = adaptiveSegmentedButton<int>(
                    context: context,
                    segments: <ButtonSegment<int>>[
                      for (int i = 0; i < labels.length; i++)
                        ButtonSegment<int>(value: i, label: Text(labels[i])),
                    ],
                    selected: <int>{selected()},
                    onSelectionChanged: (Set<int> next) {
                      if (next.isEmpty) return;
                      setState(() => onSelected(next.first));
                    },
                  );
                  if (!scrollHost) return Center(child: button);
                  return Align(
                    alignment: Alignment.topCenter,
                    child: LayoutBuilder(
                      builder: (BuildContext context, BoxConstraints c) {
                        return HorizontalDragScrollable(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(minWidth: c.maxWidth),
                              child: button,
                            ),
                          ),
                        );
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// 真正滚分段的那个滚动件：Apple 放不下时在控件里，M3E 是宿主的。
  ScrollPosition stripPosition(WidgetTester tester) {
    final Finder inner = find.descendant(
      of: find.byType(FushiAppleSegmentedControl),
      matching: find.byType(Scrollable),
    );
    return tester
        .state<ScrollableState>(
          inner.evaluate().isNotEmpty ? inner : find.byType(Scrollable).first,
        )
        .position;
  }

  const Size iPhone = Size(402, 874);

  testWidgets('Apple：iPhone 宽度放不下时横拖分段条会滚动，末段可滚到并点选（BUG-3631）', (
    WidgetTester tester,
  ) async {
    int selected = 2;
    await pumpStrip(
      tester,
      glass: true,
      logicalSize: iPhone,
      selected: () => selected,
      onSelected: (int v) => selected = v,
    );
    expect(find.byType(FushiAppleSegmentedControl), findsOneWidget);
    final ScrollPosition position = stripPosition(tester);
    expect(
      position.maxScrollExtent,
      greaterThan(0),
      reason: '长英文段名在 402 pt 宽下必须溢出（否则本测试没测到裁切场景）',
    );
    final double viewportRight = tester
        .getRect(find.byType(FushiAppleSegmentedControl))
        .right;
    expect(viewportRight, lessThanOrEqualTo(iPhone.width));
    expect(
      tester.getRect(find.text(labels.last)).left,
      greaterThanOrEqualTo(viewportRight),
      reason: '末段在视口外',
    );

    // 控件把选中段滚进了视口，前面的段可能只露出一截：从非选中段露出部分的中点
    // 起手向左横拖，应滚动分段条，而不是拖滑块改选中。
    final Rect visible = tester
        .getRect(find.text(labels[1]))
        .intersect(tester.getRect(find.byType(FushiAppleSegmentedControl)));
    expect(visible.width, greaterThan(24));
    final Offset start = visible.center;
    await tester.dragFrom(start, const Offset(-3000, 0));
    await tester.pumpAndSettle();
    expect(selected, 2, reason: '滚动不应改动选中段');
    expect(position.pixels, position.maxScrollExtent);

    final Rect last = tester.getRect(find.text(labels.last));
    expect(last.right, lessThanOrEqualTo(viewportRight + 0.5));
    await tester.tap(find.text(labels.last));
    await tester.pumpAndSettle();
    expect(selected, 3, reason: '滚到后末段可点选');
  });

  testWidgets('Apple：溢出时从选中滑块起手的横拖仍拖动滑块（iOS 语义）', (WidgetTester tester) async {
    int selected = 0;
    await pumpStrip(
      tester,
      glass: true,
      logicalSize: iPhone,
      selected: () => selected,
      onSelected: (int v) => selected = v,
    );
    final ScrollPosition position = stripPosition(tester);
    expect(position.maxScrollExtent, greaterThan(0));
    final Rect first = tester.getRect(find.text(labels.first));
    final Rect second = tester.getRect(find.text(labels[1]));
    // 按下与移动之间留一帧（真机必有）：库在按下时把滚动让给滑块。
    final TestGesture drag = await tester.startGesture(first.center);
    await tester.pump();
    await drag.moveTo(first.center + const Offset(24, 0));
    await tester.pump();
    await drag.moveTo(second.center);
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(selected, 1, reason: '滑块被拖到第二段');
    expect(position.pixels, 0, reason: '拖滑块不滚动分段条');
  });

  testWidgets('Apple：宽度够时不出现滚动，横拖任意位置照旧拖滑块', (WidgetTester tester) async {
    int selected = 0;
    await pumpStrip(
      tester,
      glass: true,
      logicalSize: const Size(1600, 900),
      selected: () => selected,
      onSelected: (int v) => selected = v,
    );
    final ScrollPosition position = stripPosition(tester);
    expect(position.maxScrollExtent, 0, reason: '放得下时没有可滚动距离');
    final Rect second = tester.getRect(find.text(labels[1]));
    final Rect last = tester.getRect(find.text(labels.last));
    // 从非选中段起手横拖：放得下时行为不变，滑块跟手、落到松手处的段。
    await tester.dragFrom(second.center, last.center - second.center);
    await tester.pumpAndSettle();
    expect(selected, 3);
  });

  testWidgets('Apple：溢出时还有内容的那一侧淡出，到头的一侧不淡', (WidgetTester tester) async {
    int selected = 0;
    await pumpStrip(
      tester,
      glass: true,
      logicalSize: iPhone,
      selected: () => selected,
      onSelected: (int v) => selected = v,
      scrollHost: false,
    );
    await tester.pumpAndSettle();
    final Rect bar = tester.getRect(find.byType(FushiAppleSegmentedControl));

    /// 轨道底色离页面底色有多远（0 = 完全淡没）；取轨道内边距那一行，不碰文字
    /// 与滑块。
    Future<(int, int)> edges() async {
      final RenderView view = tester.binding.renderViews.first;
      final (int left, int right) = (await tester.runAsync(() async {
        final OffsetLayer layer = view.debugLayer! as OffsetLayer;
        const double ratio = 3;
        final Size size = view.size;
        final ui.Image image = await layer.toImage(
          Offset.zero & (size * ratio),
        );
        final ByteData bytes = (await image.toByteData())!;
        int luma(double x, double y) {
          final int i =
              ((y * ratio).round() * image.width + (x * ratio).round()) * 4;
          return bytes.getUint8(i) +
              bytes.getUint8(i + 1) +
              bytes.getUint8(i + 2);
        }

        final double y = bar.top + 1;
        final int page = luma(bar.center.dx, bar.top - 12);
        final (int, int) out = (
          (luma(bar.left + bar.height / 2, y) - page).abs(),
          (luma(bar.right - bar.height / 2, y) - page).abs(),
        );
        image.dispose();
        return out;
      }))!;
      return (left, right);
    }

    final (int startLeft, int startRight) = await edges();
    expect(startLeft, greaterThan(startRight), reason: '停在起点：只淡右侧');
    final ScrollPosition position = stripPosition(tester);
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final (int endLeft, int endRight) = await edges();
    expect(endRight, greaterThan(endLeft), reason: '停在终点：只淡左侧');
  });

  // 固定宽宿主：旧实现把放不下的段名压成省略号，现在在控件里横滚、文字完整，
  // 所以每一段都必须滚得到、点得到——鼠标也要拖得动。
  for (final PointerDeviceKind kind in <PointerDeviceKind>[
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
  ]) {
    testWidgets('Apple：不在横向滚动区时放不下也能拖到末段点选（${kind.name}）', (
      WidgetTester tester,
    ) async {
      int selected = 0;
      await pumpStrip(
        tester,
        glass: true,
        logicalSize: iPhone,
        selected: () => selected,
        onSelected: (int v) => selected = v,
        scrollHost: false,
      );
      final ScrollPosition position = stripPosition(tester);
      expect(position.maxScrollExtent, greaterThan(0));
      final Rect bar = tester.getRect(find.byType(FushiAppleSegmentedControl));
      expect(bar.left, greaterThanOrEqualTo(16));
      expect(bar.right, lessThanOrEqualTo(iPhone.width - 16));
      final TestGesture drag = await tester.startGesture(
        tester.getCenter(find.text(labels[1])),
        kind: kind,
      );
      for (int i = 0; i < 20; i++) {
        await drag.moveBy(const Offset(-60, 0));
      }
      await drag.up();
      await tester.pumpAndSettle();
      expect(position.pixels, position.maxScrollExtent);
      expect(selected, 0, reason: '滚动不改选中');
      await tester.tap(find.text(labels.last));
      await tester.pumpAndSettle();
      expect(selected, 3);
    });
  }

  testWidgets('Apple：不在横向滚动区、放得下时横拖任意位置照旧拖滑块', (WidgetTester tester) async {
    int selected = 0;
    await pumpStrip(
      tester,
      glass: true,
      logicalSize: const Size(1600, 900),
      selected: () => selected,
      onSelected: (int v) => selected = v,
      scrollHost: false,
    );
    expect(find.byType(Scrollable), findsNothing);
    final Rect bar = tester.getRect(find.byType(FushiAppleSegmentedControl));
    // 从第二段位置起手拖到最右。
    final double segment = (bar.width - 6) / labels.length;
    final Offset start = Offset(bar.left + 3 + segment * 1.5, bar.center.dy);
    await tester.dragFrom(start, Offset(segment * 2, 0));
    await tester.pumpAndSettle();
    expect(selected, 3);
  });

  testWidgets('Material（M3E）：同宽度下横拖分段条同样能滚到末段', (WidgetTester tester) async {
    int selected = 0;
    await pumpStrip(
      tester,
      glass: false,
      logicalSize: iPhone,
      selected: () => selected,
      onSelected: (int v) => selected = v,
    );
    expect(find.byType(FushiAppleSegmentedControl), findsNothing);
    final ScrollPosition position = stripPosition(tester);
    expect(position.maxScrollExtent, greaterThan(0));
    await tester.dragFrom(
      tester.getCenter(find.text(labels.first).first),
      const Offset(-3000, 0),
    );
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);
    expect(selected, 0);
  });
}
