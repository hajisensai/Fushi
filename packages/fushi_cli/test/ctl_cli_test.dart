import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'ctl_server_test.dart' show FakeHandler;

void main() {
  late Directory root;
  late String stateDir;
  late StringBuffer out;
  late StringBuffer err;
  final List<CtlServer> servers = <CtlServer>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi_ctl_cli_');
    stateDir = p.join(root.path, 'ctl');
    out = StringBuffer();
    err = StringBuffer();
  });

  tearDown(() async {
    for (final CtlServer server in servers) {
      await server.stop();
    }
    servers.clear();
    await root.delete(recursive: true);
  });

  const List<CtlCommandGroup> testGroups = <CtlCommandGroup>[
    CtlCommandGroup(
      name: 'library',
      summary: '书库',
      commands: <CtlCommandSpec>[
        CtlCommandSpec(name: 'ls', summary: '列出', build: _lsBooks),
        CtlCommandSpec(
          name: 'rm',
          summary: '删除',
          usage: '<key>',
          configure: _configureYes,
          build: _rmBook,
        ),
      ],
    ),
    CtlCommandGroup(
      name: 'hinted',
      summary: '带错误提示的组',
      errorHints: <String, String>{'not_found': '换成终端提示：先 library ls 看看'},
      commands: <CtlCommandSpec>[
        CtlCommandSpec(
          name: 'rm',
          summary: '删除',
          usage: '<key>',
          configure: _configureYes,
          build: _rmBook,
        ),
      ],
    ),
  ];

  Future<int> run(
    List<String> args, {
    CtlProcessStarter? starter,
    Map<String, String> extraEnv = const <String, String>{},
    List<String> installRoots = const <String>[],
  }) => runFushiCli(
    args,
    environment: <String, String>{kCtlDirEnv: stateDir, ...extraEnv},
    // 按宿主平台跑：候选路径用对应平台的 path 上下文拆 cliExecutable，
    // 拿 Windows 路径冒充 linux 会让「CLI 同级目录」这条候选拆错。
    operatingSystem: Platform.operatingSystem,
    cliExecutable: p.join(root.path, 'bin', 'fushi_cli'),
    // 不接触本机真实安装位置（macOS 的 /Applications 不受环境变量控制）。
    appInstallRoots: installRoots,
    out: out,
    err: err,
    starter:
        starter ??
        (String exe, List<String> args) async => fail('不应拉起 app：$exe'),
    pollInterval: const Duration(milliseconds: 20),
    groups: testGroups,
  );

  Future<FakeHandler> startApp({bool initialised = true}) async {
    final FakeHandler handler = FakeHandler()..initialised = initialised;
    final CtlServer server = CtlServer(handler: handler, stateDir: stateDir);
    servers.add(server);
    await server.start();
    return handler;
  }

  Future<String> fakeAppBinary() async {
    final File app = File(
      p.join(root.path, 'bin', Platform.isWindows ? 'fushi.exe' : 'fushi'),
    );
    await app.create(recursive: true);
    return app.path;
  }

  test('BUG-4862：只设 FUSHI_TEST_ROOT 时连 <测试根>/ctl 的实例', () async {
    final String testRoot = p.join(root.path, 'test-root');
    final CtlServer server = CtlServer(
      handler: FakeHandler()..initialised = true,
      stateDir: p.join(testRoot, 'ctl'),
    );
    servers.add(server);
    await server.start();
    final int code = await runFushiCli(
      <String>['--json', '--no-launch', 'status'],
      // 不设 FUSHI_CTL_DIR：漏传 testRoot 时会回落平台默认目录（安装版）。
      environment: <String, String>{
        'FUSHI_TEST_ROOT': testRoot,
        'LOCALAPPDATA': p.join(root.path, 'platform-default'),
        'HOME': p.join(root.path, 'platform-default'),
        'XDG_STATE_HOME': p.join(root.path, 'platform-default'),
      },
      operatingSystem: Platform.operatingSystem,
      cliExecutable: p.join(root.path, 'bin', 'fushi_cli'),
      appInstallRoots: const <String>[],
      out: out,
      err: err,
      starter: (String exe, List<String> args) async => fail('不应拉起 app：$exe'),
      pollInterval: const Duration(milliseconds: 20),
      groups: testGroups,
    );
    expect(code, kExitOk, reason: err.toString());
    expect(
      (jsonDecode(out.toString().trim()) as Map<String, Object?>)['running'],
      isTrue,
    );
  });

  test('status：没在运行 → 69，且不拉起 app', () async {
    expect(await run(<String>['status', '--json']), kExitUnavailable);
    expect(jsonDecode(out.toString().trim()), <String, Object?>{
      'running': false,
    });
  });

  test('status：在运行 → JSON 带 pid 与就绪状态', () async {
    await startApp();
    expect(await run(<String>['--json', 'status']), kExitOk);
    final Map<String, Object?> json =
        jsonDecode(out.toString().trim()) as Map<String, Object?>;
    expect(json['running'], isTrue);
    expect(json['pid'], 4242);
    expect(json['initialised'], isTrue);
  });

  test('残留的发现文件（端口没人听）按未运行处理', () async {
    await writeCtlEndpoint(
      stateDir,
      CtlEndpoint(port: await _closedPort(), token: 't', pid: 1, startedAt: 0),
    );
    expect(
      await run(<String>['status']),
      kExitUnavailable,
      reason: err.toString(),
    );
  });

  test('残留发现文件的端口被别的服务复用（回 JSON 4xx）→ 按未运行处理', () async {
    // 同机别的 HTTP 服务（如 fushi_server 管理接口）恰好拿到了旧端口：
    // 它对 status 回的是自己的错误码，不是本 app 的应答，不能当成命令失败。
    final HttpServer foreign = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => foreign.close(force: true));
    foreign.listen((HttpRequest request) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(<String, Object?>{'error': 'not_found'}))
        ..close();
    });
    await writeCtlEndpoint(
      stateDir,
      CtlEndpoint(port: foreign.port, token: 't', pid: 1, startedAt: 0),
    );
    expect(
      await run(<String>['status']),
      kExitUnavailable,
      reason: err.toString(),
    );
  });

  test('open：相对路径在 CLI 侧转成绝对路径', () async {
    final FakeHandler handler = await startApp();
    expect(await run(<String>['open', 'clips/a.mkv']), kExitOk);
    expect(handler.opened.single, p.normalize(p.absolute('clips/a.mkv')));
  });

  test('open：URL 原样转交', () async {
    final FakeHandler handler = await startApp();
    await run(<String>['open', 'fushi://lookup?word=x']);
    expect(handler.opened.single, 'fushi://lookup?word=x');
  });

  test('open：app 拒绝 → 退出码 1 并说明原因', () async {
    await startApp();
    expect(await run(<String>['open', '/x/a.txt']), kExitFailure);
    expect(err.toString(), contains('unsupported'));
  });

  test('lookup：多个参数拼成一个词', () async {
    final FakeHandler handler = await startApp();
    expect(await run(<String>['lookup', 'hello', 'world']), kExitOk);
    expect(handler.lookups, <String>['hello world']);
  });

  test('app 没在运行 → 自动拉起并等初始化完成再执行', () async {
    final String app = await fakeAppBinary();
    final List<String> launched = <String>[];
    FakeHandler? handler;
    final int code = await run(
      <String>['lookup', '猫'],
      starter: (String exe, List<String> args) async {
        launched.add(exe);
        // 模拟真实 app：先开控制通道（初始化中），过一会儿才就绪。
        unawaited(() async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          handler = await startApp(initialised: false);
          await Future<void>.delayed(const Duration(milliseconds: 100));
          handler!.initialised = true;
        }());
      },
    );
    expect(code, kExitOk, reason: err.toString());
    expect(launched, <String>[app]);
    expect(handler!.lookups, <String>['猫']);
  });

  test('--no-launch：没在运行就失败，不拉起', () async {
    await fakeAppBinary();
    expect(await run(<String>['--no-launch', 'lookup', '猫']), kExitUnavailable);
  });

  test('找不到 app → 69', () async {
    expect(await run(<String>['lookup', '猫']), kExitUnavailable);
    expect(err.toString(), contains(kFushiAppEnv));
  });

  test('已安装的 app 只在注入的安装根里找：默认位置放了假 app 也不碰', () async {
    // 每个平台默认安装位置的形状都摆一份（HOME / LOCALAPPDATA 指进临时目录）。
    final Directory home = Directory(p.join(root.path, 'home'));
    final Map<String, String> env = <String, String>{
      'HOME': home.path,
      'LOCALAPPDATA': home.path,
    };
    await Directory(
      p.join(home.path, 'Applications', 'fushi.app'),
    ).create(recursive: true);
    await File(p.join(home.path, 'Fushi', 'fushi.exe')).create(recursive: true);
    expect(await run(<String>['lookup', '猫'], extraEnv: env), kExitUnavailable);
    expect(err.toString(), contains(kFushiAppEnv));

    // 同一套查找换成注入的安装根就能找到，证明上面不是「查找根本没跑」。
    final Directory installed = Directory(p.join(root.path, 'installed'));
    final String app = p.join(
      installed.path,
      switch (Platform.operatingSystem) {
        'windows' => 'fushi.exe',
        'macos' => 'fushi.app',
        _ => 'fushi',
      },
    );
    final bool isBundle = app.endsWith('.app');
    if (isBundle) {
      await Directory(app).create(recursive: true);
    } else {
      await File(app).create(recursive: true);
    }
    final List<String> launched = <String>[];
    await run(
      <String>['--timeout', '1', 'start'],
      extraEnv: env,
      installRoots: <String>[installed.path],
      starter: (String exe, List<String> args) async =>
          launched.addAll(<String>[exe, ...args]),
    );
    expect(launched, isBundle ? <String>['open', app] : <String>[app]);
  });

  test('拉起后一直等不到控制通道 → 超时 75', () async {
    await fakeAppBinary();
    final int code = await run(<String>[
      '--timeout',
      '1',
      'start',
    ], starter: (String exe, List<String> args) async {});
    expect(code, kExitTempFail);
    expect(err.toString(), contains('超时'));
  });

  test('quit：没在运行也算成功', () async {
    expect(await run(<String>['quit']), kExitOk);
  });

  test('quit：转交给 app', () async {
    final FakeHandler handler = await startApp();
    expect(await run(<String>['quit']), kExitOk);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(handler.quits, 1);
  });

  test('域命令：按命令表拼请求并输出 JSON', () async {
    await startApp();
    expect(await run(<String>['--json', 'library', 'ls']), kExitOk);
    expect(jsonDecode(out.toString().trim()), <String, Object?>{
      'books': <Object?>[
        <String, Object?>{'key': 'a/1', 'title': '猫の本'},
      ],
    });
  });

  test('域命令：app 回 404 → 退出码 1 并带原因', () async {
    await startApp();
    expect(await run(<String>['library', 'rm', 'zzz', '--yes']), kExitFailure);
    expect(err.toString(), contains('没有这本书'));
  });

  test('域命令：命中组的错误提示 → 终端先显示提示、下一行仍带原始消息，退出码按短码', () async {
    await startApp();
    expect(await run(<String>['hinted', 'rm', 'zzz', '--yes']), kExitFailure);
    expect(err.toString(), contains('换成终端提示'));
    expect(err.toString(), contains('没有这本书'));
    expect(
      err.toString().indexOf('换成终端提示'),
      lessThan(err.toString().indexOf('没有这本书')),
    );
  });

  test('域命令：缺位置参数 → 64，且不拉起 app', () async {
    expect(await run(<String>['library', 'rm']), kExitUsage);
    expect(err.toString(), contains('<key>'));
  });

  test('域命令：只给域名 → 列出子命令', () async {
    expect(await run(<String>['library', '--help']), kExitOk);
    expect(out.toString(), contains('rm <key>'));
  });

  test('参数解析失败带 --json：stdout 也有 {ok:false,exitCode:64}', () async {
    expect(await run(<String>['--json', '--no-such-flag']), kExitUsage);
    expect(jsonDecode(out.toString()), containsPair('exitCode', kExitUsage));
    expect(err.toString(), contains('no-such-flag'));
  });

  test('参数解析失败不带 --json：stdout 为空', () async {
    expect(await run(<String>['--no-such-flag']), kExitUsage);
    expect(out.toString(), isEmpty);
  });

  test('没有命令 → 用法错误', () async {
    expect(await run(const <String>[]), kExitUsage);
  });

  test('mcp：没给配对令牌 → 64，且不拉起 app、stdout 不写东西', () async {
    expect(await run(const <String>['mcp']), kExitUsage);
    expect('$out', isEmpty);
    expect('$err', contains(kMcpTokenEnv));
  });
}

CtlRequestSpec _lsBooks(CtlCommandContext c) =>
    const CtlRequestSpec.get('/api/admin/library/books');

void _configureYes(ArgParser parser) => parser.addFlag('yes', negatable: false);

CtlRequestSpec _rmBook(CtlCommandContext c) => CtlRequestSpec.delete(
  '/api/admin/library/books/${Uri.encodeComponent(c.positional(0, 'key'))}',
);

/// 拿一个此刻没人监听的端口。
Future<int> _closedPort() async {
  final ServerSocket socket = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = socket.port;
  await socket.close();
  return port;
}
