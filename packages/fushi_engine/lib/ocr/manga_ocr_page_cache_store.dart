/// 漫画整卷 OCR 的逐页缓存：一卷一个引擎签名一个目录
/// （`<卷>/manga_ocr_out/_pages/<签名>/`），一页一个 JSON。
///
/// 所有引擎的逐页缓存都经 [MangaOcrPageCacheStore.open] 按引擎身份打开——整卷
/// 流水线（`MangaOcrVolumeRunner`）、重开书恢复、阅读器流式识别、服务端都不再各自
/// 认缓存格式。页身份统一是「页名 + 大小 + 修改时间」（[MangaOcrPageKey]）。
///
/// 磁盘格式有两种（[MangaOcrPageCacheFormat]），是冻结的持久化格式：
/// - 本地 ONNX：[MangaOcrFilePageCache]，按页名命名，存识别原始结果
///   （旧版缓存只补行几何就能升级要用到原始块）。
/// - Lens / 系统 OCR：[MangaOcrImagePageCache]，按页号命名，存 mokuro 页。
///
/// 合成一种属于改持久化格式，归第 3 批的单次迁移；在那之前格式差异只封装在本文件。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_core/fushi_core.dart' show ContractError;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_pipeline.dart' show OcrPageCache;
import 'package:fushi_engine/ocr/manga_ocr_text_join.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';

/// 单页缓存文件的大小上限（读写都校验）：防一份损坏 / 异常的缓存把内存撑爆。
const int kMangaOcrImagePageCacheMaxBytes = 32 * 1024 * 1024;

/// `<imageDirPath>/manga_ocr_out/_pages` 目录：各引擎签名的逐页缓存都在它下面，
/// 每个签名一个子目录（[mangaOcrPageCacheDirectory]）。逐页缓存路径只在这两处推导。
Directory mangaOcrPageCacheRoot(String imageDirPath) => Directory(
  p.join(imageDirPath, kMangaOcrOutDirName, kMangaOcrPagesCacheDirName),
);

/// `<imageDirPath>/manga_ocr_out/_pages/<signature>` 目录。
Directory mangaOcrPageCacheDirectory(String imageDirPath, String signature) =>
    Directory(p.join(mangaOcrPageCacheRoot(imageDirPath).path, signature));

/// 一页的缓存身份：页名 + 大小 + 修改时间（异步 stat，不在调用 isolate 上同步 IO）。
///
/// 修改时间是有意的廉价指纹：互联主机端按源文件时间落盘（BUG-4817），解压 / 复制
/// 会改时间的路径重新识别即可，不为每页每次探测都整页算哈希。
class MangaOcrPageKey {
  MangaOcrPageKey._(MangaOcrPageFile page, FileStat stat)
    : relativeUrl = page.relativeUrl,
      size = stat.size,
      modifiedMs = stat.modified.millisecondsSinceEpoch;

  static Future<MangaOcrPageKey> of(MangaOcrPageFile page) async =>
      MangaOcrPageKey._(page, await page.file.stat());

  /// [of] 的同步版，给后台 isolate 里一次认整卷的调用方。
  static MangaOcrPageKey ofSync(MangaOcrPageFile page) =>
      MangaOcrPageKey._(page, page.file.statSync());

  final String relativeUrl;
  final int size;
  final int modifiedMs;
}

/// 一个引擎签名下一卷的逐页缓存。[R] 是该格式存的结果类型。
sealed class MangaOcrPageCacheStore<R extends Object> {
  MangaOcrPageCacheStore({required this.directory, required this.pages});

  /// 按引擎身份打开 [directory] 下的逐页缓存。[pages] 是当前枚举的页表
  /// （下标 = 本卷页号）。只有走逐页流水线的引擎（[MangaOcrEngineId.runsPerPage]）
  /// 有逐页缓存。
  static MangaOcrPageCacheStore<Object> open(
    MangaOcrEngineId engine, {
    required Directory directory,
    required List<MangaOcrPageFile> pages,
  }) => switch (engine.pageCache) {
    MangaOcrPageCacheFormat.pageResultByName => MangaOcrFilePageCache(
      cacheDir: directory,
      pages: pages,
    ),
    MangaOcrPageCacheFormat.imageByIndex => MangaOcrImagePageCache(
      directory: directory,
      pages: pages,
    ),
    // 调用方契约：只给走逐页流水线的引擎开缓存（编程错误，不是运行期状态）。
    null => throw ContractError.value(
      engine,
      'engine',
      'engine has no per-page cache',
    ),
  };

  final Directory directory;

  /// 与当前枚举顺序对齐的页表（pageIndex → 页）。
  final List<MangaOcrPageFile> pages;

  /// 第 [pageIndex] 页的缓存结果；没有 / 页图变了 / 损坏都返回 null。
  Future<R?> read(int pageIndex);

  /// 跑 [compute] 识别第 [pageIndex] 页并落缓存（原子写），交回结果。
  ///
  /// 页图身份在 [compute] 读页图之前取：识别要几秒到几十秒，期间书目录可能被就地
  /// 换成新版本，识别完再取就把旧图的结果记成同名新图的缓存。先取的身份至多让这份
  /// 缓存不命中、那一页重认。缓存只有这一个写口，不接受「没有来源身份」的结果。
  Future<R> fill(int pageIndex, Future<R> Function() compute) async {
    if (!_inRange(pageIndex)) return compute();
    final MangaOcrPageKey source = await MangaOcrPageKey.of(pages[pageIndex]);
    final R result = await compute();
    await _write(pageIndex, result, source);
    return result;
  }

  /// 写第 [pageIndex] 页的结果（原子写），[source] = 识别的那张图的身份。
  Future<void> _write(int pageIndex, R result, MangaOcrPageKey source);

  /// 结果 → 这一页的 mokuro 页（manga.json 与 UI 热替换用的统一形态）。
  MokuroImage toImage(int pageIndex, R result);

  /// 第 [pageIndex] 页的缓存文件（不保证存在）。恢复按它的修改时间比新旧。
  File pageFile(int pageIndex);

  /// 一次整卷任务开跑前的准备（建目录；格式需要的话写目录级元数据）。
  Future<void> prepare() => directory.create(recursive: true);

  /// 第 [pageIndex] 页的 mokuro 页；没有缓存返回 null。
  Future<MokuroImage?> readImage(int pageIndex) async {
    final R? result = await read(pageIndex);
    return result == null ? null : toImage(pageIndex, result);
  }

  bool _inRange(int pageIndex) => pageIndex >= 0 && pageIndex < pages.length;
}

/// 页缓存文件名：相对 url 的 `/` 折叠成 `__`（一层子目录不会撞名，除非原名里
/// 本来就带 `__`——那种病态输入两页同名时后写覆盖，属可接受权衡）。
String ocrPageCacheFileName(String relativeUrl) =>
    '${relativeUrl.replaceAll('/', '__')}.json';

/// 本地 ONNX 的逐页缓存：`<cacheDir>/<页名>.json`，存 [OcrPageResult]。
/// 键按**页名**而非页号——目录内容变化（增删页）后页号漂移，页名缓存仍能命中。
///
/// 同时实现 [OcrPageCache]（流水线逐页断点缓存的接口）。
final class MangaOcrFilePageCache extends MangaOcrPageCacheStore<OcrPageResult>
    implements OcrPageCache {
  MangaOcrFilePageCache({required Directory cacheDir, required super.pages})
    : super(directory: cacheDir);

  @override
  File pageFile(int pageIndex) => File(
    p.join(directory.path, ocrPageCacheFileName(pages[pageIndex].relativeUrl)),
  );

  @override
  Future<OcrPageResult?> read(int pageIndex) async {
    if (!_inRange(pageIndex)) return null;
    try {
      // 不在锁外先 existsSync：那一下探测会让同一刻写这页的替换失败（BUG-5651）。
      final String? source = await readAtomicallyWrittenTextFileIfExists(
        pageFile(pageIndex),
      );
      if (source == null) return null;
      final Map<String, dynamic> json =
          jsonDecode(source) as Map<String, dynamic>;
      final MangaOcrPageKey key = await MangaOcrPageKey.of(pages[pageIndex]);
      if (json['source_path'] != key.relativeUrl ||
          json['source_size'] != key.size ||
          json['source_modified_ms'] != key.modifiedMs) {
        return null;
      }
      final Object? rawResult = json['result'];
      if (rawResult is! Map<String, dynamic>) return null;
      // 缓存里的 pageIndex 是写入时的页号；目录变化后以当前页号为准。
      final OcrPageResult parsed = OcrPageResult.fromJson(rawResult);
      return OcrPageResult(
        pageIndex: pageIndex,
        imageWidth: parsed.imageWidth,
        imageHeight: parsed.imageHeight,
        blocks: parsed.blocks,
      );
    } catch (_) {
      // 损坏缓存当 miss（该页重跑覆盖写）。
      return null;
    }
  }

  @override
  Future<void> _write(
    int pageIndex,
    OcrPageResult result,
    MangaOcrPageKey key,
  ) async {
    await directory.create(recursive: true);
    await writeTextFileAtomically(
      pageFile(pageIndex),
      jsonEncode(<String, Object?>{
        'source_path': key.relativeUrl,
        'source_size': key.size,
        'source_modified_ms': key.modifiedMs,
        'result': result.toJson(),
      }),
    );
  }

  @override
  MokuroImage toImage(int pageIndex, OcrPageResult result) =>
      mokuroImageFromOcrPage(result, url: pages[pageIndex].relativeUrl);
}

/// Lens / 系统 OCR 的逐页缓存：`<directory>/<6 位页号>.json`，存 mokuro 页；
/// 目录里另有一份 `manifest.json`（签名 + 页表指纹，冻结格式照写）。
final class MangaOcrImagePageCache extends MangaOcrPageCacheStore<MokuroImage> {
  MangaOcrImagePageCache({required super.directory, required super.pages});

  @override
  File pageFile(int pageIndex) => File(
    p.join(directory.path, '${pageIndex.toString().padLeft(6, '0')}.json'),
  );

  @override
  Future<void> prepare() async {
    await directory.create(recursive: true);
    final Map<String, Object?> manifest = <String, Object?>{
      'schema_version': 1,
      // 缓存目录名就是完整签名（前缀 + 语言），直接取目录名保证二者恒一致。
      'engine_signature': p.basename(directory.path),
      'pages': <Map<String, Object?>>[
        for (final MangaOcrPageFile page in pages)
          _fingerprintJson(await MangaOcrPageKey.of(page)),
      ],
    };
    await writeTextFileAtomically(
      File(p.join(directory.path, 'manifest.json')),
      jsonEncode(manifest),
    );
  }

  @override
  Future<MokuroImage?> read(int pageIndex) async {
    if (!_inRange(pageIndex)) return null;
    try {
      // 不存在、超过上限都由锁里那次打开判，不在锁外先 existsSync / length
      // （BUG-5651）。
      final String? source = await readAtomicallyWrittenTextFileIfExists(
        pageFile(pageIndex),
        maxBytes: kMangaOcrImagePageCacheMaxBytes,
      );
      if (source == null) return null;
      final Object? decoded = jsonDecode(source);
      if (decoded is! Map) return null;
      final MangaOcrPageKey key = await MangaOcrPageKey.of(pages[pageIndex]);
      if (!_sameFingerprint(decoded['fingerprint'], key)) return null;
      final Object? rawPage = decoded['page'];
      if (rawPage is! Map) return null;
      final MokuroPayload parsed = parseMangaJson(
        jsonEncode(<String, Object?>{
          'pages': <Object?>[rawPage],
        }),
      );
      if (parsed.images.length != 1) return null;
      final int geometryVersion = switch (decoded['geometry_version']) {
        final num value => value.round(),
        _ => 1,
      };
      return geometryVersion >= 2
          ? parsed.images.single
          : _migrateLegacyCachedLensPage(parsed.images.single);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> _write(
    int pageIndex,
    MokuroImage result,
    MangaOcrPageKey key,
  ) async {
    await directory.create(recursive: true);
    final Map<String, Object?> pageJson =
        (mangaPayloadToJson(
                      MokuroPayload(images: <MokuroImage>[result]),
                    )['pages']
                    as List<Object?>)
                .single
            as Map<String, Object?>;
    final String json = jsonEncode(<String, Object?>{
      'fingerprint': _fingerprintJson(key),
      'geometry_version': 3,
      'page': pageJson,
    });
    if (utf8.encode(json).length > kMangaOcrImagePageCacheMaxBytes) {
      throw const FormatException('OCR page cache entry too large');
    }
    await writeTextFileAtomically(pageFile(pageIndex), json);
  }

  @override
  MokuroImage toImage(int pageIndex, MokuroImage result) => result;

  static Map<String, Object?> _fingerprintJson(MangaOcrPageKey key) =>
      <String, Object?>{
        'path': key.relativeUrl,
        'size': key.size,
        'modified_ms': key.modifiedMs,
      };

  static bool _sameFingerprint(Object? raw, MangaOcrPageKey key) =>
      raw is Map &&
      raw['path'] == key.relativeUrl &&
      raw['size'] == key.size &&
      raw['modified_ms'] == key.modifiedMs;
}

// ── geometry_version 1 的 Lens 旧缓存：y 轴翻转 + 区域按行重组 ──

MokuroImage _migrateLegacyCachedLensPage(MokuroImage page) {
  final double pageHeight = page.size.height;
  final List<MokuroBlock> blocks = <MokuroBlock>[
    for (final MokuroBlock block in page.blocks)
      _normalizeCachedLensBlock(
        MokuroBlock(
          rectangle: _flipLegacyLensRect(block.rectangle, pageHeight),
          isVertical: block.isVertical,
          fontSize: block.fontSize,
          zIndex: block.zIndex,
          lines: block.lines,
          linesCoords: block.linesCoords,
          regions: block.regions
              ?.map(
                (MangaOcrTextRegion region) => MangaOcrTextRegion(
                  rectangle: _flipLegacyLensRect(region.rectangle, pageHeight),
                  utf16Start: region.utf16Start,
                  utf16End: region.utf16End,
                ),
              )
              .toList(),
        ),
      ),
  ];
  return MokuroImage(url: page.url, size: page.size, blocks: blocks);
}

MokuroRect _flipLegacyLensRect(MokuroRect rect, double pageHeight) =>
    MokuroRect.fromLTRB(
      rect.left,
      pageHeight - rect.bottom,
      rect.right,
      pageHeight - rect.top,
    );

MokuroBlock _normalizeCachedLensBlock(MokuroBlock block) {
  final List<MangaOcrTextRegion>? regions = block.regions;
  final String original = block.lines.join();
  if (regions == null || regions.length < 2 || original.isEmpty) {
    return block;
  }
  final List<_CachedLensPiece> pieces = <_CachedLensPiece>[];
  for (final MangaOcrTextRegion region in regions) {
    final int start = region.utf16Start.clamp(0, original.length);
    final int end = region.utf16End.clamp(start, original.length);
    if (end <= start) continue;
    pieces.add(
      _CachedLensPiece(
        text: original.substring(start, end),
        rectangle: region.rectangle,
        spaceBefore: start > 0 && original[start - 1].trim().isEmpty,
      ),
    );
  }
  if (pieces.length < 2) return block;

  final List<List<_CachedLensPiece>> groups = _groupCachedLensPieces(
    pieces,
    vertical: block.isVertical,
  );
  final List<_CachedLensPiece> ordered = <_CachedLensPiece>[
    for (final List<_CachedLensPiece> group in groups) ...group,
  ];
  final Map<_CachedLensPiece, List<_CachedLensPiece>> groupOf =
      <_CachedLensPiece, List<_CachedLensPiece>>{
        for (final List<_CachedLensPiece> group in groups)
          for (final _CachedLensPiece piece in group) piece: group,
      };
  final StringBuffer sentence = StringBuffer();
  final List<MangaOcrTextRegion> normalizedRegions = <MangaOcrTextRegion>[];
  int offset = 0;
  _CachedLensPiece? previous;
  for (final _CachedLensPiece piece in ordered) {
    // 反馈 vXYKPudf7U：区域不覆盖空白，按区域重拼会把词间空格全部丢掉（`BEENSOLONG`）。
    // 原文里紧挨在前面的空白照留；换到另一行（分组）时按拉丁文行界补空格。
    final _CachedLensPiece? before = previous;
    if (before != null &&
        (piece.spaceBefore ||
            (!identical(groupOf[before], groupOf[piece]) &&
                mangaOcrNeedsWordGap(before.text, piece.text)))) {
      sentence.write(' ');
      offset += 1;
    }
    previous = piece;
    final int end = offset + piece.text.length;
    sentence.write(piece.text);
    normalizedRegions.add(
      MangaOcrTextRegion(
        rectangle: piece.rectangle,
        utf16Start: offset,
        utf16End: end,
      ),
    );
    offset = end;
  }
  return MokuroBlock(
    rectangle: block.rectangle,
    isVertical: block.isVertical,
    fontSize: block.fontSize,
    zIndex: block.zIndex,
    lines: <String>[sentence.toString()],
    linesCoords: block.linesCoords,
    regions: normalizedRegions,
  );
}

List<List<_CachedLensPiece>> _groupCachedLensPieces(
  List<_CachedLensPiece> pieces, {
  required bool vertical,
}) {
  final List<_CachedLensPiece> remaining = List<_CachedLensPiece>.of(pieces)
    ..sort(
      vertical
          ? (_CachedLensPiece a, _CachedLensPiece b) =>
                b.rectangle.center.dx.compareTo(a.rectangle.center.dx)
          : (_CachedLensPiece a, _CachedLensPiece b) =>
                a.rectangle.center.dy.compareTo(b.rectangle.center.dy),
    );
  final List<List<_CachedLensPiece>> groups = <List<_CachedLensPiece>>[];
  for (final _CachedLensPiece piece in remaining) {
    List<_CachedLensPiece>? match;
    for (final List<_CachedLensPiece> group in groups) {
      final MokuroRect anchor = group.first.rectangle;
      final bool overlaps = vertical
          ? _axisOverlap(
                  anchor.left,
                  anchor.right,
                  piece.rectangle.left,
                  piece.rectangle.right,
                ) >
                math.min(anchor.width, piece.rectangle.width) * 0.35
          : _axisOverlap(
                  anchor.top,
                  anchor.bottom,
                  piece.rectangle.top,
                  piece.rectangle.bottom,
                ) >
                math.min(anchor.height, piece.rectangle.height) * 0.35;
      if (overlaps) {
        match = group;
        break;
      }
    }
    (match ?? (groups..add(<_CachedLensPiece>[])).last).add(piece);
  }
  groups.sort(
    vertical
        ? (List<_CachedLensPiece> a, List<_CachedLensPiece> b) =>
              b.first.rectangle.center.dx.compareTo(a.first.rectangle.center.dx)
        : (List<_CachedLensPiece> a, List<_CachedLensPiece> b) => a
              .first
              .rectangle
              .center
              .dy
              .compareTo(b.first.rectangle.center.dy),
  );
  for (final List<_CachedLensPiece> group in groups) {
    group.sort(
      vertical
          ? (_CachedLensPiece a, _CachedLensPiece b) =>
                a.rectangle.center.dy.compareTo(b.rectangle.center.dy)
          : (_CachedLensPiece a, _CachedLensPiece b) =>
                a.rectangle.center.dx.compareTo(b.rectangle.center.dx),
    );
  }
  return groups;
}

double _axisOverlap(double a0, double a1, double b0, double b1) =>
    math.max(0, math.min(a1, b1) - math.max(a0, b0));

class _CachedLensPiece {
  const _CachedLensPiece({
    required this.text,
    required this.rectangle,
    required this.spaceBefore,
  });

  final String text;
  final MokuroRect rectangle;

  /// 原文里这一段前面紧挨着空白（区域不覆盖空白，重拼时据此补回词间空格）。
  final bool spaceBefore;
}
