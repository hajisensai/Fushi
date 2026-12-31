/// 命令行的 JSON 输出、退出码与报错（BUG-6842）：总入口对环境错误的兜底、`scan` 的刮削失败、
/// `init --port`。各模块自己的几处在各自的测试文件里。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_net_trust/testing.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/commands/cli_environment_error.dart';
import 'package:fushi_server/src/commands/sync_commands.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';

void main() {
  late CommandHarness h;
  late _Sink out;
  late _Sink err;
  setUp(() async {
    h = await CommandHarness.create();
    out = _Sink();
    err = _Sink();
  });
  tearDown(() => h.dispose());

  Future<int> cli(List<String> args) => IOOverrides.runZoned(
    () => runFushiServerCli(<String>['-c', h.configFile.path, ...args]),
    stdout: () => out,
    stderr: () => err,
  );

  group('sync pull：对端中途断开', () {
    late ServerSocket server;
    late String reply;
    setUp(() async {
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((Socket s) {
        s.listen((List<int> _) async {
          s.write(reply);
          await s.flush();
          s.destroy();
        }, onError: (Object _) {});
      });
      await SyncPeerCredentialStore.under(
        Directory(p.join(h.dataDir, 'support')),
      ).upsert(
        SyncPeerCredential(
          url: 'http://127.0.0.1:${server.port}',
          token: 'tok',
          fingerprint: null,
          pairedAt: 1,
        ),
      );
    });
    tearDown(() => server.close());

    Future<int> pull(List<String> more) => cli(<String>[
      'sync',
      'pull',
      'http://127.0.0.1:${server.port}',
      '--allow-http',
      ...more,
    ]);

    const String half =
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
        'Content-Length: 500\r\n\r\n{"studySeg';

    test('69、stdout 一份失败文档；堆栈只在 --verbose 时有', () async {
      reply = half;
      expect(await pull(<String>['--json']), kExitUnavailable, reason: '$err');
      final Map<String, Object?> doc =
          jsonDecode('$out') as Map<String, Object?>;
      expect(doc['ok'], isFalse);
      expect(doc['exitCode'], kExitUnavailable);
      expect('$err', contains('${doc['error']}'));
      expect('$err', isNot(contains('.dart:')));

      err.buffer.clear();
      expect(await pull(<String>['--verbose']), kExitUnavailable);
      expect('$err', contains('.dart:'));
    });

    test('没写长度的响应断开：半截 JSON 报 76，不崩', () async {
      reply =
          'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
          'Connection: close\r\n\r\n{"studySeg';
      expect(await pull(<String>['--json']), kExitProtocol, reason: '$err');
      expect((jsonDecode('$out') as Map<String, Object?>)['ok'], isFalse);
    });
  });

  test('文件读写失败：1 并点名文件；报错里不带地址的查询串', () async {
    // support/ 的位置被一个普通文件占着：锁得上数据目录，建目录才失败。
    final File taken = File(p.join(h.dataDir, 'support'));
    taken.parent.createSync(recursive: true);
    taken.writeAsStringSync('x');
    expect(await cli(<String>['dict', 'ls', '--json']), kExitFailure);
    expect(
      '${(jsonDecode('$out') as Map<String, Object?>)['error']}',
      contains(taken.path),
    );
    final ({ExitCode code, String message}) http = describeCliEnvironmentError(
      HttpException(
        'Connection closed',
        uri: Uri.parse('https://api.example.org/x?api_key=SECRET'),
      ),
    )!;
    expect(http.code, kExitUnavailable);
    expect(http.message, contains('api.example.org'));
    expect(http.message, isNot(contains('SECRET')));
  });

  test('程序自己的错误不翻成「失败」：认不出的一律不收', () {
    for (final Object bug in <Object>[
      StateError('x'),
      TypeError(),
      ArgumentError('x'),
      const FormatException('x'),
      Exception('x'),
    ]) {
      expect(describeCliEnvironmentError(bug), isNull, reason: '$bug');
    }
  });

  group('scan', () {
    test('刮削整体失败：扫描成了也退 11；关掉刮削是 0', () async {
      final Directory lib = Directory(p.join(h.tmp.path, 'lib', 'Frieren'))
        ..createSync(recursive: true);
      File(
        p.join(lib.path, '[Grp] Frieren - 01 [1080p].mkv'),
      ).writeAsStringSync('x');
      await ServerConfig.defaults(dataDir: h.dataDir)
          .copyWith(
            libraries: <LibraryRootConfig>[
              LibraryRootConfig(
                id: 'anime',
                path: lib.parent.path,
                kind: SourceLibraryKind.video,
              ),
            ],
          )
          .save(h.configFile);
      // 断网：每个出站连接都立刻失败，不碰真网络。
      Future<int> offline(List<String> args) =>
          HttpOverrides.runWithHttpOverrides(() => cli(args), _Offline());
      expect(await offline(<String>['scan']), kExitPartial, reason: '$out$err');
      expect(await offline(<String>['scan', '--no-scrape']), kExitOk);
    });

    test('退出码只看整轮没做成的刮削', () {
      ScanSummary scanned({int handled = 1, int errors = 0}) => ScanSummary()
        ..videosAdded = handled
        ..errors.addAll(List<String>.filled(errors, 'x'));
      VideoScrapeSweepRound round(VideoScrapeSweepStatus status) =>
          VideoScrapeSweepRound(status: status, error: 'x');
      expect(scanExitCode(scanned(), null), kExitOk);
      expect(
        scanExitCode(scanned(), round(VideoScrapeSweepStatus.nothingToDo)),
        kExitOk,
      );
      for (final VideoScrapeSweepStatus s in <VideoScrapeSweepStatus>[
        VideoScrapeSweepStatus.failed,
        VideoScrapeSweepStatus.cancelled,
      ]) {
        expect(scanExitCode(scanned(), round(s)), kExitPartial);
        expect(scanExitCode(scanned(handled: 0), round(s)), kExitFailure);
      }
      expect(scanExitCode(scanned(errors: 1), null), kExitPartial);
    });
  });

  test('ctl logs -f --json：连上之前就失败的也只占一行', () async {
    Future<void> expectOneLine(int code, List<String> args) async {
      out.buffer.clear();
      expect(
        await cli(<String>['ctl', 'logs', '-f', '--json', ...args]),
        code,
        reason: '$args',
      );
      final Object? doc = jsonDecode('$out'.trim().split('\n').first);
      expect((doc! as Map<String, Object?>)['exitCode'], code);
      expect('$out'.trim(), isNot(contains('\n')), reason: '$args');
    }

    await expectOneLine(kExitUnavailable, <String>[]); // 还没起过 serve
    await expectOneLine(kExitUsage, <String>['--no-such-option']);
    h.configFile.writeAsStringSync('port: [');
    await expectOneLine(kExitDataError, <String>[]);
    h.configFile.deleteSync();
    await expectOneLine(kExitNoInput, <String>[]);
  });

  test('init --port 写错：64，不写配置；写对照用', () async {
    final CommandHarness bare = await CommandHarness.create(withConfig: false);
    addTearDown(bare.dispose);
    Future<int> init(String port) => runFushiServerCli(<String>[
      '-c',
      bare.configFile.path,
      'init',
      '--port',
      port,
    ]);
    for (final String bad in <String>['abc', '', '0', '-1', '65536', '80.5']) {
      expect(await init(bad), kExitUsage, reason: bad);
      expect(bare.configFile.existsSync(), isFalse, reason: bad);
    }
    expect(await init('65535'), kExitOk);
    expect((await ServerConfig.load(bare.configFile)).port, 65535);
  });
}

class _Offline extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final HttpClient client = super.createHttpClient(context);
    connectOnlyTo(client, () => throw const SocketException('offline'));
    return client;
  }
}

class _Sink implements Stdout {
  final StringBuffer buffer = StringBuffer();

  @override
  void write(Object? object) => buffer.write(object);

  @override
  void writeln([Object? object = '']) => buffer.writeln(object);

  @override
  String toString() => '$buffer';

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
