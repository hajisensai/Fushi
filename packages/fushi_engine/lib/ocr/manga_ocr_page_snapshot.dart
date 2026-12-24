/// 整卷 OCR 起跑那一刻的页图快照，以及「整卷结果并进书的页表」的唯一实现。
///
/// 整卷 OCR 是分钟到小时量级的任务，期间书目录可能被就地换成新版本
/// （`manga_volume_update.dart`：来源加页 / 换图 / 改名），文件名相同的页已经是另一张
/// 图。只按文件名对齐，旧图的文字框就写到新图上并长期留着。所以结果必须带着「识别的
/// 是哪张图」一起交出来：任务起跑、读第一张页图之前拍下 [MangaPageSnapshot]，收尾在
/// manga.json 写锁里再比一次，只并入图没变过的页。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/manga_page_identity.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_cache_store.dart';

/// 页图目录在某一刻的内容标识：页身份（[mangaPageId]）→ 大小 + 修改时间，与逐页缓存
/// 认页同一口径（[MangaOcrPageKey]）。
///
/// 同名、同大小、同修改时间却不是同一张图的情况由唯一会就地换页图的一方排除：
/// `carryMangaVolumeState` 逐字节比过之后，给这种页换一个修改时间。
final class MangaPageSnapshot {
  const MangaPageSnapshot._(this.imageDirPath, this._pages);

  /// 拍下 [imageDirPath]（整卷 OCR 的图片目录）现在的页图。必须在读第一张页图
  /// **之前**完成：先读后拍会把旧图的结果记成新图的。
  ///
  /// 列目录与逐页 stat 在后台 isolate 里同步做：几百页逐个异步 stat 的往返比 stat 本身
  /// 贵几倍。
  static Future<MangaPageSnapshot> take(String imageDirPath) =>
      runIsolateWithRoots<MangaPageSnapshot>(
        () => MangaPageSnapshot._(imageDirPath, _readPages(imageDirPath)),
        debugName: 'manga-page-snapshot',
      );

  static Map<String, (int, int)> _readPages(String imageDirPath) {
    final Map<String, (int, int)> pages = <String, (int, int)>{};
    for (final MangaOcrPageFile page in enumerateMangaPages(
      Directory(imageDirPath),
    )) {
      final MangaOcrPageKey key = MangaOcrPageKey.ofSync(page);
      if (key.size < 0) continue; // 枚举之后没了。
      pages.putIfAbsent(
        mangaPageId(page.relativeUrl),
        () => (key.size, key.modifiedMs),
      );
    }
    return pages;
  }

  final String imageDirPath;
  final Map<String, (int, int)> _pages;

  /// 与目录现在的页图比。
  Future<MangaPageSnapshotDiff> compareWithDisk() async {
    final Map<String, (int, int)> now = (await take(imageDirPath))._pages;
    final Set<String> unchanged = <String>{
      for (final MapEntry<String, (int, int)> page in _pages.entries)
        if (now[page.key] == page.value) page.key,
    };
    return MangaPageSnapshotDiff(
      unchanged: unchanged,
      changed:
          unchanged.length != _pages.length || unchanged.length != now.length,
    );
  }
}

/// [MangaPageSnapshot.compareWithDisk] 的结果。
final class MangaPageSnapshotDiff {
  const MangaPageSnapshotDiff({required this.unchanged, required this.changed});

  /// 图还是起跑时那一张的页（[mangaPageId]）。
  final Set<String> unchanged;

  /// 页图目录变过：有页被换 / 删，或多了新页。
  final bool changed;
}

/// [mergeMangaOcrResult] 的结果。
final class MangaOcrVolumeMerge {
  const MangaOcrVolumeMerge({
    required this.payload,
    required this.matched,
    required this.stale,
    required this.dropped,
    required this.volumeChanged,
  });

  /// 该落进书根 manga.json 的整卷页表。
  final MokuroPayload payload;

  /// 并进来的页数。
  final int matched;

  /// 识别期间图换过、结果作废的页数。
  final int stale;

  /// 不在书的页表里的页数（目录里的多余图）。
  final int dropped;

  /// 识别期间页图目录变过：这份结果盖不全现在的页表，还要再补一轮。
  final bool volumeChanged;
}

/// 把整卷结果 [result] 并进书现在的页表 [volume]（null = 还没有 manga.json，结果原样
/// 交回）：页表与页序以 [volume] 为准，只并入 [sources]（任务起跑时的快照）里图没变过
/// 的页。整卷 OCR 结果落进书根 manga.json 的每个写者都走这里。
///
/// **调用方必须已持有 manga.json 的写锁**（`runExclusiveOnMangaJson`），[volume] 也要在
/// 锁里读：就地更新换目录持同一把锁，锁外比对完、落盘前目录仍可能被换掉。
Future<MangaOcrVolumeMerge> mergeMangaOcrResult({
  required MokuroPayload? volume,
  required MokuroPayload result,
  required MangaPageSnapshot sources,
}) async {
  if (volume == null || volume.images.isEmpty) {
    return MangaOcrVolumeMerge(
      payload: result,
      matched: result.images.length,
      stale: 0,
      dropped: 0,
      volumeChanged: false,
    );
  }
  final MangaPageSnapshotDiff diff = await sources.compareWithDisk();
  final MangaOcrAlignment aligned = alignMangaOcrResult(
    volume: volume,
    result: result,
    unchangedPageIds: diff.unchanged,
  );
  return MangaOcrVolumeMerge(
    // 目录变过 = 现在的页表里有没识别到的页：整卷署名留给补完的那一轮。
    payload: diff.changed
        ? MokuroPayload(
            images: aligned.payload.images,
            ocr: volume.ocr,
            pdfTextLayerVersion: aligned.payload.pdfTextLayerVersion,
          )
        : aligned.payload,
    matched: aligned.matched,
    stale: aligned.stale,
    dropped: aligned.dropped,
    volumeChanged: diff.changed,
  );
}

/// [mergeMangaOcrResult] 的字节版：页表、判据、计数完全相同，只搬页的原字节，不把整卷
/// 解成对象（app 的整卷落盘用，见 `manga_json_document.dart`）。
Future<MangaOcrDocumentMerge> mergeMangaOcrResultDocument({
  required MangaJsonDocument? volume,
  required MangaJsonDocument result,
  required MangaPageSnapshot sources,
}) async {
  if (volume == null || volume.pageCount == 0) {
    return MangaOcrDocumentMerge(
      document: result,
      resultPages: result.pageCount,
      matched: result.pageCount,
      stale: 0,
      dropped: 0,
      volumeChanged: false,
    );
  }
  final MangaPageSnapshotDiff diff = await sources.compareWithDisk();
  final MangaOcrAlignmentPlan plan = planMangaOcrAlignment(
    volumeUrls: volume.urls,
    resultUrls: result.urls,
    unchangedPageIds: diff.unchanged,
  );
  return MangaOcrDocumentMerge(
    document: MangaJsonDocument.build(
      // 目录变过 = 现在的页表里有没识别到的页：整卷署名留给补完的那一轮。
      ocr: diff.changed ? volume.ocr : result.ocr,
      pdfTextLayerVersion:
          result.pdfTextLayerVersion ?? volume.pdfTextLayerVersion,
      pages: <MangaJsonPage>[
        for (int i = 0; i < volume.pageCount; i++)
          switch (plan.resultIndex[i]) {
            final int recognized => result.rawPage(recognized),
            null => volume.rawPage(i),
          },
      ],
    ),
    resultPages: result.pageCount,
    matched: plan.matched,
    stale: plan.stale,
    dropped: plan.dropped,
    volumeChanged: diff.changed,
  );
}

/// [mergeMangaOcrResultDocument] 的结果，各项含义同 [MangaOcrVolumeMerge]。
final class MangaOcrDocumentMerge {
  const MangaOcrDocumentMerge({
    required this.document,
    required this.resultPages,
    required this.matched,
    required this.stale,
    required this.dropped,
    required this.volumeChanged,
  });

  final MangaJsonDocument document;

  /// 识别结果自己的页数。
  final int resultPages;
  final int matched;
  final int stale;
  final int dropped;
  final bool volumeChanged;
}
