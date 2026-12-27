import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/video/video_m3e_panel_theme.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_list_layout.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/platform_modifier_state.dart';
import 'package:fushi/src/utils/components/fushi_adaptive_action_strip.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/copy_feedback.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/fushi_row_selector.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/media/video/subtitle_transcript_text.dart';
import 'package:fushi/src/utils/content_text_direction.dart';
import 'package:fushi/src/media/video/video_clip_subtitle_image.dart'
    show buildClipSubtitleStyledSpan;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/lookup/hover_lookup_modifier.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

export 'subtitle_transcript_text.dart';
export 'video_subtitle_list_layout.dart';

String formatCueTimestamp(int startMs) =>
    FushiTimeFormat.clock(Duration(milliseconds: startMs < 0 ? 0 : startMs));

/// 把 ASS **逐字卡拉OK 事件**合并回整句（TODO-1384）。纯函数，列表与测试同源。
///
/// 背景：OP/ED 卡拉OK 常把一句歌词拆成每字一条独立 `Dialogue`，各带自己的 `\pos`，靠
/// 坐标在画面上拼成一行（用户片源每集 175 条）：
///
/// ```
/// {\an7\pos(461,672)\fad(250,250)}手
/// {\an7\pos(491,672)\fad(250,250)}を
/// {\an7\pos(521,672)\fad(250,250)}伸
/// ```
///
/// 字幕列表按事件 1:1 列行，于是整屏都是单字行——既读不出句子，逐字行的查词/制卡也只能
/// 拿到一个字。合并**只作用于字幕列表**：渲染层必须保留逐字事件（每字有各自的 `\pos` 与
/// 淡入淡出时刻），两者消费同一份 cue 的不同视图。
///
/// 判据刻意收窄，宁可漏合也不错合（错合会把正常双语/多行字幕并成一行）。同组要求：
/// - 每条都带 `\pos`（无 `\pos` 的常规对白永不参与）；
/// - 文本是**单个 grapheme**（多字事件已是完整句，不该被并）；
/// - 同一行：`\pos` 的 y 分数相等（容差 [_kSameRowEps]）且同 ASS Layer；
/// - 时间上与本组的**共同在屏窗口（交集）**相交——一句歌词的每个字逐个淡入后会一起挂到
///   句末，故全组必然有一段同时在屏的时间；下一句在前句淡出前就淡入，但它与前句**首字**
///   的窗口已经错开，交集判据据此断组（BUG-1439：旧实现拿并集比，区间只增不减，相邻两句
///   首尾交叠 ~120ms 就够把整首歌链式吞并成一条，再按 x 排序 → 逐字交错的乱码）；
/// - 组内至少 2 条（单条不构成「被拆开的句子」）。
///
/// 组内按 `\pos` 的 x 分数升序拼接文本（复现 libass 的画面横向顺序，而非文件顺序）。
/// 返回两张表：
/// - `byRep`：代表行 raw（该组在原列表中的**首个下标**）→ 合成 [AudioCue]（`startMs` 取
///   组内最小、`endMs` 取最大，其余字段沿用代表行）；
/// - `repByRaw`：组内**每个**成员 raw → 该组代表行 raw，供列表把「当前播放句落在某个单字
///   事件上」映射回唯一渲染的整句行（复用既有代表行机制，高亮/自动滚动零改动）；
/// - `membersByRep`：代表行 raw → 组内成员**按拼接顺序**（x 升序），合成句的第 k 个字
///   就是第 k 个成员。「显示特效字幕」开着时列表逐字取各成员自己的样式（left3545）。
///
/// 合成 cue 是**真 [AudioCue] 对象**而非显示层字符串，故列表的查词、收藏、制卡、搜索
/// 全部自动作用于整句——收藏判据是 `(text, startMs)` 值语义，不依赖对象身份。
({
  Map<int, AudioCue> byRep,
  Map<int, int> repByRaw,
  Map<int, List<AudioCue>> membersByRep,
})
mergePerCharacterCueGroups(List<AudioCue> cues) {
  const double kSameRowEps = 0.001;
  final Map<int, AudioCue> merged = <int, AudioCue>{};
  final Map<int, int> repByRaw = <int, int>{};
  final Map<int, List<AudioCue>> membersByRep = <int, List<AudioCue>>{};

  bool isPerCharCue(AudioCue c) =>
      c.markup?.posFraction != null && c.text.characters.length == 1;

  int i = 0;
  while (i < cues.length) {
    if (!isPerCharCue(cues[i])) {
      i++;
      continue;
    }
    final AudioCue head = cues[i];
    final SubtitlePos headPos = head.markup!.posFraction!;
    final int headLayer = head.markup?.layer ?? 0;
    final List<AudioCue> group = <AudioCue>[head];
    // 两个区间各司其职，不能合成一个：
    // - 并集 [unionStart, unionEnd]：**输出**用，整句在列表上从首字亮起到末字消失。
    // - 交集 [liveStart, liveEnd]：**判据**用，即全组「同时在屏」的窗口。它只会收窄，
    //   所以不会像并集那样被逐句续命、把整首歌链成一条（BUG-1439）。
    int unionStart = head.startMs;
    int unionEnd = head.endMs;
    int liveStart = head.startMs;
    int liveEnd = head.endMs;

    int j = i + 1;
    while (j < cues.length) {
      final AudioCue c = cues[j];
      if (!isPerCharCue(c)) break;
      final SubtitlePos p = c.markup!.posFraction!;
      if ((c.markup?.layer ?? 0) != headLayer) break;
      if ((p.yFraction - headPos.yFraction).abs() > kSameRowEps) break;
      // 与本组的共同在屏窗口不相交 → 是下一句，断组。
      if (c.startMs > liveEnd || c.endMs < liveStart) break;
      group.add(c);
      if (c.startMs < unionStart) unionStart = c.startMs;
      if (c.endMs > unionEnd) unionEnd = c.endMs;
      if (c.startMs > liveStart) liveStart = c.startMs;
      if (c.endMs < liveEnd) liveEnd = c.endMs;
      j++;
    }

    if (group.length >= 2) {
      final List<AudioCue> ordered = List<AudioCue>.of(group)
        ..sort(
          (AudioCue a, AudioCue b) => a.markup!.posFraction!.xFraction
              .compareTo(b.markup!.posFraction!.xFraction),
        );
      for (int k = i; k < j; k++) {
        repByRaw[k] = i;
      }
      membersByRep[i] = ordered;
      merged[i] = AudioCue()
        ..bookKey = head.bookKey
        ..chapterHref = head.chapterHref
        ..sentenceIndex = head.sentenceIndex
        ..textFragmentId = head.textFragmentId
        ..text = ordered.map((AudioCue c) => c.text).join()
        ..startMs = unionStart
        ..endMs = unionEnd
        ..audioFileIndex = head.audioFileIndex
        // markup 不继承：合成句没有单一的 \pos / \fad，渲染层也不消费本结果
        // （列表只用 text/时间）。留 null 避免下游误以为它有作者位置。
        ..markup = null;
    }
    i = j > i ? j : i + 1;
  }
  return (byRep: merged, repByRaw: repByRaw, membersByRep: membersByRep);
}

/// 邻接链折叠的最大空隙（BUG-1776）：链尾 endMs 与下一段 startMs 之间 ≤ 本值才视为
/// 「同一持续显示的特效链」。卡拉OK交替层的分段严格首尾相接（空隙 0），真实重复台词
/// 之间隔着静默段（远大于 40ms），阈值取小保证宁可漏合不错合。
const int _kChainFoldGapMs = 40;

/// Shared representative rows for desktop and phone subtitle transcripts.
/// Keeps raw indexes stable and leaves source cues untouched.
///
/// [chainEndMsByRep] holds, for every representative row that absorbed a
/// later adjacency-chain segment, the end of the whole chain. A folded row
/// spans its full chain, not only the head segment.
({
  List<int> indexes,
  Map<int, int> representativeByRaw,
  Map<int, AudioCue> mergedByRep,
  Map<int, List<AudioCue>> mergedMembersByRep,
  Map<int, int> chainEndMsByRep,
})
subtitleTranscriptRows(List<AudioCue> cues) {
  final List<int> reps = <int>[];
  final Map<String, int> firstByKey = <String, int>{};
  final Map<int, int> repByRaw = <int, int>{};
  // TODO-1384：先把 ASS 逐字卡拉OK 事件合并成整句组（判据见
  // [mergePerCharacterCueGroups]）。组内非组首成员直接映射到组首、不进 reps——它与
  // 下面按 `(startMs, 文本)` 的重复折叠是**同一个代表行机制**的两种成因，故共用一张
  // repByRaw 表：当前播放句落在任一单字事件上，都能定位回那唯一渲染的整句行。
  final ({
    Map<int, AudioCue> byRep,
    Map<int, int> repByRaw,
    Map<int, List<AudioCue>> membersByRep,
  })
  mergedGroups = mergePerCharacterCueGroups(cues);
  for (int i = 0; i < cues.length; i++) {
    final int? mergedRep = mergedGroups.repByRaw[i];
    if (mergedRep != null) {
      repByRaw[i] = mergedRep;
      if (mergedRep == i) reps.add(i);
      continue;
    }
    final AudioCue cue = cues[i];
    final String key = '${cue.startMs}\u0000${cue.text}';
    final int? rep = firstByKey[key];
    if (rep == null) {
      firstByKey[key] = i;
      repByRaw[i] = i;
      reps.add(i);
    } else {
      repByRaw[i] = rep;
    }
  }
  // BUG-1776：第二轮**邻接链折叠**。卡拉OK交替特效把同一句歌词拆成时间上首尾相接、
  // startMs 各异的多组事件（如每 1.5s 换一对 \clip 分屏层），精确键折不掉 → 列表同句
  // 连出四行。判据「同文本 + 与该文本链尾窗口相接/重叠（空隙 ≤ [_kChainFoldGapMs]）」；
  // 每个文本各自开链（歌词链与对白/翻译行在时间轴上交错是常态，单链头会被异文本行
  // 打断）。链断开（真实静默段）即换新链头，隔静默的重复台词（「はい」连呼）不受影响。
  // 代表行取链首，折进同一张 repByRaw（当前句落在链中任一段都高亮/定位到链首行）。
  final Map<int, int> chainByRep = <int, int>{};
  final Map<int, int> chainEndMsByRep = <int, int>{};
  final List<int> chained = <int>[];
  final Map<String, ({int head, int endMs})> openChains =
      <String, ({int head, int endMs})>{};
  for (final int rep in reps) {
    final AudioCue c = mergedGroups.byRep[rep] ?? cues[rep];
    final ({int head, int endMs})? chain = openChains[c.text];
    if (chain != null && c.startMs <= chain.endMs + _kChainFoldGapMs) {
      chainByRep[rep] = chain.head;
      final int endMs = c.endMs > chain.endMs ? c.endMs : chain.endMs;
      openChains[c.text] = (head: chain.head, endMs: endMs);
      chainEndMsByRep[chain.head] = endMs;
    } else {
      openChains[c.text] = (head: rep, endMs: c.endMs);
      chained.add(rep);
    }
  }
  if (chainByRep.isNotEmpty) {
    for (final MapEntry<int, int> e in repByRaw.entries.toList()) {
      final int? head = chainByRep[e.value];
      if (head != null) repByRaw[e.key] = head;
    }
  }
  return (
    indexes: chained,
    representativeByRaw: repByRaw,
    mergedByRep: mergedGroups.byRep,
    mergedMembersByRep: mergedGroups.membersByRep,
    chainEndMsByRep: chainEndMsByRep,
  );
}

/// 「显示特效字幕」开着时，特效行在列表里的富文本（拍板台 left3545：开关是「在字幕
/// 列表里显示特效字幕的样式」，不是筛选）。
///
/// - 判据只读解析层的 [AudioCue.isEffect]（Rust 写一次，Dart 不猜）：普通台词返回
///   null，照旧按主题色渲染；
/// - 样式与视频导出 / 画面 overlay「尊重字幕自带样式」同源（[buildClipSubtitleStyledSpan]：
///   样式表主色、粗斜体 / 下划线 / 删除线、行内 `\c` 覆盖、描边色做柔和描边），字号 /
///   字体 / 位置 / 动画不跟随，列表行几何照旧由用户字号决定；
/// - 逐字 `\pos` 拼成的整句（[members] 非 null，见 [mergePerCharacterCueGroups]）逐字取
///   各成员自己的 markup，组内有一个成员是特效就整句着色；
/// - 拍平文本必须与 [rowText] 逐字一致才返回：列表的逐字查词按 [rowText] 的 UTF-16
///   偏移命中，手改过的字幕（`subtitle_text_override`）等对不上的行退回纯文本。
///
/// 返回的 span 不带基础样式，由调用方挂在行样式之下继承字号 / 字体。
InlineSpan? subtitleListEffectSpan({
  required String rowText,
  required AudioCue cue,
  List<AudioCue>? members,
}) {
  TextSpan styled(AudioCue c) {
    final SubtitleMarkup? markup = c.markup;
    if (markup == null || markup.plainText != c.text) {
      return TextSpan(text: c.text);
    }
    return buildClipSubtitleStyledSpan(
      markup: markup,
      base: const TextStyle(),
      shadowThickness: kSubtitleListEffectOutlineThickness,
      hardBreaks: false,
    );
  }

  final TextSpan span;
  if (members != null) {
    if (!members.any((AudioCue m) => m.isEffect)) return null;
    span = TextSpan(
      children: <InlineSpan>[for (final AudioCue m in members) styled(m)],
    );
  } else {
    if (!cue.isEffect || cue.markup == null) return null;
    span = styled(cue);
  }
  return span.toPlainText(includeSemanticsLabels: false) == rowText
      ? span
      : null;
}

/// 列表里特效行描边（柔和投影）的半径：列表字号远小于画面字幕，取画面默认的小一档，
/// 白字 + 黑描边在浅色 / 深色面板上都看得清。
const double kSubtitleListEffectOutlineThickness = 2;

/// 每个代表行实际呈现的文本与完整时间跨度：逐字卡拉OK 组取合成整句，邻接链折叠行
/// 的 `endMs` 取整条链的结束（[subtitleTranscriptRows] 的 `chainEndMsByRep`），而不是
/// 链首那一段。手机遥控的句子列表、句子回放与制卡时间窗都按这个跨度。
List<({int rawIndex, String text, int startMs, int endMs})>
subtitleTranscriptRowSpans(List<AudioCue> cues) {
  final rows = subtitleTranscriptRows(cues);
  final List<({int rawIndex, String text, int startMs, int endMs})> spans =
      <({int rawIndex, String text, int startMs, int endMs})>[];
  for (final int rawIndex in rows.indexes) {
    final AudioCue cue = rows.mergedByRep[rawIndex] ?? cues[rawIndex];
    spans.add((
      rawIndex: rawIndex,
      text: cue.text,
      startMs: cue.startMs,
      endMs: rows.chainEndMsByRep[rawIndex] ?? cue.endMs,
    ));
  }
  return spans;
}

/// 播放头**最近的**（不晚于它的）cue 下标（BUG-1484）。纯函数，面板与测试同源。
///
/// [JsonAlignmentParser.findCueIndex] 是「命中」语义：播放头落进静默 gap（OP 之后、章节
/// 间隙）或早于首句时返回 -1，视频字幕 overlay 据此清空（BUG-074，那是对的——真实字幕过
/// 了时间窗就该消失）。但字幕**列表**的「跟随播放」要的是另一种语义：静默段里没有「当前
/// 句」，用户仍然希望列表停在刚播过的那一行附近，而不是被扔回列表开头。
///
/// 定义（未排序 / 时间轴重叠也有唯一确定结果，测试钉死）：
/// - 空列表返回 -1；
/// - 取所有 `startMs <= positionMs` 的 cue 中 `startMs` **最大**者；`startMs` 并列时取
///   列表中**最先**出现的那条（与 [_VideoSubtitleJumpPanelState._dedupedRawIndexes] 的
///   「首条为代表行」同源，重叠特效层折叠后仍落在同一代表行上）；
/// - 播放头早于所有 cue 时返回 `startMs` **最小**者（并列同样取最先出现的），即「定位到
///   第一条」。
///
/// 线性扫描而非二分：列表实际由 `VideoPlayerController.setCues` 排过序，但本函数的契约
/// 不依赖排序（外挂 ASS 多层特效轨的 raw 顺序并非总严格升序），一集 cue 量级下代价可忽略。
int nearestCueIndexAtOrBefore(List<AudioCue> cues, int positionMs) {
  int best = -1;
  int bestStart = 0;
  int earliest = -1;
  int earliestStart = 0;
  for (int i = 0; i < cues.length; i++) {
    final int start = cues[i].startMs;
    if (earliest < 0 || start < earliestStart) {
      earliest = i;
      earliestStart = start;
    }
    if (start <= positionMs && (best < 0 || start > bestStart)) {
      best = i;
      bestStart = start;
    }
  }
  return best >= 0 ? best : earliest;
}

/// 字幕列表按哪一刻定位（经调轴的字幕时钟）；还没有位置时为 null。
int? subtitleListPositionMs(VideoPlayerController controller) =>
    controller.effectiveSubtitleClockMs?.sinkMs;

/// 字幕列表「应该定位到哪一行」的**唯一求法**（BUG-1484）：初始打开定位与跟随滚动共用它，
/// 调用点不再各自判空/加 if。
///
/// - [currentCueIndex] 有效（播放头正落在某条 cue 的时间窗内）时直接用它——它带着
///   `VideoPlayerController` 侧的音画延迟修正与 `skipToCue` 的 preRoll snap，比按位置重算
///   更准；
/// - 命中为空（gap / 早于首句 / cues 尚未加载）且[follow]开启时，回落到
///   [nearestCueIndexAtOrBefore]；
/// - [follow] 关闭时保持历史行为：没有当前句就不定位（返回 -1），列表不动。
int resolveFollowCueIndex({
  required List<AudioCue> cues,
  required int currentCueIndex,
  required int? positionMs,
  required bool follow,
}) {
  if (currentCueIndex >= 0 && currentCueIndex < cues.length) {
    return currentCueIndex;
  }
  if (!follow || positionMs == null) return -1;
  return nearestCueIndexAtOrBefore(cues, positionMs);
}

/// 字幕列表行**时间戳列宽度**（TODO-567 / TODO-1200）。纯函数，页面与测试同源。
///
/// 时间戳用 tabular figures 单行不换行渲染，列宽须容下最宽的时间戳字符串，否则文本溢出到
/// 右侧字幕文本列（TODO-567）。但旧实现恒按**小时级**最坏宽度（`(字号-1) × 4.6`、下界 52）
/// 预留，即便整段视频不足 1 小时（时间戳只有 `m:ss`，约 5 字符 ≈ 40px）也占 ~60px——短时间戳
/// 左对齐在过宽的列里，时间戳与字幕文本之间凭空多出一段空白（TODO-1200 用户报的「奇怪空隙」），
/// 且白白吃掉本就紧张的文本列宽度（窄面板上字幕被挤成 3-4 字硬折行）。
///
/// 修正：按列表**是否真的出现小时级时间戳**（[hasHours]）取宽——不足 1 小时只按 `mm:ss`
/// （约 5 字符）算窄列，达到 1 小时才按 `h:mm:ss`（约 7 字符）算宽列。既不溢出（仍容下实际
/// 最宽时间戳），又消除短视频的空隙、把宽度还给文本列。tabular figures 下每字位约 0.62em，
/// 加一点余量并随字号缩放，设下界防极窄字号下列太窄。[effectiveFontSize] 传行内时间戳同源
/// 的有效字号（渲染时时间戳用 `effectiveFontSize - 1`，故此处一致用 `-1` 折算字位宽）。
double subtitleTimestampColumnWidth(
  double effectiveFontSize,
  bool hasHours, {
  TextScaler textScaler = TextScaler.noScaling,
}) {
  const double emPerChar = 0.62;
  final double chars = hasHours ? 7.2 : 5.0;
  final double scaled =
      textScaler.scale(effectiveFontSize - 1) * emPerChar * chars;
  final double floor = hasHours ? 52.0 : 36.0;
  return scaled < floor ? floor : scaled;
}

/// 字幕列表行字号缩放档位。默认档 [_kDefaultFontScaleIndex]=1（1.0×）。
///
/// 两轮反馈都是同一句「拉到最大还是不够」：BUG-878 把上限从 1.3× 抬到 2.0×，
/// BUG-2156 再抬到 3.0×。**只在数组尾部追加**——下标即持久化值
/// （`video_subtitle_list_font_scale_index`），改动既有元素会让所有存量用户的字号
/// 静默漂移。追加则旧下标恒指向同一倍率，零迁移。
/// 两处 clamp（seed 在 [_VideoSubtitleJumpPanelState.initState]、步进在 [_stepFont]）
/// 都写的是 `_kFontScaleSteps.length - 1`，自动跟随数组长度，不用改。
///
/// 注意收益在窄面板上会递减：时间戳列宽（[subtitleTimestampColumnWidth]）与动作列宽
/// （[subtitleRowActionsWidth]）都随字号线性放大，而面板宽下界是 240px，
/// 正文列还有 48px 硬下界。最窄面板 + 带小时的时间戳时，2.0× 附近正文列就已经触底，
/// 再往上主要是时间戳和按钮变大。宽面板（≥420px）下高档位才真正有用。
const List<double> _kFontScaleSteps = <double>[
  0.85,
  1.0,
  1.15,
  1.3,
  1.5,
  1.75,
  2.0,
  2.25,
  2.5,
  2.75,
  3.0,
];

/// 默认字号档位（1.0×）。持久化 key 从未写过时的初值，与 `preferences_repository.dart`
/// 的 `videoSubtitleListFontScaleIndex` 默认值一致。
const int _kDefaultFontScaleIndex = 1;

// ---------------------------------------------------------------------------
// M3E 行几何（2026-10-06 字幕列表 M3E 重做）。与 Apple / 墨水屏的旧行
// （[SubtitleTranscriptRow]）分开：M3E 行是分段列表卡，行尾动作改成悬停 / 聚焦才
// 浮出的叠层（不占文本列宽），收藏星落在时间戳胶囊下方。测量与渲染共用这些常量
// （BUG-1034：itemExtentBuilder 是硬约束）。
// ---------------------------------------------------------------------------

// 面板本身是贴边的布局列（2026-10-14 用户反馈：四周圆角卡片浪费空间、iOS 横屏
// 右侧空一大块）：不留外边距、不画圆角与投影，底色铺满整列。此前的 6 外边距 +
// 24 圆角浮动卡片（反馈 C9uvk6cMxF / Lgp-nUrh6V 已收过一轮）整个去掉。

/// 列表左右内边距（行的高亮色块不贴面板边；滚动条落在这条通道里）。
const double _kM3eListPaddingH = 6;

/// 行卡左内边距（含 4px 当前句指示条与它右侧 4 的留白）。
const double _kM3eRowPadLeft = 14;

/// 行卡右内边距。
const double _kM3eRowPadRight = 10;

/// 行卡上下内边距之和（上 6 + 下 6；紧凑档）。
const double _kM3eRowPadVertical = 12;

/// 行卡之间的间距（分段列表）。
const double _kM3eRowGap = 2;

/// 时间戳胶囊上下内边距之和。
const double _kM3eChipPadVertical = 4;

/// 收藏行右侧给常驻实心星让出的额外宽度（星 + 左右留白，不含星本身）。
const double _kM3eStarGap = 6;

/// 行高亮色块（当前句 / 悬停）的圆角。行平铺在面板上、闲置不画底，不再是首尾
/// 大圆角的分段卡。
const double _kM3eRowRadius = 12;

/// M3E 页头「全部 / 收藏」分段行：分段与右侧收藏计数之间的缝。
const double _kFilterRowGap = 8;

/// M3E 页头分段行右端导出按钮的固定边长（不可压缩，分段取宽时要先留给它）。
const double _kFilterRowExportExtent = 36;

/// 字幕列表行高的排版环境签名：这几项任一变化，同一句的行高就可能变。
///
/// [timestampColumnWidth] 必须在内：正文可用宽 = 行宽 − 时间戳列宽 − …，而时间戳列宽
/// 随「这条轨有没有小时级时间戳」变（窄列 / 宽列，TODO-1200）。缓存跨面板、跨视频
/// 共享，同一句台词在 <1h 与 ≥1h 的视频里按不同正文宽换行；签名漏了它就会复用错宽度
/// 量出的行高，`itemExtentBuilder` 又是硬约束——行被截断或多出空白。
typedef VideoSubtitleRowLayoutSignature = ({
  double width,
  double fontSize,
  TextScaler scaler,
  String? fontFamily,
  String? defaultFontFamily,
  double? defaultLetterSpacing,
  double? defaultWordSpacing,
  FontWeight? defaultFontWeight,
  bool m3eActionColumn,
  TextDirection direction,
  double timestampColumnWidth,
});

/// 字幕列表行高测量缓存，**跨面板实例共享**（反馈 C9uvk6cMxF：字幕栏「打开就很卡」）。
///
/// 字幕列表是 push-aside 侧栏，收起时整棵 State 销毁。缓存原先挂在 State 上，每次
/// 打开都要用 TextPainter 把整轨几百句重新排版一遍——`itemExtentBuilder` 是硬约束，
/// SliverVariedExtentList 首帧就要**全部**行高来算总滚动长度，再加上定位当前句的偏移
/// 估算，开一次卡一次。行高只由「排版环境签名 + 文本 + 加粗 + 收藏 + 行形态」决定，
/// 与哪一个 State 无关，所以提到库级：同一视频反复开关列表只在第一次量。
class VideoSubtitleRowExtentCache {
  /// 上限：换片 / 换轨不清缓存（签名没变时旧条目照样有效），到上限整体清空，防止
  /// 长时间播放累积无界。
  static const int maxEntries = 20000;

  final Map<String, double> _extents = <String, double>{};
  VideoSubtitleRowLayoutSignature? _signature;

  /// 时间戳单行高（只随签名变）。
  double? timestampLineHeight;

  /// 实际做过的行测量次数（测试观测「重开不重量」用）。
  @visibleForTesting
  int measurements = 0;

  bool _listeningSystemFonts = false;

  /// 绑定当前排版环境；与上次不同则作废全部条目。
  ///
  /// 字体在运行期加载 / 替换（用户自定义字幕字体、系统字体变化）时字宽会变，而签名
  /// 里只有字体**名**：订阅 [PaintingBinding.systemFonts]，字体一变就整体作废。
  void bind(VideoSubtitleRowLayoutSignature signature) {
    if (!_listeningSystemFonts) {
      _listeningSystemFonts = true;
      PaintingBinding.instance.systemFonts.addListener(_invalidate);
    }
    if (signature == _signature) return;
    _invalidate();
    _signature = signature;
  }

  void _invalidate() {
    _extents.clear();
    timestampLineHeight = null;
    _signature = null;
  }

  double? operator [](String key) => _extents[key];

  void store(String key, double extent) {
    if (_extents.length >= maxEntries) _extents.clear();
    _extents[key] = extent;
  }

  /// 测试隔离用：清空条目、签名与计数。
  @visibleForTesting
  void reset() {
    _invalidate();
    measurements = 0;
  }
}

/// 全部字幕列表面板共用的行高缓存（见 [VideoSubtitleRowExtentCache]）。
final VideoSubtitleRowExtentCache videoSubtitleRowExtentCache =
    VideoSubtitleRowExtentCache();

/// 头部五枚图标按钮（搜索 / 字号 ± / 自动滚动 / 关闭）的 MD3 外形：40×40 命中区、
/// 不再外扩到 48。MD3 Expressive 的 XS 图标按钮默认把点按区补到 48，五枚就是
/// 240 + 组间 8，面板最窄档（240，移动端 panelWidth 下限）的头部放不下、整行右溢；
/// 40 与改版前 compact IconButton 的占位一致。玻璃设计系统不读这几项尺寸。
const ButtonStyle _kHeaderIconButtonStyle = ButtonStyle(
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  minimumSize: WidgetStatePropertyAll<Size>(
    Size.square(_kHeaderIconButtonMaxExtent),
  ),
  maximumSize: WidgetStatePropertyAll<Size>(
    Size.square(_kHeaderIconButtonMaxExtent),
  ),
);

/// 带 [_kHeaderIconButtonStyle] 的头部图标钮的宽度上界：MD3 下 maximumSize 钉死 40；
/// 玻璃设计系统不读 style，compact 密度下边长 28 / 36，也不超过 40。经典版式筛选行按它给
/// 固定宽的开关 / 导出钮预留宽度（拍板台 left3646）。
const double _kHeaderIconButtonMaxExtent = 40;

/// 经典版式筛选行：筛选区与右侧「显示特效字幕」开关之间的缝。
const double _kClassicFilterRowGap = 4;

/// 命中字幕列表某行某字符：整条 [cue] + grapheme 下标 + 该字符的全局屏幕矩形 +
/// 浮层锚点矩形。比 [SubtitleListCharHit] 多带所属 [cue]，供查词浮层 dismiss barrier
/// 直接切换查词（BUG-874）。
typedef SubtitleListHit = ({
  AudioCue cue,
  int graphemeIndex,
  Rect charRect,
  Rect anchorRect,
});

/// 给上层（查词浮层的 dismiss barrier）按全局坐标反查「点到的是字幕列表哪行哪个字符」
/// 用的句柄。[VideoSubtitleJumpPanel] 每帧 build 把命中实现绑进来；上层持有同一对象、
/// 调 [hitTest]（BUG-874）。
///
/// 与画面底部内嵌字幕的 `VideoSubtitleHitTester`（`video_subtitle_overlay.dart`）同范式：
/// 查词浮层打开时，根 Overlay 的全屏 dismiss barrier 盖在**推挤式字幕列表侧栏**之上、抢走
/// 点击 → 点列表里下一个词只会关浮层、查不了下一个词。让 barrier 先用本句柄反查是否点到了
/// 列表字符，是则切换查词（保持暂停 + `replaceStack`），否则才 dismiss。
class VideoSubtitleListHitTester {
  SubtitleListHit? Function(Offset globalPos, {bool exactOnly})? _impl;

  /// [VideoSubtitleJumpPanel] build 时绑定当前可见行的命中实现。
  void bindHitTest(
    SubtitleListHit? Function(Offset globalPos, {bool exactOnly}) impl,
  ) => _impl = impl;

  /// 面板卸载（侧栏隐藏）时解绑，避免 barrier 调到已失效的实现。
  void unbind() => _impl = null;

  /// 无绑定（无查词能力 / 面板已卸载）时返回 null，barrier 落回原 dismiss。
  ///
  /// [exactOnly]（BUG-910）：为 true 时只在点**落在字形选区盒内**才命中，跳过半字格裙边
  /// 容差——查词浮层 dismiss barrier 用它区分「点列表空白想关闭」与「点列表字上想切词」。
  /// 列表面板占右半屏、行文本满宽，若 barrier 判定吃裙边容差，点面板行距 / 行尾空白想关闭
  /// 浮层会被误判成切词重查（用户报「点半个屏幕外一直重复查词」）。悬停查词仍用宽容差。
  SubtitleListHit? hitTest(Offset globalPos, {bool exactOnly = false}) =>
      _impl?.call(globalPos, exactOnly: exactOnly);
}

/// 字幕列表页签（全部 / 收藏）。[Enum.name] 是持久化值（偏好键
/// `video_subtitle_list_filter`），冻结不改名。
enum VideoSubtitleListFilter { all, favorites }

/// 把持久化的页签名解析回 [VideoSubtitleListFilter]；未写过 / 认不出时回落 [all]。
VideoSubtitleListFilter videoSubtitleListFilterFromName(String? name) {
  for (final VideoSubtitleListFilter f in VideoSubtitleListFilter.values) {
    if (f.name == name) return f;
  }
  return VideoSubtitleListFilter.all;
}

/// 全屏字幕浏览器形态的附加接线（拍板 3g6YdW5W91-rest 第 4 项）。面板拿到它就换成浏览器
/// 的页头与行：页头是返回 + 停在几分几秒，行多一行副字幕，长按改成制卡（原行菜单移到
/// 行尾「⋯」，桌面右键照旧），桌面悬停多一枚制卡。侧栏列表不传，行为不变。
class VideoSubtitleBrowserConfig {
  const VideoSubtitleBrowserConfig({
    required this.onBack,
    required this.onMineCue,
    required this.secondaryTextOf,
    this.episodeLabel,
    this.mineRange,
    this.onHeaderDragStart,
    this.onHeaderDragUpdate,
    this.onHeaderDragEnd,
  });

  final VoidCallback onBack;

  /// 用这一行制卡；第二个参数是按下的字（从按钮进来为 0）。
  final void Function(AudioCue cue, int graphemeIndex) onMineCue;

  /// 这一行同时显示的副字幕；没有返回空串。
  final String Function(AudioCue cue) secondaryTextOf;

  /// 「第 3 集」；单集视频为 null。
  final String? episodeLabel;

  /// 制卡卡片开着时例句的起止（列表把这些行标出来）。
  final ({int startMs, int endMs})? mineRange;

  /// 按住页头往下拉收起页面。
  final GestureDragStartCallback? onHeaderDragStart;
  final GestureDragUpdateCallback? onHeaderDragUpdate;
  final GestureDragEndCallback? onHeaderDragEnd;
}

/// 触屏浏览器行尾「⋯」的命中区边长（≥48dp），也是触屏浏览器行内容的最低高度。
const double _kBrowserMoreExtent = 48;

/// 副字幕那一行与正文之间的缝。
const double _kBrowserSecondaryGap = 2;

class VideoSubtitleJumpPanel extends StatefulWidget {
  const VideoSubtitleJumpPanel({
    super.key,
    required this.controller,
    required this.onTapCue,
    required this.onCopyCue,
    required this.onFavoriteCue,
    required this.isCueFavorited,
    this.onClose,
    this.onEditCue,
    this.onRestoreCue,
    this.onSetCueEndToPlayhead,
    this.onRestoreCueEnd,
    this.onLookupCue,
    this.hitTester,
    required this.colorScheme,
    required this.title,
    required this.emptyHint,
    this.loadingHint,
    this.initialAutoScroll = true,
    this.onAutoScrollChanged,
    this.initialTapLookup = true,
    this.onTapLookupChanged,
    this.initialShowEffects = false,
    this.onShowEffectsChanged,
    this.initialFilter = VideoSubtitleListFilter.all,
    this.onFilterChanged,
    this.initialFontScaleIndex = _kDefaultFontScaleIndex,
    this.onFontScaleIndexChanged,
    this.hoverAutoLookupEnabled = false,
    this.hoverLookupModifier = HoverLookupModifier.shift,
    this.fontSize = 14,
    this.fontFamily,
    this.width = 320,
    this.safeAreaInsets = EdgeInsets.zero,
    this.onExportFavorites,
    this.searchActivators = const <ShortcutActivator>[],
    this.searchRequests,
    this.layout = VideoSubtitleListLayout.auto,
    this.browser,
    this.onExpand,
  });

  /// 非空 = 全屏字幕浏览器形态（见 [VideoSubtitleBrowserConfig]）。
  final VideoSubtitleBrowserConfig? browser;

  /// 页头「展开」：把侧栏列表展开成全屏字幕浏览器。null = 不出这枚按钮。
  final VoidCallback? onExpand;

  /// 见 [VideoSubtitleListLayout]。
  final VideoSubtitleListLayout layout;

  /// 本面板实际用的列表排法（[VideoSubtitleListLayout.m3e] 贴边列或
  /// [VideoSubtitleListLayout.classic]；与 [colorScheme] 一起决定底色），测量与
  /// 渲染同源。`auto` 交给当前设计系统的面板契约
  /// （[VideoPanelSkin.defaultSubtitleListLayout]）。
  static VideoSubtitleListLayout resolvedListLayout(
    BuildContext context, {
    VideoSubtitleListLayout layout = VideoSubtitleListLayout.auto,
  }) => switch (layout) {
    VideoSubtitleListLayout.m3e || VideoSubtitleListLayout.classic => layout,
    VideoSubtitleListLayout.auto => VideoPanelSkin.of(
      context,
    ).defaultSubtitleListLayout,
  };

  /// 面板整列的不透明底色（唯一真相源）。面板外的东西要「看起来还是这块面板」时用它，
  /// 例如 push-aside 收起动画里画面宽度冻结、列与画面之间露出的那条（BUG-3888）。
  static Color columnSurfaceColor(
    BuildContext context, {
    required ColorScheme colorScheme,
    VideoSubtitleListLayout layout = VideoSubtitleListLayout.auto,
  }) => switch (resolvedListLayout(context, layout: layout)) {
    VideoSubtitleListLayout.m3e => Theme.of(
      context,
    ).colorScheme.surfaceContainer,
    VideoSubtitleListLayout.auto ||
    VideoSubtitleListLayout.classic => colorScheme.surface,
  };

  final VideoPlayerController controller;
  final void Function(AudioCue cue) onTapCue;

  /// 行内复制。**返回是否真的写了剪贴板**——面板据此决定要不要把该行按钮切成 ✓
  /// （[_VideoSubtitleJumpPanelState._markCueCopied]）。判据归实现方（只有它知道自己
  /// 复制了什么），面板不再自己重算 `cue.text.trim().isNotEmpty`。
  final bool Function(AudioCue cue) onCopyCue;
  final Future<void> Function(AudioCue cue) onFavoriteCue;
  final bool Function(AudioCue cue) isCueFavorited;

  /// 头部 × 关闭。null = 不出关闭按钮（视频页竖屏学习版式里列表常驻在下半屏，
  /// 没有「关掉列表」这回事，拍板台 P9AS-fvjJh）。
  final VoidCallback? onClose;

  /// 行菜单「编辑字幕」（反馈 gleDreKAvo / dpAsMkUjKT）：改这一句的文本。null = 不提供
  /// 编辑（菜单不出这一项）。触屏长按行、桌面右键行弹出行菜单。
  final Future<void> Function(AudioCue cue)? onEditCue;

  /// 行菜单「还原原文」：只在这句的文本被手改过（[AudioCue.isTextEdited]）时出现。
  final Future<void> Function(AudioCue cue)? onRestoreCue;

  /// 行菜单「把终点设到播放头」（反馈 N1s4veFrjT：话还没说完字幕就结束了）：这一句的
  /// 终点改成此刻的播放位置。null = 不提供（菜单不出这一项）。
  final Future<void> Function(AudioCue cue)? onSetCueEndToPlayhead;

  /// 行菜单「还原终点」：只在这句的终点被手改过（[AudioCue.isEndEdited]）时出现。
  final Future<void> Function(AudioCue cue)? onRestoreCueEnd;

  /// 点列表项字幕文本 → 从点击命中的字符起查词（TODO-340）。[cue] 为被点行的字幕句，
  /// [graphemeIndex] 为点击位置命中的 grapheme 下标（与底部字幕逐字查词同语义，
  /// 调用方据此从该位置起取词最长匹配），[charRect] 为被点字符的全局屏幕矩形（查词
  /// 浮层定位用）。null 时文本不可查词、行点击仅 seek（向后兼容：部分调用方 / 测试不
  /// 接查词）。
  final void Function(AudioCue cue, int graphemeIndex, Rect charRect)?
  onLookupCue;

  /// 可选：按全局坐标反查列表字符命中的句柄（BUG-874）。非 null 时面板每帧把当前可见行的
  /// 命中实现绑进去，供查词浮层 dismiss barrier「点列表下一个词切换查词、保持浮层」。null
  /// （测试 / 无查词能力）时不绑，行为与历史一致。
  final VideoSubtitleListHitTester? hitTester;
  final ColorScheme colorScheme;
  final String title;
  final String emptyHint;
  final String? loadingHint;

  /// 自动滚动到当前播放句的初始开关（TODO-613）。面板内 [_autoScroll] 以此为初值，
  /// 用户切换时回调 [onAutoScrollChanged] 通知页面层落盘（默认 true，向后兼容）。
  final bool initialAutoScroll;

  /// 用户在面板头部切换「自动滚动」时回调（TODO-613）。null 时仍可切换（纯本地），
  /// 但不通知外部持久化（部分调用方 / 测试不接落盘）。
  final ValueChanged<bool>? onAutoScrollChanged;

  /// 「点字幕查词」初值（群反馈 GbN9MoKDCQ）：false = 列表行文本不查词，点哪里都只是
  /// 跳到该句——手机上列表旁的查词弹窗又扁又窄，多数人只拿列表来跳转，点到字上反而
  /// 误触查词。只在 [onLookupCue] 非 null（本就能查词）时有意义；面板头部出现切换钮。
  final bool initialTapLookup;

  /// 用户切换「点字幕查词」时回调，页面层落 Drift preferences（null 时纯本地切换）。
  final ValueChanged<bool>? onTapLookupChanged;

  /// 「显示特效字幕」初值（拍板台 H7r4mf_z2n / left3545）：true = 特效字幕行（歌词特效 /
  /// 屏幕字，判据是解析层标出的 [AudioCue.isEffect]）在列表里按字幕自带样式着色
  /// （见 [subtitleListEffectSpan]）；false = 与普通台词一样按主题色显示。**不筛选**：
  /// 开关两态列出的行完全相同（维护者 left3545：「是在字幕列表里面显示特效字幕的样式，
  /// 不是用来筛选」）。只影响列表，画面上的字幕照常渲染。默认 false。
  final bool initialShowEffects;

  /// 用户切换「显示特效字幕」时回调，页面层落 Drift preferences（null 时纯本地切换）。
  final ValueChanged<bool>? onShowEffectsChanged;

  /// 打开列表时停在哪个页签（xlzGuK5YmD：记住上次打开的页签，下次打开恢复；不按
  /// 「有收藏就开收藏」硬判）。
  final VideoSubtitleListFilter initialFilter;

  /// 用户切换页签时回调，页面层落 Drift preferences（null 时纯本地切换）。
  final ValueChanged<VideoSubtitleListFilter>? onFilterChanged;

  /// 行字号档位初值（BUG-878）：面板内 [_fontScaleIndex] 以此为种子（seed 时 clamp 到
  /// [_kFontScaleSteps] 范围），用户 A+/A- 或 Ctrl+滚轮调节时回调 [onFontScaleIndexChanged]
  /// 通知页面层落 Drift preferences。默认 [_kDefaultFontScaleIndex]（1.0×，向后兼容：
  /// 旧调用方 / 测试不传即默认档）。
  final int initialFontScaleIndex;

  /// 用户调节行字号档位时回调（BUG-878）。null 时仍可调（纯本地），但不通知外部持久化
  /// （部分调用方 / 测试不接落盘）。旧版本字号是纯内存 State、每次重开重置，这条回调让它
  /// 跨开关 / 跨重启记住。
  final ValueChanged<int>? onFontScaleIndexChanged;

  /// 「悬停即查词」门控（BUG-879，与 `VideoSubtitleOverlay.hoverAutoLookupEnabled` 同源）：
  /// true 时列表行文本纯悬停即查词，false 时退回按住 Shift 悬停才查词。由页面层从
  /// `ReaderFushiSource.instance.hoverAutoLookup` 传入。默认 false（向后兼容）。
  final bool hoverAutoLookupEnabled;

  /// 悬停查词按住的键（设置「悬停查词按键」）。
  final HoverLookupModifier hoverLookupModifier;

  final double fontSize;

  /// 列表行字幕文本的字体族，由页面层传 [FontTarget.videoSubtitle] 解析出的
  /// `appModel.subtitleFontFamily`。
  ///
  /// null = 用户没设字幕字体，跟主题走（向后兼容，也是测试的默认）。此前这里恒为
  /// null：同一句台词在画面上是用户设的字幕字体、在这个侧栏里却是界面字体，两套。
  final String? fontFamily;
  final double width;

  /// 面板压着的系统安全区（只用 top / right / bottom：iOS 横屏刘海、home 指示条等）。
  ///
  /// 侧栏是贴边的布局列，底色必须一路铺进安全区——页面以前给整列垫 `SafeArea`，
  /// iOS 横屏刘海那一侧就空出一大条黑（2026-10-14 用户反馈），底部同理留一条空带
  /// （反馈 Lgp-nUrh6V）。现在页面把面板铺满、把安全区交给面板，面板只用它给内容
  /// 让位：页头 / 列表右缩 [EdgeInsets.right]、页头下移 [EdgeInsets.top]、列表在最后
  /// 一行后面补上 [EdgeInsets.bottom]。[width] 是内容宽，不含右侧安全区。
  final EdgeInsets safeAreaInsets;

  /// BUG-1907：「导出收藏语句」。
  ///
  /// 面板不碰文件 IO —— 它连 `AppModel` 都没有，落盘/分享要平台分流
  /// （`saveOrShareExport` 桌面走 FilePicker、移动走 share_plus）。这里只负责把
  /// **当前收藏档实际渲染的那批句子**交出去，与 [onCopyCue] / [onFavoriteCue]
  /// 同一条纪律：面板给语义，页面层做副作用。null = 不显示导出按钮（测试 / 旧调用方）。
  final Future<void> Function(List<AudioCue> favorites)? onExportFavorites;

  /// BUG-1907：搜索的键盘 activator（默认 Ctrl+F）。
  ///
  /// 由页面层从 `FushiShortcutRegistry` 取出传入，**注册表是唯一真相源**——
  /// 面板不自己写死 Ctrl+F，用户改绑后两处不会分叉。
  ///
  /// 为什么面板必须自带一份：视频页那张整表快捷键装在 media_kit controls 的
  /// `CallbackShortcuts` 上，**只包住 controls 子树**，而本面板是它的兄弟节点
  /// （`_videoWithSubtitlePanel` 把 `Row[Expanded(video), 面板列]` 包在 Video 外面）。
  /// 焦点一旦进了面板，那张表收不到任何按键（见 layout.part.dart 的覆盖面注释）。
  final List<ShortcutActivator> searchActivators;

  /// BUG-1907：**页面层**请求打开搜索的通道（计数器，每 +1 一次请求）。
  ///
  /// 面板自己那份 Ctrl+F 只在焦点已经在面板里时才收得到。焦点在播放器上时，按键由
  /// 视频页的整表快捷键接住 —— 那时列表可能还没打开，页面需要先开列表、再让面板
  /// 聚焦搜索框。用计数器而不是 bool：连按两次 Ctrl+F 也要每次都重新聚焦。
  ///
  /// PR#1032 审查 B1 契约（**水位线，不是边沿事件**）：计数值的含义是「本次面板会话已请求到
  /// 第 N 次搜索」，基线 0 由页面在打开列表时归零。消费端（本面板）负责在**挂载时**
  /// 就把自己对齐到当前水位，而不是只听 +1 的那一下通知。
  /// 原因：列表关着时按 Ctrl+F，页面先开列表、同一个微任务里就 +1，而面板要到下一帧
  /// 才 mount —— 边沿语义下那一刻零监听者，请求必丢。边沿语义天生要求发送方和接收方
  /// 的生命周期对齐，是坏契约；水位线语义下任何路径的 +1 都不会丢。
  final ValueListenable<int>? searchRequests;

  @override
  State<VideoSubtitleJumpPanel> createState() => _VideoSubtitleJumpPanelState();
}

/// 一行此刻的样子：换句 / 悬停 / 聚焦 / 复制 / 收藏后逐行比对，没变的行不重建。
typedef _RowLook = ({
  bool selected,
  bool previous,
  bool hovered,
  bool focusWithin,
  bool copied,
  bool favorited,
  bool inMineRange,
});

typedef _RowBuilder =
    Widget Function(
      BuildContext context,
      ColorScheme colorScheme,
      AudioCue cue,
      int index,
      int rawIndex,
      _RowLook look,
    );

class _VideoSubtitleJumpPanelState extends State<VideoSubtitleJumpPanel>
    with StateResourceScope<VideoSubtitleJumpPanel> {
  late final ScrollController _scrollController;

  /// BUG-1907：搜索框是否展开（收起时不占高度，也不影响过滤）。
  bool _searchOpen = false;

  /// PR#1032 审查 B1：本面板已服务到的搜索请求**水位线**（见
  /// [VideoSubtitleJumpPanel.searchRequests] 的契约说明）。
  ///
  /// 页面层的计数器是「已请求到第 N 次」的水位线而不是边沿事件：面板每次挂载时
  /// （[initState]）都先把自己对齐到当前水位，因此「列表还没打开 → 页面先开列表再
  /// 立刻 +1 → 面板下一帧才 mount」这条路径不会把请求丢掉。面板会话开始时水位由页面
  /// 归零（`_toggleSubtitleJumpList` 的打开分支），所以基线恒为 0。
  int _handledSearchRequests = 0;

  /// 当前搜索词。空串 = 不过滤。
  String _searchQuery = '';

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'subtitle-search');

  int _lastScrolledIndex = -1;

  late ({int active, int previous, int nearest}) _cueMarker;

  /// 上一次的**跟随目标行**（[_followCueIndex] 的结果，非裸 `controller.currentCueIndex`，
  /// BUG-1484）。gap 里裸下标恒为 -1，用它做变化检测会把「从一段静默 seek 到另一段静默」
  /// 判成没变、列表不跟随；跟目标行比才是真的「要滚的行变了吗」。
  int _lastControllerCueIndex = -1;
  bool _lastSubtitleCuesLoading = false;

  /// 正在播放的行（代表行 raw 下标，没有时 -1）：强高亮、加粗与加粗后的行高都只认它。
  int _currentRawRow = -1;

  /// 行状态（当前 / 上一句 / 悬停 / 聚焦 / 刚复制）变了：各行自己比对（[_RowLook]），只有变了的行重建。
  /// 换句时面板整棵重建过，视口里每一行、页头和整表行高都跟着重算一遍。
  final FushiRowSignal _rowSignal = FushiRowSignal();

  /// 某行的行高变了（换句：旧行去粗、新行加粗）：只让列表重新布局，行不重建。
  final FushiRowSignal _extentSignal = FushiRowSignal();

  /// 上次整表构建用的 cue 列表与可见行：播放中换了字幕列表（[_onControllerChanged]）据此认出来要整表重建。
  List<AudioCue>? _builtCues;
  int _builtCuesLength = -1;
  List<int> _builtVisibleIndexes = const <int>[];

  /// 逐行收藏判定（代表行 raw 下标 → 收藏否），一次整表构建内有效：计数、行高、行渲染共用一次谓词调用。
  /// 收藏变化的契约见 [_rowExtentMemo]。
  final Map<int, bool> _favoritedByRaw = <int, bool>{};
  int _hoveredIndex = -1;

  /// M3E：焦点落在哪一行（含行内动作钮）——聚焦时行尾动作叠层常显，手柄 / Tab 能
  /// 走到它们（BUG-2040 之后列表只在用户把焦点带进来时才有焦点）。
  int _focusWithinIndex = -1;

  /// 本帧的列表排法（[VideoSubtitleJumpPanel.resolvedListLayout]；
  /// [VideoSubtitleListLayout.m3e] 是 M3E 中性深色贴边列），测量与渲染同源。
  VideoSubtitleListLayout _listLayout = VideoSubtitleListLayout.classic;
  late bool _autoScroll = widget.initialAutoScroll;

  /// 「点字幕查词」当前开关（见 [VideoSubtitleJumpPanel.initialTapLookup]）。
  late bool _tapLookup = widget.initialTapLookup;

  /// 「显示特效字幕」当前开关（见 [VideoSubtitleJumpPanel.initialShowEffects]）。
  late bool _showEffects = widget.initialShowEffects;

  /// 本面板此刻生效的查词回调：关掉「点字幕查词」后视同调用方没接查词——行文本不登记
  /// 命中、点按与悬停都不查词，整行点按回到纯跳转（与无查词能力的历史行为同一条路）。
  void Function(AudioCue cue, int graphemeIndex, Rect charRect)?
  get _lookupCue => _tapLookup ? widget.onLookupCue : null;
  bool _scrollPostFrameScheduled = false;
  // BUG-878：字号档位以持久化初值为种子（clamp 防越界），不再每次重开都回默认档。
  late int _fontScaleIndex = widget.initialFontScaleIndex.clamp(
    0,
    _kFontScaleSteps.length - 1,
  );
  late VideoSubtitleListFilter _filter = widget.initialFilter;

  /// BUG-878：Ctrl / ⌘ 是否按住。按住时列表滚动物理改为 [NeverScrollableScrollPhysics]，
  /// 让 Ctrl+滚轮只缩字号而不同时滚动列表（裸滚轮仍正常滚列表，浏览器式缩放）。由
  /// [_handleHardwareKey]（挂在 [HardwareKeyboard]）同步键状态；纯读修饰键、绝不消费按键。
  bool _zoomModifierHeld = false;

  /// BUG-879：列表行 Shift-悬停查词节流锚（与画面字幕 overlay `_lastShiftHoverPos` /
  /// `_handleShiftHover` 同构、与阅读器 8px 阈值同源）。[Offset.zero] / 空句 / -1 表示未进入
  /// （松开 Shift / 离开行时复位），下次按 Shift 进入即触发；命中同一 cue 同一 grapheme 且
  /// 移动未越阈值时短路去重，避免每帧 hover 重复查词。
  Offset _lastRowHoverPos = Offset.zero;
  Object? _lastRowHoverCueKey;
  int _lastRowHoverGrapheme = -1;

  /// 列表行 Shift-悬停查词的移动节流阈值（像素平方，与 overlay `_kShiftHoverThresholdPx`=8
  /// 同构）。
  static const double _kRowHoverThresholdPx = 8;

  /// 行内复制刚成功的那一行（raw 下标），[kCopyFeedbackDuration] 后回落 null。
  ///
  /// BUG-2093：状态归面板，不归行内的 [StatefulWidget]：行滚出视口再滚回来会重建，「已复制」
  /// 瞬态不该跟着清零；顺带「同一时刻只有一行是 ✓」（点 B 时 A 立刻复位）。
  int? _copiedRawIndex;
  Timer? _copyFeedbackTimer;

  /// 挂载着的行（按代表行 raw 下标）：跟随滚动据此拿到目标行，精确
  /// [FushiFocusScroll.ensureVisible]。
  final FushiMountedRows<int> _mountedRows = FushiMountedRows<int>();

  /// BUG-874：当前已构建（可见）行的文本 [RenderParagraph] 命中登记表，键为 ListView.builder
  /// 的 **builder 下标 i**（同一时刻每 i 唯一，稳定不撞 GlobalKey）。逐行在 [_buildRow] 里把
  /// 行文本 [RichText] 的 [GlobalKey]（[_rowTextKeys]）与所属 cue（[_rowHitCues]）登记进来；
  /// [_hitTestRows] 遍历本表、用各行 RenderParagraph 反查全局坐标命中的字符。行滚出屏后
  /// element 卸载、`currentContext` 为 null，自动跳过（不残留误命中）；[_rowHitCues] 每帧 build
  /// 前清空、仅当帧真正构建的行回填，保证不会读到旧 cue。
  final Map<int, GlobalKey> _rowTextKeys = <int, GlobalKey>{};
  final Map<int, AudioCue> _rowHitCues = <int, AudioCue>{};
  List<AudioCue>? _cachedCues;
  int _cachedCuesLength = -1;
  VideoSubtitleListFilter? _cachedFilter;

  /// [_cachedVisibleIndexes] 算出时的「显示特效字幕」开关（缓存键的一部分）。
  /// 「显示特效字幕」开着时各代表行的特效富文本（[subtitleListEffectSpan]，null = 本行
  /// 不着色）。与 dedup 表同生命周期（[_clearCueCaches] 一起清）；span 不含基础样式，
  /// 字号 / 当前行配色变化不用作废。
  final Map<int, InlineSpan?> _cachedEffectSpanByRaw = <int, InlineSpan?>{};
  List<int> _cachedVisibleIndexes = const <int>[];
  Map<int, int> _cachedVisibleIndexByRawIndex = const <int, int>{};

  /// BUG-841：特效叠加 / 多层 ASS 用多条 Dialogue 事件渲染**同一句可见文本**（不同
  /// layer / style / 位置做描边、辉光、逐字变色等特效），画面 overlay 有意全渲染各层
  /// （TODO-1312），但字幕列表按 `(startMs, 文本)` 折叠这些重复，只保留首条**代表行**，
  /// 一句话不再在列表里出现多行。双语（同时间、文本不同）文本不同不折叠，日/中各占一行。
  /// [_cachedDedupIndexes] 是代表行的 raw 下标（升序，`setCues` 已排序）；
  /// [_cachedRepresentativeByRaw] 把**每个** raw 下标（含被折叠的重复）映射到其代表行的
  /// raw 下标，供当前播放句落在重复项时把高亮 / 自动滚动定位到那唯一渲染的代表行。
  List<AudioCue>? _cachedDedupCues;
  int _cachedDedupCuesLength = -1;
  List<int> _cachedDedupIndexes = const <int>[];
  Map<int, int> _cachedRepresentativeByRaw = const <int, int>{};

  /// TODO-1384：代表行 raw → 该行的**合成整句 cue**（ASS 逐字卡拉OK 事件合并，判据见
  /// [mergePerCharacterCueGroups]）。与 [_cachedDedupCues] 同生命周期、同一次遍历刷新。
  /// 非逐字行不在表内，[_rowCue] 回落原 cue（既有行为逐像素不变）。
  Map<int, AudioCue> _cachedMergedByRep = const <int, AudioCue>{};

  /// 代表行 raw → 逐字组成员（拼接顺序），与 [_cachedMergedByRep] 同一次遍历刷新。
  Map<int, List<AudioCue>> _cachedMergedMembersByRep =
      const <int, List<AudioCue>>{};

  /// 行高测量缓存（BUG-1034）：库级共享的 [videoSubtitleRowExtentCache]，见
  /// [_rowExtentForCue]。
  VideoSubtitleRowExtentCache get _rowExtentCache =>
      videoSubtitleRowExtentCache;

  /// 测量用的排版环境，[build] 每帧从 context 刷新；初始滚动偏移在首次
  /// [didChangeDependencies] 里先同步一次再估算（`initState` 里读不了 context）。
  TextDirection _textDirection = TextDirection.ltr;
  TextScaler _textScaler = TextScaler.noScaling;
  TextStyle _defaultTextStyle = const TextStyle();

  /// M3E 列表上下渐隐是否开启（滚动极值处关闭，防止首句 / 末句被渐隐切暗）。
  final ValueNotifier<({bool top, bool bottom})> _m3eEdgeFade =
      ValueNotifier<({bool top, bool bottom})>((top: false, bottom: false));

  double get _fontScaleSteps => _kFontScaleSteps[_fontScaleIndex];

  double get _effectiveFontSize => widget.fontSize * _fontScaleSteps;

  /// 列表里是否出现**小时级**时间戳（TODO-1200）：cue 升序（`setCues` 保证），故最后一条
  /// cue 的起始时间即最大值，>= 1 小时才需要 `h:mm:ss` 宽列；空列表按无小时（窄列）。用它
  /// 让 [_timestampColumnWidth] 只在真有小时级时间戳时才取宽列，短视频用窄列消除空隙。
  bool get _hasHourTimestamps {
    final List<AudioCue> cues = widget.controller.cues;
    if (cues.isEmpty) return false;
    return cues.last.startMs >= 3600 * 1000;
  }

  /// 时间戳列宽度（TODO-567 / TODO-1200）：内容自适应，见 [subtitleTimestampColumnWidth]。
  /// 短视频（无小时级时间戳）取窄列消除时间戳与文本间的「奇怪空隙」并把宽度还给文本列，
  /// 达到 1 小时才取宽列容下 `h:mm:ss`。配合时间戳 Text 单行不换行（`maxLines:1` /
  /// `softWrap:false`），列内容永不溢出到文本列。
  double get _timestampColumnWidth => subtitleTimestampColumnWidth(
    _effectiveFontSize,
    _hasHourTimestamps,
    textScaler: _textScaler,
  );

  /// 行内字幕文本列的可用宽度（与 [_buildRow] 的实际布局同源，见 [subtitleRowTextWidth]）。
  double _rowTextWidth(double rowWidth, {bool favorited = false}) {
    if (_listLayout == VideoSubtitleListLayout.m3e) {
      final double width =
          rowWidth -
          _kM3eRowPadLeft -
          _kM3eRowPadRight -
          _timestampColumnWidth -
          kSubtitleRowTimestampGap -
          (favorited ? _m3eStarSize + _kM3eStarGap : 0) -
          (_m3eActionColumn ? _m3eActionColumnWidth + _kM3eStarGap : 0);
      return width < 48 ? 48 : width;
    }
    final double width =
        subtitleRowTextWidth(
          rowWidth: rowWidth,
          effectiveFontSize: _effectiveFontSize,
          timestampColumnWidth: _timestampColumnWidth,
        ) +
        subtitleRowActionsWidth(_effectiveFontSize) -
        _classicActionsWidth;
    return width < 48 ? 48 : width;
  }

  /// 列表行实际拿到的宽度（与 `itemExtentBuilder` 的 crossAxisExtent 同源）：M3E 列表
  /// 左右内缩 [_kM3eListPaddingH]（右侧安全区不在 [VideoSubtitleJumpPanel.width] 里）。
  /// 自动滚动的估算必须用同一个宽度，否则行高缓存会在两种宽度之间来回作废。
  double get _listRowWidth => _listLayout == VideoSubtitleListLayout.m3e
      ? widget.width - 2 * _kM3eListPaddingH
      : widget.width;

  /// M3E 收藏星的尺寸（收藏行右上角常驻，正文右侧为它让位）。
  double get _m3eStarSize => _effectiveFontSize - 1;

  /// M3E 行尾动作（跳转 / 复制 / 收藏）是否占一列独立的列宽（反馈 otakuDt：动作浮在
  /// 句尾上，被盖住的词点不了查词，例如「チャート」）。桌面有悬停，动作随悬停出现，
  /// 必须给它留出自己的一列、正文不进这一列；触屏没有悬停（动作走长按菜单），不留列，
  /// 窄屏不白白少掉一截正文宽。
  ///
  /// 全屏浏览器里长按改成制卡，触屏也要有行尾「⋯」，所以那一列总在。
  bool get _m3eActionColumn => isDesktopPlatform || widget.browser != null;

  /// 动作列宽：三枚 [SubtitleTranscriptAction]（图标 + 四周 2 的内边距）；浏览器里桌面
  /// 多一枚制卡，触屏只有一枚「⋯」。
  double get _m3eActionColumnWidth => _browserMoreOnly
      ? _kBrowserMoreExtent
      : _rowActionCount * (_effectiveFontSize + 2 + 4);

  /// 经典行尾动作占的宽度（与 M3E 动作列同一套枚数）。
  double get _classicActionsWidth => _m3eActionColumnWidth;

  int get _rowActionCount => widget.browser == null ? 3 : 4;

  /// 触屏浏览器：行尾只有「⋯」，其余动作在它的菜单里。
  bool get _browserMoreOnly => widget.browser != null && !isDesktopPlatform;

  /// 副字幕那一行的样式（测量与渲染同一份，BUG-1034）。
  TextStyle _secondaryTextStyle({Color? color}) => _rowTextStyle(
    bold: false,
    color: color,
  ).copyWith(fontSize: _effectiveFontSize * 0.86);

  String _secondaryTextOf(AudioCue cue) =>
      widget.browser?.secondaryTextOf(cue) ?? '';

  /// M3E 时间戳胶囊的文字样式。测量与渲染**同一份**（显式行高 + 字重），不吃
  /// DefaultTextStyle 的行高——否则单行行里胶囊比测得的高 2px，整行 RenderFlex
  /// 溢出、胶囊被裁。
  TextStyle _m3eChipTextStyle({Color? color}) => TextStyle(
    color: color,
    fontSize: _effectiveFontSize - 1,
    height: 1.25,
    fontWeight: FontWeight.w500,
    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
  );

  /// 胶囊文字统一的行高行为（测量与渲染同源）。
  static const TextHeightBehavior _kM3eChipHeightBehavior =
      TextHeightBehavior();

  /// 行内字幕文本的样式。测量（[_measureRowExtent]）与渲染（[_buildRowText]）共用，
  /// 保证 `itemExtentBuilder` 给出的行高与真实换行结果一致（BUG-1034）。
  /// [VideoSubtitleJumpPanel.fontFamily] 同时进测量与渲染：字体换了字宽就变，
  /// 换行结果跟着变，而 `itemExtentBuilder` 是硬约束——两者不同源会把长句裁掉
  /// （BUG-1034 的原始故障形态）。
  TextStyle _rowTextStyle({required bool bold, Color? color}) =>
      _defaultTextStyle.merge(
        subtitleTranscriptTextStyle(
          color: color,
          fontSize: _effectiveFontSize,
          selected: bold,
          fontFamily: widget.fontFamily,
        ),
      );

  /// 一行**真实**高度（BUG-1034）。
  ///
  /// 旧实现按「文本长度 ÷ 每行估算字数」推行数（`字号 × 0.95` 当字宽），再乘行高当作
  /// `itemExtentBuilder` 的返回值。但 `ListView` 的 `itemExtentBuilder` 不是提示而是**硬约束**：
  /// 行拿到的就是这个高度，多出来的文本直接被裁掉。而那套估算复现不了 Flutter 的真实断行
  /// —— 全角字宽是 1em（不是 0.95em）、日文禁则会把行首的小假名 / 标点挤到下一行、选中行
  /// 还会加粗——于是长句实际换成 N+1 行、extent 只给了 N 行，末行被拦腰切掉（用户截图里
  /// 当前播放行的「ら」只露出上半截）。
  ///
  /// 根治：用 [TextPainter] 按与渲染**完全相同**的样式、字宽约束、textScaler 真跑一次
  /// 布局，拿 `painter.height` 当真值；同时把行内其它子项（勾选框 / 动作图标 / 时间戳）的
  /// 高度纳入取最大值，因为 `Row` 的高度是子项高度的最大值。结果按「文本 + 是否加粗」缓存，
  /// 宽度、字号或 textScaler 变化时整体作废——`SliverVariedExtentList` 每次布局都要遍历
  /// 全部条目累加 maxScrollExtent，没有缓存会把 TextPainter 跑进每一帧。
  double _rowExtentForCue(
    AudioCue cue,
    double rowWidth, {
    required bool bold,
    required bool favorited,
    InlineSpan? effectSpan,
  }) {
    // 排版环境签名：宽度 / 字号 / textScaler / 字体 / 书写方向 / 时间戳列宽任一
    // 变化，旧行高全部作废（M3E / 经典两种行几何靠 key 前缀区分，可以并存）。
    _rowExtentCache.bind((
      width: rowWidth,
      fontSize: _effectiveFontSize,
      scaler: _textScaler,
      fontFamily: widget.fontFamily,
      defaultFontFamily: _defaultTextStyle.fontFamily,
      defaultLetterSpacing: _defaultTextStyle.letterSpacing,
      defaultWordSpacing: _defaultTextStyle.wordSpacing,
      defaultFontWeight: _defaultTextStyle.fontWeight,
      m3eActionColumn: _m3eActionColumn,
      direction: _textDirection,
      timestampColumnWidth: _timestampColumnWidth,
    ));
    // M3E：收藏行在时间戳胶囊下多一颗星，行高可能变高——收藏态进缓存键。
    final bool starred =
        favorited && _listLayout == VideoSubtitleListLayout.m3e;
    // 特效着色（粗体 / 斜体会改字宽）进键：同文本的纯文本行与着色行各量各的。
    final String effectKey = effectSpan == null
        ? ''
        : 'e${effectSpan.hashCode}';
    // 浏览器行多一行副字幕、动作列宽也不同，与侧栏的行各量各的。
    final String secondary = _secondaryTextOf(cue);
    final String browserKey = widget.browser == null ? '' : 'b$secondary\u0001';
    final String key =
        '${_listLayout == VideoSubtitleListLayout.m3e ? 'm' : 'c'}${bold ? 1 : 0}${starred ? 1 : 0}$effectKey$browserKey\u0000${cue.text}';
    final double? cached = _rowExtentCache[key];
    if (cached != null) return cached;
    final double extent = _measureRowExtent(
      cue.text,
      rowWidth,
      bold,
      favorited: starred,
      effectSpan: effectSpan,
      secondary: secondary,
    );
    _rowExtentCache.store(key, extent);
    return extent;
  }

  /// 本次构建的列表行高备忘（video-23），按**可见行下标**存。
  ///
  /// `itemExtentBuilder` 每次布局都要遍历全部行（算总滚动长度、首个子项偏移），
  /// 跟随播放的自动滚动动画里每帧都布局；而 [_rowExtentForCue] 每调一次都要拼
  /// 一条带整句正文的缓存键、M3E 下还要跑一遍收藏谓词。实测 1 万行时一帧要调
  /// 十几万次收藏谓词，帧耗时随行数线性涨。这里把一次构建内算过的行高按下标
  /// 记下：布局 / 滚动帧只读数组。
  ///
  /// 生命期 = 一次整表构建：两个列表构建点（经典 / M3E）进来先 [_beginListBuild]，
  /// 字号 / 字体 / 宽度档位这些会改行高的输入都经 setState 重建，自然换一份新备忘；
  /// 同一次构建里行高与已构建的行严格一致。行宽（父级只改约束）作备忘键，变了整份作废。
  /// 换句（加粗改断行，[_isRowBold]）不重建面板，由 [_applyCueMarker] 只作废旧行与新行。
  ///
  /// 收藏态（M3E 收藏行多一颗星）与 [_favoritedByRaw] 一样靠重建作废：[isCueFavorited] 是
  /// 谓词、没有版本号可做键，逐行调它正是本备忘要省掉的开销。契约：收藏变化必须
  /// 让面板重建（页面层 toggle 收藏后 setState，面板随之重建）；列表自己触发的收藏
  /// 由 [_favoriteCue] 核对。
  List<double?> _rowExtentMemo = const <double?>[];
  List<int>? _rowExtentMemoIndexes;
  double? _rowExtentMemoWidth;

  /// 整表构建的开头：上一次构建的行高备忘与收藏判定作废，当前行与控制器对齐。
  /// 返回本次的可见行。
  List<int> _beginListBuild(List<AudioCue> cues) {
    _rowExtentMemoIndexes = null;
    _favoritedByRaw.clear();
    _currentRawRow = _representativeRaw(widget.controller.currentCueIndex);
    _builtCues = cues;
    _builtCuesLength = cues.length;
    return _builtVisibleIndexes = _visibleCueIndexes(cues);
  }

  bool _isRowFavorited(List<AudioCue> cues, int rawIndex) =>
      _favoritedByRaw.putIfAbsent(
        rawIndex,
        () => widget.isCueFavorited(_rowCue(cues, rawIndex)),
      );

  /// 可见行 [visibleIndex] 的行高：本次构建内同一份 [visibleIndexes]、同一行宽下
  /// 只量一次（见 [_rowExtentMemo]）。
  double _visibleRowExtent(
    List<AudioCue> cues,
    List<int> visibleIndexes,
    int visibleIndex,
    double rowWidth,
  ) {
    if (!identical(visibleIndexes, _rowExtentMemoIndexes) ||
        rowWidth != _rowExtentMemoWidth ||
        _rowExtentMemo.length != visibleIndexes.length) {
      _rowExtentMemoIndexes = visibleIndexes;
      _rowExtentMemoWidth = rowWidth;
      _rowExtentMemo = List<double?>.filled(visibleIndexes.length, null);
    }
    final double? memo = _rowExtentMemo[visibleIndex];
    if (memo != null) return memo;
    final int rawIndex = visibleIndexes[visibleIndex];
    final double extent = _rowExtentForCue(
      _rowCue(cues, rawIndex),
      rowWidth,
      bold: _isRowBold(rawIndex),
      favorited: _isRowFavorited(cues, rawIndex),
      effectSpan: _effectSpanForRow(cues, rawIndex),
    );
    _rowExtentMemo[visibleIndex] = extent;
    return extent;
  }

  double _measureRowExtent(
    String text,
    double rowWidth,
    bool bold, {
    bool favorited = false,
    InlineSpan? effectSpan,
    String secondary = '',
  }) {
    final double textWidth = _rowTextWidth(rowWidth, favorited: favorited);
    double textHeight = _measureTextHeight(
      text: text,
      style: _rowTextStyle(bold: bold),
      effectSpan: effectSpan,
      maxWidth: textWidth,
    );
    if (secondary.isNotEmpty) {
      textHeight +=
          _kBrowserSecondaryGap +
          _measureTextHeight(
            text: secondary,
            style: _secondaryTextStyle(),
            maxWidth: textWidth,
          );
    }
    if (_browserMoreOnly && textHeight < _kBrowserMoreExtent) {
      textHeight = _kBrowserMoreExtent;
    }
    // Row 高度 = 子项高度最大值：文本、时间戳单行、动作图标。
    double content = textHeight;
    _rowExtentCache.measurements++;
    final double timestampHeight = _rowExtentCache.timestampLineHeight ??=
        _measureTextHeight(
          text: '0:00',
          style: _defaultTextStyle.merge(
            TextStyle(fontSize: _effectiveFontSize - 1),
          ),
          maxWidth: double.infinity,
        );
    if (_listLayout == VideoSubtitleListLayout.m3e) {
      // M3E 行：行高 = max(时间戳胶囊高, 正文高, 收藏星, 桌面动作列高) + 内边距。
      // 胶囊高按渲染同款样式真量（[_m3eChipTextStyle]）。
      final double chip =
          _measureTextHeight(
            text: '0:00',
            style: _defaultTextStyle.merge(_m3eChipTextStyle()),
            maxWidth: double.infinity,
            heightBehavior: _kM3eChipHeightBehavior,
          ) +
          _kM3eChipPadVertical;
      if (content < chip) content = chip;
      if (favorited && content < _m3eStarSize) content = _m3eStarSize;
      if (_m3eActionColumn) {
        final double actionHeight = _effectiveFontSize + 6;
        if (content < actionHeight) content = actionHeight;
      }
      return _kM3eRowPadVertical + content + _kM3eRowGap;
    }
    if (content < timestampHeight) content = timestampHeight;
    final double actionHeight = _effectiveFontSize + 6;
    if (content < actionHeight) content = actionHeight;
    // BUG-2057：行高**只由内容决定**，不再另设保底下界。行内可点内容（时间戳单行、
    // 3 个动作图标）已经进了上面的取最大值，保底那一档纯粹是 asbplayer 版列表
    // `static const double _itemExtent = 56` 的遗留：改自适应行高时把它留成了
    // `56 * 字号档` 的下界，于是默认字号下 1 行（16+17.5=33.5）和 2 行（16+35=51）
    // 双双被抬到 56——两种行一样高，单行行里 65% 是空白。英文译文最常只占 1 行，
    // 用户看到的就是「英语的上下间距特别高」。
    return kSubtitleRowPaddingVertical + content;
  }

  double _measureTextHeight({
    required String text,
    required TextStyle style,
    required double maxWidth,
    TextHeightBehavior? heightBehavior,
    InlineSpan? effectSpan,
  }) {
    final TextPainter painter = TextPainter(
      // 与 [SubtitleTranscriptText] 渲染特效行同构：特效 span 挂在行样式之下，方向取自内容。
      text: effectSpan == null
          ? TextSpan(text: text, style: style)
          : TextSpan(style: style, children: <InlineSpan>[effectSpan]),
      textAlign: TextAlign.start,
      textDirection: contentTextDirection(text),
      textScaler: _textScaler,
      textHeightBehavior: heightBehavior,
      maxLines: null,
    );
    try {
      painter.layout(maxWidth: maxWidth);
      return painter.height;
    } finally {
      painter.dispose();
    }
  }

  /// 行是否按「当前播放」加粗——加粗会改变断行，故行高测量必须同步判定
  /// （与 [_buildRowText] 的 `selected` 同源，BUG-1034）。
  bool _isRowBold(int rawIndex) => rawIndex == _currentRawRow;

  double _estimatedScrollOffsetForVisibleIndex(
    int visibleIndex,
    List<int> visibleIndexes,
    List<AudioCue> cues,
    double rowWidth,
  ) {
    double offset = 0;
    for (int i = 0; i < visibleIndex; i++) {
      offset += _visibleRowExtent(cues, visibleIndexes, i, rowWidth);
    }
    return offset;
  }

  /// 跟随与句间弱高亮共享一次定位。首句之前可以定位第一行，但没有「上一句」。
  /// 播放中的强高亮与粗体仍只认控制器命中的句子，不影响画面字幕。
  /// 列表定位与空档判定使用同一条经调轴的字幕时钟。
  int? get _cuePositionMs => subtitleListPositionMs(widget.controller);

  ({int active, int previous, int nearest}) _readCueMarker() {
    final List<AudioCue> cues = widget.controller.cues;
    final int active = widget.controller.currentCueIndex;
    final int? position = _cuePositionMs;
    final int nearest = resolveFollowCueIndex(
      cues: cues,
      currentCueIndex: active,
      positionMs: position,
      follow: true,
    );
    final bool hit = active >= 0 && active < cues.length;
    final bool afterCue =
        !hit &&
        nearest >= 0 &&
        position != null &&
        cues[nearest].endMs <= position;
    return (
      active: hit ? active : -1,
      previous: afterCue ? nearest : -1,
      nearest: nearest,
    );
  }

  int _followCueIndex() => _autoScroll ? _cueMarker.nearest : _cueMarker.active;

  bool _isPreviousRow(int rawIndex) =>
      _cueMarker.previous >= 0 &&
      rawIndex == _representativeRaw(_cueMarker.previous);

  @override
  void initState() {
    super.initState();
    _cueMarker = _readCueMarker();
    _lastControllerCueIndex = _followCueIndex();
    _lastSubtitleCuesLoading = widget.controller.isSubtitleCuesLoading;
    _currentRawRow = _representativeRaw(widget.controller.currentCueIndex);
    // 滚动控制器在首次 [didChangeDependencies] 里建：初始偏移要按**真实**的行形态
    // （M3E / 经典）与排版环境估算，这些只能从 context 读。
    _attachPlaybackListeners();
    _listenSearchRequests();
    listenTo(PaintingBinding.instance.systemFonts, _onSystemFontsChanged);
    // PR#1032 审查 B1：挂载即对齐水位线。Ctrl+F 在列表关着时按下，页面会先开列表再立刻 +1，
    // 而面板要到下一帧才 mount —— 那一刻 notifier 上零监听者。只靠 addListener 的边沿
    // 通知必然丢掉这次请求（症状：第一次 Ctrl+F 只把列表开出来，要再按一次才出搜索框）。
    // 这里直接读当前值补齐；仍在 initState，不能 setState，故直接落 [_searchOpen]，
    // 首帧就带搜索态构建。
    _syncSearchRequests(duringInit: true);
    // BUG-878：跟踪 Ctrl / ⌘ 键状态，供 Ctrl+滚轮缩字号时把列表滚动物理切成禁滚。
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    onTeardown(
      () => HardwareKeyboard.instance.removeHandler(_handleHardwareKey),
    );
    onTeardown(_m3eEdgeFade.dispose);
    _scheduleScrollToCurrentCue();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scrollControllerCreated) return;
    _scrollControllerCreated = true;
    // 反馈 C9uvk6cMxF（字幕栏打开卡）：初始偏移以前在 initState 里按默认的经典行
    // 形态、默认排版环境估算——生产上是 M3E 面板，于是打开时先按经典几何把当前句
    // 之前的几百行量一遍，首帧 build 再按 M3E 几何整批重量（还会把共享行高缓存来回
    // 作废），偏移也是错的、要靠帧后滚动再纠正。这里先同步真实环境再估算。
    _syncLayoutEnvironment(context);
    _scrollController = ScrollController(
      initialScrollOffset: _initialScrollOffsetForCurrentCue(),
    );
  }

  bool _scrollControllerCreated = false;

  /// 从 context 同步行高测量所需的排版环境（书写方向 / 文字缩放 / 行形态）。测量与
  /// 渲染必须同源（BUG-1034），[build] 与首次 [didChangeDependencies] 共用。
  void _syncLayoutEnvironment(BuildContext context) {
    _textDirection = Directionality.of(context);
    _textScaler = MediaQuery.textScalerOf(context);
    _defaultTextStyle = DefaultTextStyle.of(context).style;
    // 行高缓存 key 带 M3E / 经典前缀，切换形态不必作废。
    _listLayout = VideoSubtitleJumpPanel.resolvedListLayout(
      context,
      layout: widget.layout,
    );
  }

  void _updateM3eEdgeFade(ScrollMetrics metrics) {
    final bool fadeTop = metrics.pixels > 0.5;
    final bool fadeBottom = metrics.maxScrollExtent - metrics.pixels > 0.5;
    final ({bool top, bool bottom}) next = (top: fadeTop, bottom: fadeBottom);
    if (_m3eEdgeFade.value != next) {
      _m3eEdgeFade.value = next;
    }
  }

  /// BUG-878：同步 Ctrl / ⌘ 修饰键状态（纯观察、恒返回 false 不消费按键，不干扰任何快捷键
  /// 或播放器键盘操作）。修饰键变化时 setState 让 [build] 切换 ListView 的滚动物理，使
  /// Ctrl+滚轮期间列表不滚动、只缩字号。
  bool _handleHardwareKey(KeyEvent event) {
    final bool held =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (held != _zoomModifierHeld && mounted) {
      setState(() => _zoomModifierHeld = held);
    }
    return false;
  }

  /// BUG-878：Ctrl / ⌘ + 鼠标滚轮缩放行字号（浏览器式，与 app 界面缩放偏好一致）。裸滚轮
  /// 仍走 ListView 正常滚动列表（[_zoomModifierHeld] 为真时 [build] 才把物理切成禁滚，避免
  /// 缩放与滚动同时发生）。上滚（`dy < 0`）放大、下滚缩小，步进复用 [_stepFont]（含 clamp
  /// 与持久化）。非缩放修饰键 / 非滚轮信号一律忽略，交回列表滚动。
  void _handleZoomWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    // 以平台真实修饰键状态为准（Ctrl 抬起落在 WebView2 / 别的窗口时缓存会卡在按下，
    // 反馈 TpKspDUst7）；卡住的「按下」顺手解除，列表恢复可滚。
    if (!isZoomModifierPressed()) {
      if (_zoomModifierHeld && mounted) {
        setState(() => _zoomModifierHeld = false);
      }
      return;
    }
    if (event.scrollDelta.dy == 0) return;
    _stepFont(event.scrollDelta.dy < 0 ? 1 : -1);
  }

  /// BUG-879：字幕列表 Shift-悬停查词（面板级单一入口，复用 [_hitTestRows] 的 RenderParagraph
  /// 反查——不为每次 hover 新建 TextPainter 重排整行，与画面字幕 overlay 的几何反查一样轻，
  /// 消除「列表查词比画面字幕卡」）。门控（开了「悬停即查词」则纯悬停、否则按住 Shift）+
  /// 8px 阈值 + 同 cue 同 grapheme 短路去重都与 overlay `_handleShiftHover` 同构。命中经
  /// [VideoSubtitleJumpPanel.onLookupCue] → 页面 `_handleSubtitleListLookup` → `_lookupAt`。
  void _handleListShiftHover(PointerHoverEvent event) {
    final void Function(AudioCue, int, Rect)? onLookup = _lookupCue;
    if (onLookup == null) return;
    if (!widget.hoverAutoLookupEnabled &&
        !widget.hoverLookupModifier.isPressed()) {
      // 未开「悬停即查词」且未按 Shift：复位节流锚，下次按 Shift 进入即触发。
      _lastRowHoverPos = Offset.zero;
      _lastRowHoverCueKey = null;
      _lastRowHoverGrapheme = -1;
      return;
    }
    final SubtitleListHit? hit = _hitTestRows(event.position);
    if (hit == null) return;
    final double dx = event.position.dx - _lastRowHoverPos.dx;
    final double dy = event.position.dy - _lastRowHoverPos.dy;
    final bool sameChar =
        identical(_lastRowHoverCueKey, hit.cue) &&
        hit.graphemeIndex == _lastRowHoverGrapheme;
    if (sameChar &&
        dx * dx + dy * dy < _kRowHoverThresholdPx * _kRowHoverThresholdPx) {
      return;
    }
    _lastRowHoverPos = event.position;
    _lastRowHoverCueKey = hit.cue;
    _lastRowHoverGrapheme = hit.graphemeIndex;
    onLookup(hit.cue, hit.graphemeIndex, hit.anchorRect);
  }

  @override
  void didUpdateWidget(covariant VideoSubtitleJumpPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _attachPlaybackListeners();
      _cueMarker = _readCueMarker();
      _lastControllerCueIndex = _followCueIndex();
      _lastSubtitleCuesLoading = widget.controller.isSubtitleCuesLoading;
      _lastScrolledIndex = -1;
      _scheduleScrollToCurrentCue();
    }
    // PR#1032 审查 B1：换了请求通道就重挂监听并重新对齐水位线（新通道可能已经有未服务的请求）。
    if (oldWidget.searchRequests != widget.searchRequests) {
      _listenSearchRequests();
      _handledSearchRequests = 0;
      _syncSearchRequests();
    }
    _clearCueCaches();
  }

  @override
  void dispose() {
    // BUG-874：面板卸载（侧栏隐藏）时解绑命中句柄，避免 barrier 调到已失效的实现。
    widget.hitTester?.unbind();
    // BUG-2093：回落定时器随面板一起死，否则到点 setState 打到已 dispose 的 State。
    _copyFeedbackTimer?.cancel();
    releaseResources();
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _rowSignal.dispose();
    _extentSignal.dispose();
    super.dispose();
  }

  /// 记下「第 [rawIndex] 行刚复制成功」，[kCopyFeedbackDuration] 后自动回落。维持期内
  /// 再复制（同行或换行）重新计时。BUG-2093：见 [_copiedRawIndex]。
  void _markCueCopied(int rawIndex) {
    _copyFeedbackTimer?.cancel();
    _copyFeedbackTimer = Timer(kCopyFeedbackDuration, () => _setCopied(null));
    _setCopied(rawIndex);
  }

  void _setCopied(int? rawIndex) {
    if (_copiedRawIndex == rawIndex) return;
    _copiedRawIndex = rawIndex;
    _rowSignal.notify();
  }

  void _setHovered(int index, {required bool inside}) {
    if (inside == (_hoveredIndex == index)) return;
    _hoveredIndex = inside ? index : -1;
    _rowSignal.notify();
  }

  void _setFocusWithin(int index, {required bool inside}) {
    if (inside == (_focusWithinIndex == index)) return;
    _focusWithinIndex = inside ? index : -1;
    _rowSignal.notify();
  }

  /// 列表自己触发的收藏：页面层改完收藏会让面板重建；没重建的调用方在这里补上，否则按行缓存的
  /// 判定会一直停在旧值。
  Future<void> _favoriteCue(AudioCue cue, int rawIndex) async {
    await widget.onFavoriteCue(cue);
    if (!mounted) return;
    if (_favoritedByRaw[rawIndex] != widget.isCueFavorited(cue)) {
      setState(() {});
    }
  }

  /// BUG-874：按全局坐标反查当前可见行里命中的字符，返回 `(cue, grapheme, charRect)`。
  /// 供 [VideoSubtitleListHitTester] 绑定给查词浮层 dismiss barrier。无查词能力 / 无命中
  /// 返回 null（barrier 落回原 dismiss）。遍历 [_rowTextKeys]：滚出屏的行 `currentContext`
  /// 为 null 自动跳过；先粗判点落在哪行的段落框内，再逐字符精查。
  SubtitleListHit? _hitTestRows(Offset globalPos, {bool exactOnly = false}) {
    if (_lookupCue == null || _rowHitCues.isEmpty) return null;
    for (final MapEntry<int, GlobalKey> entry in _rowTextKeys.entries) {
      final AudioCue? cue = _rowHitCues[entry.key];
      if (cue == null) continue;
      final RenderObject? ro = entry.value.currentContext?.findRenderObject();
      if (ro is! RenderParagraph || !ro.attached) continue;
      final Offset local = ro.globalToLocal(globalPos);
      if (!(Offset.zero & ro.size).contains(local)) continue;
      final SubtitleListCharHit? hit = subtitleListCharHitFromParagraph(
        ro,
        cue.text,
        localPosition: local,
        globalPosition: globalPos,
        exactOnly: exactOnly,
      );
      if (hit == null) continue;
      return (
        cue: cue,
        graphemeIndex: hit.graphemeIndex,
        charRect: hit.charRect,
        anchorRect: hit.anchorRect,
      );
    }
    return null;
  }

  void _attachPlaybackListeners() {
    listenTo(widget.controller, _onControllerChanged, slot: #controller);
    listenTo(
      widget.controller.positionMsListenable,
      _onPositionChanged,
      slot: #position,
    );
  }

  /// 字体在运行期装好 / 换掉：字宽变了，行文本自己会重排，按旧字宽量的行高也要整份作废——换句只重量两行，
  /// 不重建就一直拿旧行高裁掉多出来的那行（BUG-1034）。行高变了偏移也跟着变，当前句重新居中。
  void _onSystemFontsChanged() {
    setState(() => _lastScrolledIndex = -1);
    _scheduleScrollToCurrentCue();
  }

  // 在两个空档之间跳转时，控制器的命中仍是 -1，只有位置推送会到。
  // 普通播放仍在同一空档时跳过定位，避免每帧扫描整条字幕轨。
  void _onPositionChanged() {
    final VideoPlayerController controller = widget.controller;
    if (controller.currentCueIndex >= 0 || controller.cues.isEmpty) return;
    final int? ms = _cuePositionMs;
    final int previous = _cueMarker.previous;
    final List<AudioCue> cues = controller.cues;
    if (ms != null) {
      if (previous < 0 && ms < cues.first.startMs) return;
      if (previous >= 0 &&
          previous < cues.length &&
          ms >= cues[previous].endMs &&
          (previous + 1 == cues.length || ms < cues[previous + 1].startMs)) {
        return;
      }
    }
    _onControllerChanged();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final marker = _readCueMarker();
    final bool markerChanged = marker != _cueMarker;
    _cueMarker = marker;
    final int currentIndex = _followCueIndex();
    final bool cuesLoading = widget.controller.isSubtitleCuesLoading;
    final bool cueChanged = currentIndex != _lastControllerCueIndex;
    final bool loadingChanged = cuesLoading != _lastSubtitleCuesLoading;
    final List<AudioCue> cues = widget.controller.cues;
    final bool cuesReplaced =
        !identical(cues, _builtCues) || cues.length != _builtCuesLength;
    if (!markerChanged && !cueChanged && !loadingChanged && !cuesReplaced) {
      return;
    }
    _lastControllerCueIndex = currentIndex;
    _lastSubtitleCuesLoading = cuesLoading;
    if (loadingChanged || cuesReplaced || _favoriteRowsChanged(cues)) {
      setState(() {});
    } else {
      _applyCueMarker(cues);
    }
    if (cueChanged) _scheduleScrollToCurrentCue();
  }

  /// 收藏档的成员是不是与画着的不同了。收藏谓词可以在面板不重建的情况下变（TODO-632 / BUG-359），
  /// 收藏档的列表成员由它决定，所以这一档换句时重跑一遍谓词核对；全部档的成员与它无关。
  bool _favoriteRowsChanged(List<AudioCue> cues) {
    if (_filter != VideoSubtitleListFilter.favorites) return false;
    _favoritedByRaw.clear();
    return !listEquals(_visibleCueIndexes(cues), _builtVisibleIndexes);
  }

  /// 换句：只动旧的当前行与新的当前行。行的样子由 [_rowSignal] 逐行比对；加粗改断行，这两行的行高
  /// 重量一次，真变了才让列表重新布局。
  void _applyCueMarker(List<AudioCue> cues) {
    final int previousRow = _currentRawRow;
    // BUG-841：当前句可能是被折叠的重复项，高亮的是它的代表行（列表渲染的唯一行）。
    _currentRawRow = _representativeRaw(widget.controller.currentCueIndex);
    if (previousRow != _currentRawRow) {
      final bool moved = _remeasureRow(cues, previousRow);
      if (_remeasureRow(cues, _currentRawRow) || moved) _extentSignal.notify();
    }
    _rowSignal.notify();
  }

  /// 重量 [rawIndex] 行的行高（这次构建还没量过的不用管），返回变了没有。
  bool _remeasureRow(List<AudioCue> cues, int rawIndex) {
    final double? width = _rowExtentMemoWidth;
    if (rawIndex < 0 ||
        width == null ||
        !identical(_rowExtentMemoIndexes, _builtVisibleIndexes)) {
      return false;
    }
    final int visible = _visibleIndexForRawIndex(
      rawIndex,
      _builtVisibleIndexes,
    );
    if (visible < 0) return false;
    final double? before = _rowExtentMemo[visible];
    if (before == null) return false;
    _rowExtentMemo[visible] = null;
    return _visibleRowExtent(cues, _builtVisibleIndexes, visible, width) !=
        before;
  }

  void _scheduleScrollToCurrentCue() {
    if (!_autoScroll) return;
    if (_scrollPostFrameScheduled) return;
    _scrollPostFrameScheduled = true;
    schedulePostFrame((_) {
      _scrollPostFrameScheduled = false;
      if (mounted) _scrollToCurrentCueIfNeeded();
    });
    // 换到视口外的句子时没有一行要重建，不会自己排帧；帧后回调要有一帧才会跑。
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scrollToCurrentCueIfNeeded() {
    if (!_autoScroll) return;
    final int rawIndex = _followCueIndex();
    final List<AudioCue> cues = widget.controller.cues;
    if (rawIndex < 0 || rawIndex >= cues.length) return;
    // 用列表此刻画着的那份可见行：收藏档 / 搜索态重算会得到新列表，行高备忘随之整份作废。
    final List<int> visibleIndexes = _builtVisibleIndexes;
    // BUG-841：当前句若是被折叠的重复项，定位到其代表行（列表渲染的唯一行）。
    final int currentIndex = _representativeRaw(rawIndex);
    final int visibleIndex = _visibleIndexForRawIndex(
      currentIndex,
      visibleIndexes,
    );
    if (visibleIndex < 0 || visibleIndex == _lastScrolledIndex) return;
    if (!_scrollController.hasClients) return;
    _lastScrolledIndex = visibleIndex;
    // 自动跟随滚动：墨水屏 / 系统「减弱动态效果」下归零，直接到位。
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    const Curve curve = FushiMotion.enter;
    // 可变行高下优先用 ensureVisible 把当前行精确居中（alignment 0.5）；目标行已挂载
    // 才有 RenderObject。未挂载（在远处视口外）时先按估算行高粗滚使其进入视口、下一帧
    // 再精确居中（TODO-340）。
    final BuildContext? rowContext = _mountedRows.contextOf(currentIndex);
    if (rowContext != null) {
      FushiFocusScroll.ensureVisible(rowContext, duration: duration);
      return;
    }
    final double viewport = _scrollController.position.viewportDimension;
    final double rowWidth = _listRowWidth;
    final double rowOffset = _estimatedScrollOffsetForVisibleIndex(
      visibleIndex,
      visibleIndexes,
      cues,
      rowWidth,
    );
    final double rowExtent = _visibleRowExtent(
      cues,
      visibleIndexes,
      visibleIndex,
      rowWidth,
    );
    final double target = rowOffset - (viewport / 2) + (rowExtent / 2);
    final double clamped = target.clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    final double distance = (clamped - _scrollController.position.pixels).abs();
    final bool farAway = distance > viewport * 3;
    if (farAway) {
      _scrollController.jumpTo(clamped);
    } else {
      _scrollController.animateTo(clamped, duration: duration, curve: curve);
    }
    // 粗滚后下一帧目标行多半已挂载，再精确居中一次。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final BuildContext? settled = _mountedRows.contextOf(currentIndex);
      if (settled != null) {
        FushiFocusScroll.ensureVisible(settled, duration: duration);
      }
    });
  }

  void _toggleAutoScroll() {
    setState(() {
      _autoScroll = !_autoScroll;
      if (_autoScroll) _lastScrolledIndex = -1;
    });
    // TODO-613：通知页面层把新开关落 Drift preferences（null 时纯本地切换）。
    widget.onAutoScrollChanged?.call(_autoScroll);
    if (_autoScroll) {
      _scheduleScrollToCurrentCue();
    }
  }

  void _toggleShowEffects() {
    setState(() {
      _showEffects = !_showEffects;
      // 可见集不变（不筛选），只有特效行的样式 / 行高变：让自动滚动按新行高重新居中。
      _lastScrolledIndex = -1;
    });
    widget.onShowEffectsChanged?.call(_showEffects);
    _scheduleScrollToCurrentCue();
  }

  void _toggleTapLookup() {
    setState(() {
      _tapLookup = !_tapLookup;
    });
    widget.onTapLookupChanged?.call(_tapLookup);
  }

  void _stepFont(int delta) {
    final int next = (_fontScaleIndex + delta).clamp(
      0,
      _kFontScaleSteps.length - 1,
    );
    if (next == _fontScaleIndex) return;
    setState(() {
      _fontScaleIndex = next;
      _lastScrolledIndex = -1;
    });
    // BUG-878：通知页面层把新档位落 Drift preferences（null 时纯本地调整）。
    widget.onFontScaleIndexChanged?.call(next);
    _scheduleScrollToCurrentCue();
  }

  void _setFilter(Set<VideoSubtitleListFilter> next) {
    if (next.isEmpty) return;
    final VideoSubtitleListFilter picked = next.single;
    if (picked == _filter) return;
    setState(() {
      _filter = picked;
      _hoveredIndex = -1;
      _lastScrolledIndex = -1;
      _clearCueCaches();
    });
    // xlzGuK5YmD：通知页面层记住这次的页签。
    widget.onFilterChanged?.call(picked);
    _scheduleScrollToCurrentCue();
  }

  /// 收藏档可见条目数（TODO-631）。与 [VideoSubtitleListFilter.favorites] 档实际渲染的
  /// 条目集合（[_visibleCueIndexes] 的 favorites 分支）一一对应——同一个 `isCueFavorited`
  /// 谓词，故数量与列表完全一致。这是已删的「本集收藏」面板顶部计数 header 的归宿：收藏
  /// 统计并入字幕列表收藏档。
  /// BUG-1907：按搜索词过滤（在 tab 过滤之后，二者是与的关系）。
  ///
  /// 走共享的 [matchesMediaSearch] 而不是裸 `toLowerCase().contains`：它统一做
  /// 全角→半角、大写→小写、片假名→平假名、去标点的归一化。对日语字幕这不是锦上添花
  /// ——用户打「ナレーション」要能命中「なれーしょん」，打半角要能命中全角。
  /// CLAUDE.md 的术语表把这条列为硬性口径（禁裸 contains 做用户可见搜索）。
  List<int> _applySearch(List<AudioCue> cues, List<int> base) {
    final String query = _searchQuery.trim();
    if (query.isEmpty) return base;
    return <int>[
      for (final int i in base)
        if (matchesMediaSearch(
          query: query,
          titles: <String>[_rowCue(cues, i).text],
        ))
          i,
    ];
  }

  /// BUG-1907：导出用的收藏句集合。
  ///
  /// 口径**刻意**是「收藏档不带搜索时实际渲染的那批行」（与「收藏 N 句」计数同源，
  /// 都取 [_listBaseRawIndexes]：去重 + 「显示特效字幕」过滤），而不是当前可见行——
  /// 搜索着导出只导搜索结果会是个陷阱。特效字幕被隐藏时，导出与计数一起不含特效收藏，
  /// 保证「收藏 N 句」= 导出 N 句。
  List<AudioCue> _favoriteCuesForExport(List<AudioCue> cues) => <AudioCue>[
    for (final int i in _listBaseRawIndexes(cues))
      if (_isRowFavorited(cues, i)) _rowCue(cues, i),
  ];

  /// BUG-1907：页面层（整表快捷键）请求打开搜索。
  void _onSearchRequested() => _syncSearchRequests();

  /// 挂 / 换搜索请求通道；没有时用空撤销顶掉旧槽位。
  void _listenSearchRequests() {
    final Listenable? requests = widget.searchRequests;
    if (requests != null) {
      listenTo(requests, _onSearchRequested, slot: #searchRequests);
    } else {
      onTeardown(() {}, slot: #searchRequests);
    }
  }

  /// PR#1032 审查 B1：把面板对齐到页面层的搜索请求水位线。
  ///
  /// 水位比自己服务过的高就进入搜索态并重新抢焦点（连按两次 Ctrl+F 也要每次重聚焦），
  /// 否则什么都不做——这条判据同时覆盖「挂载时就已经欠着一次请求」和「挂载后又来一次」，
  /// 不依赖调用方在面板监听的那一瞬间恰好 +1。
  ///
  /// [duringInit] 为真表示在 [initState] 里调用：此时不能 setState，直接落状态即可，
  /// 首帧就会带着搜索框构建。
  void _syncSearchRequests({bool duringInit = false}) {
    final int requested = widget.searchRequests?.value ?? 0;
    if (requested <= _handledSearchRequests) return;
    _handledSearchRequests = requested;
    if (duringInit) {
      _searchOpen = true;
      _focusSearchAfterFrame();
      return;
    }
    _toggleSearch(open: true);
  }

  /// BUG-1907：切换搜索框。展开即抢焦点（Ctrl+F 的期望行为）；收起时清空搜索词，
  /// 否则列表会停在一个用户已经看不见输入框的过滤态上。
  void _toggleSearch({bool? open}) {
    final bool next = open ?? !_searchOpen;
    setState(() {
      _searchOpen = next;
      if (!next) {
        _searchController.clear();
        _searchQuery = '';
        _clearCueCaches();
      }
    });
    if (next) {
      _focusSearchAfterFrame();
    }
  }

  /// 搜索框要等这一帧布局出来才存在，焦点请求必须排到帧后。
  void _focusSearchAfterFrame() {
    schedulePostFrame((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _onSearchChanged(String value) {
    if (value == _searchQuery) return;
    setState(() {
      _searchQuery = value;
      _clearCueCaches();
    });
  }

  int _favoriteCueCount(List<AudioCue> cues) {
    // BUG-841：只数列表基集合里的代表行（去重 + 「显示特效字幕」过滤，见
    // [_listBaseRawIndexes]），与 favorites 档实际渲染的行一一对应。
    int count = 0;
    for (final int i in _listBaseRawIndexes(cues)) {
      if (_isRowFavorited(cues, i)) count++;
    }
    return count;
  }

  /// 全部 / 收藏两档共用的列表基集合：去重后的代表行（BUG-841）。[_visibleCueIndexes]
  /// 与 [_favoriteCueCount] / 收藏导出都只从这里取，保证收藏计数 / 导出与列表条目一致。
  /// 「显示特效字幕」不参与（left3545：它只管样式，不筛选）。
  List<int> _listBaseRawIndexes(List<AudioCue> cues) =>
      _dedupedRawIndexes(cues);

  /// 代表行 [rawIndex] 的特效富文本（[subtitleListEffectSpan]）；开关关着或本行不是
  /// 特效时 null。行渲染与行高测量都经这里取，二者同源（BUG-1034）。
  InlineSpan? _effectSpanForRow(List<AudioCue> cues, int rawIndex) {
    if (!_showEffects || rawIndex < 0 || rawIndex >= cues.length) return null;
    final AudioCue rowCue = _rowCue(cues, rawIndex);
    return _cachedEffectSpanByRaw.putIfAbsent(
      rawIndex,
      () => subtitleListEffectSpan(
        rowText: rowCue.text,
        cue: cues[rawIndex],
        members: _cachedMergedMembersByRep[rawIndex],
      ),
    );
  }

  /// BUG-841：按 `(startMs, 文本)` 折叠重复 cue，返回代表行 raw 下标（升序）并同步
  /// 刷新 [_cachedRepresentativeByRaw]（每个 raw → 其代表行 raw）。按 cues 身份 + 长度
  /// 记忆化（`setCues` 换列表即失效；[_clearCueCaches] 亦清）。特效叠加 / 多层同句拷贝
  /// 同 start 同文本 → 折叠成一行；双语文本不同 → 各自保留。同文本、时间窗首尾相接的
  /// 连环分段（卡拉OK交替特效）再走第二轮邻接链折叠（BUG-1776，见函数尾）。
  List<int> _dedupedRawIndexes(List<AudioCue> cues) {
    if (identical(_cachedDedupCues, cues) &&
        _cachedDedupCuesLength == cues.length) {
      return _cachedDedupIndexes;
    }
    final rows = subtitleTranscriptRows(cues);
    _cachedDedupCues = cues;
    _cachedDedupCuesLength = cues.length;
    _cachedDedupIndexes = rows.indexes;
    _cachedRepresentativeByRaw = rows.representativeByRaw;
    _cachedMergedByRep = rows.mergedByRep;
    _cachedMergedMembersByRep = rows.mergedMembersByRep;
    _cachedEffectSpanByRaw.clear();
    return rows.indexes;
  }

  /// 某个**代表行**在列表里实际呈现/交互所用的 cue（TODO-1384）。逐字卡拉OK 组返回
  /// 合成的整句 cue，其余行返回原 cue（既有行为逐像素不变）。
  ///
  /// 列表内一切「这一行是什么」的读取都必须经此单一入口——行文本、行高测量、点击跳转、
  /// 逐字查词、收藏 toggle 全部同源，才不会出现「列表显示整句、制卡只拿到一个字」的
  /// 割裂。
  AudioCue _rowCue(List<AudioCue> cues, int rawIndex) {
    _dedupedRawIndexes(cues);
    return _cachedMergedByRep[rawIndex] ?? cues[rawIndex];
  }

  /// 把任意 raw 下标（可能是被折叠的重复项）映射到其代表行 raw 下标（BUG-841）。当前
  /// 播放句落在重复拷贝上时，用它把高亮 / 自动滚动定位到唯一渲染的代表行。
  int _representativeRaw(int rawIndex) {
    if (rawIndex < 0) return rawIndex;
    _dedupedRawIndexes(widget.controller.cues);
    return _cachedRepresentativeByRaw[rawIndex] ?? rawIndex;
  }

  List<int> _visibleCueIndexes(List<AudioCue> cues) {
    // 收藏档（[VideoSubtitleListFilter.favorites]）的成员集由 *实时* [isCueFavorited]
    // 谓词决定，而该谓词可在 panel widget 身份不变（如页面层用稳定的 `_isCueFavorited`
    // 方法 tear-off）的情况下变化——收藏 toggle 不触发 [didUpdateWidget] 的兜底
    // `_clearCueCaches()`。若把收藏档也按 `(cues 身份, 长度, filter)` 缓存，收藏状态变
    // 后这三者都没变 → 命中陈旧成员集 → 列表延迟（计数 chip 走未缓存的
    // [_favoriteCueCount] 即时更新，列表却落后，TODO-632/BUG-359）。故收藏档**不缓存**：
    // 每次重算（收藏档条目通常不多，成本可接受）。`all` 仍按结构键缓存（纯结构）。
    // BUG-1907：搜索词与收藏档同理**不缓存**——缓存键是 `(cues 身份, 长度, filter)`，
    // 边打字边过滤时这三者都不变，命中缓存就等于搜索不生效。
    final bool cacheable =
        _filter != VideoSubtitleListFilter.favorites &&
        _searchQuery.trim().isEmpty;
    if (cacheable &&
        identical(_cachedCues, cues) &&
        _cachedCuesLength == cues.length &&
        _cachedFilter == _filter) {
      return _cachedVisibleIndexes;
    }
    // BUG-841：两档都以**去重后**的代表行为基（特效叠加同句拷贝只出一行）；收藏
    // 再在代表行上过滤，计数 chip 走同一基集合（[_listBaseRawIndexes]，
    // [_favoriteCueCount] 同源）故数量与列表一致。
    final List<int> base = _listBaseRawIndexes(cues);
    late List<int> indexes;
    switch (_filter) {
      case VideoSubtitleListFilter.all:
        indexes = base;
        break;
      case VideoSubtitleListFilter.favorites:
        indexes = <int>[
          for (final int i in base)
            if (_isRowFavorited(cues, i)) i,
        ];
        break;
    }
    indexes = _applySearch(cues, indexes);
    // [_visibleIndexForRawIndex] 非 all 档读 [_cachedVisibleIndexByRawIndex]，故收藏档
    // 即便不走 visibleIndexes 缓存，也必须每次同步刷新该 raw→visible 映射（用本次重算
    // 的 indexes）；否则收藏档自动滚动定位会按陈旧映射。`_cachedCues` / `_cachedFilter`
    // 仍记为收藏档，使任何后续非收藏档命中前都因 filter 不等而重算。
    _cachedCues = cues;
    _cachedCuesLength = cues.length;
    _cachedFilter = _filter;
    _cachedVisibleIndexes = indexes;
    _cachedVisibleIndexByRawIndex = <int, int>{
      for (int i = 0; i < indexes.length; i++) indexes[i]: i,
    };
    return indexes;
  }

  int _visibleIndexForRawIndex(int rawIndex, List<int> visibleIndexes) {
    // BUG-841：去重后 `all` 档不再是恒等映射（重复项被折叠、raw 下标有跳空），三档统一走
    // raw→代表行→可见位置映射；当前句落在被折叠的重复项时，定位到其代表行。
    final int rep = _cachedRepresentativeByRaw[rawIndex] ?? rawIndex;
    return _cachedVisibleIndexByRawIndex[rep] ?? -1;
  }

  double _initialScrollOffsetForCurrentCue() {
    // BUG-1484：跟随开启时，打开面板落在静默段也定位到最近一行（否则列表停在开头）。
    final int currentIndex = _followCueIndex();
    final List<AudioCue> cues = widget.controller.cues;
    if (currentIndex < 0 || currentIndex >= cues.length) return 0;
    final List<int> visibleIndexes = _visibleCueIndexes(cues);
    final int visibleIndex = _visibleIndexForRawIndex(
      currentIndex,
      visibleIndexes,
    );
    if (visibleIndex < 0) return 0;
    final int contextIndex = (visibleIndex - 3)
        .clamp(0, visibleIndexes.length - 1)
        .toInt();
    return _estimatedScrollOffsetForVisibleIndex(
      contextIndex,
      visibleIndexes,
      cues,
      _listRowWidth,
    );
  }

  void _clearCueCaches() {
    _cachedCues = null;
    _cachedCuesLength = -1;
    _cachedFilter = null;
    _cachedVisibleIndexes = const <int>[];
    _cachedVisibleIndexByRawIndex = const <int, int>{};
    _cachedDedupCues = null;
    _cachedDedupCuesLength = -1;
    _cachedDedupIndexes = const <int>[];
    _cachedRepresentativeByRaw = const <int, int>{};
    // 与 dedup 表同生命周期（同一次遍历产出）：漏清会让换轨/换片后的列表拿到上一份
    // 字幕的合成整句（TODO-1384）。
    _cachedMergedByRep = const <int, AudioCue>{};
    _cachedMergedMembersByRep = const <int, List<AudioCue>>{};
    _cachedEffectSpanByRaw.clear();
  }

  String _filterLabel(VideoSubtitleListFilter filter) {
    switch (filter) {
      case VideoSubtitleListFilter.all:
        return t.video_subtitle_filter_all;
      case VideoSubtitleListFilter.favorites:
        return t.video_subtitle_filter_favorites;
    }
  }

  @override
  Widget build(BuildContext context) {
    // BUG-874：把当前可见行的命中实现绑给查词浮层 dismiss barrier；每帧重置行 cue 登记表，
    // 仅本帧真正构建（列表 delegate 调用）的行回填，避免读到上一帧的旧 cue。
    widget.hitTester?.bindHitTest(_hitTestRows);
    _rowHitCues.clear();
    // BUG-1034：行高测量必须用与渲染一致的排版环境（文字缩放 / 书写方向）。
    _syncLayoutEnvironment(context);
    if (_listLayout == VideoSubtitleListLayout.m3e) {
      // M3E：贴边布局列，读 app 自己的主题（2026-10-14 用户反馈「不要发黑」）。
      // 它不是浮在画面上的 chrome（那些才用无色相中性深色 + 86% 透明——压在黑
      // 画面上整块发黑），而是把画面挤窄后的一列页面布局，跟页面同一套表面色。
      final Widget m3ePanel = Builder(builder: _buildM3ePanel);
      if (widget.searchActivators.isEmpty) return m3ePanel;
      return CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          for (final ShortcutActivator a in widget.searchActivators)
            a: () => _toggleSearch(open: true),
        },
        child: m3ePanel,
      );
    }
    final ColorScheme cs = widget.colorScheme;
    final List<AudioCue> cues = widget.controller.cues;
    final List<int> visibleIndexes = _beginListBuild(cues);
    final bool showLoading =
        cues.isEmpty && widget.controller.isSubtitleCuesLoading;
    // BUG-1907：Ctrl+F 必须由面板**自己**接一份。
    //
    // 视频页那张整表快捷键装在 media_kit controls 的 CallbackShortcuts 上，只包住
    // controls 子树；本面板是它的兄弟节点（`_videoWithSubtitlePanel` 把
    // `Row[Expanded(video), 面板列]` 包在 Video 外面），焦点一进面板那张表就收不到
    // 任何按键。activator 由页面层从快捷键注册表取来传入，用户改绑后两处不会分叉。
    //
    // 这里用 CallbackShortcuts 是恰当的：它「匹配即 handled」，而打开搜索框本来就
    // 没有「让开、别消费」的情形（与 BUG-1864 那个页级空格覆盖层不同）。
    final Widget panel = Material(
      type: MaterialType.transparency,
      child: Container(
        // 贴边布局列：不透明、不圆角，安全区只给内容让位（见 [safeAreaInsets]）。
        width: widget.width + widget.safeAreaInsets.right,
        padding: EdgeInsets.only(
          top: widget.safeAreaInsets.top,
          right: widget.safeAreaInsets.right,
        ),
        color: VideoSubtitleJumpPanel.columnSurfaceColor(
          context,
          colorScheme: cs,
          layout: widget.layout,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (widget.browser case final VideoSubtitleBrowserConfig browser)
              _buildBrowserHeader(context, cs, browser)
            else
              _buildHeader(cs, cues),
            const FushiDividerControl(height: 1),
            Expanded(
              // BUG-878：Ctrl / ⌘ + 滚轮缩字号（浏览器式）。Listener 不消费滚轮信号，
              // 裸滚轮照常下探给 ListView 滚动；Ctrl 按住时 ListView 已切禁滚物理，故只缩
              // 字号不滚动。translucent 覆盖含空态 / 加载态整块，任意处 Ctrl+滚轮均可缩放。
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerSignal: _handleZoomWheel,
                // BUG-879：面板级 Shift-悬停查词（复用 RenderParagraph 反查，轻量）。
                onPointerHover: _handleListShiftHover,
                child: showLoading
                    ? _buildLoading(cs)
                    : cues.isEmpty || visibleIndexes.isEmpty
                    ? _buildEmpty(cs, cuesLoaded: cues.isNotEmpty)
                    : _buildRowList(
                        cues: cues,
                        visibleIndexes: visibleIndexes,
                        // 经典面板同样铺进底部安全区，只给最后一行留出被遮的一截。
                        // 不传（0）时保持 null：沿用 ListView 自取 MediaQuery 内边距的旧行为。
                        padding: widget.safeAreaInsets.bottom > 0
                            ? EdgeInsets.only(
                                bottom: widget.safeAreaInsets.bottom,
                              )
                            : null,
                        rowBuilder: _buildRow,
                        colorScheme: cs,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
    if (widget.searchActivators.isEmpty) return panel;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        for (final ShortcutActivator a in widget.searchActivators)
          a: () => _toggleSearch(open: true),
      },
      child: panel,
    );
  }

  Widget _buildHeader(ColorScheme cs, List<AudioCue> cues) {
    final double iconSize = widget.fontSize + 4;
    final bool showExport =
        _filter == VideoSubtitleListFilter.favorites &&
        widget.onExportFavorites != null;
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 4, top: 4, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: widget.fontSize + 1,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              // 列表模式开关一组（搜索 / 字号 / 自动滚动），关闭单独一组：
              // MD3 是无底一排，Apple 下各成一枚玻璃胶囊。
              FushiToolbar(
                dense: true,
                groups: <List<Widget>>[
                  <Widget>[
                    // BUG-1907：搜索开关。放第一行是因为它是**列表模式**开关，与字号/自动
                    // 滚动/关闭同族；导出则放第二行「收藏 N 句」旁边（它导的就是那批句子）。
                    FushiIconButtonControl(
                      tooltip: t.video_subtitle_list_search,
                      icon: FushiIcon(
                        _searchOpen ? FushiIcons.searchOff : FushiIcons.search,
                        size: iconSize,
                      ),
                      color: _searchOpen ? cs.primary : cs.onSurfaceVariant,
                      onPressed: () => _toggleSearch(),
                      visualDensity: VisualDensity.compact,
                      style: _kHeaderIconButtonStyle,
                    ),
                    FushiIconButtonControl(
                      tooltip: t.video_subtitle_list_font_smaller,
                      icon: FushiIcon(FushiIcons.textDecrease, size: iconSize),
                      color: _fontScaleIndex > 0
                          ? cs.onSurfaceVariant
                          : cs.outline,
                      onPressed: _fontScaleIndex > 0
                          ? () => _stepFont(-1)
                          : null,
                      visualDensity: VisualDensity.compact,
                      style: _kHeaderIconButtonStyle,
                    ),
                    FushiIconButtonControl(
                      tooltip: t.video_subtitle_list_font_larger,
                      icon: FushiIcon(FushiIcons.textIncrease, size: iconSize),
                      color: _fontScaleIndex < _kFontScaleSteps.length - 1
                          ? cs.onSurfaceVariant
                          : cs.outline,
                      onPressed: _fontScaleIndex < _kFontScaleSteps.length - 1
                          ? () => _stepFont(1)
                          : null,
                      visualDensity: VisualDensity.compact,
                      style: _kHeaderIconButtonStyle,
                    ),
                    FushiIconButtonControl(
                      tooltip: t.video_subtitle_list_auto_scroll,
                      icon: FushiIcon(
                        _autoScroll
                            ? FushiIcons.alignCenterVertical
                            : FushiIcons.pauseCircle,
                        size: iconSize,
                      ),
                      color: _autoScroll ? cs.primary : cs.onSurfaceVariant,
                      onPressed: _toggleAutoScroll,
                      visualDensity: VisualDensity.compact,
                      style: _kHeaderIconButtonStyle,
                    ),
                    if (widget.onLookupCue != null)
                      FushiIconButtonControl(
                        key: const ValueKey<String>(
                          'video-subtitle-list-tap-lookup',
                        ),
                        tooltip: t.video_subtitle_list_tap_lookup,
                        icon: FushiIcon(
                          _tapLookup ? FushiIcons.lookup : FushiIcons.touch,
                          size: iconSize,
                        ),
                        color: _tapLookup ? cs.primary : cs.onSurfaceVariant,
                        onPressed: _toggleTapLookup,
                        visualDensity: VisualDensity.compact,
                        style: _kHeaderIconButtonStyle,
                      ),
                  ],
                  <Widget>[
                    if (widget.onClose != null)
                      // TODO-637：字幕列表是「带 × 的非阻塞侧栏」——头部带回右上角 × 关闭
                      // 按钮（BUG-254 当初移除 ×、改点画面 barrier 关闭，但该 barrier 罩在画面
                      // 字幕查词手势上致画面查不了词，TODO-636）。× 调 onClose（页面层清挖词
                      // 选择 + 隐藏列表），与 Esc / 控制条字幕按钮三路关闭等价。锁定按钮（原
                      // TODO-611，唯一作用是门控已删的 barrier）随 barrier 一并移除（TODO-634）。
                      FushiIconButtonControl(
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).closeButtonTooltip,
                        icon: FushiIcon(FushiIcons.close, size: iconSize),
                        color: cs.onSurfaceVariant,
                        onPressed: widget.onClose,
                        visualDensity: VisualDensity.compact,
                        style: _kHeaderIconButtonStyle,
                      ),
                  ],
                ],
              ),
            ],
          ),
          // 拍板台 left3646（选 A：筛选区优先、计数让位）：筛选区先按自身宽度排，上限是整行
          // 减去缝与固定宽的特效开关 / 导出钮（按 [_kHeaderIconButtonMaxExtent] 上界预留，
          // 两钮始终完整可见）；收藏计数只拿剩下的，放不下时省略号截断。旧写法让筛选区与计数
          // 同为 Flexible（flex 1），各以剩余宽度的一半为上限、计数用不满的那半也不回补，
          // 宽面板里筛选区照样只露半截、要横拖。真窄到连筛选区都放不下时它仍可横向拖动，整行不右溢。
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) => Row(
              children: <Widget>[
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.max(
                      0,
                      box.maxWidth -
                          _kClassicFilterRowGap -
                          _kHeaderIconButtonMaxExtent *
                              (1 +
                                  (showExport ? 1 : 0) +
                                  (widget.onExpand != null ? 1 : 0)),
                    ),
                  ),
                  child: HorizontalDragScrollable(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          FushiSegmentedButton<VideoSubtitleListFilter>(
                            showSelectedIcon: false,
                            segments: VideoSubtitleListFilter.values
                                .map(
                                  (VideoSubtitleListFilter filter) =>
                                      ButtonSegment<VideoSubtitleListFilter>(
                                        value: filter,
                                        label: Text(_filterLabel(filter)),
                                      ),
                                )
                                .toList(growable: false),
                            selected: <VideoSubtitleListFilter>{_filter},
                            onSelectionChanged: _setFilter,
                            style: SegmentedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              textStyle: TextStyle(
                                fontSize: widget.fontSize - 1,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // H7r4mf_z2n / left3545：「显示特效字幕」开关（列表里给特效行套字幕自带样式，
                // 不筛选）。经典版式第一行工具组在最窄面板里已满，只能落在第二行；不放进上面
                // 可横向拖动的筛选区：收藏档右侧多出导出钮与计数后可滚区被压窄，开关会被裁到
                // 视口外。放在可滚区外与导出 / 计数同排，任何面板宽度下都直接可见。
                const SizedBox(width: _kClassicFilterRowGap),
                FushiIconButtonControl(
                  key: const ValueKey<String>(
                    'video-subtitle-list-show-effects',
                  ),
                  tooltip: t.video_subtitle_list_show_effects,
                  icon: FushiIcon(FushiIcons.animation, size: iconSize),
                  color: _showEffects ? cs.primary : cs.onSurfaceVariant,
                  // 开 / 关不只靠颜色：选中态同时进 Semantics（toggled）。
                  isSelected: _showEffects,
                  onPressed: _toggleShowEffects,
                  visualDensity: VisualDensity.compact,
                  style: _kHeaderIconButtonStyle,
                ),
                if (widget.onExpand != null)
                  FushiIconButtonControl(
                    key: const ValueKey<String>('video-subtitle-list-expand'),
                    tooltip: t.video_subtitle_list_expand,
                    icon: FushiIcon(FushiIcons.fullscreen, size: iconSize),
                    color: cs.onSurfaceVariant,
                    onPressed: widget.onExpand,
                    visualDensity: VisualDensity.compact,
                    style: _kHeaderIconButtonStyle,
                  ),
                // BUG-1907：导出收藏语句。只在收藏档出现——它导的就是这一档的内容，
                // 放在计数旁边语义自洽；也避免把第一行挤爆（面板最窄 240px）。
                if (showExport)
                  FushiIconButtonControl(
                    tooltip: t.video_subtitle_list_export_favorites,
                    // 全平台统一 Material 分享图标（ios_share 是 iOS 专属视觉，巡检 PR-3；
                    // 收藏夹页的导出按钮同此约定）。
                    icon: FushiIcon(FushiIcons.share, size: iconSize),
                    color: cs.onSurfaceVariant,
                    visualDensity: VisualDensity.compact,
                    style: _kHeaderIconButtonStyle,
                    onPressed: _favoriteCueCount(cues) == 0
                        ? null
                        : () => widget.onExportFavorites!(
                            _favoriteCuesForExport(widget.controller.cues),
                          ),
                  ),
                // TODO-631：收藏档收藏数。删了独立「本集收藏」面板后，其顶部「收藏 N」计数
                // 并入字幕列表收藏档——只在 favorites 档显示，让用户切到收藏档时一眼看到本
                // 视频已收藏多少句（与列表条目数一致，复用同一 isCueFavorited 谓词）。
                if (_filter == VideoSubtitleListFilter.favorites)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8, right: 4),
                      child: Text(
                        t.video_favorite_count(count: _favoriteCueCount(cues)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: cs.primary,
                          fontSize: widget.fontSize - 1,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // BUG-1907：搜索输入框。收起时完全不占高度——面板最窄 240px，常驻一行
          // 输入框会实打实吃掉列表可视区。
          if (_searchOpen)
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 12),
              child: FushiTextFieldControl(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onChanged: _onSearchChanged,
                textInputAction: TextInputAction.search,
                style: TextStyle(fontSize: widget.fontSize),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: t.video_subtitle_list_search_hint,
                  hintStyle: TextStyle(fontSize: widget.fontSize - 1),
                  prefixIcon: FushiIcon(
                    FushiIcons.search,
                    size: widget.fontSize + 2,
                  ),
                  prefixIconConstraints: BoxConstraints(
                    minWidth: widget.fontSize + 14,
                    minHeight: widget.fontSize + 2,
                  ),
                  suffixIcon: _searchQuery.isEmpty
                      ? null
                      : FushiIconButtonControl(
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).cancelButtonLabel,
                          icon: FushiIcon(
                            FushiIcons.close,
                            size: widget.fontSize + 2,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            _searchController.clear();
                            _onSearchChanged('');
                          },
                        ),
                  border: const OutlineInputBorder(),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 全屏浏览器页头（经典 / M3E 共用；控件自己分设计系统）：返回、标题与停在哪一刻、
  /// 全部 / 收藏、搜索、字号。窄屏分段另起一行。按住页头往下拉收起页面。
  Widget _buildBrowserHeader(
    BuildContext context,
    ColorScheme cs,
    VideoSubtitleBrowserConfig browser,
  ) {
    final ThemeData theme = Theme.of(context);
    Widget tool({
      required String name,
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
      bool? selected,
    }) => FushiIconButtonControl(
      key: ValueKey<String>('video-subtitle-browser-$name'),
      tooltip: tooltip,
      isSelected: selected,
      paddedTapTarget: true,
      onPressed: onPressed,
      color: (selected ?? false) ? cs.primary : cs.onSurface,
      icon: FushiIcon(icon, size: 20),
    );
    final Widget filter = FushiSegmentedButton<VideoSubtitleListFilter>(
      showSelectedIcon: false,
      segments: <ButtonSegment<VideoSubtitleListFilter>>[
        for (final VideoSubtitleListFilter f in VideoSubtitleListFilter.values)
          ButtonSegment<VideoSubtitleListFilter>(
            value: f,
            label: Text(_filterLabel(f), maxLines: 1, softWrap: false),
          ),
      ],
      selected: <VideoSubtitleListFilter>{_filter},
      onSelectionChanged: _setFilter,
    );
    final List<Widget> tools = <Widget>[
      tool(
        name: 'search',
        icon: _searchOpen ? FushiIcons.searchOff : FushiIcons.search,
        tooltip: t.video_subtitle_list_search,
        selected: _searchOpen,
        onPressed: () => _toggleSearch(),
      ),
      tool(
        name: 'font-smaller',
        icon: FushiIcons.textDecrease,
        tooltip: t.video_subtitle_list_font_smaller,
        onPressed: _fontScaleIndex > 0 ? () => _stepFont(-1) : null,
      ),
      Text(
        '${(_fontScaleSteps * 100).round()}%',
        style: theme.textTheme.labelMedium?.copyWith(
          color: cs.onSurfaceVariant,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        ),
      ),
      tool(
        name: 'font-larger',
        icon: FushiIcons.textIncrease,
        tooltip: t.video_subtitle_list_font_larger,
        onPressed: _fontScaleIndex < _kFontScaleSteps.length - 1
            ? () => _stepFont(1)
            : null,
      ),
    ];
    final Widget title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(color: cs.onSurface),
        ),
        ValueListenableBuilder<int?>(
          valueListenable: widget.controller.positionMsListenable,
          builder: (BuildContext _, int? positionMs, Widget? _) {
            final String at = t.video_subtitle_browser_paused_at(
              time: formatCueTimestamp(positionMs ?? 0),
            );
            final String? episode = browser.episodeLabel;
            return Text(
              episode == null ? at : '$episode · $at',
              key: const ValueKey<String>('video-subtitle-browser-status'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            );
          },
        ),
      ],
    );
    return GestureDetector(
      key: const ValueKey<String>('video-subtitle-browser-header'),
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: browser.onHeaderDragStart,
      onVerticalDragUpdate: browser.onHeaderDragUpdate,
      onVerticalDragEnd: browser.onHeaderDragEnd,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 8, 6),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            final bool wide = box.maxWidth >= 560;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    tool(
                      name: 'back',
                      icon: FushiIcons.back,
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).backButtonTooltip,
                      onPressed: browser.onBack,
                    ),
                    const SizedBox(width: 4),
                    Expanded(child: title),
                    if (wide) ...<Widget>[filter, const SizedBox(width: 8)],
                    ...tools,
                  ],
                ),
                if (!wide)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 8, 0),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: filter,
                    ),
                  ),
                FushiAnimatedSize(
                  duration: fushiMotionDuration(context, FushiMotion.medium),
                  curve: FushiMotion.standard,
                  alignment: Alignment.topCenter,
                  child: _searchOpen
                      ? Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
                          child: FushiSearchBar(
                            hintText: t.video_subtitle_list_search_hint,
                            controller: _searchController,
                            focusNode: _searchFocusNode,
                            onQueryChanged: _onSearchChanged,
                            onSubmitted: _onSearchChanged,
                            escapeBehavior:
                                FushiSearchEscapeBehavior.clearThenUnfocus,
                          ),
                        )
                      : const SizedBox(width: double.infinity),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 空态文案（TODO-631 / BUG-795）。必须区分两种「无行可显示」：
  ///   1. `cuesLoaded == false`：字幕本体一条都没有（真未加载）→ [widget.emptyHint]
  ///      （"未加载字幕"）。
  ///   2. `cuesLoaded == true` 但当前过滤档（收藏 / 已选）筛出 0 条：字幕已加载，只是
  ///      本档为空 → 给**过滤档专属**文案，别再误报"未加载字幕"（用户报的核心症状：
  ///      收藏 0 句时切到收藏档，明明有字幕却显示未加载）。「全部」档筛出 0 条只可能因
  ///      cues 本身为空（[VideoSubtitleListFilter.all] 全量映射），故落回 [widget.emptyHint]。
  Widget _buildEmpty(ColorScheme cs, {required bool cuesLoaded}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          _emptyHintForFilter(cuesLoaded: cuesLoaded),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: cs.onSurfaceVariant,
            fontSize: _effectiveFontSize,
          ),
        ),
      ),
    );
  }

  String _emptyHintForFilter({required bool cuesLoaded}) {
    if (!cuesLoaded) return widget.emptyHint;
    // BUG-1907：搜不到时说「没有匹配的台词」，而不是照搬「这一档是空的」——
    // 后者会让用户以为收藏没了。
    if (_searchQuery.trim().isNotEmpty) {
      return t.video_subtitle_list_search_empty;
    }
    switch (_filter) {
      case VideoSubtitleListFilter.favorites:
        return t.video_subtitle_filter_favorites_empty;
      case VideoSubtitleListFilter.all:
        return widget.emptyHint;
    }
  }

  Widget _buildLoading(ColorScheme cs) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const FushiCircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              widget.loadingHint ?? widget.emptyHint,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: cs.onSurfaceVariant,
                fontSize: _effectiveFontSize,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 两种排法共用的列表。行高按真实文本布局测量（[_rowExtentForCue]，BUG-1034），与
  /// itemExtentBuilder 的硬约束一致，长句换行不会被裁掉末行。
  ///
  /// 行只在自己的 [_RowLook] 变了时重建；行高变了（[_extentSignal]）只换一份 itemExtentBuilder
  /// 让列表重新布局，[SliverChildDelegate] 是同一份，行不跟着重建。
  Widget _buildRowList({
    required List<AudioCue> cues,
    required List<int> visibleIndexes,
    required EdgeInsets? padding,
    required ColorScheme colorScheme,
    required _RowBuilder rowBuilder,
  }) {
    final SliverChildBuilderDelegate rows = SliverChildBuilderDelegate((
      BuildContext _,
      int i,
    ) {
      final int rawIndex = visibleIndexes[i];
      final AudioCue cue = _rowCue(cues, rawIndex);
      return FushiMountedRow<int>(
        key: ValueKey<int>(rawIndex),
        rows: _mountedRows,
        row: rawIndex,
        child: FushiRowSelector<_RowLook>(
          changes: _rowSignal,
          select: () => _rowLook(cues, i, rawIndex),
          builder: (BuildContext context, _RowLook look) =>
              rowBuilder(context, colorScheme, cue, i, rawIndex, look),
        ),
      );
    }, childCount: visibleIndexes.length);
    return ListenableBuilder(
      listenable: _extentSignal,
      builder: (BuildContext _, Widget? _) => ListView.custom(
        controller: _scrollController,
        padding: padding,
        // BUG-878：Ctrl / ⌘ 按住时禁列表滚动，让 Ctrl+滚轮只缩字号
        // （[_handleZoomWheel]）；松开恢复默认滚动物理。
        physics: _zoomModifierHeld
            ? const NeverScrollableScrollPhysics()
            : null,
        itemExtentBuilder: (int i, SliverLayoutDimensions dimensions) {
          if (i < 0 || i >= visibleIndexes.length) return null;
          return _visibleRowExtent(
            cues,
            visibleIndexes,
            i,
            dimensions.crossAxisExtent,
          );
        },
        semanticChildCount: visibleIndexes.length,
        childrenDelegate: rows,
      ),
    );
  }

  /// 行 [rawIndex]（可见位置 [index]）此刻的样子。
  _RowLook _rowLook(List<AudioCue> cues, int index, int rawIndex) => (
    selected: rawIndex == _currentRawRow,
    previous: _isPreviousRow(rawIndex),
    hovered: index == _hoveredIndex,
    focusWithin: index == _focusWithinIndex,
    copied: rawIndex == _copiedRawIndex,
    favorited: _isRowFavorited(cues, rawIndex),
    inMineRange: _isRowInMineRange(cues, rawIndex),
  );

  bool _isRowInMineRange(List<AudioCue> cues, int rawIndex) {
    final ({int startMs, int endMs})? range = widget.browser?.mineRange;
    if (range == null) return false;
    final AudioCue cue = _rowCue(cues, rawIndex);
    return cue.startMs >= range.startMs && cue.startMs < range.endMs;
  }

  Widget _buildRow(
    BuildContext context,
    ColorScheme cs,
    AudioCue cue,
    int index,
    int rawIndex,
    _RowLook look,
  ) {
    final bool selected = look.selected;
    // BUG-874：可查词时给本行文本一个稳定 [GlobalKey]（按 builder 下标）并登记所属 cue，供
    // [_hitTestRows] 反查。不可查词（onLookupCue==null）时不登记，行为与历史一致。
    final GlobalKey? textKey = _lookupCue == null
        ? null
        : _rowTextKeys.putIfAbsent(index, GlobalKey.new);
    if (textKey != null) _rowHitCues[index] = cue;
    // 收藏（[favorited]）是持久属性，不抢「正在播 / hover」的背景色：用左侧竖色条 +
    // 行内实心星标记，与两种瞬态背景正交叠加（BUG-264）。背景优先级仍为
    // current > hover。
    final bool favorited = look.favorited;
    // 当前行前景色与 SubtitleTranscriptRow 的当前行底色成对（MD3 tonal 容器 /
    // Apple 中性填充），由共享行统一给出。
    final Color tsColor = SubtitleTranscriptRow.secondaryColorOf(
      context,
      cs,
      selected: selected,
    );
    final Color textColor = SubtitleTranscriptRow.textColorOf(
      context,
      cs,
      selected: selected,
    );
    return MouseRegion(
      onEnter: (_) => _setHovered(index, inside: true),
      onExit: (_) => _setHovered(index, inside: false),
      child: _withRowMenuGestures(
        cue: cue,
        rawIndex: rawIndex,
        child: InkWell(
          // 行点击 = seek 到该句（与 asbplayer transcript 一致）。文本字符查词由文本区
          // 叠加的 translucent hit-test 层承载（[onLookupCue] 非 null 时），它赢手势竞技场、
          // 截断本 InkWell，故点字查词、点空白 / 时间戳 seek，两不冲突（BUG-263）。
          onTap: () => widget.onTapCue(cue),
          child: SubtitleTranscriptRow(
            colorScheme: cs,
            selected: selected,
            hovered: look.hovered,
            previous: look.previous || look.inMineRange,
            favorited: favorited,
            leading: SizedBox(
              width: _timestampColumnWidth,
              child: Text(
                formatCueTimestamp(cue.startMs),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: tsColor,
                  fontSize: _effectiveFontSize - 1,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ),
            text: _buildRowText(
              cue,
              textColor,
              selected,
              textKey,
              effectSpan: _effectSpanForRow(widget.controller.cues, rawIndex),
            ),
            trailing: _buildRowActions(context, cs, cue, rawIndex, look),
          ),
        ),
      ),
    );
  }

  /// 行菜单手势：触屏长按、桌面菜单键（绑定表决定，默认右键）都弹 [_showM3eRowMenu]
  /// （跳到这句 / 复制 / 收藏 / 编辑字幕 / 还原原文）。
  Widget _withRowMenuGestures({
    required AudioCue cue,
    required int rawIndex,
    required Widget child,
  }) {
    return ContextMenuTrigger(
      onInvoke: (Offset position) =>
          _showM3eRowMenu(context, cue, rawIndex, position),
      child: GestureDetector(
        onLongPressStart: (LongPressStartDetails details) {
          final VideoSubtitleBrowserConfig? browser = widget.browser;
          if (browser == null) {
            _showM3eRowMenu(context, cue, rawIndex, details.globalPosition);
            return;
          }
          final SubtitleListHit? hit = _hitTestRows(details.globalPosition);
          browser.onMineCue(
            cue,
            hit != null && identical(hit.cue, cue) ? hit.graphemeIndex : 0,
          );
        },
        child: child,
      ),
    );
  }

  /// 行的字幕文本。**允许换行显示完整字幕**（TODO-340：放开 BUG-266 的单行省略，固定
  /// [_itemExtent] 也随之放弃改自适应行高）。[VideoSubtitleJumpPanel.onLookupCue] 非 null
  /// 时仍只渲染单个 [RichText]，点击命中由同源 [TextPainter] 按 UTF-16 offset 反查
  /// grapheme，避免长字幕为每个字符创建独立 widget。
  Widget _buildRowText(
    AudioCue cue,
    Color textColor,
    bool selected,
    GlobalKey? textKey, {
    InlineSpan? effectSpan,
  }) {
    final Widget primary = _buildRowPrimaryText(
      cue,
      textColor,
      selected,
      textKey,
      effectSpan: effectSpan,
    );
    final String secondary = _secondaryTextOf(cue);
    if (secondary.isEmpty) return primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        primary,
        const SizedBox(height: _kBrowserSecondaryGap),
        Text(
          secondary,
          textDirection: contentTextDirection(secondary),
          style: _secondaryTextStyle(color: textColor.withValues(alpha: 0.72)),
        ),
      ],
    );
  }

  Widget _buildRowPrimaryText(
    AudioCue cue,
    Color textColor,
    bool selected,
    GlobalKey? textKey, {
    InlineSpan? effectSpan,
  }) {
    // BUG-1034：与行高测量（[_measureRowExtent]）共用同一样式，断行结果一致，末行不被裁。
    final TextStyle textStyle = _rowTextStyle(bold: selected, color: textColor);
    final void Function(AudioCue, int, Rect)? onLookup = _lookupCue;
    if (onLookup == null) {
      // 无查词能力：整段文本（换行），不叠 tap 层，外层 InkWell 行点击仍 seek。
      if (effectSpan != null) {
        return Text.rich(
          TextSpan(children: <InlineSpan>[effectSpan]),
          style: textStyle,
        );
      }
      return Text(cue.text, style: textStyle);
    }
    return SubtitleTranscriptText(
      text: cue.text,
      style: textStyle,
      richSpan: effectSpan,
      textKey: textKey,
      onLookup: (int index, Rect rect) => onLookup(cue, index, rect),
      onBackgroundTap: () => widget.onTapCue(cue),
    );
  }

  Widget _buildRowActions(
    BuildContext context,
    ColorScheme cs,
    AudioCue cue,
    int rawIndex,
    _RowLook look,
  ) {
    final bool selected = look.selected;
    final bool favorited = look.favorited;
    final bool copied = look.copied;
    final Color iconColor = SubtitleTranscriptRow.secondaryColorOf(
      context,
      cs,
      selected: selected,
    );
    final double iconSize = _effectiveFontSize + 2;
    if (_browserMoreOnly) {
      return _buildBrowserMoreButton(cue, rawIndex, iconColor);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SubtitleTranscriptAction(
          icon: FushiIcons.play,
          tooltip: t.video_subtitle_list_jump,
          color: iconColor,
          size: iconSize,
          onPressed: () => widget.onTapCue(cue),
        ),
        // 复制后按钮就地切成 ✓ / 「已复制」（OSD 在视频区，视线之外）。成功与否由
        // [VideoSubtitleJumpPanel.onCopyCue] 的返回值说了算，面板不重算判据。
        SubtitleTranscriptAction(
          icon: copied ? FushiIcons.check : FushiIcons.copy,
          tooltip: copied ? t.copied : t.copy,
          color: copied ? cs.primary : iconColor,
          size: iconSize,
          onPressed: () {
            if (widget.onCopyCue(cue)) _markCueCopied(rawIndex);
          },
        ),
        SubtitleTranscriptAction(
          icon: favorited
              ? FushiIcons.filled(FushiIcons.star)
              : FushiIcons.star,
          tooltip: t.collection_sentence,
          color: favorited ? cs.primary : iconColor,
          size: iconSize,
          onPressed: () => _favoriteCue(cue, rawIndex),
        ),
        ?_buildMineAction(cue, iconColor, iconSize),
      ],
    );
  }

  /// 浏览器行尾的「制卡」（桌面悬停动作列的第四枚）；侧栏列表没有。
  Widget? _buildMineAction(AudioCue cue, Color color, double size) {
    final VideoSubtitleBrowserConfig? browser = widget.browser;
    if (browser == null) return null;
    return SubtitleTranscriptAction(
      icon: FushiIcons.ankiCard,
      tooltip: t.video_subtitle_browser_mine,
      color: color,
      size: size,
      onPressed: () => browser.onMineCue(cue, 0),
    );
  }

  /// 触屏浏览器行尾的「⋯」：侧栏列表长按弹的那份行菜单。
  Widget _buildBrowserMoreButton(AudioCue cue, int rawIndex, Color color) =>
      SizedBox.square(
        dimension: _kBrowserMoreExtent,
        child: Builder(
          builder: (BuildContext button) {
            void open() {
              final RenderBox box = button.findRenderObject()! as RenderBox;
              unawaited(
                _showM3eRowMenu(
                  context,
                  cue,
                  rawIndex,
                  box.localToGlobal(box.size.center(Offset.zero)),
                ),
              );
            }

            return FushiMenuPressHold(
              onOpen: open,
              child: FushiIconButtonControl(
                key: ValueKey<String>('video-subtitle-browser-more-$rawIndex'),
                tooltip: t.video_subtitle_browser_more,
                color: color,
                icon: const FushiIcon(FushiIcons.moreHoriz, size: 20),
                onPressed: open,
              ),
            );
          },
        ),
      );

  // -------------------------------------------------------------------------
  // M3E（2026-10-06 字幕列表重做）
  // -------------------------------------------------------------------------

  Widget _buildM3ePanel(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final List<AudioCue> cues = widget.controller.cues;
    final List<int> visibleIndexes = _beginListBuild(cues);
    final bool showLoading =
        cues.isEmpty && widget.controller.isSubtitleCuesLoading;
    final Widget body;
    if (showLoading) {
      body = _buildM3eLoading(cs);
    } else if (cues.isEmpty || visibleIndexes.isEmpty) {
      body = _buildM3eEmpty(cs, cuesLoaded: cues.isNotEmpty);
    } else {
      body = _buildRowList(
        cues: cues,
        visibleIndexes: visibleIndexes,
        // 底部：面板压进系统底部安全区（iOS 横屏 home 指示条），列表内容一路
        // 铺到面板底、只给最后一行留出被遮的那一截（反馈 Lgp-nUrh6V）。
        padding: EdgeInsets.fromLTRB(
          _kM3eListPaddingH,
          4,
          _kM3eListPaddingH,
          8 + widget.safeAreaInsets.bottom,
        ),
        rowBuilder: _buildM3eRow,
        colorScheme: cs,
      );
    }
    // 贴边布局列：底色（不透明 surfaceContainer）铺满整列、含安全区；不留外边距、
    // 不画圆角与投影。安全区只给内容让位：页头下移 top、整列右缩 right、列表末尾
    // 补 bottom（见 [VideoSubtitleJumpPanel.safeAreaInsets]）。
    return Material(
      type: MaterialType.transparency,
      child: ColoredBox(
        key: const ValueKey<String>('video-subtitle-jump-panel-surface'),
        color: VideoSubtitleJumpPanel.columnSurfaceColor(
          context,
          colorScheme: widget.colorScheme,
          layout: widget.layout,
        ),
        child: Padding(
          padding: EdgeInsets.only(
            top: widget.safeAreaInsets.top,
            right: widget.safeAreaInsets.right,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (widget.browser case final VideoSubtitleBrowserConfig browser)
                _buildBrowserHeader(context, cs, browser)
              else
                _buildM3eHeader(context, cs, cues),
              Expanded(
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerSignal: _handleZoomWheel,
                  onPointerHover: _handleListShiftHover,
                  // 列表区受面板约束（Expanded），只在仍有内容可继续滚动的那一端
                  // 加 16px 渐隐，避免首句 / 末句在滚动极值处被渐隐吃掉清晰度。
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (ScrollNotification n) {
                      _updateM3eEdgeFade(n.metrics);
                      return false;
                    },
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: (ScrollMetricsNotification n) {
                        _updateM3eEdgeFade(n.metrics);
                        return false;
                      },
                      child: ValueListenableBuilder<({bool top, bool bottom})>(
                        valueListenable: _m3eEdgeFade,
                        builder:
                            (
                              BuildContext _,
                              ({bool top, bool bottom}) fade,
                              Widget? child,
                            ) {
                              if (!fade.top && !fade.bottom) {
                                return child!;
                              }
                              return ShaderMask(
                                blendMode: BlendMode.dstIn,
                                shaderCallback: (Rect rect) {
                                  final double h = rect.height <= 0
                                      ? 1
                                      : rect.height;
                                  final double edge = (16 / h).clamp(0.0, 0.5);
                                  return LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: <Color>[
                                      fade.top
                                          ? const Color(0x00000000)
                                          : const Color(0xFF000000),
                                      const Color(0xFF000000),
                                      const Color(0xFF000000),
                                      fade.bottom
                                          ? const Color(0x00000000)
                                          : const Color(0xFF000000),
                                    ],
                                    stops: <double>[0, edge, 1 - edge, 1],
                                  ).createShader(rect);
                                },
                                child: child,
                              );
                            },
                        child: body,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildM3eHeader(
    BuildContext context,
    ColorScheme cs,
    List<AudioCue> cues,
  ) {
    final bool canSmaller = _fontScaleIndex > 0;
    final bool canLarger = _fontScaleIndex < _kFontScaleSteps.length - 1;
    Widget toolButton({
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
      bool selected = false,
    }) {
      return FushiTooltip(
        message: tooltip,
        child: FushiIconButtonControl(
          onPressed: onPressed,
          isSelected: selected,
          style: IconButton.styleFrom(
            fixedSize: const Size.square(36),
            minimumSize: const Size.square(36),
            padding: EdgeInsets.zero,
            // 视觉 36，命中区补足到 48（工具栏命中区 ≥48dp）。
            tapTargetSize: MaterialTapTargetSize.padded,
            foregroundColor: cs.onSurface,
            backgroundColor: selected
                ? cs.primaryContainer
                : FushiDesignTokens.of(context).surfaces.search,
            disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
            disabledBackgroundColor: FushiDesignTokens.of(
              context,
            ).surfaces.search,
          ),
          color: selected ? cs.onPrimaryContainer : cs.onSurface,
          icon: FushiIcon(icon, size: 20),
        ),
      );
    }

    // 字号 −/+ 合成一枚分段步进器：两端是按钮，中间是当前倍率。
    final Widget fontStepper = DecoratedBox(
      decoration: ShapeDecoration(
        color: FushiDesignTokens.of(context).surfaces.search,
        shape: const StadiumBorder(),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiTooltip(
            message: t.video_subtitle_list_font_smaller,
            child: FushiIconButtonControl(
              onPressed: canSmaller ? () => _stepFont(-1) : null,
              style: IconButton.styleFrom(
                fixedSize: const Size.square(36),
                minimumSize: const Size.square(36),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              color: cs.onSurface,
              icon: const FushiIcon(FushiIcons.remove, size: 18),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '${(_fontScaleSteps * 100).round()}%',
                textAlign: TextAlign.center,
                maxLines: 1,
                softWrap: false,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ),
          ),
          FushiTooltip(
            message: t.video_subtitle_list_font_larger,
            child: FushiIconButtonControl(
              onPressed: canLarger ? () => _stepFont(1) : null,
              style: IconButton.styleFrom(
                fixedSize: const Size.square(36),
                minimumSize: const Size.square(36),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              color: cs.onSurface,
              icon: const FushiIcon(FushiIcons.add, size: 18),
            ),
          ),
        ],
      ),
    );

    // 收藏档且宿主接了导出时，分段行右端有一枚固定宽的导出按钮。
    final bool showExport =
        _filter == VideoSubtitleListFilter.favorites &&
        widget.onExportFavorites != null;

    // 「全部 / 收藏」贴合内容宽的分段控件，标签不换行。
    final Widget filter = FushiSegmentedButton<VideoSubtitleListFilter>(
      showSelectedIcon: false,
      segments: VideoSubtitleListFilter.values
          .map(
            (VideoSubtitleListFilter f) =>
                ButtonSegment<VideoSubtitleListFilter>(
                  value: f,
                  label: Text(
                    _filterLabel(f),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
          )
          .toList(growable: false),
      selected: <VideoSubtitleListFilter>{_filter},
      onSelectionChanged: _setFilter,
      style: SegmentedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: Theme.of(context).textTheme.labelLarge,
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 只两行（2026-10-14 用户：去掉图标与「字幕列表」标题腾出纵向空间）：
          // 第一行 = 工具按钮组 + 关闭；第二行 = 「全部 / 收藏」分段（左）+ 收藏
          // 计数与导出（右，仅收藏态出现，行高固定），状态切换不跳。
          Row(
            children: <Widget>[
              // 工具按钮默认全部平铺（命中区 ≥48dp，不再 FittedBox 整体缩小），
              // 面板窄到放不下才从最低优先级起收进「⋯」。
              Expanded(
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints box) => Align(
                    alignment: Alignment.centerLeft,
                    child: FushiAdaptiveActionStrip(
                      maxWidth: box.maxWidth,
                      key: const ValueKey<String>(
                        'video-subtitle-list-header-actions',
                      ),
                      moreKey: const ValueKey<String>(
                        'video-subtitle-list-header-more',
                      ),
                      actions: <FushiAdaptiveAction>[
                        FushiAdaptiveAction(
                          icon: _searchOpen
                              ? FushiIcons.searchOff
                              : FushiIcons.search,
                          label: t.video_subtitle_list_search,
                          onPressed: () => _toggleSearch(),
                          selected: _searchOpen,
                          inlineBuilder: (BuildContext _) => toolButton(
                            icon: _searchOpen
                                ? FushiIcons.searchOff
                                : FushiIcons.search,
                            tooltip: t.video_subtitle_list_search,
                            selected: _searchOpen,
                            onPressed: () => _toggleSearch(),
                          ),
                        ),
                        FushiAdaptiveAction(
                          icon: _autoScroll
                              ? FushiIcons.alignCenterVertical
                              : FushiIcons.pauseCircle,
                          label: t.video_subtitle_list_auto_scroll,
                          onPressed: _toggleAutoScroll,
                          selected: _autoScroll,
                          inlineBuilder: (BuildContext _) => toolButton(
                            icon: _autoScroll
                                ? FushiIcons.alignCenterVertical
                                : FushiIcons.pauseCircle,
                            tooltip: t.video_subtitle_list_auto_scroll,
                            selected: _autoScroll,
                            onPressed: _toggleAutoScroll,
                          ),
                        ),
                        // H7r4mf_z2n / left3545：「显示特效字幕」开关（列表里给特效行套字幕
                        // 自带样式），与自动滚动 / 点字幕查词同一种切换钮，按工具栏规范平铺、
                        // 放不下时随其余动作收进「⋯」。
                        FushiAdaptiveAction(
                          icon: FushiIcons.animation,
                          label: t.video_subtitle_list_show_effects,
                          onPressed: _toggleShowEffects,
                          selected: _showEffects,
                          inlineBuilder: (BuildContext _) => KeyedSubtree(
                            key: const ValueKey<String>(
                              'video-subtitle-list-show-effects',
                            ),
                            child: toolButton(
                              icon: FushiIcons.animation,
                              tooltip: t.video_subtitle_list_show_effects,
                              selected: _showEffects,
                              onPressed: _toggleShowEffects,
                            ),
                          ),
                        ),
                        if (widget.onLookupCue != null)
                          FushiAdaptiveAction(
                            icon: _tapLookup
                                ? FushiIcons.lookup
                                : FushiIcons.touch,
                            label: t.video_subtitle_list_tap_lookup,
                            onPressed: _toggleTapLookup,
                            selected: _tapLookup,
                            inlineBuilder: (BuildContext _) => KeyedSubtree(
                              key: const ValueKey<String>(
                                'video-subtitle-list-tap-lookup',
                              ),
                              child: toolButton(
                                icon: _tapLookup
                                    ? FushiIcons.lookup
                                    : FushiIcons.touch,
                                tooltip: t.video_subtitle_list_tap_lookup,
                                selected: _tapLookup,
                                onPressed: _toggleTapLookup,
                              ),
                            ),
                          ),
                        FushiAdaptiveAction(
                          icon: FushiIcons.add,
                          label: t.video_subtitle_list_font_larger,
                          onPressed: null,
                          // 「− 100% +」步进器：两个 48 命中区 + 40 宽读数。
                          inlineSlots: 3,
                          inlineBuilder: (BuildContext _) => fontStepper,
                          foldedEntries: (BuildContext _) =>
                              <PopupMenuEntry<VoidCallback>>[
                                FushiPopupMenuItem<VoidCallback>(
                                  value: () => _stepFont(-1),
                                  icon: FushiIcons.remove,
                                  label: t.video_subtitle_list_font_smaller,
                                  enabled: canSmaller,
                                ),
                                FushiPopupMenuItem<VoidCallback>(
                                  value: () => _stepFont(1),
                                  icon: FushiIcons.add,
                                  label: t.video_subtitle_list_font_larger,
                                  enabled: canLarger,
                                ),
                              ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (widget.onExpand != null) ...<Widget>[
                const SizedBox(width: 4),
                KeyedSubtree(
                  key: const ValueKey<String>('video-subtitle-list-expand'),
                  child: toolButton(
                    icon: FushiIcons.fullscreen,
                    tooltip: t.video_subtitle_list_expand,
                    onPressed: widget.onExpand,
                  ),
                ),
              ],
              if (widget.onClose != null) ...<Widget>[
                const SizedBox(width: 4),
                FushiTooltip(
                  message: MaterialLocalizations.of(context).closeButtonTooltip,
                  child: FushiIconButtonControl(
                    onPressed: widget.onClose,
                    // 与同一行工具按钮同尺寸（36）。
                    style: IconButton.styleFrom(
                      fixedSize: const Size.square(36),
                      minimumSize: const Size.square(36),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.padded,
                      backgroundColor: FushiDesignTokens.of(
                        context,
                      ).surfaces.search,
                    ),
                    color: cs.onSurface,
                    icon: const FushiIcon(FushiIcons.close, size: 20),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 40,
            // BUG-4249（反馈 RMq4uXplRf）：分段先按自身内容取宽，右侧收藏计数只拿剩下的。
            // 旧写法 `Flexible(filter)` + `Expanded(计数)` 同为 flex 1，Row 把剩余宽度
            // 对半分——分段最多只能拿半行，右侧空着（「全部」档）也让不出来。最窄 240
            // 面板里每段只剩 ~51px，扣掉 24px 内边距放不下「全部」两个字，标签被省略成空胶囊。
            // 分段的上限是整行减去缝与导出按钮（导出按钮固定宽、不可压，必须留给它），
            // 真放不下时仍由分段自己按 [fushiSegmentWidths] 收窄，不右溢。
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) => Row(
                children: <Widget>[
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(
                        0,
                        box.maxWidth -
                            _kFilterRowGap -
                            (showExport ? _kFilterRowExportExtent : 0),
                      ),
                    ),
                    child: filter,
                  ),
                  const SizedBox(width: _kFilterRowGap),
                  Expanded(
                    child: _filter == VideoSubtitleListFilter.favorites
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: <Widget>[
                              Flexible(
                                child: Text(
                                  t.video_favorite_count(
                                    count: _favoriteCueCount(cues),
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelLarge
                                      ?.copyWith(
                                        color: cs.primary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                ),
                              ),
                              if (showExport)
                                FushiTooltip(
                                  message:
                                      t.video_subtitle_list_export_favorites,
                                  child: FushiIconButtonControl(
                                    onPressed: _favoriteCueCount(cues) == 0
                                        ? null
                                        : () => widget.onExportFavorites!(
                                            _favoriteCuesForExport(
                                              widget.controller.cues,
                                            ),
                                          ),
                                    style: IconButton.styleFrom(
                                      fixedSize: const Size.square(
                                        _kFilterRowExportExtent,
                                      ),
                                      minimumSize: const Size.square(
                                        _kFilterRowExportExtent,
                                      ),
                                      padding: EdgeInsets.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    color: cs.onSurfaceVariant,
                                    icon: const FushiIcon(
                                      FushiIcons.share,
                                      size: 20,
                                    ),
                                  ),
                                ),
                            ],
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ),
          // 搜索：展开成 M3E 搜索栏（收起时不占高度）。
          FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.medium),
            curve: FushiMotion.standard,
            alignment: Alignment.topCenter,
            child: _searchOpen
                ? Padding(
                    padding: const EdgeInsets.only(top: 10, right: 6),
                    child: FushiSearchBar(
                      hintText: t.video_subtitle_list_search_hint,
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      onQueryChanged: _onSearchChanged,
                      onSubmitted: _onSearchChanged,
                      escapeBehavior:
                          FushiSearchEscapeBehavior.clearThenUnfocus,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  Widget _buildM3eRow(
    BuildContext context,
    ColorScheme cs,
    AudioCue cue,
    int index,
    int rawIndex,
    _RowLook look,
  ) {
    final GlobalKey? textKey = _lookupCue == null
        ? null
        : _rowTextKeys.putIfAbsent(index, GlobalKey.new);
    if (textKey != null) _rowHitCues[index] = cue;
    final bool selected = look.selected;
    final bool hovered = look.hovered;
    final bool favorited = look.favorited;
    final bool copied = look.copied;
    final bool showActions = hovered || look.focusWithin || copied;
    final Duration stateDuration = fushiMotionDuration(
      context,
      FushiMotion.medium,
    );
    // 句间只保留浅色底，不显示播放标记或加粗。
    final Color hoverSurface = FushiDesignTokens.of(context).surfaces.overlay;
    final Color background = selected
        ? cs.primaryContainer
        : look.previous || look.inMineRange
        ? cs.primaryContainer.withValues(alpha: hovered ? 0.55 : 0.32)
        : hovered
        ? hoverSurface
        : hoverSurface.withValues(alpha: 0);
    final Color textColor = selected ? cs.onPrimaryContainer : cs.onSurface;
    final Color secondary = selected
        ? cs.onPrimaryContainer
        : cs.onSurfaceVariant;
    final Color chipForeground = selected
        ? cs.onPrimaryContainer
        : cs.onSecondaryContainer;
    const BorderRadius radius = BorderRadius.all(
      Radius.circular(_kM3eRowRadius),
    );
    final double iconSize = _effectiveFontSize + 2;

    final Widget leading = SizedBox(
      width: _timestampColumnWidth,
      child: Align(
        alignment: Alignment.topLeft,
        // 时间戳：小 tonal 胶囊。
        child: AnimatedContainer(
          duration: stateDuration,
          curve: FushiMotion.standard,
          padding: const EdgeInsets.symmetric(
            horizontal: 6,
            vertical: _kM3eChipPadVertical / 2,
          ),
          decoration: ShapeDecoration(
            // 当前句之外：低饱和 secondary tonal 胶囊。
            color: selected
                ? cs.onPrimaryContainer.withValues(alpha: 0.12)
                : cs.secondaryContainer.withValues(alpha: 0.55),
            shape: const StadiumBorder(),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              formatCueTimestamp(cue.startMs),
              maxLines: 1,
              softWrap: false,
              textHeightBehavior: _kM3eChipHeightBehavior,
              style: _m3eChipTextStyle(color: chipForeground),
            ),
          ),
        ),
      ),
    );

    final Widget actions = _browserMoreOnly
        ? _buildBrowserMoreButton(cue, rawIndex, secondary)
        : AnimatedOpacity(
            opacity: showActions ? 1 : 0,
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            child: IgnorePointer(
              ignoring: !showActions,
              child: ExcludeFocus(
                excluding: !showActions,
                // 触屏叠层形态：与行同色的左侧渐隐底，浮出的动作（聚焦 / 刚复制）盖住
                // 正文末尾时被盖的字渐隐进行色，不与图标叠字。桌面是独立动作列，不叠字、
                // 不需要渐隐。
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: _m3eActionColumn
                        ? null
                        : LinearGradient(
                            colors: <Color>[
                              background.withValues(alpha: 0),
                              background,
                              background,
                            ],
                            stops: const <double>[0, 0.28, 1],
                          ),
                  ),
                  child: Padding(
                    padding: _m3eActionColumn
                        ? EdgeInsets.zero
                        : const EdgeInsets.fromLTRB(24, 2, 2, 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        SubtitleTranscriptAction(
                          icon: FushiIcons.play,
                          tooltip: t.video_subtitle_list_jump,
                          color: secondary,
                          size: iconSize,
                          onPressed: () => widget.onTapCue(cue),
                        ),
                        SubtitleTranscriptAction(
                          icon: copied ? FushiIcons.check : FushiIcons.copy,
                          tooltip: copied ? t.copied : t.copy,
                          color: copied ? cs.primary : secondary,
                          size: iconSize,
                          onPressed: () {
                            if (widget.onCopyCue(cue)) _markCueCopied(rawIndex);
                          },
                        ),
                        SubtitleTranscriptAction(
                          icon: favorited
                              ? FushiIcons.filled(FushiIcons.star)
                              : FushiIcons.star,
                          tooltip: t.collection_sentence,
                          color: favorited ? cs.tertiary : secondary,
                          size: iconSize,
                          onPressed: () => _favoriteCue(cue, rawIndex),
                        ),
                        ?_buildMineAction(cue, secondary, iconSize),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );

    return Padding(
      padding: const EdgeInsets.only(bottom: _kM3eRowGap),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (bool has) => _setFocusWithin(index, inside: has),
        child: MouseRegion(
          onEnter: (_) => _setHovered(index, inside: true),
          onExit: (_) => _setHovered(index, inside: false),
          // 触屏没有悬停：长按行弹出行菜单；桌面右键同一份菜单（行尾悬停动作列之外的
          // 编辑字幕 / 还原原文只在菜单里）。
          child: _withRowMenuGestures(
            cue: cue,
            rawIndex: rawIndex,
            child: AnimatedContainer(
              duration: stateDuration,
              curve: FushiMotion.standard,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: background,
                borderRadius: radius,
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: () => widget.onTapCue(cue),
                  child: Stack(
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          _kM3eRowPadLeft,
                          _kM3eRowPadVertical / 2,
                          _kM3eRowPadRight,
                          _kM3eRowPadVertical / 2,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            leading,
                            const SizedBox(width: kSubtitleRowTimestampGap),
                            Expanded(
                              child: _buildRowText(
                                cue,
                                textColor,
                                selected,
                                textKey,
                                effectSpan: _effectSpanForRow(
                                  widget.controller.cues,
                                  rawIndex,
                                ),
                              ),
                            ),
                            // 已收藏：行尾常驻实心星（正文为它让位，测量同源）。
                            if (favorited) ...<Widget>[
                              const SizedBox(width: _kM3eStarGap),
                              FushiIcon(
                                FushiIcons.filled(FushiIcons.star),
                                size: _m3eStarSize,
                                color: selected
                                    ? cs.onPrimaryContainer
                                    : cs.tertiary,
                              ),
                            ],
                            // 桌面：动作独占行尾一列（悬停才显形，列宽常驻、测量同源），
                            // 正文永远不在动作底下，句尾的词照常可点查词。
                            if (_m3eActionColumn) ...<Widget>[
                              const SizedBox(width: _kM3eStarGap),
                              SizedBox(
                                key: const ValueKey<String>(
                                  'video-subtitle-row-action-column',
                                ),
                                width: _m3eActionColumnWidth,
                                child: Align(
                                  alignment: Alignment.topRight,
                                  child: actions,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      // 当前句：贴色块左缘的 4px 指示条（上下留 8，弹簧淡入）。
                      Positioned(
                        left: 0,
                        top: 8,
                        bottom: 8,
                        width: 4,
                        child: AnimatedOpacity(
                          opacity: selected ? 1 : 0,
                          duration: stateDuration,
                          curve: FushiMotion.standard,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: cs.primary,
                              borderRadius: const BorderRadius.horizontal(
                                right: Radius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // 触屏行尾动作：聚焦 / 刚复制才浮出，不占文本列宽；同色渐隐底盖住
                      // 正文末尾，不叠字（桌面走上面的独立动作列）。
                      if (!_m3eActionColumn)
                        Positioned(top: 4, right: 6, child: actions),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showM3eRowMenu(
    BuildContext context,
    AudioCue cue,
    int rawIndex,
    Offset globalPosition,
  ) async {
    final bool favorited = widget.isCueFavorited(cue);
    final bool canEdit = widget.onEditCue != null;
    final bool canRestore = widget.onRestoreCue != null && cue.isTextEdited;
    final bool canSetEnd = widget.onSetCueEndToPlayhead != null;
    final bool canRestoreEnd =
        widget.onRestoreCueEnd != null && cue.isEndEdited;
    final int? choice = await showFushiContextMenu<int>(
      context: context,
      globalPosition: globalPosition,
      items: <PopupMenuEntry<int>>[
        FushiPopupMenuItem<int>(
          value: 0,
          icon: FushiIcons.play,
          label: t.video_subtitle_list_jump,
        ),
        FushiPopupMenuItem<int>(value: 1, icon: FushiIcons.copy, label: t.copy),
        FushiPopupMenuItem<int>(
          value: 2,
          icon: favorited
              ? FushiIcons.filled(FushiIcons.star)
              : FushiIcons.star,
          label: t.collection_sentence,
        ),
        if (canEdit)
          FushiPopupMenuItem<int>(
            value: 3,
            icon: FushiIcons.edit,
            label: t.video_subtitle_list_edit,
          ),
        if (canRestore)
          FushiPopupMenuItem<int>(
            value: 4,
            icon: FushiIcons.undo,
            label: t.video_subtitle_list_edit_restore,
          ),
        if (canSetEnd)
          FushiPopupMenuItem<int>(
            value: 5,
            icon: FushiIcons.lastPage,
            label: t.video_subtitle_list_end_to_playhead,
          ),
        if (canRestoreEnd)
          FushiPopupMenuItem<int>(
            value: 6,
            icon: FushiIcons.undo,
            label: t.video_subtitle_list_end_restore,
          ),
        if (widget.browser != null)
          FushiPopupMenuItem<int>(
            value: 7,
            icon: FushiIcons.ankiCard,
            label: t.video_subtitle_browser_mine,
          ),
      ],
    );
    if (!mounted) return;
    switch (choice) {
      case 0:
        widget.onTapCue(cue);
      case 1:
        if (widget.onCopyCue(cue)) _markCueCopied(rawIndex);
      case 2:
        await _favoriteCue(cue, rawIndex);
      case 3:
        await widget.onEditCue?.call(cue);
      case 4:
        await widget.onRestoreCue?.call(cue);
      case 5:
        await widget.onSetCueEndToPlayhead?.call(cue);
      case 6:
        await widget.onRestoreCueEnd?.call(cue);
      case 7:
        widget.browser?.onMineCue(cue, 0);
      default:
        break;
    }
  }

  Widget _buildM3eEmpty(ColorScheme cs, {required bool cuesLoaded}) {
    final bool searching = _searchQuery.trim().isNotEmpty;
    final IconData icon = !cuesLoaded
        ? FushiIcons.subtitlesOff
        : searching
        ? FushiIcons.searchOff
        : _filter == VideoSubtitleListFilter.favorites
        ? FushiIcons.star
        : FushiIcons.subtitles;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 56,
              height: 56,
              decoration: ShapeDecoration(
                color: FushiDesignTokens.of(context).surfaces.search,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(Radius.circular(18)),
                ),
              ),
              alignment: Alignment.center,
              child: FushiIcon(icon, size: 28, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            Text(
              _emptyHintForFilter(cuesLoaded: cuesLoaded),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: cs.onSurfaceVariant,
                fontSize: _effectiveFontSize,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 加载骨架：几条与真实行同形的分段卡（呼吸透明度；减弱动态时静止）。
  Widget _buildM3eLoading(ColorScheme cs) {
    final bool motion = fushiMotionEnabled(context);
    Widget skeleton(int i) {
      return Padding(
        padding: const EdgeInsets.only(bottom: _kM3eRowGap),
        child: Container(
          height: 52,
          padding: const EdgeInsets.fromLTRB(_kM3eRowPadLeft, 12, 16, 12),
          decoration: BoxDecoration(
            color: FushiDesignTokens.of(context).surfaces.group,
            borderRadius: const BorderRadius.all(
              Radius.circular(_kM3eRowRadius),
            ),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 40,
                height: 18,
                decoration: ShapeDecoration(
                  color: FushiDesignTokens.of(context).surfaces.overlay,
                  shape: const StadiumBorder(),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: <double>[0.9, 0.7, 0.8, 0.6, 0.85, 0.5][i],
                  child: Container(
                    height: 14,
                    decoration: BoxDecoration(
                      color: FushiDesignTokens.of(context).surfaces.overlay,
                      borderRadius: FushiM3eShape.smallRadius,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final Widget rows = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[for (int i = 0; i < 6; i++) skeleton(i)],
    );
    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
        _kM3eListPaddingH,
        8,
        _kM3eListPaddingH,
        16,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (motion)
            TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.45, end: 1),
              duration: fushiMotionDuration(context, Durations.extralong3),
              curve: FushiMotion.standard,
              builder: (BuildContext _, double v, Widget? child) =>
                  Opacity(opacity: v, child: child),
              child: rows,
            )
          else
            rows,
          const SizedBox(height: 12),
          Text(
            widget.loadingHint ?? widget.emptyHint,
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
