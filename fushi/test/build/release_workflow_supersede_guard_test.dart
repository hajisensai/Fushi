import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../helpers/workflow_yaml.dart';

/// 守卫：develop / main 的新 push 把「正在跑、但还很年轻」的旧发布 run 取消掉。
///
/// 演进（都是 2026-09-30 真实 CI 上抓到的）：
/// 1. 最初是两条发布 workflow 里各一个 `cancel-superseded` job。所有者的 #1798 随后把
///    push run 按分支分组（cancel-in-progress: false）：新 run 连同其中任何 job 都 pending
///    到旧 run 跑完，那个 job 永远等不到该出手的时刻——静默失效，每次还白占一个 job。
///    所以取消逻辑搬进独立的 `supersede-develop-releases.yml`：不在发布的 concurrency
///    组里，push 一来就跑；发布 workflow 里**不许**再长回这个 job。
/// 2. 判据按 2026-09 全月 542 次触发发布的 develop push + 分片后实测耗时模拟取最优：
///    旧 run 第一个 job 开始得比新 run 创建早不足 8 分钟（5~11 是平台区；「总是砍」
///    会在 push 密集时饿死发布，p90 等待翻倍），且此刻不足 10 分钟（最早的上传在
///    Android build job 约 10.7 分钟处，别砍在上传途中）。量的是 job 实际开始时刻，
///    不是 `run_started_at`（那只是创建时刻，job 排队时照样走表）。
/// 3. runs API 带 `branch=` 回过过期结果集（09-30 拿到 09-07 的数据），候选永远为空而
///    job 照样绿——查询只按 status 过滤，分支 / 事件 / sha 在 bash 里比。
/// 4. 普通 cancel 停不下 `if: always()` 的 job / step（桌面 publish、macOS 签名），等一轮
///    后 force-cancel。
void main() {
  final String script = File(
    '../tool/cancel_superseded_runs.sh',
  ).readAsStringSync();
  final String workflow = File(
    '../.github/workflows/supersede-develop-releases.yml',
  ).readAsStringSync();

  for (final String name in <String>['release.yml', 'release-desktop.yml']) {
    test('$name 里没有（必然失效的）取消 job', () {
      final String yaml = File('../.github/workflows/$name').readAsStringSync();
      expect(yaml, isNot(contains('cancel-superseded:')));
      expect(yaml, isNot(contains('cancel_superseded_runs.sh')));
      expect(workflowRuns(name), isNot(contains('cancel_superseded_runs.sh')));
      for (final YamlMap job
          in (workflowYaml(name)['jobs'] as YamlMap).values.cast<YamlMap>()) {
        if (job['uses'] case final String uses) {
          final YamlMap called =
              workflowYaml(uses.split('/').last)['jobs'] as YamlMap;
          expect(called.containsKey('cancel-superseded'), isFalse);
        }
      }
    });
  }

  test('独立 workflow：push 触发、不进发布的 concurrency 组、参数 8 / 10', () {
    expect(workflow, contains("branches: ['main', 'develop']"));
    expect(workflow, contains('actions: write'));
    // 进了发布组必然被 pending 住。自己的组只让排队中的旧一次被新一次取代。
    expect(workflow, isNot(contains('fushi-release-')));
    // 桌面那轮过了发包门才开始编，再年轻也不撤。
    expect(workflow, matches(r'\n +WORKFLOWS: release\.yml\n'));
    expect(workflow, contains("SUPERSEDE_WINDOW_MINUTES: '8'"));
    expect(workflow, contains("SUPERSEDE_MAX_ELAPSED_MINUTES: '10'"));
    expect(workflow, contains("SUPERSEDE_MAX_GAP_MINUTES: '30'"));
    expect(workflow, contains(r'HEAD_SHA: ${{ github.sha }}'));
    expect(workflow, contains('run: bash tool/cancel_superseded_runs.sh'));
    expect(workflow, isNot(contains('SUPERSEDE_DRY_RUN')));
  });

  test('脚本：只按 status 查询，分支 / 事件 / sha 在 bash 里比', () {
    expect(script, contains(r'-f status="$st"'));
    for (final String param in <String>[
      '-f branch=',
      '?branch=',
      '&branch=',
      '-f event=',
      '?event=',
      '&event=',
    ]) {
      expect(script, isNot(contains(param)), reason: param);
    }
    expect(
      script,
      contains(
        r'[ "$sha" = "$HEAD_SHA" ] && [ "$br" = "$BRANCH" ] && [ "$ev" = "push" ]',
      ),
    );
    expect(
      script,
      contains(
        r'[ "$br" = "$BRANCH" ] && [ "$ev" = "push" ] && [ "$id" -lt "$new_id" ] || continue',
      ),
    );
    // 这次 push 没触发发布（paths 过滤）就什么都不砍：旧 run 仍是最新的有效发布。
    expect(script, contains('created no active run'));
  });

  test('脚本：job 实际开始时刻 vs 新 run 创建时刻，外加安全上限', () {
    expect(script, contains(r'window="${SUPERSEDE_WINDOW_MINUTES:-8}"'));
    expect(
      script,
      contains(r'max_elapsed="${SUPERSEDE_MAX_ELAPSED_MINUTES:-10}"'),
    );
    expect(script, contains(r'utc_minutes_ago "$new_created" "$window"'));
    expect(
      script,
      contains(r'utc_minutes_ago "${SUPERSEDE_NOW:-now}" "$max_elapsed"'),
    );
    expect(script, contains(r'date -u -d "$base - ${mins} minutes"'));
    expect(
      script,
      contains(r"""date -u -j -v"-${mins}M" -f '%Y-%m-%dT%H:%M:%SZ' "$base"""),
    );
    expect(script, contains(r'/actions/runs/$id/jobs'));
    expect(script, isNot(contains('.run_started_at')));
    expect(
      script,
      contains(r'"$first" > "$push_cutoff" && "$first" > "$safety_cutoff"'),
    );
  });

  test('脚本：普通 cancel 停不下 always() job 时改用 force-cancel', () {
    expect(script, contains(r'/actions/runs/$id/cancel'));
    expect(script, contains(r'/actions/runs/$id/force-cancel'));
    expect(
      script,
      contains(r'force_after="${SUPERSEDE_FORCE_AFTER_SECONDS:-90}"'),
    );
    expect(
      script.indexOf(r'/actions/runs/$id/cancel'),
      lessThan(script.indexOf(r'/actions/runs/$id/force-cancel')),
    );
  });

  // 用户 2026-12-31：正在跑的别因为新 push 一直被打断而永远跑不完。
  group('不饿死（假 gh 跑真脚本）', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_supersede_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    /// 默认现在 12:00。run 1 占着组、11:58 起第一个 job；run 2 是最新 push。返回是否取消了 run 1。
    bool cancels({
      required String finished,
      String newSha = 'new',
      String? now = '2026-12-31T12:00:00Z',
      String newCreated = '2026-12-31T11:59:00Z',
      String oldCreated = '2026-12-31T11:50:00Z',
      String firstStarted = '2026-12-31T11:58:00Z',
    }) {
      File('${tmp.path}/log').writeAsStringSync('');
      File('${tmp.path}/gh').writeAsStringSync('''
#!/usr/bin/env bash
case "\$*" in
  *"-X POST"*) echo "\$*" >> "\$(dirname "\$0")/log" ;;
  *"status=completed"*) printf '%b' '$finished' ;;
  *"status=pending"*) printf '2\\tnew\\tdevelop\\tpush\\tpending\\t$newCreated\\n' ;;
  *"status=in_progress"*) printf '1\\told\\tdevelop\\tpush\\tin_progress\\t$oldCreated\\n' ;;
  *"status="*) ;;
  *"/jobs?"*) echo $firstStarted ;;
  *"--jq .status") echo completed ;;
  *) echo "unexpected: \$*" >&2; exit 9 ;;
esac
''');
      final Map<String, String> env = <String, String>{
        'REPO': 'o/r',
        'HEAD_SHA': newSha,
        'BRANCH': 'develop',
        'WORKFLOWS': 'release.yml',
        'SUPERSEDE_WAIT_FOR_RUN_SECONDS': '0',
        'SUPERSEDE_FORCE_AFTER_SECONDS': '0',
      };
      if (now != null) env['SUPERSEDE_NOW'] = now;
      final ProcessResult r = Process.runSync(resolveBash(), <String>[
        '-c',
        r'chmod +x "$1/gh"; PATH="$1:$PATH" exec bash "$2"',
        'supersede',
        tmp.path,
        File('../tool/cancel_superseded_runs.sh').absolute.path,
      ], environment: env);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      return File(
        '${tmp.path}/log',
      ).readAsStringSync().contains('actions/runs/1/cancel');
    }

    String isoUtc(DateTime t) {
      final DateTime u = t.toUtc();
      String two(int n) => n.toString().padLeft(2, '0');
      return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}'
          'T${two(u.hour)}:${two(u.minute)}:${two(u.second)}Z';
    }

    String done(String at, {String branch = 'develop'}) =>
        '$branch\\tpush\\t$at\\n';

    test('刚有一轮跑完：年轻的旧 run 让位给最新提交', () {
      expect(cancels(finished: done('2026-12-31T11:45:00Z')), isTrue);
    });
    test('超过 30 分钟没有一轮跑完：谁占着组谁跑到底', () {
      expect(cancels(finished: done('2026-12-31T11:29:00Z')), isFalse);
    });
    test('查不到上一次跑完的（含只有 main 的）：按太久处理，不取消', () {
      expect(cancels(finished: ''), isFalse);
      expect(
        cancels(finished: done('2026-12-31T11:59:00Z', branch: 'main')),
        isFalse,
      );
    });
    test('最新 push 没触发发布时，按还在等的那条最新 push run 判', () {
      expect(
        cancels(finished: done('2026-12-31T11:45:00Z'), newSha: 'docs-only'),
        isTrue,
      );
    });
    test('不传 SUPERSEDE_NOW 时按当前 UTC 时间计算（BSD/GNU date 兼容）', () {
      final DateTime now = DateTime.now().toUtc();
      expect(
        cancels(
          now: null,
          finished: done(isoUtc(now.subtract(const Duration(minutes: 5)))),
          oldCreated: isoUtc(now.subtract(const Duration(minutes: 6))),
          firstStarted: isoUtc(now.subtract(const Duration(minutes: 2))),
          newCreated: isoUtc(now.subtract(const Duration(minutes: 1))),
        ),
        isTrue,
      );
    });
  }, testOn: '!windows');
}
