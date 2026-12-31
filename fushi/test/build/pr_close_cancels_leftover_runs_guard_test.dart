import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../helpers/workflow_yaml.dart';

/// 守卫：PR 关闭 / 合并后的兜底清理——取消残留的 run，删掉它 PR ref 下的缓存。
///
/// 主力是各 PR workflow 自己监听 closed、按并发组撤（workflow_queue_policy_guard_test.dart）。这里兜
/// 它撤不到的：忽略普通 cancel 的 always() job、有冲突时关掉的 PR（GitHub 不发事件）、缓存。
/// * develop push → `supersede-develop-releases.yml` 的第二步：按现状扫没人要的 run（判据在
///   `tool/ci_queue.mjs`，用例在 `tool/ci_queue.test.mjs`）与缓存，fork 也覆盖，被后一次取代也不漏；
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
      String caches = '',
    }) {
      void write(String name, String text) =>
          File('${tmp.path}/$name').writeAsStringSync(text);
      Map<String, String> repo(String name) => <String, String>{
        'full_name': name,
      };
      write(
        'runs',
        jsonEncode(<String, Object?>{
          'workflow_runs': <Object?>[
            for (final List<String> r in runs)
              <String, Object?>{
                'id': int.parse(r[0]),
                'status': 'queued',
                'event': 'pull_request',
                'head_sha': r[2],
                'head_repository': repo(r[1]),
                'head_branch': r[2],
                'path': r[3],
                'name': 'W',
                'created_at': '2026-12-31T00:00:00Z',
              },
          ],
        }),
      );
      write('caches', caches);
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
  *"status=queued"*) cat "$d/runs" ;;
  *"status="*) echo '{"workflow_runs":[]}' ;;
  *"/pulls?state=open"*"page=1") cat "$d/prs.json" ;;
  *"/pulls?state=open"*) cat "$d/prs" ;;
  *"actions/caches?"*) cat "$d/caches" ;;
  *"--jq .status") echo completed ;;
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
            RegExp(r'(runs/\d+/cancel|caches/\d+)').stringMatch(l) ?? '',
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
