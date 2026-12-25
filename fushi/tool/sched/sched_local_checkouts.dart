// Checkouts of this machine's own for the local test batches of a job, so
// that several batches of one worktree run here at the same time.
//
// Why (2026-12-25, BUG-6863): `flutter test` writes the checkout it runs in
// (build/unit_test_assets, build/native_assets, .dart_tool/hooks_runner), so
// two runs in one directory fight over the same files and the worktree lock
// (heavy_job.dart) lets one at a time. The nine groups of a merge gate share
// one directory: what only Windows can run came down to one batch after the
// other here, with slots, memory and cores idle. Flutter has no option that
// moves those directories (`flutter config --build-dir` is one per account,
// and nothing moves .dart_tool), and suites write next to their sources too,
// so what has to be apart is the checkout -- as it always was on the other
// machines.
//
// So a batch runs in the worktree when nothing else does, which costs
// nothing to get ready, and otherwise in one of a few checkouts kept here,
// at the snapshot commit the other machines run (uncommitted changes
// included). They are got ready by the very script the other machines use
// (dist_test/worker_prepare.sh): patches, pub get, generated files, vendored
// binaries, native libraries by content key.
//
// One pool per repository, <heavyStateDir>/checkouts/<key of its git
// directory>/, shared by every worktree and job:
//   <n>/       a checkout: its objects are the repository's (alternates),
//              its vendored binaries hard links to the machine's cache
//   <n>.json   that <n>/ was made here, the tree it is ready for (none
//              while it is being got ready), how often in a row that failed,
//              its last use
//   <n>.lock   held by the batch that uses it, for as long as that lives
//
// Only what an <n>.json written before the directory was made speaks for is
// ever used or deleted, and only as a real directory of the pool
// (SchedLocalCheckouts._isOurs): a directory somebody else put there, or a link in its place,
// is left alone and its number not used.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../test_flow/heavy_worktree_key.dart' show heavyWorktreeKey;
import '../test_flow/sha256_hex.dart';
import '../test_flow/step_processes.dart';
import 'sched_launch.dart' show schedLockKey, schedProcessLocks, schedTryLock;
import 'sched_local_runner.dart';
import 'sched_proc.dart';

/// A checkout nobody used for this long is deleted by the next job that has
/// use for one ([SchedLocalCheckouts.sweep]).
const Duration kSchedCheckoutIdle = Duration(days: 2);

/// A new checkout is only made on a disk with this much free: one is some
/// 2 GB with what its tests build.
const int kSchedCheckoutMinFreeGb = 30;

/// A checkout that could not be got ready this often in a row is deleted and
/// made anew: what is wrong may be the checkout.
const int kSchedCheckoutFailures = 2;

/// How long getting a checkout ready may print nothing, and take in all: the
/// phases of worker_prepare.sh have their own limits (worker_watch.sh, which
/// reports every 30 s); these only catch the watch itself hanging.
const Duration kSchedCheckoutStall = Duration(minutes: 10);
const Duration kSchedCheckoutCeiling = Duration(minutes: 100);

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
        final _Record? r = _Record.read(f);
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

/// Getting a checkout ready failed.
class SchedCheckoutError implements Exception {
  const SchedCheckoutError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A checkout held for one batch.
class SchedLocalCheckout {
  SchedLocalCheckout(this.number, this.root, this._release);

  final int number;
  final String root;
  final void Function() _release;

  void release() => _release();
}

/// Where local batches that cannot run in the worktree go.
abstract class SchedLocalCopies {
  /// A checkout ready for the job's snapshot, or null when there is none to
  /// be had (every one in use, no room on the disk). [environment]: the
  /// batch's own (its grant). [running] names what ends the preparation.
  /// [onlyReady]: only one that is ready as it is.
  /// Throws [SchedCheckoutError] when one could not be got ready.
  Future<({SchedLocalCheckout checkout, SchedLocalExecutor executor})?> take({
    required Map<String, String> environment,
    required void Function(Future<void> Function() stop) running,
    required void Function(String line) log,
    bool onlyReady = false,
  });
}

/// What the checkouts are made of and how one is got ready: git and
/// worker_prepare.sh ([schedMakeCheckout], [schedPrepareCheckout]), or a
/// test's stand-ins.
typedef SchedCheckoutMaker = Future<void> Function(String root);
typedef SchedCheckoutPreparer =
    Future<void> Function(
      String root, {
      required String commit,
      required Map<String, String> environment,
      required void Function(Future<void> Function() stop) running,
      required void Function(String line) log,
    });

/// What <n>.json says.
class _Record {
  const _Record({
    required this.root,
    required this.tree,
    required this.failed,
    required this.used,
  });

  final String root;
  final String? tree;
  final int failed;
  final DateTime used;

  static _Record? read(File f) {
    try {
      final Object? j = jsonDecode(f.readAsStringSync());
      if (j is! Map<String, Object?>) return null;
      final Object? root = j['root'];
      final Object? tree = j['tree'];
      final Object? used = j['usedMs'];
      if (root is! String || used is! int) return null;
      return _Record(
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

/// The pool; see the file comment.
class SchedLocalCheckouts implements SchedLocalCopies {
  SchedLocalCheckouts({
    required Directory pool,
    required this.commit,
    required this.tree,
    required this.most,
    required this.executor,
    required this.make,
    required this.prepare,
    required this.clean,
    required this.freeGb,
    DateTime Function()? now,
  }) : pool = pool.absolute.path.replaceAll(r'\', '/'),
       _now = now ?? DateTime.now;

  final String pool;

  /// The job's snapshot, and what it is known by: two snapshots of the same
  /// uncommitted changes are two commits.
  final String commit;
  final String tree;

  /// The most checkouts there may be: as many as batches run here at once.
  final int most;
  final SchedLocalExecutor Function(String root) executor;
  final SchedCheckoutMaker make;
  final SchedCheckoutPreparer prepare;

  /// Whether the tests that ran in a checkout left its files as they were:
  /// one where they did not is got ready again, not used as it is.
  final Future<bool> Function(String root) clean;

  /// The free space of the pool's disk, null when it cannot be read.
  final Future<int?> Function(String dir) freeGb;
  final DateTime Function() _now;

  File _record(int n) => File('$pool/$n.json');
  String _root(int n) => '$pool/$n';

  /// Whether checkout [n] was made here: its record names this very path,
  /// and there is a real directory at it (no link) or nothing.
  bool _isOurs(int n) {
    final String root = _root(n);
    if (_Record.read(_record(n))?.root != root) return false;
    return switch (FileSystemEntity.typeSync(root, followLinks: false)) {
      FileSystemEntityType.notFound || FileSystemEntityType.directory => true,
      _ => false,
    };
  }

  void Function()? _lock(int n) {
    final File f = File('$pool/$n.lock');
    final String key = schedLockKey(f);
    if (schedProcessLocks.containsKey(key)) return null;
    final RandomAccessFile? raf = schedTryLock(f);
    if (raf == null) return null;
    schedProcessLocks[key] = this;
    return () {
      if (schedProcessLocks.remove(key) != null) raf.closeSync();
    };
  }

  /// The numbers to try, in order: the ones ready for [tree], the others by
  /// last use, then the ones still to be made.
  List<int> _order() {
    final Map<int, _Record> made = <int, _Record>{
      for (int n = 0; n < most; n++) n: ?_Record.read(_record(n)),
    };
    int rank(int n) => switch (made[n]) {
      null => 2,
      final _Record r => r.tree == tree ? 0 : 1,
    };
    return <int>[for (int n = 0; n < most; n++) n]..sort((int a, int b) {
      final int c = rank(a).compareTo(rank(b));
      if (c != 0 || made[a] == null || made[b] == null) {
        return c != 0 ? c : a.compareTo(b);
      }
      return made[b]!.used.compareTo(made[a]!.used);
    });
  }

  @override
  Future<({SchedLocalCheckout checkout, SchedLocalExecutor executor})?> take({
    required Map<String, String> environment,
    required void Function(Future<void> Function() stop) running,
    required void Function(String line) log,
    bool onlyReady = false,
  }) async {
    Directory(pool).createSync(recursive: true);
    for (final int n in _order()) {
      final void Function()? release = _lock(n);
      if (release == null) continue;
      bool held = false;
      try {
        final String root = _root(n);
        final bool ours = _isOurs(n);
        if (!ours &&
            FileSystemEntity.typeSync(root, followLinks: false) !=
                FileSystemEntityType.notFound) {
          log('checkout $root was not made by this scheduler; left alone');
          continue;
        }
        // Read under the lock: another job may have used it meanwhile.
        final _Record? was = ours ? _Record.read(_record(n)) : null;
        if (was?.tree != tree ||
            !Directory(root).existsSync() ||
            !await clean(root)) {
          if (onlyReady) continue;
          final int failed = was?.failed ?? 0;
          if (failed >= kSchedCheckoutFailures &&
              Directory(root).existsSync()) {
            log('checkout $root failed $failed times in a row; made anew');
            await Directory(root).delete(recursive: true);
          }
          final bool there = Directory(root).existsSync();
          if (!there) {
            final int? free = await freeGb(pool);
            if (free != null && free < kSchedCheckoutMinFreeGb) {
              log(
                'no checkout made for more batches at once: $free GB free '
                'on the disk of $pool, $kSchedCheckoutMinFreeGb needed',
              );
              return null;
            }
          }
          // Not ready until the preparation is through, however it ends.
          _write(n, null, failed: failed + 1);
          final Stopwatch sw = Stopwatch()..start();
          await make(root);
          await prepare(
            root,
            commit: commit,
            environment: environment,
            running: running,
            log: log,
          );
          log(
            'checkout $root ready in ${sw.elapsed.inSeconds}s'
            '${there ? '' : ' (new)'}',
          );
        }
        _write(n, tree);
        held = true;
        return (
          checkout: SchedLocalCheckout(n, root, release),
          executor: executor(root),
        );
      } finally {
        if (!held) release();
      }
    }
    return null;
  }

  void _write(int n, String? ready, {int failed = 0}) => _Record(
    root: _root(n),
    tree: ready,
    failed: failed,
    used: _now(),
  ).write(_record(n));

  /// Deletes the checkouts nobody used for [kSchedCheckoutIdle], and those
  /// past [most].
  Future<void> sweep(void Function(String line) log) async {
    final Directory dir = Directory(pool);
    if (!dir.existsSync()) return;
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      final RegExpMatch? m = RegExp(
        r'/(\d{1,3})\.json$',
      ).firstMatch(e.path.replaceAll(r'\', '/'));
      if (e is! File || m == null) continue;
      final int n = int.parse(m.group(1)!);
      final void Function()? release = _lock(n);
      if (release == null) continue;
      try {
        final _Record? r = _Record.read(e);
        if (r == null || !_isOurs(n)) continue;
        if (n < most && _now().difference(r.used) < kSchedCheckoutIdle) {
          continue;
        }
        final Directory root = Directory(_root(n));
        // The links in it go, never what they point to.
        if (root.existsSync()) await root.delete(recursive: true);
        e.deleteSync();
        log('deleted the unused checkout ${root.path}');
      } on FileSystemException catch (err) {
        // The record stays: the next sweep goes on with it.
        _write(n, null);
        log('could not delete the unused checkout ${_root(n)}: $err');
      } finally {
        release();
      }
    }
  }
}

/// The pool of the repository [repoRoot] belongs to, under [heavyDir].
Future<Directory> schedCheckoutPool(Directory heavyDir, String repoRoot) async {
  final String common = await _git(repoRoot, <String>[
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ]);
  final String key = sha256Hex(
    utf8.encode(heavyWorktreeKey(common)),
  ).substring(0, 8);
  return Directory('${heavyDir.path}/checkouts/$key');
}

Future<String> _git(String root, List<String> args) async {
  final ProcessResult r = await Process.run('git', <String>[
    '-C',
    root,
    ...args,
  ], stdoutEncoding: utf8);
  if (r.exitCode != 0) {
    throw SchedCheckoutError(
      'git ${args.join(' ')} in $root: ${'${r.stderr}'.trim()}',
    );
  }
  return '${r.stdout}'.trim();
}

/// A checkout at [root], empty when it was not there, whose objects are those of the repository
/// [repoRoot] belongs to, and which fetches what that one lacks from where it
/// does (a partial clone's missing blobs).
Future<void> schedMakeCheckout(String repoRoot, String root) async {
  final String objects = await _git(repoRoot, <String>[
    'rev-parse',
    '--path-format=absolute',
    '--git-path',
    'objects',
  ]);
  await _git(repoRoot, <String>['init', '--quiet', root]);
  // Left by a git that was ended with the preparation it was part of: whoever
  // is here holds the checkout, so nobody else's git is at work in it.
  final File stale = File('$root/.git/index.lock');
  if (stale.existsSync()) stale.deleteSync();
  File('$root/.git/objects/info/alternates')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('$objects\n');
  final ProcessResult settings = await Process.run('git', <String>[
    '-C',
    repoRoot,
    'config',
    '--get-regexp',
    r'^(remote\.origin\.(url|promisor|partialclonefilter)|core\.(longpaths|symlinks|autocrlf))$',
  ], stdoutEncoding: utf8);
  for (final String line in const LineSplitter().convert(
    '${settings.stdout}',
  )) {
    final int at = line.indexOf(' ');
    if (at <= 0) continue;
    await _git(root, <String>[
      'config',
      line.substring(0, at),
      line.substring(at + 1),
    ]);
  }
}

/// Gets the checkout [root] ready for [commit] with worker_prepare.sh of
/// [toolDir] (the tools of the worktree the job is of), on the Flutter SDK in
/// [sdkBin].
Future<void> schedPrepareCheckout(
  String root, {
  required String commit,
  required Map<String, String> environment,
  required void Function(Future<void> Function() stop) running,
  required void Function(String line) log,
  required String toolDir,
  required String sdkBin,
}) async {
  final Map<String, String> env = <String, String>{
    for (final MapEntry<String, String> e in Platform.environment.entries)
      // A checkout's own: what names another one would have the scripts work
      // on that, or skip its lock.
      if (!e.key.toUpperCase().startsWith('DIST_') &&
          !_notInherited.contains(e.key.toUpperCase()))
        e.key: e.value,
    ...environment,
    'DIST_CHECKOUT': root,
    // Hard links to the machine's cache in place of a gigabyte of copies.
    'FUSHI_VENDORED_LINK': '1',
  };
  final String path = env.keys.firstWhere(
    (String k) => k.toUpperCase() == 'PATH',
    orElse: () => 'PATH',
  );
  env[path] = '$sdkBin${Platform.isWindows ? ';' : ':'}${env[path] ?? ''}';
  final StepProcesses steps = StepProcesses();
  Future<void> step(String what, String exe, List<String> args) async {
    final Process p = await steps.start(
      exe,
      args,
      workingDirectory: root,
      environment: env,
      includeParentEnvironment: false,
    );
    running(() => steps.end(p));
    unawaited(p.stdin.close());
    final ({ProcessResult result, bool stalled, bool overran}) done =
        await collectDistProcess(
          p,
          stallAfter: kSchedCheckoutStall,
          ceiling: kSchedCheckoutCeiling,
          kill: () => steps.end(p),
          afterExit: () => steps.end(p),
        );
    final ProcessResult r = done.result;
    if (r.exitCode == 0 && !done.stalled && !done.overran) return;
    final List<String> said = <String>[
      for (final String l in const LineSplitter().convert(
        '${r.stdout}\n${r.stderr}',
      ))
        if (l.trim().isNotEmpty) l,
    ];
    for (final String l in said.skip(said.length > 40 ? said.length - 40 : 0)) {
      log('  $l');
    }
    throw SchedCheckoutError(
      '$what in $root '
      '${done.stalled || done.overran ? 'hung and was killed' : 'failed (exit ${r.exitCode})'}'
      '${said.isEmpty ? '' : ': ${said.last.trim()}'}',
    );
  }

  try {
    // What the native-asset hooks of the first test would download.
    if (!Directory('$root/.dart_tool/hooks_runner/shared').existsSync()) {
      await step('the hook downloads', Platform.resolvedExecutable, <String>[
        '$toolDir/worktree_seed.dart',
        'hooks',
        '--repo',
        root,
      ]);
    }
    await step('worker_prepare.sh', distBashExecutable(), <String>[
      '$toolDir/dist_test/worker_prepare.sh',
      commit,
    ]);
  } finally {
    await steps.close();
  }
}

/// Variables that say which SDK or checkout the run around this one is of.
const Set<String> _notInherited = <String>{
  'FLUTTER_ROOT',
  'FUSHI_HEAVY_WORKTREE_LOCK',
  'GIT_DIR',
  'GIT_INDEX_FILE',
  'GIT_WORK_TREE',
};

/// Whether no file of the checkout [root] differs from its commit, nor any
/// was added, but for what git ignores.
Future<bool> schedCheckoutClean(String root) async {
  final ProcessResult r = await Process.run('git', <String>[
    '-C',
    root,
    'status',
    '--porcelain',
  ]);
  return r.exitCode == 0 && '${r.stdout}'.trim().isEmpty;
}

/// The free space of [dir]'s disk in GB, or null when it cannot be read: as
/// the workers read theirs (worker_cache.sh).
Future<int?> schedDiskFreeGb(String dir) async {
  final ProcessResult r = await Process.run(distBashExecutable(), <String>[
    '-c',
    r'df -Pk "$1"',
    'df',
    dir,
  ]);
  if (r.exitCode != 0) return null;
  final List<String> rows = const LineSplitter().convert('${r.stdout}'.trim());
  if (rows.length < 2) return null;
  // <filesystem, spaces and all> <blocks> <used> <available> <n>% <mount>
  final RegExpMatch? m = RegExp(
    r'\s\d+\s+\d+\s+(\d+)\s+\d+%\s',
  ).firstMatch(rows.last);
  return m == null ? null : int.parse(m.group(1)!) ~/ (1 << 20);
}
