// 绘光对齐 folia 观感的几处结构：整组 bloom 的金字塔尺寸、光场着色器的运镜逆变换与镜头交接、
// 光的预乘颜色、单元级领头光位、背景歌词碎片（唱到才出现、按需栅格化）、图集字重。
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_runtime.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_bloom.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_echo.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_glyph_atlas.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_light_field.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_math.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_program.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_rig.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_scene.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_visualizer.dart';

LyricLine _line(int start, List<(String, int)> parts) {
  final List<LyricSyllable> syl = <LyricSyllable>[];
  int t = start;
  for (final (String text, int d) in parts) {
    syl.add(LyricSyllable(text: text, startMs: t, endMs: t + d));
    t += d;
  }
  return LyricLine(startMs: start, endMs: t, syllables: syl);
}

LumiereShot _shot(String id, List<int> lines) => LumiereShot(
  id: id,
  kind: 'zenith-crown',
  lineIndices: lines,
  start: 0,
  end: 1,
  lyricEnd: 1,
  isBridge: false,
);

void main() {
  group('bloom', () {
    test('dual filter 各级并成模糊带：相邻两级一条，σ≈2^k 物理像素，权重同级 spread、最深一级 1', () {
      final List<(double, double)> g = lumiereBloomBands(kLumiereGraphicsBloom);
      expect(g, hasLength(3));
      // 第 1、2 级：σ = (0.9·2 + 0.9·4) / 1.8 = 3，权重 1.8。
      expect(g[0].$1, closeTo(3, 1e-9));
      expect(g[0].$2, closeTo(1.8, 1e-9));
      // 第 5、6 级：最深一级权重 1。
      expect(g[2].$2, closeTo(1.9, 1e-9));
      expect(g[2].$1, closeTo((0.9 * 32 + 64) / 1.9, 1e-9));
      final List<(double, double)> t = lumiereBloomBands(kLumiereTextBloom);
      // 5 级：最后一条带只有第 5 级。
      expect(t, hasLength(3));
      expect(t[2], (32.0, 1.0));
    });

    test('预设与 folia LUMIERE_BLOOM 一致', () {
      expect(kLumiereGraphicsBloom.strength, 1.5);
      expect(kLumiereGraphicsBloom.threshold, 0.42);
      expect(kLumiereGraphicsBloom.levels, 6);
      expect(kLumiereTextBloom.strength, 1.15);
      expect(kLumiereTextBloom.threshold, 0.12);
      expect(kLumiereTextBloom.levels, 5);
    });
  });

  group('光场', () {
    test('光的逐点颜色是预乘后 alpha = 最大通道：画进透明离屏不会盖黑背景', () {
      const Rgb light = Rgb(1, 0.8, 0.5);
      final int argb = lumiereLightArgb(light, 0.5);
      final Color c = Color(argb);
      expect(c.a, closeTo(0.5, 0.01));
      expect(c.r, closeTo(1, 0.01));
      expect(c.g, closeTo(0.8, 0.01));
      // 没有光：完全透明。
      expect(Color(lumiereLightArgb(light, 0)).a, 0);
      expect(lumiereLightArgb(const Rgb(0, 0, 0), 1), 0);
    });

    test('运镜逆变换把屏幕像素换回场景坐标', () {
      const double w = 1600;
      const double h = 900;
      const double scale = 1.07;
      const double rotation = 0.013;
      const double tx = 12;
      const double ty = -9;
      const double dpr = 1.5;
      final Float64List inv = lumiereInverseCamera(
        width: w,
        height: h,
        scale: scale,
        rotation: rotation,
        tx: tx,
        ty: ty,
        pixelRatio: dpr,
      );
      // 正向：translate(w/2, h/2) · rotate · scale · translate(−w/2 + tx, −h/2 + ty)，再乘像素倍率。
      Offset forward(Offset p) {
        final double x = (p.dx - w / 2 + tx) * scale;
        final double y = (p.dy - h / 2 + ty) * scale;
        final double rx = x * math.cos(rotation) - y * math.sin(rotation);
        final double ry = x * math.sin(rotation) + y * math.cos(rotation);
        return Offset((rx + w / 2) * dpr, (ry + h / 2) * dpr);
      }

      for (final Offset p in <Offset>[
        Offset.zero,
        const Offset(800, 450),
        const Offset(1500, 120),
      ]) {
        final Offset f = forward(p);
        expect(inv[0] * f.dx + inv[1] * f.dy + inv[4], closeTo(p.dx, 1e-6));
        expect(inv[2] * f.dx + inv[3] * f.dy + inv[5], closeTo(p.dy, 1e-6));
      }
    });

    test('镜头交接：烟雾插值、眩光走自己的缓动，焦散前半段是旧的后半段是新的', () {
      const LightRig a = LightRig(
        beams: <BeamSpec>[],
        fog: FogSpec(density: 1),
        glare: GlareSpec(x: 0.2, intensity: 1),
        caustic: CausticSpec(inBeam: 0.8),
      );
      const LightRig b = LightRig(
        beams: <BeamSpec>[],
        fog: FogSpec(density: 0),
        glare: GlareSpec(x: 0.8, intensity: 0.5),
      );
      final LightRig early = blendLumiereRig(a, b, 0.25, 0.5);
      expect(early.fog.density, closeTo(0.75, 1e-9));
      expect(early.glare!.x, closeTo(0.5, 1e-9));
      expect(early.caustic!.inBeam, closeTo(0.8 * 0.5, 1e-9));
      final LightRig late = blendLumiereRig(a, b, 0.75, 1);
      expect(late.caustic, isNull);
      expect(late.glare!.x, closeTo(0.8, 1e-9));
    });
  });

  test('领头光位是第一个有歌词的镜头（folia resolveLumiereLeadShot）', () {
    final List<LumiereShot> shots = <LumiereShot>[
      _shot('intro', <int>[]),
      _shot('first', <int>[0, 1]),
      _shot('second', <int>[2]),
    ];
    expect(lumiereLeadShot(shots).id, 'first');
    expect(lumiereLeadShot(<LumiereShot>[_shot('only', <int>[])]).id, 'only');
  });

  group('背景歌词碎片', () {
    final LyricVisualizerRuntime runtime = LyricVisualizerRuntime(
      LyricTimeline(
        format: 'ttml',
        lines: <LyricLine>[
          _line(2000, <(String, int)>[
            ('hello ', 400),
            ('... ', 300),
            ('world', 400),
          ]),
          _line(20000, <(String, int)>[('光', 300), ('の', 300)]),
        ],
      ),
    );

    test('每个词在被唱到的时刻出生，标点不采集', () {
      final LumiereEcho echo = LumiereEcho(runtime.lines, 'seed', size: 0.34);
      final List<double> births = <double>[
        for (final LumiereEchoFragment f in echo.fragments) f.birth,
      ];
      expect(births.take(2), <double>[2, 2.7]);
      expect(births.skip(2).first, 20);
      expect(echo.lines, hasLength(2));
      // 同种子同结果（只由种子决定）。
      final LumiereEcho again = LumiereEcho(runtime.lines, 'seed', size: 0.34);
      expect(again.fragments.first.across, echo.fragments.first.across);
      echo.dispose();
      again.dispose();
    });

    testWidgets('空心字按需画：出现前 3 秒才画、碎片消失后释放', (WidgetTester tester) async {
      final LumiereEcho echo = LumiereEcho(runtime.lines, 'seed', size: 0.34);
      const LumiereGlyphStyle style = LumiereGlyphStyle();
      void at(double t) =>
          echo.prepare(t, fontPx: 120, pixelRatio: 1, style: style);
      at(-5);
      expect(echo.debugRasterizedLines, 0);
      at(0);
      expect(echo.debugRasterizedLines, 1);
      // 第一行最后一个碎片 2.7 秒出生、活 7 秒：10 秒时还在，12 秒时已释放。
      at(9);
      expect(echo.lines.first.raster, isNotNull);
      at(12);
      expect(echo.debugRasterizedLines, 0);
      at(18);
      expect(echo.lines.last.raster, isNotNull);
      echo.dispose();
      expect(echo.debugRasterizedLines, 0);
    });
  });

  test('图集字重只认主题，没有就 w500（folia resolveThemeFontWeight(theme, 500)）', () {
    const TextStyle base = TextStyle(
      fontFamily: 'Noto Sans',
      fontWeight: FontWeight.w400,
    );
    final LumiereGlyphStyle fallback = lumiereGlyphStyleOf(base, null);
    expect(fallback.fontWeight, FontWeight.w500);
    expect(fallback.fontFamily, 'Noto Sans');
    expect(
      lumiereGlyphStyleOf(base, FontWeight.w700).fontWeight,
      FontWeight.w700,
    );
  });
}
