import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_lease.dart';
import '../../tool/test_flow/host_native_libs.dart';
import '../../tool/test_flow/pre_push_ci_gates.dart' show LocalGate;
import '../../tool/test_flow/pre_push_gate_plan.dart';

/// 本机加载 prebuilt 原生库的入口开跑前都经 [ensureHostNativeLibs]：戳记与当前源码键一致不备库，不一致
/// 拿本 checkout 的 worktree 锁、锁内再核对、调 native_libs 备库、再核对，备不了就报错、不拿旧库跑
/// （2026-11-30：旧 fushi_fsrs.dll 对新内核请求报 `caches: missing defaultDeck`，engine / server 包测试
/// 成片伪红）。核对与备库本身是脚本的事（tool/native_crates.py host-stale），这里用假 runner / 假锁钉住
/// 编排，不编 Rust。脚本只通过 `status\t<词>` 一行交代结论，Dart 不认退出码。
void main() {
  const String repo = '/wt';

  HostNativeStep step(String status, [String rows = '']) =>
      (exitCode: 0, output: 'status\t$status\n$rows');

  const String fsrsRow =
      'stale\tfushi_fsrs\tnative/fushi_fsrs/prebuilt/linux-x64/libfushi_fsrs.so';
  final HostNativeStep fresh = step('fresh');
  final HostNativeStep stale = step('prepare', fsrsRow);
  final HostNativeStep dirty = step(
    'dirty',
    'dirty\tfushi_fsrs\tnative/fushi_fsrs/prebuilt/linux-x64/libfushi_fsrs.so',
  );

  /// A fake script and lock: [checks] answers the check runs in order,
  /// [prepareExit] the preparation; every call is recorded in [events] in
  /// order (`check`, `prepare`, `lock+`, `lock-`).
  ({
    Future<HostNativeLibsResult> Function() run,
    List<String> events,
    List<List<String>> checkCalls,
    List<List<String>> prepareCalls,
  })
  harness(List<HostNativeStep> checks, {int prepareExit = 0}) {
    final List<String> events = <String>[];
    final List<List<String>> checkCalls = <List<String>>[];
    final List<List<String>> prepareCalls = <List<String>>[];
    int next = 0;
    return (
      run: () => ensureHostNativeLibs(
        repoRoot: repo,
        isWindows: false,
        check: (List<String> argv) async {
          events.add('check');
          checkCalls.add(argv);
          return checks[next++];
        },
        prepare: (List<String> argv) async {
          events.add('prepare');
          prepareCalls.add(argv);
          return (exitCode: prepareExit, output: 'prepare output');
        },
        lock: (Future<HostNativeLibsResult> Function() body) async {
          events.add('lock+');
          try {
            return await body();
          } finally {
            events.add('lock-');
          }
        },
        log: (String line) => events.add('log: $line'),
      ),
      events: events,
      checkCalls: checkCalls,
      prepareCalls: prepareCalls,
    );
  }

  group('parseHostNativeStatus', () {
    test('只读 status 行，与退出码和其它行无关', () {
      expect(parseHostNativeStatus('status\tfresh\n'), HostNativeStatus.fresh);
      expect(
        parseHostNativeStatus('$fsrsRow\nstatus\tprepare\r\n'),
        HostNativeStatus.prepare,
      );
      expect(
        parseHostNativeStatus('status\texternal'),
        HostNativeStatus.external,
      );
      expect(parseHostNativeStatus('status\tdirty'), HostNativeStatus.dirty);
      expect(
        hostNativeOverrides(
          'status\tfresh\noverride\tfushi_fsrs\tD:/x/fushi_fsrs.dll\n$fsrsRow',
        ),
        <String>['fushi_fsrs\tD:/x/fushi_fsrs.dll'],
      );
    });

    test('没有 status 行或词不认识：null（核对本身失败）', () {
      expect(parseHostNativeStatus(''), isNull);
      expect(parseHostNativeStatus('Traceback ...\nKeyError'), isNull);
      expect(parseHostNativeStatus('status\tmaybe'), isNull);
      expect(parseHostNativeStatus('status fresh'), isNull);
    });
  });

  group('ensureHostNativeLibs', () {
    test('戳记一致：只核对一次，不拿锁、不备库', () async {
      final h = harness(<HostNativeStep>[fresh]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(r.prepared, isFalse);
      expect(h.events, <String>['check']);
      expect(h.checkCalls, <List<String>>[
        <String>['bash', '$repo/tool/native_libs.sh', '--check'],
      ]);
    });

    test('库全来自 <CRATE>_LIB（external）：放行，不拿锁、不备库', () async {
      final h = harness(<HostNativeStep>[step('external')]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(h.events, <String>['check']);
    });

    test('戳记不一致：锁内再核对、备库、再核对，一致才放行', () async {
      final h = harness(<HostNativeStep>[stale, stale, fresh]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(r.prepared, isTrue);
      expect(h.events, <String>[
        'check',
        'lock+',
        'check',
        'prepare',
        'check',
        'lock-',
      ]);
      expect(h.prepareCalls, <List<String>>[
        <String>['bash', '$repo/tool/native_libs.sh'],
      ]);
    });

    test('等锁期间别的入口已备好：锁内核对一致，不再备库', () async {
      final h = harness(<HostNativeStep>[stale, fresh]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(r.prepared, isFalse);
      expect(h.events, <String>['check', 'lock+', 'check', 'lock-']);
    });

    test('备库失败：明确报错，不拿旧库跑', () async {
      final h = harness(<HostNativeStep>[stale, stale], prepareExit: 1);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isFalse);
      expect(r.prepared, isTrue);
      expect(r.message, contains('could not prepare them (exit 1)'));
      expect(r.message, contains('fushi_fsrs'));
      expect(r.message, contains('prepare output'));
      expect(h.events, <String>['check', 'lock+', 'check', 'prepare', 'lock-']);
    });

    test('备库退 0 但戳记仍不一致：报错', () async {
      final h = harness(<HostNativeStep>[stale, stale, stale]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isFalse);
      expect(r.message, contains('still do not match'));
    });

    test('有未提交改动的 crate：戳记担保不了，按工作区源码备库后放行', () async {
      final h = harness(<HostNativeStep>[dirty, dirty, dirty]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(
        h.prepareCalls,
        hasLength(1),
        reason: '工作区源码可能改过，每次都交给 native_libs 增量编',
      );
      expect(r.message, contains('uncommitted'));
    });

    test('<CRATE>_LIB 覆盖：调用方负责、不核对，但一律打出来（fresh 也打）', () async {
      final h = harness(<HostNativeStep>[
        step('fresh', 'override\tfushi_fsrs\tD:/elsewhere/fushi_fsrs.dll'),
      ]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(h.events, hasLength(2));
      expect(h.events.first, 'check');
      expect(h.events.last, startsWith('log: '));
      expect(
        h.events.last,
        contains('fushi_fsrs\tD:/elsewhere/fushi_fsrs.dll'),
      );
    });
  });

  group('runWithHostNativeLibs（ensure_native_libs.dart -- <命令>）', () {
    /// Runs [command] with fake check / prepare / lock / process; returns the
    /// exit code and the ordered events.
    Future<({int code, List<String> events, Map<String, String>? env})> runIt(
      List<HostNativeStep> checks, {
      int prepareExit = 0,
      Map<String, String> commandEnvironment = const <String, String>{},
    }) async {
      final List<String> events = <String>[];
      Map<String, String>? seenEnv;
      int next = 0;
      final int code = await runWithHostNativeLibs(
        repoRoot: repo,
        command: <String>['flutter', 'test', 'a_test.dart'],
        commandEnvironment: commandEnvironment,
        environment: const <String, String>{},
        check: (List<String> argv) async {
          events.add('check');
          return checks[next++];
        },
        prepare: (List<String> argv) async {
          events.add('prepare');
          return (exitCode: prepareExit, output: 'prepare output');
        },
        run: (List<String> command, Map<String, String> env) async {
          events.add('run ${command.join(' ')}');
          seenEnv = env;
          return 3;
        },
        lock: (Future<HostNativeLibsResult> Function() body) async {
          events.add('lock+');
          try {
            return await body();
          } finally {
            events.add('lock-');
          }
        },
        log: (String line) => events.add('log'),
      );
      return (code: code, events: events, env: seenEnv);
    }

    test('核对与命令在同一把锁里：一致就直接跑，退出码是命令的', () async {
      final r = await runIt(<HostNativeStep>[fresh]);
      expect(r.code, 3);
      expect(r.events, <String>[
        'lock+',
        'check',
        'run flutter test a_test.dart',
        'lock-',
      ]);
      // The child sees this checkout's worktree lock as held, not a slot: a
      // heavy.dart it starts still queues for memory.
      expect(r.env, containsPair('FUSHI_HEAVY_WORKTREE_LOCK', repo));
      expect(r.env!.containsKey('FUSHI_HEAVY_LEASE'), isFalse);
    });

    test('对不上：同一把锁里备库、再核对、再跑（不另拿锁）', () async {
      final r = await runIt(<HostNativeStep>[stale, stale, fresh]);
      expect(r.code, 3);
      expect(r.events, <String>[
        'lock+',
        'check',
        'check',
        'prepare',
        'check',
        'log',
        'run flutter test a_test.dart',
        'lock-',
      ]);
    });

    test('备不了：不跑命令，退 69', () async {
      final r = await runIt(<HostNativeStep>[stale, stale], prepareExit: 1);
      expect(r.code, 69);
      expect(r.events.where((String e) => e.startsWith('run')), isEmpty);
      expect(r.events.last, 'log');
    });

    // run_windows_itest.ps1 starts dart.exe directly, so the only cmd.exe
    // parsing left is what Windows itself gives flutter.bat. Bare carets count
    // the parses (each halves them); a lone % and a quoted ^ stay.
    test('runHostNativeCommand：绝对路径不再多套 cmd，% 和 ^ 原样透传', () async {
      // The SDK's dart.exe: under FLUTTER_ROOT, or above the test host
      // (flutter_tester.exe lives in <sdk>\bin\cache\artifacts\...).
      File? dartExe;
      final List<String> roots = <String>[
        if (Platform.environment['FLUTTER_ROOT'] != null)
          Platform.environment['FLUTTER_ROOT']!,
      ];
      for (
        Directory d = File(Platform.resolvedExecutable).parent;
        d.parent.path != d.path;
        d = d.parent
      ) {
        roots.add(d.path);
      }
      for (final String r in roots) {
        final File f = File('$r\\bin\\cache\\dart-sdk\\bin\\dart.exe');
        if (f.existsSync()) {
          dartExe = f;
          break;
        }
      }
      final File sdkDart = dartExe ?? File(Platform.resolvedExecutable);
      expect(sdkDart.existsSync(), isTrue);
      final Directory tmp = Directory.systemTemp.createTempSync('hnl_bat');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } on FileSystemException {
          // Still closing on Windows.
        }
      });
      File('${tmp.path}\\dump.dart').writeAsStringSync(
        "import 'dart:convert';\nimport 'dart:io';\n"
        "void main(List<String> a) => File(Platform.environment['DUMP_OUT']!)"
        '.writeAsStringSync(jsonEncode(a));\n',
      );
      // Shaped like flutter.bat: hands %* on to a Dart program.
      File(
        '${tmp.path}\\flutter.bat',
      ).writeAsStringSync('@"${sdkDart.path}" "%~dp0dump.dart" %*\r\n');
      final String out = '${tmp.path}\\out.json';
      Future<List<Object?>> dump(List<String> command) async {
        expect(
          await runHostNativeCommand(command, <String, String>{
            'DUMP_OUT': out,
          }),
          0,
        );
        return jsonDecode(File(out).readAsStringSync()) as List<Object?>;
      }

      // An absolute .exe gets its arguments verbatim: no cmd.exe at all.
      expect(
        await dump(<String>[
          sdkDart.path,
          '${tmp.path}\\dump.dart',
          '--dart-define=RATE=50%',
          '--dart-define=CARET=a^^b',
          '--dart-define=SPACED=x y^z 9%',
        ]),
        <String>[
          '--dart-define=RATE=50%',
          '--dart-define=CARET=a^^b',
          '--dart-define=SPACED=x y^z 9%',
        ],
      );
      // flutter.bat: Windows runs it through cmd.exe, and its %* is parsed
      // again, so a bare ^^^^ halves twice to ^ (as for anyone starting
      // flutter.bat). One cmd.exe more on our side would leave nothing.
      expect(
        await dump(<String>[
          '${tmp.path}\\flutter.bat',
          '--dart-define=RATE=50%',
          '--dart-define=CARET=a^^^^b',
          '--dart-define=SPACED=x y^z 9%',
        ]),
        <String>[
          '--dart-define=RATE=50%',
          '--dart-define=CARET=a^b',
          '--dart-define=SPACED=x y^z 9%',
        ],
      );
    }, skip: Platform.isWindows ? false : 'Windows batch-file parsing');

    test('--env 只给命令：核对 / 备库用调用方自己的环境', () async {
      final r = await runIt(
        <HostNativeStep>[fresh],
        commandEnvironment: const <String, String>{'USERPROFILE': r'D:\iso'},
      );
      expect(r.env, containsPair('USERPROFILE', r'D:\iso'));
    });

    test('核对本身失败（没有 status 行）：不备库、不放行', () async {
      final h = harness(<HostNativeStep>[
        (exitCode: 1, output: 'error: native/crates.json: unsupported schema'),
      ]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isFalse);
      expect(h.prepareCalls, isEmpty);
      expect(r.message, contains('unsupported schema'));
    });
  });

  test(
    '脚本命令行：Windows 走 native_libs.ps1 -Check，Linux / macOS 走 native_libs.sh --check',
    () {
      expect(
        hostNativeLibsCommand(r'D:\wt', check: true, isWindows: true),
        <String>[
          'powershell',
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          r'D:\wt/tool/native_libs.ps1',
          '-Check',
        ],
      );
      expect(
        hostNativeLibsCommand(r'D:\wt', check: false, isWindows: true).last,
        r'D:\wt/tool/native_libs.ps1',
      );
      expect(
        hostNativeLibsCommand('/wt', check: true, isWindows: false),
        <String>['bash', '/wt/tool/native_libs.sh', '--check'],
      );
      expect(
        hostNativeLibsCommand('/wt', check: false, isWindows: false),
        <String>['bash', '/wt/tool/native_libs.sh'],
      );
    },
  );

  group('heavyCommandSkipsHostNativeLibs（默认核对，只放行明确不加载的）', () {
    const String fl = r'D:\sdk\bin\flutter.bat';
    const String dt = r'D:\sdk\bin\dart.exe';
    bool skips(List<String> cmd, [HeavyKind kind = HeavyKind.other]) =>
        heavyCommandSkipsHostNativeLibs(cmd, kind);

    test('测试 / run / 桌面构建 / 包装脚本 / 自带核对的工具：都核对', () {
      expect(skips(<String>[fl, 'test', 'a_test.dart'], HeavyKind.test), false);
      expect(skips(<String>[dt, 'test'], HeavyKind.test), false);
      expect(skips(<String>[dt, 'run', 'test:test'], HeavyKind.test), false);
      expect(skips(<String>['fvm', 'flutter', 'test'], HeavyKind.test), false);
      expect(skips(<String>[fl, 'run', '-d', 'windows']), false);
      expect(skips(<String>[fl, 'build', 'windows'], HeavyKind.build), false);
      expect(
        skips(<String>[fl, 'build', 'macos', '--debug'], HeavyKind.build),
        false,
      );
      expect(
        skips(<String>['powershell', '-File', r'tool\run_windows_itest.ps1']),
        false,
      );
      expect(skips(<String>[dt, r'tool\pre_push_check.dart']), false);
      expect(skips(<String>['bash', 'some_new_wrapper.sh']), false);
    });

    test('analyze / gradle / Xcode / 移动端与 web 构建 / pub / format：放行', () {
      expect(
        skips(<String>[fl, 'analyze', '--no-pub'], HeavyKind.analyze),
        true,
      );
      expect(skips(<String>[dt, 'analyze']), true);
      expect(skips(<String>[fl, 'build', 'apk'], HeavyKind.build), true);
      expect(
        skips(<String>[fl, 'build', 'ipa', '--release'], HeavyKind.build),
        true,
      );
      expect(skips(<String>[fl, 'build', 'web'], HeavyKind.build), true);
      expect(skips(<String>[r'.\gradlew.bat', 'assembleRelease']), true);
      expect(skips(<String>['xcodebuild', '-scheme', 'Runner']), true);
      expect(skips(<String>[fl, 'pub', 'get']), true);
      expect(skips(<String>[dt, 'format', '.']), true);
      expect(skips(<String>[fl, '--version']), true);
    });
  });

  group('recheckHostNativeLibsAdmitted（heavy / pre_push 拿到租约后再核对）', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('hnl_admitted'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // A lock still closing on Windows.
      }
    });

    /// A real lease in a private state directory (heavy_lease_test style).
    Future<HeavyLease> lease(HeavyKind kind) async {
      final HeavyLease l = await acquireHeavyLease(
        need: heavyNeedFor(kind),
        label: 'hnl-${kind.name}',
        worktreeRoot: '${tmp.path}/wt',
        waitMax: const Duration(seconds: 5),
        environment: <String, String>{
          'FUSHI_HEAVY_DIR': '${tmp.path}/state',
          'FUSHI_HEAVY_SLOTS': '2',
        },
        readMemory: () => const MemorySnapshot(
          totalPhysMb: 64 * 1024,
          availPhysMb: 40000,
          availCommitMb: 60000,
        ),
        poll: const Duration(milliseconds: 50),
        log: (_) {},
      );
      addTearDown(l.release);
      return l;
    }

    Future<(HostNativeLibsResult?, List<String>)> recheck(
      HeavyLease l,
      List<HostNativeStep> checks, {
      int prepareExit = 0,
    }) async {
      final List<String> events = <String>[];
      int next = 0;
      final HostNativeLibsResult? r = await recheckHostNativeLibsAdmitted(
        lease: l,
        repoRoot: repo,
        check: (List<String> argv) async {
          events.add('check');
          return checks[next++];
        },
        prepare: (List<String> argv) async {
          events.add('prepare');
          return (exitCode: prepareExit, output: 'prepare output');
        },
        log: (_) {},
      );
      return (r, events);
    }

    test('持 worktree 锁的租约：一致只读核对一次', () async {
      final HeavyLease l = await lease(HeavyKind.test);
      expect(l.holdsWorktreeLock, isTrue);
      final (HostNativeLibsResult? r, List<String> events) = await recheck(
        l,
        <HostNativeStep>[fresh],
      );
      expect(r!.ok, isTrue);
      expect(r.prepared, isFalse);
      expect(events, <String>['check']);
    });

    test('等队期间被换了库：同一把锁里重新备库（不再拿锁，不会自锁）', () async {
      final HeavyLease l = await lease(HeavyKind.test);
      final (HostNativeLibsResult? r, List<String> events) = await recheck(
        l,
        <HostNativeStep>[stale, stale, fresh],
      );
      expect(r!.ok, isTrue);
      expect(r.prepared, isTrue);
      expect(events, <String>['check', 'check', 'prepare', 'check']);
    });

    test('备不了：不放行（调用方这一步判失败 / 退 69）', () async {
      final HeavyLease l = await lease(HeavyKind.test);
      final (HostNativeLibsResult? r, _) = await recheck(l, <HostNativeStep>[
        stale,
        stale,
      ], prepareExit: 1);
      expect(r!.ok, isFalse);
    });

    test('不持 worktree 锁的租约（analyze）：不核对', () async {
      final HeavyLease l = await lease(HeavyKind.analyze);
      expect(l.holdsWorktreeLock, isFalse);
      final (HostNativeLibsResult? r, List<String> events) = await recheck(
        l,
        <HostNativeStep>[stale],
      );
      expect(r, isNull);
      expect(events, isEmpty);
    });

    test('heavy.dart 与 pre_push_check.dart 用的是同一个函数', () {
      for (final String tool in <String>[
        'tool/heavy.dart',
        'tool/pre_push_check.dart',
      ]) {
        expect(
          File(tool).readAsStringSync(),
          contains('recheckHostNativeLibsAdmitted('),
          reason: tool,
        );
      }
    });
  });

  test('pre_push_check：跑 Flutter / Dart 测试的 gate 先备库，其余不', () {
    final Set<LocalGate> loading = LocalGate.values
        .where(loadsHostNativeLibs)
        .toSet();
    expect(loading, <LocalGate>{
      LocalGate.appTests,
      LocalGate.ciConfigGuardTests,
      LocalGate.packageTests,
      LocalGate.goldenTests,
    });
    for (final LocalGate g in loading) {
      expect(laneOf(g), GateLane.test, reason: '$g');
    }
  });
}
