import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_danmaku_overlay.dart';

VideoDanmakuItem _item(int startMs, String text) => VideoDanmakuItem(
  startMs: startMs,
  text: text,
  mode: VideoDanmakuMode.scroll,
  colorArgb: 0xFFFFFFFF,
);

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SizedBox(width: 400, height: 200, child: child)),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets(
    'VideoDanmakuOverlay is IgnorePointer and caps rendered widgets',
    (WidgetTester tester) async {
      int positionMs = 1000;
      await _pump(
        tester,
        VideoDanmakuOverlay(
          items: <VideoDanmakuItem>[_item(0, 'first'), _item(10, 'second')],
          enabled: true,
          maxActive: 1,
          positionMs: () => positionMs,
        ),
      );

      final IgnorePointer ignorePointer = tester.widget<IgnorePointer>(
        find.byKey(const Key('video-danmaku-ignore-pointer')),
      );
      expect(ignorePointer.ignoring, isTrue);
      expect(find.text('first'), findsOneWidget);
      expect(
        find.text('second'),
        findsNothing,
        reason: 'maxActive should cap render count before widgets are built',
      );

      positionMs = 10000;
      await tester.pump();
      expect(
        find.text('first'),
        findsNothing,
        reason: 'seek/tick rebuild must not keep stale active comments',
      );
    },
  );

  testWidgets(
    'disabled overlay renders nothing but keeps pointer passthrough',
    (WidgetTester tester) async {
      await _pump(
        tester,
        VideoDanmakuOverlay(
          items: <VideoDanmakuItem>[_item(0, 'hidden')],
          enabled: false,
          maxActive: 20,
          positionMs: () => 1000,
        ),
      );

      final IgnorePointer ignorePointer = tester.widget<IgnorePointer>(
        find.byKey(const Key('video-danmaku-ignore-pointer')),
      );
      expect(ignorePointer.ignoring, isTrue);
      expect(find.text('hidden'), findsNothing);
    },
  );

  testWidgets('disabled or empty overlay does not keep a frame ticker alive', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      VideoDanmakuOverlay(
        items: <VideoDanmakuItem>[_item(0, 'hidden')],
        enabled: false,
        maxActive: 20,
        positionMs: () => 1000,
      ),
    );

    await tester.pumpAndSettle(
      const Duration(milliseconds: 16),
      EnginePhase.sendSemanticsUpdate,
      const Duration(milliseconds: 120),
    );

    await _pump(
      tester,
      VideoDanmakuOverlay(
        items: const <VideoDanmakuItem>[],
        enabled: true,
        maxActive: 20,
        positionMs: () => 1000,
      ),
    );

    await tester.pumpAndSettle(
      const Duration(milliseconds: 16),
      EnginePhase.sendSemanticsUpdate,
      const Duration(milliseconds: 120),
    );
  });

  double scrollLeft(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dx;

  testWidgets(
    'scroll danmaku interpolates between low-frequency position samples',
    (WidgetTester tester) async {
      // 播放器时钟固定不动（模拟 media_kit state.position ~200ms 才更新的那段间隙），
      // 但时间在推进 + 正在播放：插值必须让滚动弹幕继续左移，而不是卡住等下次采样。
      await _pump(
        tester,
        VideoDanmakuOverlay(
          items: <VideoDanmakuItem>[_item(0, 'x')],
          enabled: true,
          maxActive: 20,
          positionMs: () => 2000,
          isPlaying: () => true,
          speed: () => 1.0,
        ),
      );

      final double before = scrollLeft(tester, 'x');
      await tester.pump(const Duration(milliseconds: 50));
      final double after = scrollLeft(tester, 'x');

      expect(
        after,
        lessThan(before),
        reason: '真值未更新的帧里，插值让滚动弹幕平滑左移（消除 ~200ms 跳格）',
      );
    },
  );

  testWidgets(
    'scroll danmaku moves at a steady pace under a coarse, late player clock',
    (WidgetTester tester) async {
      // 真实播放器时钟：约 200ms 才更新一次，每次到达还带不定延迟（这里交替 0 / 90ms）。
      // 修前每次采样都硬重锚 + 只进不退钳制：采样偏晚时弹幕原地停住、偏早时一下跳过去，
      // 就是「一卡一卡地抽动前进」。修后每帧位移必须连续、均匀。
      int trueMs = 2000;
      int raw = 2000;
      int sample = 0;
      await _pump(
        tester,
        VideoDanmakuOverlay(
          items: <VideoDanmakuItem>[_item(0, 'x')],
          enabled: true,
          maxActive: 20,
          positionMs: () => raw,
          isPlaying: () => true,
          speed: () => 1.0,
        ),
      );

      double last = scrollLeft(tester, 'x');
      final List<double> steps = <double>[];
      for (int frame = 0; frame < 120; frame++) {
        trueMs += 16;
        if (trueMs - 2000 >= (sample + 1) * 200) {
          sample++;
          raw = trueMs - (sample.isOdd ? 90 : 0);
        }
        await tester.pump(const Duration(milliseconds: 16));
        final double now = scrollLeft(tester, 'x');
        steps.add(last - now);
        last = now;
      }

      final double minStep = steps.reduce(
        (double a, double b) => a < b ? a : b,
      );
      final double maxStep = steps.reduce(
        (double a, double b) => a > b ? a : b,
      );
      expect(minStep, greaterThan(0), reason: '任何一帧都不能停住（修前采样偏晚时原地顿住）');
      expect(
        maxStep / minStep,
        lessThan(1.5),
        reason: '帧间位移均匀，不能一顿一跳（实测 steps: $steps）',
      );
    },
  );

  testWidgets('paused danmaku freezes (no extrapolation drift)', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      VideoDanmakuOverlay(
        items: <VideoDanmakuItem>[_item(0, 'x')],
        enabled: true,
        maxActive: 20,
        positionMs: () => 2000,
        isPlaying: () => false,
        speed: () => 1.0,
      ),
    );

    final double before = scrollLeft(tester, 'x');
    await tester.pump(const Duration(milliseconds: 200));
    final double after = scrollLeft(tester, 'x');

    expect(after, before, reason: '暂停时插值冻结在真值，弹幕不应继续漂移');
  });

  testWidgets('speed scales interpolation (2x drifts ~twice as far)', (
    WidgetTester tester,
  ) async {
    Future<double> travel(double speed) async {
      await _pump(
        tester,
        VideoDanmakuOverlay(
          items: <VideoDanmakuItem>[_item(0, 'x')],
          enabled: true,
          maxActive: 20,
          positionMs: () => 2000,
          isPlaying: () => true,
          speed: () => speed,
        ),
      );
      final double before = scrollLeft(tester, 'x');
      await tester.pump(const Duration(milliseconds: 60));
      final double after = scrollLeft(tester, 'x');
      return before - after; // 左移距离（正数）
    }

    final double at1x = await travel(1.0);
    final double at2x = await travel(2.0);
    expect(at2x, greaterThan(at1x), reason: '倍速时按帧外推更快，弹幕单帧左移更远');
  });

  testWidgets(
    'scroll danmaku is monotonic: backward raw jitter never reverses',
    (WidgetTester tester) async {
      // media_kit `state.position` 偶发小幅回退时，弹幕绝不能往右跳回——否则退出边缘
      // 会来回穿越活动/淡出阈值，表现为「来回跳动 + 忽隐忽现」。
      int raw = 2000;
      await _pump(
        tester,
        VideoDanmakuOverlay(
          items: <VideoDanmakuItem>[_item(0, 'x')],
          enabled: true,
          maxActive: 20,
          positionMs: () => raw,
          isPlaying: () => true,
          speed: () => 1.0,
        ),
      );

      final double l0 = scrollLeft(tester, 'x');
      await tester.pump(const Duration(milliseconds: 100));
      final double l1 = scrollLeft(tester, 'x');
      expect(l1, lessThan(l0), reason: '正常播放时滚动弹幕左移');

      raw = 1950; // 播放器时钟小幅回退（<1s，非 seek）
      await tester.pump(const Duration(milliseconds: 16));
      final double l2 = scrollLeft(tester, 'x');
      expect(l2, lessThanOrEqualTo(l1), reason: 'raw 小幅回退时弹幕只进不退（消除来回跳动）');
    },
  );

  testWidgets(
    'scroll danmaku has left the viewport on its last rendered frame',
    (WidgetTester tester) async {
      // BUG-1297：在**真实渲染宽度**上验证退场——弹幕停止渲染的那一帧，它的文本框
      // 必须已经整体越过视口左边界，而不是右半截还挂在画面里被整条抹掉。
      const String text = 'とても長いコメントですとても長いコメントです';
      await _pump(
        tester,
        VideoDanmakuOverlay(
          items: <VideoDanmakuItem>[_item(0, text)],
          enabled: true,
          maxActive: 20,
          // 暂停：插值冻结在真值，几何完全由 positionMs 决定。
          positionMs: () => 8000,
          isPlaying: () => false,
          speed: () => 1.0,
        ),
      );

      final Rect viewport = tester.getRect(find.byType(VideoDanmakuOverlay));
      final Rect rendered = tester.getRect(find.text(text));
      expect(
        rendered.right,
        lessThanOrEqualTo(viewport.left + 0.01),
        reason: '最后一帧文本右边缘应已越过视口左边界，下一帧移出活动集才不会突兀',
      );
    },
  );

  testWidgets('scroll danmaku stays fully opaque all the way out', (
    WidgetTester tester,
  ) async {
    Future<double> opacityAt(
      int positionMs, {
      VideoDanmakuMode mode = VideoDanmakuMode.scroll,
    }) async {
      await _pump(
        tester,
        VideoDanmakuOverlay(
          items: <VideoDanmakuItem>[
            VideoDanmakuItem(
              startMs: 0,
              text: 'コメント',
              mode: mode,
              colorArgb: 0xFFFFFFFF,
            ),
          ],
          enabled: true,
          maxActive: 20,
          positionMs: () => positionMs,
          isPlaying: () => false,
          speed: () => 1.0,
        ),
      );
      expect(find.text('コメント'), findsOneWidget);
      // 画面上真正生效的透明度 = 弹幕文本所在图层往上的 OpacityLayer。
      Layer? layer = tester
          .renderObject(
            find
                .ancestor(
                  of: find.text('コメント'),
                  matching: find.byType(RepaintBoundary),
                )
                .first,
          )
          .debugLayer;
      double opacity = 1;
      while (layer != null) {
        if (layer is OpacityLayer) opacity *= (layer.alpha ?? 255) / 255;
        layer = layer.parent;
      }
      return opacity;
    }

    // 对照：固定弹幕末段确实在淡出，证明这里量得到透明度。
    expect(await opacityAt(3900, mode: VideoDanmakuMode.top), lessThan(0.9));
    expect(await opacityAt(4000), 1.0);
    expect(await opacityAt(7600), 1.0, reason: '旧实现在此处已开始渐隐（progress>0.88）');
    expect(await opacityAt(8000), 1.0, reason: '退场靠位移，不靠渐隐');
  });

  testWidgets('large backward raw (seek) re-aligns danmaku position', (
    WidgetTester tester,
  ) async {
    int raw = 6000;
    await _pump(
      tester,
      VideoDanmakuOverlay(
        items: <VideoDanmakuItem>[_item(0, 'x')],
        enabled: true,
        maxActive: 20,
        positionMs: () => raw,
        isPlaying: () => true,
        speed: () => 1.0,
      ),
    );
    final double before = scrollLeft(tester, 'x');
    // 真正 seek 回退（>1s）：弹幕应对齐到新位置（更靠右，progress 变小）。
    raw = 1000;
    await tester.pump(const Duration(milliseconds: 16));
    final double after = scrollLeft(tester, 'x');
    expect(after, greaterThan(before), reason: 'seek 回退是真正的位置跳变，弹幕对齐真值（更靠右）');
  });

  testWidgets('a danmaku leaving the screen never re-rows the survivors', (
    WidgetTester tester,
  ) async {
    // BUG-1607 的真实渲染层守卫：逐帧推进播放，记录每条弹幕**第一次渲染时**的
    // 纵坐标，之后任何一帧都不许变。旧实现每帧按当前活动集重排行号，第一条
    // 一过期，后面每条的 top 就整体上移一格。
    int clock = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 200,
            child: VideoDanmakuOverlay(
              items: <VideoDanmakuItem>[
                for (int i = 0; i < 8; i++) _item(i * 500, 'コメント$i'),
              ],
              enabled: true,
              maxActive: 20,
              maxLanes: 4,
              positionMs: () => clock,
              isPlaying: () => true,
              speed: () => 1.0,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    double topOf(String text) => tester.getTopLeft(find.text(text)).dy;

    final Map<String, double> firstTop = <String, double>{};
    final Set<String> retired = <String>{};
    bool sawRetirementWithSurvivors = false;
    for (int step = 0; step <= 120; step++) {
      clock = step * 100;
      await tester.pump(const Duration(milliseconds: 100));
      final Set<String> onScreen = <String>{};
      for (int i = 0; i < 8; i++) {
        final String text = 'コメント$i';
        if (find.text(text).evaluate().isEmpty) continue;
        onScreen.add(text);
        expect(
          retired.contains(text),
          isFalse,
          reason: '$text 退场后又在 clock=$clock 冒出来了',
        );
        final double top = topOf(text);
        final double? seen = firstTop[text];
        if (seen == null) {
          firstTop[text] = top;
        } else {
          expect(top, seen, reason: '$text 在 clock=$clock 换了行（出生时 top=$seen）');
        }
      }
      for (final String text in firstTop.keys) {
        if (!onScreen.contains(text)) retired.add(text);
      }
      if (retired.isNotEmpty && onScreen.isNotEmpty) {
        sawRetirementWithSurvivors = true;
      }
    }

    expect(firstTop, hasLength(8), reason: '8 条弹幕都应该真的渲染过');
    expect(
      sawRetirementWithSurvivors,
      isTrue,
      reason: '必须真的出现「有弹幕退场、同时还有弹幕在场」的帧，否则守卫是空转',
    );
    expect(
      firstTop.values.toSet().length,
      lessThan(8),
      reason: '必须真的发生行复用，否则测不到退场引发的重排',
    );
  });
}
