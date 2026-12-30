/// manga.json 回写（整卷 OCR 落盘与章下载落盘的共同写侧）。
///
/// 读、合并、编码、落盘都在后台 isolate，且只搬文件字节、不造整卷对象图（为什么见引擎
/// `manga_json_background.dart` / `manga_json_document.dart`）。每次都从盘上现读现改：
/// 内存里不留整卷快照，别的写者或外部改过文件后不会被旧快照盖掉；写成功返回即已落盘，
/// 没有要在退页 / 切卷时补写的东西。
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
///      `pdf_text_layer_backfill.dart` 的文字层提取（[writeMangaJsonAtomically]）
///    - `library/manga_block_text_store.dart` 的 [patchMangaJsonPages]：外部按块改识别文字
///      （`library.ocr.blocks.set`）与它的撤销
///    - `download/manga_download_service.dart` 的 `_download`（章下载完成后写章
///      `manga.json`；2026-09-12 起阅读器不再写任何 manga.json——在线几何回填与
///      章节引导重写随「先下载再读」一起删除）
///    - `library/manga_chapter_storage.dart` 的 `deleteChapterDownload`（删章目录）
///    - 引擎 `MangaImporter` 的就地重建（来源里的卷变了：并进旧 OCR 后整目录换新）
/// 2. **原子落盘**（引擎 `replaceMangaJson`，全仓唯一实现）：先写 `<path>.tmp` 再
///    rename **直接覆盖**（不 delete），崩溃/断电
///    不会留下截断的 manga.json，也不会留下「目标暂时不存在」的窗口。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/manga_json_lock.dart';
import 'package:fushi_engine/media/manga/manga_pdf_text_layer.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_snapshot.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show readAtomicallyWrittenBytes, readAtomicallyWrittenBytesIfExists;

export 'package:fushi_engine/media/manga/manga_json_background.dart'
    show
        decodeMangaJsonInSlices,
        isMangaJsonFullyRecognized,
        readMangaJsonInBackground;
export 'package:fushi_engine/media/manga/manga_json_document.dart'
    show MangaJsonDocument, mangaPageSignature;
export 'package:fushi_engine/media/manga/manga_json_lock.dart'
    show runExclusiveOnMangaJson;

/// 把当前 isolate 手里的整卷 [payload] 原子落盘到 [mangaJsonPath]，返回实际落盘的那份：
/// 覆写前并进盘上旧文件的 PDF 文字层，否则 OCR / 向导产出的 payload 会把它冲掉。
///
/// **调用方必须已持有 [runExclusiveOnMangaJson] 的锁**（本函数不自锁，以便读-改-写
/// 整体在同一临界区内）：`.tmp` 是 per-path 固定名，两个写者交叠会互相踩临时文件。
Future<MangaJsonDocument> writeMangaJsonAtomically(
  String mangaJsonPath,
  MokuroPayload payload,
) async =>
    _replaceInBackground(mangaJsonPath, await encodeMangaJsonInSlices(payload));

Future<MangaJsonDocument> _replaceInBackground(
  String mangaJsonPath,
  MangaJsonDocument document,
) => runIsolateWithRoots<MangaJsonDocument>(
  () => replaceMangaJson(
    mangaJsonPath,
    document,
    existing: readMangaJsonForOverwrite(mangaJsonPath),
  ),
  debugName: 'manga-json-write',
);

/// 要换进书根 manga.json 的一页：盘上同 [url] 的页签名（[mangaPageSignature]）仍是
/// [base] 才换成 [page]（同样是签名写法，即那一页的文件文本）。
typedef MangaJsonPagePatch = ({String url, String base, String page});

/// 整卷 OCR 产物 [resultPath]（[external] = `.mokuro`）并进书根 [mangaJsonPath] 并
/// 落盘：先换上 [rewrites] 里已重读好的页，再按页身份与 [sources]（任务起跑时的页图
/// 快照）并进书现在的页表（[mergeMangaOcrResultDocument]），原子写。整段持写锁、在一个
/// 后台 isolate 里跑完。返回的 `document` 是实际落盘的整卷（含 PDF 文字层）；产物里没有
/// 页时不写、返回 null。书根 manga.json 还不存在时结果原样落盘。
Future<MangaOcrDocumentMerge?> persistMangaOcrResult(
  String mangaJsonPath,
  String resultPath, {
  required bool external,
  required MangaPageSnapshot sources,
  List<MangaJsonPagePatch> rewrites = const <MangaJsonPagePatch>[],
}) => runExclusiveOnMangaJson<MangaOcrDocumentMerge?>(
  mangaJsonPath,
  () => runIsolateWithRoots<MangaOcrDocumentMerge?>(() async {
    // 产物由 writeTextFileAtomically 写，读也走配套的读法：Windows 上开着读会让同一刻
    // 往这个文件上的替换以「拒绝访问」失败（BUG-4801）。书根那份不存在由锁里那次打开
    // 判，不在锁外先 exists（BUG-5651）。
    final Uint8List source = await readAtomicallyWrittenBytes(File(resultPath));
    MangaJsonDocument result = external
        ? MangaJsonDocument.fromMokuro(source)
        : MangaJsonDocument.scan(source);
    if (result.pageCount == 0) return null;
    final Map<int, MangaJsonPage> better = _matchPatches(result, rewrites).map((
      int page,
      MangaJsonPagePatch patch,
    ) {
      return MapEntry<int, MangaJsonPage>(
        page,
        MangaJsonPage.ofSignature(patch.page),
      );
    });
    if (better.isNotEmpty) {
      result = MangaJsonDocument.scan(result.bytesWithPages(better));
    }
    final Uint8List? current = await readAtomicallyWrittenBytesIfExists(
      File(mangaJsonPath),
    );
    final MangaJsonDocument? volume = current == null
        ? null
        : MangaJsonDocument.scan(current);
    final MangaOcrDocumentMerge merge = await mergeMangaOcrResultDocument(
      volume: volume,
      result: result,
      sources: sources,
    );
    return MangaOcrDocumentMerge(
      document: replaceMangaJson(
        mangaJsonPath,
        merge.document,
        existing: volume,
      ),
      resultPages: merge.resultPages,
      matched: merge.matched,
      stale: merge.stale,
      dropped: merge.dropped,
      volumeChanged: merge.volumeChanged,
    );
  }, debugName: 'manga-json-ocr-result'),
);

/// 一次读改写书根 [mangaJsonPath]：[patches] 里盘上那页没变的才换上，返回换上的各页在
/// **盘上**的序号 → 它在 [patches] 里的下标（一页都没换、文件不在就不写，返回空表）。
///
/// 只解码要核对的那几页，其余页原字节写回；进出 isolate 边界的只有补丁页的文本。
/// **调用方必须已持有 [runExclusiveOnMangaJson] 的锁。**
Future<Map<int, int>> patchMangaJsonPages(
  String mangaJsonPath,
  List<MangaJsonPagePatch> patches,
) => runIsolateWithRoots<Map<int, int>>(() {
  final File file = File(mangaJsonPath);
  if (!file.existsSync()) return const <int, int>{};
  final MangaJsonDocument current = MangaJsonDocument.scan(
    file.readAsBytesSync(),
  );
  final Map<int, MangaJsonPagePatch> matched = _matchPatches(current, patches);
  if (matched.isEmpty) return const <int, int>{};
  replaceMangaJsonBytes(
    mangaJsonPath,
    current.bytesWithPages(<int, MangaJsonPage>{
      for (final MapEntry<int, MangaJsonPagePatch> e in matched.entries)
        e.key: _keepTextLayer(current, e.key, e.value.page),
    }),
  );
  return <int, int>{
    for (final MapEntry<int, MangaJsonPagePatch> e in matched.entries)
      e.key: patches.indexOf(e.value),
  };
}, debugName: 'manga-json-patch');

/// [patches] 里 [document] 上那一页没变的：页序号 → 补丁。同一页有几份时后者生效。
Map<int, MangaJsonPagePatch> _matchPatches(
  MangaJsonDocument document,
  List<MangaJsonPagePatch> patches,
) {
  if (patches.isEmpty) return const <int, MangaJsonPagePatch>{};
  final Map<String, int> indexByUrl = <String, int>{
    for (int i = 0; i < document.pageCount; i++) document.urls[i]: i,
  };
  final Map<int, MangaJsonPagePatch> matched = <int, MangaJsonPagePatch>{};
  for (final MangaJsonPagePatch patch in patches) {
    final int? index = indexByUrl[patch.url];
    if (index != null &&
        mangaPageSignature(document.page(index)) == patch.base) {
      matched[index] = patch;
    }
  }
  return matched;
}

/// 换进 [current] 第 [index] 页的新内容，带上盘上那页的 PDF 文字层。
MangaJsonPage _keepTextLayer(
  MangaJsonDocument current,
  int index,
  String signature,
) {
  final MangaJsonPage page = MangaJsonPage.ofSignature(signature);
  if (!page.hasPdfTextLayer && !current.hasPdfTextLayer(index)) return page;
  return MangaJsonPage.encode(
    preservePdfTextLayerPage(
      current.page(index),
      MangaJsonDocument.build(
        ocr: null,
        pdfTextLayerVersion: null,
        pages: <MangaJsonPage>[page],
      ).page(0),
    ),
  );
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
