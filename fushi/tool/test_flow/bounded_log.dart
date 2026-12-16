// The one way a long-lived log of the heavy / scheduler state directory
// grows: append, and past a size cap keep the newer half from a line start.
//
// Every log there is written for as long as the machine runs heavy.dart
// (history.jsonl, cache_hits.jsonl, sched/daemon.log, sched/tasks.jsonl).
// Each used to carry its own cap, or none: tasks.jsonl had none and grew
// without bound (2026-11-30). test/tools/bounded_log_test.dart checks that
// these files append through [appendBoundedLog] only.
import 'dart:async';
import 'dart:io';

/// The cap of every state-directory log: past it the older half goes.
const int kBoundedLogMaxBytes = 4 * 1024 * 1024;

/// Appends [text] (one or more whole lines, each ending in `\n`) to [file] in
/// one write, so lines of writers finishing at the same moment do not
/// interleave; when the file then exceeds [maxBytes], keeps its newer half,
/// cut at a line start, written whole beside it and renamed over it
/// ([replaceFileWhole]) so a reader that takes no lock sees the old file or
/// the new one, never one cut short. Throws [FileSystemException] like any
/// file write (the halving's temp file is gone by then; the next append
/// halves again); callers decide what a lost log line means to them.
///
/// The one append of every shared state file that grows by lines: the logs
/// and the machine's remote peaks (sched/sched_peaks.dart), each under its
/// own size cap (2026-12-02: sched_peaks carried a copy of this, and
/// bounded_log_test caught it).
void appendBoundedLog(
  File file,
  String text, {
  int maxBytes = kBoundedLogMaxBytes,
}) {
  file.writeAsStringSync(text, mode: FileMode.append, flush: true);
  if (file.lengthSync() <= maxBytes) return;
  final String all = file.readAsStringSync();
  final int cut = all.indexOf('\n', all.length ~/ 2);
  replaceFileWhole(file, cut < 0 ? '' : all.substring(cut + 1));
}

/// Replaces [file]'s content with [content]: written to a temp file beside
/// it, then renamed over it. When that fails the temp file is removed and
/// the [FileSystemException] rethrown; [file] keeps what it had.
void replaceFileWhole(File file, String content) {
  final File tmp = File('${file.path}.$pid.tmp');
  try {
    tmp.writeAsStringSync(content, flush: true);
    tmp.renameSync(file.path);
  } on FileSystemException {
    try {
      tmp.deleteSync();
    } on FileSystemException {
      // Never written, or already gone.
    }
    rethrow;
  }
}

/// A child process's output, line by line, into [file] through
/// [appendBoundedLog]: the lines that arrive within one turn of the event
/// loop go in one write (a burst of output is not a write per line), and
/// the file keeps under [maxBytes] however long the process runs.
///
/// A lost write is a lost stretch of diagnostics, not an error of the
/// process whose output it is: [FileSystemException]s go to [onError]
/// (default: dropped).
class BoundedLogLines {
  BoundedLogLines(
    this.file, {
    this.maxBytes = kBoundedLogMaxBytes,
    void Function(FileSystemException e)? onError,
  }) : _onError = onError ?? ((FileSystemException _) {});

  final File file;
  final int maxBytes;
  final void Function(FileSystemException e) _onError;
  final StringBuffer _pending = StringBuffer();
  Timer? _flush;
  bool _closed = false;

  /// Adds one line (without its line end).
  void add(String line) {
    if (_closed) return;
    _pending.writeln(line);
    _flush ??= Timer(Duration.zero, flush);
  }

  /// Writes what is pending now.
  void flush() {
    _flush?.cancel();
    _flush = null;
    if (_pending.isEmpty) return;
    final String text = _pending.toString();
    _pending.clear();
    try {
      appendBoundedLog(file, text, maxBytes: maxBytes);
    } on FileSystemException catch (e) {
      _onError(e);
    }
  }

  /// Writes what is pending; later lines are dropped.
  void close() {
    flush();
    _closed = true;
  }
}
