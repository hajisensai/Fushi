// tests-for-changes: fushi/test/**

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/dist_plan.dart'
    show distSuiteExcludedWhole, distSuiteStartsProcess;
import '../../tool/test_flow/suite_timings.dart';
import '../../tool/test_flow/test_file_shards.dart';
import '../../tool/test_flow/unit_status.dart' show kUnitExcludeTags;

void main() {
  group('TestFileShard.tryParse', () {
    test('accepts <index>/<total> with a 0-based index', () {
      final TestFileShard? shard = TestFileShard.tryParse('2/4');
      expect(shard?.index, 2);
      expect(shard?.total, 4);
    });

    test('rejects malformed or out-of-range values', () {
      for (final String raw in <String>[
        '4/4',
        '-1/4',
        '1/0',
        '1',
        'a/b',
        '1/2/3',
      ]) {
        expect(TestFileShard.tryParse(raw), isNull, reason: raw);
      }
    });
  });

  group('selectTestFileShard', () {
    Map<String, int> weights(int count) => <String, int>{
      for (int i = 0; i < count; i++)
        'test/f${i.toString().padLeft(3, '0')}_test.dart': (i * 37) % 101 + 1,
    };

    test('every file lands in exactly one shard (union = whole suite)', () {
      final Map<String, int> files = weights(250);
      for (final int total in <int>[1, 2, 4, 7]) {
        final List<String> all = <String>[
          for (int i = 0; i < total; i++)
            ...selectTestFileShard(files, TestFileShard(i, total)),
        ];
        expect(all.length, files.length, reason: 'total=$total');
        expect(all.toSet(), files.keys.toSet(), reason: 'total=$total');
      }
    });

    test('is deterministic regardless of map insertion order', () {
      final Map<String, int> files = weights(120);
      final Map<String, int> reversed = Map<String, int>.fromEntries(
        files.entries.toList().reversed,
      );
      for (int i = 0; i < 4; i++) {
        expect(
          selectTestFileShard(reversed, TestFileShard(i, 4)),
          selectTestFileShard(files, TestFileShard(i, 4)),
        );
      }
    });

    test('balances weight across shards', () {
      final Map<String, int> files = weights(400);
      final List<int> loads = <int>[
        for (int i = 0; i < 4; i++)
          selectTestFileShard(
            files,
            TestFileShard(i, 4),
          ).fold<int>(0, (int sum, String p) => sum + files[p]!),
      ];
      final int heaviestFile = files.values.reduce(
        (int a, int b) => a > b ? a : b,
      );
      final int spread =
          loads.reduce((int a, int b) => a > b ? a : b) -
          loads.reduce((int a, int b) => a < b ? a : b);
      expect(spread, lessThanOrEqualTo(heaviestFile), reason: '$loads');
    });

    test('selectTestFileShard is one shard of partitionTestFiles', () {
      final Map<String, int> files = weights(90);
      final List<List<String>> all = partitionTestFiles(files, 3);
      for (int i = 0; i < 3; i++) {
        expect(selectTestFileShard(files, TestFileShard(i, 3)), all[i]);
      }
      expect(() => partitionTestFiles(files, 0), throwsArgumentError);
    });
  });

  group('splitIntoBatches', () {
    List<String> names(int count) => <String>[
      for (int i = 0; i < count; i++) 'test/f${i.toString().padLeft(4, '0')}',
    ];

    test('caps the size, keeps every file once and sorts each batch', () {
      final List<String> files = names(1093);
      final Map<String, int> w = <String, int>{
        for (int i = 0; i < files.length; i++) files[i]: (i * 37) % 101 + 1,
      };
      final List<List<String>> batches = splitIntoBatches(files, w, 400);
      expect(batches.map((List<String> b) => b.length), <int>[365, 364, 364]);
      expect(
        <String>[for (final List<String> b in batches) ...b]..sort(),
        files,
      );
      for (final List<String> b in batches) {
        expect(b, List<String>.of(b)..sort());
      }
      expect(splitIntoBatches(files.sublist(0, 400), w, 400).length, 1);
      expect(splitIntoBatches(files.sublist(0, 401), w, 400).length, 2);
      expect(splitIntoBatches(<String>[], w, 400), isEmpty);
      expect(() => splitIntoBatches(files, w, 0), throwsArgumentError);
    });

    test('spreads heavy suites instead of cutting in path order', () {
      // The shape of CI 2026-12-08: the heavy suites sort last (test/srs,
      // test/tools), so path-order batches put them all in the last batch.
      final List<String> files = names(1000);
      final Map<String, int> w = <String, int>{
        for (int i = 0; i < files.length; i++) files[i]: i >= 950 ? 60000 : 500,
      };
      final List<List<String>> batches = splitIntoBatches(files, w, 400);
      expect(batches, hasLength(3));
      final List<int> loads = <int>[
        for (final List<String> b in batches)
          b.fold<int>(0, (int s, String f) => s + w[f]!),
      ];
      final int spread =
          loads.reduce((int a, int b) => a > b ? a : b) -
          loads.reduce((int a, int b) => a < b ? a : b);
      expect(spread, lessThanOrEqualTo(60000), reason: '$loads');
    });

    test('is deterministic regardless of the input order', () {
      final List<String> files = names(500);
      final Map<String, int> w = <String, int>{
        for (int i = 0; i < files.length; i++) files[i]: (i * 13) % 7,
      };
      expect(
        splitIntoBatches(files.reversed.toList(), w, 200),
        splitIntoBatches(files, w, 200),
      );
    });
  });

  group('shared Linux test process placement', () {
    test('detects commands but ignores comments and quoted fixture code', () {
      for (final String call in <String>['start', 'run', 'runSync']) {
        final String launch = 'Process /* launch */ .$call(cmd, args);';
        expect(distSuiteStartsProcess(launch), isTrue);
        expect(distSuiteStartsProcess('// $launch'), isFalse);
        expect(distSuiteStartsProcess('final code = "$launch";'), isFalse);
      }
      expect(distSuiteStartsProcess('otherProcess.run(cmd, args);'), isFalse);
    });

    test('separates groups with no lost, repeated or empty batches', () {
      for (int n = 0; n <= 12; n++) {
        final List<String> files = List<String>.generate(n, (int i) => 'f$i');
        final Map<String, int> weights = <String, int>{
          for (int i = 0; i < n; i++) files[i]: (i + 1) * 13,
        };
        for (int boundary = 0; boundary <= n; boundary++) {
          final Set<String> launches = files.take(boundary).toSet();
          final List<List<String>> batches = planShardBatches(
            files,
            weights,
            4,
            sharedLinuxVm: true,
            startsProcess: launches.contains,
          );
          expect(batches.expand((List<String> b) => b), unorderedEquals(files));
          for (final List<String> b in batches) {
            expect(b.length, inInclusiveRange(1, 4));
            if (n > 4) {
              expect(b.map(launches.contains).toSet(), hasLength(1));
            }
          }
          expect(
            planShardBatches(
              files.reversed.toList(),
              weights,
              4,
              sharedLinuxVm: true,
              startsProcess: launches.contains,
            ),
            batches,
          );
        }
      }
    });

    test(
      'independent VMs and small runs keep the old plan without extra reads',
      () {
        const Map<String, int> weights = <String, int>{'a': 1, 'b': 2, 'c': 3};
        for (final bool shared in <bool>[true, false]) {
          final int cap = shared ? 3 : 2;
          final List<String> files = weights.keys.toList();
          expect(
            planShardBatches(
              files,
              weights,
              cap,
              sharedLinuxVm: shared,
              startsProcess: (String path) => fail('unexpected read of $path'),
            ),
            splitIntoBatches(files, weights, cap),
          );
        }
      },
    );

    test('several testers: no batch is what the others wait for, unless it is '
        'one suite', () {
      final Map<String, int> weights = <String, int>{
        for (int i = 0; i < 40; i++) 'p$i': 500,
        for (int i = 0; i < 300; i++) 'o$i': 60,
        'long': 9000,
      };
      final List<String> files = weights.keys.toList();
      final int total = weights.values.reduce((int a, int b) => a + b);
      List<List<String>> plan(int testers) => planShardBatches(
        files,
        weights,
        150,
        sharedLinuxVm: true,
        startsProcess: (String p) => p.startsWith('p'),
        testers: testers,
      );
      int longest(List<List<String>> batches) => batches
          .where((List<String> b) => b.length > 1)
          .map(
            (List<String> b) =>
                b.fold<int>(0, (int ms, String f) => ms + weights[f]!),
          )
          .reduce((int a, int b) => a > b ? a : b);
      expect(longest(plan(1)), 20000);
      expect(plan(4).expand((List<String> b) => b), unorderedEquals(files));
      // A tenth more: batches differ by a suite.
      expect(longest(plan(4)), lessThanOrEqualTo(total ~/ 8 * 11 ~/ 10));
    });
  });

  group('the real test/ tree', () {
    test('partitions it by the checked-in table, every suite that runs '
        'under the units\' --exclude-tags exactly once', () {
      final TestFilePartition partition = appTestFilePartition(total: 4);
      final Set<String> all0 = listTestSuiteBytes().keys.toSet();
      expect(all0.length, greaterThan(1000));
      // A suite the units' exclusion leaves nothing of is in no unit
      // (2026-12-09: the golden suites made a unit red with "no events").
      final Set<String> excluded = <String>{
        for (final String p in all0)
          if (distSuiteExcludedWhole(File(p).readAsStringSync(), <String>{
            kUnitExcludeTags,
          }))
            p,
      };
      expect(
        excluded,
        contains('test/goldens/fushi_icon_button_golden_test.dart'),
      );
      final Set<String> onDisk = all0.difference(excluded);
      // Reuse the same source scan for the baseline, release and PR sizes.
      for (final int count in <int>[4, 6, 9]) {
        final List<List<String>> shards = count == partition.shards.length
            ? partition.shards
            : partitionTestFiles(partition.weights, count);
        expect(shards, hasLength(count));
        final List<String> all = <String>[];
        for (final List<String> shard in shards) {
          expect(shard, isNotEmpty);
          all.addAll(shard);
        }
        expect(all.length, onDisk.length);
        expect(all.toSet(), onDisk);
      }
    });
  });
}
