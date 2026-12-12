import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi/src/lookup/source_lookup_sentence.dart';
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';

/// 一段「没有被点字位置」的整段文字（剪贴板 / 选区）在查词卡上的源文本条状态：
/// 整段原文、这次从哪个字起查（[scan]）、引擎回报后条上框住的跨度（[highlight]）。
///
/// 应用外覆盖窗的源文本条（拍板 design-clipboard-overlay-whole）用它；状态转换全部
/// 委托给应用内查词页源文本条用的同一组纯函数——点字取后缀
/// [sourceLookupSuffixAt] / [SourceLookupScan.fromSuffix]、命中跨度
/// [resolveSourceLookupHighlight]、条是否只在重复词头 [isSourceStripRedundant]、制卡
/// 例句 [sourceLookupMiningSentence]——两个表面的分句与选词不会各写一套。
/// 覆盖窗的 popup.js 只按 [graphemes] 逐字渲染、回报被点的下标，自己不切分、不算
/// 后缀、不算高亮。
@immutable
class SourceLookupStrip {
  const SourceLookupStrip._({
    required this.text,
    required this.scan,
    required this.highlight,
    required this.redundant,
  });

  /// 在 [text] 上从第 [graphemeIndex] 个字（[sourceLookupStripGraphemes] 下标）起查：
  /// 与源文本条点字同一规则（拉丁单词回到词首、串首空白折进起点）。空文本、下标
  /// 越界、后缀全是空白时返回 null。
  ///
  /// 整段文字刚进来时就是「从第 0 个字起查」，与应用内主查词的锚点 0 同义。
  static SourceLookupStrip? at(String text, int graphemeIndex) {
    final String trimmed = text.trim();
    final ({String suffix, int start})? suffix = sourceLookupSuffixAt(
      trimmed,
      graphemeIndex,
    );
    if (suffix == null) return null;
    final SourceLookupScan scan = SourceLookupScan.fromSuffix(
      suffix: suffix.suffix,
      charIndex: suffix.start,
    );
    if (scan.query.isEmpty) return null;
    return SourceLookupStrip._(
      text: trimmed,
      scan: scan,
      // 引擎回报之前先框住起查的那个字（与应用内点字的即时反馈同义）。
      highlight: SourceLookupHighlight(start: scan.charIndex, length: 1),
      redundant: false,
    );
  }

  /// 整段原文（已 trim）。
  final String text;

  /// 这次交给引擎的查询串，以及它的串首落在条上的字素簇下标。
  final SourceLookupScan scan;

  /// 条上框住的跨度（字素簇下标）。
  final SourceLookupHighlight highlight;

  /// 条只是在重复结果卡词头（整段就是命中的那个词）：此时不显示条，也没有例句。
  final bool redundant;

  /// 条上逐个可点的字。
  List<String> get graphemes => sourceLookupStripGraphemes(text);

  /// 用户在条上点了第 [graphemeIndex] 个字：同一段原文换一个起点。
  SourceLookupStrip? tapAt(int graphemeIndex) => at(text, graphemeIndex);

  /// 引擎回报了 [scan] 的命中长度：[matchedUnits] 是 `lookupHighlightCharCount`
  /// 的 UTF-16 长度（零命中为 0），[leadingStripUnits] 是
  /// `AppModel.lookupLeadingStripUnits(scan.query)`。
  SourceLookupStrip settle({
    required int matchedUnits,
    required int leadingStripUnits,
  }) {
    final SourceLookupHighlight resolved = resolveSourceLookupHighlight(
      query: scan.query,
      tappedGraphemeIndex: scan.charIndex,
      matchedUnits: matchedUnits,
      leadingStripUnits: leadingStripUnits,
    );
    return SourceLookupStrip._(
      text: text,
      scan: scan,
      highlight: resolved,
      redundant: isSourceStripRedundant(text: text, highlight: resolved),
    );
  }

  /// 制卡例句：高亮所在的那一句；条与词头重复时为空串。
  String get miningSentence => sourceLookupMiningSentence(
    sourceText: text,
    highlight: highlight,
    stripRedundant: redundant,
  );

  /// 交给 popup.js 渲染的描述（`window.__fushiSourceStrip`）：逐字序列 + 高亮跨度，
  /// 下标都是 [graphemes] 的下标。
  Map<String, Object?> toRenderMap() => <String, Object?>{
    'chars': graphemes,
    'highlight': <String, int>{
      'start': highlight.start,
      'length': highlight.length,
    },
  };

  @override
  bool operator ==(Object other) =>
      other is SourceLookupStrip &&
      other.text == text &&
      other.scan == scan &&
      other.highlight == highlight &&
      other.redundant == redundant;

  @override
  int get hashCode => Object.hash(text, scan, highlight, redundant);
}
