// The compiler threads of this machine: one number for everything that
// compiles on it, whoever started it -- the libraries of several checkouts at
// once, a cargo typed by hand, what a `flutter build` compiles.
//
// Why (2026-12-31, 4 cores, 15 GB): native work started at once and was only
// booked. Two checkouts whose sources differed each built seven libraries at
// the same time, each cargo and ninja on every core: 52 compilers at work,
// no memory left, ten minutes and more for one library. Every one of them
// was within its own limit; there was none for all.
//
// How:
//  - A compile (HeavyCompile, heavy_budget.dart) takes one thread to start,
//    the one its cargo itself needs, and waits while there is none. What it
//    can use beyond that it asks for compiler by compiler, from a jobserver
//    of its own (sched_jobserver.dart) that [SchedCompilePool.tick] fills
//    from what the others leave. A build that is linking gives its threads to
//    one that is not, and one that is alone has them all.
//  - A tool that knows no jobserver (ninja before 1.13, make before 4.4) is
//    told a number when it starts and keeps it.
//  - The first compile starts whatever is taken. A compile waits for nothing
//    but its thread, so a machine with one running always comes to a free
//    thread, and one with none running starts the next: nobody waits forever,
//    whatever a waiting one holds (docs/agent/heavy-lease.md「编译线程」).
//  - Several schedulers of one machine (a branch's own, one that retires)
//    share the threads: each is a file, locked by whoever hands it out. The
//    system lets go of it with the process.
import 'dart:io';
import 'dart:math' as math;

import '../test_flow/heavy_budget.dart' show HeavyCompile;
import 'sched_jobserver.dart';
import 'sched_launch.dart' show schedLockKey, schedProcessLocks, schedTryLock;

/// Set for a compile that has its threads: how many it has for itself. One
/// started inside it takes none of its own, or it would wait for its parent.
const String kSchedCompileThreadsEnv = 'FUSHI_COMPILE_THREADS';

/// How often threads are moved from who does not use them to who does, and
/// while somebody waits for one.
const Duration kSchedCompileTick = Duration(milliseconds: 100);
const Duration kSchedCompileWaitTick = Duration(milliseconds: 25);

/// How long one that left what it was given unused is not asked again.
const Duration _kLongestPause = Duration(milliseconds: 1600);

/// How long another scheduler's word that it lacks threads holds.
const Duration _kWantedFor = Duration(seconds: 2);

/// How often that word is written again, and how often others look for it: not
/// at each tick, which would be the disk's work 40 times a second.
const Duration _kWantedAgain = Duration(milliseconds: 500);
const Duration _kWantedLook = Duration(milliseconds: 250);

class _Compile {
  _Compile(this.shape, this.own, this.server);
  final HeavyCompile shape;

  /// The threads it has as long as it runs.
  final int own;
  final SchedJobserver? server;

  /// Given through [server] and not taken back, used or not.
  int lent = 0;
  int left = 0;

  /// What [left] was after the last look: fewer now, it took some.
  int put = 0;

  /// How often in a row it left unused what it was offered.
  int misses = 0;
  bool wasLeft = false;
  DateTime? notBefore;

  int get all => own + lent;
}

class SchedCompilePool {
  SchedCompilePool({
    required this.threads,
    required Directory heavyDir,
    required Directory stateDir,
    required String tag,
    SchedJobserverFn? open,
    DateTime Function()? clock,
    this.log,
  }) : _dir = Directory('${heavyDir.path}/compile'),
       _tag = tag,
       _open =
           open ??
           ((String id) => schedOpenJobserver(
             Directory('${stateDir.path}/jobs'),
             '$tag-$id',
           )),
       _clock = clock ?? DateTime.now;

  /// All of this machine.
  final int threads;
  final Directory _dir;
  final String _tag;
  final SchedJobserverFn _open;
  final DateTime Function() _clock;
  final void Function(String line)? log;

  final Map<String, _Compile> _compiles = <String, _Compile>{};
  final Map<int, RandomAccessFile> _held = <int, RandomAccessFile>{};

  bool get active => _compiles.isNotEmpty;
  int get _given =>
      _compiles.values.fold<int>(0, (int n, _Compile c) => n + c.all);

  /// The threads that other work here has booked as cores (sched_cpu.dart): no
  /// compile is lent those. What a compile has for itself is another matter:
  /// it starts as it did, whatever else runs.
  int kept = 0;

  /// What of [spare] may be lent.
  int get _lendable => spare - math.min(kept, threads - 1);

  /// Free of this scheduler's; below 0: what runs has more than there is
  /// (the first compile, a build), and gives back what it can.
  int get spare => _held.length - _given;

  /// The threads taken by other than the [HeavyCompile.waits] ones' own.
  int get others =>
      threads -
      spare -
      _compiles.values
          .where((_Compile c) => c.shape.waits)
          .fold<int>(0, (int n, _Compile c) => n + c.own);

  /// All that [id] has now, lent ones included.
  int givenTo(String id) => _compiles[id]?.all ?? 0;

  /// The threads that are [id]'s as long as it runs, of a compile that waited
  /// for one; else 0 ([others] has it).
  int ownOf(String id) {
    final _Compile? c = _compiles[id];
    return c != null && c.shape.waits ? c.own : 0;
  }

  File _file(int i) => File('${_dir.path}/thread-$i.lock');

  /// Takes every thread no other scheduler has: [spare] is then what is free
  /// on the machine. What stays unused goes back at the next [tick].
  void look() {
    if (_held.length >= threads) return;
    _dir.createSync(recursive: true);
    for (int i = 0; i < threads; i++) {
      if (_held.containsKey(i)) continue;
      final File f = _file(i);
      final String key = schedLockKey(f);
      if (schedProcessLocks.containsKey(key)) continue;
      final RandomAccessFile? lock;
      try {
        lock = schedTryLock(f);
      } on FileSystemException {
        continue;
      }
      if (lock == null) continue;
      schedProcessLocks[key] = this;
      _held[i] = lock;
    }
  }

  void _letGo([int keep = 0]) {
    while (spare > keep && _held.isNotEmpty) {
      final int i = _held.keys.last;
      schedProcessLocks.remove(schedLockKey(_file(i)));
      try {
        _held.remove(i)!.closeSync();
      } on FileSystemException catch (e) {
        log?.call('thread-$i.lock: $e');
      }
    }
  }

  /// Compile [id] starts; what its processes are told. [amongOthers]: it is
  /// one of several that its caller builds at the same time, so one that
  /// keeps what it gets leaves half to them. [waiting]: others wait. [own]:
  /// how many a [HeavyCompile.jobserver] one keeps, one for each cargo it runs
  /// at the same time: every cargo has one compiler that no token says.
  Map<String, String> start(
    String id,
    HeavyCompile shape, {
    bool amongOthers = false,
    bool waiting = false,
    int own = 1,
  }) {
    if (shape == HeavyCompile.coordinator) return const <String, String>{};
    look();
    SchedJobserver? server;
    if (shape.usesJobserver) {
      try {
        server = _open(id);
      } on Object catch (e) {
        log?.call('no jobserver for $id, it gets a fixed number: $e');
      }
    }
    final int has = server != null
        ? own
        : math.max(
            1,
            math.min(_lendable, amongOthers ? (threads + 1) ~/ 2 : threads),
          );
    final _Compile c = _compiles[id] = _Compile(shape, has, server);
    if (server != null && !waiting && !_othersCompile(c)) _lend(c, _lendable);
    return <String, String>{
      ...?server?.environment,
      if (server == null) 'CARGO_BUILD_JOBS': '$has',
      // With a jobserver that is what one build script's cmake may do beside
      // the tokens it takes.
      if (server == null || shape.waits) ...<String, String>{
        'CMAKE_BUILD_PARALLEL_LEVEL': server == null ? '$has' : '1',
        'CTEST_PARALLEL_LEVEL': server == null ? '$has' : '1',
      },
      if (shape.waits) kSchedCompileThreadsEnv: '$has',
    };
  }

  /// [id] is over, however it ended: whatever it had is free.
  void end(String id) {
    final _Compile? c = _compiles.remove(id);
    c?.server?.close();
    if (!active) _letGo();
  }

  void close() {
    for (final String id in _compiles.keys.toList()) {
      end(id);
    }
    _letGo();
    _want(false);
  }

  bool _othersCompile(_Compile c) =>
      _compiles.values.any((_Compile o) => !identical(o, c)) ||
      _wantedElsewhere();

  void _lend(_Compile c, int n) {
    if (n <= 0) return;
    c.server!.give(n);
    c.lent += n;
    c.put += n;
  }

  /// Moves threads from who leaves them unused to who has none left.
  /// [need]: a compile waits for so many to start, and for nothing else; 0:
  /// none does. One that also waits for memory is not meant: nothing is taken
  /// from others for what could not start with it. True: there are so many.
  bool tick({int need = 0}) {
    final bool waiting = need > 0;
    final DateTime now = _clock();
    look();
    final List<_Compile> open = <_Compile>[
      for (final _Compile c in _compiles.values)
        if (c.server != null) c,
    ];
    for (final _Compile c in open) {
      c.left = c.server!.count();
      if (c.left < c.put) c.misses = 0;
      c.put = c.left;
    }
    List<_Compile> short() => <_Compile>[
      for (final _Compile c in open)
        if (c.left == 0 && !(c.notBefore?.isAfter(now) ?? false)) c,
    ]..sort((_Compile a, _Compile b) => a.all.compareTo(b.all));

    final List<_Compile> hungry = short();
    final int least = hungry.isEmpty ? threads : hungry.first.all;
    _want(waiting || hungry.isNotEmpty && spare <= 0);
    final bool elsewhere = _wantedElsewhere();
    for (final _Compile c in open) {
      final bool wanted =
          waiting ||
          elsewhere ||
          _lendable < 0 ||
          hungry.any((_Compile h) => !identical(h, c));
      if (c.left > 0 && wanted) {
        // One look can fall between two compilers of a build that needs it:
        // taken at once only for who has less.
        if (waiting || _lendable < 0 || c.wasLeft || c.all > least + 1) {
          final int got = c.server!.take(c.left);
          c.lent -= got;
          c.left -= got;
          c.put = c.left;
          if (c.wasLeft) c.misses++;
          c.notBefore = now.add(
            Duration(
              milliseconds: math.min(
                kSchedCompileTick.inMilliseconds << math.min(c.misses, 6),
                _kLongestPause.inMilliseconds,
              ),
            ),
          );
        }
      }
      c.wasLeft = c.left > 0;
    }
    int free = _lendable - need;
    final List<_Compile> takers = open.length == 1 && !waiting && !elsewhere
        ? (open.single.left == 0 || open.single.lent == 0
              ? open
              : const <_Compile>[])
        : short();
    // Alone: all there is, at once.
    if (takers.length == 1 && open.length == 1 && !waiting && !elsewhere) {
      _lend(takers.single, free);
      free = 0;
    }
    while (free > 0 && takers.isNotEmpty) {
      takers.sort((_Compile a, _Compile b) => a.all.compareTo(b.all));
      final _Compile c = takers.first;
      _lend(c, 1);
      free--;
      // Whether it wants any is not known: one shows.
      if (c.misses > 0 || elsewhere) takers.remove(c);
    }
    final bool enough = waiting && spare >= need;
    if (!waiting) _letGo();
    return enough;
  }

  // --------------------------------------------------- the other schedulers

  File get _wantedFile => File('${_dir.path}/wanted-$_tag');

  /// When [_wantedFile] was last written; null: it is not there.
  DateTime? _wantedAt;

  void _want(bool yes) {
    final DateTime now = _clock();
    final DateTime? at = _wantedAt;
    if (yes ? at != null && now.difference(at) < _kWantedAgain : at == null) {
      return;
    }
    try {
      if (yes) {
        _wantedFile.writeAsStringSync('');
      } else if (_wantedFile.existsSync()) {
        _wantedFile.deleteSync();
      }
      _wantedAt = yes ? now : null;
    } on FileSystemException catch (e) {
      log?.call('$e');
    }
  }

  bool _elsewhere = false;
  DateTime? _elsewhereAt;

  /// Whether another scheduler of this machine lacks threads, as of the last
  /// look, which is [_kWantedLook] old at most.
  bool _wantedElsewhere() {
    final DateTime now = _clock();
    final DateTime? at = _elsewhereAt;
    if (at == null || now.difference(at) >= _kWantedLook) {
      _elsewhereAt = now;
      _elsewhere = _readWantedElsewhere();
    }
    return _elsewhere;
  }

  bool _readWantedElsewhere() {
    try {
      if (!_dir.existsSync()) return false;
      for (final FileSystemEntity e in _dir.listSync(followLinks: false)) {
        final String name = e.path.replaceAll(r'\', '/').split('/').last;
        if (!name.startsWith('wanted-') || name == 'wanted-$_tag') continue;
        final Duration age = DateTime.now().difference(e.statSync().modified);
        if (age < _kWantedFor) return true;
        if (age > const Duration(minutes: 1)) e.deleteSync();
      }
    } on FileSystemException {
      // One just deleted its own.
    }
    return false;
  }

  /// For --status; null while nothing compiles.
  String? get line => !active
      ? null
      : 'compiling: ${_compiles.length}, '
            '$_given of $threads threads (${<String>[for (final MapEntry<String, _Compile> e in _compiles.entries) '${e.key} ${e.value.all}'].join(', ')})';
}
