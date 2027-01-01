import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/suite_timings.dart';

void main() {
  group('suiteDurationsFromEvents', () {
    Map<String, Object?> suite(int id, String path) => <String, Object?>{
      'type': 'suite',
      'suite': <String, Object?>{'id': id, 'platform': 'vm', 'path': path},
      'time': 0,
    };
    Map<String, Object?> start(
      int id,
      int suiteId,
      int time,
    ) => <String, Object?>{
      'type': 'testStart',
      'test': <String, Object?>{'id': id, 'suiteID': suiteId, 'name': 't$id'},
      'time': time,
    };
    Map<String, Object?> done(int id, int time) => <String, Object?>{
      'type': 'testDone',
      'testID': id,
      'result': 'success',
      'time': time,
    };

    const Set<String> known = <String>{
      'test/a_test.dart',
      'test/sub/b_test.dart',
      'test/tools/test_c_test.dart',
    };

    test(
      'spans the first testStart (loading included) to the last testDone',
      () {
        final Map<String, int> durations = suiteDurationsFromEvents(
          <Map<String, Object?>>[
            suite(0, 'test/a_test.dart'),
            start(1, 0, 100), // hidden "loading" test
            done(1, 900),
            start(2, 0, 900),
            start(3, 0, 950),
            done(3, 2400),
            done(2, 1800),
          ],
          known,
        );
        expect(durations, <String, int>{'test/a_test.dart': 2300});
      },
    );

    test(
      'maps absolute, Windows-faster-testing and relative paths by suffix',
      () {
        final Map<String, int>
        durations = suiteDurationsFromEvents(<Map<String, Object?>>[
          suite(0, '/home/runner/work/Fushi/Fushi/fushi/test/sub/b_test.dart'),
          suite(1, r'/D:\work\fushi\test\a_test.dart'),
          // The first "test/" segment is fushi/test, not a later one.
          suite(2, '/w/fushi/test/tools/test_c_test.dart'),
          suite(3, 'test/not_in_tree_test.dart'),
          start(10, 0, 0),
          done(10, 10),
          start(11, 1, 0),
          done(11, 20),
          start(12, 2, 0),
          done(12, 30),
          start(13, 3, 0),
          done(13, 40),
        ], known);
        expect(durations, <String, int>{
          'test/sub/b_test.dart': 10,
          'test/a_test.dart': 20,
          'test/tools/test_c_test.dart': 30,
        });
      },
    );

    test('IDs restart per run when batches share one log', () {
      final Map<String, int> durations = suiteDurationsFromEvents(
        <Map<String, Object?>>[
          <String, Object?>{'type': 'start', 'time': 0},
          suite(0, 'test/a_test.dart'),
          start(1, 0, 0),
          done(1, 500),
          <String, Object?>{'type': 'start', 'time': 0},
          suite(0, 'test/sub/b_test.dart'),
          start(1, 0, 100),
          done(1, 400),
        ],
        known,
      );
      expect(durations, <String, int>{
        'test/a_test.dart': 500,
        'test/sub/b_test.dart': 300,
      });
    });

    test('a suite that never finished is not reported', () {
      final Map<String, int> durations = suiteDurationsFromEvents(
        <Map<String, Object?>>[suite(0, 'test/a_test.dart'), start(1, 0, 100)],
        known,
      );
      expect(durations, isEmpty);
    });
  });

  group('suiteShardWeights', () {
    test('without timings it is the byte-size proxy', () {
      expect(
        suiteShardWeights(<String, int>{
          'test/a_test.dart': 1000,
        }, <String, int>{}),
        <String, int>{'test/a_test.dart': 1000 + kPerSuiteByteWeight},
      );
    });

    test('measured suites use their time; new ones the mean of their '
        'directory', () {
      final Map<String, int> timings = <String, int>{
        // test/tools: five measured, heavy-tailed (median 100, mean 20080).
        for (int i = 0; i < 4; i++) 'test/tools/t${i}_test.dart': 100,
        'test/tools/scan_guard_test.dart': 100000,
        // test/srs: too few measured for a directory mean of its own.
        'test/srs/a_test.dart': 3000,
        'test/deleted_test.dart': 900, // not on disk: still counts in means
      };
      final Map<String, int> weights = suiteShardWeights(<String, int>{
        'test/tools/t0_test.dart': 10,
        'test/tools/new_guard_test.dart': 10,
        'test/srs/new_test.dart': 99999, // size plays no part
        'test/media/new_test.dart': 10,
      }, timings);
      const int overall = (4 * 100 + 100000 + 3000 + 900) ~/ 7;
      expect(weights, <String, int>{
        'test/tools/t0_test.dart': 100,
        'test/tools/new_guard_test.dart': 20080,
        'test/srs/new_test.dart': overall,
        'test/media/new_test.dart': overall,
      });
    });

    test("a package's suites weigh the app's mean: not a file size, nor the "
        "app's suite of the same path (BUG-6502)", () {
      const Map<String, int> bytes = <String, int>{
        'test/a_test.dart': 90000,
        'test/tools/t0_test.dart': 300,
      };
      expect(
        packageSuiteWeights(bytes, const <String, int>{
          'test/a_test.dart': 60000,
          'test/tools/t0_test.dart': 100,
          'test/tools/t1_test.dart': 200,
        }),
        <String, int>{
          'test/a_test.dart': 20100,
          'test/tools/t0_test.dart': 20100,
        },
      );
      expect(
        packageSuiteWeights(bytes, const <String, int>{}),
        suiteShardWeights(bytes, const <String, int>{}),
      );
    });

    test('suiteEstimateGroup is the top-level directory under test/', () {
      expect(suiteEstimateGroup('test/tools/a/b_test.dart'), 'test/tools');
      expect(suiteEstimateGroup('test/srs/a_test.dart'), 'test/srs');
      expect(suiteEstimateGroup('test/a_test.dart'), 'test');
    });
  });

  test('roundSuiteTiming keeps a measured suite above zero', () {
    expect(roundSuiteTiming(0), kSuiteTimingResolutionMs);
    expect(roundSuiteTiming(149), 100);
    expect(roundSuiteTiming(1250), 1300);
  });

  test('the table round-trips through write/read', () {
    final Directory dir = Directory.systemTemp.createTempSync('suite_timings');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File file = File('${dir.path}/suite_timings.json');
    expect(readSuiteTimings(file), isEmpty);
    final Map<String, int> timings = <String, int>{
      'test/b_test.dart': 300,
      'test/a_test.dart': 1200,
    };
    writeSuiteTimings(file, timings);
    expect(readSuiteTimings(file), timings);
    expect(
      file.readAsStringSync(),
      startsWith('{\n  "suites": {\n    "test/a_test.dart": 1200,\n'),
    );
  });

  group('one bad run does not become the time of a suite', () {
    test('a suite with a failed test keeps what it had', () {
      List<Map<String, Object?>> ran(String path, int ms, String result) =>
          <Map<String, Object?>>[
            <String, Object?>{'type': 'start', 'time': 0},
            <String, Object?>{
              'type': 'suite',
              'suite': <String, Object?>{'id': 0, 'path': path},
            },
            <String, Object?>{
              'type': 'testStart',
              'test': <String, Object?>{'id': 1, 'suiteID': 0, 'name': 'x'},
              'time': 0,
            },
            <String, Object?>{
              'type': 'testDone',
              'testID': 1,
              'result': result,
              'time': ms,
            },
          ];
      final List<Map<String, Object?>> events = <Map<String, Object?>>[
        ...ran('/w/fushi/test/hung_test.dart', 2460000, 'error'),
        ...ran('/w/fushi/test/new_test.dart', 5000, 'failure'),
        ...ran('/w/fushi/test/good_test.dart', 7000, 'success'),
      ];
      const Set<String> known = <String>{
        'test/hung_test.dart',
        'test/new_test.dart',
        'test/good_test.dart',
      };
      final Set<String> green = greenSuitesFromEvents(events, known);
      expect(green, <String>{'test/good_test.dart'});
      final Map<String, List<int>> recent = <String, List<int>>{
        'test/hung_test.dart': <int>[52000],
        'test/good_test.dart': <int>[6000],
      };
      addSuiteTimings(
        recent,
        suiteDurationsFromEvents(events, known),
        green: green,
      );
      expect(recent, <String, List<int>>{
        'test/hung_test.dart': <int>[52000],
        'test/new_test.dart': <int>[5000], // nothing better is known of it
        'test/good_test.dart': <int>[6000, 7000],
      });
    });

    test('one slow run of three changes nothing, two do', () {
      final Map<String, List<int>> recent = <String, List<int>>{};
      int after(int ms) {
        addSuiteTimings(
          recent,
          <String, int>{'test/a_test.dart': ms},
          green: <String>{'test/a_test.dart'},
        );
        return medianSuiteTiming(recent['test/a_test.dart']!);
      }

      expect(after(140000), 140000);
      after(160000);
      expect(after(696000), 160000);
      expect(recent['test/a_test.dart'], hasLength(kSuiteTimingRuns));
      expect(after(700000), 696000);
    });

    test('the runs are kept in the table, and one without them has one', () {
      final Directory dir = Directory.systemTemp.createTempSync('suite_runs');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File file = File('${dir.path}/suite_timings.json');
      expect(readRecentTimings(file), isEmpty);
      const Map<String, int> timings = <String, int>{
        'test/a_test.dart': 200,
        'test/b_test.dart': 300,
      };
      writeSuiteTimings(file, timings);
      expect(readRecentTimings(file), <String, List<int>>{
        'test/a_test.dart': <int>[200],
        'test/b_test.dart': <int>[300],
      });
      const Map<String, List<int>> recent = <String, List<int>>{
        'test/a_test.dart': <int>[100, 200, 900],
        'test/b_test.dart': <int>[300],
      };
      writeSuiteTimings(
        file,
        timings,
        hostedSkips: const <String, Set<String>>{
          'test/a_test.dart': <String>{'x'},
        },
        recent: recent,
      );
      expect(readRecentTimings(file), recent);
      expect(readSuiteTimings(file), timings);
      expect(readHostedSkips(file), <String, Set<String>>{
        'test/a_test.dart': <String>{'x'},
      });
    });
  });

  test('what the hosted shards skip is read from their events and kept in the '
      'table; a table that does not say is not one that skips nothing', () {
    Map<String, Object?> start(int id, int suite, String name) =>
        <String, Object?>{
          'type': 'testStart',
          'test': <String, Object?>{'id': id, 'suiteID': suite, 'name': name},
        };
    Map<String, Object?> done(int id, {bool skipped = false}) =>
        <String, Object?>{
          'type': 'testDone',
          'testID': id,
          'result': 'success',
          'skipped': skipped,
          'hidden': false,
        };
    Map<String, Object?> suite(int id, String path) => <String, Object?>{
      'type': 'suite',
      'suite': <String, Object?>{'id': id, 'path': path},
    };
    final Map<String, Set<String>> skips = suiteSkipsFromEvents(
      <Map<String, Object?>>[
        <String, Object?>{'type': 'start'},
        suite(0, '/work/fushi/test/a_test.dart'),
        start(1, 0, 'needs Windows'),
        done(1, skipped: true),
        start(2, 0, 'runs'),
        done(2),
        <String, Object?>{'type': 'start'},
        suite(0, 'test/b_test.dart'),
        start(1, 0, 'runs'),
        done(1),
      ],
      <String>{'test/a_test.dart', 'test/b_test.dart'},
    );
    expect(skips, <String, Set<String>>{
      'test/a_test.dart': <String>{'needs Windows'},
      'test/b_test.dart': <String>{},
    });
    final Directory dir = Directory.systemTemp.createTempSync('suite_skips');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File file = File('${dir.path}/suite_timings.json');
    const Map<String, int> timings = <String, int>{'test/a_test.dart': 100};
    writeSuiteTimings(file, timings);
    expect(readHostedSkips(file), isNull);
    writeSuiteTimings(file, timings, hostedSkips: skips);
    expect(readSuiteTimings(file), timings);
    expect(readHostedSkips(file), <String, Set<String>>{
      'test/a_test.dart': <String>{'needs Windows'},
    });
    writeSuiteTimings(
      file,
      timings,
      hostedSkips: const <String, Set<String>>{},
    );
    expect(readHostedSkips(file), isEmpty);
  });

  test('the checked-in table parses and only names suites under test/', () {
    final Map<String, int> timings = readSuiteTimings(File(kSuiteTimingsPath));
    for (final MapEntry<String, int> e in timings.entries) {
      expect(e.key, startsWith('test/'));
      expect(e.key, endsWith('_test.dart'));
      expect(e.value, greaterThan(0), reason: e.key);
    }
  });

  test('CI keeps the table fresh and hands every shard the same one', () {
    // The checked-in table rotted (2026-12-08: 2381 of 6656 suites missing,
    // shards predicted at 13.6 min ran 34-44): develop runs merge their event
    // logs into the `suite-timings` artifact, each run picks one artifact id
    // and every shard reads that one table.
    final String main = File(
      '../.github/workflows/main.yml',
    ).readAsStringSync();
    final String release = File(
      '../.github/workflows/release.yml',
    ).readAsStringSync();
    for (final String workflow in <String>[main, release]) {
      final List<String> shardRuns = workflow
          .split('\n')
          .where(
            (String l) =>
                l.contains('flutter_test_failures.dart --file-shard='),
          )
          .toList();
      expect(shardRuns, isNotEmpty);
      for (final String line in shardRuns) {
        expect(line, contains(r'--suite-timings="$RUNNER_TEMP/suite-timings/'));
      }
      expect(workflow, contains('tool/test_flow/suite_timings_ci.sh pick'));
      expect(workflow, contains('tool/test_flow/suite_timings_ci.sh fetch'));
    }
    expect(
      main,
      contains(r'suite_timings: ${{ steps.resolve.outputs.suite_timings }}'),
    );
    expect(release, contains('dart tool/update_suite_timings.dart --table='));
    expect(release, contains('        name: suite-timings\n'));
    expect(
      File('tool/test_flow/suite_timings_ci.sh').readAsStringSync(),
      contains('actions/artifacts?name=suite-timings&'),
    );
  });

  test(
    'listTestSuiteBytes keys are the repo-relative /-separated suite paths',
    () {
      // The keys are what the partition digest hashes and the shards run: one
      // malformed key makes every unit's digest throw (local_gate 2026-12-09).
      final Map<String, int> bytes = listTestSuiteBytes();
      expect(bytes, isNotEmpty);
      expect(bytes, contains('test/tools/suite_timings_test.dart'));
      for (final String k in bytes.keys) {
        expect(k, startsWith('test/'));
        expect(k, endsWith('_test.dart'));
        expect(k, isNot(contains(r'\')));
        expect(k, isNot(contains('//')));
        expect(File(k).existsSync(), isTrue, reason: k);
      }
    },
  );
}
