// tests-for-changes: fushi/lib/src/media/music/lyrics/visualizer/modes/**
/// Windows 上有声书的正文字体落到游ゴシック Regular 时，歌词动画的常规字重提到 Medium：
/// 判定在字体对象上，从宿主传到各样式，正文 / 副字幕 / 继承字重的控件用同一个结果。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_scene.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/monet/monet_rail.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/pendolo/pendolo_text.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/pendolo/pendolo_visualizer.dart';
import 'package:fushi/src/models/content_font_chain.dart';
import 'package:fushi/src/pages/implementations/music/music_lyric_visualizer_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;

class _Clock implements FushiPlaybackClock {
  @override
  Duration get position => const Duration(milliseconds: 1200);

  @override
  Duration get duration => const Duration(minutes: 4);
}

LyricLine _line(int start, String text) => LyricLine(
  startMs: start,
  endMs: start + 3000,
  translations: <LyricTranslation>[LyricTranslation('ja', '$textの訳')],
  romanization: 'yomi $start',
  syllables: <LyricSyllable>[
    LyricSyllable(text: text, startMs: start, endMs: start + 3000),
  ],
);

final LyricTimeline _timeline = LyricTimeline(
  format: 'audiobook',
  lines: <LyricLine>[_line(0, '夜空に咲く'), _line(3000, '光の中へ')],
);

const SystemFontCoverage _onlyYuGothic = <String, bool>{
  'yu gothic': true,
  'yu gothic ui': true,
  'segoe ui': false,
};
const SystemFontCoverage _withNoto = <String, bool>{
  ..._onlyYuGothic,
  'noto sans jp': true,
};

LyricVisualizerFont _windowsFont({
  String language = 'ja',
  SystemFontCoverage? coverage = _onlyYuGothic,
  List<String> custom = const <String>[],
}) => LyricVisualizerFont.ofContent(
  languageTag: language,
  platform: TargetPlatform.windows,
  coverage: coverage,
  customFamilies: custom,
)!;

Future<void> _pump(
  WidgetTester tester,
  LyricVisualizerMode mode,
  LyricVisualizerFont? font,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MusicLyricVisualizerView(
          mode: mode,
          timeline: _timeline,
          clock: _Clock(),
          offsetMs: 0,
          playing: false,
          trackUid: 't',
          title: '本の題名',
          artist: '著者',
          tunings: const <String, Map<String, Object?>>{},
          fontScale: 1,
          subtitle: const LyricVisualizerSubtitleSettings(
            content: LyricVisualizerSubtitleContent.both,
          ),
          contentFont: font,
          onExit: () {},
          onOpenSettings: () {},
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

T _painter<T extends CustomPainter>(WidgetTester tester) => tester
    .widgetList<CustomPaint>(find.byType(CustomPaint))
    .map((CustomPaint p) => p.painter)
    .whereType<T>()
    .single;

/// [text] 实际画出来的字重（含从 `DefaultTextStyle` 继承的）。
FontWeight? _paintedWeight(WidgetTester tester, Finder text) => tester
    .widget<RichText>(
      find.descendant(of: text, matching: find.byType(RichText)),
    )
    .text
    .style
    ?.fontWeight;

void main() {
  final Map<String, (LyricVisualizerFont, FontWeight)> cases =
      <String, (LyricVisualizerFont, FontWeight)>{
        '只有游ゴシック': (_windowsFont(), FontWeight.w500),
        '装了 Noto Sans JP': (_windowsFont(coverage: _withNoto), FontWeight.w400),
        '自定义正文字体': (_windowsFont(custom: <String>['MyFont']), FontWeight.w400),
        '中文书': (_windowsFont(language: 'zh'), FontWeight.w400),
      };

  for (final MapEntry<String, (LyricVisualizerFont, FontWeight)> e
      in cases.entries) {
    final (LyricVisualizerFont font, FontWeight want) = e.value;
    group('${e.key}：常规字重画成 ${want.value}', () {
      testWidgets('群唱：测量、绘制、命中都从场景配置取字重', (WidgetTester tester) async {
        await _pump(tester, LyricVisualizerMode.cappella, font);
        final CappellaSceneConfig config = _painter<CappellaPainter>(
          tester,
        ).scene.config;
        expect(config.fontWeight, want);
        expect(config.font, font);
      });

      testWidgets('共享字幕：第二行自己写 400，下一句从宿主继承', (WidgetTester tester) async {
        await _pump(tester, LyricVisualizerMode.cappella, font);
        expect(
          <FontWeight?>[
            _paintedWeight(
              tester,
              find.byKey(
                const ValueKey<String>('lyric_visualizer_subtitle_translation'),
              ),
            ),
            _paintedWeight(tester, find.text('光の中へ')),
          ],
          <FontWeight>[want, want],
        );
      });

      testWidgets('时计：正文与第二行副字幕', (WidgetTester tester) async {
        await _pump(tester, LyricVisualizerMode.pendolo, font);
        final LyricVisualizerContext c = tester
            .widget<PendoloVisualizer>(find.byType(PendoloVisualizer))
            .context;
        expect(
          <FontWeight?>[
            c
                .applyThemeFont(const TextStyle(fontWeight: FontWeight.w400))
                .fontWeight,
            pendoloSubtitleTracks(
              c.runtime.lines.first,
              subtitle: c.subtitle,
              focal: true,
              fontScale: 1,
            )[1].style(c.subtitle, c.theme, c.hostFont).fontWeight,
          ],
          <FontWeight>[want, want],
        );
        expect(c.font, font);
      });

      testWidgets('静帧：下一句的副字幕', (WidgetTester tester) async {
        await _pump(tester, LyricVisualizerMode.still, font);
        expect(_paintedWeight(tester, find.text('光の中への訳')), want);
      });

      testWidgets('莫奈：没写字重的作者名、第二行副字幕', (WidgetTester tester) async {
        await _pump(tester, LyricVisualizerMode.monet, font);
        expect(
          <FontWeight?>[
            _paintedWeight(tester, find.text('著者')),
            _painter<MonetRailPainter>(
              tester,
            ).frame.secondaryTrackStyle.fontWeight,
          ],
          <FontWeight>[want, want],
        );
      });
    });
  }

  testWidgets('没给正文字体（音乐页）：跟界面字体，不提字重', (WidgetTester tester) async {
    await _pump(tester, LyricVisualizerMode.cappella, null);
    final CappellaSceneConfig config = _painter<CappellaPainter>(
      tester,
    ).scene.config;
    expect(config.font.thinYuGothic, isFalse);
    expect(config.fontWeight, FontWeight.w400);
  });

  group('字体对象', () {
    test('只提常规字重', () {
      final LyricVisualizerFont thin = _windowsFont();
      expect(thin.weight(FontWeight.w300), FontWeight.w300);
      expect(thin.weight(FontWeight.w400), FontWeight.w500);
      expect(thin.weight(FontWeight.w700), FontWeight.w700);
      expect(thin.applyWeight(const TextStyle()).fontWeight, isNull);
    });

    test('主题换主字族：它能画日文就不再是游ゴシック，否则沿用原判定', () {
      final LyricVisualizerFont thin = _windowsFont(
        coverage: const <String, bool>{..._onlyYuGothic, 'meiryo': true},
      );
      expect(thin.thinYuGothic, isTrue);
      expect(thin.withFamily(null).thinYuGothic, isTrue);
      expect(thin.withFamily('serif').thinYuGothic, isTrue);
      expect(thin.withFamily('Segoe UI').thinYuGothic, isTrue);
      expect(thin.withFamily('Meiryo').thinYuGothic, isFalse);
    });

    test('判定计入相等与缓存键', () {
      const LyricVisualizerFont plain = LyricVisualizerFont(family: 'A');
      const LyricVisualizerFont thin = LyricVisualizerFont(
        family: 'A',
        thinYuGothic: true,
      );
      expect(plain == thin, isFalse);
      expect(plain.key == thin.key, isFalse);
    });

    test('非 Windows 不提；字体清单未知时按链上第一个系统族判', () {
      expect(_windowsFont(coverage: null).thinYuGothic, isTrue);
      expect(
        LyricVisualizerFont.ofContent(
          languageTag: 'ja',
          platform: TargetPlatform.macOS,
          coverage: null,
        )!.thinYuGothic,
        isFalse,
      );
    });
  });
}
