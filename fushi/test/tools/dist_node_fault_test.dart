// When a red suite is the machine's own trouble (tool/test_flow/
// dist_node_fault.dart, BUG-6861). The contract that matters: a real
// regression -- red anywhere again, red only on Windows, red now and then --
// is never called the machine's.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/dist_node_fault.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;
import '../../tool/test_flow/dist_results.dart';

const String _suite = 'test/a_test.dart';
const String _timeout =
    'TimeoutException after 0:00:30.000000: Test timed out after 30 seconds.';

/// A batch of one suite: test name -> error (null: passes, `skip`: skipped).
DistBatchResult _batch(
  String node,
  Map<String, String?> tests, {
  int id = 1,
  String suite = _suite,
}) {
  final bool red = tests.values.any((String? e) => e != null && e != 'skip');
  int n = 0;
  return DistBatchResult(
    batchId: id,
    worker: node,
    files: <String>[suite],
    exitCode: red ? 1 : 0,
    elapsed: const Duration(seconds: 1),
    lines: <String>[
      '{"type":"start"}',
      jsonEncode(<String, Object?>{
        'type': 'suite',
        'suite': <String, Object?>{'id': 0, 'path': '/x/fushi/$suite'},
      }),
      for (final MapEntry<String, String?> t in tests.entries) ...<String>[
        jsonEncode(<String, Object?>{
          'type': 'testStart',
          'test': <String, Object?>{'id': ++n, 'name': t.key, 'suiteID': 0},
        }),
        if (t.value != null && t.value != 'skip')
          jsonEncode(<String, Object?>{
            'type': 'error',
            'testID': n,
            'error': t.value,
            'stackTrace': '',
          }),
        jsonEncode(<String, Object?>{
          'type': 'testDone',
          'testID': n,
          'result': t.value == null || t.value == 'skip'
              ? 'success'
              : 'failure',
          'skipped': t.value == 'skip',
          'hidden': false,
        }),
      ],
      jsonEncode(<String, Object?>{'type': 'done', 'success': !red}),
    ],
  );
}

const Map<String, DistPlatform> _platforms = <String, DistPlatform>{
  'local': DistPlatform.windows,
  'wight-win': DistPlatform.windows,
  'self-linux': DistPlatform.linux,
  'cloud-1': DistPlatform.linux,
  'self-mac': DistPlatform.macos,
};

DistSuiteRun _run(String node, Map<String, String?> tests, {int id = 1}) =>
    DistSuiteRun.of(
      _batch(node, tests, id: id),
      _suite,
      platform: _platforms[node],
    );

void main() {
  const Map<String, String?> green = <String, String?>{'t': null, 'u': null};
  DistSuiteRun red(String error, [String node = 'wight-win']) =>
      _run(node, <String, String?>{'t': error, 'u': null});

  test('a timeout takes two greens on the platform, anything else three', () {
    for (final (String error, int needed) in <(String, int)>[
      (_timeout, 2),
      ('Expected: 1\n  Actual: 0', 3),
      ('Bad state: filler exited 0 before full', 3),
    ]) {
      final DistSuiteRun r = red(error);
      for (int n = 0; n <= 4; n++) {
        final DistNodeVerdict v = judgeNodeRed(r, <DistSuiteRun>[
          for (int i = 0; i < n; i++) _run('local', green, id: 10 + i),
        ]);
        expect(v.nodeOnly, n >= needed, reason: '$error after $n');
        expect(v.open, n < needed);
      }
    }
  });

  test('a timeout beside another error is not a timeout', () {
    expect(
      _run('wight-win', const <String, String?>{
        't': _timeout,
        'u': 'Expected: true',
      }).kind,
      DistRedKind.assertion,
    );
  });

  test('red once more anywhere is red, however many greens there are', () {
    for (final String node in <String>['local', 'self-linux', 'wight-win']) {
      final DistNodeVerdict v = judgeNodeRed(red(_timeout), <DistSuiteRun>[
        for (int i = 0; i < 5; i++) _run('local', green, id: 10 + i),
        DistSuiteRun.of(
          _batch(node, const <String, String?>{'other': 'boom'}, id: 30),
          _suite,
          platform: _platforms[node],
        ),
      ]);
      expect(v.nodeOnly, isFalse, reason: node);
      expect(v.open, isFalse, reason: 'nothing more to ask');
    }
  });

  test('red on Windows, green on Linux and macOS: not shown, and still open '
      'to another Windows machine', () {
    final DistNodeVerdict v = judgeNodeRed(red(_timeout), <DistSuiteRun>[
      for (int i = 0; i < 4; i++) ...<DistSuiteRun>[
        _run('self-linux', green, id: 10 + i),
        _run('self-mac', green, id: 20 + i),
      ],
    ]);
    expect(v.nodeOnly, isFalse);
    expect(v.open, isTrue);
    expect(v.greens, isEmpty);
  });

  test('a green that does not count: the same machine, the same batch, the '
      'failing test skipped or not there, no platform known', () {
    final DistSuiteRun r = red(_timeout);
    bool own(List<DistSuiteRun> others) => judgeNodeRed(r, others).nodeOnly;
    expect(
      own(<DistSuiteRun>[
        _run('wight-win', green, id: 2),
        _run('wight-win', green, id: 3),
      ]),
      isFalse,
    );
    expect(
      own(<DistSuiteRun>[
        _run('local', green, id: 2),
        _run('local', green, id: 2),
      ]),
      isFalse,
    );
    for (final Map<String, String?> without in <Map<String, String?>>[
      const <String, String?>{'t': 'skip', 'u': null},
      const <String, String?>{'u': null},
    ]) {
      expect(
        own(<DistSuiteRun>[
          for (int i = 2; i < 6; i++) _run('local', without, id: i),
        ]),
        isFalse,
      );
    }
    final DistSuiteRun unknown = DistSuiteRun.of(
      _batch('new-box', const <String, String?>{'t': _timeout}),
      _suite,
      platform: null,
    );
    expect(
      judgeNodeRed(unknown, <DistSuiteRun>[
        for (int i = 2; i < 6; i++) _run('local', green, id: i),
      ]).nodeOnly,
      isFalse,
    );
  });

  test('a suite that does not load is red whatever is green elsewhere', () {
    final DistSuiteRun r = _run('wight-win', const <String, String?>{
      'loading /x/fushi/test/a_test.dart':
          "Failed to load: lib/a.dart:1:1: Error: Type 'X' not found.",
    });
    expect(r.kind, DistRedKind.load);
    final DistNodeVerdict v = judgeNodeRed(r, <DistSuiteRun>[
      for (int i = 2; i < 9; i++) _run('local', green, id: i),
    ]);
    expect((v.nodeOnly, v.open), (false, false));
  });

  test('an error of no suite of the batch is every suite\'s', () {
    final DistBatchResult r = _batch('wight-win', green);
    final DistBatchResult stray = DistBatchResult(
      batchId: 1,
      worker: 'wight-win',
      files: const <String>['test/b_test.dart'],
      exitCode: 1,
      elapsed: Duration.zero,
      lines: <String>[
        ...r.lines.take(r.lines.length - 1),
        jsonEncode(<String, Object?>{
          'type': 'error',
          'testID': 1,
          'error': 'boom',
        }),
        '{"type":"done","success":false}',
      ],
    );
    expect(redSuitesOf(stray), <String>{'test/b_test.dart'});
  });

  test('an error nobody can place -- beside a failed test, alone, a load, or '
      'none at all -- is cleared by no green', () {
    DistSuiteRun of(List<String> lines) => DistSuiteRun.of(
      DistBatchResult(
        batchId: 1,
        worker: 'wight-win',
        files: const <String>[_suite],
        exitCode: 1,
        elapsed: Duration.zero,
        lines: lines,
      ),
      _suite,
      platform: DistPlatform.windows,
    );
    String event(String type, Map<String, Object?> of) =>
        jsonEncode(<String, Object?>{'type': type, ...of});
    List<String> stray(String name) => <String>[
      event('testStart', <String, Object?>{
        'test': <String, Object?>{'id': 77, 'name': name, 'suiteID': 9},
      }),
      event('error', <String, Object?>{'testID': 77, 'error': 'boom'}),
    ];
    final List<String> failed = _batch('wight-win', const <String, String?>{
      't': _timeout,
      'u': null,
    }).lines;
    final List<String> passed = _batch('wight-win', green).lines;
    expect(of(failed).kind, DistRedKind.timeout);
    for (final (String what, List<String> lines, DistRedKind kind)
        in <(String, List<String>, DistRedKind)>[
          (
            'beside a failed test',
            <String>[
              ...failed.take(failed.length - 1),
              ...stray('x'),
              failed.last,
            ],
            DistRedKind.unclear,
          ),
          (
            'alone',
            <String>[
              ...passed.take(passed.length - 1),
              ...stray('x'),
              passed.last,
            ],
            DistRedKind.unclear,
          ),
          (
            'a load',
            <String>[
              ...failed.take(failed.length - 1),
              ...stray('loading /x/other_test.dart'),
              failed.last,
            ],
            DistRedKind.load,
          ),
          (
            'no error',
            <String>[
              ...passed.take(passed.length - 1),
              event('done', <String, Object?>{'success': false}),
            ],
            DistRedKind.unclear,
          ),
          ('no event', const <String>[], DistRedKind.unclear),
        ]) {
      final DistSuiteRun r = of(lines);
      expect((r.ok, r.kind), (false, kind), reason: what);
      final DistNodeVerdict v = judgeNodeRed(r, <DistSuiteRun>[
        for (int i = 2; i < 9; i++) _run('local', green, id: i),
      ]);
      expect((v.nodeOnly, v.open), (false, false), reason: what);
    }
  });

  test('a red without a test named is cleared by no green', () {
    expect(
      judgeNodeRed(
        const DistSuiteRun(
          suite: _suite,
          node: 'wight-win',
          platform: DistPlatform.windows,
          batch: 1,
          ok: false,
          kind: DistRedKind.timeout,
        ),
        <DistSuiteRun>[for (int i = 2; i < 9; i++) _run('local', green, id: i)],
      ).nodeOnly,
      isFalse,
    );
  });

  // 2026-12-25, the reds a person ran the gate again for, by what the logs
  // say: only wight-win, once green here. One green is not enough any more;
  // the scheduler asks for the rest itself.
  group('the reds of 2026-12-25', () {
    const String heavyJob = 'a run is bound to its caller and its CPU use';
    for (final (String what, Map<String, String?> tests, int needed)
        in <(String, Map<String, String?>, int)>[
          (
            'f7e0cbec7f20 ankidroid_live_target_test',
            const <String, String?>{
              'resolver observes absent-available-absent': _timeout,
              'resolver observes parallel-main-priority': _timeout,
            },
            2,
          ),
          (
            'f7e0cbec7f20 heavy_job_test',
            const <String, String?>{
              heavyJob:
                  'Expected: a value greater than Duration:<0:00:00.000000>',
              'a command held at its ceiling':
                  'Bad state: filler exited 0 before full',
            },
            3,
          ),
          (
            'f7e0cbec7f20 direct_anki_provider_contract_test',
            const <String, String?>{'unknown-deck-id-reads-as-null': _timeout},
            2,
          ),
          (
            'd03595252f25 custom_font_weight_css_test',
            const <String, String?>{
              'real Chromium':
                  'TimeoutException after 0:00:40.000000: Future not completed',
            },
            2,
          ),
          (
            'd03595252f25, c8c84e0282fc heavy_analyze_path_test',
            const <String, String?>{
              'junction':
                  'FileSystemException: this process may not go through the '
                  'junction it made',
            },
            3,
          ),
        ]) {
      test(what, () {
        final DistSuiteRun r = _run('wight-win', tests);
        final Map<String, String?> passed = <String, String?>{
          for (final String t in tests.keys) t: null,
        };
        DistNodeVerdict after(int n) => judgeNodeRed(r, <DistSuiteRun>[
          for (int i = 0; i < n; i++) _run('local', passed, id: 40 + i),
        ]);
        expect(after(1).nodeOnly, isFalse);
        expect(after(1).open, isTrue);
        expect(after(needed).nodeOnly, isTrue);
        expect(after(needed).why, contains('only on wight-win'));
      });
    }
  });

  group('ledger', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('node_faults_'));
    tearDown(() => dir.deleteSync(recursive: true));

    DistNodeFault fault(
      String suite,
      String node,
      String commit, {
      int at = 9,
    }) => DistNodeFault(
      atUs: at,
      commit: commit,
      suite: suite,
      node: node,
      kind: 'timeout',
      error: _timeout,
      greenOn: const <String>['local', 'local'],
      spawns: true,
    );

    test('what is written is read back, a broken line is not in the way', () {
      final File f = File('${dir.path}/deep/$kDistNodeFaultsFile');
      expect(readNodeFaults(f, sinceUs: 0), isEmpty);
      appendNodeFaults(f, <DistNodeFault>[fault('a', 'n', 'c', at: 1)]);
      f.writeAsStringSync('{"atUs":\n', mode: FileMode.append);
      appendNodeFaults(f, <DistNodeFault>[fault('b', 'n', 'c')]);
      final List<DistNodeFault> all = readNodeFaults(f, sinceUs: 0);
      expect(all.map((DistNodeFault e) => e.suite), <String>['a', 'b']);
      expect(all.last.toJson(), fault('b', 'n', 'c').toJson());
      expect(readNodeFaults(f, sinceUs: 5).single.suite, 'b');
    });

    test(
      'a suite excused at three commits, or on a second machine, is named',
      () {
        expect(
          distRepeatedFaults(<DistNodeFault>[
            fault('once', 'n', 'c1'),
            fault('same commit', 'n', 'c1'),
            fault('same commit', 'n', 'c1'),
            fault('same commit', 'n', 'c1'),
          ]),
          isEmpty,
        );
        final List<String> lines = distRepeatedFaults(<DistNodeFault>[
          fault('two', 'n', 'c1'),
          fault('two', 'm', 'c2'),
          for (int i = 0; i < 3; i++) fault('one', 'n', 'c$i'),
        ]);
        expect(lines, hasLength(2));
        expect(lines.first, startsWith('one: excused at 3 commit(s)'));
        expect(lines.last, allOf(startsWith('two:'), contains('unstable')));
      },
    );
  });
}
