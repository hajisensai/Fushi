// Track D 根因回归测试：视频字幕断行/高度钳位/缩放、波形对轴与有声书跳转列表、
// Apple 窄屏歌词外壳、卡拉 OK 滚动与注音钳位、SRS 窄屏评分按钮与原生 HTML 卡片、
// 统计图表顶部刻度与热力图月条缩放、首页小组件头与复习卡 2.0× 文字缩放。
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_appearance.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_line_layout.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart';
import 'package:fushi/src/media/shared/lyrics_shell/lyrics_shell_layout.dart';
import 'package:fushi/src/media/video/subtitle_waveform_align_panel.dart';
import 'package:fushi/src/media/video/subtitle_waveform_segments.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_srs_panel.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_html_card_view.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart'
    show SrsRatingTone;
import 'package:fushi/src/pages/implementations/srs_stat_charts.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_html_card.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart' show StatCalendar;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

class _TestClock implements FushiPlaybackClock {
  int ms = 0;

  @override
  Duration get position => Duration(milliseconds: ms);

  @override
  Duration get duration => const Duration(minutes: 5);
}

class _StubAppModel extends AppModel {
  _StubAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _StubPrefs ? prefsRepo : _StubPrefs(prefsRepo),
      );
}

class _StubPrefs extends PreferencesRepository {
  _StubPrefs(super.base) : super.sharing();

  @override
  SrsCardAppearance get srsCardAppearance =>
      const SrsCardAppearance(designSkin: true);
}

class _FakeSrsDbStore implements SrsDbStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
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

SrsDeckSummary _fakeDeckSummary() {
  final SrsDeckView deck = SrsDeckView(
    id: 'deck-1',
    name: 'Japanese',
    parentId: null,
    ownParams: true,
    newPerDay: 20,
    reviewsPerDay: 200,
    learnSteps: SrsDeckView.defaultLearnSteps,
    relearnSteps: SrsDeckView.defaultRelearnSteps,
    desiredRetention: 0.9,
    algorithmWire: 'fsrs6',
    algorithmAuto: false,
    fsrs6: null,
    fsrs7: null,
    autoOptimize: false,
    maxIntervalDays: 36500,
    optimizeBaselineAt: null,
    optimizeBaselineCount: null,
    deletedAt: null,
    builtinKey: null,
    createdAt: 0,
    edits: SrsEntityEdits.empty(),
  );
  return SrsDeckSummary(
    deck: deck,
    fullName: 'Japanese',
    depth: 0,
    newCount: 12,
    learnCount: 5,
    reviewCount: 48,
    newBudget: const SrsNewCardBudget(
      limit: 20,
      allowed: 20,
      reviewBudget: 200,
      reason: null,
    ),
    totalCards: 200,
  );
}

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
      r'\fscx/\fscy span scaling respects textScaler 1.5 and sy > 1',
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
        expect(at15x.innerH, greaterThan(at1x.innerH));
        expect(at15x.wrapperH, greaterThan(at15x.innerH));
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
                textScaler: TextScaler.noScaling,
              );
          final LyricsShellAppleNarrowLayout scaled =
              LyricsShellAppleNarrowLayout(
                narrowSize,
                safePad,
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

  group(
    'D3: SRS rating buttons @360dp & SrsHtmlCardView pre/nowrap/flex/ruby',
    () {
      testWidgets('4 SrsRatingButtons fit on 360dp narrow screen with long '
          'German/Japanese labels', (WidgetTester tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _testApp(
            home: Scaffold(
              body: SizedBox(
                width: 360,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    spacing: 4,
                    children: <Widget>[
                      Expanded(
                        child: SrsRatingButton(
                          tone: SrsRatingTone.again,
                          interval: '10 min',
                          label: 'もう一度',
                          onPressed: () {},
                        ),
                      ),
                      Expanded(
                        child: SrsRatingButton(
                          tone: SrsRatingTone.hard,
                          interval: '12 Std.',
                          label: 'Difficile',
                          onPressed: () {},
                        ),
                      ),
                      Expanded(
                        child: SrsRatingButton(
                          tone: SrsRatingTone.good,
                          interval: '4 Tage',
                          label: 'Gut',
                          onPressed: () {},
                        ),
                      ),
                      Expanded(
                        child: SrsRatingButton(
                          tone: SrsRatingTone.easy,
                          interval: '14 Tage',
                          label: 'Sehr leicht',
                          onPressed: () {},
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        for (final String text in <String>[
          'もう一度',
          'Difficile',
          'Gut',
          'Sehr leicht',
        ]) {
          expect(find.text(text), findsOneWidget);
          expect(
            find.ancestor(
              of: find.text(text),
              matching: find.byType(FittedBox),
            ),
            findsWidgets,
          );
        }
      });

      testWidgets('SrsHtmlCardView renders <pre>, nowrap, flex & wide <ruby> '
          'without horizontal overflow', (WidgetTester tester) async {
        const String css = '''
.card { font-size: 20px; }
.flex-row { display: flex; gap: 12px; align-items: center; }
.grow { flex-grow: 1; }
.nowrap-box { white-space: nowrap; }
''';
        const String html = '''
<div>
  <pre>const veryLongUnbrokenCodeLine = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";</pre>
  <div class="nowrap-box">Unwrapped long sentence that must scroll horizontally instead of clipping on 320px</div>
  <div class="flex-row">
    <div class="grow">Growing main content</div>
    <div>VeryLongNonGrowingSiblingBadgeThatWouldOverflowARigidRow</div>
  </div>
  <ruby><rb>超長複合熟語漢字表記例</rb><rt>ちょうちょうふくごうじゅくごかんじひょうきれい</rt></ruby>
</div>
''';
        final SrsHtmlCard card = srsHtmlCardOf(
          question: html,
          answer: html,
          css: css,
          languageCode: 'ja',
        )!;
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final ColorScheme scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              appProvider.overrideWith((Ref _) => _StubAppModel()),
              srsMediaStoreProvider.overrideWith((Ref _) async => null),
            ],
            child: TranslationProvider(
              child: MaterialApp(
                theme: buildFushiThemeData(
                  scheme: scheme,
                  textTheme: Typography.material2021().black,
                  glass: FushiGlassMaterial.off,
                  glassDesign: false,
                ),
                builder: (BuildContext context, Widget? child) =>
                    FushiGlassScope(child: child!),
                home: Scaffold(
                  body: SrsHtmlCardView(
                    face: SrsCardFace(
                      cardId: 'c-clip',
                      showingAnswer: false,
                      bodyHtml: '',
                      css: '',
                      languageCode: 'ja',
                      onBridgeKey: (_) {},
                    ),
                    source: card.question,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(tester.takeException(), isNull);
        final Iterable<SingleChildScrollView> horizontalScrollers = tester
            .widgetList<SingleChildScrollView>(
              find.byType(SingleChildScrollView),
            )
            .where(
              (SingleChildScrollView s) => s.scrollDirection == Axis.horizontal,
            );
        expect(horizontalScrollers.length, greaterThanOrEqualTo(2));
      });
    },
  );

  group('D3: Statistics charts topPadding & SrsCalendarHeatmap @1.5x', () {
    test(
      'statChartAxisInsets reserves topPadding > 0 and scales with 1.5x',
      () {
        const TextStyle style = TextStyle(fontSize: 12);
        final StatChartAxisInsets normal = statChartAxisInsets(
          yLabels: const <String>['0', '100', '200'],
          yStyle: style,
          minLeftPadding: 32,
          textScaler: TextScaler.noScaling,
        );
        final StatChartAxisInsets scaled = statChartAxisInsets(
          yLabels: const <String>['0', '100', '200'],
          yStyle: style,
          minLeftPadding: 32,
          textScaler: const TextScaler.linear(1.5),
        );

        expect(normal.top, greaterThan(0));
        expect(scaled.top, greaterThan(normal.top));
        expect(scaled.bottom, greaterThan(normal.bottom));
        expect(scaled.left, greaterThanOrEqualTo(normal.left));

        final ui.PictureRecorder rec = ui.PictureRecorder();
        final Canvas canvas = Canvas(rec);
        StatBarChartPainter(
          data: <StatDayData>[
            StatDayData(dateKey: '2026-10-01')..chars = 1000,
            StatDayData(dateKey: '2026-10-02')..chars = 2500,
          ],
          barColor: Colors.blue,
          barRadius: const Radius.circular(4),
          labelColor: Colors.black,
          labelStyle: style,
          textScaler: const TextScaler.linear(1.5),
        ).paint(canvas, const Size(300, 160));
        StatLineChartPainter(
          series: const <StatLineSeries>[
            StatLineSeries(
              values: <double>[100, 250, 400],
              color: Colors.green,
            ),
          ],
          xLabels: const <String>['01', '02', '03'],
          anomalies: const <bool>[false, false, false],
          anomalyColor: Colors.red,
          labelColor: Colors.black,
          labelStyle: style,
          labelFormatter: formatStatCphAxis,
          textScaler: const TextScaler.linear(1.5),
        ).paint(canvas, const Size(300, 160));
        rec.endRecording().dispose();
      },
    );

    testWidgets('SrsCalendarHeatmap scales month label strip height at 1.5x', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _testApp(
          size: const Size(420, 400),
          textScaler: const TextScaler.linear(1.5),
          home: Scaffold(
            body: SizedBox(
              width: 380,
              child: SrsCalendarHeatmap(
                countsByDay: const <int, int>{20700: 15, 20701: 40},
                today: 20710,
                calendar: const StatCalendar(dayResetHour: 0, weekStartDay: 1),
                dayLabel: (int d) => 'D$d',
                monthLabel: (int d) => 'M${d % 12 + 1}',
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      final Finder monthPositioned = find.descendant(
        of: find.byType(SrsCalendarHeatmap),
        matching: find.byType(Positioned),
      );
      expect(monthPositioned, findsWidgets);
      final SizedBox monthStrip = tester.widget<SizedBox>(
        find
            .ancestor(
              of: monthPositioned.first,
              matching: find.byType(SizedBox),
            )
            .first,
      );
      expect(monthStrip.height, greaterThan(16));
    });
  });

  group('D3: HomeWidgetFrame & HomeSrsPanel @textScaler 2.0', () {
    testWidgets('HomeWidgetFrame header expands above 18dp at textScaler 2.0', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _testApp(
          size: const Size(400, 300),
          textScaler: const TextScaler.linear(2.0),
          home: Scaffold(
            body: SizedBox(
              width: 260,
              height: 160,
              child: HomeWidgetFrame(
                title: 'Past week',
                icon: Icons.bar_chart,
                hueKey: 'week',
                poster: true,
                dense: false,
                child: const HomeWidgetFigure(value: '42', unit: 'cards'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      final Rect headerRect = tester.getRect(find.text('Past week'));
      expect(headerRect.height, greaterThan(kHomeWidgetHeaderHeight));
    });

    testWidgets('HomeSrsPanel in compact 104px cell at textScaler 2.0 keeps '
        'primary due count visible without overflow', (
      WidgetTester tester,
    ) async {
      final SrsDeckListData deckData = SrsDeckListData(
        store: _FakeSrsDbStore(),
        decks: <SrsDeckSummary>[_fakeDeckSummary()],
      );
      const SrsTodayReviewSummary today = SrsTodayReviewSummary(
        count: 35,
        durationMs: 600000,
        again: 3,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            homeSrsDeckListProvider.overrideWithValue(
              AsyncValue<SrsDeckListData?>.data(deckData),
            ),
            homeSrsTodayReviewsProvider.overrideWithValue(
              const AsyncValue<SrsTodayReviewSummary?>.data(today),
            ),
            homeSrsDueCostProvider.overrideWithValue(
              const AsyncValue<SrsDueCosts?>.data(null),
            ),
          ],
          child: TranslationProvider(
            child: _testApp(
              size: const Size(480, 400),
              textScaler: const TextScaler.linear(2.0),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    height: 104,
                    child: HomeSrsPanel(
                      onOpenDecks: () {},
                      onStartReview: (_) {},
                      poster: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      // 104px 高格子在 2.0× 字号下自动让出底部两行汇总，优先保住主计数与开始按钮。
      expect(
        find.byKey(const ValueKey<String>('home-srs-panel-today')),
        findsNothing,
      );
      expect(find.byType(HomeWidgetFigure), findsOneWidget);
      final Rect figRect = tester.getRect(find.byType(HomeWidgetFigure));
      expect(figRect.height, greaterThan(0));
    });
  });
}
