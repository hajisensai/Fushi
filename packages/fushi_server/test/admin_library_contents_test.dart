import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/web_ui.dart';
import 'package:fushi_server/src/admin/web_ui_en.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_database_host_context.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';

void _writeEpub(String path, String title) {
  final Archive archive = Archive();
  void add(String name, String content) {
    final List<int> bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add('META-INF/container.xml', '''
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''');
  add('OEBPS/content.opf', '''
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$title</dc:title>
  </metadata>
  <manifest>
    <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="chapter"/>
  </spine>
</package>
''');
  add('OEBPS/chapter.xhtml', '''
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter</title></head>
  <body><p>Hello.</p></body>
</html>
''');
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive)!);
}

/// 最小合法 PNG（签名 + IHDR + IEND）：导入器只读文件头取宽高。[width] 区分内容。
List<int> _png(int width) {
  List<int> be32(int v) => <int>[
    for (final int shift in <int>[24, 16, 8, 0]) (v >> shift) & 0xFF,
  ];
  List<int> chunk(String type, List<int> data) {
    final List<int> body = <int>[...ascii.encode(type), ...data];
    return <int>[...be32(data.length), ...body, ...be32(getCrc32(body))];
  }

  return <int>[
    ...<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
    ...chunk('IHDR', <int>[...be32(width), ...be32(40), 8, 2, 0, 0, 0]),
    ...chunk('IEND', const <int>[]),
  ];
}

/// 一页的 `.cbz`；[page] 区分内容。
void _writeCbz(String path, int page) {
  final List<int> png = _png(20 + page);
  final Archive archive = Archive()
    ..addFile(ArchiveFile('001.png', png.length, png));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive)!);
}

/// admin「库内容」（`GET /api/admin/library/contents`、
/// `DELETE /api/admin/library/contents/{books,videos}/<id>`）：WebUI「库 → 内容」页签的数据面。
///
/// - 设备推送的书 / 视频（没有来源行）以前在 WebUI 里哪儿都看不到，这里与扫描根扫进来的
///   条目一起列出，并按 `sourceId` 标出来源；
/// - 库根被移出配置后，它扫进来的条目标「已移除的扫描根」，不冒充设备推送；
/// - 设备推送的、已移除的扫描根留下的条目能删：删除走 host 的同一份实现（写同步删除墓碑，
///   其它已配对设备随之删除），库根里的原文件不动；仍在配置里的库根的条目删了下次扫描又会
///   建回来，回 409。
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

  Future<void> readTo(String bookUid, int section) => db.putBookPosition(
    BookPosition(
      bookUid: bookUid,
      sectionIndex: section,
      normCharOffset: 0,
      charOffset: 0,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );

  Directory bookRootWithOneFile() {
    final Directory root = Directory(p.join(tmp.path, 'books'));
    _writeEpub(p.join(root.path, 'Vol.epub'), 'Vol');
    return root;
  }

  test('设备推送与扫描根的条目一起列出，按来源标注、仍在配置里的库根的条目不可删', () async {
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
    expect(vol['deletable'], isTrue, reason: '不会再被扫描建回来，只能在这里删');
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

  group('已移除的扫描根留下的条目（BUG-6859）', () {
    Map<String, List<int>> filesUnder(Directory root) => <String, List<int>>{
      for (final FileSystemEntity e in root.listSync(recursive: true))
        if (e is File) p.relative(e.path, from: root.path): e.readAsBytesSync(),
    };

    test('能删：行没了，原文件一个不动；根加回来重扫又入库', () async {
      final Directory manga = mangaRootWithOneVolume();
      final Directory anime = videoRootWithOneFile();
      final List<LibraryRootConfig> roots = <LibraryRootConfig>[
        LibraryRootConfig(
          id: 'm',
          path: manga.path,
          kind: SourceLibraryKind.manga,
        ),
        LibraryRootConfig(id: 'v', path: anime.path),
      ];
      final (:AdminApi api, :AdminContext ctx) = await build(libraries: roots);
      // 与生产同一套受管根：正文副本落在受管区，回收器才会真的去删它们。
      rootRegistry.registerRoots(serverStorageRoots(ctx.paths));
      addTearDown(rootRegistry.reset);
      await ctx.scanLibraries();
      final Map<String, List<int>> mangaFiles = filesUnder(manga);
      final Map<String, List<int>> animeFiles = filesUnder(anime);
      for (final LibraryRootConfig root in roots) {
        expect((await call(api, 'DELETE', 'libraries/${root.id}')).status, 200);
      }

      final List<Map<String, dynamic>> items = await contents(api);
      expect(items, hasLength(2));
      for (final Map<String, dynamic> i in items) {
        expect(i['source'], 'removedRoot');
        final ({int status, Object? json}) r = await call(
          api,
          'DELETE',
          'library/contents/${i['kind']}s/${Uri.encodeComponent(i['id'] as String)}',
        );
        expect(r.status, 204, reason: '${r.json}');
      }
      expect(await contents(api), isEmpty);
      // 受管文件的唯一回收器跑完，原文件仍在。
      final ManagedFileKeeper keeper = ManagedFileKeeper(
        db,
        areas: kServerStorageAreas.managedAreas,
        now: () => DateTime.now().millisecondsSinceEpoch + 60000,
      );
      await keeper.runPass();
      await keeper.stop();
      expect(filesUnder(manga), mangaFiles);
      expect(filesUnder(anime), animeFiles);

      for (final LibraryRootConfig root in roots) {
        await ctx.updateConfig(
          ctx.config.copyWith(
            libraries: <LibraryRootConfig>[...ctx.config.libraries, root],
          ),
        );
      }
      await ctx.scanLibraries();
      expect(await contents(api), hasLength(2));
    });

    test('还被另一个配置着的根盖住的条目仍算那个根的、不能删；盖不住的能删', () async {
      final Directory outer = Directory(p.join(tmp.path, 'media'));
      for (final String rel in <String>['kept/A 01.mkv', 'other/B 01.mkv']) {
        File(p.joinAll(<String>[outer.path, ...rel.split('/')]))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(rel);
      }
      final (:AdminApi api, :AdminContext ctx) = await build(
        libraries: <LibraryRootConfig>[
          LibraryRootConfig(id: 'outer', path: outer.path),
        ],
      );
      await ctx.scanLibraries();
      await ctx.updateConfig(
        ctx.config.copyWith(
          libraries: <LibraryRootConfig>[
            LibraryRootConfig(id: 'kept', path: p.join(outer.path, 'kept')),
          ],
        ),
      );

      final Map<String, Map<String, dynamic>> byTitle =
          <String, Map<String, dynamic>>{
            for (final Map<String, dynamic> i in await contents(api))
              '${i['title']}'.substring(0, 1): i,
          };
      expect(byTitle['A']!['source'], 'root');
      expect(byTitle['A']!['libraryId'], 'kept');
      expect(byTitle['A']!['deletable'], isFalse);
      expect(byTitle['B']!['source'], 'removedRoot');
      Future<int> delete(String key) async => (await call(
        api,
        'DELETE',
        'library/contents/videos/'
            '${Uri.encodeComponent(byTitle[key]!['id'] as String)}',
      )).status;
      expect(await delete('A'), 409);
      expect(await delete('B'), 204);
      expect(await contents(api), hasLength(1));
    });

    LibraryRootConfig rootOf(SourceLibraryKind kind, String id, String path) =>
        LibraryRootConfig(id: id, path: path, kind: kind);

    for (final SourceLibraryKind kind in <SourceLibraryKind>[
      SourceLibraryKind.book,
      SourceLibraryKind.manga,
    ]) {
      test('${kind.dbValue}：换了目录（移除旧根、加新根）可以直接删；重扫重新入库、进度从头', () async {
        final Directory a = kind == SourceLibraryKind.manga
            ? mangaRootWithOneVolume()
            : bookRootWithOneFile();
        final (:AdminApi api, :AdminContext ctx) = await build(
          libraries: <LibraryRootConfig>[rootOf(kind, 'a', a.path)],
        );
        rootRegistry.registerRoots(serverStorageRoots(ctx.paths));
        addTearDown(rootRegistry.reset);
        await ctx.scanLibraries();
        final String uid = (await db.getAllEpubBooks()).single.uid;
        await readTo(uid, 42);
        final Directory b = a.renameSync('${a.path}_new');
        final Map<String, List<int>> files = filesUnder(b);
        await ctx.updateConfig(
          ctx.config.copyWith(
            libraries: <LibraryRootConfig>[rootOf(kind, 'b', b.path)],
          ),
        );

        // 扫没扫过新根都一样：条目不改挂，留在旧来源上、可以删。
        for (final bool scanned in <bool>[false, true]) {
          if (scanned) await ctx.scanLibraries();
          final Map<String, dynamic> left = (await contents(api)).single;
          expect(left['source'], 'removedRoot', reason: '扫过：$scanned');
          expect(left['libraryId'], 'a');
          expect(left['deletable'], isTrue);
          expect((await db.getBookPosition(uid))?.sectionIndex, 42);
        }
        expect(
          (await call(
            api,
            'DELETE',
            'library/contents/books/'
                '${Uri.encodeComponent((await contents(api)).single['id'] as String)}',
          )).status,
          204,
        );
        expect(await db.getSyncDeletionTombstones(), hasLength(1));
        expect(filesUnder(b), files);

        await ctx.scanLibraries();
        final Map<String, dynamic> again = (await contents(api)).single;
        expect(again['source'], 'root');
        expect(again['libraryId'], 'b');
        expect(again['progressPercent'], 0);
        final String newUid = (await db.getAllEpubBooks()).single.uid;
        expect((await db.getBookPosition(newUid))?.sectionIndex ?? 0, 0);
      });
    }

    test('video：换了目录还没重扫就删，重扫重新入库，观看进度接得上（按文件名认）', () async {
      const SourceLibraryKind video = SourceLibraryKind.video;
      final Directory a = videoRootWithOneFile();
      final (:AdminApi api, :AdminContext ctx) = await build(
        libraries: <LibraryRootConfig>[rootOf(video, 'a', a.path)],
      );
      await ctx.scanLibraries();
      final String id = (await contents(api)).single['id'] as String;
      final VideoProgressKey key = VideoProgressKey(id);
      await VideoProgressStore.of(
        db,
      ).record(key, 42000, source: VideoProgressSource.localPlayback);
      final Directory b = a.renameSync('${a.path}_new');
      await ctx.updateConfig(
        ctx.config.copyWith(
          libraries: <LibraryRootConfig>[rootOf(video, 'b', b.path)],
        ),
      );
      expect(
        (await call(
          api,
          'DELETE',
          'library/contents/videos/${Uri.encodeComponent(id)}',
        )).status,
        204,
      );
      await ctx.scanLibraries();
      final Map<String, dynamic> again = (await contents(api)).single;
      expect(again['id'], id);
      expect(again['libraryId'], 'b');
      expect((await VideoProgressStore.of(db).read(key)).positionMs, 42000);
    });

    test('另一个仍在配置里的根有同名别卷：旧条目不挂过去，那边换了或删了文件都不动它的进度', () async {
      final Directory a = Directory(p.join(tmp.path, 'a'));
      final Directory c = Directory(p.join(tmp.path, 'c'));
      _writeCbz(p.join(a.path, 'M', 'Vol 1.cbz'), 1);
      _writeCbz(p.join(c.path, 'X', 'Vol 1.cbz'), 7);
      _writeCbz(p.join(c.path, 'X', 'Other.cbz'), 9);
      const SourceLibraryKind manga = SourceLibraryKind.manga;
      final (:AdminApi api, :AdminContext ctx) = await build(
        libraries: <LibraryRootConfig>[
          rootOf(manga, 'a', a.path),
          rootOf(manga, 'c', c.path),
        ],
      );
      rootRegistry.registerRoots(serverStorageRoots(ctx.paths));
      addTearDown(rootRegistry.reset);
      await ctx.scanLibraries();
      final String uid = (await db.getAllEpubBooks())
          .singleWhere((EpubBookRow r) => r.title == 'Vol 1')
          .uid;
      await readTo(uid, 42);
      final Directory b = a.renameSync(p.join(tmp.path, 'b'));
      await ctx.updateConfig(
        ctx.config.copyWith(
          libraries: <LibraryRootConfig>[
            rootOf(manga, 'c', c.path),
            rootOf(manga, 'b', b.path),
          ],
        ),
      );
      Future<void> expectUntouched(String reason) async {
        await ctx.scanLibraries();
        final EpubBookRow row = (await db.getAllEpubBooks()).singleWhere(
          (EpubBookRow r) => r.title == 'Vol 1',
        );
        expect(row.uid, uid, reason: reason);
        expect(
          (await db.getBookPosition(uid))?.sectionIndex,
          42,
          reason: reason,
        );
        expect(
          itemTitled(await contents(api), 'Vol 1')['source'],
          'removedRoot',
          reason: reason,
        );
      }

      await expectUntouched('搬家重扫');
      _writeCbz(p.join(c.path, 'X', 'Vol 1.cbz'), 5);
      File(
        p.join(c.path, 'X', 'Vol 1.cbz'),
      ).setLastModifiedSync(DateTime(2031));
      await expectUntouched('换掉 c 里那本');
      File(p.join(c.path, 'X', 'Vol 1.cbz')).deleteSync();
      await expectUntouched('删掉 c 里那本');
    });

    test('还有一个空的漫画根，移除的书籍根留下的条目照样能删', () async {
      final Directory a = bookRootWithOneFile();
      final Directory c = Directory(p.join(tmp.path, 'c'))..createSync();
      final LibraryRootConfig empty = rootOf(
        SourceLibraryKind.manga,
        'c',
        c.path,
      );
      final (:AdminApi api, :AdminContext ctx) = await build(
        libraries: <LibraryRootConfig>[
          rootOf(SourceLibraryKind.book, 'a', a.path),
          empty,
        ],
      );
      await ctx.scanLibraries();
      a.deleteSync(recursive: true);
      await ctx.updateConfig(
        ctx.config.copyWith(libraries: <LibraryRootConfig>[empty]),
      );
      await ctx.scanLibraries();
      final Map<String, dynamic> left = (await contents(api)).single;
      expect(left['deletable'], isTrue);
      expect(
        (await call(
          api,
          'DELETE',
          'library/contents/books/${Uri.encodeComponent(left['id'] as String)}',
        )).status,
        204,
      );
    });

    test('文案写清楚后果：确认框、ctl 帮助、接口说明（中英文）', () {
      const String zh = '下次扫描会重新入库，阅读进度从头开始';
      const String en =
          'the next scan adds it again with reading progress starting over';
      final RegExpMatch asks = RegExp(
        r"lcDel==='video'\s*\? T\('(.*?)', b\.dataset\.lcTitle\)"
        r"\s*: T\('(.*?)', b\.dataset\.lcTitle\)",
      ).firstMatch(renderAdminWebUi(ServerConfig.languageChinese))!;
      // 视频的观看进度接得上（见上面的用例），确认框不说从头开始。
      for (final (String ask, String wantZh, String wantEn)
          in <(String, String, String)>[
            (asks[1]!, '下次扫描会重新入库。', 'the next scan adds it again.'),
            (asks[2]!, zh, en),
          ]) {
        expect(ask, contains(wantZh));
        expect(ask, contains('原文件不删'));
        expect(ask, contains('其他已配对设备下次同步时也会删除它'));
        final String askEn = kWebUiEnglish[ask.replaceAll(r'\n', '\n')]!;
        expect(askEn, contains(wantEn));
        expect(askEn, contains('Your other paired devices also delete it'));
      }

      final CtlCommandSpec rm = kServerCtlGroups
          .singleWhere((CtlCommandGroup g) => g.name == 'libraries')
          .find('contents rm')!;
      expect(rm.summary, contains(zh));
      expect(rm.summaryEn, contains(en));
      expect(AdminEndpoints.libraryContentBookDelete.summary, contains(en));
    });

    test('代下载的条目在下载后端没起来时也不算已移除的扫描根', () async {
      final (:AdminApi api, :AdminContext ctx) = await build(
        libraries: const <LibraryRootConfig>[],
      );
      final String uid = await addDeviceVideo('Fetched.mkv');
      final int sourceId = await db.insertMediaSource(
        MediaSourcesCompanion(
          label: const Value<String>('fushi_server downloads'),
          mediaKind: const Value<String>('video'),
          transport: const Value<String>('local'),
          rootPath: Value<String>(
            p.normalize(ctx.paths.downloads.absolute.path),
          ),
          recursive: const Value<bool>(true),
          createdAt: const Value<int>(1),
        ),
      );
      await (db.update(db.videoBooks)
            ..where(($VideoBooksTable t) => t.bookUid.equals(uid)))
          .write(VideoBooksCompanion(sourceId: Value<int?>(sourceId)));
      final Map<String, dynamic> item = (await contents(api)).single;
      expect(item['source'], 'downloads');
      expect(item['deletable'], isFalse);
    });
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
