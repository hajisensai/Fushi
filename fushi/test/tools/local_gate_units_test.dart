// The full unit-test suite as work units shared by the hosted shards and the
// local gate (tool/test_flow/unit_status.dart, tool/local_gate.dart): status
// naming and digest, the skip decision, the "every unit green" decision, the
// table pin, and the local gate's choice of full vs fast.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart';
import '../../tool/test_flow/local_gate_baseline.dart';
import '../../tool/test_flow/local_gate_reuse.dart';
import '../../tool/test_flow/unit_status.dart';

CommitStatus _s(
  int id,
  String context,
  String description, {
  String state = 'success',
}) => CommitStatus(
  id: id,
  context: context,
  state: state,
  description: description,
);

void main() {
  const String sha = '0123456789abcdef0123456789abcdef01234567';
  const String d1 = '0123456789abcdef';
  const String d2 = 'fedcba9876543210';

  group('naming', () {
    test('unit context round-trips and rejects everything else', () {
      expect(unitContext(3, 4), 'unit-tests/3-of-4');
      expect(parseUnitContext('unit-tests/3-of-4'), (index: 3, total: 4));
      for (final String other in <String>[
        kUnitTableContext,
        'unit-tests/4-of-4',
        'unit-tests/a-of-4',
        'gate',
        'local-gate/tests',
      ]) {
        expect(parseUnitContext(other), isNull, reason: other);
      }
      expect(() => unitContext(4, 4), throwsRangeError);
      expect(() => unitContext(0, 0), throwsRangeError);
    });

    test('table labels', () {
      expect(tableLabel(null), kCheckedInTable);
      expect(tableLabel(''), kCheckedInTable);
      expect(tableLabel('123'), 'artifact:123');
      expect(tableArtifactId('artifact:123'), '123');
      expect(tableArtifactId(kCheckedInTable), '');
      expect(tableArtifactId('artifact:x'), isNull);
      expect(() => tableLabel('1;rm'), throwsArgumentError);
    });
  });

  group('partitionDigest', () {
    final List<List<String>> p = <List<String>>[
      <String>['test/a_test.dart', 'test/b_test.dart'],
      <String>['test/c_test.dart'],
    ];

    test('is stable and 16 hex digits', () {
      final String d = partitionDigest(p);
      expect(d, matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(
        partitionDigest(<List<String>>[
          <String>[...p[0]],
          <String>[...p[1]],
        ]),
        d,
      );
    });

    test('changes with any change of the partition', () {
      final String d = partitionDigest(p);
      // A file moved to the other shard: same files, other units.
      expect(
        partitionDigest(<List<String>>[
          <String>['test/a_test.dart'],
          <String>['test/b_test.dart', 'test/c_test.dart'],
        ]),
        isNot(d),
      );
      // A file added (another test tree).
      expect(
        partitionDigest(<List<String>>[
          p[0],
          <String>[...p[1], 'test/d_test.dart'],
        ]),
        isNot(d),
      );
      // Another shard count.
      expect(partitionDigest(<List<String>>[...p, <String>[]]), isNot(d));
    });

    test('refuses Windows separators (would differ across platforms)', () {
      expect(
        () => partitionDigest(<List<String>>[
          <String>[r'test\a_test.dart'],
        ]),
        throwsArgumentError,
      );
    });
  });

  group('statuses', () {
    test('parseStatusLines reads gh --jq @json lines, quoted or not', () {
      final List<CommitStatus> s = parseStatusLines(
        '{"id":2,"context":"unit-tests/0-of-4","state":"success",'
        '"description":"digest=$d1 table=checked-in local 3 tests"}\n'
        '\n'
        '"{\\"id\\":1,\\"context\\":\\"gate\\",\\"state\\":\\"success\\",'
        '\\"description\\":null}"\n',
      );
      expect(s, hasLength(2));
      expect(s[0].digest, d1);
      expect(s[0].table, kCheckedInTable);
      expect(s[1].context, 'gate');
      expect(s[1].digest, isNull);
      expect(() => parseStatusLines('[1]'), throwsFormatException);
      expect(() => parseStatusLines('{"id":1}'), throwsFormatException);
    });

    test('skip decision: only a success naming this digest skips', () {
      final List<CommitStatus> s = <CommitStatus>[
        _s(1, 'unit-tests/1-of-4', 'digest=$d1 table=checked-in local'),
        _s(2, 'unit-tests/2-of-4', 'digest=$d2 table=checked-in local'),
        _s(
          3,
          'unit-tests/3-of-4',
          'digest=$d1 table=checked-in local',
          state: 'failure',
        ),
        _s(4, 'unit-tests/0-of-6', 'digest=$d1 table=checked-in local'),
      ];
      bool run(int i) =>
          unitShouldRun(s, index: i, total: 4, digest: d1, trusted: true);
      expect(run(1), isFalse, reason: 'success for this digest');
      expect(run(2), isTrue, reason: 'another digest (another table)');
      expect(run(3), isTrue, reason: 'not a success');
      expect(run(0), isTrue, reason: 'another shard count');
      expect(
        unitShouldRun(s, index: 1, total: 4, digest: d1, trusted: false),
        isTrue,
        reason: 'a fork PR never skips',
      );
    });

    test('all units green needs one digest covering every unit', () {
      final List<CommitStatus> mixed = <CommitStatus>[
        _s(1, 'unit-tests/0-of-2', 'digest=$d1 table=checked-in hosted'),
        _s(2, 'unit-tests/1-of-2', 'digest=$d2 table=artifact:9 local'),
      ];
      expect(fullyGreenDigest(mixed, total: 2), isNull);
      // A later success for another digest does not undo an earlier one.
      final List<CommitStatus> covered = <CommitStatus>[
        ...mixed,
        _s(3, 'unit-tests/1-of-2', 'digest=$d1 table=checked-in hosted'),
        _s(4, 'unit-tests/0-of-2', 'digest=$d2 table=artifact:9 local'),
      ];
      expect(fullyGreenDigest(covered, total: 2), d1);
      expect(fullyGreenDigest(covered, total: 2, prefer: d2), d2);
      expect(unitsNotGreen(mixed, total: 2, digest: d1), <int>[1]);
      expect(fullyGreenDigest(<CommitStatus>[], total: 2), isNull);
    });

    test('the table pin: oldest well-formed success wins', () {
      expect(pinnedTable(<CommitStatus>[]), isNull);
      final List<CommitStatus> s = <CommitStatus>[
        _s(9, kUnitTableContext, 'table=artifact:7 pinned by hosted'),
        _s(5, kUnitTableContext, 'table=checked-in pinned by local'),
        _s(3, kUnitTableContext, 'table=bogus pinned by local'),
        _s(2, kUnitTableContext, 'table=artifact:1', state: 'failure'),
      ];
      expect(pinnedTable(s), kCheckedInTable);
    });
  });

  group('status commands write success only', () {
    test('unit status', () {
      final List<String> c = unitStatusCommand(
        repo: 'o/r',
        sha: sha,
        index: 2,
        total: 4,
        description: unitDescription(
          digest: d1,
          table: 'artifact:5',
          by: 'local',
          detail: 'x' * 300,
        ),
      );
      expect(c, contains('state=success'));
      expect(c, contains('context=unit-tests/2-of-4'));
      final String desc = c.singleWhere(
        (String a) => a.startsWith('description='),
      );
      expect(desc.length - 'description='.length, kUnitDescriptionMax);
      expect(desc, startsWith('description=digest=$d1 table=artifact:5 '));
      expect(
        () => unitStatusCommand(
          repo: 'o/r',
          sha: sha,
          index: 0,
          total: 4,
          description: 'no digest',
        ),
        throwsArgumentError,
      );
      expect(
        () => unitStatusCommand(
          repo: 'o/r',
          sha: 'abc',
          index: 0,
          total: 4,
          description: 'digest=$d1',
        ),
        throwsArgumentError,
      );
    });

    test('table pin', () {
      final List<String> c = tablePinCommand(
        repo: 'o/r',
        sha: sha,
        table: kCheckedInTable,
        by: 'local',
      );
      expect(c, contains('state=success'));
      expect(c, contains('context=$kUnitTableContext'));
      expect(
        pinnedTable(<CommitStatus>[
          _s(
            1,
            kUnitTableContext,
            c
                .singleWhere((String a) => a.startsWith('description='))
                .substring('description='.length),
          ),
        ]),
        kCheckedInTable,
      );
    });
  });

  group('local gate: full or fast, as main.yml plan decides', () {
    final String mainYml = File(
      '../.github/workflows/main.yml',
    ).readAsStringSync();

    test('reads the shard count and the full-suite pattern of main.yml', () {
      expect(parseUnitShardCount(mainYml), 16);
      expect(
        mainYml,
        contains(
          'shard: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]',
        ),
      );
      expect(parseUnitShardCount('jobs: {}'), isNull);
      expect(
        parseUnitShardCount(
          '        shard: [0, 2]\n    name: unit-tests (x)\n',
        ),
        isNull,
        reason: 'not 0..n-1',
      );
      final RegExp? pattern = parseFullSuitePattern(mainYml);
      expect(pattern, isNotNull);
      expect(pattern!.hasMatch('fushi/tool/local_gate.dart'), isTrue);
      expect(pattern.hasMatch('native/fushi_fsrs/src/lib.rs'), isTrue);
      expect(pattern.hasMatch('native/fushidicts/tests/case.cpp'), isFalse);
      expect(pattern.hasMatch('native/fushi_fsrs/tests/check.rs'), isFalse);
      expect(
        pattern.hasMatch('native/fushi_fsrs/tests/fixtures/data.db'),
        isTrue,
      );
      expect(
        pattern.hasMatch('native/fushidicts/tests/CMakeLists.txt'),
        isTrue,
      );
      expect(pattern.hasMatch('native/fushidicts/CMakeLists.txt'), isTrue);
      expect(
        pattern.hasMatch('native/fushidicts/fushidicts_src/a.cpp'),
        isTrue,
      );
      expect(pattern.hasMatch('fushi/lib/main.dart'), isFalse);
      expect(parseFullSuitePattern('pattern=\'^(x)\''), isNull);
    });

    test('tests every package exactly when the hosted plan does', () {
      final RegExp? all = parseAllPackagesPattern(mainYml);
      expect(all, isNotNull, reason: 'main.yml 的 all_packages 行解析不到');
      bool every(String path, {bool full = false}) => hostedTestsEveryPackage(
        full: full,
        changed: <String>['fushi/lib/a.dart', path],
        allPackages: all,
      );
      for (final String path in <String>[
        'fushi/android/app/src/main/java/app/fushi/reader/AnkiUris.java',
        'tool/native_libs.sh',
        'ci/ios_sdk.py',
      ]) {
        expect(every(path), isTrue, reason: path);
      }
      expect(every('packages/fushi_core/lib/a.dart'), isFalse);
      expect(every('fushi/tool/dist_test/worker_run.sh'), isFalse);
      expect(every('fushi/lib/b.dart', full: true), isTrue);
      // A commit whose main.yml has no such rule: only a full run has them all.
      expect(parseAllPackagesPattern('jobs: {}'), isNull);
      expect(
        hostedTestsEveryPackage(
          full: false,
          changed: <String>['tool/bug.dart'],
          allPackages: null,
        ),
        isFalse,
      );
    });

    test('hostedFullReason follows the plan step rule by rule', () {
      final RegExp pattern = RegExp(r'^(fushi/tool/|native/)');
      String? reason({
        bool pr = true,
        String? base = 'develop',
        bool fork = false,
        List<String> labels = const <String>[],
        List<String> changed = const <String>['fushi/lib/a.dart'],
        bool nullPattern = false,
      }) => hostedFullReason(
        pullRequest: pr,
        baseRef: base,
        fork: fork,
        labels: labels,
        changed: changed,
        pattern: nullPattern ? null : pattern,
      );
      expect(reason(), isNull);
      expect(reason(pr: false), contains('not a pull request'));
      expect(reason(base: 'main'), contains('main'));
      expect(reason(fork: true), 'fork PR');
      expect(reason(labels: <String>['full-ci']), 'full-ci label');
      expect(reason(changed: <String>[]), contains('empty'));
      expect(
        reason(changed: List<String>.filled(3000, 'fushi/lib/a.dart')),
        contains('truncated'),
      );
      expect(reason(nullPattern: true), isNotNull, reason: 'fail safe');
      expect(
        reason(changed: <String>['fushi/lib/a.dart', 'native/x.rs']),
        'changed native/x.rs',
      );
    });

    test('claim order: highest first, hosted-running units last', () {
      expect(unitClaimOrder(4, <int>{}), <int>[3, 2, 1, 0]);
      expect(unitClaimOrder(4, <int>{3, 1}), <int>[2, 0, 3, 1]);
      expect(
        hostedRunningUnits(<Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'unit-tests (1/4)',
            'status': 'in_progress',
          },
          <String, dynamic>{'name': 'unit-tests (2/4)', 'status': 'queued'},
          <String, dynamic>{'name': 'unit-tests (3/4)', 'status': 'completed'},
          <String, dynamic>{
            'name': 'unit-tests (0/6)',
            'status': 'in_progress',
          },
          <String, dynamic>{'name': 'build', 'status': 'in_progress'},
        ], 4),
        <int>{1},
      );
    });

    test(
      'a unit is green only when every one of its suites ran and passed',
      () {
        const List<String> files = <String>[
          'test/a_test.dart',
          'test/b_test.dart',
        ];
        GateVerdict run(
          Map<String, String> suites, {
          List<GateRed> reds = const <GateRed>[],
          bool ok = true,
        }) => GateVerdict(ok, 's', reds: reds, suites: suites);
        expect(
          unitWhollyGreen(
            run(<String, String>{files[0]: kSuitePass, files[1]: kSuitePass}),
            files,
          ),
          isTrue,
        );
        // A suite no node here could run.
        expect(
          unitWhollyGreen(
            run(<String, String>{
              files[0]: kSuitePass,
              files[1]: kSuiteLeftToCi,
            }),
            files,
          ),
          isFalse,
        );
        // A suite missing from the run.
        expect(
          unitWhollyGreen(run(<String, String>{files[0]: kSuitePass}), files),
          isFalse,
        );
        // Pre-existing reds pass the gate but are no green unit.
        expect(
          unitWhollyGreen(
            run(<String, String>{
              files[0]: kSuitePass,
              files[1]: kSuitePreexisting,
            }),
            files,
          ),
          isFalse,
        );
        expect(
          unitWhollyGreen(
            run(<String, String>{
              files[0]: kSuitePass,
              files[1]: kSuiteRed,
            }, ok: false),
            files,
          ),
          isFalse,
        );
      },
    );
  });
}
