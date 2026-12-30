// Keeps this machine's disk from filling up: deletes what our tools made and
// can make again (disk/products.dart: only what is registered there), once
// nobody uses it, and says so. The command is fushi/tool/disk_room.dart; what
// is kept under which circumstances is in docs/agent/heavy-lease.md.
//
// Two reasons to delete:
//   * idle: not written to for its own time (days); at any amount of space.
//   * short: less than DiskLevels.low can be written on a disk. Then what is not
//     in use goes as well, the longest unused first, until DiskLevels.target
//     can. Each file system by itself: nothing is deleted on one because
//     another is short (a full C: is no reason to delete builds on D:).
//
// Never deleted, whatever the space: a checkout or clone, at any depth below
// what is registered, anything git tracks or does not ignore, anything a link points to (a link in a deleted directory goes,
// its target stays), what a process has open, a checkout's products while a
// heavy run holds it (its worktree lock is held here meanwhile), and what no
// register names. A directory gets another name before it is deleted: a build
// that starts meanwhile finds none, not half of one; what is left of a cleanup
// that was killed goes with the next. Whether it is unused is asked again once
// its checkout is held: what was built between the look and that stays.
//
// It has to work on a disk with nothing left at all, which is when it is needed
// most. So nothing on the way to a deletion may need a new block or file, as a
// new directory does on ext4 (not on tmpfs): the name is changed in place, a
// lock whose file cannot be made is one nobody has, and the log, the state and
// the lock of the cleanup itself are written if they can be. One thing that
// cannot be deleted is noted and keeps nothing else from going.
//
// The stores that already look after themselves are only told to do so, with a
// shorter time when the disk is short: flutter_sdk_store.dart, patched_pub.dart,
// sched/sched_local_checkouts.dart, tool/vendored_binaries.py. The scheduler's
// batch logs (sched_batch_logs.dart), the native libraries' store
// (tool/native_libs.*) and the workers' checkouts (dist_test/worker_cache.sh)
// bound themselves and are not touched here.
import 'dart:convert';
import 'dart:io';

import '../flutter_sdk_store.dart' as sdks;
import '../patched_pub.dart' as pubs;
import '../sched/sched_checkout_records.dart';
import '../sched/sched_local_checkouts.dart';
import '../test_flow/bounded_log.dart';
import '../test_flow/heavy_job.dart';
import '../worktree_seed/worktree_env.dart' show parseWorktreeList;
import 'free_space.dart';
import 'git_leftovers.dart';
import 'open_paths.dart';
import 'products.dart';

/// Something that could be deleted, and why it is not ([keep], null: it is).
class DiskFind {
  DiskFind({
    required this.product,
    required this.path,
    required this.bytes,
    required this.idle,
    required this.limit,
    this.checkout,
    this.hold,
  });

  final DiskProduct product;
  final String path;
  final int bytes;

  /// How long nothing in it was written, and how long that has to be.
  final Duration idle;
  final Duration limit;

  /// The checkout it is in.
  final String? checkout;

  /// Why it stays however long nobody used it.
  final String? hold;

  String? get keep =>
      hold ??
      (idle < limit
          ? 'written ${_ago(idle)} ago, kept for ${_ago(limit)}'
          : null);

  DiskFind within(Duration limit) => DiskFind(
    product: product,
    path: path,
    bytes: bytes,
    idle: idle,
    limit: limit,
    checkout: checkout,
    hold: hold,
  );
}

/// Something that was deleted (or would be).
typedef DiskDeleted = ({String what, String path, int bytes, String why});

/// What a cleanup did.
class DiskReport {
  DiskReport({required this.before, required this.dryRun});

  /// The disks it looked after, before and after.
  final List<DiskVolume> before;
  List<DiskVolume> after = const <DiskVolume>[];
  final bool dryRun;

  /// Those that were short once what is idle was gone ([DiskVolume.id]).
  final Set<String> shortDisks = <String>{};
  bool get short => shortDisks.isNotEmpty;
  final List<DiskDeleted> deleted = <DiskDeleted>[];
  final List<DiskFind> kept = <DiskFind>[];
  final List<String> notes = <String>[];

  int get bytes => deleted.fold(0, (int sum, DiskDeleted d) => sum + d.bytes);

  /// One line.
  String get summary {
    final String free = _free(after);
    if (deleted.isEmpty) {
      return 'Disk: $free free, nothing to delete${short ? ' though it is short' : ''}.';
    }
    final Map<String, int> by = <String, int>{};
    for (final DiskDeleted d in deleted) {
      by[d.what] = (by[d.what] ?? 0) + d.bytes;
    }
    final List<String> parts = <String>[
      for (final MapEntry<String, int> e
          in by.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
        '${e.key} ${sizeText(e.value)}',
    ];
    return 'Disk: $free free${dryRun ? ' now; a cleanup would delete' : ' after deleting'} '
        '${sizeText(bytes)} nobody used (${parts.join(', ')}).';
  }
}

/// `12.0 GB`, or with more than one disk `12.0 GB on /, 1.0 GB on /tmp`.
String _free(List<DiskVolume> disks) {
  String one(DiskVolume v) => v.left.isEmpty ? '?' : v.left;
  return disks.isEmpty
      ? '?'
      : disks.length == 1
      ? one(disks.single)
      : disks.map((DiskVolume v) => '${one(v)} on ${v.at}').join(', ');
}

/// What a cleanup works on; tests make one over temporary directories.
class DiskRoom {
  DiskRoom({
    required this.roots,
    required this.temp,
    required this.heavyDir,
    required this.environment,
    this.levels = const DiskLevels(),
    this.ownMachine = true,
    this.stores = true,
    this.spare,
    this.repositories = const <String>[],
    this.dryRun = false,
    DateTime Function()? now,
    DiskVolume? Function(String path)? volume,
    OpenPaths? Function()? openPaths,
  }) : _now = now ?? DateTime.now,
       _volumeAt = volume ?? volumeAt,
       _openPaths = openPaths ?? OpenPaths.now;

  /// For this process: the repository this file is in, and [roots].
  factory DiskRoom.here({
    List<String> roots = const <String>[],
    String? spare,
    bool dryRun = false,
  }) {
    final Map<String, String> env = Platform.environment;
    return DiskRoom(
      roots: roots,
      temp: Directory.systemTemp.path,
      heavyDir: heavyStateDir(env),
      environment: env,
      levels: DiskLevels.of(env),
      ownMachine: !isSessionMachine(env),
      spare: spare,
      repositories: <String>[
        // The seed of a cloud machine, whose pulls left the most.
        if ((env['FUSHI_CLOUD_BASE'] ?? '').isNotEmpty)
          '${env['FUSHI_CLOUD_BASE']}/seed',
      ],
      dryRun: dryRun,
    );
  }

  /// A machine made for a session or a job and thrown away after it: Anthropic
  /// says so of its own, tool/cloud_session/setup.sh leaves [kDisposableMark]
  /// on the others it is run on. Not the mere name of an installation
  /// (FUSHI_CLOUD_BASE): tool/cloud_units/env.sh sets that wherever it is read,
  /// on somebody's own computer too. Unknown is somebody's own.
  static bool isSessionMachine(Map<String, String> env) {
    if (env['CLAUDE_CODE_REMOTE'] == 'true') return true;
    final String base = env['FUSHI_CLOUD_BASE'] ?? '';
    return base.isNotEmpty && File('$base/$kDisposableMark').existsSync();
  }

  /// In the installation's directory, written by tool/cloud_session/setup.sh.
  static const String kDisposableMark = 'disposable-machine';

  /// Checkouts of the repositories to look at: each stands for all worktrees
  /// of its repository.
  final List<String> roots;
  final String temp;
  final Directory heavyDir;
  final Map<String, String> environment;
  final DiskLevels levels;

  /// Somebody's own machine, where a short disk deletes less eagerly
  /// ([kOwnMachineShortIdle]).
  final bool ownMachine;

  /// Whether the machine's stores are told to clean up as well.
  final bool stores;

  /// A checkout about to be built in: its products are left alone.
  final String? spare;

  /// More repositories to rid of what cut-off transfers left, and of nothing
  /// else. Given, never taken from [environment] here: a room made over a
  /// temporary directory reaches nothing outside it.
  final List<String> repositories;
  final bool dryRun;
  final DateTime Function() _now;
  final DiskVolume? Function(String path) _volumeAt;
  final OpenPaths? Function() _openPaths;

  Directory get _state => Directory('${heavyDir.path}/disk-room');
  File get logFile => File('${_state.path}/log.txt');
  File get _stateFile => File('${_state.path}/state.json');

  late final Map<String, String> _gitEnv = sdks.cleanGitEnvironment(
    environment,
  );

  // ---- disks --------------------------------------------------------------

  final Map<String, String?> _diskOf = <String, String?>{};

  /// The disk [path], a file or directory, is on: that of the directory it is
  /// in. Null when the system does not say.
  String? diskOf(String path) => _diskOf.putIfAbsent(
    Directory(path).parent.path,
    () => _volumeAt(Directory(path).parent.path)?.id,
  );

  List<DiskVolume> _disks(Iterable<String> dirs) {
    final Map<String, DiskVolume> disks = <String, DiskVolume>{};
    for (final String d in dirs) {
      final DiskVolume? v = _volumeAt(d);
      if (v != null) disks.putIfAbsent(v.id, () => v);
    }
    return disks.values.toList();
  }

  /// The disks a run in [spare] (or anywhere in [roots]) writes to, as they are
  /// now.
  List<DiskVolume> written() => _disks(<String>{
    if (spare != null) spare! else ...roots,
    temp,
    heavyDir.path,
  });

  /// One directory on each disk that something is looked for on.
  late final List<String> _places = () {
    final Set<String> seen = <String>{};
    return <String>[
      for (final String d in <String>{
        ...roots,
        temp,
        heavyDir.path,
        ...checkouts,
      })
        if (_volumeAt(d) case final DiskVolume v when seen.add(v.id)) d,
    ];
  }();

  bool isShort(DiskVolume v) => levels.lacks(v, (DiskLevels l) => l.low);

  // ---- where things are ---------------------------------------------------

  /// Every checkout of the repositories of [roots], and those that use the SDK
  /// store, with links resolved. Not the scheduler's own (they have their
  /// store).
  late final List<String> checkouts = _findCheckouts();

  List<String> _findCheckouts() {
    final Set<String> found = <String>{};
    void addCheckout(String path) => _part(path, () {
      if (File('$path/fushi/pubspec.yaml').existsSync() &&
          FileSystemEntity.typeSync('$path/.git') !=
              FileSystemEntityType.notFound) {
        found.add(_slashes(Directory(path).resolveSymbolicLinksSync()));
      }
    });

    for (final String root in roots) {
      // Names [root]'s own as well; when git cannot say, there is none.
      _part(root, () {
        final ProcessResult r = _git(root, <String>[
          'worktree',
          'list',
          '--porcelain',
        ]);
        if (r.exitCode == 0) {
          parseWorktreeList('${r.stdout}').forEach(addCheckout);
        }
      });
    }
    if (stores) {
      for (final FileSystemEntity f in _in(
        '${sdks.defaultSdkStore(environment)}/refs',
      )) {
        if (f is File && !f.path.endsWith('.part')) {
          _part(f.path, () => addCheckout(f.readAsStringSync().trim()));
        }
      }
    }
    final String own = '${_slashes(heavyDir.absolute.path)}/';
    return found.where((String c) => !c.startsWith(own)).toList()..sort();
  }

  ProcessResult _git(String root, List<String> args) => Process.runSync(
    'git',
    <String>['-C', root, ...args],
    environment: _gitEnv,
    includeParentEnvironment: false,
    stdoutEncoding: utf8,
  );

  /// Everything there is of [kDiskProducts], with why it stays, by the times
  /// for a disk that is not short.
  List<DiskFind> look() {
    final OpenPaths? open = _openPaths();
    final List<DiskFind> found = <DiskFind>[];
    _part(temp, () => found.addAll(_inTemp(open)));
    for (final String c in checkouts) {
      _part(c, () => found.addAll(_inCheckout(c, open)));
    }
    return found;
  }

  /// What could not be done, for the log.
  final List<String> _notes = <String>[];

  /// One part of a cleanup: that it fails is noted, and stops no other.
  void _part(String what, void Function() body) {
    try {
      body();
    } on Exception catch (e) {
      _notes.add('$what: $e');
    }
  }

  Duration _shortLimit(DiskProduct p) {
    final Duration s = p.shortIdle;
    return ownMachine && s > Duration.zero && s < kOwnMachineShortIdle
        ? kOwnMachineShortIdle
        : s;
  }

  List<DiskFind> _inCheckout(String root, OpenPaths? open) {
    final Map<String, DiskProduct> found = <String, DiskProduct>{};
    for (final DiskProduct p in kDiskProducts) {
      if (p.place != DiskPlace.checkout) continue;
      for (final String pattern in p.paths) {
        for (final String rel in _expand(root, pattern)) {
          if (p == kMovedAside && !kAside.hasMatch(_name(rel))) continue;
          // Not again what is in, or holds, something registered before it.
          if (!found.keys.any((String f) => _within(rel, f))) {
            found.putIfAbsent(rel, () => p);
          }
        }
      }
    }
    if (found.isEmpty) return const <DiskFind>[];
    final String? locked = _heavyHolds(root) ? 'a heavy run holds it' : null;
    final Set<String> ignored = _ignored(root, found.keys, <String>{
      for (final MapEntry<String, DiskProduct> e in found.entries)
        if (e.value == kMovedAside) e.key,
    });
    return <DiskFind>[
      for (final MapEntry<String, DiskProduct> e in found.entries)
        _find(
          e.value,
          '$root/${e.key}',
          open: open,
          checkout: root,
          hold: !ignored.contains(e.key)
              ? 'git does not ignore it, or tracks files in it'
              : spare != null &&
                    heavyWorktreeKey(spare!) == heavyWorktreeKey(root)
              ? 'about to be used'
              : locked,
        ),
    ];
  }

  /// Which of [rels] git ignores, or [ours] has, and has no file in. ([ours]: it
  /// was ignored by the name it had; a checkout from before that is does not
  /// ignore the new one.)
  Set<String> _ignored(String root, Iterable<String> rels, Set<String> ours) {
    // `-z` only goes with names on stdin; those it still quotes (a quote, a
    // newline) stay.
    final ProcessResult ignored = _git(root, <String>[
      '-c',
      'core.quotePath=false',
      'check-ignore',
      '--',
      for (final String r in rels) r,
    ]);
    final ProcessResult tracked = _git(root, <String>[
      'ls-files',
      '-z',
      '--',
      for (final String r in rels) ':(literal)$r',
    ]);
    if (ignored.exitCode > 1 || tracked.exitCode != 0) return <String>{};
    final List<String> has = '${tracked.stdout}'.split('\u0000');
    return <String>{
      ...const LineSplitter().convert('${ignored.stdout}'),
      ...ours,
    }.where((String r) => !has.any((String t) => _within(t, r))).toSet();
  }

  /// What there is of [pattern] below [root], relative; nothing that a link is
  /// on the way to, nor a link itself.
  List<String> _expand(String root, String pattern) {
    List<String> at = <String>[''];
    for (final String segment in pattern.split('/')) {
      final List<String> next = <String>[];
      final RegExp match = diskPattern(segment);
      for (final String dir in at) {
        final String base = dir.isEmpty ? root : '$root/$dir';
        final List<String> names = segment.contains('*')
            ? <String>[
                for (final FileSystemEntity e in _in(base))
                  if (match.hasMatch(_name(e.path))) _name(e.path),
              ]
            : <String>[segment];
        for (final String n in names) {
          final FileSystemEntityType type = FileSystemEntity.typeSync(
            '$base/$n',
            followLinks: false,
          );
          if (type == FileSystemEntityType.directory ||
              type == FileSystemEntityType.file) {
            next.add(dir.isEmpty ? n : '$dir/$n');
          }
        }
      }
      at = next;
    }
    return at..sort();
  }

  List<DiskFind> _inTemp(OpenPaths? open) {
    final Directory dir = Directory(temp);
    if (!dir.existsSync()) return const <DiskFind>[];
    final String base = _slashes(dir.resolveSymbolicLinksSync());
    final List<FileSystemEntity> entries = _in(base);
    final List<DiskFind> out = <DiskFind>[];
    for (final DiskProduct p in kDiskProducts) {
      final bool aside = p == kMovedAside;
      if (p.place != DiskPlace.temp && !aside) continue;
      final RegExp names = aside ? kAside : tempEntry(p.temp);
      for (final FileSystemEntity e in entries) {
        final String path = '$base/${_name(e.path)}';
        if (e is! Directory ||
            !names.hasMatch(_name(path)) ||
            keptTemp(_name(path)) ||
            !(aside || _ofCreateTemp(e))) {
          continue;
        }
        out.add(
          _find(
            p,
            path,
            open: open,
            hold:
                checkouts.any(
                  (String c) => _within(c, path) || _within(path, c),
                )
                ? _holdsGit
                : null,
          ),
        );
      }
    }
    return out;
  }

  /// Whether only its owner can look into [d]: every createTemp and mkdtemp makes
  /// it so, and a person's `mkdir` does not, whatever they call it. (Windows has
  /// no such thing to go by.)
  static bool _ofCreateTemp(Directory d) =>
      Platform.isWindows || d.statSync().mode & 0x3f == 0;

  static const String _holdsGit = 'it is a checkout, or holds one';

  DiskFind _find(
    DiskProduct product,
    String path, {
    required OpenPaths? open,
    Duration? limit,
    String? checkout,
    String? hold,
  }) {
    final ({int bytes, DateTime newest, String? hold}) m = _measure(
      path,
      own: product.ownRepositories,
    );
    return DiskFind(
      product: product,
      path: path,
      bytes: m.bytes,
      idle: _now().difference(m.newest),
      limit: limit ?? product.idle,
      checkout: checkout,
      hold:
          hold ??
          m.hold ??
          (open == null && !Platform.isWindows
              ? 'nothing says what is open here'
              : (open?.holds(path) ?? false)
              ? 'a process has it open'
              : null),
    );
  }

  /// The size of what is at [path], when anything in it was last written, and
  /// why that is not to be deleted: a repository somewhere in it is somebody's,
  /// whatever the directory is called, and may have work that is nowhere else.
  /// Not those called [own] right in it ([DiskProduct.ownRepositories]).
  ({int bytes, DateTime newest, String? hold}) _measure(
    String path, {
    List<String> own = const <String>[],
  }) {
    // Changed as well as modified: what was moved or unpacked here a minute ago
    // keeps the times it had (Windows: made, instead of changed).
    DateTime last(FileStat s) =>
        s.changed.isAfter(s.modified) ? s.changed : s.modified;
    final FileStat top = FileStat.statSync(path);
    int bytes = top.type == FileSystemEntityType.file ? top.size : 0;
    DateTime newest = last(top);
    String? hold;
    if (top.type == FileSystemEntityType.directory) {
      try {
        for (final FileSystemEntity e in Directory(
          path,
        ).listSync(recursive: true, followLinks: false)) {
          final String at = _slashes(e.path);
          final String name = _name(at);
          if ((name == '.git' && !at.contains('/_deps/')) ||
              // A bare one. (`_deps`: what CMake cloned for a build.)
              (name == 'objects' &&
                  File('${e.parent.path}/HEAD').existsSync() &&
                  !at.contains('/.git/') &&
                  !own.any((String o) => at == '${_slashes(path)}/$o/$name'))) {
            hold = _holdsGit;
          }
          if (e is Link) continue;
          final FileStat s = e.statSync();
          if (s.type == FileSystemEntityType.notFound) continue;
          if (s.type == FileSystemEntityType.file) bytes += s.size;
          if (last(s).isAfter(newest)) newest = last(s);
        }
      } on FileSystemException {
        // Something is at work in it, or it is not all ours to read.
        hold ??= 'not all of it can be read';
      }
    }
    return (bytes: bytes, newest: newest, hold: hold);
  }

  File _lockOf(String checkout) =>
      File('$checkout/.codex-test/heavy/worktree.lock');

  /// Whether a heavy run holds [checkout] now. Only looks: no file is made.
  bool _heavyHolds(String checkout) {
    final File f = _lockOf(checkout);
    if (!f.existsSync()) return false;
    RandomAccessFile? raf;
    try {
      raf = f.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
      return false;
    } on FileSystemException {
      return true;
    } finally {
      raf?.closeSync();
    }
  }

  // ---- deleting -----------------------------------------------------------

  int _aside = 0;

  /// Deletes [f], unless it turns out to be in use or cannot be: whether it is
  /// gone. Nothing here needs room on the disk.
  Future<bool> _delete(DiskFind f) async {
    HeavyWorktreeLock? lock;
    try {
      if (f.checkout case final String checkout) lock = await _hold(checkout);
      // Again, now that no heavy run can start in its checkout: since the look
      // somebody may have built in it, or begun to use it.
      if (FileSystemEntity.typeSync(f.path, followLinks: false) ==
              FileSystemEntityType.link ||
          _find(f.product, f.path, open: _openPaths(), limit: f.limit).keep !=
              null) {
        return false;
      }
      if (FileSystemEntity.isFileSync(f.path)) {
        File(f.path).deleteSync();
        return true;
      }
      Directory at = Directory(f.path);
      if (f.product != kMovedAside) {
        if (f.checkout case final String checkout) _ignoreAside(checkout);
        try {
          // Windows: fails while anything in it is open.
          at = at.renameSync('${at.parent.path}/${asideName(pid, _aside++)}');
        } on FileSystemException catch (e) {
          // The longer name may be one too many for the block the names of its
          // directory are in. Where it is, then.
          if (!isDiskFull(e)) rethrow;
        }
      }
      pubs.deleteTree(at);
      return true;
    } on HeavyWaitTimeout {
      return false;
    } on FileSystemException catch (e) {
      // Its checkout is not ours to write in, or it is in use (Windows).
      _notes.add('could not delete ${f.path}: $e');
      // What is left of one that has its new name goes with the next cleanup.
      return FileSystemEntity.typeSync(f.path, followLinks: false) ==
          FileSystemEntityType.notFound;
    } finally {
      lock?.release();
    }
  }

  final Set<String> _ignoring = <String>{};

  /// Has git ignore [kAsidePattern] in all worktrees of the repository of
  /// [checkout]: where the .gitignore is older than the name, a cleanup that is
  /// killed would leave its gigabytes to the next `git add -A` (heavy.dart does
  /// that for every run, to know what it runs on). When there is no room for the
  /// line, there is after the first thing that is deleted.
  void _ignoreAside(String checkout) {
    final String? objects = gitObjects(checkout);
    if (objects == null || _ignoring.contains(objects)) return;
    final File exclude = File('${Directory(objects).parent.path}/info/exclude');
    try {
      final String had = exclude.existsSync() ? exclude.readAsStringSync() : '';
      if (!const LineSplitter().convert(had).contains(kAsidePattern)) {
        exclude.parent.createSync(recursive: true);
        final RandomAccessFile f = exclude.openSync(mode: FileMode.append);
        final int end = f.lengthSync();
        try {
          f.writeStringSync(
            '${had.isEmpty || had.endsWith('\n') ? '' : '\n'}$kAsidePattern\n',
          );
        } on FileSystemException {
          // Not half a line.
          f.truncateSync(end);
          rethrow;
        } finally {
          f.closeSync();
        }
      }
      _ignoring.add(objects);
    } on FileSystemException {
      // Deleting goes on.
    }
  }

  /// Takes the lock of [checkout], so that no heavy run starts there. Null where
  /// there is no file for it and none can be made, on a full disk: then no run
  /// has it, and none that starts can take it either before something is gone.
  Future<HeavyWorktreeLock?> _hold(String checkout) async {
    try {
      return await takeHeavyWorktreeLock(
        checkout,
        'disk cleanup',
        waitMax: Duration.zero,
        log: (String _) {},
      );
    } on FileSystemException {
      if (FileSystemEntity.typeSync(_lockOf(checkout).path) !=
          FileSystemEntityType.notFound) {
        rethrow;
      }
      return null;
    }
  }

  /// Takes the machine's cleanup lock: `busy` while another process has it for
  /// longer than [wait].
  ///
  /// Where there is no file for it and none can be made, it goes on without: the
  /// lock saves two cleanups from doing the same twice, no more. Each checkout
  /// has its own lock, and a directory can be moved aside only once.
  Future<({RandomAccessFile? lock, bool busy})> _cleaning(Duration wait) async {
    final Stopwatch sw = Stopwatch()..start();
    while (true) {
      final RandomAccessFile raf;
      try {
        _state.createSync(recursive: true);
        raf = File(
          '${_state.path}/cleaning.lock',
        ).openSync(mode: FileMode.append);
      } on FileSystemException catch (e) {
        _notes.add('cleaning up without the lock: $e');
        return (lock: null, busy: false);
      }
      try {
        raf.lockSync(FileLock.exclusive);
        return (lock: raf, busy: false);
      } on FileSystemException {
        raf.closeSync();
      }
      if (sw.elapsed >= wait) return (lock: null, busy: true);
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  /// Deletes what is idle and, when the disk is short, what else it takes.
  /// Null when another process is cleaning up for longer than [wait].
  Future<DiskReport?> clean({
    Duration wait = Duration.zero,
    bool? shortNow,
  }) async {
    final (:RandomAccessFile? lock, :bool busy) = dryRun
        ? (lock: null, busy: false)
        : await _cleaning(wait);
    if (busy) return null;
    try {
      final DiskReport r = DiskReport(before: _disks(_places), dryRun: dryRun);
      final Map<String?, int> freed = <String?, int>{};
      List<DiskVolume> disks() => dryRun
          ? <DiskVolume>[
              for (final DiskVolume v in r.before)
                DiskVolume(
                  id: v.id,
                  at: v.at,
                  total: v.total,
                  free: v.free == null ? null : v.free! + (freed[v.id] ?? 0),
                  // Not counted: short of them, it says all that may go.
                  freeFiles: v.freeFiles,
                  totalFiles: v.totalFiles,
                ),
            ]
          : _disks(_places);
      void took(String what, String path, int bytes, String why, {String? on}) {
        r.deleted.add((what: what, path: path, bytes: bytes, why: why));
        final String? disk = diskOf(on ?? path);
        freed[disk] = (freed[disk] ?? 0) + bytes;
        if (!dryRun) _write('deleted $path (${sizeText(bytes)}, $what: $why)');
      }

      Future<bool> delete(DiskFind f, String why) async {
        final bool gone = dryRun || await _delete(f);
        if (gone) took(f.product.id, f.path, f.bytes, why);
        return gone;
      }

      _sweepGit(took);
      final List<DiskFind> rest = <DiskFind>[];
      for (final DiskFind f in look()) {
        if (f.keep != null || !await delete(f, 'unused for ${_ago(f.idle)}')) {
          rest.add(f);
        }
      }
      if (stores) {
        _part('vendored archives', () => _shareVendored(took));
        await _stores(short: null, took: took);
      }
      r.shortDisks.addAll(<String>[
        for (final DiskVolume v in disks())
          if (shortNow ?? isShort(v)) v.id,
      ]);
      // Whether what is on the disk of [path] may have to go for it.
      bool wanted(String path) {
        final String? disk = diskOf(path);
        if (!r.shortDisks.contains(disk)) return false;
        if (shortNow == true) return true;
        final DiskVolume? v = disks()
            .where((DiskVolume v) => v.id == disk)
            .firstOrNull;
        return v != null && levels.lacks(v, (DiskLevels l) => l.target);
      }

      if (r.short) {
        rest.sort((DiskFind a, DiskFind b) => b.idle.compareTo(a.idle));
        for (int i = 0; i < rest.length; i++) {
          if (!r.shortDisks.contains(diskOf(rest[i].path))) continue;
          final DiskFind f = rest[i] = rest[i].within(
            _shortLimit(rest[i].product),
          );
          if (f.keep == null &&
              wanted(f.path) &&
              await delete(
                f,
                'the disk is short; unused for ${_ago(f.idle)}',
              )) {
            rest.removeAt(i--);
          }
        }
        if (stores) await _stores(short: wanted, took: took);
      }
      r.kept.addAll(rest);
      r.after = dryRun ? r.before : disks();
      r.notes.addAll(_notes.toSet());
      _notes.clear();
      if (!dryRun) {
        for (final String n in r.notes) {
          _write(n);
        }
        _write(r.summary);
        _saveState(r);
      }
      return r;
    } finally {
      lock?.closeSync();
    }
  }

  void _write(String line) {
    try {
      appendBoundedLog(
        logFile,
        '${_now().toIso8601String()} $line\n',
        maxBytes: 1 << 20,
      );
    } on FileSystemException {
      // A full disk is what this is about: deleting goes on.
    }
  }

  void _saveState(DiskReport r) {
    try {
      replaceFileWhole(
        _stateFile,
        jsonEncode(<String, Object?>{
          'atMs': _now().millisecondsSinceEpoch,
          // Those that still are.
          'short': <String>[
            for (final DiskVolume v in r.after)
              if (isShort(v)) v.id,
          ],
        }),
      );
    } on FileSystemException {
      // As in _write.
    }
  }

  /// When the last cleanup ended, and which disks were short all the same.
  ({DateTime at, Set<String> short})? last() {
    try {
      final Object? j = jsonDecode(_stateFile.readAsStringSync());
      if (j is! Map<String, Object?>) return null;
      final Object? at = j['atMs'];
      if (at is! int) return null;
      return (
        at: DateTime.fromMillisecondsSinceEpoch(at),
        short: <String>{
          if (j['short'] case final List<Object?> short)
            ...short.whereType<String>(),
        },
      );
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  // ---- the stores ---------------------------------------------------------

  /// Object directories of the repositories of all checkouts, of the
  /// scheduler's own checkouts, of the cloud mailboxes and of [repositories].
  Set<String> _objectDirs() {
    final Set<String> dirs = <String>{};
    for (final String root in <String>[
      ...repositories,
      ...roots,
      ...checkouts,
      ..._children('${heavyDir.path}/cloud'),
      for (final String pool in _children('${heavyDir.path}/checkouts'))
        ..._children(pool),
    ]) {
      _part(root, () {
        final String? o = gitObjects(root);
        if (o != null) dirs.add(o);
      });
    }
    return dirs;
  }

  List<FileSystemEntity> _in(String dir) {
    try {
      return Directory(dir).listSync(followLinks: false);
    } on FileSystemException {
      return const <FileSystemEntity>[];
    }
  }

  List<String> _children(String dir) => <String>[
    for (final FileSystemEntity e in _in(dir))
      if (e is Directory) _slashes(e.path),
  ];

  void _sweepGit(_Took took) {
    for (final String objects in _objectDirs()) {
      GitSweep s = (paths: const <String>[], bytes: 0);
      _part(
        objects,
        () => s = sweepGitLeftovers(
          objects,
          before: _now().subtract(kGitLeftoverIdle),
          dryRun: dryRun,
          openPaths: _openPaths,
        ),
      );
      if (s.paths.isNotEmpty) {
        took(
          'git-leftovers',
          '$objects: ${<String>[for (final String p in s.paths.take(20)) p.substring(objects.length + 1), if (s.paths.length > 20) 'and ${s.paths.length - 20} more'].join(' ')}',
          s.bytes,
          'left by git transfers that were cut off',
          on: objects,
        );
      }
    }
  }

  /// One data for the archives every checkout has (tool/vendored_binaries.py).
  void _shareVendored(_Took took) {
    final ({List<String> paths, int bytes})? s = _vendored(<String>[
      'share',
      ...checkouts,
    ]);
    if (s != null && s.paths.isNotEmpty) {
      took(
        'vendored-copies',
        '${s.paths.length} files in checkouts',
        s.bytes,
        'now hard links to the cache',
        on: s.paths.first,
      );
    }
  }

  ({List<String> paths, int bytes})? _vendored(
    List<String> args, {
    bool look = false,
  }) {
    if (checkouts.isEmpty) return null;
    final String? script = <String?>[_ownRepo(), ...checkouts]
        .whereType<String>()
        .map((String c) => '$c/tool/vendored_binaries.py')
        .where((String f) {
          final File file = File(f);
          return file.existsSync() &&
              file.readAsStringSync().contains('def command_share(');
        })
        .firstOrNull;
    if (script == null) return null;
    for (final String python
        in Platform.isWindows
            ? const <String>['python', 'python3']
            : const <String>['python3', 'python']) {
      try {
        final ProcessResult r = Process.runSync(python, <String>[
          script,
          args.first,
          '--json',
          if (dryRun || look) '--dry-run',
          ...args.skip(1),
        ], environment: environment);
        _notes.addAll(
          const LineSplitter().convert('${r.stderr}'.trim()).reversed.take(5),
        );
        if (r.exitCode != 0) continue;
        final Object? j = jsonDecode('${r.stdout}'.trim().split('\n').last);
        if (j is Map<String, Object?> &&
            j['paths'] is List<Object?> &&
            j['bytes'] is int) {
          return (
            paths: (j['paths']! as List<Object?>).whereType<String>().toList(),
            bytes: j['bytes']! as int,
          );
        }
      } on ProcessException {
        continue;
      }
    }
    return null;
  }

  static String? _ownRepo() {
    if (!Platform.script.isScheme('file')) return null;
    final String script = _slashes(Platform.script.toFilePath());
    final int at = script.lastIndexOf('/fushi/tool/');
    return at < 0 ? null : script.substring(0, at);
  }

  /// [short]: null for what is idle by the stores' own times; else by the short
  /// ones, only in those whose directory it is true for.
  Future<void> _stores({
    required bool Function(String path)? short,
    required _Took took,
  }) async {
    // As the products': a day where the machine is somebody's own.
    final Duration least = ownMachine
        ? kOwnMachineShortIdle
        : const Duration(hours: 1);
    final List<String> gc = <String>[
      'gc',
      '--unused-days',
      '${short == null ? 14 : 1}',
      ...checkouts,
    ];
    _part('vendored cache', () {
      ({List<String> paths, int bytes})? old = _vendored(
        gc,
        look: short != null,
      );
      if (old == null || old.paths.isEmpty) return;
      if (short != null) {
        // Where the cache is, its own entries say.
        old = short(old.paths.first) ? (dryRun ? old : _vendored(gc)) : null;
      }
      for (final String p in old?.paths ?? const <String>[]) {
        took(
          'vendored-cache',
          p,
          old!.bytes ~/ old.paths.length,
          'no checkout wants this version any more',
        );
      }
    });
    final String pools = '${heavyDir.path}/checkouts';
    if (short == null || (Directory(pools).existsSync() && short(pools))) {
      for (final String pool in _children(pools)) {
        try {
          await _schedCheckouts(
            pool,
            short == null ? kSchedCheckoutIdle : least,
            took,
          );
        } on Exception catch (e) {
          _notes.add('$pool: $e');
        }
      }
    }
    if (dryRun) return;
    // Their own rules, on a clock that is ahead by what the short time takes
    // off: nothing a checkout uses is theirs to delete at any time.
    Future<void> store(String dir, void Function(DateTime at) gc) async {
      if (!Directory(dir).existsSync() || !(short?.call(dir) ?? true)) return;
      final int? had = _volumeAt(dir)?.free;
      try {
        gc(
          _now().add(
            short == null
                ? Duration.zero
                : sdks.kEntryMaxIdle - kOwnMachineShortIdle,
          ),
        );
      } on Object catch (e) {
        _notes.add('$dir: $e');
      }
      final int? has = _volumeAt(dir)?.free;
      if (had != null && has != null && has - had > 50 << 20) {
        took(_name(dir), dir, has - had, 'entries no checkout uses');
      }
    }

    final sdks.FlutterSdkStoreEnv sdk = sdks.FlutterSdkStoreEnv(
      repoRoot: checkouts.firstOrNull ?? temp,
      store: sdks.defaultSdkStore(environment),
      environment: environment,
      log: _notes.add,
    );
    await store(sdk.store, (DateTime at) => sdks.gcStore(sdk, now: at));
    if (checkouts.isNotEmpty) {
      final pubs.PatchedPubEnv pub = pubs.PatchedPubEnv.fromEnvironment(
        checkouts.first,
      );
      await store(pub.store, (DateTime at) => pubs.gcStore(pub, now: at));
    }
  }

  /// The checkouts the scheduler keeps for local batches in [pool]
  /// (sched_local_checkouts.dart), by its own sweep: it knows which it made
  /// and holds their locks.
  Future<void> _schedCheckouts(String pool, Duration idle, _Took took) async {
    final Map<String, int> unused = <String, int>{};
    for (final FileSystemEntity e in Directory(
      pool,
    ).listSync(followLinks: false)) {
      if (e is! File || !RegExp(r'^\d+\.json$').hasMatch(_name(e.path))) {
        continue;
      }
      final SchedCheckoutRecord? r = SchedCheckoutRecord.read(e);
      if (r != null && _now().difference(r.used) >= idle) {
        unused[_slashes(r.root)] = _measure(r.root).bytes;
      }
    }
    if (unused.isEmpty) return;
    if (!dryRun) {
      await SchedLocalCheckouts(
        pool: Directory(pool),
        commit: '',
        tree: '',
        most: 1000,
        executor: (String _) => throw StateError('only swept'),
        make: (String _) => throw StateError('only swept'),
        prepare:
            (
              String _, {
              required String commit,
              required Map<String, String> environment,
              required void Function(Future<void> Function() stop) running,
              required void Function(String line) log,
            }) => throw StateError('only swept'),
        clean: (String _) async => true,
        freeGb: (String _) async => null,
        now: () => _now().add(kSchedCheckoutIdle - idle),
      ).sweep(_notes.add);
    }
    for (final MapEntry<String, int> e in unused.entries) {
      if (dryRun || !Directory(e.key).existsSync()) {
        took(
          'sched-checkout',
          e.key,
          e.value,
          'no batch used it for ${_ago(idle)}',
        );
      }
    }
  }

  // ---- saying it ----------------------------------------------------------

  /// What takes the most room, for a person to decide on: sizes as `du` counts
  /// them (a hard link once). [on]: only on these disks. Empty where there is
  /// no `du`.
  List<({String path, int bytes, String? hint})> takers({Set<String>? on}) {
    if (Platform.isWindows)
      return const <({String path, int bytes, String? hint})>[];
    final String home = environment['HOME'] ?? '';
    final Set<String> paths = <String>{
      for (final String o in _objectDirs()) Directory(o).parent.path,
      ...checkouts,
      '$home/.cache/fushi',
      '$home/.pub-cache',
      '$home/.cargo',
      '$home/.gradle',
      heavyDir.path,
      temp,
    };
    final ProcessResult r = Process.runSync('du', <String>[
      '-skx',
      for (final String p in paths)
        if (Directory(p).existsSync() &&
            (on == null || on.contains(_volumeAt(p)?.id)))
          p,
    ]);
    final List<({String path, int bytes, String? hint})> out =
        <({String path, int bytes, String? hint})>[
          for (final String line in const LineSplitter().convert('${r.stdout}'))
            if (line.split('\t') case [final String kb, final String path])
              (
                path: path,
                bytes: (int.tryParse(kb) ?? 0) * 1024,
                hint: _hint(path),
              ),
        ]..sort((a, b) => b.bytes.compareTo(a.bytes));
    return out.take(12).toList();
  }

  String? _hint(String path) {
    if (File('$path/.git').existsSync()) {
      final ProcessResult status = _git(path, <String>[
        'status',
        '--porcelain',
      ]);
      if (status.exitCode != 0) return null;
      if ('${status.stdout}'.trim().isNotEmpty) {
        return 'has uncommitted changes';
      }
      final ProcessResult pushed = _git(path, <String>[
        'for-each-ref',
        '--contains',
        'HEAD',
        '--count=1',
        'refs/remotes',
      ]);
      return '${pushed.stdout}'.trim().isEmpty
          ? 'has commits that are nowhere else'
          : 'clean and pushed; when nobody works in it: '
                'git worktree remove $path';
    }
    final Directory packs = Directory('$path/objects/pack');
    if (packs.existsSync()) {
      final int n = packs
          .listSync(followLinks: false)
          .where((FileSystemEntity e) => e.path.endsWith('.pack'))
          .length;
      return n < 1000
          ? null
          : '$n packs; when nothing else runs (takes gigabytes of memory): '
                'git -C ${Directory(path).parent.path} repack -a -d -k';
    }
    return null;
  }

  /// [r] in full.
  List<String> describe(DiskReport r) => <String>[
    r.summary,
    for (final DiskVolume v in r.before)
      if (v.free != null)
        '${v.at}: ${v.left} free; cleaned up below '
            '${sizeText(levels.on(v.total).low)} to '
            '${sizeText(levels.on(v.total).target)}; no new run below '
            '${sizeText(levels.on(v.total).floor)} (a build: '
            '${sizeText(levels.on(v.total).buildFloor)})',
    '${r.dryRun ? 'would delete' : 'deleted'}:',
    for (final DiskDeleted d in r.deleted)
      '  ${sizeText(d.bytes).padLeft(8)}  ${d.what}  ${d.path}  (${d.why})',
    'can be made again but stays:',
    for (final DiskFind f in <DiskFind>[
      ...r.kept,
    ]..sort((DiskFind a, DiskFind b) => b.bytes.compareTo(a.bytes)))
      if (f.bytes >= 10 << 20)
        '  ${sizeText(f.bytes).padLeft(8)}  ${f.product.id}  ${f.path}  '
            '(${f.keep ?? 'enough is free'})',
    if (r.notes.isNotEmpty) 'notes:',
    for (final String n in r.notes) '  $n',
    'takes the most room:',
    for (final ({String path, int bytes, String? hint}) t in takers())
      '  ${sizeText(t.bytes).padLeft(8)}  ${t.path}'
          '${t.hint == null ? '' : '  (${t.hint})'}',
  ];
}

/// Says what was deleted; [on]: a path on the disk it was on, where the one
/// said is none.
typedef _Took =
    void Function(
      String what,
      String path,
      int bytes,
      String why, {
      String? on,
    });

String _slashes(String p) => p.replaceAll(r'\', '/');
String _name(String p) => _slashes(p).split('/').last;

/// Whether [path] is [dir] or in it.
bool _within(String path, String dir) =>
    path == dir || path.startsWith('$dir/');

String _ago(Duration d) => d.inDays > 1
    ? '${d.inDays} days'
    : d.inHours > 0
    ? '${d.inHours} h'
    : '${d.inMinutes} min';
