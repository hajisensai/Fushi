import 'dart:io';

import 'package:test/test.dart';

/// BUG-5658：缺失对账（`pruneMissingBookRows` / `pruneMissingVideoRows` /
/// `pruneAudiobookSourceRows`）不自己列目录。「磁盘上现存的源」只能由调用方按扫描引擎
/// 同一份列目录 + 过滤 + 归类判据给出（`classifyLocalSourceDirectory` →
/// `scanPlan*FoundPaths`），found 集合在签名里是必填的；这里再守住实现文件里不出现
/// 任何目录枚举，免得「什么算一个源」长出第二份判据。
///
/// 边界：这是源码文本守卫（去掉注释后按调用形态匹配），认不出经别名 / 间接函数引用
/// 做的枚举；签名层的「found 必填」由编译器保证，行为层由
/// `book_library_prune_test.dart` / `video_library_prune_test.dart` 经引擎计划喂集合兜底。
void main() {
  const List<String> pruneFiles = <String>[
    'lib/media/source_library/book_library_prune.dart',
    'lib/media/video/video_library_prune.dart',
    'lib/media/library_scan/audiobook_source_scan.dart',
  ];
  const List<String> forbidden = <String>[
    '.list(',
    '.listSync(',
    'listFiles(',
    'planMangaFoldersInDirectory(',
    'LocalSourceFileSystem(',
    'classifyLocalSourceDirectory(',
    'listLocalSourceEntries(',
    'enumerateBookSourceRelPaths',
    'enumerateLocalVideoPaths',
    'listEpubSourceFiles',
  ];

  String stripComments(String src) => src
      .split('\n')
      .map((String line) {
        final int i = line.indexOf('//');
        return i < 0 ? line : line.substring(0, i);
      })
      .join('\n');

  for (final String path in pruneFiles) {
    test('$path 不列目录', () {
      final String code = stripComments(File(path).readAsStringSync());
      for (final String token in forbidden) {
        expect(
          code.contains(token),
          isFalse,
          reason:
              '$path 出现 `$token`：对账不自己枚举目录，现存集合由扫描引擎的计划给出'
              '（source_library_scanner.dart 的 scanPlan*FoundPaths）',
        );
      }
    });
  }

  test('守卫会抓到目录枚举（自检）', () {
    expect(
      forbidden.any(
        stripComments(
          'await for (final e in root.list(recursive: true)) {}',
        ).contains,
      ),
      isTrue,
    );
    expect(
      forbidden.any(stripComments('// root.listSync() 只在注释里').contains),
      isFalse,
    );
  });
}
