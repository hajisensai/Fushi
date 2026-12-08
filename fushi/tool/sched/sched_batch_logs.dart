// What one remote batch left behind on this machine, kept when it did not
// end clean (BUG-5974): ssh's own log of the connection (`-E <file> -o
// LogLevel=DEBUG1`, which records whether the far end sent `exit-status` or
// `exit-signal`, or neither when the link dropped), and the batch's stdout
// and stderr as they came, byte for byte.
//
// Every batch writes them as it runs, under
// `<heavyStateDir>/dist-batch-logs/<started>-<node>-s<slot>-<rand>/`
// (`ssh.log`, `stdout.log`, `stderr.log`); a batch that ends clean (exit 0,
// no infrastructure failure, nothing reported missing) removes its directory
// at once. A kept one is bounded: each stream keeps its first and its last
// [SchedBatchLogs.maxStreamBytes] / 2 bytes (the middle is cut and the cut
// says how much), ssh's log the same once ssh is done with it. While the
// batch runs ssh writes its log itself and holds it: Windows' OpenSSH
// opens it with no sharing (measured 2026-12-08: another process cannot
// open it at all), so it cannot be cut in place. At LogLevel=DEBUG1 it is
// a few KB per session whatever the session carries (measured: 83 lines,
// 5.7 KB for a session that moved 18 MB); it is checked every
// [SchedBatchLogs.sshLogCheckEvery], and one past
// [SchedBatchLogs.maxStreamBytes] -- something on the far end flooding
// the session with requests -- ends its batch (infra, no verdict:
// [SchedBatchLog.onSshLogOver]), which is the hard bound on it. Every keep
// prunes the directory: batches
// older than [SchedBatchLogs.keepFor] go, then the oldest until the whole
// is under [SchedBatchLogs.maxTotalBytes]. A batch still running is never
// pruned: its directory carries [kSchedBatchOpenMark] from the moment it
// appears (made under `.staging/` with the mark, then renamed into place)
// until it finishes; a mark older than [SchedBatchLogs.keepFor] is a
// scheduler that died mid-batch, and that directory goes like any old one.
// The schedulers of this machine share the directory; one pruning what
// another just pruned is harmless (a vanished entry is skipped).

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';

/// The directory under the heavy state dir every scheduler here keeps its
/// batch transcripts in.
const String kSchedBatchLogsDir = 'dist-batch-logs';

/// The file a batch's directory carries while the batch runs.
const String kSchedBatchOpenMark = '.open';

/// What a scheduler keeps of its remote batches (see the file comment).
class SchedBatchLogs {
  SchedBatchLogs(
    this.dir, {
    this.maxStreamBytes = 8 << 20,
    this.maxTotalBytes = 512 << 20,
    this.keepFor = const Duration(days: 14),
    this.sshLogCheckEvery = const Duration(seconds: 5),
    DateTime Function()? clock,
    Random? random,
  }) : _clock = clock ?? DateTime.now,
       _random = random ?? Random();

  final Directory dir;

  /// The most a kept stream (stdout, stderr, ssh's log) holds: its first
  /// and last half of this.
  final int maxStreamBytes;

  /// The most the whole directory holds after a keep.
  final int maxTotalBytes;

  /// How long a kept batch stays.
  final Duration keepFor;

  /// How often a running batch's ssh log is checked against
  /// [maxStreamBytes] ([SchedBatchLog.onSshLogOver]).
  final Duration sshLogCheckEvery;

  final DateTime Function() _clock;
  final Random _random;

  /// Starts the transcript of a batch on [node]'s slot [slot] (0-based).
  /// Null when the directory cannot be made: the batch runs without one.
  SchedBatchLog? open(String node, int slot) {
    final DateTime now = _clock();
    String two(int n) => n.toString().padLeft(2, '0');
    final String stamp =
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final String safe = node.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    final String rand = _random
        .nextInt(1 << 24)
        .toRadixString(16)
        .padLeft(6, '0');
    final String name = '$stamp-$safe-s${slot + 1}-$rand';
    final Directory staged = Directory('${dir.path}/.staging/$name');
    final Directory d = Directory('${dir.path}/$name');
    try {
      staged.createSync(recursive: true);
      File(
        '${staged.path}/$kSchedBatchOpenMark',
      ).writeAsStringSync('pid=$pid opened=${now.toIso8601String()}\n');
      staged.renameSync(d.path);
    } on FileSystemException {
      try {
        staged.deleteSync(recursive: true);
      } on FileSystemException {
        // Nothing was made.
      }
      return null;
    }
    return SchedBatchLog._(this, d);
  }

  /// Removes kept batches older than [keepFor], then the oldest until the
  /// directory is under [maxTotalBytes]; [spare] and a batch still running
  /// ([kSchedBatchOpenMark] younger than [keepFor]) are never removed.
  void prune({Directory? spare}) {
    final List<({Directory d, DateTime at, int bytes})> kept =
        <({Directory d, DateTime at, int bytes})>[];
    // By name: every batch is a child of [dir], and a path made here
    // ('<dir>/<name>') is not spelled as listSync spells it on Windows.
    final String? spared = spare == null ? null : _name(spare);
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    final DateTime cutoff = _clock().subtract(keepFor);
    int total = 0;
    for (final FileSystemEntity e in entries) {
      // .staging: directories on their way into place (open).
      if (e is! Directory || _name(e).startsWith('.')) continue;
      // When it was last written: its newest file (the directory's own
      // time when it has none).
      int bytes = 0;
      DateTime? at;
      DateTime? opened;
      try {
        for (final FileSystemEntity f in e.listSync(followLinks: false)) {
          if (f is File) {
            bytes += f.lengthSync();
            final DateTime m = f.lastModifiedSync();
            if (_name(f) == kSchedBatchOpenMark) opened = m;
            if (at == null || m.isAfter(at)) at = m;
          }
        }
        at ??= e.statSync().modified;
      } on FileSystemException {
        continue;
      }
      total += bytes;
      // Running (its own ssh log bounded as it runs): counted, not removed.
      if (opened != null && !opened.isBefore(cutoff)) continue;
      kept.add((d: e, at: at, bytes: bytes));
    }
    kept.sort((a, b) => a.at.compareTo(b.at));
    for (final ({Directory d, DateTime at, int bytes}) k in kept) {
      if (_name(k.d) == spared) continue;
      if (!k.at.isBefore(cutoff) && total <= maxTotalBytes) continue;
      try {
        k.d.deleteSync(recursive: true);
        total -= k.bytes;
      } on FileSystemException {
        // Another scheduler's prune took it, or it is in use: skipped.
      }
    }
  }

  static String _name(FileSystemEntity e) =>
      e.path.replaceAll(r'\', '/').split('/').last;
}

/// One batch's transcript (see the file comment).
class SchedBatchLog {
  SchedBatchLog._(this._logs, this.dir)
    : _out = _BoundedStream(
        File('${dir.path}/stdout.log'),
        _logs.maxStreamBytes,
      ),
      _err = _BoundedStream(
        File('${dir.path}/stderr.log'),
        _logs.maxStreamBytes,
      ) {
    _sshCheck = Timer.periodic(_logs.sshLogCheckEvery, (_) => checkSshLog());
  }

  final SchedBatchLogs _logs;
  final Directory dir;
  final _BoundedStream _out;
  final _BoundedStream _err;
  bool _done = false;
  late final Timer _sshCheck;
  bool _sshOver = false;

  /// Called once when ssh's log passes [SchedBatchLogs.maxStreamBytes]
  /// while the batch runs: whoever runs the batch ends it (see the file
  /// comment).
  void Function(int bytes)? onSshLogOver;

  /// Where ssh writes its own log (`-E`).
  String get sshLogPath => File('${dir.path}/ssh.log').absolute.path;

  /// The ssh options that write it: `-E <file> -o LogLevel=DEBUG1`. ssh's
  /// own messages (errors included) then go there instead of its stderr.
  List<String> get sshOptions => <String>[
    '-E',
    sshLogPath,
    '-o',
    'LogLevel=DEBUG1',
  ];

  /// Bytes of the batch's stdout / stderr as they arrived.
  void out(List<int> bytes) => _out.add(bytes);
  void err(List<int> bytes) => _err.add(bytes);

  /// What ssh's log says about how the session ended and what ssh itself
  /// said: whether the far end sent `exit-status` / `exit-signal`
  /// (OpenSSH's `client_input_channel_req: channel N rtype exit-status`, a
  /// DEBUG1 line), and every line of it that is not a debug line (its
  /// errors: `Timeout, server ... not responding.`, `Connection reset`),
  /// the last [maxLines] of them. Empty when there is no log.
  ({bool exitStatus, bool exitSignal, List<String> said}) sshSays({
    int maxLines = 5,
  }) {
    final File f = File(sshLogPath);
    List<String> lines;
    try {
      lines = f.readAsLinesSync();
    } on FileSystemException {
      return (exitStatus: false, exitSignal: false, said: const <String>[]);
    }
    bool status = false;
    bool signal = false;
    final List<String> said = <String>[];
    for (final String raw in lines) {
      final String l = raw.trim();
      if (l.isEmpty) continue;
      if (l.contains('rtype exit-status')) status = true;
      if (l.contains('rtype exit-signal')) signal = true;
      if (!l.startsWith('debug')) said.add(l);
    }
    return (
      exitStatus: status,
      exitSignal: signal,
      said: said.length > maxLines
          ? said.sublist(said.length - maxLines)
          : said,
    );
  }

  /// Checks ssh's log, which ssh writes itself while the batch runs,
  /// against [SchedBatchLogs.maxStreamBytes]: past it, [onSshLogOver]
  /// (once). Run every [SchedBatchLogs.sshLogCheckEvery] until [finish].
  void checkSshLog() {
    if (_sshOver || _done) return;
    final int len;
    try {
      len = File(sshLogPath).lengthSync();
    } on FileSystemException {
      return; // Not there yet.
    }
    if (len <= _logs.maxStreamBytes) return;
    _sshOver = true;
    onSshLogOver?.call(len);
  }

  /// Ends the transcript: kept ([keep], returns its directory's path, and
  /// prunes the others) or removed (returns null). Either way the batch is
  /// no longer running ([kSchedBatchOpenMark] goes).
  Future<String?> finish({required bool keep}) async {
    if (_done) return keep ? dir.path : null;
    _done = true;
    _sshCheck.cancel();
    await _out.close();
    await _err.close();
    try {
      File('${dir.path}/$kSchedBatchOpenMark').deleteSync();
    } on FileSystemException {
      // Already gone.
    }
    if (!keep) {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // ssh still holds its log (Windows): the prune takes it later.
      }
      return null;
    }
    _boundFile(File(sshLogPath), _logs.maxStreamBytes);
    _logs.prune(spare: dir);
    return dir.path.replaceAll(r'\', '/');
  }

  /// Cuts [f] to its first and last [max] / 2 bytes, in place.
  static void _boundFile(File f, int max) {
    try {
      final int len = f.lengthSync();
      if (len <= max) return;
      final RandomAccessFile r = f.openSync();
      final List<int> head;
      final List<int> tail;
      try {
        head = r.readSync(max ~/ 2);
        r.setPositionSync(len - max ~/ 2);
        tail = r.readSync(max ~/ 2);
      } finally {
        r.closeSync();
      }
      f.writeAsBytesSync(<int>[
        ...head,
        ..._cutNote(len - head.length - tail.length),
        ...tail,
      ]);
    } on FileSystemException {
      // Left as it is.
    }
  }
}

List<int> _cutNote(int bytes) =>
    '\n[... $bytes bytes cut by the scheduler ...]\n'.codeUnits;

/// A stream written to [file]: its first [max] / 2 bytes as they come, its
/// last [max] / 2 bytes held here and written at [close], with a note of
/// what was cut between them.
class _BoundedStream {
  _BoundedStream(this.file, int max) : _half = max ~/ 2;

  final File file;
  final int _half;
  IOSink? _sink;
  bool _failed = false;
  int _head = 0;
  final ListQueue<List<int>> _tail = ListQueue<List<int>>();
  int _tailBytes = 0;
  int _cut = 0;

  void add(List<int> bytes) {
    if (_failed || bytes.isEmpty) return;
    int from = 0;
    if (_head < _half) {
      final int take = min(_half - _head, bytes.length);
      try {
        (_sink ??= file.openWrite()).add(bytes.sublist(0, take));
      } on FileSystemException {
        _failed = true;
        return;
      }
      _head += take;
      from = take;
    }
    if (from >= bytes.length) return;
    final List<int> rest = from == 0 ? bytes : bytes.sublist(from);
    _tail.addLast(rest);
    _tailBytes += rest.length;
    while (_tailBytes - _tail.first.length >= _half) {
      _tailBytes -= _tail.first.length;
      _cut += _tail.removeFirst().length;
    }
  }

  Future<void> close() async {
    if (_failed) return;
    try {
      final IOSink sink = _sink ??= file.openWrite();
      if (_tailBytes > _half) {
        // Trim the first held chunk so exactly the last half stays.
        final List<int> first = _tail.removeFirst();
        final int drop = _tailBytes - _half;
        _cut += drop;
        _tail.addFirst(first.sublist(drop));
        _tailBytes = _half;
      }
      if (_cut > 0) sink.add(_cutNote(_cut));
      for (final List<int> c in _tail) {
        sink.add(c);
      }
      await sink.close();
    } on FileSystemException {
      // What was written stays.
    }
  }
}
