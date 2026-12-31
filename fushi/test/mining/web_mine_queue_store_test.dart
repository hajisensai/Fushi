import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi/src/mining/web_mine_queue_store.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show AnkiNoteHandle, SubtitleCueTiming, SubtitleTrackTexts;
import 'package:fushi_core/fushi_core.dart';

/// 记下每条 SELECT 的 SQL：窄查询的测试断言它们不碰 `fields_json`。
class _SelectRecorder extends QueryInterceptor {
  final List<String> selects = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects.add(statement);
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late FushiDatabase db;
  late WebMineQueueStore store;
  late _SelectRecorder recorder;

  setUp(() {
    recorder = _SelectRecorder();
    db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory().interceptWith(recorder)),
    );
    store = WebMineQueueStore(db);
  });

  tearDown(() => db.close());

  Future<int> enqueue(
    String book,
    int start, {
    String href = 'https://www.netflix.com/watch/81001',
    SubtitleTrackTexts? subtitleTracks,
    bool speechSubtitle = false,
  }) => store.enqueue(
    bookUid: book,
    videoKey: 'www.netflix.com/watch/81001',
    href: href,
    cueStartMs: start,
    cueEndMs: start + 2000,
    sentence: '六万年前',
    cueSentence: '六万年前',
    subtitleTracks: subtitleTracks,
    speechSubtitle: speechSubtitle,
    fields: <String, String>{'term': '六万', 'sentence': '六万年前'},
  );

  // 拍板台 _U9NWFuIBo：入队时那条字幕是不是识别出来的随行带走，不混进词典字段。
  test('识别字幕标记随入队按行读回，不进制卡字段', () async {
    await enqueue('video/stream/a', 1000, speechSubtitle: true);
    await enqueue('video/stream/a', 2000);
    final List<WebMineQueueRow> rows = await store.pending('video/stream/a');
    expect(
      <bool>[for (final WebMineQueueRow row in rows) row.speechSubtitle],
      <bool>[true, false],
    );
    for (final WebMineQueueRow row in rows) {
      expect(decodeWebMineFields(row.fieldsJson).keys, <String>[
        'term',
        'sentence',
      ]);
    }
  });

  // 拍板台 design-di6Ket2Np7-web-queue：入队冻结的主 / 副字幕原文进 v187 列，行上读回同形；
  // 空串 / 缺一侧不落列，两侧都空读回 null（老行同理）。
  test('主 / 副字幕原文随入队落列、按行读回', () async {
    final int both = await enqueue(
      'video/stream/a',
      1000,
      subtitleTracks: const SubtitleTrackTexts(
        primary: '六万年前',
        secondary: 'Sixty thousand years ago',
      ),
    );
    final int onlyPrimary = await enqueue(
      'video/stream/a',
      2000,
      subtitleTracks: const SubtitleTrackTexts(primary: '六万年前', secondary: ''),
    );
    final int none = await enqueue('video/stream/a', 3000);
    final Map<int, WebMineQueueRow> rows = <int, WebMineQueueRow>{
      for (final WebMineQueueRow r in await store.pending('video/stream/a'))
        r.id: r,
    };
    expect(
      rows[both]!.subtitleTracks,
      const SubtitleTrackTexts(
        primary: '六万年前',
        secondary: 'Sixty thousand years ago',
      ),
    );
    expect(rows[onlyPrimary]!.secondarySubtitle, isNull);
    expect(
      rows[onlyPrimary]!.subtitleTracks,
      const SubtitleTrackTexts(primary: '六万年前'),
    );
    expect(rows[none]!.primarySubtitle, isNull);
    expect(rows[none]!.subtitleTracks, isNull);
  });

  test('v90 表存在且 fresh 库 user_version 与 schemaVersion 一致', () async {
    final QueryRow ver = await db
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(ver.read<int>('user_version'), db.schemaVersion);
    expect(db.schemaVersion, greaterThanOrEqualTo(89));
    final List<QueryRow> rows = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='web_mine_queue'",
        )
        .get();
    expect(rows, hasLength(1));
  });

  test('入队 → 按书取待办（id 升序）→ done 出表、failed 留表；字段 JSON 原样往返', () async {
    final int a = await enqueue('video/stream/a', 10000);
    final int b = await enqueue('video/stream/a', 5000);
    await enqueue('video/stream/b', 1000);

    List<WebMineQueueRow> rows = await store.pending('video/stream/a');
    expect(rows.map((WebMineQueueRow r) => r.id), <int>[
      a,
      b,
    ], reason: '按入队顺序而非时间轴顺序');
    expect(decodeWebMineFields(rows.first.fieldsJson), <String, String>{
      'term': '六万',
      'sentence': '六万年前',
    });
    expect(rows.first.status, WebMineQueueStatus.pending);
    expect(await store.pendingCount('video/stream/a'), 2);

    await store.markDone(
      a,
      note: AnkiNoteHandle(collection: 'test', noteId: 123),
      warning: 'loopback_empty',
    );
    await store.markFailed(b, 'play_timeout');
    rows = await store.pending('video/stream/a');
    expect(rows, isEmpty);
    final List<WebMineQueueRow> all = await db.select(db.webMineQueue).get();
    // BUG-4813：写完的行直接出表（没有任何读取方），失败行留着等重试。
    expect(all.where((WebMineQueueRow r) => r.id == a), isEmpty);
    final WebMineQueueRow failedRow = all.firstWhere(
      (WebMineQueueRow r) => r.id == b,
    );
    expect(failedRow.status, WebMineQueueStatus.failed);
    expect(failedRow.error, 'play_timeout');
    expect(failedRow.minedAt, isNotNull);
    expect(await store.pendingCount('video/stream/b'), 1, reason: '别的书不受影响');
  });

  test('requeueFailed 只把失败行放回待办', () async {
    final int a = await enqueue('video/stream/a', 1000);
    final int b = await enqueue('video/stream/a', 2000);
    final int c = await enqueue('video/stream/a', 3000);
    await store.markFailed(a, 'x');
    await store.markDone(b);
    expect(await store.requeueFailed('video/stream/a'), 1);
    expect(
      (await store.pending('video/stream/a')).map((WebMineQueueRow r) => r.id),
      <int>[a, c],
    );
    expect(await store.remove(c), 1);
    expect(await store.pendingCount('video/stream/a'), 1);
  });

  /// 旧版本的完成只改状态、不删行：把 [ids] 改成那时留下的样子。
  Future<void> markLegacyDone(List<int> ids) {
    return (db.update(
      db.webMineQueue,
    )..where(($WebMineQueueTable t) => t.id.isIn(ids))).write(
      const WebMineQueueCompanion(
        status: Value<String>(WebMineQueueStatus.done),
      ),
    );
  }

  Future<List<int>> allIds() async => <int>[
    for (final WebMineQueueRow r in await db.select(db.webMineQueue).get())
      r.id,
  ];

  test('BUG-4813：deleteDone 只删旧版本留下的 done 行，不碰 pending / failed', () async {
    final int legacyA = await enqueue('video/stream/a', 1000);
    final int legacyB = await enqueue('video/stream/b', 2000);
    final int failed = await enqueue('video/stream/a', 3000);
    final int pending = await enqueue('video/stream/b', 4000);
    await markLegacyDone(<int>[legacyA, legacyB]);
    await store.markFailed(failed, 'duplicate');

    expect(await store.deleteDone(), 2);

    expect(await allIds(), unorderedEquals(<int>[failed, pending]));
    expect(await store.deleteDone(), 0);
  });

  test('#3722 c15 遗留：读方法不带删除副作用，旧 done 行只由 sweepLegacyDone 清', () async {
    final int legacy = await enqueue('video/stream/a', 1000);
    final int pending = await enqueue('video/stream/b', 2000);
    await markLegacyDone(<int>[legacy]);

    expect(await store.pendingBookUids(), <String>['video/stream/b']);
    expect(await store.openCount('video/stream/a'), 0);
    expect(
      await allIds(),
      unorderedEquals(<int>[legacy, pending]),
      reason: '读调度清单 / 角标不能顺手删行',
    );

    await store.sweepLegacyDone();
    expect(await allIds(), <int>[pending]);
  });

  test('BUG-4813：markDone 只删自己那一行，不顺带扫全表', () async {
    final int legacy = await enqueue('video/stream/a', 1000);
    final int current = await enqueue('video/stream/a', 2000);
    await markLegacyDone(<int>[legacy]);

    await store.markDone(
      current,
      note: AnkiNoteHandle(collection: 'test', noteId: 7),
    );

    expect(await allIds(), <int>[legacy]);
  });

  test('BUG-4813：存量 done 行由启动清扫收掉，每个库只扫一遍，不必等下一张卡写成功', () async {
    final int legacy = await enqueue('book-a', 1000);
    final int pending = await enqueue('book-b', 2000);
    await markLegacyDone(<int>[legacy]);

    // 没有任何一张卡写成功，只是启动时（首页首帧）清了一次。
    await store.sweepLegacyDone();
    expect(await allIds(), <int>[pending]);

    // 同一个库不再扫第二遍（另一个 store 实例也一样：调用方到处都是现建的）。
    final int late = await enqueue('book-c', 3000);
    await markLegacyDone(<int>[late]);
    await WebMineQueueStore(db).sweepLegacyDone();
    expect(await allIds(), unorderedEquals(<int>[pending, late]));
  });

  test('markDone 带 warning：行已出表，warning 记进诊断日志（带行 id 与 noteId）', () async {
    List<String> logged() => <String>[
      for (final ErrorLogEntry e in ErrorLogService.instance.diagnosticEntries)
        if (e.source == 'web_mine_queue.markDone') e.error,
    ];
    final int before = logged().length;
    final int quiet = await enqueue('video/stream/a', 1000);
    final int noisy = await enqueue('video/stream/a', 2000);

    await store.markDone(
      quiet,
      note: AnkiNoteHandle(collection: 'test', noteId: 1),
    );
    expect(logged(), hasLength(before), reason: '没有 warning 不记');

    await store.markDone(
      noisy,
      note: AnkiNoteHandle(collection: 'test', noteId: 123),
      warning: 'loopback_empty',
    );
    final String entry = logged().last;
    expect(logged(), hasLength(before + 1));
    expect(entry, contains('row $noisy'));
    expect(entry, contains('loopback_empty'));
    expect(entry, contains('123'));
    expect(await allIds(), isEmpty);
  });

  test('计数只数不读行：pendingCount / openCount 的 SELECT 不带 fields_json', () async {
    final int a = await enqueue('video/stream/a', 1000);
    await enqueue('video/stream/a', 2000);
    await enqueue('video/stream/a', 3000);
    await enqueue('video/stream/b', 4000);
    await store.markFailed(a, 'x');
    recorder.selects.clear();

    expect(await store.pendingCount('video/stream/a'), 2);
    expect(await store.openCount('video/stream/a'), 3, reason: '待办 + 失败');
    expect(await store.openCount('video/stream/none'), 0);

    expect(recorder.selects, hasLength(3));
    for (final String sql in recorder.selects) {
      expect(sql, contains('COUNT(*)'));
      expect(sql, isNot(contains('fields_json')));
    }
  });

  test('逐句字幕时间随行冻结往返，不混进制卡字段', () async {
    const SubtitleTrackTexts tracks = SubtitleTrackTexts(
      primary: '主',
      cues: <SubtitleCueTiming>[
        SubtitleCueTiming(text: '主', startMs: 1000, endMs: 2000),
      ],
    );
    await store.enqueue(
      bookUid: 'video/stream/t',
      videoKey: 'k',
      href: 'h',
      cueStartMs: 1000,
      cueEndMs: 2000,
      sentence: '主',
      fields: const <String, String>{'term': '主'},
      subtitleTracks: tracks,
      speechSubtitle: false,
    );
    final WebMineQueueRow row = (await store.pending('video/stream/t')).single;
    expect(row.subtitleTracks, tracks);
    expect(decodeWebMineFields(row.fieldsJson), <String, String>{'term': '主'});
  });

  test('decodeWebMineFields 坏 JSON 回空表而不抛', () {
    expect(decodeWebMineFields('not json'), isEmpty);
    expect(decodeWebMineFields('[1,2]'), isEmpty);
    expect(decodeWebMineFields('{"a":null,"b":1}'), <String, String>{
      'a': '',
      'b': '1',
    });
  });

  test('pendingBookUids：只列有待办的书，按各自最早待办的入队顺序去重', () async {
    final int a1 = await enqueue('book-a', 1000);
    await enqueue('book-b', 2000);
    await enqueue('book-a', 3000);
    final int c1 = await enqueue('book-c', 4000);
    await store.markDone(
      c1,
      note: AnkiNoteHandle(collection: 'test', noteId: 1),
    );
    expect(await store.pendingBookUids(), <String>['book-a', 'book-b']);
    await store.markFailed(a1, 'x');
    expect(await store.pendingBookUids(), <String>['book-b', 'book-a']);
  });

  test('pendingBookUids：只取 bookUid 一列；本地视频的暂存行（href 为空）不算', () async {
    await enqueue('remote/emby/1', 1000, href: '');
    await enqueue('book-a', 2000);
    await enqueue('remote/emby/1', 3000, href: '');
    recorder.selects.clear();

    expect(await store.pendingBookUids(), <String>['book-a']);

    expect(recorder.selects, hasLength(1));
    expect(recorder.selects.single, isNot(contains('fields_json')));
    expect(recorder.selects.single, contains('GROUP BY'));
    // 两边共用的按书待办不受这条过滤影响：暂存队列照样读得到自己的行。
    expect(await store.pending('remote/emby/1'), hasLength(2));
  });
  test('requeueFailed 跳过重复卡；requeueRow 单行排回（含重复卡），非失败行不动', () async {
    final int dup = await enqueue('book-a', 1000);
    final int bad = await enqueue('book-a', 2000);
    final int other = await enqueue('book-b', 3000);
    final int fresh = await enqueue('book-a', 4000);
    await store.markFailed(dup, WebMineQueueStore.duplicateError);
    await store.markFailed(bad, 'navigate_timeout');
    await store.markFailed(other, 'navigate_timeout');

    expect(
      (await store.failed('book-a')).map((WebMineQueueRow r) => r.id),
      <int>[dup, bad],
    );
    expect(await store.requeueFailed('book-a'), 1);
    expect(
      (await store.pending('book-a')).map((WebMineQueueRow r) => r.id),
      <int>[bad, fresh],
    );
    final WebMineQueueRow requeued = (await store.pending('book-a')).first;
    expect(requeued.error, isNull);
    // 重复卡留在失败里；别的书的失败行不受影响。
    expect(
      (await store.failed('book-a')).single.error,
      WebMineQueueStore.duplicateError,
    );
    expect((await store.failed('book-b')).single.id, other);

    expect(await store.requeueRow(dup), isTrue);
    expect(await store.requeueRow(dup), isFalse);
    expect(await store.requeueRow(fresh), isFalse);
    expect(await store.failed('book-a'), isEmpty);
    expect(await store.pendingCount('book-a'), 3);
    expect(await store.openCount('book-a'), 3);
  });

  // 拍板台 xkMf63Vd5C 选 b：首页「视频」入口的角标数字。
  group('全库排队张数', () {
    Future<void> addBook(String uid) => db
        .into(db.videoBooks)
        .insert(
          VideoBooksCompanion.insert(
            bookUid: uid,
            title: uid,
            videoPath: rootRegistry.toStored('https://example.com/$uid'),
          ),
        );

    test('跨视频合计；口径与播放器角标一致；视频不在库的不算', () async {
      await addBook('book-a');
      await addBook('book-b');
      expect(await store.queuedCount(), 0);
      await enqueue('book-a', 1000);
      final int webFailed = await enqueue('book-a', 2000);
      await enqueue('book-b', 1000, href: '');
      final int localFailed = await enqueue('book-b', 2000, href: '');
      await enqueue('gone', 1000);
      await store.markFailed(webFailed, 'navigate_timeout');
      await store.markFailed(localFailed, 'anki');
      // book-a 的待办 1 + book-b 本地暂存的待办 1、失败 1。
      expect(await store.queuedCount(), 3);
    });

    test('入队 / 出队 / 删视频都发变更，改视频行（进度之类）不发', () async {
      await addBook('book-a');
      int changes = 0;
      final sub = store.queuedCountChanges().listen((_) => changes++);
      addTearDown(sub.cancel);
      Future<int> delta(Future<void> Function() act) async {
        final int before = changes;
        await act();
        await pumpEventQueue();
        return changes - before;
      }

      late int id;
      expect(await delta(() async => id = await enqueue('book-a', 1)), 1);
      expect(await delta(() => store.remove(id)), 1);
      expect(
        await delta(
          () => db
              .update(db.videoBooks)
              .write(const VideoBooksCompanion(title: Value<String>('x'))),
        ),
        0,
      );
      await enqueue('book-a', 2);
      expect(
        await delta(() => (db.delete(db.videoBooks)).go()),
        greaterThan(0),
      );
      expect(await store.queuedCount(), 0);
    });
  });
}
