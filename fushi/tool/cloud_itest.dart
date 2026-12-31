// Desktop integration tests of a pull request for a cloud session that writes
// code: the `itest` of tool/cloud_handoff.dart (docs/agent/cloud-units.md).
// The scheduler places an integration test on the owner's Windows machine or
// Mac only; a session's own jobs go to Linux cloud machines only
// (sched/sched_session_queue.dart), and that stays so. Here the owner's
// machine runs a pushed commit it has judged itself, and nothing the session
// sent but the number of the pull request and names from a list.
//
// What runs is the pull request's code, as the owner, exactly as in a gate:
// the app is built from it. So the caller has judged the pull request (author
// on the merge allowlist, no fork) and the owner has switched this on, and
// neither the list of files nor the isolated data root is a boundary against
// that code. What they are for is [cloudItestRefusal]'s to say.
//
// One commit all the way through: the one the judged answer of GitHub named.
// It is fetched, read, checked out and run by its id, so a push meanwhile
// changes nothing of the run. The tool that plans, queues and judges it is
// the owner's own dist_test.dart, not the pull request's.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'test_flow/dist_plan.dart';
import 'test_flow/dist_results.dart';
import 'test_flow/flutter_test_failure_filter.dart' show FlutterTestErrorEvent;
import 'test_flow/git_bash.dart' show resolveBash;
import 'test_flow/local_gate_lock.dart';

/// The most files of one ask: each is a launch of the app on every platform
/// of its entry, on the machine the owner works at.
const int kCloudItestFiles = 20;

/// The most minutes of one run, less than the scheduled task that serves the
/// sessions may take (tool/cloud_session/install_handoff_task.ps1): it ends
/// with a verdict and its log, not with the task.
const int kCloudItestMinutes = 240;

/// How many lines of a log's end go back to the session, each time.
const int _tailLines = 60;

/// Runs one command to its end, whatever its exit code.
typedef CloudItestRun =
    Future<ProcessResult> Function(
      String executable,
      List<String> args, {
      required String cwd,
      Map<String, String>? env,
      Duration? within,
    });

/// Why [files] is nothing an itest could be asked for; null: it is. Names
/// only, so the session's end can tell as well.
String? cloudItestFilesRefusal(List<String> files) {
  if (files.isEmpty || files.length > kCloudItestFiles) {
    return 'itest takes 1 to $kCloudItestFiles test files';
  }
  for (final String f in files) {
    if (!isDistItestPath(f) || !isSafeDistTestPath(f)) {
      return 'itest takes integration_test/..._test.dart as '
          '$kDistItestManifestPath writes it, not: '
          '${f.substring(0, min(f.length, 200))}';
    }
  }
  return files.toSet().length == files.length ? null : 'a file is named twice';
}

/// Why one of [files] may not run; null: all may. [develop] is develop's list
/// of integration tests; [head] the pull request's, [onHead] whether it has
/// the file as a plain one and [onDevelop] whether develop has anything there.
///
/// Develop's list decides. An entry of the pull request's own counts for one
/// kind of file: a new one, that develop does not have. That is the test it
/// brings along, which could otherwise never run before it is merged; and it
/// gives nothing away, for its author may as well write the same code into a
/// listed test, or into the app itself. A file that develop has and does not
/// list is left out on purpose (most of integration_test/ are probes that want
/// real discs, games, accounts or the owner's own user directories): a pull
/// request does not overrule that for itself, its entry is merged first.
///
/// [head] must list each of them too: the entry point is built from it.
String? cloudItestRefusal(
  List<String> files, {
  required Map<String, Set<DistPlatform>> develop,
  required Map<String, Set<DistPlatform>> head,
  required bool Function(String file) onHead,
  required bool Function(String file) onDevelop,
}) {
  for (final String f in files) {
    if (!onHead(f)) return '$f is not a file of the pull request\'s head';
    if (!head.containsKey(f)) {
      return '$f is not in the pull request\'s $kDistItestManifestPath';
    }
    if (!develop.containsKey(f) && onDevelop(f)) {
      return '$f is on develop and not in its $kDistItestManifestPath: list '
          'it there first, in a pull request of its own';
    }
  }
  return null;
}

/// Runs [files] at [sha], the head of pull request [pr] as it was judged, with
/// the checkout at [root]; [id] is the ask's, [state] where runs are on
/// record, [workers] the scheduler's nodes and [develop] the commit of
/// develop that says which files may.
Future<({String state, String note})> cloudItest({
  required String id,
  required String pr,
  required String sha,
  required String develop,
  required List<String> files,
  required String root,
  required Directory state,
  required String workers,
  required CloudItestRun run,
  Duration? step,
}) async {
  Future<String> git(List<String> args) async {
    final ProcessResult r = await run('git', args, cwd: root, within: step);
    if (r.exitCode != 0) {
      throw StateError('git ${args.first}: ${'${r.stderr}'.trim()}');
    }
    return '${r.stdout}';
  }

  for (final String commit in <String>{sha, develop}) {
    // By its id: no ref of the owner's repository moves.
    final ProcessResult r = await run(
      resolveBash(),
      <String>['tool/git_fetch_commit.sh', 'origin', commit],
      cwd: root,
      within: step,
    );
    if (r.exitCode != 0) {
      throw StateError('fetching $commit: ${'${r.stderr}'.trim()}');
    }
  }
  Future<Map<String, Set<DistPlatform>>> list(String commit) async =>
      readDistItests(await git(<String>['show', '$commit:$_manifest']));
  Future<Map<String, String>> modes(String commit) async => <String, String>{
    for (final String entry in (await git(<String>[
      'ls-tree',
      '-z',
      commit,
      '--',
      for (final String f in files) '$kDistAppPackage/$f',
    ])).split('\x00'))
      if (entry.indexOf('\t') case final int tab when tab > 0)
        entry.substring(kDistAppPackage.length + tab + 2): entry
            .split(' ')
            .first,
  };
  final Map<String, Set<DistPlatform>> headList;
  try {
    headList = await list(sha);
  } on FormatException catch (e) {
    return (
      state: 'refused',
      note: 'the pull request\'s $kDistItestManifestPath: ${e.message}',
    );
  }
  final Map<String, String> atHead = await modes(sha);
  final Map<String, String> atDevelop = await modes(develop);
  final String? no = cloudItestRefusal(
    files,
    develop: await list(develop),
    head: headList,
    // Neither a link nor a directory by that name.
    onHead: (String f) => atHead[f]?.startsWith('100') ?? false,
    onDevelop: atDevelop.containsKey,
  );
  if (no != null) return (state: 'refused', note: no);

  final String common = (await git(<String>[
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ])).trim();
  final Directory runs = Directory('${state.path}/itest-runs');
  // Runs that ended with the process they were in.
  await _reap(runs, root, id);
  final GateLockAttempt attempt = acquireGateRunLock(dir: runs, sha: id);
  if (attempt is! GateLockAcquired) throw StateError('$id is running already');
  final GateRunLock lock = attempt.lock;
  // Beside the main checkout, like a gate's: a Windows build does not fit
  // under a longer path.
  final String work =
      '${Directory(common).parent.parent.path}/fushi-wt/'
      'itest-${sha.substring(0, 12)}-${id.substring(0, 6)}';
  try {
    lock.own(work);
    // The whole tree on a slow disk may take longer than a [step].
    final ProcessResult added = await run('git', <String>[
      'worktree',
      'add',
      '--quiet',
      '--detach',
      work,
      sha,
    ], cwd: root);
    if (added.exitCode != 0) {
      throw StateError('git worktree add: ${'${added.stderr}'.trim()}');
    }
    // Not setup_worktree.ps1: the owner's keys that one bakes in are not for
    // these.
    final ProcessResult ready = Platform.isWindows
        ? await run('powershell', const <String>[
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-File',
            'tool/bootstrap.ps1',
          ], cwd: work)
        : await run(resolveBash(), const <String>[
            'tool/bootstrap.sh',
          ], cwd: work);
    if (ready.exitCode != 0) {
      return (
        state: 'failed',
        note: <String>[
          'NOT RUN: ${sha.substring(0, 12)} of #$pr could not be set up '
              '(exit ${ready.exitCode})',
          ..._tail('${ready.stdout}\n${ready.stderr}'),
        ].join('\n'),
      );
    }
    final String out = '$work/.codex-test/cloud-itest';
    final ProcessResult ran = await run(
      Platform.resolvedExecutable,
      <String>[
        '$root/$kDistAppPackage/tool/dist_test.dart',
        '--itest',
        // Said, so that a change of the scheduler's own files is not urgent.
        '--priority=normal',
        '--max-minutes=$kCloudItestMinutes',
        '--output-dir=$out',
        ...files,
      ],
      // Which checkout it is about.
      cwd: '$work/$kDistAppPackage',
      env: <String, String>{'FUSHI_DIST_CONFIG': workers},
    );
    return (
      state: ran.exitCode == 0 ? 'done' : 'failed',
      note:
          '${sha.substring(0, 12)} of #$pr: '
          '${cloudItestReport(Directory(out), files: files, exitCode: ran.exitCode, printed: '${ran.stdout}\n${ran.stderr}')}',
    );
  } finally {
    if (await _remove(root, work)) lock.disown(work);
    lock.release();
  }
}

const String _manifest = '$kDistAppPackage/$kDistItestManifestPath';

// Off this isolate: a built app is gigabytes to delete, and the one here
// answers for the sessions' jobs meanwhile.
Future<bool> _remove(String root, String work) =>
    Isolate.run(() => removeOwnedWorktree(root, work));

Future<void> _reap(Directory runs, String root, String except) =>
    Isolate.run(() {
      reapDeadGateRuns(dir: runs, root: root, except: except);
    });

List<String> _tail(String text) {
  final List<String> lines = <String>[
    for (final String l in const LineSplitter().convert(text))
      if (l.trim().isNotEmpty)
        l.length > 1000 ? '${l.substring(0, 1000)}...' : l.trimRight(),
  ];
  return lines.sublist(max(0, lines.length - _tailLines));
}

/// What a session is told of the dist_test run of [files] that left its
/// records in [out], ended with [exitCode] and [printed] this: the verdict,
/// how each file went on each machine, why the red ones are, and the end of
/// the log.
String cloudItestReport(
  Directory out, {
  required List<String> files,
  required int exitCode,
  required String printed,
}) {
  final List<String> rows = <String>[];
  final List<String> reds = <String>[];
  final Set<String> seen = <String>{};
  final File batches = File('${out.path}/batches.jsonl');
  for (final String line
      in batches.existsSync() ? batches.readAsLinesSync() : <String>[]) {
    final Object? b;
    try {
      b = jsonDecode(line);
    } on FormatException {
      // Cut short.
      continue;
    }
    if (b is! Map<String, Object?>) continue;
    final Object? outcome = b['outcome'];
    // A second copy of what has its result, and a note that ran nothing.
    if (outcome == 'ignored' || outcome == kDistSettled) continue;
    final bool again = b['purpose'] == 'rerun';
    final String node = '${b['node']}';
    final String where =
        '$node${b['platform'] == null ? '' : ' (${b['platform']})'}'
        '${again ? ', run again' : ''}';
    final List<String> paths = <String>[
      if (b['paths'] case final List<Object?> all)
        for (final Object? p in all) '$p',
    ];
    if (outcome != 'ok' && outcome != 'failed') {
      rows.addAll(<String>[
        for (final String p in paths) 'NO RESULT  $p  $where: $outcome',
      ]);
      continue;
    }
    final File events = File(
      '${out.path}/${again ? 'rerun' : 'batch'}-${b['batch']}.$node.jsonl',
    );
    final DistBatchResult r = DistBatchResult(
      batchId: -1,
      worker: node,
      files: paths,
      exitCode: b['exitCode'] is int ? b['exitCode']! as int : -1,
      lines: events.existsSync() ? events.readAsLinesSync() : const <String>[],
      elapsed: Duration.zero,
    );
    final Set<String> failed = outcome == 'ok'
        ? const <String>{}
        : failedSuitesOf(r).toSet();
    for (final String p in paths) {
      seen.add(p);
      // A red batch that does not say of which file it is one of each.
      final bool red =
          failed.contains(p) || (outcome == 'failed' && failed.isEmpty);
      rows.add('${red ? 'RED  ' : 'GREEN'}  $p  $where');
      if (!red) continue;
      reds
        ..add('--- $p on $where')
        ..addAll(
          _tail(
            <String>[
              for (final FlutterTestErrorEvent e in r.summary.errors)
                if (e.suitePath == p || paths.length == 1) e.error,
            ].join('\n'),
          ),
        );
    }
  }
  for (final String f in files) {
    if (!seen.contains(f)) rows.add('NOT RUN    $f');
  }
  final File log = File('${out.path}/run.log');
  final String text = log.existsSync() ? log.readAsStringSync() : printed;
  final String verdict = const LineSplitter()
      .convert(text)
      .lastWhere(
        (String l) => l.startsWith('DIST TEST VERDICT:'),
        orElse: () => 'DIST TEST VERDICT: none, nothing is known',
      );
  return <String>[
    '$verdict (exit $exitCode)',
    ...rows,
    ...reds,
    '--- the end of the log',
    ..._tail(text),
  ].join('\n');
}
