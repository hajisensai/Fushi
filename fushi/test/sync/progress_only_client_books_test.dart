/// 互联 host 的 progress-only 记录，client 侧书进度（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md` §6）：
/// - 可记录的本地书推进度时带 `createProgressOnly`，host 没这本书也替它记着，另一台
///   设备据此接着读；
/// - 不可记录的书（互联收下的漫画行、在线源条目）不带；
/// - host 记录满了 → 同步报告记一条（任务面板 / 手动同步摘要本地化）；
/// - host 不支持 → 走「对端缺能力」那一套，一轮一条；
/// - 对比弹窗为 host 没有、但有记录的书列 live 行。
library;

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart' show summarizeSyncReport;
import 'package:fushi/src/sync/progress_only_eligibility.dart';
import 'package:fushi/src/sync/sync_compare_dialog.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_peer_gap_ui.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:path/path.dart' as p;

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

Future<void> _seedBook(
  FushiDatabase db,
  String bookKey, {
  String format = 'epub',
  String? sourceMetadata,
}) => db.insertEpubBook(
  EpubBooksCompanion.insert(
    bookKey: bookKey,
    title: bookKey,
    epubPath: '/tmp/$bookKey.epub',
    extractDir: '/tmp/$bookKey',
    chapterCount: 1,
    chaptersJson: '[{"characters":1000}]',
    importedAt: DateTime.now().millisecondsSinceEpoch,
    format: Value(format),
    sourceMetadata: Value(sourceMetadata),
  ),
);

Future<void> _seedPosition(
  FushiDatabase db,
  String bookKey, {
  required int section,
  required int norm,
  required int updatedAt,
}) async {
  final String bookUid = (await db.resolveEpubBookUid(bookKey))!;
  await db.upsertReaderPosition(
    ReaderPositionsCompanion(
      bookUid: Value(bookUid),
      sectionIndex: Value(section),
      normCharOffset: Value(norm),
      charOffset: const Value(-1),
      updatedAt: Value(updatedAt),
    ),
  );
}

Future<ReaderPositionRow?> _positionOf(FushiDatabase db, String bookKey) async {
  final String? uid = await db.resolveEpubBookUid(bookKey);
  return uid == null ? null : db.getReaderPosition(uid);
}

Future<InterconnectSyncBackend> _client(String base, String token) async {
  final FushiDatabase db = _memDb();
  addTearDown(db.close);
  final SyncRepository repo = SyncRepository(db);
  await repo.setFushiClientUrls(<FushiClientUrl>[
    FushiClientUrl(url: base, enabled: true),
  ]);
  await repo.setFushiClientToken(token);
  final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
    (String u, String t) async => true,
  );
  await backend.restoreAuth(repo);
  await backend.authenticate(repo: repo);
  return backend;
}

SyncOrchestrator _orchestrator(
  FushiDatabase db,
  InterconnectSyncBackend backend,
  Directory tmp,
) => SyncOrchestrator(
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
);

/// 不认识 progress-only 的 host（能力位 false）：库里没书，书进度 PUT 一律 missing。
class _HostWithoutProgressOnly
    implements
        FushiLibraryHostService,
        BookProgressBatchHost,
        LivePositionWriteHost {
  int creationRequests = 0;

  @override
  Future<Map<String, RemoteBookProgress>> getAllBookProgress() async =>
      <String, RemoteBookProgress>{};

  @override
  Future<RemoteBookProgress> getBookProgress(String bookKey) async =>
      RemoteBookProgress.empty;

  @override
  Future<LiveBookProgressWriteOutcome> putBookProgressChecked(
    String bookKey,
    RemoteBookProgress progress, {
    List<BookProgressBaseline>? expected,
    bool createProgressOnly = false,
  }) async {
    if (createProgressOnly) creationRequests++;
    return const LiveBookProgressWriteOutcome(
      result: LiveWriteResult.missing,
      current: RemoteBookProgress.empty,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not needed here');
}

void main() {
  late Directory work;
  late FushiDatabase hostDb;
  FushiSyncServer? server;
  late String base;
  const String token = 'progress-only-client-token';

  Future<void> startServer(FushiLibraryHostService svc) async {
    server = FushiSyncServer(
      syncDataDir: p.join(work.path, 'server_data'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: svc,
    );
    await server!.start();
    base = 'http://127.0.0.1:${server!.port}';
  }

  setUp(() async {
    work = await Directory.systemTemp.createTemp('po_client_');
    hostDb = _memDb();
  });

  tearDown(() async {
    await server?.stop();
    server = null;
    await hostDb.close();
    if (work.existsSync()) await work.delete(recursive: true);
  });

  Future<void> startLocalHost() => startServer(
    LocalLibraryHostService(
      db: hostDb,
      dictionaryResourceRoot: Directory(work.path),
      packages: SyncAssetPackageService(db: hostDb),
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
    ),
  );

  group('判据', () {
    test('本地书可记录；互联漫画行、在线漫画、在线小说不可记录', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      await _seedBook(db, 'local');
      await _seedBook(
        db,
        'online-novel',
        sourceMetadata: '{"type":"fushi-lnreader-online","plugin":"x"}',
      );
      final Map<String, EpubBookRow> rows = <String, EpubBookRow>{
        for (final EpubBookRow b in await db.getAllEpubBooks()) b.bookKey: b,
      };
      expect(progressOnlyEligibleBook(rows['local']!), isTrue);
      expect(progressOnlyEligibleBook(rows['online-novel']!), isFalse);
    });
  });

  group('sweep', () {
    test('host 没有的书：A 推上去 host 建记录，B 接着读', () async {
      await startLocalHost();
      final FushiDatabase phone = _memDb();
      final FushiDatabase desktop = _memDb();
      addTearDown(phone.close);
      addTearDown(desktop.close);
      await _seedBook(phone, 'Vol 1');
      await _seedBook(desktop, 'Vol 1');
      await _seedPosition(phone, 'Vol 1', section: 3, norm: 300, updatedAt: 5);

      final InterconnectSyncBackend phoneBackend = await _client(base, token);
      final SyncRunReport first = SyncRunReport();
      await _orchestrator(
        phone,
        phoneBackend,
        Directory(p.join(work.path, 'a'))..createSync(),
      ).syncBookProgressLiveForTest(first, phoneBackend);
      expect(first.errors, isEmpty, reason: '${first.errors}');
      expect(first.bookProgressSent, 1);
      final ProgressOnlyBookRow? record = await hostDb.getProgressOnlyBook(
        'Vol 1',
      );
      expect(record?.sectionIndex, 3);
      expect(record?.normCharOffset, 300);

      final InterconnectSyncBackend desktopBackend = await _client(base, token);
      final SyncRunReport second = SyncRunReport();
      await _orchestrator(
        desktop,
        desktopBackend,
        Directory(p.join(work.path, 'b'))..createSync(),
      ).syncBookProgressLiveForTest(second, desktopBackend);
      expect(second.errors, isEmpty, reason: '${second.errors}');
      final ReaderPositionRow? landed = await _positionOf(desktop, 'Vol 1');
      expect(landed?.sectionIndex, 3);
      expect(landed?.normCharOffset, 300);
      expect(await hostDb.getEpubBook('Vol 1'), isNull, reason: 'host 不存书');
    });

    test('host 记录满了：不建记录，报告带类型标记与一条本地化提示', () async {
      await startLocalHost();
      await hostDb.customStatement(
        'WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM seq '
        'WHERE i < $kProgressOnlyRecordLimit) INSERT INTO progress_only_books '
        '(book_key, section_index, norm_char_offset, char_offset, updated_at, '
        "created_at) SELECT 'filler-' || i, 0, 0, -1, 1, 1 FROM seq",
      );
      final FushiDatabase phone = _memDb();
      addTearDown(phone.close);
      await _seedBook(phone, 'Vol 2');
      await _seedBook(phone, 'Vol 3');
      await _seedPosition(phone, 'Vol 2', section: 1, norm: 1, updatedAt: 5);
      await _seedPosition(phone, 'Vol 3', section: 1, norm: 1, updatedAt: 5);

      final InterconnectSyncBackend backend = await _client(base, token);
      final SyncRunReport report = SyncRunReport();
      await _orchestrator(
        phone,
        backend,
        Directory(p.join(work.path, 'c'))..createSync(),
      ).syncBookProgressLiveForTest(report, backend);

      expect(await hostDb.getProgressOnlyBook('Vol 2'), isNull);
      expect(report.progressOnlyLimitReached, isTrue);
      expect(report.errors, <String>[kSyncProgressOnlyLimitReachedMessage]);
      expect(report.peerGaps, isEmpty);
      expect(
        localizedSyncTaskError(report.errors.single),
        syncProgressOnlyLimitReachedLine(),
      );
      expect(
        summarizeSyncReport(report),
        contains(syncProgressOnlyLimitReachedLine()),
      );
    });

    test('host 不支持 progress-only：照旧请求建记录，被拒后记一条「对端不支持」', () async {
      final _HostWithoutProgressOnly old = _HostWithoutProgressOnly();
      await startServer(old);
      final FushiDatabase phone = _memDb();
      addTearDown(phone.close);
      await _seedBook(phone, 'Vol 4');
      await _seedBook(phone, 'Vol 5');
      await _seedPosition(phone, 'Vol 4', section: 2, norm: 2, updatedAt: 5);
      await _seedPosition(phone, 'Vol 5', section: 2, norm: 2, updatedAt: 5);

      final InterconnectSyncBackend backend = await _client(base, token);
      final SyncRunReport report = SyncRunReport();
      await _orchestrator(
        phone,
        backend,
        Directory(p.join(work.path, 'd'))..createSync(),
      ).syncBookProgressLiveForTest(report, backend);

      expect(old.creationRequests, 2);
      expect(
        report.peerGaps.map((SyncPeerGap g) => (g.dimension, g.outdated)),
        <(SyncPeerGapDimension, bool)>[
          (SyncPeerGapDimension.progressOnly, false),
        ],
        reason: '${report.errors}',
      );
      expect(report.errors, <String>[report.peerGaps.single.message]);
      expect(report.progressOnlyLimitReached, isFalse);
    });
  });

  test('对比弹窗：host 没有但有记录的书照样列 live 行（首次同步前两端各读过的冲突）', () async {
    await startLocalHost();
    await hostDb.upsertProgressOnlyBook(
      ProgressOnlyBooksCompanion.insert(
        bookKey: 'Vol 6',
        sectionIndex: 8,
        normCharOffset: 800,
        updatedAt: 9,
        createdAt: 9,
      ),
    );
    final FushiDatabase phone = _memDb();
    addTearDown(phone.close);
    await _seedBook(phone, 'Vol 6');
    await _seedPosition(phone, 'Vol 6', section: 2, norm: 200, updatedAt: 7);

    final InterconnectSyncBackend backend = await _client(base, token);
    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      phone,
      backend,
    );
    final SyncCompareEntry entry = entries.singleWhere(
      (SyncCompareEntry e) => e.title == 'Vol 6',
    );
    expect(entry.liveRemoteProgress?.sectionIndex, 8);
    expect(entry.liveLocalProgress?.sectionIndex, 2);
    expect(entry.liveAction, isNotNull);
    expect(entry.remoteLiveTitle, isNull, reason: 'host 书库里没有这本书');
  });
}
