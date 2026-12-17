// tests-for-changes: fushi/android/app/src/test/kotlin/**

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

import '../../tool/test_flow/ci_workflows.dart';

/// Android JVM 单测（`fushi/android/app/src/test`）必须有 CI 真跑，且红了判红。
/// 以前没有任何 workflow 执行它们（`flutter build apk` 不跑 JVM 单测），
/// CrossAppAudioRingTest / ScreenOcrLayoutTest 等 20 多个文件从未执行过。
void main() {
  final List<YamlMap> steps = workflowDirectSteps('main.yml', 'build');
  const String name = 'Android JVM unit tests (:app:testDebugUnitTest)';
  final YamlMap jvm = steps.namedStep(name);

  test('APK builds require the Gradle NDK before expensive native work', () {
    for (final String workflow in <String>['main.yml', 'release.yml']) {
      final List<YamlMap> sequence = workflowDirectSteps(workflow, 'build');
      final YamlMap prepare = sequence.singleWhere(
        (YamlMap step) => step['id'] == 'gradle_ndk',
      );
      expect(prepare['run'], contains('bash ci/ensure_android_ndk.sh'));
      expect(prepare.containsKey('continue-on-error'), isFalse);
      if (workflow == 'main.yml') {
        expect(
          ciConditionSelection(prepare['if'] as String),
          contains("steps.r8.outputs.needed == 'true'"),
        );
      }
      for (final String target
          in workflow == 'main.yml'
              ? <String>[name, 'android_libs']
              : <String>['vcpkg_cache_id', 'native_store']) {
        final YamlMap consumer = sequence.singleWhere(
          (YamlMap step) => step['id'] == target || step['name'] == target,
        );
        expect(
          sequence.indexOf(prepare),
          lessThan(sequence.indexOf(consumer)),
        );
        expect(
          consumer['if'],
          contains("steps.gradle_ndk.outcome == 'success'"),
        );
      }
    }
    final String script = File(
      '../ci/ensure_android_ndk.sh',
    ).readAsStringSync();
    expect(script, contains('fushi/android/app/build.gradle'));
    expect(script, contains(r'--install "ndk;$revision" && ready'));
    expect(script, contains('source.properties'));
    expect(script, contains('bin/clang" --version'));
    expect(script.trim(), endsWith('exit 1'));
  });

  test('main.yml 的 build job 跑 :app:testDebugUnitTest，失败即红', () {
    final String body = jvm['run'] as String;
    expect(body, contains('./gradlew :app:testDebugUnitTest'));
    // app 的 checkFushi*Native 按 target-platform 查原生库，本 job 只编了 arm64。
    expect(body, contains('-Ptarget-platform=android-arm64'));
    // gradlew 需要 local.properties（flutter.sdk），由 --config-only 生成。
    expect(body, contains('flutter build apk --config-only'));
    expect(body, contains('set -euo pipefail'));
    expect(jvm.containsKey('continue-on-error'), isFalse);
    expect(body, isNot(contains('|| true')));
  });

  test('JVM 单测挂在 R8 同一个路径门上，workflow_dispatch 照跑', () {
    final String condition = jvm['if'] as String;
    final List<String> selection = ciConditionConjuncts(
      ciConditionSelection(condition)!,
    )..remove("inputs.mode == 'pr'");
    expect(
      selection.single,
      "(github.event_name != 'pull_request' || "
      "steps.r8.outputs.needed == 'true')",
    );
    expect(condition, isNot(contains('success()')));
    final int gate = steps.indexWhere((YamlMap s) => s['id'] == 'r8');
    expect(gate, allOf(isNonNegative, lessThan(steps.stepIndex(name))));
  });

  test('JVM 单测源码目录存在（守卫不是空转）', () {
    final Directory dir = Directory('android/app/src/test/kotlin');
    expect(dir.existsSync(), isTrue);
    expect(
      dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('Test.kt')),
      isNotEmpty,
    );
  });
}
