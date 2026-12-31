// tests-for-changes: fushi/lib/src/sync/** packages/fushi_engine/lib/sync/**
import 'dart:io';

import 'package:test/test.dart';

/// 反馈 39Tv_85pG7：互联库条目的地址段只由 `LibraryItemAddress` 产生。直接
/// `Uri.encodeComponent(书名)` 拼进 `/api/library/…` 的写法会让含斜杠的名字被 host 拒收，
/// 新端点也不许再这样写。
void main() {
  test('/api/library 下的地址段不直接用 Uri.encode* 拼', () {
    final RegExp raw = RegExp(
      r'(/api/library/|kMangaChapterProgressPath)[^;]{0,120}?Uri\.encode(Component|Full)\(',
    );
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final String root in <String>[
      'lib/src/sync',
      '../packages/fushi_engine/lib/sync',
    ]) {
      for (final FileSystemEntity e in Directory(
        root,
      ).listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        if (e.path.endsWith('library_item_address.dart')) continue;
        scanned++;
        // 注释里可以讲编码规则。
        final String code = e
            .readAsLinesSync()
            .where((String l) => !l.trimLeft().startsWith('//'))
            .join('\n');
        if (raw.hasMatch(code)) offenders.add(e.path);
      }
    }
    expect(scanned, greaterThan(100));
    expect(offenders, isEmpty);
  });
}
