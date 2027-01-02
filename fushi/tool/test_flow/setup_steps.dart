// What a checkout's setup is at: reads the record tool/setup_steps.ps1 /
// tool/setup_steps.sh write while tool/setup_worktree.ps1, tool/bootstrap.ps1
// or tool/bootstrap.sh runs, one JSON object a line, `at` in Unix ms:
//
//   {"ev":"setup","pid":1,"what":"setup_worktree.ps1"}   it begins
//   {"ev":"step","step":"pub get","on":"pub.dev"}        the next step begins
//   {"ev":"wait","on":"..."} / {"ev":"waited"}           inside the step, a
//                                                        lock is waited for
//                                                        (said_lock.dart)
//   {"ev":"done","exit":0}                               it is over
//
// A setup that was killed has no `done`: its process tells ([SetupRun.pid]).
import 'dart:convert';
import 'dart:io';

export 'said_lock.dart' show kSetupStepsEnv;

/// The record of a checkout's last setup, relative to the checkout.
const String kSetupStepsPath = '.dart_tool/fushi_setup_steps.jsonl';

/// One step of a setup; [end] null: it is at it.
class SetupStep {
  SetupStep(this.name, this.on, this.start);

  final String name;

  /// What it waits for when it is slow, as the script that does it says.
  final String on;
  final DateTime start;
  DateTime? end;

  /// How much of it was waiting for a lock, over already.
  Duration locked = Duration.zero;

  /// The lock it waits for now, and since when.
  String? lock;
  DateTime? lockSince;

  Duration took(DateTime now) => (end ?? now).difference(start);
}

class SetupRun {
  SetupRun({required this.pid, required this.what, required this.start});

  final int pid;
  final String what;
  final DateTime start;
  final List<SetupStep> steps = <SetupStep>[];
  DateTime? end;
  int? exitCode;

  SetupStep? get now => end == null ? steps.lastOrNull : null;

  /// The step it is at, for how long, and what it waits for.
  String? nowLine(DateTime now) {
    final SetupStep? s = this.now;
    if (s == null) return null;
    final String? lock = s.lock;
    return '${s.name} for ${setupTook(s.took(now))}'
        '${lock != null
            ? ', ${setupTook(now.difference(s.lockSince!))} of it waiting for $lock'
            : s.on.isEmpty
            ? ''
            : ' (when slow, it waits for: ${s.on})'}';
  }

  /// What each step took, the longest first.
  List<String> table(DateTime now) => <String>[
    for (final SetupStep s
        in steps.toList()..sort(
          (SetupStep a, SetupStep b) => b.took(now).compareTo(a.took(now)),
        ))
      '${setupTook(s.took(now)).padLeft(8)}  ${s.name}'
          '${s.locked > Duration.zero ? ' (${setupTook(s.locked)} of it waiting for a lock)' : ''}'
          '${s.end == null ? ' (not over)' : ''}',
  ];
}

String setupTook(Duration d) => d.inMinutes > 0
    ? '${d.inMinutes}m${d.inSeconds % 60}s'
    : '${(d.inMilliseconds / 1000).toStringAsFixed(1)}s';

/// The setup [lines] tell of; null when there is none. A line cut short is
/// being written and is left out.
SetupRun? parseSetupSteps(Iterable<String> lines) {
  SetupRun? run;
  for (final String line in lines) {
    final Object? j;
    try {
      j = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (j is! Map<String, Object?>) continue;
    final Object? ms = j['at'];
    if (ms is! int) continue;
    final DateTime at = DateTime.fromMillisecondsSinceEpoch(ms);
    void over(SetupStep s) {
      s.end = at;
      if (s.lockSince case final DateTime since) {
        s.locked += at.difference(since);
      }
      s
        ..lock = null
        ..lockSince = null;
    }

    switch (j['ev']) {
      case 'setup':
        run = SetupRun(
          pid: (j['pid'] as num?)?.toInt() ?? 0,
          what: '${j['what']}',
          start: at,
        );
      case 'step':
        if (run?.now case final SetupStep s) over(s);
        run?.steps.add(SetupStep('${j['step']}', '${j['on'] ?? ''}', at));
      case 'wait':
        run?.now
          ?..lock = '${j['on']}'
          ..lockSince = at;
      case 'waited':
        final SetupStep? s = run?.now;
        if (s?.lockSince case final DateTime since) {
          s!
            ..locked += at.difference(since)
            ..lock = null
            ..lockSince = null;
        }
      case 'done':
        if (run?.now case final SetupStep s) over(s);
        run
          ?..end = at
          ..exitCode = (j['exit'] as num?)?.toInt();
    }
  }
  return run;
}

/// The last setup of the checkout at [root]; null when none is on record.
SetupRun? readSetupRun(String root) {
  try {
    return parseSetupSteps(File('$root/$kSetupStepsPath').readAsLinesSync());
  } on FileSystemException {
    return null;
  }
}

/// Whether process [pid] is there.
bool setupProcessAlive(int pid) {
  if (pid <= 0) return false;
  final ProcessResult r = Platform.isWindows
      ? Process.runSync('tasklist', <String>['/NH', '/FI', 'PID eq $pid'])
      : Process.runSync('kill', <String>['-0', '$pid']);
  return Platform.isWindows
      ? RegExp('\\s$pid\\s').hasMatch('${r.stdout}')
      : r.exitCode == 0;
}

/// A line for each setup going on in [roots], the checkouts of a repository.
List<String> setupsNow(
  Iterable<String> roots, {
  DateTime? now,
  bool Function(int pid) alive = setupProcessAlive,
}) {
  final DateTime at = now ?? DateTime.now();
  return <String>[
    for (final String root in roots)
      if (readSetupRun(root) case final SetupRun run
          when run.end == null && alive(run.pid))
        'setup of $root (${run.what}, pid ${run.pid}), '
            '${setupTook(at.difference(run.start))} so far: '
            '${run.nowLine(at) ?? 'starting'}',
  ];
}

/// Says what the setup at [root] is at, on [say]: every step as it begins, and
/// the one it is at again each [again] it goes on.
class SetupWatch {
  SetupWatch(
    this.root,
    this.say, {
    this.again = const Duration(minutes: 1),
    DateTime Function() clock = DateTime.now,
  }) : _clock = clock;

  final String root;
  final void Function(String line) say;
  final Duration again;
  final DateTime Function() _clock;
  int _told = 0;
  DateTime? _last;

  void look() {
    final SetupRun? run = readSetupRun(root);
    if (run == null) return;
    final DateTime now = _clock();
    for (; _told < run.steps.length; _told++) {
      final SetupStep s = run.steps[_told];
      say('${setupTook(s.start.difference(run.start)).padLeft(8)}  ${s.name}');
      _last = now;
    }
    if (run.nowLine(now) case final String line
        when now.difference(_last!) >= again) {
      say('still at $line');
      _last = now;
    }
  }
}
