/// 互联的三样可选约定（每轮 GET 的 ETag + 304、聚合回执、刮削元数据按键补拉）：
///
/// 真 [FushiSyncServer] + 真 [InterconnectSyncBackend] + 真编排器，中间隔一层会记账的
/// 代理。代理能把两端裁成旧版本：[_Wire.oldHost] 时 host 收不到新请求头、发不出新应答头，
/// 能力表里没有新能力位、按键端点回 404；旧 client 用裸 HTTP 发改动前的请求。
///
/// 断言一律数请求 / 正文字节 / 状态码，不量时间。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/aggregate_wire_codec.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/video_metadata_pull_ledger.dart';
import 'package:fushi_engine/sync/video_metadata_work_target.dart';
import 'package:path/path.dart' as p;

import '../helpers/engine_storage_sandbox.dart';
import '../support/app_host_test_assembly.dart';

const String _token = 'sync-contract-token';
const String _aggregate = '/api/library/aggregate';
const String _metadata = '/api/library/metadata';
const String _day = '2026-08-29';

typedef _Hit = ({
  String method,
  String path,
  String query,
  int status,
  int up,
  int down,
});

/// client 与 host 之间的代理：记下每个请求，[oldHost] 时把 host 裁成旧版本。
class _Wire {
  _Wire(this._target);

  final int _target;
  late final HttpServer _server;
  final HttpClient _client = HttpClient();
  final List<_Hit> hits = <_Hit>[];
  bool oldHost = false;

  static const Set<String> _hopByHop = <String>{
    'host',
    'connection',
    'transfer-encoding',
    'content-length',
    'content-encoding',
    'accept-encoding',
  };

  static final Set<String> _newHeaders = <String>{
    HttpHeaders.ifNoneMatchHeader,
    HttpHeaders.etagHeader,
    kAggregateAcceptanceHeader.toLowerCase(),
    kAggregateReceiptRequestHeader.toLowerCase(),
  };

  String get base => 'http://127.0.0.1:${_server.port}';

  bool _keeps(String header) =>
      !_hopByHop.contains(header.toLowerCase()) &&
      !(oldHost && _newHeaders.contains(header.toLowerCase()));

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_relay);
  }

  Future<void> _relay(HttpRequest request) async {
    final Uint8List body = await _drain(request);
    final int status;
    List<int> reply = const <int>[];
    if (oldHost && request.uri.path == '$_metadata/works') {
      status = HttpStatus.notFound;
    } else {
      final HttpClientRequest out = await _client.openUrl(
        request.method,
        Uri.parse('http://127.0.0.1:$_target${request.uri}'),
      );
      request.headers.forEach((String name, List<String> values) {
        if (_keeps(name)) out.headers.set(name, values.join(','));
      });
      out.add(body);
      final HttpClientResponse answer = await out.close();
      status = answer.statusCode;
      answer.headers.forEach((String name, List<String> values) {
        if (_keeps(name)) request.response.headers.set(name, values.join(','));
      });
      reply = await _drain(answer);
      if (oldHost && request.uri.path == '/api/capabilities') {
        final Map<String, Object?> json =
            jsonDecode(utf8.decode(reply)) as Map<String, Object?>;
        (json['liveLibrary']! as Map<String, Object?>).remove(
          'videoMetadataByKeys',
        );
        reply = utf8.encode(jsonEncode(json));
      }
    }
    hits.add((
      method: request.method,
      path: request.uri.path,
      query: request.uri.query,
      status: status,
      up: body.length,
      down: reply.length,
    ));
    request.response.statusCode = status;
    request.response.add(reply);
    await request.response.close();
  }

  static Future<Uint8List> _drain(Stream<List<int>> s) async =>
      (await s.fold<BytesBuilder>(
        BytesBuilder(copy: false),
        (BytesBuilder b, List<int> c) => b..add(c),
      )).takeBytes();

  /// 从上次取走之后落在 [path]（含子路径）上的请求。
  List<_Hit> take(String path) {
    final List<_Hit> out = <_Hit>[
      for (final _Hit h in hits)
        if (h.path == path || h.path.startsWith('$path/')) h,
    ];
    hits.clear();
    return out;
  }

  Future<void> close() async {
    _client.close(force: true);
    await _server.close(force: true);
  }
}

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

Future<void> _reading(FushiDatabase db, String title, int chars) =>
    db.setReadingStatistic(
      ReadingStatisticsCompanion.insert(
        title: title,
        dateKey: _day,
        charactersRead: chars,
        readingTimeMs: chars * 10,
        lastStatisticModified: chars,
      ),
    );

Future<Map<String, int>> _chars(FushiDatabase db) async => <String, int>{
  for (final ReadingStatisticRow r in await db.getAllReadingStatistics())
    r.title: r.charactersRead,
};

Future<void> _visit(FushiDatabase db, String url) =>
    AggregateSyncService(db).foldIntoLocal(
      AggregateSnapshot(
        webHistory: <WebHistoryRecord>[
          WebHistoryRecord(
            url: url,
            title: 't',
            lastVisitedAt: 100,
            visitCount: 1,
          ),
        ],
      ),
    );

Future<Set<String>> _visits(FushiDatabase db) async => <String>{
  for (final WebHistoryRecord r in (await AggregateSyncService(
    db,
  ).materializeLocalSnapshot()).webHistory)
    r.url,
};

Future<void> _book(FushiDatabase db, String uid) => db.upsertVideoBook(
  VideoBooksCompanion(
    bookUid: Value<String>(uid),
    title: Value<String>(uid),
    videoPath: Value<StoredPath?>(rootRegistry.toStored('D:/dl/$uid.mkv')),
  ),
);

/// host 上刮好的一部单条目作品。
Future<void> _scraped(FushiDatabase db, String uid, int updatedAt) async {
  if (await db.getVideoBookByBookUid(uid) == null) await _book(db, uid);
  final PersistedVideoMetadata saved = await VideoMetadataDatabaseStore(db)
      .apply(
        (await resolveMetadataWorkTarget(db, VideoMetadataWorkKey.book(uid)))!,
        VideoMetadataWork(
          provider: VideoMetadataProviderKind.tmdb,
          kind: VideoMetadataMediaKind.movie,
          title: uid,
          plot: '$uid@$updatedAt',
          ids: <VideoMetadataId>[VideoMetadataId(type: 'tmdb', value: uid)],
        ),
      );
  await db.setVideoMetadataWorkUpdatedAt(saved.workId, updatedAt);
}

Future<String?> _plot(FushiDatabase db, String uid) async =>
    (await db.getVideoMetadataWorkByBook(uid))?.overview;

void main() {
  useEngineStorageSandbox();
  late Directory work;
  late FushiDatabase host;
  late FushiDatabase client;
  late FushiSyncServer server;
  late _Wire wire;
  late InterconnectSyncBackend backend;
  late Set<SyncToggle> enabled;

  Future<InterconnectSyncBackend> connect(String base) async {
    final FushiDatabase auth = _memDb();
    addTearDown(auth.close);
    final SyncRepository repo = SyncRepository(auth);
    await repo.setFushiClientUrls(<FushiClientUrl>[
      FushiClientUrl(url: base, enabled: true),
    ]);
    await repo.applyManualFushiClientToken(_token);
    final InterconnectSyncBackend made = InterconnectSyncBackend.withProbe(
      (String u, String t) async => true,
    );
    await made.restoreAuth(repo);
    await made.authenticate(repo: repo);
    return made;
  }

  Future<(FushiSyncServer, _Wire)> serve(FushiDatabase db, String name) async {
    final FushiSyncServer made = partialSyncServer(
      syncDataDir: p.join(work.path, name),
      port: 0,
      token: _token,
      allowLan: false,
      libraryService: partialLibraryHost(
        database: () => db,
        dictionaryResourceRoot: work,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
      ),
    );
    await made.start();
    final _Wire relay = _Wire(made.port);
    await relay.start();
    addTearDown(() async {
      await relay.close();
      await made.stop();
    });
    return (made, relay);
  }

  setUp(() async {
    work = await Directory.systemTemp.createTemp('sync_contract_');
    addTearDown(() => work.delete(recursive: true));
    host = _memDb();
    client = _memDb();
    addTearDown(host.close);
    addTearDown(client.close);
    (server, wire) = await serve(host, 'host');
    backend = await connect(wire.base);
    enabled = <SyncToggle>{SyncToggle.statistics, SyncToggle.favorites};
  });

  /// 跑一轮 [kind]，返回落在它端点上的请求。
  Future<List<_Hit>> round(SyncKindId kind) async {
    wire.hits.clear();
    final SyncRunReport report = SyncRunReport();
    await SyncOrchestrator(
      db: client,
      backend: backend,
      dictionaryResourceRoot: work,
      audioDatabaseRoot: work,
      tempDir: work,
      enabled: enabled,
    ).runKinds(report, <SyncKindId>{kind});
    expect(report.errors, isEmpty);
    return wire.take(kind == SyncKindId.aggregate ? _aggregate : _metadata);
  }

  Future<List<_Hit>> aggregate() => round(SyncKindId.aggregate);
  Future<List<_Hit>> metadata() => round(SyncKindId.videoMetadata);

  List<String> brief(List<_Hit> hits) => <String>[
    for (final _Hit h in hits) '${h.method} ${h.status}',
  ];

  /// 跑到不再推为止。
  Future<void> converge() async {
    for (int i = 0; i < 6; i++) {
      final List<_Hit> hits = await aggregate();
      if (hits.length == 1 &&
          (hits.single.status == 304 || (wire.oldHost && i > 2))) {
        return;
      }
    }
    fail('aggregate did not converge');
  }

  Future<HttpClientResponse> oldClient(
    String method, {
    List<int> body = const <int>[],
    String path = _aggregate,
  }) async {
    final HttpClient http = HttpClient();
    addTearDown(() => http.close(force: true));
    final HttpClientRequest request = await http.openUrl(
      method,
      Uri.parse('${wire.base}$path'),
    );
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Basic ${base64Encode(utf8.encode('fushi:$_token'))}',
    );
    request.add(body);
    return request.close();
  }

  /// 每轮同步都要整份问一遍的其余 GET：端点路径 → 经 client 读一次、交出可比较的内容。
  Map<String, Future<Object?> Function()> steadyReads() =>
      <String, Future<Object?> Function()>{
        '/api/library/videos': () async => <String>[
          for (final RemoteVideoInfo v in await backend.listRemoteVideos())
            '${v.id} ${v.title}',
        ],
        '/api/library/audiobooks': () async =>
            (await backend.listRemoteAudiobooks()).length,
        '/api/library/books': () async =>
            (await backend.listRemoteBooks()).length,
        '/api/library/dictionaries': () async =>
            (await backend.listRemoteDictionaries()).length,
        '/api/library/localaudio': () async =>
            (await backend.listRemoteLocalAudio()).length,
        kBookProgressBatchPath: () async =>
            (await backend.remoteBookProgressSnapshot())!.keys.toList(),
        kProgressOnlyPositionsPath: () async =>
            (await backend.getProgressOnlyPositions(
              ProgressOnlyPositionKind.values.first,
            )).keys.toList(),
        kOnlineLibraryItemsPath: () async => <String>[
          for (final OnlineLibraryManifest m in (await backend.getLiveManifests(
            kOnlineLibraryManifestKind,
          ))!)
            m.canonicalJson(),
        ],
        '/api/tombstones': () async => <String>[
          for (final ({String mediaType, String itemKey, int deletedAt}) t
              in (await backend.getRemoteDeletionTombstones())!)
            '${t.mediaType} ${t.itemKey} ${t.deletedAt}',
        ],
      };

  Future<_Hit> only(String path, Future<Object?> Function() read) async {
    wire.hits.clear();
    await read();
    return wire.take(path).single;
  }

  group('其余每轮 GET 的 ETag / 304', () {
    setUp(() async {
      await _book(host, 'v1');
      await host.writeSyncDeletionTombstone('video', '消えた', 5);
    });

    test('新 host × 新 client：内容没变回零正文的 304，结果相同', () async {
      for (final MapEntry<String, Future<Object?> Function()> e
          in steadyReads().entries) {
        final Object? first = await e.value();
        final _Hit second = await only(e.key, e.value);
        expect((second.status, second.down), (304, 0), reason: e.key);
        expect(await e.value(), first, reason: e.key);
      }
    });

    test('host 之后写的都收得到（封装写口、裸 SQL），之后又回到 304', () async {
      final Map<String, Future<Object?> Function()> reads = steadyReads();
      for (final Future<Object?> Function() read in reads.values) {
        await read();
      }
      await _book(host, 'v2');
      await host.writeSyncDeletionTombstone('video', 'x', 6);
      expect(await reads['/api/library/videos']!(), hasLength(2));
      expect(await reads['/api/tombstones']!(), hasLength(2));
      await host.customStatement(
        "UPDATE video_books SET title = 'renamed' WHERE book_uid = 'v2'",
      );
      expect(
        await reads['/api/library/videos']!(),
        contains(endsWith(' renamed')),
      );
      expect(
        (await only(
          '/api/library/videos',
          reads['/api/library/videos']!,
        )).status,
        304,
      );
    });

    test('304 交出的列表是新的一份：调用方改它不影响下一次', () async {
      (await backend.listRemoteVideos()).clear();
      expect(await backend.listRemoteVideos(), hasLength(1));
    });

    test('旧 host × 新 client：每次整份 200，结果相同', () async {
      wire.oldHost = true;
      for (final MapEntry<String, Future<Object?> Function()> e
          in steadyReads().entries) {
        final Object? first = await e.value();
        final _Hit second = await only(e.key, e.value);
        expect(second.status, 200, reason: e.key);
        expect(second.down, greaterThan(0), reason: e.key);
        expect(await e.value(), first, reason: e.key);
      }
    });

    for (final bool oldHost in <bool>[false, true]) {
      test('${oldHost ? '旧' : '新'} host × 旧 client：每次整份 200', () async {
        wire.oldHost = oldHost;
        for (final String path in <String>[...steadyReads().keys]) {
          for (int i = 0; i < 2; i++) {
            final HttpClientResponse r = await oldClient(
              'GET',
              path: path == kProgressOnlyPositionsPath
                  ? '$path?kind=${ProgressOnlyPositionKind.values.first.wireValue}'
                  : path,
            );
            expect(r.statusCode, 200, reason: path);
            expect(await _Wire._drain(r), isNotEmpty, reason: path);
          }
        }
      });
    }

    test('设置快照（WebDAV 上的 JSON 资产）：没变 304，换了内容 200', () async {
      final String ns = await backend.ensureNamespace('__settings__');
      Future<Object?> read() async =>
          jsonEncode(await backend.getJsonAsset('${ns}settings-other.json'));
      await backend.putJsonAsset(ns, 'settings-other.json', <String, Object?>{
        'a': 1,
      });
      expect(await read(), '{"a":1}');
      wire.hits.clear();
      expect(await read(), '{"a":1}');
      expect((wire.hits.single.status, wire.hits.single.down), (304, 0));
      await backend.putJsonAsset(ns, 'settings-other.json', <String, Object?>{
        'a': 2,
      });
      expect(await read(), '{"a":2}');
      wire.oldHost = true;
      wire.hits.clear();
      expect(await read(), '{"a":2}');
      expect(wire.hits.single.status, 200);
    });
  });

  group('聚合下行 ETag / 304', () {
    test('新 host × 新 client：稳态一轮只有一个零正文的 304', () async {
      await _reading(host, 'H', 10);
      await _reading(client, 'C', 20);
      await converge();
      for (int i = 0; i < 3; i++) {
        final List<_Hit> hits = await aggregate();
        expect(brief(hits), <String>['GET 304']);
        expect(hits.single.down, 0);
        expect(hits.single.up, 0);
      }
      expect(await _chars(host), <String, int>{'H': 10, 'C': 20});
      expect(await _chars(client), <String, int>{'H': 10, 'C': 20});
    });

    test('host 之后写的都收得到：封装写口、不发表通知的裸 SQL', () async {
      await _reading(host, 'H', 10);
      await converge();

      await _reading(host, 'H', 30);
      expect(brief(await aggregate()), contains('GET 200'));
      expect((await _chars(client))['H'], 30);
      await converge();

      await host.customStatement(
        "UPDATE reading_statistics SET characters_read = 50 WHERE title = 'H'",
      );
      expect(brief(await aggregate()), contains('GET 200'));
      expect((await _chars(client))['H'], 50);
    });

    test('host 回 304 时本机丢了数据照样补回来', () async {
      await _reading(host, 'H', 10);
      await converge();
      await client.customStatement('DELETE FROM reading_statistics');
      expect(brief(await aggregate()), <String>['GET 304']);
      expect(await _chars(client), <String, int>{'H': 10});
    });

    Future<AggregateHostLedger> ledger() async => AggregateHostLedger.decode(
      await client.getPrefTyped<String>(
        aggregateHostLedgerPrefKey(syncChannelScopeOf(backend)),
        '',
      ),
    );

    test('刚把 host 的数据落下来的那一轮不算收敛：紧接着丢了也补得回来', () async {
      await _reading(host, 'H', 10);
      await aggregate();
      expect((await ledger()).etag, isNotNull);
      expect((await ledger()).settled, isNull);
      await client.customStatement('DELETE FROM reading_statistics');
      expect(brief(await aggregate()), <String>['GET 304']);
      expect(await _chars(client), <String, int>{'H': 10});
    });

    test('本机也有不收的行（Profile 对不上的墓碑）：照样认得出收敛', () async {
      final int theirs = await host.insertProfile(
        ProfilesCompanion.insert(name: 'Theirs', createdAt: 1, updatedAt: 1),
      );
      await host.upsertStudySegmentTombstone(
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v',
        deletedAt: 5,
        profileId: theirs,
      );
      await aggregate();
      await aggregate();
      expect((await ledger()).settled, isNotNull);

      // 建了同名 Profile，本机内容（快照）没变，也要重新去收。
      await client.insertProfile(
        ProfilesCompanion.insert(name: 'Theirs', createdAt: 2, updatedAt: 2),
      );
      expect(brief(await aggregate()), <String>['GET 304']);
      expect(
        await client.select(client.studySegmentTombstones).get(),
        hasLength(1),
      );
    });

    test('client 后来才打开浏览历史同步：host 没变也要收下 host 的', () async {
      await SyncRepository(host).setWebHistorySyncEnabled(true);
      await _visit(host, 'https://h/');
      await converge();
      expect(await _visits(client), isEmpty);
      enabled = <SyncToggle>{...enabled, SyncToggle.webHistory};
      await aggregate();
      expect(await _visits(client), <String>{'https://h/'});
    });

    test('旧 host × 新 client：每轮整份 200，照样收敛', () async {
      wire.oldHost = true;
      await _reading(host, 'H', 10);
      await _reading(client, 'C', 20);
      await aggregate();
      for (int i = 0; i < 2; i++) {
        final List<_Hit> hits = await aggregate();
        expect(brief(hits), <String>['GET 200']);
        expect(hits.single.down, greaterThan(0));
      }
      expect(await _chars(host), <String, int>{'H': 10, 'C': 20});
      expect(await _chars(client), <String, int>{'H': 10, 'C': 20});
    });

    for (final bool oldHost in <bool>[false, true]) {
      test('${oldHost ? '旧' : '新'} host × 旧 client：GET 恒 200 全文、'
          'PUT 恒空的 200', () async {
        wire.oldHost = oldHost;
        await _reading(host, 'H', 10);
        for (int i = 0; i < 2; i++) {
          final HttpClientResponse got = await oldClient('GET');
          expect(got.statusCode, 200);
          final AggregateSnapshot snapshot = decodeAggregateWireSnapshot(
            await _Wire._drain(got),
          )!;
          expect(snapshot.readingStats.single.title, 'H');
        }
        final HttpClientResponse put = await oldClient(
          'PUT',
          body: encodeAggregateWireJson(
            (await AggregateSyncService(
              host,
            ).materializeLocalSnapshot()).toJson(),
          ),
        );
        expect(put.statusCode, 200);
        expect(await _Wire._drain(put), isEmpty);
        final HttpClientResponse bad = await oldClient(
          'PUT',
          body: utf8.encode('nope'),
        );
        expect(bad.statusCode, 400);
        await bad.drain<void>();
      });
    }

    test('未来的戳没真正裁决过，不当成收敛', () async {
      final AggregateSyncService service = AggregateSyncService(client);
      Future<String?> digest(int at) => service.settledDigest(
        local: AggregateSnapshot(
          studySegmentTombstones: <StudyTombstoneRecord>[
            StudyTombstoneRecord(
              profileName: 'p',
              mediaKind: kActivityMediaVideo,
              mediaKey: 'v',
              deletedAt: at,
            ),
          ],
        ),
        peer: null,
        etag: 'e',
        acceptance: 'a',
        shares: (stats: true, favorites: true, webHistory: true),
      );
      final int now = DateTime.now().millisecondsSinceEpoch;
      expect(await digest(now - 1000), isNotNull);
      expect(await digest(now + 3600000), isNull);
    });
  });

  group('host 不收的行', () {
    Future<void> deletedOnHost() async {
      await _reading(host, 'Gone', 5);
      await host.deleteReadingStatisticsForTitle('Gone');
      await _reading(client, 'Gone', 50);
    }

    test('新 × 新：删过统计的书只推一次；host 清掉墓碑后重新收到', () async {
      await deletedOnHost();
      expect(brief(await aggregate()), <String>['GET 200', 'PUT 200']);
      for (int i = 0; i < 3; i++) {
        expect(
          (await aggregate()).where((_Hit h) => h.method == 'PUT'),
          isEmpty,
          reason: '第 $i 轮',
        );
      }
      expect(await _chars(host), isEmpty);

      await host.clearStatisticsTombstone('Gone', FushiDatabase.statSourceBook);
      expect(brief(await aggregate()), contains('PUT 200'));
      expect(await _chars(host), <String, int>{'Gone': 50});
    });

    test('新 × 新：不收的行变了就再问一次；别的行照推', () async {
      await deletedOnHost();
      await converge();
      await _reading(client, 'Gone', 60);
      expect(
        (await aggregate()).where((_Hit h) => h.method == 'PUT'),
        hasLength(1),
      );
      await converge();
      await _reading(client, 'New', 7);
      await aggregate();
      expect(await _chars(host), <String, int>{'New': 7});
    });

    test('新 × 新：host 没开浏览历史同步只推一次，打开后收到', () async {
      enabled = <SyncToggle>{...enabled, SyncToggle.webHistory};
      await _visit(client, 'https://c/');
      expect(brief(await aggregate()), contains('PUT 200'));
      expect((await aggregate()).where((_Hit h) => h.method == 'PUT'), isEmpty);
      expect(await _visits(host), isEmpty);

      await SyncRepository(host).setWebHistorySyncEnabled(true);
      expect(brief(await aggregate()), contains('PUT 200'));
      expect(await _visits(host), <String>{'https://c/'});
    });

    test('新 × 新：Profile 对不上的墓碑只推一次，host 建了同名 Profile 后收到', () async {
      final int mine = await client.insertProfile(
        ProfilesCompanion.insert(name: 'Mine', createdAt: 1, updatedAt: 1),
      );
      await client.upsertStudySegmentTombstone(
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v',
        deletedAt: 5,
        profileId: mine,
      );
      expect(brief(await aggregate()), contains('PUT 200'));
      expect((await aggregate()).where((_Hit h) => h.method == 'PUT'), isEmpty);
      expect(await host.select(host.studySegmentTombstones).get(), isEmpty);

      await host.insertProfile(
        ProfilesCompanion.insert(name: 'Mine', createdAt: 2, updatedAt: 2),
      );
      expect(brief(await aggregate()), contains('PUT 200'));
      expect(
        await host.select(host.studySegmentTombstones).get(),
        hasLength(1),
      );
    });

    test('旧 host × 新 client：没有回执，行为与改动前相同（每轮重推）', () async {
      wire.oldHost = true;
      await deletedOnHost();
      for (int i = 0; i < 3; i++) {
        expect(brief(await aggregate()), <String>['GET 200', 'PUT 200']);
      }
      expect(await _chars(host), isEmpty);
    });

    test('回执按请求体下标指行，读不懂的行、不认识的家族也算不收', () {
      final AggregateSnapshot taken = AggregateSnapshot.fromJson(
        <String, Object?>{},
      );
      final AggregatePushReceipt newer = AggregateSyncService.receiptFor(
        wire: <String, Object?>{
          'version': AggregateSnapshot.currentVersion + 1,
          'readingStats': <Object?>[<String, Object?>{}],
        },
        taken: taken,
        host: taken,
        acceptance: 'a',
      );
      expect(newer.refusedFamilies, <String>{'readingStats'});
      final AggregatePushReceipt broken = AggregateSyncService.receiptFor(
        wire: <String, Object?>{
          'version': AggregateSnapshot.currentVersion,
          'webHistory': <Object?>[
            <String, Object?>{'nope': 1},
          ],
        },
        taken: taken,
        host: taken,
        acceptance: 'a',
      );
      expect(broken.refusedFamilies, isEmpty);
      expect(broken.refusedRows, <String, List<int>>{
        'webHistory': <int>[0],
      });
      final AggregatePushReceipt unknown = AggregateSyncService.receiptFor(
        wire: <String, Object?>{
          'version': AggregateSnapshot.currentVersion,
          'familyFromNewerClient': <Object?>[
            <String, Object?>{'k': 1},
          ],
          'emptyFamilyFromNewerClient': <Object?>[],
        },
        taken: taken,
        host: taken,
        acceptance: 'a',
      );
      expect(unknown.refusedFamilies, <String>{'familyFromNewerClient'});
      expect(
        AggregatePushReceipt.fromJson(
          jsonDecode(jsonEncode(broken.toJson())),
        )!.refusedRows,
        broken.refusedRows,
      );
    });
  });

  group('刮削元数据按键补拉', () {
    test('新 × 新：没有目标的作品不拖住基线，目标出现后只按键拉那一部', () async {
      await _scraped(host, 'here', 100);
      await _scraped(host, 'later', 200);
      await _book(client, 'here');

      expect(brief(await metadata()), <String>['GET 200']);
      expect(await _plot(client, 'here'), 'here@100');
      final List<_Hit> steady = await metadata();
      expect(brief(steady), <String>['GET 200']);
      expect(steady.single.query, 'since=200');
      expect(steady.single.down, lessThan(20), reason: '空清单');

      await _book(client, 'later');
      final List<_Hit> arrived = await metadata();
      expect(
        <String>[for (final _Hit h in arrived) '${h.method} ${h.path}'],
        <String>['GET $_metadata', 'POST $_metadata/works'],
      );
      expect(await _plot(client, 'later'), 'later@200');
      expect(brief(await metadata()), <String>['GET 200']);
    });

    test('新 × 新：合集落地后按自然键补拉', () async {
      final int id = await host.createMediaCollection(
        'Show',
        collectionType: 'collection',
      );
      await _book(host, 'e1');
      await host.addToCollection(id, MediaKind.video, 'e1');
      const VideoMetadataWorkKey key = VideoMetadataWorkKey.collection(
        name: 'Show',
        collectionType: 'collection',
      );
      final PersistedVideoMetadata saved =
          await VideoMetadataDatabaseStore(host).apply(
            (await resolveMetadataWorkTarget(host, key))!,
            VideoMetadataWork(
              provider: VideoMetadataProviderKind.tmdb,
              kind: VideoMetadataMediaKind.tv,
              title: 'Show',
              plot: 'show plot',
              ids: <VideoMetadataId>[VideoMetadataId(type: 'tmdb', value: '9')],
            ),
          );
      await host.setVideoMetadataWorkUpdatedAt(saved.workId, 300);

      await metadata();
      final int mine = await client.createMediaCollection(
        'Show',
        collectionType: 'collection',
      );
      expect(brief(await metadata()), <String>['GET 200', 'POST 200']);
      expect(
        (await client.getVideoMetadataWorkByCollection(mine))!.overview,
        'show plot',
      );
    });

    test('新 × 新：删掉再下载的视频重新拿到资料', () async {
      await _scraped(host, 'v', 100);
      await _book(client, 'v');
      await metadata();
      await client.deleteVideoBook('v');
      await client.customStatement('DELETE FROM video_metadata_works');
      expect(brief(await metadata()), <String>['GET 200']);
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await _book(client, 'v');
      expect(brief(await metadata()), <String>['GET 200', 'POST 200']);
      expect(await _plot(client, 'v'), 'v@100');
    });

    test('新 × 新：host 之后更新的作品照常增量收到', () async {
      await _scraped(host, 'v', 100);
      await _book(client, 'v');
      await metadata();
      await _scraped(host, 'v', 500);
      expect(brief(await metadata()), <String>['GET 200']);
      expect(await _plot(client, 'v'), 'v@500');
    });

    test('host 上已经没有的作品只问一次', () async {
      await _scraped(host, 'v', 100);
      await metadata();
      await host.customStatement('DELETE FROM video_metadata_works');
      await _book(client, 'v');
      expect(brief(await metadata()), <String>['GET 200', 'POST 200']);
      expect(brief(await metadata()), <String>['GET 200']);
    });

    test('清理刮削资料期间没轮到的作品：不打断这一轮，之后补上', () async {
      await _scraped(host, 'v', 100);
      await _book(client, 'v');
      final VideoScrapeOperationLease cleaning =
          VideoScrapeOperationGate.tryEnterMaintenance()!;
      try {
        await metadata();
      } finally {
        cleaning.release();
      }
      expect(await _plot(client, 'v'), isNull);
      expect(brief(await metadata()), <String>['GET 200', 'POST 200']);
      expect(await _plot(client, 'v'), 'v@100');
    });

    test('旧 host × 新 client：退回按 since 拉一次，之后不再重来', () async {
      wire.oldHost = true;
      await _scraped(host, 'later', 100);
      await _scraped(host, 'other', 200);
      await metadata();
      await _book(client, 'later');
      final List<_Hit> arrived = await metadata();
      expect(
        <String>[for (final _Hit h in arrived) '${h.method} ${h.query}'],
        <String>['GET since=200', 'GET since=99'],
      );
      expect(await _plot(client, 'later'), 'later@100');
      expect(brief(await metadata()), <String>['GET 200']);
    });

    for (final bool oldHost in <bool>[false, true]) {
      test('${oldHost ? '旧' : '新'} host × 旧 client：'
          '不带 since 拿到全部、带 since 拿增量', () async {
        wire.oldHost = oldHost;
        await _scraped(host, 'a', 100);
        await _scraped(host, 'b', 200);
        expect(await backend.getRemoteVideoMetadata(), hasLength(2));
        expect(await backend.getRemoteVideoMetadata(since: 100), hasLength(1));
      });
    }

    test('换了一台 host：从头拉，不沿用旧 host 的基线', () async {
      await _scraped(host, 'v', 900);
      await metadata();
      final FushiDatabase second = _memDb();
      addTearDown(second.close);
      await _scraped(second, 'w', 100);
      final (FushiSyncServer _, _Wire other) = await serve(second, 'host2');
      wire = other;
      backend = await connect(other.base);
      await _book(client, 'w');
      expect((await metadata()).first.query, isEmpty);
      expect(await _plot(client, 'w'), 'w@100');
    });

    test('升级前的基线接着用，账的编码往返一致', () async {
      expect(VideoMetadataPullLedger.decode('').belongsTo('any'), isTrue);
      expect(VideoMetadataPullLedger.decode('{bad').works, isEmpty);
      final VideoMetadataPullLedger ledger = VideoMetadataPullLedger(
        host: 'h',
        works: <VideoMetadataWorkKey, PulledVideoMetadata>{
          VideoMetadataWorkKey.book('b'): PulledVideoMetadata(
            updatedAt: 1,
            target: null,
          ),
          VideoMetadataWorkKey.collection(name: 'n', collectionType: 't'):
              PulledVideoMetadata(updatedAt: 2, target: 3),
        },
      );
      final VideoMetadataPullLedger back = VideoMetadataPullLedger.decode(
        ledger.encode(),
      );
      expect(back.host, 'h');
      expect(back.works, ledger.works);
      expect(back.belongsTo('other'), isFalse);
    });
  });
}
