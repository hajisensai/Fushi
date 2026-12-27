// What the nodes measured -- the remote ones and, since BUG-5976, this
// machine -- one file per machine, shared by every scheduler daemon on it
// (2026-12-02, review of #4794).
//
// A daemon books a batch on a remote node by what batches of its memory key
// took there (sched_daemon.dart _measuredOn): their peaks, and the most one
// had reached when its worker ended it at its ceiling. Those used to live in
// each daemon's own journal (<stateDir>/tasks.jsonl) and memory. A private
// daemon (sched_launch.dart schedScope: a checkout whose scheduler is not
// the released one) has a state directory of its own, so it started knowing
// nothing: every new one sent the big parts of a split analyze to nodes that
// cannot hold them and ran each into the ceiling again. What a node can give
// is a fact about the node, not about whichever daemon asked: private
// daemons keep their own queue and code, never their own measurements.
//
// The file is <heavyDir>/remote_peaks.jsonl, next to the slots and grants
// every daemon of the machine shares. One line per measured remote batch:
// `{"node", "memKey", "peakMb", "overCapMb"?, "units"?, "endedUs"}`.
//
// `units` (2026-12-07, BUG-5917): how many suites the batch ran. A test
// batch's need is booked by the batches of its own size and smaller
// (sched_model.dart schedBatchMeasuredMb), not by the key's fattest ones:
// self-mac (16 GB) never admitted a 2-suite batch booked at the 7680 MB of
// its 40-suite batches. The first file (remote_peaks.jsonl) had no units;
// this one starts again from the journals, which always had them. Writers append
// under remote_peaks.lock (an exclusive file lock: the same for every daemon
// and account of the machine) and halve the file past
// [kSchedPeaksMaxBytes]; readers re-read the whole file whenever its size or
// modification time changed. A machine without the file yet starts it from
// the journals the daemons kept before (the shared daemon's and every
// private one's), once.
//
// `node: local` (2026-12-08, BUG-5976): this machine's batches too. A
// dist_test job books this machine by the client's number, and dist_test
// sends the test ceiling (12288 MB) whatever the suites: 1154 local batches
// in 7 days booked 12288 MB while their peaks were 4.9 GB (test:dir) and
// 1.0 GB (test:dart) at the median, so a 48 GB budget held three of them
// and left the slots idle (occupancy 0.27). They now book what batches of
// their memory key took here (sched_model.dart schedBookMbOn), like every
// other node. The file before this (remote_peaks_v2.jsonl) had no local
// lines; this one starts again from the journals, which always had them.
import 'dart:convert';
import 'dart:io';

import '../test_flow/bounded_log.dart';
import 'sched_stats.dart' show SchedTaskRecord, readSchedTasks;

/// The shared file, under the heavy state directory.
const String kSchedPeaksFile = 'node_peaks_v3.jsonl';

/// Past this the oldest half of the file goes (about 20 000 lines).
const int kSchedPeaksMaxBytes = 2 * 1024 * 1024;

/// One batch's measurement (a remote node's or this machine's): its peak, and [overCapMb] when its
/// worker ended it at that ceiling ([peakMb] then is what it had reached), or
/// the machine's OOM killer did (the ceiling then is what it had reached).
typedef SchedPeak = ({
  String node,
  String memKey,
  int peakMb,
  int? overCapMb,
  int? units,
  int endedUs,
});

Map<String, Object?> _toJson(SchedPeak p) => <String, Object?>{
  'node': p.node,
  'memKey': p.memKey,
  'peakMb': p.peakMb,
  if (p.overCapMb != null) 'overCapMb': p.overCapMb,
  if (p.units != null) 'units': p.units,
  'endedUs': p.endedUs,
};

SchedPeak? _fromJson(Object? j) {
  if (j is! Map) return null;
  final Object? node = j['node'];
  final Object? key = j['memKey'];
  final Object? peak = j['peakMb'];
  final Object? ended = j['endedUs'];
  if (node is! String || key is! String || peak is! int || ended is! int) {
    return null;
  }
  // A peak of 0 or less measured nothing (sched_stats.dart).
  if (peak <= 0) return null;
  final Object? over = j['overCapMb'];
  final Object? units = j['units'];
  return (
    node: node,
    memKey: key,
    peakMb: peak,
    overCapMb: over is int ? over : null,
    units: units is int && units > 0 ? units : null,
    endedUs: ended,
  );
}

/// The machine's remote measurements ([kSchedPeaksFile] under [heavyDir]).
class SchedPeakStore {
  SchedPeakStore(this.heavyDir)
    : file = File('${heavyDir.path}/$kSchedPeaksFile');

  final Directory heavyDir;
  final File file;
  ({int size, DateTime modified})? _seen;

  File get _lockFile => File('${heavyDir.path}/remote_peaks.lock');

  T _locked<T>(T Function() body) {
    heavyDir.createSync(recursive: true);
    final RandomAccessFile lock = _lockFile.openSync(mode: FileMode.append);
    try {
      lock.lockSync(FileLock.blockingExclusive);
      return body();
    } finally {
      try {
        lock.unlockSync();
      } on FileSystemException {
        // Closing below releases it too.
      }
      lock.closeSync();
    }
  }

  /// Starts the file from the journals of the daemons of this machine when
  /// there is none yet: [journals] (every <stateDir>/tasks.jsonl), the
  /// measured remote batches of [window] in them, oldest first. Once: a
  /// file that exists, even empty, is the record.
  void seed(Iterable<File> journals, {required Duration window}) {
    try {
      _locked<void>(() {
        if (file.existsSync()) return;
        final DateTime since = DateTime.now().subtract(window);
        final List<SchedTaskRecord> records =
            <SchedTaskRecord>[
              for (final File j in journals) ...readSchedTasks(j, since: since),
            ]..sort(
              (SchedTaskRecord a, SchedTaskRecord b) => a.endedUs - b.endedUs,
            );
        final StringBuffer b = StringBuffer();
        for (final SchedTaskRecord r in records) {
          final int? peak = r.peakMb;
          if (peak == null) continue;
          b.writeln(
            jsonEncode(
              _toJson((
                node: r.node,
                memKey: r.memKey,
                peakMb: peak,
                overCapMb: r.overCapMb,
                units: r.units,
                endedUs: r.endedUs,
              )),
            ),
          );
        }
        replaceFileWhole(file, b.toString());
      });
    } on FileSystemException {
      // Without the file every daemon books by priors until it has one.
    }
  }

  /// Records [p] for every daemon of the machine.
  void append(SchedPeak p) {
    try {
      _locked<void>(() {
        appendBoundedLog(
          file,
          '${jsonEncode(_toJson(p))}\n',
          maxBytes: kSchedPeaksMaxBytes,
        );
      });
    } on FileSystemException {
      // A measurement lost is a prior kept longer.
    }
  }

  /// Every measurement of the window when the file changed since the last
  /// call (oldest first), else null: nothing new.
  List<SchedPeak>? readIfChanged({required Duration window}) {
    final FileStat st = file.statSync();
    if (st.type == FileSystemEntityType.notFound) {
      if (_seen == null) return null;
      _seen = null;
      return const <SchedPeak>[];
    }
    final ({int size, DateTime modified}) now = (
      size: st.size,
      modified: st.modified,
    );
    if (_seen == now) return null;
    final String text;
    try {
      text = file.readAsStringSync();
    } on FileSystemException {
      return null;
    }
    // Readers take no lock: an append in progress can show as a last line
    // without its newline. Only lines that end are read; the size the rest
    // of it adds makes the next call read the file again, line and all.
    final List<String> lines = const LineSplitter().convert(
      text.substring(0, text.lastIndexOf('\n') + 1),
    );
    _seen = now;
    final int from = DateTime.now().subtract(window).microsecondsSinceEpoch;
    final List<SchedPeak> out = <SchedPeak>[];
    for (final String l in lines) {
      if (l.trim().isEmpty) continue;
      SchedPeak? p;
      try {
        p = _fromJson(jsonDecode(l));
      } on FormatException {
        p = null;
      }
      if (p != null && p.endedUs >= from) out.add(p);
    }
    out.sort((SchedPeak a, SchedPeak b) => a.endedUs - b.endedUs);
    return out;
  }
}
