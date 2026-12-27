/// 已解压 EPUB 目录 → 单文件 .epub 的重打包（从 app 的 sync_manager.dart 抽出：
/// 互联 host 导出书籍与云同步导出共用，引擎侧不能依赖 sync_manager 那一整套
/// 云盘后端）。
library;

import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// Re-package an extracted book directory back into a single `.epub` at
/// [outputPath]. Fushi stores imported books EXTRACTED (the extract dir is a
/// valid EPUB layout: `mimetype` + `META-INF/` + OPF + content) and keeps no
/// standalone `.epub` on disk, so content sync must rebuild one to upload
/// (BUG-088). Entries are rooted at the zip top (`includeDirName: false`) so
/// `mimetype` / `META-INF` sit at the archive root and the result re-imports
/// cleanly via [EpubImporter] on the other device.
///
/// Returns true if an archive was written; false when [extractDir] is empty or
/// absent (nothing to package).
///
/// 根目录判定与整树打包都在一次性后台 isolate 里做：调用方（互联 host 的导出
/// 端点、云同步导出）可能就在 UI isolate 上，几百 MB 的书同步打包会冻住界面。
Future<bool> repackageExtractedEpub(String extractDir, String outputPath) =>
    runIsolateWithRoots(
      () => _repackageExtractedEpubSync(extractDir, outputPath),
      debugName: 'repackage-epub',
    );

bool _repackageExtractedEpubSync(String extractDir, String outputPath) {
  final Directory? dir = resolveExtractedEpubRoot(extractDir);
  if (dir == null) return false;
  final ZipFileEncoder encoder = ZipFileEncoder();
  encoder.create(outputPath);
  try {
    // 原生 zlib：archive 的 addDirectory 默认 GZIP 档是纯 Dart Deflate，且对已是
    // 压缩格式的图片也照压一遍。
    addDirectoryNativeDeflate(encoder, dir, includeDirName: false);
  } finally {
    encoder.closeSync();
  }
  return true;
}

/// [packageBytes] 字节的包是不是不可能装得下 [extractDir] 里这本书（EPUB / 漫画）——
/// 传到一半的残缺包。
///
/// 真实包大小要重新打包才知道，每轮都打代价太大；图片等已压缩文件是原样存进包里的，
/// 它们的总和就是下限。留一成余量：早期版本打包时会把图片再压一遍，包略小于这个和。
/// 所以几乎没有图片的书、只缺最后一小截的包认不出来（宁可漏判，不无谓重传）。
Future<bool> isTruncatedBookPackage({
  required String extractDir,
  required int packageBytes,
}) => runIsolateWithRoots(() {
  final Directory dir =
      resolveExtractedEpubRoot(extractDir) ?? Directory(extractDir);
  int stored = 0;
  for (final StorageFileEntry file in treeFilesSync(dir.path)) {
    if (kAlreadyCompressedExtensions.contains(
      p.extension(file.path).toLowerCase(),
    )) {
      stored += file.bytes;
    }
  }
  return packageBytes < _minZipBytes + stored * 9 ~/ 10;
}, debugName: 'check-book-package');

/// 空 zip 也有 22 字节的目录结尾。
const int _minZipBytes = 22;

/// Returns the directory whose root is a valid extracted EPUB layout.
///
/// Some older/restored rows can point [extractDir] at a parent directory while
/// the actual EPUB root lives in its only child. Readers may still work if they
/// use cached DB paths, but sync export must package the true root so
/// `META-INF/container.xml` is at the archive top.
Directory? resolveExtractedEpubRoot(String extractDir) {
  if (extractDir.isEmpty) return null;
  final Directory dir = Directory(extractDir);
  if (!dir.existsSync()) return null;
  if (_hasEpubContainer(dir)) return dir;

  final List<Directory> children = dir
      .listSync(followLinks: false)
      .whereType<Directory>()
      .where(_hasEpubContainer)
      .toList();
  if (children.length == 1) return children.single;
  return null;
}

bool _hasEpubContainer(Directory dir) =>
    File(p.join(dir.path, 'META-INF', 'container.xml')).existsSync();
