// tests-for-changes: fushi/tool/gen_i18n.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/gen_i18n.dart' show I18nOutputCache;

/// 生成的翻译文件按输入哈希在一台机器上只留一份，别的 worktree 直接拷。
void main() {
  late Directory tmp;
  late I18nOutputCache cache;
  final String a = 'a' * 64;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_i18n_cache_');
    cache = I18nOutputCache(Directory('${tmp.path}/cache'), keep: 2);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File generated(String text) =>
      File('${tmp.path}/gen.dart')..writeAsStringSync(text);

  List<File> entries() => cache.dir.listSync().whereType<File>().toList();

  test('同样的输入拷出同样的内容，别的输入没有', () {
    cache.store(a, generated('one'));
    final File out = File('${tmp.path}/wt/lib/strings.g.dart');
    expect(cache.restore('b' * 64, out), isFalse);
    expect(out.existsSync(), isFalse);
    expect(cache.restore(a, out), isTrue);
    expect(out.readAsStringSync(), 'one');
    expect(out.parent.listSync(), hasLength(1), reason: '不留临时文件');
  });

  test('缓存里的文件被截断或改过就不用，并删掉', () {
    cache.store(a, generated('one'));
    entries().single.writeAsStringSync('on');
    final File out = File('${tmp.path}/out.dart');
    expect(cache.restore(a, out), isFalse);
    expect(out.existsSync(), isFalse);
    expect(entries(), isEmpty);
  });

  test('只留最近用过的几份', () {
    for (final (int i, String c) in <String>['a', 'b', 'c'].indexed) {
      cache.store(c * 64, generated('text $c'));
      for (final File f in entries()) {
        if (f.uri.pathSegments.last.startsWith(c)) {
          f.setLastModifiedSync(DateTime(2026, 1, 1 + i));
        }
      }
    }
    cache.store('d' * 64, generated('text d'));
    expect(
      entries().map((File f) => f.uri.pathSegments.last[0]).toSet(),
      <String>{'c', 'd'},
    );
  });

  test('缓存目录用不了时照常生成，不报错', () {
    final File blocked = File('${tmp.path}/file')..writeAsStringSync('');
    final I18nOutputCache broken = I18nOutputCache(
      Directory('${blocked.path}/cache'),
    );
    broken.store(a, generated('one'));
    expect(broken.restore(a, File('${tmp.path}/out.dart')), isFalse);
  });
}
