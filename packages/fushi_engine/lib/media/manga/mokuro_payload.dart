import 'dart:convert';

import 'package:fushi_core/fushi_core.dart' show parseUntrusted;
import 'package:fushi_engine/media/manga/mokuro_geometry.dart';

export 'package:fushi_engine/media/manga/mokuro_geometry.dart';

/// Parameters that define a series of images and metadata about each image.
///
/// This is the in-memory shape shared by both producers of manga OCR data
/// (`.mokuro` file import and the app's own OCR engine) and the single source
/// of truth the reader overlay renders from. Both [parseMokuro] (raw
/// `.mokuro` JSON) and [parseMangaJson] (the internal `manga.json` format)
/// produce this type; [mangaPayloadToJson] serialises it back to `manga.json`.
class MokuroPayload {
  /// Initialise this object.
  const MokuroPayload({
    required this.images,
    this.ocr,
    this.pdfTextLayerVersion,
  });

  /// All images in sequential order.
  final List<MokuroImage> images;

  /// Optional producer metadata. Older manga.json files omit it.
  final MangaOcrMetadata? ocr;

  /// 这卷的页图来自 PDF，且已按这个版本的规则从 PDF 文字层提取过文字块
  /// （`manga_pdf_text_layer.dart`）。null = 没提取过（不是 PDF 来的卷，或旧卷）。
  /// 提取过但一页文字都没有（纯扫描 PDF）也会记版本，避免每次开书重提。
  final int? pdfTextLayerVersion;

  @override
  String toString() {
    return '$runtimeType(images: '
        '[${images.map((MokuroImage e) => e.toString()).join(', ')}])';
  }
}

class MangaOcrMetadata {
  const MangaOcrMetadata({
    required this.engine,
    required this.engineSignature,
    required this.schemaVersion,
    this.completedAt,
  });

  final String engine;
  final String engineSignature;
  final int schemaVersion;

  /// 这份整卷结果正式落盘（引擎整卷跑完、组装出 payload）的时刻。
  ///
  /// 重开书恢复逐页缓存时的判据：只回填与本卷同引擎、或比这一刻更新的缓存，
  /// 别的引擎更早留下的逐页结果不得填进整卷判为无字的页
  /// （`recoverCachedMangaOcr`）。manga.json 之后的读-改-写（大模型重读、PDF
  /// 文字层回填等）原样带着它，所以它不随文件 mtime 漂移。旧 manga.json 与
  /// `.mokuro` 导入没有这个字段（null）。
  final DateTime? completedAt;
}

/// Contains all information needed to render an image, including any text
/// coordinate information and the display image itself.
class MokuroImage {
  /// Initialise this object.
  const MokuroImage({
    required this.url,
    required this.size,
    required this.blocks,
  });

  /// The image file pertaining to this image.
  ///
  /// Always a forward-slash relative URL that preserves the source's
  /// sub-directory structure (e.g. `vol1/p001.jpg`), so two identically named
  /// pages under different sub-directories never collide (see design §5).
  final String url;

  /// Dimensions of the image (pixels, as reported by the OCR producer — never
  /// decoded from the image file).
  final MokuroSize size;

  /// The blocks of text for this image.
  final List<MokuroBlock> blocks;

  @override
  String toString() {
    return '$runtimeType(url: $url, size: $size, blocks: '
        '[${blocks.map((MokuroBlock e) => e.toString()).join(', ')}])';
  }
}

/// Coordinate information for a single group of text that can have multiple
/// lines.
class MokuroBlock {
  /// Initialise this object.
  const MokuroBlock({
    required this.rectangle,
    required this.isVertical,
    required this.fontSize,
    required this.zIndex,
    required this.lines,
    this.linesCoords,
    this.regions,
    this.confidence,
    this.aiRecognized = false,
    this.pdfTextLayer = false,
  });

  /// Coordinates for this block (the `box` = `[x1, y1, x2, y2]`).
  final MokuroRect rectangle;

  /// Whether or not the text for this block should be rendered as vertical
  /// text.
  final bool isVertical;

  /// The font size that this block should be rendered with.
  final double fontSize;

  /// The z-index of this block, to allow prioritising which block should
  /// come first in a stack.
  final int zIndex;

  /// The individual lines to be rendered.
  final List<String> lines;

  /// Optional per-line polygon coordinates (`lines_coords`), when the producer
  /// provides them. Each line is a list of `[x, y]` points. mokuro emits these
  /// via ctd; local OCR writes one clockwise quad per line (rotated by the
  /// block's tilt for slanted text). Preserved verbatim through parse →
  /// serialise round-trips. The overlay lays character hit cells out along
  /// each line: 4-point rectangles keep their rotation
  /// ([mokuroOrientedRectFromQuad]), other polygons use their bounding box.
  final List<List<List<double>>>? linesCoords;

  /// Optional character-level hit regions.
  ///
  /// Google Lens only exposes line geometry. The Lens adapter follows
  /// Niratan and subdivides each line into approximate character rectangles,
  /// retaining UTF-16 offsets into [lines] joined without separators. Other
  /// OCR producers may omit this field and keep using the block-level overlay.
  final List<MangaOcrTextRegion>? regions;

  /// 本地识别器的置信度（0–1），见 `OcrRecognition.confidence`；null = 引擎不出分
  /// （Lens / 系统 OCR / 外部 mokuro / 旧结果）。只有「AI 只补低置信度块」用它。
  final double? confidence;

  /// 文字已由视觉大模型改写过（`manga_ai_ocr_refiner.dart`）。只是记账：再跑一遍
  /// AI 识别时跳过它，不重复花钱。
  final bool aiRecognized;

  /// 块来自 PDF 自带的文字层（逐字坐标是 PDFium 给的真值），不是 OCR 识别的。
  /// OCR 写回时保留它、盖掉与它重叠的识别块（`preservePdfTextLayer`），大模型
  /// 识别也跳过它。
  final bool pdfTextLayer;

  @override
  String toString() {
    return '$runtimeType(rectangle: $rectangle, isVertical: $isVertical, '
        'fontSize: $fontSize, lines: '
        '[${lines.join(', ')}])';
  }
}

/// A character or grapheme hit target inside a [MokuroBlock].
///
/// Coordinates use original page pixels, matching [MokuroBlock.rectangle].
/// [utf16Start] and [utf16End] index the block sentence
/// (`block.lines.join()`), so the WebView can keep the existing dictionary
/// selection payload without embedding OCR text in JavaScript attributes.
class MangaOcrTextRegion {
  const MangaOcrTextRegion({
    required this.rectangle,
    required this.utf16Start,
    required this.utf16End,
    this.rotation = 0,
  });

  /// 摆正时的字格；[rotation] ≠ 0 时绕它的中心旋转才是真实位置。
  final MokuroRect rectangle;
  final int utf16Start;
  final int utf16End;

  /// 字格绕 [rectangle] 中心的旋转（弧度，正值顺时针）。只有沿倾斜的
  /// `lines_coords` 切出来的字格才非 0；不序列化（由行几何现算）。
  final double rotation;

  /// 字格的轴对齐外接框（命中测试 / 与旧轴对齐几何比较时用）。
  MokuroRect get bounds => rotation == 0
      ? rectangle
      : MokuroOrientedRect(
          center: rectangle.center,
          width: rectangle.width,
          height: rectangle.height,
          rotation: rotation,
        ).bounds;
}

/// Normalise a relative path into a forward-slash `manga.json` URL.
///
/// Converts Windows back-slashes to forward slashes and trims a leading slash
/// so URLs stay relative and portable across platforms/sync. Sub-directory
/// structure is preserved (never flattened to a basename).
String normalizeMangaUrl(String raw) {
  final String forward = raw.replaceAll('\\', '/');
  return forward.startsWith('/') ? forward.substring(1) : forward;
}

/// 页图根解析的**唯一口径**：mokuro 的 `img_path` 有两种并存惯例，页图到底躺在
/// 哪个目录下是必须**解析**出来的事实，不是「`.mokuro` 同级」这种可以硬编码的常量。
///
/// - 惯例 A（`img_path` 自带卷名前缀，如 `vol1/p001.jpg`）：根 = `.mokuro` 同级目录，
///   即返回空前缀。
/// - 惯例 B（卷子目录布局，`img_path` 是裸文件名如 `DLRAW.TO_00001.jpeg`，图躺在与
///   `.mokuro` 同名的子目录里）：根 = `<卷名>/`，即返回 `[卷名]`。
///
/// 候选**只有**这两个，且卷名取自 `.mokuro` 文件名本身（与卷 1:1），所以绝不会误绑到
/// 同一批量目录里另一卷的同名页图（`001.jpg` 这类不带卷前缀的页名尤其危险）。BUG-1830
/// 之前三处消费方（本地导入器 / 准入判定 / 远端扫描镜像）各自硬编码惯例 A，惯例 B 的
/// 卷必然报 `Missing manga page image`。
///
/// [pageExists] 是注入的存在性探针（本地传文件系统 stat，远端传相对路径查找表），
/// 因此本函数零 IO、零平台依赖，三处消费方共用同一份判据而不是各写一遍。
///
/// 返回值：命中的根前缀段（`const <String>[]` = 就地）。两种惯例下**首页**都找不到时
/// 返回 null——调用方据此报出「两种布局都试过了」的可诊断错误，而不是继续按错误假设
/// 走到下游报一个误导性的缺图。首页命中但后续页缺图时**仍返回该候选**，让下游逐页
/// 校验给出精确的缺页文件名（那是真·坏卷，不是布局判错）。
List<String>? resolveMokuroPageRoot({
  required MokuroPayload payload,
  required String volumeName,
  required bool Function(String relPath) pageExists,
}) {
  if (payload.images.isEmpty) return null;
  final List<List<String>> candidates = mokuroPageRootCandidates(
    volumeName: volumeName,
  );
  final String firstUrl = payload.images.first.url;
  List<String>? firstPageHit;
  for (final List<String> candidate in candidates) {
    if (!pageExists(joinMokuroPageRoot(candidate, firstUrl))) continue;
    firstPageHit ??= candidate;
    final bool all = payload.images.every(
      (MokuroImage page) => pageExists(joinMokuroPageRoot(candidate, page.url)),
    );
    if (all) return candidate;
  }
  return firstPageHit;
}

/// [resolveMokuroPageRoot] 试的候选根，按优先级排列。**公开**是为了让报错文案能
/// 逐条列出「都搜过哪里」——判据与文案共用同一份候选，日后加惯例时不会只改一处而
/// 让错误信息说谎（诊断信息漂移正是这个 bug 当初难查的原因之一）。
List<List<String>> mokuroPageRootCandidates({required String volumeName}) =>
    <List<String>>[
      const <String>[],
      if (volumeName.trim().isNotEmpty) <String>[volumeName],
    ];

/// 把 [root]（[resolveMokuroPageRoot] 的返回值）与页 `url` 拼成相对根目录的正斜杠
/// 路径。空根原样返回 `url`，让惯例 A 的路径与解析前逐字节一致。
String joinMokuroPageRoot(List<String> root, String url) =>
    root.isEmpty ? url : '${root.join('/')}/$url';

/// Parse a modern mokuro (v0.2+) `.mokuro` JSON document into a
/// [MokuroPayload]. Tolerant of missing fields: `font_size` defaults to 0,
/// `vertical` defaults to false, `lines` defaults to empty, and `zIndex`
/// (which has no mokuro field) is assigned from the block's array index.
/// `img_path` is normalised to a forward-slash relative URL via
/// [normalizeMangaUrl]. `lines_coords` is preserved when present.
MokuroPayload parseMokuro(String jsonStr) =>
    parseMokuroDocument(jsonStr).payload;

/// 一份 `.mokuro` 文档**解析一次**的全部产物：页 / 框模型 [MokuroPayload] 与顶层
/// 对象 `root`（`title` / `volume` 等元数据从这里读）。顶层不是对象（罕见的数组 /
/// 标量）时 `root` 为空、`payload` 无页。
typedef MokuroDocument = ({MokuroPayload payload, Map<String, Object?> root});

/// [parseMokuro] 的完整版：连顶层对象一起带出（manga-29b）。导入要页模型也要顶层
/// 标题，此前是 `parseMokuro` 之后再对同一份文本 `jsonDecode` 一遍取顶层。
///
/// 文档是外部文件（不可信数据）：形状不符的字段整份经 [parseUntrusted] 定型成
/// [FormatException]，与 JSON 语法错同一种失败。
MokuroDocument parseMokuroDocument(String jsonStr) =>
    parseUntrusted('mokuro document', jsonDecode(jsonStr), _mokuroDocumentOf);

MokuroDocument _mokuroDocumentOf(Object? decoded) {
  if (decoded is! Map) {
    return (
      payload: const MokuroPayload(images: <MokuroImage>[]),
      root: const <String, Object?>{},
    );
  }
  final Map<String, Object?> root = decoded.cast<String, Object?>();
  return (payload: _mokuroPayloadFromRoot(root), root: root);
}

MokuroPayload _mokuroPayloadFromRoot(Map<String, Object?> decoded) {
  final Object? rawPages = decoded['pages'];
  if (rawPages is! List) {
    return const MokuroPayload(images: <MokuroImage>[]);
  }

  final List<MokuroImage> images = <MokuroImage>[];
  for (final Object? rawPage in rawPages) {
    if (rawPage is! Map) {
      continue;
    }

    final double width = _asDouble(rawPage['img_width']);
    final double height = _asDouble(rawPage['img_height']);
    final String url = normalizeMangaUrl(
      (rawPage['img_path'] as String?) ?? '',
    );

    final List<MokuroBlock> blocks = <MokuroBlock>[];
    final Object? rawBlocks = rawPage['blocks'];
    if (rawBlocks is List) {
      for (int i = 0; i < rawBlocks.length; i++) {
        final Object? rawBlock = rawBlocks[i];
        if (rawBlock is! Map) {
          continue;
        }
        blocks.add(_parseBlock(rawBlock, i, zIndexKey: null));
      }
    }

    images.add(
      MokuroImage(url: url, size: MokuroSize(width, height), blocks: blocks),
    );
  }

  return MokuroPayload(images: images);
}

/// Parse the internal `manga.json` format
/// (`{pages:[{url,width,height,blocks:[{box,vertical,font_size,z_index,lines,
/// lines_coords?}]}]}`) back into a [MokuroPayload]. This is the inverse of
/// [mangaPayloadToJson]. Unlike [parseMokuro], the block z-index is read from
/// the explicit `z_index` field (falling back to the array index when absent).
///
/// `manga.json` 在磁盘上（可能是旧版本写的）：不可信数据，形状不符经 [parseUntrusted] 抛
/// [FormatException]。
MokuroPayload parseMangaJson(String jsonStr) =>
    parseUntrusted('manga.json', jsonDecode(jsonStr), _mangaJsonOf);

MokuroPayload _mangaJsonOf(Object? decoded) {
  if (decoded is! Map) {
    return const MokuroPayload(images: <MokuroImage>[]);
  }

  final Object? rawPages = decoded['pages'];
  if (rawPages is! List) {
    return const MokuroPayload(images: <MokuroImage>[]);
  }

  final List<MokuroImage> images = <MokuroImage>[];
  for (final Object? rawPage in rawPages) {
    if (rawPage is! Map) {
      continue;
    }

    final double width = _asDouble(rawPage['width']);
    final double height = _asDouble(rawPage['height']);
    final String url = normalizeMangaUrl((rawPage['url'] as String?) ?? '');

    final List<MokuroBlock> blocks = <MokuroBlock>[];
    final Object? rawBlocks = rawPage['blocks'];
    if (rawBlocks is List) {
      for (int i = 0; i < rawBlocks.length; i++) {
        final Object? rawBlock = rawBlocks[i];
        if (rawBlock is! Map) {
          continue;
        }
        blocks.add(_parseBlock(rawBlock, i, zIndexKey: 'z_index'));
      }
    }

    images.add(
      MokuroImage(url: url, size: MokuroSize(width, height), blocks: blocks),
    );
  }

  return MokuroPayload(
    images: images,
    ocr: _parseOcrMetadata(decoded['ocr']),
    pdfTextLayerVersion: (decoded['pdf_text_layer_version'] as num?)?.toInt(),
  );
}

/// Serialise a [MokuroPayload] into the internal `manga.json` structure
/// (`{pages:[{url,width,height,blocks:[{box,vertical,font_size,z_index,lines,
/// lines_coords?}]}]}`). URLs are kept as-is (already forward-slash by
/// construction); `lines_coords` is only emitted when present. Callers that
/// need a string call `jsonEncode(mangaPayloadToJson(payload))`.
Map<String, Object?> mangaPayloadToJson(MokuroPayload payload) {
  return <String, Object?>{
    if (payload.ocr != null)
      'ocr': <String, Object?>{
        'engine': payload.ocr!.engine,
        'engine_signature': payload.ocr!.engineSignature,
        'schema_version': payload.ocr!.schemaVersion,
        if (payload.ocr!.completedAt != null)
          'completed_at_ms': payload.ocr!.completedAt!.millisecondsSinceEpoch,
      },
    if (payload.pdfTextLayerVersion != null)
      'pdf_text_layer_version': payload.pdfTextLayerVersion,
    'pages': <Map<String, Object?>>[
      for (final MokuroImage image in payload.images)
        <String, Object?>{
          'url': image.url,
          'width': image.size.width,
          'height': image.size.height,
          'blocks': <Map<String, Object?>>[
            for (final MokuroBlock block in image.blocks)
              <String, Object?>{
                'box': <double>[
                  block.rectangle.left,
                  block.rectangle.top,
                  block.rectangle.right,
                  block.rectangle.bottom,
                ],
                'vertical': block.isVertical,
                'font_size': block.fontSize,
                'z_index': block.zIndex,
                'lines': block.lines,
                if (block.linesCoords != null)
                  'lines_coords': block.linesCoords,
                if (block.confidence != null) 'confidence': block.confidence,
                if (block.aiRecognized) 'ai_recognized': true,
                if (block.pdfTextLayer) 'pdf_text_layer': true,
                if (block.regions != null)
                  'regions': <Map<String, Object?>>[
                    for (final MangaOcrTextRegion region in block.regions!)
                      <String, Object?>{
                        'box': <double>[
                          region.rectangle.left,
                          region.rectangle.top,
                          region.rectangle.right,
                          region.rectangle.bottom,
                        ],
                        'utf16_start': region.utf16Start,
                        'utf16_end': region.utf16End,
                      },
                  ],
              },
          ],
        },
    ],
  };
}

MangaOcrMetadata? _parseOcrMetadata(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final String? engine = raw['engine'] as String?;
  final String? signature = raw['engine_signature'] as String?;
  final int? version = (raw['schema_version'] as num?)?.toInt();
  if (engine == null || signature == null || version == null) {
    return null;
  }
  final int? completedAtMs = (raw['completed_at_ms'] as num?)?.toInt();
  return MangaOcrMetadata(
    engine: engine,
    engineSignature: signature,
    schemaVersion: version,
    completedAt: completedAtMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(completedAtMs, isUtc: true),
  );
}

MokuroBlock _parseBlock(
  Map<dynamic, dynamic> raw,
  int index, {
  required String? zIndexKey,
}) {
  final Object? rawBox = raw['box'];
  MokuroRect rectangle = MokuroRect.zero;
  if (rawBox is List && rawBox.length >= 4) {
    rectangle = MokuroRect.fromLTRB(
      _asDouble(rawBox[0]),
      _asDouble(rawBox[1]),
      _asDouble(rawBox[2]),
      _asDouble(rawBox[3]),
    );
  }

  final bool isVertical = (raw['vertical'] as bool?) ?? false;
  final double fontSize = _asDouble(raw['font_size']);

  final int zIndex = (zIndexKey != null && raw[zIndexKey] is num)
      ? (raw[zIndexKey] as num).toInt()
      : index;

  final List<String> lines = <String>[];
  final Object? rawLines = raw['lines'];
  if (rawLines is List) {
    for (final Object? line in rawLines) {
      lines.add(line?.toString() ?? '');
    }
  }

  return MokuroBlock(
    rectangle: rectangle,
    isVertical: isVertical,
    fontSize: fontSize,
    zIndex: zIndex,
    lines: lines,
    linesCoords: _parseLinesCoords(raw['lines_coords']),
    regions: _parseRegions(raw['regions']),
    confidence: raw['confidence'] is num
        ? (raw['confidence'] as num).toDouble()
        : null,
    aiRecognized: raw['ai_recognized'] == true,
    pdfTextLayer: raw['pdf_text_layer'] == true,
  );
}

List<MangaOcrTextRegion>? _parseRegions(Object? raw) {
  if (raw is! List) {
    return null;
  }
  final List<MangaOcrTextRegion> regions = <MangaOcrTextRegion>[];
  for (final Object? entry in raw) {
    if (entry is! Map) {
      continue;
    }
    final Object? rawBox = entry['box'];
    if (rawBox is! List || rawBox.length < 4) {
      continue;
    }
    final int start = (entry['utf16_start'] as num?)?.toInt() ?? -1;
    final int end = (entry['utf16_end'] as num?)?.toInt() ?? -1;
    if (start < 0 || end <= start) {
      continue;
    }
    regions.add(
      MangaOcrTextRegion(
        rectangle: MokuroRect.fromLTRB(
          _asDouble(rawBox[0]),
          _asDouble(rawBox[1]),
          _asDouble(rawBox[2]),
          _asDouble(rawBox[3]),
        ),
        utf16Start: start,
        utf16End: end,
      ),
    );
  }
  return regions;
}

/// Parse `lines_coords` (a list of lines, each a list of `[x, y]` points) into
/// a typed nested list. Returns `null` when absent; tolerant of malformed
/// entries (non-list lines/points are skipped, short points padded with 0).
List<List<List<double>>>? _parseLinesCoords(Object? raw) {
  if (raw is! List) {
    return null;
  }
  final List<List<List<double>>> lines = <List<List<double>>>[];
  for (final Object? rawLine in raw) {
    if (rawLine is! List) {
      continue;
    }
    final List<List<double>> points = <List<double>>[];
    for (final Object? rawPoint in rawLine) {
      if (rawPoint is! List) {
        continue;
      }
      points.add(<double>[
        for (final Object? coord in rawPoint) _asDouble(coord),
      ]);
    }
    lines.add(points);
  }
  return lines;
}

double _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value) ?? 0.0;
  }
  return 0.0;
}
