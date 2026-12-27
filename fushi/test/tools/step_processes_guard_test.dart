// tests-for-changes: fushi/tool/**
// Ratchet: under fushi/tool/ every process is started through
// tool/test_flow/step_processes.dart (StepProcesses / inStepProcesses; its
// Windows half, step_processes_windows.dart, is the only CreateProcessW), so
// that what it starts in turn ends with it -- after a normal end too -- and
// nothing is ended by "the tree as it is at this moment" (killProcessTree):
// a child whose parent already exited is no longer in that tree.
//
// 背景（2026-12-02）：self-mac 上约 10 个父进程已退的 flutter_tester（各占
// 0.6–1.2 GB）。sched_local_runner / heavy.dart 改走 StepProcesses 之后，
// 复审（PR #4821）又在 pre_push_check、flutter_test_failures、dist_test、
// comprehensive_test_executor、host_native_libs 等处找到同类的直接
// Process.start + killProcessTree：按类收口——tool/ 里除 step_processes.dart
// 外不直接 Process.start、不按当时的进程树杀，守卫按调用结构判。
//
// Structural exceptions:
//   * a start with `mode: ProcessStartMode.detached` (or detachedWithStdio):
//     meant to outlive this tool (the scheduler daemon), so not a step --
//     but only of a program itself, never of a shell or batch file
//     (cmd / powershell / pwsh / bash / sh, .bat / .cmd, runInShell): a
//     detached process has no console on Windows, and every console program
//     a shell then starts gets a visible window of its own (2026-12-04,
//     no_console_window_test.dart);
//   * the [_allowed] table of short probes, each with why. Every entry must
//     still match exactly one site (a stale one is red), so the table only
//     shrinks. It holds no "not converted yet" debt: the last two (the ssh
//     transport's start and kill, sched_remote_ssh.dart / sched_proc.dart)
//     went through StepProcesses on 2026-12-02.
// Process.run / runSync are not covered: they return only once the command
// exited and give no handle to end it with -- the form for a query whose
// output is read (git, `flutter --version`, `cargo metadata`).
@TestOn('vm')
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:test/test.dart';

import '../helpers/source_mask.dart';

/// Why a site may start / end processes on its own.
enum _Why {
  /// A short probe: its exit is awaited (bounded), and it starts nothing
  /// meant to run long.
  probe,

  /// A worked-around defect, with its BUG: the site runs a supervisor that
  /// manages its own processes, and inside a step job it broke. Goes when
  /// the BUG is fixed.
  defect,
}

/// A site allowed to use a forbidden call: [file] (relative to fushi/),
/// [anchor] a text in the site ([_Use.site]) that singles it out.
typedef _Allowed = ({
  String call,
  String file,
  String anchor,
  _Why why,
  String reason,
});

const String _start = 'Process.start';
const String _kill = 'killProcessTree';

const List<_Allowed> _allowed = <_Allowed>[
  (
    call: _start,
    file: 'tool/sched/sched_exes.dart',
    anchor: "'--dump-dom'",
    why: _Why.probe,
    reason:
        'the headless-Chrome capability probe: about:blank, its exit '
        'awaited under a bounded timeout that ends the tree',
  ),
  (
    call: _kill,
    file: 'tool/sched/sched_exes.dart',
    anchor: 'Chrome starts renderer / GPU children',
    why: _Why.probe,
    reason: 'the same probe, past its timeout',
  ),
  (
    call: _start,
    file: 'tool/sched/sched_exes.dart',
    anchor: "'-NonInteractive'",
    why: _Why.probe,
    reason:
        'the DPAPI / WMI ability probes: one PowerShell statement that '
        'starts nothing, its exit awaited under a bounded timeout that '
        'kills it',
  ),
  (
    call: _start,
    file: 'tool/sched/sched_dist_job.dart',
    anchor: "'hash-object'",
    why: _Why.probe,
    reason: 'git plumbing fed on stdin; starts no process of its own',
  ),
  (
    call: _start,
    file: 'tool/local_gate.dart',
    anchor: "'--batch'",
    why: _Why.probe,
    reason:
        'git cat-file --batch reading the BUG files of two commits, fed on '
        'stdin; starts no process of its own',
  ),
  (
    call: _start,
    file: 'tool/local_gate.dart',
    anchor: 'BUG-5918: not a step job',
    why: _Why.defect,
    reason:
        'BUG-5918: local_gate runs dist_test / heavy, which put themselves '
        'in a Job Object of their own; started inside a step job, both '
        'dist_test clients of a gate run died mid-run (0xC0000409 / 255)',
  ),
  (
    call: _start,
    file: 'tool/sched/sched_auto_gate.dart',
    anchor: 'BUG-5918: the gate is not a step job',
    why: _Why.defect,
    reason:
        'BUG-5918 again, one level up: the scheduler daemon starts '
        'local_gate.dart itself for a pull request it claims; the gate and '
        'the dist_test runs under it are supervisors of their own and die '
        'inside a step job',
  ),
  (
    call: _kill,
    file: 'tool/sched/sched_auto_gate.dart',
    anchor: 'Ends a gate run by process tree',
    why: _Why.defect,
    reason:
        'the other half of the entry above: a gate run that is in no step '
        'job (BUG-5918) can only be ended by its process tree -- on a new '
        'push to its pull request, or when the daemon stops',
  ),
];

/// One use of a forbidden call: [line] 1-based, [invocation] the call as a
/// syntax-tree node (null for a tear-off or a name in a string), [site] its
/// statement's text (from the previous `;`: a member's signature, the comment
/// above it).
typedef _Use = ({int line, MethodInvocation? invocation, String site});

/// The forbidden calls by name, matched as whole identifiers ([_named]):
/// Dart's start, and Win32's (through dart:ffi).
const List<String> _startCall = <String>['Process.start', 'CreateProcessW'];
const List<String> _killCall = <String>[
  'killProcessTree',
  'killProcessTreeCounted',
];

bool _identifierChar(int c) =>
    c == 0x5f || // _
    c == 0x24 || // $
    (c >= 0x30 && c <= 0x39) ||
    (c >= 0x41 && c <= 0x5a) ||
    (c >= 0x61 && c <= 0x7a);

/// Where one of [names] stands in [source] as a whole identifier (not part
/// of a longer one), as (start, end), in source order.
List<(int, int)> _named(String source, List<String> names) {
  final List<(int, int)> out = <(int, int)>[];
  for (final String n in names) {
    for (int i = source.indexOf(n); i >= 0; i = source.indexOf(n, i + 1)) {
      final int end = i + n.length;
      if (i > 0 && _identifierChar(source.codeUnitAt(i - 1))) continue;
      if (end < source.length && _identifierChar(source.codeUnitAt(end))) {
        continue;
      }
      out.add((i, end));
    }
  }
  return out..sort(((int, int) a, (int, int) b) => a.$1 - b.$1);
}

/// The uses of [names] in [source] outside comments: line, trailing and
/// block comments alike, through the shared lexical mask
/// (helpers/source_mask.dart; same length, so an index into the masked
/// [code] is the same place in [source]). [_Use.site] is taken from
/// [source]: an allowed site's anchor may be the comment above it. The call
/// itself ([_Use.invocation]) is the parsed node whose method name ends where
/// the use does: its arguments are read from the syntax tree, never from the
/// text (a commented-out `// mode: ProcessStartMode.detached,` inside the
/// call is no argument).
List<_Use> _uses(String source, List<String> names) {
  final String code = maskComments(source);
  final Map<int, MethodInvocation> byNameEnd = <int, MethodInvocation>{
    for (final MethodInvocation m in _invocations(source)) m.methodName.end: m,
  };
  final List<_Use> out = <_Use>[];
  for (final (int mStart, int mEnd) in _named(code, names)) {
    final int lineStart = code.lastIndexOf('\n', mStart) + 1;
    // Skip an import's show list (up to the statement's start) and the
    // identifier's own declaration.
    final String statement = code.substring(
      code.lastIndexOf(';', mStart) + 1,
      mStart,
    );
    if (RegExp(r'^\s*import\s', multiLine: true).hasMatch(statement)) {
      continue;
    }
    final String before = code.substring(lineStart, mStart);
    if (RegExp(r'\b(?:void|int)\s+$').hasMatch(before)) continue;
    final MethodInvocation? invocation = byNameEnd[mEnd];
    final int end = invocation?.end ?? mEnd;
    out.add((
      line: '\n'.allMatches(source.substring(0, mStart)).length + 1,
      invocation: invocation,
      site: source.substring(source.lastIndexOf(';', mStart) + 1, end),
    ));
  }
  return out;
}

/// Every method / function call in [source], parsed (offsets into [source]).
List<MethodInvocation> _invocations(String source) {
  final _Invocations v = _Invocations();
  parseString(content: source, throwIfDiagnostics: false).unit.accept(v);
  return v.found;
}

class _Invocations extends RecursiveAstVisitor<void> {
  final List<MethodInvocation> found = <MethodInvocation>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    found.add(node);
    super.visitMethodInvocation(node);
  }
}

/// The named argument [label] of [call], or null.
Expression? _namedArgument(MethodInvocation call, String label) {
  for (final Argument a in call.argumentList.arguments) {
    if (a is NamedArgument && a.name.lexeme == label) {
      return a.argumentExpression;
    }
  }
  return null;
}

/// Whether [call] starts its process detached: its `mode:` argument names
/// ProcessStartMode.detached (or detachedWithStdio).
bool _isDetached(MethodInvocation? call) =>
    call != null &&
    (_namedArgument(
          call,
          'mode',
        )?.toSource().contains('ProcessStartMode.detached') ??
        false);

/// The shell or batch file a detached start [call] runs, or null when it
/// starts a program itself: its first positional argument as a string
/// literal naming cmd / powershell / pwsh / bash / sh or a .bat / .cmd, or
/// `runInShell: true`. Read from the syntax tree: the argument's value,
/// wherever the named arguments stand and whatever comments are in between.
String? _detachedShell(MethodInvocation call) {
  if (_namedArgument(call, 'runInShell') case BooleanLiteral(value: true)) {
    return 'a shell';
  }
  final Expression? first = call.argumentList.arguments
      .where((Argument a) => a is! NamedArgument)
      .firstOrNull
      ?.argumentExpression;
  final String? exe = switch (first) {
    SimpleStringLiteral(:final String value) => value,
    AdjacentStrings(:final String? stringValue) => stringValue,
    _ => null,
  };
  if (exe == null) return null;
  final String base = exe
      .replaceAll(r'\', '/')
      .split('/')
      .last
      .toLowerCase()
      .replaceFirst(RegExp(r'\.exe$'), '');
  const Set<String> shells = <String>{
    'cmd',
    'powershell',
    'pwsh',
    'bash',
    'sh',
  };
  if (shells.contains(base) || base.endsWith('.bat') || base.endsWith('.cmd')) {
    return exe;
  }
  return null;
}

/// Why each use in [source] (the file [rel]) breaks the rule, as
/// `rel:line: ...`; [matched] collects the [_allowed] entries used.
List<String> _violations(
  String rel,
  String source, {
  List<_Allowed> allowed = _allowed,
  Map<_Allowed, int>? matched,
}) {
  final List<String> out = <String>[];
  for (final (String name, List<String> pattern, Set<String> homes)
      in <(String, List<String>, Set<String>)>[
        (
          _start,
          _startCall,
          <String>{
            'tool/test_flow/step_processes.dart',
            'tool/test_flow/step_processes_windows.dart',
          },
        ),
        (_kill, _killCall, <String>{'tool/test_flow/suite_load_stall.dart'}),
      ]) {
    if (homes.contains(rel)) continue;
    for (final _Use u in _uses(source, pattern)) {
      if (name == _start && _isDetached(u.invocation)) {
        if (_detachedShell(u.invocation!) case final String shell) {
          out.add(
            '$rel:${u.line}: a detached start of $shell -- a detached '
            'process has no console on Windows and the console programs a '
            'shell starts each get a visible window; start the program '
            'itself detached (sched_launch.dart schedSpawnDetached)',
          );
        }
        continue;
      }
      final List<_Allowed> hits = <_Allowed>[
        for (final _Allowed a in allowed)
          if (a.call == name && a.file == rel && u.site.contains(a.anchor)) a,
      ];
      if (hits.length == 1) {
        matched?.update(hits.single, (int n) => n + 1, ifAbsent: () => 1);
        continue;
      }
      out.add(
        '$rel:${u.line}: $name${name == _start ? '' : '(...)'} outside '
        'tool/test_flow/step_processes.dart -- start it through '
        'StepProcesses / inStepProcesses and end it with StepProcesses.end',
      );
    }
  }
  return out;
}

void main() {
  final List<File> toolFiles =
      Directory('tool')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  String rel(File f) => f.path.replaceAll(r'\', '/');

  test('tool/ starts and ends processes only through StepProcesses', () {
    expect(toolFiles.length, greaterThan(50), reason: 'run from fushi/');
    final Map<_Allowed, int> matched = <_Allowed, int>{};
    final List<String> bad = <String>[
      for (final File f in toolFiles)
        ..._violations(rel(f), f.readAsStringSync(), matched: matched),
    ];
    expect(bad, isEmpty, reason: bad.join('\n'));
    for (final _Allowed a in _allowed) {
      expect(
        matched[a],
        1,
        reason:
            'exception ${a.file} (${a.anchor}) matches ${matched[a] ?? 0} '
            'site(s), not one: drop it when the site is gone, sharpen the '
            'anchor when it is ambiguous',
      );
    }
  });

  group('the rule itself', () {
    // The forms it has to catch, and those it must let through: the
    // mutation checks of the scanner, without editing a real tool file.
    test('a direct start of a long run is red', () {
      expect(
        _violations('tool/x.dart', '''
Future<void> f() async {
  final Process p = await Process.start('flutter', <String>[
    'test',
  ], runInShell: Platform.isWindows);
  await p.exitCode;
}
'''),
        hasLength(1),
      );
      // A tear-off hands the same start to someone else.
      expect(
        _violations('tool/x.dart', 'final start = Process.start;\n'),
        hasLength(1),
      );
      expect(
        _violations(
          'tool/x.dart',
          "import 'dart:io' as io;\nvoid f() => io.Process.start('cargo', []);\n",
        ),
        hasLength(1),
      );
      // A start of one's own through FFI is the same start.
      expect(
        _violations(
          'tool/x.dart',
          "final f = kernel32.lookupFunction<A, B>('CreateProcessW');\n",
        ),
        hasLength(1),
      );
    });

    test('ending by the momentary tree is red', () {
      expect(
        _violations(
          'tool/x.dart',
          'void f(Process p) => killProcessTree(p.pid);\n',
        ),
        hasLength(1),
      );
      expect(
        _violations('tool/x.dart', 'int n = killProcessTreeCounted(1);\n'),
        hasLength(1),
      );
    });

    test('detached starts, comments and the homes are not', () {
      expect(
        _violations('tool/x.dart', '''
Future<void> f() async {
  await Process.start(
    exe,
    args,
    mode: ProcessStartMode.detached,
  );
}
'''),
        isEmpty,
      );
      expect(
        _violations(
          'tool/x.dart',
          '/// Like Process.start, killProcessTree.\n',
        ),
        isEmpty,
      );
      // Block and trailing comments are comments too (the shared mask).
      expect(
        _violations(
          'tool/x.dart',
          '/* Process.start(exe, args)\n   killProcessTree(pid) */\n'
              'void f() {} // then Process.start(exe, args)\n',
        ),
        isEmpty,
      );
      // ... and a real call next to one is still seen.
      expect(
        _violations(
          'tool/x.dart',
          '/* a probe */ final start = Process.start; // no\n',
        ),
        hasLength(1),
      );
      expect(
        _violations(
          'tool/test_flow/step_processes.dart',
          "Future<void> f() => Process.start('perl', []);\n",
        ),
        isEmpty,
      );
      expect(
        _violations(
          'tool/test_flow/suite_load_stall.dart',
          'void killProcessTree(int root) {}\nvoid g() => killProcessTree(1);\n',
        ),
        isEmpty,
      );
      // The start's home ends by its unit (job / group), not by the tree.
      expect(
        _violations(
          'tool/test_flow/step_processes.dart',
          'void g(Process p) => killProcessTree(p.pid);\n',
        ),
        hasLength(1),
      );
    });

    test('a detached start of a shell or batch file is red, of a program '
        'is not', () {
      String detached(String target, [String extra = '']) =>
          '''
Future<void> f() async {
  await Process.start(
    $target,
    args,
    mode: ProcessStartMode.detached,$extra
  );
}
''';
      for (final String shell in <String>[
        "'cmd.exe'",
        "'cmd'",
        "'powershell.exe'",
        "'pwsh'",
        r"r'C:\tools\run.bat'",
        "'D:/sdk/bin/flutter.cmd'",
        '"bash"',
      ]) {
        expect(
          _violations('tool/x.dart', detached(shell)),
          hasLength(1),
          reason: shell,
        );
      }
      expect(
        _violations('tool/x.dart', detached('exe', '\n    runInShell: true,')),
        hasLength(1),
      );
      expect(_violations('tool/x.dart', detached('dart')), isEmpty);
      expect(_violations('tool/x.dart', detached("'dart.exe'")), isEmpty);
      // Read from the syntax tree, not the text: the target after a named
      // argument, a comment inside `runInShell:`, adjacent strings.
      expect(
        _violations('tool/x.dart', '''
Future<void> f() async {
  await Process.start(mode: ProcessStartMode.detached, 'cmd.exe', args);
}
'''),
        hasLength(1),
      );
      expect(
        _violations(
          'tool/x.dart',
          detached('exe', '\n    runInShell: /* on */ true,'),
        ),
        hasLength(1),
      );
      expect(
        _violations('tool/x.dart', detached("'power' 'shell.exe'")),
        hasLength(1),
      );
    });

    test('a commented-out detached mode does not make a start detached', () {
      // The text of the call contains `ProcessStartMode.detached`, the call
      // has no such argument: a plain start, red.
      expect(
        _violations('tool/x.dart', '''
Future<void> f() async {
  await Process.start(
    'flutter',
    args,
    // mode: ProcessStartMode.detached,
  );
}
'''),
        hasLength(1),
      );
    });

    test('an exception covers its own site only', () {
      const _Allowed probe = (
        call: _start,
        file: 'tool/x.dart',
        anchor: "'--probe'",
        why: _Why.probe,
        reason: 'test',
      );
      const String src = '''
Future<void> f() async {
  await Process.start('a', <String>['--probe']);
  await Process.start('flutter', <String>['test']);
}
''';
      final List<String> bad = _violations(
        'tool/x.dart',
        src,
        allowed: <_Allowed>[probe],
      );
      expect(bad, hasLength(1));
      expect(bad.single, startsWith('tool/x.dart:3:'));
      expect(
        _violations('tool/y.dart', src, allowed: <_Allowed>[probe]),
        hasLength(2),
      );
    });

    test('the scanner sees the real starts (it has not gone blind)', () {
      expect(
        _uses(
          File('tool/test_flow/step_processes.dart').readAsStringSync(),
          _startCall,
        ),
        isNotEmpty,
        reason: 'the POSIX start (perl)',
      );
      expect(
        _uses(
          File('tool/test_flow/step_processes_windows.dart').readAsStringSync(),
          _startCall,
        ),
        isNotEmpty,
        reason: 'the Windows start (CreateProcessW in its job)',
      );
      expect(
        _uses(
          File('tool/sched/sched_launch.dart').readAsStringSync(),
          _startCall,
        ).where((_Use u) => _isDetached(u.invocation)),
        isNotEmpty,
        reason: 'the scheduler daemon is the detached start this rule keeps',
      );
    });
  });
}
