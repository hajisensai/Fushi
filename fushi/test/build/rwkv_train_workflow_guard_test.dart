// tests-for-changes: .github/workflows/**
// tests-for-changes: tool/rwkv_train/**

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../helpers/workflow_yaml.dart';

void main() {
  const String file = 'rwkv-train.yml';
  final YamlMap workflow = workflowYaml(file);
  final YamlMap triggers = workflow['on'] as YamlMap;

  test('训练测试随训练端和自身配置运行，不随无关的工作流变化', () {
    expect(triggers.containsKey('workflow_dispatch'), isTrue);
    expect(triggers['pull_request']['branches'], <String>['main', 'develop']);
    expect(triggers['push']['branches'], <String>['develop']);
    for (final String event in <String>['pull_request', 'push']) {
      expect(triggers[event]['paths'], <String>[
        'tool/rwkv_train/**',
        '.github/workflows/$file',
      ]);
    }
    final CiWorkflow gate = readCiWorkflows(ciRepoRoot)[file]!;
    for (final String path in <String>[
      'tool/rwkv_train/requirements.txt',
      'tool/rwkv_train/fushi_rwkv_train/content.py',
      'tool/rwkv_train/tests/test_pipeline.py',
      'tool/rwkv_train/fixtures/sample',
      '.github/workflows/$file',
    ]) {
      expect(
        gate.triggeredBy(<String>['README.md', path]),
        isTrue,
        reason: path,
      );
    }
    expect(
      gate.triggeredBy(<String>['.github/workflows/main.yml', 'tool/bug.dart']),
      isFalse,
    );
    expect(
      (workflowYaml('ci-config-gate.yml')['jobs'] as YamlMap).containsKey(
        'rwkv-train',
      ),
      isFalse,
    );
  });

  test('训练测试保留 Windows 隔离执行和零跳过要求', () {
    final YamlMap job = workflowJob(file, 'rwkv-train');
    expect(job['runs-on'], 'windows-latest');
    expect(job.containsKey('continue-on-error'), isFalse);
    final List<YamlMap> steps = workflowDirectSteps(file, 'rwkv-train');
    expect(steps.first['with']['sparse-checkout'], 'tool/rwkv_train');
    expect(steps.first['with']['persist-credentials'], isFalse);
    expect(
      steps.singleWhere(
        (YamlMap s) => s['id'] == 'python',
      )['with']['python-version'],
      '3.12',
    );
    expect(
      steps.last['run'],
      'python -I tool/rwkv_train/run_tests.py --no-skips',
    );
    expect(steps.last['if'], r'${{ success() }}');
    expect(
      steps.any((YamlMap s) => s.containsKey('continue-on-error')),
      isFalse,
    );
  });
}
