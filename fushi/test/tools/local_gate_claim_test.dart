import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart';
import '../../tool/test_flow/hosted_queue.dart';
import '../../tool/test_flow/unit_status.dart';
import '../helpers/real_until.dart';

void main() {
  const String digest = '0123456789abcdef';
  const String other = 'fedcba9876543210';
  CommitStatus green(int index, {String partition = digest, int count = 4}) =>
      CommitStatus(
        id: index + 1,
        context: unitContext(index, count),
        state: 'success',
        description: 'digest=$partition table=checked-in hosted',
      );

  test('early stop is scoped to this assisted output only', () {
    const env = {kAssistOutputEnv: 'logs/unit-5-of-6'};
    expect(isAssistedUnit('logs/unit-5-of-6', env), isTrue);
    expect(isAssistedUnit('logs/unit-4-of-6', env), isFalse);
    expect(isAssistedUnit('logs/unit-5-of-6', {}), isFalse);
    expect(isAssistedUnit(null, {}), isFalse);
    expect(isAssistedUnit('', {kAssistOutputEnv: ''}), isFalse);
  });

  test(
    'opt-in applies only to a specific full unit and never to nested jobs',
    () {
      const env = {kGreenUnitOutputEnv: 'logs/unit-4-of-9'};
      expect(isGreenWatchUnit('logs/unit-4-of-9', env), isTrue);
      expect(isGreenWatchUnit('logs/unit-3-of-9', env), isFalse);
      expect(isGreenWatchUnit(null, {}), isFalse);
      expect(
        isGreenWatchUnit('logs/unit-4-of-9', {
          ...env,
          kAssistOutputEnv: 'logs/unit-4-of-9',
        }),
        isFalse,
      );
    },
  );

  test(
    'a running full gate needs fresh success for the same unit and partition',
    () async {
      int reads = 0;
      List<CommitStatus>? statuses;
      final q = LocalUnitQueue(
        total: 4,
        digest: digest,
        readStatuses: () async {
          reads++;
          return statuses;
        },
        readPlacement: () async => (running: {2}, queued: <int>{}),
      );
      expect(await q.confirmed(2), isFalse);
      statuses = [
        green(1),
        green(2, count: 6),
        green(2, partition: other),
        CommitStatus(
          id: 8,
          context: unitContext(2, 4),
          state: 'failure',
          description: 'digest=$digest table=checked-in hosted',
        ),
      ];
      expect(await Future.wait([q.confirmed(1), q.confirmed(2)]), [
        true,
        false,
      ]);
      expect(reads, 2);
      statuses = [green(2)];
      expect(await q.confirmed(2), isTrue);
      statuses = null;
      expect(await q.confirmed(2), isFalse);
      expect(q.greenElsewhere, isEmpty);
    },
  );

  test('a confirmed head change stops both workers without credit', () async {
    final dir = await Directory.systemTemp.createTemp('unit-moved-');
    addTearDown(() => dir.delete(recursive: true));
    final sha = 'a' * 40;
    int checks = 0;
    final changed = Completer<void>();
    final head = UnitHeadCheck(sha, () async {
      switch (++checks) {
        case 1:
          throw ProcessException('gh', const []);
        case 2:
          return null;
        case 3:
          return 'bad';
        case 4:
          return sha;
        default:
          changed.complete();
          return 'b' * 40;
      }
    });
    Future<void> worker(int index) async {
      final unit = Directory('${dir.path}/$index')..createSync();
      final greenSignal = File('${unit.path}/$kGreenUnitFile');
      final movedSignal = File('${unit.path}/$kMovedUnitFile');
      await whileAssisting(
        interval: Duration.zero,
        signal: greenSignal,
        head: head,
        started: () async {
          expect(movedSignal.existsSync(), isFalse);
          return false;
        },
        run: () async {
          await changed.future;
          await untilReal(movedSignal.existsSync, what: 'stale shard release');
        },
      );
      expect(greenSignal.existsSync(), isFalse);
      expect(movedSignal.existsSync(), isTrue);
    }

    await Future.wait([worker(0), worker(1)]);
    expect(checks, 5);
    expect(head.superseded, isTrue);
  });

  group('hosted timing handoff before the first successful shard', () {
    const String repo = 'owner/name';
    const String sha = '0123456789012345678901234567890123456789';
    const HostedUnitPlan plan = (run: '725', job: '42');
    Map<String, dynamic> row(
      String name,
      String job, {
      String run = '725',
      bool ok = false,
    }) => {
      'name': name,
      'app': 'github-actions',
      'head_sha': sha,
      'status': ok ? 'completed' : 'queued',
      'conclusion': ok ? 'success' : null,
      'details_url': 'https://github.com/$repo/actions/runs/$run/job/$job',
    };
    test(
      'yield only to the running tests of this run, plan, head and shard',
      () async {
        final owner = {
          'name': 'plan',
          'head_sha': sha,
          'run_id': 725,
          'id': 42,
          'conclusion': 'success',
        };
        final step = {
          'name': 'Run unit tests (main app, file shard 1/2)',
          'status': 'in_progress',
        };
        final shard = {
          'name': 'unit-tests (1/2)',
          'head_sha': sha,
          'run_id': 725,
          'steps': [step],
        };
        Future<bool> check(List<Object> jobs, {int? count, int code = 0}) =>
            hostedTestsStarted(
              repo: repo,
              sha: sha,
              plan: plan,
              index: 1,
              total: 2,
              runner: (args) async {
                expect(args.last, contains('/runs/725/jobs?filter=latest'));
                return ProcessResult(
                  1,
                  code,
                  jsonEncode({
                    'total_count': count ?? jobs.length,
                    'jobs': jobs,
                  }),
                  '',
                );
              },
            );
        expect(await check([owner, shard]), isTrue);
        expect(await check([owner, shard], count: 3), isFalse);
        expect(await check([owner, shard], code: 1), isFalse);
        expect(await check([owner, shard, shard]), isFalse);
        expect(
          await check([
            {...owner, 'id': 43},
            shard,
          ]),
          isFalse,
        );
        for (final bad in [
          {...shard, 'run_id': 726},
          {...shard, 'head_sha': 'stale'},
          {...shard, 'name': 'unit-tests (1/3)'},
          {
            ...shard,
            'steps': [
              {...step, 'status': 'queued'},
            ],
          },
          {
            ...shard,
            'steps': [
              {...step, 'name': 'Prepare'},
            ],
          },
          {
            ...shard,
            'steps': [
              {...step, 'status': 'completed', 'conclusion': 'skipped'},
            ],
          },
        ]) {
          expect(await check([owner, bad]), isFalse);
        }
      },
    );

    test(
      'a verified observation signals just the active output directory',
      () async {
        final dir = await Directory.systemTemp.createTemp('assist-queue-');
        addTearDown(() => dir.delete(recursive: true));
        final signal = File('${dir.path}/$kHostedStartedFile');
        final observed = Completer<void>();
        await whileAssisting(
          interval: Duration.zero,
          signal: signal,
          started: () async {
            observed.complete();
            return true;
          },
          run: () async {
            await observed.future;
            await Future<void>.delayed(Duration.zero);
            expect(signal.existsSync(), isTrue);
          },
        );
      },
    );

    test('a late cloud observation cannot signal the next local run', () async {
      final dir = await Directory.systemTemp.createTemp('assist-queue-');
      addTearDown(() => dir.delete(recursive: true));
      final signal = File('${dir.path}/$kHostedStartedFile');
      final seen = Completer<void>();
      final reply = Completer<bool>();
      await whileAssisting(
        signal: signal,
        interval: Duration.zero,
        started: () {
          seen.complete();
          return reply.future;
        },
        run: () => seen.future,
      );
      reply.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(signal.existsSync(), isFalse);
    });

    final queued = row('unit-tests (1/2)', '54');
    final ready = row('plan', '42', ok: true);
    test(
      'a queued dependency can offer only the last shard before matrix creation',
      () {
        final host = row('host-test-libs', '50');
        final rows = [
          ready,
          host,
          {
            ...row('host-test-libs', '51', run: '710', ok: true),
            'conclusion': 'skipped',
          },
          {
            ...row(
              r'unit-tests (${{ matrix.shard }})',
              '52',
              run: '710',
              ok: true,
            ),
            'conclusion': 'skipped',
          },
        ];
        expect(assistCandidates(rows, sha, 6), {5});
        expect(queuedUnitPlan(rows, repo, sha, 6), plan);
        expect(queuedUnitPlan([host], repo, sha, 6), isNull);
        expect(
          queuedUnitPlan(
            [ready, row('host-test-libs', '51', run: '710')],
            repo,
            sha,
            6,
          ),
          isNull,
        );
        for (final taken in [
          row('unit-tests (1/6)', '12', ok: true),
          row('unit-tests (0/9)', '12'),
          row('affected-tests (0/3)', '13'),
          {...host, 'status': 'in_progress'},
          host,
        ]) {
          expect(assistCandidates([...rows, taken], sha, 6), isEmpty);
        }
        expect(assistCandidates([...rows, queued], sha, 2), {1});
        final split = [
          ready,
          row('host-test-libs (rust)', '50'),
          row('host-test-libs (audit-cpp)', '51'),
        ];
        expect(assistCandidates(split, sha, 9), {8});
        expect(queuedUnitPlan(split, repo, sha, 9), plan);
        expect(
          queuedUnitPlan(
            [
              ...split,
              {...split.last, 'details_url': null},
            ],
            repo,
            sha,
            9,
          ),
          isNull,
        );
      },
    );

    test('only the unique successful plan that owns the queue is eligible', () {
      HostedUnitPlan? select(List<Map<String, dynamic>> rows) =>
          queuedUnitPlan(rows, repo, sha, 2);
      expect(
        select([queued, ready, row('plan', '22', run: '61', ok: true)]),
        plan,
      );
      expect(select([ready]), isNull);
      expect(select([queued, ready, row('plan', '43', ok: true)]), isNull);
      expect(
        select([queued, ready, row('unit-tests (0/2)', '50', run: '726')]),
        isNull,
      );
      for (final bad in <Map<String, dynamic>>[
        {...ready, 'conclusion': 'failure'},
        {...ready, 'head_sha': 'previous'},
        {...ready, 'app': 'other'},
        {...ready, 'status': 'in_progress'},
        {
          ...ready,
          'details_url':
              'https://github.com/other/name/actions/runs/725/job/42',
        },
        {...ready, 'details_url': null},
        row('plan', '42', run: '726', ok: true),
      ]) {
        expect(select([queued, bad]), isNull);
      }
    });

    test(
      'log parsing is bound to this head, accepts both labels and fails closed',
      () async {
        const line = '2026-12-20T03:36:59.2833771Z Units of $sha: table ';
        Future<String?> read(String content, {int code = 0}) => hostedPlanTable(
          repo,
          sha,
          plan,
          runner: (args) async {
            expect(args, ['api', 'repos/owner/name/actions/jobs/42/logs']);
            return ProcessResult(1, code, content, '');
          },
        );
        expect(
          await read('other\n${line}artifact:17305243815\r\n'),
          'artifact:17305243815',
        );
        expect(
          await read(
            '${line}checked-in (pinned earlier; the newest pick was artifact:2)',
          ),
          'checked-in',
        );
        expect(await read('${line}checked-in', code: 1), isNull);
        for (final bad in [
          '',
          'fake ${line}checked-in',
          '${line}anything',
          '${line}artifact:1\n${line}checked-in',
          '${line.replaceAll(sha, "other")}checked-in',
          '${line}checked-in extra',
        ]) {
          expect(await read(bad), isNull, reason: bad);
        }
      },
    );
  });

  test(
    'incomplete hosted reads do not count as an empty or usable queue',
    () async {
      Future<List<Map<String, dynamic>>?> read(int status, String text) =>
          hostedChecks(
            'owner/name',
            'head',
            runner: (List<String> args) async =>
                ProcessResult(1, status, text, 'offline'),
          );
      const String row =
          '{"name":"unit-tests (1/2)","status":"queued","app":"github-actions","head_sha":"head"}';
      expect(await read(1, row), isNull);
      expect(await read(0, '$row\n{'), isNull);
      expect(await read(0, ''), isEmpty);
      expect(queuedHostedUnits((await read(0, row))!, 'head', 2), <int>{1});
    },
  );

  test(
    'assistance only takes unambiguous queued Actions checks on the same head',
    () {
      Map<String, dynamic> check(
        int index,
        String state, {
        String sha = 'head',
        String app = 'github-actions',
        int total = 6,
      }) => <String, dynamic>{
        'name': 'unit-tests ($index/$total)',
        'status': state,
        'app': app,
        'head_sha': sha,
      };
      expect(
        queuedHostedUnits(
          <Map<String, dynamic>>[
            check(0, 'queued'),
            check(1, 'queued'),
            check(1, 'in_progress'),
            check(2, 'queued', sha: 'old'),
            check(3, 'queued', app: 'external'),
            check(4, 'queued', total: 9),
            check(5, 'completed'),
          ],
          'head',
          6,
        ),
        <int>{0},
      );
    },
  );

  test('a unit with nothing left to hand out holds no other up, and its worker '
      'claims no more (BUG-7126)', () async {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_units_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final LocalUnitQueue queue = LocalUnitQueue(
      total: 5,
      digest: digest,
      readStatuses: () async => <CommitStatus>[],
      readPlacement: () async => (running: <int>{}, queued: <int>{}),
    );
    File mark(int unit) => File('${dir.path}/$unit');
    final Map<int, Completer<void>> tails = <int, Completer<void>>{};
    final List<int> began = <int>[];
    Future<void> claimed(int n) async {
      final Stopwatch t = Stopwatch()..start();
      while (began.length < n && t.elapsed < const Duration(seconds: 20)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(began, hasLength(n));
    }

    final Future<void> done = queue.runWorkers(() async {
      bool replaced = false;
      while (!replaced && queue.hasWork) {
        final claim = await queue.claim();
        if (claim == null) return;
        final ran = await queue.feeding(mark(claim.index), () async {
          began.add(claim.index);
          await (tails[claim.index] = Completer<void>()).future;
        }, every: const Duration(milliseconds: 10));
        replaced = ran.replaced;
      }
    });
    await claimed(kLocalGateUnitConcurrency);
    // Nothing handed out yet: no third one.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(began, hasLength(kLocalGateUnitConcurrency));
    mark(began.first).writeAsStringSync('');
    await claimed(kLocalGateUnitConcurrency + 1);
    // Its own end starts nothing in its place.
    tails[began.first]!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(began, hasLength(kLocalGateUnitConcurrency + 1));
    // One that never said so is followed when it ends.
    tails[began[1]]!.complete();
    await claimed(kLocalGateUnitConcurrency + 2);
    tails[began[2]]!.complete();
    await claimed(5);
    for (final int i in began.skip(3)) {
      tails[i]!.complete();
    }
    await done;
    expect(began.toSet(), hasLength(5));
  });

  test(
    'a worker that fails fails the run, once every other one is through',
    () async {
      final LocalUnitQueue queue = LocalUnitQueue(
        total: 2,
        digest: digest,
        readStatuses: () async => <CommitStatus>[],
        readPlacement: () async => (running: <int>{}, queued: <int>{}),
      );
      int n = 0;
      final Completer<void> other = Completer<void>();
      bool over = false;
      final Future<void> done = queue
          .runWorkers(() async {
            if (n++ == 0) throw StateError('no');
            await other.future;
          })
          .whenComplete(() => over = true);
      final Future<void> failed = expectLater(done, throwsStateError);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(over, isFalse);
      other.complete();
      await failed;
    },
  );

  test(
    'units overlap, a helper takes more at once and rechecks the queue for each',
    () async {
      for (final assist in [true, false]) {
        final width = assist ? 3 : kLocalGateUnitConcurrency;
        final total = width + 2;
        final queued = <int>{for (int i = 0; i < total; i++) i};
        final queue = LocalUnitQueue(
          total: total,
          digest: digest,
          queuedOnly: assist,
          width: width,
          readStatuses: () async => <CommitStatus>[],
          readPlacement: () async => (running: <int>{}, queued: {...queued}),
        );
        final claims = <int>[];
        final started = Completer<void>();
        final release = Completer<void>();
        int live = 0, peak = 0;
        final done = queue.runWorkers(() async {
          while (queue.hasWork) {
            final claim = await queue.claim();
            if (claim == null) return;
            claims.add(claim.index);
            live++;
            if (live > peak) peak = live;
            if (!started.isCompleted && claims.length == width) {
              started.complete();
            }
            await release.future;
            live--;
          }
        });
        await started.future;
        // GitHub starts shard 1 while the first ones still run here.
        queued.remove(1);
        release.complete();
        await done;
        expect(peak, width);
        expect(claims, <int>[
          for (int i = total - 1; i >= 0; i--)
            if (!assist || i != 1) i,
        ]);
      }
    },
  );

  test(
    'assistance never races running or unknown units and refreshes before more work',
    () async {
      Set<int> queued = <int>{1, 2, 3};
      final LocalUnitQueue queue = LocalUnitQueue(
        total: 4,
        digest: digest,
        queuedOnly: true,
        readStatuses: () async => <CommitStatus>[green(2)],
        readPlacement: () async => (running: <int>{3}, queued: queued),
      );
      expect(await queue.claim(), (index: 1, hosted: false));
      queued = <int>{};
      expect(await queue.claim(), isNull);
      expect(queue.greenElsewhere, <int>[2]);
    },
  );

  test(
    'assistance requires a status read even when a check appears queued',
    () async {
      final LocalUnitQueue queue = LocalUnitQueue(
        total: 4,
        digest: digest,
        queuedOnly: true,
        readStatuses: () async => null,
        readPlacement: () async => (running: <int>{}, queued: <int>{0}),
      );
      await expectLater(queue.claim(), throwsStateError);
    },
  );

  test('only a complete single digest can avoid checkout and partitioning', () {
    expect(completedUnitVerdict(null, 4), isNull);
    final List<CommitStatus> seen = <CommitStatus>[
      green(0),
      green(1),
      green(2),
      green(3, partition: other),
      green(3, count: 5),
      const CommitStatus(
        id: 9,
        context: 'unit-tests/3-of-4',
        state: 'failure',
        description: 'digest=$digest',
      ),
    ];
    expect(completedUnitVerdict(seen, 4), isNull);
    seen.add(green(3));
    expect(completedUnitVerdict(seen, 4)?.ok, isTrue);
    expect(completedUnitVerdict(seen, 4)?.summary, contains(digest));
  });

  test(
    'concurrent claimants share a read without taking the same unit',
    () async {
      int statusReads = 0;
      int placements = 0;
      final Completer<List<CommitStatus>> first =
          Completer<List<CommitStatus>>();
      final LocalUnitQueue queue = LocalUnitQueue(
        total: 4,
        digest: digest,
        readStatuses: () {
          statusReads++;
          return first.future;
        },
        readPlacement: () async {
          placements++;
          return (running: <int>{3}, queued: <int>{});
        },
      );
      final claims = Future.wait([queue.claim(), queue.claim(), queue.claim()]);
      expect(statusReads, 1);
      expect(placements, 1);
      first.complete(<CommitStatus>[green(0), green(1)]);
      expect(await claims, [
        (index: 2, hosted: false),
        (index: 3, hosted: true),
        null,
      ]);
      expect(queue.greenElsewhere, unorderedEquals(<int>[0, 1]));
      expect(queue.hasWork, isFalse);
      expect(await queue.claim(), isNull);
      expect(statusReads, 1);
    },
  );

  test(
    'a new claim refreshes placement and drops all newly completed work',
    () async {
      Set<int> active = <int>{3};
      List<CommitStatus>? statuses;
      int reads = 0;
      final LocalUnitQueue q = LocalUnitQueue(
        total: 4,
        digest: digest,
        readStatuses: () async {
          reads++;
          return statuses;
        },
        readPlacement: () async => (running: active, queued: <int>{}),
      );
      expect(await q.claim(), (index: 2, hosted: false));
      active = <int>{1, 0};
      statuses = <CommitStatus>[green(1)];
      expect(await q.claim(), (index: 3, hosted: false));
      statuses = <CommitStatus>[green(0), green(1)];
      expect(await q.claim(), isNull);
      expect(q.greenElsewhere, unorderedEquals(<int>[0, 1]));
      expect(reads, 3);
    },
  );

  test(
    'mixed digests, other counts and running checks cannot cover a unit',
    () async {
      final LocalUnitQueue q = LocalUnitQueue(
        total: 4,
        digest: digest,
        readStatuses: () async => <CommitStatus>[
          green(0),
          green(1),
          green(2),
          green(3, partition: other),
          green(3, count: 5),
        ],
        readPlacement: () async => (running: <int>{3}, queued: <int>{}),
      );
      expect(await q.claim(), (index: 3, hosted: true));
      expect(q.hasWork, isFalse);
    },
  );

  test('a helper waits for more to be queued only while a unit of it runs, '
      'and an unreadable queue does not end that one', () async {
    Set<int> queued = <int>{3};
    bool readable = true;
    final LocalUnitQueue q = LocalUnitQueue(
      total: 4,
      digest: digest,
      queuedOnly: true,
      readStatuses: () async => const <CommitStatus>[],
      readPlacement: () async {
        if (!readable) throw StateError('offline');
        return (running: <int>{}, queued: queued);
      },
    );
    const Duration soon = Duration(milliseconds: 5);
    expect((await q.next(every: soon))!.index, 3);
    readable = false;
    final Future<({int index, bool hosted})?> second = q.next(every: soon);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    readable = true;
    queued = <int>{1};
    expect((await second)!.index, 1);
    q
      ..finished()
      ..finished();
    expect(await q.next(every: soon), isNull);
    readable = false;
    await expectLater(q.next(every: soon), throwsA(isA<Error>()));
  });

  test('a complete alternative partition stops outstanding claims', () async {
    final LocalUnitQueue q = LocalUnitQueue(
      total: 4,
      digest: digest,
      readStatuses: () async => <CommitStatus>[
        for (int i = 0; i < 4; i++) green(i, partition: other),
      ],
      readPlacement: () async => (running: <int>{}, queued: <int>{}),
    );
    expect(await q.claim(), isNull);
    expect(q.greenElsewhere, hasLength(4));
  });
}
