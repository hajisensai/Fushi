import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// 反馈 fGsFqo6q8z：Ave Mujica OP / ED 歌词「底色和字幕分开成两行」。
///
/// 喵萌字幕组的 OP / ED 把一句歌词拆成两条**同时、同文本、无 `\pos`** 的事件：Layer 1
/// 是正文，Layer 0 是只画描边的光晕 / 阴影拷贝（`\1a&HFF&\bord5` 红色光晕、
/// `\bord0\c&H868588&` 灰色阴影）。libass 只在同层之间做碰撞，两条在同一基线原地叠画。
/// 本文件的事件行原样取自用户本机素材
/// `[Nekomoe kissaten&LoliHouse] BanG Dream! Ave Mujica - 02 … JPN.ass`。
///
/// 前一句正文（Layer 1）与后一句首尾相接（前句 End == 后句 Start）。若交接那一瞬
/// 前句被并进渲染集（BUG-5279 的幻影重叠），Layer 1 组的槽位表就把后句排到上方的
/// 远端槽、前句离场后留下贴底隐形占位——正文被顶高一行，而 Layer 0 光晕是新组、
/// 落在基线：光晕与正文上下分成两行，正是本反馈。该机制已由 BUG-5279（b3aa2b705a，
/// 时钟路径按当前时钟重算代表 cue）根修，反馈提交时（3.3.0+1368，2026-11-11）的构建
/// 还没有这条修复。
///
/// 守卫分工：控制器用例直接断言交接瞬间的渲染集（把 `_clockRepresentativeIndex` 改回
/// 沿用 tick 的旧代表即变红）；overlay 用例守「同句的跨层拷贝原地叠画、与无交接时同
/// 一基线」（分组 / 合并键改坏时变红）。
const String _kHead = '''
[Script Info]
ScriptType: v4.00+
WrapStyle: 0
ScaledBorderAndShadow: yes
PlayResX: 1920
PlayResY: 1080

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: OP_JP,TAHOE48N,60,&H14404041,&H000000FF,&H00FFFFFF,&H00000000,0,0,0,0,100,100,0,0,1,1.5,0,2,10,10,15,1
Style: ED_JP,TAHOE48N,60,&H00FFFFFF,&H000000FF,&H007E7E7F,&H00000000,0,0,0,0,100,100,0,0,1,2,0,2,10,10,15,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
''';

/// OP：前句只有正文层，后句正文 + 红色光晕层（EP02 第 410 / 411 / 422 行）。
const String _kOpEvents = r'''
Dialogue: 1,0:02:24.58,0:02:29.96,OP_JP,,0,0,0,,{\blur3\c&HFFFFFF&\3c&H656570&}遍く名前を捨てたのね　あなたのモザイクが泣いてる
Dialogue: 1,0:02:29.96,0:02:34.93,OP_JP,,0,0,0,,can not, can not, not, not, not deny 紛れもなく真実
Dialogue: 0,0:02:29.96,0:02:34.93,OP_JP,,0,0,0,,{\blur3\3c&H431FAF&\1a&HFF&\bord5}can not, can not, not, not, not deny 紛れもなく真実
''';

/// ED：前后两句都是正文 + 灰色阴影层（EP02 第 429 / 430 / 441 / 442 行）。
const String _kEdEvents = r'''
Dialogue: 1,0:21:55.64,0:22:05.35,ED_JP,,0,0,0,,{\fad(640,640)}白銀の糸を伝い　想い　手繰り寄せてた
Dialogue: 1,0:22:05.35,0:22:15.44,ED_JP,,0,0,0,,{\fad(640,640)}その果てで妊る月　抱きしめたなら
Dialogue: 0,0:21:55.64,0:22:05.35,ED_JP,,0,0,0,,{\fad(640,640)\blur4\bord0\c&H868588&}白銀の糸を伝い　想い　手繰り寄せてた
Dialogue: 0,0:22:05.35,0:22:15.44,ED_JP,,0,0,0,,{\fad(640,640)\blur4\bord0\c&H868588&}その果てで妊る月　抱きしめたなら
''';

const int _kOpHandoffMs = 149960; // 0:02:29.96
const int _kEdHandoffMs = 1325350; // 0:22:05.35

List<AudioCue> _parse(String events) =>
    AssParser.parseString(content: '$_kHead$events', bookKey: 'mujica');

VideoPlayerController _controller(List<AudioCue> cues) {
  final VideoPlayerController c = VideoPlayerController();
  c.debugVideoWidthOverride = 1280;
  c.debugVideoHeightOverride = 720;
  c.setCues(cues);
  return c;
}

Future<void> _pump(WidgetTester tester, VideoPlayerController c) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 1280,
          height: 720,
          child: VideoSubtitleOverlay(
            controller: c,
            respectAssStyle: true,
            bottomPadding: 12,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// 主字幕层每个定位组（`m|<分组键>`）里全部字形的盒底，按分组键是否带 Layer 后缀
/// （`:L1`）分成正文层 / 光晕层。
({double text, double glow}) _layerBottoms(WidgetTester tester) {
  final Finder groups = find.byWidgetPredicate(
    (Widget w) =>
        w is KeyedSubtree &&
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('m|'),
  );
  double? text;
  double? glow;
  for (final Element group in groups.evaluate()) {
    final String key =
        ((group.widget as KeyedSubtree).key! as ValueKey<String>).value;
    final Finder glyphs = find.descendant(
      of: find.byElementPredicate((Element e) => e == group),
      matching: find.byType(Text),
    );
    final List<Rect> rects = <Rect>[
      for (final Element e in glyphs.evaluate())
        tester.getRect(find.byElementPredicate((Element x) => x == e)),
    ];
    if (rects.isEmpty) continue;
    final double bottom = rects
        .map((Rect r) => r.bottom)
        .reduce((double a, double b) => a > b ? a : b);
    if (key.contains(':L1')) {
      text = bottom;
    } else {
      glow = bottom;
    }
  }
  expect(text, isNotNull, reason: '找不到 Layer 1 正文组');
  expect(glow, isNotNull, reason: '找不到 Layer 0 光晕组');
  return (text: text!, glow: glow!);
}

void main() {
  for (final (String name, String events, int handoffMs)
      in <(String, String, int)>[
        ('OP 红色光晕', _kOpEvents, _kOpHandoffMs),
        ('ED 灰色阴影', _kEdEvents, _kEdHandoffMs),
      ]) {
    group('$name：首尾相接的下一句', () {
      test('交接后渲染集只有后句的正文层与光晕层', () {
        final List<AudioCue> cues = _parse(events);
        final VideoPlayerController c = _controller(cues);
        addTearDown(c.dispose);
        // tick 停在前句末尾，随后时钟越过交接点、tick 还没到（时钟路径重算渲染集）。
        c.debugUpdateCueForPosition(handoffMs - 60);
        c.debugSetPositionForTesting(handoffMs + 40);
        c.debugSyncRenderActivityToClock();
        expect(
          c.activeCues.every((AudioCue cue) => cue.startMs == handoffMs),
          isTrue,
          reason:
              '前句已离场，不得与后句同在渲染集：${c.activeCues.map((AudioCue x) => x.text)}',
        );
        expect(c.activeCues, hasLength(2));
      });

      testWidgets('正文层与光晕层落在同一基线，不分成上下两行', (WidgetTester tester) async {
        final List<AudioCue> cues = _parse(events);
        final VideoPlayerController c = _controller(cues);
        addTearDown(c.dispose);
        c.debugUpdateCueForPosition(handoffMs - 60);
        await _pump(tester, c);

        c.debugSetPositionForTesting(handoffMs + 40);
        c.debugSyncRenderActivityToClock();
        await tester.pump();
        c.debugUpdateCueForPosition(handoffMs + 140);
        await tester.pump();
        final ({double text, double glow}) handoff = _layerBottoms(tester);

        expect(
          handoff.text,
          closeTo(handoff.glow, 0.01),
          reason: '同句的正文与光晕 / 阴影拷贝必须原地叠画',
        );

        // 对照：从间隙直接进入后句（没有交接），两层都贴基线。
        final VideoPlayerController ref = _controller(
          cues.where((AudioCue cue) => cue.startMs == handoffMs).toList(),
        );
        addTearDown(ref.dispose);
        ref.debugUpdateCueForPosition(handoffMs + 140);
        await _pump(tester, ref);
        final ({double text, double glow}) baseline = _layerBottoms(tester);
        expect(handoff.text, closeTo(baseline.text, 0.01), reason: '正文没被顶高');
        expect(handoff.glow, closeTo(baseline.glow, 0.01));
      });
    });
  }
}
