// The cloud machine's end of the mailbox (tool/sched/sched_cloud_box.dart,
// docs/agent/cloud-units.md): takes a place among the machines the
// scheduler asked for, then runs what it is sent -- the same worker scripts
// an ssh worker runs -- one job after another, until nothing came for a
// while. Started by tool/cloud_worker/start.sh, inside a cloud
// session that only waits for it.
//
//   dart tool/cloud_worker.dart --box=<checkout of the mailbox>
//       [--idle-minutes=20]
//
// Prints what it does; ends 0 when it is done or nobody asked for it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sched/sched_cloud_box.dart';
import 'sched/sched_exes.dart' show schedExeProbeSpecs, schedExesOf;
import 'sched/sched_proc.dart' show collectDistProcess;
import 'sched/sched_remote_cloud.dart' show schedCloudId;
import 'sched/sched_worker_config.dart' show parseDistHello;
import 'test_flow/step_processes.dart';

Future<void> main(List<String> args) async {
  String? box;
  int idle = 20;
  for (final String a in args) {
    if (a.startsWith('--box=')) {
      box = Directory(a.substring(6)).absolute.path;
    } else if (a.startsWith('--idle-minutes=')) {
      idle = int.parse(a.substring(15));
    } else {
      stderr.writeln('unknown argument $a');
      exit(64);
    }
  }
  if (box == null) {
    stderr.writeln('--box=<checkout of the mailbox> is missing');
    exit(64);
  }
  final Directory scratch = Directory.systemTemp.createTempSync('fushi-cloud-');
  final CloudWorker w = CloudWorker(
    box: CloudBox(repo: box, remote: 'origin', scratch: scratch),
    home: Platform.environment['HOME']!,
    guestInstaller:
        Platform.isLinux &&
            Platform.environment['FUSHI_CLOUD_GUEST_AUTO'] == '1' &&
            Platform.environment['FUSHI_CLOUD_BASE']?.startsWith('/') == true
        ? File.fromUri(
            Platform.script.resolve('../../tool/cloud_units/guest_tools.sh'),
          ).path
        : null,
    scripts: '${File.fromUri(Platform.script).parent.path}/dist_test',
    idleFor: Duration(minutes: idle),
    log: (String l) => stdout.writeln('${DateTime.now().toUtc()} $l'),
  );
  final bool served = await w.serve();
  scratch.deleteSync(recursive: true);
  stdout.writeln(served ? 'done' : 'nobody asked for a cloud machine');
  await stdout.flush();
  exit(0);
}

class CloudWorker {
  CloudWorker({
    required this.box,
    required this.home,
    required this.scripts,
    required this.idleFor,
    this.guestInstaller,
    required this.log,
    this.tick = const Duration(seconds: 2),
    this.beat = kCloudBeat,
    this.idleTick = kCloudIdleTick,
    this.idleBeat = kCloudIdleBeat,
    this.retryAfter = const Duration(seconds: 5),
    this.environment = const <String, String>{},
    StepProcesses? steps,
  }) : _steps = steps ?? StepProcesses();

  final CloudBox box;
  final String home;

  /// develop's worker scripts (tool/dist_test).
  final String scripts;
  final String? guestInstaller;
  final String _guestSession = schedCloudId();
  final Duration idleFor;
  final Duration tick;
  final Duration beat;

  /// [tick] and [beat] while nothing runs here.
  final Duration idleTick;
  final Duration idleBeat;

  /// How long to wait after a round in which the mailbox failed.
  final Duration retryAfter;

  /// Added to the environment of every call.
  final Map<String, String> environment;
  final void Function(String line) log;

  final StepProcesses _steps;
  final Map<String, _Call> _calls = <String, _Call>{};
  late final int machine;

  /// The only scheduler it serves; null: every one ([CloudPlace]).
  late final String? desk;
  String get _outbox => cloudBranch(machine, CloudLeg.outbox, desk: desk);
  late final String boot;
  String? _wake;
  int _beats = 0;
  bool _dirty = false;
  final Stopwatch _sincePush = Stopwatch()..start();
  // Booting, discovering the toolchain and publishing readiness are not
  // idle time. Nobody can send work until the ready heartbeat is visible.
  final Stopwatch _idle = Stopwatch();

  /// What each scheduler last wrote, by its inbox.
  final Map<String, _Inbox> _inboxes = <String, _Inbox>{};

  /// Every wake read in them.
  final Set<String> _wakes = <String>{};

  /// Whose the tenures are that calls here named (dist_test/worker_slot.sh).
  final Map<String, ({String? desk})> _tenures = <String, ({String? desk})>{};
  static final RegExp _tenure = RegExp(r'\b\d{8}-\d{6}-[0-9a-f]{4}\b');

  /// Who has the checkout: by its lock, which decides who may work on it. Not
  /// by whose call ran last: a scheduler that is turned away busy, or lets go,
  /// has it not.
  CloudUse? get _used {
    final Directory lock = Directory('$_checkout/.git/fushi-dist/lock');
    final Duration idle;
    final ({String? desk})? user;
    try {
      user = _tenures[File('${lock.path}/owner').readAsStringSync().trim()];
      idle = DateTime.now().difference(lock.statSync().modified);
    } on FileSystemException {
      return null;
    }
    if (user == null) return null;
    final bool working = _calls.values.any(
      (_Call c) => !c.over && c.by == user!.desk,
    );
    return (
      desk: user.desk,
      ago: working || idle.isNegative ? Duration.zero : idle,
    );
  }

  /// The longest that any of them asks this machine to stay from now on.
  Duration get _stay =>
      _inboxes.values.fold(Duration.zero, (Duration most, _Inbox i) {
        final Duration left = i.want.stay - i.since.elapsed;
        return left > most ? left : most;
      });

  /// How long until this machine leaves with nothing new; null while it
  /// works.
  Duration? get _leavesIn {
    if (_busy) return null;
    final Duration idle = idleFor - _idle.elapsed;
    final Duration stay = _stay;
    final Duration left = idle > stay ? idle : stay;
    return left > Duration.zero ? left : Duration.zero;
  }

  Map<String, String> _fixed = const <String, String>{};

  bool get _busy =>
      _installing != null || _calls.values.any((_Call c) => !c.over);

  /// The libraries another machine compiled, as a checkout
  /// worker_cache.sh can take them from (DIST_NATIVE_PEER).
  String get _peer => '$home/fushi-native';
  Set<String> _nativeKept = <String>{};

  /// Where this machine's kind of libraries is ([cloudNativeBranch]).
  late final String nativeBranch;

  /// The tips of the native branches that [_peer] holds, this machine's own
  /// kind and the others'.
  Map<String, String> _nativeTips = const <String, String>{};

  /// [_shareNative] at work, and how long it rests after a failure.
  Future<void>? _sharing;
  Duration _shareWait = Duration.zero;
  final Stopwatch _shareRest = Stopwatch()..start();

  Future<bool>? _serving;
  bool _stopping = false;

  Future<bool> serve() => _serving ??= _serve().whenComplete(() async {
    _stopping = true;
    if (_installerProcess case final Process p) await _steps.end(p);
    await _installing;
    await _sharing;
    await _steps.close();
    await box.close();
  });

  /// Stop taking work and release the current calls before the caller
  /// removes this worker's checkout and mailbox.
  Future<void> stop() async {
    _stopping = true;
    await _serving;
  }

  Future<bool> _serve() async {
    boot = _bootId();
    if (!await _claim()) return false;
    log('cloud machine $machine${desk == null ? '' : ' of $desk'}, disk $boot');
    nativeBranch = cloudNativeBranch(await _toolchain());
    try {
      await _fetchNative(_nativeOf(await box.tips()));
    } on Object catch (e) {
      log('native libraries from the mailbox: $e');
    }
    _fixed = await _hello();
    log('ready: ${_fixed.entries.map((e) => '${e.key}=${e.value}').join(' ')}');
    _dirty = true;
    Map<String, String> nativeTips = _nativeTips;
    int failures = 0;
    bool left = false;
    while (!_stopping) {
      bool failed = false;
      try {
        final Map<String, String> tips = await box.tips();
        nativeTips = _nativeOf(tips);
        await _readInboxes(tips);
      } on Object catch (e) {
        failed = true;
        log('mailbox read: $e');
      }
      _prepareWhenIdle();
      // A slow ls-remote can consume the whole heartbeat interval. Even
      // when it failed, send buffered output and exits before the next read.
      try {
        final bool ended = _calls.values.any((_Call c) => c.over && !c.told);
        if (_dirty ||
            ended ||
            _sincePush.elapsed >= (_busy ? beat : idleBeat)) {
          await _push();
        }
      } on Object catch (e) {
        failed = true;
        log('mailbox write: $e');
      }
      if (failed) {
        failures++;
        // The scheduler took this machine for gone long ago.
        if (failures > 60) break;
        await Future<void>.delayed(retryAfter);
      } else {
        failures = 0;
      }
      if (_busy) {
        _idle.reset();
      } else if (_idle.isRunning && _leavesIn == Duration.zero) {
        // Not until the mailbox has agreed that nothing came meanwhile.
        try {
          if (await _leave()) {
            log('nothing for ${idleFor.inMinutes} min');
            left = true;
            break;
          }
          log('work came while leaving: staying');
          continue;
        } on Object catch (e) {
          failures++;
          log('leaving: $e');
          if (failures > 60) break;
        }
      }
      _shareNative(nativeTips);
      await Future<void>.delayed(_busy ? tick : idleTick);
    }
    for (final _Call c in _calls.values) {
      if (c.running case final Process p) await _steps.end(p);
    }
    if (!left) {
      try {
        await _push(closed: true);
      } on Object catch (e) {
        log('mailbox: $e');
      }
    }
    return true;
  }

  /// Kept on the disk, so a second run on it finds its checkouts again.
  String _bootId() {
    final File f = File('$home/.fushi-cloud-boot');
    if (f.existsSync()) {
      final String id = f.readAsStringSync().trim();
      if (kCloudId.hasMatch(id)) return id;
    }
    final String id = schedCloudId();
    f.writeAsStringSync(id);
    return id;
  }

  /// Takes the place that has waited longest for a machine. Two machines
  /// starting together cannot both have it: the push goes through only on
  /// the tip it was judged by.
  Future<bool> _claim() async {
    // Lost to another machine, a place is looked for anew: each loss is a
    // place taken, so there are no more tries than machines could be coming.
    for (int i = 0; i < 2 * kCloudMachinesMost; i++) {
      final open = await box.open(nowMs: DateTime.now().millisecondsSinceEpoch);
      if (open.isEmpty) return false;
      final (
        :CloudPlace place,
        :String wake,
        :String? outTip,
        :CloudOut? last,
        at: _,
      ) = open.first;
      _wake = wake;
      _wakes.add(wake);
      _pooled = place.desk == null;
      _beats = (last?.beat ?? 0) + 1;
      try {
        await box.publish(
          cloudBranch(place.machine, CloudLeg.outbox, desk: place.desk),
          <String, String>{
            kCloudStateFile: await box.store(_say(closed: false).encode()),
          },
          expect: outTip ?? '',
        );
        machine = place.machine;
        desk = place.desk;
        return true;
      } on CloudBoxError catch (e) {
        log('place ${place.machine} went to another machine ($e)');
      }
    }
    return false;
  }

  /// Before [_hello] has run it says no Flutter version, and the scheduler
  /// sends nothing yet.
  ///
  /// [ended]: the calls whose end is told, all that are over unless said.
  CloudOut _say({required bool closed, List<_Call>? ended}) => CloudOut(
    boot: boot,
    beat: _beats,
    atMs: DateTime.now().millisecondsSinceEpoch,
    wake: _wake,
    closed: closed,
    leavesIn: closed ? null : _leavesIn,
    hello: _fixed,
    exits: <String, int?>{
      for (final _Call c in _calls.values)
        c.id: (ended?.contains(c) ?? c.over) ? c.exit : null,
    },
    pooled: _pooled,
    wakes: _wakes,
    used: _used,
  );
  bool _pooled = true;

  // ---------------------------------------------------------------- calls

  static final RegExp _inbox = RegExp(
    r'^claude/cloud-(?:(d\d{8}x[0-9a-f]{8})-)?(\d+)-in$',
  );

  /// Reads each inbox of this machine that changed. One that cannot be read
  /// does not keep the others' work from starting; it is read the next time.
  Future<void> _readInboxes(Map<String, String> tips) async {
    (Object, StackTrace)? failed;
    // A desk that was swept is nobody's any more, nor is what it asked for.
    for (final String gone in _inboxes.keys.toList()) {
      if (tips.containsKey(gone)) continue;
      final _Inbox was = _inboxes.remove(gone)!;
      await _take(was.desk, const CloudIn(), const <String, String>{});
    }
    for (final MapEntry<String, String> e in tips.entries) {
      final RegExpMatch? m = _inbox.firstMatch(e.key);
      if (m == null || int.parse(m[2]!) != machine) continue;
      if (_inboxes[e.key]?.tip == e.value) continue;
      final String? by = m[1];
      if (!_pooled && by != desk) continue;
      try {
        final Map<String, String> files = await box.fetch(e.key);
        final String? state = files[kCloudStateFile];
        final CloudIn? want = state == null
            ? null
            : CloudIn.decode(await box.read(state));
        // A desk from before the pool was shared does not look here.
        final bool here =
            want != null && (want.pooled || by == null || !_pooled);
        if (here) await _take(by, want, files);
        _inboxes[e.key] = _Inbox(
          by,
          e.value,
          here ? want : const CloudIn(pooled: false),
        );
      } on Object catch (err, stack) {
        failed = (err, stack);
      }
    }
    if (failed case (final Object err, final StackTrace stack)) {
      Error.throwWithStackTrace(err, stack);
    }
  }

  /// [want] is what the scheduler [by] wants now.
  Future<void> _take(
    String? by,
    CloudIn want,
    Map<String, String> files,
  ) async {
    // Whichever scheduler asked, and also when it was thought gone: this is it.
    if (want.wake case final String wake when !want.left) {
      if (_wakes.add(wake)) _dirty = true;
    }
    // For the machine that was here before this one.
    final List<String> wanted = want.boot == null || want.boot == boot
        ? want.calls
        : const <String>[];
    for (final _Call c in _calls.values.toList()) {
      if (c.by != by || wanted.contains(c.id)) continue;
      _calls.remove(c.id);
      if (c.running case final Process p) {
        log('call ${c.id} given up');
        await _steps.end(p);
      }
    }
    for (final String id in wanted) {
      if (_calls.containsKey(id)) continue;
      _idle.reset();
      _calls[id] = await _start(id, by, files['$id/cmd'], files['$id/stdin']);
      // Others go by it before they send anything here.
      _dirty = true;
    }
  }

  /// A call is either running or has an exit to send. Do not let a failed
  /// read or spawn leave a call that can neither finish nor be cancelled
  /// (BUG-6879). An unmarked 255 lets the scheduler reassign its work.
  Future<_Call> _start(
    String id,
    String? by,
    String? cmd,
    String? stdinBlob,
  ) async {
    final Process p;
    final String input;
    try {
      if (cmd == null || stdinBlob == null) {
        throw CloudBoxError('missing command or stdin');
      }
      final String command = await box.read(cmd);
      // On Linux the process launcher can truncate an argv word at NUL
      // rather than rejecting it. Never run a prefix of a mailbox command.
      if (command.contains('\x00')) throw CloudBoxError('invalid command');
      input = await box.read(stdinBlob);
      for (final RegExpMatch m in _tenure.allMatches(command)) {
        _tenures[m[0]!] = (desk: by);
      }
      p = await _steps.start(
        'bash',
        <String>['-c', command],
        workingDirectory: home,
        environment: <String, String>{
          ...environment,
          if (_guestPath != null) 'PATH': _guestPath!,
          'HOME': home,
          'FUSHI_CLOUD_BOX': box.repo,
          'DIST_NATIVE_PEER': _peer,
        },
      );
    } on Object catch (e) {
      // A ProcessException's full text includes the command and arguments.
      final String why = switch (e) {
        ProcessException() => e.message,
        CloudBoxError() => e.message,
        _ => e.runtimeType.toString(),
      };
      log('call $id could not start: $why');
      return _Call.failed(id, by, why);
    }
    final _Call c = _Call(id, by, p);
    Future<void> gather(Stream<List<int>> s, StringBuffer into) => s
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach(into.write);
    final Future<void> out = gather(p.stdout, c.out);
    final Future<void> err = gather(p.stderr, c.err);
    unawaited(() async {
      try {
        p.stdin.add(utf8.encode(input));
        await p.stdin.close();
      } on Object {
        // Broken pipe: it did not read it.
      }
    }());
    unawaited(() async {
      final int code = await p.exitCode;
      await _steps.end(p);
      await Future.wait(<Future<void>>[
        out,
        err,
      ]).timeout(const Duration(seconds: 10), onTimeout: () => <void>[]);
      c.exit = code;
    }());
    return c;
  }

  /// The last push ([CloudBox.leave]); false: there is work after all.
  Future<bool> _leave() async {
    _beats++;
    return box.leave(
      outbox: _outbox,
      inboxes: <String, ({String? tip, CloudIn read})>{
        for (final MapEntry<String, _Inbox> e in _inboxes.entries)
          if (e.value.want.pooled || e.value.desk == desk)
            e.key: (tip: e.value.tip, read: e.value.want),
      },
      said: <String, String>{
        kCloudStateFile: await box.store(_say(closed: true).encode()),
      },
    );
  }

  Future<void> _push({bool closed = false}) async {
    final Map<String, String> files = <String, String>{};
    final List<_Call> ended = <_Call>[
      for (final _Call c in _calls.values)
        if (c.over) c,
    ];
    for (final _Call c in _calls.values) {
      for (final (StringBuffer b, String kind) in <(StringBuffer, String)>[
        (c.out, 'o'),
        (c.err, 'e'),
      ]) {
        final String text = b.toString();
        // Whole lines, so no reader sees half an event.
        final int end = ended.contains(c)
            ? text.length
            : text.lastIndexOf('\n') + 1;
        if (end == 0) continue;
        final String blob = await box.store(text.substring(0, end));
        // More may have come while that was stored.
        final String now = b.toString();
        b
          ..clear()
          ..write(now.substring(end));
        c.parts['${c.id}/${'${c.parts.length + 1}'.padLeft(6, '0')}.$kind'] =
            blob;
      }
      files.addAll(c.parts);
    }
    if (_fixed.isNotEmpty) {
      _fixed = <String, String>{..._fixed, ...await _now()};
    }
    _beats++;
    files[kCloudStateFile] = await box.store(
      _say(closed: closed, ended: ended).encode(),
    );
    await box.publish(_outbox, files);
    if (!closed && !_idle.isRunning) _idle.start();
    for (final _Call c in ended) {
      c.told = true;
    }
    _dirty = false;
    _sincePush.reset();
  }

  // ---------------------------------------------------------------- hello

  Future<String> _bash(String script, [List<String> args = const <String>[]]) =>
      inStepProcesses((StepProcesses steps) async {
        final Process p = await steps.start(
          'bash',
          <String>['-c', script, 'bash', ...args],
          workingDirectory: home,
          environment: <String, String>{
            ...environment,
            if (_guestPath != null) 'PATH': _guestPath!,
            'HOME': home,
          },
        );
        await p.stdin.close();
        final ({ProcessResult result, bool stalled, bool overran}) done =
            await collectDistProcess(
              p,
              ceiling: const Duration(minutes: 10),
              kill: () => steps.end(p),
              afterExit: () => steps.end(p),
            );
        return '${done.result.stdout}';
      });

  // Preparing an SDK is never a prerequisite for the heartbeat or for
  // running an unrelated job. No caller can name a script, URL or version.
  final Set<String> _attempted = <String>{};
  Future<void>? _installing;
  Process? _installerProcess;
  String? _guestPath;
  bool _newProbe = false;

  void _prepareWhenIdle() {
    if (_newProbe) {
      _dirty = true;
      _newProbe = false;
    }
    final String? installer = guestInstaller;
    if (installer == null || _stopping || _busy) return;
    final Set<String> have = schedExesOf(_fixed['exes']) ?? const <String>{};
    final Set<String> needed = <String>{
      for (final _Inbox i in _inboxes.values)
        ...i.want.guestPackages(_guestSession, have),
    }.difference(_attempted);
    if (needed.isEmpty) return;
    // Once per worker, including failed downloads. A later job can
    // still run locally or elsewhere and the node keeps all other tools.
    _attempted.addAll(needed);
    _installing = _prepare(installer, needed)
        .catchError((Object error) {
          log('guest preparation unavailable (${error.runtimeType})');
        })
        .whenComplete(() {
          _installing = null;
          _newProbe = true;
        });
  }

  Future<void> _prepare(String installer, Set<String> needed) async {
    final Map<String, String> env = <String, String>{
      ...Platform.environment,
      ...environment,
    };
    log('preparing optional guest tools: ${needed.join(', ')}');
    final Process child = await _steps.start(
      'bash',
      <String>[
        '-c',
        r'''
bash "$1" install "${@:2}" >&2
result=$?
. "${1%/*}/env.sh" || exit 1
printf %s "$PATH"
exit "$result"
''',
        'bash',
        installer,
        ...needed,
      ],
      workingDirectory: home,
      includeParentEnvironment: false,
      environment: <String, String>{
        'HOME': home,
        'PATH': _guestPath ?? env['PATH']!,
        'LANG': 'C.UTF-8',
        'FUSHI_CLOUD_BASE': env['FUSHI_CLOUD_BASE']!,
      },
    );
    _installerProcess = child;
    try {
      await child.stdin.close();
      if (_stopping) await _steps.end(child);
      final ({ProcessResult result, bool stalled, bool overran}) done =
          await collectDistProcess(
            child,
            ceiling: const Duration(minutes: 10),
            kill: () => _steps.end(child),
            afterExit: () => _steps.end(child),
          );
      if (_stopping) return;
      final String path = '${done.result.stdout}'.trim();
      if (path.startsWith('/') && !path.contains(RegExp(r'[\r\n\x00]'))) {
        _guestPath = path;
      }
      if (done.result.exitCode != 0) {
        log('some optional guest tools unavailable');
      }
    } finally {
      _installerProcess = null;
    }
    // A successful download alone does not grant any new capability.
    final String probed = await _probeExes();
    _fixed = <String, String>{..._fixed, 'exes': probed};
    log('guest tools probed again');
  }

  Future<String> _probeExes() async {
    final String exes = await _bash(
      'bash "\$1/worker_slot.sh" exes "\${@:2}"',
      <String>[scripts, ...schedExeProbeSpecs(cloud: true)],
    );
    return (schedExesOf(parseDistHello(exes)['exes']) ?? <String>{}).join(',');
  }

  /// What an ssh worker's probe asks (sched_remote_ssh.dart probe).
  Future<Map<String, String>> _hello() async {
    final String exes = await _probeExes();
    return <String, String>{
      if (guestInstaller != null) 'guestSession': _guestSession,
      ...parseDistHello(
        await _bash(
          r'''
printf 'flutter=%s\n' "$(flutter --version 2> /dev/null | sed -n 's/^Flutter \([^ ]*\).*/\1/p' | sed -n 1p)"
# /proc/meminfo can report the host's total instead of the container's
# allowance. The scheduler applies its memory budget share to this number.
limit=max
if [ -r /sys/fs/cgroup/memory.max ]; then read -r limit < /sys/fs/cgroup/memory.max; fi
awk -v limit="$limit" '/^MemTotal:/ {
  total = $2 / 1024
  if (limit ~ /^[0-9]+$/ && limit / 1048576 < total) total = limit / 1048576
  printf "mem_total_mb=%d\n", total
}' /proc/meminfo
printf 'prepare_missing=%s\n' "$(bash "$1/worker_prepare.sh" --missing 2> /dev/null < /dev/null)"
''',
          <String>[scripts],
        ),
      ),
      'exes': exes,
      // The allowance of a cloud disk is about 30 GB; a checkout with its
      // builds takes under 10.
      'min_free_disk_gb': '3',
      ...await _now(),
    };
  }

  Future<Map<String, String>> _now() async => parseDistHello(
    await _bash(
      r'''
df -Pk "$HOME" | awk 'NR == 2 { printf "free_disk_gb=%d\n", $4 / 1048576 }'
printf 'mem_idle_mb=%s\n' "$(. "$1/worker_proc.sh"; wp_mem_idle_mb)"
''',
      <String>[scripts],
    ),
  );

  // --------------------------------------------------------------- native

  /// The whole sets of [checkout] (`crate/key`); one still being copied has a
  /// name that starts with a dot (worker_cache.sh copy_into).
  Set<String> _nativeSets(String checkout) {
    final Directory d = Directory('$checkout/.git/fushi-dist/native');
    if (!d.existsSync()) return <String>{};
    return <String>{
      for (final Directory crate in d.listSync().whereType<Directory>())
        for (final Directory key in crate.listSync().whereType<Directory>())
          if ('${_nameOf(crate)}/${_nameOf(key)}' case final String set
              when kCloudNativeSet.hasMatch(set))
            set,
    };
  }

  /// Of the sets of the checkout, the ones compiled there: worker_cache.sh
  /// writes that down as it happens, on the disk beside them. Only these are
  /// left for the others: whose a set is cannot be told later from which
  /// branches there are -- the one it came from may be gone, and this may be
  /// another process on the same disk.
  Set<String> _nativeBuilt() => <String>{
    for (final String set in _nativeSets(_checkout))
      if (File('$_checkout/.git/fushi-dist/native-built/$set').existsSync())
        set,
  };

  static String _nameOf(Directory d) => d.path.split('/').last;

  /// What this machine's compiled libraries depend on besides what their key
  /// says: the system and the C and C++ tools.
  Future<String> _toolchain() async {
    final String id = (await _bash(r'''
{
  uname -sm
  grep -E '^(ID|VERSION_ID)=' /etc/os-release
  ldd --version | sed -n 1p
  for t in gcc-14 g++-14 gcc g++ clang ld cmake ninja; do
    if command -v "$t" > /dev/null; then "$t" --version | sed -n 1p; fi
  done
} 2> /dev/null | sha256sum | cut -c1-16
''')).trim();
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) {
      throw StateError('no toolchain id: "$id"');
    }
    return id;
  }

  /// Brings what the others compiled and leaves what this machine did, beside
  /// whatever runs here: a crate just built is there for every machine while
  /// this one is still at the next crate, or at its tests (BUG-6448). One at a
  /// time; [tips]: the native branches as they are now ([_nativeOf]).
  void _shareNative(Map<String, String> tips) {
    if (_sharing != null || _shareRest.elapsed < _shareWait) return;
    _sharing = _share(tips).whenComplete(() => _sharing = null);
  }

  static Map<String, String> _nativeOf(Map<String, String> tips) =>
      <String, String>{
        for (final MapEntry<String, String> e in tips.entries)
          if (cloudIsNative(e.key, mirrored: true)) e.key: e.value,
      };

  Future<void> _share(Map<String, String> tips) async {
    try {
      if (tips.length != _nativeTips.length ||
          tips.entries.any(
            (MapEntry<String, String> e) => _nativeTips[e.key] != e.value,
          )) {
        await _fetchNative(tips);
      }
      if (_haveNew()) await _keepNative();
      _shareWait = Duration.zero;
    } on Object catch (e) {
      log('sharing the native libraries: $e');
      _shareWait = const Duration(seconds: 20);
      _shareRest.reset();
    }
  }

  String get _checkout => '$home/fushi-dist/$boot';
  bool _haveNew() => !_nativeKept.containsAll(_nativeBuilt());

  /// Brings what the other machines compiled ([tips]: the native branches as
  /// they are now): ten minutes of a cold start, and of every changed crate
  /// after it. Each set appears whole, and none goes while a call may be
  /// reading it.
  ///
  /// A set's key says what it was compiled from, not on what: one of another
  /// kind of machine is as good if it loads here (BUG-6902: Codex's machines,
  /// Debian 13, compiled for 9 to 15 minutes what Claude's, Ubuntu 24.04, had
  /// ready, all eight of them at once).
  Future<void> _fetchNative(Map<String, String> tips) async {
    final Set<String> mine = tips.containsKey(nativeBranch)
        ? await _setsOf(nativeBranch)
        : <String>{};
    await _unpack(nativeBranch, mine.difference(_nativeSets(_peer)));
    final Set<String> foreign = <String>{};
    for (final String branch in tips.keys) {
      if (branch == nativeBranch) continue;
      final Set<String> theirs = (await _setsOf(branch)).difference(mine);
      await _unpack(
        branch,
        theirs.difference(_nativeSets(_peer)),
        proven: false,
      );
      foreign.addAll(theirs.intersection(_nativeSets(_peer)));
    }
    // Without a pause: no call starts in between.
    if (!_busy) {
      for (final String set in _nativeSets(
        _peer,
      ).difference(mine).difference(foreign)) {
        Directory(
          '$_peer/.git/fushi-dist/native/$set',
        ).deleteSync(recursive: true);
      }
    }
    _nativeTips = tips;
    _nativeKept = mine;
    log(
      'native libraries from the mailbox: ${mine.length} set(s)'
      '${foreign.isEmpty ? '' : ', ${foreign.length} of other machines'}',
    );
  }

  /// Puts [sets] of [branch] into [_peer]; of those not [proven] to be of
  /// this kind of machine only the ones whose every library loads here now,
  /// all its symbols bound: that, and not a version, is what is asked of them.
  /// (Loading runs a library's code, but no code that would not run here
  /// anyway: the tests load the same files next.) What is unpacked is only
  /// data to every program here: none runs in that directory, Python takes no
  /// module from around it (-I), and only [sets] leave it, without links.
  Future<void> _unpack(
    String branch,
    Set<String> sets, {
    bool proven = true,
  }) async {
    if (sets.isEmpty) return;
    final String said = await _bash(
      r'''
set -euo pipefail
repo=$1 to=$2 ref=refs/cloud/$3 proven=$4
shift 4
rm -rf "$to.in" && mkdir -p "$to.in" "$to"
git -C "$repo" archive "$ref" -- "$@" | tar -x -C "$to.in"
cd /
for set in "$@"; do
  from="$to.in/$set"
  [ ! -e "$to/$set" ] || continue
  if [ -L "${from%/*}" ] || [ -n "$(find "$from" -type l)" ]; then
    echo "$set has links"
    continue
  fi
  if [ "$proven" != true ] && ! find "$from" -type f -name '*.so' -print0 |
      xargs -0 python3 -I -c '
import ctypes, os, sys
sys.exit(not sys.argv[1:] or not all(ctypes.CDLL(f, os.RTLD_NOW) for f in sys.argv[1:]))
' 2> /dev/null; then
    echo "$set does not load here"
    continue
  fi
  mkdir -p "$to/${set%/*}"
  mv "$from" "$to/$set"
done
rm -rf "$to.in"
echo whole
''',
      <String>[
        box.repo,
        '$_peer/.git/fushi-dist/native',
        branch,
        '$proven',
        ...sets,
      ],
    );
    final List<String> lines = said.trim().split('\n');
    if (lines.removeLast() != 'whole') {
      throw StateError('the sets from the mailbox did not unpack');
    }
    lines.forEach(log);
  }

  Future<Set<String>> _setsOf(String branch) async {
    final Set<String> all = <String>{
      for (final String path in (await box.fetch(branch)).keys)
        path.split('/').take(2).join('/'),
    };
    final Set<String> sets = all.where(kCloudNativeSet.hasMatch).toSet();
    if (sets.length < all.length) {
      log(
        '$branch: ${all.length - sets.length} name(s) that are no library '
        'set, left alone',
      );
    }
    return sets;
  }

  /// The files of [sets] under [from], with their sizes.
  Set<String> _filesOf(String from, Iterable<String> sets) => <String>{
    for (final String set in sets)
      for (final FileSystemEntity e
          in Directory('$from/$set').existsSync()
              ? Directory('$from/$set').listSync(recursive: true)
              : const <FileSystemEntity>[])
        if (e is File)
          '${e.path.substring(from.length + 1)} ${e.statSync().size}',
  };

  /// Leaves this machine's compiled libraries for the others, beside theirs:
  /// machines work on different branches, so none has every set in use.
  Future<void> _keepNative() async {
    final Set<String> have = _nativeBuilt();
    final String index = '${box.scratch.path}/native-$boot.index';
    try {
      final String from = '$_checkout/.git/fushi-dist/native';
      final String gitDir = (await box.git(<String>[
        'rev-parse',
        '--absolute-git-dir',
      ])).trim();
      final String? tip = (await box.tips())[nativeBranch];
      Set<String> theirs = <String>{};
      if (tip != null) {
        theirs = await _setsOf(nativeBranch);
        await box.git(<String>[
          'read-tree',
          'refs/cloud/$nativeBranch',
        ], index: index);
        // In use here, whoever compiled them.
        final Set<String> drop = cloudNativeDrop(theirs, <String>{
          ...have,
          ...theirs.intersection(_nativeSets(_checkout)),
        });
        if (drop.isNotEmpty) {
          await box.git(<String>[
            'rm',
            '-r',
            '--force',
            '--cached',
            '--quiet',
            '--',
            ...drop,
          ], index: index);
          theirs = theirs.difference(drop);
        }
      }
      final Set<String> mine = have.difference(theirs);
      if (mine.isEmpty) {
        // Another machine left the same ones first.
        _nativeKept = <String>{...theirs, ...have};
        return;
      }
      final Set<String> before = _filesOf(from, mine);
      await box.git(
        <String>[
          '--git-dir=$gitDir',
          '--work-tree=.',
          'add',
          '--force',
          '--',
          ...mine,
        ],
        at: from,
        index: index,
        within: const Duration(minutes: 5),
      );
      // The checkout keeps a few sets only and may just have dropped one
      // (worker_cache.sh prune): half a set goes nowhere.
      if (before.isEmpty ||
          !_filesOf(from, mine).containsAll(before) ||
          mine.any(
            (String s) => !before.any((String f) => f.startsWith('$s/')),
          )) {
        throw StateError('a set changed while it was read');
      }
      // Another machine's push in between: this one is refused, and the next
      // round starts from what is there then.
      await box.publishTree(
        nativeBranch,
        (await box.git(<String>['write-tree'], index: index)).trim(),
        expect: tip ?? '',
        within: const Duration(minutes: 10),
      );
      _nativeKept = <String>{...theirs, ...have};
      log(
        'left ${mine.length} native library set(s) in the '
        'mailbox, ${_nativeKept.length} there now',
      );
    } finally {
      if (File(index).existsSync()) File(index).deleteSync();
    }
  }
}

/// How many library sets of one crate the mailbox keeps: the branches in
/// work at one time, about 10 MB each.
const int kCloudNativePerCrate = 8;

/// Which of [theirs] (`crate/key`, what the mailbox has) make room for
/// [mine]. Which are in use is not known here: a set dropped too early is
/// compiled once more.
Set<String> cloudNativeDrop(Set<String> theirs, Set<String> mine) {
  final Map<String, int> room = <String, int>{};
  int left(String set) => room.putIfAbsent(
    set.split('/').first,
    () =>
        kCloudNativePerCrate -
        mine
            .where((String m) => m.split('/').first == set.split('/').first)
            .length,
  );
  final Set<String> drop = <String>{};
  for (final String set in theirs.difference(mine)) {
    final int n = left(set);
    if (n > 0) {
      room[set.split('/').first] = n - 1;
    } else {
      drop.add(set);
    }
  }
  return drop;
}

/// One scheduler's inbox ([desk]; null: the owner's) as last read.
class _Inbox {
  _Inbox(this.desk, this.tip, this.want);
  final String? desk;
  final String tip;
  final CloudIn want;

  /// Since it was read: [CloudIn.stay] is a length.
  final Stopwatch since = Stopwatch()..start();
}

class _Call {
  _Call(this.id, this.by, Process process) : _process = process;

  _Call.failed(this.id, this.by, String why) : _process = null, exit = 255 {
    err.writeln('fushi-cloud: call $id could not start: $why');
  }

  final String id;

  /// The scheduler it is of ([_Inbox.desk]).
  final String? by;
  final Process? _process;
  Process? get running => over ? null : _process;
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  final Map<String, String> parts = <String, String>{};
  int? exit;
  bool get over => exit != null;

  /// Its end was pushed.
  bool told = false;
}
