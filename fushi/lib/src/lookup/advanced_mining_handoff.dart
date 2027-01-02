// 拍板台 rf--UcsGta-overlay（方案 b「转交主窗」）：应用外查词覆盖窗（Windows /
// macOS / X11 的原生 WebView 卡）点「高级制卡」时，把这个词条 + 抓到的上下文交给
// 主窗查词页，拉起主窗后在那里打开完整的高级制卡对话框。
//
// 为什么不在覆盖窗里弹：覆盖窗失焦即自关（前台钩子），app 外没有 Flutter 层可以
// 画对话框（overlay_bridge_handlers.dart 文件头）；在 WebView 里另做一套精简面板
// 是拍板台否掉的方案 a。转交走的是 #4284 已经铺好的主窗出口
// （[AppModel.queueExternalLookup] → 查词页结果区 + 抓取上下文句子分区）。
//
// 本文件只放纯数据与纯函数：覆盖窗那头解析桥参数、决定交给主窗哪段文本和哪份
// 上下文；主窗那头按词条身份（不是覆盖窗的下标）在自己的结果里找回同一个词条。

import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi/src/lookup/global_lookup_stack.dart';
import 'package:fushi_engine/dictionary/word_audio_request.dart';

/// 覆盖窗卡片上被点「高级制卡」的那个词条的身份。
///
/// 不带覆盖窗里的词条下标：主窗重新查一遍，两边分页 / 渲染时机不同，下标对不上就会
/// 制错卡；主窗按这三项在自己的结果里找（popup.js `fushiPopupEntryDomIndexFor`）。
class AdvancedMiningHandoff {
  const AdvancedMiningHandoff({
    required this.expression,
    required this.reading,
    required this.matched,
    required this.wordAudio,
    this.slot = 'mine',
  });

  /// 词条表记（popup.js 词条的 `expression`）。
  final String expression;

  /// 词条读音（可能为空）。
  final String reading;

  /// 查询串里命中这个词条的那一段（对话框标题与句子高亮用）。
  final String matched;

  /// 对话框单词音频分区的请求（popup.js `wordAudioRequestOf(entry)`，BUG-5946）：随转交
  /// 一起交给主窗，主窗的对话框按它列音源、做 TTS 兜底（含词条的词典）。两边是同一个
  /// app、同一套词典，词典名在主窗同样有效。
  final WordAudioRequest wordAudio;

  /// 从哪颗制卡按钮进来的（一键「+」= `mine`，绑了方案的按钮是它的槽位名）：主窗读同一份
  /// 按钮配置，对话框以那套方案为默认值。
  final String slot;

  /// 解析 popup.js `callHandler('openAdvancedMining', {entryIndex, matched,
  /// expression, reading, wordAudio})` 的参数（宿主收到的是 `args` 列表，首项是那个对象）。
  /// 没有表记的不算有效转交（主窗无从定位词条），返回 null。
  static AdvancedMiningHandoff? fromBridgeArgs(Object? args) {
    final Object? first = args is List && args.isNotEmpty ? args.first : null;
    if (first is! Map) return null;
    String field(String key) {
      final Object? value = first[key];
      return value == null ? '' : value.toString();
    }

    final String expression = field('expression').trim();
    if (expression.isEmpty) return null;
    return AdvancedMiningHandoff(
      expression: expression,
      reading: field('reading').trim(),
      matched: field('matched'),
      wordAudio: WordAudioRequest.fromJson(first['wordAudio']),
      slot: field('slot').isEmpty ? 'mine' : field('slot'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AdvancedMiningHandoff &&
      other.expression == expression &&
      other.reading == reading &&
      other.matched == matched &&
      other.wordAudio == wordAudio &&
      other.slot == slot;

  @override
  int get hashCode =>
      Object.hash(expression, reading, matched, wordAudio, slot);

  @override
  String toString() =>
      'AdvancedMiningHandoff(expression: $expression, reading: $reading, '
      'matched: $matched, wordAudio: $wordAudio, slot: $slot)';
}

/// 应用外查词卡自定义「高级制卡」委托（galgame 台词浮窗 / 游戏内嵌查词卡）。
///
/// 与 [OverlayMiningHandler] 对称：调用方持有场景媒体（游戏窗口截图 / 逐句语音 /
/// 行归属），收到点按后先收起查词卡、冻结游戏画面，再拉起主窗直弹
/// `showAdvancedMiningDialog` 并走自己的制卡路径，关窗后把主窗最小化交还焦点给游戏；
/// 不转交给主窗查词页重查（重查会丢游戏画面与语音）。
typedef OverlayAdvancedMiningHandler =
    Future<void> Function({
      required AdvancedMiningHandoff handoff,
      required Map<String, String>? fields,
    });

/// 解析 popup.js `openAdvancedMining` 参数里的 `fields`（当宿主启用
/// `window.advancedMiningIncludePayload = true` 时随参数发来的该词条完整制卡载荷）。
/// 缺省或不是 Map 时返回 null。
Map<String, String>? parseAdvancedMiningBridgeFields(Object? args) {
  final Object? first = args is List && args.isNotEmpty ? args.first : null;
  if (first is! Map) return null;
  final Object? rawFields = first['fields'];
  if (rawFields is! Map) return null;
  final Map<String, String> out = <String, String>{};
  for (final MapEntry<Object?, Object?> entry in rawFields.entries) {
    final Object? key = entry.key;
    if (key == null) continue;
    final Object? value = entry.value;
    out[key.toString()] = value == null ? '' : value.toString();
  }
  return out;
}

/// 覆盖窗把哪段文本、哪份上下文交给主窗查词页。
typedef OverlayHandoffSource = ({
  String text,
  CapturedSentenceContext? capturedContext,
});

/// 按发起这次转交的卡层（host 盖在消息上的 `__frameId`）决定交给主窗的内容：
///
/// - 根卡：根查询串（用户在别的程序里选中的那段文字）+ 这次查词抓到的上下文。
///   有切好的前后句（[captured]，开了「抓取上下文」）就交它；只有一句（悬浮字幕 /
///   歌词行等表面给的 [sentence]）就包成没有前后句的上下文，主窗例句与覆盖窗「+」
///   制卡用的是同一句。
/// - 嵌套卡（从释义里点出来的词）：该层的查询串，不带上下文——那句话是根词的语境，
///   不是它的（与覆盖窗制卡口径一致）。
/// - 消息没带层 id 时按根卡算；带了但栈里已没有这一层（卡已关）返回 null，不转交。
OverlayHandoffSource? resolveOverlayHandoffSource({
  required GlobalLookupStack stack,
  required String? frameId,
  required CapturedSentenceContext? captured,
  required String sentence,
}) {
  final List<GlobalLookupFrame> frames = stack.frames;
  if (frames.isEmpty) return null;
  int index = 0;
  if (frameId != null) {
    index = frames.indexWhere((GlobalLookupFrame f) => f.id == frameId);
    if (index < 0) return null;
  }
  final String text = frames[index].query.trim();
  if (text.isEmpty) return null;
  if (index > 0) return (text: text, capturedContext: null);
  final String current = sentence.trim();
  final CapturedSentenceContext? context =
      captured ??
      (current.isEmpty
          ? null
          : CapturedSentenceContext(
              before: const <String>[],
              current: current,
              after: const <String>[],
            ));
  return (text: text, capturedContext: context);
}

/// 主窗结果区的 popup.js 回报「尾批词条还在分片渲染」（`_renderInProgress`），
/// 还不能定位词条：等下一次 `popupRendered` 再问。
const int kPopupEntryIndexStillRendering = -2;
