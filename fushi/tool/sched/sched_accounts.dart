/// Where the machine time of each checkout's work went: waiting, getting
/// machines ready, running, and for nothing. From the journal the daemon keeps
/// anyway (tasks.jsonl); `--status` shows it, and a checkout that wastes much is
/// told when it submits.
///
/// 2027-01-01: of 2314 machine minutes of tests 1010 came to a green, and who
/// used the rest was found out a day later by taking the journal apart by hand.
// tests-for-changes: fushi/test/tools/sched_accounts_test.dart
library;

import 'dart:convert';
import 'dart:io';

import 'sched_stats.dart' show SchedTaskOutcome;

/// How far back the accounts go.
const Duration kSchedAccountWindow = Duration(hours: 24);

/// Past both, a checkout is told.
const int kSchedWasteMinutes = 30;
const double kSchedWasteShare = 0.4;

/// The checkout [source] (a directory in it, or itself) is in, by its whole
/// path: two of the same name are two.
String schedAccountTree(String source) {
  final List<String> parts = source
      .replaceAll(r'\', '/')
      .replaceFirst(RegExp(r'/+$'), '')
      .split('/');
  for (int n = parts.length; n > 1; n--) {
    final String dir = parts.take(n).join('/');
    if (FileSystemEntity.typeSync('$dir/.git') !=
        FileSystemEntityType.notFound) {
      return dir;
    }
  }
  return parts.join('/');
}

/// A task as the accounts need it: the journal's line.
class SchedAccountEntry {
  const SchedAccountEntry({
    required this.tree,
    required this.job,
    required this.outcome,
    required this.queuedUs,
    required this.startedUs,
    required this.endedUs,
    this.branch,
    this.prepareMs,
    this.testedMs,
    this.set,
    this.why,
  });

  /// The checkout's directory.
  final String tree;
  final String? branch;
  final String job;
  final SchedTaskOutcome outcome;
  final int queuedUs;
  final int startedUs;
  final int endedUs;
  final int? prepareMs;
  final int? testedMs;

  /// What the job was to run, whatever its batches ([schedWorkSet]).
  final String? set;

  /// What ended a task without a verdict.
  final String? why;

  static SchedAccountEntry? fromJson(Object? j) {
    if (j case {
      'tree': final String tree,
      'job': final String job,
      'queuedUs': final int queued,
      'startedUs': final int started,
      'endedUs': final int ended,
    }) {
      final SchedTaskOutcome? outcome = SchedTaskOutcome.fromWire(j['outcome']);
      if (outcome == null || ended < started) return null;
      return SchedAccountEntry(
        tree: tree,
        branch: j['branch'] as String?,
        job: job,
        outcome: outcome,
        queuedUs: queued,
        startedUs: started,
        endedUs: ended,
        prepareMs: j['prepareMs'] as int?,
        testedMs: j['testedMs'] as int?,
        set: j['set'] as String?,
        why: j['infra'] as String?,
      );
    }
    return null;
  }
}

/// One checkout's account, in milliseconds.
class SchedAccount {
  SchedAccount(this.tree);

  final String tree;
  String? branch;

  /// Until the first task of each job began.
  int waitedMs = 0;

  /// Machines got ready, tests compiled, machines reached: of runs that came to
  /// a verdict.
  int startMs = 0;

  /// The work itself, of a run that said something new.
  int ranMs = 0;

  /// Machine time that led to nothing, by why.
  final Map<String, int> wastedMs = <String, int>{};

  int get wasted => wastedMs.values.fold(0, (int a, int b) => a + b);
  int get total => startMs + ranMs + wasted;
  double get share => total == 0 ? 0 : wasted / total;
  bool get wasteful =>
      wasted >= kSchedWasteMinutes * 60000 && share >= kSchedWasteShare;

  /// Its last part, for people.
  String get shortTree => tree.split('/').last;

  String get line => _line(shortTree);

  /// By its whole path, where another has the same name.
  String get fullLine => _line(tree);

  String _line(String shown) =>
      '$shown${branch == null ? '' : ' ($branch)'}: ${_min(total)} machine min = ${_min(ranMs)} work + '
      '${_min(startMs)} getting ready + ${_min(wasted)} for nothing'
      '${wasted == 0 ? '' : ' (${<String>[for (final MapEntry<String, int> w in wastedMs.entries.toList()..sort((MapEntry<String, int> a, MapEntry<String, int> b) => b.value - a.value)) '${w.key} ${_min(w.value)}'].join(', ')})'}'
      '; waited ${_min(waitedMs)} min';

  static int _min(int ms) => (ms / 60000).round();
}

/// How a machine that got ready for a job whose tests others had taken by then
/// ends: it stays ready for the next one, so its time is getting ready.
const String kSchedReadyForNext = 'ready with nothing left to run';

const String kSchedWasteAgain = 'red again, same tests';

/// Which of a job's tests it is: the same for each run of the same files.
String schedWorkSet(Iterable<String> paths) {
  int h = 0xcbf29ce484222325;
  for (final String p in paths.toList()..sort()) {
    for (final int c in utf8.encode('$p\n')) {
      h = (h ^ c) * 0x100000001b3;
    }
  }
  return h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

/// The accounts of [entries], the largest first.
///
/// For nothing: a task without a verdict, one stopped, and a red of the same
/// tests in the same checkout for the third time on -- one red is news, one more
/// checks the repair.
List<SchedAccount> schedAccounts(Iterable<SchedAccountEntry> entries) {
  final Map<String, SchedAccount> out = <String, SchedAccount>{};
  final Map<String, ({int queued, int started})> jobs =
      <String, ({int queued, int started})>{};
  final Map<String, List<String>> redJobs = <String, List<String>>{};
  final List<SchedAccountEntry> order = entries.toList()
    ..sort((SchedAccountEntry a, SchedAccountEntry b) => a.endedUs - b.endedUs);
  for (final SchedAccountEntry e in order) {
    final SchedAccount a = out[e.tree] ??= SchedAccount(e.tree);
    a.branch = e.branch ?? a.branch;
    final String job = '${e.tree}\n${e.job}';
    final ({int queued, int started})? j = jobs[job];
    jobs[job] = (
      queued: j == null || e.queuedUs < j.queued ? e.queuedUs : j.queued,
      started: j == null || e.startedUs < j.started ? e.startedUs : j.started,
    );
    final int all = (e.endedUs - e.startedUs) ~/ 1000;
    void waste(String why) => a.wastedMs[why] = (a.wastedMs[why] ?? 0) + all;
    if (e.why == kSchedReadyForNext) {
      a.startMs += all;
      continue;
    }
    switch (e.outcome) {
      case SchedTaskOutcome.infra:
        waste('no verdict');
      case SchedTaskOutcome.busy:
        waste('slot taken');
      case SchedTaskOutcome.cancelled:
        waste('stopped');
      case SchedTaskOutcome.speculativeLost || SchedTaskOutcome.reclaimed:
        a.startMs += all;
      case SchedTaskOutcome.ok || SchedTaskOutcome.red:
        if (e.outcome == SchedTaskOutcome.red && e.set != null) {
          final List<String> red = redJobs['${e.tree}\n${e.set}'] ??=
              <String>[];
          if (!red.contains(e.job)) red.add(e.job);
          if (red.length > 2) {
            waste(kSchedWasteAgain);
            continue;
          }
        }
        final int ran = e.testedMs ?? all - (e.prepareMs ?? 0);
        a.ranMs += ran.clamp(0, all);
        a.startMs += all - ran.clamp(0, all);
    }
  }
  for (final MapEntry<String, ({int queued, int started})> j in jobs.entries) {
    out[j.key.substring(0, j.key.indexOf('\n'))]!.waitedMs +=
        (j.value.started - j.value.queued) ~/ 1000;
  }
  return out.values.toList()
    ..sort((SchedAccount a, SchedAccount b) => b.total - a.total);
}

/// For `--status`: every wasteful checkout first, by name and marked, then the
/// largest of the others.
List<String> schedAccountLines(List<SchedAccount> accounts, {int most = 6}) {
  if (accounts.isEmpty) return const <String>[];
  final List<SchedAccount> bad = <SchedAccount>[
    for (final SchedAccount a in accounts)
      if (a.wasteful) a,
  ];
  final List<SchedAccount> rest = <SchedAccount>[
    for (final SchedAccount a in accounts)
      if (!a.wasteful) a,
  ];
  final Map<String, int> named = <String, int>{};
  for (final SchedAccount a in accounts) {
    named.update(a.shortTree, (int n) => n + 1, ifAbsent: () => 1);
  }
  String line(SchedAccount a) => named[a.shortTree] == 1 ? a.line : a.fullLine;
  return <String>[
    'machine time by checkout, last ${kSchedAccountWindow.inHours} h:',
    for (final SchedAccount a in bad) '  WASTEFUL ${line(a)}',
    for (final SchedAccount a in rest.take(most)) '  ${line(a)}',
    if (rest.length > most) '  ... ${rest.length - most} more',
  ];
}

/// What a checkout over the limits hears when it submits; null under them.
String? schedWasteNote(SchedAccount? a) => a == null || !a.wasteful
    ? null
    : 'THIS CHECKOUT WASTES MACHINE TIME: ${a.fullLine}. '
          '${(a.wastedMs[kSchedWasteAgain] ?? 0) * 2 > a.wasted ? 'The same tests were red three times or more: run only the ones that failed, and fix them before the next run' : 'Runs that are stopped or cut off count: send one run of the tests you changed and let it end'}';

/// The entries of [journals] since [since]; lines without a checkout (older
/// daemons') are left out.
List<SchedAccountEntry> readSchedAccounts(
  Iterable<File> journals, {
  required DateTime since,
}) {
  final List<SchedAccountEntry> out = <SchedAccountEntry>[];
  for (final File f in journals) {
    final List<String> lines;
    try {
      lines = f.readAsLinesSync();
    } on FileSystemException {
      continue;
    }
    for (final String line in lines) {
      if (!line.contains('"tree"')) continue;
      try {
        final SchedAccountEntry? e = SchedAccountEntry.fromJson(
          jsonDecode(line),
        );
        if (e != null && e.endedUs >= since.microsecondsSinceEpoch) out.add(e);
      } on FormatException {
        continue;
      }
    }
  }
  return out;
}
