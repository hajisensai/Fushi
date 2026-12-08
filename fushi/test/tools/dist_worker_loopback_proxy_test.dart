import 'dart:io';

import 'package:test/test.dart';

/// 分布式 worker 上回环连接绕开代理（BUG-5809）。
///
/// 起因：wight-win 的环境里有 `HTTP_PROXY=http://127.0.0.1:7890`、没有 no_proxy。
/// Dart 的 HttpClient 没有自带的回环豁免：发往 127.0.0.1 的请求只要 no_proxy 没写
/// 这个主机，就走 http_proxy。flutter_tester 经 127.0.0.1 上的 WebSocket 连回
/// `flutter test`，于是每个测试文件都加载失败（SocketException errno 1225），准备
/// 卡在「warm native-asset hooks」。worker 上每一步都 source worker_proc.sh，
/// 它把回环名字并进 no_proxy / NO_PROXY。
///
/// 这里按真实机制回放：本进程起一个回环 WebSocket 服务，代理指向一个没人听的端口，
/// 再起一个 Dart 进程像 flutter_tester 那样 `WebSocket.connect('ws://127.0.0.1:<端口>')`。
/// 不经 worker_proc.sh 时必须连不上（对照：证明这个代理环境真的会坏事），经它之后必须
/// 连得上，且原来的 no_proxy 条目保留。
///
/// Windows 上变量名不分大小写（BUG-5975）：Git Bash 会把 `no_proxy` 与 `NO_PROXY`
/// 两个都传给子进程，.NET 的 `ProcessStartInfo.EnvironmentVariables` 是不分大小写的
/// 表，插第二个就抛 ArgumentException。MSBuild 就是这样起 CL.exe 的，于是 CMake 的
/// 编译器检查失败、wight-win 上每个 Windows 构建都死在 configure。所以 Windows 上
/// worker_proc.sh 每个代理变量只留大写一个名字（两种都有时取小写的值）。
String _bash() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
  // <Git>/mingw64/libexec/git-core -> <Git>/bin/bash.exe
  final String root = File(exec).parent.parent.parent.path;
  return '$root/bin/bash.exe';
}

void main() {
  late Directory tmp;
  late HttpServer server;
  late int deadPort;
  late String client;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dist_loopback_proxy_');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest req) async {
      if (WebSocketTransformer.isUpgradeRequest(req)) {
        await (await WebSocketTransformer.upgrade(req)).close();
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
    });
    // A port nobody listens on: the proxy is down, as on wight-win.
    final ServerSocket s = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    deadPort = s.port;
    await s.close();
    client =
        (File('${tmp.path}/client.dart')..writeAsStringSync('''
import 'dart:io';
Future<void> main(List<String> a) async {
  stdout.writeln('no_proxy=\${Platform.environment['no_proxy']}');
  stdout.writeln('NO_PROXY=\${Platform.environment['NO_PROXY']}');
  try {
    final WebSocket ws = await WebSocket.connect('ws://127.0.0.1:\${a[0]}')
        .timeout(const Duration(seconds: 20));
    await ws.close();
    stdout.writeln('connected');
  } catch (e) {
    stdout.writeln('failed: \$e');
    // A connection still pending would keep the process alive.
    exit(1);
  }
  exit(0);
}
'''))
            .path;
  });

  tearDown(() async {
    await server.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  String dart() {
    final String? sdk = Platform.environment['FLUTTER_ROOT'];
    expect(sdk, isNotNull, reason: 'flutter test 会把 FLUTTER_ROOT 传给测试进程');
    return '$sdk/bin/cache/dart-sdk/bin/dart${Platform.isWindows ? '.exe' : ''}';
  }

  // Async: the server above answers on this isolate's event loop, which a
  // Process.runSync would block.
  Future<ProcessResult> connect({required bool viaWorkerProc}) {
    final String proc = File(
      'tool/dist_test/worker_proc.sh',
    ).absolute.path.replaceAll(r'\', '/');
    return Process.run(
      _bash(),
      <String>[
        '-c',
        '${viaWorkerProc ? '. "\$1" && ' : ''}exec "\$2" "\$3" "\$4"',
        '-',
        proc,
        dart(),
        client,
        '${server.port}',
      ],
      environment: <String, String>{
        for (final MapEntry<String, String> e in Platform.environment.entries)
          if (e.key.toLowerCase() != 'no_proxy' &&
              e.key.toLowerCase() != 'http_proxy' &&
              e.key.toLowerCase() != 'https_proxy')
            e.key: e.value,
        'HTTP_PROXY': 'http://127.0.0.1:$deadPort',
        'HTTPS_PROXY': 'http://127.0.0.1:$deadPort',
        'NO_PROXY': 'corp.example',
      },
      includeParentEnvironment: false,
    );
  }

  test('对照：代理挂着、no_proxy 不含回环时，连 127.0.0.1 的 WebSocket 失败', () async {
    final ProcessResult r = await connect(viaWorkerProc: false);
    expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
    expect('${r.stdout}', contains('failed: SocketException'));
  });

  test('source worker_proc.sh 之后：回环直连，原有 no_proxy 条目保留，两种拼写一致', () async {
    final ProcessResult r = await connect(viaWorkerProc: true);
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    expect('${r.stdout}', contains('connected'));
    const String want = 'corp.example,localhost,127.0.0.1,::1,[::1]';
    expect('${r.stdout}', contains('no_proxy=$want\n'));
    expect('${r.stdout}', contains('NO_PROXY=$want\n'));
  });

  test('已含回环名字的列表不重复追加', () {
    final ProcessResult r = Process.runSync(
      _bash(),
      <String>[
        '-c',
        '. "\$1" && echo "\$NO_PROXY"',
        '-',
        File(
          'tool/dist_test/worker_proc.sh',
        ).absolute.path.replaceAll(r'\', '/'),
      ],
      environment: <String, String>{
        'PATH': ?Platform.environment['PATH'],
        'SYSTEMROOT': ?Platform.environment['SYSTEMROOT'],
        'no_proxy': '127.0.0.1,localhost',
      },
      includeParentEnvironment: false,
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect('${r.stdout}'.trim(), '127.0.0.1,localhost,::1,[::1]');
  });

  test('Windows：每个代理变量只留一个名字，.NET 能读环境（MSBuild 起 CL.exe 的同一调用）', () {
    // PowerShell 5.1 跑在 .NET Framework 上，和 BuildTools 的 MSBuild 同一套
    // ProcessStartInfo；属性 getter 的异常会被 PowerShell 吞成 $null，所以显式
    // 调 get_EnvironmentVariables()。
    const String probe =
        r"powershell.exe -NoProfile -Command '(New-Object Diagnostics.ProcessStartInfo cmd).get_EnvironmentVariables().Count' 2>&1; "
        r"echo; env | grep -i -E '^(no|http|https)_proxy=' | sort";
    ProcessResult run({required bool viaWorkerProc}) => Process.runSync(
      _bash(),
      <String>[
        '-c',
        // bash 区分大小写，在这里两种拼写都设上，就是 wight-win 当时的环境。
        'export no_proxy=lower.example NO_PROXY=upper.example '
            'http_proxy=http://lower:1 HTTP_PROXY=http://upper:2; '
            '${viaWorkerProc ? '. "\$1" && ' : ''}$probe',
        '-',
        File(
          'tool/dist_test/worker_proc.sh',
        ).absolute.path.replaceAll(r'\', '/'),
      ],
      environment: <String, String>{
        for (final MapEntry<String, String> e in Platform.environment.entries)
          if (!e.key.toLowerCase().endsWith('_proxy')) e.key: e.value,
      },
      includeParentEnvironment: false,
    );

    final ProcessResult before = run(viaWorkerProc: false);
    expect(
      '${before.stdout}',
      contains('ArgumentException'),
      reason: '对照：两种拼写并存时 .NET 起不了进程\n${before.stdout}${before.stderr}',
    );

    final ProcessResult after = run(viaWorkerProc: true);
    expect(after.exitCode, 0, reason: '${after.stdout}${after.stderr}');
    final String out = '${after.stdout}';
    expect(out, isNot(contains('Exception')), reason: out);
    expect(
      RegExp(r'^\d+$', multiLine: true).hasMatch(out),
      isTrue,
      reason: out,
    );
    final List<String> vars = out
        .split('\n')
        .where((String l) => l.contains('_PROXY=') || l.contains('_proxy='))
        .toList();
    expect(vars, <String>[
      'HTTP_PROXY=http://lower:1',
      'NO_PROXY=lower.example,upper.example,localhost,127.0.0.1,::1,[::1]',
    ]);
  }, skip: Platform.isWindows ? false : '只有 Windows 的变量名不分大小写');
}
