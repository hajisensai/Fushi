/// 漫画整卷 OCR 的目录任务核心：枚举页图（自然序、含一层子目录）→
/// [MangaOcrPipeline]（检测→排序→识别，逐页断点缓存落盘）→
/// 组 [MokuroPayload] 写 `<目录>/manga_ocr_out/manga.json`。
///
/// 本层与 isolate / 平台无关：检测器/识别器经窄接口注入，测试用 fake 直接
/// 在进程内跑；生产由 `manga_ocr_service_impl.dart` 包在后台 isolate 里调用。
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/media/media_extensions.dart';
import 'package:fushi_engine/media/system_junk_entries.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_cache_store.dart';
import 'package:fushi_engine/ocr/manga_ocr_pipeline.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart'
    show mangaOcrFocusIndex;
import 'package:fushi_engine/ocr/manga_ocr_volume_runner.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';

/// OCR 产物目录名（在被扫描目录内，枚举时必须排除自己）。
const String kMangaOcrOutDirName = 'manga_ocr_out';

/// 逐页断点缓存子目录名（`manga_ocr_out/_pages/`）。
const String kMangaOcrPagesCacheDirName = '_pages';

/// Separates local ONNX cache entries from network/CLI engines.
// v2 bakes EXIF orientation before detection. v1 coordinates were measured
// against the encoded pixel matrix while Chromium displayed the oriented page,
// so portrait pages with orientation metadata had a shifted lookup layer.
//
// v3 matches manga-ocr's antialiased grayscale resize.
// v4 retains nested regions through recognition and only removes text-confirmed
// horizontal duplicates. Invalidate v3 caches that may have lost small body text.
// v5 adds per-line geometry (`lines` split per column/row + `lineBoxes` →
// mokuro `lines_coords`) so the reader overlay maps a tap to the right column
// instead of spreading the whole block text over the block (BUG-2813). The
// recognised text is unchanged, so v4 caches of the same model are upgraded by
// re-laying out only (see [kMangaOcrRelayoutRevisions]).
// v6 re-reads text: side-by-side slanted columns are no longer merged into one
// (the per-column CTC lost a whole column), and weak detector candidates the
// detector scored below its threshold (sparse decorative titles) are re-checked
// by the line detector + recogniser and added back. Text changes, so v5 caches
// are not reused.
// v7: a detector box that geometrically holds two or more recognised blocks is
// dropped in favour of those leaves (a page-tall frame over a profile page);
// fragments of one row/column are no longer merged across a gap wider than
// [kOcrFragmentMaxGapRatio] line thicknesses (two side-by-side text columns at
// the same height became one cross-column line); and per-line CTC recognisers
// keep token positions as per-character hit boxes (`glyphBoxes` → manga.json
// `regions`) instead of the overlay spreading characters evenly over the line.
// Output changes, so v6 caches are not reused.
// v8: the per-column CTC recogniser no longer drops short body columns as ruby
// (ink width + gap to the neighbour re-check the box-geometry verdict), re-runs
// line detection on a horizontally stretched crop when a tall block votes
// horizontal (loosely set vertical text was read row by row), and splits a
// detected box that spans the heads of several columns instead of chaining
// them into one. Text changes, so v7 caches are not reused.
// 这只是**算法/坐标口径基线**，不代表模型身份：实际落盘的目录名要再接一段已安装模型
// 的内容指纹（`manga_ocr_model_fingerprint.dart`），否则上游换模型后旧缓存被静默
// 复用（BUG-1173）。
const String kMangaOcrPipelineRevision = 'v8-ink-ruby-stretch-orientation';
const String kLocalMangaOcrEngineSignature =
    '$kLocalOnnxSignaturePrefix$kMangaOcrPipelineRevision';

/// 整块识别（manga-ocr）文本与当前版本逐字相同、只缺行几何的旧版本：同一模型指纹
/// 下，这些版本的逐页缓存经 `LineLayoutOcrRecognizer.layoutRecognized` 升级，不必
/// 整卷重新识别。升级出的页与新识别同口径：整块读的块沿用缓存文本补行几何；横排走
/// PP 逐行识别的块（v6/v7 改过读哪几行、v7 起带逐字命中格）就地重读这一块；整页
/// 再走同一套容器块让位 / 包含去重收尾。v4 写在 v6 补检之前，但补检只在逐列 CTC
/// 模式开（那类模型没有 v4 缓存），整块 manga-ocr 模式的新识别同样不补检。
const List<String> kMangaOcrRelayoutRevisions = <String>[
  'v4-antialias-text-dedup',
];

/// 由当前引擎签名推出「只补几何即可升级」的旧签名（同一模型指纹后缀）。
///
/// 签名形如 `local-onnx-<revision>[-<模型指纹>]`（见
/// `resolveLocalMangaOcrEngineSignature`）；不是当前版本的本地签名就返回空。
List<String> relayoutableMangaOcrEngineSignatures(String engineSignature) {
  const String current = kLocalMangaOcrEngineSignature;
  if (!engineSignature.startsWith(current)) return const <String>[];
  final String suffix = engineSignature.substring(current.length);
  if (suffix.isNotEmpty && !suffix.startsWith('-')) return const <String>[];
  return <String>[
    for (final String revision in kMangaOcrRelayoutRevisions)
      '$kLocalOnnxSignaturePrefix$revision$suffix',
  ];
}

/// manga.json 的 OCR 元数据是否是「只缺行几何」的本地旧版结果——只看元数据，
/// 所以只是**候选**；能不能由当前本地模型原地升级见 [isMangaOcrRelayoutPending]。
bool isMangaOcrRelayoutCandidate(MangaOcrMetadata? ocr) {
  if (ocr == null || ocr.engine != MangaOcrEngineId.localOnnx.wireName) {
    return false;
  }
  final String signature = ocr.engineSignature;
  for (final String revision in kMangaOcrRelayoutRevisions) {
    final String prefix = '$kLocalOnnxSignaturePrefix$revision';
    if (signature == prefix || signature.startsWith('$prefix-')) return true;
  }
  return false;
}

/// [ocr] 能否由当前本地整卷任务（缓存签名 [localEngineSignature]）原地只补行几何。
///
/// 阅读器据此对已识别的本地卷自动排一次整卷任务：任务里逐页只补几何
/// （[relayoutableMangaOcrEngineSignatures]），文字不重认（BUG-2813）。只看元数据
/// 会误判：用户选的是另一个本地模型，或模型文件换过（指纹后缀不同）时，当前签名推
/// 不出这份旧缓存，排下去的任务找不到可复用的逐页缓存，就成了一次静默的整卷重认。
bool isMangaOcrRelayoutPending(
  MangaOcrMetadata? ocr, {
  required String? localEngineSignature,
}) {
  if (!isMangaOcrRelayoutCandidate(ocr) || localEngineSignature == null) {
    return false;
  }
  return relayoutableMangaOcrEngineSignatures(
    localEngineSignature,
  ).contains(ocr!.engineSignature);
}

/// 产物文件名（`manga_ocr_out/manga.json`）。
const String kMangaOcrOutputFileName = 'manga.json';

/// 页图扩展名白名单（小写比较）＝漫画页图共享表 [kMangaPageImageExtensions]，与漫画
/// 导入的 `kMangaImageExtensions`（manga_importer.dart）同源对齐。
///
/// BUG-1121：此前这里手写整表、比导入白名单少 `.bmp` / `.gif`——导入能收的
/// bmp 漫画整卷 OCR 时 bmp 页被静默跳过、产物 manga.json 缺页无任何提示。
/// 解码端非瓶颈：[decodeMangaPageFile] 走原生解码（内容嗅探），表内格式（含 AVIF）
/// 都认。
const Set<String> kMangaOcrImageExtensions = kMangaPageImageExtensions;

/// 一张待 OCR 的页图：磁盘文件 + manga.json 用的正斜杠相对 url。
class MangaOcrPageFile {
  const MangaOcrPageFile({required this.file, required this.relativeUrl});

  final File file;

  /// 相对被扫描目录的正斜杠路径（`p001.jpg` / `vol1/p001.jpg`）。
  final String relativeUrl;
}

/// 自然序比较：数字段按数值比、其余按（不区分大小写的）字典序，
/// 让 `p2.jpg < p10.jpg`（纯字典序会排反）。
int naturalCompare(String a, String b) {
  final String la = a.toLowerCase();
  final String lb = b.toLowerCase();
  int i = 0;
  int j = 0;
  while (i < la.length && j < lb.length) {
    final int ca = la.codeUnitAt(i);
    final int cb = lb.codeUnitAt(j);
    final bool da = _isDigit(ca);
    final bool db = _isDigit(cb);
    if (da && db) {
      // 各自吃完整个数字段，按数值比较（等值时短的在前，保持稳定）。
      final int si = i;
      final int sj = j;
      while (i < la.length && _isDigit(la.codeUnitAt(i))) {
        i++;
      }
      while (j < lb.length && _isDigit(lb.codeUnitAt(j))) {
        j++;
      }
      final String na = la.substring(si, i).replaceFirst(RegExp('^0+'), '');
      final String nb = lb.substring(sj, j).replaceFirst(RegExp('^0+'), '');
      if (na.length != nb.length) {
        return na.length - nb.length;
      }
      final int cmp = na.compareTo(nb);
      if (cmp != 0) {
        return cmp;
      }
      // 数值相等（如 001 vs 1）：位数少的在前，保证全序稳定。
      if ((i - si) != (j - sj)) {
        return (i - si) - (j - sj);
      }
    } else {
      if (ca != cb) {
        return ca - cb;
      }
      i++;
      j++;
    }
  }
  return (la.length - i) - (lb.length - j);
}

bool _isDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

/// 页图目录树的最大下钻层数（root 自身算第 0 层）。够覆盖真实布局
/// （书目录 `images/<源子目录>/页.jpg` 已经是第 2 层），又不至于在用户误选
/// 整个磁盘根时把目录树走穿。
const int kMangaPageScanMaxDepth = 6;

/// 枚举 [root] 下的页图：递归下钻到 [kMangaPageScanMaxDepth] 层，排除
/// [kMangaOcrOutDirName] 产物目录、系统 / 垃圾目录（`@eaDir`、`__MACOSX`、回收站…，
/// [isSystemJunkDirectoryName]）与 `._` AppleDouble 文件，按相对路径自然序排序。
///
/// 旧实现只认「顶层文件 + 一层子目录内的文件」。已入库漫画的书目录是
/// `manga.json` + `images/<destRel>`，而 destRel **保留源子目录结构**：
/// mokuro.moe 的卷 CBZ 顶层带一个 `<卷名>/` 目录，页图因此落在
/// `images/<卷名>/001.jpg`（第 2 层子目录），旧枚举一页也扫不到——OCR 向导
/// 报「此文件夹中没有找到图片」，引擎跑起来也是 no pages。页图深度取决于源
/// 压缩包怎么打的，不是常数，扫描就不该把它当常数。
List<MangaOcrPageFile> enumerateMangaPages(Directory root) {
  final List<MangaOcrPageFile> pages = <MangaOcrPageFile>[];
  void addFile(File file) {
    final String ext = p.extension(file.path).toLowerCase();
    if (!kMangaOcrImageExtensions.contains(ext)) {
      return;
    }
    if (isAppleDoubleFileName(p.basename(file.path))) return;
    final String relative = p.relative(file.path, from: root.path);
    pages.add(
      MangaOcrPageFile(file: file, relativeUrl: normalizeMangaUrl(relative)),
    );
  }

  void walk(Directory dir, int depth) {
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      // 无权限/瞬时 IO：跳过该目录，不让整卷枚举失败。
      return;
    }
    for (final FileSystemEntity entity in entries) {
      if (entity is File) {
        addFile(entity);
      } else if (entity is Directory && depth < kMangaPageScanMaxDepth) {
        final String name = p.basename(entity.path);
        if (name == kMangaOcrOutDirName || isSystemJunkDirectoryName(name)) {
          continue;
        }
        walk(entity, depth + 1);
      }
    }
  }

  walk(root, 0);
  pages.sort(
    (MangaOcrPageFile a, MangaOcrPageFile b) =>
        naturalCompare(a.relativeUrl, b.relativeUrl),
  );
  return pages;
}

/// 估算 mokuro `font_size`（像素）：`sqrt(框面积 / 字符数)`——把框视为
/// 字符网格的经典估计，横竖排通用。无字符或零面积返回 0（覆盖层渲染端已有
/// 非零兜底，ERRATA M1）。
double estimateMangaFontSize(OcrBlock block) {
  final int charCount = block.lines.fold<int>(
    0,
    (int acc, String line) => acc + line.length,
  );
  if (charCount <= 0 || block.box.area <= 0) {
    return 0;
  }
  return math.sqrt(block.box.area / charCount);
}

/// 行框 → mokuro `lines_coords`（每行一个顺时针四点多边形，页面像素坐标）。
///
/// [tilt] ≠ 0 时每个轴对齐外接框还原成按该角度旋转、内接于框的矩形
/// （[mangaTiltedLineQuad]），覆盖层据此沿斜行切逐字命中格。
List<List<List<double>>>? _linesCoords(List<OcrRect>? lineBoxes, double tilt) {
  if (lineBoxes == null) return null;
  return <List<List<double>>>[
    for (final OcrRect r in lineBoxes) mangaTiltedLineQuad(r, tilt),
  ];
}

/// 识别器给的逐字命中格 → manga.json `regions`（区间按块文本、页面坐标）。
///
/// 只在行是正立的（[OcrBlock.lineTilt] == 0）时写：字格是轴对齐框，斜行上
/// 覆盖层按 `lines_coords` 的倾角沿斜线切字格更贴字。没有字格时返回 null，
/// 覆盖层按行均分（`mangaEffectiveTextRegions`）。
List<MangaOcrTextRegion>? _textRegions(OcrBlock block) {
  final List<OcrGlyphBox>? glyphs = block.glyphBoxes;
  if (glyphs == null || glyphs.isEmpty || block.lineBoxes == null) return null;
  if (block.lineTilt != 0) return null;
  return <MangaOcrTextRegion>[
    for (final OcrGlyphBox glyph in glyphs)
      MangaOcrTextRegion(
        rectangle: MokuroRect.fromLTRB(
          glyph.rect.left,
          glyph.rect.top,
          glyph.rect.right,
          glyph.rect.bottom,
        ),
        utf16Start: glyph.start,
        utf16End: glyph.end,
      ),
  ];
}

/// 把逐页 OCR 结果组装成 [MokuroPayload]（url = 原图相对路径，尺寸取自解码
/// 时记录的像素值，块按阅读顺序赋 zIndex）。[pages] 与 [results] 必须等长且
/// 按页序对齐。
MokuroPayload buildMangaPayloadFromResults(
  List<MangaOcrPageFile> pages,
  List<OcrPageResult> results,
) {
  assert(pages.length == results.length);
  return MokuroPayload(
    images: <MokuroImage>[
      for (int i = 0; i < pages.length && i < results.length; i++)
        mokuroImageFromOcrPage(results[i], url: pages[i].relativeUrl),
    ],
  );
}

/// 一页 OCR 结果 → [MokuroImage]（[url] 写进结果，尺寸取自识别时的像素值，块按阅读
/// 顺序赋 zIndex）。[buildMangaPayloadFromResults] 逐页用它；不落盘的内存页（视频暂停
/// OCR 的播放器截帧）直接用它。
MokuroImage mokuroImageFromOcrPage(
  OcrPageResult result, {
  required String url,
}) {
  final List<MokuroBlock> blocks = <MokuroBlock>[];
  for (int b = 0; b < result.blocks.length; b++) {
    final OcrBlock block = result.blocks[b];
    blocks.add(
      MokuroBlock(
        rectangle: MokuroRect.fromLTRB(
          block.box.left,
          block.box.top,
          block.box.right,
          block.box.bottom,
        ),
        // Re-evaluate cached local blocks so pages produced by the older,
        // overly strict 1.5 ratio threshold gain queryable vertical regions
        // without rerunning OCR. Blocks with line geometry already carry the
        // orientation their lines were laid out in (BUG-2813): overriding it
        // would spread each row's characters down the row.
        isVertical: block.lineBoxes != null
            ? block.vertical
            : block.vertical || isVerticalBlock(block.box),
        fontSize: estimateMangaFontSize(block),
        zIndex: b,
        lines: block.lines,
        linesCoords: _linesCoords(block.lineBoxes, block.lineTilt),
        regions: _textRegions(block),
        confidence: block.confidence,
      ),
    );
  }
  return MokuroImage(
    url: url,
    size: MokuroSize(
      result.imageWidth.toDouble(),
      result.imageHeight.toDouble(),
    ),
    blocks: blocks,
  );
}

/// 默认页解码：读文件字节 + 原生解码（[decodeImageNative]，自动识别格式）。
///
/// 浏览器渲染页图时按 EXIF 方向转正，OCR 必须在同一个转正后的像素系里，否则百分比覆盖层
/// 与点击位置会相对可见页面旋转 / 平移；原生解码默认就转正。
Future<img.Image> decodeMangaPageFile(File file) async {
  final img.Image? decoded = decodeImageNative(await file.readAsBytes());
  if (decoded == null) {
    throw StateError('failed to decode image: ${file.path}');
  }
  return decoded;
}

/// 跑整卷目录任务，返回产出的 `manga.json` 绝对路径。
///
/// - 整卷编排（页表、逐页缓存、产物与署名）走 [MangaOcrVolume]；逐页断点缓存落
///   `<imageDirPath>/manga_ocr_out/_pages/<签名>/<页名>.json`
///   （[MangaOcrFilePageCache]），重跑只补缺页。
/// - [cancelToken] 置位后在页/块边界抛 [OcrCancelledException]；已完成页
///   缓存保留。
/// - [onProgress] 逐页回调（含缓存命中页），带该页真实页号。
/// - [startPage] 处理起点（页号，按 [enumerateMangaPages] 的自然序）：从它起向后、
///   再绕回开头（[mangaOcrPageOrder]）。产物 manga.json 内容与页序与起点无关。
/// - [decodePage] 可注入（测试免真图解码）。
/// - [takeFocus] 运行中改道（读者翻页，语义见 `MangaOcrPipeline.processBook`）：
///   给的是读者那页的**页身份**（`mangaPageId`），在本任务的页表里按身份找下标——
///   阅读器页号与本任务的枚举页号不是一回事（反馈 -5BJ11GqOk）。
/// - [engineSignature] 逐页缓存子目录名 + 产物元数据里的引擎签名。**必须**由调用
///   方按已安装模型解析（见 `manga_ocr_model_fingerprint.dart`）：这里不给默认值，
///   免得新调用方漏传一个手维护常量又把不同模型的结果混进同一卷（BUG-1173）。
Future<String> runMangaOcrFolderJob({
  required String imageDirPath,
  required OcrDetector detector,
  required OcrRecognizer recognizer,
  required String engineSignature,
  OcrPageTextSweeper? sweeper,
  int startPage = 0,
  OcrCancelToken? cancelToken,
  OcrProgressCallback? onProgress,
  Future<img.Image> Function(File file)? decodePage,
  String? Function()? takeFocus,
}) async {
  final ({MangaOcrVolume volume, List<OcrPageResult> results}) run =
      await _runMangaOcrPages(
        imageDirPath: imageDirPath,
        detector: detector,
        recognizer: recognizer,
        engineSignature: engineSignature,
        sweeper: sweeper,
        startPage: startPage,
        cancelToken: cancelToken,
        onProgress: onProgress,
        decodePage: decodePage,
        takeFocus: takeFocus,
      );
  final MangaOcrPageCacheStore<Object> store = run.volume.store;
  return run.volume.writeResult(<MokuroImage>[
    for (int i = 0; i < run.results.length; i++)
      store.toImage(i, run.results[i]),
  ]);
}

/// 识别单页 [relativeUrl]（相对 [imageDirPath] 的正斜杠路径）进逐页缓存，返回该页
/// 结果；已有有效缓存直接命中、不跑推理。只填逐页缓存，绝不写整卷产物
/// （阅读器「边看边 OCR」、服务端指定页重认）。
///
/// 只交回结果、不交回缓存目录：缓存的读写与作废只归 [MangaOcrVolume]，宿主拿不到
/// 可以手动删的路径。[relativeUrl] 不在本卷页表里（含越出图片目录的路径）时抛
/// [ArgumentError]。其余参数语义同 [runMangaOcrFolderJob]。
Future<OcrPageResult> runMangaOcrPageJob({
  required String imageDirPath,
  required String relativeUrl,
  required OcrDetector detector,
  required OcrRecognizer recognizer,
  required String engineSignature,
  OcrPageTextSweeper? sweeper,
  OcrCancelToken? cancelToken,
  Future<img.Image> Function(File file)? decodePage,
}) async {
  final ({MangaOcrVolume volume, List<OcrPageResult> results}) run =
      await _runMangaOcrPages(
        imageDirPath: imageDirPath,
        detector: detector,
        recognizer: recognizer,
        engineSignature: engineSignature,
        sweeper: sweeper,
        relativeUrl: relativeUrl,
        cancelToken: cancelToken,
        decodePage: decodePage,
      );
  return run.results.single;
}

/// [runMangaOcrFolderJob] / [runMangaOcrPageJob] 共用的逐页循环：[relativeUrl] 为空
/// 跑整卷页表，否则只跑这一页（页表子集，不写产物）。
Future<({MangaOcrVolume volume, List<OcrPageResult> results})>
_runMangaOcrPages({
  required String imageDirPath,
  required OcrDetector detector,
  required OcrRecognizer recognizer,
  required String engineSignature,
  OcrPageTextSweeper? sweeper,
  String? relativeUrl,
  int startPage = 0,
  OcrCancelToken? cancelToken,
  OcrProgressCallback? onProgress,
  Future<img.Image> Function(File file)? decodePage,
  String? Function()? takeFocus,
}) async {
  final Directory root = Directory(imageDirPath);
  if (!root.existsSync()) {
    throw ArgumentError('image directory does not exist: $imageDirPath');
  }
  final List<MangaOcrPageFile> allPages = enumerateMangaPages(root);
  final String? requested = relativeUrl == null
      ? null
      : normalizeMangaUrl(relativeUrl);
  final List<MangaOcrPageFile> pages = requested == null
      ? allPages
      : allPages
            .where((MangaOcrPageFile page) => page.relativeUrl == requested)
            .toList();
  if (requested != null && pages.length != 1) {
    throw ArgumentError(
      'Requested OCR page is outside the managed image directory',
    );
  }
  if (pages.isEmpty) {
    throw StateError('no images found in $imageDirPath');
  }

  final MangaOcrVolume volume = MangaOcrVolume.open(
    engine: MangaOcrEngineId.localOnnx,
    imageDirPath: imageDirPath,
    engineSignature: engineSignature,
    pages: pages,
  );
  final MangaOcrPageCacheStore<Object> store = volume.store;
  if (store is! MangaOcrFilePageCache) {
    throw StateError('local OCR cache must store raw page results');
  }
  await store.prepare();
  // 同一模型、只缺行几何的旧版缓存（BUG-2813）：缺页时只补几何，不重新识别。
  final List<OcrPageCache> legacyCaches = <OcrPageCache>[
    for (final String legacy in volume.relatedSignatures)
      if (mangaOcrPageCacheDirectory(imageDirPath, legacy).existsSync())
        MangaOcrFilePageCache(
          cacheDir: mangaOcrPageCacheDirectory(imageDirPath, legacy),
          pages: pages,
        ),
  ];
  final MangaOcrPipeline pipeline = MangaOcrPipeline(
    detector: detector,
    recognizer: recognizer,
    cache: store,
    sweeper: sweeper,
  );
  final Future<img.Image> Function(File file) decode =
      decodePage ?? decodeMangaPageFile;
  final List<OcrPageResult> results = await pipeline.processBook(
    pageCount: pages.length,
    loadPage: (int pageIndex) => decode(pages[pageIndex].file),
    startPage: startPage,
    cancelToken: cancelToken,
    onProgress: onProgress,
    legacyCaches: legacyCaches,
    takeFocus: takeFocus == null
        ? null
        : () => mangaOcrFocusIndex(pages, takeFocus()),
  );
  return (volume: volume, results: results);
}
