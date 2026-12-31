// tests-for-changes: fushi/lib/src/ops/**

// 控制通道 / AI 按键取作品只许走 CtlLibraryLookup（上锁 = 不存在）。直接调库里的按键读口
// 就绕过了锁；真有理由绕过的逐文件写明理由与处数，处数一变就要重新看一遍。
//
// 行为面由 ctl_media_lock_ops_test.dart 逐操作钉住；这里管那边覆盖不到的内部读取。
import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';

const String _lookup = 'lib/src/ops/ctl_library_lookup.dart';

/// 「键 → 行」的读口：书、字幕书、视频、有声书登记、合集。
final RegExp _keyedRead = RegExp(
  r'\b(?:getEpubBook|getEpubBookByUid|getEpubBooksByUids|getSrtBookByUid|getVideoBookByBookUid|'
  r'getByBookUids?|findByUid|resolveReaderBook|resolveSrtBook|'
  r'registrationForBook|mediaItemForBookKey|standaloneSrtForGeneratedBody|'
  r'videoBooksByUids|planScrapeWorkForVideoBook|planScrapeWorksForCollection|'
  r'getMediaCollectionById)\(',
);

/// 不判锁的口径。
final RegExp _ignoresLock = RegExp(
  r'\bCtlLibraryLookup\.(?:ignoringLock|byMarks)\(|\bMediaVisibility\.all\b',
);

const Map<String, (int, String)> _keyedReadAllowed = <String, (int, String)>{
  'lib/src/ops/ctl_audiobook_export_routes.dart': (3, '前一句已经 require 过同一个键'),
  'lib/src/ops/ctl_audiobook_routes.dart': (4, '同上，取的是这本书的有声书登记'),
  'lib/src/ops/ctl_library_archive_routes.dart': (1, '撤销归档：还原动过的行'),
  'lib/src/ops/ctl_library_import.dart': (2, '导入完成后回报自己刚写进去的键'),
  'lib/src/ops/ctl_library_manage_routes.dart': (1, '前一句已经 requireBook'),
  'lib/src/ops/ctl_library_routes.dart': (1, '前一句已经 requireBook'),
  'lib/src/ops/ctl_library_scrape_routes.dart': (1, '前面已经 rejectHidden，只看行在不在'),
  'lib/src/ops/ctl_library_shelf.dart': (4, '找回被移空自删的合集（撤销）与移出成员后看合集还在不在'),
  'lib/src/ops/ctl_remote_book_routes.dart': (1, '对端清单标「本机已有」，清单另按锁过滤'),
  'lib/src/ops/ctl_video_support.dart': (2, '算出作品单元后按 hidesVideoScrapeWork 判'),
  'lib/src/ops/op_descriptions_library.dart': (5, '撤销：比对现状再还原'),
  'lib/src/ops/op_library_import_restore.dart': (2, '撤销导入：删自己导入的行'),
  'lib/src/ops/settings_flow_ops_content_language.dart': (1, '写完读回，前面已经判过'),
};

const Map<String, (int, String)> _ignoresLockAllowed = <String, (int, String)>{
  'lib/src/ops/ctl_library_manage_routes.dart': (1, '撤销改名 / 封面 / 合集写入'),
  'lib/src/ops/ctl_library_scrape_routes.dart': (1, '撤销刮削资料'),
  'lib/src/ops/ctl_manga_ocr_text_routes.dart': (1, '撤销改识别文字'),
  'lib/src/ops/ctl_video_organize_routes.dart': (
    1,
    '占着这一集的上锁视频照样不能被挤掉，回答不报是哪个',
  ),
  'lib/src/ops/op_descriptions_book_metadata.dart': (1, '撤销书的元数据'),
  'lib/src/ops/op_descriptions_library.dart': (2, '撤销读完标记；撤销排序时认出当时看不见的成员'),
};

Map<String, int> _counts(RegExp pattern) => <String, int>{
  for (final SourceFile f in dartSourcesUnder('lib/src/ops'))
    if (f.path != _lookup)
      if (pattern.allMatches(f.maskedCode).length case final int n when n > 0)
        f.path: n,
};

void _expectOnly(RegExp pattern, Map<String, (int, String)> allowed) {
  expect(
    _counts(pattern),
    <String, int>{
      for (final MapEntry<String, (int, String)> e in allowed.entries)
        e.key: e.value.$1,
    },
    reason:
        '按键取书 / 字幕书 / 视频 / 合集用 CtlLibraryLookup（$_lookup）；'
        '确实不该查锁的（撤销还原等）在允许表里写明理由与处数',
  );
}

void main() {
  test('lib/src/ops 里按键取作品只走 CtlLibraryLookup', () {
    _expectOnly(_keyedRead, _keyedReadAllowed);
  });

  test('不判锁的口径只有登记过的地方用', () {
    _expectOnly(_ignoresLock, _ignoresLockAllowed);
  });

  test('守卫认得出绕过写法', () {
    for (final String bad in <String>[
      'await db.getEpubBook(key.id)',
      'VideoBookRepository(db).getByBookUid(uid)',
      'SrtBookRepository(_db).findByUid(uid)',
    ]) {
      expect(_keyedRead.hasMatch(bad), isTrue, reason: bad);
    }
    expect(_ignoresLock.hasMatch('CtlLibraryLookup.ignoringLock(db)'), isTrue);
    expect(
      _keyedRead.hasMatch('CtlLibraryLookup(db).requireBook(id)'),
      isFalse,
    );
  });
}
