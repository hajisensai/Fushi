// tests-for-changes: README.md
// tests-for-changes: README.zh-CN.md
// tests-for-changes: docs/readme/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 各语言 README 的法律声明必须对齐：每份都要带 GPLv3 第 7 条附加条款、
/// 官方版本免费声明和赞助链接。新增语言版本漏了这些就红。
void main() {
  final List<File> readmes = <File>[
    File('../README.md'),
    File('../README.zh-CN.md'),
    ...Directory('../docs/readme')
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.md')),
  ];

  const List<String> requiredFragments = <String>[
    'ADDITIONAL_TERMS.md',
    'https://github.com/hajisensai/Fushi/releases',
    'https://github.com/sponsors/hajisensai',
    'https://ko-fi.com/hajisensai',
  ];

  test('README 译文数量不为零（路径假设成立）', () {
    expect(readmes.length, greaterThan(2));
  });

  for (final File readme in readmes) {
    test('${readme.path} 带附加条款、免费声明与赞助链接', () {
      expect(readme.existsSync(), isTrue);
      final String text = readme.readAsStringSync();
      for (final String fragment in requiredFragments) {
        expect(text, contains(fragment), reason: '${readme.path} 缺 $fragment');
      }
    });
  }
}
