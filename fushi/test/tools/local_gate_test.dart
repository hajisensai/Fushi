// tool/local_gate.dart: the command line, the commit status it posts and the
// verdicts it reads (a test item in which nothing ran is red, never green).

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart';
import '../../tool/test_flow/local_gate_baseline.dart';

void main() {
  const String sha = '0123456789abcdef0123456789abcdef01234567';

  group('LocalGateOptions.parse', () {
    test('--pr / --ref, both = and space forms', () {
      expect(LocalGateOptions.parse(<String>['--pr=5002']).pr, 5002);
      expect(LocalGateOptions.parse(<String>['--pr', '12']).pr, 12);
      final LocalGateOptions r = LocalGateOptions.parse(<String>[
        '--ref=integ/1207',
        '--base',
        'origin/main',
      ]);
      expect(r.ref, 'integ/1207');
      expect(r.base, 'origin/main');
      expect(r.pr, isNull);
    });

    test('defaults: every item, status posted, the Fushi repo', () {
      final LocalGateOptions o = LocalGateOptions.parse(<String>['--pr=1']);
      expect(o.items, kLocalGateItems);
      expect(o.postStatus, isTrue);
      expect(o.dryRun, isFalse);
      expect(o.keep, isFalse);
      expect(o.repo, 'hajisensai/Fushi');
    });

    test('flags', () {
      final LocalGateOptions o = LocalGateOptions.parse(<String>[
        '--ref=HEAD',
        '--no-status',
        '--dry-run',
        '--keep',
        '--repo=me/fork',
        '--workdir=D:/x',
      ]);
      expect(o.postStatus, isFalse);
      expect(o.dryRun, isTrue);
      expect(o.keep, isTrue);
      expect(o.repo, 'me/fork');
      expect(o.workdir, 'D:/x');
    });

    test('--only keeps the canonical order and refuses unknown items', () {
      expect(
        LocalGateOptions.parse(<String>[
          '--pr=1',
          '--only=tests,analyze',
        ]).items,
        <String>['analyze', 'tests'],
      );
      expect(
        () => LocalGateOptions.parse(<String>['--pr=1', '--only=lint']),
        throwsFormatException,
      );
      expect(
        () => LocalGateOptions.parse(<String>['--pr=1', '--only=']),
        throwsFormatException,
      );
    });

    test('exactly one of --pr / --ref; bad values refused', () {
      for (final List<String> bad in <List<String>>[
        <String>[],
        <String>['--pr=1', '--ref=HEAD'],
        <String>['--pr=abc'],
        <String>['--pr=0'],
        <String>['--pr'],
        <String>['--ref=HEAD', '--repo=nope'],
        <String>['--ref=HEAD', '--wat'],
      ]) {
        expect(
          () => LocalGateOptions.parse(bad),
          throwsFormatException,
          reason: '$bad',
        );
      }
    });
  });

  group('merge permission', () {
    test('ALLOWED_AUTHORS parses; a missing line is null', () {
      expect(parseMergeAllowlist("  ALLOWED_AUTHORS: 'a  B'\n"), <String>[
        'a',
        'B',
      ]);
      expect(parseMergeAllowlist('nothing here'), isNull);
    });

    test('allowlisted (case-insensitive) or labelled passes, else refused', () {
      const List<String> list = <String>['hajisensai', 'W1ght'];
      expect(
        mergeNotPermittedReason(
          author: 'w1ght',
          labels: const <String>[],
          allowlist: list,
        ),
        isNull,
      );
      expect(
        mergeNotPermittedReason(
          author: 'outsider',
          labels: const <String>['merge-approved'],
          allowlist: list,
        ),
        isNull,
      );
      expect(
        mergeNotPermittedReason(
          author: 'outsider',
          labels: const <String>['full-ci'],
          allowlist: list,
        ),
        contains("'outsider' is not on the merge allowlist"),
      );
      // No allowlist readable from the base: nobody passes without the label.
      expect(
        mergeNotPermittedReason(
          author: 'hajisensai',
          labels: const <String>[],
          allowlist: null,
        ),
        isNotNull,
      );
    });
  });

  group('statusCommand', () {
    test('posts local-gate/<item> on the commit', () {
      expect(
        statusCommand(
          repo: 'hajisensai/Fushi',
          sha: sha,
          item: 'tests',
          state: GateState.success,
          description: '12 tests passed',
        ),
        <String>[
          'api',
          '--method',
          'POST',
          'repos/hajisensai/Fushi/statuses/$sha',
          '-f',
          'state=success',
          '-f',
          'context=local-gate/tests',
          '-f',
          'description=12 tests passed',
        ],
      );
    });

    test('pending / failure / error states and an optional target_url', () {
      for (final GateState s in GateState.values) {
        expect(
          statusCommand(
            repo: 'o/r',
            sha: sha,
            item: 'analyze',
            state: s,
            description: 'x',
          ),
          contains('state=${s.name}'),
        );
      }
      expect(
        statusCommand(
          repo: 'o/r',
          sha: sha,
          item: 'analyze',
          state: GateState.failure,
          description: 'x',
          targetUrl: 'https://example.test/log',
        ).sublist(10),
        <String>['-f', 'target_url=https://example.test/log'],
      );
    });

    test('the description is one line of at most 140 characters', () {
      final String long = 'a\nb ${'x' * 300}';
      final List<String> cmd = statusCommand(
        repo: 'o/r',
        sha: sha,
        item: 'format',
        state: GateState.failure,
        description: long,
      );
      final String d = cmd
          .firstWhere((String a) => a.startsWith('description='))
          .substring('description='.length);
      expect(d.length, kStatusDescriptionMax);
      expect(d, startsWith('a b x'));
      expect(d, isNot(contains('\n')));
    });

    test('refuses a short sha or an item that is not a gate item', () {
      expect(
        () => statusCommand(
          repo: 'o/r',
          sha: 'abc123',
          item: 'tests',
          state: GateState.success,
          description: 'x',
        ),
        throwsArgumentError,
      );
      expect(
        () => statusCommand(
          repo: 'o/r',
          sha: sha,
          item: 'goldens',
          state: GateState.success,
          description: 'x',
        ),
        throwsArgumentError,
      );
    });
  });

  group('gate status', () {
    test('only ever success on the gate context, marked local', () {
      final List<String> cmd = gateStatusCommand(
        repo: 'hajisensai/Fushi',
        sha: sha,
        description: 'every item green',
      );
      expect(cmd, contains('state=success'));
      expect(cmd, contains('context=gate'));
      expect(cmd, contains('description=local: every item green'));
      expect(cmd.where((String a) => a.startsWith('state=')), <String>[
        'state=success',
      ]);
      expect(
        () => gateStatusCommand(repo: 'o/r', sha: 'HEAD', description: 'x'),
        throwsArgumentError,
      );
    });

    test('--keep-hosted keeps the hosted runs', () {
      expect(LocalGateOptions.parse(<String>['--pr=1']).cancelHosted, isTrue);
      expect(
        LocalGateOptions.parse(<String>[
          '--pr=1',
          '--keep-hosted',
        ]).cancelHosted,
        isFalse,
      );
    });

    test('cancels the unfinished runs of that branch only', () {
      expect(
        hostedRunsToCancel(<Map<String, dynamic>>[
          <String, dynamic>{
            'databaseId': 1,
            'status': 'queued',
            'headBranch': 'b',
          },
          <String, dynamic>{
            'databaseId': 2,
            'status': 'in_progress',
            'headBranch': 'b',
          },
          <String, dynamic>{
            'databaseId': 3,
            'status': 'completed',
            'headBranch': 'b',
          },
          <String, dynamic>{
            'databaseId': 4,
            'status': 'queued',
            'headBranch': 'other',
          },
          <String, dynamic>{
            'databaseId': 5,
            'status': 'waiting',
            'headBranch': 'b',
          },
        ], 'b'),
        <int>[1, 2, 5],
      );
    });
  });

  group('judgeDistTest', () {
    test('passed with tests ran is green', () {
      final GateVerdict v = judgeDistTest(
        0,
        'noise\nDIST TEST VERDICT: PASSED - 19 of 19 suites, 256 tests ran on 2 worker(s) in 55s\n',
      );
      expect(v.ok, isTrue);
      expect(v.summary, '256 tests passed in 19/19 suites');
    });

    test('zero tests ran is red even with exit 0 and PASSED', () {
      final GateVerdict v = judgeDistTest(
        0,
        'DIST TEST VERDICT: PASSED - 0 of 0 suites, 0 tests ran on 1 worker(s) in 1s',
      );
      expect(v.ok, isFalse);
      expect(v.summary, '0 tests ran');
    });

    test('no verdict line, a non-zero exit or FAILED / NOT RUN is red', () {
      expect(judgeDistTest(0, 'flutter crashed').ok, isFalse);
      expect(
        judgeDistTest(
          1,
          'DIST TEST VERDICT: PASSED - 3 of 3 suites, 9 tests ran on 1 worker(s) in 2s',
        ).ok,
        isFalse,
      );
      expect(
        judgeDistTest(
          1,
          'DIST TEST VERDICT: FAILED - 1 of 8 batch(es) failed (tests completed: 363)',
        ).ok,
        isFalse,
      );
      expect(
        judgeDistTest(
          75,
          'DIST TEST VERDICT: NOT RUN - no node was available for 1 of 81 suite(s)',
        ).ok,
        isFalse,
      );
    });

    test('the last verdict line counts; suites left to CI are named', () {
      final GateVerdict v = judgeDistTest(
        0,
        'DIST TEST VERDICT: FAILED - old\n'
        'DIST TEST VERDICT: PASSED - 80 of 81 suites, 730 tests ran on 2 worker(s) in 107s; '
        '1 suite(s) not run here, no worker can run them (left to CI): x needs macos\n',
      );
      expect(v.ok, isTrue);
      expect(v.summary, contains('1 suite(s) no node can run'));
    });
  });

  group('judgeDistAnalyze', () {
    test('exit 0 and -> exit 0 is green', () {
      expect(
        judgeDistAnalyze(
          0,
          'No issues found!\nDIST ANALYZE: ran on self-linux in 245s -> exit 0\n',
        ).ok,
        isTrue,
      );
    });

    test('issues, a non-zero exit or no line is red', () {
      final GateVerdict v = judgeDistAnalyze(
        1,
        '3 issues found.\nDIST ANALYZE: ran on local in 200s -> exit 1\n',
      );
      expect(v.ok, isFalse);
      expect(v.summary, contains('3 issue(s)'));
      expect(judgeDistAnalyze(0, 'nothing').ok, isFalse);
    });

    test('placed here (no DIST ANALYZE line): the analyzer summary + exit', () {
      expect(
        judgeDistAnalyze(
          0,
          'Analyzing fushi...\nNo issues found! (ran in 400s)\n',
        ).ok,
        isTrue,
      );
      final GateVerdict v = judgeDistAnalyze(
        1,
        'warning - asset_does_not_exist\n\n1 issue found. (ran in 515.7s)\n',
      );
      expect(v.ok, isFalse);
      expect(v.summary, contains('1 issue(s)'));
      expect(judgeDistAnalyze(1, 'No issues found!\n').ok, isFalse);
    });

    test('the node it ran on: the DIST ANALYZE line, else this machine', () {
      expect(
        gateAnalyzeNode(
          'error - x\n1 issue found.\n'
          'DIST ANALYZE: ran on self-linux in 512s -> exit 1\n',
        ),
        'self-linux',
      );
      expect(gateAnalyzeNode('1 issue found. (ran in 515.7s)\n'), 'local');
    });
  });

  group('judgeNodeTests', () {
    test('node:test summary with tests is green, zero tests red', () {
      expect(judgeNodeTests(0, 'ℹ tests 171\nℹ pass 171\n').ok, isTrue);
      expect(
        judgeNodeTests(0, '# tests 4\n# pass 4\n').summary,
        '4 node tests passed',
      );
      expect(judgeNodeTests(0, 'ℹ tests 0\n').ok, isFalse);
      expect(judgeNodeTests(1, 'ℹ tests 3\nℹ fail 1\n').ok, isFalse);
    });
  });

  group('selection', () {
    test('pre_push_check --list lines', () {
      expect(
        parsePrePushList(
          'Pre-push check: 2 app tests\n'
          '  test/a/b_test.dart  [scope,path]\n'
          '  test/c_test.dart  []\n'
          '  lib/not_a_test.dart  [x]\n',
        ),
        <String>['test/a/b_test.dart', 'test/c_test.dart'],
      );
    });

    // BUG-5916: pre_push_check prints repo-relative `fushi/test/...` lines
    // (pre_push_check.dart `'  $t  [${why.join(',')}]'`); matching only
    // `test/...` dropped every listed test and the tests item ran the scope
    // guards alone.
    test('pre_push_check --list as it really prints (fushi/ prefix)', () {
      const String out =
          'pre-push: 2 changed file(s), budget selection (--wide for everything)\n'
          '  app tests: 2 = 1 scan-scope + 1 path-literal + 0 via-helper'
          ' + 0 import-impact + 0 ci-config guards (deduplicated)\n'
          '  fushi/test/a/b_test.dart  [scope]\n'
          '  fushi/test/settings/c_test.dart  [path,import]\n';
      expect(parsePrePushList(out), <String>[
        'test/a/b_test.dart',
        'test/settings/c_test.dart',
      ]);
      expect(prePushListCount(out), 2);
      expect(prePushListMismatch(out), isNull);
    });

    test('a count the parse does not reach turns the selection red', () {
      expect(
        prePushListMismatch(
          '  app tests: 3 = 3 scan-scope\n  fushi/test/a_test.dart  [scope]\n',
        ),
        contains('announced 3'),
      );
      expect(
        prePushListMismatch('  fushi/test/a_test.dart  [scope]\n'),
        isNotNull,
      );
      expect(
        prePushListMismatch(
          'pre-push: no changed files against the merge base; '
          'nothing to check.\n',
        ),
        isNull,
      );
    });

    // The fixture above copies pre_push_check's print format; this keeps the
    // two from drifting apart again.
    test('pre_push_check still prints its list in that format', () {
      final String src = File('tool/pre_push_check.dart').readAsStringSync();
      expect(src, contains("'  app tests: \${appTests.length} = '"));
      expect(src, contains("stdout.writeln('  \$t  [\${why.join(',')}]');"));
    });

    test('path lists skip blanks and comments', () {
      expect(parsePathList('a\n\n# c\n b \n'), <String>['a', 'b']);
    });

    test('changed packages: only with tests, never fushi_server', () {
      expect(
        changedPackages(<String>[
          'packages/fushi_engine/lib/a.dart',
          'packages/fushi_engine/test/b.dart',
          'packages/fushi_server/lib/c.dart',
          'packages/no_tests/lib/d.dart',
          'fushi/lib/e.dart',
        ], (String p) => p != 'packages/no_tests'),
        <String>['packages/fushi_engine'],
      );
    });
  });

  group('baseline verdict', () {
    GateRed red(
      String subject,
      GateRedKind kind, {
      String detail = 'test: t',
    }) => GateRed(
      item: 'tests',
      subject: subject,
      detail: detail,
      kind: kind,
      why: '',
      node: 'local',
    );

    test('a new red keeps the item red, pre-existing ones counted beside', () {
      final GateVerdict v = verdictFromReds(<GateRed>[
        red('test/a_test.dart', GateRedKind.fresh),
        red('test/b_test.dart', GateRedKind.preexisting),
      ], ran: '2 suite(s) ran');
      expect(v.ok, isFalse);
      expect(v.summary, contains('1 new red(s) in 1: test/a_test.dart'));
      expect(v.summary, contains('1 pre-existing'));
      expect(v.reds, hasLength(2));
    });

    test('only pre-existing reds: green, and every one in an open BUG', () {
      final GateVerdict v = verdictFromReds(<GateRed>[
        red('test/b_test.dart', GateRedKind.preexisting),
      ], ran: '2 suite(s) ran');
      expect(v.ok, isTrue);
      expect(v.summary, 'no new red (2 suite(s) ran); 1 pre-existing');

      final GateVerdict registered = withRegistry(
        v,
        GateBugRegistry(<String, String>{
          'BUG-9001-x': '[ ] ① `fushi/test/b_test.dart`',
        }),
      );
      expect(registered.ok, isTrue);
      expect(registered.summary, endsWith('(BUG-9001)'));

      final GateVerdict unregistered = withRegistry(
        v,
        GateBugRegistry(const <String, String>{}),
      );
      expect(unregistered.ok, isFalse);
      expect(
        unregistered.summary,
        startsWith('1 pre-existing red(s) in no open BUG'),
      );
      expect(unregistered.summary, contains('test/b_test.dart'));
    });

    test('a green run without reds needs no register', () {
      const GateVerdict v = GateVerdict.pass('12 tests passed');
      expect(
        withRegistry(v, GateBugRegistry(const <String, String>{})).ok,
        isTrue,
      );
    });

    test('git cat-file --batch answers parse per requested path', () {
      const String body = 'BUG ① ok';
      final List<int> utf = utf8.encode(body);
      final List<int> answer = <int>[
        ...'1111 blob ${utf.length}\n'.codeUnits,
        ...utf,
        10,
        ...'docs/bugs/missing.md missing\n'.codeUnits,
        ...'2222 blob 2\n'.codeUnits,
        ...'hi'.codeUnits,
        10,
      ];
      expect(
        parseCatFileBatch(answer, <String>[
          'docs/bugs/a.md',
          'docs/bugs/missing.md',
          'docs/bugs/b.md',
        ]),
        <String, String>{'docs/bugs/a.md': body, 'docs/bugs/b.md': 'hi'},
      );
    });
  });
}
