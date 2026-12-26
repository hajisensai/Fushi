import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle_system_font_fallback.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi_audio/fushi_audio.dart';

import '../../helpers/shaped_lookup_text_test_helpers.dart';

/// 拍板台 design-ass-missing-font-fallback（原 BUG-929 守卫）：ASS 点名的字体本机
/// 没装时，Fushi 自绘字幕的字形、字重、字号换算与行盒必须全部取系统回退面
/// （有 mpv 的三个桌面端由 runner 照 libass `get_fallback` 向 DirectWrite /
/// CoreText / fontconfig 查），不再读写死
/// 的回退链、不再乘手调补偿系数。
const String _reportedAss = r'''
[Script Info]
PlayResX: 1920
PlayResY: 1080
LayoutResX: 1920
LayoutResY: 1080
WrapStyle: 2
ScaledBorderAndShadow: yes
YCbCr Matrix: TV.709

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Text_JP,A-OTF Shin Maru Go Pr6N DB,65,&H00FFFFFF,&H000000FF,&H00613FD9,&H00000000,0,0,0,0,100,100,2.5,0,1,3,0,2,10,10,30,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:23.80,0:00:25.00,Text_JP,,0,0,0,,きれえA
''';

const SubtitleFallbackFace _arial = SubtitleFallbackFace(
  family: 'Arial',
  win32Family: 'Arial',
  regularWeight: 400,
  boldWeight: 700,
);

/// 本机 DirectWrite 实测（Arial/MEDIUM/空 locale）给日文的回退：WWS 族
/// `Yu Gothic UI`，libass 看到的 Win32 族是 `Yu Gothic UI Semibold`（只有 600 面）。
const SubtitleFallbackFace _yuGothicUiSemibold = SubtitleFallbackFace(
  family: 'Yu Gothic UI',
  win32Family: 'Yu Gothic UI Semibold',
  regularWeight: 600,
  boldWeight: 600,
);

/// 假原生侧：拉丁字母落基底面 Arial，其余落 Yu Gothic UI Semibold；记下每批入参。
class _FakeNative {
  final List<List<int>> batches = <List<int>>[];

  Future<SubtitleFallbackBatch?> resolve(Int32List codepoints) async {
    batches.add(codepoints.toList());
    return SubtitleFallbackBatch(
      faces: const <SubtitleFallbackFace>[_arial, _yuGothicUiSemibold],
      faceIndexes: <int>[for (final int cp in codepoints) cp < 0x80 ? 0 : 1],
    );
  }
}

({TextStyle style, StrutStyle? strutStyle}) _glyphPass(
  WidgetTester tester,
  String character, {
  required bool strokePass,
}) {
  final Element? el = findShapedRichTextElement(
    tester,
    character,
    strokePass: strokePass,
  );
  expect(el, isNotNull, reason: '未找到「$character」(strokePass=$strokePass)');
  final RenderParagraph rp = el!.renderObject! as RenderParagraph;
  return (
    style: shapedGraphemeStyle(tester, character, strokePass: strokePass),
    strutStyle: rp.strutStyle,
  );
}

Future<VideoPlayerController> _pumpReported(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1920, 1080));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final List<AudioCue> cues = AssParser.parseString(
    content: _reportedAss,
    bookKey: 'bug-929',
  );
  final VideoPlayerController controller = VideoPlayerController()
    ..debugVideoWidthOverride = 1920
    ..debugVideoHeightOverride = 1080
    ..setCues(cues)
    ..debugSetPositionForTesting(24000)
    ..debugUpdateCueForPosition(24000);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: VideoSubtitleOverlay(
          controller: controller,
          respectAssStyle: true,
          bottomPadding: 30,
        ),
      ),
    ),
  );
  await tester.pump();
  return controller;
}

void main() {
  test('generic chain is one list for every platform, Japanese first', () {
    // 语言未知的非 ASS 字幕走通用链；Windows 的 Microsoft YaHei UI 专用链已删
    // （拍板台 design-sub-generic-chain-windows）。
    expect(kSubtitleCjkFontFallbacks.take(6), <String>[
      'Hiragino Sans',
      'Hiragino Kaku Gothic ProN',
      'Noto Sans CJK JP',
      'Noto Sans JP',
      'Yu Gothic',
      'Yu Gothic UI',
    ]);
    expect(kSubtitleCjkFontFallbacks, isNot(contains('Microsoft YaHei UI')));
    expect(kSubtitleCjkFontFallbacks, isNot(contains('Microsoft YaHei')));
  });

  test('face weights follow libass Win32-family picks', () {
    expect(_yuGothicUiSemibold.weightFor(FontWeight.normal), FontWeight.w600);
    expect(_yuGothicUiSemibold.weightFor(FontWeight.bold), FontWeight.w600);
    expect(_arial.weightFor(FontWeight.normal), FontWeight.w400);
    expect(_arial.weightFor(FontWeight.bold), FontWeight.w700);
  });

  group('system fallback active (Windows runner answers)', () {
    late _FakeNative native;

    setUp(() {
      native = _FakeNative();
      final SubtitleSystemFontFallback previous =
          SubtitleSystemFontFallback.debugReplaceInstance(
            SubtitleSystemFontFallback(resolver: native.resolve),
          );
      addTearDown(
        () => SubtitleSystemFontFallback.debugReplaceInstance(previous),
      );
    });

    testWidgets(
      'missing ASS font renders with the libass fallback face, no compensation',
      (WidgetTester tester) async {
        await _pumpReported(tester);
        // 首帧触发整轨预取（按出现顺序、一批），到货后重绘。
        await tester.pump();
        expect(native.batches, <List<int>>['きれえA'.runes.toList()]);

        final ({TextStyle style, StrutStyle? strutStyle}) fill = _glyphPass(
          tester,
          'き',
          strokePass: false,
        );
        final ({TextStyle style, StrutStyle? strutStyle}) stroke = _glyphPass(
          tester,
          'き',
          strokePass: true,
        );
        expect(fill.style.fontFamily, 'Yu Gothic UI');
        expect(fill.style.fontWeight, FontWeight.w600);
        // 字号只按该面的 cell/em 换算（测试字体 cell/em=1），不乘 1.09。
        expect(fill.style.fontSize, closeTo(65, 0.01));
        expect(fill.style.letterSpacing, closeTo(2.5, 0.01));
        expect(fill.style.color?.toARGB32(), 0xFFFFFFFF);
        expect(stroke.style.fontFamily, 'Yu Gothic UI');
        expect(stroke.style.foreground?.color.toARGB32(), 0xFFD93F61);
        expect(stroke.style.foreground?.strokeWidth, closeTo(6, 0.01));
        expect(fill.strutStyle?.fontFamily, 'Yu Gothic UI');
        expect(stroke.strutStyle, fill.strutStyle);

        // 拉丁字母走 libass 基底面 Arial，但与日文共用同一行盒（同一基线）。
        final ({TextStyle style, StrutStyle? strutStyle}) latin = _glyphPass(
          tester,
          'A',
          strokePass: false,
        );
        expect(latin.style.fontFamily, 'Arial');
        expect(latin.style.fontWeight, FontWeight.w400);
        expect(latin.strutStyle, fill.strutStyle);
      },
    );
  });

  testWidgets(
    'platform without a system fallback query keeps the shared chain',
    (WidgetTester tester) async {
      // flutter test 宿主没有原生 runner：默认实例不带解析器。
      expect(SubtitleSystemFontFallback.instance.isActive, isFalse);
      await _pumpReported(tester);
      final ({TextStyle style, StrutStyle? strutStyle}) fill = _glyphPass(
        tester,
        'き',
        strokePass: false,
      );
      expect(fill.style.fontFamily, 'A-OTF Shin Maru Go Pr6N DB');
      expect(
        fill.style.fontFamilyFallback,
        isNot(contains('Arial')),
        reason: 'no system answer → no guessed face',
      );
      expect(fill.style.fontSize, closeTo(65, 0.01));
    },
  );
}
