import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:characters/characters.dart';
import 'package:flutter/rendering.dart' show MatrixUtils, RenderBox;
import 'package:vector_math/vector_math_64.dart' show Matrix4;
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:path/path.dart' as p;

/// 本次查词时的视口坐标快照。四分之一圈旋转后对角点仍是对角点。
class MangaViewportTransform {
  MangaViewportTransform(RenderBox box) : _matrix = box.getTransformTo(null);

  final Matrix4 _matrix;
  bool get swapsAxes => _matrix.entry(1, 0).abs() > _matrix.entry(0, 0).abs();
  Rect project(Rect rect) => MatrixUtils.transformRect(_matrix, rect);
}

/// 漫画 OCR 选区的纯函数：payload → 屏幕矩形 / 查询词，以及选区分发与制卡卡图扩展名
/// 契约。与 WebView、AppModel、页面状态都无关，查词制卡 controller
/// （`manga_lookup_mining_controller.dart`）与单测共用。

/// 选区 payload → 弹窗锚点视口矩形。
Rect mangaSelectionRectFromPayload(
  ReaderSelectionData data, {
  required Size fallbackScreen,
  Offset viewportOrigin = Offset.zero,
}) {
  final Map<String, double>? rect = data.rect;
  if (rect != null) {
    return Rect.fromLTWH(
      rect['x'] ?? 0,
      rect['y'] ?? 0,
      rect['width'] ?? 0,
      rect['height'] ?? 0,
    ).shift(viewportOrigin);
  }
  return Rect.fromCenter(
    center: Offset(fallbackScreen.width / 2, fallbackScreen.height / 2),
    width: 1,
    height: 1,
  ).shift(viewportOrigin);
}

/// 被点字形的屏幕矩形（[ReaderSelectionData.glyphRect]，与 [mangaSelectionRectFromPayload]
/// 同一套视口→屏幕换算）。payload 不带（非分组命中 / 旧 payload）时为 null。
Rect? mangaGlyphRectFromPayload(
  ReaderSelectionData data, {
  Offset viewportOrigin = Offset.zero,
}) {
  final Map<String, double>? rect = data.glyphRect;
  if (rect == null) return null;
  return Rect.fromLTWH(
    rect['x'] ?? 0,
    rect['y'] ?? 0,
    rect['width'] ?? 0,
    rect['height'] ?? 0,
  ).shift(viewportOrigin);
}

/// The query text of a controller lookup: [text] cut to [maxGraphemes]
/// graphemes (null = unchanged, the dictionary's longest match decides).
String mangaControllerLookupQuery(String text, int? maxGraphemes) {
  if (maxGraphemes == null) return text;
  return text.characters.take(math.max(0, maxGraphemes)).toString();
}

/// 漫画选区 payload 的纯分发核心。查词制卡 controller 的 `processSelection` 接真实
/// 回调（setCurrentSentence / searchDictionaryResult）；这个接缝让词/句/矩形契约可以在
/// 无 WebView、无 AppModel 的纯单测里验证。
///
/// 语义：[ReaderSelectionData.text] 是扫描出的查询词；[ReaderSelectionData.sentence]
/// 是 OCR 几何重建出的完整句子，作为 Anki 句子；[ReaderSelectionData.verticalWriting]
/// 决定根弹窗从文字左右还是上下避让；[ReaderSelectionData.mangaPageIndex] 把
/// OCR 命中的精确页交给制卡图片解析，不能退化成双页 spread 的首页。
/// [maxQueryGraphemes] 是手柄查词模式的选区右端上限：查询词截到这么多个字素
/// （null = 不截，交给词典最长匹配），句子与矩形不变。
/// text 为空是 no-op。
Future<void> dispatchMangaSelection(
  ReaderSelectionData data, {
  MangaViewportTransform? transform,
  required Size fallbackScreen,
  int? maxQueryGraphemes,
  Offset viewportOrigin = Offset.zero,
  required Future<void> Function(int? pageIndex) selectPageForMining,
  required void Function(String sentence) setSentence,
  required Future<void> Function(
    String term,
    Rect selectionRect,
    bool verticalWriting,
  )
  search,
  Rect Function(Rect groupRect, Rect? glyphRect, bool verticalWriting)?
  chooseAnchor,
}) async {
  if (data.text.isEmpty) {
    return;
  }
  // BUG-2555：制卡页物化（在线章节要 `session.localFile` + `exists()`）只有点「+」
  // 制卡才用得上，却串在查词前面——在线章节每次点字都先等一次磁盘/缓存往返才开始
  // 查词典。改成与查词并行：先发起、查完再等它结束；页面侧有代次守卫，慢的旧物化
  // 不会覆盖新点击。返回前仍等它完成，调用方语义（返回即两者都落地）不变。
  final Future<void> miningPage = selectPageForMining(data.mangaPageIndex);
  setSentence(data.sentence);
  final Rect groupRect = mangaSelectionRectFromPayload(
    data,
    fallbackScreen: fallbackScreen,
    viewportOrigin: viewportOrigin,
  );
  // BUG-3604：整句并集大到四周放不下弹窗（大段旁白 / 资料表、放大后超出屏幕）时，
  // 按并集避让会把弹窗压成 0 高挤出屏外——由宿主按真实弹窗参数退回贴被点字形。
  final Rect? glyph = mangaGlyphRectFromPayload(
    data,
    viewportOrigin: viewportOrigin,
  );
  final bool vertical = data.verticalWriting != (transform?.swapsAxes ?? false);
  final Rect screenGroup = transform?.project(groupRect) ?? groupRect;
  final Rect rect = chooseAnchor == null
      ? screenGroup
      : chooseAnchor(
          screenGroup,
          glyph == null ? null : transform?.project(glyph) ?? glyph,
          vertical,
        );
  await search(
    mangaControllerLookupQuery(data.text, maxQueryGraphemes),
    rect,
    vertical,
  );
  await miningPage;
}

/// 保证交给 `AnkiMiningContext.coverPath` 的路径以合法图片扩展名结尾（两个 Anki
/// 后端都用 `filePath.split('.').last` 推导媒体扩展名）。
///
/// - 已是 `.png` → 原样返回。
/// - 其它图片扩展名 → 原样返回（本就合法）。
/// - 无扩展名（裁剪输出 `.../cropped` 之类）→ 拷贝成同名 `<name>.png` 返回。
Future<String> ensureMangaCoverPng(String sourcePath) async {
  if (p.extension(sourcePath).isNotEmpty) {
    return sourcePath;
  }
  final String dir = p.dirname(sourcePath);
  final String stem = p.basenameWithoutExtension(sourcePath);
  final String pngPath = p.join(dir, '$stem.png');
  await File(sourcePath).copy(pngPath);
  return pngPath;
}
