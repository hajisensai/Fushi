// Contract of the cloud nodes (tool/sched/sched_remote_cloud.dart,
// sched_cloud_box.dart, tool/cloud_worker.dart): a step of the scheduler's
// goes through a git mailbox to a machine that serves one after another and
// comes back like an ssh session's; a machine is asked for no more often
// than it is worth; and nothing a commit status may come of goes there.
//
// The mailbox is a real bare repository, the machine a real CloudWorker in
// this process with a home of its own.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

import '../../tool/cloud_worker.dart';
import '../../tool/local_gate.dart' show gateAssistWidth, gateChildEnvironment;
import '../../tool/sched/sched_cloud_box.dart';
import '../../tool/sched/sched_cloud_standing.dart';
import '../../tool/sched/sched_daemon.dart';
import '../../tool/sched/sched_launch.dart' show SchedResources;
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_remote.dart';
import '../../tool/sched/sched_remote_cloud.dart';
import '../../tool/sched/sched_work.dart' show SchedSnapshot;
import '../../tool/sched/sched_worker_config.dart' show DistWorkerConfig;
import '../../tool/test_flow/dist_plan.dart' show DistPlatform, kDistAppPackage;
import '../../tool/test_flow/step_processes.dart' show StepProcesses;
import '../helpers/real_until.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('sched_cloud_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A git just ended still holds a file (Windows).
    }
  });

  String gitAt(List<String> args, {String? at}) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: at ?? tmp.path,
    );
    expect(r.exitCode, 0, reason: 'git ${args.join(' ')}: ${r.stderr}');
    return '${r.stdout}'.trim();
  }

  String mailbox() {
    final String path = '${tmp.path}/mailbox.git';
    if (!Directory(path).existsSync()) {
      gitAt(<String>['init', '--quiet', '--bare', path]);
    }
    return path;
  }

  CloudBox end(String name) =>
      CloudBox(repo: '${tmp.path}/$name.git', remote: mailbox(), scratch: tmp);

  CloudLink link({
    Duration gone = kCloudGone,
    String name = 'pc',
    String? desk,
    DateTime Function()? clock,
  }) {
    final CloudLink l = CloudLink(
      machine: 1,
      desk: desk,
      clock: clock,
      box: end(name),
      poll: const Duration(milliseconds: 100),
      gone: gone,
    );
    addTearDown(l.close);
    return l;
  }

  final List<String> said = <String>[];
  setUp(said.clear);
  CloudWorker worker(
    String name, {
    Duration idle = const Duration(seconds: 5),
    CloudBox Function(String checkout)? useBox,
    String? guestInstaller,
    String? scripts,
    StepProcesses? steps,
    Map<String, String> environment = const <String, String>{},
  }) {
    final String home = '${tmp.path}/home-$name';
    Directory(home).createSync();
    final String checkout = '${tmp.path}/box-$name';
    gitAt(<String>['clone', '--quiet', mailbox(), checkout]);
    final CloudWorker w = CloudWorker(
      steps: steps,
      box:
          useBox?.call(checkout) ??
          CloudBox(repo: checkout, remote: 'origin', scratch: tmp),
      home: home,
      guestInstaller: guestInstaller,
      scripts: scripts ?? '${Directory.current.path}/tool/dist_test',
      idleFor: idle,
      tick: const Duration(milliseconds: 100),
      beat: const Duration(milliseconds: 300),
      idleTick: const Duration(milliseconds: 100),
      idleBeat: const Duration(milliseconds: 300),
      environment: environment,
      log: said.add,
    );
    addTearDown(w.stop);
    return w;
  }

  Future<void> up(CloudLink l) async {
    for (int i = 0; i < 300; i++) {
      await l.look();
      if (l.up?.hello.isNotEmpty ?? false) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('the machine never said it was ready:\n${said.join('\n')}');
  }

  Future<({int code, String out, String err})> call(
    CloudLink l,
    String command, {
    String input = '',
  }) async {
    final Process p = await l.start('ssh', <String>['cloud@cloud-1', command]);
    p.stdin.write(input);
    await p.stdin.close();
    final Future<String> out = p.stdout.transform(utf8.decoder).join();
    final Future<String> err = p.stderr.transform(utf8.decoder).join();
    return (code: await p.exitCode, out: await out, err: await err);
  }

  test(
    'a live worker prepares only named missing tools, keeps its heartbeat and re-probes',
    () async {
      final CloudLink l = link();
      await l.offer();
      final String base = tmp.path.replaceAll(r'\', '/');
      final Directory tools = Directory('$base/bootstrap')..createSync();
      final String installer = '${tools.path}/guest_tools.sh';
      File(installer).writeAsStringSync(r'''
set -eu
test "$1" = install
test -z "${FUSHI_CLOUD_TOKEN-}"
shift
printf '%s\n' "$*" >> "$FUSHI_CLOUD_BASE/installed"
# Each probe reports actual availability, independent of installer exit.
test "$1" = go
: > "$FUSHI_CLOUD_BASE/ready"
''');
      File('${tools.path}/env.sh').writeAsStringSync('true\n');
      File('${tools.path}/worker_slot.sh').writeAsStringSync(r'''
if [ -f "$FUSHI_CLOUD_BASE/ready" ]; then
  echo exes=python3,guest-go
else
  echo exes=python3
fi
''');
      File('${tools.path}/worker_prepare.sh').writeAsStringSync('true\n');
      final CloudWorker w = worker(
        'provision',
        scripts: tools.path,
        guestInstaller: installer,
        idle: const Duration(seconds: 60),
        environment: <String, String>{
          'FUSHI_CLOUD_BASE': base,
          'FUSHI_CLOUD_TOKEN': 'fixture-only',
          'PATH': Platform.isWindows
              ? 'C:/Program Files/Git/bin;C:/Program Files/Git/usr/bin;C:/Windows/System32'
              : '/usr/bin:/bin',
        },
      );
      final Future<bool> serving = w.serve();
      await up(l);
      final int beat = l.up!.beat;
      expect(l.up!.hello['exes'], isNot(contains('guest-go')));
      expect(l.prepareGuestTools(<String>{'go', r'$(bad)'}), isTrue);
      await l.settled();
      for (int i = 0; i < 120; i++) {
        await l.look();
        if (l.up?.hello['exes']?.contains('guest-go') == true) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(
        l.up?.hello['exes'],
        contains('guest-go'),
        reason: said.join('\n'),
      );
      expect(l.up!.beat, greaterThan(beat));
      expect(l.prepareGuestTools(<String>{'go'}), isFalse);
      expect(File('$base/installed').readAsLinesSync(), <String>['go']);
      await w.stop();
      expect(await serving, isTrue);
    },
    skip:
        Platform.isWindows &&
            !Platform.environment.entries.any(
              (MapEntry<String, String> e) =>
                  e.key.toUpperCase() == 'PATH' &&
                  e.value
                      .replaceAll(r'\', '/')
                      .toLowerCase()
                      .contains('git/bin'),
            )
        ? 'requires a POSIX shell on PATH'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  group('机器与信箱（Linux，机器端用 bash 与 /proc）', () {
    test(
      'a failed poll does not suppress the pending ready heartbeat',
      () async {
        final CloudLink l = link();
        await l.offer();
        final CloudWorker w = worker(
          'failed-read',
          useBox: (String checkout) =>
              _ReadFailureBox(repo: checkout, remote: 'origin', scratch: tmp),
          idle: const Duration(seconds: 1),
        );
        final Future<bool> served = w.serve();
        expect(await served, isTrue);
        final _ReadFailureBox box = w.box as _ReadFailureBox;
        expect(box.sentWhileOffline, isTrue);
      },
    );

    test('读不到输入或启动失败时交还步骤，同一台机器能接下一项（BUG-6879）', () async {
      final CloudLink l = link();
      // Stay for the exchange, then leave on release, regardless of how
      // long probing and the local git calls take on a busy runner.
      final String wake = schedCloudId();
      Future<void> hold(Duration stay) async {
        await l.settled();
        await l.box.publish(cloudBranch(1, CloudLeg.inbox), <String, String>{
          kCloudStateFile: await l.box.store(
            CloudIn(wake: wake, stay: stay).encode(),
          ),
        });
      }

      await hold(kCloudStay);
      final CloudWorker w = worker(
        'failed-start',
        steps: _FirstStartFails(),
        idle: Duration.zero,
        useBox: (String checkout) =>
            _BadInputBox(repo: checkout, remote: 'origin', scratch: tmp),
      );
      final Future<bool> served = w.serve();
      addTearDown(() async {
        await hold(Duration.zero);
        expect(await served, isTrue);
      });
      await up(l);
      l.expect();
      final String boot = l.up!.boot;
      final read = await call(l, 'echo should-not-run', input: 'unreadable');
      expect((read.code, read.out), (255, ''));
      expect(read.err, contains('stdin unavailable'));
      expect(l.up!.leavesIn, isNotNull);

      final invalid = await call(l, 'echo should-not-run\x00');
      expect((invalid.code, invalid.out), (255, ''));
      expect(invalid.err, contains('invalid command'));

      final start = await call(l, 'echo should-not-run');
      expect((start.code, start.out), (255, ''));
      expect(start.err, contains('synthetic spawn failure'));
      expect(start.err, isNot(contains('should-not-run')));
      expect(l.up!.leavesIn, isNotNull);

      final next = await call(l, 'echo next');
      expect((next.code, next.out, l.up!.boot), (0, 'next\n', boot));
      expect(l.up!.leavesIn, isNotNull);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('一台机器接连做几件活：输出、错误输出、退出码、标准输入都原样回来', () async {
      final CloudLink l = link();
      await l.offer();
      final CloudWorker w = worker('a', idle: const Duration(minutes: 1));
      final Future<bool> served = w.serve();
      await up(l);
      final String disk = l.up!.boot;

      final a = await call(l, r'cat; echo 错 >&2; exit 7', input: '一\n二\n');
      expect((a.code, a.out, a.err), (7, '一\n二\n', '错\n'));
      final b = await call(l, r'printf half; echo "$HOME"');
      expect((b.code, b.out), (0, 'half${w.home}\n'));
      expect(l.up!.boot, disk, reason: '第二件活应在同一台机器上');

      // Given up here: what runs there ends.
      final String mark = '${tmp.path}/alive';
      final Process p = await l.start('ssh', <String>[
        'x',
        'while true; do date +%N > $mark; sleep 0.1; done',
      ]);
      await p.stdin.close();
      while (!File(mark).existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await l.end(p);
      expect(await p.exitCode, lessThan(0));
      await call(l, 'true');
      final String then = File(mark).readAsStringSync();
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(File(mark).readAsStringSync(), then);
      unawaited(served);
      await call(l, 'true');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('快照按原提交号到达，父提交留在本机', () async {
      final String repo = '${tmp.path}/repo';
      gitAt(<String>['init', '--quiet', repo]);
      gitAt(<String>['config', 'user.name', 't'], at: repo);
      gitAt(<String>['config', 'user.email', 't@localhost'], at: repo);
      File('$repo/a.txt').writeAsStringSync('一');
      gitAt(<String>['add', '.'], at: repo);
      gitAt(<String>['commit', '--quiet', '-m', '甲'], at: repo);
      File('$repo/a.txt').writeAsStringSync('二');
      gitAt(<String>['commit', '--quiet', '-am', '乙'], at: repo);
      final String head = gitAt(<String>['rev-parse', 'HEAD'], at: repo);

      final CloudLink l = link();
      await l.offer();
      final CloudWorker w = worker('a', idle: const Duration(minutes: 1));
      unawaited(w.serve());
      await up(l);
      final made = await call(l, r'git init -q "$HOME/co/1"');
      expect(made.code, 0, reason: made.err);
      final Process p = await l.start('git', <String>[
        'push',
        '--progress',
        'cloud@cloud-1:co/1',
        '+$head:refs/dist/run',
        '+$head:refs/dist/base',
      ], workingDirectory: repo);
      await p.stdin.close();
      final Future<String> err = p.stderr.transform(utf8.decoder).join();
      expect(await p.exitCode, 0, reason: await err);
      final got = await call(
        l,
        r'cd "$HOME/co/1" && git checkout -q refs/dist/run && '
        'git rev-parse HEAD && cat a.txt && git status --short && '
        'git gc --quiet && git log --oneline | wc -l',
      );
      expect(got.code, 0, reason: got.err);
      expect(got.out.split('\n').take(3), <String>[head, '二1', '']);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('叫了一台、来了两台：只有一台占到位置，另一台直接结束', () async {
      final CloudLink l = link();
      await l.offer();
      final List<bool> got = await Future.wait(<Future<bool>>[
        worker('a').serve(),
        worker('b').serve(),
      ]);
      expect(got..sort((bool a, bool b) => a ? -1 : 1), <bool>[true, false]);
      // Idle, it ended by itself and said so: a call now fails at once.
      await l.look();
      expect(l.up, isNull);
      final late = await call(l, 'true');
      expect(late.code, 255);
      expect(late.err, contains('ended'));
      expect(await worker('c').serve(), isFalse, reason: '没有新的召唤');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('各台编好的原生库合在一起：不盖掉别人的，后编好的也传到已经开着的机器', () async {
      void lib(CloudWorker w, String set) {
        final String disk = File(
          '${w.home}/.fushi-cloud-boot',
        ).readAsStringSync().trim();
        File('${w.home}/fushi-dist/$disk/.git/fushi-dist/native/$set/lib.so')
          ..createSync(recursive: true)
          ..writeAsStringSync(set);
      }

      late final CloudWorker a;
      Set<String> there() => gitAt(<String>[
        'ls-tree',
        '-r',
        '--name-only',
        a.nativeBranch,
      ], at: mailbox()).split('\n').toSet();

      Future<void> until(String what, bool Function() ok) =>
          untilReal(ok, what: what);

      final CloudLink one = link();
      await one.offer();
      a = worker('a', idle: const Duration(minutes: 1));
      unawaited(a.serve());
      await up(one);
      lib(a, 'dict/k1');
      await until(
        '第一台的没交上去',
        () => said.any((String s) => s.startsWith('left 1 native')),
      );

      final CloudLink two = CloudLink(
        machine: 2,
        box: end('pc2'),
        poll: const Duration(milliseconds: 100),
      );
      addTearDown(two.close);
      await two.offer();
      final CloudWorker b = worker('b', idle: const Duration(minutes: 1));
      unawaited(b.serve());
      await up(two);
      lib(b, 'dict/k2');
      final File reached = File(
        '${a.home}/fushi-native/.git/fushi-dist/native/dict/k2/lib.so',
      );
      await until(
        '第二台编的没传到第一台',
        () =>
            there().length == 2 &&
            reached.existsSync() &&
            reached.readAsStringSync().isNotEmpty,
      );
      expect(there(), <String>{'dict/k1/lib.so', 'dict/k2/lib.so'});
      expect(reached.readAsStringSync(), 'dict/k2');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('还在干活就把编好的库交上去，也在干活的另一台马上拿到；'
        '没拷完的不交，工具链不同的看不到（BUG-6448）', () async {
      Future<(CloudWorker, CloudLink)> start(
        int k, {
        Map<String, String> environment = const <String, String>{},
      }) async {
        final CloudLink l = CloudLink(
          machine: k,
          box: end('pc$k'),
          poll: const Duration(milliseconds: 100),
        );
        addTearDown(l.close);
        await l.offer();
        final CloudWorker w = worker(
          'm$k',
          idle: const Duration(minutes: 1),
          environment: environment,
        );
        unawaited(w.serve());
        await up(l);
        return (w, l);
      }

      File at(CloudWorker w, String set) =>
          File('${w.home}/fushi-native/.git/fushi-dist/native/$set/lib.so');
      final Directory tools = Directory('${tmp.path}/tools')..createSync();
      final File cmake = File('${tools.path}/cmake')
        ..writeAsStringSync('#!/bin/sh\necho cmake version 0\n');
      expect(Process.runSync('chmod', <String>['+x', cmake.path]).exitCode, 0);
      final (CloudWorker a, CloudLink la) = await start(1);
      final (CloudWorker b, CloudLink lb) = await start(2);
      final (CloudWorker other, CloudLink _) = await start(
        3,
        environment: <String, String>{
          'PATH': '${tools.path}:${Platform.environment['PATH']}',
        },
      );
      expect(b.nativeBranch, a.nativeBranch);
      expect(other.nativeBranch, isNot(a.nativeBranch));

      // The prepare that builds, and one still at an earlier crate.
      final String disk = la.up!.boot;
      final String native = 'fushi-dist/$disk/.git/fushi-dist/native/dict';
      final Future<Object?> building = call(
        la,
        'mkdir -p $native/k1 $native/.tmp-k2 && echo one > $native/k1/lib.so '
        '&& echo half > $native/.tmp-k2/lib.so && sleep 100',
      );
      final String peer = at(b, 'dict/k1').path;
      final got = await call(
        lb,
        'for i in \$(seq 60); do [ ! -s $peer ] || { cat $peer; exit 0; }; '
        'sleep 1; done; exit 1',
      );
      expect((got.code, got.out), (0, 'one\n'), reason: said.join('\n'));
      expect(
        gitAt(<String>[
          'ls-tree',
          '-r',
          '--name-only',
          a.nativeBranch,
        ], at: mailbox()),
        'dict/k1/lib.so',
      );
      expect(at(other, 'dict/k1').existsSync(), isFalse);
      unawaited(building.then((_) {}, onError: (Object _) {}));
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('闲够了也不走：有活要来；那之后没活来才走（BUG-6491）', () async {
      final CloudLink l = link();
      await l.offer();
      final CloudWorker w = worker('a', idle: const Duration(seconds: 6));
      bool gone = false;
      final Future<bool> served = w.serve().whenComplete(() => gone = true);
      await up(l);
      final Stopwatch since = Stopwatch()..start();
      l.expect();
      await l.settled();
      while (since.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await l.look();
      }
      expect(gone, isFalse, reason: said.join('\n'));
      expect((await call(l, 'echo ok')).out, 'ok\n');
      unawaited(served);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }, testOn: 'linux');

  group('几台调度器共用一个信箱', () {
    const String desk = 'd20261225x0123abcd';

    test('各叫各的机器，各干各的活，互不覆盖', () async {
      final CloudLink pc = link();
      final CloudLink session = link(name: 'session', desk: desk);
      await pc.offer();
      await session.offer();
      final List<Future<bool>> served = <Future<bool>>[
        worker('a', idle: const Duration(minutes: 1)).serve(),
        worker('b', idle: const Duration(minutes: 1)).serve(),
      ];
      await Future.wait(<Future<void>>[up(pc), up(session)]);
      expect(pc.up!.boot, isNot(session.up!.boot));
      final List<({int code, String out, String err})> got = await Future.wait(
        <Future<({int code, String out, String err})>>[
          call(pc, 'echo pc; exit 3'),
          call(session, 'echo session; exit 4'),
        ],
      );
      expect(got.map((r) => (r.code, r.out)), <(int, String)>[
        (3, 'pc\n'),
        (4, 'session\n'),
      ]);
      // Given work, a machine stays for more ([kCloudStay]).
      served.forEach(unawaited);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('等得最久的先有机器', () async {
      final DateTime now = DateTime.now();
      final CloudLink pc = link();
      final CloudLink session = link(
        name: 'session',
        desk: desk,
        clock: () => now.subtract(const Duration(minutes: 2)),
      );
      await pc.offer();
      await session.offer();
      final Future<bool> served = worker('a').serve();
      await up(session);
      await pc.look();
      expect(pc.up, isNull);
      expect(await served, isTrue);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }, skip: Platform.isLinux ? false : '机器端要 Linux');

  test('过期的召唤不占机器，旧版无时间的请求排在有效请求之后（BUG-6882）', () async {
    DateTime now = DateTime.now();
    final CloudBox box = end('reader');
    Future<List<CloudPlace>> open() async => <CloudPlace>[
      for (final o in await box.open(nowMs: now.millisecondsSinceEpoch))
        o.place,
    ];
    expect(await open(), isEmpty, reason: '空信箱');
    const String gone = 'd20261224x0123abcd';
    await link(desk: gone, clock: () => now.subtract(kCloudWakeKept)).offer();
    expect(await open(), isEmpty);
    await link(name: 'fresh', desk: 'd20261225x0123abcd').offer();
    await box.publish(cloudBranch(2, CloudLeg.inbox), <String, String>{
      kCloudStateFile: await box.store(CloudIn(wake: schedCloudId()).encode()),
    });
    expect(await open(), <CloudPlace>[
      (desk: 'd20261225x0123abcd', machine: 1),
      (desk: null, machine: 2),
    ]);
    now = now.add(kCloudWakeKept + const Duration(seconds: 30));
    expect(await open(), <CloudPlace>[(desk: null, machine: 2)]);
  });

  test('所有账户明确拒绝后撤销原信箱请求，新请求仍可被认领', () async {
    final CloudLink l = link();
    final CloudBox box = end('reader');
    Future<int> waiting() async =>
        (await box.open(nowMs: DateTime.now().millisecondsSinceEpoch)).length;
    await l.offer();
    expect(await waiting(), 1);
    await l.withdraw();
    expect(await waiting(), 0);
    await l.offer();
    expect(await waiting(), 1);
  });

  test('过去的云端会话留下的分支，本机一周后删掉；别的不动', () async {
    final CloudBox box = end('pc');
    final List<String> kept = <String>[
      cloudBranch(1, CloudLeg.inbox),
      cloudNativeBranch('x'),
      cloudBranch(1, CloudLeg.code, desk: 'd20261220x0123abcd'),
    ];
    final List<String> old = <String>[
      for (final CloudLeg leg in CloudLeg.values)
        cloudBranch(3, leg, desk: 'd20261210x0123abcd'),
      cloudAskBranch('d20261210x0123abcd'),
      cloudDidBranch('d20261210x0123abcd'),
    ];
    for (final String b in <String>[...kept, ...old]) {
      if (b.endsWith('-guest')) {
        // Seed an earlier desk's authorized guest snapshot.
        await box.publishTree(
          b,
          (await box.git(<String>['mktree'], input: '')).trim(),
          mayUploadGuest: () => true,
        );
      } else {
        await box.publish(b, <String, String>{'f': await box.store('x')});
      }
    }
    expect(await box.sweepDesks(DateTime.utc(2026, 12, 25)), old.length);
    expect((await box.tips()).keys, unorderedEquals(kept));
  });

  group('本机这一端', () {
    Future<void> say(CloudBox box, CloudOut out) async => box.publish(
      cloudBranch(1, CloudLeg.outbox),
      <String, String>{kCloudStateFile: await box.store(out.encode())},
    );
    CloudOut machine({
      int beat = 1,
      DateTime? at,
      String boot = '0123456789abcdef',
      Map<String, String> hello = const <String, String>{},
      Duration? leavesIn,
    }) => CloudOut(
      leavesIn: leavesIn,
      hello: hello,
      boot: boot,
      beat: beat,
      atMs: (at ?? DateTime.now()).millisecondsSinceEpoch,
    );

    test('写不进信箱的普通步骤仍按断线交还（BUG-6878）', () async {
      final CloudLink l = CloudLink(
        machine: 1,
        box: _RejectRequestsBox(
          repo: '${tmp.path}/pc.git',
          remote: mailbox(),
          scratch: tmp,
        ),
      );
      addTearDown(l.close);
      await say(end('cloud'), machine());
      await l.look();
      final result = await call(l, 'true');
      expect(result.code, 255);
      expect(result.err, contains('inbox refused'));
    });

    test('机器没了音讯，进行中的步骤按断线（255）结束', () async {
      final CloudLink l = link(gone: const Duration(seconds: 10));
      await say(end('cloud'), machine());
      await l.look();
      expect(l.up, isNotNull);
      final r = await call(l, 'true');
      expect(r.code, 255);
      expect(r.err, contains('not been heard of'));
    });

    CloudSchedRemote over(CloudLink l, _Machine m) => CloudSchedRemote(
      link: l,
      make: (DistWorkerConfig _) => m,
      forget: (DistWorkerConfig _) {},
      wake: () async => null,
      record: File('${tmp.path}/asked.json'),
      changed: () => DateTime(2026),
    );
    const SchedSnapshot snapshot = SchedSnapshot(
      repoRoot: '.',
      commit: 'c',
      base: 'b',
      tree: 't',
    );

    test('刚启动、还没读过信箱：先看一眼再说机器在不在', () async {
      await say(end('cloud'), machine());
      final _Machine m = _Machine();
      await over(link(), m).ready(0, snapshot, log: said.add);
      expect(m.readied, 1);
    });

    Future<CloudIn?> inbox() async {
      final CloudBox box = end('reader');
      final String branch = cloudBranch(1, CloudLeg.inbox);
      if ((await box.tips())[branch] == null) return null;
      return CloudIn.decode(
        await box.read((await box.fetch(branch))[kCloudStateFile]!),
      );
    }

    test(
      'a tool request contains only fixed identifiers and belongs to one worker session',
      () async {
        final CloudLink l = link();
        const String session = '0223456789abcdef';
        await say(end('cloud'), machine());
        await l.look();
        expect(l.prepareGuestTools(<String>{'go'}), isFalse);
        expect(await inbox(), isNull);
        await say(
          end('cloud'),
          machine(
            beat: 2,
            hello: const <String, String>{'guestSession': session},
          ),
        );
        await l.look();
        expect(l.prepareGuestTools(<String>{'exec', '/unsafe'}), isFalse);
        expect(
          l.prepareGuestTools(<String>{
            'dotnet-sdk',
            'go',
            'c-cpp',
            'upload',
            '../tool',
          }),
          isTrue,
        );
        expect(l.prepareGuestTools(<String>{'go'}), isFalse);
        await l.settled();
        final CloudIn request = (await inbox())!;
        expect(request.wake, isNull);
        expect(request.calls, isEmpty);
        expect(request.guestTools, <String>{'dotnet-sdk', 'go', 'c-cpp'});
        expect(request.guestPackages(session, <String>{'guest-go'}), <String>{
          'dotnet-sdk',
          'make',
        });
        expect(request.guestPackages('0123456789abcdef', <String>{}), isEmpty);
        final Map<String, Object?> raw =
            jsonDecode(request.encode()) as Map<String, Object?>;
        raw['guestTools'] = <Object?>[
          'go',
          null,
          1,
          'https://example.invalid/',
          r'$(anything)',
        ];
        expect(
          CloudIn.decode(jsonEncode(raw))!.guestPackages(session, <String>{}),
          <String>{'go'},
        );
        await say(
          end('cloud'),
          machine(
            beat: 3,
            hello: const <String, String>{'guestSession': '1123456789abcdef'},
          ),
        );
        await l.look();
        expect(l.prepareGuestTools(<String>{'go'}), isTrue);
        await l.settled();
        expect((await inbox())!.guestSession, '1123456789abcdef');
      },
    );

    test('有活要来：快走的机器被告知先别走，还早的、在干活的不去说（BUG-6491）', () async {
      final CloudLink l = link();
      final CloudSchedRemote node = over(l, _Machine());
      Future<void> hears(CloudOut out) async {
        await say(end('cloud'), out);
        await l.look();
        node.expect();
        await l.settled();
      }

      await hears(machine(beat: 1, leavesIn: const Duration(minutes: 19)));
      expect(await inbox(), isNull);
      await hears(machine(beat: 2));
      expect(await inbox(), isNull);
      await hears(machine(beat: 3, leavesIn: const Duration(seconds: 10)));
      expect((await inbox())?.stay, kCloudStay);
    });

    test('快照要送几分钟：开始送之前就告诉机器（BUG-6491）', () async {
      await say(end('cloud'), machine(leavesIn: const Duration(seconds: 10)));
      final CloudLink l = link();
      await over(l, _Machine()).ready(0, snapshot, log: said.add);
      await l.settled();
      expect((await inbox())?.stay, kCloudStay);
    });

    test('按它自己说的该走了：给活之前先看一眼（BUG-6491）', () async {
      await say(end('cloud'), machine(leavesIn: Duration.zero));
      final CloudLink l = link();
      final _Machine m = _Machine();
      final CloudSchedRemote node = over(l, m);
      expect((await node.probe()).reachable, isTrue);
      await say(
        end('cloud'),
        CloudOut(
          boot: '0123456789abcdef',
          beat: 2,
          atMs: DateTime.now().millisecondsSinceEpoch,
          closed: true,
        ),
      );
      await expectLater(
        node.ready(0, snapshot, log: said.add),
        throwsA(isA<SchedRemoteFailure>()),
      );
      expect(m.readied, 0);
    });

    test('机器收工与派活撞在一起：信箱只认一个，收件箱变过就走不成（BUG-6491）', () async {
      final CloudBox pc = end('pc');
      final CloudBox cloud = end('cloud');
      final String inBranch = cloudBranch(1, CloudLeg.inbox);
      final String outBranch = cloudBranch(1, CloudLeg.outbox);
      const CloudIn asked = CloudIn(wake: '0123456789abcdef');
      Future<void> write(CloudIn want) async => pc.publish(
        inBranch,
        <String, String>{kCloudStateFile: await pc.store(want.encode())},
      );
      Future<bool> leaves(String? tip) async => cloud.leave(
        1,
        inTip: tip,
        read: asked,
        said: <String, String>{kCloudStateFile: await cloud.store('{}')},
      );

      await write(asked);
      final String tip = (await cloud.tips())[inBranch]!;
      await write(const CloudIn(wake: '0123456789abcdef', stay: kCloudStay));
      expect(await leaves(tip), isFalse);
      Map<String, String> tips = await cloud.tips();
      expect(tips[outBranch], isNull, reason: '没走成就什么也没说');
      expect((await inbox())!.stay, kCloudStay, reason: '派来的活还在');

      expect(await leaves(tips[inBranch]), isTrue);
      tips = await cloud.tips();
      expect(tips[outBranch], isNotNull);
      final CloudIn left = (await inbox())!;
      expect((left.left, left.wake), (true, asked.wake));
    });

    test('机器收工了，或从没来过：说是没有机器，不说是连不上', () async {
      final Matcher gone = throwsA(
        isA<SchedRemoteFailure>().having(
          (SchedRemoteFailure f) => f.kind,
          'kind',
          SchedRemoteFailureKind.gone,
        ),
      );
      final _Machine m = _Machine();
      await expectLater(
        over(link(name: 'never'), m).ready(0, snapshot, log: said.add),
        gone,
      );
      await say(
        end('cloud'),
        CloudOut(
          boot: '0123456789abcdef',
          beat: 1,
          atMs: DateTime.now().millisecondsSinceEpoch,
          closed: true,
        ),
      );
      await expectLater(
        over(link(name: 'ended'), m).ready(0, snapshot, log: said.add),
        gone,
      );
      expect(m.readied, 0);
    });

    test('git 的报错留下它说的原因，不只是最后一行', () async {
      final CloudBox box = CloudBox(
        repo: '${tmp.path}/pc.git',
        remote: '${tmp.path}/nowhere.git',
        scratch: tmp,
      );
      await expectLater(
        box.git(<String>['fetch', box.remote]),
        throwsA(
          isA<CloudBoxError>().having(
            (CloudBoxError e) => e.message,
            'message',
            contains('does not appear to be a git repository'),
          ),
        ),
      );
    });

    test('机器没来先按装好的样子排，来了以它自己报的为准', () async {
      final CloudLink l = link();
      final CloudSchedRemote node = CloudSchedRemote(
        link: l,
        make: (DistWorkerConfig _) => throw StateError('no machine'),
        forget: (DistWorkerConfig _) {},
        wake: () async => null,
        record: File('${tmp.path}/asked.json'),
        changed: () => DateTime(2026),
      );
      expect(node.capabilities, containsAll(<String>['node', 'chrome']));
      await say(
        end('cloud'),
        machine(hello: <String, String>{'exes': 'node,python'}),
      );
      await l.look();
      expect(node.capabilities, <String>{'node', 'python'});
    });

    test('换了一台机器，上一台的步骤按断线结束', () async {
      final CloudLink l = link();
      final CloudBox cloud = end('cloud');
      await say(cloud, machine());
      await l.look();
      final Future<({int code, String out, String err})> r = call(l, 'true');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await say(cloud, machine(beat: 2, boot: 'f' * 16));
      expect((await r).code, 255);
    });

    group('快照发到一半（BUG-6496）', () {
      late String repo;
      late CloudLink l;

      /// 信箱收下推送要等到 [open]；[at] 在推送到了那里时出现。
      File at() => File('${tmp.path}/at');
      File open() => File('${tmp.path}/open');
      Future<Process> send() async {
        final String commit = gitAt(<String>['rev-parse', 'HEAD'], at: repo);
        final Process p = await l.start('git', <String>[
          'push',
          '--progress',
          'cloud@cloud-1:fushi-dist/x',
          '+$commit:refs/dist/t',
        ], workingDirectory: repo);
        await p.stdin.close();
        return p;
      }

      setUp(() async {
        repo = '${tmp.path}/repo';
        gitAt(<String>['init', '--quiet', repo]);
        gitAt(<String>['config', 'user.name', 't'], at: repo);
        gitAt(<String>['config', 'user.email', 't@localhost'], at: repo);
        File('$repo/a.txt').writeAsStringSync('一');
        gitAt(<String>['add', '.'], at: repo);
        gitAt(<String>['commit', '--quiet', '-m', '一'], at: repo);
        l = link(gone: const Duration(seconds: 20));
        await say(end('cloud'), machine());
        await l.look();
        final String hook = '${mailbox()}/hooks/pre-receive';
        File(hook).writeAsStringSync(
          '#!/bin/sh\n'
          'while read -r _ _ ref; do case "\$ref" in *-code)\n'
          'touch "${at().path.replaceAll(r'\', '/')}"\n'
          'i=0; while [ ! -e "${open().path.replaceAll(r'\', '/')}" ] '
          '&& [ \$i -lt 600 ]; do sleep 0.1; i=\$((i + 1)); done;; '
          'esac; done\n',
        );
        if (!Platform.isWindows) {
          Process.runSync('chmod', <String>['+x', hook]);
        }
        addTearDown(() => open().createSync());
      });

      test('停得掉：停下时本机这一端也没有推送在跑了', () async {
        final Process p = await send();
        await untilReal(at().existsSync, what: '推送没到信箱');
        final Stopwatch took = Stopwatch()..start();
        await l.end(p);
        expect(await p.exitCode, -1);
        expect(took.elapsed, lessThan(const Duration(seconds: 15)));
        await p.stdout.drain<void>();
        await p.stderr.drain<void>();
      });

      test('git 没说有进展就不说在发：挂死的推送看得出来', () async {
        final Process p = await send();
        final List<String> heard = <String>[];
        p.stderr.transform(utf8.decoder).listen(heard.add);
        unawaited(p.stdout.drain<void>());
        await untilReal(at().existsSync, what: '推送没到信箱');
        await untilReal(() => heard.isNotEmpty, what: '推送没说过在发');
        await Future<void>.delayed(const Duration(seconds: 1));
        final int before = heard.length;
        await Future<void>.delayed(const Duration(seconds: 7));
        expect(heard, hasLength(before));
        await l.end(p);
      });

      test('机器收工了，发到一半的也马上结束，不等推完', () async {
        final Process p = await send();
        final Future<String> err = p.stderr.transform(utf8.decoder).join();
        unawaited(p.stdout.drain<void>());
        await untilReal(at().existsSync, what: '推送没到信箱');
        await say(
          end('cloud'),
          CloudOut(
            boot: '0123456789abcdef',
            beat: 2,
            atMs: DateTime.now().millisecondsSinceEpoch,
            closed: true,
          ),
        );
        expect(await p.exitCode.timeout(const Duration(seconds: 15)), 255);
        expect(await err, contains('the cloud machine ended'));
      });
    });

    test(
      'guest snapshots require a live grant right before every git push',
      () async {
        final CloudBox box = end('sender');
        final String branch = cloudBranch(1, CloudLeg.guest);
        final String tree = (await box.git(<String>[
          'mktree',
        ], input: '')).trim();
        Future<void> send([bool Function()? allowed]) => box.publishSnapshot(
          branch,
          tree,
          at: box.repo,
          within: const Duration(minutes: 1),
          mayUploadGuest: allowed,
        );
        await expectLater(send(), throwsA(isA<CloudBoxError>()));
        await expectLater(send(() => false), throwsA(isA<CloudBoxError>()));
        expect(await box.tips(), isNot(contains(branch)));
        await send(() => true);
        final String first = (await box.tips())[branch]!;
        await expectLater(send(() => false), throwsA(isA<CloudBoxError>()));
        expect((await box.tips())[branch], first);
      },
    );

    test(
      'the guest grant is scoped to ready and checked after commit-tree',
      () async {
        await say(end('cloud'), machine());
        bool allowed = true;
        final _RevokeAtCommit box = _RevokeAtCommit(
          repo: '${tmp.path}/sender.git',
          remote: mailbox(),
          scratch: tmp,
          revoke: () => allowed = false,
        );
        final CloudLink transport = CloudLink(machine: 1, box: box);
        addTearDown(transport.close);
        final String tree = (await box.git(<String>[
          'mktree',
        ], input: '')).trim();
        final String commit = (await box.git(<String>[
          'commit-tree',
          tree,
        ], input: 'fixture\n')).trim();
        final SchedSnapshot guest = SchedSnapshot(
          repoRoot: box.repo,
          commit: commit,
          tree: tree,
          base: commit,
          guest: true,
        );
        Future<void> send() async {
          final Process process = await transport.start('git', <String>[
            'push',
            '--progress',
            'cloud@cloud-1:co/1',
            '+$commit:refs/dist-guest/example',
          ], workingDirectory: box.repo);
          final Future<String> err = process.stderr
              .transform(utf8.decoder)
              .join();
          unawaited(process.stdout.drain<void>());
          await process.stdin.close();
          expect(
            await process.exitCode.timeout(const Duration(seconds: 10)),
            1,
          );
          expect(await err, contains('not authorized'));
        }

        final _Machine node = _Machine()..prepare = send;
        final CloudSchedRemote cloud = over(transport, node);
        await cloud.ready(
          0,
          guest,
          log: said.add,
          mayUploadGuest: () => allowed,
        );
        expect(allowed, isFalse, reason: 'reached the final local commit');
        expect(
          await box.tips(),
          isNot(contains(cloudBranch(1, CloudLeg.guest))),
        );
        // The previous ready call must not authorize a replay, even when
        // its callback would now answer true again.
        allowed = true;
        await send();
        expect(allowed, isTrue, reason: 'refused before preparing the replay');
        expect(
          await box.tips(),
          isNot(contains(cloudBranch(1, CloudLeg.guest))),
        );
      },
    );

    test('快照挂在信箱里已有的那份上，只传差异，历史不变长（BUG-6439）', () async {
      final String repo = '${tmp.path}/repo';
      gitAt(<String>['init', '--quiet', repo]);
      gitAt(<String>['config', 'user.name', 't'], at: repo);
      gitAt(<String>['config', 'user.email', 't@localhost'], at: repo);
      String snapshot(String text) {
        File('$repo/a.txt').writeAsStringSync(text);
        gitAt(<String>['add', '.'], at: repo);
        gitAt(<String>['commit', '--quiet', '-m', text], at: repo);
        return gitAt(<String>['rev-parse', 'HEAD^{tree}'], at: repo);
      }

      final CloudBox box = end('here');
      Future<List<String>> send(int machine, String tree) async {
        final String branch = cloudBranch(machine, CloudLeg.code);
        await box.publishSnapshot(
          branch,
          tree,
          at: repo,
          within: const Duration(minutes: 1),
        );
        final String tip = (await box.tips())[branch]!;
        expect(gitAt(<String>['rev-parse', '$tip^{tree}'], at: repo), tree);
        return gitAt(<String>['rev-list', tip], at: repo).split('\n');
      }

      final List<String> first = await send(1, snapshot('一'));
      expect(first, hasLength(1), reason: '信箱里还没有快照，整份传');
      final String base = first.single;
      expect((await send(1, snapshot('二'))).skip(1), <String>[base]);
      expect((await send(1, snapshot('三'))).skip(1), <String>[base]);
      expect((await send(2, snapshot('四'))).skip(1), <String>[
        base,
      ], reason: '新机器用别的机器那份');

      // 别的仓库的快照走自己的分支：不接在这边的上面，也不当这边的共同基底。
      final String guest = cloudBranch(1, CloudLeg.guest);
      await box.publishSnapshot(
        guest,
        snapshot('别的仓库'),
        mayUploadGuest: () => true,
        at: repo,
        within: const Duration(minutes: 1),
      );
      expect(
        gitAt(<String>[
          'rev-list',
          (await box.tips())[guest]!,
        ], at: repo).split('\n'),
        hasLength(1),
      );

      // 本机没有信箱里那份（别处推的，或已被清掉）：整份传，不报错。
      final String other = '${tmp.path}/other';
      gitAt(<String>['init', '--quiet', other]);
      gitAt(<String>['config', 'user.name', 't'], at: other);
      gitAt(<String>['config', 'user.email', 't@localhost'], at: other);
      File('$other/b.txt').writeAsStringSync('五');
      gitAt(<String>['add', '.'], at: other);
      gitAt(<String>['commit', '--quiet', '-m', '五'], at: other);
      await box.publishSnapshot(
        cloudBranch(1, CloudLeg.code),
        gitAt(<String>['rev-parse', 'HEAD^{tree}'], at: other),
        at: other,
        within: const Duration(minutes: 1),
      );
      final String tip = (await box.tips())[cloudBranch(1, CloudLeg.code)]!;
      expect(gitAt(<String>['rev-list', tip], at: other), tip);
    });

    test('刚启动时看到的旧状态不算机器在', () async {
      final CloudLink l = link();
      await say(
        end('cloud'),
        machine(at: DateTime.now().subtract(const Duration(hours: 1))),
      );
      await l.look();
      expect(l.up, isNull);
    });
  });

  group('叫机器', () {
    late DateTime now;
    late DateTime changed;
    late int fired;
    ({String why, bool again})? answer;
    setUp(() {
      now = DateTime(2026, 12, 23, 12);
      changed = DateTime(2026);
      fired = 0;
      answer = null;
    });

    CloudSchedRemote node(
      int k, {
      CloudLink? link,
      SchedCloudProvider provider = SchedCloudProvider.claude,
      CloudBox? box,
    }) => CloudSchedRemote(
      provider: provider,
      link:
          link ??
          CloudLink(
            machine: k,
            box: box ?? end('pc-$k'),
            clock: () => now,
          ),
      make: (DistWorkerConfig _) => throw StateError('no machine'),
      forget: (DistWorkerConfig _) {},
      wake: () async {
        fired++;
        return answer;
      },
      record: File('${tmp.path}/asked-$k.json'),
      changed: () => changed,
      clock: () => now,
    );

    // 只用于会尝试唤醒的离线节点。成功、被拒和信箱错误都在记录结果后发日志。
    Future<void> want(CloudSchedRemote n, Duration waiting) {
      expect(n.askable, isTrue);
      final Completer<void> logged = Completer<void>();
      n.wanted(waiting, log: (String _) => logged.complete());
      return logged.future;
    }

    test('两家都要先写成召唤，读得到却写不进时不触发、不等机器（BUG-6878）', () async {
      Future<void> check(SchedCloudProvider provider) async {
        final int k = provider.index + 1;
        final CloudSchedRemote n = node(
          k,
          provider: provider,
          box: _RejectRequestsBox(
            repo: '${tmp.path}/pc-$k.git',
            remote: mailbox(),
            scratch: tmp,
          ),
        );
        addTearDown(n.close);
        final Completer<String> logged = Completer<String>();
        n.wanted(const Duration(minutes: 10), log: logged.complete);
        expect(await logged.future, contains('inbox refused'));
        expect(n.coming, isFalse);
        expect(n.arriving, isNull);
        expect(n.missed?.why, contains('inbox refused'));
      }

      await Future.wait<void>(SchedCloudProvider.values.map(check));
      expect(fired, 0);
    });

    test('BUG-6442 信箱还没读完时不提前结束，触发器答复后才返回', () {
      final CloudBox box = end('slow');
      fakeAsync((FakeAsync time) {
        final _WakeLink link = _WakeLink(machine: 1, box: box);
        final CloudSchedRemote remote = node(1, link: link);
        bool done = false;
        unawaited(
          want(remote, const Duration(minutes: 1)).then<void>((_) {
            done = true;
          }),
        );
        time.elapse(const Duration(minutes: 1));
        expect(done, isFalse);
        expect(link.reads, 1);
        expect(fired, 0);

        link.ready.complete();
        time.flushMicrotasks();
        expect(done, isTrue);
        expect(fired, 1);
        expect(remote.askable, isFalse);
      });
    });

    test('叫过的这一台 15 分钟内不再叫，两家一样，换个调度器也认；没来几次都不长歇', () async {
      const Duration work = Duration(minutes: 1);
      for (final SchedCloudProvider p in SchedCloudProvider.values) {
        final int k = p.index + 1;
        CloudSchedRemote again() => node(k, provider: p);
        fired = 0;
        for (int i = 1; i <= 5; i++) {
          await want(again(), work);
          expect(fired, i);
          now = now.add(kSchedCloudWakePatience ~/ 2);
          // 冷却期同步返回，没有完成日志可等。断言连第一步读取信箱都没开始。
          final _WakeLink link = _WakeLink(machine: k, box: end('resting'));
          final CloudSchedRemote resting = node(k, provider: p, link: link);
          expect(resting.askable, isFalse);
          resting.wanted(work, log: (String l) => fail(l));
          expect(link.reads, 0);
          expect(fired, i);
          expect(again().missed?.kind, SchedCloudMiss.passes);
          now = now.add(kSchedCloudWakePatience);
          expect(again().askable, isTrue);
        }
      }
    });

    test('被拒的分两种：限额、对方出错会自己好；令牌、任务不对要主人改', () async {
      const Duration work = Duration(minutes: 1);
      answer = (why: 'the trigger answered 429', again: true);
      await want(node(1), work);
      expect(node(1).missed!.kind, SchedCloudMiss.passes);
      answer = (why: 'the trigger answered 401', again: false);
      await want(node(2), work);
      expect(node(2).missed!.kind, SchedCloudMiss.owner);
    });

    test('正在来只算刚叫过的头几分钟：没叫过的（头一台也一样）、迟到、被拒都不算', () async {
      const Duration work = Duration(minutes: 1);
      final CloudSchedRemote first = node(1);
      expect(first.coming, isFalse);
      expect(node(2).coming, isFalse);
      final Future<void> asked = want(first, work);
      expect(first.coming, isTrue, reason: '叫的那一刻起，不等记录写下');
      await asked;
      expect(first.coming, isTrue);
      now = now.add(kSchedCloudArrival);
      expect(first.coming, isFalse);
      now = now.add(kSchedCloudWakePatience);
      await want(first, work);
      expect(fired, 2);
      expect(first.coming, isFalse, reason: '上一次没来，不再为它耽误');
      answer = (why: 'the trigger answered 401', again: false);
      await want(node(3), const Duration(minutes: 30));
      expect(node(3).coming, isFalse);
    });

    test('掉线的依据：被拒、到期没来、信箱读不到；叫了还在路上的不算，主人改过配置重新来', () async {
      const Duration work = Duration(minutes: 1);
      final CloudSchedRemote n = node(1);
      expect((n.there, n.askable, n.missed), (false, true, null));
      await want(n, work);
      expect((n.askable, n.missed), (false, null));
      now = now.add(kSchedCloudArrival);
      expect(n.missed!.why, contains('did not come'));
      expect(n.askable, isFalse, reason: '歇够了才再叫');
      now = now.add(kSchedCloudWakePatience);
      expect(n.askable, isTrue);
      answer = (why: 'the trigger answered 401', again: false);
      final CloudSchedRemote refused = node(2);
      await want(refused, work);
      expect(refused.missed, (
        atMs: now.millisecondsSinceEpoch,
        why: 'the trigger answered 401',
        kind: SchedCloudMiss.owner,
      ));
      expect((refused.askable, refused.coming), (false, false));
      changed = now;
      expect((refused.askable, refused.missed), (true, null));

      // Not even asked for: the mailbox is not there.
      final CloudSchedRemote cut = CloudSchedRemote(
        link: CloudLink(
          machine: 3,
          box: _UnavailableBox(
            repo: '${tmp.path}/cut.git',
            remote: '${tmp.path}/no-such-box.git',
            scratch: tmp,
          ),
          clock: () => now,
        ),
        make: (DistWorkerConfig _) => throw StateError('no machine'),
        forget: (DistWorkerConfig _) {},
        wake: () async => fail('asked for without a mailbox'),
        record: File('${tmp.path}/asked-3.json'),
        changed: () => changed,
        clock: () => now,
      );
      await want(cut, work);
      expect((cut.askable, cut.missed), (true, null));
      now = now.add(kSchedCloudArrival);
      expect(cut.missed!.why, contains('mailbox'));
    });

    test('在线的机器没了音讯算失联，自己收工的不算', () async {
      for (final bool closed in <bool>[false, true]) {
        final CloudLink l = CloudLink(
          machine: 1,
          box: end('lost-$closed'),
          gone: const Duration(milliseconds: 1500),
          // Its first word is fresh however long the mailbox takes here.
          clock: () => now,
        );
        final CloudBox box = end('lost-cloud');
        Future<void> say(int beat, {bool closed = false}) async =>
            box.publish(cloudBranch(1, CloudLeg.outbox), <String, String>{
              kCloudStateFile: await box.store(
                CloudOut(
                  boot: '0123456789abcdef',
                  beat: beat,
                  atMs: now.millisecondsSinceEpoch,
                  closed: closed,
                ).encode(),
              ),
            });
        await say(closed ? 3 : 1);
        await l.look();
        expect(l.lostFor, isNull);
        if (closed) {
          await say(4, closed: true);
          await l.look();
        }
        await Future<void>.delayed(const Duration(milliseconds: 1600));
        expect(l.up, isNull);
        expect(l.lostFor, closed ? isNull : isNotNull);
        await l.close();
      }
    });

    test('两家都配置、Claude 那台叫不来：Codex 备用时不叫也不等，顶替时有活就叫；'
        '没叫来之前活留在本机，不为一台没叫过的机器等着', () async {
      answer = (why: 'the trigger answered 401', again: false);
      final CloudSchedRemote claude = node(1);
      await want(claude, const Duration(minutes: 6));
      final CloudSchedRemote codex = CloudSchedRemote(
        provider: SchedCloudProvider.codex,
        link: CloudLink(machine: 1, box: end('codex'), clock: () => now),
        make: (DistWorkerConfig _) => throw StateError('no machine'),
        forget: (DistWorkerConfig _) {},
        wake: () async => null,
        record: File('${tmp.path}/codex/asked-1.json'),
        changed: () => changed,
        clock: () => now,
      );
      SchedNode away(CloudSchedRemote r, {String? reserveWhy}) => SchedNode(
        reserveWhy: reserveWhy,
        name: r.name,
        platform: r.platform,
        capabilities: r.capabilities,
        slots: r.slots,
        flutterVersion: '1.0.0',
        cloud: true,
        healthy: false,
        coming: r.coming,
      );
      SchedJob job(int minutes, {bool analyze = false}) => SchedJob(
        id: 's/j',
        session: 's',
        kind: analyze ? SchedJobKind.analyze : SchedJobKind.test,
        submittedUs: 0,
        pending: <SchedUnit>[
          for (int i = 0; i < (analyze ? 1 : minutes); i++)
            SchedUnit(
              id: i,
              path: 'test/a${i}_test.dart',
              weightMs: analyze ? minutes * 60000 : 60000,
            ),
        ],
        remoteAllowed: true,
        cloudOk: true,
        cloudProviders: SchedCloudProvider.values.toSet(),
        memMb: 1000,
        capMb: 1000,
        memScope: analyze ? '$kDistAppPackage:0123abcd' : null,
        analyzesTrees: analyze,
        flutterVersion: '1.0.0',
      );
      // (asked for, started here) of a machine never asked for.
      (bool, bool) goes(SchedJob j, {String? reserveWhy}) {
        final SchedNode codexNode = away(codex, reserveWhy: reserveWhy);
        final SchedWorld world = SchedWorld(
          nowUs: 0,
          nodes: <SchedNode>[
            const SchedNode(
              name: kSchedLocalNode,
              platform: DistPlatform.windows,
              capabilities: <String>{},
              slots: 2,
              flutterVersion: '1.0.0',
            ),
            away(claude),
            codexNode,
          ],
          jobs: <SchedJob>[j],
          running: const <SchedRunning>[],
        );
        return (
          schedWorthAsking(
            world,
            codexNode,
            arrivingMs: const <String, int>{},
            startMs: kSchedCloudStart.inMilliseconds,
          ),
          schedPlace(
            world,
          ).any((SchedPlacement p) => p.node == kSchedLocalNode),
        );
      }

      expect(claude.coming, isFalse);
      for (final int minutes in <int>[1, 5, 6, 8, 12, 120]) {
        expect(goes(job(minutes)), (true, true), reason: '$minutes min');
        expect(goes(job(minutes), reserveWhy: 'claude is not out'), (
          false,
          true,
        ), reason: '$minutes min');
      }
      for (final int minutes in <int>[1, 6]) {
        final SchedJob j = job(minutes, analyze: true);
        expect(goes(j), (true, true));
        expect(goes(j, reserveWhy: 'claude is not out'), (false, true));
      }
    });

    test('令牌不对就歇着，主人改过配置立刻再试', () async {
      bool due() => schedCloudProbeDue(
        <SchedCloudMissed>[?node(1).missed],
        answeredMs: 0,
        nowMs: now.millisecondsSinceEpoch,
      );
      answer = (why: 'the trigger answered 401', again: false);
      await want(node(1), const Duration(minutes: 1));
      now = now.add(kSchedCloudWakePatience * 2);
      expect(due(), isFalse);
      expect(fired, 1);
      expect((await node(1).probe()).unhealthyWhy, contains('401'));
      changed = now;
      expect(due(), isTrue);
      await want(node(1), const Duration(minutes: 1));
      expect(fired, 2);
    });

    test('叫的那一刻起就算在路上，按时间倒数；没叫过、迟到、被拒的不算（BUG-6451）', () async {
      final CloudSchedRemote n = node(9);
      expect(n.arriving, isNull);
      final Future<void> asked = want(n, const Duration(minutes: 1));
      expect(n.arriving, kSchedCloudStart, reason: '同一轮里不能再多叫一台');
      await asked;
      expect(fired, 1);
      now = now.add(const Duration(minutes: 1));
      expect(
        node(9).arriving,
        kSchedCloudStart - const Duration(minutes: 1),
        reason: '换个调度器也认',
      );
      now = now.add(const Duration(minutes: 4));
      expect(node(9).arriving, Duration.zero);
      now = now.add(kSchedCloudArrival);
      expect(node(9).arriving, isNull);
      answer = (why: 'the trigger answered 401', again: false);
      await want(node(3), const Duration(minutes: 1));
      expect(node(3).arriving, isNull);
    });
  });

  test('信箱里每个库最多留 $kCloudNativePerCrate 份，自己的先留，别的库不受影响', () {
    final Set<String> mine = <String>{'a/new', 'a/k0'};
    final Set<String> theirs = <String>{
      for (int i = 0; i < kCloudNativePerCrate; i++) 'a/k$i',
      'b/k0',
    };
    final Set<String> drop = cloudNativeDrop(theirs, mine);
    expect(drop, hasLength(1));
    expect(drop.single, startsWith('a/'));
    expect(mine.intersection(drop), isEmpty);
    expect(cloudNativeDrop(theirs, <String>{'b/new'}), isEmpty);
  });

  test('多少台就同时领几片、跑几个 PR：跟着配的台数走，有上下限', () {
    expect(<int>[1, 4, 8, 16].map(schedAssistUnits), <int>[2, 2, 3, 5]);
    expect(<int>[1, 4, 8, 16].map(schedAssistRuns), <int>[1, 2, 3, 4]);
    expect(schedAssistUnits(0), 2, reason: '没有云端机器：别的节点照旧接着跑');
  });

  group('Codex 是 Claude 的备用', () {
    const SchedCloudProvider claude = SchedCloudProvider.claude;
    const SchedCloudProvider codex = SchedCloudProvider.codex;
    SchedCloudSight sight(
      String node, {
      bool healthy = false,
      bool? there,
      bool arriving = false,
      bool askable = false,
      SchedCloudMissed? missed,
    }) => (
      node: node,
      healthy: healthy,
      there: there ?? healthy,
      arriving: arriving,
      askable: askable,
      missed: missed,
    );

    test('掉线：没有在的、没有在路上的、叫了没来；到它真的来了才算恢复', () {
      const SchedCloudMissed refused = (
        atMs: 100,
        why: '401',
        kind: SchedCloudMiss.owner,
      );
      SchedCloudStanding s = const SchedCloudStanding();
      SchedCloudStanding see(int at, List<SchedCloudSight> seen) =>
          s = s.next(seen, nowMs: at);
      final SchedCloudSight failed = sight('cloud-1', missed: refused);
      expect(see(90, <SchedCloudSight>[]).outage, isNull);
      expect(
        see(90, <SchedCloudSight>[sight('cloud-1', askable: true)]).outage,
        isNull,
        reason: '还没叫过：先叫',
      );
      expect(
        see(110, <SchedCloudSight>[
          failed,
          sight('cloud-2', arriving: true),
        ]).outage,
        isNull,
        reason: '还有一台在路上',
      );
      expect(
        see(120, <SchedCloudSight>[
          failed,
          sight('cloud-2', askable: true),
        ]).outage,
        (sinceMs: 120, why: 'cloud-1: 401'),
      );
      expect(
        see(130, <SchedCloudSight>[sight('cloud-1', arriving: true)]).outage,
        isNotNull,
        reason: '再试一次不算恢复',
      );
      expect(
        see(140, <SchedCloudSight>[
          failed,
          sight(
            'cloud-2',
            missed: (atMs: 135, why: '403', kind: SchedCloudMiss.owner),
          ),
        ]).outage,
        (sinceMs: 120, why: 'cloud-2: 403'),
      );
      expect(see(150, <SchedCloudSight>[failed]).outage, (
        sinceMs: 120,
        why: 'cloud-2: 403',
      ));
      final SchedCloudSight busy = sight('cloud-2', healthy: true);
      expect(see(200, <SchedCloudSight>[failed, busy]).outage, isNull);
      expect(
        see(300, <SchedCloudSight>[
          failed,
          sight('cloud-2', askable: true),
        ]).outage,
        isNull,
        reason: '来过又没活收工了：以前叫不来的不算数，先叫 Claude',
      );
      expect(
        see(310, <SchedCloudSight>[
          sight('cloud-2', there: true),
          sight('cloud-1', askable: true),
        ]).outage,
        isNull,
      );
      expect(
        see(320, <SchedCloudSight>[sight('cloud-2', there: true)]).outage,
        isNotNull,
        reason: '在，但接不了活，也没有别的可叫',
      );
    });

    test('哪些失败还算数：掉线结束前的、比最长歇期还早的都不算；平时失败的照算', () {
      const int hour = Duration.millisecondsPerHour;
      SchedCloudMissed at(int ms) =>
          (atMs: ms, why: '429', kind: SchedCloudMiss.passes);
      SchedCloudStanding s = const SchedCloudStanding();
      final List<SchedCloudSight> up = <SchedCloudSight>[
        sight('cloud-1', healthy: true),
      ];
      s = s.next(up, nowMs: 100 * hour);
      expect(
        s.counts(at(100 * hour - 5), nowMs: 100 * hour),
        isNotNull,
        reason: '有机器来过，不等于失败的那台能来',
      );
      expect(s.counts(at(94 * hour), nowMs: 100 * hour), isNull);
      s = s.next(<SchedCloudSight>[
        sight('cloud-2', askable: true, missed: at(100 * hour + 5)),
      ], nowMs: 100 * hour + 6);
      expect(s.outage, isNotNull);
      s = SchedCloudStanding.fromJson(
        jsonDecode(jsonEncode(s.next(up, nowMs: 101 * hour).toJson())),
      );
      expect(s.counts(at(100 * hour + 5), nowMs: 101 * hour), isNull);
      expect(s.counts(at(101 * hour + 1), nowMs: 101 * hour + 2), isNotNull);
      // One more machine at work ends no outage.
      s = s.next(up, nowMs: 102 * hour);
      expect(s.counts(at(101 * hour + 1), nowMs: 102 * hour), isNotNull);
    });

    test('只有登录 / 令牌的状态码等主人改，别的都当会自己好', () {
      expect(
        <int>[
          400,
          401,
          402,
          403,
          404,
          409,
          429,
          500,
          529,
        ].where(schedCloudOwnersToFix),
        <int>[401],
      );
    });

    test('多久再试一次按家算：会自己好的 20 分钟，要主人改的长歇，没真叫过的随时', () {
      const int min = Duration.millisecondsPerMinute;
      SchedCloudMissed miss(int atMin, SchedCloudMiss kind) =>
          (atMs: atMin * min, why: 'x', kind: kind);
      bool due(List<SchedCloudMissed> missed, int at, {int answered = 0}) =>
          schedCloudProbeDue(
            missed,
            answeredMs: answered * min,
            nowMs: at * min,
          );
      expect(SchedCloudMiss.passes.rest.inMinutes, inInclusiveRange(15, 30));
      expect(due(<SchedCloudMissed>[], 0), isTrue);
      final List<SchedCloudMissed> limit = <SchedCloudMissed>[
        miss(0, SchedCloudMiss.passes),
        miss(30, SchedCloudMiss.passes),
      ];
      expect(due(limit, 40), isFalse, reason: '换一台不算绕过去');
      expect(due(limit, 50), isTrue);
      final List<SchedCloudMissed> owner = <SchedCloudMissed>[
        miss(10, SchedCloudMiss.owner),
      ];
      expect((due(owner, 60), due(owner, 370)), (false, true));
      expect(due(owner, 60, answered: 20), isTrue, reason: '之后来过：已经好了');
      expect(
        due(<SchedCloudMissed>[miss(60, SchedCloudMiss.unasked)], 60),
        isTrue,
      );
    });

    test('哪家能用、哪家算容量：同一个判断', () {
      const Set<SchedCloudProvider> both = <SchedCloudProvider>{claude, codex};
      const Set<SchedCloudProvider> none = <SchedCloudProvider>{};
      bool may(Set<SchedCloudProvider> have, Set<SchedCloudProvider> out) =>
          schedCloudMayUse(codex, have: have, out: out, short: none);
      expect(may(both, none), isFalse);
      expect(may(both, <SchedCloudProvider>{claude}), isTrue);
      expect(may(<SchedCloudProvider>{codex}, none), isTrue);
      expect(
        schedCloudMayUse(claude, have: both, out: both, short: none),
        isTrue,
      );
      expect(
        schedCloudMayUse(
          codex,
          have: both,
          out: none,
          short: <SchedCloudProvider>{claude},
        ),
        isTrue,
      );
      Set<SchedCloudProvider> use(Set<SchedCloudProvider> out) =>
          schedCloudInUse(both, out: out, short: none);
      Set<SchedCloudProvider> helped(Set<SchedCloudProvider> out) =>
          schedCloudInUse(both, out: out, short: <SchedCloudProvider>{claude});
      expect(helped(none), both, reason: '不够：两家都算');
      expect(helped(<SchedCloudProvider>{codex}), <SchedCloudProvider>{claude});
      expect(helped(<SchedCloudProvider>{claude}), <SchedCloudProvider>{codex});
      expect(use(none), <SchedCloudProvider>{claude});
      expect(use(<SchedCloudProvider>{codex}), <SchedCloudProvider>{claude});
      expect(use(<SchedCloudProvider>{claude}), <SchedCloudProvider>{codex});
      expect(use(both), <SchedCloudProvider>{claude});
      expect(
        schedCloudInUse(<SchedCloudProvider>{claude}, out: both, short: none),
        <SchedCloudProvider>{claude},
      );
    });

    test('不够要连着一分钟才算，够了要连着十分钟才算；忙闲抖动不来回切；重启接着算', () {
      const int min = Duration.millisecondsPerMinute;
      SchedCloudStanding s = const SchedCloudStanding(answeredMs: 1);
      bool at(double minutes, {required bool lacks}) =>
          (s = s.lacking(
            lacks ? '16 of 16' : null,
            nowMs: (minutes * min).round(),
          )).short !=
          null;
      expect(at(1, lacks: true), isFalse);
      expect(at(1.5, lacks: false), isFalse);
      expect(at(2, lacks: true), isFalse, reason: '断过，重新算');
      expect(at(2.5, lacks: true), isFalse);
      expect(at(3, lacks: true), isTrue);
      for (double m = 4; m < 40; m += 2) {
        expect(at(m, lacks: false), isTrue, reason: '$m');
        expect(at(m + 1, lacks: true), isTrue, reason: '$m');
      }
      expect(s.short, (sinceMs: 3 * min, why: '16 of 16'));
      s = SchedCloudStanding.fromJson(jsonDecode(jsonEncode(s.toJson())));
      expect(at(50, lacks: false), isTrue, reason: '重启后从头等十分钟');
      expect(at(59, lacks: false), isTrue);
      expect(at(60, lacks: false), isFalse);
      // It holds through what the machines do meanwhile.
      s = const SchedCloudStanding(
        short: (sinceMs: 1, why: 'x'),
      ).next(<SchedCloudSight>[sight('cloud-1', healthy: true)], nowMs: 5);
      expect(s.short, isNotNull);
    });

    test('替 GitHub 跑几片：Claude 够用时不数 Codex，掉线只数它，不够两家都数', () {
      final String workers = '${tmp.path}/workers.json';
      File(schedCloudConfigPath(workers)).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'machines': 4,
          'box': 'https://example.invalid/box.git',
          'fireUrl': 'https://api.anthropic.com/v1/claude_code/routines/t/fire',
          'tokenFile': File('${tmp.path}/token').absolute.path,
        }),
      );
      final File other = File(schedCodexConfigPath(workers));
      void codexConfig({bool countForCi = true}) => other.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'machines': 16,
          'box': 'https://github.com/example/ci.git',
          'env': 'asenvcfg_demo',
          'countForCi': countForCi,
        }),
      );
      codexConfig();
      File record(int generation) =>
          File('${tmp.path}/app-$generation/tool/sched/sched_generation.json')
            ..createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode(<String, Object?>{
                'generation': generation,
                'behaviourHash': 'x',
              }),
            );
      int width(int generation) {
        record(generation);
        return gateAssistWidth(
          '${tmp.path}/app-$generation',
          config: workers,
          heavyDir: tmp,
        );
      }

      int ready() => schedCloudReadyNodeNames(
        workers,
        out: SchedCloudStandings(tmp).out,
        short: SchedCloudStandings(tmp).short,
      ).length;
      void claudeIs({required bool out}) {
        SchedCloudStandings(tmp)
          ..see(claude, <SchedCloudSight>[
            if (out)
              sight(
                'cloud-1',
                missed: (atMs: 1 << 60, why: '401', kind: SchedCloudMiss.owner),
              )
            else
              sight('cloud-1', healthy: true),
          ], nowMs: DateTime.now().millisecondsSinceEpoch)
          ..save();
      }

      expect((ready(), width(71)), (4, schedAssistUnits(4)));
      claudeIs(out: true);
      expect((ready(), width(71)), (16, schedAssistUnits(16)));
      expect(width(70), schedAssistUnits(0), reason: '旧检出叫不了 Codex');
      codexConfig(countForCi: false);
      expect(ready(), 4);
      codexConfig();
      claudeIs(out: false);
      expect((ready(), width(71)), (4, schedAssistUnits(4)));
      SchedCloudStandings(tmp)
        ..lack(claude, 'too few', nowMs: 1)
        ..lack(claude, 'too few', nowMs: 1 + 60000)
        ..save();
      expect((ready(), width(71)), (20, schedAssistUnits(20)));
      expect(width(70), schedAssistUnits(4));
    });
  });

  test('所有机器合着问一次信箱：几秒内同一个回答，问不到就下次再问', () async {
    int asked = 0;
    bool reachable = true;
    final SchedCloudTips tips = SchedCloudTips(() async {
      asked++;
      if (!reachable) throw CloudBoxError('offline');
      return <String, String>{'n': '$asked'};
    }, keep: const Duration(milliseconds: 200));
    final List<Map<String, String>> first = await Future.wait(
      <Future<Map<String, String>>>[for (int i = 0; i < 16; i++) tips()],
    );
    expect(first.map((Map<String, String> m) => m['n']).toSet(), <String>{'1'});
    await Future<void>.delayed(const Duration(milliseconds: 250));
    reachable = false;
    await expectLater(tips(), throwsA(isA<CloudBoxError>()));
    reachable = true;
    expect((await tips())['n'], '3');
  });

  test('没活的机器少报到，也还在「没消息就当它走了」的时限以内', () {
    expect(kCloudIdleBeat * 2 + kCloudIdleTick * 4, lessThan(kCloudGone));
  });

  test('配置：令牌只发给 Anthropic，不合规的一律拒绝', () {
    final Map<String, Object?> good = <String, Object?>{
      'machines': 2,
      'box': 'https://example.invalid/box.git',
      'fireUrl':
          'https://api.anthropic.com/v1/claude_code/routines/trig_1/fire',
      'tokenFile': File('${tmp.path}/token').absolute.path,
    };
    expect(SchedCloudConfig.fromJson(good).machines, 2);
    expect(SchedCloudConfig.fromJson(good).countForCi, isTrue, reason: '默认打开');
    for (final (String key, Object? bad) in <(String, Object?)>[
      ('machines', 0),
      ('machines', kCloudMachinesMost + 1),
      ('box', '--upload-pack=x'),
      ('fireUrl', 'http://api.anthropic.com/v1/x/fire'),
      ('fireUrl', 'https://api.anthropic.com.example.invalid/v1/x/fire'),
      ('tokenFile', 'token'),
      ('tokenFile', null),
      ('countForCi', 'no'),
    ]) {
      expect(
        () => SchedCloudConfig.fromJson(<String, Object?>{...good, key: bad}),
        throwsA(anything),
        reason: '$key = $bad',
      );
    }
    for (final (String key, Object? bad) in <(String, Object?)>[
      ('desk', '1'),
      ('desk', 'd20261225x0123abcd/x'),
      ('sparing', 'yes'),
      ('sessionBox', ''),
      // The same one, however it is written.
      ('sessionBox', 'https://example.invalid/Box'),
    ]) {
      expect(
        () => SchedCloudConfig.fromJson(<String, Object?>{...good, key: bad}),
        throwsA(anything),
        reason: '$key = $bad',
      );
    }
    final SchedCloudConfig session = SchedCloudConfig.fromJson(
      <String, Object?>{...good, 'desk': 'd20261225x0123abcd', 'sparing': true},
    );
    expect((session.desk, session.sparing), ('d20261225x0123abcd', true));
    expect(
      SchedCloudConfig.fromJson(<String, Object?>{
        ...good,
        'sessionBox': 'https://example.invalid/sessions.git',
      }).sessionBox,
      'https://example.invalid/sessions.git',
    );
    // The same mailbox, over ssh or https, with whatever is around it.
    const List<String> spellings = <String>[
      'https://github.com/Me/Box.git',
      'https://github.com/me/box//',
      'https://token@github.com/me/box',
      'git@github.com:me/box.git',
      'ssh://git@github.com/me/box',
    ];
    for (final String a in spellings) {
      for (final String b in spellings) {
        expect(
          () => SchedCloudConfig.fromJson(<String, Object?>{
            ...good,
            'box': a,
            'sessionBox': b,
          }),
          throwsA(anything),
          reason: '$a = $b',
        );
      }
    }
    final String both = '${tmp.path}/both/workers.json';
    Directory('${tmp.path}/both').createSync();
    File(schedCodexConfigPath(both)).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'machines': 1,
        'box': 'https://github.com/me/codex.git',
        'env': 'WORKSPACE~asenvcfg_EXAMPLE',
      }),
    );
    int pools(String sessions) {
      File(schedCloudConfigPath(both)).writeAsStringSync(
        jsonEncode(<String, Object?>{...good, 'sessionBox': sessions}),
      );
      return schedCloudPools(both).length;
    }

    expect(pools('https://github.com/me/sessions.git'), 2);
    expect(pools('git@github.com:me/codex'), 1, reason: 'Codex 的结果也算数');
    final String workers = '${tmp.path}/workers.json';
    expect(SchedCloudConfig.beside(workers), isNull);
    expect(schedCloudCounts(null), isFalse);
    expect(schedCloudCounts(workers), isFalse, reason: '没配云端');
    final File beside = File(schedCloudConfigPath(workers));
    beside.writeAsStringSync(jsonEncode(good));
    expect(schedCloudCounts(workers), isTrue);
    beside.writeAsStringSync(
      jsonEncode(<String, Object?>{...good, 'countForCi': false}),
    );
    expect(schedCloudCounts(workers), isFalse);
    beside.writeAsStringSync('{');
    expect(schedCloudCounts(workers), isFalse, reason: '读不懂就当没有');
  });

  test(
    'Codex: CLI stream disconnect after thread.started is not a refused wake',
    () async {
      final StreamController<List<int>> out = StreamController<List<int>>();
      final Future<String?> ack = schedCodexThread(out.stream);
      out.add(utf8.encode('progress\n{"type":"thread.star'));
      out.add(utf8.encode('ted","thread_id":"a-b"}\n'));
      expect(await ack, 'a-b');
      out.addError(const SocketException('disconnected'));
      await out.close();
      expect(
        await schedCodexThread(
          Stream<List<int>>.value(utf8.encode('{"type":"error"}')),
        ),
        isNull,
      );
    },
  );

  test(
    'coding sessions of either provider spare machines and never publish CI',
    () {
      final String workers = '${tmp.path}/workers.local.json';
      const String desk = 'd20261226x0123abcd';
      final Map<String, Object?> base = <String, Object?>{
        'machines': 3,
        'desk': desk,
        // Even an inconsistent config cannot give the session owner powers.
        'sparing': false,
        'countForCi': true,
      };
      final File claude = File(schedCloudConfigPath(workers));
      claude.writeAsStringSync(
        jsonEncode(<String, Object?>{
          ...base,
          'box': 'https://github.com/me/sessions.git',
          'fireUrl': 'https://api.anthropic.com/v1/routines/a/fire',
          'tokenFile': File('${tmp.path}/token').absolute.path,
        }),
      );
      final File codex = File(schedCodexConfigPath(workers));
      final Map<String, Object?> config = <String, Object?>{
        ...base,
        'box': 'https://github.com/me/other.git',
        'env': 'WORKSPACE~asenvcfg_EXAMPLE',
      };
      codex.writeAsStringSync(jsonEncode(config));
      expect(
        schedCloudPools(
          workers,
        ).map((CloudPool p) => (p.desk, p.sparing, p.countForCi)),
        <(String, bool, bool)>[(desk, true, false), (desk, true, false)],
      );
      expect(schedCloudAssistNodeNames(workers), isEmpty);
      for (final Map<String, Object?> bad in <Map<String, Object?>>[
        <String, Object?>{'desk': '../desk'},
        <String, Object?>{'sparing': '1'},
        <String, Object?>{'countForCi': 1},
        <String, Object?>{'box': 'https://github.com/me/sessions.git'},
      ]) {
        codex.writeAsStringSync(
          jsonEncode(<String, Object?>{...config, ...bad}),
        );
        final List<String> errors = <String>[];
        expect(
          schedCloudPools(workers, bad: errors.add).single.provider,
          SchedCloudProvider.claude,
        );
        expect(errors, hasLength(1));
      }
      claude.deleteSync();
      codex.writeAsStringSync(jsonEncode(config));
      expect(schedCloudPools(workers).single.desk, desk);
      expect(schedCloudAssistNodeNames(workers), isEmpty);
    },
  );

  test('Codex: what npm puts on the PATH of Windows is resolved to its '
      'binary; an .exe there comes first', () {
    final Directory npm = Directory('${tmp.path}/npm')..createSync();
    final Directory own = Directory('${tmp.path}/own')..createSync();
    String? cli() => schedCodexCli(
      environment: <String, String>{
        'PATH': '${tmp.path}/none;;"${npm.path}";${own.path}',
      },
      windows: true,
    );
    for (final String script in <String>['codex', 'codex.cmd', 'codex.ps1']) {
      File('${npm.path}/$script').writeAsStringSync('');
    }
    expect(cli(), isNull, reason: '脚本不能直接起');
    final File exe = File('${own.path}/codex.exe')..writeAsStringSync('');
    expect(File(cli()!).absolute.path, exe.absolute.path);
    for (final String platform in <String>[
      // Hoisted beside the package, then inside it (npm install -g).
      'codex-win32-arm64/vendor/aarch64-pc-windows-msvc',
      'codex/node_modules/@openai/codex-win32-x64/vendor/'
          'x86_64-pc-windows-msvc',
    ]) {
      final File binary = File(
        '${npm.path}/node_modules/@openai/$platform/bin/codex.exe',
      )..createSync(recursive: true);
      expect(cli(), binary.path, reason: 'PATH 上在前的先用');
    }
    expect(schedCodexCli(windows: false), 'codex');
  });

  test('坏的云端配置只丢云端节点，ssh 节点照常', () {
    final File workers = File('${tmp.path}/workers.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'workers': <Object?>[
            <String, Object?>{
              'name': 'mac',
              'kind': 'ssh-trusted',
              'os': 'macos',
              'host': 'me@mac',
            },
          ],
        }),
      );
    final File cloud = File(schedCloudConfigPath(workers.path));
    final Map<String, Object?> good = <String, Object?>{
      'machines': 1,
      'box': 'https://example.invalid/box.git',
      'fireUrl':
          'https://api.anthropic.com/v1/claude_code/routines/trig_1/fire',
      'tokenFile': File('${tmp.path}/token').absolute.path,
    };
    final Directory state = Directory('${tmp.path}/sched')..createSync();
    final SchedDaemon daemon = SchedDaemon(
      stateDir: state.absolute,
      heavyDir: tmp.absolute,
      resources: const SchedResources(slotScript: ''),
      localSlots: 1,
    );
    List<String> names() => <String>[
      for (final SchedRemoteEntry r in daemon.remotes(workers.absolute.path))
        r.name,
    ];

    cloud.writeAsStringSync(jsonEncode(good));
    expect(names(), <String>['mac', CloudSchedRemote.nodeName(1)]);

    final File codex = File(schedCodexConfigPath(workers.path));
    final Map<String, Object?> cfg = <String, Object?>{
      'machines': 1,
      'box': 'https://github.com/example/ci.git',
      'env': 'workspace~asenvcfg_demo',
    };
    codex.writeAsStringSync('{');
    expect(names(), <String>['mac', 'cloud-1']);
    for (final Map<String, Object?> invalid in <Map<String, Object?>>[
      <String, Object?>{...cfg, 'env': '--help'},
      <String, Object?>{...cfg, 'machines': 0},
      <String, Object?>{
        ...cfg,
        'box': 'https://github.com/example/fushi-cloud-box.git',
      },
      <String, Object?>{...cfg, 'countForCi': 1},
    ]) {
      codex.writeAsStringSync(jsonEncode(invalid));
      expect(names(), <String>['mac', 'cloud-1']);
    }
    codex.writeAsStringSync(jsonEncode(cfg));
    expect(names(), <String>['mac', 'cloud-1', 'codex-1']);
    expect(schedCloudAssistNodeNames(workers.path), <String>[
      'cloud-1',
      'codex-1',
    ]);
    expect(daemon.remotes(workers.absolute.path).last.make().name, 'codex-1');
    cloud.writeAsStringSync('{');
    expect(names(), <String>['mac', 'codex-1']);
    cloud.writeAsStringSync(
      jsonEncode(<String, Object?>{
        ...good,
        'box': 'git@github.com:Example/CI.git',
      }),
    );
    expect(names(), <String>['mac', 'cloud-1']);
    cloud.writeAsStringSync(jsonEncode(good));
    codex.writeAsStringSync(
      jsonEncode(<String, Object?>{...cfg, 'countForCi': false}),
    );
    expect(schedCloudAssistNodeNames(workers.path), <String>['cloud-1']);
    codex.deleteSync();
    // Which changes leave the nodes there are alone (BUG-6427).
    List<String> specs() => <String>[
      for (final SchedRemoteEntry r in daemon.remotes(workers.absolute.path))
        r.spec,
    ];
    final List<String> before = specs();
    cloud.writeAsStringSync(
      jsonEncode(<String, Object?>{
        ...good,
        'machines': 2,
        'countForCi': false,
      }),
    );
    expect(specs(), <String>[...before, before.last]);
    for (final MapEntry<String, String> other in <String, String>{
      'box': 'https://example.invalid/other.git',
      'fireUrl':
          'https://api.anthropic.com/v1/claude_code/routines/trig_2/fire',
      'tokenFile': File('${tmp.path}/token2').absolute.path,
    }.entries) {
      cloud.writeAsStringSync(
        jsonEncode(<String, Object?>{...good, other.key: other.value}),
      );
      expect(specs().first, before.first, reason: other.key);
      // The mailbox owns a worker. Updating the routine used for its
      // successor must not stop the working machine.
      expect(
        specs().last,
        other.key == 'box' ? isNot(before.last) : before.last,
        reason: other.key,
      );
    }
    cloud.writeAsStringSync(jsonEncode(good));
    for (final List<int> bad in <List<int>>[
      utf8.encode('{"machines": 1,'),
      utf8.encode('[]'),
      utf8.encode(
        jsonEncode(<String, Object?>{
          ...good,
          'machines': kCloudMachinesMost + 1,
        }),
      ),
      utf8.encode(
        jsonEncode(<String, Object?>{...good, 'fireUrl': 'http://x/fire'}),
      ),
      utf8.encode(jsonEncode(<String, Object?>{...good, 'tokenFile': 'token'})),
      <int>[0xff, 0xfe, 0x00],
    ]) {
      cloud.writeAsBytesSync(bad);
      expect(names(), <String>['mac'], reason: '$bad');
      String? why;
      expect(
        SchedCloudConfig.usableBeside(workers.path, bad: (String w) => why = w),
        isNull,
      );
      expect(why, contains(kSchedCloudConfigName));
    }
  });

  group('可能写成提交状态的活不上云', () {
    const SchedNode cloud = SchedNode(
      name: 'cloud-1',
      platform: DistPlatform.linux,
      capabilities: <String>{},
      slots: 1,
      flutterVersion: '1.0.0',
      cloud: true,
    );
    SchedJob job({
      required bool cloudOk,
      bool assistHosted = false,
      int weightMs = 60000,
      Set<DistPlatform>? platforms,
    }) => SchedJob(
      id: 's/j',
      session: 's',
      kind: SchedJobKind.test,
      submittedUs: 0,
      pending: <SchedUnit>[
        for (int i = 0; i < 2; i++)
          SchedUnit(
            id: i,
            path: 'test/a${i}_test.dart',
            weightMs: weightMs,
            platforms: platforms,
          ),
      ],
      remoteAllowed: true,
      assistHosted: assistHosted,
      cloudOk: cloudOk,
      memMb: 1000,
      capMb: 1000,
      flutterVersion: '1.0.0',
    );

    test('没说可以的活不去，也不为它叫机器', () {
      const List<SchedNode> nodes = <SchedNode>[cloud];
      expect(schedFeasibleNodes(job(cloudOk: true), nodes), <String>{
        'cloud-1',
      });
      expect(schedFeasibleNodes(job(cloudOk: false), nodes), isEmpty);
      expect(
        schedWaitingFor(cloud, <SchedJob>[
          job(cloudOk: true),
          job(cloudOk: false),
        ]),
        const Duration(minutes: 2),
      );
    });

    group('云端能跑的不占本机', () {
      SchedNode cloudNode({bool healthy = true, bool coming = false}) =>
          SchedNode(
            name: 'cloud-1',
            platform: DistPlatform.linux,
            capabilities: const <String>{},
            slots: 1,
            flutterVersion: '1.0.0',
            cloud: true,
            healthy: healthy,
            coming: coming,
          );
      const SchedNode here = SchedNode(
        name: kSchedLocalNode,
        platform: DistPlatform.windows,
        capabilities: <String>{},
        slots: 3,
        flutterVersion: '1.0.0',
        speed: 0.01,
      );
      Set<String> at(SchedJob j, {bool up = true, bool coming = false}) =>
          <String>{
            for (final SchedPlacement p in schedPlace(
              SchedWorld(
                nowUs: 0,
                nodes: <SchedNode>[
                  here,
                  cloudNode(healthy: up, coming: coming),
                ],
                jobs: <SchedJob>[j],
                running: const <SchedRunning>[],
              ),
            ))
              p.node,
          };

      test('机器在：再快的本机空槽也不拿；没来：照旧在本机', () {
        expect(at(job(cloudOk: true)), <String>{'cloud-1'});
        expect(at(job(cloudOk: true), up: false), <String>{kSchedLocalNode});
      });

      test('机器正在来：长的等它，短的先在本机跑', () {
        final SchedJob long = job(
          cloudOk: true,
          weightMs: kSchedCloudWaitMs ~/ 2,
        );
        expect(at(long, up: false, coming: true), isEmpty);
        expect(at(long, up: false), <String>{kSchedLocalNode});
        expect(at(job(cloudOk: true), up: false, coming: true), <String>{
          kSchedLocalNode,
        });
        expect(
          at(
            job(
              cloudOk: true,
              weightMs: kSchedCloudWaitMs,
              platforms: <DistPlatform>{DistPlatform.windows},
            ),
            up: false,
            coming: true,
          ),
          <String>{kSchedLocalNode},
        );
      });

      test('按目录拆开的 analyze 让给云端；整仓的装不下，不去也不等；只查几个文件的看价钱', () {
        SchedJob analyze(
          String scope, {
          bool cloudOk = true,
          bool trees = false,
        }) => SchedJob(
          id: 's/a',
          session: 's',
          kind: SchedJobKind.analyze,
          submittedUs: 0,
          pending: const <SchedUnit>[
            SchedUnit(id: 0, path: 'analyze', weightMs: 60000),
          ],
          remoteAllowed: true,
          cloudOk: cloudOk,
          memMb: 1000,
          capMb: 1000,
          memScope: scope,
          analyzesTrees: trees,
          flutterVersion: '1.0.0',
        );
        const String scope = '$kDistAppPackage:0123abcd';
        final SchedJob part = analyze(scope, trees: true);
        expect(at(part), <String>{'cloud-1'});
        expect(at(part, up: false, coming: true), isEmpty);
        expect(at(part, up: false), <String>{kSchedLocalNode});
        expect(at(analyze(scope, trees: true, cloudOk: false)), <String>{
          kSchedLocalNode,
        });
        final SchedJob whole = analyze(kDistAppPackage);
        expect(at(whole), <String>{kSchedLocalNode});
        expect(at(whole, up: false, coming: true), <String>{kSchedLocalNode});
        expect(schedFeasibleNodes(whole, <SchedNode>[cloudNode()]), isEmpty);
        expect(at(analyze(scope)), <String>{kSchedLocalNode});
      });

      test('很短的活、云端跑不了的活、没说可以上云的活仍在本机', () {
        expect(
          at(job(cloudOk: true, weightMs: kSchedCloudSpareMs ~/ 2)),
          contains(kSchedLocalNode),
        );
        expect(
          at(
            job(cloudOk: true, platforms: <DistPlatform>{DistPlatform.windows}),
          ),
          <String>{kSchedLocalNode},
        );
        expect(at(job(cloudOk: false)), <String>{kSchedLocalNode});
      });

      test('云端环境会跑错的文件不派给云端，也不拖累整片', () {
        for (final String path in kSchedCloudUnfit.keys) {
          expect(File(path).existsSync(), isTrue, reason: '$path 已不在');
        }
        final SchedJob unfit = SchedJob(
          id: 's/u',
          session: 's',
          kind: SchedJobKind.test,
          submittedUs: 0,
          pending: <SchedUnit>[
            SchedUnit(
              id: 0,
              path: kSchedCloudUnfit.keys.first,
              weightMs: 60000,
            ),
          ],
          remoteAllowed: true,
          assistHosted: true,
          cloudOk: true,
          memMb: 1000,
          capMb: 1000,
          flutterVersion: '1.0.0',
        );
        expect(at(unfit), <String>{kSchedLocalNode});
      });

      test('替 GitHub 跑的分片：机器没来就等，不拿本机顶', () {
        final SchedJob unit = job(
          cloudOk: true,
          assistHosted: true,
          weightMs: 1000,
        );
        expect(at(unit), <String>{'cloud-1'});
        expect(at(unit, up: false), isEmpty);
        expect(
          at(
            job(
              cloudOk: true,
              assistHosted: true,
              platforms: <DistPlatform>{DistPlatform.windows},
            ),
            up: false,
          ),
          <String>{kSchedLocalNode},
          reason: '只有本机能跑的几个仍在本机',
        );
      });
    });

    test('本地门只有自己点名、结果要核对的那几次说可以', () {
      expect(
        schedPurpose(
          'dist_test',
          gateChildEnvironment(<String, String>{kSchedNoCloudEnv: ''}),
        ),
        'dist_test$kSchedCloudPurposeSuffix',
      );
      final String gate = File('tool/local_gate.dart').readAsStringSync();
      // The tests, and the analyze in parts. A merge base's run (it excuses a
      // red), a second run and the analyze as a whole never say so.
      expect(
        RegExp(
          r'\bcloud: \w+',
        ).allMatches(gate).map((Match m) => m[0]).toList(),
        <String>['cloud: onCloud', 'cloud: onCloud'],
      );
    });

    test('替 GitHub 跑的分片说可以，本地门跑的其余一切默认都不说', () {
      expect(
        schedPurpose('dist_test', const <String, String>{}),
        endsWith(kSchedCloudPurposeSuffix),
      );
      expect(
        schedPurpose('dist_test', gateChildEnvironment(null)),
        'dist_test',
      );
      expect(
        schedPurpose(
          'dist_test',
          gateChildEnvironment(<String, String>{'A': 'b'}),
        ),
        'dist_test',
      );
      expect(
        schedPurpose(kSchedAssistPurpose, const <String, String>{}),
        kSchedAssistPurpose,
        reason: '主人没开，或旧检出',
      );
      final String unit = schedPurpose(
        kSchedAssistPurpose,
        gateChildEnvironment(<String, String>{kSchedAssistCloudEnv: '1'}),
      );
      expect(unit, '$kSchedAssistPurpose$kSchedCloudPurposeSuffix');
      expect(schedAssists(unit), isTrue);
      expect(schedAssists(kSchedAssistPurpose), isTrue);
      expect(schedAssists('dist_test$kSchedCloudPurposeSuffix'), isFalse);
      expect(
        schedPurpose(
          'dist_test',
          gateChildEnvironment(<String, String>{kSchedAssistCloudEnv: '1'}),
        ),
        'dist_test',
      );
    });
  });
}

/// The node behind a cloud machine that is there.
class _Machine implements SchedRemote {
  int readied = 0;
  Future<void> Function()? prepare;

  @override
  Future<void> ready(
    int slot,
    SchedSnapshot snapshot, {
    required void Function(String line) log,
  }) async {
    readied++;
    await prepare?.call();
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Simulates a user revoking consent after a local commit is ready,
/// before the Git process for the guest push has even started.
class _RevokeAtCommit extends CloudBox {
  _RevokeAtCommit({
    required super.repo,
    required super.remote,
    required super.scratch,
    required this.revoke,
  });
  final void Function() revoke;

  @override
  Future<String> git(
    List<String> args, {
    String? input,
    String? index,
    String? at,
    Duration? within,
    bool offline = false,
    Future<void>? stop,
    void Function()? heard,
  }) async {
    final String result = await super.git(
      args,
      input: input,
      index: index,
      at: at,
      within: within,
      offline: offline,
      stop: stop,
      heard: heard,
    );
    if (args.first == 'commit-tree' &&
        input?.trim() == cloudBranch(1, CloudLeg.guest)) {
      revoke();
    }
    return result;
  }
}

/// The scheduler can read the mailbox, but cannot post work or an offer.
class _RejectRequestsBox extends CloudBox {
  _RejectRequestsBox({
    required super.repo,
    required super.remote,
    required super.scratch,
  });

  @override
  Future<void> publish(
    String branch,
    Map<String, String> files, {
    String? expect,
  }) async {
    final CloudIn? request = CloudIn.decode(
      await read(files[kCloudStateFile]!),
    );
    if (request != null && (request.wake != null || request.calls.isNotEmpty)) {
      throw CloudBoxError('inbox refused');
    }
    await super.publish(branch, files, expect: expect);
  }
}

/// A missing mailbox should not depend on how a host git wrapper retries.
class _UnavailableBox extends CloudBox {
  _UnavailableBox({
    required super.repo,
    required super.remote,
    required super.scratch,
  });
  @override
  Future<Map<String, String>> tips() async =>
      throw CloudBoxError('unreachable');
}

class _FirstStartFails extends StepProcesses {
  bool first = true;
  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool shellOnWindows = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async {
    if (first) {
      first = false;
      throw ProcessException(executable, arguments, 'synthetic spawn failure');
    }
    return super.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: includeParentEnvironment,
      shellOnWindows: shellOnWindows,
      mode: mode,
    );
  }
}

/// Only the first step's input is unreadable. The command and the rest of
/// the mailbox are intact.
class _BadInputBox extends CloudBox {
  _BadInputBox({
    required super.repo,
    required super.remote,
    required super.scratch,
  });

  @override
  Future<String> read(String blob) async {
    final String text = await super.read(blob);
    if (text == 'unreadable') throw CloudBoxError('stdin unavailable');
    return text;
  }
}

/// The first read claims the slot. Every poll after that fails, while
/// publishing still works, until a heartbeat went out all the same; then the
/// mailbox can be read again, as the machine leaves only once it could. The
/// final closed message is not a heartbeat.
class _ReadFailureBox extends CloudBox {
  _ReadFailureBox({
    required super.repo,
    required super.remote,
    required super.scratch,
  });
  bool claimed = false;
  bool sentWhileOffline = false;
  @override
  Future<Map<String, String>> tips() async {
    if (claimed && !sentWhileOffline) {
      throw CloudBoxError('ls-remote timed out');
    }
    return super.tips();
  }

  @override
  Future<void> publish(
    String branch,
    Map<String, String> files, {
    String? expect,
  }) async {
    await super.publish(branch, files, expect: expect);
    final CloudOut? out = CloudOut.decode(await read(files[kCloudStateFile]!));
    if (claimed && out != null && !out.closed && out.hello.isNotEmpty) {
      sentWhileOffline = true;
    }
    claimed = true;
  }
}

/// 用可控的信箱读取完成信号走真实的 wanted 流程，不在虚拟时钟内跑 Git。
class _WakeLink extends CloudLink {
  _WakeLink({required super.machine, required super.box});

  final Completer<void> ready = Completer<void>();
  int reads = 0;

  @override
  Future<void> look() {
    reads++;
    return ready.future;
  }

  @override
  Future<void> offer() async {}
}
