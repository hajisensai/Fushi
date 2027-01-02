// How busy each scheduler node was: the per-node part of
// `dart tool/heavy.dart --stats[=days]`, read from the daemon's task journal
// (<state>/sched/tasks.jsonl, one line per finished task, sched_daemon.dart
// _journal).
//
// What became of a task is [SchedTaskOutcome], defined here once: the
// daemon writes it into the journal (`outcome`) and the stats count by it.
// A `busy` task never ran: the remote slot was held by another run (e.g. an
// older checkout's dist_test), or its worker refused the batch for memory
// before it started (infra `memory: ...`). Both are listed apart, each by
// name, and count neither as a batch, nor toward occupancy, nor toward the
// queue times. (BUG-5977: both were "busy (slot held by another run)", so
// self-mac's 970 memory refusals in 7 days read as 1034 slot clashes.)
//
// Per node, over the batches (every task but the busy ones):
// - how many, by outcome, and their run time in all;
// - occupancy = run time inside the window / (window x the node's slots):
//   1.0 is every slot busy the whole window. The window is the part of
//   `--stats=N` (the last N days) that has records: from the earliest start
//   to the latest end of any task in it (all nodes alike), so a journal one
//   hour old is not divided by a week. The slots are the node's regular
//   slot count the daemon journaled (`nodeSlots`); a light-slot lease on
//   this machine counts toward run time, so local occupancy can pass 1.0
//   slightly;
// - queued p50 / p90: from the batch's units (last) entering the queue --
//   the job submitted, units added by `more`, units given back to the
//   queue after a failure elsewhere -- to the batch starting. Speculative
//   copies are left out (their units were queued long before the copy).
//
// Pure apart from reading the file; unit-tested (test/tools/sched_stats_test.dart).
import 'dart:convert';
import 'dart:io';

import '../test_flow/heavy_budget.dart' show kLightSlotBase;
import '../test_flow/heavy_history.dart'
    show
        heavyBookFromPeaks,
        heavyPercentile,
        kHeavyMeasuredMaxSamples,
        kHeavyMeasuredMinSamples;
import 'sched_quick.dart' show SchedPace, SchedPaces;

/// What became of one task (one batch / lease on one node slot).
enum SchedTaskOutcome {
  /// Ran to a verdict: exit 0.
  ok('ok'),

  /// Ran to a verdict: nonzero exit.
  red('red'),

  /// Never ran: the remote slot was held by another run (the units went
  /// back to the queue; not the node's failure).
  busy('busy'),

  /// No verdict because of the node or the plumbing (unreachable, prepare
  /// failed, ssh dropped, stalled, scheduler stopped ...).
  infra('infra'),

  /// Stopped because its job ended (client gone, superseded, timed out,
  /// cancelled).
  cancelled('cancelled'),

  /// Stopped because another copy of the same units came to a verdict first.
  speculativeLost('speculative-lost'),

  /// Others had all its units while its slot was still getting ready. That
  /// went on to its end (`prepareMs`), or was stopped or failed (none).
  reclaimed('reclaimed');

  const SchedTaskOutcome(this.wire);

  /// The journal's `outcome` value.
  final String wire;

  static SchedTaskOutcome? fromWire(Object? s) {
    for (final SchedTaskOutcome o in values) {
      if (o.wire == s) return o;
    }
    return null;
  }

  /// The outcome of a task as the daemon ends it: [stopped] (why the daemon
  /// stopped it, if it did) wins, then [busy], then an [infra] reason, then
  /// the exit code (none: infra, nothing came back).
  static SchedTaskOutcome of({
    SchedTaskOutcome? stopped,
    bool busy = false,
    String? infra,
    int? exitCode,
  }) {
    if (stopped != null) return stopped;
    if (busy) return SchedTaskOutcome.busy;
    if (infra != null || exitCode == null) return SchedTaskOutcome.infra;
    return exitCode == 0 ? SchedTaskOutcome.ok : SchedTaskOutcome.red;
  }
}

/// One finished task of the journal.
class SchedTaskRecord {
  const SchedTaskRecord({
    required this.node,
    required this.kind,
    required this.queuedUs,
    required this.startedUs,
    required this.endedUs,
    required this.outcome,
    this.slot,
    this.nodeSlots,
    this.exitCode,
    this.infra,
    this.speculative = false,
    this.peakMb,
    this.peakNone,
    String? memKey,
    this.overCapMb,
    this.units,
    this.overheadMs,
    this.prepareMs,
    this.fresh = false,
    this.spawnUnits,
    this.pace,
  }) : memKey = memKey ?? kind;

  final String node;
  final String kind;
  final int queuedUs;
  final int startedUs;
  final int endedUs;
  final SchedTaskOutcome outcome;
  final int? slot;

  /// The node's regular slot count when the task ended.
  final int? nodeSlots;
  final int? exitCode;
  final String? infra;
  final bool speculative;

  /// How many units (suites, for a test) the batch ran (journal `units`);
  /// null on lines that do not say.
  final int? units;

  /// How many of them start processes (SchedUnit.spawns; journal
  /// `spawnUnits`): a test batch that came to a verdict, else null.
  final int? spawnUnits;

  /// What the batch's tests took alone and weighed, where that times its node
  /// (sched_quick.dart SchedPaces; journal `testedMs`, `weightMs`).
  final SchedPace? pace;

  /// A remote test batch: how much of its run was not its tests (journal
  /// `overheadMs`); null when its runner did not say how long those took.
  final int? overheadMs;

  /// Remote: how long the slot took to get ready for the batch's commit
  /// (journal `prepareMs`), and whether it had none ready before (`fresh`);
  /// null when it was ready already.
  final int? prepareMs;
  final bool fresh;

  /// The batch's peak memory: this machine's Job peak, or what a remote
  /// worker's sampler saw its process group take (worker_proc.sh
  /// wp_mem_watch). Null when nothing measured it.
  final int? peakMb;

  /// Why a remote worker measured no peak, when it said so (journal
  /// `peakNone`, kDistPeakNoneMarker): not sampled -- no measurement, and
  /// never read as a peak of 0.
  final String? peakNone;

  /// What [peakMb] is a sample of (sched_model.dart schedMemKey): the
  /// kind, or kind and scope (journal `memKey`, absent for the kind alone
  /// and in lines before generation 21).
  final String memKey;

  /// Set when the node's worker ended the batch at this ceiling
  /// (over-cap): [peakMb] is then what it had reached by then.
  final int? overCapMb;

  Duration get ran => Duration(microseconds: endedUs - startedUs);
  Duration get waited => Duration(microseconds: startedUs - queuedUs);

  static SchedTaskRecord? fromJson(Object? j) {
    if (j is! Map<String, Object?>) return null;
    final Object? node = j['node'];
    final Object? queued = j['queuedUs'];
    final Object? started = j['startedUs'];
    final Object? ended = j['endedUs'];
    if (node is! String ||
        queued is! int ||
        started is! int ||
        ended is! int ||
        ended < started) {
      return null;
    }
    final Object? exit = j['exit'];
    final Object? infra = j['infra'];
    final int? exitCode = exit is int ? exit : null;
    final String? why = infra is String ? infra : null;
    final bool speculative = j['speculative'] == true;
    return SchedTaskRecord(
      node: node,
      kind: '${j['kind'] ?? 'other'}',
      queuedUs: queued,
      startedUs: started,
      endedUs: ended,
      outcome:
          SchedTaskOutcome.fromWire(j['outcome']) ??
          _legacyOutcome(
            killed: j['killed'] == true,
            speculative: speculative,
            infra: why,
            exitCode: exitCode,
          ),
      slot: j['slot'] is int ? j['slot']! as int : null,
      nodeSlots: j['nodeSlots'] is int ? j['nodeSlots']! as int : null,
      exitCode: exitCode,
      infra: why,
      speculative: speculative,
      // A peak of 0 or less measured nothing (a sampler that never looked
      // twice): it is no sample.
      peakMb: j['peakMb'] is int && (j['peakMb']! as int) > 0
          ? j['peakMb']! as int
          : null,
      peakNone: j['peakNone'] is String ? j['peakNone']! as String : null,
      memKey: j['memKey'] is String ? j['memKey']! as String : null,
      overCapMb: j['overCapMb'] is int ? j['overCapMb']! as int : null,
      units: j['units'] is int && (j['units']! as int) > 0
          ? j['units']! as int
          : null,
      overheadMs: j['overheadMs'] is int && (j['overheadMs']! as int) >= 0
          ? j['overheadMs']! as int
          : null,
      prepareMs: j['prepareMs'] is int && (j['prepareMs']! as int) >= 0
          ? j['prepareMs']! as int
          : null,
      fresh: j['fresh'] == true,
      spawnUnits: j['spawnUnits'] is int ? j['spawnUnits']! as int : null,
      pace: switch (j) {
        {'testedMs': final int ms, 'weightMs': final int weight}
            when ms > 0 && weight > 0 =>
          (tookMs: ms, weightMs: weight),
        _ => null,
      },
    );
  }

  /// Lines written before the daemon journaled `outcome` (generation < 6):
  /// a busy slot was journaled as infra `busy: ...` (sched_daemon.dart
  /// _remoteFailed writes `<kind>: <message>`).
  static SchedTaskOutcome _legacyOutcome({
    required bool killed,
    required bool speculative,
    required String? infra,
    required int? exitCode,
  }) => SchedTaskOutcome.of(
    stopped: killed
        ? (speculative
              ? SchedTaskOutcome.speculativeLost
              : SchedTaskOutcome.cancelled)
        : null,
    busy: infra != null && infra.startsWith('busy:'),
    infra: infra,
    exitCode: exitCode,
  );
}

/// How many measured batches of a memory key a node needs before it books
/// by them ([schedMeasuredBookMb]); fewer book the key's prior. The same
/// number as this machine's (heavy_history kHeavyMeasuredMinSamples).
const int kSchedMeasuredMinSamples = kHeavyMeasuredMinSamples;

/// How many batches' overheads, and how many prepares, a node goes by
/// ([schedOverheadMs]).
const int kSchedOverheadSamples = 9;

/// What the runner (`--reporter json`) of a batch says of its own time, fed
/// every line the batch sends.
///
/// Only the runner's own events count. Others follow its last one: a Linux
/// node ends with a `fushiReads` line (suite_reads.sh), so that reading the
/// last line alone never found what a batch takes besides its tests there
/// (BUG-7123).
class SchedRunnerClock {
  int? _worked;
  int? _load;
  int? _first;
  bool _going = false;

  void add(String line) {
    if (!line.startsWith('{')) return;
    _first ??= schedFirstTestMs(line);
    if (!line.contains('"type":"start"') && !line.contains('"type":"done"')) {
      return;
    }
    final Object? event;
    try {
      event = jsonDecode(line);
    } on FormatException {
      return;
    }
    switch (event) {
      case {'type': 'start'}:
        _going = true;
      case {'type': 'done', 'time': final int time} when time > 0:
        _going = false;
        _worked = (_worked ?? 0) + time;
        if (_first case final int first) _load = (_load ?? 0) + first;
        _first = null;
    }
  }

  /// How long the runner was at work before its first test, over every run of
  /// it ([schedFirstTestMs]); null when no run got to one.
  int? get loadMs => _load;

  /// How much of a batch that ran for [ran] was not its runner's: the way
  /// there and back, starting and ending the process. Null when a run of the
  /// runner did not get to its end.
  int? overheadMs(Duration ran) {
    final int? worked = _worked;
    if (worked == null || _going) return null;
    final int ms = ran.inMilliseconds - worked;
    return ms >= 0 ? ms : null;
  }
}

/// When the test that [line] says to begin did; null for any other line, and
/// for the loading of a suite, which the runner calls a test too.
///
/// All that comes before the first of them is starting and compiling, which no
/// weight says anything of. 2026-12-30: eight batches of one to four suites on a
/// busy machine took 40 to 162 s besides their tests, and those as little as 5 s
/// (BUG-6921).
int? schedFirstTestMs(String line) {
  if (!line.startsWith('{') || !line.contains('"testStart"')) return null;
  try {
    if (jsonDecode(line) case {
      'type': 'testStart',
      'time': final int time,
      'test': {'name': final String name},
    } when !name.startsWith('loading ')) {
      return time;
    }
  } on FormatException {
    return null;
  }
  return null;
}

/// How long the tests of a batch of [lines] took, from the first of them on, in
/// all the runs of its runner; [ran], all of it, when [lines] do not say.
Duration schedBatchTested(Duration ran, Iterable<String> lines) {
  int? tested;
  int? first;
  for (final String line in lines) {
    first ??= schedFirstTestMs(line);
    if (!line.startsWith('{') || !line.contains('"done"')) continue;
    try {
      if (jsonDecode(line) case {'type': 'done', 'time': final int time}) {
        tested = (tested ?? 0) + (first == null ? 0 : time - first);
        first = null;
      }
    } on FormatException {
      continue;
    }
  }
  return tested == null ? ran : Duration(milliseconds: tested);
}

/// What a test batch of a node takes besides its tests, or a prepare there,
/// by its last [samples] (oldest first): their median, so that one slow connection does
/// not make all its batches long. Null without any.
int? schedOverheadMs(List<int> samples) {
  if (samples.isEmpty) return null;
  final List<int> last = samples.sublist(
    samples.length > kSchedOverheadSamples
        ? samples.length - kSchedOverheadSamples
        : 0,
  )..sort();
  return last[last.length ~/ 2];
}

/// The most recent peaks per node and key that count.
const int kSchedMeasuredMaxSamples = kHeavyMeasuredMaxSamples;

/// How far back the daemon reads peaks from the journal at start.
const Duration kSchedMeasuredWindow = Duration(days: 14);

/// What one batch books by the [peaks] measured for its node and memory key
/// (oldest first): p95 + 10% of the newest, rounded up to 256 MB, null with
/// too few -- the one rule for a measured booking, this machine's included
/// (heavy_history heavyBookFromPeaks). 2026-12-02: the p90 it was booked a
/// tail the batches reached one run in ten.
int? schedMeasuredBookMb(List<int> peaks) => heavyBookFromPeaks(peaks);

/// The tasks of [journal] that ended at or after [since]; unreadable lines
/// are skipped, a missing journal is none.
List<SchedTaskRecord> readSchedTasks(File journal, {required DateTime since}) {
  final int from = since.microsecondsSinceEpoch;
  final List<SchedTaskRecord> out = <SchedTaskRecord>[];
  final List<String> lines;
  try {
    lines = journal.readAsLinesSync();
  } on FileSystemException {
    return out;
  }
  for (final String line in lines) {
    if (line.trim().isEmpty) continue;
    SchedTaskRecord? r;
    try {
      r = SchedTaskRecord.fromJson(jsonDecode(line));
    } on FormatException {
      r = null;
    }
    if (r != null && r.endedUs >= from) out.add(r);
  }
  return out;
}

/// The journals of all daemons of a machine: the shared one's and every
/// private one's under its [heavyDir].
List<File> schedJournals(Directory heavyDir) {
  final List<File> out = <File>[File('${heavyDir.path}/sched/tasks.jsonl')];
  try {
    for (final Directory d in Directory(
      '${heavyDir.path}/sched-dev',
    ).listSync(followLinks: false).whereType<Directory>()) {
      out.add(File('${d.path}/tasks.jsonl'));
    }
  } on FileSystemException {
    // No private daemon ever ran here.
  }
  return out;
}

/// How long tests take on the machines [journals] tell of ([SchedPaces]).
SchedPaces schedReadPaces(Iterable<File> journals, {required DateTime since}) {
  final List<SchedTaskRecord> timed = <SchedTaskRecord>[
    for (final File f in journals)
      for (final SchedTaskRecord r in readSchedTasks(f, since: since))
        if (r.pace != null) r,
  ]..sort((SchedTaskRecord a, SchedTaskRecord b) => a.endedUs - b.endedUs);
  final SchedPaces out = SchedPaces();
  for (final SchedTaskRecord r in timed) {
    out.add(r.node, r.kind, r.pace!);
  }
  return out;
}

/// The stats window (see the file header): the part of [since]..[until]
/// that [tasks] cover, or null when it is empty.
({int fromUs, int toUs})? schedStatsWindow(
  List<SchedTaskRecord> tasks, {
  required DateTime since,
  required DateTime until,
}) {
  if (tasks.isEmpty) return null;
  int first = tasks.first.startedUs;
  int last = tasks.first.endedUs;
  for (final SchedTaskRecord t in tasks) {
    if (t.startedUs < first) first = t.startedUs;
    if (t.endedUs > last) last = t.endedUs;
  }
  final int from = first < since.microsecondsSinceEpoch
      ? since.microsecondsSinceEpoch
      : first;
  final int to = last > until.microsecondsSinceEpoch
      ? until.microsecondsSinceEpoch
      : last;
  return to > from ? (fromUs: from, toUs: to) : null;
}

/// How busy one node was (see the file header).
class SchedNodeStats {
  const SchedNodeStats({
    required this.node,
    required this.batches,
    required this.byOutcome,
    required this.busy,
    this.memoryRefused = 0,
    required this.ranUs,
    required this.slots,
    required this.occupancy,
    required this.queuedP50,
    required this.queuedP90,
  });

  final String node;

  /// Every task but the busy ones.
  final int batches;
  final Map<SchedTaskOutcome, int> byOutcome;

  /// Tasks that never ran: the slot held by another run, or (counted in
  /// [memoryRefused] too) the worker refused the batch for memory.
  final int busy;

  /// Of [busy]: the batches its worker refused for memory before they
  /// started (infra `memory: ...`).
  final int memoryRefused;
  final int ranUs;
  final int slots;

  /// Null: no window (nothing ran for any length of time).
  final double? occupancy;
  final int queuedP50;
  final int queuedP90;
}

/// Per node, sorted by name.
List<SchedNodeStats> schedNodeStats(
  List<SchedTaskRecord> tasks, {
  required DateTime since,
  required DateTime until,
}) {
  final ({int fromUs, int toUs})? window = schedStatsWindow(
    tasks,
    since: since,
    until: until,
  );
  final Map<String, List<SchedTaskRecord>> byNode =
      <String, List<SchedTaskRecord>>{};
  for (final SchedTaskRecord t in tasks) {
    byNode.putIfAbsent(t.node, () => <SchedTaskRecord>[]).add(t);
  }
  return <SchedNodeStats>[
    for (final String node in byNode.keys.toList()..sort())
      _nodeStats(node, byNode[node]!, window),
  ];
}

SchedNodeStats _nodeStats(
  String node,
  List<SchedTaskRecord> all,
  ({int fromUs, int toUs})? window,
) {
  final List<SchedTaskRecord> ran = <SchedTaskRecord>[
    for (final SchedTaskRecord t in all)
      if (t.outcome != SchedTaskOutcome.busy) t,
  ];
  final Map<SchedTaskOutcome, int> byOutcome = <SchedTaskOutcome, int>{};
  int ranUs = 0;
  int inWindowUs = 0;
  for (final SchedTaskRecord t in ran) {
    byOutcome[t.outcome] = (byOutcome[t.outcome] ?? 0) + 1;
    ranUs += t.endedUs - t.startedUs;
    if (window != null) {
      final int s = t.startedUs < window.fromUs ? window.fromUs : t.startedUs;
      final int e = t.endedUs > window.toUs ? window.toUs : t.endedUs;
      if (e > s) inWindowUs += e - s;
    }
  }
  int slots = 0;
  for (final SchedTaskRecord t in all) {
    final int n =
        t.nodeSlots ??
        // Lines without nodeSlots: the highest regular slot seen.
        ((t.slot != null && t.slot! < kLightSlotBase) ? t.slot! + 1 : 1);
    if (n > slots) slots = n;
  }
  if (slots < 1) slots = 1;
  final List<int> waits = <int>[
    for (final SchedTaskRecord t in ran)
      if (!t.speculative) t.waited.isNegative ? 0 : t.waited.inSeconds,
  ];
  return SchedNodeStats(
    node: node,
    batches: ran.length,
    byOutcome: byOutcome,
    busy: all.length - ran.length,
    memoryRefused: <SchedTaskRecord>[
      for (final SchedTaskRecord t in all)
        if (t.outcome == SchedTaskOutcome.busy &&
            (t.infra?.startsWith('memory:') ?? false))
          t,
    ].length,
    ranUs: ranUs,
    slots: slots,
    occupancy: window == null
        ? null
        : inWindowUs / ((window.toUs - window.fromUs) * slots),
    queuedP50: heavyPercentile(waits, 0.5),
    queuedP90: heavyPercentile(waits, 0.9),
  );
}

String _span(int seconds) => seconds < 120
    ? '${seconds}s'
    : seconds < 7200
    ? '${seconds ~/ 60}m${(seconds % 60).toString().padLeft(2, '0')}s'
    : '${seconds ~/ 3600}h${((seconds % 3600) ~/ 60).toString().padLeft(2, '0')}m';

/// One line per node over the window [since]..[until] (see the file
/// header); then what the machine's node records hold against a node now
/// ([health], sched_remote_nodes.dart schedNodeHealthNow: its quarantine,
/// or infra failures in a row).
String renderSchedNodeStats(
  List<SchedTaskRecord> tasks, {
  required DateTime since,
  required DateTime until,
  Map<String, String> health = const <String, String>{},
}) {
  final StringBuffer out = StringBuffer();
  void healthLines() {
    for (final String node in health.keys.toList()..sort()) {
      out.writeln('  ${node.padRight(12)} now: ${health[node]}');
    }
  }

  if (tasks.isEmpty) {
    out.writeln('scheduler nodes: no finished task on record');
    healthLines();
    return out.toString();
  }
  final ({int fromUs, int toUs})? window = schedStatsWindow(
    tasks,
    since: since,
    until: until,
  );
  out.writeln(
    'scheduler nodes (tasks.jsonl'
    '${window == null ? '' : ', occupancy over the ${_span((window.toUs - window.fromUs) ~/ 1000000)} with records'}):',
  );
  for (final SchedNodeStats s in schedNodeStats(
    tasks,
    since: since,
    until: until,
  )) {
    final String outcomes = <String>[
      for (final SchedTaskOutcome o in SchedTaskOutcome.values)
        if (o != SchedTaskOutcome.busy && (s.byOutcome[o] ?? 0) > 0)
          '${s.byOutcome[o]} ${o.wire}',
    ].join(', ');
    out.writeln(
      '  ${s.node.padRight(12)} ${'${s.batches}'.padLeft(5)} batch(es)'
      '${outcomes.isEmpty ? '' : ' ($outcomes)'}, '
      'ran ${_span(s.ranUs ~/ 1000000)}, '
      'occupancy ${s.occupancy == null ? '-' : s.occupancy!.toStringAsFixed(2)} '
      'of ${s.slots} slot(s), '
      'queued p50 ${_span(s.queuedP50)} / p90 ${_span(s.queuedP90)}'
      '${s.busy - s.memoryRefused == 0 ? '' : '; ${s.busy - s.memoryRefused} busy (slot held by another run, never ran)'}'
      '${s.memoryRefused == 0 ? '' : '; ${s.memoryRefused} refused for memory by its worker (never ran)'}',
    );
  }
  healthLines();
  return out.toString();
}
