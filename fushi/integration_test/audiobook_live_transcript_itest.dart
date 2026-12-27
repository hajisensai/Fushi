import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/live_transcript.dart';
import 'package:fushi/src/media/audiobook/live_transcript_reader.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_silence.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_asr_core/asr_core.dart';

import 'helpers/focus_driver.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'live transcript follows real audio through starvation and final replacement',
    (WidgetTester tester) async {
      if (Platform.isWindows || Platform.isLinux) {
        JustAudioMediaKit.ensureInitialized();
      }
      final Directory dir = await Directory.systemTemp.createTemp('asr-reader');
      addTearDown(() => dir.delete(recursive: true));
      final File audio = File('${dir.path}/silence.wav');
      await audio.writeAsBytes(mangaSilenceWavBytes(30000));
      final List<AsrCue> partial = <AsrCue>[
        const AsrCue(audioFileIndex: 0, startMs: 0, endMs: 700, text: 'First'),
      ];
      final LiveTranscript source = LiveTranscript(
        <String>[audio.path],
        (int offset) async =>
            (offset: partial.length, cues: partial.sublist(offset)),
      )..update(1);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      unawaited(
        showLiveTranscript(tester.element(find.byType(SizedBox).first), source),
      );
      final Finder lines = find.byType(TranscriptLines);
      TranscriptLines view() => tester.widget<TranscriptLines>(lines);
      Future<void> until(bool Function() ready, String label) async {
        final Stopwatch clock = Stopwatch()..start();
        while (!ready() && clock.elapsed.inSeconds < 15) {
          await tester.pump(const Duration(milliseconds: 100));
          expect(find.text(t.audiobook_transcribe_preview_error), findsNothing);
        }
        expect(ready(), isTrue, reason: label);
      }

      await until(
        () =>
            lines.evaluate().isNotEmpty &&
            view().onSeek != null &&
            view().active == 0,
        'audio loaded',
      );
      final FocusDriver driver = FocusDriver(tester);
      final Finder play = find.byWidgetPredicate(
        (Widget w) => w is FushiIconButton && w.tooltip == t.play,
      );
      expect(await driver.focusWidget(play), isTrue);
      await driver.activate();
      await until(
        () => find.text(t.audiobook_transcribe_waiting).evaluate().isNotEmpty,
        'passed draft',
      );
      partial.add(
        const AsrCue(
          audioFileIndex: 0,
          startMs: 700,
          endMs: 30000,
          text: 'Second',
        ),
      );
      source.update(2);
      await until(() => view().active == 1, 'caught up');
      final File srt = File('${dir.path}/full.srt');
      await srt.writeAsString(
        '1\n00:00:00,000 --> 00:00:00,700\nOne\n\n2\n00:00:00,700 --> 00:00:30,000\nTwo\n',
      );
      source.finish(
        AsrTranscribeResult(
          srtPath: srt.path,
          segmentsPath: '',
          cueCount: 2,
          segmentCount: 2,
          totalMs: 30000,
          fileDurationsMs: const <int>[30000],
        ),
      );
      await until(
        () => find.text(t.audiobook_transcribe_final).evaluate().isNotEmpty,
        'final',
      );
      expect(view().active, 1);
      expect(view().cues[1].text, 'Two');
      // 键盘 / 手柄点句：焦点落到第一句，确认后从它的开头播。
      final Finder first = find.ancestor(
        of: find.text('One'),
        matching: find.byType(FushiListItem),
      );
      expect(await driver.focusWidget(first), isTrue);
      await driver.activate();
      await until(() => view().active == 0, 'jumped to the focused line');
      final Finder close = find.byWidgetPredicate(
        (Widget w) => w is FushiIconButton && w.tooltip == t.dialog_close,
      );
      expect(await driver.focusWidget(close), isTrue);
      await driver.activate();
      await until(() => lines.evaluate().isEmpty, 'closed');
    },
  );
}
