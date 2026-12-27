// 歌词页宿主的样式预建：当前不是绘光时在后台建好绘光的字形图集，切进绘光直接接手（切入那帧不再同步
// 建图集）；切回别的样式再预建一份，离开歌词页放掉。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_glyph_atlas.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/lumiere/lumiere_visualizer.dart';
import 'package:fushi/src/pages/implementations/music/music_lyric_visualizer_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;

import '../../../helpers/pump_real_until.dart';
import 'visualizer_test_helpers.dart';

class _Clock implements FushiPlaybackClock {
  @override
  Duration get position => const Duration(milliseconds: 1200);

  @override
  Duration get duration => const Duration(minutes: 4);
}

/// 预建任务在假时钟里起：片间让出的零延时定时器要推假时钟才走，光栅化要真时间才完成，两样交替推到建好。
Future<void> _settle(WidgetTester tester, LumiereGlyphPrewarm slot) async {
  await pumpRealUntil(
    tester,
    () => slot.isReady,
    what: '绘光图集预建完成',
    realStep: const Duration(milliseconds: 5),
    pumpStep: const Duration(milliseconds: 1),
  );
}

void main() {
  testWidgets('进歌词页预建绘光图集，切进绘光接手，切走再建，退出放掉', (WidgetTester tester) async {
    final LyricTimeline timeline = sampleWordTimeline();
    Widget host(LyricVisualizerMode mode) => MaterialApp(
      home: Scaffold(
        body: MusicLyricVisualizerView(
          mode: mode,
          timeline: timeline,
          clock: _Clock(),
          offsetMs: 0,
          playing: false,
          trackUid: 't',
          title: '題',
          tunings: const <String, Map<String, Object?>>{},
          fontScale: 1,
          onExit: () {},
          onOpenSettings: () {},
        ),
      ),
    );

    await tester.pumpWidget(host(LyricVisualizerMode.still));
    await tester.pump();
    final LumiereGlyphPrewarm slot = LumiereGlyphPrewarm.debugSlot!;
    expect(slot.chars, contains('題'), reason: '标题的字也预建');
    await _settle(tester, slot);
    expect(slot.isReady, isTrue);

    await tester.pumpWidget(host(LyricVisualizerMode.lumiere));
    final LumiereVisualizerState state = tester.state(
      find.byType(LumiereVisualizer),
    );
    expect(LumiereGlyphPrewarm.debugSlot, isNull, reason: '绘光接走了预建的图集');
    expect(state.debugScene!.glyphs.chars, slot.chars);
    await tester.pump();
    expect(LumiereGlyphPrewarm.debugSlot, isNull, reason: '当前就是绘光，不再预建');

    await tester.pumpWidget(host(LyricVisualizerMode.tilt));
    await tester.pump();
    final LumiereGlyphPrewarm again = LumiereGlyphPrewarm.debugSlot!;
    await _settle(tester, again);

    // 同一首歌在别的样式间切换：沿用同一份预建。
    await tester.pumpWidget(host(LyricVisualizerMode.still));
    await tester.pump();
    expect(identical(LumiereGlyphPrewarm.debugSlot, again), isTrue);
    expect(again.isReady, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(LumiereGlyphPrewarm.debugSlot, isNull, reason: '离开歌词页放掉');
    expect(again.isReady, isFalse);
  });
}
