// BUG-4102 / BUG-4075：iOS 崩溃诊断只有 `Runner+偏移` 与镜像 UUID，符号化要这一次构建的 dSYM。
// 两条出包路径（未签名 Release 资产、TestFlight 签名归档）各是一个二进制、UUID 不同，dSYM 都要存，
// 且按发布序号命名，取证时按报告里的构建号找。

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

void main() {
  final List<YamlMap> steps = workflowSteps('release-desktop.yml', 'ios');

  for (final (String build, String upload, String label, String path) in [
    (
      'Build iOS release app (no codesign)',
      'Upload iOS release dSYMs (no codesign)',
      'unsigned',
      'fushi/build/ios/Release-iphoneos/*.dSYM',
    ),
    (
      'Build signed iOS App Store IPA',
      'Upload signed iOS archive dSYMs',
      'testflight',
      'fushi/build/ios/archive/Runner.xcarchive/dSYMs',
    ),
  ]) {
    test('$label 构建的 dSYM 按序号存为独立 artifact', () {
      final YamlMap step = steps.namedStep(upload);
      expect(step['uses'], startsWith('actions/upload-artifact@'));
      expect(
        step['with']['name'],
        'ios-dsyms-$label-'
        r'${{ steps.channel.outputs.release_sequence }}',
      );
      expect(step['with']['path'], path);
      expect(step['continue-on-error'], isTrue);
      if (label == 'testflight') {
        expect(
          step['if'],
          r"${{ success() && steps.signing.outputs.testflight == 'true' && inputs.mode == 'release' }}",
        );
      }
      expect(steps.stepIndex(upload), greaterThan(steps.stepIndex(build)));
    });
  }
}
