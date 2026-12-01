import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/sync/sync_progress_resolver.dart';
import 'package:fushi_engine/sync/register/register_stamp.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart'
    show RegisterSyncAction;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi_core/fushi_core.dart';

FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

/// Minimal in-memory backend driving the three-way decision in SyncManager.
///
/// The only state that matters for these tests is the remote progress file
/// (its name encodes the remote timestamp + fraction) and the in-memory
/// `TtuProgress` payload that an import reads / an export writes. Everything
/// else is a no-op stub so the manager can run the real direction logic.
class _FakeSyncBackend implements SyncBackend {
  _FakeSyncBackend({
    this.remoteProgressFile,
    this.remoteProgress,
    this.crashOnStatsUpload = false,
  });

  /// Remote progress file metadata (name → timestamp/fraction). Null = absent.
  SyncFileRef? remoteProgressFile;

  /// Remote progress payload returned by `getProgressFile` (import source).
  TtuProgress? remoteProgress;

  /// Captured export write so a test can assert what was pushed.
  TtuProgress? exportedProgress;

  /// BUG-201: when true, [updateStatsFile] throws — simulating the process
  /// dying (or any failure) in a TRAILING remote transfer that runs AFTER the
  /// authoritative progress upload inside `_handleExport`. The progress baseline
  /// must already be persisted by then, so the simulated crash must not leave a
  /// stale common ancestor that a later sweep reads as a false conflict.
  bool crashOnStatsUpload;

  @override
  Future<String> findOrCreateRootFolder() async => 'root';

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) async => 'folder';

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async =>
      SyncFileTrio(progress: remoteProgressFile);

  @override
  Future<TtuProgress> getProgressFile(String fileId) async {
    final TtuProgress? progress = remoteProgress;
    if (progress == null) {
      throw StateError('no remote progress payload seeded');
    }
    return progress;
  }

  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) async {
    exportedProgress = progress;
  }

  // ── Cache (real persistence path runs harmlessly) ───────────────────
  String? _cachedRoot;
  final Map<String, String> _cachedFolders = <String, String>{};
  @override
  void clearCache() {
    _cachedRoot = null;
    _cachedFolders.clear();
  }

  @override
  void restoreCache({
    String? rootFolderId,
    Map<String, String>? titleToFolderId,
  }) {
    _cachedRoot = rootFolderId;
    if (titleToFolderId != null) _cachedFolders.addAll(titleToFolderId);
  }

  @override
  String? get cachedRootFolderId => _cachedRoot;
  @override
  Map<String, String> get cachedFolderIds => _cachedFolders;
  @override
  void cacheBookFolderIds(List<SyncFileRef> folders) {}

  // ── Unreached stub members ──────────────────────────────────────────
  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) async {}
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
  void evictFolderId(String folderId) {}
  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) async => const [];
  @override
  Future<List<TtuStatistics>> getStatsFile(String fileId) async => const [];
  @override
  Future<TtuAudioBook> getAudioBookFile(String fileId) async =>
      throw UnimplementedError();
  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async {
    if (crashOnStatsUpload) {
      throw StateError('simulated crash in trailing stats upload (BUG-201)');
    }
  }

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

  // ── SyncAssetStore (unreached) ──────────────────────────────────────
  @override
  Future<String> ensureNamespace(String name) async =>
      throw UnimplementedError();
  @override
  Future<String> ensureFolder(String parentId, String name) async =>
      throw UnimplementedError();
  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async =>
      throw UnimplementedError();
  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) async =>
      throw UnimplementedError();
  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    void Function(double progress)? onProgress,
  }) async => throw UnimplementedError();
  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    void Function(double progress)? onProgress,
  }) async => throw UnimplementedError();
  @override
  Future<Uint8List?> getBytesAsset(String assetId) async =>
      throw UnimplementedError();
  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => throw UnimplementedError();
  @override
  Future<Object?> getJsonAsset(String assetId) async =>
      throw UnimplementedError();
  @override
  Future<void> putJsonAsset(
    String namespaceId,
    String name,
    Object? json,
  ) async => throw UnimplementedError();
}

/// One chapter of 1000 characters keeps fraction math simple: explored chars
/// map linearly to normCharOffset in 0..10000.
const String _chaptersJson = '[{"characters":1000}]';

SyncFileRef _progressFile(int timestampMs, double fraction) => SyncFileRef(
  id: 'progress-id',
  name: progressFileName(timestampMs, fraction),
);

Future<EpubBookRow> _seedBook(FushiDatabase db, String title) async {
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: title,
      title: title,
      epubPath: '/fake/book.epub',
      extractDir: '/fake/extract',
      chapterCount: 1,
      chaptersJson: _chaptersJson,
      importedAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );
  return (await db.getAllEpubBooks()).single;
}

/// Seed a local reader position whose explored-char offset matches [fraction]
/// (single 1000-char chapter), stamped with [updatedAt].
Future<void> _seedPosition(
  FushiDatabase db,
  String bookUid, {
  required int updatedAt,
  required double fraction,
}) async {
  final int normOffset = (fraction * 10000).round();
  await db.upsertReaderPosition(
    ReaderPositionsCompanion(
      bookUid: Value(bookUid),
      sectionIndex: const Value(0),
      normCharOffset: Value(normOffset),
      updatedAt: Value(updatedAt),
    ),
  );
}

void main() {
  const String title = 'Conflict Book';
  final String assetKey = sanitizeTtuFilename(title);

  test('both sides diverged from base → conflict, nothing written', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);

    final EpubBookRow book = await _seedBook(db, title);
    await _seedPosition(db, book.uid, updatedAt: 120, fraction: 0.6);
    await db.setSyncBaseline(assetKey, 'progress', 50);

    final backend = _FakeSyncBackend(
      remoteProgressFile: _progressFile(100, 0.4),
      remoteProgress: TtuProgress(
        dataId: 0,
        exploredCharCount: 400,
        progress: 0.4,
        lastBookmarkModified: 100,
      ),
    );
    final manager = SyncManager(db: db, backend: backend);

    final SyncBookResult result = await manager.syncBook(
      book: book,
      syncStats: false,
      statsSyncMode: StatisticsSyncMode.merge,
      syncAudioBook: false,
    );

    expect(result.direction, SyncResult.conflict);
    expect(result.conflictAssetKey, assetKey);
    expect(result.conflictDimension, 'progress');
    expect(result.conflictLocalVersion, 120);
    expect(result.conflictRemoteVersion, 100);

    // No write: local position untouched (still updatedAt 120, normOffset 6000),
    // remote export not called, base untouched.
    final ReaderPositionRow pos = (await db.getReaderPosition(book.uid))!;
    expect(pos.updatedAt, 120);
    expect(pos.normCharOffset, 6000);
    expect(backend.exportedProgress, isNull);
    expect(await db.getSyncBaseline(assetKey, 'progress'), 50);
  });

  test('only local diverged → export, base advances to exported ts', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);

    final EpubBookRow book = await _seedBook(db, title);
    await _seedPosition(db, book.uid, updatedAt: 120, fraction: 0.6);
    await db.setSyncBaseline(assetKey, 'progress', 50);

    final backend = _FakeSyncBackend(
      remoteProgressFile: _progressFile(50, 0.3),
      remoteProgress: TtuProgress(
        dataId: 0,
        exploredCharCount: 300,
        progress: 0.3,
        lastBookmarkModified: 50,
      ),
    );
    final manager = SyncManager(db: db, backend: backend);

    final SyncBookResult result = await manager.syncBook(
      book: book,
      syncStats: false,
      statsSyncMode: StatisticsSyncMode.merge,
      syncAudioBook: false,
    );

    expect(result.direction, SyncResult.exported);
    // base == the timestamp written into the remote progress file
    // (= localPosition.updatedAt), which the export also wrote back locally.
    expect(backend.exportedProgress!.lastBookmarkModified, 120);
    expect(await db.getSyncBaseline(assetKey, 'progress'), 120);
  });

  test('only remote diverged → import, base advances to imported ts', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);

    final EpubBookRow book = await _seedBook(db, title);
    await _seedPosition(db, book.uid, updatedAt: 50, fraction: 0.3);
    await db.setSyncBaseline(assetKey, 'progress', 50);

    final backend = _FakeSyncBackend(
      remoteProgressFile: _progressFile(100, 0.6),
      remoteProgress: TtuProgress(
        dataId: 0,
        exploredCharCount: 600,
        progress: 0.6,
        lastBookmarkModified: 100,
      ),
    );
    final manager = SyncManager(db: db, backend: backend);

    final SyncBookResult result = await manager.syncBook(
      book: book,
      syncStats: false,
      statsSyncMode: StatisticsSyncMode.merge,
      syncAudioBook: false,
    );

    expect(result.direction, SyncResult.imported);
    // base == remote progress timestamp, which import also wrote to local updatedAt.
    final ReaderPositionRow pos = (await db.getReaderPosition(book.uid))!;
    expect(pos.updatedAt, 100);
    expect(await db.getSyncBaseline(assetKey, 'progress'), 100);
  });

  // BUG-3367（云通道复用寄存器内核的落地截戳）：时钟走快的设备导出的进度文件带着
  // 远超未来余量的戳。导入时本端只落截过的戳，基线记远端原值；下一轮本端偏离基线、
  // 远端停在基线 → 判导出，把本端可信戳写回远端，毒戳就此自愈。
  test('BUG-3367: poisoned remote stamp is capped on import and healed by the '
      'next round export', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);

    final EpubBookRow book = await _seedBook(db, title);
    await _seedPosition(db, book.uid, updatedAt: 50, fraction: 0.3);
    await db.setSyncBaseline(assetKey, 'progress', 50);

    final int poison =
        DateTime.now().millisecondsSinceEpoch +
        kSyncFutureStampToleranceMs +
        86400000;
    final backend = _FakeSyncBackend(
      remoteProgressFile: _progressFile(poison, 0.6),
      remoteProgress: TtuProgress(
        dataId: 0,
        exploredCharCount: 600,
        progress: 0.6,
        lastBookmarkModified: poison,
      ),
    );

    final SyncBookResult imported = await SyncManager(db: db, backend: backend)
        .syncBook(
          book: book,
          syncStats: false,
          statsSyncMode: StatisticsSyncMode.merge,
          syncAudioBook: false,
        );
    expect(imported.direction, SyncResult.imported);
    final ReaderPositionRow pos = (await db.getReaderPosition(book.uid))!;
    expect(pos.normCharOffset, 6000);
    expect(
      pos.updatedAt,
      lessThanOrEqualTo(
        DateTime.now().millisecondsSinceEpoch + kSyncFutureStampToleranceMs,
      ),
      reason: 'the poisoned stamp must not land locally',
    );
    expect(await db.getSyncBaseline(assetKey, 'progress'), poison);

    final SyncBookResult healed = await SyncManager(db: db, backend: backend)
        .syncBook(
          book: book,
          syncStats: false,
          statsSyncMode: StatisticsSyncMode.merge,
          syncAudioBook: false,
        );
    expect(healed.direction, SyncResult.exported);
    expect(backend.exportedProgress!.lastBookmarkModified, pos.updatedAt);
    expect(await db.getSyncBaseline(assetKey, 'progress'), pos.updatedAt);
  });

  // BUG-201: 退出书触发的 fire-and-forget 同步先把本地进度上传到远端，再写
  // baseline。若 baseline 写在尾部 stats/audio/content 传输之后，进程在「远端进度
  // 已落地 but baseline 未写」之间被杀 → baseline 停在旧值，下次开 app 全量 sweep
  // 看到 local 与 remote 都偏离旧 baseline → decideFileBoxProgress 判 conflict →
  // 假「本地远端冲突」。修复后 baseline 紧贴权威进度传输（updateProgressFile 返回
  // 后立即写），尾部传输崩溃也不会留下陈旧 baseline。
  test('BUG-201: progress baseline lands with the progress upload, even when a '
      'trailing transfer crashes → no false conflict on re-open', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);

    final EpubBookRow book = await _seedBook(db, title);
    // Local moved past the old common ancestor (50) → this is an export.
    await _seedPosition(db, book.uid, updatedAt: 120, fraction: 0.6);
    await db.setSyncBaseline(assetKey, 'progress', 50);

    // Seed a local reading statistic so the export's merged stats are non-empty
    // and the (crashing) updateStatsFile tail actually runs after the progress
    // upload — i.e. a real trailing-transfer failure, not a skipped one.
    await db.setReadingStatistic(
      ReadingStatisticsCompanion(
        title: Value(title),
        dateKey: const Value('2026-06-11'),
        charactersRead: const Value(600),
        readingTimeMs: const Value(60000),
        lastStatisticModified: const Value(120),
      ),
    );

    // Remote still at the old ancestor, plus a remote stats file so the export
    // reaches the (crashing) stats-upload tail AFTER the progress upload.
    final backend = _FakeSyncBackend(
      remoteProgressFile: _progressFile(50, 0.3),
      remoteProgress: TtuProgress(
        dataId: 0,
        exploredCharCount: 300,
        progress: 0.3,
        lastBookmarkModified: 50,
      ),
      crashOnStatsUpload: true,
    );
    final manager = SyncManager(db: db, backend: backend);

    // Stats sync ON so the trailing stats upload runs (and crashes).
    final SyncBookResult result = await manager.syncBook(
      book: book,
      syncStats: true,
      statsSyncMode: StatisticsSyncMode.merge,
      syncAudioBook: false,
    );

    // The trailing crash is swallowed into a skipped+error result (the progress
    // already landed remotely before it), so this is NOT reported as a conflict.
    expect(result.direction, SyncResult.skipped);
    expect(result.error, isNotNull);

    // Root assertion: the authoritative progress was uploaded (remote == 120)
    // AND the baseline advanced to 120 BEFORE the trailing crash — so a later
    // app-open sweep sees local==remote==base==120 (synced), never a fork.
    expect(backend.exportedProgress!.lastBookmarkModified, 120);
    expect(await db.getSyncBaseline(assetKey, 'progress'), 120);

    // Prove the simulated "next app-open sweep" does NOT see a conflict:
    // local==120, remote==120 (what we just uploaded), base==120.
    final RegisterSyncAction reopen = decideFileBoxProgress(
      local: 120,
      remote: 120,
      base: await db.getSyncBaseline(assetKey, 'progress'),
    );
    expect(reopen, RegisterSyncAction.synced);
  });
}
