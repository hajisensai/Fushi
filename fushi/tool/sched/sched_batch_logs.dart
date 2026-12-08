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
// says how much), ssh's log the same. Every keep prunes the directory:
// batches older than [SchedBatchLogs.keepFor] go, then the oldest until the
// whole is under [SchedBatchLogs.maxTotalBytes]. The schedulers of this
// machine share the directory; one pruning what another just pruned is
// harmless (a vanished entry is skipped).

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';

/// The directory under the heavy state dir every scheduler here keeps its
/// batch transcripts in.
const String kSchedBatchLogsDir = 'dist-batch-logs';

/// What a scheduler keeps of its remote batches (see the file comment).
class SchedBatchLogs {
  SchedBatchLogs(
    this.dir, {
    this.maxStreamBytes = 8 << 20,
    this.maxTotalBytes = 512 << 20,
    this.keepFor = const Duration(days: 14),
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
    final Directory d = Directory(
      '${dir.path}/$stamp-$safe-s${slot + 1}-$rand',
    );
    try {
      d.createSync(recursive: true);
    } on FileSystemException {
      return null;
    }
    return SchedBatchLog._(this, d);
  }

  /// Removes kept batches older than [keepFor], then the oldest until the
  /// directory is under [maxTotalBytes]; [spare] is never removed.
  void prune({Directory? spare}) {
    final List<({Directory d, DateTime at, int bytes})> kept =
        <({Directory d, DateTime at, int bytes})>[];
    final String? spared = spare?.absolute.path;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final FileSystemEntity e in entries) {
      if (e is! Directory) continue;
      // When it was last written: its newest file (the directory's own
      // time when it has none).
      int bytes = 0;
      DateTime? at;
      try {
        for (final FileSystemEntity f in e.listSync(followLinks: false)) {
          if (f is File) {
            bytes += f.lengthSync();
            final DateTime m = f.lastModifiedSync();
            if (at == null || m.isAfter(at)) at = m;
          }
        }
        at ??= e.statSync().modified;
      } on FileSystemException {
        continue;
      }
      kept.add((d: e, at: at, bytes: bytes));
    }
    kept.sort((a, b) => a.at.compareTo(b.at));
    final DateTime cutoff = _clock().subtract(keepFor);
    int total = kept.fold<int>(0, (int s, var k) => s + k.bytes);
    for (final ({Directory d, DateTime at, int bytes}) k in kept) {
      if (k.d.absolute.path == spared) continue;
      if (!k.at.isBefore(cutoff) && total <= maxTotalBytes) continue;
      try {
        k.d.deleteSync(recursive: true);
        total -= k.bytes;
      } on FileSystemException {
        // Another scheduler's prune took it, or it is in use: skipped.
      }
    }
  }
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
      );

  final SchedBatchLogs _logs;
  final Directory dir;
  final _BoundedStream _out;
  final _BoundedStream _err;
  bool _done = false;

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

  /// Ends the transcript: kept ([keep], returns its directory's path, and
  /// prunes the others) or removed (returns null).
  Future<String?> finish({required bool keep}) async {
    if (_done) return keep ? dir.path : null;
    _done = true;
    await _out.close();
    await _err.close();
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
