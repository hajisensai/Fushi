/// 漫画整卷 OCR 的**唯一一份**整卷编排：与引擎无关。
///
/// 以前每个逐页引擎（本地 ONNX / Google Lens / 系统 OCR）各写一套「枚举页 → 拼缓存
/// 目录 → 重新识别时丢缓存 → 整卷命中就回放 → 逐页跑 → 写 manga.json 并手写引擎
/// 署名」，三套行为已经分叉：系统 OCR 重新识别时不先清旧缓存，中途取消后重开书，
/// 没覆盖到的旧页被当成本轮成果恢复回来；Lens 与系统 OCR 各抄一份取消 / 改道 /
/// StreamController 样板。缓存身份类的 bug（BUG-1173 / 2519 / 4815 / 4827）都出在
/// 「每个引擎自己管缓存和产物」。
///
/// 现在 [MangaOcrVolume] 独占这些共性：
/// - 页表（[enumerateMangaPages]）与本引擎签名下的逐页缓存（[MangaOcrPageCacheStore]，
///   按引擎身份打开，格式差异封装在那一层）；
/// - 重新识别语义（[discardPageCaches]：所有引擎统一先清本签名及同源旧签名的目录）；
/// - 整卷命中探测与回放（[completeFromCache]）；
/// - 逐页循环（[runMangaOcrPageLoop]，取消抛出、先写缓存再报进度）；
/// - 整卷产物（[writeResult]：署名取 [MangaOcrEngineId.wireName]，原子写）。
///
/// 引擎只剩「识别一页」：Lens / 系统 OCR 的识别实现依赖平台，留在 app 层以
/// [MangaOcrImagePageRecognizer] 注入（[runImagePages] / [imagePageEvents]）；本地 ONNX
/// 在自己的后台 isolate 里用同一个 [MangaOcrVolume] 跑流水线（`runMangaOcrFolderJob`）。
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_cache_store.dart';
import 'package:fushi_engine/ocr/manga_ocr_pipeline.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';

/// 识别一页页图（Lens / 系统 OCR 的 app 层实现注入到这里）。
typedef MangaOcrImagePageRecognizer =
    Future<MokuroImage> Function(MangaOcrPageFile page);

/// 整卷都已在逐页缓存里时 [MangaOcrVolume.completeFromCache] 的结果。
class MangaOcrCachedVolume {
  const MangaOcrCachedVolume({
    required this.mangaJsonPath,
    required this.pages,
  });

  /// 刚写好的整卷产物。
  final String mangaJsonPath;

  /// 按页序排列的各页（回放给 UI 热替换用）。
  final List<MokuroImage> pages;
}

/// 一卷图片目录在某个逐页引擎、某个签名下的整卷任务。
class MangaOcrVolume {
  MangaOcrVolume._({
    required this.engine,
    required this.imageDirPath,
    required this.engineSignature,
    required this.pages,
    required this.store,
  });

  /// 打开 [imageDirPath] 在 [engine]（必须 [MangaOcrEngineId.runsPerPage]）、签名
  /// [engineSignature] 下的整卷任务。[pages] 缺省按 [enumerateMangaPages] 枚举；
  /// 阅读器按需识别单页时传子集（此时不写整卷产物）。
  factory MangaOcrVolume.open({
    required MangaOcrEngineId engine,
    required String imageDirPath,
    required String engineSignature,
    List<MangaOcrPageFile>? pages,
  }) {
    final List<MangaOcrPageFile> resolved =
        pages ?? enumerateMangaPages(Directory(imageDirPath));
    return MangaOcrVolume._(
      engine: engine,
      imageDirPath: imageDirPath,
      engineSignature: engineSignature,
      pages: resolved,
      store: MangaOcrPageCacheStore.open(
        engine,
        directory: mangaOcrPageCacheDirectory(imageDirPath, engineSignature),
        pages: resolved,
      ),
    );
  }

  final MangaOcrEngineId engine;
  final String imageDirPath;
  final String engineSignature;
  final List<MangaOcrPageFile> pages;
  final MangaOcrPageCacheStore<Object> store;

  /// 与本签名同源、重新识别时也必须作废的旧签名目录（本地 ONNX「只缺行几何」的
  /// 旧版缓存：不清掉的话任务会拿它们只补几何、文字一个不重认，BUG-2813）。
  List<String> get relatedSignatures => switch (engine) {
    MangaOcrEngineId.localOnnx => relayoutableMangaOcrEngineSignatures(
      engineSignature,
    ),
    MangaOcrEngineId.systemOcr ||
    MangaOcrEngineId.googleLens ||
    MangaOcrEngineId.externalMokuro ||
    MangaOcrEngineId.pairedHost => const <String>[],
  };

  /// 重新识别（onlyMissing = false）：清掉本签名与 [relatedSignatures] 的逐页缓存
  /// 目录。别的引擎 / 别的模型版本的缓存与本次重跑无关，留着。所有引擎同一语义。
  Future<void> discardPageCaches() async {
    for (final String signature in <String>[
      engineSignature,
      ...relatedSignatures,
    ]) {
      final Directory dir = mangaOcrPageCacheDirectory(imageDirPath, signature);
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }

  /// 只重新识别 [pageIndices]（下标对 [pages]）：删掉这些页在本签名与
  /// [relatedSignatures] 下的逐页缓存文件，别的页与别的引擎 / 模型版本的缓存不动。
  /// 与 [discardPageCaches] 同一套「哪些签名算本次重跑」的判据，只是粒度到页。
  Future<void> discardCachedPages(Iterable<int> pageIndices) async {
    final List<int> indices = pageIndices.toList(growable: false);
    if (indices.isEmpty) return;
    for (final String signature in <String>[
      engineSignature,
      ...relatedSignatures,
    ]) {
      final MangaOcrPageCacheStore<Object> cache = signature == engineSignature
          ? store
          : MangaOcrPageCacheStore.open(
              engine,
              directory: mangaOcrPageCacheDirectory(imageDirPath, signature),
              pages: pages,
            );
      for (final int pageIndex in indices) {
        final File file = cache.pageFile(pageIndex);
        if (await file.exists()) await file.delete();
      }
    }
  }

  /// 整卷每一页都在本签名的逐页缓存里：直接组装并写整卷产物、返回各页，不跑识别
  /// （探测与真实任务用同一个签名，换模型不会拿旧结果冒充，BUG-1173）。有缺页返回 null。
  Future<MangaOcrCachedVolume?> completeFromCache() async {
    if (pages.isEmpty) return null;
    final List<MokuroImage> images = <MokuroImage>[];
    for (int pageIndex = 0; pageIndex < pages.length; pageIndex++) {
      final MokuroImage? image = await store.readImage(pageIndex);
      if (image == null) return null;
      images.add(image);
    }
    return MangaOcrCachedVolume(
      mangaJsonPath: await writeResult(images),
      pages: images,
    );
  }

  /// 写整卷产物 `manga_ocr_out/manga.json`（原子写），署名取本引擎的 wire 名与签名。
  Future<String> writeResult(List<MokuroImage> images) async {
    final File output = File(
      p.join(imageDirPath, kMangaOcrOutDirName, kMangaOcrOutputFileName),
    );
    final MokuroPayload payload = MokuroPayload(
      images: images,
      ocr: MangaOcrMetadata(
        engine: engine.wireName,
        engineSignature: engineSignature,
        schemaVersion: 1,
        completedAt: DateTime.now().toUtc(),
      ),
    );
    await writeBytesAtomically(
      output,
      (await encodeMangaJsonInSlices(payload)).bytes,
    );
    return output.path;
  }

  /// 用 [recognize] 逐页跑整卷（Lens / 系统 OCR），返回整卷产物路径。
  ///
  /// 已在逐页缓存里的页直接用（「重新识别」由调用方先 [discardPageCaches]）；
  /// 取消抛 [OcrCancelledException]，不写整卷产物。
  Future<String> runImagePages({
    required MangaOcrImagePageRecognizer recognize,
    int startPage = 0,
    MangaOcrPageFocus? focus,
    OcrCancelToken? cancelToken,
    OcrProgressCallback? onProgress,
  }) async {
    if (pages.isEmpty) {
      throw StateError('no images found in $imageDirPath');
    }
    final MangaOcrPageCacheStore<Object> cache = store;
    if (cache is! MangaOcrImagePageCache) {
      throw StateError('${engine.wireName} does not recognise page images');
    }
    await cache.prepare();
    final List<MokuroImage> images = await runMangaOcrPageLoop<MokuroImage>(
      pageCount: pages.length,
      startPage: startPage,
      cancelToken: cancelToken,
      onProgress: onProgress,
      // 改道请求带的是页身份，在本任务的页表里找下标（阅读器页号不是本任务页号）。
      takeFocus: focus == null
          ? null
          : () => mangaOcrFocusIndex(pages, focus.take()),
      readCached: cache.read,
      fillCached: cache.fill,
      compute: (int pageIndex) => recognize(pages[pageIndex]),
    );
    return writeResult(images);
  }

  /// [runImagePages] 的事件流形态：逐页事件带真实页号，末尾 finished 带产物路径。
  /// 取消订阅即在下一个页边界停下（不写整卷产物）。
  Stream<MangaOcrVolumeEvent> imagePageEvents({
    required MangaOcrImagePageRecognizer recognize,
    int startPage = 0,
    MangaOcrPageFocus? focus,
  }) {
    final OcrCancelToken cancelToken = OcrCancelToken();
    late final StreamController<MangaOcrVolumeEvent> controller;
    controller = StreamController<MangaOcrVolumeEvent>(
      onListen: () {
        unawaited(() async {
          try {
            final String output = await runImagePages(
              recognize: recognize,
              startPage: startPage,
              focus: focus,
              cancelToken: cancelToken,
              onProgress: (int done, int total, int pageIndex) {
                if (controller.isClosed) return;
                controller.add(
                  MangaOcrVolumeEvent.page(
                    pagesDone: done,
                    pagesTotal: total,
                    pageIndex: pageIndex,
                  ),
                );
              },
            );
            if (controller.isClosed) return;
            controller.add(
              MangaOcrVolumeEvent.finished(
                pagesTotal: pages.length,
                mangaJsonPath: output,
              ),
            );
            await controller.close();
          } on Object catch (error, stackTrace) {
            if (controller.isClosed) return;
            controller.addError(error, stackTrace);
            await controller.close();
          }
        }());
      },
      onCancel: cancelToken.cancel,
    );
    return controller.stream;
  }
}
