import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi_audio/fushi_audio.dart';

import '../helpers/shaped_lookup_text_test_helpers.dart';
import 'widget_test_helpers.dart';

AudioCue _cue(String t, int s, int e) => AudioCue()
  ..bookKey = 'video/1'
  ..chapterHref = 'video://default'
  ..sentenceIndex = 0
  ..textFragmentId = ''
  ..text = t
  ..startMs = s
  ..endMs = e
  ..audioFileIndex = 0;

void main() {
  testWidgets('字幕行与英文词内的字符顺序独立于界面方向', (tester) async {
    final c = VideoPlayerController();
    addTearDown(c.dispose);
    c.setCues([
      _cue('AB CD', 0, 1000),
      _cue('אב CD', 1000, 2000),
      _cue('אב CD EF', 2000, 3000),
    ]);
    int? tappedIndex;
    double x(String ch) => shapedGraphemeCenter(
      tester,
      ch,
      within: find.byType(VideoSubtitleOverlay),
    ).dx;

    for (final direction in TextDirection.values) {
      await tester.pumpWidget(
        buildTestApp(
          Directionality(
            textDirection: direction,
            child: VideoSubtitleOverlay(
              controller: c,
              onCharTap: (sentence, index, rect, cue) => tappedIndex = index,
            ),
          ),
        ),
      );
      c.debugUpdateCueForPosition(500);
      await tester.pump();
      expect(x('A'), lessThan(x('B')));
      expect(x('B'), lessThan(x('C')));
      expect(x('C'), lessThan(x('D')));

      c.debugUpdateCueForPosition(1500);
      await tester.pump();
      expect(x('א'), greaterThan(x('ב')));
      expect(x('ב'), greaterThan(x('D')));
      expect(x('C'), lessThan(x('D')));
      tappedIndex = null;
      await tester.tapAt(
        shapedGraphemeCenter(
          tester,
          'C',
          within: find.byType(VideoSubtitleOverlay),
        ),
      );
      expect(tappedIndex, 3);

      // RTL 行里连着的多个英文词是一个从左往右的整体，不排成「EF CD」。
      c.debugUpdateCueForPosition(2500);
      await tester.pump();
      expect(x('א'), greaterThan(x('ב')));
      expect(x('ב'), greaterThan(x('F')));
      expect(x('C'), lessThan(x('D')));
      expect(x('D'), lessThan(x('E')));
      expect(x('E'), lessThan(x('F')));
      tappedIndex = null;
      await tester.tapAt(
        shapedGraphemeCenter(
          tester,
          'E',
          within: find.byType(VideoSubtitleOverlay),
        ),
      );
      expect(tappedIndex, 6);
    }
  });

  testWidgets('renders current cue as tappable chars; fires onCharTap', (
    tester,
  ) async {
    final c = VideoPlayerController();
    addTearDown(c.dispose);
    c.setCues([_cue('hello', 0, 1000), _cue('world', 2000, 3000)]);

    String? tappedSentence;
    int? tappedIndex;
    Rect? tappedRect;
    await tester.pumpWidget(
      buildTestApp(
        VideoSubtitleOverlay(
          controller: c,
          onCharTap: (String s, int i, Rect rect, AudioCue cueArg) {
            tappedSentence = s;
            tappedIndex = i;
            tappedRect = rect;
          },
        ),
      ),
    );

    c.debugUpdateCueForPosition(500);
    await tester.pump();
    // 整句落在单一塑形段落里（BUG-6391），默认统一外观为单层 fill Text（Niratan 软投影）。
    expect(find.text('hello'), findsOneWidget);

    await tester.tapAt(
      shapedGraphemeCenter(
        tester,
        'e',
        within: find.byType(VideoSubtitleOverlay),
      ),
    );
    expect(tappedSentence, 'hello');
    expect(tappedIndex, 1); // 'e' 是第 1 个 grapheme
    // 浮层定位用：被点字符报告非零屏幕矩形（弹窗据此定位到字符附近）。
    expect(tappedRect, isNotNull);
    expect(tappedRect, isNot(Rect.zero));
    expect(tappedRect!.width, greaterThan(0));
    expect(tappedRect!.height, greaterThan(0));

    c.debugUpdateCueForPosition(2500);
    await tester.pump();
    expect(find.text('world'), findsOneWidget);
    expect(find.text('hello'), findsNothing);
  });

  testWidgets('renders nothing when no current cue', (tester) async {
    final c = VideoPlayerController();
    addTearDown(c.dispose);
    c.setCues([_cue('hello', 0, 1000)]);
    await tester.pumpWidget(buildTestApp(VideoSubtitleOverlay(controller: c)));
    await tester.pump();
    expect(find.text('hello'), findsNothing); // 未推进位置，无 current cue
  });

  testWidgets(
    'default uniform look: single fill Text + soft drop shadow (Niratan), no stroke layer',
    (tester) async {
      final c = VideoPlayerController();
      addTearDown(c.dispose);
      c.setCues([_cue('A', 0, 1000)]);
      const Color themedSubtitleColor = Color(0xFF00AA88);

      await tester.pumpWidget(
        buildTestApp(
          VideoSubtitleOverlay(
            controller: c,
            fontSize: 36,
            textColor: themedSubtitleColor,
            fontWeight: 500,
            shadowColor: const Color(0xFF224466),
            shadowThickness: 6,
            backgroundColor: const Color(0xFF6688AA),
            backgroundOpacity: 0,
            bottomPadding: 75,
            fontFamily: 'ReaderFont',
            // respectAssStyle 默认 false → 默认统一外观（软投影）。
          ),
        ),
      );

      c.debugUpdateCueForPosition(500);
      await tester.pump();

      final DecoratedBox box = tester.widget(find.byType(DecoratedBox));
      final BoxDecoration decoration = box.decoration as BoxDecoration;
      expect(decoration.color, Colors.transparent);

      // 抄 Niratan：默认（非 respectAssStyle）字幕每字渲染成**单层** fill Text + 一枚柔和
      // drop shadow（放弃 BUG-323 的双层硬描边）。单层软投影（仅一份拷贝、向下 1px 偏移）
      // 不会重现 BUG-222/323 的 8 层模糊 glyph 拷贝残留黑字。
      final List<Text> texts = tester.widgetList<Text>(find.text('A')).toList();
      expect(texts.length, 1, reason: '默认外观 = 单层 fill Text（无描边层）');

      final Text fill = texts.single;
      // fill 层：正文色 / 字号 / 字重 / 字体如实，无 foreground（非描边）。
      expect(fill.style!.foreground, isNull);
      expect(fill.style!.color, themedSubtitleColor);
      expect(fill.style!.fontSize, 36);
      expect(fill.style!.fontWeight, FontWeight.w500);
      expect(fill.style!.fontFamily, 'ReaderFont');

      // 柔和投影：单枚 Shadow，色==shadowColor、模糊半径==shadowThickness、向下偏移 1px
      // （对应 Niratan `.shadow(color:.black.opacity(0.9), radius:r, y:1)`）。
      final List<Shadow> shadows = fill.style!.shadows!;
      expect(shadows.length, 1, reason: '单层柔和投影，不是 8 向伪描边');
      expect(shadows.single.color, const Color(0xFF224466));
      expect(shadows.single.blurRadius, 6);
      expect(shadows.single.offset, Offset.zero); // BUG-1603
    },
  );

  testWidgets('thickness<=0 renders single fill Text with no shadow', (
    tester,
  ) async {
    final c = VideoPlayerController();
    addTearDown(c.dispose);
    c.setCues([_cue('A', 0, 1000)]);

    await tester.pumpWidget(
      buildTestApp(
        VideoSubtitleOverlay(
          controller: c,
          shadowColor: const Color(0xFF224466),
          shadowThickness: 0, // 关阴影：单层 fill、无投影。
        ),
      ),
    );
    c.debugUpdateCueForPosition(500);
    await tester.pump();

    // 关阴影 → 单层 fill Text，无投影（无多余层、无残影）。
    final List<Text> texts = tester.widgetList<Text>(find.text('A')).toList();
    expect(texts.length, 1);
    expect(texts.single.style!.foreground, isNull);
    expect(texts.single.style!.shadows, anyOf(isNull, isEmpty));
  });
}
