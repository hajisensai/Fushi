// `SchedDaemon(stateDir: Directory('sched'))` 只为断言相对 state 目录在构造时就被拒
// （throwsArgumentError），列不到它的父目录 fushi/。
// tests-for-changes-ignore: fushi
// Guard: the scheduler daemon depends on no working directory.
//
// The daemon runs from a kernel under <state>/sched/bin with <state>/sched
// as its cwd, outside every checkout (sched_launch.dart). 2026-11-30 the
// first live run failed every trusted take with `PathNotFoundException:
// tool/dist_test/worker_slot.sh`: a resource found relative to the cwd /
// the running script. The rule now: repo files the daemon needs are listed
// in kSchedResourceFiles, bundled next to the kernel and loaded once at
// start; every path the daemon gets from outside (wire fields, the workers
// config, the state dir) must be absolute. This file keeps it that way:
// a new cwd- or script-relative lookup in the daemon's code is red here.

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_protocol.dart';
import '../helpers/source_guard.dart';

/// The files `dart compile kernel tool/sched.dart` takes in: tool/sched.dart
/// and its relative imports, transitively.
List<String> _daemonClosure() {
  final Set<String> seen = <String>{};
  final List<Uri> todo = <Uri>[
    Directory.current.uri.resolve('tool/sched.dart'),
  ];
  while (todo.isNotEmpty) {
    final Uri u = todo.removeLast();
    final String path = u.toFilePath();
    if (!seen.add(path)) continue;
    final File f = File(path);
    if (!f.existsSync()) continue;
    final CompilationUnit unit = parseString(
      content: f.readAsStringSync(),
      throwIfDiagnostics: false,
    ).unit;
    for (final Directive d in unit.directives) {
      final String? uri = switch (d) {
        ImportDirective() => d.uri.stringValue,
        ExportDirective() => d.uri.stringValue,
        PartDirective() => d.uri.stringValue,
        _ => null,
      };
      if (uri == null || uri.contains(':')) continue;
      todo.add(u.resolve(uri));
    }
  }
  return seen.toList()..sort();
}

/// Lookups that depend on where the process stands or where its script is.
final RegExp _cwdLookup = RegExp(
  r'''Directory\.current|Platform\.script|'''
  r'''\b(?:File|Directory|Link)\(\s*['"](?![$/])''',
);

/// The occurrences that are allowed, per file (relative to fushi/), with
/// why each never runs inside the daemon or never sees a relative path.
const Map<String, int> _allowed = <String, int>{
  // _serve: only `dart tool/sched.dart serve` from source without
  // --resources falls back to this script's tool/; a kernel always gets
  // --resources from its launcher.
  'tool/sched.dart': 1,
  // schedToolDir: the client finding its own checkout's tool/.
  'tool/sched/sched_launch.dart': 3,
  // locateCheckoutRoot (client side).
  'tool/test_flow/heavy_job.dart': 1,
  // heavyWorktreeKey resolves a relative root; the daemon gets absolute ones
  // only (schedWirePath checks before SchedWorktree.of is made).
  'tool/test_flow/heavy_worktree_key.dart': 1,
  // lockSaying writes who holds the lock, for people to read (the script's
  // name and the directory it runs in); nothing is looked up by either.
  'tool/test_flow/said_lock.dart': 2,
  // selfCommand / selfToolDir: a queued client starting itself again
  // (heavy_aside.dart, disk_room.dart). The daemon's closure takes only
  // selfDart from there, which looks nothing up.
  'tool/test_flow/self_program.dart': 2,
  // _resolvePosix: execvp's own rule, which Process.start would apply to the
  // same arguments -- an exe with a `/` or an empty PATH entry stands for
  // the child's working directory, this process's when none is given. No
  // repo file is looked up there: the daemon's local steps
  // (sched_local_runner.dart) give an absolute workingDirectory (the
  // checkout / its fushi/), the ssh transport a PATH name. PR #4821 brought
  // this file into the closure.
  'tool/test_flow/step_processes.dart': 2,
  // listTestSuiteBytes: the suites on disk of the checkout a CI shard or
  // update_suite_timings.dart runs in (from fushi/). The daemon's closure
  // takes only the weighing from this file, on paths it is given.
  'tool/test_flow/suite_timings.dart': 1,
};

void main() {
  test('no cwd- or script-relative lookup in the daemon closure', () {
    final String root = Directory.current.absolute.path.replaceAll(r'\', '/');
    final Map<String, int> found = <String, int>{};
    final List<String> lines = <String>[];
    for (final String path in _daemonClosure()) {
      final String rel = path.replaceAll(r'\', '/').substring(root.length + 1);
      int n = 0;
      // Comments masked (same length, same line breaks), code and string
      // literals kept: a relative literal in File('...') is what we look for.
      final List<String> src = maskComments(
        File(path).readAsStringSync(),
      ).split('\n');
      for (int i = 0; i < src.length; i++) {
        final String l = src[i];
        if (_cwdLookup.hasMatch(l)) {
          n++;
          lines.add('$rel:${i + 1}: ${l.trim()}');
        }
      }
      if (n > 0) found[rel] = n;
    }
    expect(
      found,
      _allowed,
      reason:
          'the daemon runs with <state>/sched as its cwd, outside every '
          'checkout: a repo file it needs goes into kSchedResourceFiles '
          '(sched_launch.dart; bundled and loaded at start), a path it '
          'receives must be absolute. Found:\n${lines.join('\n')}',
    );
  });

  test('every bundled resource exists and counts in the build hash', () {
    for (final String rel in kSchedResourceFiles) {
      expect(File('tool/$rel').existsSync(), isTrue, reason: rel);
    }
  });

  test('paths reach the daemon absolute or not at all', () {
    final List<String> args = schedServeArgs(
      stateDir: Directory('state'),
      hash: 'h',
      resources: Directory('res'),
      environment: <String, String>{
        'FUSHI_DIST_CONFIG': 'workers.local.json',
        'FUSHI_HEAVY_SLOTS': '2',
      },
    );
    String value(String prefix) =>
        args.firstWhere((String a) => a.startsWith(prefix)).split('=').last;
    expect(File(value('--state=')).isAbsolute, isTrue);
    expect(File(value('--resources=')).isAbsolute, isTrue);
    expect(File(value('--env=FUSHI_DIST_CONFIG=')).isAbsolute, isTrue);
    expect(args, contains('--env=FUSHI_HEAVY_SLOTS=2'));

    expect(() => schedWirePath('cwd', 'fushi'), throwsFormatException);
    expect(
      schedWirePath('cwd', Directory.systemTemp.absolute.path),
      Directory.systemTemp.absolute.path,
    );
    expect(schedWirePath('worktreeRoot', null), isNull);

    expect(
      () => SchedDaemon(
        stateDir: Directory('sched'),
        remotes: (String _) => const <Never>[],
      ),
      throwsArgumentError,
      reason: 'a relative state dir',
    );
    expect(
      () => SchedDaemon(stateDir: Directory.systemTemp.absolute),
      throwsArgumentError,
      reason: 'neither resources nor injected remotes',
    );
  });
}
