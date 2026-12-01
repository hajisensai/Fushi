/// 守卫：漫画 OCR 逐页缓存的作废只许经 `MangaOcrVolume.discardPageCaches` /
/// `discardCachedPages` 这一个入口。
///
/// 历史（BUG-2813 及其同类）：重新识别前「删哪些签名目录」原先各处手写——app 的
/// 向导、阅读器、服务端 `ocr manga --redo` 各删一遍，服务端那份只删当前签名，
/// 漏了「只缺行几何」的同源旧签名目录，整卷任务随后拿旧目录只补几何、文字一个不
/// 重认。现判据收进 `manga_ocr_volume_runner.dart`；凡触碰逐页缓存的宿主文件
/// （引用了逐页缓存 API 的文件）不得自己 `.delete(`。
///
/// 账本只记与逐页缓存无关、但同文件里确有的删除（键 = 文件，值 = 次数，附理由）；
/// 数目必须与现状相等，新增删除要么改走入口，要么在这里写明理由。
library;

import 'dart:io';

import 'package:test/test.dart';

/// 引用了这些 API 的文件就算「触碰逐页缓存」。
final RegExp _pageCacheApi = RegExp(
  r'resolvePageCacheDirPath|mangaOcrPageCacheDirectory|'
  r'kMangaOcrPagesCacheDirName|MangaOcrFilePageCache|MangaOcrImagePageCache|'
  r'MangaOcrPageCacheStore|\.pageFile\(',
);

final RegExp _delete = RegExp(r'\.delete(Sync)?\(');

/// 与逐页缓存无关的删除（文件 → 次数）。
const Map<String, int> _unrelatedDeletes = <String, int>{
  // 制卡裁图的临时目录（createScratchTemp），与 OCR 缓存无关。
  'lib/src/media/manga/reader/manga_fushi_page.dart': 1,
  // 删本地 OCR 模型目录（deleteModels），不是逐页缓存。
  '../packages/fushi_engine/lib/ocr/manga_ocr_service_impl.dart': 1,
  // `ocr models rm` 删模型文件，不是逐页缓存。
  '../packages/fushi_server/lib/src/commands/ocr_commands.dart': 1,
};

/// 入口本身（及逐页缓存的格式定义）可以删。
const Set<String> _owners = <String>{
  '../packages/fushi_engine/lib/ocr/manga_ocr_volume_runner.dart',
  '../packages/fushi_engine/lib/ocr/manga_ocr_page_cache_store.dart',
};

Iterable<File> _dartFiles(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart'))
    .where((File f) => !f.path.endsWith('.g.dart'));

String _key(File f) => f.path.replaceAll(r'\', '/');

void main() {
  test('触碰逐页缓存的宿主文件不手写删除，只经 MangaOcrVolume 的作废入口', () {
    final Map<String, int> found = <String, int>{};
    for (final String root in <String>[
      'lib',
      '../packages/fushi_engine/lib',
      '../packages/fushi_server/lib',
    ]) {
      for (final File file in _dartFiles(root)) {
        final String key = _key(file);
        if (_owners.contains(key)) continue;
        // 只看代码行：注释里提到缓存类名不算触碰。
        final String source = file
            .readAsLinesSync()
            .where((String line) => !line.trimLeft().startsWith('//'))
            .join('\n');
        if (!_pageCacheApi.hasMatch(source)) continue;
        final int deletes = _delete.allMatches(source).length;
        if (deletes > 0) found[key] = deletes;
      }
    }
    expect(
      found,
      _unrelatedDeletes,
      reason:
          '逐页缓存的作废改走 MangaOcrVolume.discardPageCaches / '
          'discardCachedPages（含同源旧签名，BUG-2813）；与缓存无关的删除'
          '写进 _unrelatedDeletes 并附理由',
    );
  });
}
