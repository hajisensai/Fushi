// Windows 没装 Noto Sans 日语族时，字幕的日文字形落到系统游ゴシック Regular（400 笔画
// 极细）。播放页字幕与设置页的字幕预览都要与卡面一样把常规字重提到 Medium，且只在字形真
// 的由系统回退链选中游ゴシック时提：用户字幕字体、ASS 点名的字体、装了 Noto 的机器不变。
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle_style_preview.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi/src/media/video/video_subtitle_style.dart';
import 'package:fushi/src/pages/implementations/font_preview/system_font_catalog.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/shaped_lookup_text_test_helpers.dart';
import '../../helpers/video_quick_settings_harness.dart';

const String _line = '日本語';

AudioCue _plainCue() => AudioCue()
  ..bookKey = 'b'
  ..chapterHref = 'ch'
  ..sentenceIndex = 0
  ..textFragmentId = '#s1'
  ..text = _line
  ..startMs = 0
  ..endMs = 5000
  ..audioFileIndex = 0;

String _ass(String text) =>
    '''
[Script Info]
PlayResX: 1920
PlayResY: 1080

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: JP,Author Font,65,&H00FFFFFF,&H000000FF,&H00613FD9,&H00000000,0,0,0,0,100,100,0,0,1,3,0,2,10,10,30,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:00.00,0:00:05.00,JP,,0,0,0,,$text
''';

void main() {
  void installFonts({bool noto = false}) {
    SystemFontCatalog.debugLoaderOverride = () async => SystemFontList(
      families: <SystemFontFamily>[
        const SystemFontFamily(family: 'Segoe UI', supportsJapanese: false),
        const SystemFontFamily(family: 'Yu Gothic', supportsJapanese: true),
        const SystemFontFamily(family: 'Yu Gothic UI', supportsJapanese: true),
        if (noto)
          const SystemFontFamily(
            family: 'Noto Sans JP',
            supportsJapanese: true,
          ),
      ],
      namesReliable: true,
    );
  }

  tearDown(SystemFontCatalog.debugReset);

  /// 在 Windows 平台下铺字幕，返回（字形字重，行盒字重）。
  Future<(FontWeight?, FontWeight?)> overlayWeights(
    WidgetTester tester, {
    List<AudioCue>? cues,
    String? contentLanguage = 'ja',
    String? fontFamily,
    int fontWeight = VideoSubtitleStyle.defaultFontWeight,
    bool respectAssStyle = false,
  }) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final VideoPlayerController controller = VideoPlayerController()
        ..setCues(cues ?? <AudioCue>[_plainCue()])
        ..debugSetPositionForTesting(100)
        ..debugUpdateCueForPosition(100);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoSubtitleOverlay(
              controller: controller,
              contentLanguage: contentLanguage,
              fontFamily: fontFamily,
              fontWeight: fontWeight,
              respectAssStyle: respectAssStyle,
            ),
          ),
        ),
      );
      // 字体清单异步到货后重绘。
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      final RenderParagraph paragraph =
          findShapedRichTextElement(tester, '語')!.renderObject!
              as RenderParagraph;
      return (
        shapedGraphemeStyle(tester, '語').fontWeight,
        paragraph.strutStyle?.fontWeight,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  group('播放页字幕', () {
    testWidgets('日语字幕、没装 Noto：字形与行盒同为 500', (WidgetTester tester) async {
      installFonts();
      expect(await overlayWeights(tester), (FontWeight.w500, FontWeight.w500));
    });

    testWidgets('语言未知走日文优先的通用链：同样 500', (WidgetTester tester) async {
      installFonts();
      expect(await overlayWeights(tester, contentLanguage: null), (
        FontWeight.w500,
        FontWeight.w500,
      ));
    });

    testWidgets('英文字幕由继承来的 Segoe UI 画：保持 400', (WidgetTester tester) async {
      installFonts();
      expect(await overlayWeights(tester, contentLanguage: 'en'), (
        FontWeight.w400,
        FontWeight.w400,
      ));
    });

    testWidgets('装了 Noto Sans JP：保持 400', (WidgetTester tester) async {
      installFonts(noto: true);
      expect(await overlayWeights(tester), (FontWeight.w400, FontWeight.w400));
    });

    testWidgets('用户选了字幕字体 / 自己调了字重：原样', (WidgetTester tester) async {
      installFonts();
      expect(await overlayWeights(tester, fontFamily: 'Klee One'), (
        FontWeight.w400,
        FontWeight.w400,
      ));
      expect(await overlayWeights(tester, fontWeight: 700), (
        FontWeight.w700,
        FontWeight.w700,
      ));
    });

    testWidgets('尊重 ASS 样式：作者点名的字体与行内 \\fn 都用作者的常规字重', (
      WidgetTester tester,
    ) async {
      installFonts();
      for (final String text in <String>[_line, r'{\fnOther Font}日本語']) {
        final (FontWeight? glyph, _) = await overlayWeights(
          tester,
          cues: AssParser.parseString(content: _ass(text), bookKey: 'b'),
          respectAssStyle: true,
        );
        expect(glyph, FontWeight.w400, reason: text);
      }
    });
  });

  group('设置页字幕预览', () {
    late VideoSheetHarness harness;
    setUp(() async => harness = await VideoSheetHarness.create());
    tearDown(() async {
      videoSubtitleStyleDraft.value = null;
      await harness.dispose();
    });

    for (final bool noto in <bool>[false, true]) {
      testWidgets(noto ? '装了 Noto Sans JP：保持 400' : '没装 Noto：500', (
        WidgetTester tester,
      ) async {
        installFonts(noto: noto);
        videoSubtitleStyleDraft.value = VideoSubtitleStyle.defaults;
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SubtitleStylePreview(
                  appModel: harness.appModel,
                  uiScale: 1,
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          expect(
            shapedGraphemeStyle(tester, '気').fontWeight,
            noto ? FontWeight.w400 : FontWeight.w500,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });
}
