import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_blur_mask.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_layout.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_scene.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_timeline.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_tuning.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/claddagh/claddagh_visualizer.dart';

import '../visualizer_test_helpers.dart';

CladdaghGlyph _g(double s, double e, double angle) => CladdaghGlyph(
  char: 'x',
  startMs: s,
  endMs: e,
  nominalAngle: angle,
  scaleFactor: 1,
);

CladdaghScene _scene({
  bool motion = true,
  Map<String, Object?> tuning = const <String, Object?>{},
  LyricTimeline? timeline,
  LyricVisualizerAudio? audio,
  LyricVisualizerIntensity intensity = LyricVisualizerIntensity.normal,
  LyricVisualizerTheme? theme,
}) => CladdaghScene(
  visualizerContextFor(
    claddaghVisualizerEntry,
    clock: FakeVisualizerClock(),
    motion: motion,
    tuning: tuning,
    timeline: timeline,
    audio: audio,
    intensity: intensity,
    theme: theme,
  ),
  const TextStyle(),
);

/// 两行，来源标成副歌（folia `isChorus`）。
LyricTimeline _chorusTimeline() => const LyricTimeline(
  format: 'ttml',
  timingQuality: LyricTimingQuality.word,
  lines: <LyricLine>[
    LyricLine(
      startMs: 1000,
      endMs: 3000,
      songPart: 'Chorus',
      syllables: <LyricSyllable>[
        LyricSyllable(text: '夜', startMs: 1000, endMs: 1500),
        LyricSyllable(text: '空', startMs: 1500, endMs: 2000),
        LyricSyllable(text: 'に', startMs: 2000, endMs: 2500),
        LyricSyllable(text: '光', startMs: 2500, endMs: 3000),
      ],
    ),
    LyricLine(
      startMs: 4000,
      endMs: 6000,
      songPart: 'Verse',
      syllables: <LyricSyllable>[
        LyricSyllable(text: 'ま', startMs: 4000, endMs: 5000),
        LyricSyllable(text: 'た', startMs: 5000, endMs: 6000),
      ],
    ),
  ],
);

double _maxRadius(CladdaghFrame f) =>
    f.glyphs.map((CladdaghDraw d) => d.offset.distance).reduce(math.max);

void main() {
  group('时间轴', () {
    test('零时长空白向邻字借时长，每个至少 60ms', () {
      final List<CladdaghTiming> adjusted = adjustCladdaghTimeline(
        <CladdaghTiming>[
          CladdaghTiming(char: 'a', startMs: 0, endMs: 400),
          CladdaghTiming(char: ' ', startMs: 400, endMs: 400),
          CladdaghTiming(char: 'b', startMs: 400, endMs: 800),
        ],
        0,
        800,
      );
      expect(adjusted[1].endMs - adjusted[1].startMs, closeTo(60, 1e-9));
      expect(adjusted[0].endMs, closeTo(370, 1e-9));
      expect(adjusted[2].startMs, closeTo(430, 1e-9));
    });

    test('小数下标在字起点间插值，末字后外推到 renderEnd 再转两字', () {
      final List<CladdaghGlyph> tl = <CladdaghGlyph>[
        _g(0, 100, -0.2),
        _g(100, 200, 0),
        _g(200, 300, 0.2),
      ];
      expect(claddaghFractionalIndex(tl, -5), 0);
      expect(claddaghFractionalIndex(tl, 50), closeTo(0.5, 1e-9));
      expect(claddaghFractionalIndex(tl, 1200, 1200), closeTo(4, 1e-9));
      expect(claddaghLineWordOffset(tl, 50), closeTo(-0.1, 1e-9));
      // 末字之后按相邻字角差外推
      expect(claddaghLineWordOffset(tl, 700, 1200), closeTo(0.4, 1e-9));
      expect(claddaghLinePlaybackProgress(tl, 100), closeTo(0.5, 1e-9));
      // 没给 renderEnd：最多外推 1.8 字
      expect(claddaghFractionalIndex(tl, 10000), closeTo(3.8, 1e-9));
    });

    test('视觉长度：CJK 1、其余 0.5', () {
      expect(claddaghVisualLength('夜空 ab'), 3.5);
    });
  });

  group('排布', () {
    test('前缀偏移：实测宽 + 跟踪 + 字距偏移，单调', () {
      final List<double> o = claddaghPrefixOffsets(
        <String>['a', 'b', 'c'],
        10,
        2,
        (int n) => n * 6.0,
      );
      final List<double> want = <double>[0, 6, 15.8, 25.6];
      for (int i = 0; i < want.length; i++) {
        expect(o[i], closeTo(want[i], 1e-9));
      }
      // 测量失败回落估宽（拉丁 0.62em）
      final List<double> f = claddaghPrefixOffsets(
        <String>['a'],
        10,
        0,
        (int n) => 0,
      );
      expect(f[1], closeTo(6.2, 1e-9));
    });

    test('名义角以整行中点为 0；超长行压缩到 4.25 弧度', () {
      final List<CladdaghArc> arcs = claddaghArcs(
        <double>[0, 10, 20],
        10,
        100,
        1,
      );
      expect(arcs[0].nominalAngle, closeTo(-0.05, 1e-9));
      expect(arcs[1].nominalAngle, closeTo(0.05, 1e-9));
      final List<CladdaghArc> long = claddaghArcs(
        <double>[0, 500, 1000],
        10,
        100,
        1,
      );
      expect(long.first.scaleFactor, closeTo(0.425, 1e-9));
      expect(
        long.last.nominalAngle - long.first.nominalAngle,
        lessThan(kCladdaghMaxArcSpan),
      );
    });

    test('切线角规整到可读范围', () {
      expect(claddaghReadableAngle(170), -10);
      expect(claddaghReadableAngle(-135), 45);
      expect(claddaghReadableAngle(30), 30);
    });

    test('正前方的字最大最清晰，背面的字缩小模糊', () {
      final CladdaghRing ring = CladdaghRing(
        rx: 500,
        ellipseTiltDeg: 45,
        lineOffset: 0,
      );
      const CladdaghLineState line = CladdaghLineState(
        lineIndex: 0,
        centerLineIndex: 0,
        lineDiffFromCenter: 0,
        wordOffset: 0,
        lengthFade: 1,
        lengthScale: 1,
        upcomingEntry: 0,
      );
      final CladdaghPose front = ring.pose(line: line, nominalAngle: 0);
      final CladdaghPose back = ring.pose(line: line, nominalAngle: math.pi);
      expect(front.depth, closeTo(1, 1e-9));
      expect(front.focus, closeTo(1, 1e-9));
      expect(front.blur, closeTo(0, 1e-9));
      expect(back.depth, closeTo(0, 1e-9));
      expect(back.scale, lessThan(front.scale));
      expect(back.blur, closeTo(8, 1e-9));
      expect(front.opacity, greaterThan(back.opacity));
      // 正前方位于短轴方向（旋转 -45° 后在右下）
      expect(front.x, greaterThan(0));
      expect(front.y, greaterThan(0));
    });

    test('当前行很长时，下一行转到前半环前淡出', () {
      final ({double fade, double scale}) m = claddaghLengthMitigation(
        isUpcoming: true,
        currentLen: 20,
        targetLen: 12,
        lineDiffFromCenter: 1,
      );
      expect(m.fade, closeTo(0, 1e-9));
      expect(m.scale, closeTo(0.75, 1e-9));
      expect(
        claddaghLengthMitigation(
          isUpcoming: false,
          currentLen: 20,
          targetLen: 12,
          lineDiffFromCenter: 1,
        ).fade,
        1,
      );
    });

    test('闪光：唱到瞬间转高亮，发光短暂冲高', () {
      expect(claddaghFlash(0).alpha, 0.55);
      final ({double mix, double alpha, double flashPop}) f = claddaghFlash(
        0.05,
      );
      expect(f.mix, closeTo(0.75, 1e-9));
      expect(f.flashPop, greaterThan(0.3));
      expect(claddaghFlash(1).mix, 1);
    });
  });

  group('环切换弹簧', () {
    test('相邻行之间平滑转半圈，跳行或减弱动态直接到位', () {
      final CladdaghRingSpring s = CladdaghRingSpring();
      expect(s.valueAt(0, 0, animate: true), 0);
      expect(s.valueAt(1, 1000, animate: true), closeTo(0, 1e-9));
      final double mid = s.valueAt(1, 1300, animate: true);
      expect(mid, inExclusiveRange(0, math.pi * 1.2));
      expect(s.valueAt(1, 6000, animate: true), math.pi);
      expect(s.valueAt(5, 6100, animate: true), 5 * math.pi);
      expect(s.valueAt(6, 6200, animate: false), 6 * math.pi);
    });
  });

  group('音频平滑', () {
    test('弹簧首帧落到目标，之后平滑追随；时间倒退直接到位', () {
      final CladdaghSpringFollower f = CladdaghSpringFollower(
        stiffness: 150,
        damping: 25,
      );
      expect(f.advance(0.2, 0), 0.2);
      final double v = f.advance(1, 50);
      expect(v, inExclusiveRange(0.2, 1));
      expect(f.advance(1, 450), closeTo(1, 0.05));
      expect(f.advance(0.3, 100), 0.3);
    });

    test('副歌光晕约 330ms 走满，减弱动态直接到位', () {
      final CladdaghGlowRamp r = CladdaghGlowRamp();
      expect(r.advance(false, 0, animate: true), 0);
      expect(r.advance(true, 100, animate: true), closeTo(0.3, 1e-9));
      expect(r.advance(true, 400, animate: true), 1);
      expect(r.advance(false, 410, animate: false), 0);
    });
  });

  group('场景', () {
    testWidgets('当前行正在唱的字排在正前方并发光', (WidgetTester tester) async {
      final CladdaghScene scene = _scene();
      final CladdaghFrame f = scene.compute(1100, const Size(1280, 720));
      expect(f.centerLineIndex, 0);
      expect(f.axis, isNotNull);
      expect(f.glyphs, isNotEmpty);
      final CladdaghDraw brightest = f.glyphs.reduce(
        (CladdaghDraw a, CladdaghDraw b) => a.scale >= b.scale ? a : b,
      );
      expect(brightest.text, '夜');
      expect(brightest.glowRadius, greaterThan(0));
      expect(f.glyphs.any((CladdaghDraw d) => d.translation), isFalse);
    });

    testWidgets('开译文后沿环排出译文；关中轴线', (WidgetTester tester) async {
      final CladdaghScene scene = _scene(
        tuning: const <String, Object?>{
          'showTranslation': true,
          'showAxisLine': false,
        },
      );
      final CladdaghFrame f = scene.compute(1500, const Size(1280, 720));
      expect(f.axis, isNull);
      expect(f.glyphs.any((CladdaghDraw d) => d.translation), isTrue);
    });

    testWidgets('减弱动态：换行时环直接到位，不跟唱词转动', (WidgetTester tester) async {
      final CladdaghScene scene = _scene(motion: false);
      scene.compute(1100, const Size(1280, 720));
      final CladdaghFrame f = scene.compute(3500, const Size(1280, 720));
      expect(f.centerLineIndex, 1);
      expect(f.lineOffset, math.pi);
      expect(f.axis!.scaleX, 1);
    });

    testWidgets('真音频：拍上低频让中轴线伸长、环鼓起；强度越高鼓得越大', (WidgetTester tester) async {
      final SyntheticVisualizerAudio audio = SyntheticVisualizerAudio();
      // 1000ms 正好落在拍上（合成音频 low = 1）。
      final CladdaghFrame onBeat = _scene(
        audio: audio,
      ).compute(1000, const Size(1280, 720));
      expect(onBeat.axis!.scaleX, closeTo(2.5, 1e-6));
      // 拍间（1400ms：离上一拍 400ms）低频已回落。
      final CladdaghFrame offBeat = _scene(
        audio: audio,
      ).compute(1400, const Size(1280, 720));
      expect(offBeat.axis!.scaleX, lessThan(1.1));
      final double calm = _maxRadius(
        _scene(
          audio: audio,
          intensity: LyricVisualizerIntensity.calm,
        ).compute(1000, const Size(1280, 720)),
      );
      final double chaotic = _maxRadius(
        _scene(
          audio: audio,
          intensity: LyricVisualizerIntensity.chaotic,
        ).compute(1000, const Size(1280, 720)),
      );
      expect(chaotic, greaterThan(calm * 1.3));
    });

    testWidgets('没有音频分析：回落歌词起字包络，照样脉动', (WidgetTester tester) async {
      final CladdaghFrame f = _scene().compute(1000, const Size(1280, 720));
      expect(f.axis!.scaleX, greaterThan(1.5));
    });

    testWidgets('副歌：三层发光、奇偶字错位、中轴线光晕；主歌没有', (WidgetTester tester) async {
      final CladdaghScene scene = _scene(timeline: _chorusTimeline());
      final CladdaghFrame f = scene.compute(1100, const Size(1280, 720));
      expect(f.axis!.glowSize, greaterThan(0));
      expect(f.glyphs.any((CladdaghDraw d) => d.chorus), isTrue);
      final CladdaghScene plain = _scene(timeline: _chorusTimeline());
      final CladdaghFrame v = plain.compute(4100, const Size(1280, 720));
      expect(v.axis!.glowSize, 0);
      expect(v.glyphs.any((CladdaghDraw d) => d.chorus), isFalse);
    });

    testWidgets('主题按词着色：命中的字唱过后用主题色', (WidgetTester tester) async {
      const Color red = Color(0xFFFF0000);
      final CladdaghFrame f = _scene(
        theme: const LyricVisualizerTheme(
          wordColors: <String, Color>{'夜': red},
        ),
      ).compute(1500, const Size(1280, 720));
      final CladdaghDraw night = f.glyphs.firstWhere(
        (CladdaghDraw d) => d.text == '夜',
      );
      expect(night.color.withValues(alpha: 1), red);
      final CladdaghDraw sky = f.glyphs.firstWhere(
        (CladdaghDraw d) => d.text == '空',
      );
      expect(sky.color.withValues(alpha: 1), isNot(red));
    });

    testWidgets('第一句之前：下一句从背面淡入', (WidgetTester tester) async {
      final CladdaghScene scene = _scene();
      final CladdaghFrame f = scene.compute(800, const Size(390, 844));
      expect(f.centerLineIndex, -1);
      for (final CladdaghDraw d in f.glyphs) {
        expect(d.color.a, lessThan(0.6));
      }
    });
  });

  test('参数声明与 folia 默认一致', () {
    final CladdaghTuning t = CladdaghTuning.from(
      LyricVisualizerTuning.defaults(claddaghTuningSpecs),
    );
    expect(t.focusScaleRatio, 0.65);
    expect(t.ellipseTiltDeg, 45);
    expect(t.showAxisLine, isTrue);
    expect(t.showTranslation, isFalse);
    expect(t.focusSpacingScale, 1);
  });

  test('背景：用用户选的共享背景', () {
    expect(
      claddaghVisualizerEntry.backgroundFor(
        LyricVisualizerTuning.defaults(claddaghTuningSpecs),
      ),
      LyricVisualizerBackgroundRequest.selected,
    );
  });

  group('冒烟', () {
    testWidgets('默认参数', (WidgetTester tester) async {
      await pumpVisualizerAcross(tester, claddaghVisualizerEntry);
    });

    testWidgets('非默认参数：放大、偏移、倾斜、译文、字距', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        claddaghVisualizerEntry,
        tuning: const <String, Object?>{
          'focusScaleRatio': 1.5,
          'radiusScale': 0.5,
          'positionX': -40.0,
          'positionY': 40.0,
          'ellipseTiltDeg': 0.0,
          'showAxisLine': false,
          'letterSpacingOffset': 20.0,
          'showTranslation': true,
          'translationScale': 2.0,
          'translationLetterSpacingOffset': -5.0,
        },
      );
    });

    testWidgets('行级歌词', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        claddaghVisualizerEntry,
        timeline: sampleLineTimeline(),
        tuning: const <String, Object?>{'showTranslation': true},
      );
    });

    testWidgets('减弱动态 + 暂停', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        claddaghVisualizerEntry,
        motion: false,
        playing: false,
      );
    });

    testWidgets('真音频 + 副歌 + 主题', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        claddaghVisualizerEntry,
        timeline: _chorusTimeline(),
        audio: SyntheticVisualizerAudio(),
        intensity: LyricVisualizerIntensity.chaotic,
        theme: const LyricVisualizerTheme(
          wordColors: <String, Color>{'空': Color(0xFF00FF00)},
          fontWeight: FontWeight.w400,
        ),
      );
    });

    testWidgets('窄屏竖屏', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        claddaghVisualizerEntry,
        size: const Size(390, 844),
        tuning: const <String, Object?>{'showTranslation': true},
      );
    });
  });

  group('副歌轴光晕遮罩（降光栅开销，观感不变）', () {
    // 逐像素等价只在 Impeller 上判（`ImageFilter.isShaderFilterSupported` 只在 Impeller 上为真）：
    // 遮罩法与原画法的差异来自 Impeller 高斯的降采样网格，flutter test 的 Skia 软件光栅模糊实现
    // 不同、比较没有意义，那里只要求两条路径都画得出来、不崩、缓存命中。真机判法：在
    // integration_test 里调本文件的 main()，用 tool/run_windows_itest.ps1 跑。
    final bool impeller = ui.ImageFilter.isShaderFilterSupported;

    testWidgets('轴光晕走遮罩：与原画法（渐变 × 模糊矩形直接画）逐像素一致（转角、两轴缩放下）', (
      WidgetTester tester,
    ) async {
      final CladdaghBlurMaskCache masks = CladdaghBlurMaskCache();
      addTearDown(masks.dispose);
      for (final CladdaghAxis axis in <CladdaghAxis>[
        const CladdaghAxis(
          color: Color(0xFFFFE6C0),
          scaleX: 1,
          scaleY: 1,
          angleDeg: 0,
          length: 300,
          glowSize: 18,
          glowColor: Color(0xB3FFB060),
        ),
        const CladdaghAxis(
          color: Color(0xFFFFE6C0),
          scaleX: 1.25,
          scaleY: 0.8,
          angleDeg: 14,
          length: 260,
          glowSize: 26,
          glowColor: Color(0x99FFD8A0),
        ),
        const CladdaghAxis(
          color: Color(0xCCFFFFFF),
          scaleX: 0.6,
          scaleY: 1.4,
          angleDeg: -33,
          length: 340,
          glowSize: 9,
          glowColor: Color(0xFF80C0FF),
        ),
      ]) {
        final Uint8List reference = await _pixelsOf(
          tester,
          480,
          300,
          (Canvas canvas) =>
              claddaghPaintAxis(canvas, const Offset(240, 150), axis),
        );
        final Uint8List cached = await _pixelsOf(
          tester,
          480,
          300,
          (Canvas canvas) => claddaghPaintAxis(
            canvas,
            const Offset(240, 150),
            axis,
            masks: masks,
          ),
        );
        final ({int max, double mean, int lit}) d = _diffOf(reference, cached);
        expect(d.lit, greaterThan(500));
        if (impeller) {
          expect(d.max, lessThanOrEqualTo(6), reason: '${axis.angleDeg} $d');
          expect(d.mean, lessThan(0.2), reason: '${axis.angleDeg} $d');
        }
      }
      expect(masks.length, 3);
    });
  });
}

/// 把 [paint] 画进 [w]×[h] 的图（深底），读回 RGBA。
Future<Uint8List> _pixelsOf(
  WidgetTester tester,
  int w,
  int h,
  void Function(Canvas canvas) paint,
) async {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final Canvas c = Canvas(rec);
  c.drawColor(const Color(0xFF101418), BlendMode.src);
  paint(c);
  final ui.Picture picture = rec.endRecording();
  final ui.Image image = picture.toImageSync(w, h);
  final ByteData? data = await tester.runAsync<ByteData?>(
    () => image.toByteData(),
  );
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

/// 两张图逐通道之差：最大值、平均值、有内容（与底色不同）的像素数。
({int max, double mean, int lit}) _diffOf(Uint8List a, Uint8List b) {
  int max = 0;
  int sum = 0;
  int lit = 0;
  for (int i = 0; i < a.length; i++) {
    final int d = (a[i] - b[i]).abs();
    if (d > max) max = d;
    sum += d;
  }
  for (int i = 0; i < a.length; i += 4) {
    if ((a[i] - 0x10).abs() +
            (a[i + 1] - 0x14).abs() +
            (a[i + 2] - 0x18).abs() >
        24) {
      lit++;
    }
  }
  return (max: max, mean: sum / a.length, lit: lit);
}
