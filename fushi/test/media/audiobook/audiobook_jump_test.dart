import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/reader/reader_audiobook_list.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_audio/fushi_audio.dart';

class _JumpController extends AudiobookPlayerController {
  int? timeMs;
  AudioCue? target;
  bool reveal = false;

  @override
  Future<void> seekGlobalMs(
    int globalMs, {
    JumpSource jumpSource = JumpSource.progressBar,
    bool automatic = false,
  }) async {
    expect(jumpSource, JumpSource.positionJump);
    timeMs = globalMs;
  }

  @override
  Future<void> skipToCue(
    AudioCue cue, {
    bool callerPositionsReader = false,
    bool revealReader = false,
    JumpSource jumpSource = JumpSource.cue,
    bool automatic = false,
  }) async {
    target = cue;
    reveal = revealReader;
  }
}

AudioCue _line(int file) => AudioCue()
  ..bookKey = 'book'
  ..chapterHref = 'chapter$file'
  ..sentenceIndex = 0
  ..textFragmentId = 'line$file'
  ..text = 'Line $file'
  ..startMs = 0
  ..endMs = 60000
  ..audioFileIndex = file;

void main() {
  setUpAll(() => LocaleSettings.setLocale(AppLocale.zhCn));

  test('按整书时间支持累计秒、累计分钟、小时和全角冒号', () {
    const Duration total = Duration(hours: 2);
    for (final String value in <String>['3723', '62:03', ' 1：02：03 ']) {
      expect(audiobookJumpMs(value, total), 3723000);
    }
    expect(audiobookJumpMs('2:00:00', total), 7200000);
    expect(audiobookJumpMs('0', total), 0);
    expect(audiobookJumpMs('0', Duration.zero), isNull);
    for (final String value in <String>[
      '',
      '-1',
      '1::2',
      '1:60',
      '0:60:01',
      '2:00:01',
      '99:99:99',
      '1:02:03:04',
      '9223372036854775807',
      '0x10',
    ]) {
      expect(audiobookJumpMs(value, total), isNull, reason: value);
    }
  });

  testWidgets('播放条按全书时间跳转，同时间戳的两轨字幕点第二轨不丢身份', (WidgetTester tester) async {
    final _JumpController controller = _JumpController();
    addTearDown(controller.dispose);
    final List<AudioCue> cues = <AudioCue>[_line(0), _line(1)];
    controller.setAllBookCues(cues);
    controller.setChapterCues(<AudioCue>[cues.first]);
    int opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: <Widget>[
              AudiobookPlayBar(
                controller: controller,
                onOpenSettings: () {},
                onOpenCueList: () => opened++,
              ),
              Expanded(
                child: ReaderAudiobookList(
                  tab: ReaderAudiobookListTab.cues,
                  controller: controller,
                  onCue: (AudioCue cue) =>
                      unawaited(jumpToAudiobookCue(controller, cue)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey<String>('audiobook_jump_time')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '1:05');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.timeMs, 65000);

    await tester.tap(find.byKey(const ValueKey<String>('audiobook_jump_cues')));
    await tester.pumpAndSettle();
    expect(opened, 1, reason: '字幕列表由宿主打开，条上不再弹对话框');
    expect(find.text('1:00'), findsOneWidget);
    await tester.tap(find.text('Line 1'));
    await tester.pumpAndSettle();
    expect(controller.target, same(cues.last));
    expect(controller.reveal, isTrue);
    expect(tester.takeException(), isNull);

    // 列表关掉的那一拍控制器换了书：旧句不再属于它，不跳。
    controller.target = null;
    controller.setAllBookCues(<AudioCue>[_line(0)]);
    await jumpToAudiobookCue(controller, cues.last);
    expect(controller.target, isNull);
  });

  testWidgets('宿主没给字幕列表入口时条上没有那颗键', (WidgetTester tester) async {
    final _JumpController controller = _JumpController();
    addTearDown(controller.dispose);
    controller.setAllBookCues(<AudioCue>[_line(0)]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudiobookPlayBar(controller: controller, onOpenSettings: () {}),
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('audiobook_jump_cues')),
      findsNothing,
    );
  });
}
