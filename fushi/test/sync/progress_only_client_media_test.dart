/// 互联 host 的 progress-only 记录，client 侧有声书 / 视频断点（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md` §6.2）：host 宣告能力时，本机听过 /
/// 看过、host 清单里没有的可记录条目并进断点 sweep，推送带 `createProgressOnly`，另一台设备
/// 从 host 的批量记录读回；不可记录的（外部打开视频）不进；host 记录满了报告记一条。
library;

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/progress_only_eligibility.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show externalVideoBookUid;
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:path/path.dart' as p;

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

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
  syncAudioBookPosition: true,
  syncContent: false,
  syncMangaContent: false,
  syncAudioBookFiles: false,
  syncDictionary: false,
);

Future<void> _seedLocalVideo(
  FushiDatabase db,
  String uid,
  String path, {
  int positionMs = 0,
}) => db.upsertVideoBook(
  VideoBooksCompanion.insert(
    bookUid: uid,
    title: uid,
    videoPath: path,
    lastPositionMs: Value(positionMs),
  ),
);

void main() {
  late Directory work;
  late FushiDatabase hostDb;
  late FushiSyncServer server;
  late String base;
  const String token = 'progress-only-media-token';
  final int now = DateTime.now().millisecondsSinceEpoch;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('po_media_');
    hostDb = _memDb();
    server = FushiSyncServer(
      syncDataDir: p.join(work.path, 'server_data'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: LocalLibraryHostService(
        db: hostDb,
        dictionaryResourceRoot: Directory(work.path),
        packages: SyncAssetPackageService(db: hostDb),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
      ),
    );
    await server.start();
    base = 'http://127.0.0.1:${server.port}';
  });

  tearDown(() async {
    await server.stop();
    await hostDb.close();
    if (work.existsSync()) await work.delete(recursive: true);
  });

  Directory tmp(String name) =>
      Directory(p.join(work.path, name))..createSync();

  test('判据：本地单文件视频可记录，外部打开视频 / 流媒体不可记录', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final String ext = externalVideoBookUid('/media/a.mkv');
    await _seedLocalVideo(db, 'video/a.mkv', '/media/a.mkv');
    await _seedLocalVideo(db, ext, '/media/a.mkv');
    await _seedLocalVideo(db, 'video/stream', 'https://example.com/s.m3u8');
    final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
      for (final VideoBookRow v in await db.allVideoBooks()) v.bookUid: v,
    };
    expect(progressOnlyEligibleVideo(rows['video/a.mkv']!), isTrue);
    expect(progressOnlyEligibleVideo(rows[ext]!), isFalse);
    expect(progressOnlyEligibleVideo(rows['video/stream']!), isFalse);
  });

  test('有声书：host 没有的本地有声书，A 推上去 host 建记录，B 接着听', () async {
    final FushiDatabase phone = _memDb();
    final FushiDatabase desktop = _memDb();
    addTearDown(phone.close);
    addTearDown(desktop.close);
    await phone.ensureAudiobookRow('Story');
    await desktop.ensureAudiobookRow('Story');
    await phone.setPrefTyped<int>(audiobookPositionPrefKey('Story'), 42000);
    await phone.setPrefTyped<int>(audiobookPositionAtPrefKey('Story'), now);

    final InterconnectSyncBackend a = await _client(base, token);
    final SyncRunReport first = SyncRunReport();
    await _orchestrator(
      phone,
      a,
      tmp('a'),
    ).syncAudiobookProgressLiveForTest(first, a);
    expect(first.errors, isEmpty, reason: '${first.errors}');
    expect(first.audiobookPositionsSent, 1);
    final ProgressOnlyPositionRow? record = await hostDb
        .getProgressOnlyPosition(ProgressOnlyPositionKind.audiobook, 'Story');
    expect(record?.positionMs, 42000);
    expect(await hostDb.getAudiobookByBookKey('Story'), isNull);

    final InterconnectSyncBackend b = await _client(base, token);
    final SyncRunReport second = SyncRunReport();
    await _orchestrator(
      desktop,
      b,
      tmp('b'),
    ).syncAudiobookProgressLiveForTest(second, b);
    expect(second.errors, isEmpty, reason: '${second.errors}');
    expect(
      await desktop.getPrefTyped<int>(audiobookPositionPrefKey('Story'), 0),
      42000,
    );
  });

  test('视频：host 没有的本地单文件视频建记录；外部打开视频不进本轮', () async {
    final FushiDatabase phone = _memDb();
    addTearDown(phone.close);
    final String ext = externalVideoBookUid('/media/b.mkv');
    await _seedLocalVideo(phone, 'video/ep01.mkv', '/media/ep01.mkv');
    await _seedLocalVideo(phone, ext, '/media/b.mkv');
    for (final String uid in <String>['video/ep01.mkv', ext]) {
      await phone.setPrefTyped<int>(videoRemotePositionPrefKey(uid), 90000);
      await phone.setPrefTyped<int>(videoRemotePositionAtPrefKey(uid), now);
    }

    final InterconnectSyncBackend a = await _client(base, token);
    final SyncRunReport report = SyncRunReport();
    await _orchestrator(
      phone,
      a,
      tmp('c'),
    ).syncVideoProgressLiveForTest(report, a);
    expect(report.errors, isEmpty, reason: '${report.errors}');
    expect(
      (await hostDb.getProgressOnlyPositions(
        ProgressOnlyPositionKind.video,
      )).map((ProgressOnlyPositionRow r) => r.itemKey),
      <String>['video/ep01.mkv'],
    );
    expect(await hostDb.getVideoBookByBookUid('video/ep01.mkv'), isNull);
  });

  test('host 记录满了：有声书不建记录，报告带类型标记', () async {
    await hostDb.customStatement(
      'WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM seq '
      'WHERE i < $kProgressOnlyRecordLimit) INSERT INTO progress_only_books '
      '(book_key, section_index, norm_char_offset, char_offset, updated_at, '
      "created_at) SELECT 'filler-' || i, 0, 0, -1, 1, 1 FROM seq",
    );
    final FushiDatabase phone = _memDb();
    addTearDown(phone.close);
    await phone.ensureAudiobookRow('Full');
    await phone.setPrefTyped<int>(audiobookPositionPrefKey('Full'), 1000);
    await phone.setPrefTyped<int>(audiobookPositionAtPrefKey('Full'), now);

    final InterconnectSyncBackend a = await _client(base, token);
    final SyncRunReport report = SyncRunReport();
    await _orchestrator(
      phone,
      a,
      tmp('d'),
    ).syncAudiobookProgressLiveForTest(report, a);
    expect(report.progressOnlyLimitReached, isTrue);
    expect(
      await hostDb.getProgressOnlyPosition(
        ProgressOnlyPositionKind.audiobook,
        'Full',
      ),
      isNull,
    );
  });
}
