// The cloud machine's end (tool/cloud_worker.dart), which needs bash and
// /proc: a real CloudWorker in this process, with a home of its own, and the
// scheduler's end (sched_remote_cloud.dart CloudLink) at a real mailbox. A
// file of its own, so that it is always sent to a Linux machine: as a group of
// sched_cloud_test.dart it was skipped wherever that ran on another. The rest
// is there.
@TestOn('linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/cloud_worker.dart';
import '../../tool/sched/sched_cloud_box.dart';
import '../../tool/sched/sched_remote_cloud.dart';
import '../../tool/test_flow/step_processes.dart';
import '../helpers/real_until.dart';

/// Keys as worker_cache.sh takes them.
final String _k1 = '1' * 40;
final String _k2 = '2' * 40;
final String _k3 = '3' * 64;

/// 每条都真起一台 CloudWorker（一台十几秒），合在一个文件里要四分半，分四份好派给不同机器。
enum CloudWorkerPart {
  /// 一台机器从叫来到收工：接活、回结果、收快照。
  steps,

  /// 编好的原生库在各台之间怎么传。
  native,

  /// 别种机器编的库，和闲够了要不要走。
  foreign,

  /// 几台调度器共用一个信箱。
  shared,
}

/// 一台机器从叫来到收工：接活、回结果、收快照。
void main() => schedCloudWorkerTests(CloudWorkerPart.steps);

void schedCloudWorkerTests(CloudWorkerPart part) {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('sched_cloud_worker'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A git just ended still holds a file (Windows).
    }
  });

  String git(List<String> args, {String? at}) {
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
      git(<String>['init', '--quiet', '--bare', path]);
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
      box: end(name),
      poll: const Duration(milliseconds: 100),
      gone: gone,
      desk: desk,
      clock: clock,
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
    String? diskOf,
    Map<String, String> environment = const <String, String>{},
  }) {
    final String home = '${tmp.path}/home-${diskOf ?? name}';
    if (diskOf == null) Directory(home).createSync();
    final String checkout = '${tmp.path}/box-$name';
    git(<String>['clone', '--quiet', mailbox(), checkout]);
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
      retryAfter: const Duration(milliseconds: 100),
      environment: environment,
      log: said.add,
    );
    addTearDown(w.stop);
    return w;
  }

  String disk(CloudWorker w) =>
      '${w.home}/fushi-dist/'
      '${File('${w.home}/.fushi-cloud-boot').readAsStringSync().trim()}'
      '/.git/fushi-dist';

  /// [set] compiled on [w], as worker_cache.sh `native` leaves it.
  void lib(CloudWorker w, String set) {
    File('${disk(w)}/native/$set/lib.so')
      ..createSync(recursive: true)
      ..writeAsStringSync(set);
    File('${disk(w)}/native-built/$set').createSync(recursive: true);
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

  if (part == CloudWorkerPart.steps) {
    test('a failed poll does not suppress the pending ready heartbeat', () async {
      final CloudLink l = link();
      await l.offer();
      // Probing this machine's real toolchain (compilers, JDK, Gradle, SDKs) can
      // take longer than the test may; what it finds does not matter here.
      final Directory tools = Directory('${tmp.path}/probe')..createSync();
      File(
        '${tools.path}/worker_slot.sh',
      ).writeAsStringSync('echo exes=python3\n');
      File('${tools.path}/worker_prepare.sh').writeAsStringSync('true\n');
      final CloudWorker w = worker(
        'failed-read',
        scripts: tools.path,
        useBox: (String checkout) =>
            _ReadFailureBox(repo: checkout, remote: 'origin', scratch: tmp),
        idle: const Duration(seconds: 1),
      );
      final Future<bool> served = w.serve();
      expect(await served, isTrue);
      final _ReadFailureBox box = w.box as _ReadFailureBox;
      expect(box.sentWhileOffline, isTrue);
    });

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
      timeout: const Timeout(Duration(minutes: 2)),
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
      git(<String>['init', '--quiet', repo]);
      git(<String>['config', 'user.name', 't'], at: repo);
      git(<String>['config', 'user.email', 't@localhost'], at: repo);
      File('$repo/a.txt').writeAsStringSync('一');
      git(<String>['add', '.'], at: repo);
      git(<String>['commit', '--quiet', '-m', '甲'], at: repo);
      File('$repo/a.txt').writeAsStringSync('二');
      git(<String>['commit', '--quiet', '-am', '乙'], at: repo);
      final String head = git(<String>['rev-parse', 'HEAD'], at: repo);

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
  }

  if (part == CloudWorkerPart.native) {
    test('各台编好的原生库合在一起：不盖掉别人的，后编好的也传到已经开着的机器', () async {
      late final CloudWorker a;
      Set<String> there() => git(<String>[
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
      lib(a, 'dict/$_k1');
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
      lib(b, 'dict/$_k2');
      final File reached = File(
        '${a.home}/fushi-native/.git/fushi-dist/native/dict/$_k2/lib.so',
      );
      await until(
        '第二台编的没传到第一台',
        () =>
            there().length == 2 &&
            reached.existsSync() &&
            reached.readAsStringSync().isNotEmpty,
      );
      expect(there(), <String>{'dict/$_k1/lib.so', 'dict/$_k2/lib.so'});
      expect(reached.readAsStringSync(), 'dict/$_k2');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('还在干活就把编好的库交上去，也在干活的另一台马上拿到；'
        '没拷完的不交，工具链不同、加载不了的不拿（BUG-6448）', () async {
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
      final String marks = native.replaceFirst('/native/', '/native-built/');
      final Future<Object?> building = call(
        la,
        'mkdir -p $native/$_k1 $native/.tmp-$_k2 $marks && '
        'echo one > $native/$_k1/lib.so && '
        'echo half > $native/.tmp-$_k2/lib.so && : > $marks/$_k1 && sleep 100',
      );
      final String peer = at(b, 'dict/$_k1').path;
      final got = await call(
        lb,
        'for i in \$(seq 60); do [ ! -s $peer ] || { cat $peer; exit 0; }; '
        'sleep 1; done; exit 1',
      );
      expect((got.code, got.out), (0, 'one\n'), reason: said.join('\n'));
      expect(
        git(<String>[
          'ls-tree',
          '-r',
          '--name-only',
          a.nativeBranch,
        ], at: mailbox()),
        'dict/$_k1/lib.so',
      );
      expect(at(other, 'dict/$_k1').existsSync(), isFalse);
      unawaited(building.then((_) {}, onError: (Object _) {}));
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  if (part == CloudWorkerPart.foreign) {
    test('别种机器编的库：加载得了的直接用，加载不了的、不成样子的不拿，'
        '里面的东西不当程序跑；分支没了、进程重启了，也不当成自己编的再交一遍'
        '（BUG-6902）', () async {
      final File real = <String>[
        '/lib/x86_64-linux-gnu/libm.so.6',
        '/lib/aarch64-linux-gnu/libm.so.6',
        '/lib64/libm.so.6',
        '/usr/lib/libm.so.6',
      ].map(File.new).firstWhere((File f) => f.existsSync());
      final String branch = cloudNativeMirror(
        'claude',
        cloudNativeBranch('0123456789abcdef'),
      );
      final String theirs = '${tmp.path}/theirs';
      git(<String>['init', '--quiet', theirs]);
      for (final String set in <String>[
        'dict/$_k1',
        'dict/$_k2',
        'fsrs/$_k1',
        'ctypes',
      ]) {
        Directory('$theirs/$set').createSync(recursive: true);
      }
      final List<int> bytes = real.readAsBytesSync();
      File('$theirs/dict/$_k1/lib.so').writeAsBytesSync(bytes);
      File('$theirs/dict/$_k2/a.so').writeAsBytesSync(bytes);
      File('$theirs/dict/$_k2/b.so').writeAsStringSync('no library');
      File('$theirs/fsrs/$_k1/lib.so').writeAsStringSync('no library');
      // A module Python would take from the directory it runs in.
      final File ran = File('${tmp.path}/ran');
      for (final String module in <String>[
        'ctypes.py',
        'ctypes/__init__.py',
        'dict/$_k1/ctypes.py',
      ]) {
        File('$theirs/$module').writeAsStringSync("open('${ran.path}', 'w')");
      }
      git(<String>['add', '--force', '.'], at: theirs);
      git(<String>[
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@localhost',
        'commit',
        '--quiet',
        '--no-verify',
        '-m',
        'x',
      ], at: theirs);
      git(<String>[
        'push',
        '--quiet',
        '--no-verify',
        mailbox(),
        'HEAD:refs/heads/$branch',
      ], at: theirs);

      final CloudLink l = link();
      await l.offer();
      final CloudWorker w = worker('a');
      final Future<bool> served = w.serve();
      await up(l);
      final String peer = '${w.home}/fushi-native/.git/fushi-dist/native';
      final File good = File('$peer/dict/$_k1/lib.so');
      expect(good.readAsBytesSync(), bytes);
      expect(Directory('$peer/dict/$_k2').existsSync(), isFalse);
      expect(Directory('$peer/fsrs').existsSync(), isFalse);
      expect(Directory('$peer/ctypes').existsSync(), isFalse);
      expect(ran.existsSync(), isFalse);
      expect(
        said,
        contains('$branch: 2 name(s) that are no library set, left alone'),
      );

      // The checkout took it (no mark: it was not compiled there), and then the
      // branch it came from is gone.
      File('${disk(w)}/native/dict/$_k1/lib.so')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      git(<String>['update-ref', '-d', 'refs/heads/$branch'], at: mailbox());
      await untilReal(() => !good.existsSync(), what: '分支没了，机器没看到');
      Set<String> left() {
        final ProcessResult r = Process.runSync('git', <String>[
          'ls-tree',
          '-r',
          '--name-only',
          w.nativeBranch,
        ], workingDirectory: mailbox());
        return r.exitCode != 0
            ? <String>{}
            : '${r.stdout}'.trim().split('\n').toSet();
      }

      lib(w, 'dict/$_k2');
      await untilReal(() => left().isNotEmpty, what: '自己编的没交上去');
      expect(left(), <String>{'dict/$_k2/lib.so'});

      // Another process on the same disk.
      expect(await served, isTrue);
      await l.offer();
      final CloudWorker again = worker('a2', diskOf: 'a');
      unawaited(again.serve());
      await up(l);
      lib(again, 'dict/$_k3');
      await untilReal(() => left().length > 1, what: '重启后编的没交上去');
      expect(left(), <String>{'dict/$_k2/lib.so', 'dict/$_k3/lib.so'});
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
  }

  if (part == CloudWorkerPart.shared) {
    group('几台调度器共用一个信箱', () {
      const String desk = 'd20261225x0123abcd';

      test('一方叫来的机器大家都用，各干各的活，互不覆盖（BUG-7018）', () async {
        final CloudLink pc = link();
        final CloudLink session = link(name: 'session', desk: desk);
        expect(await pc.offer(), isTrue);
        expect(await session.offer(), isFalse);
        final Future<bool> served = worker(
          'a',
          idle: const Duration(minutes: 1),
        ).serve();
        await Future.wait(<Future<void>>[up(pc), up(session)]);
        expect(pc.up!.boot, session.up!.boot);
        // A second one that came all the same finds no place to take.
        expect(await worker('b').serve(), isFalse);
        final List<({int code, String out, String err})> got =
            await Future.wait(<Future<({int code, String out, String err})>>[
              call(pc, 'echo pc; exit 3'),
              call(session, 'echo session; exit 4'),
            ]);
        expect(got.map((r) => (r.code, r.out)), <(int, String)>[
          (3, 'pc\n'),
          (4, 'session\n'),
        ]);
        // One gives its step up: the other's goes on.
        final Process mine = await pc.start('ssh', <String>['c', 'sleep 60']);
        await mine.stdin.close();
        final Future<({int code, String out, String err})> theirs = call(
          session,
          'sleep 3; echo whole',
        );
        while (session.up!.exits.values.where((int? e) => e == null).length <
            2) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await session.look();
        }
        await pc.end(mine);
        expect((await theirs).out, 'whole\n');
        // Given work, a machine stays for more ([kCloudStay]).
        unawaited(served);
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('机器归谁看检出锁：没抢到的一方不算在用，放掉就谁都能用（BUG-7024）', () async {
        final CloudLink pc = link();
        final CloudLink session = link(name: 'session', desk: desk);
        await pc.offer();
        final CloudWorker w = worker('a', idle: const Duration(minutes: 1));
        final Future<bool> served = w.serve();
        await Future.wait(<Future<void>>[up(pc), up(session)]);
        final String checkout = Directory(disk(w)).parent.parent.path;
        if (!Directory('$checkout/.git').existsSync()) {
          git(<String>['init', '--quiet', checkout]);
        }
        Future<int> slot(CloudLink l, String verb, String tenure) async =>
            (await call(
              l,
              'bash ${Directory.current.path}/tool/dist_test/worker_slot.sh '
              '$verb $checkout $tenure 0 ${verb == 'take' ? 'handover' : ''}',
            )).code;
        Future<List<String?>> seen() async {
          // What it says once every call here is over.
          final int beat = pc.up!.beat;
          do {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            await pc.look();
            await session.look();
          } while (pc.up!.beat < beat + 2 || session.up!.beat < beat + 2);
          return <String?>[pc.usedElsewhere, session.usedElsewhere];
        }

        expect(await slot(pc, 'take', '20261231-120000-aaaa'), 0);
        expect(await seen(), <Object?>[null, contains('owner')]);
        expect(await slot(session, 'take', '20261231-120000-bbbb'), 75);
        expect(await seen(), <Object?>[null, contains('owner')]);
        expect(await slot(pc, 'drop', '20261231-120000-aaaa'), 0);
        expect(await seen(), <String?>[null, null]);
        expect(await slot(session, 'take', '20261231-120000-bbbb'), 0);
        expect(await seen(), <Object?>[contains(desk), null]);
        unawaited(served);
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('没了的调度器留在收件箱里的旧步骤，新来的机器不跑（BUG-7018）', () async {
        final CloudBox gone = end('gone');
        final String id = schedCloudId();
        final File ran = File('${tmp.path}/ran');
        await gone.publish(
          cloudBranch(1, CloudLeg.inbox, desk: 'd20261224x89abcdef'),
          <String, String>{
            kCloudStateFile: await gone.store(
              CloudIn(calls: <String>[id], boot: schedCloudId()).encode(),
            ),
            '$id/cmd': await gone.store('touch ${ran.path}'),
            '$id/stdin': await gone.store(''),
          },
        );
        final CloudLink l = link();
        await l.offer();
        final Future<bool> served = worker('a').serve();
        await up(l);
        expect((await call(l, 'echo ok')).out, 'ok\n');
        expect(ran.existsSync(), isFalse);
        unawaited(served);
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('还是旧代码的会话照旧有自己的机器（BUG-7018）', () async {
        final CloudBox old = end('old');
        const String wake = '0123456789abcdef';
        await old.publish(
          cloudBranch(1, CloudLeg.inbox, desk: desk),
          <String, String>{
            kCloudStateFile: await old.store(
              CloudIn(
                wake: wake,
                wakeAtMs: DateTime.now().millisecondsSinceEpoch,
                pooled: false,
              ).encode(),
            ),
          },
        );
        expect(await worker('a').serve(), isTrue);
        final Map<String, String> tips = await old.tips();
        expect(tips[cloudBranch(1, CloudLeg.outbox, desk: desk)], isNotNull);
        expect(tips[cloudBranch(1, CloudLeg.outbox)], isNull);
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('等得最久的先有机器', () async {
        final DateTime now = DateTime.now();
        final CloudLink pc = link();
        // Not at the same place: an old one's own, and the pool's.
        await pc.offer();
        final CloudBox old = end('session');
        await old.publish(
          cloudBranch(1, CloudLeg.inbox, desk: desk),
          <String, String>{
            kCloudStateFile: await old.store(
              CloudIn(
                wake: schedCloudId(),
                wakeAtMs: now
                    .subtract(const Duration(minutes: 2))
                    .millisecondsSinceEpoch,
                pooled: false,
              ).encode(),
            ),
          },
        );
        expect(await worker('a').serve(), isTrue);
        await pc.look();
        expect(pc.up, isNull);
      }, timeout: const Timeout(Duration(minutes: 2)));
    });
  }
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
