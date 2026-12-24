// The cloud machine's end of the mailbox (tool/sched/sched_cloud_box.dart,
// docs/agent/cloud-units.md): takes a place among the machines the
// scheduler asked for, then runs what it is sent -- the same worker scripts
// an ssh worker runs -- one job after another, until nothing came for a
// while. Started by tool/cloud_worker/start.sh, inside a Claude cloud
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
    required this.log,
    this.tick = const Duration(seconds: 2),
    this.beat = kCloudBeat,
    this.idleTick = kCloudIdleTick,
    this.idleBeat = kCloudIdleBeat,
    this.environment = const <String, String>{},
  });

  final CloudBox box;
  final String home;

  /// develop's worker scripts (tool/dist_test).
  final String scripts;
  final Duration idleFor;
  final Duration tick;
  final Duration beat;

  /// [tick] and [beat] while nothing runs here.
  final Duration idleTick;
  final Duration idleBeat;

  /// Added to the environment of every call.
  final Map<String, String> environment;
  final void Function(String line) log;

  final StepProcesses _steps = StepProcesses();
  final Map<String, _Call> _calls = <String, _Call>{};
  late final int machine;
  late final String boot;
  String? _wake;
  int _beats = 0;
  bool _dirty = false;
  final Stopwatch _sincePush = Stopwatch()..start();
  final Stopwatch _idle = Stopwatch()..start();
  Map<String, String> _fixed = const <String, String>{};

  bool get _busy => _calls.values.any((_Call c) => !c.over);

  /// The libraries another machine compiled, as a checkout
  /// worker_cache.sh can take them from (DIST_NATIVE_PEER).
  String get _peer => '$home/fushi-native';
  Set<String> _nativeKept = <String>{};

  /// The tip of [kCloudNativeBranch] that [_peer] holds.
  String? _nativeTip;

  Future<bool> serve() async {
    boot = _bootId();
    if (!await _claim()) return false;
    log('cloud machine $machine, disk $boot');
    await _fetchNative((await box.tips())[kCloudNativeBranch]);
    _fixed = await _hello();
    log('ready: ${_fixed.entries.map((e) => '${e.key}=${e.value}').join(' ')}');
    _dirty = true;
    String? inTip;
    String? nativeTip = _nativeTip;
    int failures = 0;
    while (true) {
      try {
        final Map<String, String> tips = await box.tips();
        nativeTip = tips[kCloudNativeBranch];
        final String? tip = tips[cloudBranch(machine, CloudLeg.inbox)];
        if (tip != null && tip != inTip) {
          await _take(await box.fetch(cloudBranch(machine, CloudLeg.inbox)));
          inTip = tip;
        }
        final bool ended = _calls.values.any((_Call c) => c.over && !c.told);
        if (_dirty ||
            ended ||
            _sincePush.elapsed >= (_busy ? beat : idleBeat)) {
          await _push();
        }
        failures = 0;
      } on Object catch (e) {
        failures++;
        log('mailbox: $e');
        // The scheduler took this machine for gone long ago.
        if (failures > 60) break;
        await Future<void>.delayed(const Duration(seconds: 5));
      }
      if (_busy) {
        _idle.reset();
      } else if (_idle.elapsed >= idleFor) {
        log('nothing for ${idleFor.inMinutes} min');
        break;
      } else {
        // Between two calls: nothing reads the libraries now.
        if (nativeTip != _nativeTip) await _fetchNative(nativeTip);
        await _keepNative();
      }
      await Future<void>.delayed(_busy ? tick : idleTick);
    }
    for (final _Call c in _calls.values) {
      if (!c.over) await _steps.end(c.process!);
    }
    try {
      await _push(closed: true);
    } on Object catch (e) {
      log('mailbox: $e');
    }
    await _steps.close();
    await box.close();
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

  /// Takes the first place that was asked for and not answered. Two machines
  /// starting together cannot both have it: the push goes through only on
  /// the tip it was judged by.
  Future<bool> _claim() async {
    for (int k = 1; k <= kCloudMachinesMost; k++) {
      final Map<String, String> tips = await box.tips();
      final String inbox = cloudBranch(k, CloudLeg.inbox);
      final String outbox = cloudBranch(k, CloudLeg.outbox);
      if (tips[inbox] == null) continue;
      final CloudIn? want = CloudIn.decode(await _stateOf(inbox));
      final CloudOut? last = tips[outbox] == null
          ? null
          : CloudOut.decode(await _stateOf(outbox));
      if (want?.wake == null || want!.wake == last?.wake) continue;
      _wake = want.wake;
      _beats = (last?.beat ?? 0) + 1;
      try {
        await box.publish(outbox, <String, String>{
          kCloudStateFile: await box.store(_say(closed: false).encode()),
        }, expect: tips[outbox] ?? '');
        machine = k;
        return true;
      } on CloudBoxError catch (e) {
        log('place $k went to another machine ($e)');
      }
    }
    return false;
  }

  Future<String?> _stateOf(String branch) async {
    final String? blob = (await box.fetch(branch))[kCloudStateFile];
    return blob == null ? null : box.read(blob);
  }

  /// Before [_hello] has run it says no Flutter version, and the scheduler
  /// sends nothing yet.
  CloudOut _say({required bool closed}) => CloudOut(
    boot: boot,
    beat: _beats,
    atMs: DateTime.now().millisecondsSinceEpoch,
    wake: _wake,
    closed: closed,
    hello: _fixed,
    exits: <String, int?>{
      for (final _Call c in _calls.values) c.id: c.over ? c.exit : null,
    },
  );

  // ---------------------------------------------------------------- calls

  Future<void> _take(Map<String, String> files) async {
    final String? state = files[kCloudStateFile];
    final CloudIn? want = state == null
        ? null
        : CloudIn.decode(await box.read(state));
    if (want == null) return;
    for (final _Call c in _calls.values.toList()) {
      if (want.calls.contains(c.id)) continue;
      _calls.remove(c.id);
      if (!c.over) {
        log('call ${c.id} given up');
        await _steps.end(c.process!);
      }
    }
    for (final String id in want.calls) {
      final String? cmd = files['$id/cmd'];
      final String? input = files['$id/stdin'];
      if (_calls.containsKey(id) || cmd == null || input == null) continue;
      _idle.reset();
      final _Call c = _calls[id] = _Call(id);
      await _start(c, await box.read(cmd), await box.read(input));
    }
  }

  Future<void> _start(_Call c, String command, String input) async {
    final Process p = c.process = await _steps.start(
      'bash',
      <String>['-c', command],
      workingDirectory: home,
      environment: <String, String>{
        ...environment,
        'HOME': home,
        'FUSHI_CLOUD_BOX': box.repo,
        'DIST_NATIVE_PEER': _peer,
      },
    );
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
      c
        ..exit = code
        ..over = true;
    }());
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
    final CloudOut say = CloudOut(
      boot: boot,
      beat: _beats,
      atMs: DateTime.now().millisecondsSinceEpoch,
      wake: _wake,
      closed: closed,
      hello: _fixed,
      exits: <String, int?>{
        for (final _Call c in _calls.values)
          c.id: ended.contains(c) ? c.exit : null,
      },
    );
    files[kCloudStateFile] = await box.store(say.encode());
    await box.publish(cloudBranch(machine, CloudLeg.outbox), files);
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
          environment: <String, String>{...environment, 'HOME': home},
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

  /// What an ssh worker's probe asks (sched_remote_ssh.dart probe).
  Future<Map<String, String>> _hello() async {
    final String exes = await _bash(
      'bash "\$1/worker_slot.sh" exes "\${@:2}"',
      <String>[scripts, ...schedExeProbeSpecs()],
    );
    final Set<String> found =
        schedExesOf(parseDistHello(exes)['exes']) ?? <String>{};
    return <String, String>{
      ...parseDistHello(
        await _bash(
          r'''
printf 'flutter=%s\n' "$(flutter --version 2> /dev/null | sed -n 's/^Flutter \([^ ]*\).*/\1/p' | sed -n 1p)"
awk '/^MemTotal:/ { printf "mem_total_mb=%d\n", $2 / 1024 }' /proc/meminfo
printf 'prepare_missing=%s\n' "$(bash "$1/worker_prepare.sh" --missing 2> /dev/null < /dev/null)"
''',
          <String>[scripts],
        ),
      ),
      'exes': found.join(','),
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

  Set<String> _nativeSets(String checkout) {
    final Directory d = Directory('$checkout/.git/fushi-dist/native');
    if (!d.existsSync()) return <String>{};
    return <String>{
      for (final Directory crate in d.listSync().whereType<Directory>())
        for (final Directory key in crate.listSync().whereType<Directory>())
          key.path.substring(d.path.length + 1),
    };
  }

  /// Brings what the other machines compiled ([tip]: their branch as it is
  /// now): ten minutes of a cold start, and of every changed crate after it.
  Future<void> _fetchNative(String? tip) async {
    // Also when it fails: asked for again once there is something newer.
    _nativeTip = tip;
    if (tip == null) return;
    try {
      await box.fetch(kCloudNativeBranch);
      final String into = '$_peer/.git/fushi-dist/native';
      await _bash(
        'rm -rf "\$2" && mkdir -p "\$2" && '
        'git -C "\$1" archive "refs/cloud/\$3" | tar -x -C "\$2"',
        <String>[box.repo, into, kCloudNativeBranch],
      );
      _nativeKept = _nativeSets(_peer);
      log('native libraries from the mailbox: ${_nativeKept.length} set(s)');
    } on Object catch (e) {
      log('native libraries from the mailbox: $e');
    }
  }

  /// Leaves this machine's compiled libraries for the others, beside theirs:
  /// machines work on different branches, so none has every set in use.
  Future<void> _keepNative() async {
    final String checkout = '$home/fushi-dist/$boot';
    final Set<String> have = _nativeSets(checkout);
    if (have.isEmpty || _nativeKept.containsAll(have)) return;
    final String index = '${box.scratch.path}/native.index';
    try {
      final String from = '$checkout/.git/fushi-dist/native';
      final String gitDir = (await box.git(<String>[
        'rev-parse',
        '--absolute-git-dir',
      ])).trim();
      final String? tip = (await box.tips())[kCloudNativeBranch];
      Set<String> theirs = <String>{};
      if (tip != null) {
        theirs = <String>{
          for (final String path in (await box.fetch(kCloudNativeBranch)).keys)
            path.split('/').take(2).join('/'),
        };
        await box.git(<String>[
          'read-tree',
          'refs/cloud/$kCloudNativeBranch',
        ], index: index);
        final Set<String> drop = cloudNativeDrop(theirs, have);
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
      await box.git(
        <String>[
          '--git-dir=$gitDir',
          '--work-tree=.',
          'add',
          '--ignore-removal',
          '--force',
          '.',
        ],
        at: from,
        index: index,
        within: const Duration(minutes: 5),
      );
      // Another machine's push in between: this one is refused, and the next
      // round starts from what is there then.
      await box.publishTree(
        kCloudNativeBranch,
        (await box.git(<String>['write-tree'], index: index)).trim(),
        expect: tip ?? '',
        within: const Duration(minutes: 10),
      );
      _nativeKept = <String>{...theirs, ...have};
      log(
        'left ${have.difference(theirs).length} native library set(s) in the '
        'mailbox, ${_nativeKept.length} there now',
      );
    } on Object catch (e) {
      log('leaving the native libraries: $e');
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

class _Call {
  _Call(this.id);
  final String id;
  Process? process;
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  final Map<String, String> parts = <String, String>{};
  int? exit;
  bool over = false;

  /// Its end was pushed.
  bool told = false;
}
