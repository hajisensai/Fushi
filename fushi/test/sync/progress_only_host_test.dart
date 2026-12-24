import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:test/test.dart';
import '../helpers/video_progress_fields.dart';
import '../support/app_host_test_assembly.dart';

/// 互联 host 的 progress-only 记录（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md`）：host 库里没有的书 / 有声书 /
/// 视频，client 显式要求时替它记进度；真条目入库后经该种进度的唯一写者收养（host 读写这个
/// 键时同事务收养、启动全量收养、书库表写入后后台收养）；与删除无关；有上限。
LocalLibraryHostService _svc(FushiDatabase db) => partialLibraryHost(
  database: () => db,
  dictionaryResourceRoot: Directory.systemTemp,
  refreshDictionaryCache: () async {},
  runExclusive: (Future<void> Function() body) => body(),
);

Future<void> _insertBook(FushiDatabase db, String bookKey) => db.insertEpubBook(
  EpubBooksCompanion.insert(
    bookKey: bookKey,
    title: bookKey,
    epubPath: '/tmp/$bookKey.epub',
    extractDir: StoredPath.external('/tmp/$bookKey'),
    chapterCount: 3,
    chaptersJson: '["ch1","ch2","ch3"]',
    importedAt: 1700000000000,
  ),
);

Future<void> _insertVideo(FushiDatabase db, String uid) => db.upsertVideoBook(
  VideoBooksCompanion.insert(
    bookUid: uid,
    title: uid,
    videoPath: rootRegistry.toStored('/tmp/$uid.mkv'),
  ),
);

/// 不经 [FushiDatabase.insertEpubBook] 直接插一整行书（uid 固定 `u-1`，旧版本 / 备份合并
/// 的整行写入形态）：收养不依赖任何入库点。
Future<void> _insertBookRow(FushiDatabase db) => db
    .into(db.epubBooks)
    .insert(
      EpubBooksCompanion.insert(
        bookKey: 'vol 1',
        uid: const Value<String>('u-1'),
        title: 'vol 1',
        epubPath: '/tmp/a.epub',
        extractDir: StoredPath.external('/tmp/a'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );

RemoteBookProgress _p(int section, int at) => RemoteBookProgress(
  sectionIndex: section,
  normCharOffset: section * 10,
  charOffset: -1,
  updatedAtMs: at,
);

/// 一次填满 [n] 条书记录（递归 CTE，免逐条插入）。
Future<void> _fillBookRecords(FushiDatabase db, int n) => db.customStatement(
  'WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM seq '
  'WHERE i < $n) INSERT INTO progress_only_books (book_key, section_index, '
  "norm_char_offset, char_offset, updated_at, created_at) SELECT 'filler-' || i, "
  '0, 0, -1, 1, 1 FROM seq',
);

/// 数收养扫描的次数（每趟扫描恰好读一次 `progress_only_books` ⋈ `epub_books`）。
class _AdoptionScans extends QueryInterceptor {
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.contains('FROM progress_only_books p JOIN epub_books')) {
      count++;
    }
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late FushiDatabase db;
  late LocalLibraryHostService svc;
  final int now = DateTime.now().millisecondsSinceEpoch;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    svc = _svc(db);
  });

  tearDown(() async => db.close());

  group('书', () {
    test('host 没这本书：不带 createProgressOnly 照旧 missing、不建记录', () async {
      final LiveBookProgressWriteOutcome o = await svc.livePositions
          .putBookProgressChecked('vol 1', _p(4, now));
      expect(o.result, LiveWriteResult.missing);
      expect(o.progressOnlyLimitReached, isFalse);
      expect(await db.getProgressOnlyBook('vol 1'), isNull);
      expect(await svc.getBookProgress('vol 1'), RemoteBookProgress.empty);
    });

    test('带 createProgressOnly 建记录；之后不带标志的 client 也能更新、GET 读得到', () async {
      final LiveBookProgressWriteOutcome created = await svc.livePositions
          .putBookProgressChecked(
            'vol 1',
            _p(4, now - 1000),
            createProgressOnly: true,
          );
      expect(created.result, LiveWriteResult.applied);
      final ProgressOnlyBookRow row = (await db.getProgressOnlyBook('vol 1'))!;
      expect(row.sectionIndex, 4);
      final int createdAt = row.createdAt;

      final LiveBookProgressWriteOutcome updated = await svc.livePositions
          .putBookProgressChecked('vol 1', _p(9, now));
      expect(updated.result, LiveWriteResult.applied);
      final ProgressOnlyBookRow after = (await db.getProgressOnlyBook(
        'vol 1',
      ))!;
      expect(after.sectionIndex, 9);
      expect(after.createdAt, createdAt, reason: '首次写入时刻不随更新改');

      expect((await svc.getBookProgress('vol 1')).sectionIndex, 9);
      final Map<String, RemoteBookProgress> all = await svc.books
          .getAllBookProgress();
      expect(all['vol 1']!.sectionIndex, 9);
      // 记录从不进 reader_positions。
      expect(await db.getAllReaderPositions(), isEmpty);
    });

    test('记录也走前置条件：host 值不在期望里 → 409、不写', () async {
      await svc.livePositions.putBookProgressChecked(
        'vol 1',
        _p(4, now - 1000),
        createProgressOnly: true,
      );
      final LiveBookProgressWriteOutcome o = await svc.livePositions
          .putBookProgressChecked(
            'vol 1',
            _p(7, now),
            expected: <BookProgressBaseline>[
              const BookProgressBaseline(sectionIndex: 1, normCharOffset: 10),
            ],
          );
      expect(o.result, LiveWriteResult.preconditionFailed);
      expect((await db.getProgressOnlyBook('vol 1'))!.sectionIndex, 4);
    });

    test('未来时间戳截短到 host 当前时刻 + 余量', () async {
      final int future = now + const Duration(days: 365).inMilliseconds;
      await svc.livePositions.putBookProgressChecked(
        'vol 1',
        _p(4, future),
        createProgressOnly: true,
      );
      expect(
        (await db.getProgressOnlyBook('vol 1'))!.updatedAt,
        lessThan(future),
      );
    });

    test('记录数到上限：新建回 missing + progressOnlyLimitReached；已有记录照常更新', () async {
      await _fillBookRecords(db, kProgressOnlyRecordLimit - 1);
      final LiveBookProgressWriteOutcome last = await svc.livePositions
          .putBookProgressChecked(
            'last',
            _p(1, now - 10),
            createProgressOnly: true,
          );
      expect(last.result, LiveWriteResult.applied);
      expect(await db.countProgressOnlyRecords(), kProgressOnlyRecordLimit);

      final LiveBookProgressWriteOutcome refused = await svc.livePositions
          .putBookProgressChecked(
            'one more',
            _p(1, now),
            createProgressOnly: true,
          );
      expect(refused.result, LiveWriteResult.missing);
      expect(refused.progressOnlyLimitReached, isTrue);
      expect(
        LiveBookProgressWriteOutcome.tryParse(
          jsonDecode(jsonEncode(refused.toJson())),
        )!.progressOnlyLimitReached,
        isTrue,
        reason: '回执过 wire 不丢上限标志',
      );
      expect(await db.getProgressOnlyBook('one more'), isNull);

      final LiveBookProgressWriteOutcome update = await svc.livePositions
          .putBookProgressChecked('last', _p(2, now));
      expect(update.result, LiveWriteResult.applied);
    });

    test('host 之后导入同键的书：读进度时同事务收养进 reader_positions，记录消失', () async {
      await svc.livePositions.putBookProgressChecked(
        'vol 1',
        _p(6, now),
        createProgressOnly: true,
      );
      await _insertBook(db, 'vol 1');
      expect((await svc.getBookProgress('vol 1')).sectionIndex, 6);
      expect(await db.getProgressOnlyBook('vol 1'), isNull);
      final String uid = (await db.resolveEpubBookUid('vol 1'))!;
      final ReaderPositionRow pos = (await db.getReaderPosition(uid))!;
      expect(pos.sectionIndex, 6);
    });

    test('host 本机导入同键的书（不经对端读写）：书库写入后后台收养', () async {
      await svc.livePositions.putBookProgressChecked(
        'vol 1',
        _p(6, now),
        createProgressOnly: true,
      );
      await _insertBook(db, 'vol 1');
      await pumpEventQueue();
      await svc.progressOnly.adoptionSettledForTest();
      expect(await db.getProgressOnlyBook('vol 1'), isNull);
      final String uid = (await db.resolveEpubBookUid('vol 1'))!;
      expect((await db.getReaderPosition(uid))!.sectionIndex, 6);
    });

    test('收养取较新：书已有更新的位置时保留书的', () async {
      await db.upsertProgressOnlyBook(
        ProgressOnlyBooksCompanion.insert(
          bookKey: 'vol 1',
          sectionIndex: 2,
          normCharOffset: 20,
          updatedAt: 100,
          createdAt: 100,
        ),
      );
      // 绕过入库单点直接整行插书（备份合并的形态），再放一条更新的位置。
      await _insertBookRow(db);
      await db.upsertReaderPosition(
        const ReaderPositionsCompanion(
          bookUid: Value('u-1'),
          sectionIndex: Value(8),
          normCharOffset: Value(80),
          updatedAt: Value(200),
        ),
      );
      expect((await svc.getBookProgress('vol 1')).sectionIndex, 8);
      expect(await db.getProgressOnlyBook('vol 1'), isNull);
      expect((await db.getReaderPosition('u-1'))!.sectionIndex, 8);
    });

    test('启动兜底：旧版本 SQL 插进来的同键书在首次访问进度前收养', () async {
      await db.upsertProgressOnlyBook(
        ProgressOnlyBooksCompanion.insert(
          bookKey: 'vol 1',
          sectionIndex: 5,
          normCharOffset: 50,
          updatedAt: 100,
          createdAt: 100,
        ),
      );
      await _insertBookRow(db);
      await svc.livePositions.putBookProgressChecked('other', _p(1, now));
      expect(await db.getProgressOnlyBook('vol 1'), isNull);
      expect((await db.getReaderPosition('u-1'))!.sectionIndex, 5);
    });

    test('client 删书（host 收到不存在书的删除）不碰记录', () async {
      await svc.livePositions.putBookProgressChecked(
        'vol 1',
        _p(3, now),
        createProgressOnly: true,
      );
      await svc.deleteBook('vol 1');
      expect(await db.getProgressOnlyBook('vol 1'), isNotNull);
    });
  });

  group('有声书', () {
    test('没有这本有声书：带标志建记录，GET 读记录；入库（ensureAudiobookRow）后收养进断点', () async {
      expect(
        (await svc.livePositions.putAudiobookPositionChecked(
          'ab',
          1000,
          now - 5,
        )).result,
        LiveWriteResult.missing,
      );
      final LivePositionWriteOutcome o = await svc.livePositions
          .putAudiobookPositionChecked(
            'ab',
            42000,
            now,
            createProgressOnly: true,
          );
      expect(o.result, LiveWriteResult.applied);
      expect((await svc.getAudiobookPosition('ab')).positionMs, 42000);
      expect(
        await svc.progressOnly.getProgressOnlyPositions(
          ProgressOnlyPositionKind.audiobook,
        ),
        <String, ({int positionMs, int updatedAtMs})>{
          'ab': (positionMs: 42000, updatedAtMs: o.updatedAtMs),
        },
      );
      expect(
        await AudiobookStateStore(db).allPositions(),
        isEmpty,
        reason: '记录不写真断点',
      );

      await db.ensureAudiobookRow('ab');
      expect((await svc.getAudiobookPosition('ab')).positionMs, 42000);
      expect(
        await db.getProgressOnlyPosition(
          ProgressOnlyPositionKind.audiobook,
          'ab',
        ),
        isNull,
      );
      expect((await AudiobookStateStore(db).position('ab')).positionMs, 42000);
    });
  });

  group('视频', () {
    test('没有这条视频：带标志建记录；入库（upsertVideoBook）后收养进 video_progress', () async {
      final LivePositionWriteOutcome o = await svc.livePositions
          .putVideoPositionChecked(
            'video/ep01',
            90000,
            now,
            createProgressOnly: true,
          );
      expect(o.result, LiveWriteResult.applied);
      expect(
        await svc.progressOnly.getProgressOnlyPosition(
          ProgressOnlyPositionKind.video,
          'video/ep01',
        ),
        (positionMs: 90000, updatedAtMs: o.updatedAtMs),
      );

      expect(await testVideoPositionMs(db, 'video/ep01'), 0);

      await _insertVideo(db, 'video/ep01');
      expect((await svc.getVideoPosition('video/ep01')).positionMs, 90000);
      expect(
        await db.getProgressOnlyPosition(
          ProgressOnlyPositionKind.video,
          'video/ep01',
        ),
        isNull,
      );
      expect(await testVideoPositionMs(db, 'video/ep01'), 90000);
    });
  });

  group('管理页', () {
    test('播放断点每秒一写不触发收养扫描；新视频入库照旧触发', () async {
      final _AdoptionScans scans = _AdoptionScans();
      final FushiDatabase counted = FushiDatabase.forTesting(
        NativeDatabase.memory().interceptWith(scans),
      );
      addTearDown(counted.close);
      final LocalLibraryHostService host = _svc(counted);
      await _insertVideo(counted, 'video/a');
      await host.livePositions.putBookProgressChecked(
        'vol 1',
        _p(1, now),
        createProgressOnly: true,
      );
      Future<void> settle() =>
          Future<void>.delayed(const Duration(milliseconds: 50));
      await settle();

      scans.count = 0;
      for (int i = 1; i <= 10; i++) {
        await setTestVideoPositionMs(counted, 'video/a', i * 1000);
        await settle();
      }
      expect(scans.count, 0);

      await _insertVideo(counted, 'video/b');
      await settle();
      expect(scans.count, 1);
    });

    test('列出三种记录（新改的在前）、按种类删一条', () async {
      await svc.livePositions.putBookProgressChecked(
        'vol 1',
        _p(1, now - 3000),
        createProgressOnly: true,
      );
      await svc.livePositions.putAudiobookPositionChecked(
        'ab',
        1,
        now - 2000,
        createProgressOnly: true,
      );
      await svc.livePositions.putVideoPositionChecked(
        'video/x',
        2,
        now - 1000,
        createProgressOnly: true,
      );
      final List<ProgressOnlyRecordInfo> all = await svc.progressOnly
          .listProgressOnlyRecords();
      expect(
        all.map((ProgressOnlyRecordInfo r) => r.kind).toList(),
        <ProgressOnlyRecordKind>[
          ProgressOnlyRecordKind.video,
          ProgressOnlyRecordKind.audiobook,
          ProgressOnlyRecordKind.book,
        ],
      );
      expect(
        await svc.progressOnly.deleteProgressOnlyRecord(
          ProgressOnlyRecordKind.book,
          'vol 1',
        ),
        isTrue,
      );
      expect(
        await svc.progressOnly.deleteProgressOnlyRecord(
          ProgressOnlyRecordKind.book,
          'vol 1',
        ),
        isFalse,
      );
      expect(await svc.progressOnly.listProgressOnlyRecords(), hasLength(2));
    });
  });

  group('端点', () {
    late FushiSyncServer server;
    late String base;
    const String token = 'test-token';
    final HttpClient client = HttpClient();
    String auth() => 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';

    setUp(() async {
      server = partialSyncServer(
        syncDataDir: Directory.systemTemp.createTempSync('po_srv').path,
        port: 0,
        token: token,
        allowLan: false,
        libraryService: svc,
      );
      await server.start();
      base = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async => server.stop());

    Future<({int status, Object? body})> send(
      String method,
      String path, [
      Map<String, Object?>? body,
    ]) async {
      final HttpClientRequest req = await client.openUrl(
        method,
        Uri.parse('$base$path'),
      );
      req.headers.set('authorization', auth());
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(body)));
      }
      final HttpClientResponse res = await req.close();
      final String text = await res.transform(utf8.decoder).join();
      return (
        status: res.statusCode,
        // 400 / 404 回纯文本，只有 JSON 响应才解码。
        body: res.headers.contentType?.mimeType == ContentType.json.mimeType
            ? jsonDecode(text)
            : (text.isEmpty ? null : text),
      );
    }

    test('能力位 liveLibrary.progressOnly = true', () async {
      final Object? caps = (await send('GET', '/api/capabilities')).body;
      expect(
        HostCapabilities.fromDocument(caps).has(HostCapability.progressOnly),
        isTrue,
      );
    });

    test('书进度 PUT 读 createProgressOnly；类型不对 → 400', () async {
      final String path =
          '/api/library/books/${Uri.encodeComponent('vol 1')}/progress';
      final ({int status, Object? body}) bad = await send(
        'PUT',
        path,
        <String, Object?>{
          ..._p(3, now).toJson(),
          kLiveCreateProgressOnlyKey: 'yes',
        },
      );
      expect(bad.status, 400);
      final ({int status, Object? body}) ok = await send(
        'PUT',
        path,
        <String, Object?>{
          ..._p(3, now).toJson(),
          kLiveCreateProgressOnlyKey: true,
        },
      );
      expect(ok.status, 200);
      expect(
        LiveBookProgressWriteOutcome.tryParse(ok.body)!.result,
        LiveWriteResult.applied,
      );
      final Object? batch = (await send('GET', kBookProgressBatchPath)).body;
      expect((batch! as Map<String, Object?>).keys, contains('vol 1'));
    });

    test(
      'host 没有的视频：第 0 集 PUT 交给记录、GET 读记录；无记录 GET 仍 404；第 N 集仍 404',
      () async {
        final String path =
            '/api/library/videos/${Uri.encodeComponent('video/ep01')}/position';
        expect((await send('GET', path)).status, 404);
        final ({int status, Object? body}) missing = await send(
          'PUT',
          path,
          <String, Object?>{'positionMs': 1000, 'positionUpdatedAtMs': now},
        );
        expect(missing.status, 200);
        expect(
          LivePositionWriteOutcome.tryParse(missing.body)!.result,
          LiveWriteResult.missing,
        );
        final ({int status, Object? body}) created =
            await send('PUT', path, <String, Object?>{
              'positionMs': 1000,
              'positionUpdatedAtMs': now,
              kLiveCreateProgressOnlyKey: true,
            });
        expect(
          LivePositionWriteOutcome.tryParse(created.body)!.result,
          LiveWriteResult.applied,
        );
        final ({int status, Object? body}) read = await send('GET', path);
        expect(read.status, 200);
        expect((read.body! as Map<String, Object?>)['positionMs'], 1000);
        expect((await send('GET', '$path?episode=2')).status, 404);

        final ({int status, Object? body}) batch = await send(
          'GET',
          '$kProgressOnlyPositionsPath?kind=video',
        );
        expect(batch.status, 200);
        expect(
          ((batch.body! as Map<String, Object?>)[kProgressOnlyPositionsKey]!
                  as Map<String, Object?>)
              .keys,
          <String>['video/ep01'],
        );
        expect(
          (await send('GET', '$kProgressOnlyPositionsPath?kind=nope')).status,
          400,
        );
      },
    );

    test('有声书 PUT 读 createProgressOnly', () async {
      final ({int status, Object? body}) created = await send(
        'PUT',
        '/api/library/audiobooks/ab/position',
        <String, Object?>{
          'positionMs': 5,
          'positionUpdatedAtMs': now,
          kLiveCreateProgressOnlyKey: true,
        },
      );
      expect(
        LivePositionWriteOutcome.tryParse(created.body)!.result,
        LiveWriteResult.applied,
      );
      final ({int status, Object? body}) batch = await send(
        'GET',
        '$kProgressOnlyPositionsPath?kind=audiobook',
      );
      expect(
        ((batch.body! as Map<String, Object?>)[kProgressOnlyPositionsKey]!
                as Map<String, Object?>)
            .keys,
        <String>['ab'],
      );
    });
  });
}
