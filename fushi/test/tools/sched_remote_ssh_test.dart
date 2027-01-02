// Contract of tool/sched/sched_remote_ssh.dart: a remote node as the
// scheduler daemon drives it, over a fake ssh / git transport (no process
// is started): the lock is taken once per tenure and kept, a snapshot is
// pushed to a slot only once, a warm slot is not prepared again, a lost lock
// is taken again, failures are typed, and a batch's stream, timeout and
// exit codes come back as the daemon needs them.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_batch_logs.dart';
import '../../tool/sched/sched_exes.dart';
import '../../tool/sched/sched_launch.dart'
    show
        SchedResources,
        kSchedResourceFiles,
        schedBundleResources,
        schedSweepBin;
import '../../tool/sched/sched_remote.dart';
import '../../tool/sched/sched_remote_claims.dart';
import '../../tool/sched/sched_remote_ssh.dart';
import '../../tool/sched/sched_work.dart';
import '../helpers/real_until.dart';
import '../../tool/test_flow/dist_plan.dart';
import '../../tool/sched/sched_worker_config.dart';
import '../../tool/sched/sched_worker_scripts.dart';

const String _a = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const String _b = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const String _base = 'cccccccccccccccccccccccccccccccccccccccc';

const SchedSnapshot _snapA = SchedSnapshot(
  repoRoot: '.',
  commit: _a,
  base: _base,
  tree: 't1',
);
const SchedSnapshot _snapB = SchedSnapshot(
  repoRoot: '.',
  commit: _b,
  base: _base,
  tree: 't2',
);

/// The nonce every remote made here sends its batches' exit lines under
/// (DistExitLine, BUG-5974), and the exit line's head with it.
const String _nonce = '0123456789abcdef0123456789abcdef';
const String _exit = '$kDistExitMarker $_nonce';

final RegExp _tenure = RegExp(r'^\d{8}-\d{6}-[0-9a-f]{4}$');

/// worker_slot.sh of this checkout, as the daemon would load it.
final String _slotScript = File(
  'tool/dist_test/worker_slot.sh',
).readAsStringSync().replaceAll('\r\n', '\n');

/// develop's worker files as the daemon would hold them.
final SchedWorkerFiles _files = SchedWorkerFiles(
  version: 'f' * 40,
  files: <String, List<int>>{
    'worker_run.sh': utf8.encode('echo run\n'),
    'worker_prepare.sh': utf8.encode('echo prepare\n'),
  },
);

({SchedWorkerFiles? files, String? why}) _haveFiles() =>
    (files: _files, why: null);

/// One process the code under test started.
class _Call {
  _Call(this.executable, this.args, this.environment);
  final String executable;
  final List<String> args;
  final Map<String, String>? environment;
  String stdin = '';

  bool get isGit => executable == 'git';

  /// The remote command of an ssh call.
  String get remote => args.last;

  /// [remote] without the `exit-line <nonce> ` (DistExitLine) and the
  /// `as <tenure> ` a shim step of a lock taken with handover goes under.
  String get step => remote
      .replaceFirst(RegExp(r'^exit-line \S+ '), '')
      .replaceFirst(RegExp(r'^as \S+ '), '');
}

class _Stdin implements StreamConsumer<List<int>> {
  _Stdin(this.onClose);
  final void Function(String text) onClose;
  final List<int> bytes = <int>[];

  @override
  Future<void> addStream(Stream<List<int>> stream) =>
      stream.forEach(bytes.addAll);

  @override
  Future<void> close() async => onClose(utf8.decode(bytes));
}

class _FakeProcess implements Process {
  _FakeProcess(void Function(String text) onStdin) {
    stdin = IOSink(_Stdin(onStdin));
  }

  final StreamController<List<int>> _out = StreamController<List<int>>();
  final StreamController<List<int>> _err = StreamController<List<int>>();
  final Completer<int> _code = Completer<int>();

  @override
  late final IOSink stdin;

  @override
  Stream<List<int>> get stdout => _out.stream;

  @override
  Stream<List<int>> get stderr => _err.stream;

  @override
  Future<int> get exitCode => _code.future;

  @override
  int get pid => 0;

  void say(String text) => _out.add(utf8.encode(text));
  void complain(String text) => _err.add(utf8.encode(text));

  void exit(int code) {
    if (_code.isCompleted) return;
    if (!holdStdout) unawaited(_out.close());
    unawaited(_err.close());
    _code.complete(code);
  }

  /// Exits with stdout left open (a survivor on the far end holding it).
  bool holdStdout = false;

  bool killed = false;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    exit(-9);
    return true;
  }
}

/// What the fake far end does with one call; null exit = never ends by
/// itself (until killed).
typedef _Reply = ({String out, String err, int? exit});

class _Transport {
  _Transport(this.reply);

  _Reply Function(_Call call) reply;
  final List<_Call> calls = <_Call>[];
  final List<_FakeProcess> live = <_FakeProcess>[];

  /// Batches (`run ...`) whose stdout stays open after they exit.
  bool holdRunStdout = false;

  /// Calls whose remote starts with `verb` do not start (Process.start does
  /// not return) until `gate` completes.
  ({String verb, Future<void> gate})? startHold;

  /// Calls whose remote starts with `verb` do not answer until `gate`
  /// completes.
  ({String verb, Future<void> gate})? replyHold;

  bool _matches(({String verb, Future<void> gate})? hold, _Call call) =>
      hold != null && !call.isGit && call.step.startsWith(hold.verb);

  Future<Process> start(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    String? workingDirectory,
  }) async {
    final _Call call = _Call(executable, arguments, environment);
    calls.add(call);
    if (_matches(startHold, call)) await startHold!.gate;
    final Future<void> answer = _matches(replyHold, call)
        ? replyHold!.gate
        : Future<void>.value();
    late final _FakeProcess p;
    p = _FakeProcess((String input) {
      p.holdStdout =
          holdRunStdout && !call.isGit && call.step.startsWith('run ');
      call.stdin = input;
      final _Reply r = reply(call);
      unawaited(
        answer.then((_) {
          if (r.out.isNotEmpty) p.say(r.out);
          if (r.err.isNotEmpty) p.complain(r.err);
          final int? code = r.exit;
          if (code != null) p.exit(code);
        }),
      );
    });
    live.add(p);
    return p;
  }

  Iterable<_Call> where(String verb) =>
      calls.where((_Call c) => !c.isGit && c.step.startsWith('$verb '));
  Iterable<_Call> get pushes => calls.where((_Call c) => c.isGit);
}

_Reply _ok([String out = '']) => (out: out, err: '', exit: 0);
_Reply _fail(int code, String err, [String out = '']) =>
    (out: out, err: err, exit: code);

/// A worker that does what it is asked.
_Reply _happy(_Call c) {
  if (c.isGit) return _ok();
  final String r = c.step;
  if (r.startsWith('lock ')) return _ok('locked work\n');
  if (r.startsWith('prepare ')) return _ok('prepared\n');
  if (r.startsWith('finish ') || r.startsWith('kill ')) return _ok();
  if (r.startsWith('run ')) return _ok('{"type":"done","success":true}\n');
  return _ok();
}

const DistWorkerConfig _shimConfig = DistWorkerConfig(
  name: 'friend',
  kind: DistWorkerKind.sshShim,
  platform: DistPlatform.linux,
  host: 'u@friend',
  slots: 2,
  concurrency: 4,
);

void main() {
  late _Transport t;
  late SshSchedRemote node;
  // This machine's record of the remote slots (sched_remote_claims.dart),
  // fresh for each test.
  late Directory claimsDir;
  late SchedRemoteClaims claims;
  final List<String> logs = <String>[];
  void log(String line) => logs.add(line);

  SshSchedRemote make(
    DistWorkerConfig config, {
    Duration pushStall = kDistPushStall,
  }) => SshSchedRemote(
    config,
    pushStall: pushStall,
    slotScript: _slotScript,
    workerFiles: _haveFiles,
    claims: claims,
    start: t.start,
    killTree: (Process p) async => p.kill(),
    exitLine: () => DistExitLine(_nonce),
  );

  /// [r] after a hello that says the shim takes `exit-line`.
  Future<void> helloExitLine(SshSchedRemote r) async {
    final _Reply Function(_Call) before = t.reply;
    t.reply = (_Call c) =>
        !c.isGit && c.step == 'hello' ? _ok('exit_line=yes\n') : before(c);
    await r.probe();
    t.reply = before;
  }

  setUp(() {
    logs.clear();
    claimsDir = Directory.systemTemp.createTempSync('sched_claims_');
    claims = SchedRemoteClaims(claimsDir, owner: 'scheduler A');
    t = _Transport(_happy);
    node = make(_shimConfig);
  });

  tearDown(() {
    // A test may leave a slot claimed (a ready without its yieldSlot, a
    // gate never opened): its lock file stays open, and on Windows the
    // directory with it; each test has its own, so nothing carries over.
    try {
      claimsDir.deleteSync(recursive: true);
    } on FileSystemException {
      // Left in the temp directory.
    }
  });

  // Review of #4821: ssh that does not start here (no perl for its process
  // group) is this machine's failure; the node was never asked.
  test(
    'a probe whose ssh cannot start here says so, not unreachable',
    () async {
      const String noPerl =
          'this machine has no perl (none on PATH /usr/bin), which every step '
          'process needs for its process group; install perl';
      final SshSchedRemote here = SshSchedRemote(
        _shimConfig,
        slotScript: _slotScript,
        workerFiles: _haveFiles,
        claims: claims,
        start:
            (
              String executable,
              List<String> arguments, {
              Map<String, String>? environment,
              String? workingDirectory,
            }) async =>
                throw ProcessException(executable, arguments, noPerl, 2),
        killTree: (Process p) async {},
      );
      final SchedProbe p = await here.probe();
      expect(p.localWhy, contains(noPerl));
      expect(
        p.unhealthyWhy,
        startsWith('not reached from here: cannot start '),
      );
      expect(p.unhealthyWhy, contains('has no perl'));
      expect(p.unhealthyWhy, isNot(contains('unreachable')));
      // A node that does not answer still is.
      expect(
        const SchedProbe(reachable: false, why: 'timeout').unhealthyWhy,
        'unreachable: timeout',
      );
    },
  );

  test(
    'the lock is taken once and kept across batches and snapshots',
    () async {
      await node.ready(0, _snapA, log: log);
      expect(t.where('lock'), hasLength(1));
      final String tenure = node.tenureOf(0)!;
      expect(tenure, matches(_tenure));
      expect(t.where('lock').single.step, 'lock 1 $tenure 0 handover');
      expect(node.warmCommit(0), _a);

      // The same snapshot again: warm, nothing goes over the wire.
      final int before = t.calls.length;
      await node.ready(0, _snapA, log: log);
      expect(t.calls.length, before);

      // A batch, then another snapshot: pushed and prepared, not locked again.
      final SchedRemoteResult r = await node.run(
        0,
        const SchedTestWork(package: 'fushi'),
        <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      expect(r.infra, isNull);
      await node.ready(0, _snapB, log: log);
      expect(t.where('lock'), hasLength(1));
      expect(node.tenureOf(0), tenure);
      expect(t.pushes, hasLength(2));
      expect(t.where('prepare').map((_Call c) => c.step), <String>[
        'prepare 1 $_a',
        'prepare 1 $_b',
      ]);
      expect(node.warmCommit(0), _b);
    },
  );

  group(
    'getting ready can be stopped, and waits for no prefetch (BUG-6496)',
    () {
      final Matcher stopped = throwsA(
        isA<SchedRemoteFailure>().having(
          (SchedRemoteFailure f) => f.message,
          'message',
          contains('stopped while it was getting ready'),
        ),
      );
      setUp(
        () => node = make(
          const DistWorkerConfig(
            name: 'friend',
            kind: DistWorkerKind.sshShim,
            platform: DistPlatform.linux,
            host: 'u@friend',
          ),
        ),
      );

      /// Pushes of [commit] never end by themselves.
      void hang(String commit) =>
          t.reply = (_Call c) =>
              c.isGit && c.args.any((String a) => a.startsWith('+$commit:'))
              ? (out: '', err: '', exit: null)
              : _happy(c);
      Future<void> pushing(int n) => untilReal(
        () => t.pushes.length == n,
        what: '${t.pushes.length} push(es), not $n',
      );

      test('a push that makes no progress is told of as stalled, one that '
          'gets there as there', () async {
        node = make(
          const DistWorkerConfig(
            name: 'friend',
            kind: DistWorkerKind.sshShim,
            platform: DistPlatform.linux,
            host: 'u@friend',
          ),
          pushStall: const Duration(milliseconds: 200),
        );
        final List<bool> heard = <bool>[];
        node.onPushed = ({required bool stalled}) => heard.add(stalled);
        hang(_a);
        await node.prefetch(_snapA, log: log);
        expect(heard, <bool>[true]);
        await node.prefetch(_snapB, log: log);
        expect(heard, <bool>[true, false]);
      });

      test('a kill while the snapshot is being pushed ends the push', () async {
        hang(_a);
        final Future<void> ready = node.ready(0, _snapA, log: log);
        final Future<void> ended = expectLater(ready, stopped);
        await pushing(1);
        await node.kill(0);
        await ended;
        await node.yieldSlot(0);
        // The slot is as good as before.
        await node.ready(0, _snapB, log: log);
        expect(node.warmCommit(0), _b);
      });

      test('a kill while it prepares ends the prepare, and the next batch '
          'first ends what is left of it there', () async {
        t.reply = (_Call c) => !c.isGit && c.step.startsWith('prepare ')
            ? (out: '', err: '', exit: null)
            : _happy(c);
        final Future<void> ended = expectLater(
          node.ready(0, _snapA, log: log),
          stopped,
        );
        await untilReal(
          () => t.where('prepare').isNotEmpty,
          what: 'no prepare',
        );
        await node.kill(0);
        await ended;
        await node.yieldSlot(0);
        expect(node.warmCommit(0), isNull);
        t.reply = _happy;
        await node.ready(0, _snapB, log: log);
        expect(t.where('kill'), hasLength(1));
      });

      test(
        'a kill while it waits behind a push of the same snapshot',
        () async {
          hang(_a);
          bool wanted = true;
          final Future<void> prefetch = node.prefetch(
            _snapA,
            log: log,
            wanted: () => wanted,
          );
          await pushing(1);
          final Future<void> ended = expectLater(
            node.ready(0, _snapA, log: log),
            stopped,
          );
          wanted = false;
          await node.kill(0);
          await ended;
          await prefetch;
        },
      );

      /// Another scheduler of this machine, at the same record.
      SshSchedRemote other() => SshSchedRemote(
        const DistWorkerConfig(
          name: 'friend',
          kind: DistWorkerKind.sshShim,
          platform: DistPlatform.linux,
          host: 'u@friend',
        ),
        slotScript: _slotScript,
        workerFiles: _haveFiles,
        claims: SchedRemoteClaims(claimsDir, owner: 'scheduler B'),
        start: t.start,
        killTree: (Process p) async => p.kill(),
      );

      test('a batch of a warm slot leaves the push of the next snapshot alone, '
          'and keeps the slot past it (BUG-7124)', () async {
        final SshSchedRemote rival = other();
        await node.ready(0, _snapA, log: log);
        await node.yieldSlot(0);
        hang(_b);
        final Future<void> prefetch = node.prefetch(_snapB, log: log);
        await pushing(2);
        // Two batches of the warm snapshot, the first one's end still queued
        // behind the push when the second begins.
        await node.ready(0, _snapA, log: log);
        final Future<void> first = node.yieldSlot(0);
        await node.ready(0, _snapA, log: log);
        for (final _FakeProcess p in t.live) {
          p.exit(0);
        }
        await prefetch;
        await first;
        expect(t.pushes, hasLength(2), reason: 'pushed once, in one go');
        // Still the second batch's.
        expect(rival.inUseElsewhere.keys, <int>[0]);
        await node.yieldSlot(0);
        expect(rival.inUseElsewhere, isEmpty);
        await node.ready(0, _snapB, log: log);
        expect(t.pushes, hasLength(2));
        expect(node.warmCommit(0), _b);
      });

      test('a batch that ends while the next snapshot is pushed lets the slot '
          'go with that push', () async {
        await node.ready(0, _snapA, log: log);
        hang(_b);
        final Future<void> prefetch = node.prefetch(_snapB, log: log);
        await pushing(2);
        final Future<void> yielded = node.yieldSlot(0);
        for (final _FakeProcess p in t.live) {
          p.exit(0);
        }
        await prefetch;
        await yielded;
        expect(other().inUseElsewhere, isEmpty);
      });

      test(
        'ready goes ahead of the prefetches, which are made up for',
        () async {
          hang(_a);
          final Future<void> first = node.prefetch(_snapA, log: log);
          await pushing(1);
          bool wanted = true;
          final Future<void> dropped = node.prefetch(
            _snapA,
            log: log,
            wanted: () => wanted,
          );
          final Future<void> ready = node.ready(0, _snapB, log: log);
          await ready;
          expect(node.warmCommit(0), _b);
          wanted = false;
          t.reply = _happy;
          await dropped;
          // The one that gave way may be at its push again since before that.
          await pushing(3);
          for (final _FakeProcess p in t.live) {
            p.exit(0);
          }
          await first;
          expect(
            t.pushes.map(
              (_Call c) => c.args.any((String a) => a.startsWith('+$_b:')),
            ),
            <bool>[false, true, false],
          );
        },
      );
    },
  );

  test(
    'a snapshot is pushed to a slot once, forced to the tenure ref',
    () async {
      await node.prefetch(_snapA, log: log);
      expect(t.where('lock').map((_Call c) => c.step.split(' ')[1]), <String>[
        '1',
        '2',
      ]);
      expect(t.pushes, hasLength(2));
      final _Call push = t.pushes.first;
      expect(push.args, contains('u@friend:work'));
      expect(t.pushes.last.args, contains('u@friend:work-2'));
      expect(
        push.args,
        containsAllInOrder(<String>[
          '+$_a:refs/dist/${node.tenureOf(0)}',
          '+$_base:refs/dist/base',
        ]),
      );
      expect(push.environment?['GIT_SSH_COMMAND'], isNotNull);
      // The locks a prefetch took are on record like any other (the
      // daemon's idle release and exit go by heldSlots).
      expect(node.heldSlots, <int>{0, 1});

      // Prefetched: ready only prepares.
      await node.ready(0, _snapA, log: log);
      expect(t.pushes, hasLength(2));
      expect(t.where('prepare'), hasLength(1));
      // Prefetching it again sends nothing.
      await node.prefetch(_snapA, log: log);
      expect(t.pushes, hasLength(2));

      // Back to a commit the slot had earlier in the tenure: prepared, not
      // pushed again.
      await node.ready(0, _snapB, log: log);
      await node.ready(0, _snapA, log: log);
      expect(t.pushes, hasLength(3));
      expect(t.where('prepare'), hasLength(3));
    },
  );

  test('a lost lock is taken again and the slot counts as cold', () async {
    await node.ready(0, _snapA, log: log);
    bool lostOnce = false;
    t.reply = (_Call c) {
      if (!c.isGit && c.step.startsWith('prepare ') && !lostOnce) {
        lostOnce = true;
        return _fail(2, 'error: slot is not locked; call lock first\n');
      }
      return _happy(c);
    };
    await node.ready(0, _snapB, log: log);
    expect(t.where('lock'), hasLength(2));
    // The slot's commits are forgotten with the lock: B pushed again.
    expect(t.pushes, hasLength(3));
    expect(node.warmCommit(0), _b);

    // Found at run time: infra, and the next ready starts over.
    t.reply = (_Call c) {
      if (!c.isGit && c.step.startsWith('run ')) {
        return _fail(2, 'error: slot is not locked; call lock first\n');
      }
      return _happy(c);
    };
    final SchedRemoteResult r = await node.run(
      0,
      const SchedTestWork(package: 'fushi'),
      <String>['test/a_test.dart'],
      timeout: const Duration(minutes: 1),
      onLine: (_) {},
      log: log,
    );
    expect(r.infra, contains('slot is not locked'));
    expect(node.warmCommit(0), isNull);
    expect(node.tenureOf(0), isNull);
    t.reply = _happy;
    await node.ready(0, _snapB, log: log);
    expect(t.where('lock'), hasLength(3));
  });

  // BUG-5831: the lock is taken with consent to hand it over between
  // batches, so every step that touches the checkout goes as its tenure's
  // and is refused once another run has the lock.
  group('handover', () {
    test('a shim slot is locked with handover and every step goes as its '
        'tenure', () async {
      await node.ready(0, _snapA, log: log);
      final String tenure = node.tenureOf(0)!;
      expect(t.where('lock').single.remote, 'lock 1 $tenure 0 handover');
      expect(t.where('prepare').single.remote, 'as $tenure prepare 1 $_a');
      await node.run(
        0,
        const SchedTestWork(package: 'fushi'),
        <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      expect(t.where('run').single.remote, startsWith('as $tenure run 1 '));
    });

    test('a shim from before the handover is locked as before and gets '
        'plain steps; it is not asked again', () async {
      t.reply = (_Call c) =>
          !c.isGit && c.step.startsWith('lock ') && c.step.endsWith(' handover')
          ? _fail(2, 'error: usage: lock <slot> <runId> [wait]\n')
          : _happy(c);
      await node.ready(0, _snapA, log: log);
      final String tenure = node.tenureOf(0)!;
      expect(t.where('lock').map((_Call c) => c.remote), <String>[
        'lock 1 $tenure 0 handover',
        'lock 1 $tenure 0',
      ]);
      expect(t.where('prepare').single.remote, 'prepare 1 $_a');
      await node.ready(1, _snapA, log: log);
      expect(t.where('lock').last.remote, 'lock 2 ${node.tenureOf(1)} 0');
      expect(t.where('lock'), hasLength(3));
    });

    test('a batch whose lock went to another run between batches never '
        'started: busy, no fault of its units, the slot cold', () async {
      await node.ready(0, _snapA, log: log);
      final String tenure = node.tenureOf(0)!;
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('run ')
          ? _fail(
              2,
              'error: slot is not locked by $tenure (it is '
              '20261204-130000-bbbb\'s now); call lock first\n',
            )
          : _happy(c);
      final SchedRemoteResult r = await node.run(
        0,
        const SchedTestWork(package: 'fushi'),
        <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      expect(r.infra, contains('went to another run between batches'));
      expect(r.infraKind, SchedRemoteFailureKind.busy);
      expect(node.heldSlots, isEmpty);
      expect(node.warmCommit(0), isNull);
    });

    test('a reclaim whose kill fails for anything but the connection is '
        'leftovers, not a fault of the units', () async {
      await node.ready(0, _snapA, log: log);
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('prepare ')
          ? _fail(76, 'stalled: pub get made no progress for 600s\n')
          : _happy(c);
      await expectLater(
        node.ready(0, _snapB, log: log),
        throwsA(isA<SchedRemoteFailure>()),
      );
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('kill ')
          ? _fail(1, 'kill: operation not permitted\n')
          : _happy(c);
      await expectLater(
        node.ready(0, _snapB, log: log),
        throwsA(
          isA<SchedRemoteFailure>().having(
            (SchedRemoteFailure f) => f.kind,
            'kind',
            SchedRemoteFailureKind.leftovers,
          ),
        ),
      );
    });
  });

  group('ready failures are typed', () {
    setUp(() => helloExitLine(node));

    Future<SchedRemoteFailureKind> kindOf(_Reply Function(_Call) reply) async {
      t.reply = reply;
      try {
        await node.ready(0, _snapA, log: log);
      } on SchedRemoteFailure catch (e) {
        return e.kind;
      }
      fail('ready succeeded');
    }

    test('lock held by someone else: busy', () async {
      expect(
        await kindOf(
          (_Call c) => !c.isGit && c.step.startsWith('lock ')
              ? _fail(
                  75,
                  'busy: in use by dist_test run 20261130-000000-ffff '
                  '(between steps, last heartbeat 3s ago)\n',
                )
              : _happy(c),
        ),
        SchedRemoteFailureKind.busy,
      );
      expect(node.tenureOf(0), isNull);
    });

    test('a control step ended by a signal (ssh -1) is no answer of the far '
        'end: never read as its exit code -- the lock is not trusted, and a '
        'prepare is no verdict on the snapshot (BUG-5974)', () async {
      Future<SchedRemoteFailure> failure(String verb) async {
        t.reply = (_Call c) =>
            !c.isGit && c.step.startsWith('$verb ') ? _fail(-1, '') : _happy(c);
        try {
          await node.ready(0, _snapA, log: log);
        } on SchedRemoteFailure catch (e) {
          return e;
        }
        fail('ready succeeded');
      }

      final SchedRemoteFailure lock = await failure('lock');
      expect(lock.kind, SchedRemoteFailureKind.other);
      expect(lock.message, contains('ended abnormally (ssh exit -1'));
      expect(node.tenureOf(0), isNull);
      final SchedRemoteFailure prepare = await failure('prepare');
      expect(prepare.kind, SchedRemoteFailureKind.other);
      expect(prepare.message, contains('ended abnormally (ssh exit -1'));
      expect(node.tenureOf(0), isNull, reason: 'its checkout is not trusted');
    });

    test(
      'a probe ended by a signal connected: reachable, and says so',
      () async {
        t.reply = (_Call c) => _fail(-1, '');
        final SchedProbe p = await node.probe();
        expect(p.reachable, isTrue);
        expect(p.why, contains('ended abnormally (ssh exit -1'));
        t.reply = (_Call c) => _fail(255, 'Connection refused\n');
        expect((await node.probe()).reachable, isFalse);
      },
    );

    test('ssh could not connect: unreachable', () async {
      expect(
        await kindOf(
          (_Call c) => _fail(255, 'ssh: connect to host friend: timed out\n'),
        ),
        SchedRemoteFailureKind.unreachable,
      );
    });

    test('git push lost the connection: unreachable', () async {
      expect(
        await kindOf(
          (_Call c) => c.isGit
              ? _fail(128, 'Connection closed by 1.2.3.4 port 22\n')
              : _happy(c),
        ),
        SchedRemoteFailureKind.unreachable,
      );
    });

    test(
      'worker_prepare failed (Flutter mismatch, pub get): prepare',
      () async {
        expect(
          await kindOf(
            (_Call c) => !c.isGit && c.step.startsWith('prepare ')
                ? _fail(
                    3,
                    'Flutter 3.49 here, the snapshot wants 3.50\n',
                    '..\n',
                  )
                : _happy(c),
          ),
          SchedRemoteFailureKind.prepare,
        );
        expect(node.warmCommit(0), isNull);
      },
    );

    test('a prepare whose own command exits 255 says so on its exit line: a '
        'failed prepare, not a dropped link (BUG-5974); ssh 255 with no exit '
        'line is the link; ssh -1 with none is a signal, no verdict', () async {
      expect(
        await kindOf(
          (_Call c) => !c.isGit && c.step.startsWith('prepare ')
              ? _fail(
                  255,
                  'error: prepare (pub get) failed (exit 255): crashed\n',
                  '==> prepare under watch\n$_exit 255\n',
                )
              : _happy(c),
        ),
        SchedRemoteFailureKind.prepare,
      );
      expect(
        await kindOf(
          (_Call c) => !c.isGit && c.step.startsWith('prepare ')
              ? _fail(255, '', '==> prepare under watch\n')
              : _happy(c),
        ),
        SchedRemoteFailureKind.unreachable,
      );
      expect(
        await kindOf(
          (_Call c) => !c.isGit && c.step.startsWith('prepare ')
              ? _fail(-1, '', '==> prepare under watch\n')
              : _happy(c),
        ),
        SchedRemoteFailureKind.other,
      );
      // Only the last line, with this step's nonce, is the exit line: one
      // printed by what the prepare ran (mid-stream, or another nonce) is
      // output, and ssh's 255 stays the link.
      for (final String out in <String>[
        '$_exit 255\n==> more\n',
        '$kDistExitMarker ffffffffffffffffffffffffffffffff 255\n',
        ' $_exit 255\n',
      ]) {
        expect(
          await kindOf(
            (_Call c) => !c.isGit && c.step.startsWith('prepare ')
                ? _fail(255, '', out)
                : _happy(c),
          ),
          SchedRemoteFailureKind.unreachable,
          reason: out,
        );
      }
      // The line closes a prepare that went well, whatever ssh then said.
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('prepare ')
          ? _fail(255, '', '==> prepare under watch\n$_exit 0\n')
          : _happy(c);
      await node.ready(0, _snapA, log: log);
      expect(node.warmCommit(0), _a);
      // The step is sent its nonce (worker_prepare.sh hands it on to
      // worker_watch.sh, which writes the line).
      expect(
        t.calls
            .lastWhere((_Call c) => !c.isGit && c.step.startsWith('prepare '))
            .remote,
        startsWith('exit-line $_nonce '),
      );
    });

    test('push rejected, checkout refused: other', () async {
      expect(
        await kindOf(
          (_Call c) => c.isGit
              ? _fail(1, ' ! [remote rejected] (disk full)\n')
              : _happy(c),
        ),
        SchedRemoteFailureKind.other,
      );
      expect(
        await kindOf(
          (_Call c) => !c.isGit && c.step.startsWith('prepare ')
              ? _fail(2, 'error: checkout $_a failed\n')
              : _happy(c),
        ),
        SchedRemoteFailureKind.other,
      );
    });

    test(
      'a stalled prepare gives the lock up: other, lock retaken next',
      () async {
        expect(
          await kindOf(
            (_Call c) => !c.isGit && c.step.startsWith('prepare ')
                ? _fail(76, 'stalled: pub get made no progress for 600s\n')
                : _happy(c),
          ),
          SchedRemoteFailureKind.other,
        );
        expect(node.tenureOf(0), isNull);
        t.reply = _happy;
        await node.ready(0, _snapA, log: log);
        expect(t.where('lock'), hasLength(2));
      },
    );
  });

  group('run', () {
    setUp(() async {
      await helloExitLine(node);
      await node.ready(0, _snapA, log: log);
    });

    Future<SchedRemoteResult> run(
      _Reply Function(_Call) reply, {
      SchedWork work = const SchedTestWork(package: 'fushi'),
      List<String> units = const <String>['test/a_test.dart'],
      Duration timeout = const Duration(minutes: 1),
      List<String>? lines,
    }) {
      t.reply = (_Call c) =>
          !c.isGit &&
              (c.step.startsWith('run ') ||
                  c.step.startsWith('analyze ') ||
                  c.step.startsWith('build '))
          ? reply(c)
          : _happy(c);
      return node.run(
        0,
        work,
        units,
        timeout: timeout,
        onLine: (String l) => lines?.add(l),
        log: log,
      );
    }

    test(
      'lines stream to onLine without the alive probes; units on stdin',
      () async {
        final List<String> lines = <String>[];
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(
            1,
            '$kDistAliveMarker\nsome warning\n',
            '{"one":1}\n$kDistAliveMarker\n{"two":2}\n$_exit 1\n',
          ),
          units: <String>['test/a_test.dart', 'test/b_test.dart'],
          lines: lines,
        );
        expect(lines, <String>['{"one":1}', '{"two":2}']);
        expect(logs, isNot(contains(kDistAliveMarker)));
        expect(logs, contains('some warning'));
        expect(r.exitCode, 1);
        expect(r.infra, isNull);
        final _Call call = t.where('run').single;
        expect(call.stdin, 'test/a_test.dart\ntest/b_test.dart\n');
      },
    );

    test('concurrency is the lower of the job\'s and the node\'s', () async {
      await run((_Call c) => _ok());
      await run(
        (_Call c) => _ok(),
        work: const SchedTestWork(
          package: 'packages/fushi_core',
          concurrency: 2,
          flutterArgs: <String>['--name', 'x'],
          coverage: true,
        ),
      );
      expect(t.where('run').map((_Call c) => c.step), <String>[
        'run 1 4',
        'run 1 2 --fushi-package=fushi_core --name x --coverage',
      ]);
    });

    test('a batch past its timeout is killed remotely and is infra', () async {
      final SchedRemoteResult r = await run(
        (_Call c) => (out: '', err: '', exit: null),
        timeout: const Duration(milliseconds: 200),
      );
      expect(r.infra, contains('timed out'));
      expect(t.where('kill').single.step, 'kill 1');
    });

    test('kill() ends a batch as infra "killed"', () async {
      final Future<SchedRemoteResult> pending = run(
        (_Call c) => (out: '', err: '', exit: null),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await node.kill(0);
      expect((await pending).infra, 'killed');
    });

    test("kill() before the batch's ssh has started is not lost: the batch "
        'is killed as soon as it starts and is infra "killed"', () async {
      final Completer<void> gate = Completer<void>();
      t.startHold = (verb: 'run ', gate: gate.future);
      // A batch that never ends by itself: only the kill can end it.
      final Future<SchedRemoteResult> pending = run(
        (_Call c) => (out: '', err: '', exit: null),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(t.where('run'), hasLength(1), reason: 'ssh is being started');
      await node.kill(0);
      expect(t.where('kill'), isEmpty, reason: 'nothing to kill yet');
      gate.complete();
      final SchedRemoteResult r = await pending.timeout(
        const Duration(seconds: 5),
      );
      expect(r.infra, 'killed');
      expect(t.where('kill').single.step, 'kill 1');
      // The next batch is not killed by the old request.
      t.startHold = null;
      expect((await run((_Call c) => _ok('$_exit 0\n'))).infra, isNull);
    });

    test('kill() with no batch in flight does nothing', () async {
      await node.kill(0);
      expect(t.where('kill'), isEmpty);
      expect((await run((_Call c) => _ok('$_exit 0\n'))).infra, isNull);
    });

    test('busy, refused, ssh dropped, toolchain missing: infra', () async {
      expect(
        (await run((_Call c) => _fail(1, 'busy: paused by the owner\n'))).infra,
        contains('paused by the owner'),
      );
      expect(
        (await run((_Call c) => _fail(1, 'error: not allowed: run\n'))).infra,
        contains('refused'),
      );
      expect(
        (await run(
          (_Call c) => _fail(1, 'toolchain: no Android NDK\n'),
          work: const SchedBuildWork(
            tool: 'flutter',
            args: <String>['apk', '--debug'],
            toolchain: DistToolchain.android,
          ),
        )).infra,
        contains('no Android NDK'),
      );
      expect(t.where('build').single.step, 'build 1 flutter apk --debug');
      // Last: a dropped link leaves the slot unsettled until a ready
      // reclaims it (BUG-5980).
      expect(
        (await run((_Call c) => _fail(255, 'Connection reset\n'))).infra,
        contains('ssh connection failed'),
      );
    });

    // BUG-6029: wight-win ended every batch in 40 s with its exit line's 1
    // and not one test event: its sqlite3.dll was held by a process outside
    // the batch. Taken for a verdict, 1017 suites went down as new reds.
    group('a test batch that ran no test (BUG-6029)', () {
      const String held =
          'Flutter failed to delete file at "C:/Users/fushitest/'
          '.fushi-worker/work/fushi/build/native_assets/windows/sqlite3.dll". '
          'The flutter tool cannot access the file or directory.\n'
          '::fushi-dist peak-none:: process memory unreadable here\n';

      test('the machine refusing it (a held file): infra, machine', () async {
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(1, held, '$_exit 1\n'),
        );
        expect(r.infraKind, SchedRemoteFailureKind.machine);
        expect(r.infra, contains('ran no test'));
        expect(r.infra, contains('sqlite3.dll'));
      });

      test('no word of why: infra, noEvents -- never a verdict', () async {
        final List<String> lines = <String>[];
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(1, 'Oops\n', 'not json\n$_exit 1\n'),
          lines: lines,
        );
        expect(r.infraKind, SchedRemoteFailureKind.noEvents);
        expect(r.infra, contains('ran no test (no test event, exit 1)'));
        expect(lines, <String>['not json'], reason: 'output still streams');
        // Without an exit line (an older shim) the same.
        expect(
          (await run((_Call c) => _fail(1, 'Oops\n'))).infraKind,
          SchedRemoteFailureKind.noEvents,
        );
      });

      test('a red with test events is a verdict; so is a green with none, '
          'and an analyze or build has no test events to miss', () async {
        final SchedRemoteResult red = await run(
          (_Call c) => _fail(1, held, '{"type":"start"}\n$_exit 1\n'),
        );
        expect(red.infra, isNull);
        expect(red.exitCode, 1);
        final SchedRemoteResult green = await run(
          (_Call c) => _fail(0, '', '$_exit 0\n'),
        );
        expect(green.infra, isNull);
        expect(green.exitCode, 0);
        final SchedRemoteResult build = await run(
          (_Call c) => _fail(1, held, 'FAILURE\n$_exit 1\n'),
          work: const SchedBuildWork(
            tool: 'flutter',
            args: <String>['apk', '--debug'],
            toolchain: DistToolchain.android,
          ),
        );
        expect(build.infra, isNull);
        expect(build.exitCode, 1);
      });
    });

    group('the exit line (BUG-5974)', () {
      test('says the verdict: a 255 of the work\'s own is red, never a '
          'dropped link, and the line is no output of the step', () async {
        final List<String> lines = <String>[];
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(
            255,
            'Some tests failed.\n',
            '{"type":"start"}\n$_exit 255\n',
          ),
          lines: lines,
        );
        expect(r.infra, isNull);
        expect(r.exitCode, 255);
        expect(lines, <String>['{"type":"start"}']);
      });

      test('rules over ssh\'s own code: the link dropped after the work '
          'said it was green', () async {
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(255, '', 'one\n$_exit 0\n'),
        );
        expect(r.infra, isNull);
        expect(r.exitCode, 0);
      });

      test('rules over a turn-down tag: the work ran', () async {
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(75, 'busy: x\n', '{"type":"start"}\n$_exit 75\n'),
        );
        expect(r.infra, isNull);
        expect(r.exitCode, 75);
      });

      test('ssh 255 and no exit line: the connection failed, infra (the '
          'units go elsewhere)', () async {
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(255, '', '{"type":"start"}\n'),
        );
        expect(r.infra, contains('ssh connection failed (exit 255'));
        expect(r.infra, contains('no exit line'));
        expect(r.infraKind, isNull);
      });

      test('ssh -1 and no exit line: the remote process ended abnormally, '
          'infra -- never a test exit code of -1', () async {
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(-1, '', '{"type":"start"}\n'),
        );
        expect(r.infra, contains('ended abnormally'));
        expect(r.infra, contains('ssh exit -1'));
        expect(r.infra, isNot(contains('connection failed')));
      });

      test('sent its nonce, the work ran (output on stdout) and no exit '
          'line came: how it ended was lost, no verdict -- whatever ssh\'s '
          'code, a 0 included (BUG-5993)', () async {
        for (final int code in <int>[0, 1]) {
          final SchedRemoteResult r = await run(
            (_Call c) => _fail(code, 'Some tests failed.\n', '{"type":"x"}\n'),
          );
          expect(
            r.infra,
            contains('its exit line never came'),
            reason: '$code',
          );
        }
        // Turned down before it started: nothing on stdout, its tag stands.
        expect(
          (await run((_Call c) => _fail(1, 'busy: paused\n'))).infra,
          contains('paused'),
        );
      });

      test('the step is sent its nonce: `exit-line <nonce>` ahead of the '
          'shim step', () async {
        await run((_Call c) => _ok('{"type":"done"}\n$_exit 0\n'));
        expect(
          t.where('run').single.remote,
          startsWith('exit-line $_nonce as '),
        );
      });

      test('a marker line the work printed itself, then ssh 255: no exit '
          'line, the connection failed -- never a green batch', () async {
        final List<String> lines = <String>[];
        final SchedRemoteResult r = await run(
          (_Call c) => _fail(255, '', '{"type":"x"}\n$_exit 0\n{"type":"y"}\n'),
          lines: lines,
        );
        expect(r.infra, contains('ssh connection failed (exit 255'));
        expect(lines, <String>[
          '{"type":"x"}',
          '$_exit 0',
          '{"type":"y"}',
        ], reason: 'a marker line that is not the last is output');
      });

      test('the last line under another nonce, or padded, is no exit '
          'line', () async {
        for (final String last in <String>[
          '$kDistExitMarker ffffffffffffffffffffffffffffffff 0',
          '$kDistExitMarker 0',
          ' $_exit 0',
          '$_exit 0 ',
          '$_exit +0',
        ]) {
          final SchedRemoteResult r = await run(
            (_Call c) => _fail(255, '', '{"type":"x"}\n$last\n'),
          );
          expect(r.infra, contains('ssh connection failed'), reason: last);
        }
      });

      test('a shim whose hello does not say exit_line=yes gets no nonce, '
          'and a marker line from it is output', () async {
        final SshSchedRemote old = SshSchedRemote(
          const DistWorkerConfig(
            name: 'friend4',
            kind: DistWorkerKind.sshShim,
            platform: DistPlatform.linux,
            host: 'u@friend4',
            concurrency: 4,
          ),
          slotScript: _slotScript,
          workerFiles: _haveFiles,
          claims: claims,
          start: t.start,
          killTree: (Process p) async => p.kill(),
          exitLine: () => DistExitLine(_nonce),
        );
        addTearDown(old.close);
        t.reply = _happy;
        await old.ready(0, _snapA, log: log);
        t.reply = (_Call c) => !c.isGit && c.step.startsWith('run ')
            ? _fail(255, '', '{"type":"x"}\n$_exit 0\n')
            : _happy(c);
        final SchedRemoteResult r = await old.run(
          0,
          const SchedTestWork(package: 'fushi'),
          const <String>['test/a_test.dart'],
          timeout: const Duration(minutes: 1),
          onLine: (String _) {},
          log: log,
        );
        expect(t.where('run').last.remote, isNot(contains('exit-line')));
        expect(r.infra, contains('ssh connection failed'));
      });
    });

    test('a batch whose temp directory was gone at its end says what was '
        'gone; an earlier batch\'s temp directory swept is logged '
        '(BUG-5973)', () async {
      final SchedRemoteResult r = await run(
        (_Call c) => _fail(
          1,
          '$kDistSweptMarker /tmp/r/tmp-5 (by pid 9; pid 5 gone)\n'
              '$kDistTmpGoneMarker /tmp/r/tmp-9 (the batch\'s TMPDIR)\n'
              'PathNotFoundException\n',
          '{"type":"x"}\n$_exit 1\n',
        ),
      );
      expect(r.exitCode, 1);
      expect(r.infra, isNull);
      expect(r.tmpGone, '/tmp/r/tmp-9 (the batch\'s TMPDIR)');
      expect(
        logs,
        contains('$kDistSweptMarker /tmp/r/tmp-5 (by pid 9; pid 5 gone)'),
      );
      expect(
        logs.where((String l) => l.contains('temp directory was gone')),
        hasLength(1),
      );
    });

    test('a batch whose stdout is still open after its ssh exited is cut '
        'short: infra, never a verdict on what arrived', () async {
      const DistWorkerConfig other = DistWorkerConfig(
        name: 'friend3',
        kind: DistWorkerKind.sshShim,
        platform: DistPlatform.linux,
        host: 'u@friend3',
        concurrency: 4,
      );
      final SshSchedRemote quick = SshSchedRemote(
        other,
        slotScript: _slotScript,
        workerFiles: _haveFiles,
        claims: claims,
        start: t.start,
        killTree: (Process p) async => p.kill(),
        outputDrain: const Duration(milliseconds: 100),
      );
      addTearDown(quick.close);
      await quick.ready(0, _snapA, log: log);
      t.holdRunStdout = true;
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('run ')
          ? _ok('{"type":"testDone","result":"success"}\n')
          : _happy(c);
      final SchedRemoteResult r = await quick.run(
        0,
        const SchedTestWork(package: 'fushi'),
        const <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (String _) {},
        log: log,
      );
      expect(r.infra, contains('did not arrive in full'));
    });

    group('batch transcripts', () {
      late Directory logsDir;
      late SshSchedRemote logged;
      const DistWorkerConfig other = DistWorkerConfig(
        name: 'friend2',
        kind: DistWorkerKind.sshShim,
        platform: DistPlatform.linux,
        host: 'u@friend2',
        concurrency: 4,
      );

      setUp(() async {
        logsDir = Directory.systemTemp.createTempSync('sched_batch_logs_');
        logged = SshSchedRemote(
          other,
          slotScript: _slotScript,
          workerFiles: _haveFiles,
          claims: claims,
          batchLogs: SchedBatchLogs(logsDir),
          start: t.start,
          killTree: (Process p) async => p.kill(),
          exitLine: () => DistExitLine(_nonce),
        );
        await helloExitLine(logged);
        await logged.ready(0, _snapA, log: log);
      });

      tearDown(() async {
        await logged.close();
        try {
          logsDir.deleteSync(recursive: true);
        } on FileSystemException {
          // Left in the temp directory.
        }
      });

      /// A batch on [logged] whose ssh writes [sshLog] to its -E file.
      Future<SchedRemoteResult> runLogged(_Reply reply, String sshLog) {
        t.reply = (_Call c) {
          if (c.isGit || !c.step.startsWith('run ')) return _happy(c);
          final int e = c.args.indexOf('-E');
          expect(e, greaterThanOrEqualTo(0), reason: '${c.args}');
          expect(c.args[e + 2], '-o');
          expect(c.args[e + 3], 'LogLevel=DEBUG1');
          expect(
            c.args.indexOf('u@friend2'),
            greaterThan(e),
            reason: 'ssh options come before the host',
          );
          File(c.args[e + 1]).writeAsStringSync(sshLog);
          return reply;
        };
        return logged.run(
          0,
          const SchedTestWork(package: 'fushi'),
          const <String>['test/a_test.dart'],
          timeout: const Duration(minutes: 1),
          onLine: (String _) {},
          log: log,
        );
      }

      test('a batch whose ssh log passes its bound while it runs is ended, '
          'no verdict', () async {
        final SshSchedRemote flooded = SshSchedRemote(
          const DistWorkerConfig(
            name: 'friend5',
            kind: DistWorkerKind.sshShim,
            platform: DistPlatform.linux,
            host: 'u@friend5',
            concurrency: 4,
          ),
          slotScript: _slotScript,
          workerFiles: _haveFiles,
          claims: claims,
          batchLogs: SchedBatchLogs(
            logsDir,
            maxStreamBytes: 64,
            sshLogCheckEvery: const Duration(milliseconds: 20),
          ),
          start: t.start,
          killTree: (Process p) async => p.kill(),
          exitLine: () => DistExitLine(_nonce),
        );
        addTearDown(flooded.close);
        await flooded.ready(0, _snapA, log: log);
        t.reply = (_Call c) {
          if (c.isGit || !c.step.startsWith('run ')) return _happy(c);
          final int e = c.args.indexOf('-E');
          File(c.args[e + 1]).writeAsStringSync('debug1: x\n' * 20);
          return (out: '', err: '', exit: null);
        };
        final SchedRemoteResult r = await flooded
            .run(
              0,
              const SchedTestWork(package: 'fushi'),
              const <String>['test/a_test.dart'],
              timeout: const Duration(minutes: 1),
              onLine: (String _) {},
              log: log,
            )
            .timeout(const Duration(seconds: 10));
        expect(r.infra, contains('ssh\'s own log passed 200 bytes'));
        expect(r.exitCode, isNot(0));
      });

      // The batches' directories (`.staging` is where they are made).
      List<Directory> kept() => logsDir
          .listSync()
          .whereType<Directory>()
          .where(
            (Directory d) =>
                !d.path.replaceAll(r'\', '/').split('/').last.startsWith('.'),
          )
          .toList();

      test('a clean batch leaves nothing', () async {
        final SchedRemoteResult r = await runLogged(
          _ok('{"type":"done"}\n$_exit 0\n'),
          'debug1: client_input_channel_req: channel 0 rtype exit-status '
          'reply 0\n',
        );
        expect(r.transcript, isNull);
        expect(kept(), isEmpty);
      });

      test('a red batch keeps its ssh log, stdout and stderr, and says '
          'where', () async {
        final SchedRemoteResult r = await runLogged(
          _fail(1, 'boom\n', '{"type":"x"}\n$_exit 1\n'),
          'debug1: client_input_channel_req: channel 0 rtype exit-status '
          'reply 0\n',
        );
        expect(r.exitCode, 1);
        final Directory d = kept().single;
        expect(r.transcript, d.path.replaceAll(r'\', '/'));
        expect(
          File('${d.path}/stdout.log').readAsStringSync(),
          '{"type":"x"}\n$_exit 1\n',
        );
        expect(File('${d.path}/stderr.log').readAsStringSync(), 'boom\n');
        expect(
          File('${d.path}/ssh.log').readAsStringSync(),
          contains('rtype exit-status'),
        );
        expect(
          logs,
          contains(
            'batch transcript (ssh log, stdout, stderr) kept at '
            '${r.transcript}',
          ),
        );
      });

      test('a lost connection says what ssh\'s log says (its own errors go '
          'there with -E) and where the transcript is', () async {
        final SchedRemoteResult r = await runLogged(
          _fail(255, '', '{"type":"start"}\n'),
          'debug1: Sending command: x\n'
          'Timeout, server friend2 not responding.\n',
        );
        expect(r.infra, contains('ssh connection failed'));
        expect(r.infra, contains('the far end sent no exit status'));
        expect(r.infra, contains('Timeout, server friend2 not responding.'));
        expect(r.infra, contains('[transcript: ${r.transcript}]'));
        expect(kept(), hasLength(1));
      });

      test(
        'an abnormal end says whether the far end sent exit-signal',
        () async {
          final SchedRemoteResult r = await runLogged(
            _fail(-1, '', ''),
            'debug1: client_input_channel_req: channel 0 rtype exit-signal '
            'reply 0\n',
          );
          expect(r.infra, contains('ended abnormally'));
          expect(r.infra, contains('the far end sent exit-signal'));
        },
      );

      test('a batch turned down before it started keeps nothing', () async {
        final SchedRemoteResult r = await runLogged(
          _fail(75, 'busy: paused by the owner\n'),
          '',
        );
        expect(r.infraKind, SchedRemoteFailureKind.busy);
        expect(r.transcript, isNull);
        expect(kept(), isEmpty);
      });
    });

    test(
      'analyze sends its analyzer, directory and paths on stdin; unsafe ones '
      'are not sent',
      () async {
        final SchedRemoteResult ok = await run(
          (_Call c) => _ok('No issues found!\n$_exit 0\n'),
          work: const SchedAnalyzeWork(
            tool: 'dart',
            dir: 'fushi',
            options: <String>['--fatal-infos'],
            paths: <String>[
              'fushi/lib/main.dart',
              'packages/fushi_engine/lib/sync',
            ],
          ),
          units: <String>[
            'fushi/lib/main.dart',
            'packages/fushi_engine/lib/sync',
          ],
        );
        expect(ok.exitCode, 0);
        expect(t.where('analyze').single.step, 'analyze 1 --fatal-infos');
        expect(
          t.where('analyze').single.stdin,
          'dart fushi\nfushi/lib/main.dart\npackages/fushi_engine/lib/sync\n',
        );
        for (final SchedAnalyzeWork bad in <SchedAnalyzeWork>[
          const SchedAnalyzeWork(
            options: <String>[],
            paths: <String>['../etc'],
          ),
          const SchedAnalyzeWork(options: <String>[], paths: <String>['tool']),
          const SchedAnalyzeWork(
            options: <String>[],
            paths: <String>['fushi/lib/../../x'],
          ),
          const SchedAnalyzeWork(
            options: <String>['--write=x'],
            paths: <String>[],
          ),
          const SchedAnalyzeWork(
            tool: 'bash',
            options: <String>[],
            paths: <String>[],
          ),
          const SchedAnalyzeWork(
            dir: 'fushi/android',
            options: <String>[],
            paths: <String>[],
          ),
        ]) {
          final SchedRemoteResult r = await run(
            (_Call c) => _ok(),
            work: bad,
            units: bad.paths,
          );
          expect(
            r.infra,
            contains('refusing'),
            reason: bad.toJson().toString(),
          );
        }
        expect(t.where('analyze'), hasLength(1));
      },
    );

    test('an analyze job goes over the wire with its tool and package '
        'directory', () {
      final SchedWork now = SchedWork.fromJson(
        const SchedAnalyzeWork(
          tool: 'dart',
          dir: 'packages/fushi_engine',
          options: <String>[],
          paths: <String>['packages/fushi_engine/lib'],
        ).toJson(),
      );
      expect(now, isA<SchedAnalyzeWork>());
      final SchedAnalyzeWork w = now as SchedAnalyzeWork;
      expect((w.tool, w.dir), ('dart', 'packages/fushi_engine'));
      expect(w.paths, <String>['packages/fushi_engine/lib']);
    });
  });

  test('probe reads the shim\'s hello', () async {
    t.reply = (_Call c) => _ok(
      'os=linux\nflutter=3.50.0\ncores=16\nfree_mem_mb=9000\n'
      'free_disk_gb=12\nmax_slots=2\npaused=no\nanalyze=yes\n'
      'mem_total_mb=15917\n',
    );
    final SchedProbe p = await node.probe();
    expect(t.calls.single.step, 'hello');
    expect(p.reachable, isTrue);
    expect(p.flutterVersion, '3.50.0');
    expect(p.paused, isFalse);
    expect(p.ownPlatformOnly, isFalse, reason: 'a shim that does not say');
    expect(p.freeDiskGb, 12);
    expect(p.memTotalMb, 15917);
    expect(p.minFreeDiskGb, 20, reason: 'the default when hello does not say');
    expect(p.unhealthyWhy, contains('only 12 GB free disk'));

    t.reply = (_Call c) => _ok(
      'flutter=3.50.0\nfree_disk_gb=80\nmin_free_disk_gb=40\npaused=yes\n'
      'own_platform_only=yes\n',
    );
    final SchedProbe paused = await node.probe();
    expect(paused.minFreeDiskGb, 40);
    expect(paused.ownPlatformOnly, isTrue);
    expect(
      paused.memTotalMb,
      isNull,
      reason: 'a shim older than mem_total_mb: RAM unknown',
    );
    expect(p.memIdleMb, isNull, reason: 'a shim admits by no estimate');
    expect(paused.unhealthyWhy, 'paused by its owner');

    t.reply = (_Call c) => _fail(255, 'ssh: Could not resolve hostname\n');
    final SchedProbe gone = await node.probe();
    expect(gone.reachable, isFalse);
    expect(gone.unhealthyWhy, contains('Could not resolve hostname'));
  });

  test(
    'probe asks the shim for the host executables only when told to; '
    'an older shim without an exes line reports none it can vouch for',
    () async {
      t.reply = (_Call c) =>
          _ok('flutter=3.50.0\nfree_disk_gb=90\nexes=node,chrome\n');
      final SchedProbe p = await node.probe(executables: true);
      expect(
        t.calls.single.step,
        <String>['hello', ...schedExeProbeSpecs()].join(' '),
      );
      expect(p.executables, <String>{'node', 'chrome'});
      t.reply = (_Call c) => _ok('flutter=3.50.0\nfree_disk_gb=90\n');
      final SchedProbe old = await node.probe(executables: true);
      expect(old.executables, isNull);
      expect(old.unhealthyWhy, isNull, reason: 'still healthy, just no exes');
      final SchedProbe plain = await node.probe();
      expect(t.calls.last.step, 'hello');
      expect(plain.executables, isNull);
      // Configured host executables do not count; configured others do.
      expect(node.capabilities, isEmpty);
    },
  );

  test('release finishes the tenure once and forgets the slot', () async {
    expect(node.heldSlots, isEmpty);
    await node.ready(1, _snapA, log: log);
    final String tenure = node.tenureOf(1)!;
    expect(node.heldSlots, <int>{
      1,
    }, reason: 'the lock is recorded where taken');
    await node.release(1);
    expect(t.where('finish').single.step, 'finish 2 $tenure');
    expect(node.tenureOf(1), isNull);
    expect(node.heldSlots, isEmpty);
    expect(node.warmCommit(1), isNull);
    await node.release(1);
    expect(t.where('finish'), hasLength(1));
    // A new tenure afterwards.
    await node.ready(1, _snapA, log: log);
    expect(t.where('lock'), hasLength(2));
    expect(t.pushes, hasLength(2));
  });

  // 2026-12-04: every scheduler of this machine (the shared daemon and
  // each checkout's private one) kept its own tenure per slot and held the
  // lock between batches; the others met it `busy: in use by dist_test run
  // <id> (between steps ...)` 471 times. The slot is the machine's now.
  group("this machine's schedulers share a slot", () {
    late SchedRemoteClaims otherClaims;
    late SshSchedRemote other;

    setUp(() {
      otherClaims = SchedRemoteClaims(claimsDir, owner: 'scheduler B');
      other = SshSchedRemote(
        _shimConfig,
        slotScript: _slotScript,
        workerFiles: _haveFiles,
        claims: otherClaims,
        start: t.start,
        killTree: (Process p) async => p.kill(),
      );
    });

    test('a slot one uses is taken for the other until it is yielded, then '
        'used under the same lock, warm, with nothing sent', () async {
      await node.ready(0, _snapA, log: log);
      final String tenure = node.tenureOf(0)!;
      expect(other.inUseElsewhere, <int, String>{0: 'scheduler A'});
      expect(node.inUseElsewhere, isEmpty);
      await expectLater(
        other.ready(0, _snapA, log: log),
        throwsA(
          isA<SchedRemoteFailure>()
              .having(
                (SchedRemoteFailure f) => f.kind,
                'kind',
                SchedRemoteFailureKind.taken,
              )
              .having(
                (SchedRemoteFailure f) => f.message,
                'message',
                contains('scheduler A'),
              ),
        ),
      );
      // A prefetch goes around it (slot 2 is free: taken, pushed, let go).
      await other.prefetch(_snapA, log: log);
      expect(t.where('lock').map((_Call c) => c.step.split(' ')[1]), <String>[
        '1',
        '2',
      ]);
      expect(node.inUseElsewhere, isEmpty, reason: 'the prefetch let go');
      expect(node.heldSlots, <int>{0, 1}, reason: "the machine's locks");

      await node.yieldSlot(0);
      expect(other.inUseElsewhere, isEmpty);
      final int before = t.calls.length;
      await other.ready(0, _snapA, log: log);
      expect(t.calls.length, before, reason: 'held, warm and confirmed');
      expect(other.tenureOf(0), tenure);
      expect(node.inUseElsewhere, <int, String>{0: 'scheduler B'});

      // Another snapshot: pushed under the same tenure, never locked anew.
      await other.ready(0, _snapB, log: log);
      expect(t.where('lock'), hasLength(2));
      expect(t.pushes.last.args, contains('+$_b:refs/dist/$tenure'));
      await other.yieldSlot(0);
      expect(node.warmCommit(0), _b, reason: 'what B prepared there');
      final int after = t.calls.length;
      await node.ready(0, _snapB, log: log);
      expect(t.calls.length, after, reason: 'warm with B already');
    });

    // Review of #4869: the daemon named slots from 0 and the worker from 1,
    // so a busy friend#1 in the log was the worker's slot 2.
    test(
      'a slot is named as its worker numbers it, in every message',
      () async {
        await node.ready(1, _snapA, log: log);
        expect(t.where('lock').single.step, startsWith('lock 2 '));
        await expectLater(
          other.ready(1, _snapA, log: log),
          throwsA(
            isA<SchedRemoteFailure>().having(
              (SchedRemoteFailure f) => f.message,
              'message',
              startsWith('friend#2: '),
            ),
          ),
        );
        t.reply = (_Call c) => !c.isGit && c.step.startsWith('lock ')
            ? _fail(75, 'busy: in use by dist_test run 20261130-000000-ffff\n')
            : _happy(c);
        await expectLater(
          other.ready(0, _snapA, log: log),
          throwsA(
            isA<SchedRemoteFailure>().having(
              (SchedRemoteFailure f) => f.message,
              'message',
              startsWith('friend#1: '),
            ),
          ),
        );
        expect(t.where('lock').last.step, startsWith('lock 1 '));
      },
    );

    test('a lock found lost is taken again under the same tenure', () async {
      await node.ready(0, _snapA, log: log);
      final String tenure = node.tenureOf(0)!;
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('run ')
          ? _fail(2, 'error: slot is not locked; call lock first\n')
          : _happy(c);
      await node.run(
        0,
        const SchedTestWork(package: 'fushi'),
        <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      expect(node.tenureOf(0), isNull);
      // The far end still has it under that tenure (a shim without slot.sh
      // turns its own owner away): ours, not busy.
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('lock ')
          ? _fail(
              75,
              'busy: in use by dist_test run $tenure '
              '(between steps, last heartbeat 3s ago)\n',
            )
          : _happy(c);
      await node.ready(0, _snapA, log: log);
      expect(t.where('lock').map((_Call c) => c.step), <String>[
        'lock 1 $tenure 0 handover',
        'lock 1 $tenure 0 handover',
      ]);
      expect(node.tenureOf(0), tenure);
    });

    // Review of #4869: taken again under the same tenure, the far end
    // found its own owner and only refreshed the lock, so the next batch
    // ran next to what the stalled step had left there.
    test('a slot not trusted any more is reclaimed: what is left on it is '
        'ended before anything runs there', () async {
      await node.ready(0, _snapA, log: log);
      final String tenure = node.tenureOf(0)!;
      expect(t.where('kill'), isEmpty, reason: 'a first take is no reclaim');
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('prepare ')
          ? _fail(76, 'stalled: pub get made no progress for 600s\n')
          : _happy(c);
      await expectLater(
        node.ready(0, _snapB, log: log),
        throwsA(isA<SchedRemoteFailure>()),
      );
      t.reply = _happy;
      final int from = t.calls.length;
      await node.ready(0, _snapB, log: log);
      final List<String> after = <String>[
        for (final _Call c in t.calls.skip(from))
          c.isGit ? 'push' : c.step.split(' ').take(2).join(' '),
      ];
      expect(after, <String>['lock 1', 'kill 1', 'push', 'prepare 1']);
      expect(t.where('lock').last.step, 'lock 1 $tenure 0 handover');
      // Trusted again: a renewal later sends no kill.
      await node.ready(0, _snapB, log: log);
      expect(t.where('kill'), hasLength(1));
    });

    test('a record its scheduler left in use is not trusted: cold, '
        'reclaimed, never warm', () async {
      final SchedRemoteSlotClaim dead = SchedRemoteClaims(
        claimsDir,
        owner: 'scheduler D (died)',
      ).slot(node: 'friend', host: 'u@friend', checkout: 'work');
      expect(dead.tryClaim(), isTrue);
      dead.write(
        SchedRemoteSlotRecord(
          tenure: '20261204-120000-dddd',
          held: true,
          confirmedMs: DateTime.now().millisecondsSinceEpoch,
          have: const <String>{_a},
          warm: _a,
          user: 'scheduler D (died)',
          inUse: true,
        ),
      );
      dead.unclaim();
      expect(node.warmCommit(0), _a, reason: 'what the record says');

      await node.ready(0, _snapA, log: log);
      expect(
        t.where('lock').single.step,
        'lock 1 20261204-120000-dddd 0 handover',
      );
      expect(t.where('kill').single.step, 'kill 1');
      expect(t.pushes, hasLength(1), reason: 'what it had is not trusted');
      expect(t.where('prepare').single.step, 'prepare 1 $_a');
    });

    test('a reclaim whose kill fails takes nothing on: the next take '
        'reclaims again', () async {
      await node.ready(0, _snapA, log: log);
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('run ')
          ? _fail(2, 'error: slot is not locked; call lock first\n')
          : _happy(c);
      await node.run(
        0,
        const SchedTestWork(package: 'fushi'),
        <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      t.reply = (_Call c) => !c.isGit && c.step.startsWith('kill ')
          ? _fail(255, 'ssh: connect to host friend: timed out\n')
          : _happy(c);
      await expectLater(
        node.ready(0, _snapA, log: log),
        throwsA(
          isA<SchedRemoteFailure>().having(
            (SchedRemoteFailure f) => f.kind,
            'kind',
            SchedRemoteFailureKind.unreachable,
          ),
        ),
      );
      expect(t.where('prepare'), hasLength(1), reason: 'nothing ran there');
      t.reply = _happy;
      await node.ready(0, _snapA, log: log);
      expect(t.where('kill'), hasLength(2));
    });

    // BUG-5980: a batch whose ssh dropped (or whose remote process ended
    // by a signal) let its claim go while its worker_run still ran there
    // (until its heartbeat write failed, up to 30 s); the next batch --
    // this scheduler's 23 ms later, or another scheduler's here -- went
    // straight in beside it under the same tenure.
    group('a batch whose far end was not seen to end', () {
      Future<SchedRemoteResult> runOn(
        SshSchedRemote n,
        _Reply Function(_Call) reply,
      ) {
        t.reply = (_Call c) =>
            !c.isGit && c.step.startsWith('run ') ? reply(c) : _happy(c);
        return n.run(
          0,
          const SchedTestWork(package: 'fushi'),
          <String>['test/a_test.dart'],
          timeout: const Duration(minutes: 1),
          onLine: (_) {},
          log: log,
        );
      }

      List<String> stepsFrom(int from) => <String>[
        for (final _Call c in t.calls.skip(from))
          c.isGit ? 'push' : c.step.split(' ').take(2).join(' '),
      ];

      for (final ({String what, _Reply reply}) end
          in <({String what, _Reply reply})>[
            (
              what: 'ssh 255 and no exit line',
              reply: _fail(255, 'Connection reset\n', '{"type":"start"}\n'),
            ),
            (what: 'ended by a signal', reply: _fail(-1, '', '')),
          ]) {
        test('${end.what}: whoever here takes the slot next ends what is '
            'left before anything runs, warm, under the same tenure', () async {
          await node.ready(0, _snapA, log: log);
          final String tenure = node.tenureOf(0)!;
          final SchedRemoteResult r = await runOn(node, (_) => end.reply);
          expect(r.infra, isNotNull);
          await node.yieldSlot(0);
          expect(
            claims
                .slot(node: 'friend', host: 'u@friend', checkout: 'work')
                .read()
                .unsettled,
            allOf(contains('a batch'), contains('scheduler A')),
            reason: "on the machine's record, for every scheduler here",
          );

          // Another scheduler of this machine: reclaims first.
          t.reply = _happy;
          int from = t.calls.length;
          await other.ready(0, _snapA, log: log);
          expect(stepsFrom(from), <String>['lock 1', 'kill 1']);
          expect(t.where('lock').last.step, 'lock 1 $tenure 0 handover');
          expect(other.warmCommit(0), _a, reason: 'nothing to prepare again');
          final SchedRemoteResult ok = await runOn(other, _happy);
          expect(ok.infra, isNull);
          expect(ok.exitCode, 0);
          await other.yieldSlot(0);

          // Settled: the next batch sends no kill.
          from = t.calls.length;
          await node.ready(0, _snapA, log: log);
          expect(stepsFrom(from), isEmpty);
          await node.yieldSlot(0);
        });
      }

      // The prepare is a step of the same class: with no answer of its own
      // (the link, a signal) it may still run there.
      for (final ({String what, _Reply reply}) end
          in <({String what, _Reply reply})>[
            (
              what: 'ssh 255 and no exit line',
              reply: _fail(255, '', '==> prepare under watch\n'),
            ),
            (
              what: 'ended by a signal',
              reply: _fail(-1, '', '==> prepare under watch\n'),
            ),
          ]) {
        test('a prepare, ${end.what}: unsettled on the machine\'s record, '
            'and whoever here takes the slot next ends what is left before '
            'it prepares again', () async {
          await helloExitLine(node);
          t.reply = (_Call c) =>
              !c.isGit && c.step.startsWith('prepare ') ? end.reply : _happy(c);
          await expectLater(
            node.ready(0, _snapA, log: log),
            throwsA(isA<SchedRemoteFailure>()),
          );
          // Not held (lost): the tenure is the one its lock was taken under.
          expect(node.tenureOf(0), isNull);
          final String tenure = t.where('lock').last.step.split(' ')[2];
          await node.yieldSlot(0);
          expect(
            claims
                .slot(node: 'friend', host: 'u@friend', checkout: 'work')
                .read()
                .unsettled,
            allOf(contains('prepare'), contains('scheduler A')),
          );
          t.reply = _happy;
          final int from = t.calls.length;
          await other.ready(0, _snapA, log: log);
          expect(stepsFrom(from).take(2), <String>['lock 1', 'kill 1']);
          expect(t.where('lock').last.step, 'lock 1 $tenure 0 handover');
          expect(stepsFrom(from).last, 'prepare 1');
          expect(
            claims
                .slot(node: 'friend', host: 'u@friend', checkout: 'work')
                .read()
                .unsettled,
            isNull,
          );
        });
      }

      test('the same scheduler reclaims before its own next batch; a run '
          'without that ready is refused', () async {
        await node.ready(0, _snapA, log: log);
        await runOn(node, (_) => _fail(255, '', ''));
        final SchedRemoteResult refused = await runOn(node, _happy);
        expect(refused.infra, contains('ready() it first'));
        expect(t.where('run'), hasLength(1), reason: 'nothing was sent');
        final int from = t.calls.length;
        await node.ready(0, _snapA, log: log);
        expect(stepsFrom(from), <String>['lock 1', 'kill 1']);
        expect((await runOn(node, _happy)).exitCode, 0);
      });

      test('a reclaim whose kill fails keeps the slot unsettled: nothing '
          'runs until one succeeds', () async {
        await node.ready(0, _snapA, log: log);
        await runOn(node, (_) => _fail(255, '', ''));
        t.reply = (_Call c) => !c.isGit && c.step.startsWith('kill ')
            ? _fail(1, 'error: could not end pid 123\n')
            : _happy(c);
        await expectLater(
          node.ready(0, _snapA, log: log),
          throwsA(isA<SchedRemoteFailure>()),
        );
        expect((await runOn(node, _happy)).infra, contains('ready() it first'));
        t.reply = _happy;
        final int from = t.calls.length;
        await node.ready(0, _snapA, log: log);
        expect(stepsFrom(from).take(2), <String>['lock 1', 'kill 1']);
      });

      test('a batch ended by a kill the far end confirmed is settled; one '
          'whose kill went unanswered is not', () async {
        await node.ready(0, _snapA, log: log);
        t.reply = (_Call c) => !c.isGit && c.step.startsWith('run ')
            ? (out: '', err: '', exit: null)
            : _happy(c);
        Future<SchedRemoteResult> started = node.run(
          0,
          const SchedTestWork(package: 'fushi'),
          <String>['test/a_test.dart'],
          timeout: const Duration(minutes: 1),
          onLine: (_) {},
          log: log,
        );
        await Future<void>.delayed(Duration.zero);
        await node.kill(0);
        expect((await started).infra, 'killed');
        int from = t.calls.length;
        await node.ready(0, _snapA, log: log);
        expect(stepsFrom(from), isEmpty, reason: 'the kill said it was over');

        t.reply = (_Call c) => !c.isGit && c.step.startsWith('run ')
            ? (out: '', err: '', exit: null)
            : !c.isGit && c.step.startsWith('kill ')
            ? _fail(255, 'ssh: connect to host friend: timed out\n')
            : _happy(c);
        started = node.run(
          0,
          const SchedTestWork(package: 'fushi'),
          <String>['test/a_test.dart'],
          timeout: const Duration(minutes: 1),
          onLine: (_) {},
          log: log,
        );
        await Future<void>.delayed(Duration.zero);
        await node.kill(0);
        expect((await started).infra, 'killed');
        t.reply = _happy;
        from = t.calls.length;
        await node.ready(0, _snapA, log: log);
        expect(stepsFrom(from), <String>['lock 1', 'kill 1']);
      });

      test('a release forgets it: the next lock is new, and a new lock ends '
          'what is left anyway (worker_slot.sh cmd_take)', () async {
        await node.ready(0, _snapA, log: log);
        await runOn(node, (_) => _fail(255, '', ''));
        await node.yieldSlot(0);
        await node.release(0);
        expect(t.where('finish'), hasLength(1));
        expect(
          claims
              .slot(node: 'friend', host: 'u@friend', checkout: 'work')
              .read()
              .unsettled,
          isNull,
        );
      });
    });

    test('an idle release leaves a slot another used within idleFor, and a '
        "closing scheduler leaves another's warm slot", () async {
      await node.ready(0, _snapA, log: log);
      await node.yieldSlot(0);
      await other.release(0, idleFor: const Duration(minutes: 10));
      expect(t.where('finish'), isEmpty);
      await other.close();
      expect(t.where('finish'), isEmpty);
      expect(node.heldSlots, <int>{0});
      await node.close();
      expect(t.where('finish').single.step, startsWith('finish 1 '));
      expect(node.heldSlots, isEmpty);
    });
  });

  test('close() lets go of locks whose take was in flight, after it lands; '
      'nothing takes a lock afterwards', () async {
    final Completer<void> gate = Completer<void>();
    t.replyHold = (verb: 'lock ', gate: gate.future);
    final Future<void> fetching = node.prefetch(_snapA, log: log);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final List<_Call> locks = t.where('lock').toList();
    expect(locks, hasLength(2));
    expect(node.heldSlots, isEmpty, reason: 'in flight, not held yet');

    bool closed = false;
    final Future<void> closing = node.close().then((_) => closed = true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(closed, isFalse, reason: 'waits for the takes in flight');
    expect(t.where('finish'), isEmpty);

    gate.complete();
    await closing;
    await fetching;
    // Each lock taken is let go under the tenure it was taken with.
    expect(
      t.where('finish').map((_Call c) => c.step),
      unorderedEquals(<String>[
        for (final _Call l in locks)
          'finish ${l.step.split(' ')[1]} ${l.step.split(' ')[2]}',
      ]),
    );
    expect(t.pushes, isEmpty, reason: 'closed while taking: nothing pushed');
    expect(node.heldSlots, isEmpty);

    // Closed for good: no take any more.
    final int before = t.calls.length;
    await node.prefetch(_snapB, log: log);
    await expectLater(
      node.ready(0, _snapA, log: log),
      throwsA(
        isA<SchedRemoteFailure>().having(
          (SchedRemoteFailure f) => f.kind,
          'kind',
          SchedRemoteFailureKind.other,
        ),
      ),
    );
    await node.close();
    expect(t.calls, hasLength(before));
  });

  test('close() releases held slots and a ready queued before it', () async {
    await node.ready(0, _snapA, log: log);
    final Completer<void> gate = Completer<void>();
    t.replyHold = (verb: 'lock ', gate: gate.future);
    final Future<void> readying = node.ready(1, _snapA, log: log);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final Future<void> closing = node.close();
    gate.complete();
    await expectLater(readying, throwsA(isA<SchedRemoteFailure>()));
    await closing;
    expect(
      t.where('finish').map((_Call c) => c.step.split(' ')[1]),
      unorderedEquals(<String>['1', '2']),
    );
    expect(node.heldSlots, isEmpty);
  });

  group('trusted', () {
    const DistWorkerConfig mac = DistWorkerConfig(
      name: 'mac',
      kind: DistWorkerKind.sshTrusted,
      platform: DistPlatform.macos,
      host: 'me@mac',
      path: <String>[r'$HOME/flutter/bin'],
      slots: 2,
      capabilities: <String>{kDistItestCapability},
      prepareEnv: <String, String>{'HTTPS_PROXY': 'http://p:1'},
    );

    _Reply trusted(_Call c) {
      if (c.isGit) return _ok();
      if (c.step.contains('bash -s -- take')) return _ok('locked\n');
      return _ok();
    }

    setUp(() {
      t.reply = trusted;
      node = make(mac);
    });

    test('a scratchDir in the config goes to the batch as DIST_SCRATCH_DIR; '
        'none: the worker\'s own setting (BUG-5982)', () async {
      await node.ready(0, _snapA, log: log);
      await node.run(
        0,
        const SchedTestWork(package: 'fushi'),
        const <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      expect(t.calls.last.step, contains('worker_run.sh'));
      expect(t.calls.last.step, isNot(contains('DIST_SCRATCH_DIR')));
      await node.close();

      final SshSchedRemote scratched = make(
        const DistWorkerConfig(
          name: 'linux',
          kind: DistWorkerKind.sshTrusted,
          platform: DistPlatform.linux,
          host: 'me@linux',
          scratchDir: '/data/scratch',
        ),
      );
      addTearDown(scratched.close);
      await scratched.ready(0, _snapA, log: log);
      await scratched.run(
        0,
        const SchedTestWork(package: 'fushi'),
        const <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      expect(t.calls.last.step, contains('worker_run.sh'));
      expect(
        t.calls.last.step,
        contains('DIST_SCRATCH_DIR=${shellQuote('/data/scratch')} '),
      );
      // A trusted batch is sent its exit line's nonce in its environment
      // (worker_proc.sh takes it out before the work starts, BUG-5974).
      expect(t.calls.last.step, contains('DIST_EXIT_NONCE=$_nonce '));
    });

    test('a take worker_slot.sh refused for leftovers it could not end is '
        'leftovers', () async {
      t.reply = (_Call c) => !c.isGit && c.step.contains('bash -s -- take')
          ? _fail(
              2,
              'no worker_kill.sh in /x to end what is left\n'
              'error: take of /x: what is left there was not ended\n',
            )
          : trusted(c);
      await expectLater(
        node.ready(0, _snapA, log: log),
        throwsA(
          isA<SchedRemoteFailure>().having(
            (SchedRemoteFailure f) => f.kind,
            'kind',
            SchedRemoteFailureKind.leftovers,
          ),
        ),
      );
    });

    test('a reclaim asks worker_slot.sh to end the leftovers even for its '
        'own owner; a first take does not', () async {
      final SchedRemoteSlotClaim dead =
          SchedRemoteClaims(claimsDir, owner: 'scheduler D (died)').slot(
            node: 'mac',
            host: 'me@mac',
            checkout: schedRemoteCheckout(mac, 1),
          );
      expect(dead.tryClaim(), isTrue);
      dead.write(
        const SchedRemoteSlotRecord(
          tenure: '20261204-120000-dddd',
          held: true,
          inUse: true,
        ),
      );
      dead.unclaim();
      await node.ready(1, _snapA, log: log);
      await node.ready(0, _snapA, log: log);
      final List<String> takes = <String>[
        for (final _Call c in t.calls)
          if (!c.isGit && c.step.contains('bash -s -- take')) c.step,
      ];
      expect(takes, hasLength(2));
      expect(takes[0], contains(' 20261204-120000-dddd 0 reclaim'));
      expect(takes[1], isNot(contains('reclaim')));
    });

    test('a batch whose ssh dropped makes the next take a reclaim of its own '
        'held lock (BUG-5980)', () async {
      await node.ready(0, _snapA, log: log);
      t.reply = (_Call c) => !c.isGit && c.step.contains('worker_run.sh')
          ? _fail(255, '', '{"type":"start"}\n')
          : trusted(c);
      final SchedRemoteResult r = await node.run(
        0,
        const SchedTestWork(package: 'fushi'),
        <String>['test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      expect(r.infra, contains('ssh connection failed'));
      t.reply = trusted;
      await node.ready(0, _snapA, log: log);
      final List<String> takes = <String>[
        for (final _Call c in t.calls)
          if (!c.isGit && c.step.contains('bash -s -- take')) c.step,
      ];
      expect(takes, hasLength(2));
      expect(takes[0], isNot(contains('reclaim')));
      expect(takes[1], contains(' 0 reclaim handover'));
      await node.ready(0, _snapA, log: log);
      expect(
        t.calls.where(
          (_Call c) => !c.isGit && c.step.contains('bash -s -- take'),
        ),
        hasLength(2),
        reason: 'settled by the reclaim: no further take',
      );
    });

    test('take sends worker_slot.sh; every step checks the tenure owns the '
        'lock', () async {
      await node.ready(1, _snapA, log: log);
      final String tenure = node.tenureOf(1)!;
      // develop's worker files go first, under their version; never a
      // snapshot's own.
      final String scripts = schedTrustedScriptsDir(_files.version);
      final _Call install = t.calls.first;
      expect(install.stdin, schedTrustedInstallScript(_files));
      final _Call take = t.calls[1];
      expect(take.step, contains('fushi-dist/work-2'));
      expect(take.step, contains('bash -s -- take'));
      expect(take.step, contains('DIST_SCRIPTS=$scripts '));
      // ... and once the lock is its own, the version is pinned in it.
      expect(
        take.step,
        endsWith(
          '$tenure 0 handover && ${schedTrustedPinCommand(_files.version)}',
        ),
      );
      expect(take.stdin, _slotScript);
      expect(t.pushes.single.args, contains('me@mac:fushi-dist/work-2'));
      // Review of #4872: the checkout is the prepare's first phase (under
      // worker_watch.sh, the checkout's holder from its first command on),
      // never a step of its own; the prepare checks the lock is the
      // tenure's, and names the tenure for the script to check it again.
      expect(
        t.calls.where((_Call c) => !c.isGit && c.step.contains('checkout -q')),
        isEmpty,
      );
      final _Call prepare = t.calls.firstWhere(
        (_Call c) => !c.isGit && c.step.contains('worker_prepare.sh'),
      );
      expect(prepare.step, contains('lock/owner 2>/dev/null)" != $tenure ]'));
      expect(prepare.step, contains('DIST_TENURE=$tenure '));
      expect(prepare.step, endsWith('worker_prepare.sh $_a'));
      expect(prepare.step, contains("HTTPS_PROXY='http://p:1'"));
      expect(prepare.step, contains('bash $scripts/worker_prepare.sh'));
      expect(prepare.step, contains('DIST_CHECKOUT="\$HOME"/'));
      expect(prepare.step, contains('DIST_NATIVE_PEER="\$HOME"/'));
      expect(node.runsItests, isTrue);

      await node.run(
        1,
        const SchedTestWork(package: 'fushi', itest: true),
        <String>['integration_test/a_test.dart'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: log,
      );
      expect(t.calls.last.step, contains('bash $scripts/worker_run.sh itest'));
      expect(t.calls.last.step, contains(tenure));
      expect(t.calls.last.step, contains('DIST_TENURE=$tenure '));

      // The ceiling goes to the worker; what its work took comes back and
      // is not output of the step: its peak on stderr, that its sampler
      // ended it in its exit line with its code -- a 0 as flutter test
      // exits on the sampler's TERM (BUG-5993).
      t.reply = (_Call c) => c.step.contains('worker_analyze.sh')
          ? (
              out: 'No issues found!\n$_exit 0 over-cap=13928/14100\n',
              err:
                  '::fushi-dist mem-room:: 11200\n'
                  '::fushi-dist peak-mb:: 14100\n',
              exit: 0,
            )
          : trusted(c);
      final List<String> logged = <String>[];
      final SchedRemoteResult capped = await node.run(
        1,
        const SchedAnalyzeWork(
          options: <String>[],
          paths: <String>['fushi/lib'],
          tool: 'flutter',
          dir: 'fushi',
        ),
        const <String>['fushi/lib'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: logged.add,
        memory: const SchedRemoteMemory(
          capMb: 13928,
          needMb: 9984,
          floorMb: 2048,
        ),
      );
      expect(
        t.calls.last.step,
        contains(
          'DIST_MEM_CAP_MB=13928 DIST_MEM_NEED_MB=9984 '
          'DIST_MEM_FLOOR_MB=2048 DIST_EXIT_NONCE=$_nonce DIST_TENURE=$tenure DIST_CHECKOUT=',
        ),
      );
      expect(capped.peakMb, 14100);
      expect(capped.memRoomMb, 11200);
      expect(capped.overCap, (capMb: 13928, seenMb: 14100));
      expect(capped.exitCode, 0);
      expect(capped.memShort, isNull);

      // The same end said only on stderr (an older worker's line) is no
      // word on it: the exit line alone says how the work ended.
      t.reply = (_Call c) => c.step.contains('worker_analyze.sh')
          ? (
              out: 'No issues found!\n$_exit 0\n',
              err: '::fushi-dist over-cap:: 13928 14100\n',
              exit: 0,
            )
          : trusted(c);
      final SchedRemoteResult sideways = await node.run(
        1,
        const SchedAnalyzeWork(
          options: <String>[],
          paths: <String>['fushi/lib'],
          tool: 'flutter',
          dir: 'fushi',
        ),
        const <String>['fushi/lib'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: (_) {},
      );
      expect(sideways.overCap, isNull);
      expect(sideways.infra, isNull);
      expect(sideways.exitCode, 0);

      // Its work ran and no exit line came (cut on the way): ssh's 0 is no
      // verdict (BUG-5993).
      t.reply = (_Call c) => c.step.contains('worker_analyze.sh')
          ? (out: 'No issues found!\n', err: '', exit: 0)
          : trusted(c);
      final SchedRemoteResult lost = await node.run(
        1,
        const SchedAnalyzeWork(
          options: <String>[],
          paths: <String>['fushi/lib'],
          tool: 'flutter',
          dir: 'fushi',
        ),
        const <String>['fushi/lib'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: (_) {},
      );
      expect(lost.infra, contains('its exit line never came'));

      // The machine had no room for it: nothing ran, and it says why.
      t.reply = (_Call c) => c.step.contains('worker_analyze.sh')
          ? (
              out: '',
              err: '::fushi-dist mem-short:: 9984 9908 1000 2048\n',
              exit: 77,
            )
          : trusted(c);
      final SchedRemoteResult refused = await node.run(
        1,
        const SchedAnalyzeWork(
          options: <String>[],
          paths: <String>['fushi/lib'],
          tool: 'flutter',
          dir: 'fushi',
        ),
        const <String>['fushi/lib'],
        timeout: const Duration(minutes: 1),
        onLine: (_) {},
        log: logged.add,
        memory: const SchedRemoteMemory(
          capMb: 13928,
          needMb: 9984,
          floorMb: 2048,
        ),
      );
      expect(refused.memShort, (
        needMb: 9984,
        availMb: 9908,
        heldMb: 1000,
        floorMb: 2048,
      ));
      expect(refused.infra, contains('9908 MB available'));
      t.reply = trusted;

      await node.release(1);
      expect(t.calls.last.step, contains('bash -s -- drop'));
      expect(t.calls.last.step, endsWith(tenure));
    });

    test('a slot runs the worker files its take installed until it is '
        'taken again', () async {
      SchedWorkerFiles have = _files;
      final SshSchedRemote pinned = SshSchedRemote(
        mac,
        slotScript: _slotScript,
        workerFiles: () => (files: have, why: null),
        claims: claims,
        start: t.start,
        killTree: (Process p) async => p.kill(),
      );
      await pinned.ready(1, _snapA, log: log);
      Future<String> analyze() async {
        await pinned.run(
          1,
          const SchedAnalyzeWork(
            options: <String>[],
            paths: <String>['fushi/lib'],
            tool: 'flutter',
            dir: 'fushi',
          ),
          const <String>['fushi/lib'],
          timeout: const Duration(minutes: 1),
          onLine: (_) {},
          log: log,
        );
        return t.calls.last.step;
      }

      final String a = schedTrustedScriptsDir(_files.version);
      expect(await analyze(), contains('bash $a/worker_analyze.sh'));
      // The daemon reads a newer set: the tenure's steps keep theirs.
      final SchedWorkerFiles newer = SchedWorkerFiles(
        version: 'e' * 40,
        files: _files.files,
      );
      have = newer;
      // A probe meanwhile installs it on the machine (the next take's).
      t.reply = (_Call c) => c.step.contains('flutter --version')
          ? _ok('flutter=3.50.0\nfree_disk_gb=300\n')
          : trusted(c);
      await pinned.probe();
      t.reply = trusted;
      expect(await analyze(), contains('bash $a/worker_analyze.sh'));
      // The next ready takes again, with the new set, and pins that.
      await pinned.ready(1, _snapA, log: log);
      final String b = schedTrustedScriptsDir(newer.version);
      final _Call take = t.calls.lastWhere(
        (_Call c) => c.step.contains('bash -s -- take'),
      );
      expect(take.step, contains('DIST_SCRIPTS=$b '));
      expect(await analyze(), contains('bash $b/worker_analyze.sh'));
    });

    test('probe asks flutter and df under the configured PATH', () async {
      t.reply = (_Call c) => _ok(
        'flutter=3.50.0\nfree_disk_gb=300\nmem_total_mb=16384\n'
        'mem_idle_mb=11500\nload_milli=2300\n',
      );
      final SchedProbe p = await node.probe();
      // develop's worker files go first (once), then the probe proper.
      expect(t.calls, hasLength(2));
      expect(t.calls.first.stdin, schedTrustedInstallScript(_files));
      expect(t.calls.last.step, contains('mem_total_mb='));
      expect(p.memTotalMb, 16384);
      // What its admission could grant with no fushi work there, read by
      // the installed worker_proc.sh (decision
      // infra-sched-remote-limit-vs-admission).
      expect(t.calls.last.step, contains('mem_idle_mb='));
      expect(t.calls.last.step, contains('/worker_proc.sh'));
      expect(t.calls.last.step, contains('wp_mem_idle_mb'));
      expect(p.memIdleMb, 11500);
      expect(t.calls.last.step, contains('load_milli='));
      expect(p.loadMilli, 2300);
      expect(t.calls.last.step, startsWith('export PATH="\$HOME/flutter/bin'));
      expect(t.calls.last.step, contains('flutter --version'));
      expect(p.flutterVersion, '3.50.0');
      expect(p.freeDiskGb, 300);
      expect(p.unhealthyWhy, isNull);
    });

    test('a trusted worker that lacks what its prepare needs, or a daemon '
        'without develop\'s worker files, is no place to run', () async {
      // Known at the first probe: the files are installed before it, and
      // the probe asks the installed worker_prepare.sh.
      t.reply = (_Call c) =>
          _ok('flutter=3.50.0\nfree_disk_gb=300\nprepare_missing=python\n');
      expect(
        (await node.probe()).unhealthyWhy,
        contains('missing python, which its worker_prepare.sh needs'),
      );
      expect(
        t.calls.last.step,
        contains('d=${schedTrustedScriptsDir(_files.version)};'),
      );
      expect(
        t.calls.last.step,
        contains('bash "\$d/worker_prepare.sh" --missing'),
      );

      final SshSchedRemote bare = SshSchedRemote(
        mac,
        slotScript: _slotScript,
        workerFiles: () => (files: null, why: 'develop unreachable'),
        claims: claims,
        start: t.start,
        killTree: (Process p) async => p.kill(),
      );
      t.reply = (_Call c) => _ok('flutter=3.50.0\nfree_disk_gb=300\n');
      // Its own reason, not the machine's: the probe (shared by every
      // scheduler of the machine) does not carry it, ownWhy says it live.
      expect((await bare.probe()).unhealthyWhy, isNull);
      expect(bare.ownWhy, contains('develop unreachable'));
      expect(node.ownWhy, isNull);
      t.calls.clear();
      t.reply = trusted;
      await expectLater(
        bare.ready(0, _snapA, log: log),
        throwsA(
          isA<SchedRemoteFailure>().having(
            (SchedRemoteFailure f) => '$f',
            'text',
            contains('a snapshot\'s own are never run'),
          ),
        ),
      );
      // Nothing was taken, pushed or run.
      expect(t.calls, isEmpty);
    });

    test(
      'probe with executables sends worker_slot.sh and asks `exes`',
      () async {
        t.reply = (_Call c) =>
            _ok('flutter=3.50.0\nfree_disk_gb=300\nexes=ffmpeg\n');
        final SchedProbe p = await node.probe(executables: true);
        expect(t.calls.last.step, contains('; bash -s -- exes '));
        for (final String spec in schedExeProbeSpecs()) {
          expect(t.calls.last.step, contains(spec));
        }
        expect(t.calls.last.stdin, _slotScript);
        expect(p.executables, <String>{'ffmpeg'});
        expect(node.capabilities, <String>{kDistItestCapability});
      },
    );
  });

  test('createSchedRemotes: every non-local worker is one node', () {
    final Directory dir = Directory.systemTemp.createTempSync('sched_remote_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File config = File('${dir.path}/workers.local.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'workers': <Object?>[
            <String, Object?>{'name': 'here', 'kind': 'local', 'os': 'windows'},
            <String, Object?>{
              'name': 'mac',
              'kind': 'ssh-trusted',
              'os': 'macos',
              'host': 'me@mac',
              'slots': 3,
            },
            <String, Object?>{
              'name': 'friend',
              'kind': 'ssh-shim',
              'os': 'windows',
              'host': 'u@friend',
            },
          ],
        }),
      );
    List<SchedRemoteEntry> entries() => createSchedRemotes(
      config.absolute.path,
      slotScript: _slotScript,
      workerFiles: _haveFiles,
      claims: claims,
    );
    final List<SchedRemoteEntry> asked = entries();
    final List<SchedRemote> nodes = <SchedRemote>[
      for (final SchedRemoteEntry e in asked) e.make(),
    ];
    expect(
      nodes.map((SchedRemote n) => n.name),
      asked.map((SchedRemoteEntry e) => e.name),
    );
    // The entry whose text changed is the only one whose spec does.
    config.writeAsStringSync(
      config.readAsStringSync().replaceFirst('u@friend', 'u@other'),
    );
    final List<SchedRemoteEntry> edited = entries();
    expect(edited.first.spec, asked.first.spec);
    expect(edited.last.spec, isNot(asked.last.spec));
    expect(nodes.map((SchedRemote n) => '${n.name}:${n.slots}'), <String>[
      'mac:3',
      'friend:1',
    ]);
    expect(
      () => createSchedRemotes(
        '${dir.absolute.path}/missing.json',
        slotScript: _slotScript,
        workerFiles: _haveFiles,
        claims: claims,
      ),
      throwsFormatException,
    );
    config.writeAsStringSync('{"workers": [{"name": "x"}]}');
    expect(
      () => createSchedRemotes(
        config.absolute.path,
        slotScript: _slotScript,
        workerFiles: _haveFiles,
        claims: claims,
      ),
      throwsFormatException,
    );
  });

  test('the bin sweep keeps the build being launched however its path is '
      'spelled, and deletes only the others older than the cutoff', () {
    final Directory tmp = Directory.systemTemp.createTempSync('sched_bin_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    // Made as the launcher makes them: '<bin>/<name>' (on Windows the
    // temp directory is spelled with '\', listSync adds '\<name>').
    final Directory bin = Directory('${tmp.path}/sched/bin')
      ..createSync(recursive: true);
    final DateTime old = DateTime.now().subtract(const Duration(days: 30));
    final File dill = File('${bin.path}/h.dill')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(old);
    final Directory res = Directory('${bin.path}/h.res')..createSync();
    File('${res.path}/slot.sh')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(old);
    final File gone = File('${bin.path}/g.dill')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(old);
    final File fresh = File('${bin.path}/f.dill')..writeAsStringSync('x');
    schedSweepBin(
      bin,
      keep: <FileSystemEntity>[dill, res],
      cutoff: DateTime.now().subtract(const Duration(days: 7)),
    );
    expect(dill.existsSync(), isTrue);
    expect(res.existsSync(), isTrue);
    expect(gone.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
  });

  test('the daemon takes a trusted slot with its bundled worker_slot.sh '
      'and reads no file to do it', () async {
    // The daemon runs from <state>/sched/bin with <state>/sched as its cwd
    // (sched_launch.dart): nothing of the checkout is reachable by a
    // relative path there (2026-11-30: `take on self-linux#1:
    // PathNotFoundException: tool/dist_test/worker_slot.sh`). Now the
    // script is loaded once from the bundle and travels as content: with
    // the bundle gone afterwards, the take still sends it.
    final String toolDir = File('tool').absolute.path;
    final Directory tmp = Directory.systemTemp.createTempSync('sched_res_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final Directory bin = Directory('${tmp.path}/sched/bin')
      ..createSync(recursive: true);
    final Directory res = schedBundleResources(
      toolDir: toolDir,
      bin: bin,
      hash: 'h',
    );
    for (final String rel in kSchedResourceFiles) {
      expect(File('${res.path}/$rel').existsSync(), isTrue, reason: rel);
    }
    final File config = File('${tmp.path}/workers.local.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'workers': <Object?>[
            <String, Object?>{
              'name': 'linux',
              'kind': 'ssh-trusted',
              'os': 'linux',
              'host': 'me@linux',
              'slots': 2,
            },
          ],
        }),
      );
    final SchedResources loaded = SchedResources.load(res.path);
    res.deleteSync(recursive: true);
    t.reply = (_Call c) => !c.isGit && c.step.contains('bash -s -- take')
        ? _ok('locked\n')
        : _ok();
    final SchedRemoteEntry entry = createSchedRemotes(
      config.path,
      slotScript: loaded.slotScript,
      workerFiles: _haveFiles,
      claims: claims,
      start: t.start,
      killTree: (Process p) async => p.kill(),
    ).single;
    final SchedRemote linux = entry.make();
    await linux.ready(1, _snapA, log: log);
    final _Call take = t.calls.firstWhere(
      (_Call c) => !c.isGit && c.step.contains('bash -s -- take'),
    );
    expect(take.stdin, _slotScript);

    // Relative paths are refused, not resolved against the cwd.
    expect(() => SchedResources.load('tool'), throwsStateError);
    expect(
      () => createSchedRemotes(
        'workers.local.json',
        slotScript: _slotScript,
        workerFiles: _haveFiles,
        claims: claims,
      ),
      throwsFormatException,
    );
  });
}
