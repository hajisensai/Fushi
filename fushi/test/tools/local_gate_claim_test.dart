import 'dart:async';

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
        readRunning: () async {
          placements++;
          return <int>{3};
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
        readRunning: () async => active,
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
        readRunning: () async => <int>{3},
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
      readRunning: () async => <int>{},
    );
    expect(await q.claim(), isNull);
    expect(q.greenElsewhere, hasLength(4));
  });
}
