// 反馈 E1pq561P2q：字幕工作台（生成 / 拆分双语 / 逐句对轴 / 参考面板）。
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_edit_export.dart'
    show subtitleTimelineToSrt;
import 'package:fushi/src/media/video/subtitle/video_subtitle_studio_page.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart';
import 'package:material_ui/material_ui.dart';

AudioCue _cue(int startMs, int endMs, String text) => AudioCue()
  ..bookKey = 'b'
  ..chapterHref = ''
  ..sentenceIndex = 0
  ..textFragmentId = ''
  ..text = text
  ..startMs = startMs
  ..endMs = endMs
  ..audioFileIndex = 0;

final List<AudioCue> _primary = <AudioCue>[
  for (int i = 0; i < 8; i++) _cue(i * 2000, i * 2000 + 1500, '日本語$i'),
];

final List<AudioCue> _secondary = <AudioCue>[
  for (int i = 0; i < 8; i++) _cue(i * 2000, i * 2000 + 1500, 'English $i'),
];

void main() {
  group('videoSubtitleStudioTable', () {
    test('lists the whole track with the overlapping other-language line', () {
      final List<VideoSubtitleStudioRow> rows = videoSubtitleStudioTable(
        primary: _primary,
        secondary: _secondary,
        secondaryShiftMs: 0,
      );
      expect(rows.map((VideoSubtitleStudioRow r) => r.cue.text), <String>[
        for (int i = 0; i < 8; i++) '日本語$i',
      ]);
      expect(rows[3].secondaryText, 'English 3');
    });

    test('without a secondary track no row has other-language text', () {
      final List<VideoSubtitleStudioRow> rows = videoSubtitleStudioTable(
        primary: _primary,
        secondary: const <AudioCue>[],
        secondaryShiftMs: 0,
      );
      expect(
        rows.every((VideoSubtitleStudioRow r) => r.secondaryText == null),
        isTrue,
      );
    });

    test('secondary window follows each track\'s own delay', () {
      // 副字幕轴比主字幕晚 2 s（两条轨调轴不同）：主句 3 对上副字幕里的 English 4。
      final List<VideoSubtitleStudioRow> rows = videoSubtitleStudioTable(
        primary: _primary,
        secondary: _secondary,
        secondaryShiftMs: 2000,
      );
      expect(rows[3].secondaryText, 'English 4');
    });

    test(
      'render-only and empty cues are skipped; empty track gives no rows',
      () {
        expect(
          videoSubtitleStudioTable(
            primary: <AudioCue>[_cue(0, 1000, '   ')],
            secondary: const <AudioCue>[],
            secondaryShiftMs: 0,
          ),
          isEmpty,
        );
      },
    );
  });

  group('videoSubtitleStudioAnchorIndex', () {
    final List<VideoSubtitleStudioRow> rows = videoSubtitleStudioTable(
      primary: _primary,
      secondary: const <AudioCue>[],
      secondaryShiftMs: 0,
    );

    test('is the last line starting at or before the playhead', () {
      expect(videoSubtitleStudioAnchorIndex(rows, 6500), 3);
      expect(videoSubtitleStudioAnchorIndex(rows, 6000), 3);
      expect(videoSubtitleStudioAnchorIndex(rows, 5999), 2);
      expect(videoSubtitleStudioAnchorIndex(rows, 999999), 7);
    });

    test('before the first line it is the first line; empty table is null', () {
      expect(videoSubtitleStudioAnchorIndex(rows, -100), 0);
      expect(
        videoSubtitleStudioAnchorIndex(const <VideoSubtitleStudioRow>[], 0),
        isNull,
      );
    });

    test('in a gap between lines nothing is current', () {
      expect(videoSubtitleStudioRowIsCurrent(rows[3], 6500), isTrue);
      // 7800 落在第 3 句（6000–7500）之后、第 4 句（8000）之前。
      expect(videoSubtitleStudioAnchorIndex(rows, 7800), 3);
      expect(
        rows.any(
          (VideoSubtitleStudioRow r) =>
              videoSubtitleStudioRowIsCurrent(r, 7800),
        ),
        isFalse,
      );
    });
  });

  group('videoSubtitleStudioEvidenceTrack', () {
    test('cues land on video time with the track delay; language is detected '
        'from the text', () {
      final SubtitleEvidenceTrack track = videoSubtitleStudioEvidenceTrack(
        cues: _secondary,
        delayMs: -500,
        label: 'player-secondary',
      )!;
      expect(track.label, 'player-secondary');
      expect(track.language, 'en');
      expect(track.kind, SubtitleEvidenceKind.text);
      expect(track.cues, hasLength(8));
      expect(track.cues[1].startMs, 1500);
      expect(track.cues[1].endMs, 3000);
      expect(track.cues[1].text, 'English 1');
    });

    test('empty lines are dropped, lines are sorted, and a track whose '
        'language cannot be told is not handed over', () {
      final SubtitleEvidenceTrack track = videoSubtitleStudioEvidenceTrack(
        cues: <AudioCue>[
          _cue(4000, 5000, 'second line of the track'),
          _cue(2000, 3000, '   '),
          _cue(0, 1000, 'first line of the track'),
          _cue(6000, 6000, 'zero length'),
        ],
        delayMs: 0,
        label: 'x',
      )!;
      expect(track.cues.map((SubtitleEvidenceCue c) => c.text), <String>[
        'first line of the track',
        'second line of the track',
      ]);
      expect(
        videoSubtitleStudioEvidenceTrack(
          cues: <AudioCue>[_cue(0, 1000, '…')],
          delayMs: 0,
          label: 'x',
        ),
        isNull,
      );
      expect(
        videoSubtitleStudioEvidenceTrack(
          cues: const <AudioCue>[],
          delayMs: 0,
          label: 'x',
        ),
        isNull,
      );
    });
  });

  test('videoSubtitleStudioTimecode', () {
    expect(videoSubtitleStudioTimecode(65000), '1:05.00');
    expect(videoSubtitleStudioTimecode(65432), '1:05.43');
    expect(videoSubtitleStudioTimecode(3723450), '1:02:03.45');
    expect(videoSubtitleStudioTimecode(-5), '0:00.00');
  });

  group('VideoSubtitleStudioPage', () {
    Finder byKey(String key) => find.byKey(ValueKey<String>(key));

    Future<List<String>> pump(
      WidgetTester tester, {
      required SubtitleContentLanguage language,
      List<AudioCue>? primary,
      List<AudioCue>? secondary,
      bool withRetime = true,
      ValueNotifier<int>? position,
      VideoSubtitleStudioAiReference? ai,
      WidgetBuilder? generatePanel,
      ValueNotifier<VideoSubtitleStudioNotice?>? notice,
      Future<void> Function()? split,
      VideoSubtitleStudioTask? task,
      Size size = const Size(1200, 1000),
      List<AudioCue> Function()? primaryNow,
      VideoSubtitleStudioPlayback Function(List<String> calls)? playback,
    }) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ValueNotifier<int> pos = position ?? ValueNotifier<int>(6500);
      final List<String> calls = <String>[];
      final List<AudioCue> pri = primary ?? _primary;
      final List<AudioCue> sec = secondary ?? _secondary;
      await tester.pumpWidget(
        MaterialApp(
          // 每次 pump 都是一棵新 app：同一个测试里第二次 pump 时，不换 key 的话
          // MaterialApp 原地复用，上一次打开的工作台路由还开着，「open」点到的是
          // 那张旧工作台（旧语言、旧回调），新参数的工作台根本没打开。
          key: UniqueKey(),
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: FilledButton(
                  key: const ValueKey<String>('open'),
                  onPressed: () => openVideoSubtitleStudioPage(
                    context: context,
                    initialTask: task,
                    playback: playback?.call(calls),
                    reference: VideoSubtitleStudioReference(
                      listenable: pos,
                      primaryCues: primaryNow ?? () => pri,
                      secondaryCues: () => sec,
                      primaryPositionMs: () => pos.value,
                      secondaryPositionMs: () => pos.value,
                      primaryLanguage: () => language,
                      captureFrame: () async => null,
                      jumpToCue: (AudioCue c) => calls.add('jump ${c.text}'),
                      notice: notice == null ? null : () => notice.value,
                      noticeListenable: notice,
                    ),
                    actions: VideoSubtitleStudioActions(
                      generate: () async => calls.add('generate'),
                      generatePanel: generatePanel,
                      splitBilingual: split ?? () async => calls.add('split'),
                      retime: withRetime
                          ? () async => calls.add('retime')
                          : null,
                      alignEmbedded: () async => calls.add('align'),
                      searchOnline: () async => calls.add('search'),
                      importFile: () async => calls.add('import'),
                      timingPanel: (BuildContext context) =>
                          const Text('timing panel'),
                      alignToCue: (AudioCue c) async =>
                          calls.add('here ${c.text}'),
                      editCue:
                          (
                            AudioCue c, {
                            String? text,
                            int? startMs,
                            int? endMs,
                          }) async => calls.add(
                            'edit ${c.text}'
                            '${text == null ? '' : ' text=$text'}'
                            '${startMs == null ? '' : ' start=$startMs'}'
                            '${endMs == null ? '' : ' end=$endMs'}',
                          ),
                      restoreCue: (AudioCue c) async =>
                          calls.add('restore ${c.text}'),
                      exportCopy: (BuildContext context) async =>
                          calls.add('export'),
                    ),
                    aiReference: ai,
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

    testWidgets('without an AI pipeline the "given to the AI" section is not '
        'shown', (WidgetTester tester) async {
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
      );
      expect(byKey('video-subtitle-studio-ai-frames'), findsNothing);
      expect(byKey('video-subtitle-studio-ai-subtitles'), findsNothing);
    });

    testWidgets('the frames switch reads and writes the shared setting', (
      WidgetTester tester,
    ) async {
      bool frames = false;
      final List<bool> asked = <bool>[];
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
        ai: VideoSubtitleStudioAiReference(
          framesEnabled: () => frames,
          setFramesEnabled: (BuildContext context, bool value) async {
            asked.add(value);
            frames = value;
          },
          framesProblem: () => null,
        ),
      );
      Switch control() => tester.widget<Switch>(
        find.descendant(
          of: byKey('video-subtitle-studio-ai-frames-switch'),
          matching: find.byType(Switch),
        ),
      );
      expect(control().value, isFalse);
      await tester.ensureVisible(
        byKey('video-subtitle-studio-ai-frames-switch'),
      );
      await tester.tap(byKey('video-subtitle-studio-ai-frames-switch'));
      await tester.pumpAndSettle();
      expect(asked, <bool>[true]);
      expect(control().value, isTrue);
      // 说明这两样什么时候会被用到。
      expect(byKey('video-subtitle-studio-ai-scope'), findsOneWidget);
    });

    testWidgets('a declined consent leaves the frames switch off', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
        ai: VideoSubtitleStudioAiReference(
          framesEnabled: () => false,
          // 用户在说明弹窗里点了取消：实现不改值。
          setFramesEnabled: (BuildContext context, bool value) async {},
          framesProblem: () => null,
        ),
      );
      await tester.ensureVisible(
        byKey('video-subtitle-studio-ai-frames-switch'),
      );
      await tester.tap(byKey('video-subtitle-studio-ai-frames-switch'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Switch>(
              find.descendant(
                of: byKey('video-subtitle-studio-ai-frames-switch'),
                matching: find.byType(Switch),
              ),
            )
            .value,
        isFalse,
      );
    });

    testWidgets('says why frames cannot reach the AI; a non-local video locks '
        'the switch', (WidgetTester tester) async {
      String hint() => tester
          .widget<Text>(byKey('video-subtitle-studio-ai-frames-hint'))
          .data!;
      VideoSubtitleStudioAiReference ai(
        VideoSubtitleStudioFramesProblem? problem,
        List<bool> asked,
      ) => VideoSubtitleStudioAiReference(
        framesEnabled: () => true,
        setFramesEnabled: (BuildContext context, bool value) async =>
            asked.add(value),
        framesProblem: () => problem,
      );
      final List<bool> asked = <bool>[];
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
        ai: ai(null, asked),
      );
      final String normal = hint();

      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
        ai: ai(VideoSubtitleStudioFramesProblem.providerRejectsImages, asked),
      );
      final String rejects = hint();
      expect(rejects, isNot(normal));

      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
        ai: ai(VideoSubtitleStudioFramesProblem.noProvider, asked),
      );
      expect(hint(), isNot(normal));
      expect(hint(), isNot(rejects));

      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
        ai: ai(VideoSubtitleStudioFramesProblem.notLocalFile, asked),
      );
      expect(hint(), isNot(normal));
      await tester.ensureVisible(
        byKey('video-subtitle-studio-ai-frames-switch'),
      );
      await tester.tap(
        byKey('video-subtitle-studio-ai-frames-switch'),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(asked, isEmpty);
    });

    testWidgets('the other-language row names the secondary subtitle being '
        'handed over, or says what is used automatically', (
      WidgetTester tester,
    ) async {
      String hint() => tester
          .widget<Text>(byKey('video-subtitle-studio-ai-subtitles-hint'))
          .data!;
      VideoSubtitleStudioAiReference ai() => VideoSubtitleStudioAiReference(
        framesEnabled: () => false,
        setFramesEnabled: (BuildContext context, bool value) async {},
        framesProblem: () => null,
      );
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
        ai: ai(),
      );
      final String withSecondary = hint();
      expect(withSecondary, contains('English'));

      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        secondary: const <AudioCue>[],
        task: VideoSubtitleStudioTask.source,
        ai: ai(),
      );
      expect(hint(), isNot(withSecondary));
      expect(hint(), isNot(contains('English')));
    });

    testWidgets('reference shows the language and the whole track line by '
        'line with timecodes and the other-language subtitle', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        language: SubtitleContentLanguage.bilingualJaZh,
        size: const Size(1200, 1500),
      );
      expect(byKey('video-subtitle-studio-language'), findsOneWidget);
      expect(find.textContaining('中日双语'), findsOneWidget);
      // 全集都在表里，不再只有播放头前后两句。
      expect(find.text('日本語0'), findsOneWidget);
      expect(find.text('日本語3'), findsWidgets);
      expect(find.text('日本語7'), findsOneWidget);
      expect(find.text('English 3'), findsWidgets);
      expect(find.text('0:06.00'), findsOneWidget);
    });

    testWidgets('opens as a full page, not a dialog', (
      WidgetTester tester,
    ) async {
      await pump(tester, language: SubtitleContentLanguage.japanese);
      // 整页路由盖住了打开它的那一页。
      expect(byKey('open').hitTestable(), findsNothing);
      expect(find.byType(VideoSubtitleStudioPage), findsOneWidget);
    });

    testWidgets('the comparison follows the playhead live', (
      WidgetTester tester,
    ) async {
      // 300 句的长轨：表格只建可见的那几行，远处的句子要跟着播放头滚过去才出现。
      final List<AudioCue> long = <AudioCue>[
        for (int i = 0; i < 300; i++) _cue(i * 2000, i * 2000 + 1500, '長い$i'),
      ];
      final ValueNotifier<int> pos = ValueNotifier<int>(6500);
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        primary: long,
        secondary: const <AudioCue>[],
        position: pos,
      );
      expect(find.text('長い3'), findsWidgets);
      expect(find.text('長い250'), findsNothing);
      pos.value = 500500;
      await tester.pumpAndSettle();
      expect(find.text('長い250'), findsWidgets);
      expect(find.text('長い3'), findsNothing);
    });

    testWidgets('scrolling the table by hand stops following; the follow '
        'button brings it back', (WidgetTester tester) async {
      final List<AudioCue> long = <AudioCue>[
        for (int i = 0; i < 300; i++) _cue(i * 2000, i * 2000 + 1500, '長い$i'),
      ];
      final ValueNotifier<int> pos = ValueNotifier<int>(500500);
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        primary: long,
        secondary: const <AudioCue>[],
        position: pos,
      );
      // 打开就停在当前句上。
      expect(find.text('長い250'), findsWidgets);
      await tester.drag(
        byKey('video-subtitle-studio-table'),
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();
      pos.value = 6500;
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: byKey('video-subtitle-studio-table'),
          matching: find.text('長い3'),
        ),
        findsNothing,
      );

      await tester.tap(byKey('video-subtitle-studio-follow'));
      await tester.pumpAndSettle();
      expect(find.text('長い3'), findsWidgets);
    });

    testWidgets('turning off other-language subtitles hides them', (
      WidgetTester tester,
    ) async {
      await pump(tester, language: SubtitleContentLanguage.japanese);
      expect(find.text('English 3'), findsWidgets);
      await tester.tap(byKey('video-subtitle-studio-secondary'));
      await tester.pumpAndSettle();
      expect(find.text('English 3'), findsNothing);
      expect(find.text('日本語3'), findsWidgets);
    });

    testWidgets('without a secondary track there is no comparison toggle', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        secondary: const <AudioCue>[],
      );
      expect(byKey('video-subtitle-studio-secondary'), findsNothing);
    });

    testWidgets('opens on the problem the user has: no subtitles -> get some, '
        'otherwise fix the timing', (WidgetTester tester) async {
      List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.unknown,
        primary: const <AudioCue>[],
        secondary: const <AudioCue>[],
      );
      await tester.tap(byKey('video-subtitle-studio-search-online'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('video-subtitle-studio-import'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('video-subtitle-studio-generate'));
      await tester.pumpAndSettle();
      expect(calls, <String>['search', 'import', 'generate']);
      // 没有句子：没有可另存的东西。
      await tester.tap(
        byKey('video-subtitle-studio-export'),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(calls, hasLength(3));

      calls = await pump(tester, language: SubtitleContentLanguage.japanese);
      expect(find.text('timing panel'), findsOneWidget);
      expect(byKey('video-subtitle-studio-search-online'), findsNothing);
    });

    testWidgets('a picked line stays the target while playback moves on; '
        'following releases it', (WidgetTester tester) async {
      final ValueNotifier<int> pos = ValueNotifier<int>(6500);
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        position: pos,
      );
      await tester.tap(byKey('video-subtitle-studio-row-4'));
      await tester.pumpAndSettle();
      expect(calls, <String>['jump 日本語4']);
      calls.clear();

      pos.value = 2500;
      await tester.pumpAndSettle();
      await tester.tap(byKey('video-subtitle-studio-align-here'));
      await tester.pumpAndSettle();
      expect(calls, <String>['here 日本語4']);
      calls.clear();

      await tester.tap(byKey('video-subtitle-studio-follow'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('video-subtitle-studio-align-here'));
      await tester.pumpAndSettle();
      expect(calls, <String>['here 日本語1']);
    });

    testWidgets('an edited line is marked, shows its new text at once and can '
        'be restored', (WidgetTester tester) async {
      final ValueNotifier<int> pos = ValueNotifier<int>(6500);
      List<AudioCue> now = _primary;
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        position: pos,
        primaryNow: () => now,
      );
      expect(byKey('video-subtitle-studio-restore'), findsNothing);
      // 播放器只换中间那一条 cue：长度、首尾都没变，表格也必须跟着变。
      now = List<AudioCue>.of(_primary);
      now[3] = _cue(now[3].startMs, now[3].endMs, '直した')
        ..uneditedCue = _primary[3];
      pos.value = 6600;
      await tester.pumpAndSettle();
      expect(find.text('直した'), findsWidgets);
      expect(byKey('video-subtitle-studio-edited-3'), findsOneWidget);
      await tester.tap(byKey('video-subtitle-studio-restore'));
      await tester.pumpAndSettle();
      expect(calls, <String>['restore 直した']);
    });

    testWidgets('search narrows the table and keeps original line numbers', (
      WidgetTester tester,
    ) async {
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
      );
      await tester.tap(byKey('video-subtitle-studio-search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).first, '日本語7');
      await tester.pumpAndSettle();
      expect(byKey('video-subtitle-studio-row-7'), findsOneWidget);
      expect(byKey('video-subtitle-studio-row-3'), findsNothing);
      await tester.tap(byKey('video-subtitle-studio-row-7'));
      await tester.pumpAndSettle();
      expect(calls, <String>['jump 日本語7']);
    });

    testWidgets('plays in place: transport drives the host player', (
      WidgetTester tester,
    ) async {
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        playback: (List<String> calls) => VideoSubtitleStudioPlayback(
          picture: (BuildContext context) => const Text('live picture'),
          isPlaying: () => false,
          togglePlay: () async => calls.add('toggle'),
          positionMs: () => 6500,
          durationMs: () => 20000,
          seek: (int ms) async => calls.add('seek'),
          replayCue: (AudioCue c) async => calls.add('replay ${c.text}'),
        ),
      );
      expect(find.text('live picture'), findsOneWidget);
      for (final String key in <String>['play', 'replay', 'next', 'prev']) {
        await tester.tap(byKey('video-subtitle-studio-$key'));
        await tester.pumpAndSettle();
      }
      await tester.tap(byKey('video-subtitle-studio-seek'));
      await tester.pumpAndSettle();
      expect(calls, <String>[
        'toggle',
        'replay 日本語3',
        'jump 日本語4',
        'jump 日本語2',
        'seek',
      ]);
    });

    testWidgets('tapping a line jumps to it', (WidgetTester tester) async {
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
      );
      await tester.tap(find.text('日本語4'));
      await tester.pumpAndSettle();
      expect(calls, <String>['jump 日本語4']);
    });

    testWidgets('split is offered only for bilingual subtitles', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.text,
      );
      expect(byKey('video-subtitle-studio-split'), findsNothing);

      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.bilingualJaZh,
        task: VideoSubtitleStudioTask.text,
      );
      await tester.tap(byKey('video-subtitle-studio-split'));
      await tester.pumpAndSettle();
      expect(calls, <String>['split']);
      expect(byKey('video-subtitle-studio-split'), findsOneWidget);
    });

    testWidgets('a running tool shows progress, blocks the other tools and '
        'shows what the player reports', (WidgetTester tester) async {
      final Completer<void> running = Completer<void>();
      final ValueNotifier<VideoSubtitleStudioNotice?> notice =
          ValueNotifier<VideoSubtitleStudioNotice?>(null);
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.bilingualJaZh,
        task: VideoSubtitleStudioTask.text,
        notice: notice,
        split: () => running.future,
      );
      expect(byKey('video-subtitle-studio-busy'), findsNothing);
      await tester.tap(byKey('video-subtitle-studio-split'));
      await tester.pump();
      expect(byKey('video-subtitle-studio-busy'), findsOneWidget);
      // 跑着的时候别的动作点不动。
      await tester.tap(
        byKey('video-subtitle-studio-set-end'),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(calls, isEmpty);

      notice.value = const VideoSubtitleStudioNotice(
        message: 'split into 5 lines',
        severity: ToastSeverity.success,
      );
      await tester.pump();
      expect(find.text('split into 5 lines'), findsOneWidget);
      // 播放页的提示自己消失了，工作台仍留着最后一条。
      notice.value = null;
      running.complete();
      await tester.pumpAndSettle();
      expect(byKey('video-subtitle-studio-busy'), findsNothing);
      expect(find.text('split into 5 lines'), findsOneWidget);

      await tester.tap(byKey('video-subtitle-studio-set-end'));
      await tester.pumpAndSettle();
      expect(calls, <String>['edit 日本語3 end=6500']);
    });

    testWidgets('the generate panel keeps its state while another task is '
        'open', (WidgetTester tester) async {
      int built = 0;
      await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.source,
        generatePanel: (BuildContext context) =>
            _InitCounter(onInit: () => built++),
        ai: VideoSubtitleStudioAiReference(
          framesEnabled: () => false,
          setFramesEnabled: (BuildContext context, bool value) async {},
          framesProblem: () => null,
        ),
      );
      expect(byKey('video-subtitle-studio-generate-panel'), findsOneWidget);
      expect(byKey('video-subtitle-studio-generate'), findsNothing);
      expect(byKey('video-subtitle-studio-ai-frames'), findsNothing);
      // 三样 AI 参考都在面板里，不再另列一份；生成排在搜索 / 导入前面。
      expect(byKey('video-subtitle-studio-ai-subtitles'), findsNothing);
      expect(
        tester.getTopLeft(byKey('video-subtitle-studio-generate-panel')).dy,
        lessThan(
          tester.getTopLeft(byKey('video-subtitle-studio-search-online')).dy,
        ),
      );
      await tester.tap(find.text(t.video_subtitle_studio_task_timing));
      await tester.pumpAndSettle();
      expect(byKey('video-subtitle-studio-generate-panel'), findsNothing);
      await tester.tap(find.text(t.video_subtitle_studio_task_source));
      await tester.pumpAndSettle();
      expect(byKey('video-subtitle-studio-generate-panel'), findsOneWidget);
      expect(built, 1);
    });

    testWidgets('timing tools dispatch; unavailable ones do nothing', (
      WidgetTester tester,
    ) async {
      List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        withRetime: false,
      );
      await tester.tap(byKey('video-subtitle-studio-retime'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);

      calls = await pump(tester, language: SubtitleContentLanguage.japanese);
      await tester.tap(byKey('video-subtitle-studio-retime'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('video-subtitle-studio-align'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('video-subtitle-studio-export'));
      await tester.pumpAndSettle();
      expect(calls, <String>['retime', 'align', 'export']);
    });

    VideoSubtitleStudioPlayback player(
      List<String> calls,
      ValueNotifier<int> pos,
    ) => VideoSubtitleStudioPlayback(
      isPlaying: () => false,
      togglePlay: () async => calls.add('toggle'),
      positionMs: () => pos.value,
      durationMs: () => 20000,
      seek: (int ms) async => calls.add('seek $ms'),
      replayCue: (AudioCue c) async => calls.add('replay ${c.text}'),
    );

    testWidgets('hearing one edge stops at the end of that half second', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<int> pos = ValueNotifier<int>(6300);
      bool playing = false;
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.text,
        position: pos,
        playback: (List<String> calls) => VideoSubtitleStudioPlayback(
          isPlaying: () => playing,
          togglePlay: () async {
            playing = !playing;
            calls.add(playing ? 'play' : 'pause');
          },
          positionMs: () => pos.value,
          durationMs: () => 20000,
          // 宿主的位置在跳转发出那一刻就报目标。
          seek: (int ms) async {
            pos.value = ms;
            calls.add('seek');
          },
          replayCue: (AudioCue c) async {},
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.pump();
      expect(calls, <String>['seek', 'play']);
      final int from = pos.value;
      pos.value = from + 499;
      await tester.pump();
      expect(playing, isTrue);
      pos.value = from + 500;
      await tester.pump();
      expect(calls, <String>['seek', 'play', 'pause']);
      // 停过就结束：之后往下放不再被它按停。
      playing = true;
      pos.value = from + 900;
      await tester.pump();
      expect(playing, isTrue);
    });

    testWidgets('keys time the line: start, end and on to the next, replay', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<int> pos = ValueNotifier<int>(6300);
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.text,
        position: pos,
        playback: (List<String> calls) => player(calls, pos),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.pump();
      pos.value = 6900;
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(calls, <String>[
        'edit 日本語3 start=6300',
        'edit 日本語3 end=6900',
        // 打完终点已经在下一句上，播放头没动。
        'replay 日本語4',
        'toggle',
      ]);
      // 播放头还没到这一句的起点：终点设不过去，说明原因。
      calls.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.text(t.video_subtitle_list_end_before_start), findsOneWidget);
    });

    testWidgets('text is edited in place: Enter saves and moves on, Esc drops '
        'the edit, typing never triggers timing keys', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<int> pos = ValueNotifier<int>(6300);
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.text,
        position: pos,
        playback: (List<String> calls) => player(calls, pos),
      );
      final Finder field = find.descendant(
        of: byKey('video-subtitle-studio-line-text'),
        matching: find.byType(EditableText),
      );
      String shown() => tester.widget<EditableText>(field).controller.text;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
      await tester.enterText(field, '直した');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(calls, <String>['jump 日本語4', 'edit 日本語3 text=直した']);
      expect(shown(), '日本語4');
      calls.clear();

      await tester.enterText(field, 'やめる');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(shown(), '日本語4');
      expect(find.byType(VideoSubtitleStudioPage), findsOneWidget);
    });

    testWidgets('unsaved text goes with its own line when the subtitle is '
        'swapped or the page closes', (WidgetTester tester) async {
      List<AudioCue> shown = _primary;
      final ValueNotifier<int> pos = ValueNotifier<int>(6500);
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.text,
        position: pos,
        primaryNow: () => shown,
      );
      await tester.enterText(byKey('video-subtitle-studio-line-text'), '打到一半');
      expect(calls.where((String c) => c.startsWith('edit')), isEmpty);
      // 生成完成，播放器自动换上新字幕（同样有一句从 6000 开始）。
      shown = <AudioCue>[
        for (int i = 0; i < 8; i++)
          _cue(i * 2000, i * 2000 + 1500, 'generated $i'),
      ];
      pos.value = 6600;
      await tester.pumpAndSettle();
      expect(calls.where((String c) => c.startsWith('edit')), <String>[
        'edit 日本語3 text=打到一半',
      ]);
      // 新的一句里是新字幕自己的文字；没提交就关页面也不丢。
      await tester.enterText(byKey('video-subtitle-studio-line-text'), '又一半');
      Navigator.of(
        tester.element(byKey('video-subtitle-studio-line-text')),
      ).pop();
      await tester.pumpAndSettle();
      expect(
        calls.where((String c) => c.startsWith('edit')).last,
        'edit generated 3 text=又一半',
      );
    });

    testWidgets('restore drops text that was never committed', (
      WidgetTester tester,
    ) async {
      final AudioCue source = _cue(6000, 7500, '原文');
      final AudioCue edited = _cue(5800, 7500, '原文')..uneditedCue = source;
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.text,
        primary: <AudioCue>[edited],
      );
      await tester.enterText(byKey('video-subtitle-studio-line-text'), '打到一半');
      await tester.tap(byKey('video-subtitle-studio-restore'));
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(calls.where((String c) => !c.startsWith('jump')), <String>[
        'restore 原文',
      ]);
    });

    testWidgets('dragging an edge of the line on the timeline retimes it', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<int> pos = ValueNotifier<int>(6500);
      final List<String> calls = await pump(
        tester,
        language: SubtitleContentLanguage.japanese,
        task: VideoSubtitleStudioTask.text,
        position: pos,
        playback: (List<String> calls) => player(calls, pos),
      );
      final Rect strip = tester.getRect(byKey('video-subtitle-studio-strip'));
      // 打开时视图从 0 开始、12 秒宽。
      double x(int ms) => strip.left + ms / 12000 * strip.width;
      final TestGesture drag = await tester.startGesture(
        Offset(x(_primary[3].endMs), strip.center.dy),
      );
      await drag.moveTo(Offset(x(_primary[3].endMs - 300), strip.center.dy));
      await drag.moveTo(Offset(x(_primary[3].endMs - 500), strip.center.dy));
      await drag.moveTo(Offset(x(_primary[3].endMs - 700), strip.center.dy));
      await drag.up();
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));
      const String edited = 'edit 日本語3 start=6000 end=';
      expect(calls.single, startsWith(edited));
      expect(
        int.parse(calls.single.substring(edited.length)),
        closeTo(_primary[3].endMs - 700, 20),
      );
    });

    for (final Size size in const <Size>[
      Size(360, 720),
      Size(360, 440),
      Size(800, 360),
      Size(1400, 700),
    ]) {
      testWidgets('every task fits ${size.width}x${size.height}; the table is '
          'reachable', (WidgetTester tester) async {
        await pump(
          tester,
          language: SubtitleContentLanguage.bilingualJaZh,
          size: size,
          playback: (List<String> calls) => VideoSubtitleStudioPlayback(
            picture: (BuildContext context) => const SizedBox.expand(),
            isPlaying: () => true,
            togglePlay: () async {},
            positionMs: () => 6500,
            durationMs: () => 20000,
            seek: (int ms) async {},
            replayCue: (AudioCue c) async {},
          ),
        );
        for (final String label in <String>[
          t.video_subtitle_studio_task_source,
          t.video_subtitle_studio_task_timing,
          t.video_subtitle_studio_task_text,
        ]) {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: label);
        }
        expect(byKey('video-subtitle-studio-table'), findsOneWidget);
        expect(
          tester.getSize(byKey('video-subtitle-studio-table')).height,
          greaterThan(48),
        );
      });
    }
  });

  test('the exported copy carries edits and the overall shift', () {
    final AudioCue edited = _cue(1000, 2500, '直\n\nした')
      ..uneditedCue = _cue(1000, 2000, '元');
    expect(
      subtitleTimelineToSrt(<AudioCue>[
        _cue(0, 400, '消える'),
        _cue(300, 900, '端'),
        edited,
      ], shiftMs: -500),
      '1\n00:00:00,000 --> 00:00:00,400\n端\n\n'
      '2\n00:00:00,500 --> 00:00:02,000\n直\nした\n\n',
    );
  });
}

class _InitCounter extends StatefulWidget {
  const _InitCounter({required this.onInit});

  final VoidCallback onInit;

  @override
  State<_InitCounter> createState() => _InitCounterState();
}

class _InitCounterState extends State<_InitCounter> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => const Text('generate options');
}
