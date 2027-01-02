import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_analyze_path.dart';
import '../../tool/test_flow/heavy_budget.dart' show HeavyKind;
import '../helpers/redirection_guard.dart';

/// Classifies a [FileSystemException] from probing a test junction on Windows
/// into a clear skip reason when the host session or temp volume cannot create
/// or traverse directory junctions (e.g., OpenSSH RedirectionGuard errno 448,
/// FAT32/exFAT/network temp volume, or policy blocking `mklink /J`). Returns
/// null for unexpected failures so real regressions are never swallowed.
String? _junctionUnsupportedReason(FileSystemException e) {
  final int? code = e.osError?.errorCode;
  if (code == 448) {
    return 'this Windows session enforces RedirectionGuard and refuses '
        'non-admin junctions (errno 448: ${e.osError})';
  }
  if (e.message.contains('mklink /J failed')) {
    return 'this Windows node cannot create directory junctions in temp dir '
        '(${e.message})';
  }
  if (const <int>{1, 5, 50, 4390, 4392}.contains(code)) {
    return 'this Windows temp volume or session does not support directory '
        'junctions (${e.message}: ${e.osError})';
  }
  return null;
}

/// Locates `dart.exe` for spawning the RedirectionGuard helper on Windows,
/// whether invoked under `flutter test` (which sets `FLUTTER_ROOT`) or
/// directly under `dart test` (where [resolvedExecutable] is `dart.exe`).
String? _resolveWindowsDartExe({
  String? resolvedExecutable,
  Map<String, String>? environment,
  bool Function(String path)? exists,
}) {
  final String exe = resolvedExecutable ?? Platform.resolvedExecutable;
  final Map<String, String> env = environment ?? Platform.environment;
  final bool Function(String) hasFile =
      exists ?? (String path) => File(path).existsSync();
  final String normExe = exe.replaceAll(r'\', '/');
  if (normExe.toLowerCase().endsWith('/dart.exe') && hasFile(exe)) {
    return exe;
  }
  final String? sdk = env['FLUTTER_ROOT'];
  if (sdk != null && sdk.isNotEmpty) {
    final String candidate =
        '${sdk.replaceAll(r'\', '/').replaceFirst(RegExp(r'/+$'), '')}'
        '/bin/cache/dart-sdk/bin/dart.exe';
    if (hasFile(candidate)) return candidate;
  }
  // `flutter_tester.exe` lives at
  // `<flutter>/bin/cache/artifacts/engine/<platform>/flutter_tester.exe`.
  final List<String> parts = normExe.split(
    RegExp(r'/bin/cache/artifacts/', caseSensitive: false),
  );
  if (parts.length > 1 && parts.first.isNotEmpty) {
    final String candidate = '${parts.first}/bin/cache/dart-sdk/bin/dart.exe';
    if (hasFile(candidate)) return candidate;
  }
  return null;
}

/// Probes whether this Windows session can both create and traverse a
/// directory junction under [tmpPath]. Calls [markTestSkipped] with a clear
/// reason and returns true only on known environment limitations; unexpected
/// failures rethrow.
bool _skipUnlessJunctionUsable(String tmpPath) {
  final String probeTarget = '$tmpPath/_junction_probe_target';
  final String probeLink = '$tmpPath/_junction_probe_link';
  Directory(probeTarget).createSync(recursive: true);
  File('$probeTarget/ok').writeAsStringSync('ok');
  try {
    pointHeavyAnalyzeLink(probeLink, probeTarget);
    return false;
  } on FileSystemException catch (e) {
    final String? reason = _junctionUnsupportedReason(e);
    if (reason == null) rethrow;
    markTestSkipped(reason);
    return true;
  } finally {
    if (FileSystemEntity.typeSync(probeLink, followLinks: false) ==
        FileSystemEntityType.link) {
      removeHeavyAnalyzeLink(probeLink);
    }
  }
}

/// Verifies [link] is a Windows directory junction (not a directory symlink),
/// working on both English/CJK locales (`dir /AL` prints `<JUNCTION>`) and
/// localized Windows installations (e.g. German `<VERBINDUNG>`, French
/// `<JONCTION>`) via PowerShell `LinkType`.
void _expectIsWindowsJunction(String link) {
  final ProcessResult dir = Process.runSync('cmd', <String>[
    '/d',
    '/c',
    'dir',
    '/AL',
    heavyAnalyzeWinPath(Directory(link).parent.path),
  ]);
  final String listing = '${dir.stdout}';
  if (listing.contains('<JUNCTION>')) return;
  final ProcessResult ps = Process.runSync(
    'powershell.exe',
    <String>[
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r'(Get-Item -LiteralPath $env:FUSHI_LINK -Force).LinkType',
    ],
    environment: <String, String>{
      ...Platform.environment,
      'FUSHI_LINK': heavyAnalyzeWinPath(link),
    },
  );
  expect(
    '${ps.stdout}'.trim(),
    'Junction',
    reason:
        'dir /AL (exit ${dir.exitCode}):\n$listing${dir.stderr}\n'
        'LinkType (exit ${ps.exitCode}):\n${ps.stdout}${ps.stderr}',
  );
}

/// tool/heavy.dart 在本机跑 analyze 时经轻槽的固定 junction 跑（分析缓存按绝对路径记，
/// 新 worktree 第一次跑是冷的）。改指 junction 时只能删 junction 本身，删到目标
/// worktree 里的内容就是丢用户代码，所以下面的文件系统用例是这条路的底线。
void main() {
  group('planHeavyAnalyzeVia', () {
    HeavyAnalyzeVia? plan({
      HeavyKind kind = HeavyKind.analyze,
      bool win = true,
      int? slot = 100,
      String? checkout = r'D:\wt',
      String cwd = r'D:\wt\fushi',
      String stateDir = r'C:\L\fushi-heavy',
      Map<String, String> env = const <String, String>{},
    }) => planHeavyAnalyzeVia(
      kind: kind,
      isWindows: win,
      slot: slot,
      checkout: checkout,
      cwd: cwd,
      stateDir: stateDir,
      environment: env,
    );

    test('Windows 本机 analyze：junction 在状态目录 analyze-<槽号>，cwd 同相对位置', () {
      final HeavyAnalyzeVia v = plan()!;
      expect(v.link, 'C:/L/fushi-heavy/analyze-100');
      expect(v.checkout, 'D:/wt');
      expect(v.cwd, 'C:/L/fushi-heavy/analyze-100/fushi');
      expect(
        plan(slot: 101, cwd: r'D:\WT\fushi\lib\')!.cwd,
        'C:/L/fushi-heavy/analyze-101/fushi/lib',
      );
      expect(
        plan(slot: 101, cwd: r'D:\wt\\fushi\\lib\')!.cwd,
        'C:/L/fushi-heavy/analyze-101/fushi/lib',
      );
      expect(plan(cwd: r'D:\wt')!.cwd, 'C:/L/fushi-heavy/analyze-100');
    });

    test('不走 junction 的情形', () {
      expect(plan(win: false), isNull);
      expect(plan(kind: HeavyKind.test), isNull);
      expect(plan(kind: HeavyKind.build), isNull);
      expect(plan(slot: null), isNull, reason: '没拿租约（CI / FUSHI_HEAVY=off）');
      expect(plan(checkout: null), isNull);
      expect(plan(cwd: r'D:\other\fushi'), isNull);
      expect(plan(cwd: r'D:\wt2\fushi'), isNull, reason: '前缀相同不算在 checkout 里');
      expect(
        plan(env: const <String, String>{kHeavyAnalyzeViaEnv: 'OFF'}),
        isNull,
      );
      expect(
        plan(
          checkout: r'C:\L\fushi-heavy\analyze-100',
          cwd: r'C:\L\fushi-heavy\analyze-100\fushi',
        ),
        isNull,
        reason: '已经从 junction 里启动，不能把 junction 指向自己',
      );
    });
  });

  group('unaliasHeavyAnalyzeOutput', () {
    const HeavyAnalyzeVia v = HeavyAnalyzeVia(
      link: 'C:/L/fushi-heavy/analyze-100',
      checkout: 'D:/wt',
      cwd: 'C:/L/fushi-heavy/analyze-100/fushi',
    );

    test('junction 路径写回原 worktree，保留打印时的分隔符', () {
      expect(
        unaliasHeavyAnalyzeOutput(
          r'error - x - C:\L\fushi-heavy\analyze-100\fushi\lib\a.dart:1:2 - y',
          v,
        ),
        r'error - x - D:\wt\fushi\lib\a.dart:1:2 - y',
      );
      expect(
        unaliasHeavyAnalyzeOutput(
          'file:///c:/l/FUSHI-HEAVY/analyze-100/fushi',
          v,
        ),
        'file:///D:/wt/fushi',
      );
    });

    test('相对路径与别的槽号原样', () {
      const String rel =
          r'warning - Unused import - lib\a.dart:1:8 - unused_import';
      expect(unaliasHeavyAnalyzeOutput(rel, v), rel);
      const String other = r'C:\L\fushi-heavy\analyze-1000\fushi';
      expect(unaliasHeavyAnalyzeOutput(other, v), other);
      const String sibling = r'C:\L\fushi-heavy\analyze-101\fushi';
      expect(unaliasHeavyAnalyzeOutput(sibling, v), sibling);
    });
  });

  group('Windows junction 路径与节点环境逻辑（跨平台单测）', () {
    test(
      'heavyAnalyzeWinPath 与 heavyAnalyzeMklinkArgs：禁用 AutoRun、去尾部斜杠、保盘根',
      () {
        expect(
          heavyAnalyzeWinPath(r'C:/Users/John Doe/wt/'),
          r'C:\Users\John Doe\wt',
        );
        expect(
          heavyAnalyzeWinPath(r'C:\L\\fushi-heavy\analyze-100\'),
          r'C:\L\fushi-heavy\analyze-100',
        );
        expect(heavyAnalyzeWinPath(r'C:\'), r'C:\');
        expect(heavyAnalyzeWinPath('C:/'), r'C:\');
        expect(
          heavyAnalyzeWinPath(r'\\server\share\wt\'),
          r'\\server\share\wt',
        );
        expect(
          heavyAnalyzeMklinkArgs(
            r'C:/Users/John Doe/state/analyze-100/',
            r'D:\My Worktrees\wtA\',
          ),
          <String>[
            '/d',
            '/c',
            'mklink',
            '/J',
            r'C:\Users\John Doe\state\analyze-100',
            r'D:\My Worktrees\wtA',
          ],
        );
      },
    );

    test('pointHeavyAnalyzeLink 在 RedirectionGuard（errno 448）下删回链接并保留 errno，'
        '清理自身失败也不掩盖原错误', () {
      late List<String> seenArgs;
      final List<String> deleted = <String>[];
      expect(
        () => pointHeavyAnalyzeLink(
          r'C:\Users\John Doe\state\analyze-100\',
          r'D:\My Worktrees\wtA\',
          removeExisting: (_) {},
          ensureParent: (_) {},
          runMklink: (List<String> args) {
            seenArgs = args;
            return ProcessResult(1, 0, '', '');
          },
          verifyReadable: (String p) => throw FileSystemException(
            'Directory listing failed',
            p,
            const OSError('无法遍历该路径，因为它包含不受信任的装入点。', 448),
          ),
          deleteLink: (String p) {
            deleted.add(p);
            throw const FileSystemException(
              'cleanup refused',
              '',
              OSError('', 5),
            );
          },
        ),
        throwsA(
          isA<FileSystemException>()
              .having(
                (FileSystemException e) => e.osError?.errorCode,
                'errno',
                448,
              )
              .having(
                (FileSystemException e) => e.message,
                'message',
                contains('may not go through the junction'),
              ),
        ),
      );
      expect(seenArgs, <String>[
        '/d',
        '/c',
        'mklink',
        '/J',
        r'C:\Users\John Doe\state\analyze-100',
        r'D:\My Worktrees\wtA',
      ]);
      expect(deleted, <String>[r'C:\Users\John Doe\state\analyze-100']);
    });

    test('openHeavyAnalyzeVia 在 mklink /J 失败或 errno 448 时记原错并退回真实路径', () {
      const HeavyAnalyzeVia via = HeavyAnalyzeVia(
        link: 'C:/state/analyze-100',
        checkout: 'D:/wt',
        cwd: 'C:/state/analyze-100/fushi',
      );
      final List<String> logs = <String>[];
      final HeavyAnalyzeVia? failedMklink = openHeavyAnalyzeVia(
        via,
        log: logs.add,
        pointLink: (String link, String target) => pointHeavyAnalyzeLink(
          link,
          target,
          removeExisting: (_) {},
          ensureParent: (_) {},
          runMklink: (_) =>
              ProcessResult(1, 1, '', 'Local NTFS volumes are required'),
        ),
      );
      expect(failedMklink, isNull);
      expect(
        logs.single,
        allOf(
          contains('mklink /J failed (exit 1)'),
          contains('Local NTFS volumes are required'),
          contains('analyzing from the real path'),
        ),
      );
    });

    test('环境不支持判据只跳过已知节点限制，不吞掉未知异常', () {
      expect(
        _junctionUnsupportedReason(
          const FileSystemException(
            'this process may not go through the junction it made',
            'x',
            OSError('untrusted mount point', 448),
          ),
        ),
        contains('errno 448'),
      );
      expect(
        _junctionUnsupportedReason(
          const FileSystemException('mklink /J failed (exit 1): denied', 'x'),
        ),
        contains('mklink /J failed'),
      );
      expect(
        _junctionUnsupportedReason(
          const FileSystemException(
            'list failed',
            'x',
            OSError('unsupported', 1),
          ),
        ),
        contains('does not support directory junctions'),
      );
      expect(
        _junctionUnsupportedReason(
          const FileSystemException(
            'exists and is not a junction; heavy does not touch it',
            'x',
          ),
        ),
        isNull,
      );
      expect(
        _junctionUnsupportedReason(
          const FileSystemException('unexpected', 'x', OSError('boom', 999)),
        ),
        isNull,
      );
    });

    test('_resolveWindowsDartExe 兼容 dart test（无 FLUTTER_ROOT）与 flutter test', () {
      const String dartBin = r'C:\flutter\bin\cache\dart-sdk\bin\dart.exe';
      const String testerBin =
          r'C:\flutter\bin\cache\artifacts\engine\windows-x64\flutter_tester.exe';
      bool has(String p) =>
          p.replaceAll(r'\', '/').toLowerCase() ==
          dartBin.replaceAll(r'\', '/').toLowerCase();

      expect(
        _resolveWindowsDartExe(
          resolvedExecutable: dartBin,
          environment: const <String, String>{},
          exists: has,
        ),
        dartBin,
      );
      expect(
        _resolveWindowsDartExe(
          resolvedExecutable: testerBin,
          environment: const <String, String>{'FLUTTER_ROOT': r'C:\flutter'},
          exists: has,
        ),
        'C:/flutter/bin/cache/dart-sdk/bin/dart.exe',
      );
      expect(
        _resolveWindowsDartExe(
          resolvedExecutable: testerBin,
          environment: const <String, String>{},
          exists: has,
        ),
        'C:/flutter/bin/cache/dart-sdk/bin/dart.exe',
      );
      expect(
        _resolveWindowsDartExe(
          resolvedExecutable: testerBin,
          environment: const <String, String>{},
          exists: (_) => false,
        ),
        isNull,
      );
    });
  });

  group('junction 的建 / 改指 / 删（Windows）', () {
    late Directory tmp;
    late String a;
    late String b;
    late String link;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('heavy_analyze_path_');
      a = '${tmp.path}/wtA';
      b = '${tmp.path}/wtB';
      File('$a/fushi/lib/keep.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('A');
      File('$b/fushi/lib/keep.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('B');
      link = '${tmp.path}/state/analyze-100';
    });

    tearDown(() {
      // The link first, so the recursive delete below never meets it.
      if (FileSystemEntity.typeSync(link, followLinks: false) ==
          FileSystemEntityType.link) {
        removeHeavyAnalyzeLink(link);
      }
      tmp.deleteSync(recursive: true);
    });

    test('建出来的是 junction，经它读到的是目标 worktree', () {
      if (_skipUnlessJunctionUsable(tmp.path)) return;
      pointHeavyAnalyzeLink(link, a);
      expect(
        FileSystemEntity.typeSync(link, followLinks: false),
        FileSystemEntityType.link,
      );
      expect(File('$link/fushi/lib/keep.dart').readAsStringSync(), 'A');
      _expectIsWindowsJunction(link);
    });

    test('改指只删 junction 本身，旧目标的文件一个不少', () {
      if (_skipUnlessJunctionUsable(tmp.path)) return;
      pointHeavyAnalyzeLink(link, a);
      pointHeavyAnalyzeLink(link, b);
      expect(File('$link/fushi/lib/keep.dart').readAsStringSync(), 'B');
      expect(File('$a/fushi/lib/keep.dart').readAsStringSync(), 'A');
      removeHeavyAnalyzeLink(link);
      expect(
        FileSystemEntity.typeSync(link, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(File('$a/fushi/lib/keep.dart').readAsStringSync(), 'A');
      expect(File('$b/fushi/lib/keep.dart').readAsStringSync(), 'B');
    });

    test('目标已被删掉的悬空 junction 也能改指', () {
      if (_skipUnlessJunctionUsable(tmp.path)) return;
      pointHeavyAnalyzeLink(link, a);
      Directory(a).deleteSync(recursive: true);
      pointHeavyAnalyzeLink(link, b);
      expect(File('$link/fushi/lib/keep.dart').readAsStringSync(), 'B');
    });

    test('路径上是真目录时拒绝动它，open 退回真实路径', () {
      File('$link/mine.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('mine');
      expect(
        () => pointHeavyAnalyzeLink(link, a),
        throwsA(isA<FileSystemException>()),
      );
      expect(File('$link/mine.txt').readAsStringSync(), 'mine');
      final List<String> logs = <String>[];
      final HeavyAnalyzeVia? v = openHeavyAnalyzeVia(
        HeavyAnalyzeVia(link: link, checkout: a, cwd: '$link/fushi'),
        log: logs.add,
      );
      expect(v, isNull);
      expect(logs.single, contains('analyzing from the real path'));
      expect(File('$link/mine.txt').readAsStringSync(), 'mine');
      Directory(link).deleteSync(recursive: true);
    });

    test('RedirectionGuard 下（errno 448，BUG-5805）建出的 junction 自己走不通：'
        '删掉它，open 退回真实路径', () async {
      final String? dart = _resolveWindowsDartExe();
      if (dart == null) {
        markTestSkipped(
          'cannot locate dart.exe (neither Platform.resolvedExecutable nor FLUTTER_ROOT)',
        );
        return;
      }
      final File child = File('${tmp.path}/open_via.dart')
        ..writeAsStringSync('''
import '${File('tool/test_flow/heavy_analyze_path.dart').absolute.uri}';
void main(List<String> a) {
  final HeavyAnalyzeVia? v = openHeavyAnalyzeVia(
    HeavyAnalyzeVia(link: a[0], checkout: a[1], cwd: a[0]),
    log: print,
  );
  print(v == null ? 'via: none' : 'via: junction');
}
''');
      final ProcessResult r = await redirectionGuarded(dart, <String>[
        'run',
        dart,
        '--packages=${File('../.dart_tool/package_config.json').absolute.path}',
        child.path,
        link,
        a,
      ]);
      if (r.exitCode == kRedirectionGuardUnavailable) {
        markTestSkipped('this Windows has no RedirectionGuard');
        return;
      }
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      final String out = '${r.stdout}';
      if (out.contains('mklink /J failed')) {
        markTestSkipped(
          'this Windows node cannot create directory junctions in temp dir: $out',
        );
        return;
      }
      if (out.contains('via: none')) {
        // The system's own words stay: what tells a node that lacks it.
        expect(out, contains('errno = 448'));
      }
      if (out.contains('via: junction')) {
        // An elevated token makes trusted junctions: nothing to refuse.
        markTestSkipped('junctions made by this (admin) token are trusted');
        return;
      }
      expect(out, contains('via: none'));
      expect(out, contains('analyzing from the real path'));
      expect(
        FileSystemEntity.typeSync(link, followLinks: false),
        FileSystemEntityType.notFound,
        reason: '走不通的 junction 不留下',
      );
      expect(File('$a/fushi/lib/keep.dart').readAsStringSync(), 'A');
    });

    test('closeHeavyAnalyzeVia 跑完删掉 junction，目标不动', () {
      if (_skipUnlessJunctionUsable(tmp.path)) return;
      final HeavyAnalyzeVia? v = openHeavyAnalyzeVia(
        HeavyAnalyzeVia(link: link, checkout: a, cwd: '$link/fushi'),
        log: (String l) => fail(l),
      );
      expect(v, isNotNull);
      closeHeavyAnalyzeVia(v, log: (String l) => fail(l));
      expect(
        FileSystemEntity.typeSync(link, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(File('$a/fushi/lib/keep.dart').readAsStringSync(), 'A');
    });
  }, skip: Platform.isWindows ? false : 'junction 只在 Windows 上用');

  group('插件按内容分 junction（BUG-5777）', () {
    late Directory repo;
    setUp(() {
      repo = Directory.systemTemp.createTempSync('plugin_key_');
      void file(String rel, String text) => File('${repo.path}/$rel')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
      file(
        'fushi/analysis_options.yaml',
        'analyzer:\n  exclude:\n    - build/**\nplugins:\n  fushi_lints:\n'
            '    path: ../packages/fushi_lints  # the repo plugin\n',
      );
      file(
        'packages/a/analysis_options.yaml',
        'plugins:\n  fushi_lints:\n    path: "../fushi_lints"\n',
      );
      file('packages/fushi_lints/pubspec.yaml', 'name: fushi_lints\n');
      file('packages/fushi_lints/lib/src/ledger/x.dart', 'const a = 1;\n');
      file('packages/fushi_lints/.dart_tool/junk', 'cache');
    });
    tearDown(() => repo.deleteSync(recursive: true));

    test('插件目录从 analysis_options.yaml 的 plugins 读；内容变了键就变，缓存目录不算', () {
      final List<String> dirs = heavyAnalyzePluginDirs(repo.path);
      expect(dirs, hasLength(1), reason: '两个包声明同一个插件：一个目录');
      expect(dirs.single, endsWith('/packages/fushi_lints'));
      final String? k1 = heavyAnalyzePluginKey(repo.path);
      expect(k1, isNotNull);
      File(
        '${repo.path}/packages/fushi_lints/.dart_tool/junk',
      ).writeAsStringSync('other cache');
      expect(heavyAnalyzePluginKey(repo.path), k1);
      File(
        '${repo.path}/packages/fushi_lints/lib/src/ledger/x.dart',
      ).writeAsStringSync('const a = 2;\n');
      final String? k2 = heavyAnalyzePluginKey(repo.path);
      expect(k2, isNot(k1), reason: '账本改了：另一条插件路径、另一份插件构建');
      expect(
        heavyAnalyzeLinkPath(r'C:\L\fushi-heavy', 100, pluginKey: k2),
        'C:/L/fushi-heavy/analyze-100-$k2',
      );
      expect(
        planHeavyAnalyzeVia(
          kind: HeavyKind.analyze,
          isWindows: true,
          slot: 101,
          checkout: r'D:\wt',
          cwd: r'D:\wt\fushi',
          stateDir: r'C:\L\fushi-heavy',
          environment: const <String, String>{},
          pluginKey: 'abc',
        )!.cwd,
        'C:/L/fushi-heavy/analyze-101-abc/fushi',
      );
    });

    test('这个仓库：fushi_lints 是插件，它的依赖覆盖也算进内容键（BUG-6161）', () {
      expect(heavyAnalyzePluginDirs(Directory.current.parent.path), <Matcher>[
        endsWith('/packages/fushi_lints'),
        endsWith('/third_party/analysis_server_plugin'),
      ]);
    });
  });
}
