import 'dart:convert';
import 'dart:ui';

import 'package:fushi/src/reader/reader_engine_bundle.dart';

/// TODO-393：阅读器 DOM 里「当前查词句」前后一条上下文句的解析结果。
/// [normOffset]/[normLength] 是整书归一化偏移（有 [window.fushiReader] 时才有值），
/// 供有声书把这句映射到音频区间；纯阅读时为 null（只合文本）。
class SurroundingSentence {
  const SurroundingSentence({
    required this.sentence,
    this.normOffset,
    this.normLength,
  });

  final String sentence;
  final int? normOffset;
  final int? normLength;
}

class ReaderSelectionScripts {
  ReaderSelectionScripts._();

  /// TODO-956：「收藏句子」的数据契约——选中可见词 ⇒ currentSentence 必非空。
  /// 唯一写点 `lookup.part.dart` 把 `currentSentence` 写成 JS 回传的 [sentence]
  /// （`ReaderSelectionData.sentence`），但某些书籍模式（歌词模式 / TextToEpub
  /// 合成有声书 / 竖排或空段 DOM 使 findParagraph 落到空容器）即便 JS 端已有块级
  /// textContent 兜底，[sentence] 仍可能回空。此时收藏读点（chrome.part.dart
  /// `_toggleFavoriteSentence`）读到空串，误报「未选择句子」。
  ///
  /// 本 helper 是模式无关的下限兜底：能派生出完整句子（[sentence] 非空）就用句子；
  /// 派生不出时退回 [word]（被选中的词本身，由调用方 `data.text.isEmpty` 守卫保证
  /// 非空）。与 JS 块级兜底叠加，彻底消灭「未选择句子」误报。
  static String resolveCurrentSentenceText(String sentence, String word) =>
      sentence.isNotEmpty ? sentence : word;

  /// TODO-851：[fromHover] 区分调用来源——`true` 表示悬停查词（onShiftHover /
  /// onDismissBarrierHover），命中空白时 JS 端**不** fire `onTapEmpty`（只清选区），
  /// 避免悬停扫过正文空白反复 toggle 操作栏导致闪烁；`false`（默认）是真点击路径，
  /// 命中空白仍 fire `onTapEmpty`（保留「点空白隐藏操作栏」行为，向后兼容）。
  static String selectInvocation(
    double x,
    double y,
    int maxLength, {
    bool fromHover = false,
  }) => 'window.fushiSelection.selectText($x, $y, $maxLength, $fromHover)';

  static String highlightInvocation(int count) =>
      'JSON.stringify(window.fushiSelection.highlightSelection($count))';

  static String clearInvocation() => 'window.fushiSelection.clearSelection()';

  /// ssJjbvbAbs：把选区换成从被点字起扫的那份（ruby 组首查到的词覆盖不到被点的字）。
  /// [expectedText] 是宿主收到的吸附后 payload.text，JS 选区已换成别的词时拒绝；结果是
  /// JSON 串 `'true'` / `'false'`（与 [highlightInvocation] 同样经 JSON.stringify，
  /// 各平台 evaluateJavascript 都回 String）。
  static String adoptRubySnapTapInvocation(String expectedText) =>
      'JSON.stringify(window.fushiSelection.adoptRubySnapTap('
      '${jsonEncode(expectedText)}) === true)';

  /// 悬停查词背压的宿主侧显式释放（见 webview.part.dart 的 `_fushiHoverLookup*`）：
  /// onTextSelected 回调处理完一次**悬停**查词（成功、失败、异常都算）后对正文 WebView
  /// eval 这一句，按 payload 里的 `selectedSeq` 释放 JS 侧在等的那一次。不依赖
  /// callHandler 的 Promise 是否送达；序号对不上（已被回执释放、又发了新一次）时 JS 侧忽略。
  /// 非悬停查词（点按 / 键盘）或没有合法序号的 payload 返回 null，调用方什么也不做。
  static String? hoverLookupSettledInvocation(Map<String, dynamic> payload) {
    if (payload['fromHover'] != true) return null;
    final Object? raw = payload['selectedSeq'];
    if (raw is! num || !raw.isFinite || raw != raw.truncate() || raw <= 0) {
      return null;
    }
    final int seq = raw.toInt();
    return 'window.__fushiHoverLookupSettled && '
        'window.__fushiHoverLookupSettled($seq)';
  }

  /// BUG-402：取**浏览器原生选区**（`window.getSelection()`）的纯文本，给桌面
  /// Windows 的 Ctrl+C 复制兼容层用。刻意走原生 `getSelection()` 而非
  /// `window.fushiSelection`（后者是查词选区，是另一套坐标/状态），因为短拖/竖拖
  /// 时原生选区照样建立，与查词逻辑无关（selectstart 在拖动起约 400ms 被
  /// preventDefault 只影响查词高亮路径）。结果由 [nativeSelectionTextFromResult]
  /// 解析。JSON.stringify 让结果稳定为带引号的字符串，便于解析 + 兼容各平台
  /// evaluateJavascript 返回类型差异。
  static String nativeSelectionTextInvocation() =>
      'JSON.stringify(window.getSelection ? window.getSelection().toString() : null)';

  /// 解析 [nativeSelectionTextInvocation] 的结果为选中文本。无选区时 JS 端
  /// `JSON.stringify(null)` 回传字面量 `null` → 空串；有选区回传带引号的 JSON
  /// 字符串（如 `"text"`）→ 解码出文本。Windows WebView2 经 JSON.stringify 回
  /// 这种带引号串；若某平台直接回裸 String（非合法 JSON），原样返回兜底。
  static String nativeSelectionTextFromResult(Object? raw) {
    if (raw == null) return '';
    if (raw is! String) return '';
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    try {
      final Object? decoded = jsonDecode(trimmed);
      // JSON `null` / 非字符串（如数字）→ 无选区，空串。
      return decoded is String ? decoded : '';
    } catch (_) {
      // 不是合法 JSON：当作平台直接回的裸选区文本兜底。
      return raw;
    }
  }

  /// TODO-393：取「当前查词句」前后各 N 句的上下文（制卡「上 N 句 / 下 N 句」用）。
  /// 返回的 JSON 由 [surroundingSentencesFromResult] 解析。[prevCount] / [nextCount]
  /// 是想要的最大句数（实际可能更少，到段首/文首即止）。
  static String surroundingSentencesInvocation(int prevCount, int nextCount) =>
      'JSON.stringify(window.fushiSelection.getSurroundingSentences('
      '$prevCount, $nextCount))';

  /// 解析 [surroundingSentencesInvocation] 的结果为 `(prev, next)` 两组句子上下文，
  /// 每条带 [sentence] 文本与（可选）整书归一化偏移 [normOffset]/[normLength]
  /// （供有声书裁句子音频区间）。无选区 / 解析失败时返回两个空列表。
  static ({List<SurroundingSentence> prev, List<SurroundingSentence> next})
  surroundingSentencesFromResult(Object? raw) {
    const empty = (
      prev: <SurroundingSentence>[],
      next: <SurroundingSentence>[],
    );
    if (raw == null) return empty;
    try {
      final Object decoded;
      if (raw is String) {
        final String trimmed = raw.trim();
        if (trimmed.isEmpty || trimmed == 'null') return empty;
        decoded = jsonDecode(trimmed) as Object;
      } else {
        decoded = raw;
      }
      if (decoded is! Map) return empty;
      List<SurroundingSentence> parseList(Object? list) {
        if (list is! List) return const <SurroundingSentence>[];
        return <SurroundingSentence>[
          for (final Object? item in list)
            if (item is Map)
              SurroundingSentence(
                sentence: item['sentence']?.toString() ?? '',
                normOffset: (item['normOffset'] as num?)?.toInt(),
                normLength: (item['normLength'] as num?)?.toInt(),
              ),
        ];
      }

      return (
        prev: parseList(decoded['prev']),
        next: parseList(decoded['next']),
      );
    } catch (_) {
      return empty;
    }
  }

  /// TODO-954：取**浏览器原生选区**的句级归一化区间（阅读器右键「导出片段」用）。
  /// 回传 JSON 字段与 onTextSelected 同构（[ReaderSelectionData.fromJson] 直接可解），
  /// 让右键导出复用 tap 路径同一套选区→cue 状态，不另起特例。无选区回传 `null`。
  static String nativeSelectionSentenceRangeInvocation() =>
      'JSON.stringify(window.fushiSelection.nativeSelectionSentenceRange())';

  /// TODO-1127：取**当前原生选区**内夹带的 EPUB 插图（<img> / 光栅封面 <svg><image>）。
  /// 回传 JSON 数组，每项 `{src, normOffset}`，由 [clipSelectionImagesFromResult] 解析。
  /// 供有声书片段导出把「选区中间的插图」按相对顺序渲进卡片。
  static String nativeSelectionImagesInvocation() =>
      'JSON.stringify(window.fushiSelection.nativeSelectionImages())';

  /// 解析 [nativeSelectionImagesInvocation] 的结果为选区插图列表：每项 [src]（可交给
  /// 宿主 `_readerImageFileForUrl` 解析成解压目录文件的绝对 URL）+ [normOffset]（该图在
  /// 整书归一化文本坐标里的位置；JS 端 `imageNormOffset` 取不到时回传 null → 这里归一为
  /// `-1`，宿主据此把图兜底挂到最前一段）。无选区 / 无图 / 解析失败 → 空列表。
  static List<({String src, int normOffset})> clipSelectionImagesFromResult(
    Object? raw,
  ) {
    if (raw == null) return const <({String src, int normOffset})>[];
    try {
      final Object decoded;
      if (raw is String) {
        final String trimmed = raw.trim();
        if (trimmed.isEmpty || trimmed == 'null') {
          return const <({String src, int normOffset})>[];
        }
        decoded = jsonDecode(trimmed) as Object;
      } else {
        decoded = raw;
      }
      if (decoded is! List) return const <({String src, int normOffset})>[];
      final List<({String src, int normOffset})> result =
          <({String src, int normOffset})>[];
      for (final Object? item in decoded) {
        if (item is! Map) continue;
        final String src = item['src']?.toString() ?? '';
        if (src.isEmpty) continue;
        final int normOffset = (item['normOffset'] as num?)?.toInt() ?? -1;
        result.add((src: src, normOffset: normOffset));
      }
      return result;
    } catch (_) {
      return const <({String src, int normOffset})>[];
    }
  }

  static bool didSelectNothing(String? result) {
    if (result == null) return true;
    final String trimmed = result.trim().replaceAll('"', '');
    return trimmed.isEmpty || trimmed == 'null';
  }

  static Rect? highlightRectFromResult(Object? raw, {double topOffset = 0}) {
    if (raw == null) return null;
    try {
      final Map<String, dynamic> data;
      if (raw is String) {
        final String trimmed = raw.trim();
        if (trimmed.isEmpty || trimmed == 'null') return null;
        data = jsonDecode(trimmed) as Map<String, dynamic>;
      } else if (raw is Map) {
        data = Map<String, dynamic>.from(raw);
      } else {
        return null;
      }
      final double width = (data['width'] as num).toDouble();
      final double height = (data['height'] as num).toDouble();
      if (width <= 0 || height <= 0) return null;
      return Rect.fromLTWH(
        (data['x'] as num).toDouble(),
        (data['y'] as num).toDouble() + topOffset,
        width,
        height,
      );
    } catch (_) {
      return null;
    }
  }

  static String script() => '<script>\n${source()}\n</script>';

  static String source() => ReaderEngineAssets.file('selection');
}
