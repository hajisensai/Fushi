import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_subtitle_browser_model.dart';
import 'package:fushi/src/media/video/video_subtitle_mining_card.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/shortcut_scope.dart';

AudioCue _cue(int i) => AudioCue()
  ..bookKey = 'video/1'
  ..chapterHref = 'video://default'
  ..sentenceIndex = i
  ..textFragmentId = ''
  ..text = '今日は$i番'
  ..startMs = i * 2000
  ..endMs = i * 2000 + 1500
  ..audioFileIndex = 0;

void main() {
  Finder key(String name) =>
      find.byKey(ValueKey<String>('video-subtitle-mining-card-$name'));

  testWidgets('改范围、等词条画好才能制卡、制成后收起', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<AudioCue> cues = List<AudioCue>.generate(5, _cue);
    final List<SubtitleBrowserMineRange> ranges = <SubtitleBrowserMineRange>[];
    final List<String> lookups = <String>[];
    SubtitleBrowserMineRange? mined;
    int closed = 0;
    late VoidCallback ready;
    await tester.pumpWidget(
      withShortcutScope(
        MaterialApp(
          home: Material(
            child: VideoSubtitleMiningCard(
              initialRange: SubtitleBrowserMineRange.fromPress(
                sentences: subtitleBrowserSentences(cues),
                pressed: cues[2],
                current: cues[1],
                grapheme: 0,
              )!,
              lookup: (String text, int grapheme) async {
                lookups.add('$text@$grapheme');
                return SubtitleBrowserWordMatch(
                  start: 0,
                  count: 2,
                  expression: '今日',
                  reading: 'きょう',
                  result: DictionarySearchResult(searchTerm: text),
                );
              },
              previewBuilder:
                  (BuildContext _, SubtitleBrowserWordMatch _, VoidCallback r) {
                    ready = r;
                    return const SizedBox(key: Key('preview'));
                  },
              onRangeChanged: ranges.add,
              onMine: (SubtitleBrowserMineRange range, _) async {
                mined = range;
                return true;
              },
              onClose: () => closed++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lookups, <String>['今日は2番@0']);
    expect(find.byKey(const Key('preview')), findsOneWidget);
    expect(find.textContaining('今日'), findsWidgets);

    await tester.tap(key('mine'));
    await tester.pumpAndSettle();
    expect(mined, isNull, reason: '词条没画好，字段取不到');

    await tester.ensureVisible(key('last-next'));
    await tester.tap(key('last-next'));
    await tester.pumpAndSettle();
    expect(ranges.single.last, 3);
    expect(lookups.length, 1, reason: '词没变就不重查');

    ready();
    await tester.pumpAndSettle();
    await tester.tap(key('mine'));
    await tester.pumpAndSettle();
    expect(<int>[mined!.first, mined!.last], <int>[1, 3]);
    expect(closed, 1);
  });
}
