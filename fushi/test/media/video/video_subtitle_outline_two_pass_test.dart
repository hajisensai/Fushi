// BUG-2541 / BUG-6391：尊重 .ass 时描边与填充分成整行两遍——底层整行塑形描边，
// 上层整行塑形填充（描边不啃相邻字填充，且阿拉伯 / 波斯连写轮廓保持连续）。
// 另：缩放后描边宽不再被 0.5 下限截断。
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi/src/utils/shaped_lookup_text.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/shaped_lookup_text_test_helpers.dart';

const String _kHead = r'''
[Script Info]
PlayResX: 1920
PlayResY: 1080

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Bord2,Arial,60,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,-1,0,0,100,100,0,0,1,2,0,2,10,10,20,1
Style: Thin,Arial,60,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,0.3,0,2,10,10,20,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
''';

List<AudioCue> _parse(String dialogue) =>
    AssParser.parseString(content: '$_kHead$dialogue\n', bookKey: 'tp');

Future<void> _pump(
  WidgetTester tester,
  List<AudioCue> cues, {
  double height = 1080,
}) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final VideoPlayerController c = VideoPlayerController()
    ..debugVideoWidthOverride = 1920
    ..debugVideoHeightOverride = 1080;
  addTearDown(c.dispose);
  c.setCues(cues);
  c.debugSetPositionForTesting(500);
  c.debugUpdateCueForPosition(500);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 1920,
          height: height,
          child: VideoSubtitleOverlay(controller: c, respectAssStyle: true),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// [ch] 在每一遍里的全局矩形（按绘制序）。混合 blur 行的描边遍里，没有描边的段用透明
/// 画笔占位、模糊段又各自成段，按遍数而不是按样式取。
List<Rect> _passRects(WidgetTester tester, String ch, Finder within) => <Rect>[
  for (final RenderParagraph rp in findRenderParagraphs(tester, within: within))
    if (rp.text.toPlainText(includeSemanticsLabels: false).indexOf(ch)
        case final int at when at >= 0)
      paragraphRangeGlobalRect(rp, at, at + ch.length),
];

void main() {
  testWidgets('带描边的行：整行描边层先于整行填充层（两遍几何同构，描边不压相邻字填充）', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      _parse(r'Dialogue: 0,0:00:00.00,0:00:02.00,Bord2,,0,0,0,,abc'),
    );
    final List<Text> texts = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(VideoSubtitleOverlay),
            matching: find.byType(Text),
          ),
        )
        .where((Text t) => (t.data ?? t.textSpan?.toPlainText()) == 'abc')
        .toList();
    expect(texts, hasLength(2), reason: '整行描边遍 + 整行填充遍各一');
    final List<bool> isStroke = texts
        .map((Text t) => t.style?.foreground != null)
        .toList();
    expect(isStroke, <bool>[true, false], reason: '树序 = 绘制序：整行描边在下、整行填充在上');
    // 两遍几何同构：同一字的描边 / 填充矩形重合。
    final Rect strokeRect = shapedGraphemeRect(
      tester,
      'b',
      within: find.byType(VideoSubtitleOverlay),
      strokePass: true,
    );
    final Rect fillRect = shapedGraphemeRect(
      tester,
      'b',
      within: find.byType(VideoSubtitleOverlay),
      strokePass: false,
    );
    expect(fillRect, strokeRect);
  });

  testWidgets('小窗口里细描边照实缩放，不被 0.5 下限截断', (WidgetTester tester) async {
    // 显示区高 200 / PlayResY 1080 → Outline 0.3 → 0.0556 半径 → 居中 stroke 0.111。
    await _pump(
      tester,
      _parse(r'Dialogue: 0,0:00:00.00,0:00:02.00,Thin,,0,0,0,,あ'),
      height: 200,
    );
    final Text stroke = tester
        .widgetList<Text>(find.text('あ'))
        .firstWhere((Text t) => t.style?.foreground != null);
    expect(
      stroke.style!.foreground!.strokeWidth,
      closeTo(0.3 * 200 / 1080 * 2, 0.005),
      reason: '旧 clamp(0.5, 24) 会把它抬成 1.0，相对字身粗一个量级',
    );
  });

  testWidgets('静态无描边、\\t(\\bord) 动画出描边：动画中途描边与阴影都画得出来', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      _parse(
        r'Dialogue: 0,0:00:00.00,0:00:02.00,Bord2,,0,0,0,,'
        r'{\bord0\shad4\t(0,1000,\bord4)}あ',
      ),
    );
    final TextStyle? stroke = maybeShapedGraphemeStyle(
      tester,
      'あ',
      within: find.byType(VideoSubtitleOverlay),
      strokePass: true,
    );
    expect(stroke, isNotNull, reason: '动画中途已有描边宽，必须有描边遍');
    expect(stroke!.foreground!.strokeWidth, closeTo(2 * 2, 0.01));
    expect(stroke.shadows, isNotEmpty, reason: '阴影随描边遍垫底');
    expect(
      shapedGraphemeStyle(
        tester,
        'あ',
        within: find.byType(VideoSubtitleOverlay),
      ).shadows,
      anyOf(isNull, isEmpty),
    );
  });

  // 混用不同 `\blur`、或同一 `\blur` 下只有部分字带描边：描边遍与填充遍要在同一处断行。
  for (final (String name, String line) in <(String, String)>[
    (
      '行内混用 blur',
      r'{\blur3}あいうえおかきくけこさしすせそたちつてと{\blur0}なにぬねのはひふへほまみむめもやゆよらりるれろわん',
    ),
    (
      '同一 blur 部分字有描边',
      r'{\blur3}あいうえおかきくけこさしすせそたちつてと{\bord0}なにぬねのはひふへほまみむめもやゆよらりるれろわん',
    ),
  ]) {
    testWidgets('$name 且需折行：描边遍与填充遍逐字矩形重合', (WidgetTester tester) async {
      await _pump(
        tester,
        _parse('Dialogue: 0,0:00:00.00,0:00:02.00,Bord2,,0,0,0,,$line'),
      );
      final Finder overlay = find.byType(VideoSubtitleOverlay);
      expect(shapedVisualLines(tester, within: overlay).length, greaterThan(1));
      for (final String ch
          in 'あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわん'.characters) {
        final List<Rect> rects = _passRects(tester, ch, overlay);
        expect(rects, hasLength(2), reason: '$ch 描边遍 + 填充遍各一');
        expect(rects[0], rects[1], reason: '$ch 两遍错位');
      }
    });
  }
}
