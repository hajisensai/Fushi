// BUG-2169：缓存的书文件夹 / 同步根在别处被删掉之后，同步要作废它（内存与磁盘两份）、
// 重新解析，而不是每轮都打向旧定位符失败。SFTP / FTP 的同一路径在
// `sftp_ftp_staged_upload_test.dart` 里对着各自的假服务端跑。

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/dropbox_sync_backend.dart';
import 'package:fushi/src/sync/onedrive_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_folder_recovery.dart';
import 'package:fushi/src/sync/sync_http.dart';
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi/src/sync/webdav_sync_backend.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/sync_root_folder.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _root = '/$kSyncRootFolderName';

/// 远端目录树：路径 → id（重建后 id 会变，OneDrive 就是这样）。
class _Tree {
  final Map<String, String> ids = <String, String>{};
  int _next = 0;

  void create(String path) => ids.putIfAbsent(path, () => 'id${_next++}');

  void delete(String path) =>
      ids.removeWhere((String p, _) => p == path || p.startsWith('$path/'));

  String? pathOf(String id) {
    for (final MapEntry<String, String> e in ids.entries) {
      if (e.value == id) return e.key;
    }
    return null;
  }

  http.Response oneDrive(http.Request req) {
    http.Response folder(String path) => http.Response(
      jsonEncode(<String, Object>{'id': ids[path]!, 'name': path}),
      200,
    );
    final http.Response missing = http.Response('{}', 404);
    final String path = Uri.decodeFull(
      req.url.path,
    ).replaceFirst('/v1.0/me/drive', '');
    if (path == '/root/children') {
      create(_root);
      return folder(_root);
    }
    if (path.startsWith('/root:')) {
      final String p = path.substring('/root:'.length);
      return ids.containsKey(p) ? folder(p) : missing;
    }
    // `/items/<id>:/<子路径>` 或 `/items/<id>/children`。
    expect(path, matches(r'^/items/id\d+(:/.+|/children)$'));
    final String id = path.split('/')[2].split(':').first;
    final String? parent = pathOf(id);
    if (parent == null) return missing;
    if (!path.endsWith('$id/children')) {
      final String p = '$parent/${path.substring('/items/$id:/'.length)}';
      return ids.containsKey(p) ? folder(p) : missing;
    }
    if (req.method == 'POST') {
      final String p = '$parent/${(jsonDecode(req.body) as Map)['name']}';
      create(p);
      return folder(p);
    }
    return http.Response('{"value":[]}', 200);
  }

  http.Response dropbox(http.Request req) {
    final String path =
        (jsonDecode(req.body) as Map<String, dynamic>)['path'] as String;
    if (req.url.path.endsWith('/create_folder_v2')) {
      create(path.substring(0, path.lastIndexOf('/')));
      create(path);
      return http.Response('{"metadata":{}}', 200);
    }
    if (!ids.containsKey(path)) {
      return http.Response(
        '{"error_summary":"path/not_found/",'
        '"error":{".tag":"path","path":{".tag":"not_found"}}}',
        409,
      );
    }
    return req.url.path.endsWith('/list_folder')
        ? http.Response('{"entries":[],"has_more":false,"cursor":"c"}', 200)
        : http.Response('{"name":"x"}', 200);
  }

  Future<void> webDav(HttpRequest req) async {
    await req.drain<void>();
    String path = Uri.decodeFull(req.uri.path);
    if (path.endsWith('/')) path = path.substring(0, path.length - 1);
    if (req.method == 'MKCOL') {
      final String parent = path.substring(0, path.lastIndexOf('/'));
      if (parent.isEmpty || ids.containsKey(parent)) {
        create(path);
        req.response.statusCode = 201;
      } else {
        req.response.statusCode = 409; // RFC 4918 §9.3.1
      }
    } else if (ids.containsKey(path)) {
      req.response.statusCode = 207;
      req.response.write('<d:multistatus xmlns:d="DAV:"/>');
    } else {
      req.response.statusCode = 404;
    }
    await req.response.close();
  }
}

/// 只有缓存行为真实的后端：[missing] 里的文件夹一碰就是「不存在」。
class _FakeBackend with SyncFolderCache implements SyncBackend {
  final Set<String> missing = <String>{};
  final List<String> listed = <String>[];
  int _folders = 0;
  int _roots = 0;

  @override
  Future<String> findOrCreateRootFolder() async =>
      rootFolderIdCache ??= 'root-new${_roots++}';

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) async {
    final String? cached = folderIdCache[bookTitle];
    if (cached != null) return cached;
    if (missing.contains(rootFolderId)) throw SyncNotFoundError(rootFolderId);
    return folderIdCache[bookTitle] = 'folder-new${_folders++}';
  }

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async {
    listed.add(folderId);
    if (missing.contains(folderId)) throw SyncNotFoundError(folderId);
    return const SyncFileTrio();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('unexpected ${invocation.memberName}');
}

void main() {
  late FushiDatabase db;
  late SyncRepository repo;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
  });
  tearDown(() => db.close());

  Future<SyncBookResult> sync(SyncBackend backend) async {
    if ((await db.getAllEpubBooks()).isEmpty) {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'Book',
          title: 'Book',
          epubPath: '/fake/book.epub',
          extractDir: rootRegistry.toStored('/fake/book'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
    }
    return SyncManager(db: db, backend: backend).syncBook(
      book: (await db.getAllEpubBooks()).single,
      syncStats: false,
      statsSyncMode: StatisticsSyncMode.merge,
      syncAudioBook: false,
    );
  }

  group('SyncManager.syncBook', () {
    const SyncChannelScope scope = SyncChannelScope.unscoped;

    test('文件夹定位符来自磁盘缓存且已不存在：作废这一本、重建成功，别的书不动', () async {
      await repo.setRootFolderId(scope, 'root');
      await repo.setFolderCache(scope, <String, String>{
        'Book': 'old',
        'Other': 'keep',
      });
      final _FakeBackend backend = _FakeBackend()..missing.add('old');

      expect((await sync(backend)).error, isNull);
      expect(backend.listed, <String>['old', 'folder-new0']);
      expect(await repo.getFolderCache(scope), <String, String>{
        'Book': 'folder-new0',
        'Other': 'keep',
      });
      expect(await repo.getRootFolderId(scope), 'root');
    });

    test('根也没了：根与它下面的映射一起作废，按名重新解析', () async {
      await repo.setRootFolderId(scope, 'root');
      await repo.setFolderCache(scope, <String, String>{
        'Book': 'old',
        'Other': 'gone-too',
      });
      final _FakeBackend backend = _FakeBackend()
        ..missing.addAll(<String>['old', 'root']);

      expect((await sync(backend)).error, isNull);
      expect(backend.listed, <String>['old', 'folder-new0']);
      expect(await repo.getRootFolderId(scope), 'root-new0');
      expect(await repo.getFolderCache(scope), <String, String>{
        'Book': 'folder-new0',
      });
    });

    test('刚解析出来的文件夹仍不存在：真失败，不重试', () async {
      final _FakeBackend backend = _FakeBackend()..missing.add('folder-new0');
      expect((await sync(backend)).error, isNotNull);
      expect(backend.listed, <String>['folder-new0']);
    });

    test('作废之后重建的也不存在：只多试一次', () async {
      await repo.setRootFolderId(scope, 'root');
      await repo.setFolderCache(scope, <String, String>{'Book': 'old'});
      final _FakeBackend backend = _FakeBackend()
        ..missing.addAll(<String>['old', 'folder-new0']);
      expect((await sync(backend)).error, isNotNull);
      expect(backend.listed, <String>['old', 'folder-new0']);
    });
  });

  group('sync_folder_recovery', () {
    test('withSyncRoot：缓存的根已不存在时重新解析再跑；刚解析的不再试', () async {
      final _FakeBackend backend = _FakeBackend()
        ..restoreCache(
          rootFolderId: 'root',
          titleToFolderId: <String, String>{'A': 'a'},
        )
        ..missing.add('root');
      final List<String> seen = <String>[];
      Future<String> op(String root) async {
        seen.add(root);
        if (backend.missing.contains(root)) throw SyncNotFoundError(root);
        return root;
      }

      expect(await withSyncRoot(backend, repo, op), 'root-new0');
      expect(seen, <String>['root', 'root-new0']);
      expect(backend.cachedFolderIds, isEmpty);

      final _FakeBackend fresh = _FakeBackend()..missing.add('root-new0');
      seen.clear();
      await expectLater(
        withSyncRoot(fresh, repo, (String root) async {
          seen.add(root);
          throw SyncNotFoundError(root);
        }),
        throwsA(isA<SyncNotFoundError>()),
      );
      expect(seen, <String>['root-new0']);
    });

    test('withBookFolder：缓存的书文件夹已不存在时重建再跑', () async {
      final _FakeBackend backend = _FakeBackend()
        ..restoreCache(
          rootFolderId: 'root',
          titleToFolderId: <String, String>{'A': 'a', 'B': 'b'},
        );
      final List<String> seen = <String>[];
      expect(
        await withBookFolder(
          backend,
          repo,
          bookTitle: 'A',
          rootFolderId: 'root',
          op: (String id) async {
            seen.add(id);
            if (id == 'a') throw SyncNotFoundError(id);
            return id;
          },
        ),
        'folder-new0',
      );
      expect(seen, <String>['a', 'folder-new0']);
      expect(backend.cachedFolderIds['B'], 'b');
    });

    test('refreshSyncRoot：根没变时书映射保留，变了就一起作废', () async {
      final _FakeBackend backend = _FakeBackend()
        ..restoreCache(
          rootFolderId: 'root-new0',
          titleToFolderId: <String, String>{'A': 'a'},
        );
      expect(await refreshSyncRoot(backend, repo), 'root-new0');
      expect(backend.cachedFolderIds, <String, String>{'A': 'a'});
      expect(await refreshSyncRoot(backend, repo), startsWith('root-new'));
      expect(backend.cachedFolderIds, isEmpty);
    });
  });

  group('真实后端', () {
    late _Tree tree;
    HttpServer? server;

    setUp(() => tree = _Tree());
    tearDown(() async {
      debugSetSyncHttpClient(null);
      OneDriveSyncBackend.instance
        ..clearCache()
        ..debugSetAccessToken(null);
      DropboxSyncBackend.instance
        ..clearCache()
        ..debugSetAccessToken(null);
      WebDavSyncBackend.instance
        ..clearCache()
        ..debugSetOps(null);
      await server?.close(force: true);
      server = null;
    });

    final Map<String, Future<SyncBackend> Function()> backends =
        <String, Future<SyncBackend> Function()>{
          'OneDrive': () async {
            debugSetSyncHttpClient(
              MockClient((http.Request r) async => tree.oneDrive(r)),
            );
            return OneDriveSyncBackend.instance..debugSetAccessToken('t');
          },
          'Dropbox': () async {
            debugSetSyncHttpClient(
              MockClient((http.Request r) async => tree.dropbox(r)),
            );
            return DropboxSyncBackend.instance..debugSetAccessToken('t');
          },
          'WebDAV': () async {
            final HttpServer s = server = await HttpServer.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            s.listen(tree.webDav);
            return WebDavSyncBackend.instance..debugSetOps(
              WebDavOps(
                baseUrl: 'http://127.0.0.1:${s.port}',
                username: 'u',
                password: 'p',
              ),
            );
          },
        };

    for (final MapEntry<String, Future<SyncBackend> Function()> e
        in backends.entries) {
      for (final String gone in <String>['$_root/Book', _root]) {
        test('${e.key}：$gone 在别处被删掉，下一次同步重建', () async {
          final SyncBackend backend = await e.value();
          expect((await sync(backend)).error, isNull);
          expect(tree.ids.keys, contains('$_root/Book'));

          tree.delete(gone);
          // 重启 app：只剩磁盘上的旧定位符。
          backend.clearCache();
          expect((await sync(backend)).error, isNull);
          expect(tree.ids.keys, contains('$_root/Book'));
          expect(
            await repo.getFolderCache(syncChannelScopeOf(backend)),
            backend.cachedFolderIds,
          );
        });
      }
    }

    test('WebDAV：往已不存在的文件夹写（409）报「不存在」；裸 WebDavOps 不重试', () async {
      final HttpServer s = server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      int calls = 0;
      int status = 409;
      s.listen((HttpRequest req) async {
        calls++;
        await req.drain<void>();
        req.response.statusCode = status;
        await req.response.close();
      });
      final String base = 'http://127.0.0.1:${s.port}';
      final WebDavOps ops = WebDavOps(
        baseUrl: base,
        username: 'u',
        password: 'p',
      );
      addTearDown(() => ops.close(force: true));
      await expectLater(
        ops.putBytes('$base/gone/a.json', <int>[1], 'application/json'),
        throwsA(isA<SyncNotFoundError>()),
      );
      calls = 0;
      status = 503;
      await expectLater(
        ops.propfindChildren('$base/x/'),
        throwsA(isA<SyncBackendError>()),
      );
      expect(calls, 1, reason: '媒体库浏览用的就是这种 WebDavOps');
    });
  });
}
