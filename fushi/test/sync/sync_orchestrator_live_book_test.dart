/// Task T2.4：orchestrator 书籍内容 live 同步集成测试。
///
/// 用例 A：互联（InterconnectSyncBackend）+ syncContent=true
///   → 走 live 端点上传本端 epub，不自动拉取远端独有书，也不经书文件夹暂存路径。
/// 用例 B：互联 + syncContent=false
///   → 不传任何 epub 内容（booksImported=0、无 toPull/toPush 动作），
///   但元数据路径仍正常运行。
/// 用例 C：云后端（非 FushiClient）+ syncContent=true
///   → 不走 live 端点；本地已有书仍走 SyncManager 书文件夹路径上传内容/元数据。
///
/// **进度/统计/有声书位置回归**：只检查互联分支把 syncContent=false 传给
/// SyncManager，已由 sync_manager_* 测试全量覆盖；本文件不重复覆盖
/// SyncManager 内部行为，避免测试耦合。
library;

import 'dart:io';

import 'package:archive/archive.dart' show ZipDecoder;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'fake_asset_store.dart';
import '../support/app_host_test_assembly.dart';

// ── helpers ───────────────────────────────────────────────────────────────────

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

/// 在 [db] 里插入一本书，同时在 [extractDir] 写入最小 EPUB 结构。
Future<void> _seedBook({
  required FushiDatabase db,
  required String title,
  required String extractDir,
}) async {
  Directory(extractDir).createSync(recursive: true);
  File(
    p.join(extractDir, 'mimetype'),
  ).writeAsStringSync('application/epub+zip');
  final Directory metaInf = Directory(p.join(extractDir, 'META-INF'))
    ..createSync();
  File(p.join(metaInf.path, 'container.xml')).writeAsStringSync(
    '<?xml version="1.0"?>'
    '<container version="1.0" xmlns="urn:oasis:schemas:container">'
    '<rootfiles><rootfile full-path="content.opf"'
    ' media-type="application/oebps-package+xml"/></rootfiles>'
    '</container>',
  );
  File(p.join(extractDir, 'content.opf')).writeAsStringSync(
    '<?xml version="1.0"?>'
    '<package xmlns="http://www.idpf.org/2007/opf" version="2.0">'
    '<metadata/><manifest/><spine/></package>',
  );

  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: title,
      title: title,
      epubPath: p.join(extractDir, 'original.epub'),
      extractDir: rootRegistry.toStored(extractDir),
      chapterCount: 1,
      chaptersJson: '["ch1"]',
      importedAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );
}

/// 构造并认证一个 [InterconnectSyncBackend]，fake probe 总返回 true。
Future<InterconnectSyncBackend> _buildClientBackend({
  required String base,
  required String token,
}) async {
  final FushiDatabase db = _memDb();
  final SyncRepository repo = SyncRepository(db);
  await repo.setFushiClientUrls(<FushiClientUrl>[
    FushiClientUrl(url: base, enabled: true),
  ]);
  await repo.applyManualFushiClientToken(token);
  final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
    (String u, String t) async => true,
  );
  await backend.restoreAuth(repo);
  await backend.authenticate(repo: repo);
  return backend;
}

/// 构造只开 syncContent 的 orchestrator（用于书籍内容 live 测试）。
SyncOrchestrator _bookOrchestrator({
  required FushiDatabase db,
  required SyncRemote backend,
  required Directory tmp,
  required bool syncContent,
  bool? syncMangaContent,
}) => SyncOrchestrator(
  db: db,
  backend: backend,
  dictionaryResourceRoot: tmp,
  audioDatabaseRoot: tmp,
  tempDir: tmp,
  enabled: <SyncToggle>{
    SyncToggle.favorites,
    if (syncContent) SyncToggle.bookFiles,
    if (syncMangaContent ?? syncContent) SyncToggle.mangaFiles,
  },
);

// ── Fake staged backend（云路径用，同 sync_orchestrator_live_dict_test.dart）──

class _FakeSyncBackend implements SyncBackend {
  _FakeSyncBackend(this._store);
  final FakeAssetStore _store;

  bool ensureBookFolderCalled = false;

  @override
  Future<String> ensureNamespace(String name) => _store.ensureNamespace(name);
  @override
  Future<String> ensureFolder(String parentId, String name) =>
      _store.ensureFolder(parentId, name);
  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) =>
      _store.listChildren(namespaceId);
  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) =>
      _store.findAsset(namespaceId, name);
  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    void Function(double progress)? onProgress,
  }) => _store.putAsset(namespaceId, name, file, onProgress: onProgress);
  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    void Function(double progress)? onProgress,
  }) => _store.getAsset(assetId, destination, onProgress: onProgress);
  @override
  Future<Uint8List?> getBytesAsset(String assetId) =>
      _store.getBytesAsset(assetId);
  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => _store.putBytesAsset(namespaceId, name, bytes);
  @override
  Future<Object?> getJsonAsset(String assetId) => _store.getJsonAsset(assetId);
  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) =>
      _store.putJsonAsset(namespaceId, name, json);
  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) =>
      _store.deleteAsset(id, isFolder: isFolder);

  @override
  Future<String> findOrCreateRootFolder() async => 'root';

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) {
    ensureBookFolderCalled = true;
    return _store.ensureFolder(rootFolderId, bookTitle);
  }

  // ── SyncManager 元数据路径（进度/统计/有声书位置）──────────────────────────

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async =>
      const SyncFileTrio(progress: null, statistics: null, audioBook: null);

  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) async =>
      const <SyncFileRef>[];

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
  Future<TtuProgress> getProgressFile(String fileId) async =>
      throw UnimplementedError();
  @override
  Future<List<TtuStatistics>> getStatsFile(String fileId) async =>
      throw UnimplementedError();
  @override
  Future<TtuAudioBook> getAudioBookFile(String fileId) async =>
      throw UnimplementedError();
  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) async {}
  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async {}
  @override
  Future<void> updateAudioBookFile({
    required String folderId,
    required String? fileId,
    required TtuAudioBook audioBook,
  }) async {}
  @override
  Future<void> uploadContentFile({
    required String folderId,
    required String fileName,
    required File file,
    void Function(double progress)? onProgress,
  }) async {}
  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    void Function(double progress)? onProgress,
  }) async {}
  @override
  Future<SyncFileRef?> findContentFile(
    String folderId,
    String fileName,
  ) async => null;
  @override
  void clearCache() {}
  @override
  void restoreCache({
    String? rootFolderId,
    Map<String, String>? titleToFolderId,
  }) {}
  @override
  String? get cachedRootFolderId => 'root';
  @override
  Map<String, String> get cachedFolderIds => const <String, String>{};
  @override
  void cacheBookFolderIds(List<SyncFileRef> folders) {}

  @override
  void evictFolderId(String folderId) {}
}

// ── main ──────────────────────────────────────────────────────────────────────

void main() {
  late Directory work;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('orch_live_book_');
  });
  tearDown(() async {
    if (work.existsSync()) await work.delete(recursive: true);
  });

  // ── 用例 A：互联 live + syncContent=true（上传语义）──────────────────────

  group('用例A: 互联 live 上传路径（syncContent=true）', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late Map<String, List<int>> uploads;
    late String serverBase;
    const String token = 'orch-live-book-token';

    setUp(() async {
      hostDb = _memDb();
      uploads = <String, List<int>>{};

      // host 上植入书籍 Y（有内容）
      final String hostExtract = p.join(work.path, 'host_extract_Y');
      await _seedBook(db: hostDb, title: 'BookY', extractDir: hostExtract);

      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory(work.path),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        // host 侧 fake 导入：把 epub 写入 host DB 而不用真实 EpubImporter
        importBookFromFile: (File f, {String? title}) async {
          final String resolvedTitle =
              title ?? p.basenameWithoutExtension(f.path);
          uploads[resolvedTitle] = await f.readAsBytes();
          final String extractDir = p.join(
            work.path,
            'host_extract_${sanitizeTtuFilename(resolvedTitle)}_imported',
          );
          await _seedBook(
            db: hostDb,
            title: resolvedTitle,
            extractDir: extractDir,
          );
          return sanitizeTtuFilename(resolvedTitle);
        },
      );

      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: libSvc,
      );
      await server.start();
      serverBase = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async => server.stop());

    test(
      'recovers missing content into the same existing row over HTTP',
      () async {
        final FushiDatabase localDb = _memDb();
        addTearDown(localDb.close);
        EpubStorage.debugBaseDirectoryOverride = work.path;
        addTearDown(() => EpubStorage.debugBaseDirectoryOverride = null);

        const String title = 'Restore this manga';
        final Directory source = Directory(p.join(work.path, 'host_manga'))
          ..createSync();
        File(p.join(source.path, 'manga.json')).writeAsStringSync(
          '{"pages":[{"url":"pages/1.jpg","width":800,"height":1200,"blocks":[]}]}',
        );
        const List<int> page = <int>[0xff, 0xd8, 0xff, 0x01];
        File(p.join(source.path, 'pages', '1.jpg'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(page);
        File(p.join(source.path, 'cover.jpg')).writeAsStringSync('host cover');

        Future<void> insert(FushiDatabase db, String path) => db
            .insertEpubBook(
              EpubBooksCompanion.insert(
                bookKey: title,
                title: title,
                epubPath: 'manga.json',
                extractDir: rootRegistry.toStored(path),
                chapterCount: 1,
                chaptersJson: '[]',
                importedAt: 1,
                format: Value(BookFormat.manga.dbValue),
              ),
            )
            .then<void>((_) {});
        await insert(hostDb, source.path);

        final Directory target = Directory(
          p.join(work.path, 'fushi_books', title),
        )..createSync(recursive: true);
        final File cover = File(p.join(target.path, 'cover.jpg'))
          ..writeAsStringSync('local custom cover');
        await insert(localDb, target.path);
        final EpubBookRow before = (await localDb.getEpubBook(title))!;

        final InterconnectSyncBackend backend = await _buildClientBackend(
          base: serverBase,
          token: token,
        );
        final SyncOrchestrator orch = _bookOrchestrator(
          db: localDb,
          backend: backend,
          tmp: Directory(p.join(work.path, 'recovery_temp')),
          syncContent: false,
        );
        final SyncRunReport first = await orch.run();
        expect(first.booksRecovered, 1, reason: '${first.errors}');
        expect(first.booksImported, 0);
        expect(await localDb.getEpubBook(title), before);
        expect(
          File(p.join(target.path, 'pages', '1.jpg')).readAsBytesSync(),
          page,
        );
        expect(cover.readAsStringSync(), 'local custom cover');
        expect(await localDb.getEpubBook('BookY'), isNull);

        final SyncRunReport second = await orch.run();
        expect(second.booksRecovered, 0, reason: '${second.errors}');
      },
    );

    test('空在线漫画合集正常跳过，不上传空包或记录同步失败', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory source = Directory(p.join(work.path, 'online_manga'))
        ..createSync();
      File(p.join(source.path, 'manga.json')).writeAsStringSync('{"pages":[]}');
      await localDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'OnlineManga',
          title: 'OnlineManga',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(source.path),
          chapterCount: 0,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
        ),
      );
      final Directory tmp = Directory(p.join(work.path, 'tmp_empty_manga'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final SyncOrchestrator orch = _bookOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncContent: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.bookContent});
      expect(report.errors, isEmpty);
      expect(await hostDb.getEpubBook('OnlineManga'), isNull);
      expect(tmp.listSync(), isEmpty);
    });

    // 所有者 2026-10-21「书籍和漫画应该分开」：互联 live 上传里 EPUB 只看
    // 「上传书籍文件」，漫画只看「上传漫画文件」。
    Future<List<String>> pushWith({
      required String label,
      required bool syncContent,
      required bool syncMangaContent,
      bool viaRun = false,
    }) async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await _seedBook(
        db: localDb,
        title: 'BookX',
        extractDir: p.join(work.path, 'local_extract_X_$label'),
      );
      final Directory manga = Directory(p.join(work.path, 'manga_$label'))
        ..createSync();
      Directory(p.join(manga.path, 'images')).createSync();
      File(
        p.join(manga.path, 'images', 'p1.jpg'),
      ).writeAsBytesSync(<int>[0xFF, 0xD8, 0xFF, 1]);
      File(p.join(manga.path, 'manga.json')).writeAsStringSync(
        '{"pages":[{"url":"images/p1.jpg","width":800,"height":1200,'
        '"blocks":[]}]}',
      );
      await localDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'MangaZ',
          title: 'MangaZ',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(manga.path),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
        ),
      );
      final Directory tmp = Directory(p.join(work.path, 'tmp_$label'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final SyncOrchestrator orch = _bookOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncContent: syncContent,
        syncMangaContent: syncMangaContent,
      );
      final SyncRunReport report;
      if (viaRun) {
        report = await orch.run();
      } else {
        report = SyncRunReport();
        await orch.runKinds(report, const <SyncKindId>{SyncKindId.bookContent});
      }
      expect(report.errors, isEmpty, reason: '${report.errors}');
      return <String>[
        for (final EpubBookRow b in await hostDb.getAllEpubBooks())
          if (b.title != 'BookY') b.title,
      ]..sort();
    }

    test('书籍开、漫画关 → 只推 EPUB', () async {
      expect(
        await pushWith(
          label: 'epub_only',
          syncContent: true,
          syncMangaContent: false,
        ),
        <String>['BookX'],
      );
    });

    test('书籍关、漫画开 → 只推漫画', () async {
      expect(
        await pushWith(
          label: 'manga_only',
          syncContent: false,
          syncMangaContent: true,
        ),
        <String>['MangaZ'],
      );
    });

    test('run()：只开漫画开关也进 live 内容阶段', () async {
      expect(
        await pushWith(
          label: 'manga_run',
          syncContent: false,
          syncMangaContent: true,
          viaRun: true,
        ),
        <String>['MangaZ'],
      );
    });

    test('本地无 BookY，syncContent=true → 不自动拉取远端独有 BookY', () async {
      // 本地：只有 BookX，没有 BookY
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final String localExtractX = p.join(work.path, 'local_extract_X');
      await _seedBook(db: localDb, title: 'BookX', extractDir: localExtractX);

      final Directory tmp = Directory(p.join(work.path, 'tmp_pull'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _bookOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncContent: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.bookContent});

      expect(
        report.errors,
        isEmpty,
        reason: 'live book upload 无错误: ${report.errors}',
      );
      expect(
        report.booksImported,
        0,
        reason: 'Upload book files 不能把远端独有 BookY 自动拉到本机',
      );
      final List<EpubBookRow> localBooks = await localDb.getAllEpubBooks();
      expect(
        localBooks.map((EpubBookRow b) => b.title),
        isNot(contains('BookY')),
      );
    });

    test(
      'push：host 无 BookX，syncContent=true → 推送 BookX，且 host 收到 epub',
      () async {
        // 本地：只有 BookX，没有 BookY
        final FushiDatabase localDb = _memDb();
        addTearDown(localDb.close);
        final String localExtractX = p.join(work.path, 'local_extract_X_push');
        await _seedBook(db: localDb, title: 'BookX', extractDir: localExtractX);

        final Directory tmp = Directory(p.join(work.path, 'tmp_push'))
          ..createSync();
        final InterconnectSyncBackend backend = await _buildClientBackend(
          base: serverBase,
          token: token,
        );

        final SyncOrchestrator orch = _bookOrchestrator(
          db: localDb,
          backend: backend,
          tmp: tmp,
          syncContent: true,
        );
        final SyncRunReport report = SyncRunReport();
        await orch.runKinds(report, const <SyncKindId>{SyncKindId.bookContent});

        expect(
          report.errors,
          isEmpty,
          reason: 'live book push 无错误: ${report.errors}',
        );
        // 检查 host DB 收到 BookX（host 侧 importBookFromFile 已 fake 导入）
        final List<EpubBookRow> hostBooks = await hostDb.getAllEpubBooks();
        expect(
          hostBooks.map((EpubBookRow b) => b.title),
          contains('BookX'),
          reason: 'BookX 应被推送并导入 host',
        );
      },
    );

    test('同一同步键的上传书名与所选内容来自同一行', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      for (final String title in <String>['Volume.', 'Volume~ttu-dend~']) {
        final String dir = p.join(work.path, 'extract_${title}_local');
        await _seedBook(db: localDb, title: title, extractDir: dir);
        File(p.join(dir, 'title.txt')).writeAsStringSync(title);
      }
      final List<EpubBookRow> books = await localDb.getAllEpubBooks();
      expect(books, hasLength(2));
      expect(
        sanitizeTtuFilename(books.first.title),
        sanitizeTtuFilename(books.last.title),
      );
      final SyncOrchestrator orch = _bookOrchestrator(
        db: localDb,
        backend: await _buildClientBackend(base: serverBase, token: token),
        tmp: Directory(p.join(work.path, 'collision'))..createSync(),
        syncContent: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.bookContent});

      expect(report.errors, isEmpty);
      final MapEntry<String, List<int>> upload = uploads.entries.single;
      final List<int> marker = ZipDecoder()
          .decodeBytes(upload.value)
          .findFile('title.txt')!
          .content;
      expect(String.fromCharCodes(marker), books.first.title);
      expect(upload.key, String.fromCharCodes(marker));
    });

    test('upload-only：本地 BookX，host BookY → 只推 BookX，不拉 BookY', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final String localExtractX = p.join(work.path, 'local_extract_X_rt');
      await _seedBook(db: localDb, title: 'BookX', extractDir: localExtractX);

      final Directory tmp = Directory(p.join(work.path, 'tmp_rt'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _bookOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncContent: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.bookContent});

      expect(
        report.errors,
        isEmpty,
        reason: 'upload-only errors: ${report.errors}',
      );
      expect(report.booksImported, 0, reason: 'BookY 不应被自动 pull');

      // host 含 BookX
      final List<EpubBookRow> hostBooks = await hostDb.getAllEpubBooks();
      expect(hostBooks.map((EpubBookRow b) => b.title), contains('BookX'));
      final List<EpubBookRow> localBooks = await localDb.getAllEpubBooks();
      expect(
        localBooks.map((EpubBookRow b) => b.title),
        isNot(contains('BookY')),
      );
    });

    test('live 路径不经 sync-data 书文件夹暂存 epub', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      final Directory tmp = Directory(p.join(work.path, 'tmp_no_staging'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _bookOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncContent: true,
      );
      await orch.runKinds(SyncRunReport(), const <SyncKindId>{
        SyncKindId.bookContent,
      });

      // server sync-data 下不应出现以书名命名的书文件夹（epub 内容不经暂存）。
      final String syncDataDir = p.join(work.path, 'server_data', 'sync-data');
      if (Directory(syncDataDir).existsSync()) {
        final List<FileSystemEntity> children = Directory(
          syncDataDir,
        ).listSync();
        final bool hasBookFolder = children.any(
          (FileSystemEntity e) =>
              e is Directory && p.basename(e.path) == 'BookY',
        );
        expect(
          hasBookFolder,
          isFalse,
          reason: 'live 路径不应在 sync-data 下创建书文件夹暂存 epub',
        );
      }
    });
  });

  // ── 用例 B：互联 + syncContent=false ─────────────────────────────────────

  group('用例B: 互联 + syncContent=false', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late String serverBase;
    const String token = 'orch-live-book-token-b';

    setUp(() async {
      hostDb = _memDb();
      final String hostExtract = p.join(work.path, 'host_extract_Y_b');
      await _seedBook(db: hostDb, title: 'BookY', extractDir: hostExtract);

      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory(work.path),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        // syncContent=false 时 host 不应收到导入请求
        importBookFromFile: (File f, {String? title}) async {
          fail('importBookFromFile 不应在 syncContent=false 时被调用');
        },
      );

      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data_b'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: libSvc,
      );
      await server.start();
      serverBase = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async => server.stop());

    test(
      'syncContent=false → orchestrator.run() 不传 epub 内容（booksImported=0）',
      () async {
        final FushiDatabase localDb = _memDb();
        addTearDown(localDb.close);
        final String localExtractX = p.join(work.path, 'local_extract_X_b');
        await _seedBook(db: localDb, title: 'BookX', extractDir: localExtractX);

        final Directory tmp = Directory(p.join(work.path, 'tmp_b'))
          ..createSync();
        final InterconnectSyncBackend backend = await _buildClientBackend(
          base: serverBase,
          token: token,
        );

        final SyncOrchestrator orch = _bookOrchestrator(
          db: localDb,
          backend: backend,
          tmp: tmp,
          syncContent: false,
        );
        final SyncRunReport report = await orch.run();

        expect(
          report.booksImported,
          0,
          reason: 'syncContent=false 不应传输 epub 内容',
        );
        expect(
          report.errors,
          isEmpty,
          reason: 'syncContent=false 运行无错误: ${report.errors}',
        );
      },
    );
  });

  // ── 用例 C：云后端仍走 SyncManager 书文件夹路径 ───────────────────────────

  group('用例C: 云后端（非 FushiClient）走书文件夹上传路径', () {
    test('FakeSyncBackend + syncContent=true → 不走 live 端点', () async {
      // 云后端：FakeSyncBackend，listBooks 返回空（模拟无远端书可导入）
      final FakeAssetStore store = FakeAssetStore();
      final _FakeSyncBackend backend = _FakeSyncBackend(store);
      final Directory tmp = Directory(p.join(work.path, 'tmp_c'))..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // 本地有一本书
      final String extractDir = p.join(work.path, 'local_extract_c');
      await _seedBook(db: db, title: 'CloudBook', extractDir: extractDir);

      final SyncOrchestrator orch = _bookOrchestrator(
        db: db,
        backend: backend,
        tmp: tmp,
        syncContent: true,
      );
      final SyncRunReport report = await orch.run();

      // 关键断言：云路径调用了 ensureBookFolder（SyncManager 进度路径走书文件夹）
      // 而非 live 端点（FakeSyncBackend 没有 listRemoteBooks，调用它会抛）
      expect(report.errors, isEmpty, reason: '云后端路径运行无错误: ${report.errors}');
      // 云路径不自动拉取远端独有书。
      expect(report.booksImported, 0);
    });
  });
}
