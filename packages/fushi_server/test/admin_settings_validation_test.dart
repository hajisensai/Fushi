import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';

/// `PUT /api/admin/settings` 存下的值必须就是生效的值：配额保存即生效，端口存不进
/// 起不来的值（BUG-6851）。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late File configFile;
  late AdminContext ctx;
  late AdminApi api;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_settings_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    final Directory library = await Directory(p.join(tmp.path, 'lib')).create();
    final ServerConfig config =
        ServerConfig.defaults(dataDir: p.join(tmp.path, 'data')).copyWith(
          adminToken: 'tok',
          uploadQuotaBytes: 4,
          libraries: <LibraryRootConfig>[
            LibraryRootConfig(
              id: 'v',
              path: library.path,
              kind: SourceLibraryKind.video,
            ),
          ],
        );
    await config.save(configFile);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    ctx = AdminContext(
      config: config,
      configFile: configFile,
      paths: paths,
      log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
      db: db,
      identity: identity,
      host: HeadlessHost(
        srsRwkvHttpClient: noNetworkHttpClient,
        config: config,
        paths: paths,
        db: db,
        prefs: prefs,
        identity: identity,
      ),
      startedAt: DateTime.now(),
      environment: const <String, String>{},
    );
    api = AdminApi(ctx);
  });

  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<int> put(String path, String body) async => (await api.handle(
    shelf.Request(
      'PUT',
      Uri.parse('http://localhost/api/admin/$path'),
      body: body,
    ),
  )).statusCode;
  Future<int> settings(Map<String, Object?> body) =>
      put('settings', jsonEncode(body));

  test('改配额保存即生效：调大后立刻能传，调小后立刻拒收', () async {
    expect(await put('upload?library=v&path=a.mkv', '12345'), 413);
    expect(await settings(<String, Object?>{'uploadQuotaBytes': 5}), 200);
    expect(await put('upload?library=v&path=a.mkv', '12345'), 200);
    expect(await settings(<String, Object?>{'uploadQuotaBytes': 4}), 200);
    expect(await put('upload?library=v&path=b.mkv', '1'), 413);
  });

  test('端口 / 配额越界或类型不对：400，内存与文件都不动', () async {
    final String before = await configFile.readAsString();
    for (final Map<String, Object?> body in <Map<String, Object?>>[
      <String, Object?>{'port': 0},
      <String, Object?>{'port': 65536},
      <String, Object?>{'port': -1},
      <String, Object?>{'port': 80.5},
      <String, Object?>{'port': '8080'},
      <String, Object?>{'adminPort': -1},
      <String, Object?>{'adminPort': 70000, 'deviceName': 'nope'},
      <String, Object?>{'uploadQuotaBytes': -1},
    ]) {
      expect(await settings(body), 400, reason: '$body');
      expect(await configFile.readAsString(), before, reason: '$body');
    }
    expect(ctx.config.deviceName, isNot('nope'));
  });

  test('adminPort 0 = 关闭 WebUI、端口上下界：照常存', () async {
    expect(
      await settings(<String, Object?>{'port': 65535, 'adminPort': 0}),
      200,
    );
    final ServerConfig saved = await ServerConfig.load(configFile);
    expect(saved.port, 65535);
    expect(saved.adminPort, 0);
  });

  test('互联端口与 WebUI 端口改成同一个：400、什么都不写；原样回传与关掉 WebUI 不拦', () async {
    final int port = ctx.config.port;
    final int adminPort = ctx.config.adminPort;
    final String before = await configFile.readAsString();
    for (final Map<String, Object?> body in <Map<String, Object?>>[
      <String, Object?>{'port': adminPort},
      <String, Object?>{'adminPort': port},
      <String, Object?>{'port': 40000, 'adminPort': 40000},
    ]) {
      expect(await settings(body), 400, reason: '$body');
      expect(await configFile.readAsString(), before, reason: '$body');
    }
    // 两个对调不算撞。
    expect(
      await settings(<String, Object?>{'port': adminPort, 'adminPort': port}),
      200,
    );
    // 手写成一样的旧配置：改别的项不能被它卡住。
    await ctx.updateConfig(ctx.config.copyWith(port: 40000, adminPort: 40000));
    expect(
      await settings(<String, Object?>{
        'port': 40000,
        'adminPort': 40000,
        'deviceName': 'nas',
      }),
      200,
    );
    expect(await settings(<String, Object?>{'adminPort': 0}), 200);
  });

  test('手写的 port: 0（随机端口）整份回传时原值放行', () async {
    await ctx.updateConfig(ctx.config.copyWith(port: 0));
    expect(
      await settings(<String, Object?>{'port': 0, 'deviceName': 'nas'}),
      200,
    );
    expect((await ServerConfig.load(configFile)).deviceName, 'nas');
  });
}
