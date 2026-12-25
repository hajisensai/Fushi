// These cases require the real packaged CLI, including its sqlite3 asset.
// Keep the compilation scoped to this suite. No cross-run cache or shared
// mutable data directory, even when test order is randomized.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:fushi_cli/cli_output.dart' show kExitUnavailable;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show kFushiDictsLibEnv;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/commands/import_commands.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/serve_stop_deadline.dart';
import 'package:fushi_server/src/server_data_lock.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';
import 'support/built_cli.dart';
import 'support/poll_until.dart';

void main() {
  late Directory build;
  setUpAll(() {
    build = Directory.systemTemp.createTempSync('server_cli_build_');
    addTearDown(() => build.delete(recursive: true));
  });
  // Lazily use the first test's existing ten-minute compilation budget.
  late final Future<Directory> template = buildFushiServerCli(build.path);
  Future<CommandHarness> harness({bool withConfig = true}) async {
    final CommandHarness h = await CommandHarness.create(
      withConfig: withConfig,
    );
    addTearDown(h.dispose);
    return h;
  }

  Future<CommandHarness> dictHarness() async {
    final CommandHarness h = await harness(withConfig: false);
    final File config = h.configFile;
    expect(
      await runFushiServerCli(<String>[
        '-c',
        config.path,
        'init',
        '--data-dir',
        h.dataDir,
      ]),
      0,
    );
    return h;
  }

  // --json redirects file descriptor 1 for the whole POSIX process. Never
  // redirect the test runner: concurrent suites need its JSON event stream.
  Future<ProcessResult> dict(CommandHarness h, String exe, List<String> args) =>
      Process.run(exe, <String>[
        '-c',
        h.configFile.path,
        'dict',
        ...args,
      ], stdoutEncoding: utf8);

  test('dict ls --json：空库输出 []；dict rm 不存在的词典 → 1', () async {
    final CommandHarness h = await dictHarness();
    final String exe = await installFushiServerCli(
      await template,
      p.join(h.tmp.path, 'cli'),
    );
    final ProcessResult out = await dict(h, exe, <String>['ls', '--json']);
    expect(out.exitCode, 0, reason: '${out.stderr}');
    expect(jsonDecode(out.stdout as String), <Object>[]);
    expect((await dict(h, exe, <String>['rm', 'Nope', '--yes'])).exitCode, 1);
  }, timeout: const Timeout(Duration(minutes: 10)));

  // libfushidicts_ffi 是硬依赖（登记表 host_test_lib）：缺库这条直接失败，不 skip。
  test('端到端：dict add 真导入 → dict ls 列出 → dict rm 删除', () async {
    final CommandHarness h = await dictHarness();
    final String exe = await installFushiServerCli(
      await template,
      p.join(h.tmp.path, 'cli'),
    );
    final Directory tmp = h.tmp;
    final File zip = File(p.join(tmp.path, 'cli.zip'));
    final Archive archive = Archive();
    void add(String name, Object json) {
      final List<int> bytes = utf8.encode(jsonEncode(json));
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    add('index.json', <String, Object>{
      'title': 'CliDict',
      'revision': '1',
      'sourceLanguage': 'ja',
      'format': 3,
    });
    add('term_bank_1.json', <Object>[
      <Object>[
        '食べる',
        'たべる',
        'v1',
        'v1',
        100,
        <String>['to eat'],
        1,
        '',
      ],
    ]);
    zip.writeAsBytesSync(ZipEncoder().encode(archive)!);

    final ProcessResult added = await dict(h, exe, <String>[
      'add',
      zip.path,
      '--json',
    ]);
    expect(added.exitCode, 0, reason: '${added.stderr}');
    final Map<String, dynamic> outcome =
        jsonDecode(added.stdout as String) as Map<String, dynamic>;
    expect(outcome['name'], 'CliDict');
    expect(outcome['termCount'], 1);
    final ProcessResult listed = await dict(h, exe, <String>['ls', '--json']);
    expect(listed.exitCode, 0, reason: '${listed.stderr}');
    final List<dynamic> rows =
        jsonDecode(listed.stdout as String) as List<dynamic>;
    expect(rows.single, containsPair('name', 'CliDict'));
    expect(rows.single, containsPair('present', true));
    expect(rows.single, containsPair('language', 'ja'));
    expect(
      (await dict(h, exe, <String>['rm', 'CliDict', '--yes'])).exitCode,
      0,
    );
    final ProcessResult after = await dict(h, exe, <String>['ls', '--json']);
    expect(after.exitCode, 0, reason: '${after.stderr}');
    expect(jsonDecode(after.stdout as String), <Object>[]);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('缺词典原生库：dict add 经 CLI 总出口退 69，stderr 点名库与修法（不导入）', () async {
    final CommandHarness h = await dictHarness();
    final Directory tmp = h.tmp;
    final File config = h.configFile;
    // FUSHI_DICTS_LIB 是进程环境，测试进程里改不了：起一个子进程跑真正的 CLI 入口。子进程用
    // `dart build cli` 的产物（见 built_cli.dart：JIT 子进程的 sqlite3 映射来自共享的
    // `.dart_tool/native_assets.yaml`，会指向已删除的临时目录，开库先 255 退出、到不了词典库），
    // 且不往 bundle/lib 拷 prebuilt：唯一加载器（NativeLibraryLoader）的候选只剩环境变量与随包
    // 位置与裸名（AOT 产物不是测试宿主也不是调试构建，不往仓库里找 prebuilt），每个候选都加载不了。
    final String exe = await installFushiServerCli(
      await template,
      p.join(tmp.path, 'cli'),
      bundlePrebuiltNativeLibs: false,
    );
    final File zip = File(p.join(tmp.path, 'any.zip'))
      ..writeAsBytesSync(ZipEncoder().encode(Archive())!);
    final String missing = p.join(tmp.path, 'no_such_fushidicts_ffi.dll');
    final ProcessResult r = await Process.run(
      exe,
      <String>['-c', config.path, 'dict', 'add', zip.path],
      workingDirectory: tmp.path,
      environment: <String, String>{kFushiDictsLibEnv: missing},
    );
    final String err = '${r.stderr}';
    expect(r.exitCode, kExitUnavailable, reason: err);
    expect(err, contains(missing));
    expect(err, contains(kFushiDictsLibEnv));
    expect(err, isNot(contains('Importing')));
    expect(err, isNot(contains('导入 ')));
  }, timeout: const Timeout(Duration(minutes: 10)));

  test(
    'audiobook align --json：真进程 stdout 可被 jsonDecode，匹配日志在 stderr',
    () async {
      final CommandHarness h = await harness();
      final String epub = p.join(h.tmp.path, 'book.epub');
      writeTestEpub(epub, 'Neko', body: '吾輩は猫である。名前はまだ無い。');
      expect(
        await h.run(ImportCommands(), <String>['import', 'epub', epub]),
        0,
        reason: '${h.err}',
      );
      final FushiDatabase db = h.openDb();
      final String bookKey;
      try {
        bookKey = (await db.getAllEpubBooks()).single.bookKey;
      } finally {
        await db.close();
      }
      final Directory audio = Directory(p.join(h.tmp.path, 'audio'))
        ..createSync(recursive: true);
      File(p.join(audio.path, '01.mp3')).writeAsStringSync('fake audio');
      File(p.join(audio.path, 'book.srt')).writeAsStringSync(
        '1\n00:00:00,000 --> 00:00:02,000\n吾輩は猫である。\n\n'
        '2\n00:00:02,000 --> 00:00:04,000\n名前はまだ無い。\n',
      );

      // 真进程用 `dart build cli` 的产物，不用 `dart run`：JIT 子进程的 sqlite3 映射来自共享的
      // `.dart_tool/native_assets.yaml`，跑完还会删掉它指向的临时目录，同包其他 JIT 子进程
      // 随后开库失败（见 support/built_cli.dart）。
      final String exe = await installFushiServerCli(
        await template,
        p.join(h.tmp.path, 'cli'),
      );
      final ProcessResult r = await Process.run(exe, <String>[
        '-c',
        h.configFile.path,
        'audiobook',
        'align',
        bookKey,
        '--audio',
        audio.path,
        '--json',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final Object? json = jsonDecode(r.stdout as String);
      expect(json, isA<Map<String, Object?>>(), reason: 'stdout=${r.stdout}');
      expect((json! as Map<String, Object?>)['cueCount'], 2);
      // 证明诊断确实发生过、只是去了 stderr（而不是恰好没打印）。
      expect(r.stderr as String, contains('[sentenceAudioHighlight]'));
    },
    skip: (Platform.isLinux || Platform.isMacOS) ? false : 'fd 级隔离只在 POSIX 上做',
    timeout: const Timeout(Duration(minutes: 10)),
  );

  test('真 serve 进程：运行中离线命令与第二个 serve 都 75，停掉后恢复', () async {
    final CommandHarness h = await harness();
    List<String> cli(List<String> args) => <String>[
      '-c',
      h.configFile.path,
      ...args,
    ];
    // 端口 0 / 关 WebUI：不和本机别的服务抢端口。
    final String yaml = h.configFile.readAsStringSync();
    h.configFile.writeAsStringSync(
      yaml
          .replaceFirst(RegExp(r'^port: .*$', multiLine: true), 'port: 0')
          .replaceFirst(
            RegExp(r'^admin_port: .*$', multiLine: true),
            'admin_port: 0',
          ),
    );
    // 跑 `dart build cli` 的产物而不是 `dart run`：测试进程可能已加载
    // `.dart_tool/lib/sqlite3.dll`，`dart run` 要覆盖它，Windows 上必失败（见 built_cli.dart）。
    final String exe = await installFushiServerCli(
      await template,
      p.join(h.tmp.path, 'cli'),
    );
    final Process serve = await Process.start(
      exe,
      cli(<String>['serve', '--no-scan']),
    );
    addTearDown(() async {
      serve.kill();
      await serve.exitCode;
    });
    final Completer<void> started = Completer<void>();
    final StringBuffer err = StringBuffer();
    serve.stdout.transform(utf8.decoder).listen((String chunk) {
      if (chunk.contains('fushi_server started') && !started.isCompleted) {
        started.complete();
      }
    });
    serve.stderr.transform(utf8.decoder).listen(err.write);
    unawaited(
      serve.exitCode.then((int code) {
        if (!started.isCompleted) {
          started.completeError(StateError('serve 提前退出 $code: $err'));
        }
      }),
    );
    try {
      await started.future.timeout(const Duration(minutes: 4));
      expect(await runFushiServerCli(cli(<String>['status'])), 75);
      expect(await runFushiServerCli(cli(<String>['serve', '--no-scan'])), 75);
      await expectLater(
        ServerDataLock.acquire(h.dataDir, mode: 'offline'),
        throwsA(
          isA<ServerDataLockedException>()
              .having((e) => e.holder?.isServe, 'serve', isTrue)
              .having((e) => e.holder?.pid, 'pid', isNotNull),
        ),
      );
    } finally {
      serve.kill();
      await serve.exitCode.timeout(const Duration(minutes: 1));
    }
    expect(await runFushiServerCli(cli(<String>['status'])), 0);
  }, timeout: const Timeout(Duration(minutes: 10)));

  // 输出管道的对端一开始就关掉，等同重定向到写满的盘：每一行都写失败。
  test(
    'stdout / stderr 写不进去：serve 照常应答，收到停机信号正常退 0',
    () async {
      final CommandHarness h = await harness();
      final String exe = await installFushiServerCli(
        await template,
        p.join(h.tmp.path, 'cli'),
      );
      await _useFreePorts(h);
      final File code = File(p.join(h.tmp.path, 'code'));
      final Future<ProcessResult> shell = Process.run('/bin/sh', <String>[
        '-c',
        r'{ "$0" -c "$1" serve --no-scan; echo $? > "$2"; } 2>&1 | true',
        exe,
        h.configFile.path,
        code.path,
      ]);
      final int pid = await _untilServing(
        h,
        failed: () => code.existsSync() ? code.readAsStringSync() : null,
      );
      addTearDown(() {
        if (!code.existsSync()) Process.killPid(pid, ProcessSignal.sigkill);
      });
      Process.killPid(pid);
      await shell.timeout(const Duration(minutes: 1));
      expect(code.readAsStringSync().trim(), '0');
    },
    testOn: '!windows',
    timeout: const Timeout(Duration(minutes: 10)),
  );

  // 翻阅键表换成没人写的命名管道：启动后的补写打开它就再不返回，停机又要等补写做完。
  test(
    '停机卡住：serve 到总时限强退，退出码不变',
    () async {
      final CommandHarness h = await dictHarness();
      final String exe = await installFushiServerCli(
        await template,
        p.join(h.tmp.path, 'cli'),
      );
      final File dsl = File(p.join(h.tmp.path, 'Stuck.dsl'))
        ..writeAsStringSync('#NAME "Stuck"\n\nword\n\t[m1]meaning[/m]\n');
      final ProcessResult added = await dict(h, exe, <String>['add', dsl.path]);
      expect(added.exitCode, 0, reason: '${added.stderr}');
      final File index = File(
        p.join(
          h.dataDir,
          'documents',
          'dictionaryResources',
          'Stuck',
          'headwords.index',
        ),
      )..deleteSync();
      expect(Process.runSync('mkfifo', <String>[index.path]).exitCode, 0);
      await _useFreePorts(h);
      final Process serve = await Process.start(
        exe,
        <String>['-c', h.configFile.path, 'serve', '--no-scan'],
        environment: <String, String>{kServeStopDeadlineOverrideEnv: '500'},
      );
      addTearDown(() => serve.kill(ProcessSignal.sigkill));
      final Future<String> err = serve.stderr.transform(utf8.decoder).join();
      unawaited(serve.stdout.drain<void>());
      await _untilServing(h, failed: () => null);
      serve.kill();
      expect(
        await serve.exitCode.timeout(const Duration(seconds: 30)),
        0,
        reason: await err,
      );
      expect(await err, contains('forcing exit'));
    },
    testOn: '!windows',
    timeout: const Timeout(Duration(minutes: 10)),
  );
}

/// 互联端口随系统挑，WebUI 换到一个空闲端口（0 是关掉，不能随系统挑）。
Future<void> _useFreePorts(CommandHarness h) async {
  final ServerSocket probe = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int admin = probe.port;
  await probe.close();
  final ServerConfig config = await ServerConfig.load(h.configFile);
  await config.copyWith(port: 0, adminPort: admin).save(h.configFile);
}

/// 等 serve 起好、能应答 WebUI；返回它的 pid。[failed] 给出提前退出的原因时直接判失败。
///
/// 停机信号要在锁文件写上 WebUI 地址之后才有人接，所以先等地址、再走一个来回。
Future<int> _untilServing(
  CommandHarness h, {
  required String? Function() failed,
}) async {
  final File holder = File(ServerStorageArea.lockHolder.pathUnder(h.dataDir));
  ServerLockHolder? serve;
  await pollUntil(
    () async {
      if (failed() case final String reason) fail('serve 提前退出：$reason');
      serve = await ServerDataLock.readHolder(holder);
      return serve?.admin != null;
    },
    reason: 'serve 起好 WebUI',
    interval: const Duration(milliseconds: 200),
  );
  final HttpClient client = HttpClient()
    ..badCertificateCallback = (_, _, _) => true;
  try {
    final HttpClientRequest request = await client.getUrl(
      Uri.parse(serve!.admin!),
    );
    await (await request.close()).drain<void>();
  } finally {
    client.close(force: true);
  }
  return serve!.pid!;
}
