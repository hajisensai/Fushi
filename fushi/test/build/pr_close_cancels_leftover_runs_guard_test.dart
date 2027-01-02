import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../helpers/workflow_expression.dart';
import '../helpers/workflow_yaml.dart';

/// 守卫：PR 关闭 / 合并后的兜底清理——取消残留的 run，删掉它 PR ref 下的缓存。
///
/// 主力是各 PR workflow 自己监听 closed、按并发组撤（workflow_queue_policy_guard_test.dart）。这里兜
/// 它撤不到的：忽略普通 cancel 的 always() job、有冲突时关掉的 PR（GitHub 不发事件）、缓存。
/// * develop push / fork PR 关闭后的 `workflow_run` / `schedule` → `supersede-develop-releases.yml`
///   的第二步：按现状扫没人要的 run（判据在 `tool/ci_queue.mjs`，用例在 `tool/ci_queue.test.mjs`）与缓存，
///   覆盖关闭的 fork PR（含冲突关闭）、develop 被取代的非发版旧运行，且不碰最新提交与发版 workflow；
/// * 同仓 PR 未合并就关掉 → `cache-cleanup.yml`（`pull_request: closed`）。
/// 不用 `pull_request_target`：GitHub 对公开仓库默认拦它。
///
/// 共用脚本 `tool/cleanup_pr_ci.sh` 钉住的边界，任何一条松了要么失效、要么误伤：
/// * 校验 run 的 `head_repository` 就是这个 PR 的 head 仓库——分支**名**不唯一；
/// * 只按 status 查询，分支在 bash 里比（runs API 带 `branch=` 回过过期结果集）；
/// * 普通 cancel 停不下 always() job，等一轮后 force-cancel；取消排在删缓存之前；
/// * 先列 run / 缓存、后列开着的 PR；列 PR 失败就整个退出，不当成「一个都没开着」。
void main() {
  String read(String path) => File('../$path').readAsStringSync();

  test('脚本：取消判据（事件 / head 仓库 / 分支都在 bash 里比）与先取消后删缓存', () {
    final String sh = read('tool/cleanup_pr_ci.sh');
    expect(
      sh,
      contains(
        'select(.event == "pull_request" or .event == "pull_request_target")',
      ),
    );
    expect(sh, contains(r'[ "$head_branch" = "$HEAD_BRANCH" ] || continue'));
    expect(sh, contains(r'[ "$head_repo" = "$HEAD_REPO" ] || continue'));
    expect(sh, contains(r'case " ${SKIP_WORKFLOW_PATHS:-} " in *" $path "*)'));
    for (final String param in <String>['-f branch=', '?branch=', '&branch=']) {
      expect(sh, isNot(contains(param)), reason: param);
    }
    final int cancel = sh.indexOf(r'/actions/runs/$id/cancel"');
    final int force = sh.indexOf(r'/actions/runs/$id/force-cancel');
    final int caches = sh.indexOf(
      r'actions/caches?per_page=100&ref=refs/pull/',
    );
    expect(cancel, greaterThan(0));
    expect(force, greaterThan(cancel));
    expect(caches, greaterThan(force), reason: '先把还在跑、可能继续写缓存的 run 停掉，再删缓存');
  });

  group('脚本：按现状扫残留（假 gh 跑真脚本）', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_cleanup_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    /// 跑一遍，返回 (退出码, 发出的写请求)。[prs] 为 null = 列 PR 的接口失败。
    (int, List<String>) sweep({
      required List<List<String>> runs,
      required List<List<String>>? prs,
      List<Map<String, Object?>> extraRuns = const <Map<String, Object?>>[],
      String caches = '',
      String statusAfterCancel = 'completed',
    }) {
      void write(String name, String text) =>
          File('${tmp.path}/$name').writeAsStringSync(text);
      Map<String, String> repo(String name) => <String, String>{
        'full_name': name,
      };
      final List<Map<String, Object?>> allRuns = <Map<String, Object?>>[
        for (final List<String> r in runs)
          <String, Object?>{
            'id': int.parse(r[0]),
            'status': 'queued',
            'event': 'pull_request',
            'head_sha': r[2],
            'head_repository': r[1].isEmpty ? null : repo(r[1]),
            'head_branch': r[2],
            'path': r[3],
            'name': 'W',
            'created_at': '2026-12-31T00:00:00Z',
          },
        ...extraRuns,
      ];
      for (final String st in <String>[
        'requested',
        'waiting',
        'pending',
        'queued',
        'in_progress',
      ]) {
        write(
          'runs_$st',
          jsonEncode(<String, Object?>{
            'workflow_runs': allRuns
                .where((Map<String, Object?> r) => r['status'] == st)
                .toList(),
          }),
        );
      }
      write('caches', caches);
      write('status_after_cancel', '$statusAfterCancel\n');
      if (prs != null) {
        write(
          'prs.json',
          jsonEncode(<Object?>[
            for (final List<String> p in prs)
              <String, Object?>{
                'head': <String, Object?>{
                  'repo': repo(p[1]),
                  'ref': p[2],
                  'sha': p[2],
                },
              },
          ]),
        );
        write('prs', prs.map((List<String> p) => '${p[0]}\n').join());
      }
      write('log', '');
      // 假 gh 不求值 --jq：bash 那边的夹具直接写成它期望的行，ci_queue.mjs 读的是 JSON。
      write(
        'gh',
        r'''
#!/usr/bin/env bash
d="$(dirname "$0")"
case "$*" in
  *"-X POST"*|*"-X DELETE"*) echo "$*" >> "$d/log" ;;
  *"status=requested"*) cat "$d/runs_requested" ;;
  *"status=waiting"*) cat "$d/runs_waiting" ;;
  *"status=pending"*) cat "$d/runs_pending" ;;
  *"status=queued"*) cat "$d/runs_queued" ;;
  *"status=in_progress"*) cat "$d/runs_in_progress" ;;
  *"/pulls?state=open"*"page=1") cat "$d/prs.json" ;;
  *"/pulls?state=open"*) cat "$d/prs" ;;
  *"actions/caches?"*) cat "$d/caches" ;;
  *"--jq .status") cat "$d/status_after_cancel" ;;
  *"cache/usage"*) echo "0 0" ;;
  *) echo "unexpected: $*" >&2; exit 9 ;;
esac
'''
            .trimLeft(),
      );
      final String bash = resolveBash();
      final String script = File('../tool/cleanup_pr_ci.sh').absolute.path;
      final ProcessResult r = Process.runSync(
        bash,
        <String>[
          '-c',
          r'chmod +x "$1/gh"; PATH="$1:$PATH" exec bash "$2"',
          'sweep',
          tmp.path.replaceAll(r'\', '/'),
          script.replaceAll(r'\', '/'),
        ],
        environment: <String, String>{
          'REPO': 'o/r',
          'CLEANUP_ALL_CLOSED': '1',
          'CLEANUP_FORCE_AFTER_SECONDS': '0',
          'SKIP_WORKFLOW_PATHS': '.github/workflows/cache-cleanup.yml',
        },
      );
      return (
        r.exitCode,
        <String>[
          for (final String l in File('${tmp.path}/log').readAsLinesSync())
            RegExp(r'(runs/\d+/(?:force-)?cancel|caches/\d+)').stringMatch(l) ??
                '',
        ].where((String l) => l.isNotEmpty).toList(),
      );
    }

    const List<List<String>> runs = <List<String>>[
      <String>['1', 'o/r', 'claude/open', 'w.yml'],
      <String>['2', 'o/r', 'claude/merged', 'w.yml'],
      <String>['3', 'fork/r', 'claude/open', 'w.yml'],
      <String>[
        '4',
        'o/r',
        'claude/merged',
        '.github/workflows/cache-cleanup.yml',
      ],
    ];

    test('只收没有开着的 PR 认领的：同名分支按仓库分，关闭清理自己不收', () {
      final (int code, List<String> writes) = sweep(
        runs: runs,
        prs: const <List<String>>[
          <String>['10', 'o/r', 'claude/open'],
        ],
        caches: '10\t100\t5\tkeep\n9\t101\t5\tdrop\n',
      );
      expect(code, 0);
      expect(writes, <String>['runs/2/cancel', 'runs/3/cancel', 'caches/101']);
    });

    test('列不出开着的 PR 就一条都不动', () {
      final (int code, List<String> writes) = sweep(runs: runs, prs: null);
      expect(code, isNot(0));
      expect(writes, isEmpty);
    });

    test('取消后仍停不下的 run 才补 force-cancel，已完成的不再强撤', () {
      final (int code, List<String> writes) = sweep(
        runs: const <List<String>>[
          <String>['2', 'fork/r', 'closed-fork', 'w.yml'],
        ],
        prs: const <List<String>>[],
        statusAfterCancel: 'in_progress',
      );
      expect(code, 0);
      expect(writes, <String>['runs/2/cancel', 'runs/2/force-cancel']);
    });

    test('撤掉 develop 被取代的旧运行与关闭的 fork PR（含已删 fork），不碰最新提交与发版 workflow', () {
      Map<String, Object?> devRun(
        int id,
        String sha,
        String status,
        String path,
        int sec,
      ) => <String, Object?>{
        'id': id,
        'status': status,
        'event': 'push',
        'head_sha': sha,
        'head_repository': <String, String>{'full_name': 'o/r'},
        'head_branch': 'develop',
        'path': path,
        'name': path,
        'created_at': '2026-12-31T00:00:${sec.toString().padLeft(2, '0')}Z',
      };
      final (int code, List<String> writes) = sweep(
        runs: const <List<String>>[
          <String>['10', 'fork/r', 'fork-closed', 'main.yml'],
          <String>['11', '', 'deleted-fork', 'main.yml'],
        ],
        prs: const <List<String>>[],
        extraRuns: <Map<String, Object?>>[
          // 非发版 workflow：在跑 + 两条 pending，旧 pending 21 撤掉，20 和最新 22 留着。
          devRun(
            20,
            'c1',
            'in_progress',
            '.github/workflows/golden-tests.yml',
            1,
          ),
          devRun(21, 'c2', 'pending', '.github/workflows/golden-tests.yml', 2),
          devRun(22, 'c3', 'pending', '.github/workflows/golden-tests.yml', 3),
          // 发版 workflow：就算有 3 条排队，cleanup_pr_ci 也不碰。
          devRun(30, 'c1', 'queued', '.github/workflows/release.yml', 1),
          devRun(31, 'c2', 'pending', '.github/workflows/release.yml', 2),
          devRun(32, 'c3', 'queued', '.github/workflows/release.yml', 3),
          devRun(
            40,
            'c1',
            'queued',
            '.github/workflows/release-desktop.yml',
            1,
          ),
          devRun(
            41,
            'c2',
            'pending',
            '.github/workflows/release-desktop.yml',
            2,
          ),
          devRun(
            42,
            'c3',
            'queued',
            '.github/workflows/release-desktop.yml',
            3,
          ),
        ],
        caches: '77\t200\t5\tfork-cache\n',
      );
      expect(code, 0);
      expect(writes, <String>[
        'runs/10/cancel',
        'runs/11/cancel',
        'runs/21/cancel',
        'caches/200',
      ]);
    });
  }, testOn: '!windows');

  test('develop push 上清理：与取消旧发布 run 同一个 job，不另占机器', () {
    final YamlMap jobs =
        workflowYaml('supersede-develop-releases.yml')['jobs'] as YamlMap;
    expect(jobs, hasLength(1));
    final YamlMap step = (jobs.values.single['steps'] as YamlList)
        .cast<YamlMap>()
        .singleWhere((YamlMap s) => s['run'] == 'bash tool/cleanup_pr_ci.sh');
    expect(step['if'], contains("github.ref_name == 'develop'"));
    expect(step['env']['CLEANUP_ALL_CLOSED'], '1');
    expect(
      step['env']['SKIP_WORKFLOW_PATHS'],
      '.github/workflows/cache-cleanup.yml',
    );
    final String yaml = read(
      '.github/workflows/supersede-develop-releases.yml',
    );
    expect(yaml, contains('actions: write'));
    expect(yaml, isNot(contains('\n  pull_request_target:')));
  });

  test(
    'supersede-develop-releases.yml：fork PR 未合并关闭与冲突关闭也能自动清理，不碰发版运行、不检出 fork 代码',
    () {
      final YamlMap supersede = workflowYaml('supersede-develop-releases.yml');
      final YamlMap cacheCleanup = workflowYaml('cache-cleanup.yml');
      final YamlMap on = supersede['on'] as YamlMap;
      final YamlMap? workflowRun = on['workflow_run'] as YamlMap?;
      expect(
        workflowRun,
        isNotNull,
        reason: '未合并关闭的 fork PR 需经 workflow_run 在默认分支 develop 上以可写 token 接手清理',
      );
      expect(
        (workflowRun!['workflows'] as YamlList).cast<String>(),
        contains(cacheCleanup['name']),
        reason: 'workflow_run 监听的名字必须与 cache-cleanup.yml 的 name 一致',
      );
      expect(
        (workflowRun['types'] as YamlList).cast<String>(),
        contains('completed'),
      );
      expect(
        on['schedule'],
        isA<YamlList>().having((YamlList l) => l, 'non-empty', isNotEmpty),
        reason: 'PR 带着合并冲突关闭时 GitHub 不发 pull_request: closed，须由定时扫描兜底',
      );

      Map<String, Object?> wfRunEvent(Map<String, Object?>? headRepo) =>
          <String, Object?>{
            'workflow': supersede['name'],
            'event_name': 'workflow_run',
            'repository': 'o/r',
            'ref': 'refs/heads/develop',
            'ref_name': 'develop',
            'event': <String, Object?>{
              'workflow_run': <String, Object?>{'head_repository': headRepo},
            },
          };
      final Map<String, Object?> forkWfRun = wfRunEvent(<String, Object?>{
        'full_name': 'fork/r',
      });
      final Map<String, Object?> deletedForkWfRun = wfRunEvent(null);
      final Map<String, Object?> sameRepoWfRun = wfRunEvent(<String, Object?>{
        'full_name': 'o/r',
      });
      final Map<String, Object?> scheduleEvent = <String, Object?>{
        'workflow': supersede['name'],
        'event_name': 'schedule',
        'repository': 'o/r',
        'ref': 'refs/heads/develop',
        'ref_name': 'develop',
      };
      final Map<String, Object?> developPush = <String, Object?>{
        'workflow': supersede['name'],
        'event_name': 'push',
        'repository': 'o/r',
        'ref': 'refs/heads/develop',
        'ref_name': 'develop',
      };
      final Map<String, Object?> mainPush = <String, Object?>{
        'workflow': supersede['name'],
        'event_name': 'push',
        'repository': 'o/r',
        'ref': 'refs/heads/main',
        'ref_name': 'main',
      };

      // workflow_run 只接手 fork PR（含已删 fork），同仓 PR 跳过不重复占机器；push / schedule 照常跑。
      expect(jobsStarted(supersede, forkWfRun), <String>{'supersede'});
      expect(jobsStarted(supersede, deletedForkWfRun), <String>{'supersede'});
      expect(jobsStarted(supersede, sameRepoWfRun), isEmpty);
      expect(jobsStarted(supersede, scheduleEvent), <String>{'supersede'});
      expect(jobsStarted(supersede, developPush), <String>{'supersede'});
      expect(jobsStarted(supersede, mainPush), <String>{'supersede'});

      // workflow_run / schedule 与 push 分在不同并发组，绝不把排队中的 push 轮（含发版取消步骤）顶掉。
      final String concGroup =
          '${(supersede['concurrency'] as YamlMap)['group']}';
      final Object? pushGroup = evaluateTemplate(concGroup, <String, Object?>{
        'github': developPush,
      });
      final Object? wfRunGroup = evaluateTemplate(concGroup, <String, Object?>{
        'github': forkWfRun,
      });
      final Object? schedGroup = evaluateTemplate(concGroup, <String, Object?>{
        'github': scheduleEvent,
      });
      expect(wfRunGroup, isNot(pushGroup));
      expect(schedGroup, isNot(pushGroup));
      expect(wfRunGroup, schedGroup);

      // 发版取消步骤只在 push 上跑；cleanup_pr_ci 在 develop push / workflow_run / schedule 上跑、main push 不跑。
      final List<YamlMap> steps =
          ((supersede['jobs'] as YamlMap)['supersede']['steps'] as YamlList)
              .cast<YamlMap>()
              .toList();
      final YamlMap checkoutStep = steps.firstWhere(
        (YamlMap s) => '${s['uses'] ?? ''}'.startsWith('actions/checkout@'),
      );
      final YamlMap checkoutWith = checkoutStep['with'] as YamlMap;
      expect(checkoutWith['persist-credentials'], isFalse);
      expect(
        checkoutWith.containsKey('ref'),
        isFalse,
        reason: '绝不检出 workflow_run.head_sha 或任何 fork 引用，固定使用默认分支 develop',
      );
      final YamlMap releaseStep = steps.singleWhere(
        (YamlMap s) => s['run'] == 'bash tool/cancel_superseded_runs.sh',
      );
      final YamlMap cleanupStep = steps.singleWhere(
        (YamlMap s) => s['run'] == 'bash tool/cleanup_pr_ci.sh',
      );
      bool stepRuns(YamlMap step, Map<String, Object?> gh) => expressionTruthy(
        evaluateTemplate('${step['if']}', <String, Object?>{'github': gh}),
      );
      expect(stepRuns(releaseStep, developPush), isTrue);
      expect(stepRuns(releaseStep, mainPush), isTrue);
      expect(stepRuns(releaseStep, forkWfRun), isFalse);
      expect(stepRuns(releaseStep, scheduleEvent), isFalse);
      expect(stepRuns(cleanupStep, developPush), isTrue);
      expect(stepRuns(cleanupStep, forkWfRun), isTrue);
      expect(stepRuns(cleanupStep, scheduleEvent), isTrue);
      expect(stepRuns(cleanupStep, mainPush), isFalse);
    },
  );

  test(
    'cache-cleanup.yml：pull_request closed、只管同仓 PR、不用 pull_request_target',
    () {
      final String yaml = read('.github/workflows/cache-cleanup.yml');
      expect(yaml, contains('\n  pull_request:\n    types: [closed]'));
      expect(
        yaml,
        isNot(contains('\n  pull_request_target:')),
        reason: 'pull_request_target 取默认分支 main 上的定义，main 不同步就永远不跑',
      );
      expect(
        yaml,
        contains(
          'github.event.pull_request.head.repo.full_name == github.repository',
        ),
        reason: 'fork PR 在 pull_request 下的 token 只读，取消 / 删缓存全是 403',
      );
      expect(yaml, contains(r'ref: ${{ github.event.pull_request.base.ref }}'));
      expect(yaml, contains('bash tool/cleanup_pr_ci.sh'));
      expect(yaml, contains('actions: write'));
      expect(
        yaml,
        contains('SKIP_WORKFLOW_PATHS: .github/workflows/cache-cleanup.yml'),
      );
    },
  );
}
