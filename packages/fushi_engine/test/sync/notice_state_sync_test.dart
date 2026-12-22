/// 通知已读 / 清除状态的跨设备同步（反馈 Zb7o3jYFLb）：清单编解码、合并收敛、过期与上限、
/// 投影到条目，以及 host 端点 `/api/library/notice-states` 的往返。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/notice_state_sync.dart';
import 'package:fushi_engine/updates/notice_state_ledger.dart';
import 'package:fushi_engine/updates/notice_sync_identity.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

const int _now = 1_760_000_000_000;

String _key(String version) =>
    noticeSyncKeys(kind: UpdateFeedKind.appRelease, targetKey: version).single;

Future<void> _insert(FushiDatabase db, String version, {int at = _now}) async {
  await db.insertUpdateFeedEntry(
    UpdateFeedEntriesCompanion.insert(
      entryId: updateFeedEntryId(UpdateFeedKind.appRelease, version),
      kind: UpdateFeedKind.appRelease.dbValue,
      targetKey: version,
      title: version,
      discoveredAt: at,
    ),
  );
}

NoticeStateManifest _manifest(Iterable<NoticeStateEntry> states) =>
    NoticeStateManifest.fromJson(
      NoticeStateManifest(states: states.toList()).toJson(),
    );

void main() {
  final List<FushiDatabase> dbs = <FushiDatabase>[];
  FushiDatabase memDb() {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    dbs.add(db);
    return db;
  }

  tearDown(() async {
    for (final FushiDatabase db in dbs) {
      await db.close();
    }
    dbs.clear();
  });

  test('解码：同键两只戳各取较新的、没有正戳的丢弃、按键排序；坏键 / 新版本拒收', () {
    final String a = _key('a');
    final String b = _key('b');
    final NoticeStateManifest m = NoticeStateManifest.fromJson(
      <String, Object?>{
        'version': 1,
        'states': <Object?>[
          <String, Object?>{'key': b, 'seenAt': 10},
          <String, Object?>{'key': b, 'seenAt': 5, 'clearedAt': 7},
          <String, Object?>{'key': a, 'seenAt': 0},
        ],
      },
    );
    expect(m.states, <NoticeStateEntry>[
      NoticeStateEntry(key: b, seenAtMs: 10, clearedAtMs: 7),
    ]);
    expect(
      NoticeStateManifest.fromJson(
        jsonDecode(m.canonicalJson()),
      ).canonicalJson(),
      m.canonicalJson(),
    );
    for (final Object? bad in <Object?>[
      <String, Object?>{
        'version': 1,
        'states': <Object?>[
          <String, Object?>{'key': '../x', 'seenAt': 1},
        ],
      },
      <String, Object?>{'version': 2, 'states': <Object?>[]},
    ]) {
      expect(
        () => NoticeStateManifest.fromJson(bad),
        throwsFormatException,
        reason: '$bad',
      );
    }
  });

  test('并入与顺序无关、重放幂等，并投影到条目', () async {
    final NoticeStateManifest x = _manifest(<NoticeStateEntry>[
      NoticeStateEntry(key: _key('1'), seenAtMs: _now - 50),
      NoticeStateEntry(key: _key('2'), clearedAtMs: _now - 40),
    ]);
    final NoticeStateManifest y = _manifest(<NoticeStateEntry>[
      NoticeStateEntry(key: _key('1'), seenAtMs: _now - 30),
      NoticeStateEntry(key: _key('2'), seenAtMs: _now - 20),
    ]);
    final List<String> results = <String>[];
    for (final List<NoticeStateManifest> order in <List<NoticeStateManifest>>[
      <NoticeStateManifest>[x, y],
      <NoticeStateManifest>[y, x],
    ]) {
      final FushiDatabase db = memDb();
      await _insert(db, '1');
      await _insert(db, '2');
      await _insert(db, '3');
      for (final NoticeStateManifest m in order) {
        expect(await applyNoticeStateManifest(db, m, nowMs: _now), isPositive);
      }
      expect(await applyNoticeStateManifest(db, x, nowMs: _now), 0);
      final Map<String, int?> rows = <String, int?>{
        for (final UpdateFeedEntryRow r in await db.updateFeedEntriesWhere())
          r.targetKey: r.seenAt,
      };
      expect(rows.keys, unorderedEquals(<String>['1', '3']));
      expect(rows['1'], isNotNull);
      expect(rows['3'], isNull);
      final NoticeStateManifest local = await loadLocalNoticeStateManifest(
        db,
        nowMs: _now,
      );
      expect(noticeStateManifestCovers(local, x, nowMs: _now), isTrue);
      expect(noticeStateManifestCovers(local, y, nowMs: _now), isTrue);
      expect(noticeStateManifestCovers(x, local, nowMs: _now), isFalse);
      results.add(local.canonicalJson());
    }
    expect(results[0], results[1]);
  });

  test('过期的状态不收也不发；未来毒戳不收', () async {
    final FushiDatabase db = memDb();
    await _insert(db, '1');
    final int old = _now - kNoticeStateRetention.inMilliseconds - 1;
    expect(
      await applyNoticeStateManifest(
        db,
        _manifest(<NoticeStateEntry>[
          NoticeStateEntry(key: _key('1'), clearedAtMs: old),
          NoticeStateEntry(
            key: _key('2'),
            seenAtMs: _now + kSyncFutureStampToleranceMs + 1,
          ),
        ]),
        nowMs: _now,
      ),
      0,
    );
    expect(await db.updateFeedEntriesWhere(), hasLength(1));

    await applyNoticeStateManifest(
      db,
      _manifest(<NoticeStateEntry>[
        NoticeStateEntry(key: _key('1'), seenAtMs: _now),
      ]),
      nowMs: _now,
    );
    final int later = _now + kNoticeStateRetention.inMilliseconds + 1;
    expect(
      (await loadLocalNoticeStateManifest(db, nowMs: later)).states,
      isEmpty,
    );
  });

  test('账本有上限：两台设备合并后剩下同一批最新的，不来回推', () async {
    final FushiDatabase a = memDb();
    final FushiDatabase b = memDb();
    Future<NoticeStateManifest> fill(FushiDatabase db, int from) async {
      await applyNoticeStateManifest(
        db,
        _manifest(<NoticeStateEntry>[
          for (int i = 0; i < kNoticeStateMaxKeys; i++)
            NoticeStateEntry(
              key: _key('v${from + i}'),
              seenAtMs: _now - 1000000 + from + i,
            ),
        ]),
        nowMs: _now,
      );
      return loadLocalNoticeStateManifest(db, nowMs: _now);
    }

    final NoticeStateManifest fromA = await fill(a, 0);
    await fill(b, 500);
    await applyNoticeStateManifest(b, fromA, nowMs: _now);
    final NoticeStateManifest merged = await loadLocalNoticeStateManifest(
      b,
      nowMs: _now,
    );
    expect(merged.states, hasLength(kNoticeStateMaxKeys));
    await applyNoticeStateManifest(a, merged, nowMs: _now);
    final NoticeStateManifest back = await loadLocalNoticeStateManifest(
      a,
      nowMs: _now,
    );
    expect(back.canonicalJson(), merged.canonicalJson());
    expect(noticeStateManifestCovers(back, merged, nowMs: _now), isTrue);
  });

  test('host 端点：GET 空 → POST 落地并投影 → GET 读回', () async {
    const String token = 'notice-token';
    final FushiDatabase hostDb = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    dbs.add(hostDb);
    await _insert(hostDb, '1');
    final Directory dir = Directory.systemTemp.createTempSync('notice_srv');
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: dir.path,
      port: 0,
      token: token,
      libraryService: partialLibraryHost(
        database: () => hostDb,
        dictionaryResourceRoot: Directory.systemTemp,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        runSyncStateExclusive: (Future<void> Function() body) => body(),
      ),
    );
    await server.start();
    final HttpClient http = HttpClient();
    addTearDown(() async {
      http.close(force: true);
      await server.stop();
      dir.deleteSync(recursive: true);
    });

    Future<NoticeStateManifest> call(
      String method, [
      NoticeStateManifest? body,
    ]) async {
      final HttpClientRequest req = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${server.port}/api/library/notice-states'),
      );
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Basic ${base64.encode(utf8.encode('fushi:$token'))}',
      );
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(body.canonicalJson()));
      }
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      return NoticeStateManifest.fromJson(
        jsonDecode(await utf8.decodeStream(res)),
      );
    }

    expect((await call('GET')).states, isEmpty);
    final NoticeStateEntry entry = NoticeStateEntry(
      key: _key('1'),
      clearedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    expect(
      (await call('POST', _manifest(<NoticeStateEntry>[entry]))).states,
      <NoticeStateEntry>[entry],
    );
    expect((await call('GET')).states, <NoticeStateEntry>[entry]);
    expect(await hostDb.updateFeedEntriesWhere(), isEmpty);
  });
}
