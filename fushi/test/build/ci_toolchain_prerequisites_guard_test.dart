// tests-for-changes: .github/workflows/**
// tests-for-changes: .github/actions/**

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';

void main() {
  final Map<String, CiWorkflow> workflows = readCiWorkflows('..');
  final Map<String, CiJob> actions = readCiCompositeActions('..');

  test('Windows runner 在首个解压步骤前提供可用的 unzip', () {
    // release-server 会 checkout 任意受支持的旧版本，本机工具的安装不能依赖
    // 那个版本有某个新 action。逐个检查实际 job 和它调用的本仓 action。
    bool needsUnzip(CiStep step) {
      final String uses = step.uses ?? '';
      if (uses.startsWith('subosito/flutter-action@')) return true;
      if (uses.startsWith('./.github/actions/')) {
        return actions[uses.split('/').last]!.sequence.any(needsUnzip);
      }
      return step.script.any(RegExp(r'\bunzip\s+-').hasMatch);
    }

    final Set<String> consumers = <String>{};
    for (final MapEntry<String, CiWorkflow> entry in workflows.entries) {
      for (final CiJob job in entry.value.jobs) {
        final String runner = job.runsOn ?? '';
        if (!runner.contains('windows') && !runner.contains(r'${{')) continue;
        bool ready = false;
        final String id = '${entry.key}/${job.id}';
        for (final CiStep step in job.sequence) {
          if (step.uses == './.github/actions/setup-windows-unzip' ||
              step.name ==
                  'Provide unzip for Windows SDK and artifact extraction') {
            final CiStep install = step.uses == null
                ? step
                : actions['setup-windows-unzip']!.sequence.single;
            expect(install.shell, 'bash', reason: id);
            expect(
              install.script.map((String line) => line.trim()),
              containsAllInOrder(<String>[
                'if ! command -v unzip; then',
                'choco install unzip --version=6.0.0.20250209 --yes --no-progress',
                'fi',
                'unzip -v',
              ]),
              reason: id,
            );
            expect(
              step.continueOnError || install.continueOnError,
              isFalse,
              reason: id,
            );
            ready = true;
          } else if (needsUnzip(step)) {
            consumers.add(id);
            expect(ready, isTrue, reason: '$id 在 ${step.name} 之前缺少 unzip');
          }
        }
      }
    }
    expect(
      consumers,
      containsAll(<String>[
        'golden-tests.yml/goldens',
        'build-multiplatform.yml/windows',
        'native-cache-warm.yml/windows',
        'release-desktop.yml/windows',
        'release-server.yml/windows',
      ]),
    );
  });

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
    expect(flutter.uses, startsWith('subosito/flutter-action@'));
    expect(
      linux.sequence.indexOf(flutter),
      lessThan(linux.sequence.indexOf(patches)),
    );
  });
}
