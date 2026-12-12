import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show spaceDelimitedLetterClass;

/// 「空格分词类字母」全仓一个模型（BUG-2056 撇号桥接、BUG-6053 缩写句点）：取词脚本的
/// `spaceDelimitedLetterPattern` 与查询串清洗 `lookup_text.dart` 的
/// [spaceDelimitedLetterClass] 必须逐字相同。此前 Dart 侧另写了一个只认拉丁 / 希腊 /
/// 西里尔的 `\p{Script=…}` 判据，注释却说与 selection.js「同一判据」，两边悄悄分叉。
void main() {
  const List<String> scripts = <String>[
    'assets/popup/selection.js',
    'assets/browser_extension/vendor/selection.js',
    '../tools/browser-extension/vendor/selection.js',
    'assets/reader_engine/selection.js',
  ];
  final RegExp literal = RegExp(
    r'spaceDelimitedLetterPattern: /(\[[^\]]*\])/,',
  );

  for (final String path in scripts) {
    test(
      '$path 的 spaceDelimitedLetterPattern 与 spaceDelimitedLetterClass 逐字相同',
      () {
        final String source = File(path).readAsStringSync();
        final List<RegExpMatch> found = literal.allMatches(source).toList();
        expect(found, hasLength(1), reason: '$path 里应恰有一处字母集定义');
        expect(found.single.group(1), spaceDelimitedLetterClass);
      },
    );
  }
}
