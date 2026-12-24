import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi/src/utils/shaped_lookup_text.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/shaped_lookup_text_test_helpers.dart';

/// BUG-2091 / BUG-3287 / BUG-3691 / BUG-6191 / BUG-6391：视频字幕查词后，被查词在
/// 整段塑形字幕上由 [ShapedParagraphDecoration] 在字形之下垫底色高亮；区间外 /
/// 别的 cue / 传 null 一律不画；单行四角收圆角、多行首尾按内容方向落边并外扩盖住描边。
const String _kAss = r'''
[Script Info]
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Trebuchet MS,45,&H00FFFFFF,&H000000FF,&H00020713,&H00000000,-1,0,0,0,100,100,0,0,1,1.7,0,2,10,10,15,1

[Events]
Format: Layer, Start, End, Style, Actor, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:02:23.10,0:02:24.47,Default,,0,0,0,,{\i1}She's not going for it…{\i0}
''';

/// 同一样式（带描边）、整句 span 级静态缩放 `\fscx50\fscy200` 的 cue。
const String _kAssScaled = r'''
[Script Info]
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Trebuchet MS,45,&H00FFFFFF,&H000000FF,&H00020713,&H00000000,-1,0,0,0,100,100,0,0,1,1.7,0,2,10,10,15,1

[Events]
Format: Layer, Start, End, Style, Actor, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:02:23.10,0:02:24.47,Default,,0,0,0,,{\fscx50\fscy200}Scaled
''';

/// 同一样式（带描边）的希伯来文 cue：行按内容方向从右往左排（BUG-6191）。
const String _kAssHebrew = r'''
[Script Info]
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Trebuchet MS,45,&H00FFFFFF,&H000000FF,&H00020713,&H00000000,-1,0,0,0,100,100,0,0,1,1.7,0,2,10,10,15,1

[Events]
Format: Layer, Start, End, Style, Actor, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:02:23.10,0:02:24.47,Default,,0,0,0,,שלום עולם
''';

/// 同一带描边样式的波斯文 cue（反馈 m7ADreEfaA）。
const String _kAssPersian = r'''
[Script Info]
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Trebuchet MS,45,&H00FFFFFF,&H000000FF,&H00020713,&H00000000,-1,0,0,0,100,100,0,0,1,1.7,0,2,10,10,15,1

[Events]
Format: Layer, Start, End, Style, Actor, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:02:23.10,0:02:24.47,Default,,0,0,0,,و تو رو مسئول همه کارا قرار داد
''';

const int _kPosMs = 143500;

/// BUG-3691：特效字幕把同一句拆成两层同文本、同起点的事件同位叠画（Layer 0 金色底、
/// Layer 1 白字）。查词高亮按「句文本 + 起点」认 cue，两层都会命中。
const String _kAssTwoLayers = r'''
[Script Info]
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Gold,Trebuchet MS,45,&H0040C0F0,&H000000FF,&H00104060,&H00000000,-1,0,0,0,100,100,0,0,1,3,0,2,10,10,15,1
Style: White,Trebuchet MS,45,&H00FFFFFF,&H000000FF,&H00020713,&H00000000,-1,0,0,0,100,100,0,0,1,1.7,0,2,10,10,15,1

[Events]
Format: Layer, Start, End, Style, Actor, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:02:23.10,0:02:24.47,Gold,,0,0,0,,Knocking
Dialogue: 1,0:02:23.10,0:02:24.47,White,,0,0,0,,Knocking
''';

/// 左右分屏卡拉 OK（BUG-1775 形态）：两条同文本事件各 `\clip` 半边、不同 Layer 同位拼成一行。
const String _kAssSplitClip = r'''
[Script Info]
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Trebuchet MS,45,&H00FFFFFF,&H000000FF,&H00020713,&H00000000,-1,0,0,0,100,100,0,0,1,1.7,0,2,10,10,15,1

[Events]
Format: Layer, Start, End, Style, Actor, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:02:23.10,0:02:24.47,Default,,0,0,0,,{\clip(0,0,640,720)}Knocking
Dialogue: 1,0:02:23.10,0:02:24.47,Default,,0,0,0,,{\clip(640,0,1280,720)}Knocking
''';

Future<List<AudioCue>> _pumpAss(
  WidgetTester tester,
  String ass, {
  required SubtitleLookupHighlight? Function(List<AudioCue> cues) highlight,
  TextDirection ui = TextDirection.ltr,
  double? width,
}) async {
  final List<AudioCue> cues = AssParser.parseString(
    content: ass,
    bookKey: 'layers',
  );
  final VideoPlayerController c = VideoPlayerController();
  addTearDown(c.dispose);
  c.setCues(cues);
  c.debugSetPositionForTesting(_kPosMs);
  c.debugUpdateCueForPosition(_kPosMs);
  Widget overlay = VideoSubtitleOverlay(
    controller: c,
    respectAssStyle: true,
    lookupHighlight: highlight(cues),
  );
  if (width != null) {
    overlay = Center(
      child: SizedBox(width: width, height: 600, child: overlay),
    );
  }
  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: ui,
        child: Scaffold(body: overlay),
      ),
    ),
  );
  await tester.pump();
  return cues;
}

Future<VideoPlayerController> _pump(
  WidgetTester tester, {
  required SubtitleLookupHighlight? highlight,
}) async {
  final List<AudioCue> cues = AssParser.parseString(
    content: _kAss,
    bookKey: 'komi',
  );
  final VideoPlayerController c = VideoPlayerController();
  addTearDown(c.dispose);
  c.setCues(cues);
  c.debugSetPositionForTesting(_kPosMs);
  c.debugUpdateCueForPosition(_kPosMs);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: VideoSubtitleOverlay(
          controller: c,
          respectAssStyle: true,
          lookupHighlight: highlight,
        ),
      ),
    ),
  );
  await tester.pump();
  return c;
}

/// 取出全部挂着查词高亮的 [RenderShapedParagraphDecoration]。
List<RenderShapedParagraphDecoration> _highlightDecorations(
  WidgetTester tester,
) {
  final List<RenderShapedParagraphDecoration> out =
      <RenderShapedParagraphDecoration>[];
  for (final Element e in find.byType(ShapedParagraphDecoration).evaluate()) {
    final RenderObject? ro = e.renderObject;
    if (ro is RenderShapedParagraphDecoration && ro.highlight != null) {
      out.add(ro);
    }
  }
  return out;
}

/// 装饰层下高亮覆盖的那段文本。
String _highlightedSlice(RenderShapedParagraphDecoration deco) {
  final RenderParagraph rp = findDescendantRenderParagraph(deco.child)!;
  final ShapedParagraphHighlightSpec spec = deco.highlight!;
  final String plain = rp.text.toPlainText(includeSemanticsLabels: false);
  return plain.substring(spec.utf16Start, spec.utf16End);
}

/// 装饰层直接包裹的段落 Text。
Text _decoratedText(WidgetTester tester, RenderShapedParagraphDecoration deco) {
  final Element element = find
      .byType(ShapedParagraphDecoration)
      .evaluate()
      .firstWhere((Element e) => identical(e.renderObject, deco));
  return tester.widget<Text>(
    find
        .descendant(
          of: find.byWidget(element.widget),
          matching: find.byType(Text),
        )
        .first,
  );
}

void main() {
  testWidgets('区间内的字位垫底色，单行两端收圆角', (WidgetTester tester) async {
    final VideoPlayerController c = await _pump(
      tester,
      highlight: SubtitleLookupHighlight(
        sentence: "She's not going for it…",
        cueStartMs: c0StartMs(),
        graphemeStart: 0,
        graphemeCount: 5,
      ),
    );
    expect(c.currentCue?.text, "She's not going for it…");
    final List<RenderShapedParagraphDecoration> decos = _highlightDecorations(
      tester,
    );
    expect(decos, hasLength(1));
    expect(_highlightedSlice(decos.single), "She's");
    final List<ParagraphHighlightShape> shapes = decos.single
        .resolveHighlightShapes(decos.single.highlight);
    expect(shapes, hasLength(1));
    expect(shapes.single.radius, BorderRadius.circular(4));
  });

  testWidgets('高亮不改字符布局几何（逐字命中矩形零位移）', (WidgetTester tester) async {
    await _pump(tester, highlight: null);
    final Rect plain = shapedGraphemeRect(
      tester,
      'S',
      within: find.byType(VideoSubtitleOverlay),
    );
    await _pump(
      tester,
      highlight: SubtitleLookupHighlight(
        sentence: "She's not going for it…",
        cueStartMs: c0StartMs(),
        graphemeStart: 0,
        graphemeCount: 5,
      ),
    );
    expect(
      shapedGraphemeRect(
        tester,
        'S',
        within: find.byType(VideoSubtitleOverlay),
      ),
      plain,
    );
  });

  testWidgets('cue 身份不匹配（别的句 / 别的起点）或 null 一律不画', (WidgetTester tester) async {
    await _pump(tester, highlight: null);
    expect(_highlightDecorations(tester), isEmpty);

    await _pump(
      tester,
      highlight: SubtitleLookupHighlight(
        sentence: "She's not going for it…",
        cueStartMs: c0StartMs() + 1,
        graphemeStart: 0,
        graphemeCount: 5,
      ),
    );
    expect(_highlightDecorations(tester), isEmpty);

    await _pump(
      tester,
      highlight: SubtitleLookupHighlight(
        sentence: 'Another line',
        cueStartMs: c0StartMs(),
        graphemeStart: 0,
        graphemeCount: 5,
      ),
    );
    expect(_highlightDecorations(tester), isEmpty);
  });

  testWidgets('词中间的区间只亮那一段', (WidgetTester tester) async {
    await _pump(
      tester,
      highlight: SubtitleLookupHighlight(
        sentence: "She's not going for it…",
        cueStartMs: c0StartMs(),
        graphemeStart: 10,
        graphemeCount: 5,
      ),
    );
    final List<RenderShapedParagraphDecoration> decos = _highlightDecorations(
      tester,
    );
    expect(decos, hasLength(1));
    expect(_highlightedSlice(decos.single), 'going');
  });

  // BUG-3287：带 .ass 描边的字幕，高亮底色必须画在描边遍（最底层）并按描边可见宽
  // 外扩——此前挂在填充遍上，整个填充遍压在描边遍之上，描边外缘露在底色外面。
  testWidgets('带描边的 cue：底色在描边层之下并外扩盖住描边', (WidgetTester tester) async {
    await _pump(
      tester,
      highlight: SubtitleLookupHighlight(
        sentence: "She's not going for it…",
        cueStartMs: c0StartMs(),
        graphemeStart: 0,
        graphemeCount: 5,
      ),
    );
    final RenderShapedParagraphDecoration deco = _highlightDecorations(
      tester,
    ).single;
    final Text strokeText = _decoratedText(tester, deco);
    expect(strokeText.style?.foreground?.style, PaintingStyle.stroke);
    final double strokeWidth = strokeText.style!.foreground!.strokeWidth;
    expect(strokeWidth, greaterThan(0));
    final ShapedParagraphHighlightSpec spec = deco.highlight!;
    expect(spec.bleedX, closeTo(strokeWidth / 2, 1e-4));
    expect(spec.bleedY, closeTo(strokeWidth / 2, 1e-4));
    final ParagraphHighlightShape shape = deco
        .resolveHighlightShapes(spec)
        .single;
    expect(shape.outsets.left, spec.bleedX);
    expect(shape.outsets.right, spec.bleedX);
    expect(shape.outsets.top, spec.bleedY);
    expect(shape.outsets.bottom, spec.bleedY);
    expect(shape.radius, BorderRadius.circular(4));
  });

  // BUG-6191 / BUG-6391：RTL 行（希伯来 / 波斯）按内容方向从右往左排，单行与跨行高亮
  // 方向感知解析物理边，不受界面方向影响。
  for (final TextDirection ui in TextDirection.values) {
    testWidgets('RTL 行（界面 ${ui.name}）：段落方向为 RTL，跨行高亮首行圆角与外扩在右、末行在左', (
      WidgetTester tester,
    ) async {
      await _pumpAss(
        tester,
        _kAssHebrew,
        ui: ui,
        highlight: (List<AudioCue> cues) => SubtitleLookupHighlight(
          sentence: cues.single.text,
          cueStartMs: cues.single.startMs,
          graphemeStart: 0,
          graphemeCount: 4,
        ),
      );
      final RenderShapedParagraphDecoration deco = _highlightDecorations(
        tester,
      ).single;
      expect(_highlightedSlice(deco), 'שלום');
      expect(deco.highlight!.textDirection, TextDirection.rtl);
      expect(deco.highlight!.bleedX, greaterThan(0));
      // 首字确实排在尾字右边。
      expect(
        shapedGraphemeCenter(
          tester,
          'ש',
          within: find.byType(VideoSubtitleOverlay),
        ).dx,
        greaterThan(
          shapedGraphemeCenter(
            tester,
            'ם',
            within: find.byType(VideoSubtitleOverlay),
          ).dx,
        ),
      );

      // 窄容器使波斯语句跨多行高亮：首行逻辑起点在右（右缘外扩+收圆角），末行在左。
      await _pumpAss(
        tester,
        _kAssPersian,
        ui: ui,
        width: 240,
        highlight: (List<AudioCue> cues) => SubtitleLookupHighlight(
          sentence: cues.single.text,
          cueStartMs: cues.single.startMs,
          graphemeStart: 0,
          graphemeCount: cues.single.text.characters.length,
        ),
      );
      final RenderShapedParagraphDecoration multiDeco = _highlightDecorations(
        tester,
      ).single;
      final List<ParagraphHighlightShape> shapes = multiDeco
          .resolveHighlightShapes(multiDeco.highlight);
      expect(shapes.length, greaterThan(1));
      expect(shapes.first.outsets.right, multiDeco.highlight!.bleedX);
      expect(shapes.first.outsets.left, 0);
      expect(shapes.first.radius.topRight, isNot(Radius.zero));
      expect(shapes.first.radius.topLeft, Radius.zero);
      expect(shapes.last.outsets.left, multiDeco.highlight!.bleedX);
      expect(shapes.last.outsets.right, 0);
      expect(shapes.last.radius.topLeft, isNot(Radius.zero));
      expect(shapes.last.radius.topRight, Radius.zero);
    });
  }

  // 审查 PR #2083：`\fscx` / `\fscy` 把字形连同描边一起缩放，高亮外扩必须按同一缩放分轴：
  // 左右 × sx、上下 × sy。
  testWidgets('带 span 缩放的 cue：外扩随缩放分轴', (WidgetTester tester) async {
    final List<AudioCue> cues = AssParser.parseString(
      content: _kAssScaled,
      bookKey: 'scaled',
    );
    final VideoPlayerController c = VideoPlayerController();
    addTearDown(c.dispose);
    c.setCues(cues);
    c.debugSetPositionForTesting(_kPosMs);
    c.debugUpdateCueForPosition(_kPosMs);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSubtitleOverlay(
            controller: c,
            respectAssStyle: true,
            lookupHighlight: SubtitleLookupHighlight(
              sentence: 'Scaled',
              cueStartMs: c0StartMs(),
              graphemeStart: 0,
              graphemeCount: 3,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(c.currentCue?.text, 'Scaled');
    final RenderShapedParagraphDecoration deco = _highlightDecorations(
      tester,
    ).single;
    expect(_highlightedSlice(deco), 'Sca');
    final Text strokeText = _decoratedText(tester, deco);
    final double strokeWidth = strokeText.style!.foreground!.strokeWidth;
    expect(strokeWidth, greaterThan(0));
    expect(deco.highlight!.bleedX, closeTo(strokeWidth / 2 * 0.5, 1e-4));
    expect(deco.highlight!.bleedY, closeTo(strokeWidth / 2 * 2.0, 1e-4));
  });

  testWidgets('不尊重 .ass（软投影外观）不外扩', (WidgetTester tester) async {
    final List<AudioCue> cues = AssParser.parseString(
      content: _kAss,
      bookKey: 'komi',
    );
    final VideoPlayerController c = VideoPlayerController();
    addTearDown(c.dispose);
    c.setCues(cues);
    c.debugSetPositionForTesting(_kPosMs);
    c.debugUpdateCueForPosition(_kPosMs);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSubtitleOverlay(
            controller: c,
            lookupHighlight: SubtitleLookupHighlight(
              sentence: "She's not going for it…",
              cueStartMs: c0StartMs(),
              graphemeStart: 0,
              graphemeCount: 5,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final RenderShapedParagraphDecoration deco = _highlightDecorations(
      tester,
    ).single;
    expect(deco.highlight!.bleedX, 0);
    expect(deco.highlight!.bleedY, 0);
  });

  // BUG-3691：两层同文本事件各自认领高亮时，底色在每层描边遍各画一次——半透明叠成
  // 近乎不透明，且上层那份画在下层填充遍之上，把下层字形整块盖住（用户截图）。
  testWidgets('多层同文本事件：高亮只画一份，且归最底层', (WidgetTester tester) async {
    final List<AudioCue> cues = await _pumpAss(
      tester,
      _kAssTwoLayers,
      highlight: (List<AudioCue> cues) => SubtitleLookupHighlight(
        sentence: 'Knocking',
        cueStartMs: cues.first.startMs,
        graphemeStart: 2,
        graphemeCount: 1,
      ),
    );
    expect(cues, hasLength(2));
    // 两层都在屏上（各描边 + 填充共 4 个 Knocking Text）。
    expect(find.text('Knocking'), findsNWidgets(4));
    final List<RenderShapedParagraphDecoration> decos = _highlightDecorations(
      tester,
    );
    expect(decos, hasLength(1));
    expect(_highlightedSlice(decos.single), 'o');
    // 认领的是 Layer 0（金色样式：描边色 &H00104060）——它的描边遍在整组最底。
    expect(
      _decoratedText(tester, decos.single).style?.foreground?.color.toARGB32(),
      0xFF604010,
    );
  });

  testWidgets('左右分屏 clip：每个裁剪窗各画自己那半，拼成整段', (WidgetTester tester) async {
    await _pumpAss(
      tester,
      _kAssSplitClip,
      highlight: (List<AudioCue> cues) => SubtitleLookupHighlight(
        sentence: 'Knocking',
        cueStartMs: cues.first.startMs,
        graphemeStart: 0,
        graphemeCount: 8,
      ),
    );
    // 两个互不重叠的裁剪窗各认领一次（只认一条会只剩半边高亮）。
    expect(_highlightDecorations(tester), hasLength(2));
  });

  group('resolveLookupHighlightOwners', () {
    AudioCue cue(int i, {String text = 'A', int start = 100}) => AudioCue()
      ..text = text
      ..startMs = start
      ..endMs = start + 1000
      ..sentenceIndex = i;
    const SubtitleLookupHighlight h = SubtitleLookupHighlight(
      sentence: 'A',
      cueStartMs: 100,
      graphemeStart: 0,
      graphemeCount: 1,
    );

    test('无裁剪：只认绘制顺序里最先画的那条同身份 cue', () {
      final AudioCue a = cue(0), b = cue(1), other = cue(2, text: 'B');
      final Set<AudioCue> owners = resolveLookupHighlightOwners(
        highlight: h,
        cuesInPaintOrder: <AudioCue>[other, a, b],
        clipKeyOf: (_) => null,
      );
      expect(owners, hasLength(1));
      expect(identical(owners.single, a), isTrue);
    });

    test('全带裁剪：不同裁剪窗各认一条，同裁剪窗只认最底那条', () {
      final AudioCue l0 = cue(0), r0 = cue(1), l1 = cue(2);
      final Map<AudioCue, String> clip = <AudioCue, String>{
        l0: 'left',
        r0: 'right',
        l1: 'left',
      };
      final Set<AudioCue> owners = resolveLookupHighlightOwners(
        highlight: h,
        cuesInPaintOrder: <AudioCue>[l0, r0, l1],
        clipKeyOf: (AudioCue c) => clip[c],
      );
      expect(owners.length, 2);
      expect(owners.contains(l0) && owners.contains(r0), isTrue);
      expect(owners.contains(l1), isFalse);
    });

    test('有无裁剪的同身份 cue：只认那一条（它覆盖整段）', () {
      final AudioCue clipped = cue(0), full = cue(1);
      final Set<AudioCue> owners = resolveLookupHighlightOwners(
        highlight: h,
        cuesInPaintOrder: <AudioCue>[clipped, full],
        clipKeyOf: (AudioCue c) => identical(c, clipped) ? 'left' : null,
      );
      expect(owners, hasLength(1));
      expect(identical(owners.single, full), isTrue);
    });

    test('null / 空区间 / 起点不同：谁都不认', () {
      expect(
        resolveLookupHighlightOwners(
          highlight: null,
          cuesInPaintOrder: <AudioCue>[cue(0)],
          clipKeyOf: (_) => null,
        ),
        isEmpty,
      );
      expect(
        resolveLookupHighlightOwners(
          highlight: h,
          cuesInPaintOrder: <AudioCue>[cue(0, start: 101)],
          clipKeyOf: (_) => null,
        ),
        isEmpty,
      );
    });
  });
}

/// 该 .ass 首条 cue 的起点毫秒（0:02:23.10）。
int c0StartMs() => 143100;
