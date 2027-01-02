// tests-for-changes: fushi/tool/test_flow/suite_reads.sh
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../../tool/test_flow/suite_reads.dart';
import '../helpers/suite_checkout.dart';

/// `suite_reads.sh collect` 把这批跑的时候磁盘上的资产包清单一起带回（`B` 行）：
/// 协调端只信它，不看自己的磁盘。记录用手写的日志，所以三端都能跑。
void main() {
  test('collect brings the manifests of each bundle a suite looked into, and '
      'says which were not there', () {
    final Directory tmp = Directory.systemTemp.createTempSync('suite_collect_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final SuiteCheckout c = SuiteCheckout(
      Directory('${tmp.path}/repo')..createSync(),
    );
    final String bash = resolveBash();
    final Map<String, List<String>> manifest = <String, List<String>>{
      'assets/one.txt': <String>['assets/one.txt'],
    };
    c.writeAssetManifest(manifest);
    // Of a package no suite of this batch looked into.
    c.writeAssetManifest(manifest, package: 'packages/quiet');
    final ProcessResult pwd = Process.runSync(bash, <String>[
      '-c',
      'pwd -P',
    ], workingDirectory: c.path);
    final String repo = '${pwd.stdout}'.trim();
    final String dir = '${tmp.path.replaceAll(r'\', '/')}/batch';
    File('$dir/logs/suite_0.reads')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        'R\t$repo/fushi/build/unit_test_assets/AssetManifest.bin\n'
        'R\t$repo/docs/note.md\n'
        'N\t$repo/packages/eng/build/unit_test_assets/assets/one.txt\n',
      );
    final ProcessResult r = Process.runSync(bash, <String>[
      'tool/test_flow/suite_reads.sh',
      'collect',
      dir,
      c.path,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final SuiteReads reads = splitSuiteReads(<String>[
      '${r.stdout}'.trim(),
    ]).reads.single;
    expect(reads.of(SuiteLook.read), <String>{
      'fushi/build/unit_test_assets/AssetManifest.bin',
      'docs/note.md',
    });
    expect(reads.bundleFiles, <String, Object?>{
      ...c.bundleOnDisk(),
      'packages/eng/AssetManifest.bin': null,
      'packages/eng/FontManifest.json': null,
    });
  });
}
