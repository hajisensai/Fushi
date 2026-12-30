// BUG-2169：非 Google Drive 云后端（OneDrive / Dropbox / WebDAV）出站瞬时错误重试
// 与 404/not_found 语义分离。
//
// 覆盖：
// 1. 共享分类器与 Retry-After 解析（含秒数、HTTP-date、封顶、类型优先级）；
// 2. OneDrive / Dropbox / WebDAV 三个后端出站路径：
//    - 404 / not_found 永不重试，抛出 isRetryable == false 的 SyncNotFoundError；
//    - 瞬时超时 / 断流 / 5xx / 429（采信 Retry-After）自动重试并成功；
//    - 非 429 的 4xx 与 507 配额永不重试；
//    - 耗尽重试后返回明确的 SyncBackendError（isRetryable == false）；
// 3. 负向测试：404 在 SyncManager 里不再触发清缓存重试；已耗尽重试的后端错误不再在
//    SyncManager 里叠成双重重试；
// 4. 负向守卫：SFTP / FTP 不得再包一层 retryTransientSync / isTransientSyncError。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/dropbox_sync_backend.dart';
import 'package:fushi/src/sync/onedrive_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_http.dart';
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_transient_error.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi/src/sync/webdav_sync_backend.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/source_guard.dart';

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

Future<EpubBookRow> _insertBook(FushiDatabase db, String title) async {
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: title,
      title: title,
      epubPath: '/fake/$title.epub',
      extractDir: rootRegistry.toStored('/fake/$title'),
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );
  return (await db.getAllEpubBooks()).single;
}

/// 仅用于验证 SyncManager 遇到 SyncNotFoundError 时不再走清缓存重试的最小假后端。
class _NotFoundOnListBackend implements SyncBackend {
  int clearCacheCalls = 0;
  int listSyncFilesCalls = 0;

  @override
  Future<String> findOrCreateRootFolder() async => 'root-1';

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) async => 'folder-1';

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async {
    listSyncFilesCalls++;
    throw SyncNotFoundError('Not found: $folderId');
  }

  @override
  void clearCache() => clearCacheCalls++;

  @override
  void restoreCache({
    String? rootFolderId,
    Map<String, String>? titleToFolderId,
  }) {}

  @override
  String? get cachedRootFolderId => 'root-1';

  @override
  Map<String, String> get cachedFolderIds => const <String, String>{
    'Book': 'folder-1',
  };

  @override
  void cacheBookFolderIds(List<SyncFileRef> folders) {}

  @override
  void evictFolderId(String folderId) {}

  @override
  Future<bool> get isAuthenticated async => true;

  @override
  Future<String?> get currentEmail async => null;

  @override
  Future<void> authenticate({required SyncRepository repo}) async {}

  @override
  Future<void> signOut({required SyncRepository repo}) async {}

  @override
  Future<bool> restoreAuth(SyncRepository repo) async => true;

  @override
  Future<void> refreshAuth() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('unexpected ${invocation.memberName}');
}

const String _minimalDav207 =
    '<?xml version="1.0" encoding="utf-8"?>'
    '<d:multistatus xmlns:d="DAV:">'
    '<d:response>'
    '<d:href>/dav/fushi-data/Book/</d:href>'
    '<d:propstat><d:prop>'
    '<d:resourcetype><d:collection/></d:resourcetype>'
    '<d:displayname>Book</d:displayname>'
    '</d:prop></d:propstat>'
    '</d:response>'
    '</d:multistatus>';

void main() {
  group('sync_transient_error 共享分类与 Retry-After 解析', () {
    test('isTransientSyncHttpStatus 精确涵盖瞬时状态码并排除 507 与非 408/429 4xx', () {
      for (final int code in const <int>[408, 429, 500, 502, 503, 504]) {
        expect(isTransientSyncHttpStatus(code), isTrue, reason: 'HTTP $code');
      }
      for (final int code in const <int>[
        200,
        204,
        207,
        400,
        401,
        403,
        404,
        405,
        409,
        412,
        422,
        507,
      ]) {
        expect(isTransientSyncHttpStatus(code), isFalse, reason: 'HTTP $code');
      }
    });

    test('parseSyncRetryAfter 支持整数秒、HTTP-date（注入时钟）、负值归零与上限封顶', () {
      final DateTime fixedNow = DateTime.utc(2026, 9, 6, 12, 0, 0);
      expect(parseSyncRetryAfter(null), isNull);
      expect(parseSyncRetryAfter('  '), isNull);
      expect(parseSyncRetryAfter('garbage'), isNull);
      expect(parseSyncRetryAfter('7'), const Duration(seconds: 7));
      expect(parseSyncRetryAfter('0'), Duration.zero);
      expect(parseSyncRetryAfter('-3'), Duration.zero);
      expect(
        parseSyncRetryAfter('999999', maxDelay: const Duration(seconds: 60)),
        const Duration(seconds: 60),
      );
      expect(
        parseSyncRetryAfter(
          'Sun, 06 Sep 2026 12:00:15 GMT',
          clock: () => fixedNow,
        ),
        const Duration(seconds: 15),
      );
      expect(
        parseSyncRetryAfter(
          'Sun, 06 Sep 2026 11:59:50 GMT',
          clock: () => fixedNow,
        ),
        Duration.zero,
      );
    });

    test('类型优先：带 timeout/socket 字样的 404 / 鉴权 / 不可重试错误绝不被误判为瞬时', () {
      expect(
        isTransientSyncError(SyncNotFoundError('Not found: timeout_book.json')),
        isFalse,
      );
      expect(isTransientSyncError(SyncAuthError('401 timeout token')), isFalse);
      expect(
        isTransientSyncError(
          SyncBackendError('HTTP 400 connection reset in field'),
        ),
        isFalse,
      );
      expect(
        isTransientSyncError(http.ClientException('connection closed')),
        isTrue,
      );
      expect(
        isTransientSyncError(
          SyncTransientHttpError('HTTP 503', statusCode: 503),
        ),
        isTrue,
      );
    });
  });

  group('OneDriveSyncBackend 出站瞬时重试与 404 语义分离 (BUG-2169)', () {
    late List<Duration> sleeps;
    late Directory tmp;
    final OneDriveSyncBackend backend = OneDriveSyncBackend.instance;

    setUp(() async {
      sleeps = <Duration>[];
      tmp = await Directory.systemTemp.createTemp('od_retry_test');
      backend
        ..clearCache()
        ..debugSetAccessToken('token-1');
      OneDriveSyncBackend.debugRetrySleep = (Duration d) async => sleeps.add(d);
      OneDriveSyncBackend.debugClock = () => DateTime.utc(2026, 9, 6, 12, 0, 0);
      OneDriveSyncBackend.debugMaxRetryAttempts = null;
    });

    tearDown(() async {
      debugSetSyncHttpClient(null);
      backend
        ..clearCache()
        ..debugSetAccessToken(null);
      OneDriveSyncBackend.debugRetrySleep = null;
      OneDriveSyncBackend.debugClock = null;
      OneDriveSyncBackend.debugMaxRetryAttempts = null;
      await tmp.delete(recursive: true);
    });

    test('404 永不重试且抛出 SyncNotFoundError(isRetryable: false)', () async {
      int calls = 0;
      debugSetSyncHttpClient(
        MockClient((http.Request req) async {
          calls++;
          return http.Response('{"error":{"code":"itemNotFound"}}', 404);
        }),
      );

      await expectLater(
        backend.listBooks('missing-root'),
        throwsA(
          isA<SyncNotFoundError>().having(
            (SyncNotFoundError e) => e.isRetryable,
            'isRetryable',
            isFalse,
          ),
        ),
      );
      expect(calls, 1);
      expect(sleeps, isEmpty);
    });

    test('瞬时 TimeoutException / SocketException 重试后成功', () async {
      int calls = 0;
      debugSetSyncHttpClient(
        MockClient((http.Request req) async {
          calls++;
          if (calls == 1) throw TimeoutException('timed out');
          if (calls == 2) throw const SocketException('connection reset');
          return http.Response(
            jsonEncode(<String, Object>{
              'value': <Object>[
                <String, Object>{
                  'id': 'f1',
                  'name': 'Book A',
                  'folder': <String, Object>{},
                },
              ],
            }),
            200,
          );
        }),
      );

      final List<SyncFileRef> books = await backend.listBooks('root-1');
      expect(books.map((SyncFileRef b) => b.name), <String>['Book A']);
      expect(calls, 3);
      expect(sleeps, <Duration>[
        kSyncTransientRetryBackoff,
        kSyncTransientRetryBackoff * 2,
      ]);
    });

    test('503 与 429 重试并采信 Retry-After（秒数与 HTTP-date）后成功', () async {
      int calls = 0;
      debugSetSyncHttpClient(
        MockClient((http.Request req) async {
          calls++;
          if (calls == 1) {
            return http.Response(
              'throttled',
              429,
              headers: <String, String>{'retry-after': '5'},
            );
          }
          if (calls == 2) {
            return http.Response(
              'unavailable',
              503,
              headers: <String, String>{
                'retry-after': 'Sun, 06 Sep 2026 12:00:12 GMT',
              },
            );
          }
          return http.Response(
            jsonEncode(<String, Object>{'value': <Object>[]}),
            200,
          );
        }),
      );

      final List<SyncFileRef> books = await backend.listBooks('root-1');
      expect(books, isEmpty);
      expect(calls, 3);
      expect(sleeps, <Duration>[
        const Duration(seconds: 5),
        const Duration(seconds: 12),
      ]);
    });

    test('非 429 的 4xx 与 507 配额永不重试', () async {
      for (final int status in const <int>[400, 401, 403, 404, 409, 507]) {
        int calls = 0;
        sleeps.clear();
        debugSetSyncHttpClient(
          MockClient((http.Request req) async {
            calls++;
            return http.Response('err-$status', status);
          }),
        );
        await expectLater(
          backend.listBooks('root-1'),
          throwsA(
            status == 401
                ? isA<SyncAuthError>()
                : status == 404
                ? isA<SyncNotFoundError>()
                : isA<SyncBackendError>(),
          ),
        );
        expect(calls, 1, reason: 'HTTP $status 必须不重试');
        expect(sleeps, isEmpty, reason: 'HTTP $status 不应等待退避');
      }
    });

    test('ensureBookFolder：503 耗尽重试后绝不误当成 404 去新建文件夹', () async {
      final List<String> methods = <String>[];
      OneDriveSyncBackend.debugMaxRetryAttempts = 3;
      debugSetSyncHttpClient(
        MockClient((http.Request req) async {
          methods.add(req.method);
          return http.Response('service unavailable', 503);
        }),
      );

      await expectLater(
        backend.ensureBookFolder(bookTitle: 'Book A', rootFolderId: 'root-1'),
        throwsA(
          isA<SyncBackendError>()
              .having(
                (SyncBackendError e) => e.message,
                'message',
                contains('503'),
              )
              .having(
                (SyncBackendError e) => e.isRetryable,
                'isRetryable',
                isFalse,
              ),
        ),
      );
      expect(methods, <String>['GET', 'GET', 'GET']);
      expect(sleeps, hasLength(2));
    });

    test('耗尽网络超时重试后返回明确 SyncBackendError(isRetryable: false)', () async {
      int calls = 0;
      OneDriveSyncBackend.debugMaxRetryAttempts = 3;
      debugSetSyncHttpClient(
        MockClient((http.Request req) async {
          calls++;
          throw TimeoutException('graph timeout');
        }),
      );

      await expectLater(
        backend.listBooks('root-1'),
        throwsA(
          isA<SyncBackendError>()
              .having(
                (SyncBackendError e) => e.message,
                'message',
                contains('TimeoutException'),
              )
              .having(
                (SyncBackendError e) => e.isRetryable,
                'isRetryable',
                isFalse,
              ),
        ),
      );
      expect(calls, 3);
      expect(sleeps, hasLength(2));
    });

    test('小文件 uploadContentFile 与 downloadContentFile 遇到瞬时故障重试后成功', () async {
      final File src = File('${tmp.path}/in.epub')..writeAsStringSync('hello');
      final File dst = File('${tmp.path}/out.epub');
      int putCalls = 0;
      int dlCalls = 0;
      debugSetSyncHttpClient(
        MockClient((http.Request req) async {
          if (req.method == 'PUT') {
            putCalls++;
            if (putCalls == 1) throw const SocketException('reset');
            return http.Response('{"id":"item-1"}', 200);
          }
          if (req.url.path.contains('/me/drive/items/item-1')) {
            return http.Response(
              jsonEncode(<String, Object>{
                '@microsoft.graph.downloadUrl': 'https://dl.example/item-1',
              }),
              200,
            );
          }
          dlCalls++;
          if (dlCalls == 1) return http.Response('busy', 503);
          return http.Response('hello', 200);
        }),
      );

      await backend.uploadContentFile(
        folderId: 'folder-1',
        fileName: 'in.epub',
        file: src,
      );
      await backend.downloadContentFile(fileId: 'item-1', destination: dst);
      expect(putCalls, 2);
      expect(dlCalls, 2);
      expect(await dst.readAsString(), 'hello');
    });
  });

  group('DropboxSyncBackend 出站瞬时重试与 404/not_found 语义分离 (BUG-2169)', () {
    late List<Duration> sleeps;
    late Directory tmp;
    final DropboxSyncBackend backend = DropboxSyncBackend.instance;

    setUp(() async {
      sleeps = <Duration>[];
      tmp = await Directory.systemTemp.createTemp('dbx_retry_test');
      backend
        ..clearCache()
        ..debugSetAccessToken('token-dbx');
      DropboxSyncBackend.debugRetrySleep = (Duration d) async => sleeps.add(d);
      DropboxSyncBackend.debugClock = () => DateTime.utc(2026, 9, 6, 12, 0, 0);
      DropboxSyncBackend.debugMaxRetryAttempts = null;
    });

    tearDown(() async {
      debugSetSyncHttpClient(null);
      backend
        ..clearCache()
        ..debugSetAccessToken(null);
      DropboxSyncBackend.debugRetrySleep = null;
      DropboxSyncBackend.debugClock = null;
      DropboxSyncBackend.debugMaxRetryAttempts = null;
      await tmp.delete(recursive: true);
    });

    test(
      '409 not_found 永不重试且抛出 SyncNotFoundError(isRetryable: false)',
      () async {
        int calls = 0;
        debugSetSyncHttpClient(
          MockClient((http.Request req) async {
            calls++;
            return http.Response(
              jsonEncode(<String, Object>{
                'error_summary': 'path/not_found/',
                'error': <String, Object>{
                  '.tag': 'path',
                  'path': <String, Object>{'.tag': 'not_found'},
                },
              }),
              409,
            );
          }),
        );

        await expectLater(
          backend.listBooks('/fushi-data'),
          throwsA(
            isA<SyncNotFoundError>()
                .having(
                  (SyncNotFoundError e) => e.statusCode,
                  'statusCode',
                  409,
                )
                .having(
                  (SyncNotFoundError e) => e.isRetryable,
                  'isRetryable',
                  isFalse,
                ),
          ),
        );
        expect(calls, 1);
        expect(sleeps, isEmpty);
      },
    );

    test(
      '429（采信 Retry-After）、503、409 too_many_write_operations 与超时重试后成功',
      () async {
        int calls = 0;
        debugSetSyncHttpClient(
          MockClient((http.Request req) async {
            calls++;
            if (calls == 1) throw TimeoutException('dbx timeout');
            if (calls == 2) {
              return http.Response(
                'rate limited',
                429,
                headers: <String, String>{'retry-after': '4'},
              );
            }
            if (calls == 3) {
              return http.Response(
                jsonEncode(<String, Object>{
                  'error': <String, Object>{
                    '.tag': 'too_many_write_operations',
                  },
                }),
                409,
                headers: <String, String>{'retry-after': '2'},
              );
            }
            return http.Response(
              jsonEncode(<String, Object>{
                'entries': <Object>[
                  <String, Object>{
                    '.tag': 'folder',
                    'name': 'Book D',
                    'path_lower': '/fushi-data/book d',
                    'path_display': '/fushi-data/Book D',
                  },
                ],
                'has_more': false,
              }),
              200,
            );
          }),
        );

        final List<SyncFileRef> books = await backend.listBooks('/fushi-data');
        expect(books.map((SyncFileRef b) => b.name), <String>['Book D']);
        expect(calls, 4);
        expect(sleeps, <Duration>[
          kSyncTransientRetryBackoff,
          const Duration(seconds: 4),
          const Duration(seconds: 2),
        ]);
      },
    );

    test('非 429 的 4xx 与 507 永不重试', () async {
      for (final int status in const <int>[400, 401, 403, 404, 507]) {
        int calls = 0;
        sleeps.clear();
        debugSetSyncHttpClient(
          MockClient((http.Request req) async {
            calls++;
            return http.Response('err-$status', status);
          }),
        );
        await expectLater(
          backend.listBooks('/fushi-data'),
          throwsA(
            status == 401
                ? isA<SyncAuthError>()
                : status == 404
                ? isA<SyncNotFoundError>()
                : isA<SyncBackendError>(),
          ),
        );
        expect(calls, 1, reason: 'HTTP $status 必须不重试');
        expect(sleeps, isEmpty);
      }
    });

    test('内容上传与下载遇到瞬时故障重试后成功，耗尽重试抛明确错误', () async {
      final File src = File('${tmp.path}/in.bin')..writeAsStringSync('payload');
      final File dst = File('${tmp.path}/out.bin');
      int upCalls = 0;
      int dlCalls = 0;
      debugSetSyncHttpClient(
        MockClient((http.Request req) async {
          if (req.url.path.endsWith('/files/upload')) {
            upCalls++;
            if (upCalls == 1) return http.Response('gw', 502);
            return http.Response('{"name":"in.bin"}', 200);
          }
          dlCalls++;
          if (dlCalls == 1) throw http.ClientException('connection dropped');
          return http.Response('payload', 200);
        }),
      );

      await backend.uploadContentFile(
        folderId: '/fushi-data/Book',
        fileName: 'in.bin',
        file: src,
      );
      await backend.downloadContentFile(
        fileId: '/fushi-data/Book/in.bin',
        destination: dst,
      );
      expect(upCalls, 2);
      expect(dlCalls, 2);
      expect(await dst.readAsString(), 'payload');

      // 耗尽重试返回清晰 SyncBackendError 且 isRetryable == false。
      int exhausted = 0;
      DropboxSyncBackend.debugMaxRetryAttempts = 3;
      debugSetSyncHttpClient(
        MockClient((http.Request req) async {
          exhausted++;
          return http.Response('down', 503);
        }),
      );
      await expectLater(
        backend.listBooks('/fushi-data'),
        throwsA(
          isA<SyncBackendError>()
              .having(
                (SyncBackendError e) => e.message,
                'message',
                contains('503'),
              )
              .having(
                (SyncBackendError e) => e.isRetryable,
                'isRetryable',
                isFalse,
              ),
        ),
      );
      expect(exhausted, 3);
    });
  });

  group('WebDavOps / WebDavSyncBackend 出站瞬时重试与 404 语义分离 (BUG-2169)', () {
    late HttpServer server;
    late String base;
    late List<Duration> sleeps;
    late Directory tmp;
    late Future<void> Function(HttpRequest req) handler;

    setUp(() async {
      sleeps = <Duration>[];
      tmp = await Directory.systemTemp.createTemp('dav_retry_test');
      handler = (HttpRequest req) async {
        req.response.statusCode = 200;
        await req.response.close();
      };
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}/dav';
      server.listen((HttpRequest req) => handler(req));
    });

    tearDown(() async {
      WebDavSyncBackend.instance.debugSetOps(null);
      WebDavSyncBackend.debugRetrySleep = null;
      WebDavSyncBackend.debugClock = null;
      WebDavSyncBackend.debugMaxRetryAttempts = null;
      await server.close(force: true);
      await tmp.delete(recursive: true);
    });

    WebDavOps createOps({int maxAttempts = 4, Duration? requestTimeout}) =>
        WebDavOps(
          baseUrl: base,
          username: 'u',
          password: 'p',
          requestTimeout: requestTimeout,
          transientRetryMaxAttempts: maxAttempts,
          retrySleep: (Duration d) async => sleeps.add(d),
          clock: () => DateTime.utc(2026, 9, 6, 12, 0, 0),
        );

    test(
      '404 在 PROPFIND 与 GET 上永不重试，抛出 SyncNotFoundError(isRetryable: false)',
      () async {
        int calls = 0;
        handler = (HttpRequest req) async {
          calls++;
          await req.drain<void>();
          req.response.statusCode = 404;
          await req.response.close();
        };
        final WebDavOps ops = createOps();
        addTearDown(() => ops.close(force: true));

        await expectLater(
          ops.propfindChildren('$base/fushi-data/missing/'),
          throwsA(
            isA<SyncNotFoundError>().having(
              (SyncNotFoundError e) => e.isRetryable,
              'isRetryable',
              isFalse,
            ),
          ),
        );
        expect(calls, 1);
        expect(sleeps, isEmpty);

        await expectLater(
          ops.downloadBytes('$base/fushi-data/missing.json', maxBytes: 1024),
          throwsA(
            isA<SyncNotFoundError>().having(
              (SyncNotFoundError e) => e.isRetryable,
              'isRetryable',
              isFalse,
            ),
          ),
        );
        expect(calls, 2);
        expect(sleeps, isEmpty);
      },
    );

    test('503、429（采信 Retry-After）与断流在 PROPFIND 上重试后成功', () async {
      int calls = 0;
      handler = (HttpRequest req) async {
        calls++;
        await req.drain<void>();
        if (calls == 1) {
          // 模拟服务端直接掐断 TCP 连接（HttpException / Connection closed）。
          final Socket raw = await req.response.detachSocket(
            writeHeaders: false,
          );
          raw.destroy();
          return;
        }
        if (calls == 2) {
          req.response
            ..statusCode = 429
            ..headers.set(HttpHeaders.retryAfterHeader, '6');
          await req.response.close();
          return;
        }
        if (calls == 3) {
          req.response
            ..statusCode = 503
            ..headers.set(
              HttpHeaders.retryAfterHeader,
              'Sun, 06 Sep 2026 12:00:09 GMT',
            );
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 207
          ..headers.contentType = ContentType('application', 'xml')
          ..write(_minimalDav207);
        await req.response.close();
      };

      final WebDavOps ops = createOps();
      addTearDown(() => ops.close(force: true));

      final List<DavEntry> entries = await ops.propfindChildren(
        '$base/fushi-data/',
      );
      expect(entries, hasLength(1));
      expect(entries.single.displayName, 'Book');
      expect(calls, 4);
      expect(sleeps, <Duration>[
        kSyncTransientRetryBackoff,
        const Duration(seconds: 6),
        const Duration(seconds: 9),
      ]);
    });

    test('非 429 的 4xx 与 507 永不重试', () async {
      final WebDavOps ops = createOps();
      addTearDown(() => ops.close(force: true));

      for (final int status in const <int>[400, 401, 403, 404, 412, 507]) {
        int calls = 0;
        sleeps.clear();
        handler = (HttpRequest req) async {
          calls++;
          await req.drain<void>();
          req.response.statusCode = status;
          await req.response.close();
        };
        await expectLater(
          ops.putBytes('$base/fushi-data/a.json', <int>[
            1,
            2,
          ], 'application/json'),
          throwsA(
            (status == 401 || status == 403)
                ? isA<SyncAuthError>()
                : status == 404
                ? isA<SyncNotFoundError>()
                : isA<SyncBackendError>(),
          ),
        );
        expect(calls, 1, reason: 'HTTP $status 必须不重试');
        expect(sleeps, isEmpty);
      }
    });

    test('WebDavSyncBackend 内容上传/下载遇到 503 重试后成功；耗尽重试抛明确错误', () async {
      final File src = File('${tmp.path}/book.epub')..writeAsStringSync('epub');
      final File dst = File('${tmp.path}/out.epub');
      int putCalls = 0;
      int getCalls = 0;
      handler = (HttpRequest req) async {
        await req.drain<void>();
        if (req.method == 'PUT') {
          putCalls++;
          req.response.statusCode = putCalls == 1 ? 503 : 201;
          await req.response.close();
          return;
        }
        getCalls++;
        if (getCalls == 1) {
          req.response.statusCode = 502;
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 200
          ..write('epub');
        await req.response.close();
      };

      final WebDavOps ops = createOps(maxAttempts: 3);
      addTearDown(() => ops.close(force: true));
      WebDavSyncBackend.instance.debugSetOps(ops);

      await WebDavSyncBackend.instance.uploadContentFile(
        folderId: '$base/fushi-data/Book/',
        fileName: 'book.epub',
        file: src,
      );
      await WebDavSyncBackend.instance.downloadContentFile(
        fileId: '$base/fushi-data/Book/book.epub',
        destination: dst,
      );
      expect(putCalls, 2);
      expect(getCalls, 2);
      expect(await dst.readAsString(), 'epub');

      // 持续 503 耗尽重试后返回明确 SyncBackendError(isRetryable: false)。
      int exhausted = 0;
      handler = (HttpRequest req) async {
        exhausted++;
        await req.drain<void>();
        req.response.statusCode = 503;
        await req.response.close();
      };
      await expectLater(
        ops.downloadBytes('$base/fushi-data/Book/x.json', maxBytes: 1024),
        throwsA(
          isA<SyncBackendError>()
              .having(
                (SyncBackendError e) => e.message,
                'message',
                contains('503'),
              )
              .having(
                (SyncBackendError e) => e.isRetryable,
                'isRetryable',
                isFalse,
              ),
        ),
      );
      expect(exhausted, 3);
    });
  });

  group('BUG-2169 负向测试：404 不走清缓存重试、耗尽不双重重试、SFTP/FTP 不重复包裹', () {
    test('404（SyncNotFoundError）在 SyncManager.syncBook 里不再触发清缓存重试', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final EpubBookRow book = await _insertBook(db, 'Book');
      final _NotFoundOnListBackend backend = _NotFoundOnListBackend();
      final SyncManager manager = SyncManager(db: db, backend: backend);

      final SyncBookResult result = await manager.syncBook(
        book: book,
        syncStats: false,
        statsSyncMode: StatisticsSyncMode.merge,
        syncAudioBook: false,
      );

      expect(result.error, isNotNull);
      expect(
        backend.listSyncFilesCalls,
        1,
        reason: '404 不应触发 SyncManager 重跑 _syncBookOnce',
      );
      expect(backend.clearCacheCalls, 0, reason: '404 不应触发 SyncManager 清缓存重试');
    });

    test(
      'OneDrive 持续 503 耗尽重试后在 SyncManager.syncBook 里不触发第二次重试循环（无双重重试）',
      () async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        final EpubBookRow book = await _insertBook(db, 'Book');

        int httpCalls = 0;
        final List<Duration> sleeps = <Duration>[];
        OneDriveSyncBackend.debugRetrySleep = (Duration d) async =>
            sleeps.add(d);
        OneDriveSyncBackend.debugMaxRetryAttempts = 3;
        OneDriveSyncBackend.instance
          ..clearCache()
          ..debugSetAccessToken('t');
        debugSetSyncHttpClient(
          MockClient((http.Request req) async {
            httpCalls++;
            return http.Response('unavailable', 503);
          }),
        );
        addTearDown(() {
          debugSetSyncHttpClient(null);
          OneDriveSyncBackend.debugRetrySleep = null;
          OneDriveSyncBackend.debugMaxRetryAttempts = null;
          OneDriveSyncBackend.instance
            ..clearCache()
            ..debugSetAccessToken(null);
        });

        final SyncManager manager = SyncManager(
          db: db,
          backend: OneDriveSyncBackend.instance,
        );
        final SyncBookResult result = await manager.syncBook(
          book: book,
          syncStats: false,
          statsSyncMode: StatisticsSyncMode.merge,
          syncAudioBook: false,
        );

        expect(result.error, contains('503'));
        expect(
          httpCalls,
          3,
          reason: '只重试后端一层（3 次），不得叠成 SyncManager 的 2×3 = 6 次',
        );
        expect(sleeps, hasLength(2));
      },
    );

    test(
      '源码负向守卫：SFTP 与 FTP 不得再接入 retryTransientSync / isTransientSyncError',
      () {
        for (final String path in const <String>[
          'lib/src/sync/sftp_sync_backend.dart',
          'lib/src/sync/ftp_sync_backend.dart',
        ]) {
          final String src = maskComments(File(path).readAsStringSync());
          expect(
            src,
            isNot(contains('retryTransientSync')),
            reason: '$path 已有自身重试契约，再包会造成双重重试（BUG-2169）',
          );
          expect(
            src,
            isNot(contains('runSyncOutboundWithRetry')),
            reason: '$path 不得再包一层出站重试（BUG-2169）',
          );
          expect(
            src,
            isNot(contains('isTransientSyncError')),
            reason: '$path 不得重复接入 isTransientSyncError（BUG-2169）',
          );
        }
      },
    );
  });
}
