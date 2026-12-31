// BUG-6859：未配对的设备自报的名字不能改写管理员的终端。两道：入口剥掉控制字符并限长；
// 终端输出统一过滤——升级前已经存进库里的旧名字也走这一道。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/interconnect_extension_tokens.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';
import 'support/fake_rwkv.dart';

/// 清屏 + 改标题 + 伪造一行 + 8 位 CSI + 反转显示方向。
const String kEvil =
    '\u001b[2J\u001b]0;pwned\u0007Phone\r\n  admin-pc  [paired]\u009b31m\u202eX';

final RegExp _terminalControl = RegExp(
  r'[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u202a-\u202e]',
);

class _Capture implements Stdout {
  final StringBuffer text = StringBuffer();

  @override
  void write(Object? object) => text.write(object);

  @override
  void writeln([Object? object = '']) => text.writeln(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('入口（配对 v2）：剥掉控制字符、限长；剥完是空的当没报名字', () async {
    final Directory tmp = await Directory.systemTemp.createTemp('fushi_name_');
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final HttpClient client = HttpClient();
    HeadlessHost? host;
    addTearDown(() async {
      client.close(force: true);
      await host?.stop();
      await db.close();
      await tmp.delete(recursive: true);
    });
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'tok', port: 0, bind: '127.0.0.1', tls: false);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: await ServerIdentity.loadOrCreate(prefs),
    );
    await host.start();

    Future<String?> pendingNameFor(Object? name) async {
      final HttpClientRequest req = await client.postUrl(
        Uri.parse('http://127.0.0.1:${host!.port}/api/pair/v2'),
      );
      req.headers.contentType = ContentType.json;
      req.write(
        jsonEncode(<String, Object?>{'name': name, 'clientNonce': 'cn'}),
      );
      final HttpClientResponse resp = await req.close();
      expect(resp.statusCode, 200);
      await resp.drain<void>();
      return host!.pendingPairings.last.deviceName;
    }

    final String cleaned = (await pendingNameFor(kEvil))!;
    expect(cleaned, isNot(contains(_terminalControl)));
    expect(cleaned, isNot(contains('\n')));
    expect(cleaned, contains('Phone'));
    // 按码点限长，不会切坏代理对。
    expect(await pendingNameFor('📱' * 500), '📱' * 64);
    expect(await pendingNameFor('\u001b\u0007\n'), isNull);
    expect(await pendingNameFor('Fushi · 書斎の Mac'), 'Fushi · 書斎の Mac');
  });

  /// 升级前就存进库 / 旧服务端回过来的名字：终端上没有控制字符，一台设备只占一行。
  void expectOneSafeLine(String output) {
    expect(output, isNot(contains(_terminalControl)));
    final List<String> lines = <String>[
      for (final String l in const LineSplitter().convert(output))
        if (l.contains('Phone') || l.contains('admin-pc')) l,
    ];
    expect(lines, hasLength(1), reason: output);
  }

  test('fushi_server pair ls：库里的旧名字不带控制字符、只占一行', () async {
    final CommandHarness h = await CommandHarness.create();
    addTearDown(h.dispose);
    await Directory(p.join(h.dataDir, 'support')).create(recursive: true);
    final FushiDatabase db = h.openDb();
    await db.upsertPairedPeer(
      FushiPairedPeersCompanion.insert(
        peerId: 'peer-1',
        token: 'tok',
        deviceName: const Value<String?>(kEvil),
        pairedAtMs: 1,
      ),
    );
    await db.close();

    final _Capture out = _Capture();
    final int code = await IOOverrides.runZoned(
      () => runFushiServerCli(<String>['-c', h.configFile.path, 'pair', 'ls']),
      stdout: () => out,
    );
    expect(code, 0);
    expect(out.text.toString(), contains('peer-1'));
    expectOneSafeLine(out.text.toString());
  });

  test('fushi_server pair ls：签给浏览器扩展的那一行标出来，设备的不标', () async {
    final CommandHarness h = await CommandHarness.create();
    addTearDown(h.dispose);
    await Directory(p.join(h.dataDir, 'support')).create(recursive: true);
    final FushiDatabase db = h.openDb();
    await db.upsertPairedPeer(
      FushiPairedPeersCompanion.insert(
        peerId: 'peer-1',
        token: 'tok',
        pairedAtMs: 1,
      ),
    );
    final String token = (await insertBrowserExtensionToken(
      db,
      name: 'Chrome',
      now: DateTime.now(),
    )).token;
    final List<String> stored = <String>[
      for (final FushiPairedPeerRow row in await db.getPairedPeers()) row.token,
    ];
    await db.close();
    final _Capture out = _Capture();
    final int code = await IOOverrides.runZoned(
      () => runFushiServerCli(<String>['-c', h.configFile.path, 'pair', 'ls']),
      stdout: () => out,
    );
    expect(code, 0);
    final List<String> lines = const LineSplitter().convert('${out.text}');
    final RegExp mark = RegExp(r'\[(浏览器扩展|browser extension)\]');
    expect(
      lines.singleWhere((String l) => l.contains('legacy-extension-')),
      contains(mark),
    );
    expect(
      lines.singleWhere((String l) => l.contains('peer-1')),
      isNot(contains(mark)),
    );
    for (final String secret in <String>[token, ...stored]) {
      if (secret == 'tok') continue; // 设备行的假口令，短到会撞上普通单词。
      expect('${out.text}', isNot(contains(secret)));
    }
  });

  group('ctl', () {
    late HttpServer server;
    late AdminClient client;
    Object? body;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest r) async {
        r.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(body));
        await r.response.close();
      });
      client = AdminClient(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        token: 't',
      );
    });

    tearDown(() async {
      client.close();
      await server.close(force: true);
    });

    Future<String> ctl(List<String> args) async {
      final StringBuffer out = StringBuffer();
      expect(
        await runCtlAction(
          client,
          buildCtlParser().parse(args),
          out: out,
          err: StringBuffer(),
        ),
        0,
      );
      return out.toString();
    }

    test('pairing ls：待确认与已配对两处；--json 仍是原名', () async {
      body = <String, Object?>{
        'pending': <String, Object?>{
          'pin': '123456',
          'deviceName': kEvil,
          'remoteAddress': '203.0.113.1',
        },
        'peers': <Object?>[],
      };
      expectOneSafeLine(await ctl(<String>['pairing', 'ls']));
      body = <String, Object?>{
        'peers': <Object?>[
          <String, Object?>{'peerId': 'peer-1', 'deviceName': kEvil},
        ],
      };
      expectOneSafeLine(await ctl(<String>['pairing', 'ls']));
      final Object? json = jsonDecode(
        await ctl(<String>['pairing', 'ls', '--json']),
      );
      expect(((json! as Map)['peers'] as List).single['deviceName'], kEvil);
    });

    test('logs 这类原样输出的命令也经同一个出口：控制字符没了，换行与制表留着', () async {
      body = <String, Object?>{
        'lines': <String>['a\tb \u001b[31mred\u009b0m', 'second'],
      };
      expect(await ctl(<String>['logs']), 'a\tb [31mred0m\nsecond\n');
    });
  });

  test('CommandIo：err 留着回车（进度行原地刷新），out 只留换行前的回车', () {
    final StringBuffer out = StringBuffer();
    final StringBuffer err = StringBuffer();
    final CommandIo io = CommandIo(out: out, err: err);
    io.err.write('\r50%\u001b[K');
    io.out
      ..write('a\r\nb\rc')
      ..writeAll(<Object?>['x\u0007', 1], ',')
      ..writeCharCode(0x1b);
    expect(err.toString(), '\r50%[K');
    expect(out.toString(), 'a\r\nbcx,1');
  });
}
