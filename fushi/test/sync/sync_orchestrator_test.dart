import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/local_audio_manager.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_progress.dart';
import 'package:fushi/src/sync/sync_remote_listing.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi_core/fushi_core.dart';

import 'fake_asset_store.dart';

FushiDatabase _memDb() => FushiDatabase.forTesting(NativeDatabase.memory());

/// 在 [dir] 写一本能装载的词典目录：装载必需的三组文件（kDictionaryRequiredFileGroups）都在，
/// 同步按文件判「本机有没有这本」，只写 index.json 会被当成文件缺失（只剩元数据）。
void _writeLoadableDictionary(String dir, {String indexJson = '{}'}) {
  Directory(dir).createSync(recursive: true);
  File('$dir/index.json').writeAsStringSync(indexJson);
  File('$dir/blobs.bin').writeAsBytesSync(<int>[1, 2, 3]);
  File('$dir/key.index').writeAsBytesSync(<int>[4, 5]);
}

/// Minimal [SyncBackend] test double: asset-store methods delegate to a shared
/// in-memory [FakeAssetStore]; book-folder/metadata methods are stubbed only as
/// far as the orchestrator's dictionary/audiobook paths need. Members the test
/// never reaches throw, so an unexpected code path fails loudly.
class FakeSyncBackend implements SyncBackend {
  FakeSyncBackend(this._store);
  final FakeAssetStore _store;

  // ── SyncAssetStore (delegated) ────────────────────────────────────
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

  // ── Book-folder ops used by syncAudiobookPackages ─────────────────
  @override
  Future<String> findOrCreateRootFolder() async => 'root';
  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) => _store.ensureFolder(rootFolderId, bookTitle);

  // ── Unreached members ─────────────────────────────────────────────
  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) async =>
      throw UnimplementedError();
  @override
  Future<bool> get isAuthenticated async => true;
  @override
  Future<String?> get currentEmail async => null;
  @override
  Future<void> authenticate({required SyncRepository repo}) async =>
      throw UnimplementedError();
  @override
  Future<void> signOut({required SyncRepository repo}) async =>
      throw UnimplementedError();
  @override
  Future<bool> restoreAuth(SyncRepository repo) async => true;
  @override
  Future<void> refreshAuth() async {}
  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async =>
      throw UnimplementedError();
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
  }) async => throw UnimplementedError();
  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async => throw UnimplementedError();
  @override
  Future<void> updateAudioBookFile({
    required String folderId,
    required String? fileId,
    required TtuAudioBook audioBook,
  }) async => throw UnimplementedError();
  @override
  Future<void> uploadContentFile({
    required String folderId,
    required String fileName,
    required File file,
    void Function(double progress)? onProgress,
  }) async => throw UnimplementedError();
  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    void Function(double progress)? onProgress,
  }) async => throw UnimplementedError();
  @override
  Future<SyncFileRef?> findContentFile(
    String folderId,
    String fileName,
  ) async => throw UnimplementedError();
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

SyncOrchestrator _orchestrator(
  FushiDatabase db,
  SyncBackend backend,
  Directory dictRoot,
  Directory audioRoot,
  Directory tmp,
) => SyncOrchestrator(
  db: db,
  backend: backend,
  dictionaryResourceRoot: dictRoot,
  audioDatabaseRoot: audioRoot,
  tempDir: tmp,
  syncStats: false,
  syncAudioBookPosition: false,
  syncContent: false,
  syncMangaContent: false,
  syncAudioBookFiles: false,
  syncDictionary: true,
);

void main() {
  late Directory work;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('orchestrator_');
  });
  tearDown(() async {
    if (work.existsSync()) await work.delete(recursive: true);
  });

  test(
    'dictionary syncs from source device to target device via backend',
    () async {
      final FakeAssetStore store = FakeAssetStore();
      final FakeSyncBackend backend = FakeSyncBackend(store);
      final Directory tmp = Directory('${work.path}/tmp')..createSync();

      // ── Source device: one dictionary + its resource files ──
      final FushiDatabase srcDb = _memDb();
      addTearDown(srcDb.close);
      await srcDb.upsertDictionaryMeta(
        DictionaryMetadataCompanion.insert(
          name: 'testdict',
          formatKey: 'yomitan',
          order: 0,
          type: const Value('term'),
          metadataJson: const Value('{}'),
          hiddenLanguagesJson: const Value('[]'),
          collapsedLanguagesJson: const Value('[]'),
        ),
      );
      final Directory srcDictRoot = Directory('${work.path}/src_dicts')
        ..createSync();
      _writeLoadableDictionary(
        '${srcDictRoot.path}/testdict',
        indexJson: '{"title":"testdict"}',
      );

      final SyncRunReport pushReport = SyncRunReport();
      await _orchestrator(
        srcDb,
        backend,
        srcDictRoot,
        tmp,
        tmp,
      ).syncDictionaries(pushReport, direction: SyncAssetDirection.both);
      expect(pushReport.dictionariesExported, 1);
      expect(pushReport.errors, isEmpty);

      // ── Target device: empty DB + empty resource root ──
      final FushiDatabase tgtDb = _memDb();
      addTearDown(tgtDb.close);
      final Directory tgtDictRoot = Directory('${work.path}/tgt_dicts')
        ..createSync();

      final SyncRunReport pullReport = SyncRunReport();
      await _orchestrator(
        tgtDb,
        backend,
        tgtDictRoot,
        tmp,
        tmp,
      ).syncDictionaries(pullReport, direction: SyncAssetDirection.both);

      expect(pullReport.dictionariesImported, 1);
      expect(pullReport.errors, isEmpty);

      final List<DictionaryMetaRow> imported = await tgtDb
          .getAllDictionaryMetadata();
      expect(
        imported.map((DictionaryMetaRow d) => d.name),
        contains('testdict'),
      );
      expect(
        File('${tgtDictRoot.path}/testdict/index.json').existsSync(),
        isTrue,
      );
    },
  );

  test('syncDictionaries emits per-item progress with file fraction', () async {
    final FakeAssetStore store = FakeAssetStore();
    final FakeSyncBackend backend = FakeSyncBackend(store);
    final Directory tmp = Directory('${work.path}/tmp')..createSync();

    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    await db.upsertDictionaryMeta(
      DictionaryMetadataCompanion.insert(
        name: 'progdict',
        formatKey: 'yomitan',
        order: 0,
        type: const Value('term'),
        metadataJson: const Value('{}'),
        hiddenLanguagesJson: const Value('[]'),
        collapsedLanguagesJson: const Value('[]'),
      ),
    );
    final Directory dictRoot = Directory('${work.path}/dicts')..createSync();
    _writeLoadableDictionary('${dictRoot.path}/progdict');

    final List<SyncProgress> events = <SyncProgress>[];
    final orchestrator = SyncOrchestrator(
      db: db,
      backend: backend,
      dictionaryResourceRoot: dictRoot,
      audioDatabaseRoot: tmp,
      tempDir: tmp,
      syncStats: false,
      syncAudioBookPosition: false,
      syncContent: false,
      syncMangaContent: false,
      syncAudioBookFiles: false,
      syncDictionary: true,
      onProgress: events.add,
    );
    await orchestrator.syncDictionaries(
      SyncRunReport(),
      direction: SyncAssetDirection.both,
    );

    // One push: a start tick (no fraction) then the putAsset fraction tick.
    final dictEvents = events
        .where((e) => e.phase == SyncPhase.dictionaries)
        .toList();
    expect(dictEvents, isNotEmpty);
    expect(dictEvents.every((e) => e.itemTotal == 1), isTrue);
    expect(dictEvents.first.title, 'progdict');
    expect(
      dictEvents.any((e) => e.fileFraction == 1.0),
      isTrue,
      reason: 'putAsset onProgress(1.0) must blend into the bar',
    );
    // Fraction at the file tick = (0 + 1) / 1 = 1.0.
    expect(dictEvents.last.fraction, 1.0);
  });

  test('dictionary already present on both sides is not re-imported', () async {
    final FakeAssetStore store = FakeAssetStore();
    final FakeSyncBackend backend = FakeSyncBackend(store);
    final Directory tmp = Directory('${work.path}/tmp')..createSync();

    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    await db.upsertDictionaryMeta(
      DictionaryMetadataCompanion.insert(
        name: 'shared',
        formatKey: 'yomitan',
        order: 0,
        type: const Value('term'),
        metadataJson: const Value('{}'),
        hiddenLanguagesJson: const Value('[]'),
        collapsedLanguagesJson: const Value('[]'),
      ),
    );
    final Directory dictRoot = Directory('${work.path}/dicts')..createSync();
    _writeLoadableDictionary('${dictRoot.path}/shared');

    // First run pushes; second run on the same DB must be a no-op (present
    // on both sides → neither exported again nor imported).
    final SyncRunReport first = SyncRunReport();
    await _orchestrator(
      db,
      backend,
      dictRoot,
      tmp,
      tmp,
    ).syncDictionaries(first, direction: SyncAssetDirection.both);
    expect(first.dictionariesExported, 1);

    final SyncRunReport second = SyncRunReport();
    await _orchestrator(
      db,
      backend,
      dictRoot,
      tmp,
      tmp,
    ).syncDictionaries(second, direction: SyncAssetDirection.both);
    expect(second.dictionariesExported, 0);
    expect(second.dictionariesImported, 0);
    expect(second.errors, isEmpty);
  });

  test(
    'audiobook package uploads without pulling remote-only package',
    () async {
      final FakeAssetStore store = FakeAssetStore();
      final FakeSyncBackend backend = FakeSyncBackend(store);
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final Directory srcAudioRoot = Directory('${work.path}/src_audio')
        ..createSync();
      final Directory tgtAudioRoot = Directory('${work.path}/tgt_audio')
        ..createSync();

      SyncOrchestrator orch(FushiDatabase db, Directory audioRoot) =>
          SyncOrchestrator(
            db: db,
            backend: backend,
            dictionaryResourceRoot: tmp,
            audioDatabaseRoot: audioRoot,
            tempDir: tmp,
            syncStats: false,
            syncAudioBookPosition: false,
            syncContent: false,
            syncMangaContent: false,
            syncAudioBookFiles: true,
            syncDictionary: false,
          );

      // ── Source device: book keyed by title + its audiobook/srt/cues/files ──
      final FushiDatabase srcDb = _memDb();
      addTearDown(srcDb.close);
      final String srcKey = await srcDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'MyBook',
          title: 'MyBook',
          epubPath: '/fake/mybook.epub',
          extractDir: rootRegistry.toStored('/fake/extract'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
      final File track = File('${srcAudioRoot.path}/track.mp3')
        ..writeAsStringSync('audio');
      final File align = File('${srcAudioRoot.path}/align.srt')
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhi\n');
      await srcDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: srcKey,
          audioRoot: Value(rootRegistry.toStored(srcAudioRoot.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[track.path]),
          ),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(align.path),
        ),
      );
      await srcDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_$srcKey',
          title: 'MyBook',
          audioRoot: Value(rootRegistry.toStored(srcAudioRoot.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[track.path]),
          ),
          srtPath: rootRegistry.toStored(align.path),
          importedAt: 1,
          bookKey: Value(srcKey),
        ),
      );
      await srcDb.replaceCuesForBook(srcKey, <AudioCuesCompanion>[
        AudioCuesCompanion.insert(
          bookKey: srcKey,
          chapterHref: 'c.xhtml',
          sentenceIndex: 0,
          textFragmentId: 'f0',
          cueText: 'hi',
          startMs: 0,
          endMs: 1000,
          audioFileIndex: 0,
        ),
      ]);

      final SyncRunReport push = SyncRunReport();
      await orch(srcDb, srcAudioRoot).syncAudiobookPackages('root', push);
      expect(push.errors, isEmpty, reason: push.errors.join(' | '));
      expect(push.audiobooksExported, 1);

      // ── Target device: SAME title → SAME bookKey (stable identity across
      // devices), NO audiobook yet ──
      final FushiDatabase tgtDb = _memDb();
      addTearDown(tgtDb.close);
      final String tgtKey = await tgtDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'MyBook',
          title: 'MyBook',
          epubPath: '/fake/mybook.epub',
          extractDir: rootRegistry.toStored('/fake/extract2'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 2,
        ),
      );
      expect(tgtKey, srcKey); // bookKey is stable across devices

      final SyncRunReport second = SyncRunReport();
      await orch(tgtDb, tgtAudioRoot).syncAudiobookPackages('root', second);
      expect(second.errors, isEmpty, reason: second.errors.join(' | '));
      expect(
        second.audiobooksImported,
        0,
        reason: 'Upload audiobook files 不能自动拉取远端独有有声书包',
      );

      // The remote-only package stays remote; explicit manual download is a
      // separate flow.
      expect(tgtKey, srcKey); // bookKey is stable across devices
      expect(await tgtDb.getAudiobookByBookKey(tgtKey), isNull);
      expect(await tgtDb.getSrtBookByBookKey(tgtKey), isNull);
      expect(await tgtDb.getCuesForBook(tgtKey), isEmpty);

      final SyncRunReport targetUpload = SyncRunReport();
      await orch(
        srcDb,
        srcAudioRoot,
      ).syncAudiobookPackages('root', targetUpload);
      expect(
        targetUpload.errors,
        isEmpty,
        reason: targetUpload.errors.join(' | '),
      );
      expect(targetUpload.audiobooksExported, 0, reason: '远端已有包时不重复上传');
    },
  );

  // ── 方向裁剪 ─────────────────────────────────────────────────────────────
  //
  // 开关时代这两半是绑死的：要么双向 union，要么完全不动，用户没法表达「现在只把
  // 本机词典推上去」。方向变成调用点携带的数据之后，这里钉住两件事：选中的那一半
  // 真的做了，**没选中的那一半一件都没做** —— 后者才是回归高发处，因为「在循环里
  // 加个 if」既容易漏裁一边，也容易把进度分母算错。
  group('dictionary transfer direction', () {
    /// 造出「远端只有 remoteonly、本机只有 localonly」的局面，返回本机的 orchestrator。
    Future<SyncOrchestrator> seedBothSides(
      FakeSyncBackend backend,
      Directory tmp,
      FushiDatabase localDb,
      Directory localDictRoot,
      String tag,
    ) async {
      final FushiDatabase srcDb = _memDb();
      addTearDown(srcDb.close);
      await srcDb.upsertDictionaryMeta(
        DictionaryMetadataCompanion.insert(
          name: 'remoteonly',
          formatKey: 'yomitan',
          order: 0,
          type: const Value('term'),
          metadataJson: const Value('{}'),
          hiddenLanguagesJson: const Value('[]'),
          collapsedLanguagesJson: const Value('[]'),
        ),
      );
      final Directory srcRoot = Directory('${work.path}/src_$tag')
        ..createSync();
      _writeLoadableDictionary(
        '${srcRoot.path}/remoteonly',
        indexJson: '{"title":"remoteonly"}',
      );
      await _orchestrator(
        srcDb,
        backend,
        srcRoot,
        tmp,
        tmp,
      ).syncDictionaries(SyncRunReport(), direction: SyncAssetDirection.upload);

      await localDb.upsertDictionaryMeta(
        DictionaryMetadataCompanion.insert(
          name: 'localonly',
          formatKey: 'yomitan',
          order: 0,
          type: const Value('term'),
          metadataJson: const Value('{}'),
          hiddenLanguagesJson: const Value('[]'),
          collapsedLanguagesJson: const Value('[]'),
        ),
      );
      _writeLoadableDictionary(
        '${localDictRoot.path}/localonly',
        indexJson: '{"title":"localonly"}',
      );
      return _orchestrator(localDb, backend, localDictRoot, tmp, tmp);
    }

    test('upload 只推本端独有，一份远端独有的都不拉', () async {
      final FakeSyncBackend backend = FakeSyncBackend(FakeAssetStore());
      final Directory tmp = Directory('${work.path}/tmp_up')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Directory dictRoot = Directory('${work.path}/dir_up')..createSync();

      final SyncOrchestrator orch = await seedBothSides(
        backend,
        tmp,
        db,
        dictRoot,
        'up',
      );
      final SyncRunReport report = SyncRunReport();
      await orch.syncDictionaries(report, direction: SyncAssetDirection.upload);

      expect(report.dictionariesExported, 1, reason: 'localonly 应被推上去');
      expect(
        report.dictionariesImported,
        0,
        reason: 'upload 绝不能顺手把 remoteonly 拉下来',
      );
      expect(report.errors, isEmpty);
      final List<DictionaryMetaRow> local = await db.getAllDictionaryMetadata();
      expect(local.map((DictionaryMetaRow d) => d.name).toList(), <String>[
        'localonly',
      ], reason: '本地词典表不该多出 remoteonly');
    });

    test('download 只拉远端独有，一份本端独有的都不推', () async {
      final FakeSyncBackend backend = FakeSyncBackend(FakeAssetStore());
      final Directory tmp = Directory('${work.path}/tmp_down')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Directory dictRoot = Directory('${work.path}/dir_down')
        ..createSync();

      final SyncOrchestrator orch = await seedBothSides(
        backend,
        tmp,
        db,
        dictRoot,
        'down',
      );
      final SyncRunReport report = SyncRunReport();
      await orch.syncDictionaries(
        report,
        direction: SyncAssetDirection.download,
      );

      expect(report.dictionariesImported, 1, reason: 'remoteonly 应被拉下来');
      expect(
        report.dictionariesExported,
        0,
        reason: 'download 绝不能顺手把 localonly 推上去',
      );
      expect(report.errors, isEmpty);
      final List<AssetEntry> remote = await backend.listChildren(
        kSyncDictionaryNamespace,
      );
      final Iterable<String> names = remote
          .where((AssetEntry e) => !e.isFolder)
          .map((AssetEntry e) => e.name);
      expect(
        names.any((String n) => n.startsWith('localonly')),
        isFalse,
        reason: '远端不该多出 localonly',
      );
    });

    test('进度分母只算被选中的那一半', () async {
      final FakeSyncBackend backend = FakeSyncBackend(FakeAssetStore());
      final Directory tmp = Directory('${work.path}/tmp_prog')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Directory dictRoot = Directory('${work.path}/dir_prog')
        ..createSync();
      await seedBothSides(backend, tmp, db, dictRoot, 'prog');

      // 两侧各一份 → union 是 2；upload 只做 1 件，分母必须是 1。分母撒谎的进度条
      // 比没有进度条更糟：它会停在 50% 然后消失。
      final List<SyncProgress> events = <SyncProgress>[];
      await SyncOrchestrator(
        db: db,
        backend: backend,
        dictionaryResourceRoot: dictRoot,
        audioDatabaseRoot: tmp,
        tempDir: tmp,
        syncStats: false,
        syncAudioBookPosition: false,
        syncContent: false,
        syncMangaContent: false,
        syncAudioBookFiles: false,
        syncDictionary: true,
        onProgress: events.add,
      ).syncDictionaries(SyncRunReport(), direction: SyncAssetDirection.upload);

      final List<SyncProgress> dictEvents = events
          .where((SyncProgress e) => e.phase == SyncPhase.dictionaries)
          .toList();
      expect(dictEvents, isNotEmpty);
      expect(
        dictEvents.every((SyncProgress e) => e.itemTotal == 1),
        isTrue,
        reason: 'upload 的分母是本端独有的数量，不是 union 的大小',
      );
    });

    test('runAssetTransferOnly 按 kind 分派到对应维度，不碰另一类', () async {
      final FakeSyncBackend backend = FakeSyncBackend(FakeAssetStore());
      final Directory tmp = Directory('${work.path}/tmp_kind')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Directory dictRoot = Directory('${work.path}/dir_kind')
        ..createSync();

      final SyncOrchestrator orch = await seedBothSides(
        backend,
        tmp,
        db,
        dictRoot,
        'kind',
      );
      // 选 localAudio：词典两侧都有独有项，但这一轮一件都不该动。
      final SyncRunReport report = await orch.runAssetTransferOnly(
        kind: SyncAssetKind.localAudio,
        direction: SyncAssetDirection.both,
      );

      expect(report.dictionariesExported, 0);
      expect(report.dictionariesImported, 0);
      expect(report.errors, isEmpty);
    });
  });

  group('local audio phase', () {
    SyncOrchestrator orch(
      FushiDatabase db,
      SyncBackend backend,
      Directory tmp, {
      List<LocalAudioDbEntry> entries = const <LocalAudioDbEntry>[],
      Future<void> Function(LocalAudioPackageContents)? onImported,
    }) => SyncOrchestrator(
      db: db,
      backend: backend,
      dictionaryResourceRoot: tmp,
      audioDatabaseRoot: tmp,
      tempDir: tmp,
      syncStats: false,
      syncAudioBookPosition: false,
      syncContent: false,
      syncMangaContent: false,
      syncAudioBookFiles: false,
      syncDictionary: false,
      localAudioEntries: entries,
      onLocalAudioImported: onImported,
    );

    LocalAudioDbEntry seedDb(Directory dir, String name) {
      final File db = File('${dir.path}/local_audio_${name.hashCode}.db')
        ..createSync(recursive: true)
        ..writeAsStringSync('sqlite-bytes-$name');
      return LocalAudioDbEntry(
        path: db.path,
        displayName: name,
        enabled: true,
        sources: const <LocalAudioSourcePref>[
          LocalAudioSourcePref(name: 'nhk16', enabled: true),
        ],
      );
    }

    test('local-only entry is pushed to the backend', () async {
      final FakeAssetStore store = FakeAssetStore();
      final FakeSyncBackend backend = FakeSyncBackend(store);
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      final LocalAudioDbEntry entry = seedDb(tmp, 'NHK Audio');
      final SyncRunReport report = SyncRunReport();
      await orch(
        db,
        backend,
        tmp,
        entries: <LocalAudioDbEntry>[entry],
      ).syncLocalAudioPackages(report, direction: SyncAssetDirection.both);

      expect(report.localAudioExported, 1);
      expect(report.localAudioImported, 0);
      expect(report.errors, isEmpty, reason: report.errors.join(' | '));
      final String ns = await backend.ensureNamespace(kSyncLocalAudioNamespace);
      final List<AssetEntry> children = await backend.listChildren(ns);
      expect(children.where((AssetEntry e) => !e.isFolder).length, 1);
      expect(children.first.name, 'NHK Audio.fushiaudiolib');
    });

    test('remote-only package is pulled and registered via callback', () async {
      final FakeAssetStore store = FakeAssetStore();
      final FakeSyncBackend backend = FakeSyncBackend(store);
      final Directory tmp = Directory('${work.path}/tmp')..createSync();

      // Source pushes one entry into the shared backend.
      final FushiDatabase srcDb = _memDb();
      addTearDown(srcDb.close);
      final LocalAudioDbEntry srcEntry = seedDb(tmp, 'Forvo');
      final SyncRunReport push = SyncRunReport();
      await orch(
        srcDb,
        backend,
        tmp,
        entries: <LocalAudioDbEntry>[srcEntry],
      ).syncLocalAudioPackages(push, direction: SyncAssetDirection.both);
      expect(push.localAudioExported, 1);

      // Target has no local entries → pulls + invokes the import callback.
      final FushiDatabase tgtDb = _memDb();
      addTearDown(tgtDb.close);
      final List<LocalAudioPackageContents> imported =
          <LocalAudioPackageContents>[];
      // Capture the staging .db path + its existence *inside* the callback:
      // AppModel.importSyncedLocalAudioDb copies the staged .db while the
      // callback runs (so it must still exist here), and the orchestrator
      // deletes it afterwards (I-1).
      bool dbFileExistedDuringImport = false;
      String? stagingDbPath;
      final SyncRunReport pull = SyncRunReport();
      await orch(
        tgtDb,
        backend,
        tmp,
        onImported: (LocalAudioPackageContents c) async {
          imported.add(c);
          stagingDbPath = c.dbFile.path;
          dbFileExistedDuringImport = c.dbFile.existsSync();
        },
      ).syncLocalAudioPackages(pull, direction: SyncAssetDirection.both);

      expect(pull.localAudioImported, 1);
      expect(pull.errors, isEmpty, reason: pull.errors.join(' | '));
      expect(imported.length, 1);
      expect(imported.single.displayName, 'Forvo');
      expect(imported.single.enabled, isTrue);
      expect(imported.single.sources.single.name, 'nhk16');
      // Staged .db is available while the import callback runs…
      expect(dbFileExistedDuringImport, isTrue);
      // …and is cleaned up afterwards — no staging .db leak (I-1).
      expect(
        File(stagingDbPath!).existsSync(),
        isFalse,
        reason: 'staging .db must be deleted after import (I-1)',
      );
    });

    test('entry present on both sides (same displayName) is skipped', () async {
      final FakeAssetStore store = FakeAssetStore();
      final FakeSyncBackend backend = FakeSyncBackend(store);
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      final LocalAudioDbEntry entry = seedDb(tmp, 'Shared');
      // First run pushes.
      final SyncRunReport first = SyncRunReport();
      await orch(
        db,
        backend,
        tmp,
        entries: <LocalAudioDbEntry>[entry],
      ).syncLocalAudioPackages(first, direction: SyncAssetDirection.both);
      expect(first.localAudioExported, 1);

      // Second run with the SAME displayName present on both sides: no push,
      // no pull (callback never even needed).
      final SyncRunReport second = SyncRunReport();
      await orch(
        db,
        backend,
        tmp,
        entries: <LocalAudioDbEntry>[entry],
        onImported: (LocalAudioPackageContents c) async =>
            fail('must not import a same-named entry'),
      ).syncLocalAudioPackages(second, direction: SyncAssetDirection.both);
      expect(second.localAudioExported, 0);
      expect(second.localAudioImported, 0);
      expect(second.errors, isEmpty);
    });

    // 本地音频源数据库已从 run() 里整段拿掉（它没有开关，只由设置页的显式上传 /
    // 下载动作驱动），所以这条断言从「开关关着时不跑」变成「run() 恒不跑」。
    test('run() never touches the local-audio namespace', () async {
      final FakeAssetStore store = FakeAssetStore();
      final FakeSyncBackend backend = FakeSyncBackend(store);
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      final LocalAudioDbEntry entry = seedDb(tmp, 'Disabled');
      final SyncRunReport report = await orch(
        db,
        backend,
        tmp,
        entries: <LocalAudioDbEntry>[entry],
      ).run();

      expect(report.localAudioExported, 0);
      expect(report.localAudioImported, 0);
      // The phase never ran → the local-audio namespace holds no packages even
      // though a local entry existed that would otherwise have been pushed.
      final List<AssetEntry> children = await backend.listChildren(
        kSyncLocalAudioNamespace,
      );
      expect(children.where((AssetEntry e) => !e.isFolder), isEmpty);
    });
  });

  // DRXb43v3fA / y3tzvcnrPU：云通道有声书阶段曾遍历 getAllEpubBooks() 全表（漫画
  // 也在表里），每本都发「有声书 (k/全部书数)」并各走 ensureBookFolder + findAsset
  // 的网络往返；之后的收尾阶段又不发 tick，进度行停在最后一本书上像卡死。
  group('audiobook phase work set (DRXb43v3fA / y3tzvcnrPU)', () {
    SyncOrchestrator orch(
      FushiDatabase db,
      SyncBackend backend,
      Directory tmp,
      Directory audioRoot,
      List<SyncProgress> events,
    ) => SyncOrchestrator(
      db: db,
      backend: backend,
      dictionaryResourceRoot: tmp,
      audioDatabaseRoot: audioRoot,
      tempDir: tmp,
      syncStats: false,
      syncAudioBookPosition: false,
      syncContent: false,
      syncMangaContent: false,
      syncAudioBookFiles: true,
      syncDictionary: false,
      onProgress: events.add,
    );

    Future<void> insertBook(FushiDatabase db, String title) async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: title,
          title: title,
          epubPath: '/fake/$title.epub',
          extractDir: rootRegistry.toStored('/fake/$title'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
    }

    Future<void> insertAudiobook(
      FushiDatabase db,
      Directory audioRoot,
      String key, {
      required bool audioIntact,
    }) async {
      final File track = File('${audioRoot.path}/$key.mp3');
      if (audioIntact) track.writeAsStringSync('audio');
      final File align = File('${audioRoot.path}/$key.srt')
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhi\n');
      await db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: key,
          audioRoot: Value(rootRegistry.toStored(audioRoot.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[track.path]),
          ),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(align.path),
        ),
      );
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_$key',
          title: key,
          audioRoot: Value(rootRegistry.toStored(audioRoot.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[track.path]),
          ),
          srtPath: rootRegistry.toStored(align.path),
          importedAt: 1,
          bookKey: Value(key),
        ),
      );
      await db.replaceCuesForBook(key, <AudioCuesCompanion>[
        AudioCuesCompanion.insert(
          bookKey: key,
          chapterHref: 'c.xhtml',
          sentenceIndex: 0,
          textFragmentId: 'f0',
          cueText: 'hi',
          startMs: 0,
          endMs: 1000,
          audioFileIndex: 0,
        ),
      ]);
    }

    List<SyncProgress> countedAudiobookTicks(List<SyncProgress> events) =>
        events
            .where(
              (SyncProgress e) =>
                  e.phase == SyncPhase.audiobooks && e.itemTotal > 0,
            )
            .toList();

    test('只遍历本端确有完整有声书的书：分母 = 工作集，漫画零网络往返', () async {
      final _CountingSyncBackend backend = _CountingSyncBackend(
        FakeAssetStore(),
      );
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final Directory audioRoot = Directory('${work.path}/audio')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // 反馈原样：3 本漫画 + 1 本有声书，外加一本音频已断链的有声书行。
      await insertBook(db, 'Manga A');
      await insertBook(db, 'AudioBook');
      await insertBook(db, 'Manga B');
      await insertBook(db, 'Broken');
      await insertBook(db, 'Manga C');
      await insertAudiobook(db, audioRoot, 'AudioBook', audioIntact: true);
      await insertAudiobook(db, audioRoot, 'Broken', audioIntact: false);

      final List<SyncProgress> events = <SyncProgress>[];
      final SyncRunReport report = SyncRunReport();
      await orch(
        db,
        backend,
        tmp,
        audioRoot,
        events,
      ).syncAudiobookPackages('root', report);

      expect(report.errors, isEmpty, reason: report.errors.join(' | '));
      expect(report.audiobooksExported, 1);
      expect(backend.ensuredBookFolders, <String>[
        'AudioBook',
      ], reason: '只有工作集里的书才该碰远端书文件夹');
      expect(backend.findAssetCalls, 2, reason: '新名 + 旧名各问一次，仅这一本');
      expect(backend.putAssetCalls, 1);

      final List<SyncProgress> ticks = countedAudiobookTicks(events);
      expect(ticks, isNotEmpty);
      expect(ticks.map((SyncProgress e) => e.itemTotal).toSet(), <int>{
        1,
      }, reason: '进度分母必须是真实工作集（1 本），不是全部书数');
      expect(ticks.map((SyncProgress e) => e.title).toSet(), <String>{
        'AudioBook',
      });

      // 第二轮：远端已有包 → 只问一次 find，不再上传。
      final _CountingSyncBackend again = _CountingSyncBackend(backend.store);
      final SyncRunReport second = SyncRunReport();
      await orch(
        db,
        again,
        tmp,
        audioRoot,
        <SyncProgress>[],
      ).syncAudiobookPackages('root', second);
      expect(second.audiobooksExported, 0);
      expect(again.ensuredBookFolders, <String>['AudioBook']);
      expect(again.findAssetCalls, 1);
      expect(again.putAssetCalls, 0);
    });

    test('本端没有任何有声书：零网络往返，只发不计数的阶段 tick', () async {
      final _CountingSyncBackend backend = _CountingSyncBackend(
        FakeAssetStore(),
      );
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      for (final String t in <String>['Manga A', 'Manga B', 'Novel']) {
        await insertBook(db, t);
      }

      final List<SyncProgress> events = <SyncProgress>[];
      final SyncRunReport report = SyncRunReport();
      await orch(
        db,
        backend,
        tmp,
        tmp,
        events,
      ).syncAudiobookPackages('root', report);

      expect(backend.ensuredBookFolders, isEmpty);
      expect(backend.findAssetCalls, 0);
      expect(countedAudiobookTicks(events), isEmpty);
      expect(
        events.where((SyncProgress e) => e.phase == SyncPhase.audiobooks),
        isNotEmpty,
        reason: '阶段开工 tick 要换掉上一阶段最后一本书的进度行',
      );
    });

    test('有声书之后的收尾阶段各自发 tick，进度行不停在最后一本书上', () async {
      final _CountingSyncBackend backend = _CountingSyncBackend(
        FakeAssetStore(),
      );
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      final List<SyncProgress> events = <SyncProgress>[];
      await orch(db, backend, tmp, tmp, events).run();

      final List<SyncPhase> phases = events
          .map((SyncProgress e) => e.phase)
          .toList();
      final int audiobooksAt = phases.lastIndexOf(SyncPhase.audiobooks);
      expect(audiobooksAt, isNonNegative);
      final List<SyncPhase> tail = phases.sublist(audiobooksAt + 1);
      expect(
        tail,
        containsAllInOrder(<SyncPhase>[
          SyncPhase.collections,
          SyncPhase.deletions,
        ]),
      );
      expect(phases.last, isNot(SyncPhase.audiobooks));
      for (final SyncPhase p in tail) {
        expect(syncPhaseLabel(p), isNotEmpty);
      }
    });

    test('第一个 tick 就是远端清单阶段：列举期间不再停在「正在准备同步」', () async {
      final _CountingSyncBackend backend = _CountingSyncBackend(
        FakeAssetStore(),
      );
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      final List<SyncProgress> events = <SyncProgress>[];
      await orch(db, backend, tmp, tmp, events).run();

      expect(events, isNotEmpty);
      expect(events.first.phase, SyncPhase.remoteListing);
      expect(events.first.itemTotal, 0);
      expect(syncPhaseLabel(SyncPhase.remoteListing), isNotEmpty);
    });
  });

  for (final bool useSnapshot in <bool>[false, true]) {
    test('cloud book recovery restores only a missing, unambiguous local book '
        '(snapshot: $useSnapshot)', () async {
      final FakeAssetStore store = FakeAssetStore();
      final _CloudRecoveryBackend backend = _CloudRecoveryBackend(
        store,
        useSnapshot: useSnapshot,
      );
      final Directory temp = Directory('${work.path}/tmp')..createSync();
      EpubStorage.debugBaseDirectoryOverride = work.path;
      addTearDown(() => EpubStorage.debugBaseDirectoryOverride = null);
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      const List<int> page = <int>[0xFF, 0xD8, 0xFF, 0x01];
      final List<int> manifest = utf8.encode(
        '{"pages":[{"url":"pages/1.jpg","width":800,"height":1200,'
        '"blocks":[]}]}',
      );
      final Archive archive = Archive()
        ..addFile(ArchiveFile('manga.json', manifest.length, manifest))
        ..addFile(ArchiveFile('pages/1.jpg', page.length, page));
      final File package = File('${work.path}/book.zip')
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);

      const String missingTitle = 'Missing book';
      const String ambiguousTitle = 'Ambiguous book';
      const String remoteOnlyTitle = 'Remote-only book';
      for (final String title in <String>[missingTitle, ambiguousTitle]) {
        await db.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: title,
            title: title,
            epubPath: 'manga.json',
            extractDir: rootRegistry.toStored(
              '${work.path}/fushi_books/$title',
            ),
            chapterCount: 1,
            chaptersJson: '[]',
            importedAt: 1,
            format: Value(BookFormat.manga.dbValue),
          ),
        );
      }
      for (final String title in <String>[
        missingTitle,
        ambiguousTitle,
        remoteOnlyTitle,
      ]) {
        final String folder = await store.ensureFolder('root', title);
        await store.putAsset(folder, '$title.manga.zip', package);
        if (title == ambiguousTitle) {
          await store.putAsset(folder, '$title.epub', package);
        }
      }

      final EpubBookRow before = (await db.getEpubBook(missingTitle))!;
      // 漫画卷的进度在本地卷那一章的状态上（设计 §3.9）。
      await db.saveMangaChapterState(
        bookUid: before.uid,
        chapterKey: kLocalVolumeChapterKey,
        lastPage: 9,
      );

      final SyncRunReport report = await _orchestrator(
        db,
        backend,
        temp,
        temp,
        temp,
      ).run();

      expect(report.booksRecovered, 1, reason: '${report.errors}');
      expect(report.booksImported, 0);
      expect(backend.downloadedAssets, <String>[
        'root/$missingTitle/$missingTitle.manga.zip',
      ]);
      expect(
        await File(
          '${rootRegistry.resolve(before.extractDir!)}/pages/1.jpg',
        ).readAsBytes(),
        page,
      );
      final EpubBookRow after = (await db.getEpubBook(missingTitle))!;
      expect(after.uid, before.uid);
      expect(after.extractDir, before.extractDir);
      expect((await db.getBookPosition(before.uid))?.sectionIndex, 9);
      expect(await db.getEpubBook(remoteOnlyTitle), isNull);
      final EpubBookRow ambiguous = (await db.getEpubBook(ambiguousTitle))!;
      expect(
        await Directory(
          rootRegistry.localPathOrEmpty(ambiguous.extractDir),
        ).exists(),
        isFalse,
      );
    });
  }

  group('sync cooldown timestamp lifecycle (TODO-1332)', () {
    test(
      'run() records the cooldown timestamp only after a full sweep completes',
      () async {
        final FakeAssetStore store = FakeAssetStore();
        final FakeSyncBackend backend = FakeSyncBackend(store);
        final Directory tmp = Directory('${work.path}/tmp')..createSync();
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        // 整轮 sweep 前：从未同步过 -> 无冷却时间戳。
        expect(
          await SyncRepository(db).getLastSyncMs(SyncChannelScope.unscoped),
          isNull,
        );

        await _orchestrator(db, backend, tmp, tmp, tmp).run();

        // 整轮完成 -> 记录冷却时间戳（下次 app-open 在冷却窗内不再重复整轮 sweep）。
        expect(
          await SyncRepository(db).getLastSyncMs(SyncChannelScope.unscoped),
          isNotNull,
          reason: '完整完成的 sweep 必须记录冷却时间戳',
        );
      },
    );

    test('an interrupted sweep leaves the cooldown timestamp unset so the next '
        'app-open retries (discard incomplete, resync next startup)', () async {
      final FakeAssetStore store = FakeAssetStore();
      // 书阶段（无书）之后、词典阶段 ensureNamespace 抛出 -> 模拟整轮 sweep 被中断。
      final _InterruptDuringDictBackend backend = _InterruptDuringDictBackend(
        store,
      );
      final Directory tmp = Directory('${work.path}/tmp')..createSync();
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      await expectLater(
        _orchestrator(db, backend, tmp, tmp, tmp).run(),
        throwsA(isA<StateError>()),
      );

      // 中断态被丢弃：lastSyncMs 未写 -> 下次 app-open 自动同步重新整轮重试。
      expect(
        await SyncRepository(db).getLastSyncMs(SyncChannelScope.unscoped),
        isNull,
        reason: '被中断的残缺 sweep 不得记录冷却时间戳，否则会压制下次重试',
      );
    });
  });
}

class _CloudRecoveryBackend extends FakeSyncBackend
    implements RemoteListingCapable {
  _CloudRecoveryBackend(super.store, {required this.useSnapshot});
  final bool useSnapshot;
  final List<String> downloadedAssets = <String>[];

  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) async =>
      <SyncFileRef>[
        for (final AssetEntry entry in await listChildren(rootFolderId))
          if (entry.isFolder) SyncFileRef(id: entry.id, name: entry.name),
      ];

  @override
  Future<RemoteListingSnapshot?> snapshotListing(String rootFolderId) async {
    if (!useSnapshot) return null;
    return RemoteListingSnapshot(<String, List<AssetEntry>>{
      for (final SyncFileRef folder in await listBooks(rootFolderId))
        folder.name: await listChildren(folder.id),
    });
  }

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async =>
      const SyncFileTrio();

  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) async {}

  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    void Function(double progress)? onProgress,
  }) {
    downloadedAssets.add(assetId);
    return super.getAsset(assetId, destination, onProgress: onProgress);
  }
}

/// [FakeSyncBackend] 变体（TODO-1332 测试）：在词典阶段 [ensureNamespace] 抛出，
/// 模拟整轮 sweep 在书阶段之后被中断（异常 / app 退出 / 进程被杀）。用于验证
/// 被中断的 sweep 绝不记录同步冷却时间戳，故下次 app-open 会重新整轮重试。
class _InterruptDuringDictBackend extends FakeSyncBackend {
  _InterruptDuringDictBackend(super.store);

  @override
  Future<String> ensureNamespace(String name) async => throw StateError(
    'sweep interrupted during dictionary phase (TODO-1332 test)',
  );
}

/// [FakeSyncBackend] 变体（DRXb43v3fA / y3tzvcnrPU）：记下有声书阶段碰远端的次数。
/// 真实后端（Drive）上这几个调用各是一次网络往返，所以次数就是延迟。
class _CountingSyncBackend extends FakeSyncBackend {
  _CountingSyncBackend(this.store) : super(store);

  final FakeAssetStore store;
  final List<String> ensuredBookFolders = <String>[];
  int findAssetCalls = 0;
  int putAssetCalls = 0;

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) {
    ensuredBookFolders.add(bookTitle);
    return super.ensureBookFolder(
      bookTitle: bookTitle,
      rootFolderId: rootFolderId,
    );
  }

  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) {
    findAssetCalls++;
    return super.findAsset(namespaceId, name);
  }

  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    void Function(double progress)? onProgress,
  }) {
    putAssetCalls++;
    return super.putAsset(namespaceId, name, file, onProgress: onProgress);
  }
}
