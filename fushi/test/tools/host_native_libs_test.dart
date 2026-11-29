import 'package:test/test.dart';

import '../../tool/test_flow/host_native_libs.dart';
import '../../tool/test_flow/pre_push_ci_gates.dart' show LocalGate;
import '../../tool/test_flow/pre_push_gate_plan.dart';

/// 本机加载 prebuilt 原生库跑测试的入口（heavy.dart / pre_push_check.dart / flutter_test_failures.dart /
/// dist_test 本机 worker）开跑前都经 [ensureHostNativeLibs]：戳记与当前源码键一致不备库，不一致调
/// native_libs 备库，备不了就报错、不拿旧库跑（2026-11-30：旧 fushi_fsrs.dll 对新内核请求报
/// `caches: missing defaultDeck`，engine / server 包测试成片伪红）。核对与备库本身是脚本的事，这里用假
/// runner 钉住编排，不编 Rust。
void main() {
  const String repo = '/wt';

  /// A fake script: [checks] answers the check runs in order, [prepareExit]
  /// the preparation; every command line is recorded.
  ({
    Future<HostNativeLibsResult> Function() run,
    List<List<String>> checkCalls,
    List<List<String>> prepareCalls,
  })
  harness(List<HostNativeStep> checks, {int prepareExit = 0}) {
    final List<List<String>> checkCalls = <List<String>>[];
    final List<List<String>> prepareCalls = <List<String>>[];
    int next = 0;
    return (
      run: () => ensureHostNativeLibs(
        repoRoot: repo,
        isWindows: false,
        check: (List<String> argv) async {
          checkCalls.add(argv);
          return checks[next++];
        },
        prepare: (List<String> argv) async {
          prepareCalls.add(argv);
          return (exitCode: prepareExit, output: 'prepare output');
        },
      ),
      checkCalls: checkCalls,
      prepareCalls: prepareCalls,
    );
  }

  const HostNativeStep fresh = (exitCode: kHostNativeFresh, output: '');
  const HostNativeStep stale = (
    exitCode: kHostNativeNeedsPrepare,
    output:
        'stale\tfushi_fsrs\tnative/fushi_fsrs/prebuilt/linux-x64/libfushi_fsrs.so',
  );
  const HostNativeStep dirty = (
    exitCode: kHostNativeOnlyDirty,
    output:
        'dirty\tfushi_fsrs\tnative/fushi_fsrs/prebuilt/linux-x64/libfushi_fsrs.so',
  );

  group('ensureHostNativeLibs', () {
    test('戳记一致：只核对一次，不备库', () async {
      final h = harness(<HostNativeStep>[fresh]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(r.prepared, isFalse);
      expect(h.prepareCalls, isEmpty);
      expect(h.checkCalls, <List<String>>[
        <String>['bash', '$repo/tool/native_libs.sh', '--check'],
      ]);
    });

    test('戳记不一致：调 native_libs 备库，再核对一次，一致才放行', () async {
      final h = harness(<HostNativeStep>[stale, fresh]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(r.prepared, isTrue);
      expect(h.prepareCalls, <List<String>>[
        <String>['bash', '$repo/tool/native_libs.sh'],
      ]);
      expect(h.checkCalls, hasLength(2));
      expect(r.message, contains('fushi_fsrs'));
    });

    test('备库失败：明确报错，不拿旧库跑', () async {
      final h = harness(<HostNativeStep>[stale], prepareExit: 1);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isFalse);
      expect(r.prepared, isTrue);
      expect(r.message, contains('could not prepare them (exit 1)'));
      expect(r.message, contains('fushi_fsrs'));
      expect(r.message, contains('prepare output'));
      expect(h.checkCalls, hasLength(1), reason: '备库失败后不再核对、直接拒跑');
    });

    test('备库退 0 但戳记仍不一致：报错', () async {
      final h = harness(<HostNativeStep>[stale, stale]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isFalse);
      expect(r.message, contains('still do not match'));
    });

    test('有未提交改动的 crate：戳记担保不了，按工作区源码备库后放行', () async {
      final h = harness(<HostNativeStep>[dirty, dirty]);
      final HostNativeLibsResult r = await h.run();
      expect(r.ok, isTrue);
      expect(
        h.prepareCalls,
        hasLength(1),
        reason: '工作区源码可能改过，每次都交给 native_libs 增量编',
      );
      expect(r.message, contains('uncommitted'));
    });

    test('核对本身失败（脚本起不来 / 登记表读不了）：不备库、不放行', () async {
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

  test('CI 从源码编库，不核对戳记', () {
    expect(hostNativeLibsSkipReason(<String, String>{'CI': 'true'}), isNotNull);
    expect(hostNativeLibsSkipReason(<String, String>{}), isNull);
  });

  group('heavyCommandLoadsHostNativeLibs', () {
    bool loads(List<String> cmd, String cwd, {bool win = true}) =>
        heavyCommandLoadsHostNativeLibs(
          cmd,
          cwd: cwd,
          checkout: win ? r'D:\wt' : '/wt',
          isWindows: win,
        );
    const String fl = r'D:\sdk\bin\flutter.bat';
    const String dt = r'D:\sdk\bin\dart.exe';

    test('app 与各包里的 flutter test / dart test 都算', () {
      expect(loads(<String>[fl, 'test', 'a_test.dart'], r'D:\wt\fushi'), true);
      expect(
        loads(<String>[fl, 'test', '--no-pub'], r'D:\WT\packages\fushi_engine'),
        true,
      );
      expect(loads(<String>[dt, 'test'], r'D:\wt\packages\fushi_server'), true);
      expect(
        loads(<String>[dt, 'run', 'test:test'], r'D:\wt\packages\fushi_srs'),
        true,
      );
      expect(
        loads(<String>['fvm', 'flutter', 'test'], '/wt/fushi', win: false),
        true,
      );
    });

    test('打包 prebuilt 的桌面构建 / run / itest 也算', () {
      expect(loads(<String>[fl, 'build', 'windows'], r'D:\wt\fushi'), true);
      expect(
        loads(
          <String>[fl, 'build', 'macos', '--debug'],
          '/wt/fushi',
          win: false,
        ),
        true,
      );
      expect(loads(<String>[fl, 'run', '-d', 'windows'], r'D:\wt\fushi'), true);
      expect(
        loads(<String>[
          'powershell',
          '-File',
          r'tool\run_windows_itest.ps1',
        ], r'D:\wt\fushi'),
        true,
      );
    });

    test('analyze / Android 构建 / 自带核对的工具 / checkout 外不算', () {
      expect(loads(<String>[fl, 'analyze', '--no-pub'], r'D:\wt\fushi'), false);
      expect(loads(<String>[fl, 'build', 'apk'], r'D:\wt\fushi'), false);
      expect(loads(<String>[dt, 'analyze'], r'D:\wt\packages\x'), false);
      expect(
        loads(<String>[dt, r'tool\pre_push_check.dart'], r'D:\wt\fushi'),
        false,
      );
      expect(loads(<String>[fl, 'test'], r'D:\elsewhere'), false);
      expect(
        loads(<String>[r'.\gradlew.bat', 'assembleRelease'], r'D:\wt'),
        false,
      );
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
