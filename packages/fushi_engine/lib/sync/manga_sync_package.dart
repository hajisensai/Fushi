import 'dart:io';
import 'dart:isolate';
import 'package:archive/archive_io.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/storage/path_containment.dart';

/// 漫画互联包（互联完整支持批次：漫画此前在互联里完全不可下载/不可推送）。
///
/// **布局即真相**：包 = 漫画书目录整树 zip（根含 [kMangaPackageMarker] + 页图），
/// 与磁盘布局 `<fushi_books>/<bookKey>/{manga.json, 页图…}` 同构——导入侧解压后
/// 直接走 `MangaImporter.importFromMangaJson` 的既有两遍式校验落库（防穿越 /
/// 缺图校验 / 同名策略 / 回滚全部复用，零第二套导入器）。
///
/// 与 EPUB 包（根含 `META-INF/container.xml`）走**同一个** books 传输端点，以
/// [isMangaPackage] 内容嗅探区分：零新端点。向后兼容：旧 client 看不到漫画条目
/// （清单 `hasContent` 对漫画恒 false，新 additive 字段 `hasMangaContent` 只有新
/// client 消费）；旧 host 收到漫画包推送会走 EPUB 导入失败、如实报错（不静默）。
const String kMangaPackageMarker = 'manga.json';

/// 清单和导出共用的内容判据：元数据占位不等于已下载的漫画。
/// 复用导入器的页图规划校验，确保非空且每页都能随包导入。
bool hasExportableMangaContent(String extractDir) =>
    readExportableMangaPayload(extractDir) != null;

/// [hasExportableMangaContent] 的判据，过关时把解析好的根 [kMangaPackageMarker]
/// 页表一并交回（不过关 null）。要判据又要页表的调用方（互联 host 的单卷 manifest /
/// 逐页供图）用它，免得判完再把同一份 `manga.json` 整份读 + 解析一遍。
MokuroPayload? readExportableMangaPayload(String extractDir) {
  if (extractDir.isEmpty) return null;
  try {
    final Directory dir = Directory(extractDir);
    final File marker = File(p.join(extractDir, kMangaPackageMarker));
    if (!marker.existsSync()) return null;
    final MokuroPayload payload = parseMangaJson(marker.readAsStringSync());
    if (payload.images.isEmpty) return null;
    MangaImporter.planMangaDestRels(srcDir: dir, payload: payload);
    return payload;
  } on Exception {
    return null;
  } on TypeError {
    // JSON 字段类型不符合漫画格式，同样不能宣称可导出。
    return null;
  }
}

/// [extractDir] 含完整漫画内容时打整树 zip 到 [outputPath]，
/// 返回 true；空合集 / 缺页 / 无效元数据不写文件返回 false——与
/// `repackageExtractedEpub` 的「false = 无可打包内容」语义对称。
///
/// 判据（整份 `manga.json` 解析 + 逐页核对）与整树打包都在一次性后台 isolate 里做，
/// 理由同 `repackageExtractedEpub`。
Future<bool> repackageMangaBook(String extractDir, String outputPath) =>
    Isolate.run(
      () => _repackageMangaBookSync(extractDir, outputPath),
      debugName: 'repackage-manga',
    );

bool _repackageMangaBookSync(String extractDir, String outputPath) {
  if (!hasExportableMangaContent(extractDir)) return false;
  final Directory dir = Directory(extractDir);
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

/// zip 条目路径 [entryName] 是不是漫画包的根级标记 [kMangaPackageMarker]（反斜杠
/// 分隔的 Windows 打包工具产物同样认）。本地整包嗅探 [isMangaPackage] 与云端按区间
/// 读中央目录的嗅探共用这一条判据。
bool isMangaPackageMarkerEntry(String entryName) =>
    entryName.replaceAll('\\', '/') == kMangaPackageMarker;

/// 嗅探 [zipFile] 是否为漫画包（zip 根有 [kMangaPackageMarker] 条目）。
///
/// 只经 [InputFileStream] 流式读中央目录，不解压任何条目数据（漫画包可达数百
/// MB，绝不整包进内存）。非 zip / 读失败返回 false——调用方按 EPUB 处理，坏包由
/// EpubImporter 的既有失败路径诚实报错。
Future<bool> isMangaPackage(File zipFile) async {
  InputFileStream? input;
  try {
    input = InputFileStream(zipFile.path);
    final Archive archive = ZipDecoder().decodeBuffer(input);
    return archive.files.any(
      (ArchiveFile f) => isMangaPackageMarkerEntry(f.name),
    );
  } catch (_) {
    return false;
  } finally {
    await input?.close();
  }
}

/// 把漫画包 [file] 解压并经 [MangaImporter.importFromMangaJson] 落库（两遍式校验
/// / 同名策略 / 回滚全部复用），返回落地 bookKey。host importBookFromFile 与
/// client 远端下载导入共用本函数（同一嗅探 + 同一落库语义，改一处两端生效）。
/// [title] = 身份标题（bookKey 由它派生）；null 退化包文件名（去扩展名）。
Future<String> importMangaPackageFile({
  required FushiDatabase db,
  required File file,
  String? title,
}) async {
  final Directory unpacked = await extractMangaPackage(file);
  try {
    return await MangaImporter.importFromMangaJson(
      db: db,
      mangaJsonPath: p.join(unpacked.path, kMangaPackageMarker),
      imageRootPath: unpacked.path,
      title: title ?? p.basenameWithoutExtension(file.path),
    );
  } finally {
    try {
      unpacked.deleteSync(recursive: true);
    } catch (_) {
      // best-effort 清理临时解包目录。
    }
  }
}

/// 把漫画包解压到新建临时目录并返回该目录（内容 = manga.json + 页图树）。
///
/// 防路径穿越：条目名含 `..` 段或为绝对路径一律抛 [FormatException]（导入侧
/// `importFromMangaJson` 的 destRel 规划还有第二道穿越校验，双保险）。逐条目
/// 解压（单页图级别的内存峰值），失败清临时目录后 rethrow。调用方用后负责删除
/// 返回的目录。
Future<Directory> extractMangaPackage(File zipFile) async {
  final Directory out = await createScratchTemp('fushi_manga_pkg');
  InputFileStream? input;
  try {
    input = InputFileStream(zipFile.path);
    final Archive archive = ZipDecoder().decodeBuffer(input);
    for (final ArchiveFile f in archive.files) {
      final String name = f.name.replaceAll('\\', '/');
      if (name.isEmpty) continue;
      if (p.isAbsolute(name) || hasParentSegment(name)) {
        throw FormatException('unsafe zip entry: $name');
      }
      final String destPath = p.join(out.path, name);
      if (!f.isFile) {
        await Directory(destPath).create(recursive: true);
        continue;
      }
      final File dest = File(destPath);
      await dest.parent.create(recursive: true);
      // 单条目 materialize（页图量级，MB 级峰值）；整包从不进内存。
      final Object? content = f.content;
      if (content is! List<int>) {
        throw FormatException('unreadable zip entry: $name');
      }
      await dest.writeAsBytes(content, flush: true);
    }
    return out;
  } catch (_) {
    try {
      out.deleteSync(recursive: true);
    } catch (_) {
      // best-effort 清理。
    }
    rethrow;
  } finally {
    await input?.close();
  }
}
