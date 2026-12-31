import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/srt_book_append.dart';
import 'package:fushi_engine/media/audiobook/srt_book_reimport.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 给字幕书追加一段音频（拍板台 hbULXanwYA）。
void main() {
  late FushiDatabase db;
  late SrtBookRepository repo;
  late Directory docs;
  late Directory work;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SrtBookRepository(db);
    docs = Directory.systemTemp.createTempSync('srt_append_docs');
    work = Directory.systemTemp.createTempSync('srt_append_work');
    AudiobookStorage.documentsRootResolver = () async => docs;
    // 时长写在文件名里：`a_10000.mp3` = 10 秒；探不出的叫 `bad.mp3`。
    AudiobookStorage.audioDurationProbeMs = (String path) async =>
        int.tryParse(
          RegExp(r'_(\d+)').firstMatch(p.basename(path))?.group(1) ?? '',
        ) ??
        0;
  });

  tearDown(() async {
    AudiobookStorage.documentsRootResolver = null;
    AudiobookStorage.audioDurationProbeMs = null;
    await db.close();
    docs.deleteSync(recursive: true);
    work.deleteSync(recursive: true);
  });

  String audio(String name) {
    final File f = File(p.join(work.path, name))
      ..writeAsStringSync('audio:$name');
    return f.path;
  }

  String srt(String name, List<(int startSec, String text)> lines) {
    String at(int s) => '00:00:${'$s'.padLeft(2, '0')},000';
    final File f = File(p.join(work.path, name))
      ..writeAsStringSync(
        <String>[
          for (int i = 0; i < lines.length; i++)
            '${i + 1}\n${at(lines[i].$1)} --> ${at(lines[i].$1 + 1)}\n'
                '${lines[i].$2}\n',
        ].join('\n'),
      );
    return f.path;
  }

  AudioCue cue(int file, int startMs, String text) => AudioCue()
    ..bookKey = 'u'
    ..chapterHref = SrtParser.defaultChapter
    ..sentenceIndex = 0
    ..textFragmentId = ''
    ..text = text
    ..startMs = startMs
    ..endMs = startMs + 500
    ..audioFileIndex = file;

  List<(int, int, String)> placed(List<AudioCue> cues) => <(int, int, String)>[
    for (final AudioCue c in cues) (c.audioFileIndex, c.startMs, c.text),
  ];

  /// 第一段：一个引用在原处的音频 + 两句字幕，听到第 3 秒。
  Future<String> seed({String name = 'one_10000.mp3'}) async {
    final String first = audio(name);
    await repo.save(
      SrtBook()
        ..uid = 'u'
        ..title = 'Demo'
        ..srtPath = srt('one.srt', <(int, String)>[(1, 'a'), (3, 'b')])
        ..bookKey = ''
        ..importedAt = 1
        ..audioPaths = <String>[first],
    );
    await repo.saveCues(
      uid: 'u',
      cues: <AudioCue>[cue(0, 1000, 'a'), cue(0, 3000, 'b')],
    );
    await AudiobookRepository(
      db,
    ).updatePositionMs(bookKey: 'u', positionMs: 3100);
    return first;
  }

  Future<SrtBookReimportOutcome> append(
    List<String> audioPaths,
    String subtitle,
  ) => appendToSrtBook(
    db: db,
    repo: repo,
    uid: 'u',
    audioPaths: audioPaths,
    subtitlePath: subtitle,
  );

  test('新那段接在后面：旧字幕、旧音频位置与听书进度都不动，再追加一段也接得上', () async {
    final String first = await seed();
    final SrtBookReimportOutcome outcome = await append(<String>[
      audio('two_5000.mp3'),
      audio('three_5000.mp3'),
    ], srt('two.srt', <(int, String)>[(0, 'c'), (6, 'd')]));

    expect(outcome.cuesNotSplit, isNull);
    expect(placed(await repo.cuesFor('u')), <(int, int, String)>[
      (0, 1000, 'a'),
      (0, 3000, 'b'),
      (1, 0, 'c'),
      (2, 1000, 'd'),
    ]);
    SrtBook book = (await repo.findByUid('u'))!;
    expect(book.audioPaths, hasLength(3));
    expect(book.audioPaths!.first, first, reason: '引用导入的旧音频留在原处');
    expect(
      p.isWithin(docs.path, book.audioPaths![1]),
      isTrue,
      reason: '新音频照常复制进持久目录',
    );
    expect(await AudiobookRepository(db).readPositionMs('u'), 3100);

    await append(<String>[
      audio('four_5000.mp3'),
    ], srt('four.srt', <(int, String)>[(2, 'e')]));
    book = (await repo.findByUid('u'))!;
    expect(book.audioPaths, hasLength(4));
    expect(placed(await repo.cuesFor('u')).last, (3, 2000, 'e'));
    // 持久目录里那份字幕就是整本的：换音频 / 收包重新解析它不会丢掉追加的段。
    final List<AudioCue> whole = SrtParser.parseString(
      content: File(book.srtPath).readAsStringSync(),
      bookKey: 'u',
    );
    expect(whole.map((AudioCue c) => c.text), <String>[
      'a',
      'b',
      'c',
      'd',
      'e',
    ]);
    expect(whole.last.startMs, 22000);
  });

  Future<void> expectRefused(
    Future<Object?> Function() run,
    Matcher error,
  ) async {
    final SrtBook before = (await repo.findByUid('u'))!;
    await expectLater(run, throwsA(error));
    final SrtBook after = (await repo.findByUid('u'))!;
    expect(after.srtPath, before.srtPath);
    expect(after.audioPaths, before.audioPaths);
    expect(await repo.cuesFor('u'), hasLength(2));
  }

  Matcher refusal(SrtBookAppendRefusal reason, [List<String>? files]) =>
      isA<SrtBookAppendException>()
          .having((SrtBookAppendException e) => e.reason, 'reason', reason)
          .having(
            (SrtBookAppendException e) => e.fileNames,
            'fileNames',
            files ?? isEmpty,
          );

  test('接不上就整次拒绝：缺文件、探不出时长、字幕是空的', () async {
    final String first = await seed();
    final String two = audio('two_5000.mp3');
    final String two2 = srt('two.srt', <(int, String)>[(0, 'c')]);
    final File empty = File(p.join(work.path, 'empty.srt'))
      ..writeAsStringSync('');
    await expectRefused(
      () => append(<String>[two], empty.path),
      isA<SrtBookReimportEmptyCuesException>(),
    );
    File(first).deleteSync();
    await expectRefused(
      () => append(<String>[two], two2),
      refusal(SrtBookAppendRefusal.audioMissing, <String>['one_10000.mp3']),
    );
    await repo.patchByUid(
      'u',
      audioPaths: rootRegistry.toStoredAll(<String>[audio('bad.mp3')]),
    );
    await expectRefused(
      () => append(<String>[two], two2),
      refusal(SrtBookAppendRefusal.durationUnknown, <String>['bad.mp3']),
    );
  });

  test('本机没有音频的字幕书：没有可以接的时间轴', () async {
    await repo.save(
      SrtBook()
        ..uid = 'u'
        ..title = 'Demo'
        ..srtPath = ''
        ..bookKey = ''
        ..importedAt = 1,
    );
    await expectLater(
      append(<String>[
        audio('two_5000.mp3'),
      ], srt('two.srt', <(int, String)>[(0, 'c')])),
      throwsA(refusal(SrtBookAppendRefusal.noLocalAudio)),
    );
  });

  test('合成时间轴：超出结尾的旧句夹回去，上次没加成的那段不重复', () {
    final List<AudioCue> merged = appendCuesOnBookTimeline(
      existing: <AudioCue>[
        cue(1, 9000, '片尾'),
        cue(0, 100, '开头'),
        cue(2, 0, '上次复制失败留下的'),
      ],
      existingDurationsMs: <int>[1000, 2000],
      added: <AudioCue>[cue(0, 0, '新')],
    );
    expect(placed(merged), <(int, int, String)>[
      (0, 100, '开头'),
      (0, 2999, '片尾'),
      (0, 3000, '新'),
    ]);
  });
}
