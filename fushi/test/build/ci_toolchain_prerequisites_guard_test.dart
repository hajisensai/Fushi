// tests-for-changes: .github/workflows/**

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';

// Windows runner 上 unzip 的前置由 `.github/actions/ensure-unzip` 与
// `windows_unzip_guard_test.dart` 单独负责（BUG-6148），这里不再另立一套。
void main() {
  final Map<String, CiWorkflow> workflows = readCiWorkflows('..');

  test('原生缓存全命中时不运行依赖 Dart 的补丁脚本', () {
    final CiJob linux = workflows['native-cache-warm.yml']!.jobs.singleWhere(
      (CiJob job) => job.id == 'linux',
    );
    final CiStep patches = linux.sequence.singleWhere(
      (CiStep step) => step.id == 'patches',
    );
    expect(patches.condition, contains("steps.flutter.outcome == 'success'"));
    final CiStep flutter = linux.sequence.singleWhere(
      (CiStep step) => step.id == 'flutter',
    );
    // Flutter 一律经唯一的安装器装（toolchain_pins_guard_test 守版本来源）。
    expect(flutter.uses, './.github/actions/setup-fushi-flutter');
    expect(
      linux.sequence.indexOf(flutter),
      lessThan(linux.sequence.indexOf(patches)),
    );
  });
}
