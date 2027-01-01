import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../helpers/workflow_yaml.dart';

/// 守卫：正式版发布后自动把发出去的那个提交合进 `main` 的那一步（2026-09-08 用户要求）。
///
/// 不变式：
/// 1. 只在 `release.yml` 有这一步，`release-desktop.yml` 没有——两条正式版 workflow 并行，
///    各推一次就是两条合并提交。
/// 2. 只在正式通道跑（`manifest_channel == 'formal'`）：debug / beta / 手动 prerelease
///    绝不能动 main；从 main 发的正式版也不跑（main 本身就是正式版代码）。
/// 3. 排在更新清单发布之后：清单落地 = 资产上传完，那才是「发布成功后」。
/// 4. 合并方式是 `git merge --no-ff -X theirs`，失败走 `merge --abort` 报错；**绝不 force-push**：
///    main 上的合并提交（与 2026-11-25 前的机器人图表提交）让它永远不是 develop 的祖先，
///    纯快进永远失败；而 force 会抹掉 main 的历史。
/// 5. 用 GITHUB_TOKEN 推（不级联触发 main 的 push 构建，不会因此多发一版）。
void main() {
  const String stepName = 'Sync main to develop after formal release';
  final List<YamlMap> publish = workflowDirectSteps(
    'release.yml',
    'publish-android',
  );

  test('只在 release.yml 有同步步，release-desktop.yml 没有', () {
    int count(String file) => allWorkflowSteps(
      file,
    ).where((YamlMap step) => step['name'] == stepName).length;
    expect(count('release.yml'), 1);
    expect(
      count('release-desktop.yml'),
      0,
      reason: '两条正式版 workflow 并行，各推一次 main 就是两条合并提交；只留 release.yml 那一份',
    );
  });

  test('只在正式通道跑，且排在更新清单发布之后', () {
    final YamlMap sync = publish.namedStep(stepName);
    expect(
      ciConditionConjuncts(sync['if'] as String),
      unorderedEquals(<String>[
        'success()',
        "steps.channel.outputs.manifest_channel == 'formal'",
        "github.ref_name != 'main'",
      ]),
    );
    // 发的不一定是 develop 顶端（fushi-handoff release 可以点名要哪些改动），合进 main 的
    // 必须是用户拿到的那个提交。
    expect(sync['env']['RELEASED'], r'${{ github.sha }}');
    expect(sync['run'], isNot(contains('origin/develop')));
    expect(sync['env']['GITHUB_TOKEN'], r'${{ secrets.GITHUB_TOKEN }}');
    expect(
      publish.stepIndex(stepName),
      greaterThan(
        publish.stepIndex('Publish mirror update manifest (Android assets)'),
      ),
      reason: '清单落地 = 资产上传完；同步 main 必须在它之后，否则「发布失败但 main 已推进」',
    );
  });

  test('合并方式：--no-ff -X theirs，失败 abort 报错，绝不 force-push', () {
    final String body = publish.stepRun(stepName);
    expect(
      body,
      contains('git -C "\$WORK" merge --no-ff -X theirs'),
      reason: 'main 上的合并 / 历史图表提交让纯快进永远失败；-X theirs 只让图表 SVG 取 develop 的',
    );
    expect(body, contains('merge --abort'));
    expect(body, contains('::error title=main sync failed::'));
    expect(
      body,
      contains(r'merge-base --is-ancestor "$RELEASED" HEAD'),
      reason: '发的提交已在 main 里时要幂等跳过，不能空合并',
    );
    expect(
      RegExp(r'push[^\n]*(--force|-f\b|\+refs/heads/main)').hasMatch(body),
      isFalse,
      reason: 'force-push 会抹掉 main 的历史（人工合并提交与图表提交）',
    );
    expect(
      body,
      contains('x-access-token:\${GITHUB_TOKEN}@github.com'),
      reason: '必须用 GITHUB_TOKEN 推：它的 push 不级联触发 main 的 push 构建',
    );
  });
}
