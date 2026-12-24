import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// #5574 guard: keep `assets/popup/popup.js` byte-identical to the zero-dep
/// modular sources under `../tools/popup/src/`.
///
/// The browser-extension parity guard (`browser_extension_popup_parity_guard_test.dart`)
/// separately locks `assets/popup/popup.js` == both extension vendor copies.
/// Together they guarantee: `tools/popup/src/*` -> `assets/popup/popup.js` ->
/// `tools/browser-extension/vendor/popup.js` -> `assets/browser_extension/vendor/popup.js`.
///
/// `flutter test` cwd is the `fushi` package root.
void main() {
  const List<String> modules = <String>[
    '../tools/popup/src/00-core.js',
    '../tools/popup/src/90-toc-search.js',
  ];

  test('assets/popup/popup.js matches assembled tools/popup/src modules', () {
    final BytesBuilder assembled = BytesBuilder(copy: false);
    for (final String rel in modules) {
      final File file = File(rel);
      expect(
        file.existsSync(),
        isTrue,
        reason: 'Missing popup source module: $rel',
      );
      assembled.add(file.readAsBytesSync());
    }
    final List<int> actual = File('assets/popup/popup.js').readAsBytesSync();
    expect(
      actual,
      assembled.toBytes(),
      reason:
          'assets/popup/popup.js drifted from tools/popup/src/*.js — '
          're-run `node tools/popup/build-popup.mjs && '
          'node tools/browser-extension/scripts/sync-mirrors.mjs --sync-popup`.',
    );
  });
}
