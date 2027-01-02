// BUG-4102 / BUG-4075：iOS 崩溃诊断只有 `Runner+偏移` 与镜像 UUID，符号化要这一次构建的 dSYM。
// 侧载包与 TestFlight 包出自同一份归档、是同一个二进制，存一份；按发布序号命名，取证时按报告里的
// 构建号找。

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

void main() {
  final List<YamlMap> steps = workflowSteps('release-desktop.yml', 'ios');

  test('dSYM 按序号存为独立 artifact，只要编过就存', () {
    final YamlMap step = steps.namedStep('Upload iOS release dSYMs');
    expect(step['uses'], startsWith('actions/upload-artifact@'));
    expect(
      step['with']['name'],
      r'ios-dsyms-${{ steps.channel.outputs.release_sequence }}',
    );
    expect(
      step['with']['path'],
      'fushi/build/ios/archive/Runner.xcarchive/dSYMs',
    );
    expect(step['continue-on-error'], isTrue);
    expect(
      step['if'],
      r"${{ !cancelled() && steps.ios_build.outcome == 'success' && inputs.mode == 'release' }}",
    );
    expect(
      steps.stepIndex('Upload iOS release dSYMs'),
      greaterThan(steps.stepIndex('Build iOS release archive (no codesign)')),
    );
  });
}
