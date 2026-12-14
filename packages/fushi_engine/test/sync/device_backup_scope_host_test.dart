// 互联 host 的设备备份命名空间（`fushi-data/__backups__/<设备键>/…`，device_backup_scope.dart）：已配对设备只能
// 写 / 删自己的设备目录，删不了命名空间与它的上级；认不出是哪台设备的凭据在里面什么都不能写；读不限；每台设备的
// 目录有配额，超了 507 且什么都不留下。经真的 HTTP 请求打到 FushiSyncServer。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/sync/device_backup_scope.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

const String _id = '20261125-040000-000-fushi-scheduled';

Future<({int status, List<int> body})> _send(
  FushiSyncServer server,
  String method,
  String path, {
  required String password,
  List<int>? body,
  bool declareLength = true,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$path'),
    );
    req.headers.set(
      'Authorization',
      'Basic ${base64Encode(utf8.encode('fushi:$password'))}',
    );
    if (body != null) {
      if (declareLength) {
        req.contentLength = body.length;
      } else {
        req.headers.chunkedTransferEncoding = true;
      }
      req.add(body);
    }
    final HttpClientResponse res = await req.close();
    final List<int> bytes = <int>[
      for (final List<int> chunk in await res.toList()) ...chunk,
    ];
    return (status: res.statusCode, body: bytes);
  } finally {
    client.close(force: true);
  }
}

void main() {
  late Directory tmp;
  late FushiSyncServer server;
  late String token;
  final String phoneKey = backupDeviceKey('phone-device-id');
  final String tabletKey = backupDeviceKey('tablet-device-id');

  Future<Map<String, String>> credentials() async => <String, String>{
    'phone-device-id': 'phone-tok',
    'tablet-device-id': 'tablet-tok',
    '${kFushiLegacyPeerIdPrefix}aaaa': 'old-phone-tok',
  };

  String ns([String rest = '']) => '/fushi-data/__backups__$rest';
  File onDisk(String rel) =>
      File(p.joinAll(<String>[server.syncDataDir, ...rel.split('/')]));

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('device_backup_scope_');
    token = FushiSyncServer.generateToken();
    server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: token,
      pairedPeerCredentialsProvider: credentials,
      deviceBackupQuotaBytes: 100,
    );
    await server.start();
    for (final String dir in <String>['/fushi-data', ns()]) {
      expect(
        (await _send(server, 'MKCOL', dir, password: 'phone-tok')).status,
        anyOf(201, 405),
      );
    }
  });

  tearDown(() async {
    await server.stop();
    await tmp.delete(recursive: true);
  });

  test('设备键与设备端同一个函数：同步设备 id 的 sha1 前 16 位', () {
    expect(phoneKey, hasLength(16));
    expect(phoneKey, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(backupDeviceKey('phone-device-id'), phoneKey);
    expect(tabletKey, isNot(phoneKey));
  });

  test('写自己的设备目录照常；别的设备、共享口令、legacy 行写 / 删都 403，读不限', () async {
    final String file = ns('/$phoneKey/$_id/backup.zip');
    expect(
      (await _send(
        server,
        'PUT',
        file,
        password: 'phone-tok',
        body: utf8.encode('zip'),
      )).status,
      201,
    );
    for (final String password in <String>[
      'tablet-tok',
      token,
      'old-phone-tok',
    ]) {
      expect(
        (await _send(
          server,
          'PUT',
          file,
          password: password,
          body: utf8.encode('evil'),
        )).status,
        403,
        reason: password,
      );
      expect(
        (await _send(server, 'DELETE', file, password: password)).status,
        403,
      );
      expect(
        (await _send(
          server,
          'DELETE',
          ns('/$phoneKey'),
          password: password,
        )).status,
        403,
      );
      expect(
        (await _send(
          server,
          'MKCOL',
          ns('/$phoneKey/other'),
          password: password,
        )).status,
        403,
      );
    }
    expect(
      onDisk(
        'fushi-data/__backups__/$phoneKey/$_id/backup.zip',
      ).readAsStringSync(),
      'zip',
    );
    final r = await _send(server, 'GET', file, password: 'tablet-tok');
    expect(r.status, 200, reason: '取回别的设备的副本是功能');
    expect(utf8.decode(r.body), 'zip');
    expect(
      (await _send(server, 'DELETE', file, password: 'phone-tok')).status,
      204,
    );
  });

  test('命名空间与它的上级谁都删不了；大小写变体绕不过去', () async {
    for (final String path in <String>[ns(), '/fushi-data', '/']) {
      expect(
        (await _send(server, 'DELETE', path, password: 'phone-tok')).status,
        403,
        reason: path,
      );
    }
    expect(
      (await _send(
        server,
        'PUT',
        ns(),
        password: 'phone-tok',
        body: utf8.encode('x'),
      )).status,
      403,
    );
    for (final String path in <String>[
      '/FUSHI-DATA/__BACKUPS__/$phoneKey/x',
      ns('/${phoneKey.toUpperCase()}/x'),
    ]) {
      expect(
        (await _send(
          server,
          'PUT',
          path,
          password: 'tablet-tok',
          body: utf8.encode('x'),
        )).status,
        403,
        reason: path,
      );
    }
    expect(
      (await _send(
        server,
        'PUT',
        ns('/${phoneKey.toUpperCase()}/x'),
        password: 'phone-tok',
        body: utf8.encode('x'),
      )).status,
      403,
      reason: '目录名只认小写的那一个',
    );
  });

  test('配额：声明的长度超了不读 body；没声明的写到超出那一刻中止；替换已有文件按差额算', () async {
    final String a = ns('/$phoneKey/$_id/a.bin');
    final String b = ns('/$phoneKey/$_id/b.bin');
    expect(
      (await _send(
        server,
        'PUT',
        a,
        password: 'phone-tok',
        body: List<int>.filled(60, 1),
      )).status,
      201,
    );
    expect(
      (await _send(
        server,
        'PUT',
        b,
        password: 'phone-tok',
        body: List<int>.filled(50, 2),
      )).status,
      507,
    );
    expect(
      (await _send(
        server,
        'PUT',
        b,
        password: 'phone-tok',
        body: List<int>.filled(50, 2),
        declareLength: false,
      )).status,
      507,
    );
    expect(
      onDisk('fushi-data/__backups__/$phoneKey/$_id/b.bin').existsSync(),
      isFalse,
    );
    expect(
      Directory(
        p.join(server.syncDataDir, 'fushi-data', '__backups__', phoneKey, _id),
      ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
      <String>['a.bin'],
      reason: '中止的写不留临时文件',
    );
    // 替换 a（60 → 90）：现有 60 不算进去，90 <= 100。
    expect(
      (await _send(
        server,
        'PUT',
        a,
        password: 'phone-tok',
        body: List<int>.filled(90, 3),
      )).status,
      204,
    );
    // 另一台设备有自己的配额。
    expect(
      (await _send(
        server,
        'PUT',
        ns('/$tabletKey/$_id/a.bin'),
        password: 'tablet-tok',
        body: List<int>.filled(90, 4),
      )).status,
      201,
    );
    // 命名空间外不受配额限制。
    expect(
      (await _send(
        server,
        'PUT',
        '/fushi-data/books/big.bin',
        password: 'phone-tok',
        body: List<int>.filled(500, 5),
      )).status,
      201,
    );
  });
}
