// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**

/// 守卫：EPUB 解压树换了（或 OPF 续了章）之后，目录与分章写法必须和章节一起写回
/// （UXtYShn4Yj、BUG-7038）。
///
/// `EpubImporter.rebuildExtractedInPlace` / `reparseExtractedBook` /
/// `reindexExtractedBook` 都返回 `RebuiltEpubTree`（章节 + 目录 + 封面）。此前它们不带
/// 目录，五个调用方（就地恢复、来源扫描重建、字幕书换字幕、在线 / 网页小说重下与追章、
/// 漫画转回书）只写章节：目录 href 指向旧树里的文件，点目录跳到不存在的章。
///
/// 守什么：`lib/` 下（app 与引擎）每个调用这三个 API 的文件，非注释代码里必须出现
/// `.tocJson` 与 `.textChapterRule`（把结果写回行）。定义它们的 `epub_importer.dart` 本身除外。
library;

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';

const List<String> kRoots = <String>['lib', '../packages/fushi_engine/lib'];

const String kDefiningFile = 'epub/epub_importer.dart';

final RegExp kRebuildCall = RegExp(
  r'\b(rebuildExtractedInPlace|reparseExtractedBook|reindexExtractedBook)\b',
);

void main() {
  test('换了解压树的调用方都把目录与分章写法写回行', () {
    final List<String> callers = <String>[];
    final List<String> missing = <String>[];
    for (final SourceFile e in <SourceFile>[
      for (final String corpusRoot in kRoots) ...dartSourcesUnder(corpusRoot),
    ]) {
      final String path = e.path;
      if (path.endsWith(kDefiningFile)) continue;
      final String code = e.masked;
      if (!kRebuildCall.hasMatch(code)) continue;
      callers.add(path);
      for (final String field in const <String>['tocJson', 'textChapterRule']) {
        if (!code.contains('.$field')) missing.add('$path: $field');
      }
    }
    expect(callers, isNotEmpty, reason: '扫不到任何调用方：守卫的路径或 API 名失效了');
    expect(missing, isEmpty, reason: '这些文件换了解压树却没把 RebuiltEpubTree 的这些字段写回行');
  });
}
