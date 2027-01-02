// What every heavy.dart run cost in waiting (2026-11-15).
//
// The lease printed `waited N s, ran M s` on the run's last line and kept
// nothing: when the queue felt slow there was no way to tell how long runs
// had waited here, or how many went to another machine. One JSON line per
// finished run under the heavy state directory answers that
// (`dart tool/heavy.dart --stats`).
//
// Holders that take the lease themselves (2026-11-20): dist_test's local
// worker, pre_push_check and flutter_test_failures held slots and booked the
// budget without a line here, so `--stats` / `--replay` could not see who
// filled the queue (11-17..11-20: 32.1 h queued on record against 14.2 h
// replayed). They write a line too now, marked by [HeavyHistoryEntry.via],
// and every line says which worktree it ran for ([HeavyHistoryEntry.cwd]).
//
// Pure apart from the file; unit-tested (test/tools/heavy_history_test.dart).
import 'dart:convert';
import 'dart:io';

import 'bounded_log.dart';
import 'dist_plan.dart' show distAnalyzeScopeParent;
import 'heavy_budget.dart';
import 'heavy_exit_codes.dart' show kHeavyCallerGoneExit;

export 'heavy_exit_codes.dart'
    show kHeavyCallerGoneExit, kHeavyIdleExit, kHeavySupersededExit;

/// File name under the heavy state directory.
const String kHeavyHistoryFile = 'history.jsonl';

/// Past this size the older half is dropped (about 20 000 runs fit).
const int kHeavyHistoryMaxBytes = kBoundedLogMaxBytes;

/// [HeavyHistoryEntry.via] of the tools that take a local lease themselves;
/// a heavy.dart run writes none. [kHeavyViaDistLocal] is only in lines the
/// old dist_test local worker wrote (before 2026-11-30).
const String kHeavyViaDistLocal = 'dist-local';
const String kHeavyViaPrePush = 'pre-push';
const String kHeavyViaFlutterTestFailures = 'flutter_test_failures';

/// Where a run ended up.
enum HeavyRanWhere {
  /// On this machine, under a slot of the lease.
  here,

  /// Handed to another machine by dist_test.
  elsewhere,
}

class HeavyHistoryEntry {
  const HeavyHistoryEntry({
    required this.at,
    required this.kind,
    required this.label,
    required this.where,
    required this.queued,
    required this.ran,
    required this.exitCode,
    this.bookMb,
    this.staticMb,
    this.peakMb,
    this.capMb,
    this.cwd,
    this.via,
    this.scope,
    this.run,
    this.cpu,
    this.hereWhy,
  });

  /// When the run ended.
  final DateTime at;

  /// `test` / `analyze` / `build` / ... ([HeavyKind]'s name).
  final String kind;

  /// The first words of the command.
  final String label;
  final HeavyRanWhere where;

  /// From the command's start until it began to run anywhere: asking the
  /// other machines plus the queue here.
  final Duration queued;

  /// The run itself (for one that ran elsewhere: prepare there included).
  final Duration ran;
  final int exitCode;
  final int? bookMb;

  /// What the run's kind and import closure book before any measurement
  /// (heavy_budget.dart testBookMb / the kind's booking): the class its peak
  /// is a sample of ([heavyMeasuredBookMb]). Null in lines written before
  /// bookings were measured; [bookMb] was that value then.
  final int? staticMb;
  final int? peakMb;

  /// The memory ceiling the run was held to (its Job's limit). A peak at it
  /// is a run that met the ceiling, not a measurement of what it needs
  /// ([heavyPastCapMb]). Null in lines before 2026-12-02.
  final int? capMb;

  /// The worktree root the run was for (the lease's worktree lock). Null in
  /// lines written before 2026-11-20 and for a run outside a checkout.
  final String? cwd;

  /// The tool that took the lease itself ([kHeavyViaDistLocal], ...); null
  /// for a heavy.dart run. Such a line is a holder of the queue, not a sample
  /// of a booking class: its peak is the whole tool's ([heavyMeasuredBookMb]
  /// leaves it out).
  final String? via;

  /// What part of its kind the run was, for memory: an analyze's scope
  /// (dist_plan.dart distAnalyzeScope -- the package, or it and the paths
  /// analyzed); null for the kind as a whole, and in lines before
  /// 2026-12-02. Runs of different scopes are different booking classes
  /// ([heavyMeasuredBookMb]): a part of a split analyze takes a fraction of
  /// the whole run.
  final String? scope;

  /// Which command it was, for a kind whose [label] does not tell
  /// (heavy_workspace_run.dart heavyWorkspaceRunOf).
  final String? run;

  /// Why no other machine could take this test / analyze / compile check
  /// (heavy_offload.dart whyHere); null for any other run. Written, never read
  /// back: for whoever looks at what this machine spent its time on.
  final String? hereWhy;

  /// The processor time of all the run ran; null where the OS does not say and
  /// in lines from before 2027-01.
  final Duration? cpu;

  /// The booking class this run's peak is a sample of.
  int? get bookingClassMb => staticMb ?? bookMb;

  Map<String, Object?> toJson() => <String, Object?>{
    'at': at.toUtc().toIso8601String(),
    'kind': kind,
    'label': label,
    'where': where.name,
    'queuedS': queued.inSeconds,
    'ranS': ran.inSeconds,
    'exit': exitCode,
    if (bookMb != null) 'bookMb': bookMb,
    if (staticMb != null) 'staticMb': staticMb,
    if (peakMb != null) 'peakMb': peakMb,
    if (capMb != null) 'capMb': capMb,
    if (cwd != null) 'cwd': cwd,
    if (via != null) 'via': via,
    if (scope != null) 'scope': scope,
    if (run != null) 'run': run,
    if (hereWhy != null) 'hereWhy': hereWhy,
    if (cpu != null) 'cpuMs': cpu!.inMilliseconds,
  };

  /// Null for a line that is not an entry (cut off, another format).
  static HeavyHistoryEntry? tryParse(String line) {
    final Object? j;
    try {
      j = jsonDecode(line);
    } on FormatException {
      return null;
    }
    if (j is! Map<String, Object?>) return null;
    final Object? at = j['at'];
    final Object? kind = j['kind'];
    final Object? where = j['where'];
    final Object? queued = j['queuedS'];
    final Object? ran = j['ranS'];
    final Object? code = j['exit'];
    if (at is! String ||
        kind is! String ||
        where is! String ||
        queued is! int ||
        ran is! int ||
        code is! int) {
      return null;
    }
    final DateTime? when = DateTime.tryParse(at);
    final HeavyRanWhere? place = HeavyRanWhere.values
        .where((HeavyRanWhere w) => w.name == where)
        .firstOrNull;
    if (when == null || place == null) return null;
    final Object? label = j['label'];
    final Object? book = j['bookMb'];
    final Object? fixed = j['staticMb'];
    final Object? peak = j['peakMb'];
    final Object? dir = j['cwd'];
    final Object? tool = j['via'];
    return HeavyHistoryEntry(
      at: when,
      kind: kind,
      label: label is String ? label : '',
      where: place,
      queued: Duration(seconds: queued),
      ran: Duration(seconds: ran),
      exitCode: code,
      bookMb: book is int ? book : null,
      staticMb: fixed is int ? fixed : null,
      peakMb: peak is int ? peak : null,
      capMb: j['capMb'] is int ? j['capMb']! as int : null,
      cwd: dir is String ? dir : null,
      via: tool is String ? tool : null,
      scope: j['scope'] is String ? j['scope']! as String : null,
      run: j['run'] is String ? j['run']! as String : null,
      cpu: j['cpuMs'] is int
          ? Duration(milliseconds: j['cpuMs']! as int)
          : null,
    );
  }
}

/// Appends [entry] to [stateDir]'s history. Never throws: a run's result
/// does not depend on its bookkeeping.
void appendHeavyHistory(
  Directory stateDir,
  HeavyHistoryEntry entry, {
  int maxBytes = kHeavyHistoryMaxBytes,
}) {
  try {
    stateDir.createSync(recursive: true);
    appendBoundedLog(
      File('${stateDir.path}/$kHeavyHistoryFile'),
      '${jsonEncode(entry.toJson())}\n',
      maxBytes: maxBytes,
    );
  } on FileSystemException {
    // Not writable: the run's own last line still says what it waited.
  }
}

/// The line of a run [via] a tool that took the lease itself: it queued
/// [queued] for [need] (the lease's `waited`), then held the slot for [ran]
/// for the worktree [cwd]. Booking fields as heavy.dart writes them: [need]'s
/// booking, and for a measured kind that booking as its class. [peakMb] is
/// the tool's Job peak where it has one (an upper bound: the Job is the
/// whole tool's).
HeavyHistoryEntry heavyHolderEntry({
  required String via,
  required HeavyNeed need,
  required String label,
  required String? cwd,
  required Duration queued,
  required Duration ran,
  required int exitCode,
  int? peakMb,
  DateTime? at,
}) => HeavyHistoryEntry(
  at: at ?? DateTime.now(),
  kind: need.kind.name,
  label: label,
  where: HeavyRanWhere.here,
  queued: queued,
  ran: ran,
  exitCode: exitCode,
  bookMb: need.bookedMb,
  staticMb: kHeavyMeasuredKinds.contains(need.kind.name) ? need.bookedMb : null,
  peakMb: peakMb,
  cwd: cwd,
  via: via,
);

/// The entries of [stateDir]'s history that ended at or after [since].
List<HeavyHistoryEntry> readHeavyHistory(
  Directory stateDir, {
  DateTime? since,
}) {
  final File file = File('${stateDir.path}/$kHeavyHistoryFile');
  if (!file.existsSync()) return <HeavyHistoryEntry>[];
  final List<HeavyHistoryEntry> entries = <HeavyHistoryEntry>[];
  for (final String line in file.readAsLinesSync()) {
    final HeavyHistoryEntry? e = HeavyHistoryEntry.tryParse(line);
    if (e != null && (since == null || !e.at.isBefore(since))) entries.add(e);
  }
  return entries;
}

// Bookings measured from this file (2026-11-18). The budget adds up what
// each run books, so a booking above what the runs use keeps the machine
// idle while runs queue, and one below it promises memory twice. The fixed
// numbers went stale both ways: analyze booked 8 GB (the p90 of 11-10) while
// 202 runs of 11-15..18 peaked at p95 5.6 GB, two of them holding half the
// 32 GB budget and leaving room for two tests in three slots; a small-closure
// test booked 4 GB and peaked at p95 5.4 GB, a `dart test` 2 GB against
// 2.7 GB. A class with enough recent runs here books what they measured.

/// The kinds whose runs of one booking class are alike enough to measure:
/// a test class is its import-closure bucket and tester count, analyze is
/// one job. Builds are not (a gradle unit test and a release build book the
/// same) and keep their ceiling.
const Set<String> kHeavyMeasuredKinds = <String>{'test', 'analyze', 'guest'};

/// Fewer measured runs than this: the class books its prior (the enclosing
/// scope's measurement, else the fixed booking). One number for every
/// booking by measurement, this machine's and the scheduler's for the
/// other machines (sched_stats.dart schedMeasuredBookMb): 2026-12-02 the
/// parts of a split analyze, each run once per whole-app analyze, would
/// have needed weeks to reach the twenty this was.
const int kHeavyMeasuredMinSamples = 5;

/// Only the newest runs of a class count, and none older than the window.
const int kHeavyMeasuredMaxSamples = 200;
const Duration kHeavyMeasuredWindow = Duration(days: 14);

/// A run shorter than this died before it compiled anything; its peak says
/// nothing about the class.
const Duration kHeavyMeasuredMinRun = Duration(seconds: 20);

/// What the scope of a class that compiles nothing begins with
/// (heavy_workspace_run.dart): its shortest run is a whole one.
const String kHeavyScriptScope = 'script:';

/// What runs book by the [peaks] measured for their class (oldest first):
/// the 95th percentile of the newest [kHeavyMeasuredMaxSamples] plus a
/// tenth, rounded up to 256 MB; null with fewer than
/// [kHeavyMeasuredMinSamples]. The one rule for a measured booking, here
/// ([heavyMeasuredBookMb]) and on the other machines (sched_stats.dart
/// schedMeasuredBookMb).
int? heavyBookFromPeaks(List<int> peaks) {
  if (peaks.length < kHeavyMeasuredMinSamples) return null;
  final int from = peaks.length > kHeavyMeasuredMaxSamples
      ? peaks.length - kHeavyMeasuredMaxSamples
      : 0;
  return heavyPadMb(heavyPercentile(peaks.sublist(from), 0.95));
}

/// [mb] plus a tenth, rounded up to 256 MB: what a measurement books.
int heavyPadMb(int mb) => ((mb * 11 / 10) / 256).ceil() * 256;

/// The fixed booking that is part of a run's class ([_classRuns]): a
/// test's (its import-closure bucket and tester count); none for an
/// analyze, whose class is what it analyzes (its scope) -- 2026-12-02 its
/// fixed 8 GB went, an analyze books by measurement or its prior.
int? heavyClassStaticMb(String kind, int? staticMb) =>
    kind == HeavyKind.analyze.name ? null : staticMb;

/// The runs of [history] that measure the class of [kind] and [scope] on
/// this machine: heavy.dart runs here (lines [HeavyHistoryEntry.via] a tool
/// are not samples) of the class, long enough to have compiled anything and
/// not cut short by their caller, ended in the window before [now], oldest
/// first. [staticMb] null: the class is the kind and the scope alone (an
/// analyze: what it analyzes); else also that fixed booking (a test: its
/// import-closure bucket and tester count).
List<HeavyHistoryEntry> _classRuns(
  Iterable<HeavyHistoryEntry> history, {
  required String kind,
  required String? scope,
  required int? staticMb,
  required DateTime now,
}) {
  final DateTime since = now.subtract(kHeavyMeasuredWindow);
  return <HeavyHistoryEntry>[
    for (final HeavyHistoryEntry e in history)
      if (e.where == HeavyRanWhere.here &&
          // Killed part way through when its caller went: a peak of half a
          // run says nothing about the class.
          e.exitCode != kHeavyCallerGoneExit &&
          e.via == null &&
          e.kind == kind &&
          e.scope == scope &&
          (staticMb == null || e.bookingClassMb == staticMb) &&
          e.peakMb != null &&
          (e.ran >= kHeavyMeasuredMinRun ||
              (scope?.startsWith(kHeavyScriptScope) ?? false)) &&
          !e.at.isBefore(since) &&
          e.at.isBefore(now))
        e,
  ]..sort((HeavyHistoryEntry a, HeavyHistoryEntry b) => a.at.compareTo(b.at));
}

/// What a run of [kind] and [scope] (HeavyHistoryEntry.scope) books when
/// [history] holds enough runs of its class on this machine
/// ([heavyBookFromPeaks] of their Job peaks), at least half of [staticMb]
/// when the class has one and at most the Job ceiling [capMb]. Null (the
/// class books its prior) for other kinds and for a class with fewer than
/// [kHeavyMeasuredMinSamples] runs. [staticMb]: see [_classRuns].
int? heavyMeasuredBookMb(
  Iterable<HeavyHistoryEntry> history, {
  required String kind,
  String? scope,
  required int? staticMb,
  required int capMb,
  required DateTime now,
}) {
  if (!kHeavyMeasuredKinds.contains(kind)) return null;
  final int? measured = heavyBookFromPeaks(<int>[
    for (final HeavyHistoryEntry e in _classRuns(
      history,
      kind: kind,
      scope: scope,
      staticMb: staticMb,
      now: now,
    ))
      e.peakMb!,
  ]);
  if (measured == null) return null;
  final int floor = staticMb == null ? 0 : staticMb ~/ 2;
  final int ceiling = capMb < floor ? floor : capMb;
  return measured.clamp(floor, ceiling);
}

/// The most a run of the class reached when it met its memory ceiling
/// ([HeavyHistoryEntry.capMb]) on this machine, in the window; null when
/// none did. Such a run says the class needs at least that here: the next
/// run books past it ([heavyLocalBook]) -- the local side of the
/// scheduler's _pastCap. Lines before 2026-12-05 met the kind's ceiling
/// (heavy_budget.dart heavyLocalCeilingMb: since then a run is held to
/// this machine's limit). [staticMb]: see [_classRuns].
int? heavyPastCapMb(
  Iterable<HeavyHistoryEntry> history, {
  required String kind,
  String? scope,
  required int? staticMb,
  required DateTime now,
}) {
  int? most;
  for (final HeavyHistoryEntry e in _classRuns(
    history,
    kind: kind,
    scope: scope,
    staticMb: staticMb,
    now: now,
  )) {
    final int? cap = e.capMb;
    final int peak = e.peakMb!;
    if (cap != null && peak >= cap && peak > (most ?? 0)) most = peak;
  }
  return most;
}

/// What a heavy.dart run books here and the memory ceiling its Job holds
/// it to ([heavyLocalBook]). [authoritative]: [bookMb] is what the
/// scheduler books here as it is -- a measurement of runs here, or what an
/// explicit `--cap-mb` asks for -- and checks against this machine's budget
/// (sched_model.dart schedBookMbOn), not an estimate it may replace by its
/// own measurements; [why]: the line heavy.dart says when the booking is
/// not the class's fixed one.
typedef HeavyLocalBook = ({
  int bookMb,
  int capMb,
  bool authoritative,
  String? why,
});

/// What a run of [kind] and [scope] books on this machine, by [history]:
///
/// - its class measured ([heavyMeasuredBookMb]): that;
/// - else its prior: the first enclosing scope measured here (dist_plan.dart
///   distAnalyzeScopeParent: a part of a split analyze -> the whole
///   package -> the kind), else the class's fixed booking [staticMb];
/// - a run of the class met its ceiling here ([heavyPastCapMb]): at least
///   that plus a tenth. Past the limit the scheduler finds it cannot run
///   here (sched_policy.dart _memoryLimitBar).
///
/// The Job's ceiling is this machine's whole limit [limitMb]
/// (heavy_budget.dart heavyLocalCeilingMb), the kind's [kindCapMb] only
/// where that is unknown: a run is held to what this machine could give it
/// at all, not to its kind's number (BUG-5862).
///
/// The same booking rule as the scheduler's for the other machines
/// (sched_model.dart schedBookMbOn).
///
/// [explicitCapMb] (`heavy.dart --cap-mb=N`) stands above all of that: the
/// Job's ceiling is N and the run books N, whatever its class measured
/// (BUG-6156) -- held to [limitMb], since no run can book more than the
/// whole machine. So an N past the limit is the way to give one command
/// more than this machine's budget (what heavy.dart's "MEMORY CAP HIT ...
/// raise --cap-mb" asks for, the default ceiling being the limit already):
/// it books the whole budget, runs here alone, and its Job lets it reach
/// N. Not a measurement past the limit, which says the class cannot run
/// here: the two reach the scheduler alike (authoritative), so the
/// holding is done here, where they are still apart (review of #5186,
/// decision pr5186a: booked as typed, such a run could never start here).
HeavyLocalBook heavyLocalBook(
  Iterable<HeavyHistoryEntry> history, {
  required String kind,
  required String? scope,
  required int staticMb,
  required int kindCapMb,
  required int? limitMb,
  required DateTime now,
  int? explicitCapMb,
}) {
  if (explicitCapMb != null) {
    final int bookMb = limitMb != null && limitMb < explicitCapMb
        ? limitMb
        : explicitCapMb;
    return (
      bookMb: bookMb,
      capMb: explicitCapMb,
      authoritative: true,
      why: bookMb < explicitCapMb
          ? '--cap-mb=$explicitCapMb is more than this machine\'s whole '
                '$bookMb MB budget: books that budget (it runs here alone) '
                'and is held to $explicitCapMb MB'
          : null,
    );
  }
  final int? classMb = heavyClassStaticMb(kind, staticMb);
  final int? past = heavyPastCapMb(
    history,
    kind: kind,
    scope: scope,
    staticMb: classMb,
    now: now,
  );
  final int capMb = heavyLocalCeilingMb(kindCapMb: kindCapMb, limitMb: limitMb);
  int? measuredOf(String? s) => heavyMeasuredBookMb(
    history,
    kind: kind,
    scope: s,
    staticMb: classMb,
    capMb: capMb,
    now: now,
  );
  final int? own = measuredOf(scope);
  int? prior;
  String? priorScope = scope;
  while (own == null && prior == null && priorScope != null) {
    priorScope = distAnalyzeScopeParent(priorScope);
    prior = measuredOf(priorScope);
  }
  final int base = own ?? prior ?? staticMb;
  final int? floor = past == null ? null : heavyPadMb(past);
  final int bookMb = floor != null && floor > base ? floor : base;
  final String? why = past != null
      ? 'a run of this class met its $past MB ceiling here: books $bookMb '
            'MB and is held to $capMb MB (heavy.dart --stats)'
      : own != null && own != staticMb
      ? 'books $own MB instead of $staticMb MB: what runs of this class '
            'peaked at here (p95 + 10%, heavy.dart --stats)'
      : prior != null
      ? 'books $prior MB: not measured here yet, so what runs of '
            '${priorScope ?? 'the whole kind'} peaked at here (p95 + 10%)'
      : null;
  return (
    bookMb: bookMb,
    capMb: capMb,
    authoritative: own != null || past != null,
    why: why,
  );
}

/// Nearest-rank percentile [p] (0..1) of [values]; 0 for none.
int heavyPercentile(List<int> values, double p) {
  if (values.isEmpty) return 0;
  final List<int> sorted = List<int>.of(values)..sort();
  final int rank = (p * sorted.length).ceil().clamp(1, sorted.length);
  return sorted[rank - 1];
}

String _span(int seconds) => seconds < 120
    ? '${seconds}s'
    : seconds < 7200
    ? '${seconds ~/ 60}m${(seconds % 60).toString().padLeft(2, '0')}s'
    : '${seconds ~/ 3600}h${((seconds % 3600) ~/ 60).toString().padLeft(2, '0')}m';

/// The report of `heavy.dart --stats`: per kind and place, how many runs,
/// how long they queued and ran.
/// Runs cancelled because their caller was gone ([kHeavyCallerGoneExit]) are
/// counted on a line of their own and left out of the rest: nobody waited for
/// them, so their queueing is not what a caller waits.
String renderHeavyStats(List<HeavyHistoryEntry> all, {required int days}) {
  final StringBuffer out = StringBuffer();
  final List<HeavyHistoryEntry> gone = <HeavyHistoryEntry>[
    for (final HeavyHistoryEntry e in all)
      if (e.exitCode == kHeavyCallerGoneExit) e,
  ];
  final List<HeavyHistoryEntry> entries = <HeavyHistoryEntry>[
    for (final HeavyHistoryEntry e in all)
      if (e.exitCode != kHeavyCallerGoneExit) e,
  ];
  if (gone.isNotEmpty) {
    out.writeln(
      'heavy: ${gone.length} run(s) cancelled because their caller was gone '
      '(exit $kHeavyCallerGoneExit), '
      '${_span(gone.fold<int>(0, (int s, HeavyHistoryEntry e) => s + e.queued.inSeconds))} '
      'queued by them; left out below',
    );
  }
  if (entries.isEmpty) {
    out.writeln('heavy: no finished run recorded in the last $days day(s)');
    return out.toString();
  }
  final int elsewhere = entries
      .where((HeavyHistoryEntry e) => e.where == HeavyRanWhere.elsewhere)
      .length;
  final int queuedTotal = entries.fold<int>(
    0,
    (int s, HeavyHistoryEntry e) => s + e.queued.inSeconds,
  );
  out
    ..writeln(
      'heavy: ${entries.length} run(s) in the last $days day(s), '
      '$elsewhere on another machine '
      '(${(100 * elsewhere / entries.length).round()}%), '
      '${_span(queuedTotal)} queued in all',
    )
    ..writeln(
      '  kind      where                       runs  '
      'queued p50 / p90 / max        ran p50 / p90',
    );
  final Map<String, List<HeavyHistoryEntry>> groups =
      <String, List<HeavyHistoryEntry>>{};
  for (final HeavyHistoryEntry e in entries) {
    groups
        .putIfAbsent(
          '${e.kind}\t${e.where.name}${e.via == null ? '' : ' (${e.via})'}',
          () => <HeavyHistoryEntry>[],
        )
        .add(e);
  }
  for (final String key in groups.keys.toList()..sort()) {
    final List<HeavyHistoryEntry> g = groups[key]!;
    final List<int> queued = <int>[
      for (final HeavyHistoryEntry e in g) e.queued.inSeconds,
    ];
    final List<int> ran = <int>[
      for (final HeavyHistoryEntry e in g) e.ran.inSeconds,
    ];
    final List<String> k = key.split('\t');
    out.writeln(
      '  ${k[0].padRight(9)} ${k[1].padRight(27)} '
      '${'${g.length}'.padLeft(4)}  '
      '${'${_span(heavyPercentile(queued, 0.5))} / '
          '${_span(heavyPercentile(queued, 0.9))} / '
          '${_span(queued.reduce((int a, int b) => a > b ? a : b))}'.padRight(30)}'
      '${_span(heavyPercentile(ran, 0.5))} / '
      '${_span(heavyPercentile(ran, 0.9))}',
    );
  }
  // Which worktrees the queueing was for (lines since 2026-11-20 say).
  final Map<String, List<int>> byCwd = <String, List<int>>{};
  for (final HeavyHistoryEntry e in entries) {
    final String? dir = e.cwd;
    if (dir == null) continue;
    byCwd.putIfAbsent(dir, () => <int>[]).add(e.queued.inSeconds);
  }
  if (byCwd.isNotEmpty) {
    final List<MapEntry<String, List<int>>> top = byCwd.entries.toList()
      ..sort(
        (MapEntry<String, List<int>> a, MapEntry<String, List<int>> b) =>
            _sum(b.value).compareTo(_sum(a.value)),
      );
    out.writeln(
      '  queued most for (of ${byCwd.length} worktree(s) on record):',
    );
    for (final MapEntry<String, List<int>> t in top.take(5)) {
      out.writeln(
        '    ${_span(_sum(t.value)).padLeft(7)} in '
        '${'${t.value.length}'.padLeft(4)} run(s)  ${t.key}',
      );
    }
  }
  return out.toString();
}

int _sum(List<int> values) => values.fold<int>(0, (int s, int v) => s + v);

/// How many recent runs of one kind here it takes to call their median
/// typical.
const int kHeavyTypicalMinRuns = 5;

/// How far back the typical run times look.
const Duration kHeavyTypicalWindow = Duration(days: 7);

/// The median time a run of each kind held its slot here (kind name ->
/// duration), from [entries]; a kind with fewer than [kHeavyTypicalMinRuns]
/// such runs is left out. Runs cancelled because their caller was gone are
/// not runs of their kind's length. The scheduler's estimate of a local
/// lease (sched_daemon.dart).
Map<String, Duration> heavyTypicalRuns(List<HeavyHistoryEntry> entries) {
  final Map<String, List<int>> byKind = <String, List<int>>{};
  for (final HeavyHistoryEntry e in entries) {
    if (e.where != HeavyRanWhere.here || e.exitCode == kHeavyCallerGoneExit) {
      continue;
    }
    (byKind[e.kind] ??= <int>[]).add(e.ran.inMilliseconds);
  }
  return <String, Duration>{
    for (final MapEntry<String, List<int>> k in byKind.entries)
      if (k.value.length >= kHeavyTypicalMinRuns)
        k.key: Duration(milliseconds: heavyPercentile(k.value, 0.5)),
  };
}
