import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/srt_book_reimport_dialog.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

/// 字幕书重新导入对话框：追加音频与面板转录产物的接线（拍板台 hbULXanwYA）。
void main() {
  late FushiDatabase db;
  late SrtBookRepository repo;
  late Directory docs;
  late Directory work;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SrtBookRepository(db);
    docs = Directory.systemTemp.createTempSync('srt_dialog_docs');
    work = Directory.systemTemp.createTempSync('srt_dialog_work');
    AudiobookStorage.documentsRootResolver = () async => docs;
    AudiobookStorage.audioDurationProbeMs = (String _) async => 10000;
  });

  tearDown(() async {
    AudiobookStorage.documentsRootResolver = null;
    AudiobookStorage.audioDurationProbeMs = null;
    await db.close();
    docs.deleteSync(recursive: true);
    work.deleteSync(recursive: true);
  });

  String file(String name, String content) =>
      (File(p.join(work.path, name))..writeAsStringSync(content)).path;

  String srt(String name, String text) =>
      file(name, '1\n00:00:01,000 --> 00:00:02,000\n$text\n');

  Future<SrtBook> seed() async {
    await repo.save(
      SrtBook()
        ..uid = 'u'
        ..title = 'Demo'
        ..srtPath = srt('one.srt', 'a')
        ..bookKey = ''
        ..importedAt = 1
        ..audioPaths = <String>[file('one.mp3', '1')],
    );
    await repo.saveCues(
      uid: 'u',
      cues: <AudioCue>[
        AudioCue()
          ..bookKey = 'u'
          ..chapterHref = SrtParser.defaultChapter
          ..sentenceIndex = 0
          ..textFragmentId = ''
          ..text = 'a'
          ..startMs = 1000
          ..endMs = 2000
          ..audioFileIndex = 0,
      ],
    );
    return (await repo.findByUid('u'))!;
  }

  Future<List<int>> pump(WidgetTester tester, {String? transcript}) async {
    final SrtBook book = (await tester.runAsync(seed))!;
    // 停播那一刻库里有几句：写入必须排在它后面。
    final List<int> cuesWhenStopped = <int>[];
    await tester.pumpWidget(
      ProviderScope(
        child: TranslationProvider(
          child: MaterialApp(
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(
              body: SrtBookReimportDialog(
                book: book,
                db: db,
                repo: repo,
                initialTranscriptPath: transcript,
                stopPlayback: () async =>
                    cuesWhenStopped.add((await repo.cuesFor('u')).length),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => stateOf(tester).serverBindingLoaded);
    await tester.pump();
    return cuesWhenStopped;
  }

  testWidgets('追加：没有字幕不写；给了新增那段的字幕，停播之后接在后面', (WidgetTester tester) async {
    final List<int> stopped = await pump(tester);
    expect(find.text(t.srt_book_append_audio), findsOneWidget);
    expect(find.text(t.srt_book_append_hint), findsNothing);

    final SrtBookReimportDialogState state = stateOf(tester);
    state.debugUseAudio(<String>[file('two.mp3', '2')], append: true);
    await tester.pump();
    expect(find.text(t.srt_book_append_hint), findsOneWidget);
    expect(
      find.text(t.srt_book_append_selected(existing: 1, added: 1)),
      findsOneWidget,
    );

    await tester.runAsync(state.debugImport);
    expect(stopped, isEmpty);
    expect(await tester.runAsync(() => repo.cuesFor('u')), hasLength(1));

    state.debugUseSubtitle(srt('two.srt', 'b'));
    await tester.runAsync(state.debugImport);
    expect(stopped, <int>[1]);
    final List<AudioCue> cues = (await tester.runAsync(
      () => repo.cuesFor('u'),
    ))!;
    expect(
      <(int, int, String)>[
        for (final AudioCue c in cues) (c.audioFileIndex, c.startMs, c.text),
      ],
      <(int, int, String)>[(0, 1000, 'a'), (1, 1000, 'b')],
    );
  });

  testWidgets('面板转录好的字幕直接带进来；换了音频它就作废', (WidgetTester tester) async {
    await pump(tester, transcript: srt('asr.srt', 'x'));
    expect(find.text(t.audiobook_transcribe_result_name), findsOneWidget);
    stateOf(
      tester,
    ).debugUseAudio(<String>[file('new.mp3', '3')], append: false);
    await tester.pump();
    expect(find.text(t.audiobook_transcribe_result_name), findsNothing);
  });
}

SrtBookReimportDialogState stateOf(WidgetTester tester) =>
    tester.state(find.byType(SrtBookReimportDialog));
