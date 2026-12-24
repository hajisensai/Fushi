import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart';
import 'package:fushi_engine/sync/body_delta.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';

/// 无头服务端当互联 host 时，聚合正文同样只下发变化的行、回执同样带上推完之后的正文
/// 增量（协议细节与随机差分在 app 的 `interconnect_sync_contract_test.dart`，两边装配的是
/// 同一份引擎实现，这里钉住服务端真的接上了）。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late HeadlessHost host;
  late HttpClient client;
  late String token;

  setUp(() async {
    client = HttpClient();
    tmp = await Directory.systemTemp.createTemp('fushi_host_agg_delta_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(port: 0, bind: '127.0.0.1', tls: false);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    token = identity.hostToken;
    host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
    );
    await host.start();
  });

  tearDown(() async {
    client.close(force: true);
    await host.stop();
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<(HttpClientResponse, Uint8List)> call(
    String method, {
    Map<String, String> headers = const <String, String>{},
    List<int> body = const <int>[],
  }) async {
    final HttpClientRequest req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${host.port}/api/library/aggregate'),
    );
    req.headers.set(
      HttpHeaders.authorizationHeader,
      'Basic ${base64Encode(utf8.encode('fushi:$token'))}',
    );
    headers.forEach(req.headers.set);
    req.add(body);
    final HttpClientResponse resp = await req.close();
    final BytesBuilder out = BytesBuilder(copy: false);
    await resp.forEach(out.add);
    return (resp, out.takeBytes());
  }

  Future<void> reading(String title, int chars) => db.setReadingStatistic(
    ReadingStatisticsCompanion.insert(
      title: title,
      dateKey: '2026-08-29',
      charactersRead: chars,
      readingTimeMs: chars,
      lastStatisticModified: chars,
    ),
  );

  test('GET 只回变化的行；PUT 的回执把副本带到推完之后', () async {
    for (int i = 0; i < 100; i++) {
      await reading('book-$i', 1);
    }
    final (HttpClientResponse first, Uint8List held) = await call('GET');
    final String base = first.headers.value(HttpHeaders.etagHeader)!;

    await reading('book-50', 7);
    final (HttpClientResponse next, Uint8List delta) = await call(
      'GET',
      headers: <String, String>{
        HttpHeaders.ifNoneMatchHeader: base,
        kBodyDeltaHeader: base,
      },
    );
    expect(next.headers.value(kBodyDeltaHeader), base);
    expect(delta.length, lessThan(500));
    final String etag = next.headers.value(HttpHeaders.etagHeader)!;
    final Uint8List now = BodyDelta.decode(delta)!.apply(held, etag: etag)!;
    expect(now, (await call('GET')).$2);

    final Uint8List pushed = utf8.encode(
      jsonEncode(<String, Object?>{
        'readingStats': <Object?>[
          <String, Object?>{
            'title': 'pushed-by-client',
            'dateKey': '2026-08-29',
            'charactersRead': 3,
            'readingTimeMs': 3,
            'lastStatisticModified': 3,
          },
        ],
      }),
    );
    final (HttpClientResponse _, Uint8List reply) = await call(
      'PUT',
      headers: <String, String>{
        kAggregateReceiptRequestHeader: '1',
        kBodyDeltaHeader: etag,
      },
      body: pushed,
    );
    expect(utf8.decode(reply), isNot(contains('pushed-by-client')));
    final AggregateCopyUpdate copy = AggregatePushReceipt.fromJson(
      jsonDecode(utf8.decode(reply)),
    )!.copy!;
    final (HttpClientResponse last, Uint8List whole) = await call('GET');
    expect(last.headers.value(HttpHeaders.etagHeader), copy.etag);
    expect(copy.delta.apply(now, etag: copy.etag, pushed: pushed), whole);
    expect(utf8.decode(whole), contains('pushed-by-client'));
  });
}
