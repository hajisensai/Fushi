// tests-for-changes: tool/ios_store_scan.py
// tests-for-changes: tool/ios_store_scan_test.py
// tests-for-changes: .github/workflows/_build-ios.yml

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/native_registry.dart';
import '../helpers/workflow_yaml.dart';

/// 传给 TestFlight 的那份 IPA 先过受限内容扫描（docs/agent/ios-store-split.md）。
void main() {
  test('tool/ios_store_scan_test.py 通过', () {
    final ProcessResult r = runPython('..', <String>[
      'tool/ios_store_scan_test.py',
    ]);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect('${r.stderr}', contains('OK'));
  });

  test('扫描的就是上传的那份 IPA，且在重新导出之后、上传之前', () {
    final List<YamlMap> steps = workflowDirectSteps('_build-ios.yml', 'ios');
    final int scan = steps.indexWhere(
      (YamlMap s) => '${s['run']}'.contains('tool/ios_store_scan.py '),
    );
    final int upload = steps.indexWhere(
      (YamlMap s) => s['name'] == 'Upload signed TestFlight IPA artifact',
    );
    expect(scan, greaterThanOrEqualTo(0));
    expect(upload, greaterThan(scan));
    expect(steps[scan]['continue-on-error'], isNull);
    expect('${steps[upload]['if']}', contains('success()'));
    final String run = '${steps[scan]['run']}';
    expect(run, contains('set -euo pipefail'));
    expect(run, contains('ipa_dir=fushi/build/ios/ipa\n'));
    expect(run, contains(r'ios_store_scan.py "$ipa_dir"/*.ipa'));
    expect(steps[upload]['with']['path'], 'fushi/build/ios/ipa/*.ipa');
    expect(
      run.indexOf('ios_store_scan.py'),
      greaterThan(run.indexOf('xcodebuild -exportArchive')),
    );
  });
}
