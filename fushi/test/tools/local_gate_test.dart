// tool/local_gate.dart: the command line, the commit status it posts and the
// verdicts it reads (a test item in which nothing ran is red, never green).

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/local_gate.dart';
import '../../tool/sched/sched_launch.dart'
    show SchedReleased, kSchedGenerationFile;
import '../../tool/sched/sched_model.dart'
    show SchedPriority, kLocalGatePriorityEnv;
import '../../tool/sched/sched_protocol.dart' show kSchedGeneration;
import '../../tool/test_flow/cloud_credit.dart' show CloudUnproven;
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

    test('assistance only contributes PR units and keeps hosted CI', () {
      final LocalGateOptions o = LocalGateOptions.parse(<String>[
        '--pr=7',
        '--assist-hosted',
      ]);
      expect(o.assistHosted, isTrue);
      expect(o.items, <String>['tests']);
      expect(o.cancelHosted, isFalse);
      expect(LocalGateOptions.parse(<String>['--pr=7']).assistHosted, isFalse);
      for (final List<String> args in <List<String>>[
        ['--ref=develop'],
        ['--pr=7', '--no-status'],
        ['--pr=7', '--only=tests'],
        ['--pr=7', '--base=main'],
      ]) {
        expect(
          () => LocalGateOptions.parse(<String>[...args, '--assist-hosted']),
          throwsFormatException,
        );
      }
    });

    test('release assistance takes no commit, base or items of its own', () {
      final LocalGateOptions o = LocalGateOptions.parse(<String>[
        '--assist-release',
        '--repo=o/n',
      ]);
      expect(o.assistRelease, isTrue);
      expect(o.assistHosted, isTrue);
      expect(o.cancelHosted, isFalse);
      expect(
        o.priority(<String, String>{kLocalGatePriorityEnv: 'gate'}),
        SchedPriority.normal,
      );
      for (final String more in <String>[
        '--pr=7',
        '--ref=develop',
        '--base=main',
        '--only=tests',
        '--assist-hosted',
        '--no-status',
        '--workdir=/x',
      ]) {
        expect(
          () => LocalGateOptions.parse(<String>['--assist-release', more]),
          throwsFormatException,
          reason: more,
        );
      }
    });

    test('the check before a release takes a commit and nothing else', () {
      final LocalGateOptions o = LocalGateOptions.parse(<String>[
        '--release-static=develop',
        '--repo=o/n',
      ]);
      expect(o.releaseStatic, 'develop');
      expect(o.postStatus, isTrue);
      expect(o.repo, 'o/n');
      expect(o.assistRelease, isFalse);
      for (final List<String> bad in <List<String>>[
        <String>['--release-static='],
        <String>['--release-static=HEAD'],
        <String>['--release-static=develop', '--pr=7'],
        <String>['--release-static=develop', '--assist-release'],
      ]) {
        expect(
          () => LocalGateOptions.parse(bad),
          throwsFormatException,
          reason: '$bad',
        );
      }
    });

    test('manual and automatic assistance never claim merge priority', () {
      final assist = LocalGateOptions.parse(['--pr=7', '--assist-hosted']);
      final gate = LocalGateOptions.parse(['--pr=7']);
      for (final env in <Map<String, String>>[
        {},
        {kLocalGatePriorityEnv: 'gate'},
        {kLocalGatePriorityEnv: 'normal'},
      ]) {
        expect(assist.priority(env), SchedPriority.normal);
        expect(
          gate.priority(env),
          env[kLocalGatePriorityEnv] == 'normal'
              ? SchedPriority.normal
              : SchedPriority.gate,
        );
      }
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

    const String repo = 'owner/project';
    const String branch = 'topic';
    const LocalGateOptions pr = LocalGateOptions(pr: 12, repo: repo);
    Map<String, dynamic> run(int id, [String status = 'queued']) =>
        <String, dynamic>{
          'id': id,
          'status': status,
          'event': 'pull_request',
          'head_branch': branch,
          'head_sha': sha,
          'head_repository': <String, dynamic>{'full_name': repo},
          'pull_requests': <Map<String, int>>[
            <String, int>{'number': 12},
          ],
        };

    test(
      'only unfinished runs bound to this repo, PR, branch and checked commit',
      () {
        expect(
          hostedRunsToCancel(
            <dynamic>[
              run(1),
              run(2, 'in_progress'),
              run(3, 'completed'),
              run(4, 'waiting'),
              run(5, 'pending'),
              run(6)..['head_branch'] = 'other',
              run(7)..['head_sha'] = 'f' * 40,
              run(8)..['event'] = 'push',
              run(9)..['event'] = 'workflow_dispatch',
              run(10)
                ..['head_repository'] = <String, String>{
                  'full_name': 'fork/project',
                },
              run(11)..['pull_requests'] = <dynamic>[],
              run(12)
                ..['pull_requests'] = [
                  {'number': 13},
                ],
              run(13)
                ..['pull_requests'] = [
                  {'number': 12},
                  {'number': 13},
                ],
              run(14)..remove('status'),
              run(15)..remove('head_sha'),
              run(16)..remove('head_repository'),
              run(17)..remove('id'),
              null,
            ],
            repo: repo,
            branch: branch,
            sha: sha,
            pr: 12,
          ),
          <int>[1, 2, 4, 5],
        );
      },
    );

    test(
      'no cancellation without a verified gate and an explicit local PR',
      () async {
        final List<List<String>> calls = <List<String>>[];
        Future<void> check(
          LocalGateOptions options, {
          bool fork = false,
          bool verified = true,
        }) => cancelVerifiedHostedRuns(
          options: options,
          sha: sha,
          branch: branch,
          fork: fork,
          verified: verified,
          gh: (List<String> args) async {
            calls.add(args);
            return ProcessResult(
              1,
              0,
              jsonEncode({
                'workflow_runs': [run(1), run(2)..['head_sha'] = '1' * 40],
              }),
              '',
            );
          },
        );
        await check(pr, verified: false);
        await check(pr, fork: true);
        await check(const LocalGateOptions(ref: branch));
        await check(const LocalGateOptions(pr: 12, cancelHosted: false));
        await check(const LocalGateOptions(pr: 12, postStatus: false));
        await check(const LocalGateOptions(pr: 12, dryRun: true));
        expect(calls, isEmpty);
        await check(pr);
        expect(calls, <List<String>>[
          <String>[
            'api',
            'repos/$repo/actions/runs?event=pull_request&head_sha=$sha&per_page=100',
          ],
          <String>['run', 'cancel', '1', '--repo', repo],
        ]);
      },
    );

    test(
      'a failed or malformed Actions listing never issues a cancellation',
      () async {
        for (final ProcessResult response in <ProcessResult>[
          ProcessResult(
            1,
            1,
            jsonEncode({
              'workflow_runs': [run(7)],
            }),
            'offline',
          ),
          ProcessResult(1, 0, 'not JSON', ''),
          ProcessResult(1, 0, '{}', ''),
        ]) {
          int calls = 0;
          await cancelVerifiedHostedRuns(
            options: pr,
            sha: sha,
            branch: branch,
            fork: false,
            verified: true,
            gh: (List<String> args) async {
              calls++;
              expect(args.first, 'api');
              return response;
            },
          );
          expect(calls, 1);
        }
      },
    );

    test(
      'concurrent claims share one head read; no stale work after a confirmed move',
      () async {
        final List<String?> heads = <String?>[sha, null, 'not a SHA', '1' * 40];
        final UnitHeadCheck check = UnitHeadCheck(
          sha,
          () async => heads.removeAt(0),
        );
        expect(
          await Future.wait(<Future<bool>>[check.moved(), check.moved()]),
          <bool>[false, false],
        );
        expect(heads, hasLength(3));
        expect(await check.moved(), isFalse);
        expect(await check.moved(), isFalse);
        expect(await check.moved(), isTrue);
        expect(await check.moved(), isTrue);
        expect(heads, isEmpty);
      },
    );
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

  group('云端跑过的一轮：证不了的不带云端重跑，以重跑为准', () {
    GateSuiteRun run(String suite, String node, {bool ok = true}) =>
        GateSuiteRun(
          suite: suite,
          node: node,
          ok: ok,
          failing: ok ? const <String>{} : const <String>{'test: t'},
        );
    GateDistRun dist(
      List<GateSuiteRun> runs, {
      Set<String> noFairRun = const <String>{},
    }) => GateDistRun(
      suites: <String, GateSuiteRun>{
        for (final GateSuiteRun r in runs) r.suite: r,
      },
      reruns: const <String, List<GateSuiteRun>>{},
      noFairRun: noFairRun,
      leftToCi: const <String>{},
    );
    const List<String> files = <String>['a', 'b', 'c'];
    final GateDistRun first = dist(<GateSuiteRun>[
      run('a', 'cloud-1'),
      run('b', 'cloud-1', ok: false),
    ]);
    const CloudUnproven unproven = CloudUnproven(
      used: true,
      ran: true,
      why: <String, List<String>>{
        'b': <String>['red'],
      },
    );

    test('重跑哪些：证不了的，加上没有一次算数的；没用过云端就一个不多跑', () {
      expect(gateSuitesAgain(first, unproven, files, finished: true), <String>{
        'b',
        'c',
      });
      expect(
        gateSuitesAgain(
          first,
          const CloudUnproven.none(),
          files,
          finished: false,
        ),
        isEmpty,
      );
      expect(
        gateSuitesAgain(
          first,
          const CloudUnproven(
            used: true,
            ran: true,
            why: <String, List<String>>{},
            unreadable: true,
          ),
          files,
          finished: true,
        ),
        files.toSet(),
      );
    });

    test('首轮没跑到底：双平台套件可能只跑了一个平台，全部重跑（BUG-6438）', () {
      final Directory dir = Directory.systemTemp.createTempSync('gate_cut');
      addTearDown(() => dir.deleteSync(recursive: true));
      // a 在一个平台上绿了，另一个平台的那份还没派出去：流水里没有它的任何一行。
      File('${dir.path}/batches.jsonl').writeAsStringSync(
        '{"batch":1,"node":"cloud-1","purpose":"first","outcome":"ok",'
        '"exitCode":0,"ms":1,"paths":["a"]}\n',
      );
      final GateDistRun cut = readGateDistRun(dir, filtered: false);
      expect(cut.unaccounted(<String>['a']), isEmpty);
      const CloudUnproven green = CloudUnproven(
        used: true,
        ran: true,
        why: <String, List<String>>{},
      );
      Set<String> again() => gateSuitesAgain(cut, green, <String>[
        'a',
      ], finished: gateRunFinished(dir));
      expect(again(), <String>{'a'});
      File('${dir.path}/summary.md').writeAsStringSync('done');
      expect(again(), isEmpty);
    });

    test('整份只有 golden 的套件不进清单：它不会跑，等它就必红（BUG-6438）', () {
      final Directory dir = Directory.systemTemp.createTempSync('gate_golden');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/g_test.dart').writeAsStringSync(
        "@Tags(<String>['gold"
        "en'])\nlibrary;\nvoid main() {}\n",
      );
      File('${dir.path}/a_test.dart').writeAsStringSync('void main() {}\n');
      List<String> kept(List<String> files) =>
          gateRunnableSuites(dir.path, files);
      expect(kept(<String>['a_test.dart', 'g_test.dart']), <String>[
        'a_test.dart',
      ]);
      expect(kept(<String>['a_test.dart', 'gone_test.dart']), hasLength(2));
      expect(kept(<String>['g_test.dart']), <String>['g_test.dart']);
    });

    test('替 GitHub 跑的一片只差别的平台额外那一份：算绿、不重等（BUG-6900）', () {
      GateDistRun unit({
        Set<String> spared = const <String>{'c'},
        Set<String> unplaceable = const <String>{'c'},
        bool ok = true,
        List<String> ran = files,
      }) => GateDistRun(
        suites: <String, GateSuiteRun>{
          for (final String f in ran) f: run(f, 'local', ok: ok || f != 'a'),
        },
        reruns: const <String, List<GateSuiteRun>>{},
        noFairRun: const <String>{},
        leftToCi: const <String>{},
        unplaceable: unplaceable,
        unservedCopies: spared,
      );
      const GateVerdict notRun = GateVerdict.fail('exit 75: NOT RUN');
      bool ok(GateDistRun r, {int exit = 75}) =>
          judgeHostedUnit(notRun, exit, r, files).ok;
      expect(ok(unit()), isTrue);
      expect(ok(unit(), exit: 1), isFalse);
      expect(ok(unit(spared: const <String>{})), isFalse);
      expect(ok(unit(unplaceable: const <String>{'b', 'c'})), isFalse);
      expect(ok(unit(ok: false)), isFalse);
      expect(ok(unit(ran: const <String>['a', 'c'])), isFalse);

      const CloudUnproven cloud = CloudUnproven(
        used: true,
        ran: true,
        why: <String, List<String>>{
          'b': <String>['skipped'],
        },
      );
      Set<String> again({required bool hostedUnit}) => gateSuitesAgain(
        unit(),
        cloud,
        files,
        finished: true,
        hostedUnit: hostedUnit,
      );
      expect(again(hostedUnit: true), <String>{'b'});
      expect(again(hostedUnit: false), <String>{'b', 'c'});
      GateVerdict after({required bool hostedUnit}) => judgeRunAgain(
        unit(),
        const GateVerdict.pass('1 tests passed'),
        files: files,
        again: const <String>{'b'},
        hostedUnit: hostedUnit,
      );
      expect(after(hostedUnit: true).ok, isTrue);
      expect(after(hostedUnit: false).ok, isFalse);
    });

    test('重跑全绿才绿；红的、没跑成的都不放过', () {
      const Set<String> again = <String>{'b', 'c'};
      GateVerdict judge(GateDistRun second, GateVerdict later) => judgeRunAgain(
        first.replaced(again, second),
        later,
        files: files,
        again: again,
      );
      const GateVerdict pass = GateVerdict.pass('2 tests passed');
      final GateDistRun green = dist(<GateSuiteRun>[
        run('b', 'local'),
        run('c', 'local'),
      ]);
      expect(judge(green, pass).ok, isTrue);
      expect(judge(green, const GateVerdict.fail('exit 71')).ok, isFalse);
      expect(judge(green, const GateVerdict.fail(kNoTestsRan)).ok, isTrue);
      expect(judge(dist(<GateSuiteRun>[run('b', 'local')]), pass).ok, isFalse);
      final GateDistRun red = dist(<GateSuiteRun>[
        run('b', 'local', ok: false),
        run('c', 'local'),
      ]);
      expect(judge(red, const GateVerdict.fail('FAILED')).ok, isFalse);
      expect(first.replaced(again, red).red.single.node, 'local');
      expect(
        judgeRunAgain(
          dist(<GateSuiteRun>[for (final String f in files) run(f, 'local')]),
          const GateVerdict.fail(kNoTestsRan),
          files: files,
          again: files.toSet(),
        ).ok,
        isFalse,
        reason: '一条都没跑不算结果',
      );
    });
  });

  test('被验提交的调度器比 develop 旧：连共用的，才上得了云；没发布的不连', () {
    final Directory dir = Directory.systemTemp.createTempSync('gate_head');
    addTearDown(() => dir.deleteSync(recursive: true));
    bool uses(int? head, {int? released = 60}) {
      final File record = File('${dir.path}/$kSchedGenerationFile');
      record.parent.createSync(recursive: true);
      record.writeAsStringSync(
        head == null ? '{}' : '{"generation": $head, "behaviourHash": "x"}',
      );
      return gateHeadUsesShared(
        dir.path,
        released: (String _) => released == null
            ? null
            : (generation: released, behaviourHash: 'y'),
      );
    }

    expect(uses(59), isTrue);
    expect(uses(58), isTrue);
    expect(uses(57), isFalse, reason: '那时替 GitHub 跑的分片还不会说可以上云');
    expect(uses(60), isFalse, reason: '同一代：发布的自己就连共用的');
    expect(uses(61), isFalse);
    expect(uses(null), isFalse);
    expect(uses(59, released: null), isFalse);
  });

  test('替 GitHub 跑分片：调度器没发布又不会转交云端标记、或旧到不会说可以上云，就不上云', () {
    const SchedReleased now = (generation: 60, behaviourHash: 'y');
    const List<String> nodes = <String>['cloud-1', 'codex-1'];
    bool takes(int head, {String hash = 'x'}) =>
        assistReachesCloud((generation: head, behaviourHash: hash), now, nodes);
    expect(takes(60, hash: 'y'), isTrue);
    expect(takes(59), isTrue);
    expect(takes(57), isFalse);
    expect(takes(60), isFalse);
    expect(takes(61), isFalse);
    expect(assistReachesCloud(null, now, nodes), isFalse);
    expect(assistReachesCloud(now, null, nodes), isFalse);
  });

  test('提交自己改了调度器（没发布）：分片照样上云，自己的机器也接（BUG-6899）', () {
    // PR #5998：第 84 代没发布、共用的是第 79 代，排队的分片一片都没接。
    expect(
      assistReachesCloud(
        (generation: 84, behaviourHash: 'x'),
        (generation: 79, behaviourHash: 'y'),
        <String>['cloud-1', 'codex-1'],
      ),
      isTrue,
    );
    // 真上不了云的，换成只用自己的机器再跑，不是不跑。
    final LocalGateOptions own = LocalGateOptions.parse(<String>[
      '--pr=7',
      '--assist-hosted',
    ]).withoutCloud();
    expect(own.assistHosted, isTrue);
    expect(own.assistCloud, isFalse);
    expect(own.pr, 7);
    expect(own.items, <String>['tests']);
    expect(own.cancelHosted, isFalse);
    final String gate = File('tool/local_gate.dart').readAsStringSync();
    expect(gate, isNot(contains('are left to GitHub')));
  });

  test('被验检出不认识的云端节点不点它的名；一台都不认识就不上云', () {
    const List<String> nodes = <String>['mac', 'cloud-1', 'codex-1'];
    expect(gateNodesKnownTo(null, nodes), <String>['mac']);
    expect(gateNodesKnownTo(57, nodes), <String>['mac']);
    for (final int older in <int>[68, 69, 70]) {
      expect(gateNodesKnownTo(older, nodes), <String>['mac', 'cloud-1']);
    }
    expect(gateNodesKnownTo(71, nodes), nodes);
    expect(gateNodesKnownTo(kSchedGeneration, nodes), nodes);

    bool takes(int head) => assistReachesCloud(
      (generation: head, behaviourHash: 'x'),
      (generation: 72, behaviourHash: 'y'),
      <String>['codex-1'],
    );
    expect(takes(70), isFalse, reason: '那一代不会点 codex 的名');
    expect(takes(71), isTrue);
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

    test('in parts: green only when every part is clean where it ran', () {
      ({int exitCode, String output}) run(
        String node, {
        int exit = 0,
        String said = 'No issues found! (ran in 9s)',
      }) => (
        exitCode: exit,
        output: '$said\nDIST ANALYZE: ran on $node in 9s -> exit $exit\n',
      );
      final green = judgeAnalyzeParts(<String, ({int exitCode, String output})>{
        'lib': run('cloud-6'),
        'test': run('self-linux'),
      });
      expect(green.green!.ok, isTrue);
      expect(green.green!.summary, contains('lib on cloud-6'));
      expect(green.green!.summary, contains('test on self-linux'));

      for (final ({int exitCode, String output}) bad
          in <({int exitCode, String output})>[
            run('cloud-1', exit: 1, said: '2 issues found. (ran in 9s)'),
            run('self-linux', exit: 1, said: '2 issues found. (ran in 9s)'),
            // Killed for its memory; no summary although it says 0; never ran.
            run('cloud-1', exit: 247, said: ''),
            run('cloud-1', said: ''),
            (exitCode: 75, output: 'NOT RUN'),
          ]) {
        final r = judgeAnalyzeParts(<String, ({int exitCode, String output})>{
          'lib': run('cloud-6'),
          'test': bad,
        });
        expect(r.green, isNull, reason: bad.output);
        expect(r.why, startsWith('test: '));
      }
      expect(
        judgeAnalyzeParts(
          const <String, ({int exitCode, String output})>{},
        ).green,
        isNull,
      );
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

    test(
      'every package: the checkout\'s own, minus what CI never loops over',
      () {
        expect(
          changedPackages(
            const <String>['fushi/android/app/build.gradle'],
            (String p) => p != 'packages/no_tests',
            every: const <String>[
              'packages/fushi_anki',
              'packages/fushi_server',
              'packages/fushi_torrent',
              'packages/no_tests',
              'packages/fushi_core',
            ],
          ),
          <String>['packages/fushi_anki', 'packages/fushi_core'],
        );
      },
    );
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
