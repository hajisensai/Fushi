import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart';
import '../../tool/test_flow/unit_status.dart';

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
