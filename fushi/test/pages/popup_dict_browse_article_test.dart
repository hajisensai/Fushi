import 'dart:io';

import 'package:test/test.dart';

/// 词典翻阅（spec docs/specs/2026-12-10-mdx-browse-mode.md §6–§7）的 popup.js 行为：整条阅读
/// 呈现、`entry://` 各形态交原始 href、竖排翻页 / 锚点只用 scrollBy、沙箱文档标记、查词结果
/// 里的翻阅桥。断言在 `popup_dict_browse_article_test.js` 里（node 真跑 popup.js）；无 node
/// 时 skip。
void main() {
  test('popup.js article presentation, entry links and browse bridge '
      '(executes popup.js via node)', () async {
    final String? nodeExe = _resolveNode();
    if (nodeExe == null) {
      markTestSkipped('node not found on PATH; skipping JS behavior execution');
      return;
    }
    final File jsTest = File('test/pages/popup_dict_browse_article_test.js');
    expect(jsTest.existsSync(), isTrue);
    final ProcessResult result = await Process.run(nodeExe, <String>[
      jsTest.path,
    ], workingDirectory: Directory.current.path);
    expect(
      result.exitCode,
      0,
      reason:
          'popup dict-browse JS behavior test failed.\n'
          'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
    );
    expect(result.stdout.toString(), contains('all assertions passed'));
  });
}

String? _resolveNode() {
  final List<String> candidates = Platform.isWindows
      ? <String>['node.exe', 'node']
      : <String>['node'];
  for (final String name in candidates) {
    try {
      final ProcessResult probe = Process.runSync(name, <String>['--version']);
      if (probe.exitCode == 0) return name;
    } on ProcessException {
      // Not found; try next candidate.
    }
  }
  return null;
}
