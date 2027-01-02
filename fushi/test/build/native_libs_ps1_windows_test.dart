// tests-for-changes: tool/native_libs.ps1
// tests-for-changes: tool/native_crates*.py

@TestOn('windows')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/dir_links.dart';
import '../helpers/native_registry.dart';

/// `tool/native_crates_test.py` 里只有 Windows 主机能跑的用例（起真 PowerShell 跑
/// `tool/native_libs.ps1`）。整份脚本由 native_crate_registry_guard_test.dart 在任意机器上跑，
/// 这几条在那里会被脚本自己跳过；这里点名跑它们，并要求一条都不许跳过。
///
/// 名单从脚本里读，不手抄：正文里出现 Windows 主机判断或 PowerShell 的用例算一条；写在
/// `setUp` / 公共方法里的，整个类都算。
List<String> _windowsOnlyTests(String script) {
  final RegExp marker = RegExp(
    r'sys\.platform != "win32"|which\("powershell"\)',
  );
  final List<String> names = <String>[];
  for (final String block in script.split(
    RegExp(r'^(?=class )', multiLine: true),
  )) {
    final String? name = RegExp(r'^class (\w+)').firstMatch(block)?[1];
    if (name == null) continue;
    final List<String> tests = <String>[];
    bool whole = false;
    for (final String method in block.split(
      RegExp(r'^(?=    def )', multiLine: true),
    )) {
      final String? def = RegExp(r'^    def (\w+)').firstMatch(method)?[1];
      if (def == null || !marker.hasMatch(method)) continue;
      if (def.startsWith('test_')) {
        tests.add('$name.$def');
      } else {
        whole = true;
      }
    }
    names.addAll(whole ? <String>[name] : tests);
  }
  return names;
}

void main() {
  test('native_libs.ps1 的用例全部真跑，不以 skip 过关', () {
    requireDirLinks();
    final String repo = p.normalize(p.absolute('..'));
    final String script = p.join(repo, 'tool', 'native_crates_test.py');
    final List<String> names = _windowsOnlyTests(
      File(script).readAsStringSync().replaceAll('\r\n', '\n'),
    );
    expect(names, hasLength(greaterThanOrEqualTo(5)), reason: '$names');
    final ProcessResult r = runPython(repo, <String>[
      script,
      '--verbose',
      ...names,
    ]);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    final List<String> lines = '${r.stderr}'.split('\n');
    for (final String probe in <String>[
      'test_native_libs_ps1_prints_the_same_keys',
      'test_concurrent_sibling_copies_run_with_file',
      'test_concurrent_sibling_copies_called_from_another_script',
      'test_stamp_written_by_powershell_is_read_back',
    ]) {
      expect(
        lines.singleWhere((String l) => l.startsWith('$probe (')).trim(),
        endsWith(' ... ok'),
      );
    }
    expect(
      lines.where((String l) => l.contains(' ... skipped')),
      isEmpty,
      reason: '${r.stderr}',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}
