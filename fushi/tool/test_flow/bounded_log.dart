// The one way a long-lived log of the heavy / scheduler state directory
// grows: append, and past a size cap keep the newer half from a line start.
//
// Every log there is written for as long as the machine runs heavy.dart
// (history.jsonl, cache_hits.jsonl, sched/daemon.log, sched/tasks.jsonl).
// Each used to carry its own cap, or none: tasks.jsonl had none and grew
// without bound (2026-11-30). test/tools/bounded_log_test.dart checks that
// these files append through [appendBoundedLog] only.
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
