import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';

/// admin「库内容」（`GET /api/admin/library/contents`、
/// `DELETE /api/admin/library/contents/{books,videos}/<id>`）：WebUI「库 → 内容」页签的数据面。
///
/// - 设备推送的书 / 视频（没有来源行）以前在 WebUI 里哪儿都看不到，这里与扫描根扫进来的
///   条目一起列出，并按 `sourceId` 标出来源；
/// - 库根被移出配置后，它扫进来的条目标「已移除的扫描根」，不冒充设备推送；
/// - 只有设备推送的条目能删：删除走 host 的同一份实现（写同步删除墓碑，其它已配对设备随之
///   删除）；库根条目删了下次扫描又会建回来，回 409。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late File configFile;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_contents_');
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (db) => db.execute('PRAGMA foreign_keys = ON'),
      ),
    );
    configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    enginePaths = ServerPaths(p.join(tmp.path, 'data'));
    EpubStorage.debugBaseDirectoryOverride = null;
  });

  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    enginePaths = const UninstalledEnginePaths();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<({AdminApi api, AdminContext ctx})> build({
    required List<LibraryRootConfig> libraries,
  }) async {
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'tok', libraries: libraries);
    await config.save(configFile);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final HeadlessHost host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
    );
    final AdminContext ctx = AdminContext(
      config: config,
      configFile: configFile,
      paths: paths,
      log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
      db: db,
      identity: identity,
      host: host,
      startedAt: DateTime.now(),
    );
    return (api: AdminApi(ctx), ctx: ctx);
  }

  Future<({int status, Object? json})> call(
    AdminApi api,
    String method,
    String path,
  ) async {
    final shelf.Response r = await api.handle(
      shelf.Request(method, Uri.parse('http://localhost/api/admin/$path')),
    );
    final String body = await r.readAsString();
    return (status: r.statusCode, json: body.isEmpty ? null : jsonDecode(body));
  }

  Future<List<Map<String, dynamic>>> contents(AdminApi api) async {
    final ({int status, Object? json}) r = await call(
      api,
      'GET',
      'library/contents',
    );
    expect(r.status, 200);
    return <Map<String, dynamic>>[
      for (final Object? item in (r.json! as Map)['items'] as List)
        Map<String, dynamic>.from(item! as Map),
    ];
  }

  Map<String, dynamic> itemTitled(
    List<Map<String, dynamic>> items,
    String title,
  ) => items.singleWhere((Map<String, dynamic> i) => i['title'] == title);

  /// 设备推送的书：没有来源行（与互联 PUT 导入落库的形状一致）。
  Future<void> addDeviceBook(String title) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: title,
        title: title,
        epubPath: p.join(tmp.path, 'pushed', '$title.epub'),
        extractDir: rootRegistry.toStored(p.join(tmp.path, 'pushed', title)),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1700000000000,
      ),
    );
  }

  /// 设备推送的视频：没有来源行，文件在任何库根之外。
  Future<String> addDeviceVideo(String name) async {
    final File file = File(p.join(tmp.path, 'pushed_videos', name))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('x');
    final String uid = 'video/$name';
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value(uid),
        title: Value(p.basenameWithoutExtension(name)),
        videoPath: Value(rootRegistry.toStored(file.path)),
        importedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    return uid;
  }

  /// 一卷 `.mokuro` 漫画放进漫画根（扫描认领后带来源行）。
  Directory mangaRootWithOneVolume() {
    final Directory root = Directory(p.join(tmp.path, 'manga'));
    File(p.join(root.path, 'vol', 'images', 'p001.jpg'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(<int>[1, 2, 3]);
    File(p.join(root.path, 'vol', 'Vol.mokuro')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': '0.2.0',
        'title': 'Vol',
        'pages': <Object?>[
          <String, Object?>{
            'img_width': 800,
            'img_height': 1200,
            'img_path': 'images/p001.jpg',
            'blocks': <Object?>[],
          },
        ],
      }),
    );
    return root;
  }

  Directory videoRootWithOneFile() {
    final Directory root = Directory(p.join(tmp.path, 'anime'))..createSync();
    File(p.join(root.path, 'Show 01.mkv')).writeAsStringSync('x');
    return root;
  }

  test('设备推送与扫描根的条目一起列出，按来源标注、只有设备推送的可删', () async {
    final Directory manga = mangaRootWithOneVolume();
    final Directory anime = videoRootWithOneFile();
    final (:AdminApi api, :AdminContext ctx) = await build(
      libraries: <LibraryRootConfig>[
        LibraryRootConfig(
          id: 'm',
          path: manga.path,
          kind: SourceLibraryKind.manga,
        ),
        LibraryRootConfig(
          id: 'v',
          path: anime.path,
          kind: SourceLibraryKind.video,
        ),
      ],
    );
    await ctx.scanLibraries();
    await addDeviceBook('Pushed Novel');
    await addDeviceVideo('Pushed Clip.mkv');

    final List<Map<String, dynamic>> items = await contents(api);

    final Map<String, dynamic> pushedBook = itemTitled(items, 'Pushed Novel');
    expect(pushedBook['kind'], 'book');
    expect(pushedBook['format'], 'epub');
    expect(pushedBook['domain'], 'books');
    expect(pushedBook['source'], 'device');
    expect(pushedBook['deletable'], isTrue);
    expect(pushedBook['addedAt'], 1700000000000);

    final Map<String, dynamic> scannedManga = itemTitled(items, 'Vol');
    expect(scannedManga['kind'], 'book');
    expect(scannedManga['format'], 'manga');
    // 类型分组与 app 书架同一判据（collectionShelfDomainOf）：漫画住漫画库，不挤进「书」。
    expect(scannedManga['domain'], 'manga');
    expect(scannedManga['source'], 'root');
    expect(scannedManga['libraryId'], 'm');
    expect(scannedManga['deletable'], isFalse);

    final Map<String, dynamic> pushedVideo = itemTitled(items, 'Pushed Clip');
    expect(pushedVideo['kind'], 'video');
    expect(pushedVideo['format'], 'video');
    expect(pushedVideo['domain'], 'video');
    expect(pushedVideo['source'], 'device');
    expect(pushedVideo['deletable'], isTrue);

    final Map<String, dynamic> scannedVideo = items.singleWhere(
      (Map<String, dynamic> i) =>
          i['kind'] == 'video' && i['source'] != 'device',
    );
    expect(scannedVideo['source'], 'root');
    expect(scannedVideo['libraryId'], 'v');
    expect(scannedVideo['deletable'], isFalse);

    // 书在前、视频在后（WebUI 的默认排列）。
    final int lastBook = items.lastIndexWhere(
      (Map<String, dynamic> i) => i['kind'] == 'book',
    );
    final int firstVideo = items.indexWhere(
      (Map<String, dynamic> i) => i['kind'] == 'video',
    );
    expect(lastBook, lessThan(firstVideo));
  });

  test('库根移出配置后，它扫进来的条目标「已移除的扫描根」，不当成设备推送', () async {
    final Directory manga = mangaRootWithOneVolume();
    final (:AdminApi api, :AdminContext ctx) = await build(
      libraries: <LibraryRootConfig>[
        LibraryRootConfig(
          id: 'm',
          path: manga.path,
          kind: SourceLibraryKind.manga,
        ),
      ],
    );
    await ctx.scanLibraries();
    expect((await call(api, 'DELETE', 'libraries/m')).status, 200);

    final Map<String, dynamic> vol = itemTitled(await contents(api), 'Vol');
    expect(vol['source'], 'removedRoot');
    expect(vol['libraryId'], 'm');
    expect(vol['deletable'], isFalse);
  });

  test('删除设备推送的书：行没了，并写同步删除墓碑（其它已配对设备随之删除）', () async {
    final (:AdminApi api, ctx: _) = await build(
      libraries: const <LibraryRootConfig>[],
    );
    await addDeviceBook('Pushed Novel');

    final ({int status, Object? json}) r = await call(
      api,
      'DELETE',
      'library/contents/books/${Uri.encodeComponent('Pushed Novel')}',
    );

    expect(r.status, 204);
    expect(await db.getEpubBook('Pushed Novel'), isNull);
    expect(
      (await db.getSyncDeletionTombstones()).map(
        (SyncDeletionTombstoneRow t) => t.itemKey,
      ),
      contains('Pushed Novel'),
    );
    expect(await contents(api), isEmpty);
  });

  test('删除设备推送的视频（bookUid 带 /，路径段编码）', () async {
    final (:AdminApi api, ctx: _) = await build(
      libraries: const <LibraryRootConfig>[],
    );
    final String uid = await addDeviceVideo('Pushed Clip.mkv');

    final ({int status, Object? json}) r = await call(
      api,
      'DELETE',
      'library/contents/videos/${Uri.encodeComponent(uid)}',
    );

    expect(r.status, 204);
    expect(await db.allVideoBooks(), isEmpty);
  });

  test('扫描根里的条目不能在这里删：409，条目保留', () async {
    final Directory manga = mangaRootWithOneVolume();
    final (:AdminApi api, :AdminContext ctx) = await build(
      libraries: <LibraryRootConfig>[
        LibraryRootConfig(
          id: 'm',
          path: manga.path,
          kind: SourceLibraryKind.manga,
        ),
      ],
    );
    await ctx.scanLibraries();
    final String id = itemTitled(await contents(api), 'Vol')['id'] as String;

    final ({int status, Object? json}) r = await call(
      api,
      'DELETE',
      'library/contents/books/${Uri.encodeComponent(id)}',
    );

    expect(r.status, 409);
    expect((r.json! as Map)['reason'], 'not_device_content');
    expect((r.json! as Map)['source'], 'root');
    expect(await db.getAllEpubBooks(), hasLength(1));
  });

  test('上锁的作品不列出（与 app 没解锁一致）、也不能在这里删', () async {
    final (:AdminApi api, ctx: _) = await build(
      libraries: const <LibraryRootConfig>[],
    );
    await addDeviceBook('Secret');
    await addDeviceBook('Open');
    await db.setMediaLocked(TagHostKind.epub, 'Secret', true);

    final ({int status, Object? json}) r = await call(
      api,
      'GET',
      'library/contents',
    );
    final Map<String, dynamic> body = Map<String, dynamic>.from(r.json! as Map);
    expect(
      <Object?>[
        for (final Object? i in body['items'] as List) (i! as Map)['title'],
      ],
      <String>['Open'],
    );
    expect(body['lockedHidden'], 1);

    final ({int status, Object? json}) del = await call(
      api,
      'DELETE',
      'library/contents/books/Secret',
    );
    expect(del.status, 409);
    expect((del.json! as Map)['reason'], 'locked');
    expect(await db.getEpubBook('Secret'), isNotNull);
  });

  test('不存在的条目 404', () async {
    final (:AdminApi api, ctx: _) = await build(
      libraries: const <LibraryRootConfig>[],
    );

    expect(
      (await call(api, 'DELETE', 'library/contents/books/missing')).status,
      404,
    );
    expect(
      (await call(api, 'DELETE', 'library/contents/videos/missing')).status,
      404,
    );
  });
}
