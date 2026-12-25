// What the pool of this machine's own checkouts (sched_local_checkouts.dart)
// writes down about each of them, and what the scheduler reads from that: how
// long the next batch waits for one. Apart from the pool, so that the daemon
// does not take in what runs the tests.

import 'dart:convert';
import 'dart:io';

/// What <n>.json says of the checkout <n>/.
class SchedCheckoutRecord {
  const SchedCheckoutRecord({
    required this.root,
    required this.tree,
    required this.failed,
    required this.used,
  });

  final String root;
  final String? tree;
  final int failed;
  final DateTime used;

  static SchedCheckoutRecord? read(File f) {
    try {
      final Object? j = jsonDecode(f.readAsStringSync());
      if (j is! Map<String, Object?>) return null;
      final Object? root = j['root'];
      final Object? tree = j['tree'];
      final Object? used = j['usedMs'];
      if (root is! String || used is! int) return null;
      return SchedCheckoutRecord(
        root: root,
        tree: tree is String ? tree : null,
        failed: j['failed'] is int ? j['failed']! as int : 0,
        used: DateTime.fromMillisecondsSinceEpoch(used),
      );
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  void write(File f) {
    final File next = File('${f.path}.new')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'root': root,
          'tree': tree,
          'failed': failed,
          'usedMs': used.millisecondsSinceEpoch,
        }),
      );
    next.renameSync(f.path);
  }
}

/// What getting a checkout ready takes, here at 100 % CPU (2026-12-25): one
/// made for another tree 46 to 90 s, a new one 320 to 390 s.
const int kSchedCheckoutPrepareMs = 90 * 1000;
const int kSchedCheckoutMakeMs = 380 * 1000;

/// How long the next batch waits for its checkout of [tree] while [inUse] of
/// those under [heavyDir] are taken: nothing when one that is ready is left.
int schedCheckoutPrepareMs(
  Directory heavyDir, {
  required String tree,
  required int inUse,
}) {
  int made = 0;
  int ready = 0;
  final Directory pools = Directory('${heavyDir.path}/checkouts');
  if (pools.existsSync()) {
    for (final FileSystemEntity pool in pools.listSync(followLinks: false)) {
      if (pool is! Directory) continue;
      for (final FileSystemEntity f in pool.listSync(followLinks: false)) {
        if (f is! File || !f.path.endsWith('.json')) continue;
        final SchedCheckoutRecord? r = SchedCheckoutRecord.read(f);
        if (r == null) continue;
        made++;
        if (r.tree == tree) ready++;
      }
    }
  }
  return ready > inUse
      ? 0
      : made > inUse
      ? kSchedCheckoutPrepareMs
      : kSchedCheckoutMakeMs;
}
