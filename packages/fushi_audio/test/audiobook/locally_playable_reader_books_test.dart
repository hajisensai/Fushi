import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_audio/src/audiobook/audiobook_identity.dart';
import 'package:fushi_audio/src/audiobook/audiobook_model.dart';
import 'package:fushi_audio/src/audiobook/audiobook_repository.dart';
import 'package:fushi_audio/src/audiobook/srt_book_model.dart';
import 'package:fushi_audio/src/audiobook/srt_book_repository.dart';
import 'package:fushi_audio/src/parsers/srt_parser.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

class _SelectCounter extends QueryInterceptor {
  int selects = 0;
  int rows = 0;

  void reset() => selects = rows = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final List<Map<String, Object?>> result = await super.runSelect(
      executor,
      statement,
      args,
    );
    selects++;
    rows += result.length;
    return result;
  }
}

/// 收藏夹列表只问「这些书本机播不播得出句子」：[AudiobookRepository
/// .locallyPlayableReaderBooks] 的答案必须与点播放时取的 `playbackMaterial` 逐本一致，
/// 而语句数与书数无关、不读 cue 行。
void main() {
  late FushiDatabase db;
  late _SelectCounter counter;
  late AudiobookRepository repo;
  late Directory dir;
  late String present;

  setUp(() {
    counter = _SelectCounter();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    repo = AudiobookRepository(db);
    dir = Directory.systemTemp.createTempSync('fushi_playable_');
    present = '${dir.path}/a.mp3';
    File(present).writeAsBytesSync(<int>[0]);
  });

  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  List<AudioCue> cues(int n) => <AudioCue>[
    for (int i = 0; i < n; i++)
      AudioCue()
        ..bookKey = ''
        ..chapterHref = 'c'
        ..sentenceIndex = i
        ..textFragmentId = ''
        ..text = '$i'
        ..startMs = i * 10
        ..endMs = i * 10 + 5
        ..audioFileIndex = 0,
  ];

  Future<void> seedBook(String key, {String? audio, int cueCount = 0}) async {
    await repo.ensureAudiobook(key);
    if (audio != null) {
      await repo.replaceAudio(bookKey: key, audioPaths: <String>[audio]);
    }
    if (cueCount > 0) {
      await repo.saveCues(
        bookKey: key,
        cues: <AudioCue>[
          for (final AudioCue c in cues(cueCount)) c..bookKey = key,
        ],
      );
    }
  }

  Future<void> seedStandalone(
    String uid,
    String body, {
    int cueCount = 0,
  }) async {
    final SrtBookRepository srt = SrtBookRepository(db);
    await srt.save(
      SrtBook()
        ..uid = uid
        ..title = uid
        ..srtPath = '/src/$uid.srt'
        ..audioPaths = <String>[present]
        ..importedAt = 1
        ..bookKey = body,
    );
    if (cueCount > 0) {
      await srt.saveCues(
        uid: uid,
        cues: <AudioCue>[
          for (final AudioCue c in cues(cueCount))
            c
              ..bookKey = uid
              ..chapterHref = SrtParser.defaultChapter,
        ],
      );
    }
  }

  test('与 playbackMaterial 逐本一致；语句数固定，不读 cue 行', () async {
    await seedBook('能播', audio: present, cueCount: 200);
    await seedBook('没字幕', audio: present);
    await seedBook('没音频', cueCount: 3);
    await seedBook('文件不在', audio: '${dir.path}/gone.mp3', cueCount: 3);
    await seedStandalone('srt_ok', '字幕书正文', cueCount: 3);
    await seedStandalone('srt_none', '空字幕书正文');
    const List<String> keys = <String>[
      '能播', '没字幕', '没音频', '文件不在', '字幕书正文', '空字幕书正文', '没有声书', '', //
    ];
    final Set<String> expected = <String>{};
    for (final String k in keys) {
      final AudiobookSessionRecord? record = await repo.resolveReaderBook(k);
      if (record != null && await repo.playbackMaterial(record) != null) {
        expected.add(k);
      }
    }
    expect(expected, <String>{'能播', '字幕书正文'});

    counter.reset();
    expect(await repo.locallyPlayableReaderBooks(keys), expected);
    expect(counter.selects, lessThanOrEqualTo(5));
    expect(counter.rows, lessThan(30), reason: '列表这一步不许把 cue 行读回来');
  });

  test('批量取身份与逐本取一致：有自己的有声书时排在指向它的字幕书前面', () async {
    await seedStandalone('srt_x', '甲');
    await db.ensureAudiobookRow('甲');
    await db.ensureAudiobookRow('乙');
    final Map<String, List<AudiobookIdentityRows>> batch =
        await loadAudiobookIdentityRowsForBodies(db, <String>['甲', '乙', '丙']);
    expect(batch.keys, unorderedEquals(<String>['甲', '乙']));
    expect(
      batch['甲']!.map((AudiobookIdentityRows r) => r.identity.audiobookId),
      <String>['bk:甲', 'srt:srt_x'],
    );
    final Map<String, AudiobookSessionRecord> records = await repo
        .resolveReaderBooks(<String>['甲', '乙', '丙']);
    expect(records['甲']!.identity.audiobookId, 'bk:甲');
    expect(records.containsKey('丙'), isFalse);
  });
}
