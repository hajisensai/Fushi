// The merge gate's baseline (tool/test_flow/local_gate_baseline.dart): which
// reds of a head are new and which the merge base has too. The contract that
// matters: a new red is never passed as pre-existing.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/local_gate_baseline.dart';

/// One json-reporter run: per suite, its tests as name -> error (null =
/// passes).
List<String> _events(Map<String, Map<String, String?>> suites) {
  final List<String> lines = <String>[
    jsonEncode(<String, Object?>{'type': 'start', 'protocolVersion': '0.1.1'}),
  ];
  int id = 0;
  int suiteId = 0;
  bool success = true;
  for (final MapEntry<String, Map<String, String?>> s in suites.entries) {
    final int sid = suiteId++;
    lines.add(
      jsonEncode(<String, Object?>{
        'type': 'suite',
        'suite': <String, Object?>{'id': sid, 'path': '/abs/fushi/${s.key}'},
      }),
    );
    for (final MapEntry<String, String?> t in s.value.entries) {
      final int tid = ++id;
      lines.add(
        jsonEncode(<String, Object?>{
          'type': 'testStart',
          'test': <String, Object?>{'id': tid, 'name': t.key, 'suiteID': sid},
          'time': 1,
        }),
      );
      if (t.value != null) {
        success = false;
        lines.add(
          jsonEncode(<String, Object?>{
            'type': 'error',
            'testID': tid,
            'error': t.value,
            'stackTrace': '',
          }),
        );
      }
      lines.add(
        jsonEncode(<String, Object?>{
          'type': 'testDone',
          'testID': tid,
          'result': t.value == null ? 'success' : 'failure',
          'hidden': t.key.startsWith('loading '),
          'time': 2,
        }),
      );
    }
  }
  lines.add(jsonEncode(<String, Object?>{'type': 'done', 'success': success}));
  return lines;
}

/// A dist_test output directory: [batches] as (node, purpose, outcome,
/// suites -> tests) in order, plus [runLog].
Directory _distDir(
  List<
    ({
      String node,
      String purpose,
      String outcome,
      Map<String, Map<String, String?>> suites,
    })
  >
  batches, {
  String runLog = '',
}) {
  final Directory dir = Directory.systemTemp.createTempSync('gate_baseline_');
  addTearDown(() => dir.deleteSync(recursive: true));
  final StringBuffer journal = StringBuffer();
  int n = 0;
  for (final b in batches) {
    n++;
    final bool failed = b.suites.values.any(
      (Map<String, String?> t) => t.values.any((String? e) => e != null),
    );
    journal.writeln(
      jsonEncode(<String, Object?>{
        'batch': n,
        'node': b.node,
        if (b.node.startsWith('win-')) 'platform': 'windows',
        'purpose': b.purpose,
        'paths': b.suites.keys.toList(),
        'exitCode': b.outcome == 'infra' ? null : (failed ? 1 : 0),
        'outcome': b.outcome,
        'ms': 10,
      }),
    );
    File(
      '${dir.path}/${b.purpose == 'rerun' ? 'rerun' : 'batch'}-$n.${b.node}.jsonl',
    ).writeAsStringSync('${_events(b.suites).join('\n')}\n');
  }
  File('${dir.path}/batches.jsonl').writeAsStringSync(journal.toString());
  File('${dir.path}/run.log').writeAsStringSync(runLog);
  return dir;
}

GateDistRun _single(
  String node,
  Map<String, Map<String, String?>> suites, {
  String runLog = '',
}) {
  final bool failed = suites.values.any(
    (Map<String, String?> t) => t.values.any((String? e) => e != null),
  );
  return readGateDistRun(
    _distDir(<
      ({
        String node,
        String purpose,
        String outcome,
        Map<String, Map<String, String?>> suites,
      })
    >[
      (
        node: node,
        purpose: 'first',
        outcome: failed ? 'failed' : 'ok',
        suites: suites,
      ),
    ], runLog: runLog),
    filtered: true,
  );
}

void main() {
  group('readGateDistRun', () {
    // BUG-6900: 替 GitHub 跑的一片，在 Windows 上绿了，只差 Mac 上额外那一份。
    test('no machine free for a copy on another platform: apart from what '
        'never ran', () {
      GateDistRun read(
        String log, {
        String outcome = 'ok',
        String? error,
        String suite = 'test/a_test.dart',
      }) => readGateDistRun(
        _distDir(<
          ({
            String node,
            String purpose,
            String outcome,
            Map<String, Map<String, String?>> suites,
          })
        >[
          (
            node: 'local',
            purpose: 'first',
            outcome: outcome,
            suites: <String, Map<String, String?>>{
              suite: <String, String?>{'t': error},
            },
          ),
        ], runLog: log),
        filtered: true,
      );
      const String busy =
          '  NO WORKER AVAILABLE: test/a_test.dart needs macos+node: no '
          'worker was free to run it (short of memory)\n';
      final GateDistRun spared = read(busy);
      expect(spared.unplaceable, <String>{'test/a_test.dart'});
      expect(spared.unservedCopies, <String>{'test/a_test.dart'});
      expect(
        read(busy.replaceFirst('macos+node', 'macos')).unservedCopies,
        hasLength(1),
      );
      // Red, broken off or never run where it could; Linux; no machine at all.
      expect(read(busy, outcome: 'failed', error: 'x').unservedCopies, isEmpty);
      expect(read(busy, outcome: 'infra').unservedCopies, isEmpty);
      expect(read(busy, suite: 'test/b_test.dart').unservedCopies, isEmpty);
      expect(
        read(busy.replaceFirst('macos+node', 'linux')).unservedCopies,
        isEmpty,
      );
      expect(
        read(
          '  NO WORKER CAN RUN: test/a_test.dart needs macos: no worker can '
          'run it (no node)\n',
        ).unservedCopies,
        isEmpty,
      );
    });

    test('per suite: node, verdict, failing tests; re-runs, infra, '
        'left to CI and unplaceable suites apart', () {
      final GateDistRun run = readGateDistRun(
        _distDir(
          <
            ({
              String node,
              String purpose,
              String outcome,
              Map<String, Map<String, String?>> suites,
            })
          >[
            (
              node: 'self-linux',
              purpose: 'first',
              outcome: 'failed',
              suites: <String, Map<String, String?>>{
                'test/a_test.dart': <String, String?>{'a1': null, 'a2': 'boom'},
                'test/b_test.dart': <String, String?>{'b1': null},
              },
            ),
            (
              node: 'local',
              purpose: 'first',
              outcome: 'infra',
              suites: <String, Map<String, String?>>{
                'test/c_test.dart': <String, String?>{},
              },
            ),
            (
              node: 'self-mac',
              purpose: 'rerun',
              outcome: 'ok',
              suites: <String, Map<String, String?>>{
                'test/a_test.dart': <String, String?>{'a1': null, 'a2': null},
              },
            ),
            (
              node: 'self-mac',
              purpose: 'first',
              outcome: 'ignored',
              suites: <String, Map<String, String?>>{
                'test/b_test.dart': <String, String?>{'b1': 'stale copy'},
              },
            ),
          ],
          runLog:
              '  NO WORKER CAN RUN: test/l_test.dart needs linux: no worker '
              'can run it (left to CI, which runs on Linux) (no node)\n'
              '  NO WORKER AVAILABLE: test/m_test.dart needs mac: no worker '
              'was free to run it (busy)\n',
        ),
        filtered: true,
      );
      expect(
        run.suites.keys,
        unorderedEquals(<String>['test/a_test.dart', 'test/b_test.dart']),
      );
      final GateSuiteRun a = run.suites['test/a_test.dart']!;
      expect(a.ok, isFalse);
      expect(a.node, 'self-linux');
      expect(a.failing, <String>{'test: a2'});
      expect(run.suites['test/b_test.dart']!.ok, isTrue);
      expect(run.red.map((GateSuiteRun r) => r.suite), <String>[
        'test/a_test.dart',
      ]);
      expect(run.reruns['test/a_test.dart']!.single.ok, isTrue);
      expect(run.noFairRun, <String>{'test/c_test.dart'});
      expect(run.leftToCi, <String>{'test/l_test.dart'});
      expect(run.unplaceable, <String>{'test/m_test.dart'});
      expect(
        run.unaccounted(<String>[
          'test/a_test.dart',
          'test/b_test.dart',
          'test/c_test.dart',
          'test/l_test.dart',
        ]),
        <String>['test/c_test.dart'],
      );
    });

    test('a later fair run of an infra batch counts', () {
      final GateDistRun run = readGateDistRun(
        _distDir(<
          ({
            String node,
            String purpose,
            String outcome,
            Map<String, Map<String, String?>> suites,
          })
        >[
          (
            node: 'local',
            purpose: 'first',
            outcome: 'infra',
            suites: <String, Map<String, String?>>{
              'test/c_test.dart': <String, String?>{},
            },
          ),
          (
            node: 'self-linux',
            purpose: 'retry',
            outcome: 'ok',
            suites: <String, Map<String, String?>>{
              'test/c_test.dart': <String, String?>{'c1': null},
            },
          ),
        ]),
        filtered: true,
      );
      expect(run.noFairRun, isEmpty);
      expect(run.unretried, isEmpty);
      expect(run.suites['test/c_test.dart']!.node, 'self-linux');
    });

    test('一个文件两个平台各跑一次：一边的绿盖不住另一边的红、没跑成、没机器', () {
      final GateDistRun red = readGateDistRun(
        _distDir(<
          ({
            String node,
            String purpose,
            String outcome,
            Map<String, Map<String, String?>> suites,
          })
        >[
          (
            node: 'local',
            purpose: 'first',
            outcome: 'failed',
            suites: <String, Map<String, String?>>{
              'test/a_test.dart': <String, String?>{'a1': 'boom'},
            },
          ),
          (
            node: 'self-mac',
            purpose: 'first',
            outcome: 'ok',
            suites: <String, Map<String, String?>>{
              'test/a_test.dart': <String, String?>{'a1': null},
            },
          ),
        ]),
        filtered: true,
      );
      expect(red.red.single.node, 'local');
      final GateDistRun lost = readGateDistRun(
        _distDir(
          <
            ({
              String node,
              String purpose,
              String outcome,
              Map<String, Map<String, String?>> suites,
            })
          >[
            (
              node: 'self-mac',
              purpose: 'first',
              outcome: 'infra',
              suites: <String, Map<String, String?>>{
                'test/a_test.dart': <String, String?>{},
              },
            ),
            (
              node: 'local',
              purpose: 'first',
              outcome: 'ok',
              suites: <String, Map<String, String?>>{
                'test/a_test.dart': <String, String?>{'a1': null},
              },
            ),
          ],
          runLog:
              '  NO WORKER AVAILABLE: test/a_test.dart needs mac: no worker was free to run it (busy)\n',
        ),
        filtered: true,
      );
      expect(lost.unretried, <String>{'test/a_test.dart'});
      expect(lost.unplaceable, <String>{'test/a_test.dart'});
    });

    test('补上了的记号只抵有结果的文件，抵一次算一次（BUG-6446）', () {
      final Directory dir = _distDir(<
        ({
          String node,
          String purpose,
          String outcome,
          Map<String, Map<String, String?>> suites,
        })
      >[
        for (int i = 0; i < 2; i++)
          (
            node: 'self-mac',
            purpose: 'first',
            outcome: 'infra',
            suites: <String, Map<String, String?>>{
              'test/a_test.dart': <String, String?>{},
              if (i == 0) 'test/b_test.dart': <String, String?>{},
            },
          ),
        (
          node: 'cloud-1',
          purpose: 'first',
          outcome: 'ok',
          suites: <String, Map<String, String?>>{
            'test/a_test.dart': <String, String?>{'a1': null},
          },
        ),
      ]);
      final File journal = File('${dir.path}/batches.jsonl');
      GateDistRun settled() {
        journal.writeAsStringSync(
          '{"batch":3,"node":"cloud-1","purpose":"settled","outcome":"settled",'
          '"paths":["test/a_test.dart","test/b_test.dart"]}\n',
          mode: FileMode.append,
        );
        return readGateDistRun(dir, filtered: true);
      }

      expect(settled().unretried, <String>{
        'test/a_test.dart',
        'test/b_test.dart',
      });
      final GateDistRun both = settled();
      expect(both.unretried, <String>{'test/b_test.dart'});
      expect(both.noFairRun, <String>{'test/b_test.dart'});
    });

    test('第二轮把第一轮有机器的留给 CI：算没跑成', () {
      const GateDistRun none = GateDistRun(
        suites: <String, GateSuiteRun>{},
        reruns: <String, List<GateSuiteRun>>{},
        noFairRun: <String>{},
        leftToCi: <String>{'was'},
      );
      const GateDistRun later = GateDistRun(
        suites: <String, GateSuiteRun>{},
        reruns: <String, List<GateSuiteRun>>{},
        noFairRun: <String>{},
        leftToCi: <String>{'was', 'now'},
      );
      expect(
        none.replaced(const <String>{'was', 'now'}, later).unplaceable,
        <String>{'now'},
      );
    });
  });

  group('load failures compare by their compile errors', () {
    test('paths and positions left out', () {
      expect(
        gateTestKey(
          'loading /home/a/snap/fushi/test/x_test.dart',
          '/home/a/snap/fushi/lib/y.dart:3:4: Error: Undefined name \'z\'.',
        ),
        gateTestKey(
          r'loading C:\wt\fushi\test\x_test.dart',
          r"C:\wt\fushi\lib\y.dart:9:1: Error: Undefined name 'z'.",
        ),
      );
    });
    test('another compile error is another key', () {
      expect(
        gateTestKey('loading x', 'fushi/lib/y.dart:3:4: Error: A.'),
        isNot(gateTestKey('loading x', 'fushi/lib/y.dart:3:4: Error: B.')),
      );
    });
    test('a test failure is its name', () {
      expect(gateTestKey('g t', 'whatever'), 'test: g t');
    });
  });

  group('classifyTestReds', () {
    test('new red: the test passes at the merge base on the same node', () {
      final GateDistRun head = _single(
        'self-linux',
        <String, Map<String, String?>>{
          'test/a_test.dart': <String, String?>{'a1': 'x', 'a2': 'y'},
          'test/new_test.dart': <String, String?>{'n1': 'x'},
        },
      );
      final List<GateRed> reds = classifyTestReds(
        item: 'tests',
        head: head,
        base: <String, GateDistRun?>{
          'self-linux': _single('self-linux', <String, Map<String, String?>>{
            'test/a_test.dart': <String, String?>{'a1': 'x', 'a2': null},
          }),
        },
        absentAtBase: <String>{'test/new_test.dart'},
      );
      String kind(String suite, String test) => reds
          .singleWhere(
            (GateRed r) => r.subject == suite && r.detail == 'test: $test',
          )
          .kind
          .name;
      expect(kind('test/a_test.dart', 'a1'), 'preexisting');
      expect(kind('test/a_test.dart', 'a2'), 'fresh');
      expect(kind('test/new_test.dart', 'n1'), 'fresh');
      expect(
        reds.singleWhere((GateRed r) => r.subject == 'test/new_test.dart').why,
        contains('not at the merge base'),
      );
    });

    test('pre-existing: the same test red at the merge base on that node', () {
      final List<GateRed> reds = classifyTestReds(
        item: 'tests',
        head: _single('self-linux', <String, Map<String, String?>>{
          'test/a_test.dart': <String, String?>{'a1': 'x'},
        }),
        base: <String, GateDistRun?>{
          'self-linux': _single('self-linux', <String, Map<String, String?>>{
            'test/a_test.dart': <String, String?>{'a1': 'other message'},
          }),
        },
        absentAtBase: const <String>{},
      );
      expect(reds.single.kind, GateRedKind.preexisting);
      expect(reds.single.node, 'self-linux');
    });

    test('a merge-base red on another node, or no merge-base run, is no '
        'evidence: new', () {
      final GateDistRun h = _single(
        'self-linux',
        <String, Map<String, String?>>{
          'test/a_test.dart': <String, String?>{'a1': 'x'},
        },
      );
      expect(
        classifyTestReds(
          item: 'tests',
          head: h,
          base: <String, GateDistRun?>{
            'self-linux': _single('self-mac', <String, Map<String, String?>>{
              'test/a_test.dart': <String, String?>{'a1': 'x'},
            }),
          },
          absentAtBase: const <String>{},
        ).single.kind,
        GateRedKind.fresh,
      );
      expect(
        classifyTestReds(
          item: 'tests',
          head: h,
          base: const <String, GateDistRun?>{},
          absentAtBase: const <String>{},
        ).single.kind,
        GateRedKind.fresh,
      );
    });

    test('a failure not pinned to a test is never pre-existing', () {
      final GateDistRun h = GateDistRun(
        suites: <String, GateSuiteRun>{
          'test/a_test.dart': const GateSuiteRun(
            suite: 'test/a_test.dart',
            node: 'local',
            ok: false,
            failing: <String>{kGateUnattributedFailure},
          ),
        },
        reruns: const <String, List<GateSuiteRun>>{},
        noFairRun: const <String>{},
        leftToCi: const <String>{},
      );
      final GateDistRun b = GateDistRun(
        suites: <String, GateSuiteRun>{
          'test/a_test.dart': const GateSuiteRun(
            suite: 'test/a_test.dart',
            node: 'local',
            ok: false,
            failing: <String>{kGateUnattributedFailure},
          ),
        },
        reruns: const <String, List<GateSuiteRun>>{},
        noFairRun: const <String>{},
        leftToCi: const <String>{},
      );
      expect(
        classifyTestReds(
          item: 'tests',
          head: h,
          base: <String, GateDistRun?>{'local': b},
          absentAtBase: const <String>{},
        ).single.kind,
        GateRedKind.fresh,
      );
    });

    test('a red the head passes on another node is a node false red: never '
        'pre-existing, even when the merge base is red there too', () {
      final GateDistRun h = readGateDistRun(
        _distDir(<
          ({
            String node,
            String purpose,
            String outcome,
            Map<String, Map<String, String?>> suites,
          })
        >[
          (
            node: 'self-linux',
            purpose: 'first',
            outcome: 'failed',
            suites: <String, Map<String, String?>>{
              'test/a_test.dart': <String, String?>{'a1': 'x'},
            },
          ),
          (
            node: 'self-mac',
            purpose: 'rerun',
            outcome: 'ok',
            suites: <String, Map<String, String?>>{
              'test/a_test.dart': <String, String?>{'a1': null},
            },
          ),
        ]),
        filtered: false,
      );
      final GateRed r = classifyTestReds(
        item: 'packages',
        head: h,
        base: <String, GateDistRun?>{
          'self-linux': _single('self-linux', <String, Map<String, String?>>{
            'test/a_test.dart': <String, String?>{'a1': 'x'},
          }),
        },
        absentAtBase: const <String>{},
        subjectOf: (String s) => 'packages/fushi_core/$s',
      ).single;
      expect(r.kind, GateRedKind.fresh);
      expect(r.subject, 'packages/fushi_core/test/a_test.dart');
      expect(r.why, contains('node-dependent: green on self-mac'));
      expect(gateNeedsBaseRun(h, h.red.single), isFalse);
    });

    group('only its machine\'s fault (BUG-6868)', () {
      const Map<String, String?> red = <String, String?>{'a1': 'x'};
      const Map<String, String?> green = <String, String?>{'a1': null};
      GateDistRun runs(
        List<
          (String node, String purpose, String outcome, Map<String, String?> t)
        >
        of,
      ) => readGateDistRun(
        _distDir(<
          ({
            String node,
            String purpose,
            String outcome,
            Map<String, Map<String, String?>> suites,
          })
        >[
          for (final (
                String node,
                String purpose,
                String outcome,
                Map<String, String?> t,
              )
              in of)
            (
              node: node,
              purpose: purpose,
              outcome: outcome,
              suites: <String, Map<String, String?>>{'test/a_test.dart': t},
            ),
        ]),
        filtered: false,
      );
      GateRedKind judged(GateDistRun head) => classifyTestReds(
        item: 'tests',
        head: head,
        base: const <String, GateDistRun?>{},
        absentAtBase: const <String>{},
      ).single.kind;
      final List<(String, String, String, Map<String, String?>)> cleared =
          <(String, String, String, Map<String, String?>)>[
            ('win-1', 'first', 'failed', red),
            for (int i = 0; i < 3; i++) ('win-2', 'rerun', 'ok', green),
          ];

      test('three greens on the twin clear it, and it does not block', () {
        final GateDistRun h = runs(cleared);
        expect(judged(h), GateRedKind.machine);
        final GateRed r = classifyTestReds(
          item: 'tests',
          head: h,
          base: const <String, GateDistRun?>{},
          absentAtBase: const <String>{},
        ).single;
        expect(GateRed.fromJson(r.toJson()).kind, GateRedKind.machine);
        expect(
          GateRed.fromJson(<String, Object?>{
            ...r.toJson(),
            'kind': 'of a later build',
          }).kind,
          GateRedKind.fresh,
        );
      });

      test('red in the run this one stands in for: red at this commit', () {
        const Set<String> again = <String>{'test/a_test.dart'};
        final GateDistRun later = runs(cleared);
        expect(
          judged(
            runs(<(String, String, String, Map<String, String?>)>[
              ('cloud-1', 'first', 'failed', red),
            ]).replaced(again, later),
          ),
          GateRedKind.fresh,
        );
        expect(
          judged(
            runs(<(String, String, String, Map<String, String?>)>[
              ('cloud-1', 'first', 'failed', red),
              ('self-mac', 'rerun', 'failed', red),
            ]).replaced(again, runs(const [])).replaced(again, later),
          ),
          GateRedKind.fresh,
        );
        expect(
          judged(
            runs(<(String, String, String, Map<String, String?>)>[
              ('cloud-1', 'first', 'ok', green),
            ]).replaced(again, later),
          ),
          GateRedKind.machine,
        );
      });

      test('a re-run the scheduler calls failed is no green, whatever its '
          'events say', () {
        expect(
          judged(
            runs(<(String, String, String, Map<String, String?>)>[
              ...cleared,
              ('win-2', 'rerun', 'failed', green),
            ]),
          ),
          GateRedKind.fresh,
        );
      });

      test('a run that broke off after the test had failed is red, one that '
          'broke off before says nothing', () {
        expect(
          judged(
            runs(<(String, String, String, Map<String, String?>)>[
              ...cleared,
              ('win-2', 'first', 'ignored', red),
            ]),
          ),
          GateRedKind.fresh,
          reason: 'a second copy',
        );
        for (final String purpose in <String>['rerun', 'first']) {
          expect(
            judged(
              runs(<(String, String, String, Map<String, String?>)>[
                ...cleared,
                ('win-2', purpose, 'infra', red),
              ]),
            ),
            GateRedKind.fresh,
          );
          expect(
            judged(
              runs(<(String, String, String, Map<String, String?>)>[
                ...cleared,
                ('win-2', purpose, 'infra', const <String, String?>{}),
              ]),
            ),
            GateRedKind.machine,
          );
        }
      });
    });

    test('a suite that never started is not attributable: new even when '
        'the merge base did not start it either', () {
      final GateDistRun silent = GateDistRun(
        suites: <String, GateSuiteRun>{
          'test/a_test.dart': const GateSuiteRun(
            suite: 'test/a_test.dart',
            node: 'self-linux',
            ok: false,
            failing: <String>{kGateNoEvents},
          ),
        },
        reruns: const <String, List<GateSuiteRun>>{},
        noFairRun: const <String>{},
        leftToCi: const <String>{},
      );
      expect(gateNeedsBaseRun(silent, silent.red.single), isFalse);
      expect(
        classifyTestReds(
          item: 'tests',
          head: silent,
          base: <String, GateDistRun?>{'self-linux': silent},
          absentAtBase: const <String>{},
        ).single.kind,
        GateRedKind.fresh,
      );
    });
  });

  group('analyze', () {
    const String output = '''
Analyzing fushi...
  error - The argument type 'A' can't be assigned - lib\\src\\a.dart:84:18 - argument_type_not_assignable
warning - Unused import - lib/src/b.dart:3:8 - unused_import
warning - Unused import - lib/src/b.dart:9:8 - unused_import

3 issues found. (ran in 12.0s)
''';

    test('diagnostics parse without positions; the count is read', () {
      final List<AnalyzerDiagnostic> d = parseAnalyzerDiagnostics(output);
      expect(d, hasLength(3));
      expect(d.first.file, 'lib/src/a.dart');
      expect(d.first.rule, 'argument_type_not_assignable');
      expect(d.first.message, "The argument type 'A' can't be assigned");
      expect(analyzerIssueCount(output), 3);
    });

    test('compared as multisets: one more of the same is new', () {
      final List<AnalyzerDiagnostic> head = parseAnalyzerDiagnostics(output);
      final List<GateRed> reds = classifyDiagnostics(
        head: head,
        base: <AnalyzerDiagnostic>[head[0], head[1]],
      );
      expect(reds.map((GateRed r) => r.kind), <GateRedKind>[
        GateRedKind.preexisting,
        GateRedKind.preexisting,
        GateRedKind.fresh,
      ]);
      expect(
        classifyDiagnostics(
          head: head,
          base: null,
        ).every((GateRed r) => r.kind == GateRedKind.fresh),
        isTrue,
      );
    });
  });

  group('BUG register', () {
    const String open =
        '## BUG-9001 · x\n- **[ ] ① 未修复** — '
        '`fushi/test/a_test.dart` red; lib/src/b.dart unused_import\n';
    const String fixed =
        '## BUG-9002 · y\n- **[x] ① 已修复** — '
        '`fushi/test/c_test.dart`\n';
    final GateBugRegistry registry = GateBugRegistry(
      openBugsOf(<String, String>{
        'docs/bugs/BUG-9001-x.md': open,
        'docs/bugs/BUG-9002-y.md': fixed,
      }),
    );
    GateRed red(String item, String subject, String detail) => GateRed(
      item: item,
      subject: subject,
      detail: detail,
      kind: GateRedKind.preexisting,
      why: '',
    );

    test('an open BUG naming the suite registers it; a fixed one does not', () {
      expect(registry.openBugs.keys, <String>['BUG-9001-x']);
      expect(
        registry.bugFor(red('tests', 'test/a_test.dart', 'test: t')),
        'BUG-9001-x',
      );
      expect(
        registry.bugFor(red('tests', 'test/c_test.dart', 'test: t')),
        isNull,
      );
    });

    test('a diagnostic needs its file and its rule named', () {
      expect(
        registry.bugFor(
          red('analyze', 'lib/src/b.dart', 'warning unused_import: Unused'),
        ),
        'BUG-9001-x',
      );
      expect(
        registry.bugFor(
          red('analyze', 'lib/src/b.dart', 'warning dead_code: Dead'),
        ),
        isNull,
      );
    });

    test('a path or rule only counts named whole, not inside a longer one', () {
      final GateBugRegistry r = GateBugRegistry(
        openBugsOf(<String, String>{
          'docs/bugs/BUG-9003-z.md':
              '## BUG-9003 · z\n- **[ ] ① 未修复** — '
              '`packages/fushi_cli/test/a_test.dart` red; '
              'lib/src/b.dart.orig dead_code_catch_following_catch; '
              'see [it](../../fushi/test/d_test.dart). '
              'And fushi/test/e_test.dart:12, fushi/lib/f.dart unused_field.\n',
        }),
      );
      // Inside a longer path / rule: not named.
      expect(r.bugFor(red('tests', 'test/a_test.dart', 'test: t')), isNull);
      expect(
        r.bugFor(red('analyze', 'lib/src/b.dart', 'warning dead_code: Dead')),
        isNull,
      );
      expect(
        r.bugFor(red('packages', 'packages/fushi/test/a_test.dart', 'test: t')),
        isNull,
      );
      // Whole: named, also from the root, as a relative link, before a
      // full stop or a :line.
      expect(
        r.bugFor(
          red('packages', 'packages/fushi_cli/test/a_test.dart', 'test: t'),
        ),
        'BUG-9003-z',
      );
      expect(
        r.bugFor(red('tests', 'test/d_test.dart', 'test: t')),
        'BUG-9003-z',
      );
      expect(
        r.bugFor(red('tests', 'test/e_test.dart', 'test: t')),
        'BUG-9003-z',
      );
      expect(
        r.bugFor(red('analyze', 'lib/f.dart', 'warning unused_field: Unused')),
        'BUG-9003-z',
      );
      // A package path is repository-relative: no fushi/ prefix for it.
      expect(r.bugFor(red('packages', 'test/e_test.dart', 'test: t')), isNull);
    });
  });
}
