/// TODO-1056 phase C: 互联（LAN server）聚合（统计 + 收藏）live 双向合并端到端测试。
///
/// 真 server（FushiSyncServer + LocalLibraryHostService + host DB）+ 真 client
/// backend（client DB）+ orchestrator，验证：
///   1. GET/PUT round-trip：client materialize → GET host → 并集折叠 → 写回本地 →
///      PUT 回 host，两端收敛到并集（统计 MAX、收藏词并集）。
///   2. never-shrinks / 幂等：连跑两次不翻倍、不缩小。
///   3. 老 server 降级：host 未接 libraryService（`/api/library/aggregate` 返 404）→
///      client 只推不拉、不崩（无 report.errors）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

Future<void> _seedReading(
  FushiDatabase db, {
  required String title,
  required String dateKey,
  required int chars,
  required int timeMs,
  required int modified,
}) => db.setReadingStatistic(
  ReadingStatisticsCompanion.insert(
    title: title,
    dateKey: dateKey,
    charactersRead: chars,
    readingTimeMs: timeMs,
    lastStatisticModified: modified,
  ),
);

Future<InterconnectSyncBackend> _buildClientBackend({
  required String base,
  required String token,
}) async {
  final FushiDatabase db = _memDb();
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

SyncOrchestrator _orchestrator({
  required FushiDatabase db,
  required SyncRemote backend,
  required Directory tmp,
}) => SyncOrchestrator(
  db: db,
  backend: backend,
  dictionaryResourceRoot: tmp,
  audioDatabaseRoot: tmp,
  tempDir: tmp,
  enabled: const <SyncToggle>{SyncToggle.statistics, SyncToggle.favorites},
);

void main() {
  late Directory work;
  late FushiSyncServer server;
  late FushiDatabase hostDb;
  late String base;
  const String token = 'orch-live-aggregate-token';

  /// 起一台带/不带 libraryService 的 server（不带 → aggregate 端点 404，模拟老 host）。
  Future<void> startServer({required bool withLibraryService}) async {
    hostDb = _memDb();
    LocalLibraryHostService? libSvc;
    if (withLibraryService) {
      libSvc = LocalLibraryHostService(
        db: hostDb,
        dictionaryResourceRoot: Directory(work.path),
        packages: SyncAssetPackageService(db: hostDb),
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
      );
    }
    server = FushiSyncServer(
      syncDataDir: p.join(work.path, 'server_data'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: libSvc,
    );
    await server.start();
    base = 'http://127.0.0.1:${server.port}';
  }

  setUp(() async {
    work = await Directory.systemTemp.createTemp('orch_live_aggregate_');
  });

  tearDown(() async {
    await server.stop();
    await hostDb.close();
    if (work.existsSync()) await work.delete(recursive: true);
  });

  test('round-trip: 两端收敛到并集（统计 MAX + 收藏词并集）', () async {
    await startServer(withLibraryService: true);

    // host 有 Book A(chars=40, time=5000) + wHost；且有独立 Book B。
    await _seedReading(
      hostDb,
      title: 'Book A',
      dateKey: '2026-06-01',
      chars: 40,
      timeMs: 5000,
      modified: 2,
    );
    await _seedReading(
      hostDb,
      title: 'Book B',
      dateKey: '2026-06-01',
      chars: 10,
      timeMs: 100,
      modified: 1,
    );
    await hostDb.addFavoriteWord(
      expression: 'wHost',
      reading: 'r',
      glossary: 'g',
      sourceType: 'book',
      dateKey: '2026-06-01',
    );

    // client 有 Book A(chars=100, time=1000) + wLocal。
    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    await _seedReading(
      localDb,
      title: 'Book A',
      dateKey: '2026-06-01',
      chars: 100,
      timeMs: 1000,
      modified: 1,
    );
    await localDb.addFavoriteWord(
      expression: 'wLocal',
      reading: 'r',
      glossary: 'g',
      sourceType: 'book',
      dateKey: '2026-06-01',
    );

    final Directory tmp = Directory(p.join(work.path, 't1'))..createSync();
    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    final SyncOrchestrator orch = _orchestrator(
      db: localDb,
      backend: backend,
      tmp: tmp,
    );

    final SyncRunReport report = SyncRunReport();
    await orch.runKinds(report, const <SyncKindId>{SyncKindId.aggregate});
    expect(report.errors, isEmpty, reason: '${report.errors}');

    // client 端 Book A = MAX(100, 40)=100 chars, MAX(1000,5000)=5000 time；
    // 且拉回 host 独有 Book B + wHost。
    final Map<String, ReadingStatisticRow> localByTitle =
        <String, ReadingStatisticRow>{
          for (final ReadingStatisticRow r
              in await localDb.getAllReadingStatistics())
            r.title: r,
        };
    expect(localByTitle['Book A']!.charactersRead, 100);
    expect(localByTitle['Book A']!.readingTimeMs, 5000);
    expect(localByTitle.containsKey('Book B'), isTrue);
    final Set<String> localWords = (await localDb.getAllFavoriteWords())
        .map((FavoriteWordRow w) => w.expression)
        .toSet();
    expect(localWords, <String>{'wLocal', 'wHost'});

    // host 端也收敛：Book A chars=MAX(40,100)=100, time=5000；且拿到 client 的 wLocal。
    final Map<String, ReadingStatisticRow> hostByTitle =
        <String, ReadingStatisticRow>{
          for (final ReadingStatisticRow r
              in await hostDb.getAllReadingStatistics())
            r.title: r,
        };
    expect(hostByTitle['Book A']!.charactersRead, 100);
    expect(hostByTitle['Book A']!.readingTimeMs, 5000);
    final Set<String> hostWords = (await hostDb.getAllFavoriteWords())
        .map((FavoriteWordRow w) => w.expression)
        .toSet();
    expect(hostWords, <String>{'wHost', 'wLocal'});
  });

  test('幂等：连跑两次不缩小、不翻倍', () async {
    await startServer(withLibraryService: true);
    await hostDb.setMiningCount(
      sourceType: 'book',
      dateKey: '2026-06-01',
      count: 5,
    );

    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    await localDb.setMiningCount(
      sourceType: 'book',
      dateKey: '2026-06-01',
      count: 3,
    );

    final Directory tmp = Directory(p.join(work.path, 't2'))..createSync();
    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    final SyncOrchestrator orch = _orchestrator(
      db: localDb,
      backend: backend,
      tmp: tmp,
    );

    await orch.runKinds(SyncRunReport(), const <SyncKindId>{
      SyncKindId.aggregate,
    });
    await orch.runKinds(SyncRunReport(), const <SyncKindId>{
      SyncKindId.aggregate,
    });

    // MAX(3,5)=5，跑两次仍是 5（非 SUM，never-shrinks）。
    expect((await localDb.getMiningStatisticsBySource('book')).single.count, 5);
    expect((await hostDb.getMiningStatisticsBySource('book')).single.count, 5);
  });

  // HBK-AUDIT-028：host 端点改为在后台 isolate 编 / 解码报文体后，坏 JSON 与非
  // object 顶层仍按原契约回 400、不落库；GET 仍是 UTF-8 JSON（含 CJK 书名）。
  test('host 端点：坏 JSON / 非 object → 400 不落库；GET 回 UTF-8 JSON', () async {
    await startServer(withLibraryService: true);
    await _seedReading(
      hostDb,
      title: '日本語の本',
      dateKey: '2026-06-02',
      chars: 10,
      timeMs: 1000,
      modified: 1,
    );
    final HttpClient http = HttpClient();
    addTearDown(() => http.close(force: true));
    final String auth = 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';
    Future<(int, List<int>)> send(String method, List<int>? body) async {
      final HttpClientRequest req = await http.openUrl(
        method,
        Uri.parse('$base/api/library/aggregate'),
      );
      req.headers.set(HttpHeaders.authorizationHeader, auth);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(body);
      }
      final HttpClientResponse res = await req.close();
      final List<int> bytes = <int>[
        for (final List<int> chunk in await res.toList()) ...chunk,
      ];
      return (res.statusCode, bytes);
    }

    final int before = (await hostDb.getMiningStatisticsBySource(
      'book',
    )).length;
    expect((await send('PUT', utf8.encode('{not json'))).$1, 400);
    expect((await send('PUT', utf8.encode('[1, 2]'))).$1, 400);
    expect((await send('PUT', <int>[])).$1, 400);
    expect(
      (await hostDb.getMiningStatisticsBySource('book')).length,
      before,
      reason: '坏报文体不得落库',
    );

    final (int status, List<int> body) = await send('GET', null);
    expect(status, 200);
    final Object? decoded = jsonDecode(utf8.decode(body));
    expect(decoded, isA<Map<String, Object?>>());
    expect(
      ((decoded! as Map<String, Object?>)['readingStats']! as List<Object?>)
          .map((Object? r) => (r! as Map<String, Object?>)['title']),
      contains('日本語の本'),
    );
  });

  test('老 server（无 libraryService）→ aggregate 404 → 记对端版本过旧，不推不崩', () async {
    await startServer(withLibraryService: false);

    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    await localDb.setMiningCount(
      sourceType: 'book',
      dateKey: '2026-06-01',
      count: 7,
    );

    final Directory tmp = Directory(p.join(work.path, 't3'))..createSync();
    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    final SyncOrchestrator orch = _orchestrator(
      db: localDb,
      backend: backend,
      tmp: tmp,
    );

    final SyncRunReport report = SyncRunReport();
    // 老 host GET 返 404 → getRemoteAggregateBody 回「端点不存在」：syncOverClient 不往
    // 同一处理器上 PUT，记一条「对端版本过旧」，不崩、不产生 error。
    await orch.runKinds(report, const <SyncKindId>{SyncKindId.aggregate});
    expect(
      report.errors.where((String e) => !e.contains('aggregate')),
      isEmpty,
    );
    expect(report.hasPeerGap(SyncPeerGapDimension.aggregate), isTrue);

    // client 本地统计不受影响（无回灌，无崩溃）。
    expect((await localDb.getMiningStatisticsBySource('book')).single.count, 7);
  });
}
