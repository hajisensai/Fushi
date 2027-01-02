import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_runtime.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_beat_fx.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_graphics.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_mg.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_motion.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_painter.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_program.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_scene.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_typography.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/sonnet/sonnet_visualizer.dart';

import '../visualizer_test_helpers.dart';

SonnetSourceLine _line(String text, double start, double end) {
  final List<String> chars = text.split('');
  final double step = (end - start) / chars.length;
  return SonnetSourceLine(
    text: text,
    start: start,
    end: end,
    graphemes: <SonnetGrapheme>[
      for (int i = 0; i < chars.length; i++)
        SonnetGrapheme(chars[i], start + i * step, start + (i + 1) * step),
    ],
  );
}

List<SonnetSourceLine> _song() => <SonnetSourceLine>[
  for (int i = 0; i < 14; i++)
    _line(
      i.isEven ? '夜明けの空を見上げていた' : 'Sing a song for the morning light',
      i * 3.0 + (i >= 7 ? 6 : 0),
      i * 3.0 + 2.6 + (i >= 7 ? 6 : 0),
    ),
];

const SonnetColors _colors = SonnetColors(
  primary: Color(0xFFF5F5F5),
  secondary: Color(0xFF90CAF9),
  accent: Color(0xFFFFB74D),
  background: Color(0xFF101014),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('种子与随机', () {
    test('FNV 哈希稳定、随机流可复现且落在 [0,1)', () {
      expect(hashSonnetSeed('sonnet'), hashSonnetSeed('sonnet'));
      expect(hashSonnetSeed('a'), isNot(hashSonnetSeed('b')));
      final SonnetRng a = SonnetRng(42);
      final SonnetRng b = SonnetRng(42);
      for (int i = 0; i < 50; i++) {
        final double v = a.next();
        expect(v, b.next());
        expect(v, inInclusiveRange(0, 0.9999999));
      }
      expect(sonnetHash01(7, 3, 11), inInclusiveRange(0, 1));
    });
  });

  group('分词与编排', () {
    test('分段覆盖整行、不丢字', () {
      final SonnetSourceLine line = _line('夜明けの空を見上げていた。Hello world', 0, 4);
      final List<SonnetSegment> segs = buildSonnetSegments(line);
      expect(segs, isNotEmpty);
      expect(
        segs.map((SonnetSegment s) => s.text).join().replaceAll(' ', ''),
        line.text.replaceAll(' ', ''),
      );
      for (final SonnetSegment s in segs) {
        expect(s.end, greaterThanOrEqualTo(s.start));
      }
    });

    test('段落 / 镜头：时间有序、镜头至多 4 行、同种子结果一致', () {
      final SonnetProgram p = compileSonnetProgram(_song(), 'seed-a');
      final SonnetProgram q = compileSonnetProgram(_song(), 'seed-a');
      expect(p.paragraphs.length, greaterThanOrEqualTo(2), reason: '6 秒的停顿要切段');
      double last = -1;
      for (final SonnetParagraph para in p.paragraphs) {
        expect(para.shots, isNotEmpty);
        expect(para.lines.length, lessThanOrEqualTo(6));
        for (final SonnetShot s in para.shots) {
          expect(s.lineIndices.length, inInclusiveRange(1, 4));
          expect(s.start, greaterThanOrEqualTo(last));
          expect(s.end, greaterThan(s.start));
          last = s.start;
        }
      }
      expect(
        q.paragraphs
            .expand((SonnetParagraph x) => x.shots)
            .map((SonnetShot s) => s.kind)
            .toList(),
        p.paragraphs
            .expand((SonnetParagraph x) => x.shots)
            .map((SonnetShot s) => s.kind)
            .toList(),
      );
      expect(p.paragraphIndexAt(-5), 0);
      expect(p.paragraphIndexAt(1e6), p.paragraphs.length - 1);
    });

    test('没有歌词时生成「♪」虚拟行', () {
      final List<SonnetSourceLine> lines = sonnetSourceLinesOf(
        LyricVisualizerRuntime(
          const LyricTimeline(format: 'lrc', lines: <LyricLine>[]),
        ),
      );
      expect(lines, hasLength(60));
      expect(lines.every((SonnetSourceLine l) => l.text == '♪'), isTrue);
      expect(compileSonnetProgram(lines, 'x').paragraphs, isNotEmpty);
    });
  });

  group('运动', () {
    test('缓动端点与焦点权重归一', () {
      expect(easeSonnetExpoOut(0), closeTo(0, 1e-9));
      expect(easeSonnetExpoOut(1), 1);
      expect(easeSonnetInOut(0.5), closeTo(0.5, 0.02));
      final List<double> w = resolveSonnetFocusWeights(<(double, double)>[
        (0, 1),
        (2, 3),
        (5, 6),
      ], 2.5);
      expect(
        w.fold<double>(0, (double a, double b) => a + b),
        closeTo(1, 1e-9),
      );
      expect(w[1], greaterThan(w[0]));
    });

    test('关掉转场时一直是静止帧；片尾在末句后升起', () {
      final SonnetProgram p = compileSonnetProgram(_song(), 'seed-b');
      for (int i = 0; i < p.paragraphs.length; i++) {
        final SonnetParagraph para = p.paragraphs[i];
        for (double t = para.start; t < para.end; t += 0.1) {
          final int shot = findSonnetActiveShotIndex(para.shots, t);
          expect(
            resolveSonnetSceneTransition(p, i, shot, t, false).isIdle,
            isTrue,
          );
        }
      }
      expect(resolveSonnetCreditsFrame(10, 20).active, isFalse);
      final SonnetCreditsFrame end = resolveSonnetCreditsFrame(24, 20);
      expect(end.active, isTrue);
      expect(end.posterAlpha, closeTo(1, 1e-6));
      expect(end.lyricAlpha, closeTo(0, 1e-6));
    });
  });

  group('场景构建', () {
    test('每段的镜头齐全，逐字入场时间不早于镜头、不倒序', () {
      final SonnetProgram p = compileSonnetProgram(_song(), 'seed-c');
      for (final Size size in <Size>[
        const Size(1280, 720),
        const Size(390, 844),
      ]) {
        final SonnetSceneInputs inputs = SonnetSceneInputs(
          program: p,
          size: size,
          settings: const SonnetSettings(),
          colors: _colors,
          measurer: SonnetTextMeasurer(),
          fontScale: 1,
          motion: true,
          title: 'T',
          artist: 'A',
          album: 'B',
        );
        for (int i = 0; i < p.paragraphs.length; i++) {
          final SonnetSceneView scene = buildSonnetScene(inputs, i);
          expect(scene.shots, hasLength(p.paragraphs[i].shots.length));
          int glyphs = 0;
          for (final SonnetShotView shot in scene.shots) {
            for (final SonnetSegmentView seg in shot.segments) {
              for (final SonnetGlyphView g in seg.glyphs) {
                expect(g.settle, greaterThanOrEqualTo(g.start));
                expect(g.baseX.isFinite && g.baseY.isFinite, isTrue);
                if (g.isTextGlyph) glyphs++;
              }
            }
          }
          expect(glyphs, greaterThan(0));
          scene.dispose();
        }
      }
    });

    test('只显示文字时不建 MG 背景线与元信息', () {
      final SonnetProgram p = compileSonnetProgram(_song(), 'seed-d');
      final SonnetSceneView scene = buildSonnetScene(
        SonnetSceneInputs(
          program: p,
          size: const Size(1280, 720),
          settings: const SonnetSettings(showOnlyText: true),
          colors: _colors,
          measurer: SonnetTextMeasurer(),
          fontScale: 1,
          motion: true,
          title: 'T',
        ),
        0,
      );
      expect(scene.bgLines, isEmpty);
      expect(scene.metaTitle, isNull);
      for (final SonnetShotView s in scene.shots) {
        expect(
          s.segments.where(
            (SonnetSegmentView x) => x.role == SonnetSegmentRole.decoration,
          ),
          isEmpty,
        );
      }
      scene.dispose();
    });
  });

  group('主题名 / 描述 / 图标', () {
    SonnetSceneView build({
      String? themeName,
      String? themeDescription,
      List<IconData> icons = const <IconData>[],
    }) => buildSonnetScene(
      SonnetSceneInputs(
        program: compileSonnetProgram(_song(), 'seed-t'),
        size: const Size(1280, 720),
        settings: const SonnetSettings(),
        colors: _colors,
        measurer: SonnetTextMeasurer(),
        fontScale: 1,
        motion: true,
        title: 'Song',
        artist: 'A',
        album: 'B',
        themeName: themeName,
        themeDescription: themeDescription,
        icons: icons,
      ),
      0,
    );

    test('角落元信息：有主题名 / 描述用主题的，没有回落曲名 / 艺人专辑', () {
      final SonnetSceneView themed = build(
        themeName: 'Night sea',
        themeDescription: '深夜的海',
      );
      expect((themed.metaTitle!.text! as TextSpan).text, '[ THEME ] NIGHT SEA');
      expect((themed.metaDescription!.text! as TextSpan).text, '深夜的海');
      themed.dispose();
      final SonnetSceneView plain = build();
      expect((plain.metaTitle!.text! as TextSpan).text, '[ TRACK ] SONG');
      expect((plain.metaDescription!.text! as TextSpan).text, 'A — B');
      plain.dispose();
    });

    test('背景粒子：没有主题图标时全是几何粒子；有图标时约四分之一换成图标', () {
      final SonnetSceneView none = build();
      for (final SonnetShotView shot in none.shots) {
        expect(shot.particles.where((SonnetParticle p) => p.icon), isEmpty);
      }
      none.dispose();
      const List<IconData> icons = <IconData>[
        IconData(0xe51c, fontFamily: 'FushiSymbols'),
        IconData(0xe838, fontFamily: 'FushiSymbols'),
      ];
      final SonnetSceneView themed = build(icons: icons);
      for (final SonnetShotView shot in themed.shots) {
        final List<SonnetParticle> ic = shot.particles
            .where((SonnetParticle p) => p.icon)
            .toList();
        expect(ic.length, greaterThanOrEqualTo(shot.particles.length ~/ 4));
        for (final SonnetParticle p in ic) {
          expect(icons, contains(p.glyph));
        }
      }
      themed.dispose();
    });
  });

  group('可生长矢量', () {
    test('空路径描边不录命令；任意进度都能画', () {
      final SonnetAnimatedGraphics g = SonnetAnimatedGraphics(3);
      g.stroke(const Color(0xFFFFFFFF));
      expect(g.isEmpty, isTrue);
      g.moveTo(0, 0).lineTo(100, 0).stroke(const Color(0xFFFFFFFF), width: 2);
      g.rect(0, 0, 50, 20).fill(const Color(0xFFFF0000), alpha: 0.5);
      g.circle(10, 10, 30).stroke(const Color(0xFF00FF00));
      expect(g.isEmpty, isFalse);
      for (final double p in <double>[0, 0.25, 0.5, 0.99, 1, 1]) {
        final ui.PictureRecorder rec = ui.PictureRecorder();
        g.paint(Canvas(rec), p);
        rec.endRecording().dispose();
      }
      g.dispose();
    });
  });

  group('光晕按 folia 烤一次成图（性能优化）', () {
    Future<Uint8List> render(
      WidgetTester tester,
      int w,
      int h,
      void Function(Canvas c) draw,
    ) async {
      final ui.PictureRecorder rec = ui.PictureRecorder();
      final Canvas c = Canvas(rec);
      c.drawRect(
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Paint()..color = const Color(0xFF101014),
      );
      draw(c);
      final ui.Picture pic = rec.endRecording();
      final Uint8List bytes = (await tester.runAsync(() async {
        final ui.Image img = await pic.toImage(w, h);
        final ByteData? data = await img.toByteData();
        img.dispose();
        return data!.buffer.asUint8List();
      }))!;
      pic.dispose();
      return bytes;
    }

    // 要在真引擎（Impeller）上判等价：`integration_test/` 里包一层调这个文件的 main()。
    // 镜头缩放为 1、无旋转、落在整设备像素上时，「贴光晕图 + 无投影字身」必须与「字身段落自带
    // 同一段投影」逐像素相同（烤图走的是同一条文字投影路径）。flutter_tester（Skia）的段落投影
    // 实现与 Impeller 不同，那里只跑通、只断言平均差；逐像素相同只在 Impeller 上断言。
    testWidgets('缩放 1、无旋转：贴图 + 字身 与 TextPainter 自带投影逐像素相同', (
      WidgetTester tester,
    ) async {
      final bool impeller = ui.ImageFilter.isShaderFilterSupported;
      const Color glowColor = Color(0xFFFFB74D);
      // (字号, 分辨率, 画布宽, 画布高)：小字、Retina、1.5 倍屏、超过 250 物理像素走路径的大字。
      const List<(double, double, int, int)> poses =
          <(double, double, int, int)>[
            (56, 1, 320, 240),
            (56, 2, 640, 480),
            (72, 1.5, 480, 360),
            (160, 2, 900, 800),
            (300, 1.6, 1100, 1000),
          ];
      for (final (double fontSize, double res, int w, int h) in poses) {
        final TextStyle style = TextStyle(
          fontSize: fontSize,
          color: const Color(0xFFF5F5F5),
        );
        final Shadow shadow = Shadow(
          color: glowColor.withValues(alpha: 0.8),
          blurRadius: math.max(12, fontSize * 0.18),
        );
        final TextPainter core = TextPainter(
          text: TextSpan(text: '夜', style: style),
          textDirection: TextDirection.ltr,
        )..layout();
        final TextPainter shadowed = TextPainter(
          text: TextSpan(
            text: '夜',
            style: style.copyWith(shadows: <Shadow>[shadow]),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final SonnetGlowSprite glow = SonnetGlowSprite(
          text: '夜',
          style: style,
          shadow: shadow,
        );
        // 左上角落在整设备像素上。
        final Offset at = Offset(
          ((w / res - core.width) / 2 * res).roundToDouble() / res,
          ((h / res - core.height) / 2 * res).roundToDouble() / res,
        );
        final Uint8List ref = await render(tester, w, h, (Canvas c) {
          c.scale(res);
          shadowed.paint(c, at);
        });
        final Uint8List got = await render(tester, w, h, (Canvas c) {
          c.scale(res);
          glow.paint(c, at, res);
          core.paint(c, at);
        });
        int maxDiff = 0;
        int sum = 0;
        int differing = 0;
        for (int i = 0; i < ref.length; i++) {
          final int d = (ref[i] - got[i]).abs();
          sum += d;
          if (d > 0) differing++;
          if (d > maxDiff) maxDiff = d;
        }
        final double mean = sum / ref.length;
        // ignore: avoid_print
        print(
          'SONNET_GLOW_EQ impeller=$impeller font=$fontSize res=$res '
          'max=$maxDiff mean=${mean.toStringAsFixed(4)} differing=$differing',
        );
        expect(mean, lessThan(0.15), reason: 'font=$fontSize res=$res');
        if (impeller) {
          // 整数分辨率逐位相同；1.5 / 1.6 这类分数倍时，贴图那一步的纹理坐标在浮点里差一点，
          // 个别像素按 1/255 舍入到另一边（实测 res=1.5 时 312 个通道差 1，其余全同）。
          expect(
            maxDiff,
            lessThanOrEqualTo(res == res.roundToDouble() ? 0 : 1),
            reason: 'font=$fontSize res=$res',
          );
          expect(differing * 1000, lessThan(ref.length), reason: 'res=$res');
        }
        glow.dispose();
        core.dispose();
        shadowed.dispose();
      }
    });

    testWidgets('镜头连续缩放 / 旋转：同一张图一直复用，不重烤', (WidgetTester tester) async {
      final SonnetGlowSprite glow = SonnetGlowSprite(
        text: '夜',
        style: const TextStyle(fontSize: 56),
        shadow: const Shadow(color: Color(0xCCFFB74D), blurRadius: 14),
      );
      final int raster0 = SonnetGlowSprite.debugRasterizeCount;
      final int paint0 = SonnetGlowSprite.debugPaintCount;
      ui.Image? first;
      for (int i = 0; i < 600; i++) {
        final ui.PictureRecorder rec = ui.PictureRecorder();
        final Canvas c = Canvas(rec)
          ..translate(i * 0.37, i * 0.21)
          ..rotate(math.sin(i * 0.05) * 0.6)
          ..scale(0.4 + i * 0.006);
        glow.paint(c, const Offset(-20, -28), 2);
        rec.endRecording().dispose();
        first ??= glow.debugImage;
        expect(identical(glow.debugImage, first), isTrue);
      }
      expect(SonnetGlowSprite.debugRasterizeCount - raster0, 1);
      expect(SonnetGlowSprite.debugPaintCount - paint0, 600);
      expect(glow.resolution, 2);
      glow.dispose();
    });

    testWidgets('分辨率或文字 / 样式变了才重烤', (WidgetTester tester) async {
      void paintOnce(SonnetGlowSprite g, double res) {
        final ui.PictureRecorder rec = ui.PictureRecorder();
        g.paint(Canvas(rec), Offset.zero, res);
        rec.endRecording().dispose();
      }

      final SonnetGlowSprite glow = SonnetGlowSprite(
        text: '夜',
        style: const TextStyle(fontSize: 56),
        shadow: const Shadow(color: Color(0xCCFFB74D), blurRadius: 14),
      );
      final int raster0 = SonnetGlowSprite.debugRasterizeCount;
      paintOnce(glow, 2);
      paintOnce(glow, 2);
      expect(SonnetGlowSprite.debugRasterizeCount - raster0, 1);
      // 换屏 / 开关后期着色器：分辨率变了，重烤一次。
      paintOnce(glow, 1.5);
      paintOnce(glow, 1.5);
      expect(SonnetGlowSprite.debugRasterizeCount - raster0, 2);
      expect(glow.resolution, 1.5);
      glow.dispose();

      // 场景里按「字 + 样式」共用；换配色（样式变）后场景重建、光晕重烤。
      final SonnetDirector director = SonnetDirector(
        runtime: LyricVisualizerRuntime(
          LyricTimeline(
            format: 'ttml',
            timingQuality: LyricTimingQuality.word,
            lines: const <LyricLine>[],
          ),
        ),
        program: compileSonnetProgram(_song(), 'glow'),
      );
      List<SonnetGlowSprite> glowsOf(SonnetSceneView scene) =>
          <SonnetGlowSprite>[
            for (final SonnetShotView shot in scene.shots)
              for (final SonnetSegmentView seg in shot.segments)
                for (final SonnetGlyphView g in seg.glyphs) ?g.glow,
          ];
      void configure(SonnetColors colors) => director.configure(
        size: const Size(1280, 720),
        settings: const SonnetSettings(),
        colors: colors,
        fontScale: 1,
        motion: true,
      );
      configure(_colors);
      final SonnetSceneView a = director.sceneAt(0);
      final List<SonnetGlowSprite> before = glowsOf(a);
      expect(before, isNotEmpty);
      // 同一场景里光晕按「字 + 样式」去重（歌词里同字重复出现）。
      expect(a.glows.length, lessThan(before.length));
      final SonnetGlowSprite lit = before.first;
      final int r1 = SonnetGlowSprite.debugRasterizeCount;
      paintOnce(lit, 2);
      expect(SonnetGlowSprite.debugRasterizeCount - r1, 1);
      // 同一组输入再取：同一个场景、同一张图，不重烤。
      configure(_colors);
      expect(identical(director.sceneAt(0), a), isTrue);
      paintOnce(lit, 2);
      expect(SonnetGlowSprite.debugRasterizeCount - r1, 1);
      // 换配色：旧场景释放，新场景是新光晕（还没烤），画到时重烤。
      configure(
        const SonnetColors(
          primary: Color(0xFFF5F5F5),
          secondary: Color(0xFF90CAF9),
          accent: Color(0xFF80DEEA),
          background: Color(0xFF101014),
        ),
      );
      expect(lit.debugImage, isNull);
      final SonnetSceneView b = director.sceneAt(0);
      expect(identical(b, a), isFalse);
      final SonnetGlowSprite relit = glowsOf(b).first;
      expect(identical(relit, lit), isFalse);
      expect(relit.debugImage, isNull);
      paintOnce(relit, 2);
      expect(SonnetGlowSprite.debugRasterizeCount - r1, 2);
      director.dispose();
    });

    testWidgets('连续播放：光晕每个字只烤一次，之后每帧贴图', (WidgetTester tester) async {
      const Size size = Size(1600, 900);
      await tester.binding.setSurfaceSize(size);
      // 每帧真栅格化一遍，默认的 3 倍视图是 4800×2700，1200 帧里八成时间花在铺像素上。数的是
      // 烤几次、贴几次：取决于树里 MediaQuery 的像素比（下面的 2），与画面铺多大无关。
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      const String pool = '夜空光風雨雪花月星海山川森街道心夢愛恋涙声歌時間永遠世界明日昨日今僕君私彼女';
      final List<String> chars = pool.split('');
      final List<LyricLine> lines = <LyricLine>[];
      int t = 1000;
      for (int i = 0; i < 16; i++) {
        final List<LyricSyllable> syl = <LyricSyllable>[];
        for (int k = 0; k < 10; k++) {
          syl.add(
            LyricSyllable(
              text: chars[(i * 7 + k * 3) % chars.length],
              startMs: t,
              endMs: t + 250,
            ),
          );
          t += 250;
        }
        lines.add(
          LyricLine(startMs: syl.first.startMs, endMs: t, syllables: syl),
        );
        t += 400;
      }
      final FakeVisualizerClock clock = FakeVisualizerClock(1000);
      final LyricVisualizerContext c = visualizerContextFor(
        sonnetVisualizerEntry,
        clock: clock,
        timeline: LyricTimeline(
          format: 'ttml',
          timingQuality: LyricTimingQuality.word,
          lines: lines,
        ),
        audio: SyntheticVisualizerAudio(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: size, devicePixelRatio: 2),
            child: SizedBox.expand(child: sonnetVisualizerEntry.builder(c)),
          ),
        ),
      );
      final int raster0 = SonnetGlowSprite.debugRasterizeCount;
      final int paint0 = SonnetGlowSprite.debugPaintCount;
      for (int i = 0; i < 1200; i++) {
        clock.positionMs += 16;
        await tester.pump(const Duration(milliseconds: 16));
      }
      final int rasters = SonnetGlowSprite.debugRasterizeCount - raster0;
      final int paints = SonnetGlowSprite.debugPaintCount - paint0;
      // ignore: avoid_print
      print('SONNET_GLOW_PLAY rasters=$rasters paints=$paints');
      // 原先每次画光晕都是一次逐帧离屏模糊；现在只有字第一次画到时烤一次。
      expect(paints, greaterThan(1000));
      expect(rasters, lessThan(paints * 0.05));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    test('有光晕的字：字身不再带投影，光晕另存；装饰字与减弱动态不发光', () {
      SonnetSceneView build({required bool motion}) => buildSonnetScene(
        SonnetSceneInputs(
          program: compileSonnetProgram(_song(), 'glow'),
          size: const Size(1280, 720),
          settings: const SonnetSettings(),
          colors: _colors,
          measurer: SonnetTextMeasurer(),
          fontScale: 1,
          motion: motion,
        ),
        0,
      );
      final SonnetSceneView scene = build(motion: true);
      int glowing = 0;
      for (final SonnetShotView shot in scene.shots) {
        for (final SonnetSegmentView seg in shot.segments) {
          for (final SonnetGlyphView g in seg.glyphs) {
            final TextPainter? core = g.core;
            if (core == null) continue;
            expect((core.text! as TextSpan).style!.shadows, isNull);
            if (seg.role == SonnetSegmentRole.decoration) {
              expect(g.glow, isNull);
            } else if (g.glow != null) {
              glowing++;
            }
          }
        }
      }
      expect(glowing, greaterThan(0));
      expect(scene.glows, isNotEmpty);
      scene.dispose();

      final SonnetSceneView still = build(motion: false);
      for (final SonnetShotView shot in still.shots) {
        for (final SonnetSegmentView seg in shot.segments) {
          for (final SonnetGlyphView g in seg.glyphs) {
            expect(g.glow, isNull);
          }
        }
      }
      expect(still.glows, isEmpty);
      still.dispose();
    });
  });

  group('镜头按需建（性能优化，观感不变）', () {
    SonnetSceneInputs inputs() => SonnetSceneInputs(
      program: compileSonnetProgram(_song(), 'lazy'),
      size: const Size(1280, 720),
      settings: const SonnetSettings(),
      colors: _colors,
      measurer: SonnetTextMeasurer(),
      fontScale: 1,
      motion: true,
    );

    String describe(SonnetShotView v) => <String>[
      '${v.baseX.toStringAsFixed(3)},${v.baseY.toStringAsFixed(3)},'
          '${v.basePivotX.toStringAsFixed(3)},${v.basePivotY.toStringAsFixed(3)},'
          '${v.particles.length},${v.geo != null},${v.fixedGeo != null}',
      for (final SonnetSegmentView seg in v.segments)
        for (final SonnetGlyphView g in seg.glyphs)
          '${seg.role.name}|${(g.core?.text as TextSpan?)?.text}|'
              '${g.baseX.toStringAsFixed(3)}|${g.baseY.toStringAsFixed(3)}|'
              '${g.start.toStringAsFixed(4)}|${g.finalRotation.toStringAsFixed(4)}|'
              '${g.zDepth}|${g.glow?.sigma}',
    ].join('\n');

    test('镜头先建哪个都一样：倒序按需建 与 顺序全建 逐字相同', () {
      final SonnetSceneInputs inp = inputs();
      for (int p = 0; p < math.min(3, inp.program.paragraphs.length); p++) {
        final SonnetSceneView eager = buildSonnetScene(inp, p);
        final SonnetSceneView lazy = buildSonnetScene(inp, p);
        expect(lazy.shotCount, eager.shotCount);
        final List<String> a = <String>[
          for (final SonnetShotView v in eager.shots) describe(v),
        ];
        final List<String?> b = List<String?>.filled(lazy.shotCount, null);
        for (int i = lazy.shotCount - 1; i >= 0; i--) {
          b[i] = describe(lazy.shotAt(i));
        }
        expect(b, a);
        eager.dispose();
        lazy.dispose();
      }
    });

    testWidgets('切进一段那一帧只建当前镜头，邻近镜头每帧至多建一个', (WidgetTester tester) async {
      final FakeVisualizerClock clock = FakeVisualizerClock(1000);
      final LyricVisualizerContext c = visualizerContextFor(
        sonnetVisualizerEntry,
        clock: clock,
        audio: SyntheticVisualizerAudio(),
      );
      final int b0 = SonnetSceneView.shotBuildCount;
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox.expand(child: sonnetVisualizerEntry.builder(c)),
        ),
      );
      expect(SonnetSceneView.shotBuildCount - b0, 1);
      int prebuilt = 0;
      for (int i = 0; i < 12; i++) {
        final int before = SonnetSceneView.shotBuildCount;
        clock.positionMs += 16;
        await tester.pump(const Duration(milliseconds: 16));
        final int built = SonnetSceneView.shotBuildCount - before;
        expect(built, lessThanOrEqualTo(1));
        prebuilt += built;
      }
      // 当前段的后续镜头与下一段的首个镜头都在后面的帧里提前建好了。
      expect(prebuilt, greaterThan(0));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('故障条一次离屏（性能优化，观感不变）', () {
    test('离屏图尺寸与撕裂强度、种子无关，且盖得住每条的横移', () {
      // 每帧同尺寸，下层（ANGLE / D3D11）才能复用上一帧释放的那块；尺寸逐帧变会让旧图堆积。
      for (final (Size size, double dpr) in <(Size, double)>[
        (const Size(1267, 684.5), 2),
        (const Size(1280, 720), 1.5),
        (const Size(320, 240), 1),
      ]) {
        final ({int width, int height, double pad}) ref =
            sonnetGlitchSnapshotGeometry(size, dpr, 1);
        expect((ref.pad * dpr) % 1, 0);
        for (int seed = 0; seed < 400; seed += 7) {
          for (final double glitch in <double>[0.01, 0.2, 0.48, 0.6, 1]) {
            final ({int width, int height, double pad}) g =
                sonnetGlitchSnapshotGeometry(size, dpr, glitch);
            expect(g, ref);
            for (int i = 0; i < 14; i++) {
              final double shift =
                  (sonnetGlitchShift(seed, i, glitch, size.width) * dpr)
                      .roundToDouble() /
                  dpr;
              expect(shift.abs(), lessThanOrEqualTo(g.pad));
            }
          }
        }
      }
    });

    testWidgets('贴 14 次同一张图 与 逐条重放矢量场景逐像素一致', (WidgetTester tester) async {
      const Size size = Size(320, 240);
      final TextPainter text = TextPainter(
        text: const TextSpan(
          text: '夜明け',
          style: TextStyle(fontSize: 48, color: Color(0xFFF5F5F5)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      // 场景：伸出画面左右两边的线与块（横移会把屏外内容带进来）、圆，可选加一行斜排的字。
      ui.Picture buildScene({required bool withText}) {
        final ui.PictureRecorder sceneRec = ui.PictureRecorder();
        final Canvas sceneCanvas = Canvas(sceneRec);
        final Paint p = Paint()
          ..strokeWidth = 3
          ..style = PaintingStyle.stroke
          ..color = const Color(0xFFFFB74D);
        for (int i = 0; i < 9; i++) {
          sceneCanvas.drawLine(
            Offset(-80, 10.0 + i * 27),
            Offset(400, 30.0 + i * 23),
            p,
          );
        }
        sceneCanvas.drawRect(
          const Rect.fromLTWH(-60, 60, 90, 70),
          Paint()..color = const Color(0xCC90CAF9),
        );
        sceneCanvas.drawRect(
          const Rect.fromLTWH(290, 140, 90, 60),
          Paint()..color = const Color(0xCCF5F5F5),
        );
        sceneCanvas.drawCircle(
          const Offset(160, 120),
          57.3,
          Paint()..color = const Color(0x9967B7DC),
        );
        if (withText) {
          sceneCanvas.save();
          sceneCanvas.translate(90.3, 92.7);
          sceneCanvas.rotate(0.13);
          text.paint(sceneCanvas, Offset.zero);
          sceneCanvas.restore();
        }
        return sceneRec.endRecording();
      }

      late ui.Picture scene;

      Future<Uint8List> render(double dpr, void Function(Canvas c) draw) async {
        final int w = (size.width * dpr).round();
        final int h = (size.height * dpr).round();
        final ui.PictureRecorder rec = ui.PictureRecorder();
        final Canvas c = Canvas(rec)..scale(dpr);
        c.drawRect(
          Offset.zero & size,
          Paint()..color = const Color(0xFF101014),
        );
        draw(c);
        final ui.Picture pic = rec.endRecording();
        final Uint8List bytes = (await tester.runAsync(() async {
          final ui.Image img = await pic.toImage(w, h);
          final ByteData? data = await img.toByteData();
          img.dispose();
          return data!.buffer.asUint8List();
        }))!;
        pic.dispose();
        return bytes;
      }

      // 原画法（逐条把整幅场景重放一遍），横移取同样的设备像素取整。
      void reference(
        Canvas canvas,
        double glitch,
        double glitchSeed,
        double dpr,
      ) {
        final int seed = (glitchSeed * 1000003).floor();
        const int bands = 14;
        final double bh = size.height / bands;
        final double brightness = 1 + glitch * 0.35;
        canvas.saveLayer(
          Offset.zero & size,
          Paint()
            ..colorFilter = ColorFilter.matrix(<double>[
              brightness, 0, 0, 0, 0, //
              0, brightness, 0, 0, 0, //
              0, 0, brightness, 0, 0, //
              0, 0, 0, 1, 0,
            ]),
        );
        for (int i = 0; i < bands; i++) {
          final double shift =
              (sonnetGlitchShift(seed, i, glitch, size.width) * dpr)
                  .roundToDouble() /
              dpr;
          canvas.save();
          canvas.clipRect(Rect.fromLTWH(0, i * bh, size.width, bh + 0.5));
          canvas.translate(shift, 0);
          canvas.drawPicture(scene);
          canvas.restore();
        }
        canvas.restore();
      }

      for (final bool withText in <bool>[false, true]) {
        scene = buildScene(withText: withText);
        for (final double dpr in <double>[1, 2]) {
          for (final (double glitch, double seed) in <(double, double)>[
            (1, 0.371),
            (0.6, 0.802),
          ]) {
            final Uint8List a = await render(
              dpr,
              (Canvas c) => reference(c, glitch, seed, dpr),
            );
            final Uint8List b = await render(
              dpr,
              (Canvas c) => paintSonnetGlitchBands(
                c,
                scene,
                size,
                glitch: glitch,
                glitchSeed: seed,
                devicePixelRatio: dpr,
              ),
            );
            int maxDiff = 0;
            int over1 = 0;
            for (int i = 0; i < a.length; i++) {
              final int d = (a[i] - b[i]).abs();
              if (d > 1) over1++;
              if (d > maxDiff) maxDiff = d;
            }
            final String why =
                'text=$withText dpr=$dpr glitch=$glitch max=$maxDiff '
                'over1=$over1/${a.length}';
            // ignore: avoid_print
            print('SONNET_GLITCH_EQ $why');
            // 只在 Impeller 上判等价：flutter_tester 的 Skia 软件光栅画「整像素平移的贴图」和「重放矢量」
            // 走的是两套光栅器（矢量直接覆盖率抗锯齿、贴图走图像采样），差到几十个色阶，与真引擎无关。
            if (!ui.ImageFilter.isShaderFilterSupported) continue;
            if (!withText) {
              // 几何（线 / 块 / 圆）：整像素平移的同一张光栅，逐像素相同（零星 ±2 舍入）。
              expect(maxDiff, lessThanOrEqualTo(2), reason: why);
              expect(over1 * 20000, lessThanOrEqualTo(a.length), reason: why);
            } else {
              // 加了斜排的字：只有零星几个字形抗锯齿像素不同（Impeller 文字按 1/4 像素分档定位，
              // 两条路径上同一字形的浮点位置落在档边界两侧时会差一档），不足十万分之五。
              expect(over1 * 20000, lessThanOrEqualTo(a.length), reason: why);
            }
          }
        }
        scene.dispose();
      }
      text.dispose();
    });
  });

  group('冒烟', () {
    testWidgets('默认参数', (WidgetTester tester) async {
      await pumpVisualizerAcross(tester, sonnetVisualizerEntry);
    });

    testWidgets('非默认组合：后期 + 外框 + 关转场 + 关装饰字', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        sonnetVisualizerEntry,
        tuning: <String, Object?>{
          'cameraIntensity': 2.0,
          'typographyMotion': 0.0,
          'mgDensity': 2.0,
          'showGuide': false,
          'showGiantDecorativeText': false,
          'enableTransitions': false,
          'outerFrameMode': 'frame',
          'postProcessEnabled': true,
          'postProcessGrain': 1.0,
          'postProcessContrast': 0.6,
          'postProcessRgbShift': 0.8,
          'postProcessHalftone': 0.5,
          'postProcessVignette': 2.0,
        },
      );
    });

    // 颗粒点数随画面面积取整：旧代码把它直接当坐标数组长度，奇数时 drawRawPoints 抛错、整帧画不出来。
    // 这几个尺寸在默认颗粒强度与最大强度下覆盖奇偶两种取整。
    for (final Size size in const <Size>[
      Size(1280, 721),
      Size(1281, 721),
      Size(390, 844),
      Size(393, 852),
    ]) {
      testWidgets('胶片颗粒在 ${size.width}x${size.height} 下不抛错', (
        WidgetTester tester,
      ) async {
        for (final double grain in <double>[0.35, 1.0]) {
          await pumpVisualizerAcross(
            tester,
            sonnetVisualizerEntry,
            size: size,
            timesMs: const <int>[0, 2900],
            tuning: <String, Object?>{
              'postProcessEnabled': true,
              'postProcessGrain': grain,
            },
          );
        }
      });
    }

    testWidgets('只显示文字 + 无外框', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        sonnetVisualizerEntry,
        tuning: <String, Object?>{
          'showOnlyText': true,
          'outerFrameMode': 'none',
        },
      );
    });

    testWidgets('行级歌词', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        sonnetVisualizerEntry,
        timeline: sampleLineTimeline(),
      );
    });

    testWidgets('减弱动态 + 暂停', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        sonnetVisualizerEntry,
        motion: false,
        playing: false,
      );
    });

    testWidgets('窄屏竖屏', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        sonnetVisualizerEntry,
        size: const Size(390, 844),
      );
    });

    testWidgets('纯音乐（无歌词）', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        sonnetVisualizerEntry,
        timeline: const LyricTimeline(format: 'lrc', lines: <LyricLine>[]),
      );
    });
  });

  group('共享框架接入', () {
    test('分词来自共享词组：拉丁词各成一词，句号粘到前一词', () {
      final SonnetSourceLine line = _line('夜明けの空を見上げていた。Hello world', 0, 4);
      final List<String> words = <String>[
        for (final SonnetSegment s in buildSonnetSegments(line))
          if (s.isWordLike) s.text,
      ];
      expect(words, contains('Hello'));
      expect(words, contains('world'));
      expect(words.any((String w) => w.endsWith('。')), isTrue);
      // 中文无词典逐字成词（与共享分词一致）。
      final List<SonnetSegment> zh = buildSonnetSegments(_line('我爱你', 0, 3));
      expect(zh.where((SonnetSegment s) => s.isWordLike).length, 3);
    });

    test('副歌行 → chorus 段；Bridge 标注 → break 段；段落编号变化即断段', () {
      SonnetSourceLine tagged(
        String text,
        double start, {
        bool chorus = false,
        String? part,
        int? block,
      }) {
        final SonnetSourceLine b = _line(text, start, start + 2.4);
        return SonnetSourceLine(
          text: b.text,
          start: b.start,
          end: b.end,
          graphemes: b.graphemes,
          isChorus: chorus,
          songPart: part,
          blockIndex: block,
        );
      }

      final List<SonnetSourceLine> lines = <SonnetSourceLine>[
        tagged('静かな夜に歩いてた', 0, part: 'Verse', block: 0),
        tagged('君の声を探してた', 2.5, part: 'Verse', block: 0),
        tagged('光の中へ飛び込んで', 5, chorus: true, part: 'Chorus', block: 1),
        tagged('永遠に歌い続けて', 7.5, chorus: true, part: 'Chorus', block: 1),
        tagged('ひとりきりの間奏', 10, part: 'Bridge', block: 2),
        tagged('おわりのことば', 12.5, part: 'Outro', block: 3),
      ];
      final SonnetProgram p = compileSonnetProgram(lines, 'tags');
      expect(p.paragraphs.length, 4);
      expect(p.paragraphs[1].kind, SonnetParagraphKind.chorus);
      expect(p.paragraphs[1].boundary, SonnetParagraphBoundary.metadata);
      expect(p.paragraphs[2].kind, SonnetParagraphKind.breakPart);
      expect(p.paragraphs[3].kind, SonnetParagraphKind.outro);
    });

    test('随拍特效：拍上推镜、强拍撕裂与光晕，没有节拍网格时不出随拍帧', () {
      final LyricVisualizerContext withAudio = visualizerContextFor(
        sonnetVisualizerEntry,
        clock: FakeVisualizerClock(),
        audio: SyntheticVisualizerAudio(),
      );
      final SonnetBeatFxReader reader = SonnetBeatFxReader();
      final SonnetBeatFxFrame onBeat = reader.read(
        withAudio,
        withAudio.audioFrameAt(1000),
        1000,
        wallTimeSec: 1,
      )!;
      // 合成音频：1000 ms 是弱拍（impact 0.4、低频 0.2、高频 0.6），trackScale 0.8。
      const double k = (0.35 + 0.65 * 0.4) * 0.8;
      expect(onBeat.zoom, closeTo(1 + 0.06 * k * (0.85 + 0.3 * 0.2), 1e-3));
      expect(
        onBeat.rotation.abs(),
        closeTo(0.6 * math.pi / 180 * k * (0.7 + 0.6 * 0.6), 1e-6),
      );
      expect(onBeat.rotation.abs(), greaterThan(0));
      expect(onBeat.tear, 0);
      final SonnetBeatFxFrame onDown = reader.read(
        withAudio,
        withAudio.audioFrameAt(2000),
        2000,
        wallTimeSec: 2,
      )!;
      // 强拍 impact 1 × trackScale 0.8。
      expect(onDown.tear, closeTo(0.6 * 0.8, 1e-6));
      expect(onDown.flare, closeTo(0.7 * 0.8, 1e-6));
      // 相邻两拍倾斜方向相反。
      final SonnetBeatFxFrame next = reader.read(
        withAudio,
        withAudio.audioFrameAt(1500),
        1500,
        wallTimeSec: 1.5,
      )!;
      expect(onBeat.rotation.sign, isNot(next.rotation.sign));

      final LyricVisualizerContext noAudio = visualizerContextFor(
        sonnetVisualizerEntry,
        clock: FakeVisualizerClock(),
      );
      final LyricVisualizerAudioFrame lyric = noAudio.audioFrameAt(1200);
      expect(lyric.fallback, isTrue);
      expect(reader.read(noAudio, lyric, 1200, wallTimeSec: 1), isNull);
      // 没有节拍时图标按（歌词包络代用的）频段呼吸，目标值落在 0–1。
      expect(resolveSonnetIconAudioTarget(lyric), inInclusiveRange(0, 1));
    });

    test('起跳包络、线条闪亮与重音塑形', () {
      LyricVisualizerBeatEvent ev({
        double? impact = 0.5,
        int? barPos,
        double low = 1 / 3,
        double high = 1 / 3,
      }) => LyricVisualizerBeatEvent(
        audioMs: 0,
        displayMs: 0,
        downbeat: false,
        gain: 1,
        ordinal: 0,
        impact: impact,
        lowShare: low,
        highShare: high,
        barPos: barPos,
      );
      // 低频为主推得深，高频为主倾得多，小节第 4 拍倾斜减半。
      expect(
        resolveSonnetBeatFxAccent(ev(low: 1, high: 0)).$1,
        closeTo(1.15, 1e-12),
      );
      expect(
        resolveSonnetBeatFxAccent(ev(low: 0, high: 1)).$2,
        closeTo(1.3, 1e-12),
      );
      expect(
        resolveSonnetBeatFxAccent(ev(low: 0, high: 1, barPos: 3)).$2,
        closeTo(0.65, 1e-12),
      );
      // 没有重音 / 还没打过拍：不塑形。
      expect(resolveSonnetBeatFxAccent(ev(impact: null, barPos: 3)), (
        1.0,
        1.0,
      ));
      expect(resolveSonnetBeatFxAccent(null), (1.0, 1.0));
      expect(resolveSonnetIconOnsetPop(1.0, <double>[0.2, 1.0]), 1);
      expect(resolveSonnetIconOnsetPop(0.1, <double>[0.2]), 0);
      expect(resolveSonnetIconPopScale(1), closeTo(1.4, 1e-9));
      expect(resolveSonnetLineFlashAlpha(0), 0.78);
      expect(resolveSonnetLineFlashAlpha(1), 1);
    });

    test('主题强度倍数与关键词着色', () {
      expect(sonnetAnimationScale(LyricVisualizerIntensity.calm), 0.65);
      expect(sonnetAnimationScale(LyricVisualizerIntensity.normal), 1);
      expect(sonnetAnimationScale(LyricVisualizerIntensity.chaotic), 1.35);
      const SonnetColors c = SonnetColors(
        primary: Color(0xFFFFFFFF),
        secondary: Color(0xFF000000),
        accent: Color(0xFF000000),
        background: Color(0xFF000000),
        keywords: <String, Color>{'hello': Color(0xFFFF0000)},
      );
      expect(c.keywordColorOf('Hello'), const Color(0xFFFF0000));
      expect(c.keywordColorOf('world'), isNull);
    });

    test('背景请求：用户选的共享背景', () {
      expect(
        sonnetVisualizerEntry.backgroundFor(
          LyricVisualizerTuning.defaults(sonnetVisualizerEntry.tunings),
        ),
        LyricVisualizerBackgroundRequest.selected,
      );
    });

    testWidgets('有音频分析 + AI 主题（关键词 / 字重）+ 热烈强度', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        sonnetVisualizerEntry,
        audio: SyntheticVisualizerAudio(),
        intensity: LyricVisualizerIntensity.chaotic,
        theme: const LyricVisualizerTheme(
          wordColors: <String, Color>{'Sing': Color(0xFFFF4081)},
          fontWeight: FontWeight.w500,
        ),
      );
    });

    testWidgets('只有节拍网格（包络未就绪）+ 舒缓强度', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        sonnetVisualizerEntry,
        audio: SyntheticVisualizerAudio(envelopeReady: false),
        intensity: LyricVisualizerIntensity.calm,
      );
    });
  });
}
