/// 书的读完标记同步（BUG-5948，`book_finish_mark_sync.dart`）：清单的编解码 / 合并判据，与
/// host 端点 `/api/library/book-finish-marks` 经真实 server + [LocalLibraryHostService] 的往返
/// （落地按戳、取消也落地、本机没有的书跳过、并入在同步状态窄锁里）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/book_finish_mark_sync.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

EpubBooksCompanion _book(String key) => EpubBooksCompanion.insert(
  bookKey: key,
  uid: Value<String>('u-$key'),
  title: 'T $key',
  epubPath: '/m/$key.epub',
  extractDir: StoredPath.external('/m/$key'),
  chapterCount: 3,
  chaptersJson: '[]',
  importedAt: 1,
);

BookFinishMarkEntry _entry(String key, int stamp, {int? completedAt}) =>
    BookFinishMarkEntry(
      key: key,
      completedAtMs: completedAt,
      markedAtMs: stamp,
    );

void main() {
  group('清单', () {
    test('解码：同键取较新的戳、戳不为正的丢弃、按键排序；往返字节稳定', () {
      final BookFinishMarkManifest m = BookFinishMarkManifest.fromJson(
        <String, Object?>{
          'version': 1,
          'marks': <Object?>[
            <String, Object?>{'key': 'b', 'completedAt': 5, 'markedAt': 10},
            <String, Object?>{'key': 'a', 'markedAt': 7},
            <String, Object?>{'key': 'b', 'markedAt': 20},
            <String, Object?>{'key': 'c', 'completedAt': 1, 'markedAt': 0},
          ],
        },
      );
      expect(m.marks, <BookFinishMarkEntry>[_entry('a', 7), _entry('b', 20)]);
      expect(
        BookFinishMarkManifest.fromJson(
          jsonDecode(m.canonicalJson()),
        ).canonicalJson(),
        m.canonicalJson(),
      );
      // 未读完 / 取消过的条目不带 completedAt 键。
      expect(m.toJson()['marks'], <Object?>[
        <String, Object?>{'key': 'a', 'markedAt': 7},
        <String, Object?>{'key': 'b', 'markedAt': 20},
      ]);
    });

    test('解码：结构非法 / 版本过新 / 缺戳抛 FormatException', () {
      for (final Object? bad in <Object?>[
        'not a manifest',
        <String, Object?>{'version': 99, 'marks': <Object?>[]},
        <String, Object?>{'version': 1},
        <String, Object?>{
          'version': 1,
          'marks': <Object?>[
            <String, Object?>{'key': 'a'},
          ],
        },
        <String, Object?>{
          'version': 1,
          'marks': <Object?>[
            <String, Object?>{'key': 1, 'markedAt': 3},
          ],
        },
      ]) {
        expect(
          () => BookFinishMarkManifest.fromJson(bad),
          throwsFormatException,
          reason: '$bad',
        );
      }
      expect(
        kBookFinishMarksManifestKind.decode(
          const BookFinishMarkManifest().toJson(),
        ),
        isA<BookFinishMarkManifest>(),
      );
    });

    test('covers：对端每本都有、戳不比本机旧才算覆盖；对端缺这本 = 没覆盖', () {
      const int now = 1000000;
      final BookFinishMarkManifest local = BookFinishMarkManifest(
        marks: <BookFinishMarkEntry>[_entry('a', 100), _entry('b', 200)],
      );
      bool covers(List<BookFinishMarkEntry> remote) =>
          bookFinishMarkManifestCovers(
            BookFinishMarkManifest(marks: remote),
            local,
            nowMs: now,
          );
      expect(
        covers(<BookFinishMarkEntry>[_entry('a', 100), _entry('b', 200)]),
        isTrue,
      );
      expect(
        covers(<BookFinishMarkEntry>[_entry('a', 150), _entry('b', 300)]),
        isTrue,
      );
      expect(
        covers(<BookFinishMarkEntry>[_entry('a', 100), _entry('b', 199)]),
        isFalse,
      );
      expect(covers(<BookFinishMarkEntry>[_entry('a', 100)]), isFalse);
      expect(
        bookFinishMarkManifestCovers(
          const BookFinishMarkManifest(),
          const BookFinishMarkManifest(),
          nowMs: now,
        ),
        isTrue,
      );
    });

    test('covers：对端说了库里有哪些书时，对端没有的书不算「没覆盖」', () {
      const int now = 1000000;
      final BookFinishMarkManifest local = BookFinishMarkManifest(
        marks: <BookFinishMarkEntry>[_entry('a', 100), _entry('gone', 200)],
      );
      // host 库里只有 a、c：gone 推过去落不了地，不触发 POST。
      expect(
        bookFinishMarkManifestCovers(
          BookFinishMarkManifest(
            marks: <BookFinishMarkEntry>[_entry('a', 100)],
            heldKeys: const <String>{'a', 'c'},
          ),
          local,
          nowMs: now,
        ),
        isTrue,
      );
      // host 有 a 但戳更旧 / 有这本书但从没标过：照样要推。
      expect(
        bookFinishMarkManifestCovers(
          BookFinishMarkManifest(
            marks: <BookFinishMarkEntry>[_entry('a', 50)],
            heldKeys: const <String>{'a'},
          ),
          local,
          nowMs: now,
        ),
        isFalse,
      );
      expect(
        bookFinishMarkManifestCovers(
          const BookFinishMarkManifest(heldKeys: <String>{'a'}),
          local,
          nowMs: now,
        ),
        isFalse,
      );
    });

    test('books 字段往返：带了就解析成 heldKeys，不带 = null；坏条目报 FormatException', () {
      final BookFinishMarkManifest m = BookFinishMarkManifest.fromJson(
        jsonDecode(
          const BookFinishMarkManifest(
            heldKeys: <String>{'b', 'a'},
          ).canonicalJson(),
        ),
      );
      expect(m.heldKeys, <String>{'a', 'b'});
      expect(
        BookFinishMarkManifest.fromJson(
          const BookFinishMarkManifest().toJson(),
        ).heldKeys,
        isNull,
      );
      expect(
        () => BookFinishMarkManifest.fromJson(<String, Object?>{
          'version': 1,
          'marks': <Object?>[],
          'books': <Object?>[1],
        }),
        throwsFormatException,
      );
    });

    test('apply / loadLocal：只落本机有的书，较新的戳胜，取消同样落地', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      await db.insertEpubBook(_book('a'));
      await db.insertEpubBook(_book('b'));
      await db.setEpubBookCompleted(
        'b',
        DateTime.fromMillisecondsSinceEpoch(5000000),
        nowMs: 5000000,
      );
      const int now = 10000000;
      final int changed = await applyBookFinishMarkManifest(
        db,
        BookFinishMarkManifest(
          marks: <BookFinishMarkEntry>[
            _entry('a', 6000000, completedAt: 6000000),
            _entry('b', 7000000),
            _entry('ghost', 8000000, completedAt: 8000000),
          ],
        ),
        nowMs: now,
      );
      expect(changed, 2);
      expect(await db.getCompletedEpubBookKeys(), <String>{'a'});
      expect(
        (await loadLocalBookFinishMarkManifest(db)).marks,
        <BookFinishMarkEntry>[
          _entry('a', 6000000, completedAt: 6000000),
          _entry('b', 7000000),
        ],
      );
      // 重放幂等。
      expect(
        await applyBookFinishMarkManifest(
          db,
          await loadLocalBookFinishMarkManifest(db),
          nowMs: now,
        ),
        0,
      );
    });
  });

  group('host 端点 /api/library/book-finish-marks', () {
    const String token = 'book-finish-token';
    const String path = '/api/library/book-finish-marks';
    late FushiDatabase hostDb;
    late FushiSyncServer server;
    late HttpClient http;
    Completer<void>? lockHeld;
    int lockEntries = 0;

    setUp(() async {
      hostDb = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      await hostDb.insertEpubBook(_book('novel'));
      lockHeld = null;
      lockEntries = 0;
      final LocalLibraryHostService svc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory.systemTemp,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        runSyncStateExclusive: (Future<void> Function() body) async {
          lockEntries++;
          await lockHeld?.future;
          await body();
        },
      );
      server = partialSyncServer(
        syncDataDir: Directory.systemTemp.createTempSync('bfm_srv').path,
        port: 0,
        token: token,
        libraryService: svc,
      );
      await server.start();
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await server.stop();
      await hostDb.close();
    });

    Future<({int status, Object? json})> call(
      String method, {
      BookFinishMarkManifest? body,
    }) async {
      final HttpClientRequest req = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${server.port}$path'),
      );
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Basic ${base64.encode(utf8.encode('fushi:$token'))}',
      );
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(body.canonicalJson()));
      }
      final HttpClientResponse res = await req.close();
      final BytesBuilder bytes = BytesBuilder(copy: false);
      await res.forEach(bytes.add);
      final Uint8List raw = bytes.takeBytes();
      return (
        status: res.statusCode,
        json: raw.isEmpty ? null : jsonDecode(utf8.decode(raw)),
      );
    }

    test('GET 空库 → POST 标记落地 → GET 读回；较旧的戳不覆盖，较新的取消清掉', () async {
      final r0 = await call('GET');
      expect(r0.status, 200);
      expect(BookFinishMarkManifest.fromJson(r0.json).marks, isEmpty);

      final int now = DateTime.now().millisecondsSinceEpoch;
      final r1 = await call(
        'POST',
        body: BookFinishMarkManifest(
          marks: <BookFinishMarkEntry>[
            _entry('novel', now - 2000, completedAt: now - 2000),
            _entry('not-on-host', now - 2000, completedAt: now - 2000),
          ],
        ),
      );
      expect(r1.status, 200);
      expect(await hostDb.getCompletedEpubBookKeys(), <String>{'novel'});
      // 回的是并入后的 host 清单：host 库里没有的书不在里面。
      expect(
        BookFinishMarkManifest.fromJson(r1.json).marks,
        <BookFinishMarkEntry>[
          _entry('novel', now - 2000, completedAt: (now - 2000) ~/ 1000 * 1000),
        ],
      );
      final r2 = await call('GET');
      final BookFinishMarkManifest got = BookFinishMarkManifest.fromJson(
        r2.json,
      );
      expect(got.marks, BookFinishMarkManifest.fromJson(r1.json).marks);
      // GET 带 host 库里有哪些书：client 据此不再推 host 落不了地的标记。
      expect(got.heldKeys, contains('novel'));
      expect(got.heldKeys, isNot(contains('not-on-host')));
      expect(
        bookFinishMarkManifestCovers(
          got,
          BookFinishMarkManifest(
            marks: <BookFinishMarkEntry>[
              _entry('not-on-host', now - 2000, completedAt: now - 2000),
            ],
          ),
        ),
        isTrue,
        reason: 'host 库里没有的书：推过去也落不了地，不该每轮再 POST',
      );

      // 另一台设备更早写下的取消：戳更旧，不落。
      await call(
        'POST',
        body: BookFinishMarkManifest(
          marks: <BookFinishMarkEntry>[_entry('novel', now - 5000)],
        ),
      );
      expect(await hostDb.getCompletedEpubBookKeys(), <String>{'novel'});

      // 更新的取消：清掉。
      await call(
        'POST',
        body: BookFinishMarkManifest(
          marks: <BookFinishMarkEntry>[_entry('novel', now - 1000)],
        ),
      );
      expect(await hostDb.getCompletedEpubBookKeys(), isEmpty);
      expect(
        BookFinishMarkManifest.fromJson((await call('GET')).json).marks,
        <BookFinishMarkEntry>[_entry('novel', now - 1000)],
      );
    });

    test('POST 的并入在同步状态窄锁里：锁被占着时不落库，放开后才落', () async {
      lockHeld = Completer<void>();
      final int now = DateTime.now().millisecondsSinceEpoch;
      final Future<({int status, Object? json})> pending = call(
        'POST',
        body: BookFinishMarkManifest(
          marks: <BookFinishMarkEntry>[
            _entry('novel', now - 1000, completedAt: now - 1000),
          ],
        ),
      );
      // 等到请求真的走到锁口。
      for (int i = 0; i < 200 && lockEntries == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(lockEntries, 1);
      expect(await hostDb.getCompletedEpubBookKeys(), isEmpty);
      lockHeld!.complete();
      expect((await pending).status, 200);
      expect(await hostDb.getCompletedEpubBookKeys(), <String>{'novel'});
    });

    test('坏报文 400，不写库', () async {
      final HttpClientRequest req = await http.openUrl(
        'POST',
        Uri.parse('http://127.0.0.1:${server.port}$path'),
      );
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Basic ${base64.encode(utf8.encode('fushi:$token'))}',
      );
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode('[]'));
      final HttpClientResponse res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, 400);
      expect(lockEntries, 0);
    });
  });
}
