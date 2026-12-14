// tests-for-changes: fushi/test/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 读完集（`completedEpubBookKeysProvider`）是 `epub_books.completed_at` 的 drift watch 流：
/// widget 测试卸树时 drift 的 `StreamQueryStore.markAsClosed` 留下零延时 timer，用例挂到超时
/// （BUG-1495 同因，见 `test/helpers/book_stream_overrides.dart`）。凡打桩书列表
/// （`fushiBooksProvider`）渲染书架 / 首页的 widget 测试，同一份 overrides 里都要换上一次性替身
/// `completedEpubBookKeysOneShotOverride()`。
///
/// 这类漏挂是分支各自合入时撞出来的：读完集改成流的那组补齐了当时的 30 个测试，另一组同时新增的
/// 书架 widget 测试（`book_menu_audiobook_card_test`）没有替身。按类守住：新测试只要打桩书列表
/// 又是 widget 测试，就必须带替身。
void main() {
  test('打桩书列表的 widget 测试都换上读完集的一次性替身', () {
    final List<String> offenders = <String>[];
    int checked = 0;
    for (final FileSystemEntity f in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('_test.dart')) continue;
      final String src = f.readAsStringSync();
      if (!src.contains('fushiBooksProvider.overrideWith') ||
          !src.contains('testWidgets(')) {
        continue;
      }
      checked++;
      if (!src.contains('completedEpubBookKeysOneShotOverride()') &&
          !src.contains('completedEpubBookKeysProvider.overrideWith')) {
        offenders.add(f.path.replaceAll(r'\', '/'));
      }
    }
    expect(checked, greaterThan(10), reason: '扫描没命中打桩书列表的测试，守卫失效');
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
