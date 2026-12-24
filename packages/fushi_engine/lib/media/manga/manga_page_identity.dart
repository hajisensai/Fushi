/// 漫画页的**身份**：整卷 OCR 任务与阅读器之间对页只认它，不认页号。
///
/// 两边的页表不是同一份：任务按 `enumerateMangaPages(书目录)` 自己枚举页图，阅读器
/// 用书的 `manga.json`。书目录里多一张不在页表里的图（封面、残留文件），任务的第 P
/// 张就是阅读器的第 P-1 页——拿裸页号互用，OCR 结果就挂到邻页上，点词查出别页的词、
/// 框也错位（反馈 -5BJ11GqOk）。页身份是「相对书目录的页图路径」，两边各自从自己
/// 的 url 算出来，同一张图恒得同一个值。
library;

import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// [url] → 页身份：相对书目录（整卷 OCR 的 `imageDirPath`，= `extractDir`）的正斜杠
/// 路径，恒以 `images/` 开头。
///
/// 同时吃两种 url：阅读器页表（`manga.json`）的存量写法——本仓导入器写的
/// `images/foo.jpg`、旧版 `.mokuro` 的裸 `foo.jpg`（阅读器按 `<书目录>/images` 解析，
/// 见 [MangaStorage.pageRelativePath]）；以及 OCR 任务的 `relativeUrl`（相对书目录，
/// 页图都在 `images/` 下）。口径与阅读器解析页图的方式一致：同一个 url，阅读器显示
/// 的是哪张图，身份就指向哪张图。
String mangaPageId(String url) =>
    '${MangaStorage.kImagesDirName}/'
    '${MangaStorage.pageRelativePath(normalizeMangaUrl(url))}';

/// [pageId] 在 [pageUrls]（某一方的页表，按页序）里的下标；不在表里为 null。
int? mangaPageIndexOf(Iterable<String> pageUrls, String pageId) {
  int index = 0;
  for (final String url in pageUrls) {
    if (mangaPageId(url) == pageId) return index;
    index++;
  }
  return null;
}

/// 把整卷 OCR 结果 [result] 按页身份对到卷的页表 [volume] 上（[alignMangaOcrResult]
/// 的产物）。
class MangaOcrAlignment {
  const MangaOcrAlignment({
    required this.payload,
    required this.matched,
    required this.stale,
    required this.dropped,
  });

  /// 页表、页序与 [volume] 完全相同的整卷结果。
  final MokuroPayload payload;

  /// 拿到了 OCR 结果的卷页数。
  final int matched;

  /// 页名对得上、但图在识别期间换过的页数（文字框是旧图的），已作废。
  final int stale;

  /// 结果里不属于卷页表的页数（书目录里的多余图），已丢弃。
  final int dropped;
}

/// 按页身份把 [result] 并进卷的页表 [volume]：页表与页序以 [volume] 为准（任务多
/// 识别的图不进页表），对上的页换成 [result] 的那一页，对不上的页保持 [volume] 原样。
/// [unchangedPageIds] = 图还是识别时那一张的页（`MangaPageSnapshot`）：文件名相同只
/// 说明是同一个位置，图换过的页保持 [volume] 原样，不收旧图的文字框。
///
/// OCR 元数据取 [result] 的，PDF 文字层版本取两者中非空的那个（文字层块本身由写盘
/// 时的 `preservePdfTextLayer` 按 url 并回）。
///
/// 一页都对不上（结果与这卷不是同一批页图）时抛 [StateError]：照旧整份替换会把
/// 别的页表写进这卷，而静默丢掉整卷结果又会让任务报「完成」却什么都没识别。
MangaOcrAlignment alignMangaOcrResult({
  required MokuroPayload volume,
  required MokuroPayload result,
  required Set<String> unchangedPageIds,
}) {
  final MangaOcrAlignmentPlan plan = planMangaOcrAlignment(
    volumeUrls: <String>[
      for (final MokuroImage page in volume.images) page.url,
    ],
    resultUrls: <String>[
      for (final MokuroImage page in result.images) page.url,
    ],
    unchangedPageIds: unchangedPageIds,
  );
  return MangaOcrAlignment(
    payload: MokuroPayload(
      images: <MokuroImage>[
        for (int i = 0; i < volume.images.length; i++)
          switch (plan.resultIndex[i]) {
            final int recognized => result.images[recognized],
            null => volume.images[i],
          },
      ],
      ocr: result.ocr,
      pdfTextLayerVersion:
          result.pdfTextLayerVersion ?? volume.pdfTextLayerVersion,
    ),
    matched: plan.matched,
    stale: plan.stale,
    dropped: plan.dropped,
  );
}

/// [alignMangaOcrResult] 只看 url 就能定下来的部分：`resultIndex[i]` = 卷的第 i 页该
/// 换成结果的哪一页，null = 保持卷里原样。计数含义见 [MangaOcrAlignment]。
typedef MangaOcrAlignmentPlan = ({
  List<int?> resultIndex,
  int matched,
  int stale,
  int dropped,
});

/// 对页规则的唯一实现（规则见 [alignMangaOcrResult]）：两边只给页 url，按对象图还是按
/// 文件字节搬页由调用方定。
MangaOcrAlignmentPlan planMangaOcrAlignment({
  required List<String> volumeUrls,
  required List<String> resultUrls,
  required Set<String> unchangedPageIds,
}) {
  final Map<String, int> byId = <String, int>{};
  for (int i = 0; i < resultUrls.length; i++) {
    byId.putIfAbsent(mangaPageId(resultUrls[i]), () => i);
  }
  int matched = 0;
  int stale = 0;
  final Set<String> used = <String>{};
  final List<int?> resultIndex = List<int?>.filled(volumeUrls.length, null);
  for (int i = 0; i < volumeUrls.length; i++) {
    final String id = mangaPageId(volumeUrls[i]);
    final int? recognized = byId[id];
    if (recognized == null) continue;
    used.add(id);
    if (!unchangedPageIds.contains(id)) {
      stale++;
      continue;
    }
    matched++;
    resultIndex[i] = recognized;
  }
  if (used.isEmpty && resultUrls.isNotEmpty && volumeUrls.isNotEmpty) {
    throw StateError(
      'OCR result pages do not match the volume page table '
      '(${resultUrls.length} result pages, '
      '${volumeUrls.length} volume pages)',
    );
  }
  return (
    resultIndex: resultIndex,
    matched: matched,
    stale: stale,
    dropped: byId.length - used.length,
  );
}
