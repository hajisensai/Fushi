import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart' show createScratchTemp;
import 'package:path/path.dart' as p;

// 阅读页取页图 / 收临时目录的两个小工具：制卡（`MangaLookupMiningController`）与朗读
// （`MangaReadAloudSupport`）共用。单独成叶子文件，朗读不必为它 import 整个制卡控制器
// （后者连查词弹窗、进 lib/ 大 import 环）。

/// 取漫画页 [pageIndex] 的原图字节（「高级制卡」预览 / 裁切预选、朗读的页图）。在线
/// 章节可能要走网络 / 会话缓存；失败记日志返回 null。
Future<Uint8List?> loadMangaMiningPageBytes(
  MangaReaderSession session,
  int pageIndex,
) async {
  try {
    return (await session.page(pageIndex)).bytes;
  } on Object catch (error, stack) {
    ErrorLogService.instance.log(
      'MangaFushiPage.advancedMiningPage',
      error,
      stack,
    );
    return null;
  }
}

/// 删掉阅读页自己 [createScratchTemp] 建的临时目录（裁封面 / 句子音频 / 朗读工作目录）。
/// 只收这类临时目录，不是任何受管根上的东西。
Future<void> deleteMangaScratchDir(Directory dir) async {
  try {
    if (await dir.exists()) await dir.delete(recursive: true);
  } on Object catch (error, stack) {
    ErrorLogService.instance.log('MangaFushiPage.cropCleanup', error, stack);
  }
}

/// 一次制卡独占的临时目录。整页、裁切图和音频共用同一生命周期，写入失败也能回收。
final class MangaMiningFiles {
  MangaMiningFiles({
    Future<Directory> Function(String) create = createScratchTemp,
  }) : _create = create;

  final Future<Directory> Function(String) _create;
  Future<Directory>? _directory;

  Future<Directory> directory() => _directory ??= _create('fushi_manga_mine_');

  /// 本地卷翻页后文件仍在。在线章切章会删除缓存，无扩展名的原件也不能在书库里补写。
  Future<String> retainPage(String path, {required bool transient}) async {
    final String extension = p.extension(path);
    if (!transient && extension.isNotEmpty) return path;
    final Directory dir = await directory();
    final File copy = await File(path).copy(p.join(dir.path, 'page$extension'));
    return copy.path;
  }

  Future<void> dispose() async {
    final Future<Directory>? directory = _directory;
    _directory = null;
    if (directory == null) return;
    try {
      await deleteMangaScratchDir(await directory);
    } on FileSystemException catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.miningCleanup',
        error,
        stack,
      );
    }
  }
}
