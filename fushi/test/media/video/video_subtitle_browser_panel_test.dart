import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_browser_view.dart';
import 'package:fushi/src/media/video/video_subtitle_jump_panel.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/shortcut_scope.dart';

AudioCue _cue(int i) => AudioCue()
  ..bookKey = 'video/1'
  ..chapterHref = 'video://default'
  ..sentenceIndex = i
  ..textFragmentId = ''
  ..text = '第$i行今日はいい天気'
  ..startMs = i * 2000
  ..endMs = i * 2000 + 1500
  ..audioFileIndex = 0;

void main() {
  for (final VideoSubtitleListLayout layout in VideoSubtitleListLayout.values) {
    testWidgets('${layout.name}：译文、长按制卡、跳转、返回', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      videoSubtitleRowExtentCache.reset();
      final VideoPlayerController controller = VideoPlayerController()
        ..setCues(List<AudioCue>.generate(40, _cue));
      addTearDown(controller.dispose);
      final List<int> tapped = <int>[];
      final List<int> mined = <int>[];
      int backs = 0;
      await tester.pumpWidget(
        withShortcutScope(
          MaterialApp(
            home: VideoSubtitleBrowserView(
              background: Colors.black,
              safeInsets: EdgeInsets.zero,
              listBuilder: (BuildContext _, double width, EdgeInsets insets) =>
                  VideoSubtitleJumpPanel(
                    layout: layout,
                    controller: controller,
                    onTapCue: (AudioCue cue) => tapped.add(cue.sentenceIndex),
                    onCopyCue: (_) => true,
                    onFavoriteCue: (_) async {},
                    isCueFavorited: (_) => false,
                    colorScheme: const ColorScheme.dark(),
                    title: 'Subtitles',
                    emptyHint: 'empty',
                    width: width,
                    safeAreaInsets: insets,
                    browser: VideoSubtitleBrowserConfig(
                      onBack: () => backs++,
                      onMineCue: (AudioCue cue, int _) =>
                          mined.add(cue.sentenceIndex),
                      secondaryTextOf: (AudioCue cue) =>
                          'line ${cue.sentenceIndex}',
                      onHeaderDragStart: (_) {},
                      onHeaderDragUpdate: (_) {},
                      onHeaderDragEnd: (_) {},
                    ),
                  ),
              card: null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('line 1'), findsOneWidget);

      await tester.tap(find.text('line 1'));
      await tester.pumpAndSettle();
      expect(tapped, <int>[1]);

      await tester.longPress(find.text('line 1'));
      await tester.pumpAndSettle();
      expect(mined, <int>[1]);

      await tester.tap(
        find.byKey(const ValueKey<String>('video-subtitle-browser-back')),
      );
      expect(backs, 1);
    });
  }
}
