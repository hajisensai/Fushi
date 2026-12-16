import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../helpers/workflow_yaml.dart';

/// 守卫两条 2026-09-30 的 CI 修正，松了都是静默的：
///
/// 1. rolling debug 发布的 `target_commitish` 必须是默认分支，不能是
///    `github.sha`。GitHub 拒绝用 GITHUB_TOKEN 更新「解析出的目标提交相对默认分支
///    改了 `.github/workflows/`」的 release（REST 文档 Update a release；token 拿
///    不到 workflows 权限）。develop 与 main 的 workflows 一分叉，rolling 发布就间歇
///    报 `Resource not accessible by integration`（27 次里失败 10 次，Android 包卡了
///    约 3 小时）。beta / 正式版仍用 `github.sha`。
/// 2. PR 上的 R8 / release APK 校验构建只在改到 Android / 原生 / 插件 / pubspec 时跑
///    （09-20..30 执行 48 次、失败 0 次，每次约 14 分钟）；判定步骤 diff 失败时
///    必须默认跑（fail safe），原生库、临时证书与 R8 编译都挂在它上面。
void main() {
  group('rolling debug 发布的 target_commitish 用默认分支', () {
    for (final String name in <String>['release.yml', 'release-desktop.yml']) {
      test(name, () {
        final String yaml = File(
          '../.github/workflows/$name',
        ).readAsStringSync();
        expect(
          yaml,
          contains(
            "target_commitish: \${{ steps.channel.outputs.rolling_debug == 'true' "
            '&& github.event.repository.default_branch || github.sha }}',
          ),
        );
        expect(yaml, isNot(contains(r'target_commitish: ${{ github.sha }}')));
      });
    }
  });

  test('main.yml 的 R8 校验按改动路径门控，且算不出 diff 时默认跑', () {
    final List<YamlMap> steps = workflowSteps('main.yml', 'build');
    final YamlMap decision = steps.namedStep(
      'Decide whether the Android release verify build is needed',
    );
    expect(decision['id'], 'r8');
    expect(
      decision['env']['BASE_SHA'],
      r'${{ github.event.pull_request.base.sha }}',
    );
    final String body = decision['run'] as String;
    expect(
      body,
      contains(r'PR_HEAD_SHA: ${{ github.event.pull_request.head.sha }}'),
    );
    expect(
      body,
      contains(r'BASE_SHA: ${{ github.event.pull_request.base.sha }}'),
    );
    expect(body, isNot(contains(r'"$BASE_SHA"...HEAD')));
    expect(
      body,
      contains(
        r'if ! changed="$(git diff --no-renames --name-only "$BASE_SHA"..."$PR_HEAD_SHA")"; then',
      ),
    );
    expect(body, contains('echo "needed=true"'));
    expect(
      body.indexOf('echo "needed=true"'),
      lessThan(body.indexOf('exit 0')),
    );
    for (final String dir in <String>[
      'fushi/android/',
      'native/',
      'third_party/',
      r'pubspec\.lock$',
      r'\.github/workflows/(main|_build-android)\.yml$',
    ]) {
      expect(body, contains(dir), reason: '触发路径缺 $dir');
    }
    // PR 一律用临时证书。只检查命中的个数会漏掉「不该运行的分支多跑了一步」。
    final YamlMap build = steps.namedStep(
      'Verify release build (minify/R8/proguard/native)',
    );
    final YamlMap key = steps.singleWhere(
      (YamlMap step) => step['id'] == 'throwaway_keystore',
    );
    expect(key['run'], contains('keytool -genkeypair'));
    expect(
      build['run'],
      contains('flutter build apk --release --target-platform android-arm64'),
    );
    for (final YamlMap step in <YamlMap>[
      steps.singleWhere((YamlMap step) => step['id'] == 'android_libs'),
      key,
      build,
    ]) {
      final String? selection = ciConditionSelection(step['if'] as String?);
      expect(
        ciConditionConjuncts(selection!),
        unorderedEquals(<String>[
          "inputs.mode == 'pr'",
          "github.event_name == 'pull_request'",
          "steps.r8.outputs.needed == 'true'",
        ]),
        reason: step['name'] as String,
      );
    }
    expect(
      ciConditionConjuncts(build['if'] as String),
      containsAll(<String>[
        "steps.throwaway_keystore.outcome == 'success'",
        "steps.android_libs.outcome == 'success'",
      ]),
    );
    final YamlMap caller = workflowYaml('main.yml')['jobs']['build'] as YamlMap;
    expect(caller['with']['mode'], 'pr');
    expect(caller.containsKey('secrets'), isFalse);
    for (final YamlMap step in steps) {
      expect(step.span.text, isNot(contains('env.HAS_KEYSTORE')));
      expect(step.span.text, isNot(contains('secrets.KEYSTORE')));
    }
  });

  test('Android 发布模式从入口显式传入签名凭据，禁止使用 PR 临时证书', () {
    final YamlMap caller =
        workflowYaml('release.yml')['jobs']['build'] as YamlMap;
    expect(caller['with']['mode'], 'release');
    final List<YamlMap> steps = workflowSteps('release.yml', 'build');
    expect(
      steps.any((YamlMap step) => step['id'] == 'throwaway_keystore'),
      isFalse,
    );
    for (final String name in <String>[
      'Decode keystore',
      'Create key.properties',
    ]) {
      final YamlMap step = steps.namedStep(name);
      expect(
        ciConditionConjuncts(step['if'] as String),
        containsAll(<String>[
          "inputs.mode == 'release'",
          "steps.channel.outputs.needs_release_keystore == 'true'",
        ]),
      );
      for (final String key
          in name == 'Decode keystore'
              ? <String>['KEYSTORE_BASE64']
              : <String>['KEYSTORE_PASSWORD', 'KEY_PASSWORD', 'KEY_ALIAS']) {
        final String secret = '\${{ secrets.$key }}';
        expect(caller['secrets'][key], secret);
        expect(step['run'], contains(secret));
      }
    }
  });
}
