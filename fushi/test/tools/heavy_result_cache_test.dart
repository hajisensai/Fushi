// tool/test_flow/heavy_result_cache.dart: green test / analyze results
// remembered by content, answered without queueing.

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../tool/sched/sched_launch.dart' show kSchedScopeEnv;
import '../../tool/sched/sched_model.dart'
    show
        kSchedAssistCloudEnv,
        kSchedGateCodexEnv,
        kSchedNoCloudEnv,
        kSchedPriorityEnv;
import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_exit_codes.dart';
import '../../tool/test_flow/heavy_result_cache.dart';
import '../../tool/test_flow/heavy_urgent.dart' show kSchedUrgentEnv;
import '../helpers/ast_receiver.dart' show receiverOf;
import '../helpers/dart_decl_ast.dart' show nodesOf;

bool _cacheable(
  List<String> argv, {
  HeavyKind kind = HeavyKind.test,
  List<String> own = const <String>[],
  Map<String, String> env = const <String, String>{},
  String? skip,
}) => heavyResultCacheable(
  kind: kind,
  argv: argv,
  own: own,
  environment: env,
  leaseSkipReason: skip,
);

HeavyCachedResult _result(DateTime at) => HeavyCachedResult(
  at: at,
  label: 'flutter test test/a_test.dart',
  ranS: 42,
  where: 'here',
  checkout: 'D:/wt/a',
  tail: '00:12 +7: All tests passed!',
);

Future<String> _git(Directory repo, List<String> args) async {
  final ProcessResult r = await Process.run('git', <String>[
    '-C',
    repo.path,
    ...args,
  ]);
  expect(r.exitCode, 0, reason: '${r.stderr}');
  return (r.stdout as String).trim();
}

void main() {
  group('heavyResultCacheable', () {
    test('test and analyze runs are cacheable', () {
      expect(_cacheable(<String>['flutter', 'test', 'a_test.dart']), isTrue);
      expect(
        _cacheable(<String>['flutter', 'analyze'], kind: HeavyKind.analyze),
        isTrue,
      );
    });

    test('builds and other commands are not', () {
      expect(
        _cacheable(<String>['flutter', 'build', 'apk'], kind: HeavyKind.build),
        isFalse,
      );
      expect(_cacheable(<String>['x'], kind: HeavyKind.other), isFalse);
    });

    test('runs that write files the caller wants are not', () {
      expect(_cacheable(<String>['flutter', 'test', '--coverage']), isFalse);
      expect(
        _cacheable(<String>['flutter', 'test', '--update-goldens']),
        isFalse,
      );
      expect(
        _cacheable(<String>['flutter', 'test', '--coverage=out']),
        isFalse,
      );
    });

    test(
      'runs whose report the caller reads from a file or as JSON are not',
      () {
        // A hit only repeats a text tail: the json file would be missing / stale
        // and stdout would not be JSON.
        for (final List<String> extra in <List<String>>[
          <String>['--file-reporter', 'json:out.json'],
          <String>['--file-reporter=json:out.json'],
          <String>['-r', 'json'],
          <String>['--reporter', 'json'],
          <String>['--reporter=json'],
          <String>['-rjson'],
          <String>['--machine'],
        ]) {
          expect(
            _cacheable(<String>['flutter', 'test', ...extra, 'a_test.dart']),
            isFalse,
            reason: extra.join(' '),
          );
        }
        expect(
          _cacheable(<String>['flutter', 'test', '-r', 'expanded']),
          isTrue,
        );
        expect(
          _cacheable(<String>[
            'flutter',
            'analyze',
            '--write=issues.txt',
          ], kind: HeavyKind.analyze),
          isFalse,
        );
      },
    );

    test(
      'runs a project variable tells to write vectors / previews are not',
      () {
        final List<String> argv = <String>['flutter', 'test', 'a_test.dart'];
        for (final String name in <String>[
          'SRS_STUDY_VECTORS_WRITE',
          'FUSHI_SRS_PREVIEW_OUT',
          'FUSHI_PREVIEW',
          'FUSHI_DESIGN_PREVIEW_OUT',
          'FUSHI_SRS_HTML_SHOTS_OUT',
          'FUSHI_VECTORS_OUT',
        ]) {
          expect(
            _cacheable(argv, env: <String, String>{name: '1'}),
            isFalse,
            reason: name,
          );
        }
        // Switched off explicitly / an unrelated variable: still cacheable.
        expect(
          _cacheable(
            argv,
            env: <String, String>{'SRS_STUDY_VECTORS_WRITE': '0'},
          ),
          isTrue,
        );
        expect(
          _cacheable(argv, env: <String, String>{'OTHER_OUT': '1'}),
          isTrue,
        );
      },
    );

    test('--no-cache, FUSHI_HEAVY_CACHE=off, CI, FUSHI_HEAVY=off opt out', () {
      final List<String> argv = <String>['flutter', 'test'];
      expect(_cacheable(argv, own: <String>['--no-cache']), isFalse);
      expect(
        _cacheable(argv, env: <String, String>{'FUSHI_HEAVY_CACHE': 'OFF'}),
        isFalse,
      );
      expect(_cacheable(argv, skip: 'CI'), isFalse);
      expect(_cacheable(argv, skip: 'FUSHI_HEAVY=off'), isFalse);
    });
  });

  test('heavyReadsAssetBundle: every test run but `dart test`', () {
    for (final List<String> argv in <List<String>>[
      <String>['dart', 'test', 'a_test.dart'],
      <String>[r'D:\sdk\bin\dart.exe', 'test'],
      <String>['/sdk/bin/dart', 'test'],
    ]) {
      expect(heavyReadsAssetBundle(argv), isFalse, reason: '$argv');
    }
    for (final List<String> argv in <List<String>>[
      <String>['flutter', 'test', 'a_test.dart'],
      <String>[r'D:\sdk\bin\flutter.bat', 'test'],
      // It may start `flutter test` itself.
      <String>['dart', 'run', 'tool/x.dart'],
      <String>['bash', 'x.sh'],
    ]) {
      expect(heavyReadsAssetBundle(argv), isTrue, reason: '$argv');
    }
  });

  group('heavyResultKey', () {
    test('differs by tree, argv and directory; stable otherwise', () {
      String key({
        String tree = 'aaa',
        List<String> argv = const <String>['flutter', 'test'],
        String cwd = 'fushi',
      }) => heavyResultKey(tree: tree, argv: argv, cwdInCheckout: cwd);

      expect(key(), key());
      expect(key(tree: 'bbb'), isNot(key()));
      expect(
        key(argv: <String>['flutter', 'test', 'x_test.dart']),
        isNot(key()),
      );
      expect(key(cwd: 'packages/fushi_core'), isNot(key()));
    });

    test(
      'a variable that gates tests splits the key; tooling knobs do not',
      () {
        String key(Map<String, String> env) => heavyResultKey(
          tree: 'aaa',
          argv: const <String>['flutter', 'test'],
          cwdInCheckout: 'fushi',
          environment: env,
        );

        final String bare = key(const <String, String>{});
        // A green run with the ffmpeg / real-DB / id_audit tests skipped says
        // nothing about a run that turns them on.
        for (final String gate in <String>[
          'FUSHI_TEST_FFMPEG',
          'FUSHI_SRS_REAL_DB',
          'FUSHI_FSRS_ID_AUDIT',
          'FUSHI_FLUTTER',
        ]) {
          expect(key(<String, String>{gate: '1'}), isNot(bare), reason: gate);
        }
        expect(
          key(<String, String>{'FUSHI_TEST_FFMPEG': 'a'}),
          isNot(key(<String, String>{'FUSHI_TEST_FFMPEG': 'b'})),
        );
        // How heavy / dist / bug tooling runs, and non-project variables, do
        // not change the conclusion.
        expect(
          key(<String, String>{
            'FUSHI_HEAVY_OFFLOAD': 'off',
            'FUSHI_HEAVY_SLOTS': '3',
            'FUSHI_DIST_CONFIG': 'x.json',
            'FUSHI_BUG_BASE': 'origin/develop',
            for (final String name in <String>[
              kSchedUrgentEnv,
              kSchedPriorityEnv,
              kSchedNoCloudEnv,
              kSchedAssistCloudEnv,
              kSchedGateCodexEnv,
              kSchedScopeEnv,
            ])
              name: 'set',
            'PATH': '/bin',
            'TEMP': 'C:/t',
          }),
          bare,
        );
        // Order-independent.
        expect(
          key(<String, String>{'FUSHI_A': '1', 'SRS_B': '2'}),
          key(<String, String>{'SRS_B': '2', 'FUSHI_A': '1'}),
        );
      },
    );
  });

  test(
    'no test and no code under test reads a variable that is left out of the '
    'key',
    () {
      final ProcessResult r = Process.runSync('git', <String>[
        'grep',
        '-nI',
        '--untracked',
        for (final String p in kHeavyKeyIgnoredEnvPrefixes) ...<String>[
          '-e',
          '[\'"]$p',
        ],
        '--',
        'fushi/test',
        'fushi/lib',
        'packages',
        'native',
        ':(exclude)fushi/test/tools',
        // Theirs: it runs heavy.dart in a checkout of its own.
        ':(exclude)fushi/test/helpers/heavy_entry_fixture.dart',
        ':(exclude)*.md',
      ], workingDirectory: '..');
      expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
    },
  );

  // A variable that points a test at a library or gates it decides what a green
  // is of; one that says where the machine keeps things does not.
  test(
    'every variable our Dart code reads is in the key, or the machine\'s',
    () {
      const Set<String> machine = <String>{
        'APPDATA', 'AT_SPI_BUS_ADDRESS', 'CARGO_TARGET_DIR', //
        'CLAUDE_CODE_REMOTE',
        'DISPLAY',
        'FLATPAK_ID',
        'FLUTTER_ROOT',
        'FLUTTER_TEST',
        'GDK_BACKEND', 'GH_TOKEN', 'GIT_CEILING_DIRECTORIES', 'GITHUB_ENV',
        'GITHUB_OUTPUT', 'GITHUB_PATH', 'HOME', 'HTTPS_PROXY', 'HTTP_PROXY',
        'JAVA_HOME', 'LOCALAPPDATA', 'NO_PROXY', 'NODE_OPTIONS', 'PATH',
        'PATHEXT', 'PROCESSOR_ARCHITECTURE', 'PROCESSOR_ARCHITEW6432',
        'PROCESSOR_IDENTIFIER', 'PYTHONPATH', 'PYTHONUTF8', 'PROGRAMFILES',
        'PROGRAMW6432', 'SIMULATOR_MODEL_IDENTIFIER', 'SYSTEMROOT', 'TEMP',
        'TMP', 'TMPDIR', 'USER', 'USERNAME', 'USERPROFILE', 'UV_CACHE_DIR',
        'UV_PYTHON_INSTALL_DIR', 'WAYLAND_DISPLAY', 'WINDIR', 'XDG_CACHE_HOME',
        'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_DOCUMENTS_DIR',
        'XDG_DOWNLOAD_DIR', 'XDG_SESSION_TYPE', 'XDG_STATE_HOME',
      };
      final ProcessResult r = Process.runSync('git', <String>[
        'grep',
        '-lzF',
        'Platform.environment',
        '--',
        'fushi/test/*.dart',
        'fushi/lib/*.dart',
        'packages/*.dart',
        ':(exclude)*_windows_test.dart',
      ], workingDirectory: '..');
      // Platform.environment['X'], Platform.environment.containsKey('X').
      final Set<String> read = <String>{};
      for (final String f in '${r.stdout}'.split('\x00')) {
        if (f.isEmpty) continue;
        final CompilationUnit unit = parseString(
          content: File('../$f').readAsStringSync(),
          throwIfDiagnostics: false,
        ).unit;
        for (final Expression e in nodesOf<Expression>(unit)) {
          if ('${receiverOf(e)}' != 'Platform.environment') continue;
          final Object? name = switch (e) {
            IndexExpression(:final Expression index) => index,
            MethodInvocation(
              :final SimpleIdentifier methodName,
              :final ArgumentList argumentList,
            )
                when methodName.name == 'containsKey' =>
              argumentList.arguments.single,
            _ => null,
          };
          if (name case SimpleStringLiteral(:final String value)) {
            read.add(value);
          }
        }
      }
      expect(read, contains('CHROME_EXECUTABLE'));
      final Set<String> keyed = heavyResultKeyEnvironment(<String, String>{
        for (final String n in read) n: '1',
      }).keys.toSet();
      expect(
        read
            .where(
              (String n) =>
                  !keyed.contains(n) &&
                  !machine.contains(n.toUpperCase()) &&
                  !kHeavyKeyIgnoredEnvPrefixes.any(n.startsWith),
            )
            .toList(),
        isEmpty,
      );
      expect(keyed, isNot(contains('PATH')));
    },
  );

  group('heavyCwdInCheckout', () {
    test('relative path inside, null outside', () {
      expect(heavyCwdInCheckout('/r/wt', '/r/wt'), '');
      expect(heavyCwdInCheckout('/r/wt/fushi', '/r/wt'), 'fushi');
      expect(heavyCwdInCheckout('/r/wt/fushi/', '/r/wt/'), 'fushi');
      expect(heavyCwdInCheckout('/r/wtx/fushi', '/r/wt'), isNull);
      expect(heavyCwdInCheckout('/elsewhere', '/r/wt'), isNull);
    });
  });

  group('result files', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('heavy_result_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('a written result is read back', () {
      final DateTime now = DateTime.utc(2026, 11, 22, 12);
      writeHeavyResult(dir, 'k1', _result(now), now: now);
      final HeavyCachedResult? r = readHeavyResult(
        dir,
        'k1',
        now: now.add(const Duration(minutes: 5)),
      );
      expect(r, isNotNull);
      expect(r!.ranS, 42);
      expect(r.tail, contains('All tests passed'));
      final String said = r.describe(now.add(const Duration(minutes: 5)));
      expect(said, contains('CACHED PASS'));
      expect(said, contains('5 min ago'));
      expect(said, contains('--no-cache'));
    });

    test('unknown key and expired result read as null', () {
      final DateTime now = DateTime.utc(2026, 11, 22, 12);
      expect(readHeavyResult(dir, 'nope', now: now), isNull);
      writeHeavyResult(dir, 'k2', _result(now), now: now);
      expect(
        readHeavyResult(
          dir,
          'k2',
          now: now.add(kHeavyResultTtl + const Duration(minutes: 1)),
        ),
        isNull,
      );
    });

    test('a corrupt file reads as null', () {
      Directory('${dir.path}/$kHeavyResultDir').createSync(recursive: true);
      File('${dir.path}/$kHeavyResultDir/bad.json').writeAsStringSync('{x');
      expect(readHeavyResult(dir, 'bad', now: DateTime.now()), isNull);
    });
  });

  test('HeavyOutputTail keeps the last lines without ANSI codes', () {
    final HeavyOutputTail t = HeavyOutputTail();
    for (int i = 0; i < 40; i++) {
      t.add('line $i\n'.codeUnits);
    }
    t.add('\x1B[32m00:03 +40: All tests passed!\x1B[0m\n'.codeUnits);
    final List<String> lines = t.text.split('\n');
    expect(lines.length, kHeavyResultTailLines);
    expect(lines.last, '00:03 +40: All tests passed!');
  });

  test('heavyRememberedOutput keeps every line [keep] accepts before the '
      'tail, so a hit repeats an analyze\'s issues however long its output '
      '(review of #4794)', () {
    final List<String> run = <String>[
      'Analyzing fushi...',
      '   info • A • lib/a.dart:1:1 • x',
      for (int i = 0; i < 40; i++) 'progress $i',
      '   info • B • lib/b.dart:2:1 • y',
      '2 issues found. (ran in 3.0s)',
    ];
    bool issue(String l) => l.contains(' • ');
    final List<String> kept = heavyRememberedOutput(
      run,
      keep: issue,
    ).split('\n');
    expect(kept.first, '   info • A • lib/a.dart:1:1 • x');
    expect(kept.where(issue), hasLength(2));
    expect(kept.last, '2 issues found. (ran in 3.0s)');
    expect(kept, hasLength(1 + kHeavyResultTailLines));
    expect(
      heavyRememberedOutput(run).split('\n'),
      hasLength(kHeavyResultTailLines),
      reason: 'without keep: the tail only',
    );
    // Bytes in pieces, a line split across them, CRLF: the same lines.
    final HeavyOutputTail t = HeavyOutputTail(keep: issue);
    final List<int> bytes = utf8.encode('${run.join('\r\n')}\r\n');
    for (int i = 0; i < bytes.length; i += 7) {
      t.add(bytes.sublist(i, i + 7 > bytes.length ? bytes.length : i + 7));
    }
    expect(t.text, heavyRememberedOutput(run, keep: issue));
  });

  group('heavyWorkingTree', () {
    late Directory repo;
    late Directory scratch;

    setUp(() async {
      repo = Directory.systemTemp.createTempSync('heavy_tree_repo_');
      scratch = Directory.systemTemp.createTempSync('heavy_tree_scratch_');
      await _git(repo, <String>['init', '-q']);
      await _git(repo, <String>['config', 'user.email', 't@example.com']);
      await _git(repo, <String>['config', 'user.name', 't']);
      File('${repo.path}/.gitignore').writeAsStringSync('build/\n');
      File('${repo.path}/a.dart').writeAsStringSync('a');
      await _git(repo, <String>['add', '-A']);
      await _git(repo, <String>['commit', '-qm', 'init']);
    });
    tearDown(() {
      repo.deleteSync(recursive: true);
      scratch.deleteSync(recursive: true);
    });

    test('follows edits and untracked files, ignores ignored ones, '
        'leaves the index alone', () async {
      final String? clean = await heavyWorkingTree(repo.path, scratch: scratch);
      expect(clean, await _git(repo, <String>['rev-parse', 'HEAD^{tree}']));

      Directory('${repo.path}/build').createSync();
      File('${repo.path}/build/out.bin').writeAsStringSync('x');
      expect(await heavyWorkingTree(repo.path, scratch: scratch), clean);

      File('${repo.path}/a.dart').writeAsStringSync('b');
      final String? edited = await heavyWorkingTree(
        repo.path,
        scratch: scratch,
      );
      expect(edited, isNot(clean));

      File('${repo.path}/new.dart').writeAsStringSync('n');
      final String? untracked = await heavyWorkingTree(
        repo.path,
        scratch: scratch,
      );
      expect(untracked, isNot(edited));

      // The real index still has nothing staged.
      expect(await _git(repo, <String>['diff', '--cached', '--name-only']), '');
      expect(scratch.listSync(), isEmpty);
    });

    // A same-size edit landing in the same second as the commit that wrote the
    // index is only caught by git's racy-entry check, which compares entries
    // with the index file's mtime. Pinned here with explicit timestamps (and
    // ctime out of the picture), so it does not depend on scheduling: the copy
    // the tree is computed from must keep the index's mtime.
    test('sees a same-size edit within the index\'s own second', () async {
      await _git(repo, <String>['config', 'core.trustctime', 'false']);
      final DateTime second = DateTime.fromMillisecondsSinceEpoch(
        (DateTime.now().millisecondsSinceEpoch ~/ 1000 - 100) * 1000,
      );
      final File a = File('${repo.path}/a.dart');
      final File index = File('${repo.path}/.git/index');
      a.setLastModifiedSync(second);
      await _git(repo, <String>['add', '-A']);
      await _git(repo, <String>['commit', '-qm', 'stamp', '--allow-empty']);
      index.setLastModifiedSync(second);
      final String? clean = await heavyWorkingTree(repo.path, scratch: scratch);
      expect(clean, await _git(repo, <String>['rev-parse', 'HEAD^{tree}']));

      a.writeAsStringSync('b');
      a.setLastModifiedSync(second);
      index.setLastModifiedSync(second);
      expect(await heavyWorkingTree(repo.path, scratch: scratch), isNot(clean));
    });

    test('null outside a repository', () async {
      final Directory plain = Directory.systemTemp.createTempSync('heavy_np_');
      try {
        expect(await heavyWorkingTree(plain.path, scratch: scratch), isNull);
      } finally {
        plain.deleteSync(recursive: true);
      }
    });
  });

  group('the tree a run ended on (2026-12-02: a worktree removed mid-run '
      'answered "No issues found!" and that green was kept)', () {
    test('gone, changed, same, unchecked', () {
      expect(
        heavyTreeAfterRun(before: 'a', after: 'a', exists: false),
        HeavyTreeAfterRun.gone,
      );
      expect(
        heavyTreeAfterRun(before: null, after: null, exists: false),
        HeavyTreeAfterRun.gone,
      );
      expect(
        heavyTreeAfterRun(before: 'a', after: 'b', exists: true),
        HeavyTreeAfterRun.changed,
      );
      expect(
        heavyTreeAfterRun(before: 'a', after: null, exists: true),
        HeavyTreeAfterRun.changed,
        reason: 'no longer fingerprinted: not provably the same',
      );
      expect(
        heavyTreeAfterRun(before: 'a', after: 'a', exists: true),
        HeavyTreeAfterRun.same,
      );
      expect(
        heavyTreeAfterRun(before: null, after: null, exists: true),
        HeavyTreeAfterRun.unchecked,
      );
    });

    test('a tree gone fails the run whatever it said; a green on a changed '
        'tree is no verdict; only the same tree is remembered', () {
      for (final int code in <int>[kHeavyOkExit, kHeavyRedExit, 79]) {
        expect(
          heavySettledExit(code, HeavyTreeAfterRun.gone),
          kHeavyTreeGoneExit,
        );
        expect(heavySettledExit(code, HeavyTreeAfterRun.same), code);
        expect(heavySettledExit(code, HeavyTreeAfterRun.unchecked), code);
      }
      expect(
        heavySettledExit(kHeavyOkExit, HeavyTreeAfterRun.changed),
        kHeavyTreeChangedExit,
      );
      expect(
        heavySettledExit(kHeavyRedExit, HeavyTreeAfterRun.changed),
        kHeavyRedExit,
        reason: 'a red stays red',
      );
      expect(heavyMayRemember(HeavyTreeAfterRun.same), isTrue);
      for (final HeavyTreeAfterRun t in <HeavyTreeAfterRun>[
        HeavyTreeAfterRun.changed,
        HeavyTreeAfterRun.gone,
        HeavyTreeAfterRun.unchecked,
      ]) {
        expect(heavyMayRemember(t), isFalse, reason: '$t');
      }
      expect(kHeavyTreeChangedExit, isNot(kHeavyOkExit));
      expect(kHeavyTreeGoneExit, isNot(kHeavyOkExit));
    });

    test('what heavy.dart itself writes into a checkout while it runs is '
        'ignored by this repo, so it never reads as the tree changing', () {
      // heavy_job.dart: the worktree lock and its holder record.
      final ProcessResult r = Process.runSync('git', <String>[
        'check-ignore',
        '--no-index',
        '../.codex-test/heavy/worktree.lock',
        '../.codex-test/heavy/worktree.json',
      ]);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(
        const LineSplitter().convert('${r.stdout}'),
        hasLength(2),
        reason: 'both ignored',
      );
    });

    test('heavyChangedFiles lists the files differing between two trees and '
        'formatHeavyChangedFiles caps long lists', () async {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'heavy_changed_files_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final Directory repo = Directory('${tmp.path}/repo')..createSync();
      final Directory scratch = Directory('${tmp.path}/scratch');
      await _git(repo, <String>['init', '-q']);
      File('${repo.path}/a.txt').writeAsStringSync('1');
      File('${repo.path}/b.txt').writeAsStringSync('1');
      final String before = (await heavyWorkingTree(
        repo.path,
        scratch: scratch,
      ))!;
      expect(await heavyChangedFiles(repo.path, before, before), isEmpty);

      File('${repo.path}/a.txt').writeAsStringSync('2');
      File('${repo.path}/c.txt').writeAsStringSync('3');
      final String after = (await heavyWorkingTree(
        repo.path,
        scratch: scratch,
      ))!;
      expect(await heavyChangedFiles(repo.path, before, after), <String>[
        'a.txt',
        'c.txt',
      ]);
      expect(formatHeavyChangedFiles(const <String>[]), '');
      expect(
        formatHeavyChangedFiles(const <String>['a.txt', 'b.txt']),
        'a.txt, b.txt',
      );
      expect(
        formatHeavyChangedFiles(const <String>['1', '2', '3', '4', '5', '6']),
        '1, 2, 3, 4, 5, ... (+1 more)',
      );
    });
  });
}
