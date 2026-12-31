/// Task T3.4：orchestrator 音频 live 同步集成测试。
///
/// 用例 A：互联（InterconnectSyncBackend）+ syncLocalAudio=true
///   → 本地音频经 live 端点双向（pull/push），不经 `__local_audio__` 暂存路径。
/// 用例 B：互联 + syncAudioBookFiles=true
///   → 有声书包经 live 端点上传本端独有包，不自动拉取远端独有包，
///     也不经 `audiobook.fushiaudio` 书文件夹暂存。
/// 用例 C：互联 + 开关关（syncLocalAudio=false / syncAudioBookFiles=false）
///   → 对应 live 方法不被调用（计数器=0）。
/// 用例 D：云后端（非 InterconnectSyncBackend）
///   → 仍走原 syncLocalAudioPackages / syncAudiobookPackages（__local_audio__ 路径）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/epub/epub_storage.dart' show EpubStorage;
import 'package:fushi/src/models/local_audio_manager.dart'
    show LocalAudioDbEntry;
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart'
    show LocalAudioSourcePref;
import 'package:fushi_engine/sync/kinds/host_capability.dart'
    show HostCapabilities;
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi/src/sync/host_keyed_scope.dart' show HostKeyedScope;
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_audiobook_fetch.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteDownloadCancelled;
import 'package:fushi/src/sync/remote_audiobook_revision.dart';
import 'package:fushi/src/sync/remote_audiobook_revision_store.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteAudiobookInfo;
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:fushi/src/sync/sync_audiobook_pull_tasks.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'fake_asset_store.dart';
import '../support/app_host_test_assembly.dart';
import 'local_audio_db_fixture.dart';

// ── helpers ───────────────────────────────────────────────────────────────────

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

/// 在 host [db] 里植入一本「带内容」的 EPUB：把一个 [EpubImporter] 能真正解析的
/// 最小 EPUB 结构（mimetype + container.xml + content.opf + 一个 xhtml 章节）写入
/// [extractDir]，并插入 EpubBooks 行。host 的 `exportBook` 会把该目录重打包成 .epub
/// 供 `getRemoteBook` 下载，client 再走真实 `EpubImporter.importFromPath` 导入。
Future<void> _seedHostBookWithContent({
  required FushiDatabase db,
  required String title,
  required String bookKey,
  required String extractDir,
}) async {
  Directory(extractDir).createSync(recursive: true);
  File(
    p.join(extractDir, 'mimetype'),
  ).writeAsStringSync('application/epub+zip');
  final Directory metaInf = Directory(p.join(extractDir, 'META-INF'))
    ..createSync();
  File(p.join(metaInf.path, 'container.xml')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''');
  File(p.join(extractDir, 'content.opf')).writeAsStringSync('''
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
  File(p.join(extractDir, 'chapter.xhtml')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter</title></head>
  <body><p>Hello.</p></body>
</html>
''');

  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: title,
      epubPath: p.join(extractDir, 'original.epub'),
      extractDir: rootRegistry.toStored(extractDir),
      chapterCount: 1,
      chaptersJson: '["ch1"]',
      importedAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );
}

/// 构造并认证一个 [InterconnectSyncBackend]，fake probe 总返回 true。配对写进 [db]
/// （省略时另开一个库）：要按 host 记账（有声书版本记录等）的用例传本机库——产品里
/// 会话与同步编排读写的是同一个库，host 键在那里按配对账本规范化（批 3 B5）。
/// 旧 host：PUT 应答不带内容版本；推过之后读有声书清单一律失败。
class _OldHostListFailsAfterPush extends InterconnectSyncBackend {
  _OldHostListFailsAfterPush(super.probe) : super.withProbe();

  bool _pushed = false;

  @override
  Future<AudiobookPushResult> putRemoteAudiobook(
    String bookKey,
    File file, {
    int? presentSinceAt,
    AudiobookExpectedContent? expected,
    SyncTransferProgress? onProgress,
  }) async {
    await super.putRemoteAudiobook(
      bookKey,
      file,
      presentSinceAt: presentSinceAt,
      expected: expected,
      onProgress: onProgress,
    );
    _pushed = true;
    return const AudiobookPushed(hostRevision: null);
  }

  @override
  Future<List<RemoteAudiobookInfo>> listRemoteAudiobooks() async {
    if (_pushed) throw SyncBackendError('list failed');
    return super.listRemoteAudiobooks();
  }
}

Future<InterconnectSyncBackend> _buildClientBackend({
  required String base,
  required String token,
  FushiDatabase? db,
  InterconnectSyncBackend Function(FushiProbe probe) create =
      InterconnectSyncBackend.withProbe,
}) async {
  final SyncRepository repo = SyncRepository(db ?? _memDb());
  await repo.setFushiClientUrls(<FushiClientUrl>[
    FushiClientUrl(url: base, enabled: true),
  ]);
  await repo.applyManualFushiClientToken(token);
  final InterconnectSyncBackend backend = create(
    (String u, String t) async => true,
  );
  await backend.restoreAuth(repo);
  await backend.authenticate(repo: repo);
  return backend;
}

/// 构造 orchestrator。本地音频源数据库已不再有开关：它只由显式的
/// [SyncOrchestrator.syncLocalAudioSources] / [SyncOrchestrator.runAssetTransferOnly]
/// 驱动，所以这里只剩 syncAudioBookFiles 一个开关。
SyncOrchestrator _audioOrchestrator({
  required FushiDatabase db,
  required Directory tmp,
  required SyncRemote backend,
  bool syncAudioBookFiles = false,
  List<LocalAudioDbEntry> localAudioEntries = const <LocalAudioDbEntry>[],
  Future<void> Function(LocalAudioPackageContents)? onLocalAudioImported,
  SyncAudiobookPullTasks? audiobookPullTasks,
  SyncAudiobookPlayback? audiobookPlayback,
}) => SyncOrchestrator(
  db: db,
  audiobookPullTasks: audiobookPullTasks,
  audiobookPlayback: audiobookPlayback,
  backend: backend,
  dictionaryResourceRoot: tmp,
  audioDatabaseRoot: tmp,
  tempDir: tmp,
  enabled: <SyncToggle>{
    SyncToggle.favorites,
    if (syncAudioBookFiles) SyncToggle.audiobookFiles,
  },
  localAudioEntries: localAudioEntries,
  onLocalAudioImported: onLocalAudioImported,
);

/// 假的有声书会话：[playing] 里的书算「正装在播放器里」（BUG-6374）。
class _FakePlayback implements SyncAudiobookPlayback {
  final Set<String> playing = <String>{};
  final List<String> released = <String>[];

  @override
  bool holdsAudiobook(String sessionBookKey) =>
      playing.contains(sessionBookKey);

  @override
  Future<void> releaseAudiobook(String sessionBookKey) async {
    released.add(sessionBookKey);
    playing.remove(sessionBookKey);
  }
}

/// 只跑有声书文件这一种（BUG-6374 的多轮用例共用）。
Future<SyncRunReport> _runAudiobookFiles(SyncOrchestrator orch) async {
  final SyncRunReport report = SyncRunReport();
  await orch.runKinds(report, const <SyncKindId>{SyncKindId.audiobookFiles});
  return report;
}

/// 与当前配对 host 之间的全部对齐记录。
Future<Map<String, RemoteAudiobookRevisionRecord>> _records(
  FushiDatabase db,
  InterconnectSyncBackend backend,
) async => (await RemoteAudiobookRevisionStore(
  db,
).load()).forSource(await remoteAudiobookRevisionSource(db, backend));

/// host 清单此刻报的 [bookKey] 的内容版本。
Future<String?> _hostRevision(
  InterconnectSyncBackend backend,
  String bookKey,
) async {
  for (final RemoteAudiobookInfo r in await backend.listRemoteAudiobooks()) {
    if (r.bookKey == bookKey) return r.contentRevision;
  }
  return null;
}

/// 本机一行 EPUB 书（没有有声书）。
Future<void> _insertLocalEpub(
  FushiDatabase db,
  Directory work,
  String bookKey,
) => db.insertEpubBook(
  EpubBooksCompanion.insert(
    bookKey: bookKey,
    title: bookKey,
    epubPath: p.join(work.path, '$bookKey.epub'),
    extractDir: null,
    chapterCount: 1,
    chaptersJson: '["ch1"]',
    importedAt: DateTime.now().millisecondsSinceEpoch,
  ),
);

/// 本机一本 EPUB 有声书：音频 [tracks] 放在 [root] 下（真文件），返回它的字幕文件。
Future<File> _seedLocalAudiobook(
  FushiDatabase db,
  Directory work, {
  required String bookKey,
  required Directory root,
  required List<String> tracks,
}) async {
  await _insertLocalEpub(db, work, bookKey);
  final File srt = File(p.join(work.path, '$bookKey.srt'))
    ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nch1\n');
  await db.upsertSrtBook(
    SrtBooksCompanion.insert(
      uid: 'srtbook_epub_$bookKey',
      title: bookKey,
      srtPath: rootRegistry.toStored(srt.path),
      importedAt: DateTime.now().millisecondsSinceEpoch,
      bookKey: Value(bookKey),
      audioRoot: Value(rootRegistry.toStored(root.path)),
    ),
  );
  await db.upsertAudiobook(
    AudiobooksCompanion.insert(
      bookKey: bookKey,
      alignmentFormat: 'srt',
      alignmentPath: rootRegistry.toStored(srt.path),
    ),
  );
  await _setLocalAudiobookTracks(
    db,
    bookKey: bookKey,
    root: root,
    tracks: tracks,
  );
  return srt;
}

/// 把本机有声书 [bookKey] 的音频换成 [root] 下的 [tracks]（不存在的文件当场写出）。
Future<void> _setLocalAudiobookTracks(
  FushiDatabase db, {
  required String bookKey,
  required Directory root,
  required List<String> tracks,
}) async {
  final List<StoredPathElement> stored = <StoredPathElement>[
    for (final String name in tracks)
      rootRegistry.toStored(p.join(root.path, name)),
  ];
  for (final String name in tracks) {
    final File f = File(p.join(root.path, name));
    if (!f.existsSync()) f.writeAsStringSync('audio $name');
  }
  await db.patchAudiobook(
    bookKey,
    AudiobooksCompanion(
      audioRoot: Value(rootRegistry.toStored(root.path)),
      audioPathsJson: Value<List<StoredPathElement>?>(stored),
    ),
  );
  await (db.update(db.srtBooks)..where((t) => t.bookKey.equals(bookKey))).write(
    SrtBooksCompanion(audioPathsJson: Value<List<StoredPathElement>?>(stored)),
  );
}

// ── Fake staged backend（云路径用）────────────────────────────────────────────

class _FakeSyncBackend implements SyncBackend {
  _FakeSyncBackend(this._store);
  final FakeAssetStore _store;

  int ensureNamespaceCalled = 0;

  @override
  Future<String> ensureNamespace(String name) {
    ensureNamespaceCalled++;
    return _store.ensureNamespace(name);
  }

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
  }) => _store.ensureFolder(rootFolderId, bookTitle);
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
  // 这些用例跑真实 FushiSyncServer（真 socket），故**不能**初始化
  // TestWidgetsFlutterBinding（它会把所有 HttpClient 请求拦成 HTTP 400）。
  // 用例 B2 的 client 侧真实 EpubImporter 需要书籍存储基目录，而 path_provider
  // 在无 binding 时不可用 → 改用 EpubStorage.debugBaseDirectoryOverride 注入。
  late Directory work;
  late Directory epubBaseDir;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('orch_live_audio_');
    epubBaseDir = await Directory.systemTemp.createTemp(
      'orch_live_audio_epub_base_',
    );
    EpubStorage.debugBaseDirectoryOverride = epubBaseDir.path;
  });
  tearDown(() async {
    EpubStorage.debugBaseDirectoryOverride = null;
    if (work.existsSync()) await work.delete(recursive: true);
    try {
      if (epubBaseDir.existsSync()) await epubBaseDir.delete(recursive: true);
    } catch (_) {}
  });

  // ── 用例 A：互联 live 本地音频传输 ────────────────────────────────────────

  group('用例A: 互联 live 路径（显式本地音频传输）', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late String serverBase;
    const String token = 'orch-live-audio-token';

    /// host 上植入一个本地音频来源 "NHK ラジオ"（fake .db 文件 + LocalAudioDbEntry）。
    late Directory hostAudioDir;
    late File hostDbFile;

    setUp(() async {
      hostDb = _memDb();

      // 准备 host 音频文件：exportLocalAudio 需要一个存在的文件（exportLocalAudioPackage
      // 只 zip 文件内容）；没有读得开的库就不会被列给对端。
      hostAudioDir = Directory(p.join(work.path, 'host_audio'))
        ..createSync(recursive: true);
      hostDbFile = File(p.join(hostAudioDir.path, 'nhk_radio.db'));
      writeLocalAudioDbFixture(hostDbFile.path);

      final List<LocalAudioDbEntry> hostEntries = <LocalAudioDbEntry>[
        LocalAudioDbEntry(
          path: hostDbFile.path,
          displayName: 'NHK ラジオ',
          enabled: true,
          sources: const <LocalAudioSourcePref>[],
        ),
      ];

      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory(work.path),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        localAudioEntries: hostEntries,
        localAudioStagingDir: Directory(work.path),
        onLocalAudioImported: (LocalAudioPackageContents c) async {},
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

    test('pull：本地无 NHK ラジオ，显式传输 → 拉取并注册，localAudioImported=1', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      final Directory tmp = Directory(p.join(work.path, 'tmp_pull'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final List<String> imported = <String>[];
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        localAudioEntries: const <LocalAudioDbEntry>[], // 本地无音频来源
        onLocalAudioImported: (LocalAudioPackageContents c) async {
          imported.add(c.displayName);
        },
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.localAudio});

      expect(
        report.errors,
        isEmpty,
        reason: 'live pull local audio 无错误: ${report.errors}',
      );
      expect(report.localAudioImported, 1, reason: 'NHK ラジオ 应从 host pull 并注册');
      expect(
        imported,
        contains('NHK ラジオ'),
        reason: 'onLocalAudioImported 应被调用',
      );
    });

    test('BUG-3702 pull：本地有同名条目但库文件不在本机（导入别的设备的配置方案）'
        '→ 仍拉取，不被悬空引用挡住', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      final Directory tmp = Directory(p.join(work.path, 'tmp_pull_dangling'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final List<String> imported = <String>[];
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        // 配置方案从另一台设备带来的引用：同名，但本机没有这个文件。
        localAudioEntries: <LocalAudioDbEntry>[
          LocalAudioDbEntry(
            path: p.join(work.path, 'not_on_this_device', 'local_audio_1.db'),
            displayName: 'NHK ラジオ',
          ),
        ],
        onLocalAudioImported: (LocalAudioPackageContents c) async {
          imported.add(c.displayName);
        },
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.localAudio});

      expect(
        report.errors,
        isEmpty,
        reason: '悬空引用不该被当成「本端有」去推送: ${report.errors}',
      );
      expect(
        report.localAudioImported,
        1,
        reason: '文件不在本机的同名条目不算「本端有」，远端那份必须被拉下来',
      );
      expect(imported, <String>['NHK ラジオ']);
    });

    test('push：本地有 Local ライブラリ，host 无 → 推送到 host', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      // 本地音频来源：一份最小的真实库
      final Directory localAudioDir = Directory(
        p.join(work.path, 'local_audio'),
      )..createSync();
      final File localDbFile = File(p.join(localAudioDir.path, 'local_lib.db'));
      writeLocalAudioDbFixture(localDbFile.path);

      final List<LocalAudioDbEntry> localEntries = <LocalAudioDbEntry>[
        LocalAudioDbEntry(
          path: localDbFile.path,
          displayName: 'Local ライブラリ',
          enabled: true,
          sources: const <LocalAudioSourcePref>[],
        ),
      ];

      final Directory tmp = Directory(p.join(work.path, 'tmp_push'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        localAudioEntries: localEntries,
        onLocalAudioImported: (LocalAudioPackageContents c) async {},
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.localAudio});

      expect(
        report.errors,
        isEmpty,
        reason: 'live push local audio 无错误: ${report.errors}',
      );
      expect(report.localAudioExported, 1, reason: 'Local ライブラリ 应被推送到 host');
    });

    test('live 路径不经 __local_audio__ 暂存目录（服务端 sync-data 下无该目录）', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      final Directory tmp = Directory(p.join(work.path, 'tmp_no_staging'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        localAudioEntries: const <LocalAudioDbEntry>[],
        onLocalAudioImported: (LocalAudioPackageContents c) async {},
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.localAudio});

      // live 路径绕过暂存：server sync-data 目录下不应出现 __local_audio__ 目录。
      final String syncDataDir = p.join(work.path, 'server_data', 'sync-data');
      if (Directory(syncDataDir).existsSync()) {
        final List<FileSystemEntity> children = Directory(
          syncDataDir,
        ).listSync();
        final bool hasLocalAudioFolder = children.any(
          (FileSystemEntity e) =>
              e is Directory && p.basename(e.path) == '__local_audio__',
        );
        expect(
          hasLocalAudioFolder,
          isFalse,
          reason: 'live 路径不应在 sync-data 下创建 __local_audio__ 暂存目录',
        );
      }
      expect(report.errors, isEmpty);
    });
  });

  // ── 用例 B：互联 live + syncAudioBookFiles=true（上传语义）───────────────

  group('用例B: 互联 live 上传路径（syncAudioBookFiles=true）', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late String serverBase;
    const String token = 'orch-live-audiobook-token';

    setUp(() async {
      hostDb = _memDb();

      // host 上植入一本有声书（Audiobooks + SrtBooks 行 + 音频目录）。
      //
      // BUG-2551：音频目录里必须真有一个音频文件。这里原本是个**空目录**——于是
      // 这组用例一直在验「零音频包能被打包、上传、落库」，也就是把 bug 行为当成
      // 正确行为钉死了（断言只数 imported/exported，从不问音频有没有落地）。
      final Directory hostAudioRoot = Directory(
        p.join(work.path, 'host_audiobook_root'),
      )..createSync(recursive: true);
      File(
        p.join(hostAudioRoot.path, 'host_track01.mp3'),
      ).writeAsStringSync('host audio bytes');

      // 先插入书籍行（audiobook 需要对应的 epub_books 行）
      await hostDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'HostAudioBook',
          title: 'Host Audio Book',
          epubPath: p.join(work.path, 'host_audio.epub'),
          extractDir: null,
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );

      // 准备最小 SRT 文件（SrtBook srtPath 需要真实路径）
      final File hostSrtFile = File(p.join(work.path, 'host_audio.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\ntest\n');

      // 插入 SrtBook
      await hostDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_uid-host-srt-1',
          title: 'Host Audio Book',
          srtPath: rootRegistry.toStored(hostSrtFile.path),
          importedAt: DateTime.now().millisecondsSinceEpoch,
          bookKey: const Value('HostAudioBook'),
          audioRoot: Value(rootRegistry.toStored(hostAudioRoot.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(<StoredPathElement>[
            rootRegistry.toStored(
              p.join(hostAudioRoot.path, 'host_track01.mp3'),
            ),
          ]),
        ),
      );

      // 插入 Audiobook
      await hostDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'HostAudioBook',
          audioRoot: Value(rootRegistry.toStored(hostAudioRoot.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(<StoredPathElement>[
            rootRegistry.toStored(
              p.join(hostAudioRoot.path, 'host_track01.mp3'),
            ),
          ]),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(hostSrtFile.path),
        ),
      );

      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory(work.path),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        audioDatabaseRoot: hostAudioRoot,
        onLocalAudioImported: (LocalAudioPackageContents c) async {},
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

    test('本地无 HostAudioBook 有声书 → 不自动拉取远端独有有声书', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      final Directory tmp = Directory(p.join(work.path, 'tmp_ab_pull'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(
        report.errors,
        isEmpty,
        reason: 'live audiobook upload 无错误: ${report.errors}',
      );
      expect(
        report.audiobooksImported,
        0,
        reason: 'Upload audiobook files 不能把远端独有有声书自动拉到本机',
      );
      expect(await localDb.getAudiobookByBookKey('HostAudioBook'), isNull);
    });

    test('pull（TODO-809）：本地有 HostAudioBook 的 EPUB 但缺音频，host 有 → '
        '双向拉取下载并解包落盘', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      // 本地已有同 bookKey 的 EPUB 书行，但没有 Audiobook/SrtBook（缺音频）。
      // 这是 toPull 唯一应动作的场景：有书可绑，不会落孤儿有声书行。
      await localDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'HostAudioBook',
          title: 'Host Audio Book',
          epubPath: p.join(work.path, 'local_host_audio.epub'),
          extractDir: null,
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      expect(
        await localDb.getAudiobookByBookKey('HostAudioBook'),
        isNull,
        reason: '前置：本地此时缺音频',
      );

      final Directory tmp = Directory(p.join(work.path, 'tmp_ab_pull_ok'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(
        report.errors,
        isEmpty,
        reason: 'live pull audiobook 无错误: ${report.errors}',
      );
      expect(
        report.audiobooksImported,
        1,
        reason: 'host 独有有声书且本地有同 bookKey EPUB → 应被拉取导入',
      );
      expect(
        report.booksImported,
        0,
        reason: '场景B：本地已有 EPUB → 只补音频，绝不重导 EPUB（TODO-873 守护绿路径）',
      );
      final AudiobookRow? pulled = await localDb.getAudiobookByBookKey(
        'HostAudioBook',
      );
      expect(pulled, isNotNull, reason: '拉取后本地应出现 HostAudioBook 的 Audiobook 行');
      // BUG-2551：只断言「有行」正是这个 bug 藏了这么久的原因——一本零音频的书
      // 同样会让这行断言通过。真正要问的是音频落没落地。
      expect(
        await audiobookAudioIsIntact(
          audioPathsJson: pulled!.audioPathsJson,
          audioRoot: rootRegistry.resolveNullable(pulled.audioRoot),
        ),
        isTrue,
        reason: '拉回来的必须是一本能播的书，不是一本只有字幕的壳',
      );
      // sweep 自动补拉与书架手动下载经同一个记录入口：记下这份包是 host 哪一版，
      // 之后 host 换了音频 / 字幕，书架才会提示「对端有更新」。
      final String? hostRevision = (await backend.listRemoteAudiobooks())
          .singleWhere((RemoteAudiobookInfo a) => a.bookKey == 'HostAudioBook')
          .contentRevision;
      expect(hostRevision, isNotNull);
      final RemoteAudiobookRevisionRecord? record = (await _records(
        localDb,
        backend,
      ))[remoteAudiobookRevisionKeyForBook('HostAudioBook')];
      expect(record?.revision, hostRevision);
      expect(record?.sourceId, startsWith('interconnect|'));
    });

    // ── B5trcDxSnf：sweep 补拉接进 app 级下载任务表 ─────────────────────────────

    Future<FushiDatabase> localDbWithBookMissingAudio(String name) async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await localDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'HostAudioBook',
          title: 'Host Audio Book',
          epubPath: p.join(work.path, '$name.epub'),
          extractDir: null,
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return localDb;
    }

    test('B5trcDxSnf: sweep 补拉登记成下载任务（落地书键 = 这本书），书架遮罩看得到', () async {
      final FushiDatabase localDb = await localDbWithBookMissingAudio(
        'sweep_task',
      );
      final Directory tmp = Directory(p.join(work.path, 'tmp_ab_sweep_task'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final InterconnectDownloadManager manager = InterconnectDownloadManager();
      addTearDown(manager.dispose);
      // 任务在跑时书架本地卡按落地书键找得到它（遮罩 / 后台任务环的数据源）。
      bool sawRunningOnBook = false;
      manager.addListener(() {
        if (manager.isBookDownloadRunning('HostAudioBook')) {
          sawRunningOnBook = true;
        }
      });

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
        audiobookPullTasks: manager,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(report.audiobooksImported, 1);
      expect(await localDb.getAudiobookByBookKey('HostAudioBook'), isNotNull);
      expect(sawRunningOnBook, isTrue);
      final InterconnectDownloadTask? task = manager.taskFor(
        InterconnectDownloadManager.syncAudiobookTaskId('HostAudioBook'),
      );
      expect(task, isNotNull, reason: 'sweep 补拉必须进下载任务表');
      expect(task!.status, InterconnectDownloadStatus.completed);
      expect(task.kind, InterconnectDownloadKind.audiobook);
      expect(task.landedBookKey, 'HostAudioBook');
      expect(task.title, 'Host Audio Book');
      expect(task.stages, <InterconnectDownloadStage>[
        InterconnectDownloadStage.audiobook,
      ]);
      expect(manager.isBookDownloadRunning('HostAudioBook'), isFalse);
    });

    test('B5trcDxSnf: 书架上正在手动拉同一本书时 sweep 跳过，不重复拉同一个包', () async {
      final FushiDatabase localDb = await localDbWithBookMissingAudio(
        'sweep_busy',
      );
      final Directory tmp = Directory(p.join(work.path, 'tmp_ab_sweep_busy'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final InterconnectDownloadManager manager = InterconnectDownloadManager();
      addTearDown(manager.dispose);
      // 书架「从对端下载有声书」的手动任务：键是 host downloadId，落地书键是本书。
      final Completer<void> manualDone = Completer<void>();
      final Future<InterconnectDownloadTask> manual = manager.startBookDownload(
        downloadId: 'HostAudioBook',
        title: 'Host Audio Book',
        dest: File(p.join(tmp.path, 'manual.fushiaudio')),
        landedBookKey: 'HostAudioBook',
        stages: const <InterconnectDownloadStage>[
          InterconnectDownloadStage.audiobook,
        ],
        run: (File _, {void Function(double progress)? onProgress}) =>
            manualDone.future,
      );
      expect(manager.isBookDownloadRunning('HostAudioBook'), isTrue);

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
        audiobookPullTasks: manager,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(report.audiobooksImported, 0, reason: '手动任务在拉，sweep 必须让开');
      expect(await localDb.getAudiobookByBookKey('HostAudioBook'), isNull);
      expect(
        manager.taskFor(
          InterconnectDownloadManager.syncAudiobookTaskId('HostAudioBook'),
        ),
        isNull,
        reason: 'sweep 不得为同一本书另起任务',
      );
      // 反方向：sweep 的任务在跑时手动入口按同一判据让开（runAudiobookPull 判忙）。
      expect(
        await manager.runAudiobookPull(
          bookKey: 'HostAudioBook',
          title: 'Host Audio Book',
          dest: File(p.join(tmp.path, 'sweep.fushiaudio')),
          body:
              ({
                required void Function(double fraction) onProgress,
                required void Function(int received, int? total) onBytes,
              }) async => fail('同一本书已有在跑任务时不得跑本体'),
        ),
        isFalse,
      );
      manualDone.complete();
      await manual;
    });

    test('push：本地有 LocalAudioBook 有声书，host 无 → 推送到 host', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      // 插入本地有声书（本地独有，host 不含此 bookKey）。
      // BUG-2551：音频目录里要真有音频，否则这本书按新判据就是「本端缺音频」，
      // 不该被推给 host（推上去的会是个零音频包）。
      final Directory localAudioRoot = Directory(
        p.join(work.path, 'local_audiobook_root'),
      )..createSync(recursive: true);
      File(
        p.join(localAudioRoot.path, 'local_track01.mp3'),
      ).writeAsStringSync('local audio bytes');

      await localDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'LocalAudioBook',
          title: 'Local Audio Book',
          epubPath: p.join(work.path, 'local_audio.epub'),
          extractDir: null,
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );

      final File localSrtFile = File(p.join(work.path, 'local_audio.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\ntest\n');

      await localDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_uid-local-srt-1',
          title: 'Local Audio Book',
          srtPath: rootRegistry.toStored(localSrtFile.path),
          importedAt: DateTime.now().millisecondsSinceEpoch,
          bookKey: const Value('LocalAudioBook'),
          audioRoot: Value(rootRegistry.toStored(localAudioRoot.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(<StoredPathElement>[
            rootRegistry.toStored(
              p.join(localAudioRoot.path, 'local_track01.mp3'),
            ),
          ]),
        ),
      );
      await localDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'LocalAudioBook',
          audioRoot: Value(rootRegistry.toStored(localAudioRoot.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(<StoredPathElement>[
            rootRegistry.toStored(
              p.join(localAudioRoot.path, 'local_track01.mp3'),
            ),
          ]),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(localSrtFile.path),
        ),
      );

      // 这台设备以前从 host 下载过这本（记过 host 当时的内容版本），之后 host 那份
      // 没了、本机把自己的推回去：推完 host 的版本就是本机这份，旧记录必须作废，
      // 否则书架会把本机自己的推送报成「对端有更新」。
      await RemoteAudiobookRevisionStore(localDb).recordHostedRevision(
        HostKeyedScope.forTesting(localDb, 'stale-host'),
        key: remoteAudiobookRevisionKeyForBook('LocalAudioBook'),
        librarySourceId: 'interconnect',
        revision: 'r1-stale',
      );

      final Directory tmp = Directory(p.join(work.path, 'tmp_ab_push'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(
        report.errors,
        isEmpty,
        reason: 'live push audiobook 无错误: ${report.errors}',
      );
      expect(
        report.audiobooksExported,
        1,
        reason: 'LocalAudioBook 有声书应被推送到 host',
      );
      // 推完 host 那份就是本机这份：记录换成推送后 host 报的版本（BUG-6374 起记一对
      // 版本，不再只是作废），书架不能把本机自己的推送报成「对端有更新」。
      final String? hostRevision = await _hostRevision(
        backend,
        'LocalAudioBook',
      );
      final RemoteAudiobookRevisionRecord? record = (await _records(
        localDb,
        backend,
      ))[remoteAudiobookRevisionKeyForBook('LocalAudioBook')];
      expect(hostRevision, isNotNull);
      expect(
        remoteAudiobookUpdateAvailable(
          stored: record,
          sourceId: await remoteAudiobookRevisionSource(localDb, backend),
          remoteRevision: hostRevision,
        ),
        isFalse,
        reason: '推送后 host 就是本机这份，不该提示「对端有更新」',
      );
    });

    // ── BUG-6374：两端都有的有声书按内容版本跟进 ──────────────────────────────

    test('BUG-6374 push：本机补了章节（多一个音频文件）→ 下一轮把新的一版推给 host，'
        '再下一轮不动', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory root = Directory(p.join(work.path, 'grow_root'))
        ..createSync(recursive: true);
      final File srt = await _seedLocalAudiobook(
        localDb,
        work,
        bookKey: 'GrowBook',
        root: root,
        tracks: const <String>['tts_s0001.mp3'],
      );
      // 配对账本与对齐记录同一个库（与 app 一样）：对齐记录按配对的 host 记账。
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_grow'))..createSync(),
        syncAudioBookFiles: true,
      );

      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.errors, isEmpty, reason: '${first.errors}');
      expect(first.audiobooksExported, 1, reason: '第一次：host 没有 → 推');

      // 制作台补做了第 2 章：多一个音频文件，字幕也跟着变。
      await _setLocalAudiobookTracks(
        localDb,
        bookKey: 'GrowBook',
        root: root,
        tracks: const <String>['tts_s0001.mp3', 'tts_s0002.mp3'],
      );
      srt.writeAsStringSync(
        '1\n00:00:00,000 --> 00:00:01,000\nch1\n\n'
        '2\n00:00:01,000 --> 00:00:02,000\nch2\n',
      );

      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(
        second.audiobooksExported,
        1,
        reason: '只有本机改过 → 把新的一版推给 host（以前两端都有就当已同步）',
      );
      expect(second.audiobooksImported, 0);
      final AudiobookRow? onHost = await hostDb.getAudiobookByBookKey(
        'GrowBook',
      );
      expect(onHost!.audioPathsJson, hasLength(2), reason: 'host 上要有两章');

      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.errors, isEmpty, reason: '${third.errors}');
      expect(third.audiobooksExported, 0, reason: '推完两端对齐，不再重推');
      expect(third.audiobooksImported, 0, reason: '不能把刚推上去的再拉回来');
    });

    test('BUG-6374 pull：host 换了字幕、本机没改 → 下一轮拉回新的一版，再下一轮不动', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await _insertLocalEpub(localDb, work, 'HostAudioBook');
      // 配对账本与对齐记录同一个库（与 app 一样）：对齐记录按配对的 host 记账。
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_follow_pull'))..createSync(),
        syncAudioBookFiles: true,
      );

      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.errors, isEmpty, reason: '${first.errors}');
      expect(first.audiobooksImported, 1, reason: '第一次：本机缺音频 → 拉');
      // 内容指纹跨设备可比：拉下来的这份与 host 那份算出同一个值（路径、修改时刻都不同）。
      final RemoteAudiobookInfo hostInfo =
          (await backend.listRemoteAudiobooks()).firstWhere(
            (RemoteAudiobookInfo r) => r.bookKey == 'HostAudioBook',
          );
      expect(hostInfo.contentFingerprint, isNotNull);
      final LocalAudiobookContent? pulledContent = await localAudiobookContent(
        localDb,
        remoteAudiobookRevisionKeyForBook('HostAudioBook'),
      );
      expect(pulledContent?.fingerprint, hostInfo.contentFingerprint);

      File(p.join(work.path, 'host_audio.srt')).writeAsStringSync(
        '\n2\n00:00:01,000 --> 00:00:02,000\nnew on host\n',
        mode: FileMode.append,
      );

      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(second.audiobooksImported, 1, reason: '只有 host 改过 → 拉回新的一版');
      expect(second.audiobooksExported, 0);
      final AudiobookRow? local = await localDb.getAudiobookByBookKey(
        'HostAudioBook',
      );
      expect(
        File(
          rootRegistry.localPathOrEmpty(local!.alignmentPath),
        ).readAsStringSync(),
        contains('new on host'),
      );

      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.errors, isEmpty, reason: '${third.errors}');
      expect(third.audiobooksImported, 0, reason: '拉完两端对齐，不再重拉');
      expect(third.audiobooksExported, 0, reason: '不能把刚拉下来的再推回去');
    });

    test('BUG-6374 conflict：两端都改过 → 都不动，报告里说明', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await _insertLocalEpub(localDb, work, 'HostAudioBook');
      // 配对账本与对齐记录同一个库（与 app 一样）：对齐记录按配对的 host 记账。
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_conflict'))..createSync(),
        syncAudioBookFiles: true,
      );
      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.audiobooksImported, 1, reason: '${first.errors}');

      File(
        p.join(work.path, 'host_audio.srt'),
      ).writeAsStringSync('\nhost edit\n', mode: FileMode.append);
      final AudiobookRow? local = await localDb.getAudiobookByBookKey(
        'HostAudioBook',
      );
      final File localSrt = File(
        rootRegistry.localPathOrEmpty(local!.alignmentPath),
      );
      localSrt.writeAsStringSync('\nlocal edit\n', mode: FileMode.append);

      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.audiobooksImported, 0, reason: '冲突不覆盖本机');
      expect(second.audiobooksExported, 0, reason: '冲突不覆盖 host');
      expect(
        second.errors.where((String e) => e.contains('different versions')),
        hasLength(1),
        reason: '${second.errors}',
      );
      expect(localSrt.readAsStringSync(), contains('local edit'));
      expect(
        File(p.join(work.path, 'host_audio.srt')).readAsStringSync(),
        isNot(contains('local edit')),
      );
      final String key = remoteAudiobookRevisionKeyForBook('HostAudioBook');
      final RemoteAudiobookRevisionStore store = RemoteAudiobookRevisionStore(
        localDb,
      );
      expect(
        remoteAudiobookInConflict(
          stored: (await _records(localDb, backend))[key],
          sourceId: await remoteAudiobookRevisionSource(localDb, backend),
          remoteRevision: await _hostRevision(backend, 'HostAudioBook'),
        ),
        isTrue,
        reason: '冲突记进记录：书架据此给出「保留本机这份」',
      );

      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.errors, isEmpty, reason: '同一个冲突不每轮再报: ${third.errors}');
      expect(third.audiobooksExported + third.audiobooksImported, 0);

      // 用户在书架上选「保留本机这份」→ 下一轮推本机这份，之后两端对齐。
      expect(
        await store.keepLocalForConflict(
          key,
          sourceId: await remoteAudiobookRevisionSource(localDb, backend),
        ),
        isTrue,
      );
      final SyncRunReport fourth = await _runAudiobookFiles(orch);
      expect(fourth.errors, isEmpty, reason: '${fourth.errors}');
      expect(fourth.audiobooksExported, 1, reason: '选了本机这份 → 推');
      final AudiobookRow? onHost = await hostDb.getAudiobookByBookKey(
        'HostAudioBook',
      );
      expect(
        File(
          rootRegistry.localPathOrEmpty(onHost!.alignmentPath),
        ).readAsStringSync(),
        contains('local edit'),
      );
      expect((await _records(localDb, backend))[key]?.conflictRevision, isNull);

      final SyncRunReport fifth = await _runAudiobookFiles(orch);
      expect(fifth.errors, isEmpty, reason: '${fifth.errors}');
      expect(fifth.audiobooksExported + fifth.audiobooksImported, 0);
    });

    test('BUG-6374 adopt：两端都有、从没记过对齐点 → 第一轮只记下不传输；'
        '之后本机改了 → 推', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory root = Directory(p.join(work.path, 'adopt_root'))
        ..createSync(recursive: true);
      // 本机自己也有 HostAudioBook，内容与 host 那份相同（例如以前推上去的，那时还不
      // 记对齐点）：文件名 / 路径不同，字节相同 → 指纹相同。
      File(
        p.join(root.path, 'mine01.mp3'),
      ).writeAsStringSync('host audio bytes');
      final File srt = await _seedLocalAudiobook(
        localDb,
        work,
        bookKey: 'HostAudioBook',
        root: root,
        tracks: const <String>['mine01.mp3'],
      );
      srt.writeAsStringSync(
        File(p.join(work.path, 'host_audio.srt')).readAsStringSync(),
      );
      // 配对账本与对齐记录同一个库（与 app 一样）：对齐记录按配对的 host 记账。
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_adopt'))..createSync(),
        syncAudioBookFiles: true,
      );

      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.errors, isEmpty, reason: '${first.errors}');
      expect(first.audiobooksExported, 0, reason: '两端同一份：不传输');
      expect(first.audiobooksImported, 0, reason: '两端同一份：不传输');
      expect(
        (await _records(
          localDb,
          backend,
        ))[remoteAudiobookRevisionKeyForBook('HostAudioBook')]?.localRevision,
        isNotNull,
        reason: '记下这一刻两端的版本作为对齐点',
      );

      srt.writeAsStringSync('\nlocal change\n', mode: FileMode.append);
      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(second.audiobooksExported, 1, reason: '对齐之后只有本机改过 → 推');
    });

    test('BUG-6374 早已分叉、本机多一章：两端都有、从没记过对齐点 → '
        '报冲突由用户选，不按章节多少自动判谁赢', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory root = Directory(p.join(work.path, 'diverged_root'))
        ..createSync(recursive: true);
      // 升级前：本机推过 HostAudioBook（一章）之后又补了一章，host 停在旧的一版。
      // host 那一章本机也有（同样的字节；没对齐过、没 cue，签名按字节数），本机多一章。
      File(
        p.join(root.path, 'mine01.mp3'),
      ).writeAsStringSync('host audio bytes');
      await _seedLocalAudiobook(
        localDb,
        work,
        bookKey: 'HostAudioBook',
        root: root,
        tracks: const <String>['mine01.mp3', 'mine02.mp3'],
      );
      File(
        p.join(root.path, 'mine02.mp3'),
      ).writeAsStringSync('a second, longer chapter');
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_diverged'))..createSync(),
        syncAudioBookFiles: true,
      );

      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.audiobooksExported + first.audiobooksImported, 0);
      expect(
        first.errors.where((String e) => e.contains('different versions')),
        hasLength(1),
        reason: '${first.errors}',
      );
      final AudiobookRow? onHost = await hostDb.getAudiobookByBookKey(
        'HostAudioBook',
      );
      expect(onHost!.audioPathsJson, hasLength(1), reason: 'host 那份原样');
    });

    test('BUG-6374 早已分叉、谁也不是谁的扩充：报冲突不传输；'
        '书架选「保留本机这份」→ 推', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory root = Directory(p.join(work.path, 'split_root'))
        ..createSync(recursive: true);
      // 一章对一章，但字幕不同：两份各改过，没有一份包含另一份。
      final File srt = await _seedLocalAudiobook(
        localDb,
        work,
        bookKey: 'HostAudioBook',
        root: root,
        tracks: const <String>['mine01.mp3'],
      );
      srt.writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nmy own edit\n');
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_split'))..createSync(),
        syncAudioBookFiles: true,
      );

      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.audiobooksExported + first.audiobooksImported, 0);
      expect(
        first.errors.where((String e) => e.contains('different versions')),
        hasLength(1),
        reason: '早已分叉不再静默记成对齐: ${first.errors}',
      );
      final String key = remoteAudiobookRevisionKeyForBook('HostAudioBook');
      final RemoteAudiobookRevisionStore store = RemoteAudiobookRevisionStore(
        localDb,
      );
      final RemoteAudiobookRevisionRecord? record = (await _records(
        localDb,
        backend,
      ))[key];
      expect(record?.conflictRevision, isNotNull);
      expect(record?.revision, isNull, reason: '从没对齐过');
      expect(
        remoteAudiobookUpdateAvailable(
          stored: record,
          sourceId: await remoteAudiobookRevisionSource(localDb, backend),
          remoteRevision: await _hostRevision(backend, 'HostAudioBook'),
        ),
        isTrue,
        reason: '书架照样给出「下载更新」（用对端那份）',
      );

      expect(
        await store.keepLocalForConflict(
          key,
          sourceId: await remoteAudiobookRevisionSource(localDb, backend),
        ),
        isTrue,
      );
      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(second.audiobooksExported, 1);
      final AudiobookRow? onHost = await hostDb.getAudiobookByBookKey(
        'HostAudioBook',
      );
      expect(
        File(
          rootRegistry.localPathOrEmpty(onHost!.alignmentPath),
        ).readAsStringSync(),
        contains('my own edit'),
      );

      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.errors, isEmpty, reason: '${third.errors}');
      expect(third.audiobooksExported + third.audiobooksImported, 0);
    });

    /// 只改写库里的 cue、不碰任何文件（「重新匹配字幕」就是这样写的）。
    Future<void> rewriteCues(
      FushiDatabase db,
      String text, {
      List<int> fileEndsMs = const <int>[1000],
    }) => db.replaceCuesForBook('HostAudioBook', <AudioCuesCompanion>[
      for (int i = 0; i < fileEndsMs.length; i++)
        AudioCuesCompanion.insert(
          bookKey: 'HostAudioBook',
          chapterHref: 'ch1',
          sentenceIndex: i,
          textFragmentId: '$text-$i',
          cueText: text,
          startMs: 0,
          endMs: fileEndsMs[i],
          audioFileIndex: i,
        ),
    ]);

    test('BUG-6374 重新匹配字幕（只改库里的 cue）：host 没变 → 推；host 又变 → 冲突', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await _insertLocalEpub(localDb, work, 'HostAudioBook');
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_rematch'))..createSync(),
        syncAudioBookFiles: true,
      );
      expect((await _runAudiobookFiles(orch)).audiobooksImported, 1);

      await rewriteCues(localDb, 'rematched');
      final SyncRunReport push = await _runAudiobookFiles(orch);
      expect(push.errors, isEmpty, reason: '${push.errors}');
      expect(push.audiobooksExported, 1);
      expect(
        (await hostDb.getCuesForBook('HostAudioBook')).single.cueText,
        'rematched',
      );

      await rewriteCues(localDb, 'rematched again');
      await rewriteCues(hostDb, 'rematched on host');
      final SyncRunReport both = await _runAudiobookFiles(orch);
      expect(both.audiobooksExported + both.audiobooksImported, 0);
      expect(both.errors, hasLength(1), reason: '${both.errors}');
      expect(
        (await localDb.getCuesForBook('HostAudioBook')).single.cueText,
        'rematched again',
      );
      expect(
        (await hostDb.getCuesForBook('HostAudioBook')).single.cueText,
        'rematched on host',
      );
    });

    test('BUG-6374 文件被重新拷贝（路径 / 修改时刻变、内容没变）：不重传，之后照常跟进', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await _insertLocalEpub(localDb, work, 'HostAudioBook');
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_moved'))..createSync(),
        syncAudioBookFiles: true,
      );
      expect((await _runAudiobookFiles(orch)).audiobooksImported, 1);

      Future<void> touch(FushiDatabase db) async {
        final AudiobookRow row = (await db.getAudiobookByBookKey(
          'HostAudioBook',
        ))!;
        for (final String path in rootRegistry.localPathsOrEmpty(
          row.audioPathsJson!,
        )) {
          File(path).setLastModifiedSync(DateTime(2031));
        }
      }

      for (final FushiDatabase side in <FushiDatabase>[localDb, hostDb]) {
        await touch(side);
        final SyncRunReport moved = await _runAudiobookFiles(orch);
        expect(moved.errors, isEmpty, reason: '${moved.errors}');
        expect(moved.audiobooksExported + moved.audiobooksImported, 0);
      }

      File(
        p.join(work.path, 'host_audio.srt'),
      ).writeAsStringSync('\nnew on host\n', mode: FileMode.append);
      final SyncRunReport after = await _runAudiobookFiles(orch);
      expect(after.errors, isEmpty, reason: '${after.errors}');
      expect(after.audiobooksImported, 1, reason: '重新记过对齐点，host 真改了就拉');
    });

    test('BUG-6374 两端 cue 编码不同时不互传全书毫秒，对齐之后再同步', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory root = Directory(p.join(work.path, 'pos_root'))
        ..createSync();
      await _seedLocalAudiobook(
        localDb,
        work,
        bookKey: 'HostAudioBook',
        root: root,
        tracks: const <String>['a.mp3', 'b.mp3'],
      );
      await rewriteCues(localDb, 'old', fileEndsMs: <int>[10000, 10000]);
      await rewriteCues(hostDb, 'new', fileEndsMs: <int>[14000, 10000]);
      // 本机听到第 2 个文件的第 1 秒；host 按自己的 cue 读同一个数会落在第 1 个文件里。
      await AudiobookStateStore(
        localDb,
      ).recordLocalPosition('HostAudioBook', 11000);
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_pos'))..createSync(),
        syncAudioBookFiles: true,
      );
      Future<int> hostPositionAfterSweep() async {
        final SyncRunReport report = SyncRunReport();
        await orch.runKinds(report, const <SyncKindId>{
          SyncKindId.audiobookProgress,
        });
        expect(report.errors, isEmpty, reason: '${report.errors}');
        return (await AudiobookStateStore(
          hostDb,
        ).position('HostAudioBook')).positionMs;
      }

      expect(await hostPositionAfterSweep(), 0, reason: '编码不同：这一轮不交换');
      await rewriteCues(hostDb, 'old', fileEndsMs: <int>[10000, 10000]);
      expect(await hostPositionAfterSweep(), 11000, reason: '对齐之后照常同步');
    });

    test('BUG-6374 正在播的书：host 改了也这一轮不拉，停了之后下一轮再拉', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await _insertLocalEpub(localDb, work, 'HostAudioBook');
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final _FakePlayback playback = _FakePlayback();
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_playing'))..createSync(),
        syncAudioBookFiles: true,
        audiobookPlayback: playback,
      );
      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.audiobooksImported, 1, reason: '${first.errors}');

      File(
        p.join(work.path, 'host_audio.srt'),
      ).writeAsStringSync('\nnew on host\n', mode: FileMode.append);
      playback.playing.add('HostAudioBook');

      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(second.audiobooksImported, 0, reason: '正在播：这一轮不覆盖它的文件');

      playback.playing.clear();
      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.errors, isEmpty, reason: '${third.errors}');
      expect(third.audiobooksImported, 1, reason: '不在播了：照常拉');
    });

    test('BUG-6374 对端正在播的书：推送被对端拒收，它那份原样、不报错；停了之后下一轮再推', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await _insertLocalEpub(localDb, work, 'HostAudioBook');
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_host_playing'))..createSync(),
        syncAudioBookFiles: true,
        audiobookPlayback: _FakePlayback(),
      );
      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.audiobooksImported, 1, reason: '${first.errors}');
      final AudiobookRow local = (await localDb.getAudiobookByBookKey(
        'HostAudioBook',
      ))!;
      File(
        rootRegistry.localPathOrEmpty(local.alignmentPath),
      ).writeAsStringSync('\nlocal edit\n', mode: FileMode.append);

      // host 端的播放器：进程级注册点（host 的安装点问的就是它）。
      final _FakePlayback hostPlayer = _FakePlayback()
        ..playing.add('HostAudioBook');
      syncAudiobookPlayback = hostPlayer;
      addTearDown(() => syncAudiobookPlayback = null);
      final File hostSrt = File(p.join(work.path, 'host_audio.srt'));
      final AudiobookRow hostBefore = (await hostDb.getAudiobookByBookKey(
        'HostAudioBook',
      ))!;
      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '推迟不是失败: ${second.errors}');
      expect(second.audiobooksExported, 0);
      // 不看清单里的「正在播」、直接上传的客户端：host 自己拒收。
      final File pkg = File(p.join(work.path, 'while_playing.fushiaudio'));
      await SyncAssetPackageService(db: localDb).exportAudioDatabasePackage(
        bookKey: 'HostAudioBook',
        srtBookUid: 'srtbook_epub_HostAudioBook',
        outputFile: pkg,
      );
      expect(
        await backend.putRemoteAudiobook('HostAudioBook', pkg),
        isA<AudiobookPushDeferred>(),
      );
      expect(hostPlayer.released, isEmpty);
      final AudiobookRow hostAfter = (await hostDb.getAudiobookByBookKey(
        'HostAudioBook',
      ))!;
      expect(hostAfter.alignmentPath, hostBefore.alignmentPath);
      expect(hostSrt.readAsStringSync(), isNot(contains('local edit')));

      hostPlayer.playing.clear();
      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.errors, isEmpty, reason: '${third.errors}');
      expect(third.audiobooksExported, 1);
      expect(
        File(
          rootRegistry.localPathOrEmpty(
            (await hostDb.getAudiobookByBookKey(
              'HostAudioBook',
            ))!.alignmentPath,
          ),
        ).readAsStringSync(),
        contains('local edit'),
      );
    });

    test('BUG-6374 判定之后 host 又被别的设备改过：推送被拒，不盖掉那次改动', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory root = Directory(p.join(work.path, 'stale_root'))
        ..createSync(recursive: true);
      await _seedLocalAudiobook(
        localDb,
        work,
        bookKey: 'HostAudioBook',
        root: root,
        tracks: const <String>['mine01.mp3'],
      );
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final String seen = (await _hostRevision(backend, 'HostAudioBook'))!;
      final File hostSrt = File(p.join(work.path, 'host_audio.srt'))
        ..writeAsStringSync('\nother device\n', mode: FileMode.append);
      final File pkg = File(p.join(work.path, 'stale.fushiaudio'));
      await SyncAssetPackageService(db: localDb).exportAudioDatabasePackage(
        bookKey: 'HostAudioBook',
        srtBookUid: 'srtbook_epub_HostAudioBook',
        outputFile: pkg,
      );
      expect(
        await backend.putRemoteAudiobook(
          'HostAudioBook',
          pkg,
          expected: AudiobookExpectedContent(seen),
        ),
        isA<AudiobookPushDeferred>(),
      );
      expect(
        rootRegistry.localPathOrEmpty(
          (await hostDb.getAudiobookByBookKey('HostAudioBook'))!.alignmentPath,
        ),
        hostSrt.path,
      );
      expect(hostSrt.readAsStringSync(), contains('other device'));
    });

    test('BUG-6374 轮流连两台 host：各记各的对齐点，跟甲同步不丢跟乙的', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await _insertLocalEpub(localDb, work, 'HostAudioBook');

      // 第二台 host：空库。
      final FushiDatabase otherDb = _memDb();
      addTearDown(otherDb.close);
      final FushiSyncServer other = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data_other'),
        port: 0,
        token: 'other-token',
        allowLan: false,
        libraryService: partialLibraryHost(
          database: () => otherDb,
          dictionaryResourceRoot: Directory(work.path),
          refreshDictionaryCache: () async {},
          runExclusive: (Future<void> Function() body) => body(),
          audioDatabaseRoot: Directory(p.join(work.path, 'other_audio')),
          onLocalAudioImported: (LocalAudioPackageContents c) async {},
        ),
      );
      await other.start();
      addTearDown(other.stop);
      final String otherBase = 'http://127.0.0.1:${other.port}';

      final Directory tmp = Directory(p.join(work.path, 'tmp_two_hosts'))
        ..createSync();
      // 两台都配对着，每次只启用一台（用户轮流连）。
      Future<(SyncRunReport, InterconnectSyncBackend)> syncWith(
        String base,
      ) async {
        final SyncRepository repo = SyncRepository(localDb);
        await repo.setFushiClientUrls(<FushiClientUrl>[
          FushiClientUrl(
            url: serverBase,
            token: token,
            enabled: base == serverBase,
          ),
          FushiClientUrl(
            url: otherBase,
            token: 'other-token',
            enabled: base == otherBase,
          ),
        ]);
        final InterconnectSyncBackend backend =
            InterconnectSyncBackend.withProbe(
              (String u, String t) async => true,
            );
        await backend.restoreAuth(repo);
        await backend.authenticate(repo: repo);
        final SyncRunReport report = await _runAudiobookFiles(
          _audioOrchestrator(
            db: localDb,
            backend: backend,
            tmp: tmp,
            syncAudioBookFiles: true,
          ),
        );
        return (report, backend);
      }

      final (SyncRunReport a1, InterconnectSyncBackend backendA) =
          await syncWith(serverBase);
      expect(a1.audiobooksImported, 1, reason: '${a1.errors}');
      final (SyncRunReport b1, InterconnectSyncBackend backendB) =
          await syncWith(otherBase);
      expect(b1.audiobooksExported, 1, reason: '${b1.errors}');
      final String key = remoteAudiobookRevisionKeyForBook('HostAudioBook');
      expect((await _records(localDb, backendA))[key]?.revision, isNotNull);
      expect((await _records(localDb, backendB))[key]?.revision, isNotNull);

      // 只有甲改过：跟甲那条对齐点还在，才认得出是「只有一边改过」。
      File(
        p.join(work.path, 'host_audio.srt'),
      ).writeAsStringSync('\nnew on A\n', mode: FileMode.append);
      final (SyncRunReport a2, _) = await syncWith(serverBase);
      expect(a2.errors, isEmpty, reason: '${a2.errors}');
      expect(a2.audiobooksImported, 1, reason: '只有甲改过 → 自动跟随，不报冲突');

      // 对乙来说是本机改过：推给乙。
      final (SyncRunReport b2, _) = await syncWith(otherBase);
      expect(b2.errors, isEmpty, reason: '${b2.errors}');
      expect(b2.audiobooksExported, 1);
      expect(
        File(
          rootRegistry.localPathOrEmpty(
            (await otherDb.getAudiobookByBookKey(
              'HostAudioBook',
            ))!.alignmentPath,
          ),
        ).readAsStringSync(),
        contains('new on A'),
      );
    });

    test('BUG-6374 推到这本书 URL 上的却是另一本字幕书：host 拒收（400），自己那份不动', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final File srt = File(p.join(work.path, 'solo.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nsolo\n');
      await localDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'solo-uid',
          title: 'Solo',
          srtPath: rootRegistry.toStored(srt.path),
          importedAt: 1,
        ),
      );
      final File package = await SyncAssetPackageService(db: localDb)
          .exportAudioDatabasePackage(
            bookKey: '',
            srtBookUid: 'solo-uid',
            outputFile: File(p.join(work.path, 'solo.fushiaudio')),
          );
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
      );
      final String? before = await _hostRevision(backend, 'HostAudioBook');
      await expectLater(
        backend.putRemoteAudiobook('HostAudioBook', package),
        throwsA(predicate((Object? e) => '$e'.contains('400'))),
      );
      expect(await _hostRevision(backend, 'HostAudioBook'), before);
      expect(await hostDb.getSrtBookByUid('solo-uid'), isNull);
    });

    test('BUG-6374 推送应答带 host 导入后的内容版本，与清单同值', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory root = Directory(p.join(work.path, 'reply_root'))
        ..createSync(recursive: true);
      await _seedLocalAudiobook(
        localDb,
        work,
        bookKey: 'ReplyBook',
        root: root,
        tracks: const <String>['r01.mp3'],
      );
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final File pkg = File(p.join(work.path, 'reply_book.fushiaudio'));
      await SyncAssetPackageService(db: localDb).exportAudioDatabasePackage(
        bookKey: 'ReplyBook',
        srtBookUid: 'srtbook_epub_ReplyBook',
        outputFile: pkg,
      );
      final AudiobookPushResult pushed = await backend.putRemoteAudiobook(
        'ReplyBook',
        pkg,
      );
      final String? replied = (pushed as AudiobookPushed).hostRevision;
      expect(replied, isNotNull);
      expect(replied, await _hostRevision(backend, 'ReplyBook'));
    });

    test('旧 host 不回版本、推完读清单又失败：记错误，推过的算数，其余书照推，旧对齐记录作废', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      for (final String key in <String>['OldHostA', 'OldHostB']) {
        await _seedLocalAudiobook(
          localDb,
          work,
          bookKey: key,
          root: Directory(p.join(work.path, 'root_$key'))
            ..createSync(recursive: true),
          tracks: <String>['$key.mp3'],
        );
      }
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
        db: localDb,
        create: _OldHostListFailsAfterPush.new,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: Directory(p.join(work.path, 'tmp_old_host'))..createSync(),
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = await _runAudiobookFiles(orch);
      expect(report.audiobooksExported, 2);
      expect(report.errors, hasLength(2), reason: '${report.errors}');
      expect(report.errors, everyElement(contains('list failed')));
      expect(await hostDb.getAudiobookByBookKey('OldHostA'), isNotNull);
      expect(await hostDb.getAudiobookByBookKey('OldHostB'), isNotNull);
      expect(await _records(localDb, backend), isEmpty);
    });

    // ── 增量包：补一章只传那一章 ─────────────────────────────────────────────

    const int chapterBytes = 200 * 1024;

    /// 一章的音频：大到一眼看得出有没有被重传。
    void writeChapter(Directory root, String name) => File(
      p.join(root.path, name),
    ).writeAsBytesSync(List<int>.filled(chapterBytes, name.hashCode & 0xff));

    Future<(FushiDatabase, _MeteredBackend, SyncOrchestrator)> client(
      String name,
    ) async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final _MeteredBackend backend =
          await _buildClientBackend(
                base: serverBase,
                token: token,
                db: localDb,
                create: _MeteredBackend.new,
              )
              as _MeteredBackend;
      return (
        localDb,
        backend,
        _audioOrchestrator(
          db: localDb,
          backend: backend,
          tmp: Directory(p.join(work.path, 'tmp_$name'))..createSync(),
          syncAudioBookFiles: true,
        ),
      );
    }

    Future<List<List<int>>> audioBytes(FushiDatabase db, String key) async =>
        <List<int>>[
          for (final String path in rootRegistry.localPathsOrEmpty(
            (await db.getAudiobookByBookKey(key))!.audioPathsJson!,
          ))
            File(path).readAsBytesSync(),
        ];

    /// 本机一本两章的书，已推给 host；然后补了第 3 章，还没推。
    Future<(FushiDatabase, _MeteredBackend, SyncOrchestrator)>
    grownAfterFirstPush(String name) async {
      final (FushiDatabase db, _MeteredBackend backend, SyncOrchestrator orch) =
          await client(name);
      final Directory root = Directory(p.join(work.path, 'root_$name'))
        ..createSync();
      for (final String ch in <String>['c1.mp3', 'c2.mp3', 'c3.mp3']) {
        writeChapter(root, ch);
      }
      await _seedLocalAudiobook(
        db,
        work,
        bookKey: 'PartBook',
        root: root,
        tracks: const <String>['c1.mp3', 'c2.mp3'],
      );
      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.audiobooksExported, 1, reason: '${first.errors}');
      expect(backend.transfers.single.$2, greaterThan(2 * chapterBytes));
      backend.transfers.clear();
      backend.results.clear();
      await _setLocalAudiobookTracks(
        db,
        bookKey: 'PartBook',
        root: root,
        tracks: const <String>['c1.mp3', 'c2.mp3', 'c3.mp3'],
      );
      return (db, backend, orch);
    }

    test('推：补了一章只传那一章，host 得到完整的一本，再下一轮不动', () async {
      final (FushiDatabase db, _MeteredBackend backend, SyncOrchestrator orch) =
          await grownAfterFirstPush('part_push');
      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(second.audiobooksExported, 1);
      expect(backend.transfers, hasLength(1));
      expect(backend.transfers.single.$2, lessThan(2 * chapterBytes));
      expect(
        await audioBytes(hostDb, 'PartBook'),
        await audioBytes(db, 'PartBook'),
      );
      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.audiobooksExported + third.audiobooksImported, 0);
    });

    test('推：旧 host 不认增量包 → 照旧整包', () async {
      final (FushiDatabase db, _MeteredBackend backend, SyncOrchestrator orch) =
          await grownAfterFirstPush('part_old_host');
      backend.oldHost = true;
      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.audiobooksExported, 1, reason: '${second.errors}');
      expect(backend.transfers.single.$2, greaterThan(3 * chapterBytes));
      expect(
        await audioBytes(hostDb, 'PartBook'),
        await audioBytes(db, 'PartBook'),
      );
    });

    test('推：问完之后 host 丢了一个文件 → 增量包被拒（424），改推整包，不报错', () async {
      final (FushiDatabase db, _MeteredBackend backend, SyncOrchestrator orch) =
          await grownAfterFirstPush('part_push_missing');
      backend.beforePush = () async {
        backend.beforePush = null;
        File(
          rootRegistry
              .localPathsOrEmpty(
                (await hostDb.getAudiobookByBookKey(
                  'PartBook',
                ))!.audioPathsJson!,
              )
              .first,
        ).deleteSync();
      };
      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(backend.results.first, isA<AudiobookPushReuseMissing>());
      expect(backend.transfers, hasLength(2));
      expect(backend.transfers.last.$2, greaterThan(3 * chapterBytes));
      // host 丢文件也算「判定之后又变了」：整包这一轮可能被推迟，下一轮照样补齐。
      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.errors, isEmpty, reason: '${third.errors}');
      expect(
        await audioBytes(hostDb, 'PartBook'),
        await audioBytes(db, 'PartBook'),
      );
    });

    /// host 上一本两章的书，本机已拉下来；然后 host 补了第 3 章。
    Future<(FushiDatabase, _MeteredBackend, SyncOrchestrator)>
    hostGrownAfterFirstPull(String name) async {
      final Directory root = Directory(p.join(work.path, 'host_$name'))
        ..createSync();
      for (final String ch in <String>['c1.mp3', 'c2.mp3', 'c3.mp3']) {
        writeChapter(root, ch);
      }
      await _setLocalAudiobookTracks(
        hostDb,
        bookKey: 'HostAudioBook',
        root: root,
        tracks: const <String>['c1.mp3', 'c2.mp3'],
      );
      final (FushiDatabase db, _MeteredBackend backend, SyncOrchestrator orch) =
          await client(name);
      await _insertLocalEpub(db, work, 'HostAudioBook');
      final SyncRunReport first = await _runAudiobookFiles(orch);
      expect(first.audiobooksImported, 1, reason: '${first.errors}');
      expect(backend.transfers.single.$1, 'whole');
      backend.transfers.clear();
      await _setLocalAudiobookTracks(
        hostDb,
        bookKey: 'HostAudioBook',
        root: root,
        tracks: const <String>['c1.mp3', 'c2.mp3', 'c3.mp3'],
      );
      return (db, backend, orch);
    }

    test('拉：host 补了一章只下那一章，本机得到完整的一本，再下一轮不动', () async {
      final (FushiDatabase db, _MeteredBackend backend, SyncOrchestrator orch) =
          await hostGrownAfterFirstPull('part_pull');
      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(second.audiobooksImported, 1);
      expect(backend.transfers, hasLength(1));
      expect(backend.transfers.single.$1, 'partial');
      expect(backend.transfers.single.$2, lessThan(2 * chapterBytes));
      expect(
        await audioBytes(db, 'HostAudioBook'),
        await audioBytes(hostDb, 'HostAudioBook'),
      );
      final SyncRunReport third = await _runAudiobookFiles(orch);
      expect(third.audiobooksExported + third.audiobooksImported, 0);
    });

    test('取：下载期间本机丢了要沿用的文件 → 当场改下整包，照样装好', () async {
      final (FushiDatabase db, _MeteredBackend backend, _) =
          await hostGrownAfterFirstPull('part_pull_missing');
      backend.afterPartial = () async => File(
        rootRegistry
            .localPathsOrEmpty(
              (await db.getAudiobookByBookKey(
                'HostAudioBook',
              ))!.audioPathsJson!,
            )
            .first,
      ).deleteSync();
      final File dest = File(p.join(work.path, 'pull.fushiaudio'));
      final SyncAssetPackageService packages = SyncAssetPackageService(db: db);
      Future<void> fetch({bool reuseLocal = true}) => fetchRemoteAudiobook(
        client: backend,
        packages: packages,
        remoteIdentity: 'HostAudioBook',
        localIdentity: 'HostAudioBook',
        dest: dest,
        reuseLocal: reuseLocal,
        install: () => packages.importAudioDatabasePackage(
          packageFile: dest,
          audioDatabaseRoot: Directory(p.join(work.path, 'tmp_pull_missing'))
            ..createSync(),
          bookKeyOverride: 'HostAudioBook',
        ),
      );
      await fetch();
      expect(
        <String>[for (final (String, int) t in backend.transfers) t.$1],
        <String>['partial', 'whole'],
      );
      expect(
        await audioBytes(db, 'HostAudioBook'),
        await audioBytes(hostDb, 'HostAudioBook'),
      );

      // 「重新下载」：本机文件齐全也整本重取。
      backend
        ..afterPartial = null
        ..transfers.clear();
      await fetch(reuseLocal: false);
      expect(backend.transfers.single.$1, 'whole');
    });

    test('拉：旧 host 不认增量包 → 照旧整包，照样装好', () async {
      final (FushiDatabase db, _MeteredBackend backend, SyncOrchestrator orch) =
          await hostGrownAfterFirstPull('part_pull_old_host');
      backend.oldHost = true;
      final SyncRunReport second = await _runAudiobookFiles(orch);
      expect(second.audiobooksImported, 1, reason: '${second.errors}');
      expect(backend.transfers.single.$1, 'whole');
      expect(
        await audioBytes(db, 'HostAudioBook'),
        await audioBytes(hostDb, 'HostAudioBook'),
      );
    });

    test('取：准备阶段（算哈希、等 host 答复）也认取消，不再接着下、也不装', () async {
      final (FushiDatabase db, _MeteredBackend backend, _) =
          await hostGrownAfterFirstPull('part_pull_cancel');
      final File dest = File(p.join(work.path, 'cancelled.fushiaudio'));
      bool installed = false;
      // 本机算哈希那一步还没完就取消。
      await expectLater(
        fetchRemoteAudiobook(
          client: backend,
          packages: SyncAssetPackageService(db: db),
          remoteIdentity: 'HostAudioBook',
          localIdentity: 'HostAudioBook',
          dest: dest,
          install: () async => installed = true,
          cancelSignal: Future<void>.value(),
        ),
        throwsA(isA<RemoteDownloadCancelled>()),
      );
      // 等 host 答复时取消。
      final Set<AudiobookPackageFile> have = await reusableAudiobookFiles(
        backend,
        SyncAssetPackageService(db: db),
        'HostAudioBook',
      );
      expect(have, isNotEmpty);
      await expectLater(
        backend.getRemoteAudiobookPartial(
          'HostAudioBook',
          dest,
          have: have,
          cancelSignal: Future<void>.value(),
        ),
        throwsA(isA<RemoteDownloadCancelled>()),
      );
      expect(installed, isFalse);
      expect(dest.existsSync(), isFalse);
      expect(backend.transfers, isEmpty);
    });

    test('增量包端点：不认识的 id、别的书、坏清单', () async {
      final (_, _MeteredBackend backend, _) = await client('part_routes');
      const AudiobookPackageFile unknown = AudiobookPackageFile(
        sha256:
            '0000000000000000000000000000000000000000000000000000000000000000',
        size: 1,
      );
      final File dest = File(p.join(work.path, 'routes.fushiaudio'));
      const List<AudiobookPackageFile> files = <AudiobookPackageFile>[unknown];
      expect(
        await backend.checkRemoteAudiobookFiles('HostAudioBook', files),
        isEmpty,
      );
      expect(
        await backend.checkRemoteAudiobookFiles('NoSuchBook', files),
        isEmpty,
      );
      expect(
        await backend.getRemoteAudiobookPartial(
          'HostAudioBook',
          dest,
          have: files,
        ),
        isFalse,
        reason: '一个都用不上 → 下整包',
      );

      final HttpClient http = HttpClient();
      addTearDown(() => http.close(force: true));
      Future<int> status(String method, String path, [String? body]) async {
        final HttpClientRequest req = await http.openUrl(
          method,
          Uri.parse('$serverBase/api/library/audiobooks/$path'),
        );
        req.headers.set(
          'Authorization',
          'Basic ${base64Encode(utf8.encode('fushi:$token'))}',
        );
        if (body != null) req.write(body);
        final HttpClientResponse res = await req.close();
        await res.drain<void>();
        return res.statusCode;
      }

      const String base = 'HostAudioBook/partial-package';
      expect(await status('GET', '$base/nope'), 404);
      expect(await status('GET', base), 405);
      expect(await status('POST', '$base/nope', '{}'), 405);
      expect(await status('POST', base, '{"files":[{"size":1}]}'), 400);
      expect(await status('POST', base, 'not json'), 400);
      expect(
        await status('POST', 'HostAudioBook/resource-check', '{"files":[]}'),
        200,
      );
      // 名字恰好与端点同名的书仍是一本书（这里 host 上没有它）。
      expect(await status('GET', 'partial-package'), 404);
    });

    // ── BUG-2551 自愈：union 的两侧都按「音频文件在不在」判，坏书不再是吸收态 ──

    test('自愈 pull：本地是一本零音频的坏有声书，host 有好的 → 拉回音频覆盖', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      await localDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'HostAudioBook',
          title: 'Host Audio Book',
          epubPath: p.join(work.path, 'local_broken_audio.epub'),
          extractDir: null,
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      // 本地这行就是坏包落地后的形状：有 Audiobooks / SrtBooks 行、有字幕，
      // `audioPathsJson` 是空数组。旧判据只看「有行」→ 这个 key 进 localKeys →
      // 永远不进 toPull，用户再点多少次「立即同步」都补不上音频。
      final File localSrt = File(p.join(work.path, 'broken_local.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\ntest\n');
      await localDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_uid-local-broken',
          title: 'Host Audio Book',
          srtPath: rootRegistry.toStored(localSrt.path),
          importedAt: DateTime.now().millisecondsSinceEpoch,
          bookKey: const Value('HostAudioBook'),
        ),
      );
      await localDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'HostAudioBook',
          audioPathsJson: const Value<List<StoredPath>?>(<StoredPath>[]),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(localSrt.path),
        ),
      );

      final Directory tmp = Directory(p.join(work.path, 'tmp_ab_heal_pull'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(report.errors, isEmpty, reason: '自愈 pull 无错误: ${report.errors}');
      expect(
        report.audiobooksImported,
        1,
        reason: '本端有行但没音频 = 本端缺 → 必须能从 host 拉回',
      );
      final AudiobookRow? healed = await localDb.getAudiobookByBookKey(
        'HostAudioBook',
      );
      expect(
        await audiobookAudioIsIntact(
          audioPathsJson: healed!.audioPathsJson,
          audioRoot: rootRegistry.resolveNullable(healed.audioRoot),
        ),
        isTrue,
        reason: '拉回后这本书应该真的能播',
      );
    });

    test('自愈 push：host 那本是零音频的坏书 → 本端好书仍被重推上去', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      // host 上植入一本与本端同 bookKey、但零音频的坏书（用户手机上的现状）。
      final File hostBrokenSrt = File(p.join(work.path, 'host_broken.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\ntest\n');
      await hostDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'HealPushBook',
          title: 'Heal Push Book',
          epubPath: p.join(work.path, 'host_heal.epub'),
          extractDir: null,
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await hostDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_uid-host-broken',
          title: 'Heal Push Book',
          srtPath: rootRegistry.toStored(hostBrokenSrt.path),
          importedAt: DateTime.now().millisecondsSinceEpoch,
          bookKey: const Value('HealPushBook'),
        ),
      );
      await hostDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'HealPushBook',
          audioPathsJson: const Value<List<StoredPath>?>(<StoredPath>[]),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(hostBrokenSrt.path),
        ),
      );

      // 本端是好的：音频真在磁盘上。
      final Directory localRoot = Directory(
        p.join(work.path, 'heal_push_local_root'),
      )..createSync(recursive: true);
      final File localTrack = File(p.join(localRoot.path, 'heal_track.mp3'))
        ..writeAsStringSync('heal audio bytes');
      final File localSrt = File(p.join(work.path, 'heal_local.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\ntest\n');
      await localDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'HealPushBook',
          title: 'Heal Push Book',
          epubPath: p.join(work.path, 'local_heal.epub'),
          extractDir: null,
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await localDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_uid-local-heal',
          title: 'Heal Push Book',
          srtPath: rootRegistry.toStored(localSrt.path),
          importedAt: DateTime.now().millisecondsSinceEpoch,
          bookKey: const Value('HealPushBook'),
          audioRoot: Value(rootRegistry.toStored(localRoot.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[localTrack.path]),
          ),
        ),
      );
      await localDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'HealPushBook',
          audioRoot: Value(rootRegistry.toStored(localRoot.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[localTrack.path]),
          ),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(localSrt.path),
        ),
      );

      final Directory tmp = Directory(p.join(work.path, 'tmp_ab_heal_push'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(report.errors, isEmpty, reason: '自愈 push 无错误: ${report.errors}');
      expect(
        report.audiobooksExported,
        1,
        reason: 'host 清单里那本 hasAudio=false → 不算「远端有」，本端好书必须重推',
      );
      final AudiobookRow? onHost = await hostDb.getAudiobookByBookKey(
        'HealPushBook',
      );
      expect(
        await audiobookAudioIsIntact(
          audioPathsJson: onHost!.audioPathsJson,
          audioRoot: rootRegistry.resolveNullable(onHost.audioRoot),
        ),
        isTrue,
        reason: 'host 上那本坏书应被一本能播的书覆盖',
      );
    });
  });

  // ── 用例 B2：互联 live + 远端-only 带有声书**不再**自动灌 EPUB+音频（TODO-1291 决策 A）─

  group('用例B2: 远端-only 带有声书 → 不自动下载/灌书架，等手动下载（TODO-1291）', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late String serverBase;
    const String token = 'orch-live-remote-only-token';

    // host 端书名/bookKey：纯 ASCII，sanitizeTtuFilename 不变形，
    // client 导入后 localBookKey 与 host audiobook bookKey 一致（徽章配对硬保证）。
    const String remoteOnlyTitle = 'Remote Only Audio Book';
    const String remoteOnlyKey = 'Remote Only Audio Book';
    // host 上一本纯文本远端书（无有声书）——回归边界用，不应被自动灌。
    const String textOnlyTitle = 'Remote Text Only Book';
    const String textOnlyKey = 'Remote Text Only Book';

    setUp(() async {
      hostDb = _memDb();

      final Directory hostAudioRoot = Directory(
        p.join(work.path, 'host_b2_audio_root'),
      )..createSync(recursive: true);

      // ① 带有声书的远端-only 书：有内容 EPUB + Audiobook/SrtBook 行。
      await _seedHostBookWithContent(
        db: hostDb,
        title: remoteOnlyTitle,
        bookKey: remoteOnlyKey,
        extractDir: p.join(work.path, 'host_b2_extract'),
      );
      final File hostSrt = File(p.join(work.path, 'host_b2.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\ntest\n');
      await hostDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_uid-b2-srt-1',
          title: remoteOnlyTitle,
          srtPath: rootRegistry.toStored(hostSrt.path),
          importedAt: DateTime.now().millisecondsSinceEpoch,
          bookKey: const Value(remoteOnlyKey),
          audioRoot: Value(rootRegistry.toStored(hostAudioRoot.path)),
        ),
      );
      await hostDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: remoteOnlyKey,
          audioRoot: Value(rootRegistry.toStored(hostAudioRoot.path)),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(hostSrt.path),
        ),
      );

      // ② 纯文本远端-only 书：有内容 EPUB，但无 Audiobook → 不进 listRemoteAudiobooks。
      await _seedHostBookWithContent(
        db: hostDb,
        title: textOnlyTitle,
        bookKey: textOnlyKey,
        extractDir: p.join(work.path, 'host_b2_text_extract'),
      );

      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory(work.path),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        audioDatabaseRoot: hostAudioRoot,
        onLocalAudioImported: (LocalAudioPackageContents c) async {},
      );

      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data_b2'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: libSvc,
      );
      await server.start();
      serverBase = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async => server.stop());

    test('TODO-1291 解耦：远端-only 带有声书的书 → sweep 后本地**不**新增 '
        'EpubBooks/Audiobooks 行（不自动灌书架，等手动下载）', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      // 前置：本地完全没有这本书。
      expect(await localDb.getAllEpubBooks(), isEmpty);

      final Directory tmp = Directory(p.join(work.path, 'tmp_b2_full'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(
        report.errors,
        isEmpty,
        reason: 'remote-only 解耦 sweep 无错误: ${report.errors}',
      );
      // 决策 A：开启「同步有声书文件」不再把远端独有书自动拉进书架。
      expect(
        report.booksImported,
        0,
        reason: '远端-only 书绝不应在自动同步里被灌入书架（TODO-1291 决策 A）',
      );
      expect(report.audiobooksImported, 0, reason: '本地没有这本书时不应自动拉其音频（等手动下载）');

      final List<EpubBookRow> localBooks = await localDb.getAllEpubBooks();
      expect(localBooks, isEmpty, reason: '本地书架不应新增远端-only 书');
      expect(
        localBooks.map((EpubBookRow b) => b.title),
        isNot(contains(remoteOnlyTitle)),
        reason: '远端-only 带有声书的书不应落本地书架',
      );

      final List<AudiobookRow> localAudiobooks = await localDb
          .getAllAudiobooks();
      expect(localAudiobooks, isEmpty, reason: '不灌书架 → 不应出现任何 Audiobooks 行');
      expect(
        await localDb.getAudiobookByBookKey(remoteOnlyKey),
        isNull,
        reason: '远端-only 书的音频不应被自动导入',
      );
    });

    test('回归：远端-only 纯文本书（无有声书）→ sweep 后本地仍无此书（守边界）', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);

      final Directory tmp = Directory(p.join(work.path, 'tmp_b2_text'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );

      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(report.errors, isEmpty, reason: '无错误: ${report.errors}');
      // TODO-1291 决策 A：带有声书的远端-only 书也不再自动灌，纯文本书更不该进本地。
      expect(report.booksImported, 0, reason: '任何远端-only 书都不应被自动灌（TODO-1291）');
      final List<EpubBookRow> localBooks = await localDb.getAllEpubBooks();
      expect(
        localBooks.map((EpubBookRow b) => b.title),
        isNot(contains(textOnlyTitle)),
        reason: '纯文本远端书（不在 listRemoteAudiobooks）不应被自动灌',
      );
    });
  });

  // ── 用例 C：互联 + 开关关 ────────────────────────────────────────────────

  group('用例C: 互联 + run() 从不传本地音频（syncAudioBookFiles=false）', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late String serverBase;
    const String token = 'orch-live-audio-off-token';

    setUp(() async {
      hostDb = _memDb();
      // host 无需真实数据，只要 server 能响应
      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory(work.path),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        onLocalAudioImported: (LocalAudioPackageContents c) async {
          fail('onLocalAudioImported 不应在开关关时被调用');
        },
      );
      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data_c'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: libSvc,
      );
      await server.start();
      serverBase = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async => server.stop());

    // 本地音频源数据库已从 run() 里整段拿掉：它没有开关，只有设置页的显式上传 /
    // 下载动作能搬它。所以这里断言的不再是「开关关着时不传」，而是**恒不传**。
    test(
      'run() 不触发本地音频传输（localAudioImported=0, localAudioExported=0）',
      () async {
        final FushiDatabase localDb = _memDb();
        addTearDown(localDb.close);

        final Directory tmp = Directory(p.join(work.path, 'tmp_c_audio'))
          ..createSync();
        final InterconnectSyncBackend backend = await _buildClientBackend(
          base: serverBase,
          token: token,
        );

        final SyncOrchestrator orch = _audioOrchestrator(
          db: localDb,
          backend: backend,
          tmp: tmp,
          syncAudioBookFiles: false,
          onLocalAudioImported: (LocalAudioPackageContents c) async {
            fail('onLocalAudioImported 不应被 run() 调用');
          },
        );
        final SyncRunReport report = await orch.run();

        expect(report.localAudioImported, 0, reason: 'run() 不再有本地音频维度');
        expect(report.localAudioExported, 0);
        expect(
          report.audiobooksImported,
          0,
          reason: 'syncAudioBookFiles=false 不应传输有声书',
        );
        expect(report.audiobooksExported, 0);
        expect(report.errors, isEmpty, reason: '无错误: ${report.errors}');
      },
    );
  });

  // ── 用例 D：云后端走原 syncLocalAudioPackages 路径 ───────────────────────

  group('用例D: 云后端（非 FushiClient）走 __local_audio__ 暂存路径', () {
    test(
      'FakeSyncBackend + syncLocalAudioSources → 调用 ensureNamespace(__local_audio__)，不走 live 端点',
      () async {
        final FakeAssetStore store = FakeAssetStore();
        final _FakeSyncBackend backend = _FakeSyncBackend(store);
        final Directory tmp = Directory(p.join(work.path, 'tmp_d'))
          ..createSync();
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        final SyncOrchestrator orch = _audioOrchestrator(
          db: db,
          backend: backend,
          tmp: tmp,
          localAudioEntries: const <LocalAudioDbEntry>[],
          onLocalAudioImported: (LocalAudioPackageContents c) async {},
        );
        final SyncRunReport report = SyncRunReport();
        await orch.syncLocalAudioSources(
          report,
          direction: SyncAssetDirection.both,
        );

        // 云路径：ensureNamespace 被调用（__local_audio__ 命名空间）。
        expect(
          backend.ensureNamespaceCalled,
          greaterThanOrEqualTo(1),
          reason: '云后端路径应调用 ensureNamespace(__local_audio__)',
        );
        expect(report.errors, isEmpty, reason: '云后端路径运行无错误: ${report.errors}');
      },
    );

    test(
      'FakeSyncBackend + syncAudioBookFiles=true → 调用 ensureBookFolder，不走 live 端点',
      () async {
        final FakeAssetStore store = FakeAssetStore();
        final _FakeSyncBackend backend = _FakeSyncBackend(store);
        final Directory tmp = Directory(p.join(work.path, 'tmp_d2'))
          ..createSync();
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        // 无本地有声书，syncAudiobookPackages 扫 getAllEpubBooks 返空列表 → 无传输
        final SyncOrchestrator orch = _audioOrchestrator(
          db: db,
          backend: backend,
          tmp: tmp,
          syncAudioBookFiles: true,
        );
        final SyncRunReport report = await orch.run();

        // 云路径：root folder 被请求（syncAudiobookPackages 需要 root）。
        // 不走 live 端点（_FakeSyncBackend 没有 listRemoteAudiobooks，调用会抛）。
        expect(report.audiobooksImported, 0);
        expect(report.audiobooksExported, 0);
        expect(
          report.errors,
          isEmpty,
          reason: '云后端 audiobook 路径运行无错误: ${report.errors}',
        );
      },
    );
  });

  // ── 用例 E：两条 push 路径都被「配对 SrtBook 是否存在」门控（TODO-894）─────
  //
  // TODO-894 的修复点是「让 EPUB-backed 导入/迁移补出配对 srt_books 行」，使整本
  // 能上传。本组用同一份本地数据（EpubBook + Audiobook）在「有配对 SrtBook」与
  // 「无配对 SrtBook」两态下，分别验证 **两条 push 消费路径**：
  //   ① live push：_syncAudiobooksLive (sync_orchestrator.dart:1024)
  //   ② 文件夹式全量 push：syncAudiobookPackages (:1270, hasLocal = ab!=null && srt!=null)
  // 有配对 → 导出计数 +1（整本上传）；无配对 → skip（守住正确的防御契约）。

  group('用例E: 两条 push 路径都受配对 SrtBook 门控（TODO-894）', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late String serverBase;
    const String token = 'orch-todo894-token';

    setUp(() async {
      hostDb = _memDb();
      final Directory hostAudioRoot = Directory(
        p.join(work.path, 'host_e_audio_root'),
      )..createSync(recursive: true);
      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory(work.path),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        audioDatabaseRoot: hostAudioRoot,
        onLocalAudioImported: (LocalAudioPackageContents c) async {},
      );
      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data_e'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: libSvc,
      );
      await server.start();
      serverBase = 'http://127.0.0.1:${server.port}';
    });
    tearDown(() async => server.stop());

    /// Seeds an EPUB-backed audiobook (EpubBook + Audiobook) on [db]. When
    /// [withSrtBook] is true also writes the paired srt_books row (the TODO-894
    /// fix). Returns the bookKey.
    Future<String> seedLocalAudiobook(
      FushiDatabase db, {
      required bool withSrtBook,
    }) async {
      const String bookKey = 'Todo894Book';
      final File srt = File(p.join(work.path, '$bookKey.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\ntest\n');
      // BUG-2551：本组验的是「配对 SrtBook 门控」，音频本身必须是好的——否则新的
      // 「音频真在磁盘上」判据会先一步把这本书判成本端缺音频，门控根本测不到。
      final File track = File(p.join(work.path, '${bookKey}_track01.mp3'))
        ..writeAsStringSync('todo894 audio bytes');
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: 'Todo894 Book',
          epubPath: p.join(work.path, '$bookKey.epub'),
          extractDir: null,
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: bookKey,
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[track.path]),
          ),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(srt.path),
        ),
      );
      if (withSrtBook) {
        // 等价于导入路径补写的配对行（稳定派生 uid）。
        await db.upsertSrtBook(
          SrtBooksCompanion.insert(
            uid: 'srtbook_epub_$bookKey',
            title: 'Todo894 Book',
            srtPath: rootRegistry.toStored(srt.path),
            importedAt: DateTime.now().millisecondsSinceEpoch,
            bookKey: const Value(bookKey),
          ),
        );
      }
      return bookKey;
    }

    test('① live push：有配对 SrtBook → 整本上传（audiobooksExported=1）', () async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      await seedLocalAudiobook(localDb, withSrtBook: true);

      final Directory tmp = Directory(p.join(work.path, 'tmp_e_live_ok'))
        ..createSync();
      final InterconnectSyncBackend backend = await _buildClientBackend(
        base: serverBase,
        token: token,
      );
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: backend,
        tmp: tmp,
        syncAudioBookFiles: true,
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{
        SyncKindId.audiobookFiles,
      });

      expect(report.errors, isEmpty, reason: 'live push 无错误: ${report.errors}');
      expect(report.audiobooksExported, 1, reason: '有配对 SrtBook → 本端独有有声书应上传');
    });

    test(
      '① live push：无配对 SrtBook → skip（audiobooksExported=0，守防御分支）',
      () async {
        final FushiDatabase localDb = _memDb();
        addTearDown(localDb.close);
        await seedLocalAudiobook(localDb, withSrtBook: false);

        final Directory tmp = Directory(p.join(work.path, 'tmp_e_live_skip'))
          ..createSync();
        final InterconnectSyncBackend backend = await _buildClientBackend(
          base: serverBase,
          token: token,
        );
        final SyncOrchestrator orch = _audioOrchestrator(
          db: localDb,
          backend: backend,
          tmp: tmp,
          syncAudioBookFiles: true,
        );
        final SyncRunReport report = SyncRunReport();
        await orch.runKinds(report, const <SyncKindId>{
          SyncKindId.audiobookFiles,
        });

        expect(
          report.audiobooksExported,
          0,
          reason: '无配对 SrtBook → live push 应 skip（防御契约）',
        );
        expect(
          report.errors.any((String e) => e.contains('srtBook not found')),
          isTrue,
          reason: 'skip 必须落一条 srtBook not found 记录',
        );
      },
    );

    test(
      '② syncAudiobookPackages：有配对 SrtBook → 整本上传（audiobooksExported=1）',
      () async {
        final FakeAssetStore store = FakeAssetStore();
        final _FakeSyncBackend backend = _FakeSyncBackend(store);
        final FushiDatabase localDb = _memDb();
        addTearDown(localDb.close);
        await seedLocalAudiobook(localDb, withSrtBook: true);

        final Directory tmp = Directory(p.join(work.path, 'tmp_e_pkg_ok'))
          ..createSync();
        final SyncOrchestrator orch = _audioOrchestrator(
          db: localDb,
          backend: backend,
          tmp: tmp,
          syncAudioBookFiles: true,
        );
        final SyncRunReport report = SyncRunReport();
        await orch.syncAudiobookPackages('root', report);

        expect(
          report.errors,
          isEmpty,
          reason: 'syncAudiobookPackages 无错误: ${report.errors}',
        );
        expect(
          report.audiobooksExported,
          1,
          reason: 'hasLocal=(ab!=null && srt!=null) 成立 → 文件夹式 push 应上传',
        );
      },
    );

    test(
      '② syncAudiobookPackages：无配对 SrtBook → skip（audiobooksExported=0）',
      () async {
        final FakeAssetStore store = FakeAssetStore();
        final _FakeSyncBackend backend = _FakeSyncBackend(store);
        final FushiDatabase localDb = _memDb();
        addTearDown(localDb.close);
        await seedLocalAudiobook(localDb, withSrtBook: false);

        final Directory tmp = Directory(p.join(work.path, 'tmp_e_pkg_skip'))
          ..createSync();
        final SyncOrchestrator orch = _audioOrchestrator(
          db: localDb,
          backend: backend,
          tmp: tmp,
          syncAudioBookFiles: true,
        );
        final SyncRunReport report = SyncRunReport();
        await orch.syncAudiobookPackages('root', report);

        expect(
          report.audiobooksExported,
          0,
          reason: '无配对 SrtBook → hasLocal=false → 文件夹式 push skip（防御契约）',
        );
        expect(
          report.errors,
          isEmpty,
          reason: 'syncAudiobookPackages 的 skip 是静默不导出，不落 error',
        );
      },
    );
  });

  // ── 用例 F：拍板 pr3481 本地音频按内容身份 union ──────────────────────────
  //
  // 同步原本按 displayName union：同一份库在两端名字不同（android.db / 推荐包的
  // Japanese audio）会两边各拉一份；名字相同内容不同的另一份库则永远传不过去。

  group('用例F: 本地音频按内容身份 union（拍板 pr3481）', () {
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late String serverBase;
    late String hostLibPath;
    final List<LocalAudioPackageContents> hostImported =
        <LocalAudioPackageContents>[];
    const String token = 'orch-live-audio-identity-token';

    setUp(() async {
      hostImported.clear();
      hostDb = _memDb();
      hostLibPath = p.join(work.path, 'host_lib', 'local_audio_1.db');
      _writeAudioDb(hostLibPath, <String>['猫', '犬']);
      final LocalLibraryHostService libSvc = partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory(work.path),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        localAudioEntries: <LocalAudioDbEntry>[
          LocalAudioDbEntry(
            path: hostLibPath,
            displayName: 'Japanese audio',
            enabled: true,
          ),
        ],
        localAudioStagingDir: Directory(work.path),
        onLocalAudioImported: (LocalAudioPackageContents c) async =>
            hostImported.add(c),
      );
      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data_identity'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: libSvc,
      );
      await server.start();
      serverBase = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async {
      await server.stop();
      await hostDb.close();
    });

    Future<SyncRunReport> runLive(
      List<LocalAudioDbEntry> local,
      List<LocalAudioPackageContents> imported, {
      InterconnectSyncBackend? backend,
    }) async {
      final FushiDatabase localDb = _memDb();
      addTearDown(localDb.close);
      final Directory tmp = Directory(
        p.join(work.path, 'tmp_identity_${imported.hashCode}'),
      )..createSync(recursive: true);
      final InterconnectSyncBackend b =
          backend ?? await _buildClientBackend(base: serverBase, token: token);
      final SyncOrchestrator orch = _audioOrchestrator(
        db: localDb,
        backend: b,
        tmp: tmp,
        localAudioEntries: local,
        onLocalAudioImported: (LocalAudioPackageContents c) async =>
            imported.add(c),
      );
      final SyncRunReport report = SyncRunReport();
      await orch.runKinds(report, const <SyncKindId>{SyncKindId.localAudio});
      return report;
    }

    test('同一份库两端名字不同（android.db vs Japanese audio）→ 不互拉', () async {
      final String localPath = p.join(work.path, 'client', 'android.db');
      _writeAudioDb(localPath, <String>['犬', '猫']);
      final List<LocalAudioPackageContents> imported =
          <LocalAudioPackageContents>[];
      final SyncRunReport report = await runLive(<LocalAudioDbEntry>[
        LocalAudioDbEntry(path: localPath, displayName: 'android.db'),
      ], imported);

      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(report.localAudioImported, 0, reason: '同一份库不该再拉一份');
      expect(report.localAudioExported, 0, reason: '同一份库不该再推一份');
      expect(imported, isEmpty);
      expect(hostImported, isEmpty);
    });

    test('BUG-6481: 本端那份残缺 → 拉 host 的好库，坏的不推', () async {
      final String localPath = p.join(work.path, 'client', 'torn.db');
      _writeAudioDb(localPath, <String>['犬', '猫']);
      final String? id = computeLocalAudioContentId(localPath);
      final List<int> whole = File(localPath).readAsBytesSync();
      File(localPath).writeAsBytesSync(whole.sublist(0, whole.length ~/ 2));
      final List<LocalAudioPackageContents> imported =
          <LocalAudioPackageContents>[];
      final SyncRunReport report = await runLive(<LocalAudioDbEntry>[
        LocalAudioDbEntry(
          path: localPath,
          displayName: 'Japanese audio',
          contentId: id,
        ),
      ], imported);
      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(imported, hasLength(1));
      expect(hostImported, isEmpty);
    });

    test('BUG-6481: host 那份残缺 → 不拉坏的，把本端好库推过去', () async {
      final String localPath = p.join(work.path, 'client', 'android.db');
      _writeAudioDb(localPath, <String>['犬', '猫']);
      final List<int> whole = File(hostLibPath).readAsBytesSync();
      File(hostLibPath).writeAsBytesSync(whole.sublist(0, whole.length ~/ 2));
      final List<LocalAudioPackageContents> imported =
          <LocalAudioPackageContents>[];
      final SyncRunReport report = await runLive(<LocalAudioDbEntry>[
        LocalAudioDbEntry(path: localPath, displayName: 'Japanese audio'),
      ], imported);
      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(imported, isEmpty);
      expect(hostImported, hasLength(1));
    });

    test('名字相同、内容不同 → 两份库都传（拉按 contentId 取 host 那份）', () async {
      final String localPath = p.join(work.path, 'client', 'local_audio_9.db');
      _writeAudioDb(localPath, <String>['鳥']);
      final List<LocalAudioPackageContents> imported =
          <LocalAudioPackageContents>[];
      final SyncRunReport report = await runLive(<LocalAudioDbEntry>[
        LocalAudioDbEntry(path: localPath, displayName: 'Japanese audio'),
      ], imported);

      expect(report.errors, isEmpty, reason: '${report.errors}');
      expect(report.localAudioImported, 1);
      expect(report.localAudioExported, 1);
      expect(
        imported.single.contentId,
        computeLocalAudioContentId(hostLibPath),
        reason: '拉到的是 host 那份库',
      );
      expect(
        hostImported.single.contentId,
        computeLocalAudioContentId(localPath),
        reason: '推上去的是本端这份，manifest 带着身份',
      );
    });

    test('对端不声明内容身份能力（旧版本）→ 报告里记一条提示升级', () async {
      final String localPath = p.join(work.path, 'client', 'android.db');
      _writeAudioDb(localPath, <String>['犬', '猫']);
      final _OldPeerBackend old = _OldPeerBackend();
      final SyncRepository repo = SyncRepository(_memDb());
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: serverBase, enabled: true),
      ]);
      await repo.applyManualFushiClientToken(token);
      await old.restoreAuth(repo);
      await old.authenticate(repo: repo);

      final SyncRunReport report = await runLive(
        <LocalAudioDbEntry>[
          LocalAudioDbEntry(path: localPath, displayName: 'android.db'),
        ],
        <LocalAudioPackageContents>[],
        backend: old,
      );
      expect(
        report.errors.where((String e) => e.contains('older Fushi')),
        hasLength(1),
        reason: '${report.errors}',
      );
    });
  });

  group('用例G: 云 __local_audio__ 按身份旁注 union（拍板 pr3481）', () {
    Future<SyncRunReport> runCloud(
      FakeAssetStore store,
      List<LocalAudioDbEntry> local,
      List<LocalAudioPackageContents> imported,
    ) async {
      final _FakeSyncBackend backend = _FakeSyncBackend(store);
      final Directory tmp = Directory(
        p.join(work.path, 'tmp_cloud_${imported.hashCode}'),
      )..createSync(recursive: true);
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final SyncOrchestrator orch = _audioOrchestrator(
        db: db,
        backend: backend,
        tmp: tmp,
        localAudioEntries: local,
        onLocalAudioImported: (LocalAudioPackageContents c) async =>
            imported.add(c),
      );
      final SyncRunReport report = SyncRunReport();
      await orch.syncLocalAudioSources(
        report,
        direction: SyncAssetDirection.both,
      );
      return report;
    }

    Future<List<String>> names(FakeAssetStore store) async {
      final String ns = await store.ensureNamespace(kSyncLocalAudioNamespace);
      return <String>[
        for (final AssetEntry e in await store.listChildren(ns)) e.name,
      ]..sort();
    }

    test('推送时写身份旁注；另一台同内容不同名的设备不再拉 / 推', () async {
      final FakeAssetStore store = FakeAssetStore();
      final String a = p.join(work.path, 'dev_a', 'local_audio_1.db');
      _writeAudioDb(a, <String>['猫', '犬']);
      final SyncRunReport pushed = await runCloud(store, <LocalAudioDbEntry>[
        LocalAudioDbEntry(path: a, displayName: 'Japanese audio'),
      ], <LocalAudioPackageContents>[]);
      expect(pushed.errors, isEmpty, reason: '${pushed.errors}');
      expect(pushed.localAudioExported, 1);
      final String id = computeLocalAudioContentId(a)!;
      expect(await names(store), <String>[
        'Japanese audio.fushiaudiolib',
        localAudioIdentityMarkerName('Japanese audio', id),
      ]);

      final String b = p.join(work.path, 'dev_b', 'android.db');
      _writeAudioDb(b, <String>['犬', '猫']);
      final List<LocalAudioPackageContents> imported =
          <LocalAudioPackageContents>[];
      final SyncRunReport second = await runCloud(store, <LocalAudioDbEntry>[
        LocalAudioDbEntry(path: b, displayName: 'android.db'),
      ], imported);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      expect(second.localAudioExported, 0);
      expect(second.localAudioImported, 0);
      expect(imported, isEmpty);
    });

    test('旧版本传的库包（无旁注）拉下来后补旁注；撞名的不同库另起资产名', () async {
      final FakeAssetStore store = FakeAssetStore();
      final String legacy = p.join(work.path, 'legacy', 'nhk.db');
      _writeAudioDb(legacy, <String>['猫']);
      // 旧版本只传库包、不写旁注。
      final FushiDatabase pkgDb = _memDb();
      addTearDown(pkgDb.close);
      final File pkg = File(p.join(work.path, 'legacy.fushiaudiolib'));
      await SyncAssetPackageService(db: pkgDb).exportLocalAudioPackage(
        displayName: 'NHK',
        enabled: true,
        sources: const <LocalAudioSourcePref>[],
        dbFile: File(legacy),
        outputFile: pkg,
      );
      final String ns = await store.ensureNamespace(kSyncLocalAudioNamespace);
      await store.putAsset(ns, 'NHK.fushiaudiolib', pkg);

      // 本端有一份同名但内容不同的「NHK」：按名会被当成同一份（旧行为），这里
      // 旁注还没有，退回按名认 → 两边都不动。
      final String mine = p.join(work.path, 'mine', 'local_audio_2.db');
      _writeAudioDb(mine, <String>['犬']);
      final SyncRunReport byName = await runCloud(store, <LocalAudioDbEntry>[
        LocalAudioDbEntry(path: mine, displayName: 'NHK'),
      ], <LocalAudioPackageContents>[]);
      expect(byName.errors, isEmpty, reason: '${byName.errors}');
      expect(byName.localAudioExported + byName.localAudioImported, 0);

      // 一台没有任何库的设备拉下旧库包，顺手替它补上旁注。
      final List<LocalAudioPackageContents> imported =
          <LocalAudioPackageContents>[];
      final SyncRunReport pulled = await runCloud(
        store,
        const <LocalAudioDbEntry>[],
        imported,
      );
      expect(pulled.errors, isEmpty, reason: '${pulled.errors}');
      expect(pulled.localAudioImported, 1);
      final String legacyId = computeLocalAudioContentId(legacy)!;
      expect(
        await names(store),
        contains(localAudioIdentityMarkerName('NHK', legacyId)),
      );

      // 有了旁注，同名不同内容的「NHK」就是另一份库：推到另起的资产名，并拉回云上那份。
      final List<LocalAudioPackageContents> got = <LocalAudioPackageContents>[];
      final SyncRunReport both = await runCloud(store, <LocalAudioDbEntry>[
        LocalAudioDbEntry(path: mine, displayName: 'NHK'),
      ], got);
      expect(both.errors, isEmpty, reason: '${both.errors}');
      expect(both.localAudioExported, 1);
      expect(both.localAudioImported, 1);
      expect(await names(store), contains('NHK (2).fushiaudiolib'));
      expect(got.single.contentId, legacyId);
    });
  });
}

/// 旧版本 host：capabilities 不声明本地音频内容身份。
class _OldPeerBackend extends InterconnectSyncBackend {
  _OldPeerBackend() : super.withProbe((String u, String t) async => true);

  /// 老 host 没有 `/api/capabilities`（404 → 每一位都未声明）。
  @override
  Future<HostCapabilities> hostCapabilities() async =>
      HostCapabilities.legacyHost;
}

/// 记下每次有声书传输的字节数；可以在传输前后动手脚。
class _MeteredBackend extends InterconnectSyncBackend {
  _MeteredBackend(super.probe) : super.withProbe();

  /// `whole` / `partial` / `push` → 各次传了多少字节。
  final List<(String, int)> transfers = <(String, int)>[];
  final List<AudiobookPushResult> results = <AudiobookPushResult>[];

  /// 上传即将开始时 / 增量包刚下完时。
  Future<void> Function()? beforePush;
  Future<void> Function()? afterPartial;
  bool oldHost = false;

  @override
  Future<HostCapabilities> hostCapabilities() async =>
      oldHost ? HostCapabilities.legacyHost : await super.hostCapabilities();

  @override
  Future<AudiobookPushResult> putRemoteAudiobook(
    String bookKey,
    File file, {
    int? presentSinceAt,
    AudiobookExpectedContent? expected,
    SyncTransferProgress? onProgress,
  }) async {
    transfers.add(('push', file.lengthSync()));
    await beforePush?.call();
    final AudiobookPushResult result = await super.putRemoteAudiobook(
      bookKey,
      file,
      presentSinceAt: presentSinceAt,
      expected: expected,
      onProgress: onProgress,
    );
    results.add(result);
    return result;
  }

  @override
  Future<void> getRemoteAudiobook(
    String bookKey,
    File dest, {
    SyncTransferProgress? onProgress,
    bool fresh = false,
    Future<void>? cancelSignal,
  }) async {
    await super.getRemoteAudiobook(
      bookKey,
      dest,
      onProgress: onProgress,
      fresh: fresh,
      cancelSignal: cancelSignal,
    );
    transfers.add(('whole', dest.lengthSync()));
  }

  @override
  Future<bool> getRemoteAudiobookPartial(
    String identity,
    File dest, {
    required Iterable<AudiobookPackageFile> have,
    SyncTransferProgress? onProgress,
    Future<void>? cancelSignal,
  }) async {
    final bool got = await super.getRemoteAudiobookPartial(
      identity,
      dest,
      have: have,
      onProgress: onProgress,
      cancelSignal: cancelSignal,
    );
    if (got) {
      transfers.add(('partial', dest.lengthSync()));
      await afterPartial?.call();
    }
    return got;
  }
}

/// 写一个 Yomitan 本地音频库（entries + android），每个 [words] 一行。
void _writeAudioDb(String path, List<String> words) {
  final File f = File(path);
  if (f.existsSync()) f.deleteSync();
  f.parent.createSync(recursive: true);
  final sqlite.Database db = sqlite.sqlite3.open(path);
  try {
    db.execute(
      'CREATE TABLE entries (expression TEXT, reading TEXT, file TEXT, '
      'source TEXT)',
    );
    db.execute('CREATE TABLE android (file TEXT, source TEXT, data BLOB)');
    for (final String w in words) {
      db.execute('INSERT INTO entries VALUES (?, ?, ?, ?)', <Object?>[
        w,
        w,
        '$w.mp3',
        'nhk16',
      ]);
      db.execute('INSERT INTO android VALUES (?, ?, ?)', <Object?>[
        '$w.mp3',
        'nhk16',
        Uint8List.fromList(<int>[1, 2, 3]),
      ]);
    }
  } finally {
    db.dispose();
  }
}
