// tests-for-changes: tool/cloud_session/*
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_cloud_box.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_session_queue.dart';
import '../../tool/sched/sched_work.dart';

class _Client implements SchedClient {
  _Client(this.jobs);
  final List<_Job> jobs;
  @override
  SchedJobHandle submit(SchedJobRequest r) {
    final _Job job = _Job(r);
    jobs.add(job);
    return job;
  }

  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Job implements SchedJobHandle {
  _Job(this.request);
  final SchedJobRequest request;
  final stream = StreamController<SchedJobEvent>();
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
}

void main() {
  test('only the owner chooses placement and priority', () {
    const source = SchedSnapshot(
      repoRoot: 'trusted',
      commit: 'abc',
      tree: 'tree',
      base: 'abc',
    );
    final j = <String, Object?>{
      'work': const SchedTestWork(package: 'fushi').toJson(),
      'nodes': ['codex-1'],
      'units': [
        {'id': 1, 'weightMs': 100, 'path': 'test/x.dart'},
      ],
      'cap': 8192,
      'cwd': 'untrusted',
      'priority': 'gate',
      'localAllowed': true,
    };
    final r = sessionRequest(j, source);
    expect(r.cwd, 'trusted');
    expect(r.priority, SchedPriority.normal);
    expect(r.localAllowed, isFalse);
    for (final n in ['local', 'self-linux', 'cloud-17', 'codex-0']) {
      j['nodes'] = ['cloud-1', n];
      expect(() => sessionRequest(j, source), throwsFormatException);
    }
  });

  test(
    'two independent submissions share the owner, no replay, cancel and return logs',
    () async {
      final dir = Directory.systemTemp.createTempSync('queue-test-');
      final remote = '${dir.path}/mail.git';
      final box = CloudBox(
        repo: '${dir.path}/owner.git',
        remote: remote,
        scratch: dir,
      );
      addTearDown(() async {
        await box.close();
        dir.deleteSync(recursive: true);
      });
      await box.git(['init', '--bare', '--quiet', remote], at: dir.path);
      final tree = (await box.git(
        ['mktree'],
        input: '100644 blob ${await box.store('working tree')}\tfile\n',
      )).trim();
      final jobs = <_Job>[];
      final locals = <_Job>[];
      final errors = <String>[];
      final queue = SessionQueue(box, () async => _Client(jobs), (line) {
        if (!line.endsWith('admitted')) errors.add(line);
      });
      SessionJob start() => SessionJob(
        (box: remote, desk: 'd20261230x01234567'),
        SchedJobRequest(
          kind: SchedJobKind.test,
          label: 'test',
          cwd: dir.path,
          worktreeRoot: null,
          units: const [SchedUnit(id: 1, path: 'test/x.dart', weightMs: 500)],
          work: const SchedTestWork(package: 'fushi'),
          localBookMb: 512,
          localCapMb: 8192,
          worktreeExclusive: false,
          snapshot: SchedSnapshot(
            repoRoot: box.repo,
            commit: 'unused',
            base: 'unused',
            tree: tree,
          ),
        ),
        {'codex-1', 'cloud-1'},
        local: _Client(locals),
        poll: const Duration(milliseconds: 100),
      );
      final a = start(), b = start();
      final result = <SchedJobEvent>[];
      final other = <SchedJobEvent>[];
      a.events.listen(result.add);
      b.events.listen(other.add);
      Future<void> until(bool Function() ready) async {
        final wall = Stopwatch()..start();
        while (!ready()) {
          final tips = await box.tips();
          queue.poll(tips);
          queue.poll(tips);
          expect(errors, isEmpty);
          expect(
            [
              ...result,
              ...other,
            ].whereType<SchedJobEnded>().map((e) => e.reason.toString()),
            isEmpty,
          );
          if (wall.elapsed.inSeconds > 90) {
            fail('timeout $tips $jobs $result $other');
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }

      await until(() => jobs.length >= 2);
      expect(jobs, hasLength(2));
      for (final j in jobs) {
        expect(j.request.nodes, {'cloud-1', 'codex-1'});
        final s = j.request.snapshot!;
        expect(
          await box.git(['show', '${s.commit}:file'], at: s.repoRoot),
          'working tree',
        );
      }
      b.cancel();
      await until(() => jobs.any((j) => j.cancelled));
      final one = jobs.singleWhere((j) => !j.cancelled);
      one.stream
        ..add(
          const SchedRemoteStarted(
            task: 't',
            node: 'codex-1',
            slot: 0,
            units: [1],
          ),
        )
        ..add(const SchedRemoteLine('t', 'test output'))
        ..add(
          const SchedRemoteDone(
            task: 't',
            node: 'codex-1',
            exitCode: 1,
            ran: Duration(seconds: 1),
          ),
        )
        ..add(const SchedJobDone());
      await until(() => result.any((e) => e is SchedJobDone) && !queue.busy);
      expect(result.whereType<SchedRemoteLine>().single.line, 'test output');
      expect(result.whereType<SchedRemoteDone>().single.exitCode, 1);
      expect(jobs, hasLength(2));
      expect(locals, isEmpty);
      a.more(
        const [SchedUnit(id: 2, path: 'test/x.dart', weightMs: 500)],
        avoid: const {2: 'codex-1'},
      );
      await until(() => jobs.length == 3);
      expect(jobs.last.request.nodes, {'cloud-1'});
      jobs.last.stream
        ..add(const SchedUnplaceable(units: [2], why: 'no slot'))
        ..add(const SchedJobDone());
      await until(() => locals.isNotEmpty);
      expect(locals.single.request.units.single.id, 2);
      expect(locals.single.request.snapshot, isNull);
      expect(locals.single.request.nodes, {'local'});
      locals.single.stream.add(const SchedJobDone());
      await until(
        () => result.whereType<SchedJobDone>().length == 2 && !queue.busy,
      );
      a.cancel();
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
