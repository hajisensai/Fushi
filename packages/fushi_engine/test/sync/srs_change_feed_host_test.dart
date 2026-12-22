import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:test/test.dart';
import '../support/host_test_assembly.dart';

// 复习同步的互联长轮询令牌（`/api/srs/changes`）：只有客户端写进新 head（PUT）才推进。删旧 head 不带任何新数据，
// 以前也推进，等于每轮多唤醒一次全部设备（反馈：iPhone 连着 Windows host 时复习同步一轮接一轮不停）。

late String _token;

Future<int> _send(
  FushiSyncServer server,
  String method,
  String path, {
  List<int>? body,
  String? password,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$path'),
    );
    req.headers.set(
      'Authorization',
      'Basic ${base64Encode(utf8.encode('hibiki:${password ?? _token}'))}',
    );
    if (body != null) req.add(body);
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    return res.statusCode;
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, Object?>> _poll(
  FushiSyncServer server,
  int after, {
  String? password,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.getUrl(
      Uri.parse('http://127.0.0.1:${server.port}/api/srs/changes?after=$after'),
    );
    req.headers.set(
      'Authorization',
      'Basic ${base64Encode(utf8.encode('hibiki:${password ?? _token}'))}',
    );
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    return (jsonDecode(await utf8.decodeStream(res)) as Map<dynamic, dynamic>)
        .cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}

Future<void> _mkdirs(FushiSyncServer server, String dir) async {
  for (final String seg in <String>[
    '/fushi-data/fushi-srs',
    '/fushi-data/fushi-srs/p',
    '/fushi-data/fushi-srs/p/v2',
    '/fushi-data/fushi-srs/p/v2/devices',
    dir,
  ]) {
    await _send(server, 'MKCOL', seg);
  }
}

void main() {
  late Directory tmp;
  late FushiSyncServer server;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('srs_change_feed_host_');
    server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: _token = FushiSyncServer.generateToken(),
    );
    await server.start();
  });

  // 钩子在 server 构造时定死：要带凭据源 / 上传回执的用例换一台同目录、同口令的 server。
  Future<void> restartWith({
    HostPairedPeerTokens? pairedPeerTokensProvider,
    HostPairedPeerCredentials? pairedPeerCredentialsProvider,
    HostClientUpload? onClientUpload,
  }) async {
    await server.stop();
    server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: _token,
      pairedPeerTokensProvider: pairedPeerTokensProvider,
      pairedPeerCredentialsProvider: pairedPeerCredentialsProvider,
      onClientUpload: onClientUpload,
    );
    await server.start();
  }

  tearDown(() async {
    await server.stop();
    await tmp.delete(recursive: true);
  });

  test('PUT 新 head 推进令牌，DELETE 旧 head 不推进', () async {
    const String dir = '/fushi-data/fushi-srs/p/v2/devices/d';
    for (final String seg in <String>[
      '/fushi-data/fushi-srs',
      '/fushi-data/fushi-srs/p',
      '/fushi-data/fushi-srs/p/v2',
      '/fushi-data/fushi-srs/p/v2/devices',
      dir,
    ]) {
      await _send(server, 'MKCOL', seg);
    }
    final int t0 = server.srsChanges.token;
    expect(
      await _send(server, 'PUT', '$dir/head-1-aaaa.bin', body: <int>[1]),
      inInclusiveRange(200, 299),
    );
    final int t1 = server.srsChanges.token;
    expect(t1, isNot(t0));
    expect(
      await _send(server, 'DELETE', '$dir/head-1-aaaa.bin'),
      inInclusiveRange(200, 299),
    );
    expect(server.srsChanges.token, t1);
  });

  test('重建库的命名空间里的 head 同样推进令牌', () async {
    const String dir = '/fushi-data/__fushi_srs_rebuilt__/r1-x';
    for (final String seg in <String>[
      '/fushi-data/__fushi_srs_rebuilt__',
      dir,
    ]) {
      await _send(server, 'MKCOL', seg);
    }
    final int t0 = server.srsChanges.token;
    await _send(server, 'PUT', '$dir/head-1-aaaa.bin', body: <int>[1]);
    expect(server.srsChanges.token, isNot(t0));
  });

  // BUG-4382：写 head 的设备自己的长轮询也被叫醒，空跑一轮（「立即同步」报完「已同步」后同步状态行又走一遍）。
  test('已配对设备自己写的 head：它的长轮询回 own=true，别的设备 / 共享口令回 false', () async {
    await restartWith(
      pairedPeerTokensProvider: () async => <String>{'phone-tok', 'tab-tok'},
    );
    const String dir = '/fushi-data/fushi-srs/p/v2/devices/d';
    await _mkdirs(server, dir);
    final int t0 = server.srsChanges.token;
    expect(
      await _send(
        server,
        'PUT',
        '$dir/head-1-aaaa.bin',
        body: <int>[1],
        password: 'phone-tok',
      ),
      inInclusiveRange(200, 299),
    );
    final int t1 = server.srsChanges.token;
    expect(t1, isNot(t0));
    expect(await _poll(server, t0, password: 'phone-tok'), <String, Object?>{
      'token': t1,
      'own': true,
    });
    expect(await _poll(server, t0, password: 'tab-tok'), <String, Object?>{
      'token': t1,
      'own': false,
    });
    expect((await _poll(server, t0))['own'], false, reason: '共享口令分不出是哪台设备');
    // 共享口令写的 head：认不出写者，谁问都不是 own。
    await _send(server, 'PUT', '$dir/head-2-bbbb.bin', body: <int>[2]);
    expect((await _poll(server, t1, password: 'phone-tok'))['own'], false);
  });

  // `legacy-` 行（v1 / 不带 clientDeviceId 的 v2 配对）：每台设备各一枚 token、可单独吊销。它不到「已配对
  // 设备」信任级（过不了敏感服务门），但认得出是哪一台——归属照样算（BUG-4382 对这类设备同样成立）。
  group('legacy 行凭据仍是一台认得出的设备', () {
    const String dir = '/fushi-data/fushi-srs/p/v2/devices/d';
    final List<(String, String?)> uploads = <(String, String?)>[];
    Future<Map<String, String>> legacyCredentials() async => <String, String>{
      'phone-device-id': 'phone-tok',
      '${kFushiLegacyPeerIdPrefix}aaaa': 'old-phone-tok',
      '${kFushiLegacyPeerIdPrefix}bbbb': 'old-tab-tok',
    };

    setUp(() async {
      uploads.clear();
      await restartWith(
        pairedPeerCredentialsProvider: legacyCredentials,
        onClientUpload: (String path, String? peerToken) =>
            uploads.add((path, peerToken)),
      );
      await _mkdirs(server, dir);
    });

    test(
      '自己写的 head：它的长轮询回 own=true，别的 legacy 行 / 已配对设备 / 共享口令回 false',
      () async {
        final int t0 = server.srsChanges.token;
        expect(
          await _send(
            server,
            'PUT',
            '$dir/head-1-aaaa.bin',
            body: <int>[1],
            password: 'old-phone-tok',
          ),
          inInclusiveRange(200, 299),
        );
        final int t1 = server.srsChanges.token;
        expect(t1, isNot(t0));
        expect(
          await _poll(server, t0, password: 'old-phone-tok'),
          <String, Object?>{'token': t1, 'own': true},
        );
        expect(
          (await _poll(server, t0, password: 'old-tab-tok'))['own'],
          false,
          reason: '另一条 legacy 行是另一台设备：legacy 行不是多台设备共用的',
        );
        expect((await _poll(server, t0, password: 'phone-tok'))['own'], false);
        expect((await _poll(server, t0))['own'], false);
      },
    );

    test('上传回执 onClientUpload 带这台设备的 token；共享口令的上传不带', () async {
      await _send(
        server,
        'PUT',
        '$dir/seg-1.bin',
        body: <int>[1],
        password: 'old-phone-tok',
      );
      await _send(
        server,
        'PUT',
        '$dir/seg-2.bin',
        body: <int>[2],
        password: 'phone-tok',
      );
      await _send(server, 'PUT', '$dir/seg-3.bin', body: <int>[3]);
      expect(uploads, <(String, String?)>[
        ('fushi-data/fushi-srs/p/v2/devices/d/seg-1.bin', 'old-phone-tok'),
        ('fushi-data/fushi-srs/p/v2/devices/d/seg-2.bin', 'phone-tok'),
        ('fushi-data/fushi-srs/p/v2/devices/d/seg-3.bin', null),
      ]);
    });
  });
}
