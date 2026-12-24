// 歌词动画宿主的帧耗时探针接线：诊断开着时按样式起停、标签带样式名（日志里才分得清是哪个样式卡），
// 换样式时换标签，退出时摘掉；诊断关着时不注册。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/pages/implementations/music/music_lyric_visualizer_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show FushiPlaybackClock;

import 'visualizer_test_helpers.dart';

class _Clock implements FushiPlaybackClock {
  @override
  Duration get position => const Duration(milliseconds: 1200);

  @override
  Duration get duration => const Duration(minutes: 4);
}

Widget _host(LyricVisualizerMode mode, {bool mv = false}) => MaterialApp(
  home: Scaffold(
    body: MusicLyricVisualizerView(
      mode: mode,
      mvBackdrop: mv,
      timeline: sampleWordTimeline(),
      clock: _Clock(),
      offsetMs: 0,
      playing: false,
      trackUid: 't',
      tunings: const <String, Map<String, Object?>>{},
      fontScale: 1,
      onExit: () {},
      onOpenSettings: () {},
    ),
  ),
);

bool _logged(String text) =>
    VideoDiagLog.instance.lines.any((String l) => l.contains(text));

void main() {
  setUp(() => VideoDiagLog.instance.resetForTesting());
  tearDown(() => VideoDiagLog.instance.resetForTesting());

  testWidgets('诊断开着：按样式起停，换样式换标签，退出摘掉', (WidgetTester tester) async {
    VideoDiagLog.instance.enableForTesting();
    await tester.pumpWidget(_host(LyricVisualizerMode.still));
    await tester.pump(const Duration(milliseconds: 50));
    expect(_logged('probe start label=music-visualizer:still'), isTrue);

    await tester.pumpWidget(_host(LyricVisualizerMode.tilt));
    await tester.pump(const Duration(milliseconds: 50));
    expect(_logged('probe stop label=music-visualizer:still'), isTrue);
    expect(_logged('probe start label=music-visualizer:tilt:mv=off'), isTrue);
    await tester.pumpWidget(_host(LyricVisualizerMode.tilt, mv: true));
    await tester.pump(const Duration(milliseconds: 50));
    expect(_logged('probe stop label=music-visualizer:tilt:mv=off'), isTrue);
    expect(_logged('probe start label=music-visualizer:tilt:mv=on'), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    expect(_logged('probe stop label=music-visualizer:tilt:mv=on'), isTrue);
  });

  testWidgets('诊断关着：不起探针', (WidgetTester tester) async {
    await tester.pumpWidget(_host(LyricVisualizerMode.still));
    await tester.pump(const Duration(milliseconds: 50));
    expect(_logged('music-visualizer'), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
