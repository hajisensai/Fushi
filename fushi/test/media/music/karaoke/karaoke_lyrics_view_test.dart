import 'dart:ui' show Canvas, PictureRecorder;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kMiddleMouseButton, kSecondaryMouseButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_appearance.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_line_layout.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show MouseBindingDispatch;
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

class _Clock implements FushiPlaybackClock {
  int ms = 0;

  @override
  Duration get position => Duration(milliseconds: ms);

  @override
  Duration get duration => const Duration(minutes: 4);
}

LyricLine _syllables(
  int start,
  List<(String, int)> parts, {
  int? agent,
  LyricRole role = LyricRole.main,
}) {
  final List<LyricSyllable> s = <LyricSyllable>[];
  int t = start;
  for (final (String text, int dur) in parts) {
    s.add(LyricSyllable(text: text, startMs: t, endMs: t + dur));
    t += dur;
  }
  return LyricLine(
    startMs: start,
    endMs: t,
    syllables: s,
    agent: agent,
    role: role,
  );
}

LyricTimeline _timeline() => LyricTimeline(
  format: 'ttml',
  timingQuality: LyricTimingQuality.syllable,
  agents: const <LyricAgent>[
    LyricAgent(id: 'v1'),
    LyricAgent(id: 'v2'),
  ],
  lines: <LyricLine>[
    _syllables(1000, <(String, int)>[('abc', 600), ('de', 400)], agent: 0),
    _syllables(
      1500,
      <(String, int)>[('oo', 800)],
      role: LyricRole.background,
      agent: 0,
    ),
    _syllables(3000, <(String, int)>[('fgh', 500), ('ij', 500)], agent: 1),
    _syllables(5000, <(String, int)>[('klm', 1500)]),
    for (int i = 0; i < 8; i++)
      _syllables(7000 + i * 1000, <(String, int)>[('n$i', 900)]),
  ],
);

KaraokeResolvedStyle _style() => const KaraokeResolvedStyle(
  main: TextStyle(fontSize: 20, height: 1),
  background: TextStyle(fontSize: 12, height: 1),
  ruby: TextStyle(fontSize: 8, height: 1),
  sub: TextStyle(fontSize: 10, height: 1),
  active: Color(0xFFFFFFFF),
  inactive: Color(0x66FFFFFF),
  secondary: Color(0xAAFFFFFF),
  textScaler: TextScaler.noScaling,
  showRuby: true,
  showTranslation: true,
  showRomanization: true,
  glow: true,
);

Finder _row(String text) => find.byWidgetPredicate(
  (Widget w) => w is Semantics && w.properties.label == text,
);

Widget _host({
  required LyricTimeline timeline,
  required _Clock clock,
  required bool playing,
  ValueChanged<int>? onSeek,
  ValueChanged<KaraokeLookupHit>? onLookup,
  bool disableAnimations = false,
  bool tapLooksUp = false,
  bool Function(int buttons)? isSeekPointer,
  KaraokeLyricsCursor? cursor,
  KaraokeInactiveLines inactiveLines = KaraokeInactiveLines.blur,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(
      size: const Size(800, 600),
      disableAnimations: disableAnimations,
    ),
    child: Scaffold(
      body: SizedBox(
        width: 800,
        height: 600,
        child: KaraokeLyricsView(
          timeline: timeline,
          clock: clock,
          playing: playing,
          onSeek: onSeek,
          onLookup: onLookup,
          tapLooksUp: tapLooksUp,
          isSeekPointer: isSeekPointer,
          cursor: cursor,
          appearance: KaraokeLyricsAppearance(
            fontSize: 24,
            inactiveLines: inactiveLines,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('KaraokeLineLayout', () {
    test('音节级命中测试：字形框内命中对应音节与字，框外为 null', () {
      final LyricLine line = _syllables(0, <(String, int)>[
        ('abc', 500),
        ('de', 500),
      ]);
      final KaraokeLineLayout l = KaraokeLineLayout.build(
        line: line,
        width: 400,
        style: _style().main,
        resolved: _style(),
        align: TextAlign.left,
        lineLevel: false,
      );
      // 测试字体每个字宽 = 字号（20）。
      final double y = l.syllables[0].boxes.first.center.dy;
      expect(l.hitTest(Offset(5, y)), (syllable: 0, charIndex: 0));
      expect(l.hitTest(Offset(45, y)), (syllable: 0, charIndex: 2));
      expect(l.hitTest(Offset(65, y)), (syllable: 1, charIndex: 3));
      expect(l.hitTest(Offset(95, y)), (syllable: 1, charIndex: 4));
      expect(l.hitTest(Offset(300, y)), isNull, reason: '行尾空白');
      expect(l.hitTest(Offset(5, y + 200)), isNull);
      l.dispose();
    });

    test('右对齐（对唱 v2）字形框落在右侧；ruby 预留顶部空间', () {
      final LyricLine line = LyricLine(
        startMs: 0,
        endMs: 1000,
        syllables: const <LyricSyllable>[
          LyricSyllable(text: '夜', startMs: 0, endMs: 500, ruby: 'よる'),
          LyricSyllable(text: 'に', startMs: 500, endMs: 1000),
        ],
        translations: const <LyricTranslation>[LyricTranslation('zh', '在夜里')],
      );
      final KaraokeLineLayout l = KaraokeLineLayout.build(
        line: line,
        width: 400,
        style: _style().main,
        resolved: _style(),
        align: TextAlign.right,
        lineLevel: false,
      );
      expect(l.syllables[1].boxes.first.right, closeTo(400, 0.5));
      expect(l.textTop, greaterThan(0));
      expect(l.syllables[0].rubyInactive, isNotNull);
      expect(
        l.syllables[0].rubyOffset.dy,
        lessThan(l.syllables[0].boxes.first.top),
      );
      expect(
        l.size.height,
        greaterThan(l.syllables[0].boxes.first.bottom),
        reason: '翻译副行在下方',
      );
      l.dispose();
    });

    test('歌词显示开关关掉：不排注音、不排罗马音 / 翻译副行', () {
      final LyricLine line = LyricLine(
        startMs: 0,
        endMs: 1000,
        romanization: 'yoru ni',
        syllables: const <LyricSyllable>[
          LyricSyllable(text: '夜', startMs: 0, endMs: 500, ruby: 'よる'),
          LyricSyllable(text: 'に', startMs: 500, endMs: 1000),
        ],
        translations: const <LyricTranslation>[LyricTranslation('zh', '在夜里')],
      );
      KaraokeLineLayout layout({
        required bool ruby,
        required bool translation,
        required bool romanization,
      }) {
        final KaraokeResolvedStyle base = _style();
        final KaraokeResolvedStyle resolved = KaraokeResolvedStyle(
          main: base.main,
          background: base.background,
          ruby: base.ruby,
          sub: base.sub,
          active: base.active,
          inactive: base.inactive,
          secondary: base.secondary,
          textScaler: base.textScaler,
          showRuby: ruby,
          showTranslation: translation,
          showRomanization: romanization,
          glow: base.glow,
        );
        return KaraokeLineLayout.build(
          line: line,
          width: 400,
          style: resolved.main,
          resolved: resolved,
          align: TextAlign.left,
          lineLevel: false,
        );
      }

      final KaraokeLineLayout all = layout(
        ruby: true,
        translation: true,
        romanization: true,
      );
      final KaraokeLineLayout noTranslation = layout(
        ruby: true,
        translation: false,
        romanization: true,
      );
      final KaraokeLineLayout bare = layout(
        ruby: false,
        translation: false,
        romanization: false,
      );
      expect(all.syllables[0].rubyInactive, isNotNull);
      expect(bare.syllables[0].rubyInactive, isNull, reason: '注音关');
      expect(bare.textTop, 0, reason: '注音关不再给 ruby 预留顶部空间');
      expect(
        noTranslation.size.height,
        lessThan(all.size.height),
        reason: '翻译关少一条副行',
      );
      expect(
        bare.size.height,
        closeTo(bare.syllables[0].boxes.first.bottom, 0.5),
        reason: '罗马音 / 翻译都关：主行下面没有副行',
      );
      all.dispose();
      noTranslation.dispose();
      bare.dispose();
    });

    test('折行的当前行：逐字裁剪 / 辉光不越到同一句的另一视觉行', () {
      // "And I'm here every night and / day"：窄宽度下折成多行（测试字体每字宽 = 字号）。
      final LyricLine line = _syllables(0, <(String, int)>[
        ('And ', 210),
        ("I'm ", 330),
        ('here ', 630),
        ('every ', 330),
        ('night ', 270),
        ('and ', 90),
        ('day', 570),
      ]);
      final KaraokeResolvedStyle style = KaraokeResolvedStyle(
        main: const TextStyle(fontSize: 20, height: 1.25),
        background: _style().background,
        ruby: _style().ruby,
        sub: _style().sub,
        active: _style().active,
        inactive: _style().inactive,
        secondary: _style().secondary,
        textScaler: TextScaler.noScaling,
        showRuby: true,
        showTranslation: true,
        showRomanization: true,
        glow: true,
      );
      final KaraokeLineLayout l = KaraokeLineLayout.build(
        line: line,
        width: 400,
        style: style.main,
        resolved: style,
        align: TextAlign.left,
        lineLevel: false,
      );
      final List<Rect> boxes = <Rect>[
        for (final KaraokeSyllableGeometry g in l.syllables) ...g.boxes,
      ];
      final Set<double> visualLines = <double>{
        for (final Rect b in boxes) b.top,
      };
      expect(visualLines.length, greaterThan(1), reason: '前提：这一句确实折行了');
      for (final Rect a in boxes) {
        final Rect clip = l.debugPaintClipOf(a);
        for (final Rect b in boxes) {
          if (b.top == a.top) continue;
          // 另一视觉行的字形框（去掉 0.5 px 浮点边）不得落进本字的绘制裁剪区。
          expect(
            clip.overlaps(b.deflate(0.5)),
            isFalse,
            reason: '$a 的裁剪 $clip 越到了另一行的 $b',
          );
        }
        // 本字自己的字形框整个都在裁剪区内（不把自己裁掉）。
        expect(
          clip.contains(a.topLeft) &&
              clip.contains(a.bottomRight - const Offset(0.01, 0.01)),
          isTrue,
        );
      }
      final PictureRecorder rec = PictureRecorder();
      final Canvas c = Canvas(rec);
      for (int t = 0; t < 2600; t += 16) {
        l.paintActive(
          c,
          timeMs: t,
          motion: true,
          lineLevelSweep: true,
          liftPx: 3,
        );
      }
      rec.endRecording().dispose();
      l.dispose();
    });

    test('karaokeLineBands：相邻视觉行以间隙中线为界，首尾不设界', () {
      final TextPainter p = TextPainter(
        text: const TextSpan(
          text: 'aaaa bbbb cccc',
          style: TextStyle(fontSize: 20, height: 1.5),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 100);
      final List<(double, double)> bands = karaokeLineBands(
        p.computeLineMetrics(),
        textTop: 7,
      );
      expect(bands.length, 3);
      expect(bands.first.$1, double.negativeInfinity);
      expect(bands.last.$2, double.infinity);
      for (int i = 0; i + 1 < bands.length; i++) {
        expect(bands[i].$2, bands[i + 1].$1, reason: '带首尾相接、不重叠');
      }
      // 第 1 行带的下界落在两行行框之间（行高 30 → 界在 7 + 30）。
      expect(bands[0].$2, closeTo(37, 0.5));
      p.dispose();
    });

    test('绘制不触发重排（每帧只改裁剪 / 渐变）', () {
      final LyricLine line = _syllables(0, <(String, int)>[
        ('ab', 500),
        ('cd', 1500),
      ]);
      final int before = KaraokeLineLayout.debugLayoutCount;
      final KaraokeLineLayout l = KaraokeLineLayout.build(
        line: line,
        width: 400,
        style: _style().main,
        resolved: _style(),
        align: TextAlign.left,
        lineLevel: false,
      );
      expect(KaraokeLineLayout.debugLayoutCount, before + 1);
      final PictureRecorder rec = PictureRecorder();
      final Canvas c = Canvas(rec);
      for (int t = 0; t < 2400; t += 8) {
        l.paintActive(
          c,
          timeMs: t,
          motion: true,
          lineLevelSweep: true,
          liftPx: 3,
        );
      }
      rec.endRecording().dispose();
      expect(KaraokeLineLayout.debugLayoutCount, before + 1);
      l.dispose();
    });
  });

  group('KaraokeLyricsView', () {
    testWidgets('假时钟推进后当前行变化并弹簧居中', (WidgetTester tester) async {
      final _Clock clock = _Clock()..ms = 1100;
      await tester.pumpWidget(
        _host(timeline: _timeline(), clock: clock, playing: true),
      );
      await tester.pump();
      final double y0 = tester
          .getTopLeft(
            _row(
              'abc'
              'de',
            ),
          )
          .dy;
      expect(y0, closeTo(600 * 0.38, 1), reason: '当前行停在锚点');
      clock.ms = 3100;
      await tester.pump(const Duration(milliseconds: 16));
      // Ticker 在起动后的第一帧才记起点：逐帧推进让弹簧真正走完。
      for (int i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.getTopLeft(_row('fghij')).dy, closeTo(600 * 0.38, 1));
      // 停播放：卸载前停 Ticker。
      await tester.pumpWidget(
        _host(timeline: _timeline(), clock: clock, playing: false),
      );
      await tester.pump(const Duration(seconds: 2));
    });

    // GitHub #3354：学习时要看清上一句 / 下一句，「非当前行模糊」可关。
    testWidgets('非当前行：模糊时非当前行模糊，清晰时没有任何一行模糊', (WidgetTester tester) async {
      final _Clock clock = _Clock()..ms = 1100;
      List<ImageFiltered> filters() => tester
          .widgetList<ImageFiltered>(
            find.descendant(
              of: find.byType(KaraokeLyricsView),
              matching: find.byType(ImageFiltered),
            ),
          )
          .toList();

      await tester.pumpWidget(
        _host(timeline: _timeline(), clock: clock, playing: false),
      );
      await tester.pump();
      expect(filters(), isNotEmpty);
      expect(
        filters().where((ImageFiltered f) => f.enabled),
        isNotEmpty,
        reason: '默认开：非当前行有模糊',
      );

      await tester.pumpWidget(
        _host(
          timeline: _timeline(),
          clock: clock,
          playing: false,
          inactiveLines: KaraokeInactiveLines.clear,
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(filters(), isNotEmpty);
      expect(
        filters().where((ImageFiltered f) => f.enabled),
        isEmpty,
        reason: '关掉后上下句都清晰',
      );
    });

    testWidgets(
      'drag previews without seeking, tap commits and return cancels',
      (WidgetTester tester) async {
        final List<int> seeks = <int>[];
        await tester.pumpWidget(
          _host(
            timeline: _timeline(),
            clock: _Clock()..ms = 1100,
            playing: false,
            onSeek: seeks.add,
          ),
        );
        await tester.pump();
        final Finder back = find.byKey(
          const ValueKey<String>('karaoke-follow-current'),
        );
        await tester.drag(_row('fghij'), const Offset(0, -35));
        await tester.pump(const Duration(seconds: 4));
        expect(seeks, isEmpty);
        expect(back, findsOneWidget);
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(back, findsNothing);
        expect(seeks, isEmpty);
        await tester.drag(_row('fghij'), const Offset(0, -35));
        await tester.pump();
        await tester.tap(_row('fghij'));
        await tester.pump();
        expect(seeks, <int>[3000]);
        expect(back, findsNothing);
      },
    );

    // BUG-6291：正式歌词页恒开 tapLooksUp。DragGestureRecognizer 的 onCancel 在每次没成为
    // 拖动的按下时都触发、且先于行的 onTapUp，预览态不能在那里收掉。
    testWidgets('tapLooksUp：预览后点在字上跳到该行、不查词；长按查词不退出预览', (
      WidgetTester tester,
    ) async {
      final List<int> seeks = <int>[];
      final List<KaraokeLookupHit> hits = <KaraokeLookupHit>[];
      await tester.pumpWidget(
        _host(
          timeline: _timeline(),
          clock: _Clock()..ms = 3100,
          playing: false,
          onSeek: seeks.add,
          onLookup: hits.add,
          tapLooksUp: true,
        ),
      );
      await tester.pump();
      final Finder back = find.byKey(
        const ValueKey<String>('karaoke-follow-current'),
      );
      await tester.drag(_row('fghij'), const Offset(0, 35));
      await tester.pump();
      expect(back, findsOneWidget);
      // 字宽 24：第 2 个字（b）。
      Offset glyph() =>
          tester.getTopLeft(_row('abcde')) + const Offset(24 + 6, 12);

      await tester.longPressAt(glyph());
      await tester.pump(const Duration(seconds: 4));
      expect(hits, hasLength(1));
      expect(seeks, isEmpty);
      expect(back, findsOneWidget, reason: '长按不退出预览');

      await tester.tapAt(glyph());
      await tester.pump(const Duration(seconds: 4));
      expect(seeks, <int>[1000]);
      expect(hits, hasLength(1), reason: '预览后点字不查词');
      expect(back, findsNothing);
    });

    testWidgets('点行跳到该行起点', (WidgetTester tester) async {
      final _Clock clock = _Clock()..ms = 1100;
      final List<int> seeks = <int>[];
      await tester.pumpWidget(
        _host(
          timeline: _timeline(),
          clock: clock,
          playing: false,
          onSeek: seeks.add,
        ),
      );
      await tester.pump();
      await tester.tap(_row('fghij'));
      await tester.pump(const Duration(seconds: 4));
      expect(seeks, <int>[3000]);
    });

    testWidgets('长按命中音节回调查词', (WidgetTester tester) async {
      final _Clock clock = _Clock()..ms = 1100;
      final List<KaraokeLookupHit> hits = <KaraokeLookupHit>[];
      await tester.pumpWidget(
        _host(
          timeline: _timeline(),
          clock: clock,
          playing: false,
          onLookup: hits.add,
        ),
      );
      await tester.pump();
      final Offset tl = tester.getTopLeft(_row('abcde'));
      // 字宽 24：第 4 个字（d，第二个音节）。
      await tester.longPressAt(tl + const Offset(24 * 3 + 6, 12));
      await tester.pump(const Duration(seconds: 4));
      expect(hits, hasLength(1));
      expect(hits.single.lineIndex, 0);
      expect(hits.single.syllableIndex, 1);
      expect(hits.single.charIndexInLine, 3);
      expect(hits.single.lineText, 'abcde');
      expect(hits.single.globalRect.left, closeTo(tl.dx + 72, 1));
    });

    testWidgets('tapLooksUp：点字查词、点字外跳转；认定的鼠标键点行跳转且不查词', (
      WidgetTester tester,
    ) async {
      MouseBindingDispatch.resetForTest();
      final _Clock clock = _Clock()..ms = 1100;
      final List<int> seeks = <int>[];
      final List<KaraokeLookupHit> hits = <KaraokeLookupHit>[];
      await tester.pumpWidget(
        _host(
          timeline: _timeline(),
          clock: clock,
          playing: false,
          onSeek: seeks.add,
          onLookup: hits.add,
          tapLooksUp: true,
          isSeekPointer: (int b) => b & kMiddleMouseButton != 0,
        ),
      );
      await tester.pump();
      // 第一声部行左对齐（fghij 是第二声部、右对齐）。字宽 24：第 2 个字（b）。
      final Offset tl = tester.getTopLeft(_row('abcde'));
      await tester.tapAt(tl + const Offset(24 + 6, 12));
      await tester.pump(const Duration(seconds: 4));
      expect(hits.single.lineText, 'abcde');
      expect(hits.single.charIndexInLine, 1);
      expect(seeks, isEmpty, reason: '点字只查词');

      await tester.tapAt(tl + const Offset(600, 12));
      await tester.pump(const Duration(seconds: 4));
      expect(seeks, <int>[1000], reason: '点行内字外 = 跳到该行');

      await tester.tapAt(
        tl + const Offset(24 + 6, 12),
        buttons: kMiddleMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(seconds: 4));
      expect(seeks, <int>[1000, 1000], reason: '中键点在字上也是跳转');
      expect(hits, hasLength(1), reason: '中键不查词');

      await tester.tapAt(
        tl + const Offset(24 + 6, 12),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(seconds: 4));
      expect(seeks, hasLength(2), reason: '没认定的键不跳');
      MouseBindingDispatch.resetForTest();
    });

    testWidgets('减弱动态效果：暂停时不再有逐帧动画、换行直接跳', (WidgetTester tester) async {
      final _Clock clock = _Clock()..ms = 1100;
      await tester.pumpWidget(
        _host(
          timeline: _timeline(),
          clock: clock,
          playing: false,
          disableAnimations: true,
        ),
      );
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
      clock.ms = 3100;
      await tester.pumpWidget(
        _host(
          timeline: _timeline(),
          clock: clock,
          playing: false,
          disableAnimations: true,
        ),
      );
      await tester.pump();
      expect(
        tester.getTopLeft(_row('fghij')).dy,
        closeTo(600 * 0.38, 1),
        reason: '无弹簧，一帧到位',
      );
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('逐帧只重绘当前行组且不重排；600 帧 @120Hz 绘制成本度量', (
      WidgetTester tester,
    ) async {
      final _Clock clock = _Clock()..ms = 1000;
      await tester.pumpWidget(
        _host(timeline: _timeline(), clock: clock, playing: true),
      );
      await tester.pump(const Duration(seconds: 2));
      final int layouts = KaraokeLineLayout.debugLayoutCount;
      final int paints0 = karaokeDebugRowPaintCount;
      final Stopwatch sw = Stopwatch()..start();
      // 1000 → 1600 ms 都在第一行组内：600 帧 × 1 ms（时钟）每帧一次 pump(8ms)。
      for (int i = 0; i < 600; i++) {
        clock.ms = 1000 + i;
        await tester.pump(const Duration(microseconds: 8333));
      }
      sw.stop();
      final int paints = karaokeDebugRowPaintCount - paints0;
      expect(KaraokeLineLayout.debugLayoutCount, layouts, reason: '逐帧不重排');
      expect(paints, lessThanOrEqualTo(600 + 4), reason: '只有当前行组逐帧重绘');
      // ignore: avoid_print
      print(
        'karaoke 600 frames: ${sw.elapsedMicroseconds / 600} us/frame (build+layout+paint, test binding), row paints=$paints',
      );
      await tester.pumpWidget(
        _host(timeline: _timeline(), clock: clock, playing: false),
      );
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('折行的当前行（带翻译副行）与下一行在布局上不重叠', (WidgetTester tester) async {
      const String longText = "And I'm here every night and day, every night";
      final LyricTimeline t = LyricTimeline(
        format: 'ttml',
        timingQuality: LyricTimingQuality.syllable,
        lines: <LyricLine>[
          LyricLine(
            startMs: 1000,
            endMs: 4000,
            syllables: const <LyricSyllable>[
              LyricSyllable(text: longText, startMs: 1000, endMs: 4000),
            ],
            translations: const <LyricTranslation>[
              LyricTranslation('zh-Hans', '我没日没夜的在这里'),
            ],
          ),
          _syllables(4200, <(String, int)>[('next', 800)]),
        ],
      );
      final _Clock clock = _Clock()..ms = 2000;
      await tester.pumpWidget(_host(timeline: t, clock: clock, playing: false));
      await tester.pump(const Duration(seconds: 2));
      final Rect cur = tester.getRect(_row(longText));
      final Rect next = tester.getRect(_row('next'));
      // 字宽 24、可用宽 752：这一句至少折成两行。
      expect(cur.height, greaterThan(24 * 1.25 * 2));
      expect(cur.bottom, lessThanOrEqualTo(next.top), reason: '当前行不得压到下一行');
    });

    testWidgets('无时间歌词：静态显示、点行不跳转', (WidgetTester tester) async {
      final List<int> seeks = <int>[];
      final LyricTimeline t = LyricTimeline(
        format: 'txt',
        timingQuality: LyricTimingQuality.unsynced,
        lines: const <LyricLine>[
          LyricLine(
            startMs: 0,
            endMs: 0,
            syllables: <LyricSyllable>[
              LyricSyllable(text: 'one', startMs: 0, endMs: 0),
            ],
          ),
          LyricLine(
            startMs: 0,
            endMs: 0,
            syllables: <LyricSyllable>[
              LyricSyllable(text: 'two', startMs: 0, endMs: 0),
            ],
          ),
        ],
      );
      await tester.pumpWidget(
        _host(timeline: t, clock: _Clock(), playing: true, onSeek: seeks.add),
      );
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse, reason: '无时间不起 Ticker');
      await tester.tap(_row('one'));
      await tester.pump(const Duration(seconds: 4));
      expect(seeks, isEmpty);
    });
  });

  group('KaraokeLyricsCursor (controller lookup mode)', () {
    testWidgets('attaches, keeps its row at the anchor and resolves the hit '
        'of its glyph', (WidgetTester tester) async {
      final _Clock clock = _Clock()..ms = 1100;
      final KaraokeLyricsCursor cursor = KaraokeLyricsCursor();
      addTearDown(cursor.dispose);
      expect(cursor.attached, isFalse);
      await tester.pumpWidget(
        _host(
          timeline: _timeline(),
          clock: clock,
          playing: false,
          cursor: cursor,
          disableAnimations: true,
        ),
      );
      await tester.pump();
      expect(cursor.attached, isTrue);
      expect(cursor.hitAtCursor(), isNull, reason: 'hidden cursor');

      cursor.moveTo(3, 1); // 'klm', the 'l'
      await tester.pump();
      await tester.pump();
      expect(
        tester.getTopLeft(_row('klm')).dy,
        closeTo(600 * 0.38, 1),
        reason: 'the cursor row sits at the anchor, not the playing row',
      );
      final KaraokeLookupHit hit = cursor.hitAtCursor()!;
      expect(hit.lineIndex, 3);
      expect(hit.charIndexInLine, 1);
      expect(hit.lineText, 'klm');
      expect(hit.syllableIndex, 0);
      final Rect row = tester.getRect(_row('klm'));
      expect(hit.globalRect.width, greaterThan(0));
      expect(row.inflate(1).contains(hit.globalRect.center), isTrue);

      cursor.moveTo(2, 3); // 'fghij', second syllable 'ij'
      await tester.pump();
      expect(cursor.hitAtCursor()!.syllableIndex, 1);

      cursor.clear();
      await tester.pump();
      await tester.pump();
      expect(
        tester.getTopLeft(_row('abcde')).dy,
        closeTo(600 * 0.38, 1),
        reason: 'cleared: back to following the playing row',
      );

      await tester.pumpWidget(const SizedBox());
      expect(cursor.attached, isFalse, reason: 'unmount detaches');
    });

    test('KaraokeLineLayout.charRect: per-glyph box, null outside', () {
      final KaraokeLineLayout l = KaraokeLineLayout.build(
        line: _syllables(0, <(String, int)>[('abc', 500)]),
        width: 400,
        style: _style().main,
        resolved: _style(),
        align: TextAlign.left,
        lineLevel: false,
      );
      final Rect a = l.charRect(0)!;
      final Rect b = l.charRect(1)!;
      expect(b.left, greaterThanOrEqualTo(a.right - 0.5));
      expect(l.charRect(3), isNull);
      expect(l.charRect(-1), isNull);
      l.dispose();
    });
  });
}
