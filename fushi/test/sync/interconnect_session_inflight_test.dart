import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';

/// 审查发现 1（高）：换会话绑定不能砍掉在途请求。
///
/// 同步后端是进程级单例，`restoreAuth` 是每个消费方取 client 的必经路。此前会话被一次
/// 连接失败置脏后，下一次 `restoreAuth` 的暂定绑定会把通道**硬关**再重建——同一台 host
/// 上正在跑的上传 / 下载 / 已交出去的视频流全部以 cancelled 收尾。
///
/// 现在：host 与绑定（凭据 + 指纹）都没变时通道原样复用；确实换了（重新配对、换 host）
/// 时旧通道退役——不接新请求，在途的跑完再关。硬关只留给登出。
void main() {
  late FushiDatabase db;
  late SyncRepository repo;
  late Directory tmp;
  late HttpServer server;
  late String base;

  /// 到达的 PUT 在这里等放行；每个请求的 Authorization 头按到达顺序记下。
  late Completer<void> putArrived;
  late Completer<void> putGate;
  final List<(String, String?)> seen = <(String, String?)>[];

  setUp(() async {
    resetInterconnectRaceCache();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    tmp = await Directory.systemTemp.createTemp('ic_session_inflight_');
    putArrived = Completer<void>();
    putGate = Completer<void>();
    seen.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((HttpRequest req) async {
      seen.add((
        '${req.method} ${req.uri.path}',
        req.headers.value(HttpHeaders.authorizationHeader),
      ));
      try {
        await req.drain<void>();
        if (req.method == 'PUT') {
          if (!putArrived.isCompleted) putArrived.complete();
          await putGate.future;
          req.response.statusCode = HttpStatus.created;
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{}');
        }
        await req.response.close();
      } on Object {
        // 客户端硬关连接（登出那一例）时写回会失败：与断言无关。
      }
    });
    await repo.setFushiClientUrls(<FushiClientUrl>[
      FushiClientUrl(url: base, enabled: true),
    ]);
    await repo.applyManualFushiClientToken('tok-1');
  });

  tearDown(() async {
    if (!putGate.isCompleted) putGate.complete();
    await server.close(force: true);
    await db.close();
    resetInterconnectRaceCache();
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Future<InterconnectSyncBackend> connect() async {
    final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
      (String url, String token) async => true,
    );
    addTearDown(() => backend.signOut(repo: repo));
    expect(await backend.restoreAuth(repo), isTrue);
    return backend;
  }

  Future<void> startUpload(InterconnectSyncBackend backend) {
    final File file = File('${tmp.path}/a.bin')
      ..writeAsBytesSync(List<int>.filled(64 * 1024, 7));
    return backend.putAsset('$base/fushi/ns/', 'a.bin', file);
  }

  String? authOf(String request) =>
      seen.lastWhere(((String, String?) r) => r.$1 == request).$2;

  test('会话被置脏后 restoreAuth（host 与凭据没变）：在途的上传照常完成', () async {
    final InterconnectSyncBackend backend = await connect();
    final Future<void> upload = startUpload(backend);
    await putArrived.future;

    // 别的请求连接失败会把会话置脏；之后任何消费方取 client 都先 restoreAuth。
    backend.clearCache();
    expect(await backend.restoreAuth(repo), isTrue);
    expect(await backend.restoreAuth(repo), isTrue);
    // 置脏后的新请求照常发得出去（重新选址，落回同一条通道）。
    expect(await backend.findAsset('$base/fushi/ns/', 'b.bin'), isNotNull);

    putGate.complete();
    await upload.timeout(const Duration(seconds: 10));
  });

  test('重新配对（凭据变了）：旧通道退役，在途的上传跑完；新请求带新凭据', () async {
    final InterconnectSyncBackend backend = await connect();
    final Future<void> upload = startUpload(backend);
    await putArrived.future;
    final String? oldAuth = authOf('PUT /fushi/ns/a.bin');
    expect(oldAuth, isNotNull);

    await repo.applyManualFushiClientToken('tok-2');
    expect(await backend.restoreAuth(repo), isTrue);
    expect(await backend.findAsset('$base/fushi/ns/', 'b.bin'), isNotNull);
    final String? newAuth = authOf('HEAD /fushi/ns/b.bin');
    expect(newAuth, isNotNull);
    expect(newAuth, isNot(oldAuth), reason: '新会话用新凭据');

    putGate.complete();
    await upload.timeout(const Duration(seconds: 10));
  });

  test('登出是硬关：在途的上传以失败收尾', () async {
    final InterconnectSyncBackend backend = await connect();
    final Future<void> upload = startUpload(backend);
    await putArrived.future;

    final Future<void> failed = expectLater(
      upload.timeout(const Duration(seconds: 10)),
      throwsA(isA<Exception>()),
    );
    await backend.signOut(repo: repo);
    await failed;
  });
}
