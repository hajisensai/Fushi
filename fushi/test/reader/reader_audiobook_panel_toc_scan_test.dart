// BUG-6295 回归：打开有声书面板的那一帧要算出目录每一项的音频起点。旧实现每个带锚点的
// 目录项各扫一遍全书 cue 并逐条解码、逐条换算坐标，长书直接超过 5 秒（Android ANR）。
// 这里数首帧读了多少次 cue：不管目录多长，全书 cue 只过一遍。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/reader/reader_audiobook_panel.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show StudyOffset;
import 'package:material_ui/material_ui.dart';

int _fragmentReads = 0;

class _CountingCue extends AudioCue {
  _CountingCue(this._fragment);
  final String _fragment;

  @override
  String get textFragmentId {
    _fragmentReads++;
    return _fragment;
  }
}

void main() {
  setUpAll(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('首帧对全书 cue 只解码、只换算一遍，与目录项数无关', (tester) async {
    const int sections = 10;
    const int cuesPerSection = 1000;
    const int anchorsPerSection = 12;
    const int cueCount = sections * cuesPerSection;
    // TTS 朗读形态：每句一个音频文件。
    final List<AudioCue> cues = <AudioCue>[
      for (int i = 0; i < cueCount; i++)
        _CountingCue(
            SubtitleRematchCodec.encodeHit(
              sectionIndex: i ~/ cuesPerSection,
              normCharStart: (i % cuesPerSection) * 10,
              normCharEnd: (i % cuesPerSection) * 10 + 10,
            ),
          )
          ..bookKey = 'b'
          ..chapterHref = 'c'
          ..sentenceIndex = i
          ..text = 't'
          ..startMs = 0
          ..endMs = 1000
          ..audioFileIndex = i,
    ];
    final List<TtuTocEntry> toc = <TtuTocEntry>[
      for (int s = 0; s < sections; s++)
        for (int a = 0; a < anchorsPerSection; a++)
          TtuTocEntry(
            index: s,
            label: 'S$s A$a',
            fragment: 'a$a',
            anchorCharOffset: a * 500,
          ),
    ];
    final AudiobookPlayerController controller = AudiobookPlayerController();
    addTearDown(controller.dispose);
    controller.setAllBookCues(cues);
    int conversions = 0;
    _fragmentReads = 0;

    Widget host() => MaterialApp(
      home: Scaffold(
        body: ReaderAudiobookPanel(
          controller: controller,
          toc: toc,
          currentSection: 0,
          currentCharOffset: 0,
          cueStudyOffset: (SubtitleRematchFragment f) {
            conversions++;
            return StudyOffset(f.normCharStart);
          },
          onJumpSection: (_, __) async {},
          title: 'Book',
          chapterLabel: null,
          coverPath: null,
        ),
      ),
    );
    await tester.pumpWidget(host());
    expect(_fragmentReads, lessThanOrEqualTo(cueCount));
    expect(conversions, lessThanOrEqualTo(cueCount));

    // 之后的秒级 tick 与整棵重建都不再碰 cue。
    final int readsAfterFirstFrame = _fragmentReads;
    final int conversionsAfterFirstFrame = conversions;
    await tester.pumpWidget(host());
    await tester.pump(const Duration(seconds: 1));
    expect(_fragmentReads, readsAfterFirstFrame);
    expect(conversions, conversionsAfterFirstFrame);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
