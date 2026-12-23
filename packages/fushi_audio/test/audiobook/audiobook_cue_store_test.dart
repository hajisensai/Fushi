// 有声书全书 cue 的共享仓：同一版本只读一次库、只跟在播书自己的 cue、任何写入路径换过
// 字幕都不会拿到旧的、最多存两本。计数以「把 cue 行读回来的 select」为准。
import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 数把整组 cue 行读回来的查询（版本查询 / 聚合查询只回一行，不算）。
class _CueReads extends QueryInterceptor {
  int count = 0;

  /// 下一次版本查询先跑它再真正去查（抛错 = 这次读库失败）。
  Future<void> Function()? beforeNextVersion;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final Future<void> Function()? hook = beforeNextVersion;
    if (hook != null && statement.startsWith('SELECT COUNT(*) AS n')) {
      beforeNextVersion = null;
      await hook();
    }
    if (statement.startsWith('SELECT * FROM "audio_cues"')) count++;
    return super.runSelect(executor, statement, args);
  }
}

AudioCue _cue(String key, int index, {int endMs = 1000, String? chapter}) =>
    AudioCue()
      ..bookKey = key
      ..chapterHref = chapter ?? 'c.xhtml'
      ..sentenceIndex = index
      ..textFragmentId = 'f$index'
      ..text = '$key $index'
      ..startMs = index * 1000
      ..endMs = index * 1000 + endMs
      ..audioFileIndex = 0;

void main() {
  late _CueReads reads;
  late FushiDatabase db;
  late AudiobookRepository repo;
  late AudiobookCueStore store;

  setUp(() async {
    reads = _CueReads();
    db = FushiDatabase.forTesting(NativeDatabase.memory().interceptWith(reads));
    repo = AudiobookRepository(db);
    store = AudiobookCueStore.of(db);
    for (final String key in <String>['a', 'b', 'c']) {
      await repo.saveCues(
        bookKey: key,
        cues: <AudioCue>[_cue(key, 0), _cue(key, 1)],
      );
    }
    reads.count = 0;
  });
  tearDown(() => db.close());

  const AudiobookCueOwner a = AudiobookCueOwner.book('a');

  test('开书的几处取用（含并发）共用一次读库，拿到同一个只读列表', () async {
    final List<List<AudioCue>> got = await Future.wait(<Future<List<AudioCue>>>[
      store.cuesOf(a),
      store.cuesOf(a),
    ]);
    got.add(await store.cuesOf(a));
    expect(got[0].map((AudioCue c) => c.text), <String>['a 0', 'a 1']);
    expect(identical(got[0], got[1]) && identical(got[0], got[2]), isTrue);
    expect(() => got[0].clear(), throwsUnsupportedError);
    expect(reads.count, 1);
  });

  test('换过字幕就重读：条数相同、裸 SQL 不发通知、删光都认得出', () async {
    await store.cuesOf(a);
    await repo.saveCues(
      bookKey: 'a',
      cues: <AudioCue>[_cue('a', 0, endMs: 5), _cue('a', 1, endMs: 6)],
    );
    expect((await store.cuesOf(a)).first.endMs, 5);
    // 换掉的正是全表最后插入的一组：行号也不能复用出同一个版本。
    await repo.saveCues(
      bookKey: 'a',
      cues: <AudioCue>[_cue('a', 0, endMs: 7), _cue('a', 1, endMs: 8)],
    );
    expect((await store.cuesOf(a)).first.endMs, 7);
    await db.customStatement(
      "DELETE FROM audio_cues WHERE book_key = 'a' AND sentence_index = 0",
    );
    expect(await store.cuesOf(a), hasLength(1));
    await db.customStatement("DELETE FROM audio_cues WHERE book_key = 'a'");
    expect(await store.cuesOf(a), isEmpty);
  });

  test('watch：别的书的写入不重读不发；自己的换了发新的一份', () async {
    final List<AudioCue> opened = await store.cuesOf(a);
    final List<List<AudioCue>> seen = <List<AudioCue>>[];
    final StreamSubscription<List<AudioCue>> sub = store
        .watch(a)
        .listen(seen.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(seen, hasLength(1), reason: '订阅先发当前那份');
    expect(identical(seen.single, opened), isTrue);
    expect(reads.count, 1);

    for (int i = 0; i < 10; i++) {
      await repo.saveCues(bookKey: 'b', cues: <AudioCue>[_cue('b', i)]);
      await pumpEventQueue();
    }
    // 在播书被别的书挤出缓存，版本没变照样不重读。
    await store.cuesOf(const AudiobookCueOwner.book('b'));
    await store.cuesOf(const AudiobookCueOwner.book('c'));
    reads.count = 0;
    await repo.saveCues(bookKey: 'b', cues: <AudioCue>[_cue('b', 0)]);
    await pumpEventQueue();
    expect(seen, hasLength(1));
    expect(reads.count, 0);

    await repo.saveCues(bookKey: 'a', cues: <AudioCue>[_cue('a', 9)]);
    await pumpEventQueue();
    expect(seen, hasLength(2));
    expect(seen.last.single.text, 'a 9');
    expect(reads.count, 1);
  });

  test('watch：读库失败期间换过的字幕，不等下一次写入就补上', () async {
    final List<List<AudioCue>> seen = <List<AudioCue>>[];
    final List<Object> errors = <Object>[];
    final StreamSubscription<List<AudioCue>> sub = store
        .watch(a)
        .listen(seen.add, onError: (Object e) => errors.add(e));
    addTearDown(sub.cancel);
    await pumpEventQueue();
    reads.beforeNextVersion = () async {
      await repo.saveCues(bookKey: 'a', cues: <AudioCue>[_cue('a', 9)]);
      await pumpEventQueue();
      throw StateError('read failed');
    };
    await repo.saveCues(bookKey: 'b', cues: <AudioCue>[_cue('b', 0)]);
    await pumpEventQueue(times: 60);
    expect(errors, hasLength(1));
    expect(seen.last.single.text, 'a 9');
  });

  test('最多存两本，挤掉最久没用的', () async {
    await store.cuesOf(a);
    await store.cuesOf(const AudiobookCueOwner.book('b'));
    await store.cuesOf(a);
    await store.cuesOf(const AudiobookCueOwner.book('c')); // 挤掉 b
    expect(reads.count, 3);
    await store.cuesOf(a);
    expect(reads.count, 3);
    await store.cuesOf(const AudiobookCueOwner.book('b'));
    expect(reads.count, 4);
  });

  test('独立字幕书按 uid 取扁平章节，与仓库 cuesFor 同一组', () async {
    await db.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srt1',
        title: 's',
        srtPath: rootRegistry.toStored('/s.srt'),
        importedAt: 1,
      ),
    );
    await SrtBookRepository(db).saveCues(
      uid: 'srt1',
      cues: <AudioCue>[
        _cue('srt1', 0, chapter: SrtParser.defaultChapter),
        _cue('srt1', 1, chapter: 'other.xhtml'),
      ],
    );
    final List<AudioCue> cues = await store.cuesOf(
      const AudiobookCueOwner.srtBook('srt1'),
    );
    expect(cues.map((AudioCue c) => c.id), <int?>[
      for (final AudioCue c in await SrtBookRepository(db).cuesFor('srt1'))
        c.id,
    ]);
    expect(cues, hasLength(1));
  });

  test('整组换 cue 不读回旧的一整本；库里聚合出的时长与按 cue 算的一致', () async {
    final List<AudioCue> cues = <AudioCue>[
      _cue('a', 3)..audioFileIndex = 2,
      _cue('a', 0),
      _cue('a', 5)..audioFileIndex = 2,
      _cue('a', 9)..audioFileIndex = -1,
    ];
    await repo.saveCues(bookKey: 'a', cues: cues);
    expect(reads.count, 0);
    expect(await repo.fileDurationsOf('a'), <int>[1000, 0, 6000]);
    expect(
      await repo.fileDurationsOf('a'),
      audiobookFileDurationsFromCues(cues),
    );
    expect(await repo.fileDurationsOf('none'), isEmpty);
  });
}
