// 视频字幕、波形对轴、有声书跳转、歌词外壳与卡拉 OK 在窄屏 / 系统大字号下文字不裁切
// （PR #5431）。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_player_apple.dart'
    show kLyricsPlayerAppleTextStyles;
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_appearance.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_line_layout.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart';
import 'package:fushi/src/media/shared/lyrics_shell/lyrics_shell_layout.dart';
import 'package:fushi/src/media/video/subtitle_waveform_align_panel.dart';
import 'package:fushi/src/media/video/subtitle_waveform_segments.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

class _TestClock implements FushiPlaybackClock {
  int ms = 0;

  @override
  Duration get position => Duration(milliseconds: ms);

  @override
  Duration get duration => const Duration(minutes: 5);
}

AudioCue _makeCue(
  String text, {
  int startMs = 0,
  int endMs = 5000,
  int index = 0,
  SubtitleMarkup? markup,
}) => AudioCue()
  ..bookKey = 'test/book'
  ..chapterHref = 'ch'
  ..sentenceIndex = index
  ..textFragmentId = '#s$index'
  ..text = text
  ..startMs = startMs
  ..endMs = endMs
  ..audioFileIndex = 0
  ..markup = markup;

List<String> _overlayVisualLines(WidgetTester tester) {
  final Iterable<Element> elements = find
      .descendant(
        of: find.byType(VideoSubtitleOverlay),
        matching: find.byType(Text),
      )
      .evaluate();
  final List<({double dy, double dx, String ch})> glyphs =
      <({double dy, double dx, String ch})>[];
  for (final Element e in elements) {
    final Text t = e.widget as Text;
    final String? s = t.data;
    if (s == null || s.isEmpty) continue;
    final RenderObject? ro = e.renderObject;
    if (ro is! RenderBox || !ro.hasSize) continue;
    final Offset p = ro.localToGlobal(Offset.zero);
    glyphs.add((dy: p.dy, dx: p.dx, ch: s));
  }
  glyphs.sort((
    ({double dy, double dx, String ch}) a,
    ({double dy, double dx, String ch}) b,
  ) {
    final int byY = a.dy.compareTo(b.dy);
    return byY != 0 ? byY : a.dx.compareTo(b.dx);
  });
  final List<String> lines = <String>[];
  double? lineY;
  StringBuffer buf = StringBuffer();
  for (final ({double dy, double dx, String ch}) g in glyphs) {
    if (lineY == null || (g.dy - lineY).abs() > 1.0) {
      if (buf.isNotEmpty) lines.add(buf.toString());
      buf = StringBuffer();
      lineY = g.dy;
    }
    buf.write(g.ch);
  }
  if (buf.isNotEmpty) lines.add(buf.toString());
  return lines;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('D1: VideoSubtitleOverlay wrapping, clamped reserve & scale', () {
    for (final (String name, String text) in <(String, String)>[
      ('Thai', 'สวัสดีครับวันนี้เป็นวันที่อากาศดีมากจริงๆ'),
      ('Lao', 'ສະບາຍດີມື້ນີ້ອາກາດດີຫຼາຍແທ້ໆເລີຍ'),
      ('Khmer', 'សួស្តីថ្ងៃនេះអាកាសធាតុល្អណាស់ពិតមែន'),
      ('Myanmar', 'မင်္ဂလာပါဒီနေ့ရာသီဥတုအရမ်းကောင်းပါတယ်'),
    ]) {
      testWidgets('$name space-less subtitle wraps cleanly without overflow', (
        WidgetTester tester,
      ) async {
        final VideoPlayerController controller = VideoPlayerController();
        addTearDown(controller.dispose);
        controller.setCues(<AudioCue>[_makeCue(text)]);
        controller.debugUpdateCueForPosition(100);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 160,
                  height: 320,
                  child: VideoSubtitleOverlay(
                    controller: controller,
                    fontSize: 20,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        final List<String> lines = _overlayVisualLines(tester);
        expect(
          lines.length,
          greaterThan(1),
          reason: '$name space-less text must wrap into multiple lines',
        );
        expect(lines.join(), text);
      });
    }

    testWidgets('unbreakable over-wide token falls back to per-grapheme wrap', (
      WidgetTester tester,
    ) async {
      const String longToken =
          'SupercalifragilisticexpialidociousLongUnbreakableToken';
      final VideoPlayerController controller = VideoPlayerController();
      addTearDown(controller.dispose);
      controller.setCues(<AudioCue>[_makeCue(longToken)]);
      controller.debugUpdateCueForPosition(100);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 180,
                height: 400,
                child: VideoSubtitleOverlay(
                  controller: controller,
                  fontSize: 20,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      final List<String> lines = _overlayVisualLines(tester);
      expect(lines.length, greaterThan(1));
      expect(lines.join(), longToken);
    });

    testWidgets('short 220dp viewport clamps bottom reserve so subtitle stays '
        'visible and uncrushed', (WidgetTester tester) async {
      final VideoPlayerController controller = VideoPlayerController();
      addTearDown(controller.dispose);
      controller.setCues(<AudioCue>[_makeCue('短いテスト字幕')]);
      controller.debugUpdateCueForPosition(100);
      final ValueNotifier<bool> controlsVisible = ValueNotifier<bool>(true);
      addTearDown(controlsVisible.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 220,
                child: VideoSubtitleOverlay(
                  controller: controller,
                  fontSize: 28,
                  bottomPadding: 240,
                  controlsBottomReserve: 240,
                  controlsVisible: controlsVisible,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      final Rect containerRect = tester.getRect(
        find.byType(VideoSubtitleOverlay),
      );
      final Rect glyphRect = tester.getRect(find.text('短').first);
      expect(glyphRect.height, greaterThan(0));
      expect(glyphRect.top, greaterThanOrEqualTo(containerRect.top - 1));
      expect(glyphRect.bottom, lessThanOrEqualTo(containerRect.bottom + 1));
    });

    testWidgets(
      r'\fscx/\fscy span scaling measures glyphs with the system textScaler',
      (WidgetTester tester) async {
        final List<AudioCue> parsed = AssParser.parseString(
          content:
              '[Script Info]\nPlayResX: 1920\nPlayResY: 1080\n\n'
              '[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, '
              'OutlineColour, Bold\n'
              'Style: Default,Arial,48,&H00FFFFFF,&H00000000,0\n\n'
              '[Events]\nFormat: Layer, Start, End, Style, Text\n'
              r'Dialogue: 0,0:00:00.00,0:00:05.00,Default,{\fscx120\fscy160}拡大字'
              '\n',
          bookKey: 'v/1',
        );
        final VideoPlayerController controller = VideoPlayerController();
        addTearDown(controller.dispose);
        controller.setCues(parsed);
        controller.debugUpdateCueForPosition(100);

        Future<({double wrapperH, double innerH})> measureAtScale(
          double scale,
        ) async {
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(
                  size: const Size(800, 450),
                  textScaler: TextScaler.linear(scale),
                ),
                child: Scaffold(
                  body: SizedBox(
                    width: 800,
                    height: 450,
                    child: VideoSubtitleOverlay(
                      controller: controller,
                      fontSize: 24,
                      respectAssStyle: true,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          final Finder overflowBoxes = find.descendant(
            of: find.byType(VideoSubtitleOverlay),
            matching: find.byType(OverflowBox),
          );
          expect(overflowBoxes, findsWidgets);
          final SizedBox wrapper = tester.widget<SizedBox>(
            find
                .ancestor(
                  of: overflowBoxes.first,
                  matching: find.byType(SizedBox),
                )
                .first,
          );
          final OverflowBox inner = tester.widget<OverflowBox>(
            overflowBoxes.first,
          );
          return (wrapperH: wrapper.height!, innerH: inner.maxHeight!);
        }

        final ({double wrapperH, double innerH}) at1x = await measureAtScale(
          1.0,
        );
        final ({double wrapperH, double innerH}) at15x = await measureAtScale(
          1.5,
        );
        expect(at15x.innerH, closeTo(at1x.innerH * 1.5, 2));
        expect(at15x.wrapperH, at15x.innerH, reason: '行盒高不随 fscy 变');
      },
    );
  });

  group(
    'D1/D2: Waveform align, Audiobook jump & Apple narrow lyrics @2.0x',
    () {
      testWidgets(
        'SubtitleWaveformZoomView cue list renders without overflow at '
        'textScaler 2.0',
        (WidgetTester tester) async {
          await tester.binding.setSurfaceSize(const Size(960, 820));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final SubtitleWaveformSegments segments = SubtitleWaveformSegments(
            durationMs: 3700000,
            loadSegment: (int startMs, int endMs) async =>
                List<double>.filled(100, -18.0),
          );
          addTearDown(segments.dispose);
          final List<AudioCue> cues = <AudioCue>[
            _makeCue(
              'Very long subtitle line that wraps onto two lines cleanly',
              startMs: 3661000,
              endMs: 3665000,
              index: 0,
            ),
            _makeCue(
              'Second cue line at 2.0x system font scale',
              startMs: 3666000,
              endMs: 3670000,
              index: 1,
            ),
          ];

          await tester.pumpWidget(
            _testApp(
              size: const Size(960, 820),
              textScaler: const TextScaler.linear(2.0),
              home: Scaffold(
                body: Center(
                  child: SubtitleWaveformZoomView(
                    segments: segments,
                    cues: cues,
                    initialDelayMs: 0,
                    onPlayCue: (int _) async {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          final ListView cueList = tester.widget<ListView>(
            find.descendant(
              of: find.byKey(
                const ValueKey<String>('subtitle-waveform-cue-list'),
              ),
              matching: find.byType(ListView),
            ),
          );
          expect(cueList.itemExtent, greaterThan(54.0));
          expect(
            find.text(
              'Very long subtitle line that wraps onto two lines cleanly',
            ),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'Audiobook cue jump dialog scales row extent and clamps dialog '
        'size at textScaler 2.0',
        (WidgetTester tester) async {
          await tester.binding.setSurfaceSize(const Size(360, 560));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final AudiobookPlayerController controller =
              AudiobookPlayerController();
          addTearDown(controller.dispose);
          final List<AudioCue> cues = <AudioCue>[
            for (int i = 0; i < 6; i++)
              _makeCue(
                'Audiobook cue $i with two lines of text at large text scale',
                startMs: i * 10000,
                endMs: (i + 1) * 10000,
                index: i,
              ),
          ];
          controller.setAllBookCues(cues);

          late BuildContext hostContext;
          await tester.pumpWidget(
            _testApp(
              size: const Size(360, 560),
              textScaler: const TextScaler.linear(2.0),
              home: Scaffold(
                body: Builder(
                  builder: (BuildContext context) {
                    hostContext = context;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          );
          unawaited(showAudiobookCueList(hostContext, controller));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          final ListView list = tester.widget<ListView>(find.byType(ListView));
          expect(list.itemExtent, greaterThan(76));
          final Rect tileRect = tester.getRect(
            find.byKey(const ValueKey<String>('audiobook_jump_cue_0')),
          );
          expect(tileRect.right, lessThanOrEqualTo(360));
        },
      );

      test(
        'LyricsShellAppleNarrowLayout scales header, scrubber and bar at 2.0x',
        () {
          const Size narrowSize = Size(390, 844);
          const EdgeInsets safePad = EdgeInsets.only(top: 44, bottom: 34);
          final LyricsShellAppleNarrowLayout base =
              LyricsShellAppleNarrowLayout(
                narrowSize,
                safePad,
                styles: kLyricsPlayerAppleTextStyles,
                textScaler: TextScaler.noScaling,
              );
          final LyricsShellAppleNarrowLayout scaled =
              LyricsShellAppleNarrowLayout(
                narrowSize,
                safePad,
                styles: kLyricsPlayerAppleTextStyles,
                textScaler: const TextScaler.linear(2.0),
              );

          expect(scaled.headerHeight, greaterThan(base.headerHeight));
          expect(scaled.scrubberHeight, greaterThan(base.scrubberHeight));
          expect(scaled.barHeight, greaterThan(base.barHeight));
          expect(
            scaled.lyricsRect.top,
            greaterThanOrEqualTo(scaled.headerTop + scaled.headerHeight),
          );
          expect(
            scaled.lyricsRect.bottom,
            lessThanOrEqualTo(scaled.barRect.top),
          );
        },
      );
    },
  );

  group('D2: KaraokeLyricsView tall final line & ruby X clamping', () {
    test('KaraokeLineLayout clamps wide ruby X within [0, width] and keeps '
        'ruby top >= liftPx', () {
      const LyricLine line = LyricLine(
        startMs: 0,
        endMs: 2000,
        syllables: <LyricSyllable>[
          LyricSyllable(text: '愛', startMs: 0, endMs: 1000, ruby: 'とてもながいふりがな'),
          LyricSyllable(
            text: '夢',
            startMs: 1000,
            endMs: 2000,
            ruby: 'もうひとつのながいよみ',
          ),
        ],
      );
      const KaraokeResolvedStyle style = KaraokeResolvedStyle(
        main: TextStyle(fontSize: 24, height: 1.25),
        background: TextStyle(fontSize: 16, height: 1.25),
        ruby: TextStyle(fontSize: 10, height: 1.1),
        sub: TextStyle(fontSize: 12, height: 1.15),
        active: Color(0xFFFFFFFF),
        inactive: Color(0x66FFFFFF),
        secondary: Color(0xAAFFFFFF),
        textScaler: TextScaler.noScaling,
        showRuby: true,
        showTranslation: false,
        showRomanization: false,
        glow: true,
      );
      const double lineWidth = 220;
      const double liftPx = 4;
      for (final TextAlign align in <TextAlign>[
        TextAlign.left,
        TextAlign.right,
      ]) {
        final KaraokeLineLayout layout = KaraokeLineLayout.build(
          line: line,
          width: lineWidth,
          style: style.main,
          resolved: style,
          align: align,
          lineLevel: false,
          liftPx: liftPx,
        );
        for (final KaraokeSyllableGeometry g in layout.syllables) {
          final TextPainter? ruby = g.rubyInactive;
          expect(ruby, isNotNull);
          expect(g.rubyOffset.dx, greaterThanOrEqualTo(0));
          expect(
            g.rubyOffset.dx + ruby!.width,
            lessThanOrEqualTo(lineWidth + 0.5),
          );
          expect(g.rubyOffset.dy - liftPx, greaterThanOrEqualTo(-0.01));
        }
        layout.dispose();
      }
    });

    testWidgets('KaraokeLyricsView tall final line is scrollable into view', (
      WidgetTester tester,
    ) async {
      final _TestClock clock = _TestClock()..ms = 500;
      final String tallFinal = List<String>.filled(
        18,
        '長い最終行の歌詞テキスト',
      ).join(' ');
      final LyricTimeline timeline = LyricTimeline(
        format: 'lrc',
        timingQuality: LyricTimingQuality.line,
        lines: <LyricLine>[
          const LyricLine(
            startMs: 0,
            endMs: 1000,
            syllables: <LyricSyllable>[
              LyricSyllable(text: 'first line', startMs: 0, endMs: 1000),
            ],
          ),
          LyricLine(
            startMs: 1000,
            endMs: 5000,
            syllables: <LyricSyllable>[
              LyricSyllable(text: tallFinal, startMs: 1000, endMs: 5000),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 260),
              disableAnimations: true,
            ),
            child: Scaffold(
              body: SizedBox(
                width: 320,
                height: 260,
                child: KaraokeLyricsView(
                  timeline: timeline,
                  clock: clock,
                  playing: false,
                  appearance: const KaraokeLyricsAppearance(
                    fontSize: 22,
                    inactiveLines: KaraokeInactiveLines.clear,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final Finder finalRow = find.byWidgetPredicate(
        (Widget w) => w is Semantics && w.properties.label == tallFinal,
      );
      expect(finalRow, findsOneWidget);
      final Rect viewRect = tester.getRect(find.byType(KaraokeLyricsView));
      // 向上大幅拖动以滚动到最底端。
      for (int i = 0; i < 6; i++) {
        await tester.drag(
          find.byType(KaraokeLyricsView),
          const Offset(0, -250),
        );
        await tester.pump();
      }
      final Rect afterRect = tester.getRect(finalRow);
      expect(
        afterRect.bottom,
        lessThanOrEqualTo(viewRect.bottom + 1),
        reason: 'tall final line bottom must scroll into viewport',
      );
      // 清理恢复自动滚动的定时器。
      await tester.pump(const Duration(seconds: 4));
      expect(tester.takeException(), isNull);
    });
  });
}
