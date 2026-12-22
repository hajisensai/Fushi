// 拍板台 niQk_Ns4OV：音乐歌词进通用字幕工作台（音乐工具集 + 对时结果逐行微调）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_edit_export.dart';
import 'package:fushi_engine/media/video/subtitle/srt_writer.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_studio_page.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart';
import 'package:material_ui/material_ui.dart';

AudioCue _cue(int i, int startMs, int endMs, String text) => AudioCue()
  ..bookKey = 'track'
  ..chapterHref = ''
  ..sentenceIndex = i
  ..textFragmentId = ''
  ..text = text
  ..startMs = startMs
  ..endMs = endMs
  ..audioFileIndex = 0;

void main() {
  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<List<String>> pump(
    WidgetTester tester, {
    Future<void> Function()? syncPlainText,
    bool Function()? canSyncPlainText,
    bool fineTune = true,
    bool Function()? canSetCueStart,
    bool setEnd = false,
    bool Function()? canSetCueEnd,
    VideoSubtitleStudioTask? task,
  }) async {
    tester.view
      ..physicalSize = const Size(1200, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ValueNotifier<int> pos = ValueNotifier<int>(4200);
    final List<String> calls = <String>[];
    final List<AudioCue> lines = <AudioCue>[
      _cue(0, 1000, 3000, 'きみのなまえをよんだ'),
      _cue(1, 4000, 6000, 'とおいそらのしたで'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey<String>('open'),
                onPressed: () => openVideoSubtitleStudioPage(
                  context: context,
                  initialTask: task,
                  reference: VideoSubtitleStudioReference(
                    listenable: pos,
                    primaryCues: () => lines,
                    secondaryCues: () => const <AudioCue>[],
                    primaryPositionMs: () => pos.value,
                    secondaryPositionMs: () => pos.value,
                    primaryLanguage: () => SubtitleContentLanguage.japanese,
                    jumpToCue: (AudioCue c) => calls.add('jump ${c.text}'),
                  ),
                  actions: VideoSubtitleStudioActions(
                    toolset: VideoSubtitleStudioToolset.music,
                    generate: () async => calls.add('generate'),
                    syncPlainText: syncPlainText,
                    canSyncPlainText: canSyncPlainText,
                    setCueStart: fineTune
                        ? (AudioCue c, int ms) async =>
                              calls.add('start ${c.sentenceIndex} $ms')
                        : null,
                    canSetCueStart: canSetCueStart,
                    setCueEnd: setEnd
                        ? (AudioCue c) async =>
                              calls.add('end ${c.sentenceIndex}')
                        : null,
                    canSetCueEnd: canSetCueEnd,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(byKey('open'));
    await tester.pumpAndSettle();
    return calls;
  }

  testWidgets(
    'music toolset offers the common editor, generation and plain-text sync',
    (WidgetTester tester) async {
      final List<String> calls = await pump(tester, syncPlainText: () async {});
      expect(byKey('video-subtitle-studio-sync-plain'), findsOneWidget);
      await tester.tap(find.text(t.video_subtitle_studio_task_source));
      await tester.pumpAndSettle();
      expect(byKey('video-subtitle-studio-generate'), findsOneWidget);
      await tester.tap(find.text(t.video_subtitle_studio_task_text));
      await tester.pumpAndSettle();
      expect(byKey('video-subtitle-studio-edit-export'), findsOneWidget);
      expect(byKey('video-subtitle-studio-split'), findsNothing);
      expect(byKey('video-subtitle-studio-retime'), findsNothing);
      expect(byKey('video-subtitle-studio-align'), findsNothing);
      expect(calls, isEmpty);
    },
  );

  testWidgets('music opens a frozen export draft in the shared editor', (
    WidgetTester tester,
  ) async {
    await pump(tester, task: VideoSubtitleStudioTask.text);
    await tester.tap(byKey('video-subtitle-studio-edit-export'));
    await tester.pumpAndSettle();
    expect(find.byType(SubtitleExportEditor), findsOneWidget);
    expect(byKey('subtitle-export-line-0'), findsOneWidget);
    expect(byKey('subtitle-export-line-1'), findsOneWidget);
  });

  testWidgets(
    'edit one simultaneous line, keep timing and draft after cancelled save',
    (WidgetTester tester) async {
      final List<String> exports = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: SubtitleExportEditor(
            lines: const <SrtBlock>[
              (startMs: 100, endMs: 1200, text: 'old'),
              (startMs: 100, endMs: 1200, text: 'old'),
            ],
            save: (BuildContext context, String text) async {
              exports.add(text);
              return false;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(byKey('subtitle-export-line-1'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).last, 'new');
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.dialog_ok));
      await tester.pumpAndSettle();
      await tester.tap(byKey('subtitle-export-save'));
      await tester.pumpAndSettle();
      expect(
        exports.single,
        '1\n00:00:00,100 --> 00:00:01,200\nold\n\n'
        '2\n00:00:00,100 --> 00:00:01,200\nnew\n\n',
      );
      expect(find.text('new'), findsOneWidget);
    },
  );

  testWidgets('plain-text sync runs its action', (WidgetTester tester) async {
    int runs = 0;
    await pump(tester, syncPlainText: () async => runs++);
    await tester.tap(byKey('video-subtitle-studio-sync-plain'));
    await tester.pumpAndSettle();
    expect(runs, 1);
  });

  testWidgets('without plain lyrics the sync tool is disabled', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.tap(byKey('video-subtitle-studio-sync-plain'));
    await tester.pumpAndSettle();
    // 没崩、也没别的动作：工具置灰。
    expect(byKey('video-subtitle-studio-sync-plain'), findsOneWidget);
  });

  testWidgets('plain-text sync follows the current lyrics, not the ones at '
      'open time', (WidgetTester tester) async {
    int runs = 0;
    bool plain = true;
    await pump(
      tester,
      syncPlainText: () async {
        runs++;
        plain = false; // 对完：当前歌词已有时间轴。
      },
      canSyncPlainText: () => plain,
    );
    await tester.tap(byKey('video-subtitle-studio-sync-plain'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('video-subtitle-studio-sync-plain'));
    await tester.pumpAndSettle();
    expect(runs, 1);
  });

  testWidgets('each line can be started at the playhead', (
    WidgetTester tester,
  ) async {
    final List<String> calls = await pump(tester);
    await tester.tap(byKey('video-subtitle-studio-set-start'));
    await tester.pumpAndSettle();
    expect(calls, <String>['start 1 4200']);
  });

  // 反馈 N1s4veFrjT：逐句表格把这一句的终点设到播放头。
  testWidgets('per-line set-end button hands the line to setCueEnd', (
    WidgetTester tester,
  ) async {
    final List<String> calls = await pump(tester, setEnd: true);
    await tester.tap(byKey('video-subtitle-studio-row-0'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('video-subtitle-studio-set-end'));
    await tester.pumpAndSettle();
    expect(calls, <String>['jump きみのなまえをよんだ', 'end 0']);
  });

  testWidgets('no set-end button unless the track can change line ends', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    expect(byKey('video-subtitle-studio-set-end'), findsNothing);
    await pump(tester, setEnd: true, canSetCueEnd: () => false);
    expect(byKey('video-subtitle-studio-set-end'), findsNothing);
  });

  testWidgets('no per-line button when the track cannot be fine-tuned', (
    WidgetTester tester,
  ) async {
    await pump(tester, fineTune: false);
    expect(byKey('video-subtitle-studio-set-start'), findsNothing);
    await pump(tester, canSetCueStart: () => false);
    expect(byKey('video-subtitle-studio-set-start'), findsNothing);
  });

  testWidgets('the video toolset keeps its tools and has no per-line button', (
    WidgetTester tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1200, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ValueNotifier<int> pos = ValueNotifier<int>(0);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: FilledButton(
              key: const ValueKey<String>('open'),
              onPressed: () => openVideoSubtitleStudioPage(
                context: context,
                reference: VideoSubtitleStudioReference(
                  listenable: pos,
                  primaryCues: () => <AudioCue>[_cue(0, 0, 1000, 'あ')],
                  secondaryCues: () => const <AudioCue>[],
                  primaryPositionMs: () => pos.value,
                  secondaryPositionMs: () => pos.value,
                  primaryLanguage: () => SubtitleContentLanguage.japanese,
                ),
                actions: const VideoSubtitleStudioActions(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(byKey('open'));
    await tester.pumpAndSettle();
    expect(byKey('video-subtitle-studio-retime'), findsOneWidget);
    expect(byKey('video-subtitle-studio-sync-plain'), findsNothing);
    expect(byKey('video-subtitle-studio-set-start'), findsNothing);
  });
}
