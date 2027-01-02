// tests-for-changes: tool/cloud_session/*
// The jobs of a writing session through a mailbox (sched_session_queue.dart):
// a real bare repository, both ends, and schedulers that say what the test
// tells them to.
@TestOn('vm')
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_cloud_box.dart';
import '../../tool/sched/sched_launch.dart' show schedDartExecutable;
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_quick.dart';
import '../../tool/sched/sched_session_queue.dart';
import '../../tool/sched/sched_stats.dart';
import '../../tool/sched/sched_work.dart';

const String _desk = 'd20261230x01234567';

/// More than fits before a machine elsewhere has the source.
const int _long = 3600000;

class _Client implements SchedClient {
  final List<_Job> jobs = <_Job>[];

  /// Has a slot now: takes what asks for one at once.
  bool free = false;
  @override
  SchedJobHandle submit(SchedJobRequest r) {
    final _Job job = _Job(r);
    final Duration? waitMax = r.waitMax;
    if (!free && waitMax != null && waitMax < const Duration(seconds: 5)) {
      job.stream.add(
        const SchedJobEnded(SchedHopeless(Duration(hours: 1), Duration.zero)),
      );
    } else {
      jobs.add(job);
    }
    return job;
  }

  @override
  DateTime? since;
  @override
  bool handedOver = false;

  bool closed = false;
  @override
  Future<void> close() async => closed = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Job implements SchedJobHandle {
  _Job(this.request);
  final SchedJobRequest request;
  final StreamController<SchedJobEvent> stream =
      StreamController<SchedJobEvent>();
  @override
  Stream<SchedJobEvent> get events => stream.stream;
  bool cancelled = false;
  @override
  void cancel() {
    cancelled = true;
    unawaited(stream.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  void ran(List<int> units, {int code = 0, String node = 'codex-1'}) {
    final String task = 't${units.first}';
    stream
      ..add(SchedRemoteStarted(task: task, node: node, slot: 0, units: units))
      ..add(SchedRemoteLine(task, 'test output'))
      ..add(
        SchedRemoteDone(
          task: task,
          node: node,
          exitCode: code,
          ran: const Duration(seconds: 1),
        ),
      );
  }
}

/// 两端各用真的 git 信箱走一遍，合在一个文件里要四分钟。
enum SessionQueuePart {
  /// 提交、排队、换调度器、退回本机。
  jobs,

  /// 没人受理、推送迟到落地、读不到信箱。
  unanswered,

  /// 信箱断开、放手与取消。
  released,
}

/// 提交、排队、换调度器、退回本机。
void main() => schedSessionQueueTests(SessionQueuePart.jobs);

void schedSessionQueueTests(SessionQueuePart part) {
  late Directory dir;
  late String remote;
  late CloudBox box;
  late String tree;
  late _Client shared;
  late _Client local;
  late SessionQueue queue;
  late SchedPaces paces;

  /// What both ends measure silence by. It stands still but where a test moves
  /// it, so a machine that takes seconds for one git loses no job by it.
  Duration clock = Duration.zero;
  final List<String> logs = <String>[];
  final List<SessionJob> started = <SessionJob>[];
  final Map<SessionJob, List<SchedJobEvent>> said =
      <SessionJob, List<SchedJobEvent>>{};

  SessionQueue owner({Duration leaseKept = kSessionLeaseKept}) => SessionQueue(
    box,
    () async => shared,
    logs.add,
    records: Directory('${dir.path}/jobs'),
    leaseKept: leaseKept,
    clock: () => clock,
    tellEvery: const Duration(milliseconds: 100),
  );
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('queue-test-');
    remote = '${dir.path}/mail.git';
    box = CloudBox(repo: '${dir.path}/owner.git', remote: remote, scratch: dir);
    await box.git(<String>['init', '--bare', '--quiet', remote], at: dir.path);
    tree = (await box.git(<String>[
      'mktree',
    ], input: '100644 blob ${await box.store('working tree')}\tfile\n')).trim();
    shared = _Client();
    local = _Client();
    paces = SchedPaces();
    queue = owner();
  });
  tearDown(() async {
    for (final SessionJob j in started) {
      j.cancel();
    }
    started.clear();
    logs.clear();
    said.clear();
    await endSessionJobs();
    for (final _Job j in shared.jobs) {
      j.cancel();
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await box.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // A git just ended still holds a file (Windows).
    }
  });

  SchedJobRequest request({
    List<int> units = const <int>[1],
    int weightMs = _long,
    Duration? waitMax,
    String? runKey,
    String? urgent,
  }) => SchedJobRequest(
    kind: SchedJobKind.test,
    label: 'test',
    cwd: dir.path,
    worktreeRoot: null,
    units: <SchedUnit>[
      for (final int u in units)
        SchedUnit(id: u, path: 'test/x_test.dart', weightMs: weightMs),
    ],
    work: const SchedTestWork(package: 'fushi'),
    localBookMb: 512,
    localCapMb: 8192,
    worktreeExclusive: false,
    waitMax: waitMax,
    runKey: runKey,
    urgent: urgent,
    snapshot: SchedSnapshot(
      repoRoot: box.repo,
      commit: 'unused',
      base: 'unused',
      tree: tree,
    ),
  );
  SessionJob start(
    SchedJobRequest r, {
    bool here = true,
    Duration admit = const Duration(minutes: 1),
    Duration renew = const Duration(minutes: 1),
    Duration silent = const Duration(minutes: 1),
  }) {
    final SessionJob job = SessionJob(
      (box: remote, desk: _desk),
      r,
      <String>{'codex-1', 'cloud-1'},
      local: here ? local : null,
      timing: SessionTiming(
        poll: const Duration(milliseconds: 100),
        admit: admit,
        renew: renew,
        silent: silent,
        clock: () => clock,
      ),
      records: Directory('${dir.path}/sent'),
      paces: () => paces,
    );
    started.add(job);
    job.events.listen((said[job] = <SchedJobEvent>[]).add);
    return job;
  }

  /// Looks into the mailbox as the owner's machine does, until [ready].
  Future<void> until(
    FutureOr<bool> Function() ready, {
    bool serving = true,
  }) async {
    final Stopwatch wall = Stopwatch()..start();
    while (!await ready()) {
      if (serving) {
        try {
          final Map<String, String> tips = await box.tips();
          queue
            ..poll(tips)
            ..poll(tips);
        } on CloudBoxError {
          // The next look.
        }
      }
      if (wall.elapsed.inSeconds > 60) {
        fail(
          'timeout: ${<Object?>[for (final List<SchedJobEvent> l in said.values)
            for (final SchedJobEvent e in l) e is SchedNote
                  ? e.text
                  : e is SchedJobEnded
                  ? e.reason
                  : e.runtimeType]}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  bool over(SessionJob j) => said[j]!.any(
    (SchedJobEvent e) => e is SchedJobDone || e is SchedJobEnded,
  );
  Object? endOf(SessionJob j) =>
      said[j]!.whereType<SchedJobEnded>().firstOrNull?.reason;
  Future<Iterable<String>> branches(String suffix) async =>
      (await box.tips()).keys.where((String b) => b.endsWith(suffix));

  /// The mailbox cannot be reached for as long as [body] takes.
  Future<void> cutOff(Future<void> Function() body) async {
    final Directory away = Directory(remote).renameSync('$remote.away');
    try {
      await body();
    } finally {
      away.renameSync(remote);
    }
  }

  /// Pushes to branches of the shell pattern [refs] fail, and are noted down
  /// for [land]. Their objects are there all the same.
  File refuse(String refs) {
    File('$remote/objects/info/alternates')
      ..createSync(recursive: true)
      ..writeAsStringSync('${box.repo}/objects\n');
    final File hook = File('$remote/hooks/pre-receive')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'while read old new ref; do case "\$ref" in\n'
        '  $refs) echo "\$new \$ref" >> late; exit 1;;\n'
        'esac; done; exit 0\n',
      );
    if (!Platform.isWindows) {
      Process.runSync('chmod', <String>['+x', hook.path]);
    }
    return hook;
  }

  List<String> refused() {
    final File f = File('$remote/late');
    return f.existsSync() ? f.readAsLinesSync() : <String>[];
  }

  /// The first push that failed gets there after all.
  Future<void> land() async {
    final [String sha, String ref] = refused().first.split(' ');
    await box.git(<String>['update-ref', ref, sha], at: remote);
  }

  /// The owner's machine looks [times] more, each with time to act on it.
  Future<void> looks(int times) async {
    for (int i = 0; i < times; i++) {
      queue.poll(await box.tips());
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }

  // A request's own branch, none of the others of its job.
  final String requests = '*-job-${'?' * 16}-${'?' * 13}';

  if (part == SessionQueuePart.jobs) {
    group('字段', () {
      // One value other than the default for every field there is: a field added
      // to the wire has none here, and this fails until it is carried.
      final Map<String, Object?> every = <String, Object?>{
        'id': 'x',
        'kind': 'test',
        'label': 'l',
        'cwd': Directory.systemTemp.path,
        'worktreeRoot': Directory.systemTemp.path,
        'units': <Object?>[
          <String, Object?>{'id': 1, 'path': 'test/x_test.dart', 'weightMs': 9},
        ],
        'work': const SchedTestWork(package: 'fushi').toJson(),
        'localBookMb': 1,
        'localBookMeasured': true,
        'localCapMb': 8192,
        'localAllowed': false,
        'snapshot': SchedSnapshot(
          repoRoot: Directory.systemTemp.path,
          commit: 'c',
          base: 'b',
          tree: 't',
        ).toJson(),
        'flutterVersion': '3.50.3',
        'prepareKey': 'p',
        'nodes': <String>['codex-1'],
        'light': true,
        'worktreeExclusive': true,
        'runKey': 'key',
        'waitMaxMs': 600000,
        'maxRunMs': 700000,
        'priority': 'gate',
        'urgent': 'every run hangs',
        'locksWorktree': true,
        'soFar': SchedSoFar(
          begun: DateTime.fromMillisecondsSinceEpoch(1798720000000),
          avoid: const <int, Map<String, String>>{
            1: <String, String>{'codex-1': 'cut short there'},
          },
        ).toJson(),
      };

      test('每个 submit 字段都有样本，经请求来回一趟不丢', () {
        // Since when it is wanted is its client's to say (SchedClient.since), not
        // the request's.
        expect(<String>{
          ...every.keys,
          'sinceMs',
        }, kSchedMessageFields['submit']!.toSet());
        final _Json back = schedSubmitOf(
          'x',
          schedRequestOf(SchedSubmitWire.fromJson(every)),
        ).toJson();
        expect(back, <String, Object?>{'t': 'submit', ...every});
      });

      test('会话说的字段原样到本机，本机自己定的一个不认', () {
        final _Json mine = <String, Object?>{
          for (final MapEntry<String, Object?> e in every.entries)
            if (!kSessionOwnerFields.contains(e.key)) e.key: e.value,
        };
        final SchedSnapshot source = SchedSnapshot(
          repoRoot: Directory.systemTemp.path,
          commit: 'abc',
          tree: 'tree',
          base: 'abc',
        );
        final SchedJobRequest r = sessionRequest(mine, source, desk: _desk);
        final _Json got = schedSubmitOf('', r).toJson();
        for (final String field in mine.keys) {
          expect(
            got[field],
            field == 'runKey' ? '$_desk key' : mine[field],
            reason: field,
          );
        }
        expect(r.cwd, source.repoRoot);
        expect(r.priority, SchedPriority.normal);
        expect(r.localAllowed, isFalse);
        expect(r.urgent, 'every run hangs');
        void refused(Map<String, Object?> change) => expect(
          () => sessionRequest(
            <String, Object?>{...mine, ...change},
            source,
            desk: _desk,
          ),
          throwsFormatException,
          reason: '$change',
        );
        for (final String field in <String>[...kSessionOwnerFields, 'newer']) {
          refused(<String, Object?>{field: every[field] ?? 'x'});
        }
        // A reason others read in --status and the log.
        for (final Object? urgent in <Object?>[
          true,
          1,
          <String>['x'],
          '',
          'yes',
          'x' * 1001,
        ]) {
          refused(<String, Object?>{'urgent': urgent});
        }
        String? reason(String urgent) => sessionRequest(
          <String, Object?>{...mine, 'urgent': urgent},
          source,
          desk: _desk,
        ).urgent;
        expect(
          reason('hangs\u001b[2J\nqueued #1\u202e\u0000 all'),
          'hangs [2J queued #1 all',
        );
        expect(reason('x' * 1000)!.length, lessThan(200));
        expect(
          sessionRequest(
            <String, Object?>{...mine}..remove('urgent'),
            source,
            desk: _desk,
          ).urgent,
          isNull,
        );
        for (final String n in <String>[
          'local',
          'self-linux',
          'cloud-17',
          'codex-0',
        ]) {
          refused(<String, Object?>{
            'nodes': <String>['cloud-1', n],
          });
        }
        // What a worker would refuse counts against the machine once it is there.
        for (final String path in <String>[
          '../x_test.dart',
          'test/a b_test.dart',
          '',
        ]) {
          refused(<String, Object?>{
            'units': <Object?>[
              <String, Object?>{'id': 1, 'path': path, 'weightMs': 9},
            ],
          });
        }
        for (final SchedWork work in <SchedWork>[
          const SchedTestWork(package: '../x'),
          const SchedTestWork(package: 'fushi', flutterArgs: <String>[r'$(x)']),
          const SchedTestWork(package: 'fushi', itest: true),
          const SchedAnalyzeWork(
            options: <String>['--write'],
            paths: <String>[],
          ),
          const SchedAnalyzeWork(options: <String>[], paths: <String>['../x']),
          const SchedNativeWork(crate: '../x', suite: NativeSuite.cargo),
          const SchedGuestWork(repo: 'x', dir: '', verb: 'v', args: <String>[]),
        ]) {
          refused(<String, Object?>{'work': work.toJson()});
        }
        refused(<String, Object?>{
          'work': <String, Object?>{
            'type': 'build',
            'tool': 'flutter',
            'args': <String>['ios'],
            'toolchain': 'macos',
          },
        });
        expect(
          sessionRequest(
            <String, Object?>{
              ...mine,
              'work': <String, Object?>{
                'type': 'build',
                'tool': 'flutter',
                'args': <String>['apk', '--release'],
                'toolchain': 'android',
              },
            },
            source,
            desk: _desk,
          ).kind,
          SchedJobKind.build,
        );
      });
    });

    test('两份提交互不相干，不重放，取消只停自己，结果和日志都回来', () async {
      await queue.beat();
      final SessionJob a = start(request()), b = start(request());
      await until(() => shared.jobs.length == 2);
      for (final _Job j in shared.jobs) {
        expect(j.request.nodes, <String>{'cloud-1', 'codex-1'});
        final SchedSnapshot s = j.request.snapshot!;
        expect(
          await box.git(<String>['show', '${s.commit}:file'], at: s.repoRoot),
          'working tree',
        );
      }
      b.cancel();
      await until(() => shared.jobs.any((_Job j) => j.cancelled));
      shared.jobs.singleWhere((_Job j) => !j.cancelled)
        ..ran(<int>[1], code: 1)
        ..stream.add(const SchedJobDone());
      await until(() => over(a) && !queue.busy);
      expect(said[a]!.whereType<SchedRemoteLine>().single.line, 'test output');
      expect(said[a]!.whereType<SchedRemoteDone>().single.exitCode, 1);
      expect(shared.jobs, hasLength(2));
      expect(local.jobs, isEmpty);
      // The other one's place is what a rerun may have.
      a.more(
        const <SchedUnit>[
          SchedUnit(id: 2, path: 'test/x_test.dart', weightMs: _long),
        ],
        avoid: const <int, String>{2: 'codex-1'},
      );
      await until(() => shared.jobs.length == 3);
      expect(shared.jobs.last.request.nodes, <String>{'cloud-1'});
      shared.jobs.last.stream
        ..add(const SchedUnplaceable(units: <int>[2], why: 'no slot'))
        ..add(const SchedJobDone());
      await until(() => local.jobs.isNotEmpty);
      final SchedJobRequest here = local.jobs.single.request;
      expect(here.units.single.id, 2);
      expect(here.snapshot, isNull);
      expect(here.nodes, <String>{'local'});
      local.jobs.single.stream.add(const SchedJobDone());
      await until(() => said[a]!.whereType<SchedJobDone>().length == 2);
      expect(endOf(a), isNull);
    }, timeout: const Timeout(Duration(minutes: 4)));

    // 2026-12-31：作业一旦被收下，会话就只看得到「受理了」，六个作业收下后一小时
    // 没有任何消息，不知道排在第几、在等什么。
    test('边跑边知道排到哪、在等什么，跑完的批次当场交回；最后的结果里不再重复', () async {
      await queue.beat();
      final SessionJob a = start(request(units: <int>[1, 2]));
      await until(() => shared.jobs.isNotEmpty);
      final _Job there = shared.jobs.single;
      there.stream.add(
        const SchedQueued(
          ahead: 3,
          eta: Duration(minutes: 4),
          why: 'on the way: cloud-1 (about 4 min)',
        ),
      );
      await until(() => said[a]!.whereType<SchedQueued>().isNotEmpty);
      final SchedQueued q = said[a]!.whereType<SchedQueued>().single;
      expect((q.ahead, q.eta), (3, const Duration(minutes: 4)));
      expect(
        sessionJobLines(records: Directory('${dir.path}/sent')).single,
        contains(
          'queued, 3 ahead, about 4 min (on the way: cloud-1 (about 4 min))',
        ),
      );
      there
        ..ran(<int>[1])
        ..stream.add(const SchedUnplaceable(units: <int>[2], why: 'no slot'));
      await until(() => said[a]!.whereType<SchedRemoteDone>().isNotEmpty);
      expect(over(a), isFalse);
      expect(local.jobs, isEmpty, reason: '退回的那份等作业结束再安排');
      expect(
        sessionJobLines(records: Directory('${dir.path}/sent')).single,
        endsWith('running'),
      );
      there.ran(<int>[3], node: 'cloud-1');
      there.stream.add(const SchedJobDone());
      await until(() => local.jobs.isNotEmpty);
      expect(
        said[a]!.whereType<SchedRemoteDone>().map(
          (SchedRemoteDone e) => e.task,
        ),
        <String>['t1', 't3'],
      );
      expect(said[a]!.whereType<SchedRemoteLine>(), hasLength(2));
      expect(local.jobs.single.request.units.single.id, 2);
      expect(sessionJobLines(records: Directory('${dir.path}/sent')), isEmpty);
    });

    test('开发机换调度器时还没开跑：带着原来的先后去新的那个，会话不用重交', () async {
      await queue.beat();
      final SessionJob a = start(request());
      await until(() => shared.jobs.isNotEmpty);
      final _Client old = shared;
      final DateTime since = old.since!;
      shared = _Client();
      old.handedOver = true;
      old.jobs.single.stream.add(
        const SchedJobEnded(SchedFailed('retiring', retiring: true)),
      );
      await until(() => shared.jobs.isNotEmpty);
      expect(shared.since, since);
      expect(old.closed, isTrue);
      expect(over(a), isFalse);
      shared.jobs.single
        ..ran(<int>[1])
        ..stream.add(const SchedJobDone());
      await until(() => over(a));
      expect(endOf(a), isNull);
      expect(said[a]!.whereType<SchedRemoteDone>(), hasLength(1));
      expect(local.jobs, isEmpty);
    });

    test('开发机换调度器时已有批次跑完：保留已完结果，只把剩余未跑单元移交给新代', () async {
      await queue.beat();
      final SessionJob a = start(request(units: <int>[1, 2, 3]));
      final SchedSoFar soFar = SchedSoFar(
        begun: DateTime.fromMillisecondsSinceEpoch(1798720000000),
        avoid: const <int, Map<String, String>>{
          3: <String, String>{'codex-1': 'cut short there'},
        },
      );
      await until(() => shared.jobs.isNotEmpty);
      final _Client old = shared;
      final DateTime since = old.since!;
      // Unit 1 finishes on the retiring daemon before handover.
      old.jobs.single.ran(<int>[1]);
      await until(() => said[a]!.whereType<SchedRemoteDone>().isNotEmpty);
      shared = _Client();
      old.handedOver = true;
      old.jobs.single.stream.add(
        SchedJobEnded(
          SchedFailed(
            'retiring',
            retiring: true,
            left: const <int>[2, 3],
            soFar: soFar,
          ),
        ),
      );
      await until(() => shared.jobs.isNotEmpty);
      expect(shared.since, since);
      expect(old.closed, isTrue);
      expect(
        shared.jobs.single.request.units.map((SchedUnit u) => u.id).toList(),
        <int>[2, 3],
        reason: 'unit 1 already completed on old daemon; only [2, 3] hand over',
      );
      final SchedJobRequest rest = shared.jobs.single.request;
      expect(rest.soFar!.toJson(), soFar.toJson());
      expect(rest.maxRun, old.jobs.single.request.maxRun);
      shared.jobs.single
        ..ran(<int>[2, 3], node: 'cloud-1')
        ..stream.add(const SchedJobDone());
      await until(() => over(a));
      expect(endOf(a), isNull);
      final List<SchedRemoteDone> dones = said[a]!
          .whereType<SchedRemoteDone>()
          .toList();
      expect(dones, hasLength(2));
      expect(
        dones.map((SchedRemoteDone d) => d.task).toSet(),
        hasLength(2),
        reason: 'task IDs from old and new generations do not collide',
      );
      expect(local.jobs, isEmpty);
    });

    test('开发机换调度器前有批次中途丢失：丢失的单元仍随剩余单元移交新代，不丢不漏', () async {
      await queue.beat();
      final SessionJob a = start(request(units: <int>[1, 2]));
      await until(() => shared.jobs.isNotEmpty);
      final _Client old = shared;
      // Unit 1 starts on old daemon and is lost (no verdict); unit 2 never ran.
      old.jobs.single.stream
        ..add(
          const SchedRemoteStarted(
            task: 't1',
            node: 'codex-1',
            slot: 0,
            units: <int>[1],
          ),
        )
        ..add(
          const SchedRemoteLost(task: 't1', node: 'codex-1', why: 'node reset'),
        );
      await until(() => said[a]!.whereType<SchedRemoteLost>().isNotEmpty);
      shared = _Client();
      old.handedOver = true;
      old.jobs.single.stream.add(
        const SchedJobEnded(
          SchedFailed('retiring', retiring: true, left: <int>[1, 2]),
        ),
      );
      await until(() => shared.jobs.isNotEmpty);
      expect(
        shared.jobs.single.request.units.map((SchedUnit u) => u.id).toList(),
        <int>[1, 2],
        reason:
            'lost unit 1 had no verdict so both [1, 2] go to the new daemon',
      );
      shared.jobs.single
        ..ran(<int>[1, 2], node: 'cloud-1')
        ..stream.add(const SchedJobDone());
      await until(() => over(a));
      expect(endOf(a), isNull);
      expect(said[a]!.whereType<SchedRemoteLost>(), hasLength(1));
      expect(said[a]!.whereType<SchedRemoteDone>(), hasLength(1));
      expect(local.jobs, isEmpty);
    });

    test('好几个作业同时有话说：合着按一个间隔推，结果不等轮到它', () async {
      queue = SessionQueue(
        box,
        () async => shared,
        logs.add,
        records: Directory('${dir.path}/jobs'),
        clock: () => clock,
        tellEvery: const Duration(hours: 1),
      );
      await queue.beat();
      final List<SessionJob> all = <SessionJob>[
        for (int i = 0; i < 3; i++) start(request(units: <int>[i + 1])),
      ];
      await until(() => shared.jobs.length == 3);
      for (final _Job j in shared.jobs) {
        j.stream.add(const SchedQueued(ahead: 1));
      }
      await until(() async => (await branches('-said')).isNotEmpty);
      for (final _Job j in shared.jobs) {
        j
          ..ran(<int>[j.request.units.single.id])
          ..stream.add(const SchedJobDone());
      }
      await until(() => all.every(over));
      expect(await branches('-said'), hasLength(1));
      for (final SessionJob a in all) {
        expect(said[a]!.whereType<SchedRemoteDone>(), hasLength(1));
      }
    });

    test('不说自己会看的旧会话：不多推一条分支，照旧只收结果', () async {
      await queue.beat();
      const String prefix = 'claude/cloud-$_desk-job-0123456789abcdef';
      final String job = (await box.git(
        <String>['hash-object', '-w', '--stdin'],
        input: jsonEncode(<String, Object?>{
          'version': kSessionProtocol,
          'tree': tree,
          'job': <String, Object?>{
            'units': <Object?>[
              schedUnitToJson(
                const SchedUnit(
                  id: 1,
                  path: 'test/x_test.dart',
                  weightMs: _long,
                ),
              ),
            ],
            'work': const SchedTestWork(package: 'fushi').toJson(),
            'localCapMb': 8192,
            'nodes': <String>['cloud-1'],
          },
        }),
      )).trim();
      await box.publishTree(
        '$prefix-${DateTime.now().millisecondsSinceEpoch}',
        (await box.git(
          <String>['mktree'],
          input: '100644 blob $job\tjob.json\n040000 tree $tree\tsource\n',
        )).trim(),
      );
      await until(() => shared.jobs.isNotEmpty);
      shared.jobs.single
        ..ran(<int>[1])
        ..stream.add(const SchedJobDone());
      await until(() => !queue.busy);
      expect(await branches('-result'), hasLength(1));
      expect(await branches('-said'), isEmpty);
    });
  }

  if (part == SessionQueuePart.unanswered) {
    group('没人受理', () {
      Future<void> beatOf(int protocol, Duration age) async =>
          box.publish(kSessionBeatBranch, <String, String>{
            kCloudStateFile: await box.store(
              jsonEncode(<String, Object?>{
                'protocol': protocol,
                'atMs':
                    DateTime.now().millisecondsSinceEpoch - age.inMilliseconds,
              }),
            ),
          });

      test('没有新鲜、同版本的心跳：什么都不推，当场本机跑', () async {
        for (final (int, Duration)? beat in <(int, Duration)?>[
          null,
          (kSessionProtocol, const Duration(minutes: 30)),
          (kSessionProtocol + 1, Duration.zero),
        ]) {
          if (beat != null) await beatOf(beat.$1, beat.$2);
          local.jobs.clear();
          final SessionJob a = start(request());
          await until(() => local.jobs.isNotEmpty, serving: false);
          local.jobs.single.stream.add(const SchedJobDone());
          await until(() => over(a), serving: false);
          expect(endOf(a), isNull);
          expect(
            (await box.tips()).keys.where((String b) => b.contains('-job-')),
            isEmpty,
          );
        }
      });

      test('加急的理由带过去；不认识它的旧开发机照常受理，按普通级', () async {
        for (final bool knows in <bool>[true, false]) {
          shared.jobs.clear();
          // Its queue does not say it again while it does so itself.
          knows
              ? await queue.beat()
              : await beatOf(kSessionProtocol, Duration.zero);
          final SessionJob a = start(request(urgent: 'every run hangs'));
          await until(() => shared.jobs.isNotEmpty);
          final SchedJobRequest got = shared.jobs.single.request;
          expect(got.urgent, knows ? 'every run hangs' : null);
          expect(got.priority, SchedPriority.normal);
          shared.jobs.single
            ..ran(<int>[1])
            ..stream.add(const SchedJobDone());
          await until(() => over(a));
          expect(endOf(a), isNull);
          expect(local.jobs, isEmpty);
        }
      });

      test('不许在本机跑的说明没有可用的机器，不等满时限', () async {
        final SessionJob a = start(request(), here: false);
        await until(() => over(a), serving: false);
        final SchedUnplaceable e = said[a]!
            .whereType<SchedUnplaceable>()
            .single;
        expect(e.stalled, isTrue);
        expect(endOf(a), isNull);
      });

      test('有心跳却没人来拿：撤回后本机跑，之后也没人会再拿走', () async {
        await queue.beat();
        final SessionJob a = start(
          request(),
          admit: const Duration(seconds: 1),
        );
        await until(() => local.jobs.isNotEmpty, serving: false);
        expect(await branches('-result'), hasLength(1));
        final Map<String, String> tips = await box.tips();
        queue.poll(tips);
        await until(() => !queue.busy);
        expect(shared.jobs, isEmpty);
        expect(await branches('-stop'), isEmpty);
        local.jobs.single.stream.add(const SchedJobDone());
        await until(() => over(a));
        expect(endOf(a), isNull);
      });

      test('撤回时刚被拿走：抢不到就接着等，不在本机再跑一遍', () async {
        await queue.beat();
        // The mailbox takes the owner's claim right before the withdrawal.
        final String claimed = (await box.git(<String>[
          'commit-tree',
          (await box.git(
            <String>['mktree'],
            input: '100644 blob ${await box.store('owner')}\taccepted\n',
          )).trim(),
        ], input: 'claim\n')).trim();
        await box.git(<String>[
          'push',
          '--quiet',
          remote,
          '$claimed:refs/keep/claim',
        ]);
        final File hook = File('$remote/hooks/pre-receive')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'while read old new ref; do case "\$ref" in\n'
            '  *-result) mkdir -p "\$(dirname "\$ref")"\n'
            '    echo $claimed > "\$ref"; exit 1;;\n'
            'esac; done; exit 0\n',
          );
        if (!Platform.isWindows) {
          Process.runSync('chmod', <String>['+x', hook.path]);
        }
        final SessionJob a = start(
          request(),
          admit: const Duration(seconds: 1),
        );
        await until(
          () => said[a]!.whereType<SchedNote>().any(
            (SchedNote n) => n.text.contains('accepted'),
          ),
          serving: false,
        );
        hook.deleteSync();
        expect(local.jobs, isEmpty);
        final String result = (await branches('-result')).single;
        await box.publish(result, <String, String>{
          'result.json': await box.store(const SessionAnswer().encode()),
        });
        await until(() => over(a), serving: false);
        expect(endOf(a), isNull);
        expect(local.jobs, isEmpty);
      });

      test('推不上去（只读的信箱）：没人拿得到，本机跑', () async {
        await queue.beat();
        final File hook = File('$remote/hooks/pre-receive')
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/bin/sh\nexit 1\n');
        if (!Platform.isWindows) {
          Process.runSync('chmod', <String>['+x', hook.path]);
        }
        start(request());
        await until(() => local.jobs.isNotEmpty, serving: false);
        hook.deleteSync();
      });
    });

    group('推送报错却迟到落地', () {
      test('撤得回：之后落地也没人拿', () async {
        await queue.beat();
        refuse(requests);
        final SessionJob a = start(request());
        await until(() => local.jobs.isNotEmpty);
        expect(await branches('-result'), hasLength(1));
        await land();
        await looks(4);
        expect(shared.jobs, isEmpty);
        local.jobs.single.stream.add(const SchedJobDone());
        await until(() => over(a) && !queue.busy);
        expect(endOf(a), isNull);
      });

      test('撤回也推不上去：留下 -stop，落地也不开跑', () async {
        await queue.beat();
        refuse('$requests|*-result');
        start(request());
        await until(() => local.jobs.isNotEmpty);
        expect(await branches('-stop'), hasLength(1));
        await land();
        await looks(4);
        expect(shared.jobs, isEmpty);
        expect(local.jobs, hasLength(1));
      });

      test('什么都推不上去：记着，下一个作业替它撤，不会两边都跑完', () async {
        await queue.beat();
        final File hook = refuse('*-job-*');
        start(request());
        await until(() => local.jobs.isNotEmpty);
        expect(Directory('${dir.path}/sent').listSync(), hasLength(1));
        hook.deleteSync();
        await land();
        await until(() => shared.jobs.isNotEmpty);
        start(request());
        await until(() => shared.jobs.length == 2 && shared.jobs[0].cancelled);
        expect(shared.jobs[1].cancelled, isFalse);
        expect(local.jobs, hasLength(1));
      });

      test('受理也一样：迟到的受理退回会话，不让它空等', () async {
        await queue.beat();
        final File hook = refuse('*-result');
        final SessionJob a = start(request());
        await until(() => refused().isNotEmpty);
        // No try is under way: one that began before [land] could still get there
        // by itself, and be a claim that went well.
        await until(() => !queue.working, serving: false);
        expect(queue.busy, isTrue);
        await land();
        hook.deleteSync();
        await until(() => local.jobs.isNotEmpty);
        expect(shared.jobs, isEmpty);
        local.jobs.single.stream.add(const SchedJobDone());
        await until(() => over(a) && !queue.busy);
        expect(endOf(a), isNull);
      });

      test('受理没推上去：下一眼再推同一份，照常在共用机器上跑', () async {
        await queue.beat();
        final File hook = refuse('*-result');
        final SessionJob a = start(request());
        await until(() => refused().isNotEmpty);
        hook.deleteSync();
        await until(() => shared.jobs.isNotEmpty);
        shared.jobs.single
          ..ran(<int>[1])
          ..stream.add(const SchedJobDone());
        await until(() => over(a) && !queue.busy);
        expect(endOf(a), isNull);
        expect(shared.jobs, hasLength(1));
        expect(local.jobs, isEmpty);
      });

      test('没落地的受理记到请求过期为止', () async {
        Future<void> left(Duration age) async {
          File('${dir.path}/jobs/0123456789abcdef.json')
            ..createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode(<String, Object?>{
                'prefix': 'claude/cloud-$_desk-job-0123456789abcdef',
                'claim': 'x',
                'atMs':
                    DateTime.now().millisecondsSinceEpoch - age.inMilliseconds,
                'submitted': false,
                'answer': null,
              }),
            );
          queue.poll(const <String, String>{});
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }

        await left(const Duration(minutes: 10));
        expect(queue.busy, isTrue);
        await left(const Duration(minutes: 16));
        expect(queue.busy, isFalse);
      });
    }, testOn: '!windows');

    group('读不到信箱的时间不算没声息', () {
      test('开发机：恢复后先等会话续租', () async {
        queue = owner(leaseKept: const Duration(seconds: 50));
        await queue.beat();
        start(request());
        await until(() => shared.jobs.isNotEmpty);
        queue.poll(null);
        clock += const Duration(minutes: 2);
        await looks(2);
        expect(shared.jobs.single.cancelled, isFalse);
        // Read, and still nothing: that counts.
        clock += const Duration(seconds: 51);
        await until(() => shared.jobs.single.cancelled);
      });

      test('会话：恢复后先等开发机的心跳', () async {
        await queue.beat();
        final SessionJob a = start(
          request(),
          renew: const Duration(milliseconds: 200),
          silent: const Duration(seconds: 50),
        );
        await until(
          () => said[a]!.whereType<SchedNote>().any(
            (SchedNote n) => n.text.contains('accepted'),
          ),
        );
        await cutOff(() async {
          await until(
            () => said[a]!.whereType<SchedNote>().any(
              (SchedNote n) => n.text.contains('looking again'),
            ),
            serving: false,
          );
          clock += const Duration(minutes: 2);
        });
        // It says that it waits before each look: the third time after the
        // break, it has looked at least once and still waits.
        final Set<String> lives = <String>{};
        await until(() async {
          final Map<String, String> tips = await box.tips();
          lives.addAll(<String>[
            for (final MapEntry<String, String> e in tips.entries)
              if (e.key.endsWith('-live')) e.value,
          ]);
          return lives.length >= 3 || over(a);
        }, serving: false);
        expect(over(a), isFalse);
        clock += const Duration(seconds: 51);
        await until(() => over(a), serving: false);
        expect('${endOf(a)}', contains('went silent'));
      });
    });
  }

  if (part == SessionQueuePart.released) {
    test('调度器不应声：会话撤了就放手，迟来的连接照样关', () async {
      final Completer<SchedClient> late = Completer<SchedClient>();
      queue = SessionQueue(
        box,
        () => late.future,
        logs.add,
        records: Directory('${dir.path}/jobs'),
      );
      await queue.beat();
      final SessionJob a = start(request());
      await until(
        () => said[a]!.whereType<SchedNote>().any(
          (SchedNote n) => n.text.contains('accepted'),
        ),
      );
      // The scheduler is asked for the connection once the source is here.
      a.cancel();
      await until(() => !queue.busy);
      late.complete(shared);
      await until(
        () => shared.closed || shared.jobs.isNotEmpty,
        serving: false,
      );
      expect(shared.jobs, isEmpty);
    });

    test('信箱的本地仓库建一次没成，不会一直坏下去；git 起不来也算一次失败', () async {
      final File inTheWay = File('${dir.path}/new')..writeAsStringSync('');
      final CloudBox b = CloudBox(
        repo: '${inTheWay.path}/box.git',
        remote: remote,
        scratch: dir,
      );
      await expectLater(b.tips(), throwsA(isA<FileSystemException>()));
      inTheWay.deleteSync();
      // Begun and not finished, too.
      Directory(b.repo).createSync(recursive: true);
      expect(await b.tips(), isEmpty);
      await expectLater(
        b.git(<String>['version'], at: '${dir.path}/nowhere'),
        throwsA(isA<CloudBoxError>()),
      );
      await b.close();
    });

    test('等的时候信箱断一阵：接着看，不丢结果也不取消', () async {
      await queue.beat();
      final SessionJob a = start(request());
      await until(() => shared.jobs.isNotEmpty);
      await until(
        () => said[a]!.whereType<SchedNote>().length == 2,
        serving: false,
      );
      await cutOff(() => Future<void>.delayed(const Duration(seconds: 1)));
      expect(over(a), isFalse);
      shared.jobs.single
        ..ran(<int>[1])
        ..stream.add(const SchedJobDone());
      await until(() => over(a) && !queue.busy);
      expect(endOf(a), isNull);
      expect(said[a]!.whereType<SchedRemoteDone>(), hasLength(1));
      expect(await branches('-stop'), isEmpty);
    });

    group('拿走之后', () {
      test('结果推不出去就留在盘上，信箱好了再推', () async {
        await queue.beat();
        final SessionJob a = start(request());
        await until(() => shared.jobs.isNotEmpty);
        await cutOff(() async {
          shared.jobs.single
            ..ran(<int>[1])
            ..stream.add(const SchedJobDone());
          await until(
            () => logs.any((String l) => l.contains('git push failed')),
            serving: false,
          );
          expect(queue.busy, isTrue);
        });
        // Also by the next process.
        queue = owner();
        await until(() => over(a) && !queue.busy);
        expect(endOf(a), isNull);
        expect(said[a]!.whereType<SchedRemoteDone>(), hasLength(1));
        expect(shared.jobs, hasLength(1));
      });

      test('做到一半进程没了：下一个进程马上说失败，不重跑', () async {
        await queue.beat();
        final SessionJob a = start(request());
        await until(() => shared.jobs.isNotEmpty);
        queue = owner();
        expect(queue.busy, isTrue);
        await until(() => over(a) && !queue.busy);
        expect('${endOf(a)}', contains('stopped in the middle'));
        expect(shared.jobs, hasLength(1));
        expect(local.jobs, isEmpty);
      });

      test('还没交给调度器就没了：本机跑', () async {
        await queue.beat();
        final SessionJob a = start(request());
        final SessionQueue stuck = SessionQueue(
          box,
          () => Completer<SchedClient>().future,
          (_) {},
          records: Directory('${dir.path}/jobs'),
        );
        await until(() async {
          stuck.poll(await box.tips());
          return said[a]!.whereType<SchedNote>().length == 2;
        }, serving: false);
        await until(() => local.jobs.isNotEmpty);
        expect(shared.jobs, isEmpty);
      });

      test('开发机没了声息：会话不等满两小时', () async {
        await queue.beat();
        final SessionJob a = start(
          request(),
          silent: const Duration(seconds: 50),
        );
        await until(() => shared.jobs.isNotEmpty);
        clock += const Duration(seconds: 51);
        await until(() => over(a), serving: false);
        expect('${endOf(a)}', contains('went silent'));
      });

      test('收不下的作业当场退回，不占机器', () async {
        await queue.beat();
        final SessionJob a = start(
          schedRequestWith(request(), <String, Object?>{
            'units': <Object?>[
              <String, Object?>{'id': 1, 'path': '../x', 'weightMs': _long},
            ],
          }),
        );
        await until(() => local.jobs.isNotEmpty);
        expect(shared.jobs, isEmpty);
        expect(endOf(a), isNull);
      });
    });

    group('不再等的', () {
      test('要走的进程先把远端作业撤掉', () async {
        await queue.beat();
        start(request());
        await until(() => shared.jobs.isNotEmpty);
        await endSessionJobs();
        expect(await branches('-stop'), hasLength(1));
        await until(() => shared.jobs.single.cancelled);
      });

      test(
        '被信号结束的进程也撤；来不及撤的，下一个作业替它撤',
        () async {
          await queue.beat();
          final File script = File('${dir.path}/waits.dart')
            ..writeAsStringSync('''
import 'dart:io';
import '${File('tool/sched/sched_client.dart').absolute.uri}';
import '${File('tool/sched/sched_model.dart').absolute.uri}';
import '${File('tool/sched/sched_session_queue.dart').absolute.uri}';
import '${File('tool/sched/sched_work.dart').absolute.uri}';
void main() {
  SessionJob((box: ${jsonEncode(remote)}, desk: '$_desk'), SchedJobRequest(
    kind: SchedJobKind.test, label: 'test', cwd: Directory.current.path,
    worktreeRoot: null,
    units: const [SchedUnit(id: 1, path: 'test/x_test.dart', weightMs: $_long)],
    work: const SchedTestWork(package: 'fushi'), localBookMb: 512,
    localCapMb: 8192, worktreeExclusive: false,
    snapshot: SchedSnapshot(repoRoot: ${jsonEncode(box.repo)}, commit: 'c',
      base: 'c', tree: '$tree'),
  ), {'codex-1'}, records: Directory(${jsonEncode('${dir.path}/sent')}))
      .events.listen((e) { if (e is SchedNote) print(e.text); });
}
''');
          Future<Process> waiting() async {
            final int had = shared.jobs.length;
            final Process
            p = await Process.start(schedDartExecutable(), <String>[
              '--packages=${File('../.dart_tool/package_config.json').absolute.path}',
              script.path,
            ]);
            unawaited(p.stderr.drain<void>());
            final StringBuffer out = StringBuffer();
            p.stdout.transform(utf8.decoder).listen(out.write);
            await until(
              () => shared.jobs.length > had && '$out'.contains('accepted'),
            );
            return p;
          }

          final Process told = await waiting();
          told.kill();
          expect(await told.exitCode, 143);
          expect(await branches('-stop'), hasLength(1));
          await until(() => shared.jobs.single.cancelled);

          final Process shot = await waiting();
          shot.kill(ProcessSignal.sigkill);
          await shot.exitCode;
          expect(await branches('-stop'), hasLength(1));
          start(request());
          await until(
            () => shared.jobs[1].cancelled && shared.jobs.length == 3,
          );
          expect(await branches('-stop'), hasLength(2));
          expect(shared.jobs[2].cancelled, isFalse);
        },
        testOn: '!windows',
        timeout: const Timeout(Duration(minutes: 3)),
      );

      test('再没有会话的声息就停；还在等的一直续着', () async {
        queue = owner(leaseKept: const Duration(seconds: 50));
        await queue.beat();
        final SessionJob a = start(
          request(),
          renew: const Duration(milliseconds: 500),
          // The owner says no more here than its first beat.
          silent: const Duration(minutes: 10),
        );
        await until(() => shared.jobs.isNotEmpty);
        // Each time most of the lease goes by before the next renewal is read:
        // together more than twice the lease.
        String? last;
        for (int i = 0; i < 4; i++) {
          await until(() async {
            final Map<String, String> tips = await box.tips();
            queue.poll(tips);
            final String? live = <String?>[
              for (final MapEntry<String, String> e in tips.entries)
                if (e.key.endsWith('-live')) e.value,
            ].singleOrNull;
            if (live == null || live == last) return false;
            last = live;
            return true;
          }, serving: false);
          clock += const Duration(seconds: 40);
        }
        await looks(1);
        expect(shared.jobs.single.cancelled, isFalse);
        shared.jobs.single.stream.add(const SchedJobDone());
        await until(() => over(a) && !queue.busy);

        start(request());
        await until(() => shared.jobs.length == 2);
        clock += const Duration(seconds: 51);
        await until(() => shared.jobs.last.cancelled);
      });

      test('同一条命令的键带着会话的位置到共用调度器', () async {
        await queue.beat();
        start(request(runKey: 'k'));
        await until(() => shared.jobs.isNotEmpty);
        expect(shared.jobs.single.request.runKey, '$_desk k');
      });
    });
  }

  if (part == SessionQueuePart.jobs) {
    test('结束原因原样回来，之前跑完的批次也算数', () async {
      await queue.beat();
      for (final (Exception, Matcher) c in <(Exception, Matcher)>[
        (
          const SchedHopeless(Duration(minutes: 40), Duration(seconds: 5)),
          isA<SchedHopeless>().having(
            (SchedHopeless e) => e.eta,
            'eta',
            const Duration(minutes: 40),
          ),
        ),
        (
          const SchedJobTimedOut(Duration(minutes: 7)),
          isA<SchedJobTimedOut>().having(
            (SchedJobTimedOut e) => e.limit,
            'limit',
            const Duration(minutes: 7),
          ),
        ),
        (const SchedSuperseded(), isA<SchedSuperseded>()),
        (
          const SchedFailed('gone'),
          isA<SchedFailed>().having((SchedFailed e) => e.why, 'why', 'gone'),
        ),
      ]) {
        final SessionJob a = start(request(units: <int>[1, 2]));
        final int n = shared.jobs.length;
        await until(() => shared.jobs.length > n);
        shared.jobs.last
          ..ran(<int>[1], code: 1)
          ..stream.add(SchedJobEnded(c.$1));
        await until(() => over(a));
        expect(endOf(a), c.$2);
        expect(said[a]!.whereType<SchedRemoteDone>().single.exitCode, 1);
        expect(said[a]!.whereType<SchedRemoteLine>(), hasLength(1));
      }
      expect(local.jobs, isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('退回本机后本机给的结束原因也原样回来', () async {
      final SessionJob a = start(request(waitMax: const Duration(minutes: 10)));
      await until(() => local.jobs.isNotEmpty, serving: false);
      expect(
        local.jobs.single.request.waitMax,
        lessThan(const Duration(minutes: 10)),
      );
      local.jobs.single.stream.add(
        const SchedJobEnded(SchedHopeless(null, Duration(minutes: 10))),
      );
      await until(() => over(a), serving: false);
      expect(endOf(a), isA<SchedHopeless>());
    });

    test('几分钟的作业本机有空就在本机跑，没空才走信箱', () async {
      await queue.beat();
      local.free = true;
      final SessionJob a = start(request(weightMs: 500));
      await until(() => local.jobs.isNotEmpty);
      expect(said[a]!.whereType<SchedNote>(), isEmpty);
      local.jobs.single.stream
        ..add(
          const SchedRunLocal(
            task: 't',
            units: <int>[1],
            slot: 0,
            childEnvironment: <String, String>{},
          ),
        )
        ..add(const SchedJobDone());
      await until(() => over(a));
      expect(said[a]!.whereType<SchedRunLocal>(), hasLength(1));
      expect(shared.jobs, isEmpty);
      // Red here: the other machine it is to be tried on is not this one, also
      // when the shared ones have no room.
      a.more(
        const <SchedUnit>[
          SchedUnit(id: 2, path: 'test/x_test.dart', weightMs: 500),
        ],
        avoid: const <int, String>{2: 'local'},
      );
      await until(() => shared.jobs.isNotEmpty);
      shared.jobs.single.stream
        ..add(const SchedUnplaceable(units: <int>[2], why: 'no slot'))
        ..add(const SchedJobDone());
      await until(() => said[a]!.whereType<SchedJobDone>().length == 2);
      expect(said[a]!.whereType<SchedUnplaceable>().single.units, <int>[2]);
      expect(local.jobs, hasLength(1));

      local.free = false;
      start(request(weightMs: 500));
      await until(() => shared.jobs.length == 2);
      expect(local.jobs, hasLength(1));

      // Minutes by what its weight took here, as the journals of the
      // schedulers here have it, not by the weight (BUG-6969).
      local.free = true;
      start(request(weightMs: 600000));
      await until(() => shared.jobs.length == 3);
      expect(local.jobs, hasLength(1));
      File('${dir.path}/heavy/sched-dev/k/tasks.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '${jsonEncode(<String, Object?>{'node': 'local', 'kind': 'test', 'queuedUs': 1, 'startedUs': 1, 'endedUs': DateTime.now().microsecondsSinceEpoch, 'exit': 0, 'testedMs': 30000, 'weightMs': 100000})}\n',
        );
      paces = schedReadPaces(
        schedJournals(Directory('${dir.path}/heavy')),
        since: DateTime.now().subtract(const Duration(days: 1)),
      );
      start(request(weightMs: 600000));
      await until(() => local.jobs.length == 2);
      expect(shared.jobs, hasLength(3));
    });

    test('一批里只有几份本机跑不了：只送走那几份，其余当场在本机跑', () async {
      await queue.beat();
      local.free = true;
      final SessionJob a = start(
        request(units: const <int>[1, 2, 3], weightMs: 500),
      );
      await until(() => local.jobs.isNotEmpty);
      local.jobs.single.stream
        ..add(const SchedUnplaceable(units: <int>[2], why: 'platform linux'))
        ..add(
          const SchedRunLocal(
            task: 't',
            units: <int>[1, 3],
            slot: 0,
            childEnvironment: <String, String>{},
          ),
        );
      // Sent while the others run here, not after them.
      await until(() => shared.jobs.isNotEmpty);
      expect(shared.jobs.single.request.units.map((SchedUnit u) => u.id), <int>[
        2,
      ]);
      expect(said[a]!.whereType<SchedRunLocal>().single.units, <int>[1, 3]);
      expect(said[a]!.whereType<SchedUnplaceable>(), isEmpty);
      expect(local.jobs.single.cancelled, isFalse);
      shared.jobs.single
        ..ran(<int>[2])
        ..stream.add(const SchedJobDone());
      local.jobs.single.stream.add(const SchedJobDone());
      await until(() => over(a));
      expect(endOf(a), isNull);
      expect(said[a]!.whereType<SchedRemoteDone>(), hasLength(1));
      expect(said[a]!.whereType<SchedJobDone>(), hasLength(1));
      expect(local.jobs, hasLength(1));
      expect(shared.jobs, hasLength(1));
    });
  }
}

typedef _Json = Map<String, Object?>;
