// tests-for-changes: tools/popup/** fushi/assets/popup/popup.js
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// #5574 guard: `assets/popup/popup.js` is assembled from `tools/popup/src/`,
/// byte for byte, in file-name order (tools/popup/README.md).
///
/// `browser_extension_popup_parity_guard_test.dart` separately locks
/// `assets/popup/popup.js` == both extension vendor copies. Together:
/// `tools/popup/src/*` -> `assets/popup/popup.js` ->
/// `tools/browser-extension/vendor/popup.js` ->
/// `assets/browser_extension/vendor/popup.js`.
///
/// `flutter test` cwd is the `fushi` package root.
void main() {
  test('assets/popup/popup.js matches the assembled tools/popup/src', () {
    final Map<String, File> modules = <String, File>{
      for (final File f in Directory(
        '../tools/popup/src',
      ).listSync().whereType<File>())
        f.uri.pathSegments.last: f,
    };
    // 每个模块都要按命名规则参与拼装，多出来的文件不会被悄悄漏掉。
    expect(modules.keys, everyElement(matches(r'^\d\d-[a-z0-9-]+\.js$')));
    expect(modules.length, greaterThanOrEqualTo(3));

    final List<int> assembled = <int>[
      for (final String name in modules.keys.toList()..sort())
        ...modules[name]!.readAsBytesSync(),
    ];
    final List<int> actual = File('assets/popup/popup.js').readAsBytesSync();
    int same = 0;
    while (same < actual.length &&
        same < assembled.length &&
        actual[same] == assembled[same]) {
      same++;
    }
    expect(
      same == actual.length && same == assembled.length,
      isTrue,
      reason:
          'popup.js 与 tools/popup/src 从第 $same 字节起不一致'
          '（popup.js ${actual.length}，拼装 ${assembled.length}）。\n'
          '改的是 src：node tools/browser-extension/scripts/sync-mirrors.mjs '
          '--sync-popup\n'
          '直接改了 popup.js（含拆分前开出的分支）：先 '
          'node tools/popup/build-popup.mjs --split，再跑上一条。\n'
          '说明见 tools/popup/README.md。',
    );
  });
}
