// What work here takes of this machine's processors: what it is booked at, and
// how busy the machine really is (#qKNzIwCwrb).
//
// Until 2027-01 admission counted places and memory only. Four runs of `node
// --test` and vitest, each of which starts a process per core, were let in
// beside three test batches, every one of them in its slot and its memory, and
// suites ran into their time limits. Processors are booked like memory now
// (sched_policy.dart schedBudgetFits):
//
//  - a run books the cores it keeps busy: its CPU time over its wall time, as
//    the last runs of its key took them ([SchedCpuBook]);
//  - one that was never measured books what it asks for (heavy_workspace_run.dart
//    heavyCpuAsk: as many processes as its tool will start), else its kind's
//    guess ([schedCpuGuess]);
//  - what the machine is busy with beyond all of that ([SchedCpuMeter]) is
//    booked as the others'.
//
// A compile that takes its threads from the pool (sched_compile.dart) books
// those: the pool shares out what the other work leaves.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';

import '../test_flow/bounded_log.dart';
import '../test_flow/heavy_budget.dart' show kDefaultTestConcurrency;
import 'sched_model.dart' show SchedJobKind;

/// What runs here kept busy, one line each: shared by every scheduler of the
/// machine, as the peaks are (sched_peaks.dart).
const String kSchedCpuFile = 'node_cpu.jsonl';

/// How many of a key's last runs its booking is read from.
const int kSchedCpuSamples = 20;

/// What a run of [kind] books on [cores] cores before one of its key was
/// measured, in thousandths of a core.
int schedCpuGuess(SchedJobKind kind, int cores) =>
    1000 *
    math.min(cores, switch (kind) {
      // Each test process has a core, and compiles beside that.
      SchedJobKind.test || SchedJobKind.itest => kDefaultTestConcurrency,
      SchedJobKind.analyze => 2,
      SchedJobKind.build || SchedJobKind.guest => 4,
      SchedJobKind.native || SchedJobKind.other => 1,
    });

/// The cores a run kept busy on average, in thousandths: at least one of those.
int schedCpuMilli(Duration cpu, Duration ran) =>
    math.max(1, cpu.inMicroseconds * 1000 ~/ math.max(1, ran.inMicroseconds));

/// What the runs of each key kept busy on this machine.
class SchedCpuBook {
  SchedCpuBook(Directory heavyDir)
    : file = File('${heavyDir.path}/$kSchedCpuFile');

  final File file;
  final Map<String, List<int>> _byKey = <String, List<int>>{};
  (DateTime, int)? _seen;

  void note(String key, {required Duration cpu, required Duration ran}) {
    file.parent.createSync(recursive: true);
    appendBoundedLog(
      file,
      '${jsonEncode(<String, Object>{'key': key, 'cpuMilli': schedCpuMilli(cpu, ran), 'ranMs': ran.inMilliseconds})}\n',
    );
  }

  /// Reads the file again when another run, of whichever scheduler, is in it.
  void refresh() {
    final FileStat stat = file.statSync();
    if (stat.type == FileSystemEntityType.notFound) return;
    final (DateTime, int) now = (stat.modified, stat.size);
    if (now == _seen) return;
    _seen = now;
    _byKey.clear();
    for (final String line in file.readAsLinesSync()) {
      final Object? j;
      try {
        j = jsonDecode(line);
      } on FormatException {
        // Half a line: its writer died.
        continue;
      }
      if (j is! Map) continue;
      final Object? key = j['key'];
      final Object? milli = j['cpuMilli'];
      if (key is! String || milli is! int || milli <= 0) continue;
      final List<int> of = _byKey[key] ??= <int>[];
      of.add(milli);
      if (of.length > kSchedCpuSamples) of.removeAt(0);
    }
  }

  /// What a run of [key] books: the most that nine of ten of its last runs
  /// kept busy; null with none.
  int? of(String key) {
    final List<int>? seen = _byKey[key];
    if (seen == null) return null;
    final List<int> sorted = List<int>.of(seen)..sort();
    return sorted[(sorted.length * 0.9).ceil() - 1];
  }
}

/// Processor time of the whole machine since it started, in any one unit.
typedef SchedCpuTimes = ({int busy, int all});

/// What one look says, in thousandths of a core: how much is [busy], and how
/// much of that what runs here has not booked ([others]).
typedef SchedCpuLook = ({int busy, int others});

/// How many cores of this machine are busy, over the last [window] or so: one
/// look falls between two processes of a run as often as not.
///
/// What is booked is taken off each stretch between two looks, not off their
/// average: a run of eight cores that just ended is in that for a while yet,
/// and was taken for eight of somebody else's that kept the next one waiting.
class SchedCpuMeter {
  SchedCpuMeter(
    this.cores, {
    SchedCpuTimes? Function()? times,
    this.window = const Duration(seconds: 10),
    DateTime Function()? clock,
  }) : _times = times ?? _readTimes,
       _clock = clock ?? DateTime.now;

  final int cores;
  final Duration window;
  final SchedCpuTimes? Function() _times;
  final DateTime Function() _clock;
  SchedCpuTimes? _last;
  DateTime? _at;
  double? _busy;
  double _beyond = 0;
  int _booked = 0;

  /// With [booked] of them booked now; null before the second look, or where
  /// the system does not say.
  SchedCpuLook? look(int booked) {
    // What began or ended since the last look ran for some of it.
    final int had = math.max(booked, _booked);
    _booked = booked;
    final SchedCpuTimes? now = _times();
    final SchedCpuTimes? last = _last;
    final DateTime at = _clock();
    if (now == null) return null;
    if (last != null && now.all > last.all) {
      final double share = (now.busy - last.busy) / (now.all - last.all);
      final double milli = share.clamp(0.0, 1.0) * cores * 1000;
      final double weight = math.min(
        1,
        at.difference(_at!).inMicroseconds / window.inMicroseconds,
      );
      final double? before = _busy;
      _busy = before == null ? milli : before + (milli - before) * weight;
      final double beyond = milli - had;
      _beyond = before == null ? beyond : _beyond + (beyond - _beyond) * weight;
    }
    _last = now;
    _at = at;
    return switch (_busy) {
      final double busy => (
        busy: busy.round(),
        others: math.max(0, _beyond.round()),
      ),
      null => null,
    };
  }

  static SchedCpuTimes? _readTimes() {
    if (Platform.isWindows) return _windowsTimes();
    if (Platform.isMacOS) return _macTimes();
    if (!Platform.isLinux) return null;
    try {
      return schedLinuxCpuTimes(File('/proc/stat').readAsStringSync());
    } on FileSystemException {
      return null;
    }
  }
}

/// The first line of /proc/stat (proc_stat(5)): user nice system idle iowait
/// irq softirq steal.
SchedCpuTimes? schedLinuxCpuTimes(String stat) {
  final List<String> f = stat.split('\n').first.trim().split(RegExp(r'\s+'));
  if (f.length < 6 || f.first != 'cpu') return null;
  final List<int> n = <int>[
    for (final String v in f.skip(1).take(8)) int.tryParse(v) ?? 0,
  ];
  final int all = n.fold<int>(0, (int a, int b) => a + b);
  return (busy: all - n[3] - n[4], all: all);
}

SchedCpuTimes? _windowsTimes() {
  final int Function(Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>) get =
      DynamicLibrary.open('kernel32.dll').lookupFunction<
        Int32 Function(Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
        int Function(Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)
      >('GetSystemTimes');
  final Pointer<Uint64> t = calloc<Uint64>(3);
  try {
    if (get(t, t + 1, t + 2) == 0) return null;
    // The kernel's time has the idle one in it.
    final int all = t[1] + t[2];
    return (busy: all - t[0], all: all);
  } finally {
    calloc.free(t);
  }
}

SchedCpuTimes? _macTimes() {
  final DynamicLibrary c = DynamicLibrary.process();
  final int host = c.lookupFunction<Uint32 Function(), int Function()>(
    'mach_host_self',
  )();
  final int Function(int, int, Pointer<Uint32>, Pointer<Uint32>) get = c
      .lookupFunction<
        Int32 Function(Uint32, Int32, Pointer<Uint32>, Pointer<Uint32>),
        int Function(int, int, Pointer<Uint32>, Pointer<Uint32>)
      >('host_statistics');
  // HOST_CPU_LOAD_INFO: user, system, idle, nice.
  final Pointer<Uint32> t = calloc<Uint32>(5);
  try {
    t[4] = 4;
    if (get(host, 3, t, t + 4) != 0) return null;
    final int all = t[0] + t[1] + t[2] + t[3];
    return (busy: all - t[2], all: all);
  } finally {
    calloc.free(t);
  }
}
