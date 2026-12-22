/// manga.json 回写（整卷 OCR 落盘与章下载落盘的共同写侧）。
///
/// 读-改-写往返：`parseMangaJson` → 改 payload → `mangaPayloadToJson` → 原子落盘。
///
/// 为什么要回写：识别结果落进 mokuro 格式的 `manga.json` 后，下次打开本书不必重跑
/// OCR，外部 mokuro 工具与其它设备读的是同一份真相源。
///
/// ## 两条不变量
///
/// 1. **并发串行化**：同一 manga.json 路径的**任何**写/删都必须经
///    [runExclusiveOnMangaJson]，否则读-改-写互相覆盖（丢更新），或两个写者踩同一个
///    per-path 固定名 `.tmp`。锁只在进程内、按规范化路径分桶；跨进程并发不在保护
///    范围（本 app 单进程持有书目录）。
///
///    全仓写/删 manga.json 的调用点（改动这张表时同步改
///    `manga_json_writeback_test.dart` 的锁覆盖守卫）：
///    - 本文件的 [persistMangaOcrResult]：整卷 OCR 结果的**唯一**落盘口，注册表的
///      `_ingest`（BUG-2449 起任务归 app 级注册表）与向导的 `_applyOcrToManagedBook`
///      都走它
///    - `ocr/manga_ai_ocr_stream.dart` 的大模型回写（[patchMangaJsonPages]）与
///      `pdf_text_layer_backfill.dart` 的文字层提取（[applyPdfTextLayerToMangaJson]）
///    - `download/manga_download_service.dart` 的 `_download`（章下载完成后写章
///      `manga.json`；2026-09-12 起阅读器不再写任何 manga.json——在线几何回填与
///      章节引导重写随「先下载再读」一起删除）
///    - `library/manga_chapter_storage.dart` 的 `deleteChapterDownload`（删章目录）
///    - 引擎 `MangaImporter` 的就地重建（来源里的卷变了：并进旧 OCR 后整目录换新）
/// 2. **原子落盘**：先写 `<path>.tmp` 再 rename **直接覆盖**（不 delete），崩溃/断电
///    不会留下截断的 manga.json，也不会留下「目标暂时不存在」的窗口。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_engine/media/manga/manga_json_lock.dart';
import 'package:fushi_engine/media/manga/manga_pdf_text_layer.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_snapshot.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show readAtomicallyWrittenTextFileIfExists;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

export 'package:fushi_engine/media/manga/manga_json_background.dart'
    show readMangaJsonInBackground;
export 'package:fushi_engine/media/manga/manga_json_lock.dart'
    show runExclusiveOnMangaJson;

/// 整份 manga.json 的解析下放后台 isolate（几 MB 的 JSON 在 UI isolate 上解析是
/// 一次可见的卡顿）。顶层函数：闭包只捕获 [source]，恒可发送。
Future<MokuroPayload> parseMangaJsonOffUi(String source) =>
    runIsolateWithRoots<MokuroPayload>(() => parseMangaJson(source));

/// [parseMangaJsonOffUi] 的 `.mokuro` 版（外部 mokuro CLI 的产物）。
Future<MokuroPayload> parseMokuroOffUi(String source) =>
    runIsolateWithRoots<MokuroPayload>(() => parseMokuro(source));

/// 原子落盘：先写同目录 `.tmp` 再 rename 覆盖 [mangaJsonPath]。
///
/// 直写 `writeAsString` 在写中途崩溃会留下截断的 JSON（整本 OCR 结果报废）；rename
/// 在同一文件系统上是原子的，读者要么看到旧文件、要么看到完整新文件。
///
/// **绝不先 `delete()` 再 rename**：那一步是整条路径上唯一破坏原子性的动作——delete
/// 与 rename 之间目标文件完全不存在，崩在这个窗口里整本 OCR 全丢。Dart 的
/// `File.rename` 在 Windows 上就能覆盖已存在的目标（实测 `RENAME_OVER_EXISTING: OK`），
/// POSIX 上更是天然覆盖，所以那步既危险又多余。守卫见
/// `manga_json_writeback_test.dart` 的「rename 直接覆盖」用例。
///
/// **调用方必须已持有 [runExclusiveOnMangaJson] 的锁**（本函数不自锁，以便读-改-写
/// 整体在同一临界区内）：`.tmp` 是 per-path 固定名，两个写者交叠会互相踩临时文件。
///
/// 覆写前把磁盘上旧文件里的 PDF 文字层块并进来（[preservePdfTextLayer]）：OCR /
/// 向导 / 大模型识别产出的 payload 都不带文字层，直接覆写会把它冲掉。返回实际
/// 落盘的 payload（调用方拿它刷新显示，而不是自己手里那份）。
///
/// 读旧文件、合并、编码、落盘整段在后台 isolate 里（几 MB 的 JSON 编码是几十毫秒的
/// UI 停顿）；锁是进程内按 isolate 的，由调用方在主 isolate 上持有。
Future<MokuroPayload> writeMangaJsonAtomically(
  String mangaJsonPath,
  MokuroPayload payload,
) => runIsolateWithRoots<MokuroPayload>(
  () async => _mergeAndReplace(
    mangaJsonPath,
    payload,
    existing: await _readPdfTextLayerSource(mangaJsonPath),
  ),
  debugName: 'manga-json-write',
);

/// 整卷 OCR 结果 [result] 并进书根 [mangaJsonPath] 并落盘：读书现在的页表 → 按页身份
/// 与 [sources]（任务起跑时的页图快照）合并（[mergeMangaOcrResult]）→ 原子写，整段持
/// 写锁、在一个后台 isolate 里跑完。返回的 `written` 是实际落盘的整卷（含 PDF 文字层）。
/// 书根 manga.json 还不存在时结果原样落盘。
Future<({MokuroPayload written, MangaOcrVolumeMerge merge})>
persistMangaOcrResult(
  String mangaJsonPath,
  MokuroPayload result, {
  required MangaPageSnapshot sources,
}) =>
    runExclusiveOnMangaJson<
      ({MokuroPayload written, MangaOcrVolumeMerge merge})
    >(
      mangaJsonPath,
      () =>
          runIsolateWithRoots<
            ({MokuroPayload written, MangaOcrVolumeMerge merge})
          >(() async {
            // 不存在由锁里那次打开判，不在锁外先 exists（BUG-5651）。
            final String? source = await readAtomicallyWrittenTextFileIfExists(
              File(mangaJsonPath),
            );
            final MokuroPayload? current = source == null
                ? null
                : parseMangaJson(source);
            final MangaOcrVolumeMerge merge = await mergeMangaOcrResult(
              volume: current,
              result: result,
              sources: sources,
            );
            return (
              written: await _mergeAndReplace(
                mangaJsonPath,
                merge.payload,
                existing: current,
              ),
              merge: merge,
            );
          }, debugName: 'manga-json-ocr-result'),
    );

/// 要换进书根 manga.json 的一页：盘上同 url 的页签名（[mangaPageSignature]）仍是
/// [base] 才换成 [page]。
typedef MangaJsonPagePatch = ({String base, MokuroImage page});

/// 一次读改写书根 [mangaJsonPath]：[patches] 里盘上那页没变的才换上，返回实际换上的页
/// 与它在**盘上**的序号（一页都没换、文件不在就不写，返回空表）。
///
/// 读、解析、比对、编码、落盘都在一个后台 isolate 里，进出边界的只有补丁页；整卷页表
/// 不过 UI isolate（以前每批冲刷都在那里整份解析再整份编码，796 页的卷停顿约 100 ms）。
/// **调用方必须已持有 [runExclusiveOnMangaJson] 的锁。**
Future<List<({int pageIndex, MokuroImage page})>> patchMangaJsonPages(
  String mangaJsonPath,
  List<MangaJsonPagePatch> patches,
) => runIsolateWithRoots<List<({int pageIndex, MokuroImage page})>>(() async {
  final List<({int pageIndex, MokuroImage page})> written =
      <({int pageIndex, MokuroImage page})>[];
  final File file = File(mangaJsonPath);
  if (!await file.exists()) return written;
  final MokuroPayload current = parseMangaJson(await file.readAsString());
  final Map<String, int> indexByUrl = <String, int>{
    for (int i = 0; i < current.images.length; i++) current.images[i].url: i,
  };
  final List<MokuroImage> images = List<MokuroImage>.of(current.images);
  for (final MangaJsonPagePatch patch in patches) {
    final int? index = indexByUrl[patch.page.url];
    if (index == null || mangaPageSignature(images[index]) != patch.base) {
      continue;
    }
    images[index] = patch.page;
    written.add((pageIndex: index, page: patch.page));
  }
  if (written.isEmpty) return written;
  await _mergeAndReplace(
    mangaJsonPath,
    MokuroPayload(images: images, ocr: current.ocr),
    existing: current,
  );
  return written;
}, debugName: 'manga-json-patch');

/// 把逐页字表 [pages] 套进书根 [mangaJsonPath] 并落盘（[applyPdfTextLayer]），返回
/// 落盘后的整卷。**调用方必须已持有 [runExclusiveOnMangaJson] 的锁。**
Future<MokuroPayload> applyPdfTextLayerToMangaJson(
  String mangaJsonPath,
  List<List<PdfTextLayerGlyph>> pages,
) => runIsolateWithRoots<MokuroPayload>(() async {
  final MokuroPayload current = parseMangaJson(
    await File(mangaJsonPath).readAsString(),
  );
  return _mergeAndReplace(
    mangaJsonPath,
    applyPdfTextLayer(current, pages),
    existing: current,
  );
}, debugName: 'manga-json-pdf-text');

/// 一页的内容签名（url + 尺寸 + 全部块）：判断「盘上这页是不是我们重读的那份」。
String mangaPageSignature(MokuroImage page) =>
    jsonEncode(mangaPayloadToJson(MokuroPayload(images: <MokuroImage>[page])));

/// 全仓唯一把整卷写到书根 manga.json 的地方（在后台 isolate 里被调）：并进 [existing]
/// 的 PDF 文字层、编码、写 `.tmp`、rename 覆盖。
Future<MokuroPayload> _mergeAndReplace(
  String mangaJsonPath,
  MokuroPayload payload, {
  required MokuroPayload? existing,
}) async {
  final MokuroPayload merged = preservePdfTextLayer(
    incoming: payload,
    existing: existing,
  );
  final File temporary = File('$mangaJsonPath.tmp');
  await temporary.writeAsString(
    jsonEncode(mangaPayloadToJson(merged)),
    flush: true,
  );
  await temporary.rename(mangaJsonPath);
  return merged;
}

/// 磁盘上的旧 manga.json，只在它带文字层时才解析（大多数漫画没有，省一次整份
/// JSON 解析）。读 / 解析失败按「没有」处理：覆写本来就会替换它。
Future<MokuroPayload?> _readPdfTextLayerSource(String mangaJsonPath) async {
  final File file = File(mangaJsonPath);
  try {
    if (!await file.exists()) return null;
    final String source = await file.readAsString();
    if (!source.contains('"pdf_text_layer')) return null;
    return parseMangaJson(source);
  } on Object {
    return null;
  }
}

/// 纯函数：回写块的 font_size 估算（页图像素单位）。
///
/// 面积均摊：`sqrt(框面积 / 字符数)`，clamp 到 `[8, min(宽, 高)]`——单行横排时不超
/// 框高、单列竖排时不超框宽；空文本按 1 字符算（不除零）。覆盖层渲染对 font_size
/// 只用于命中区域字号，估算偏差不致命。
double estimateMangaBlockFontSize({
  required double width,
  required double height,
  required int charCount,
}) {
  final double w = math.max(1.0, width);
  final double h = math.max(1.0, height);
  final int chars = math.max(1, charCount);
  final double bySqrt = math.sqrt(w * h / chars);
  return bySqrt.clamp(8.0, math.max(8.0, math.min(w, h)));
}
