import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:fushi/src/reader/continuous_chapter_turn_resistance.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_page_turn_script.dart';
import 'package:fushi/src/reader/reader_seamless_chapters_script.dart';
import 'package:fushi/src/reader/reader_sentence_audio_ownership_script.dart';
import 'package:fushi/src/reader/reader_sentence_audio_relocation_script.dart';
import 'package:fushi/src/reader/reader_sentence_audio_ruby_gap_script.dart';
import 'package:fushi/src/reader/reader_study_unit_script.dart';
import 'package:fushi/src/reader/reader_visual_novel_scripts.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        fullwidthAsciiToHalfwidth,
        halfwidthKatakanaToFullwidth,
        katakanaToHiragana;

enum ReaderNavigationDirection {
  forward('forward'),
  backward('backward');

  const ReaderNavigationDirection(this.jsValue);
  final String jsValue;
}

/// `paginate()` 一次翻页的纯数据结果：是否真的滚动了（[scrolled]）以及目标
/// 滚动量（[targetScroll]，未滚动时为当前对齐页，调用方可忽略）。
class ReaderPageStep {
  const ReaderPageStep({required this.scrolled, required this.targetScroll});

  /// 是否在边界内成功翻了一页（false ⇒ 已到首/末页，调用方走 limit 分支）。
  final bool scrolled;

  /// 翻页后应落到的滚动量（已 clamp 到 [min,max] 整页边界）。
  final double targetScroll;
}

/// 翻页意图队列：换章加载 / 恢复在飞期间到达的翻页输入的暂存处。
///
/// 旧实现在 `_paginationInFlight` 为真时**直接丢弃**这些输入，于是用户在跨章的那几百
/// 毫秒里拨的滚轮全部石沉大海——体感就是「按了没反应，要再按一次」。丢弃的原始理由是
/// 真实的：在飞时 `fushiReader` 尚未就绪，`evaluateJavascript` 返 null 会被 `_didScroll`
/// 读成「已到页边界」→ 一次输入触发第二次跨章（用户复诉三次的「跳两章」）。但那是
/// **判定时机**错了，不是输入本身该被扔掉：把意图存下来、等 JS 就绪后再判定，两个问题
/// 一起消失。
///
/// 存的是「翻页意图」而不是「跨章意图」——重放走完整的 `_paginate`（章内还有页就翻页，
/// 真到边界才跨章）。所以刚落地新章的章首插图页/单页章会被正常翻过去，而不是被越过；
/// 「章首整页被跳过」正是同一个原始症状的另一半。
///
/// 反向意图相互抵消：用户翻过头往回拨时，不该先把积压的正向意图翻完再倒回来。
class ReaderPageTurnQueue {
  /// 积压上限。一次惯性流可能在单次换章加载里堆出几十个 tick；超出即饱和，
  /// 避免一次误触换来失控连翻。带符号计数，故上下界对称。
  static const int kMaxPending = 8;

  /// 带符号积压：> 0 为前进 N 次，< 0 为后退 N 次，0 为空。
  int _pending = 0;

  int get pending => _pending;

  bool get isEmpty => _pending == 0;

  /// 记一次翻页意图。反向抵消后 clamp 到 [kMaxPending]。
  void push(ReaderNavigationDirection direction) {
    final int delta = direction == ReaderNavigationDirection.forward ? 1 : -1;
    _pending = (_pending + delta).clamp(-kMaxPending, kMaxPending);
  }

  /// 取出一次待重放的意图；队列为空时返回 null。
  ReaderNavigationDirection? consume() {
    if (_pending == 0) return null;
    final bool forward = _pending > 0;
    _pending += forward ? -1 : 1;
    return forward
        ? ReaderNavigationDirection.forward
        : ReaderNavigationDirection.backward;
  }

  /// 丢弃全部积压。用于「用户显式改变了意图」的场合（目录跳转 / 书签跳转 /
  /// 退出阅读器）——那些导航之后再重放旧滚轮意图只会把用户从刚跳到的位置带走。
  void clear() {
    _pending = 0;
  }
}

/// Groups the many horizontal wheel ticks emitted by one macOS trackpad swipe
/// into one page-turn intent.
///
/// The gate belongs to the reader State rather than the WebView document, so a
/// chapter navigation in the middle of momentum cannot reset it and admit a
/// second page turn. A tick that belongs to an already-claimed gesture moves the
/// trailing edge; only a full quiet interval starts the next gesture.
class ReaderWheelGestureGate {
  /// 最后一个**属于某个已认领手势**的 tick 时刻。被丢弃、翻不动页的 tick 不属于
  /// 任何手势，不写这里（见 [shouldStartNewGesture] 的 [canTurnPage]）。
  DateTime? _lastTickAt;

  /// BUG-1380：手势 token 的消费必须晚于「这一 tick 确实能翻页」的确认。
  ///
  /// [canTurnPage] 由调用方给出（阅读器侧是 `!_paginationInFlight`）：为 false 时
  /// 这一 tick 已知落不了地（换章加载 / restore 在飞），于是**不认领新手势**——
  /// 否则整段惯性的首个 tick 白白吃掉 token，加载落定后的后续 tick 全部在闸门早退，
  /// 用户这一次滑动零反馈。返回值仍是纯查询「本 tick 不属于已认领的手势」，让调用方
  /// 把 tick 继续送进下游（跨章冷却窗要靠这些 tick 续窗）。
  ///
  /// 已在手势内的 tick（返回 false）无条件滑动 trailing edge：它属于已认领的手势，
  /// 延长静默窗正是闸门的本意。
  bool shouldStartNewGesture({
    required DateTime now,
    required Duration settleInterval,
    required bool canTurnPage,
  }) {
    final DateTime? lastTickAt = _lastTickAt;
    final bool startsNewGesture =
        lastTickAt == null || now.difference(lastTickAt) >= settleInterval;
    if (!startsNewGesture || canTurnPage) {
      _lastTickAt = now;
    }
    return startsNewGesture;
  }
}

/// 一条 sasayaki cue 的运行时定位输入：归一化原文 [needle]、匹配时算出的
/// 归一化偏移提示 [hint]、提示长度 [length]（仅在未命中回落时用于推进游标）。
class SentenceAudioCueHint {
  const SentenceAudioCueHint({
    required this.needle,
    required this.hint,
    required this.length,
  });

  final String needle;
  final int hint;
  final int length;
}

class ReaderPaginationScripts {
  ReaderPaginationScripts._();

  /// sasayaki 高亮就近重定位的搜索半径（归一化字符）。整句 needle 很长，
  /// 半径内出现同一整句重复的概率极低；半径限制 + 单调游标 ⇒ 不会跳到远处
  /// 重复句（BUG-060 用户担心的「来回跳动」）。
  static const int kSentenceAudioSearchWindow = 256;

  /// BUG-2204：允许回吃前一条命中尾巴的字数（与 JS `OVERLAP`、matcher
  /// `EpubSrtMatcher.cueTailOverlap` 同值）。
  static const int kSentenceAudioTailOverlap = 4;

  /// BUG-2204：「延续」判定的前向容差（与 JS `ADJACENT` 同值）：紧接前一条命中
  /// 处这么多字以内的命中优先于离 hint 最近者。
  static const int kSentenceAudioAdjacent = 2;

  /// 把 cue 的归一化偏移（提示）+ 原文，映射成在 [fullNorm]（实时 DOM 的
  /// 归一化文本）里的解析起点。这是 JS `fushiSentenceAudioRelocation.resolveSpans`
  /// （`kSentenceAudioRelocationJs`，分页 / 连续 / VN 三种 view mode 共用）的
  /// 纯 Dart 影子，供单测验证「漂移自愈 / 不跳远处重复 / 未命中回落提示 / 尾巴
  /// 回吃」不变量；两侧逐用例对拍见 `sentence_audio_relocation_behavior_test.dart`。
  ///
  /// 规则：游标 `cursor` 单调（BUG-2204 起允许回到前一条命中的尾巴 [kSentenceAudioTailOverlap]
  /// 字以内、不越过其起点）；每条 cue 先看紧接前一条命中处
  /// `[cursor-OVERLAP, cursor+ADJACENT]` 有没有「延续」命中——有则优先（ASR 切句边界
  /// 漂移 / 旧数据 hint 指向远处同前缀句时仍锚定真实位置）；否则在
  /// `[max(floor, hint-window), hint+window]` 内取**离 hint 最近**者；窗口内无命中则
  /// 回落到裁剪后的 hint、不推进游标（BUG-282）。回吃了前一条尾巴时把前一条 span
  /// 的长度裁到本条起点。返回每条 (start, length)。
  @visibleForTesting
  static List<(int, int)> resolveCueNormSpansForTesting({
    required String fullNorm,
    required List<SentenceAudioCueHint> cues,
    int window = kSentenceAudioSearchWindow,
  }) {
    final List<(int, int)> spans = <(int, int)>[];
    int cursor = 0;
    int lastHit = -1;
    int lastHitStart = -1;
    for (final SentenceAudioCueHint c in cues) {
      final String needle = c.needle;
      final int hint = c.hint;
      int resolved = -1;
      if (needle.isNotEmpty) {
        final int floor = lastHit >= 0
            ? math.max(lastHitStart + 1, cursor - kSentenceAudioTailOverlap)
            : cursor;
        final int lo = floor > (hint - window) ? floor : (hint - window);
        final int start = lo < 0 ? 0 : lo;
        final int hi = math.max(hint + window, cursor + kSentenceAudioAdjacent);
        int best = -1;
        int bestDist = 1 << 30;
        int adjacent = -1;
        int adjacentDist = 1 << 30;
        if (start <= fullNorm.length) {
          int from = start;
          while (true) {
            final int i = fullNorm.indexOf(needle, from);
            if (i < 0 || i > hi) {
              break;
            }
            // 整条落在前一条命中区间内的只是前句里的重复片段，不是下一句。
            if (i < cursor && i + needle.length <= cursor) {
              from = i + 1;
              continue;
            }
            if (lastHit >= 0 &&
                i >= cursor - kSentenceAudioTailOverlap &&
                i <= cursor + kSentenceAudioAdjacent) {
              final int da = (i - cursor).abs();
              if (da < adjacentDist) {
                adjacentDist = da;
                adjacent = i;
              }
            }
            if (i <= hint + window) {
              final int d = (i - hint).abs();
              if (d < bestDist) {
                bestDist = d;
                best = i;
              }
            }
            from = i + 1;
          }
        }
        if (adjacent >= 0) best = adjacent;
        if (best >= 0) {
          resolved = best;
          if (best < cursor && lastHit >= 0) {
            final (int ps, int _) = spans[lastHit];
            spans[lastHit] = (ps, best - ps);
          }
          cursor = best + needle.length;
          lastHit = spans.length;
          lastHitStart = best;
        }
      }
      if (resolved >= 0) {
        spans.add((resolved, needle.length));
      } else {
        // BUG-282：未命中 / 空 needle 只给回落位置，绝不推进单调游标。
        spans.add((_clampInt(hint, cursor, fullNorm.length), c.length));
      }
    }
    return spans;
  }

  /// [resolveCueNormSpansForTesting] 的起点视图（既有测试口径）。
  @visibleForTesting
  static List<int> resolveCueNormStartsForTesting({
    required String fullNorm,
    required List<SentenceAudioCueHint> cues,
    int window = kSentenceAudioSearchWindow,
  }) => <int>[
    for (final (int start, int _) in resolveCueNormSpansForTesting(
      fullNorm: fullNorm,
      cues: cues,
      window: window,
    ))
      start,
  ];

  /// JS `window.fushiReader.paginate` 的纯 Dart 影子，供单测验证「错位不跳页」
  /// 不变量（BUG-169）。两侧同算法：
  ///
  /// - forward → 严格在 [currentScroll] 之后的最近整页边界
  ///   （`floor(currentScroll/pitch) + 1`）；
  /// - backward → 严格在 [currentScroll] 之前的最近整页边界
  ///   （`ceil(currentScroll/pitch) - 1`）。
  ///
  /// 若除法商与最近整数页号在像素空间相差不超过 1px，先把商规范化为该整数，避免
  /// 已归一的亚像素页边界被二进制除法重新落到整数两侧。
  ///
  /// 当 [currentScroll] 已对齐到整页时与「当前页 ±1」完全等价；当它落在两页之间
  /// （snap 监听器尚未把它对齐 / pitch 微变导致瞬时错位）时，floor/ceil 也只走一页，
  /// 不会像旧实现 `round((currentScroll ± pitch)/pitch)` 那样把当前页算成相邻页而跳 2 页。
  /// 目标值再 clamp 到 [[minAlignedScroll], [maxAlignedScroll]]。
  @visibleForTesting
  static ReaderPageStep resolvePaginateStepForTesting({
    required ReaderNavigationDirection direction,
    required double currentScroll,
    required double columnPitch,
    required double minAlignedScroll,
    required double maxAlignedScroll,
  }) {
    if (columnPitch <= 0) {
      return ReaderPageStep(scrolled: false, targetScroll: currentScroll);
    }
    // 先把 1px 内的 WebView sub-pixel 漂移视为已落到整页边界，再算出「严格相邻
    // 整页边界」并 clamp 到 [min,max]；是否真的翻了一页由 clamp 后
    // 的目标与当前位置比较得出。这样首/末页判定与步长计算共用同一个 target，不再有
    // 「currentScroll 错位 → guard 用 cur±pitch 误判已到边界 / round 跳 2 页」的特例。
    final double stepScroll = _pageStepPosition(currentScroll, columnPitch);
    final double rawPageCoordinate = stepScroll / columnPitch;
    final int nearestPage = rawPageCoordinate.round();
    final double pageCoordinate =
        (rawPageCoordinate - nearestPage).abs() * columnPitch <= 1
        ? nearestPage.toDouble()
        : rawPageCoordinate;
    final double target;
    if (direction == ReaderNavigationDirection.forward) {
      final int basePage = pageCoordinate.floor();
      target = _clampDouble(
        (basePage + 1) * columnPitch,
        minAlignedScroll,
        maxAlignedScroll,
      );
      // 已对齐在末页时 target == currentScroll（差值 <=1px 视为同页）→ 无下一页。
      final bool scrolled = target > stepScroll + 1;
      return ReaderPageStep(scrolled: scrolled, targetScroll: target);
    } else {
      final int basePage = pageCoordinate.ceil();
      target = _clampDouble(
        (basePage - 1) * columnPitch,
        minAlignedScroll,
        maxAlignedScroll,
      );
      final bool scrolled = target < stepScroll - 1;
      return ReaderPageStep(scrolled: scrolled, targetScroll: target);
    }
  }

  /// JS `window.fushiReader.scrollToRange` 落页锚的纯 Dart 影子（TODO-881）。
  ///
  /// cue 高亮 reveal / search-highlight 共用这条落页路径。历史上它用首段 client
  /// rect 的**几何中点**当锚（`(top+bottom)/2` 或 `(left+right)/2`）再 `alignToPage`
  /// (floor) 落页；这是分页引擎里**唯一**用中点的落页路径，其余（恢复 `restoreToCharOffset`
  /// / `jumpToFragment` / `scrollToCharOffset`）全用**起始边**。
  ///
  /// 当一句 cue 首行 rect 在分页轴向占大半列宽/列高、且这句可见**起点**落在当前列
  /// 后半段时，rect 中点越界进相邻列，floor 落到下一页（前翻）；下一句中点又落回 →
  /// 翻回。逐句在「中点越界/不越界」间摆动 = 有声书自动读来回抖动（手机分页 + 列窄
  /// 字大最明显）。
  ///
  /// 修复：锚取**起始边**，与引擎其余统一（竖排 `rect.top`、横排 `rect.left`，轴向
  /// 语义被 `restoreToCharOffset` :706 / `jumpToFragment` 锁定，**不自创轴向**）。
  /// 起始边锚恒等于「这句开头所在那一页」，不越界。
  ///
  /// 返回 floor 对齐后的目标滚动量（`alignToPage`：
  /// `floor((anchor − contentStart)/pageSize)*pageSize`，差先 clamp 到 >=0）。
  ///
  /// [contentStart] 是分页网格的**相位** —— turn 轴起始 padding（竖排 `padding-top`、
  /// 横排 `padding-left`）。滚动坐标原点是 body 的 padding box，列内容却从 content box
  /// 起始边开始，故列 j 的起始滚动坐标 = `contentStart + j*pageSize`。不减相位就等于把
  /// 网格整体平移了 contentStart，见 `alignToPage` 注释与 BUG-1764/BUG-875。
  ///
  /// [columnGap] 是 BUG-2325 的落页下侧容差：`pageSize` 由 CSSOM 序列化的列宽（3 位小数）
  /// 推出，浏览器排版却把 used 列宽量化到 1/64 px，两者每页差一点点并**累积**，于是第 j 列
  /// 的真实起始坐标比网格线 `j*pageSize` 低 j·δ —— 列顶首字的 anchor 就被 floor 判进前一列
  /// （用户可见：有声书跟随读到列顶那句时视口退回上一页）。网格线之前的 column-gap 带没有
  /// 任何内容，落进去的锚只可能是后一列的列顶字，故按「gap 归属后一列」定义列号。默认 0 =
  /// 旧语义（既有相位契约用例口径不变）；JS `alignToPage` 恒传 `context.columnGap`。
  @visibleForTesting
  static double revealAnchorTargetScrollForTesting({
    required double rectStart,
    required double currentScroll,
    required double pageSize,
    double contentStart = 0,
    double columnGap = 0,
  }) {
    if (pageSize <= 0) return currentScroll;
    final double anchor = rectStart + currentScroll - contentStart + columnGap;
    final double safe = anchor < 0 ? 0 : anchor;
    return (safe / pageSize).floorToDouble() * pageSize;
  }

  /// JS `scrollToRange` reveal 决策的纯 Dart 影子（BUG-875 / BUG-1764）。
  ///
  /// 返回值：`null` = 不翻页（句首就在本页 / pageSize 非法）；非空 = 应翻到的目标 scroll。
  ///
  /// 判据只有一条：句首所属的那一页是不是当前页（`alignToPage` 减相位后就是精确的列号
  /// 函数，见 [revealAnchorTargetScrollForTesting] 的 [contentStart]）。历史上这里还有
  /// 一条 `rectStart < viewportExtent` 的「已可见即不翻」短路（BUG-875 的旧修法）：
  /// client 视口比一页真正的内容宽出 turn 轴两侧 padding，于是**结束边** padding >
  /// column-gap 时（横排宽屏、竖排大字号/底栏占位/移动端系统 inset），下一页开头那段
  /// 落进 `[pageSize, viewportExtent)` 带被误判成「本页可见」→ 有声书跟随读到下一页第一句
  /// 时不翻页（BUG-1764）。而 BUG-875 的行尾单字与它在 `rectStart` / `targetScroll` 上取值
  /// 完全相同，同一条阈值无法区分 —— 根因不在可见性判据而在网格相位，补相位后两者同时消失。
  static double? revealScrollTargetForTesting({
    required double rectStart,
    required double currentScroll,
    required double pageSize,
    double contentStart = 0,
    double columnGap = 0,
  }) {
    if (pageSize <= 0) return null;
    final double target = revealAnchorTargetScrollForTesting(
      rectStart: rectStart,
      currentScroll: currentScroll,
      pageSize: pageSize,
      contentStart: contentStart,
      columnGap: columnGap,
    );
    if (target == currentScroll) return null;
    return target;
  }

  /// JS `buildPaginationMetrics` 的 min/maxScroll 落页纯 Dart 影子（TODO-1179）。
  ///
  /// 手动跳章分页恢复用 `contentFirstPageScroll`(=minScroll，前进 progress=0) /
  /// `contentLastPageScroll`(=maxScroll，后退 progress=0.99) 落页。两者的取整边界是
  /// 首/末行是否被跳的唯一决定因素：
  /// - `minScroll` = min(maxAligned, alignContentStartToPage(firstContentEdge))。
  ///   `alignContentStartToPage` 必须 **floor**（落到含首行内容边的那页），旧实现在
  ///   内容边距页边界 <1px 时 `Math.round` 会向上取整 → minScroll 抬一页 → 首行整页被跳。
  /// - `maxAligned` = floor((ctxMaxScroll + 1) / pageStep) * pageStep。**+1px 容差**
  ///   吸收单一量纲下 totalSize 比 numCols*pageStep 少零点几 px 的 sub-pixel 下溢，
  ///   否则裸 floor 把 P*pageStep−ε 砍成 (P−1)*pageStep → 末列整页(含末行)不可达。
  /// - 通常 `maxScroll` = min(maxAligned, lastContentScroll)；若浏览器物理终点落在
  ///   最后一条可达网格与末内容网格之间，则仅保留该非网格物理终点作为 terminal page。
  ///   `lastContentScroll` 始终夹住上界，不会引入空白末页。
  ///
  /// - 首 / 末内容边换算页号前都先减相位 [contentStart]（turn 轴起始 padding：列 j 的
  ///   内容从 contentStart + j*pageStep 开始，与 JS `alignContentStartToPage` 同源）。
  ///   BUG-2819：末页不减相位时，末行接近满行会让 `lastContentScroll` 多算一页；旧几何下
  ///   被 `maxAligned` 盖住，WebKit 分页末尾补一栏后就把末页推到补出来的空白栏上。
  ///
  /// 与 JS 同算法（headless WebView 不可用）。所有量都在滚动轴向、CSS px，pageStep 为
  /// 真实列周期(column-width + gap)。返回 (minScroll, maxScroll)。
  @visibleForTesting
  static ({double minScroll, double maxScroll}) resolveContentBoundsForTesting({
    required double firstContentEdge,
    required double lastContentEdge,
    required double contextMaxScroll,
    required double physicalMaxScroll,
    required double pageStep,
    double contentStart = 0,
  }) {
    if (pageStep <= 0) {
      return (minScroll: 0, maxScroll: 0);
    }
    final double maxAligned =
        ((contextMaxScroll + 1) / pageStep).floorToDouble() * pageStep;
    // 章首/内容起始边落页：floor，绝不 round-up 跳过首行。
    final double startPhased = firstContentEdge - contentStart;
    final double startSafe = startPhased < 0 ? 0 : startPhased;
    final double startAligned =
        (startSafe / pageStep).floorToDouble() * pageStep;
    final double lastPhased = lastContentEdge - 1 - contentStart;
    final double lastContentScroll = lastContentEdge <= 0
        ? 0
        : ((lastPhased < 0 ? 0 : lastPhased) / pageStep).floorToDouble() *
              pageStep;
    final double physicalMax = physicalMaxScroll < 0 ? 0 : physicalMaxScroll;
    double maxScroll = maxAligned < lastContentScroll
        ? maxAligned
        : lastContentScroll;
    // The CSS page pitch can be smaller than the scrolling element's client
    // extent after chrome insets. In that case the final full grid line may be
    // unreachable while the browser still exposes a useful partial terminal
    // page beyond [maxAligned]. Preserve that physical endpoint. Conversely,
    // never walk past [lastContentScroll] into trailing blank columns.
    if (maxScroll > physicalMax + 1) {
      maxScroll = physicalMax;
    }
    if (lastContentScroll > maxScroll + 1 && physicalMax > maxScroll + 1) {
      maxScroll = lastContentScroll < physicalMax
          ? lastContentScroll
          : physicalMax;
    }
    final double minScroll = maxScroll < startAligned
        ? maxScroll
        : startAligned;
    return (minScroll: minScroll, maxScroll: maxScroll);
  }

  /// JS `pageInfo` 的页号纯 Dart 影子。
  ///
  /// `maxScroll` 通常落在绝对 pageStep 网格上；chrome inset 造成物理终点位于两条
  /// 网格之间时，该非网格终点是一张独立末页，即使剩余不足半页也不能被 `round` 吞掉。
  @visibleForTesting
  static ({int currentPage, int totalPages}) resolvePageInfoForTesting({
    required double minScroll,
    required double maxScroll,
    required double currentScroll,
    required double pageStep,
  }) {
    if (pageStep <= 0) return (currentPage: 1, totalPages: 1);
    final double rawSpan = maxScroll - minScroll;
    final double span = rawSpan < 0 ? 0 : rawSpan;
    final int alignedTurns = ((span + 1) / pageStep).floor();
    final double alignedEnd = minScroll + alignedTurns * pageStep;
    final bool hasPartialTerminal = maxScroll - alignedEnd > 1;
    final int totalPages = alignedTurns + 1 + (hasPartialTerminal ? 1 : 0);
    int currentPage = hasPartialTerminal && currentScroll >= maxScroll - 1
        ? totalPages
        : ((currentScroll - minScroll) / pageStep).round() + 1;
    if (currentPage < 1) currentPage = 1;
    if (currentPage > totalPages) currentPage = totalPages;
    return (currentPage: currentPage, totalPages: totalPages);
  }

  /// 连续(滚动)模式收藏句跳转落点的纯 Dart 影子（BUG-461）。
  ///
  /// 收藏记录存了句子的**起始字符**和**字符长度**（`FavoriteSentence.normCharOffset`
  /// / `normCharLength`）。旧的连续 `scrollToCharOffset` 只把**句首**字符对齐到内容顶
  /// （`scrollTop += startTopInViewport − contentTopPad`），完全不看句尾——长句被滚到
  /// 句首贴顶后，句尾溢出可见区底沿（连续模式可见区 = `clip-path inset` 的
  /// `[chromeTopInset, viewportSize − chromeBottomInset]`，底部那段被阅读底栏盖住），
  /// 于是「句尾被切」。句子是横跨可见区底边还是完整落在区内，随句长/字号/落点变化 →
  /// 用户感知的「五五开」。
  ///
  /// 根因修复把跳转目标当作**字符区间** `[start, end]` 而非单点：先按句首贴内容顶算
  /// 出 `startAligned`；若句尾在该位置会溢出可见区底沿、且整句高度 ≤ 可见区高度，则向
  /// 后(下)多滚 `overflow` 像素把句尾正好拉到可见区底沿——整句完整可见且尽量靠上。句
  /// 子比可见区还高(放不下)则维持句首贴顶(尽力而为，本就无任何落点能整句显示)。连续
  /// 模式是裸 `window.scrollY` 亚像素滚动，多滚这点不破坏任何整页对齐(无分页 snap)。
  ///
  /// 参数都在滚动轴向、CSS px：
  /// - [startTopInViewport]：当前滚动下，句首字符起始边相对视口原点的位置（横排
  ///   `rect.top`、竖排把右沿翻成正向后的等价起始边）。
  /// - [sentenceExtent]：整句在滚动轴向的尺寸（句尾远边 − 句首起始边，≥0）。
  /// - [currentScroll]：当前滚动量（`root.scrollTop` / 翻正后的 `scrollLeft`）。
  /// - [contentTopPad]：内容顶 padding（`paddingTop`，已含 chromeTopInset）——句首理想对齐到这里。
  /// - [bandTop]：可见区顶沿（chromeTopInset）。
  /// - [bandBottom]：可见区底沿（viewportSize − chromeBottomInset）。
  ///
  /// 返回新的目标滚动量（连续模式直接写回 `root.scrollTop`）。
  @visibleForTesting
  static double continuousFavoriteJumpScrollForTesting({
    required double startTopInViewport,
    required double sentenceExtent,
    required double currentScroll,
    required double contentTopPad,
    required double bandTop,
    required double bandBottom,
  }) {
    // 句首贴内容顶：scrollTop += startTop − contentTopPad（== 旧行为的落点）。
    final double startAligned =
        currentScroll + (startTopInViewport - contentTopPad);
    final double band = bandBottom - bandTop;
    // 区间信息不可用(老收藏无句长 / 句尾解析失败 → extent<=0)或整句放不下可见区 →
    // 维持句首贴顶(尽力而为)。
    if (sentenceExtent <= 0 || band <= 0 || sentenceExtent > band) {
      return startAligned < 0 ? 0 : startAligned;
    }
    // 句首贴内容顶后，句尾在视口里的底沿位置 = contentTopPad + sentenceExtent。
    final double sentenceBottomInViewport = contentTopPad + sentenceExtent;
    final double overflow = continuousSentenceTailOverflow(
      sentenceBottomInViewport,
      bandBottom,
    );
    final double target = startAligned + overflow;
    return target < 0 ? 0 : target;
  }

  /// 句尾溢出可见区底沿的像素量（≤0 即不溢出，返回 0）。抽出来便于单测断言。
  static double continuousSentenceTailOverflow(
    double sentenceBottomInViewport,
    double bandBottom,
  ) {
    final double overflow = sentenceBottomInViewport - bandBottom;
    return overflow > 0 ? overflow : 0;
  }

  static double _pageStepPosition(double currentScroll, double columnPitch) {
    if (columnPitch <= 0) return currentScroll;
    final double nearestPage =
        (currentScroll / columnPitch).round() * columnPitch;
    return (currentScroll - nearestPage).abs() <= 1
        ? nearestPage
        : currentScroll;
  }

  static double _clampDouble(double v, double lo, double hi) =>
      v < lo ? lo : (v > hi ? hi : v);

  static int _clampInt(int v, int lo, int hi) =>
      v < lo ? lo : (v > hi ? hi : v);

  // ── TODO-630 / BUG-366：JS sasayaki 归一化「值折叠」的纯 Dart 影子 ────────
  // 运行期 JS `foldNormalize`（reader 脚本字符串里）必须与 `AudioTextNormalizer.
  // normalize` **值口径一致**（不仅剥非白名单，还要片假名→平假名 / 大小写 / 全角→
  // ASCII / 半角片假名→全角片假名），否则折叠类书（SRT 片假名 vs EPUB 平假名、
  // 全角 vs 半角）的 cue needle 在实时 DOM 归一化全文里 `indexOf` 落空 → 高亮回落
  // hint（看似「不显示/错位」）。本影子逐字镜像 JS 的剥+折叠算法，单测断言它对
  // 折叠类输入与 `AudioTextNormalizer.normalize` 输出一致，并守卫 JS 折叠口径不被
  // 回归删除。所有折叠都是单 BMP 码元→单 BMP 码元（1:1），不改 buildSasayakiNormIndex
  // 的逐码元 map 粒度（代理对仍 push 两条）。
  @visibleForTesting
  static String foldNormalizeForTesting(String text) {
    final StringBuffer buf = StringBuffer();
    for (final int cp in text.runes) {
      if (!_jsIsMatchableCodePoint(cp)) {
        continue;
      }
      buf.writeCharCode(_jsFoldCodePoint(cp));
    }
    return buf.toString();
  }

  // JS `isMatchableChar`（白名单正则）的 Dart 影子：与 `AudioTextNormalizer`
  // 的白名单（Rust `native/fushi_compute/src/parse/fold.rs` 的 `is_keepable`）同集合。
  static bool _jsIsMatchableCodePoint(int c) {
    return (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A) ||
        c == 0x3005 ||
        c == 0x3006 ||
        c == 0x3007 ||
        (c >= 0x3041 && c <= 0x3096) ||
        (c >= 0x309D && c <= 0x309F) ||
        (c >= 0x30A1 && c <= 0x30FA) ||
        (c >= 0x30FC && c <= 0x30FF) ||
        (c >= 0x3400 && c <= 0x4DBF) ||
        (c >= 0x4E00 && c <= 0x9FFF) ||
        c == 0x25CB ||
        c == 0x25EF ||
        c == 0x303B ||
        (c >= 0x2E80 && c <= 0x2EFF) ||
        (c >= 0x2F00 && c <= 0x2FDF) ||
        (c >= 0xF900 && c <= 0xFAFF) ||
        (c >= 0x20000 && c <= 0x2A6DF) ||
        (c >= 0x2A700 && c <= 0x2EBE0) ||
        (c >= 0x2F800 && c <= 0x2FA1F) ||
        (c >= 0x30000 && c <= 0x323AF) ||
        (c >= 0xFF10 && c <= 0xFF19) ||
        (c >= 0xFF21 && c <= 0xFF3A) ||
        (c >= 0xFF41 && c <= 0xFF5A) ||
        (c >= 0xFF66 && c <= 0xFF9D);
  }

  // JS `foldCodePoint` 的 Dart 影子：与 `AudioTextNormalizer.appendNormalized`
  // 的值转换同口径。改用 fushi_core 共享码点原语（`jp_codepoint_fold.dart`）后
  // 与 AudioTextNormalizer 同源；在白名单域（`_jsIsMatchableCodePoint` 为 true
  // 的码点）与 JS 分段平移逐码点等价。运行期 JS 副本（`kSentenceAudioRelocationJs` 的
  // `HW_KATA_TO_FW` 查表）由 `fushi/test/utils/jp_codepoint_fold_test.dart` 的
  // parity 测试逐项锁定。
  static int _jsFoldCodePoint(int cp) {
    int out = fullwidthAsciiToHalfwidth(cp);
    if (out >= 0x41 && out <= 0x5A) {
      out += 0x20;
    }
    out = halfwidthKatakanaToFullwidth(out);
    return katakanaToHiragana(out);
  }

  /// BUG-239 纯谓词：阅读器统一手势 `_gestureEnd` 检测到一次滑动后，是否应当
  /// 回传 `onSwipe`（→ 90% 整屏翻页）。
  ///
  /// - **分页模式**（[continuousMode] == false）：CSS `touch-action:none` 禁掉原生
  ///   pan，水平滑动是唯一翻页通道 → 沿用「水平滑动（`absDx > absDy`）才翻页」。
  /// - **连续模式**（[continuousMode] == true）：靠原生滚动（滚动轴 = 书写轴），
  ///   章间切换由边界手势 IIFE（`onBoundarySwipe`）负责。再让 `_gestureEnd` 回传
  ///   `onSwipe` 会与原生滚动产生轴向冲突（横向滑动错误触发垂直 90% 跳页 / 沿滚动
  ///   轴的滑动被原生滚动吞掉）→ 一律不回传，交给原生滚动 + 边界 IIFE + 按钮/键盘/
  ///   音量键 `_paginate` 连续分支。
  ///
  /// JS `_gestureEnd` 用同一判定（见 setup 脚本注入的 `continuousMode` 门控）。
  @visibleForTesting
  static bool continuousSwipeShouldPaginate({
    required bool continuousMode,
    required double absDx,
    required double absDy,
  }) {
    if (continuousMode) return false;
    return absDx > absDy;
  }

  /// TODO-627 / BUG-349 纯谓词：连续/滚动模式下桌面鼠标**滚轮**到达内容轴尽头时，
  /// 应回传哪个 `onBoundarySwipe` 方向跨章（null ⇒ 不在边界，放行原生滚动，不打断
  /// 正常滚动）。连续模式靠原生滚动翻屏，章间切换原本只有触摸/指针的边界手势 IIFE
  /// 走 `onBoundarySwipe`，滚轮无此通道 → 滚到章末/章首再滚没反应。本函数补齐滚轮
  /// 通道，复用边界 IIFE 同款 atStart/atEnd 判定，只在「到底」才发，统一三种输入。
  ///
  /// 轴向（与 wheel 监听器、`scrollToTarget`、`_gestureEnd` 边界 IIFE 同约定）：
  /// - **横排**（[vertical] == false）：滚动轴 = 纵向。`deltaY > 0`（向下滚）= forward；
  ///   到底（`atBottom`）才发 forward，到顶（`atTop`）才发 backward。
  /// - **竖排**（[vertical] == true，vertical-rl）：滚动轴 = 横向，浏览器把垂直滚轮
  ///   投影到横向（见 wheel 监听器 scrollBy）。forward = 沿书写轴前进 = scrollLeft
  ///   减小（vertical-rl，对齐 paginate 的 forwardSign=-1）。投影后的主 delta `delta`
  ///   > 0 表示用户「向前滚」；到达 forward 尽头（`atEnd`，scrollLeft 最负）发 forward，
  ///   到达起点（`atStart`，scrollLeft≈0）发 backward。
  ///
  /// 入参（实时几何，单位 px）：[delta] 为投影到内容轴的主滚轮位移（横排取 deltaY，
  /// 竖排取 wheel 监听器投影后的主 delta）；[atStart]/[atEnd] 为原生滚动是否已到该轴
  /// 起点/尽头（由调用方按同款公式算好传入）。返回 jsValue 字符串或 null。
  /// TODO-737 纯谓词：分页模式鼠标滚轮翻页的「方向意图」归一化。
  ///
  /// 历史 bug = 分页滚轮回传 `onSwipe('left'/'right')` 被 `invertSwipeDirection`（默认
  /// true）连坐反向，且裸符号 `deltaY < 0 = forward` 与连续滚轮 `deltaY > 0 = forward`
  /// （沿书写轴 delta>0=前进）方向相反 → 滚轮方向反了。修法 = 分页滚轮也按
  /// 「deltaY>0=forward」（对齐连续滚轮），产纯语义意图 forward/backward，经新 handler
  /// `onWheelPaginate` 直送 `_paginate`，**不读 invertSwipeDirection**（该开关从此只管
  /// 触摸滑动 / 鼠标拖动）。竖排 RTL 的物理滚向由 JS `paginate()` 内部按 writingMode
  /// 决定，这里只产语义意图、不二次过 writingMode（防双重反转）。
  ///
  /// [deltaY]/[deltaX] = wheel 事件的滚动增量。主轴取绝对值更大的那个，>0 = forward。
  @visibleForTesting
  static String? wheelPaginateDir({
    required double deltaY,
    required double deltaX,
  }) {
    final double delta = deltaY.abs() >= deltaX.abs() ? deltaY : deltaX;
    if (delta == 0) return null;
    return delta > 0
        ? ReaderNavigationDirection.forward.jsValue
        : ReaderNavigationDirection.backward.jsValue;
  }

  @visibleForTesting
  static String? continuousWheelBoundaryDirection({
    required bool vertical,
    required double delta,
    required bool atStart,
    required bool atEnd,
  }) {
    if (delta == 0) return null;
    // 横排向下(delta>0)与竖排投影向前(delta>0)都映射为 forward；方向语义已在调用方
    // 把竖排的横向投影归一化成「>0=前进」，故两模式判定同形。
    final bool forward = delta > 0;
    if (forward) {
      return atEnd ? ReaderNavigationDirection.forward.jsValue : null;
    }
    return atStart ? ReaderNavigationDirection.backward.jsValue : null;
  }

  /// BUG-2015：连续模式滚轮到了真实边界后，是否应把这一拍解释为跨章。
  ///
  /// 触摸板的同一手势会先滚正文、再靠惯性喷出多拍卡在边界；这些卡住拍不能替用户
  /// 发起跨章，只有静默后「手势起点就在边界」的新手势才放行。离散滚轮/数位板旋钮
  /// 一格可能只有一个 WheelEvent，因此真实边界上的单拍就应放行。
  @visibleForTesting
  static bool continuousWheelShouldTurnChapter({
    required bool moved,
    required bool isTrackpad,
    required bool startsNewGesture,
  }) {
    if (moved) return false;
    return !isTrackpad || startsNewGesture;
  }

  /// 反馈 R7k887yaJI ①：连续模式触摸手势「沿主轴」的最大偏离角（度）。拇指在手机上
  /// 走的是弧线，斜着滑偏离书写轴三四十度很常见；旧判据 `|主轴| >= |交叉轴|` 等于 45°
  /// 一刀切，偏一点就既不跨章也（因 Chromium 锁存交叉轴）不滚动。65° 以内都当主轴手势：
  /// 连续模式里横向（交叉轴）滑动本来就不承担任何动作（见 [continuousSwipeShouldPaginate]），
  /// 再往外才是「基本横着划」，不算阅读滚动。
  static const double continuousGestureMaxOffAxisDegrees = 65;

  /// [continuousGestureMaxOffAxisDegrees] 的正切：`|交叉轴| <= |主轴| * tan` 即在阈值内。
  static final double continuousGestureMaxOffAxisTan = math.tan(
    continuousGestureMaxOffAxisDegrees * math.pi / 180,
  );

  /// JS 侧逐字常量（四位小数足够：角度误差 < 0.01°）。
  static String get _kContinuousOffAxisTanJs =>
      continuousGestureMaxOffAxisTan.toStringAsFixed(4);

  /// 斜滑补位接管前，手指至少要沿主轴走的距离（CSS px）。
  static const int continuousPanAssistMinMainPx = 8;

  /// 过了点击半径之后，至少再观察这么久（ms）原生滚动仍纹丝不动才接管：原生滚动的起步
  /// 要一两帧才反映到主线程的 scrollTop，太早判会和原生滚动叠成双份。
  static const int continuousPanAssistSettleMs = 48;

  /// 补位惯性每毫秒的速度保留率（与 UIScrollView 默认 decelerationRate 0.998 同值）。
  static const double continuousPanAssistFlingDecayPerMs = 0.998;

  /// 补位惯性的最小起步 / 停止速度（px/ms）。
  static const double continuousPanAssistFlingMinVelocity = 0.05;

  /// 补位惯性的速度上限（px/ms），防一次采样抖动甩飞整章。
  static const double continuousPanAssistFlingMaxVelocity = 8;

  /// 反馈 R7k887yaJI ① 纯谓词：连续模式一次触摸手势的主轴方向（`'forward'` /
  /// `'backward'`），不是主轴手势返回 null。JS 影子 = 连续 shell 触摸控制器 `_bEnd`。
  ///
  /// [dx]/[dy] 为手指净位移（CSS px）。主轴（书写轴）：横排为纵向，手指上推（dy<0）=
  /// forward；竖排 vertical-rl 为横向，手指右移（dx>0）= forward。主轴位移不足
  /// [minMainPx]，或偏离主轴超过 [continuousGestureMaxOffAxisDegrees]，返回 null。
  @visibleForTesting
  static String? continuousGestureDir({
    required bool vertical,
    required double dx,
    required double dy,
    required double minMainPx,
  }) {
    final double main = vertical ? dx : -dy;
    final double cross = vertical ? dy : dx;
    if (main.abs() < minMainPx) return null;
    if (cross.abs() > main.abs() * continuousGestureMaxOffAxisTan) return null;
    return main > 0
        ? ReaderNavigationDirection.forward.jsValue
        : ReaderNavigationDirection.backward.jsValue;
  }

  /// 反馈 R7k887yaJI ③ / TODO-656 纯谓词：触摸边界拉动是否跨章（JS 影子 = `_bEnd`）。
  ///
  /// 坐标都是「手指沿前进方向的坐标」（横排 `-y`、竖排 `x`）。[pinnedForwardAt] /
  /// [pinnedBackwardAt] = 正文贴到章末 / 章首那一刻的手指坐标（null = 本手势里没贴过；
  /// 标准档只在 touchstart 记，低阻尼档 touchmove 中途贴上也记）。手指从贴边界处起再沿
  /// [gestureDir] 拉 [pullPx] 以上才跨章。
  @visibleForTesting
  static String? continuousBoundaryCrossDir({
    required String? gestureDir,
    required double endFingerMain,
    required double? pinnedForwardAt,
    required double? pinnedBackwardAt,
    required int pullPx,
  }) {
    if (gestureDir == ReaderNavigationDirection.forward.jsValue &&
        pinnedForwardAt != null &&
        endFingerMain - pinnedForwardAt >= pullPx) {
      return gestureDir;
    }
    if (gestureDir == ReaderNavigationDirection.backward.jsValue &&
        pinnedBackwardAt != null &&
        pinnedBackwardAt - endFingerMain >= pullPx) {
      return gestureDir;
    }
    return null;
  }

  /// 反馈 R7k887yaJI ① 纯谓词：斜滑补位是否接管这次手势（JS 影子 = `_bMove`）。
  ///
  /// Chromium 对起手偏交叉轴（|交叉| > |主轴|）的触摸滚动按交叉轴锁存，而连续模式交叉轴
  /// 无可滚范围，于是整段手势正文不动（真 Chromium 探针
  /// `tool/reader_pitch_headless/continuous_diagonal_pan_probe.mjs`）。只有同时满足才接管：
  /// 原生滚动自按下起没动过（[nativeMoved] 恒 false）、过点击半径后已观察
  /// [continuousPanAssistSettleMs]、主轴走了 [continuousPanAssistMinMainPx]、起手偏交叉轴
  /// （主轴占优的手势原生一定会滚，绝不碰）、且仍在 [continuousGestureMaxOffAxisDegrees] 内。
  @visibleForTesting
  static bool continuousPanAssistShouldEngage({
    required double mainTravel,
    required double crossTravel,
    required bool nativeMoved,
    required double sinceSlopMs,
  }) {
    if (nativeMoved) return false;
    if (sinceSlopMs < continuousPanAssistSettleMs) return false;
    final double main = mainTravel.abs();
    final double cross = crossTravel.abs();
    if (main < continuousPanAssistMinMainPx) return false;
    if (cross <= main) return false;
    return cross <= main * continuousGestureMaxOffAxisTan;
  }

  /// 斜滑补位惯性：[velocity]（px/ms）经过 [dtMs] 后的速度。指数衰减、单调趋零、不反向。
  @visibleForTesting
  static double continuousPanAssistFlingVelocity({
    required double velocity,
    required double dtMs,
  }) {
    return velocity * math.pow(continuousPanAssistFlingDecayPerMs, dtMs);
  }

  /// TODO-656 根治：滚轮跨章的「到边界」判据，替代 `atStart/atEnd` 瞬时几何。
  ///
  /// 旧判据用 `scrollTop<=2`/`atEnd` 瞬时坐标：短章节（内容≤一屏）`atStart` 与 `atEnd`
  /// 同真、图片未撑开 `scrollHeight` 偏小 → 非真实边界误判 → 一滚就翻页/卡顿。新判据
  /// 看「内容是否真的滚不动」：横排放行原生滚动 → 相邻 wheel 事件 scrollTop 无变化
  /// （[scrollFrom]=上一拍、[scrollTo]=这一拍）；竖排 rAF 缓动 → 投影 target 被 clamp
  /// 卡死（[scrollFrom]=base、[scrollTo]=clamp 后 target）。两轴同形：位移≤1px 即卡边界，
  /// 返回卡住的越界方向（再按输入设备与手势起点决定是否跨章），还能滚（位移>1px）
  /// 则返回 null。纯函数、无副作用，供单测。
  @visibleForTesting
  static String? wheelBoundaryStuckDir({
    required String? wheelDir,
    required num scrollFrom,
    required num scrollTo,
  }) {
    if (wheelDir == null) return null;
    final bool stuck = (scrollTo - scrollFrom).abs() <= 1;
    return stuck ? wheelDir : null;
  }

  /// TODO-629 ②：竖排连续（滚动）模式下，桌面鼠标滚轮的主 delta 投影到横向
  /// （vertical-rl 内容轴 = 横向）滚动时，逐 wheel 事件 `scrollBy(behavior:'auto')`
  /// 是瞬时离散跳，每个事件一次 deltaY 颗粒、丢弃浏览器原生平滑/惯性，看着像「刷新率
  /// 低」「一格一格跳」。横排（轴 = 纵向，与 deltaY 同轴）放行原生滚动相对顺滑。
  ///
  /// 这里把逐事件离散 `scrollBy` 换成 rAF 缓动：wheel 事件只累积目标位置 [target]，
  /// 由 `requestAnimationFrame` 每帧调用本步进函数从当前 [current] 指数逼近 [target]，
  /// 消除颗粒感。指数缓动（每帧走剩余距离的 [factor]）保证单调收敛、永不超调：
  /// - 剩余距离 `remaining = target - current`；
  /// - 当 `|remaining| <= snap`（[snap] = 收尾吸附阈值，含 `factor` 折算后不足 1px 的
  ///   尾巴）时直接吸附到 [target]，避免无限趋近留亚像素抖动；
  /// - 否则走 `current + remaining * factor`，再 clamp 不越过 [target]（因 0<factor<1
  ///   单调逼近，clamp 仅作浮点防御，理论恒不触发，保证不超调）。
  ///
  /// 纯函数，无副作用，轴向无关（[current]/[target] 为原始 scrollLeft，竖排为负值
  /// 同样适用）。供单测锁定「逐帧逼近·单调·收敛不超调」，撤销缓动 → 测试转红。
  ///
  /// [factor] 取值 (0,1]，越大越快收敛（默认调用方传 0.18 ≈ 60fps 下 ~10 帧落定，
  /// 顺滑且不拖沓）；[snap] 为收尾吸附阈值（默认 0.5px）。
  @visibleForTesting
  static double smoothScrollStep({
    required double current,
    required double target,
    double factor = 0.18,
    double snap = 0.5,
  }) {
    final double remaining = target - current;
    if (remaining.abs() <= snap) return target;
    final double next = current + remaining * factor;
    // clamp 不越过 target（指数逼近本不会超调，仅防浮点意外）。
    if (remaining > 0) return next > target ? target : next;
    return next < target ? target : next;
  }

  static String paginateInvocation(ReaderNavigationDirection direction) =>
      "window.fushiReader && window.fushiReader.paginate('${direction.jsValue}')";

  /// 卷页预览（page_curl.dart）：正文瞬时落到相邻页、不记账。返回 'ok' / 'limit'；
  /// 不是分页 shell（没有 curlPreview）时返回 'limit'，调用方回落普通翻页。
  static String curlPreviewInvocation(ReaderNavigationDirection direction) =>
      "(window.fushiReader && typeof window.fushiReader.curlPreview === 'function')"
      " ? window.fushiReader.curlPreview('${direction.jsValue}') : 'limit'";

  /// 撤销卷页预览，正文回到原页。
  static const String curlRevertInvocation =
      "window.fushiReader && typeof window.fushiReader.curlRevert === 'function'"
      ' && window.fushiReader.curlRevert()';

  static String progressInvocation() =>
      'window.fushiReader && window.fushiReader.calculateProgress()';

  static String stableProgressInvocation() =>
      'window.fushiReader && !window.fushiReader._reanchorPending '
      // 翻页动画回调还没落位 / 拖动跟手中：几何停在旧页或两页之间，返 null 等落定后的
      // 滚动事件补刷（reader_page_turn_script.dart 的 pageTurnBusy）。
      '&& !(window.fushiReader.pageTurnBusy && window.fushiReader.pageTurnBusy()) '
      '&& window.fushiProgressDetails ? window.fushiProgressDetails() : null';

  static String updatePageSizeInvocation(double width, double height) =>
      'window.fushiReader && window.fushiReader.updatePageSize($width, $height)';

  static ReaderNavigationDirection? navigationDirectionForKey(
    LogicalKeyboardKey key, {
    bool shiftPressed = false,
  }) {
    if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowDown ||
        (key == LogicalKeyboardKey.space && !shiftPressed)) {
      return ReaderNavigationDirection.forward;
    }
    if (key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowUp ||
        (key == LogicalKeyboardKey.space && shiftPressed)) {
      return ReaderNavigationDirection.backward;
    }
    return null;
  }

  static String highlightSentenceAudioCueInvocation(
    String cueId, {
    required bool reveal,
  }) =>
      'window.fushiReader.highlightSentenceAudioCue(${_jsStringLiteral(cueId)}, $reveal)';

  static String clearSentenceAudioCueInvocation() =>
      'window.fushiReader.clearSentenceAudioCue()';

  /// BUG-1743：存在性守卫是第二层防线。裸调 `window.fushiReader.scrollToSearchMatch`
  /// 在未实现该方法的 shell 上抛 TypeError，而 evaluateJavascript 的 JS 异常在
  /// 移动端通道上一般不回传成 Dart 异常——调用点的 try/catch 抓不到，症状只是
  /// 「点了没反应」，且同一次 evaluate 里后续语句会被一并中断。
  /// 同文件 [pageInfoInvocation] 与收藏跳转路径用的都是同款守卫写法。
  static String scrollToSearchMatchInvocation(String query, int hintOffset) =>
      '(window.fushiReader && '
      'typeof window.fushiReader.scrollToSearchMatch === "function") '
      '? window.fushiReader.scrollToSearchMatch('
      '${_jsStringLiteral(query)}, $hintOffset) : null';

  static String clearSearchHighlightInvocation() =>
      '(window.fushiReader && '
      'typeof window.fushiReader.clearSearchHighlight === "function") '
      '? window.fushiReader.clearSearchHighlight() : null';

  /// Returns the current page / total pages within the loaded chapter as a JSON
  /// string (`{"currentPage":N,"totalPages":M}`), or the literal `"null"` when
  /// the reader is in a non-paged mode (continuous) where pages don't apply.
  static String pageInfoInvocation() =>
      'JSON.stringify((window.fushiReader && window.fushiReader.pageInfo) '
      '? window.fushiReader.pageInfo() : null)';

  static String setChromeInsetsInvocation(double topPx, double bottomPx) =>
      'window.fushiReader && window.fushiReader.setChromeInsets($topPx, $bottomPx)';

  /// TODO-693: 连续模式 appUiScale 缩放重锚的第一阶段——在缩放重建那一帧同步采样首个
  /// 可见字符偏移并置 `_reanchorPending`（挡住 reflow 归零 scroll 污染落库）。返回采到
  /// 的字符偏移；-1 = 无可用锚 / 已有重锚在飞 → 调用方跳过提交阶段。
  /// `beginUiScaleReanchor` 只存在于连续模式的 `window.fushiReader`，分页模式缺席，
  /// `typeof` 守卫使分页模式整体 no-op（分页有 snap/lock 保护，无需此重锚）。
  static String beginUiScaleReanchorInvocation() =>
      '(window.fushiReader && '
      "typeof window.fushiReader.beginUiScaleReanchor === 'function') "
      '? window.fushiReader.beginUiScaleReanchor() : -1';

  /// TODO-693: 第二阶段——过渡帧 settle 后把暂存锚滚回视口首边并清 `_reanchorPending`。
  /// 仅当第一阶段成功暂存了有效锚时才生效，否则 no-op（绝不误清别处的重锚旗）。
  /// BUG-2652：恢复完成重锚的第一阶段——锚取恢复自己的精确字符锚（无精确锚时退回
  /// [beginUiScaleReanchorInvocation] 的现场采样），commit 仍是
  /// [commitUiScaleReanchorInvocation]。
  static String beginRestoreReanchorInvocation() =>
      '(window.fushiReader && '
      "typeof window.fushiReader.beginRestoreReanchor === 'function') "
      '? window.fushiReader.beginRestoreReanchor() : -1';

  static String commitUiScaleReanchorInvocation() =>
      '(window.fushiReader && '
      "typeof window.fushiReader.commitUiScaleReanchor === 'function') "
      '? window.fushiReader.commitUiScaleReanchor() : false';

  /// TODO-736 B-1（必补点2）：样式变更专用两阶段重锚的第一阶段调用——在换样式那一刻
  /// 同步采锚 + 换 CSS（[jsonCss] 须是已 jsonEncode 的 JS 字符串字面量）+ 失效 metrics +
  /// 重置 image-max + 置 `_reanchorPending` + 暂存锚。返回采到的字符偏移；-1 = 无锚 / 已有
  /// 重锚在飞 / pagination 未就绪（无 fushiReader 或非 reader 页）→ 调用方跳过提交阶段并
  /// 自行裸套 CSS 兜底。`beginStyleReanchor` 分页/连续两 shell **各自定义**（不在 _sharedJs，
  /// 因 scrollToCharOffset 签名两 shell 不同）；曾只加进连续 shell、分页缺席致改字号/边距/主题
  /// 等纯 CSS 设置在分页模式不实时生效（守卫见 reader_style_reanchor_both_shells_guard_test）。
  /// 分页/连续各自的 getFirstVisibleCharOffset/scrollToCharOffset 经 `this` 解析（连续含 A-2 兜底）。
  ///
  /// BUG-2261：`:-1` 兜底分支**自己换 CSS**。Dart 侧 `_applyStylesLive` 只在「重锚不会跑」
  /// （gate 关 / 无 fushiReader）时裸换 CSS，gate 开时把换 CSS 全托付给本调用；若某个 shell
  /// 有 `window.fushiReader` 却没实现 `beginStyleReanchor`（VN 第三 shell 曾如此），旧兜底
  /// 裸返 -1 = 两边都没换 → 字号/边距/主题等纯 CSS 设置静默丢弃、退出重进才生效——
  /// 这是 BUG-849（分页缺席）同一契约漏洞的第三次复发。把「CSS 永不丢」收进调用点，
  /// 不再靠每个 shell 都记得实现方法。
  static String beginStyleReanchorInvocation(String jsonCss) =>
      '(function(){'
      'var css = $jsonCss;'
      "var el = document.getElementById('fushi-reader-style');"
      'if (window.fushiReader && '
      "typeof window.fushiReader.beginStyleReanchor === 'function') {"
      'return window.fushiReader.beginStyleReanchor(el, css);'
      '}'
      'if (el) el.textContent = css;'
      'if (window.fushiReader && '
      'window.fushiReader.paginationMetrics !== undefined) {'
      'window.fushiReader.paginationMetrics = null;'
      '}'
      'return -1;'
      '})()';

  /// TODO-736 B-1：第二阶段——过渡帧 settle 后把暂存锚滚回视口首边并清 `_reanchorPending`。
  /// 仅当第一阶段成功暂存了有效锚时才生效，否则 no-op（绝不误清别处的重锚旗）。
  static String commitStyleReanchorInvocation() =>
      '(window.fushiReader && '
      "typeof window.fushiReader.commitStyleReanchor === 'function') "
      '? window.fushiReader.commitStyleReanchor() : false';

  static bool didScroll(String? result) =>
      result?.trim().replaceAll('"', '') == 'scrolled';

  static int? intResult(dynamic result) {
    if (result == null) return null;
    if (result is int) return result;
    if (result is num) return result.toInt();
    if (result is String) {
      return int.tryParse(result.trim().replaceAll('"', ''));
    }
    return null;
  }

  static double? doubleResult(dynamic result) {
    if (result == null) return null;
    if (result is double) return result;
    if (result is num) return result.toDouble();
    if (result is String) {
      return double.tryParse(result.trim().replaceAll('"', ''));
    }
    return null;
  }

  /// 三种 view-mode 的 shell 源码，按模式选一份（零 per-nav 插值）。
  ///
  /// 改动前是 `shellScript({initialProgress, chromeTopInset, sasayakiCuesJson, …})`
  /// —— 每次导航把当次参数插进源码，产出一份全新字符串，Dart 侧每章都要重新拼装 +
  /// 压缩近万行。现在每种 shell 被包成一个只读取运行时 config 的安装函数，源码在一个
  /// 进程里逐字不变，于是可以 memoize（见 `readerEngineSource`）。
  ///
  /// 每个 shell 函数体与改动前对应 shell 的 IIFE 内容逐字对应（`$x` → `C.x`），
  /// 词法作用域自洽：shell 顶层只声明 `_fushiBootInitialize`，其余全部写 `window.*`
  /// 全局，与外层手势层之间没有任何跨作用域引用（守卫
  /// `test/reader/reader_engine_static_source_guard_test.dart`）。
  static String engineShell({
    required bool vnMode,
    required bool continuousMode,
  }) {
    final String shell = vnMode
        ? ReaderVisualNovelScripts.vnShellScript()
        : (continuousMode ? continuousShellSource() : paginatedShellSource());
    return '''<script>
$kStudyUnitJs
$kSentenceAudioOwnershipJs
$kSentenceAudioRelocationJs
window.__fushiShells = {};
${_stripShellScriptTags(shell)}
window.__fushiInstallShell = function(C) {
  if (C.vnMode) return window.__fushiShells.vn(C);
  if (C.continuousMode) return window.__fushiShells.continuous(C);
  return window.__fushiShells.paginated(C);
};
</script>''';
  }

  /// 三个 shell 各自仍以 `<script>…</script>` 形式返回（它们的单测按这个形状钉着），
  /// 拼进引擎时**只**剥掉首尾那一对外层标签。shell 正文里出现的 `<script>` 字样
  /// （注释、字符串字面量）必须原样保留：以前用 `replaceAll` 全局删，会把 BUG-5015
  /// 注释里的「<script> / <style>」一并抠掉，要是哪天出现在字符串里就是静默改写了
  /// 脚本语义（守卫 `reader_engine_static_source_guard_test.dart` 的「整段原样在场」）。
  static String _stripShellScriptTags(String js) => js
      .trim()
      .replaceFirst(RegExp(r'^<script>'), '')
      .replaceFirst(RegExp(r'</script>$'), '')
      .trim();

  // ── Shared JS (properties + methods used by both modes) ────────────

  static const String _sharedJs = r'''
  cueWrappers: new Map(),
  cueRangesMap: new Map(),
  cueRubyElements: new Map(),
  activeCueId: null,
  readerRegexNegated: /[^0-9A-Za-z○◯々-〇〻ぁ-ゖゝ-ゟァ-ヺー-ヿ０-９Ａ-Ｚａ-ｚｦ-ﾝ\u{2E80}-\u{2EFF}\u{2F00}-\u{2FDF}\u{3400}-\u{4DBF}\u{4E00}-\u{9FFF}\u{F900}-\u{FAFF}\u{20000}-\u{2A6DF}\u{2A700}-\u{2EBE0}\u{2F800}-\u{2FA1F}\u{30000}-\u{323AF}]+/gimu,
  readerRegex: /[0-9A-Za-z○◯々-〇〻ぁ-ゖゝ-ゟァ-ヺー-ヿ０-９Ａ-Ｚａ-ｚｦ-ﾝ\u{2E80}-\u{2EFF}\u{2F00}-\u{2FDF}\u{3400}-\u{4DBF}\u{4E00}-\u{9FFF}\u{F900}-\u{FAFF}\u{20000}-\u{2A6DF}\u{2A700}-\u{2EBE0}\u{2F800}-\u{2FA1F}\u{30000}-\u{323AF}]/iu,
  nodeStartOffsets: new WeakMap(),
  // 跨章分段计时（JS 侧）。Dart 的 [ReaderChapterPerfTrace] 只能测到「setup 脚本注入完成
  // → onRestoreComplete 回来」这一整段（真机 ~30ms），无法区分那段里图片等待 / 字符偏移
  // 建表 / 恢复滚动 / IPC 回传各占多少。perfMark 在这几处打点，perfSnapshot 连同浏览器
  // navigation timing（responseEnd / DOMContentLoaded / load）一起随 onRestoreComplete
  // 回传给 Dart。
  //
  // 开关：`_perfOn` 由各 shell 在注入期由 Dart 侧 [ReaderChapterPerfTrace.enabled]
  // 插值写死（见两个 shell 的对象字面量）。生产路径上它恒为 false，perfMark /
  // perfSnapshot 立即 early-return：不读 performance.now()、不走
  // getEntriesByType('navigation')、不做 JSON.stringify。与 Dart 侧同一个开关，
  // 不存在「采集端常开、只 gate 消费端」的无条件热路径开销。
  _perf: {},
  perfMark: function(name) {
    if (this._perfOn !== true) return;
    try { this._perf[name] = performance.now(); } catch (e) {}
  },
  perfSnapshot: function() {
    if (this._perfOn !== true) return '';
    try {
      var out = { marks: this._perf };
      var entries = performance.getEntriesByType ? performance.getEntriesByType('navigation') : null;
      var nav = entries && entries.length ? entries[0] : null;
      if (nav) {
        out.nav = {
          resp: Math.round(nav.responseEnd),
          dcl: Math.round(nav.domContentLoadedEventEnd),
          load: Math.round(nav.loadEventEnd)
        };
      }
      return JSON.stringify(out);
    } catch (e) { return ''; }
  },
  isVertical: function() {
    return window.getComputedStyle(document.body).writingMode === "vertical-rl";
  },
  // 竖排对开（折叠屏书本姿态，reader_content_styles.dart 的 verticalSpreadCss）：竖排 +
  // multicol 行换行（column-wrap: wrap）。每页 = 一个 multicol 行，行沿块轴（vertical-rl 下
  // 从右往左）排开，一屏右页 + 左页。判据读计算样式：不支持 column-wrap 的 WebView 整条忽略
  // 那组声明，这里随之为 false，几何与翻页轴都退回竖排单条。
  isVerticalSpread: function() {
    var cs = window.getComputedStyle(document.body);
    return cs.writingMode === "vertical-rl" && cs.columnWrap === "wrap";
  },
  // 分页翻页轴：'x' = 横排（页沿 x 左→右）、'y' = 竖排单条（页沿 y 上→下）、'xr' = 竖排对开
  // （页沿 x 右→左）。xr 轴上的坐标一律归一化成「到 body 右缘的距离」、滚动量归一化成
  // −scrollLeft，于是首边 / 末边 / 页网格 / 相位与横排同构，下游算法只有一份。
  pagedAxis: function() {
    if (!this.isVertical()) return 'x';
    return this.isVerticalSpread() ? 'xr' : 'y';
  },
  // 兼容旧入参：布尔 vertical（连续 shell 仍这样传：true→'y'、false→'x'）或已解析的轴。
  pagedAxisOf: function(axisOrVertical) {
    if (axisOrVertical === 'x' || axisOrVertical === 'y' || axisOrVertical === 'xr') {
      return axisOrVertical;
    }
    return axisOrVertical ? 'y' : 'x';
  },
  // rect（client 坐标）在翻页轴上的 [start, end)：x = left/right、y = top/bottom、
  // xr = 到 body 右缘的距离（start 取 rect.right、end 取 rect.left）。
  turnSpan: function(axisOrVertical, rect) {
    var axis = this.pagedAxisOf(axisOrVertical);
    if (axis === 'xr') {
      var right = document.body.getBoundingClientRect().right;
      return { start: right - rect.right, end: right - rect.left };
    }
    return axis === 'y'
      ? { start: rect.top, end: rect.bottom }
      : { start: rect.left, end: rect.right };
  },
  // turnSpan 的批量版：调用方在循环外读好 body 右缘（xr 轴才用得到）传进来，循环内逐矩形
  // 换算不再各读一次 document.body.getBoundingClientRect()。前提是循环期间不滚动、不改
  // 排版（buildPaginationMetrics 满足）。axis 须是已解析的轴；非 xr 轴与 turnSpan 完全相同。
  turnSpanWithin: function(axis, rect, bodyRight) {
    if (axis === 'xr') return { start: bodyRight - rect.right, end: bodyRight - rect.left };
    return this.turnSpan(axis, rect);
  },
  // BUG-493 根因修复：_reanchorPending 的唯一写入口（清旗单点化，_sharedJs 两 shell 共用）。
  // true→false 转换 = 重锚 settle，那一刻（bridge 可用时）callHandler('onReanchorSettled')
  // 通知 Dart 补刷一次进度（webview.part.dart 注册），事件驱动替代旧的 Dart 侧 120ms×8
  // 轮询重试——setChromeInsets/updatePageSize/begin·commit 系列任何一处清旗（含 commit
  // 成功之外的逃逸路径）都会通知，进度不再锁死等 10s 轮询。
  _setReanchorPending: function(value) {
    var settled = this._reanchorPending === true && value !== true;
    this._reanchorPending = value === true;
    // 重锚落定 = 排版已按新几何落定：所有高亮的窄条层（__fushiLanes，按文字片段量出的绝对坐标）
    // 按新排版重画。
    if (settled && window.__fushiLanes) window.__fushiLanes.repaint();
    if (settled && window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      try { window.flutter_inappwebview.callHandler('onReanchorSettled'); } catch (e) {}
    }
  },
  // BUG-2465：重锚的落定一律排在下一帧（rAF），但页面隐藏时（macOS 窗口不可见 /
  // 隐藏、Chromium 最小化）浏览器冻结 requestAnimationFrame，`_reanchorPending` 就一直
  // 挂着——stableProgress 恒 null、位置永不落库、账本永不 arrive，直到窗口回到前台。
  // 隐藏时改用 setTimeout(0)：没有可见帧可等，布局在隐藏文档里照常可读，立刻落定。
  _reanchorFrame: function(fn) {
    if (document.hidden === true) { setTimeout(fn, 0); return; }
    requestAnimationFrame(fn);
  },
  // wave1 去重：content-box 尺寸探针（body clientWidth/Height 扣 padding）。曾在分页/连续
  // 两 shell 尾部各挂一份逐字相同的 window.fushiReader._contentSize = function(){...}；上移进
  // _sharedJs 作对象字面量属性，两 shell 经 $_sharedJs 各得一份、字节等价（_imageMaxBox 经
  // this._contentSize() 调用，属性先于 initialize 求值，定义先于使用）。
  _contentSize: function() {
    var cs = getComputedStyle(document.body);
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var pt = parseFloat(cs.paddingTop) || 0;
    var pb = parseFloat(cs.paddingBottom) || 0;
    return { w: (document.body.clientWidth || window.innerWidth) - pl - pr, h: (document.body.clientHeight || window.innerHeight) - pt - pb };
  },
  // TODO-1285（图片挤压根因修复）：每页多列(pageColumns>=2)时 multicol 把「turn 轴」
  // （横排=宽 / 竖排=高）切成 N 个子列，但图片 max 约束过去恒用整 content-box（cs.w/cs.h）
  // → 整页插图按整页 turn 轴撑开，远超单个子列 → 溢出本列、盖住相邻列正文（用户报「图片
  // 被挤压」的真相：宽插图横跨两列压字）。修复：turn 轴的图片 max 改用**浏览器 used 子列宽**
  // getComputedStyle(body).columnWidth（与 getScrollContext 读的同一权威真值：横排=子列宽、
  // 竖排=子列高），图片正好落进本列不越界；block 轴（横排=高 / 竖排=宽）仍用整 content-box
  // （每列在 block 轴填满整页），不变。仅当 used 子列明显窄于整轴（真 pageColumns>=2）才夹到
  // 子列；单列 / 连续 / VN（无 column-count → columnWidth=='auto'→NaN，或子列≈整轴）回退整轴、
  // 与旧 cs.w/cs.h 字节等价（零回归，不碰 TODO-729/753/792 分页几何）。ratio 恒作用在宽（与旧同）。
  // BUG-2652：setChromeInsets 的重锚只为补偿「inset 改变 → body padding 改变 → 重排」。
  // 下发的 inset 与已生效的变量逐值相同、图片盒也不变时根本没有重排，采样首字锚
  // 只会读到**尚未落定的视口**：iOS 上同一个 WKWebView 原地换章（切滚动/分页模式等
  // 结构性重载）后，恢复滚动刚写下去的头几帧里原生侧会让 scrollX/scrollY 瞬时读成 0，
  // 此刻采到的锚就是章首，rAF 里 scrollToCharOffset(0) 便把用户钉回章首并落库。
  // 这里判「无变化」，调用方直接返回——不采样、不置旗、不动 metrics。
  _chromeInsetsUnchanged: function(topPx, bottomPx) {
    var st = document.documentElement.style;
    if (st.getPropertyValue('--chrome-top-inset') !== topPx + 'px') return false;
    if (st.getPropertyValue('--chrome-bottom-inset') !== bottomPx + 'px') return false;
    var box = this._imageMaxBox();
    return st.getPropertyValue('--fushi-image-max-width') === box.w + 'px' &&
        st.getPropertyValue('--fushi-image-max-height') === box.h + 'px';
  },
  _imageMaxBox: function() {
    var cs = this._contentSize();
    var ratio = (typeof this._imageWidthRatio === 'number') ? this._imageWidthRatio : 1;
    var vertical = this.isVertical();
    var turnFull = vertical ? cs.h : cs.w;
    var usedColW = parseFloat(getComputedStyle(document.body).columnWidth);
    var multicol = usedColW > 0 && usedColW < turnFull - 1;
    if (vertical) {
      var h = multicol ? Math.round(usedColW) : cs.h;
      // 竖排对开：一页的宽 = multicol 行的块向尺寸 column-height（半个 content-box 宽），
      // 宽插图按整 content-box 撑开会压过中缝盖到另一页。没有 column-height（未对开 /
      // WebView 不支持 → 'auto' 或 undefined → NaN）时原样用整 content-box 宽。
      var spreadW = parseFloat(getComputedStyle(document.body).columnHeight);
      var w = spreadW > 0 && spreadW < cs.w ? spreadW : cs.w;
      return { w: Math.max(1, Math.floor(w * ratio)), h: Math.max(1, h) };
    }
    var w = multicol ? usedColW : cs.w;
    return { w: Math.max(1, Math.floor(w * ratio)), h: Math.max(1, cs.h) };
  },
  isFurigana: function(node) {
    var el = node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
    return !!(el && el.closest('rt, rp'));
  },
  normalizeText: function(text) {
    return (text || '').replace(this.readerRegexNegated, '');
  },
  // 统计 / 进度口径：学习单位数（无空格文字按码点、空格分词文字按连续串）。与 Dart
  // countStudyChars 逐样本对拍（study_char_count_parity_test.dart）。**不要**改回
  // normalizeText——那套白名单是有声书 cue 匹配与纯图片章判定的坐标系，见
  // reader_study_unit_script.dart 的「与匹配 / 归一化的分界」。
  countChars: function(text) {
    return window.fushiStudyUnits.count(text);
  },
  isMatchableChar: function(char) {
    return this.readerRegex.test(char || '');
  },
  // TODO-630 / BUG-366：sasayaki 高亮运行期把 cue 原文 needle 在实时 DOM 归一化全文
  // full 里做 full.indexOf(needle) 重定位（BUG-060）。匹配坐标系（Dart
  // AudioTextNormalizer.normalize）除剥非白名单字符外还做**值折叠**（片假名→平假名 /
  // 大小写折叠 / 全角→ASCII / 半角片假名→全角片假名）；JS 这边过去只剥不折，于是
  // 折叠类书（SRT 片假名 vs EPUB 平假名、全角 vs 半角）needle 在 full 里 indexOf 落空
  // → 回落 hint → 高亮看似「不显示/错位」。下面 foldCodePoint 与 AudioTextNormalizer
  // 的值转换严格同口径。所有折叠都是单 BMP 码元→单 BMP 码元（1:1 码元），因此
  // buildSasayakiNormIndex 的逐码元 map 粒度（代理对 push 两条）保持不变。
  // 码点折叠表与实现只在 kSentenceAudioRelocationJs 写一次（VN 的 cue 重定位同用）。
  foldCodePoint: function(cp) {
    return window.fushiSentenceAudioRelocation.foldCodePoint(cp);
  },
  foldNormalize: function(text) {
    return window.fushiSentenceAudioRelocation.foldText(this.normalizeText(text));
  },
  scrollToProgressContinuous: function(progress) {
    var targetNode = this.findNodeAtProgress(progress);
    if (targetNode && targetNode.parentElement) {
      targetNode.parentElement.scrollIntoView({
        block: progress >= 0.999999 ? 'end' : 'start',
        inline: 'nearest',
        behavior: 'instant'
      });
    }
  },
  findNodeAtProgress: function(progress) {
    var walker = this.createWalker();
    var totalChars = 0;
    var node;
    while (node = walker.nextNode()) {
      totalChars += this.countChars(node.textContent);
    }
    if (totalChars <= 0) return null;
    var targetCharCount = Math.ceil(totalChars * progress);
    var runningSum = 0;
    var targetNode = null;
    walker = this.createWalker();
    while (node = walker.nextNode()) {
      runningSum += this.countChars(node.textContent);
      if (runningSum > targetCharCount) { targetNode = node; break; }
    }
    if (!targetNode) return null;
    // BUG-5015：落点只能取**画出来了**的文本。计数口径（与 calculateProgress / 度量的
    // totalChars 同源）含没有排版盒的文本节点（正文里的 <script> / <style>、书自带
    // display:none 的元素），目标字落在这种节点上时它没有任何矩形：分页 getRect 退回
    // 全零的包围盒，锚 = 0 + 当前滚动量，落点变成「调用前停在哪页」的函数（竖排
    // contentStart > gap 时每落一次还再退一页）；连续的 scrollIntoView 对它是空操作。
    // 进度把这段字算在下一个画出来的节点之前（progressStops 只给有矩形的节点立桩），
    // 所以往后取第一个画出来的节点；后面全都没画出来时取前面最近的一个。
    node = targetNode;
    do {
      if (this.countChars(node.textContent) > 0 && this.renderedTextStartRect(node)) return node;
    } while (node = walker.nextNode());
    walker.currentNode = targetNode;
    while (node = walker.previousNode()) {
      if (this.countChars(node.textContent) > 0 && this.renderedTextStartRect(node)) return node;
    }
    return null;
  },
  // 文本节点第一个画出来的片段（宽高都 > 0）的 client rect；节点没有排版盒（祖先
  // display:none、<script> / <style> 正文）或只剩塌缩空白时返回 null。与
  // buildPaginationMetrics 给 progressStops 立桩的「节点首片段」同口径。
  renderedTextStartRect: function(node) {
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    for (var i = 0; i < rects.length; i++) {
      if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
    }
    return null;
  },
  scrollToProgressPaged: function(context, progress) {
    if (context.pageSize <= 0 || progress <= 0) {
      this.setPagePosition(context, this.contentFirstPageScroll(context));
      return;
    }
    if (progress >= 0.99) {
      this.setPagePosition(context, Math.max(0, this.contentLastPageScroll(context)));
      return;
    }
    var targetNode = this.findNodeAtProgress(progress);
    // BUG-5015：锚取节点第一个画出来的片段，不经 getRect 的包围盒兜底——那个兜底对
    // 没有排版盒的文本给全零矩形，锚就退化成当前滚动量。
    var rect = targetNode ? this.renderedTextStartRect(targetNode) : null;
    if (rect) {
      var scroll = this.getPagePosition(context);
      var anchor = this.turnSpan(context.axis, rect).start + scroll;
      this.setPagePosition(context, this.alignToPage(context, anchor));
    }
  },
  // ── 迟到图片的语义重锚（TODO-1229 案B 的一般化 · BUG-1140 第二轮）─────────
  //
  // 恢复落点由「章内**语义锚**」定义：精确字符偏移（restoreToCharOffset）、粗粒度
  // progress（restoreProgress —— progressStops 同样是字符域）、或 fragment 目标元素。
  // 这三种锚本身与图片是否已 decode 无关，但把锚**换算成 scroll** 的那一步依赖当下
  // 几何：锚之前若有尚未 load 的图（0×0），换算结果就少了那些图的高度。图片随后
  // load、几何后移，冻结的 scroll 便指向别的内容——用户看到的位置漂了，随后
  // onReaderScroll 还会把这个漂掉的读数落库。
  //
  // 修法不是「恢复前等图片」（那正是要消除的整个加载周期），而是**图片 load 后按同一个
  // 语义锚重算一次**：终态与「图片本来就在」等价。仅在恢复落地后、用户尚未翻页的窗口内
  // 有效（paginate 清资格），且只由真正改变几何的 block 图 load 触发。重锚是程序化滚动，
  // 走既有 onReaderScroll 通道把**修正后**的位置落库（既有 >=0.99 章末重锚同一条路）。
  //
  // BUG-2744：锚是「阅读器**当前**正在展示的语义目标」，不是「本章打开时的落点」。程序化
  // 揭示（有声书跟读 highlightSentenceAudioCue → revealElement、跨插图暂停
  // __fushiRevealTarget、搜索命中）一旦把视口带到新目标，目标就换了——分页 scrollToRange /
  // 连续 scrollToTarget 在这里登记 {target}（Range 或元素），替换恢复锚。否则跟读翻过几页后
  // 前方的图才 load，重锚把视口拽回开章那页（横排听书「插图位置闪一下、图被跳过」）；跨图
  // 暂停时滚到尚未 load 的插图（0 尺寸占位），load 后又对齐回那张图而不是停在错页。
  registerImageLateAnchor: function(anchor) {
    this.clearImageLateAnchor();
    if (!anchor) return;
    if (typeof anchor.charOffset === 'number') {
      this.__imgReanchorCharOffset = anchor.charOffset;
      this.__imgReanchorCharOffsetEnd = anchor.endCharOffset;
    } else if (typeof anchor.progress === 'number') {
      this.__imgReanchorProgress = anchor.progress;
    } else if (anchor.fragment) {
      this.__imgReanchorFragment = anchor.fragment;
    } else if (anchor.target) {
      // Range 是活的（DOM 变动后边界自动跟随，迟到的图 load 被包进 .block-img-wrapper 后仍选中
      // 那张图），复制一份避免与调用方共用（搜索把同一个 Range 交给了 CSS.highlights）。
      this.__imgReanchorTarget = typeof anchor.target.cloneRange === 'function'
        ? anchor.target.cloneRange() : anchor.target;
    }
  },
  clearImageLateAnchor: function() {
    // 明确导航替换语义落点；分页的旧几何回调不能再把用户拉回去。
    if (typeof this._invalidateGeometryReanchor === 'function') {
      this._invalidateGeometryReanchor();
    }
    // 锚代际：每次替换 / 清除都 +1。延后执行的回调（分页 _alignRangeToPage 的下一帧复核）
    // 凭它判断「我落页时的那个目标还是不是当前目标」，不是就不再写位置（BUG-4808）。
    this.__imgAnchorGen = (this.__imgAnchorGen || 0) + 1;
    this.__imgReanchorProgress = null;
    this.__imgReanchorCharOffset = null;
    this.__imgReanchorCharOffsetEnd = -1;
    this.__imgReanchorFragment = null;
    this.__imgReanchorTarget = null;
  },
  // BUG-2744 审查：**恢复锚**（BUG-2652 连续 beginRestoreReanchor 读的那一个）与上面的迟到
  // 图片锚分开存。图片锚会被程序化揭示替换（跟读 / 跨图 / 搜索的 {target}），而「播放中恢复
  // 完成」时 Dart 先同步下发跟读揭示（_onRestoreComplete → _updateCurrentCue → highlight
  // evaluateJavascript），之后才调 beginRestoreReanchor——两次 JS 按 FIFO，揭示总是先到。
  // 共用一个字段时揭示把字符锚换成 {target}，begin 退回现场采样，iOS 同一 WKWebView
  // 头几帧 scroll 读 0 → 采到章首 → commit 钉回章首并落库（BUG-2652 回归）。
  // 不变量：只由恢复入口（restoreToCharOffset 精确锚写入；restoreProgress / jumpToFragment /
  // 越界回退写 null）与用户翻页 paginate（写 null）改写；揭示、迟到图片重锚都不碰它。
  _setRestoreCharAnchor: function(charOffset, endCharOffset) {
    this.__restoreCharOffset = typeof charOffset === 'number' ? charOffset : null;
    this.__restoreCharOffsetEnd = endCharOffset;
  },
  // BUG-2748：捕获阶段只认领滚动意图，放弃迟到图片锚与恢复锚。
  // 输入不代表位移：手柄 touchmove、边界 wheel、滚动条 pointerdown 都可能没滚动。
  // 选区只在真实滚动坐标变化或成功翻页后清理，不能在 target 手柄监听前清掉它。
  noteUserScroll: function() {
    this.clearImageLateAnchor();
    this._setRestoreCharAnchor(null);
  },
  // 连续滚动保留活动拖选；显式翻页 / 分页程序化换页则结束旧拖选会话。
  // shell 决定失效语义，selection 模块负责完整清理及 Flutter 通知。
  _clearSelectionOnViewportChange: function(force) {
    var s = window.fushiSelection;
    if (force && s && typeof s.clearSelection === 'function') {
      s.clearSelection();
    } else if (s && typeof s.clearSelectionOnViewportChange === 'function') {
      s.clearSelectionOnViewportChange();
    }
  },
  // 连续 shell 独有 scrollToChapterEnd —— 与既有重锚回调同一条判别（不能用
  // scrollToProgressPaged，那是 _sharedJs 两 shell 都有的，连续会误走分页分支）。
  _isContinuousShell: function() {
    return typeof this.scrollToChapterEnd === 'function';
  },
  reapplyImageLateAnchor: function() {
    // 卷页预览中（正文暂时落在相邻页、用户还没决定翻不翻）：先记下，提交即作废、
    // 回卷后由 curlRevert 补做，不在预览页上把视口拽走。
    if (this._curl) {
      this._curlLateAnchorPending = true;
      return false;
    }
    // 迟到图片按已登记目标重新定位；旧的几何采样锚不再拥有当前位置。
    if ((this.__imgReanchorTarget || this.__imgReanchorFragment ||
        (typeof this.__imgReanchorCharOffset === 'number' && this.__imgReanchorCharOffset > 0) ||
        typeof this.__imgReanchorProgress === 'number') &&
        typeof this._invalidateGeometryReanchor === 'function') {
      this._invalidateGeometryReanchor();
    }
    // BUG-2744：程序化揭示的目标——对齐回这个目标本身（分页落到它起始边所在页；连续按
    // 跟读同一套安全带判据滚回可见），绝不回退到开章落点。
    var target = this.__imgReanchorTarget;
    if (target) {
      if (this._isContinuousShell()) this.scrollToTarget(target);
      else this._alignRangeToPage(target);
      return true;
    }
    var co = this.__imgReanchorCharOffset;
    if (typeof co === 'number' && co > 0) {
      if (this._isContinuousShell()) {
        this.scrollToCharOffset(co, this.__imgReanchorCharOffsetEnd);
      } else {
        this.scrollToCharOffset(co);
      }
      return true;
    }
    if (this.__imgReanchorFragment) {
      return this.alignToFragmentTarget(this.__imgReanchorFragment);
    }
    var p = this.__imgReanchorProgress;
    if (typeof p !== 'number') return false;
    if (this._isContinuousShell()) {
      if (p >= 0.99) this.scrollToChapterEnd();
      else if (p <= 0) this.scrollToChapterStart();
      else this.scrollToProgressContinuous(p);
      return true;
    }
    var rctx = this.getScrollContext();
    if (!rctx || rctx.pageSize <= 0) return false;
    this.scrollToProgressPaged(rctx, p);
    return true;
  },
  // gap-readerjs1-2：本文档是否已经给 Dart 发过恢复回执（成功或失败）。初次恢复链
  // 只该有一个结局；notifyRestoreFailed 据此不在成功回执之后再补一条失败回执。
  _restoreReceiptSent: false,
  notifyRestoreComplete: function() {
    this._restoreReceiptSent = true;
    this.perfMark('restoreDone');
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler(
        'onRestoreComplete',
        this.perfSnapshot(),
        C.navigationGeneration
      );
    }
    if (typeof this.warmPaginationMetrics === 'function') {
      this.warmPaginationMetrics();
    }
  },
  // gap-readerjs1-2：初始化 / 初次恢复链同步抛出时的失败出口。原先异常只让
  // `Promise.all(imagePromises).then(...)` 变成无人处理的 rejected promise，
  // onRestoreComplete 永远不来，Dart 只能干等 8 秒内容就绪兜底。现在发一条带代际的
  // onRestoreFailed，Dart 立刻走与兜底同一条收尾（_failNavigation）。已发过回执的
  // 文档不再补发：失败只代表「还没落地的那次初次恢复」。
  notifyRestoreFailed: function(error) {
    try { if (window.console && console.error) console.error('[FushiReader] initial restore failed', error); } catch (_ignored) {}
    if (this._restoreReceiptSent === true) return;
    this._restoreReceiptSent = true;
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler(
        'onRestoreFailed',
        String(error && error.message ? error.message : error),
        C.navigationGeneration
      );
    }
  },
  // BUG-4975 续：恢复入口把「落定 + 回执」排进 setTimeout 的回调里，回调里抛的异常
  // 既不在入口返回的 promise 里，也不在初次恢复链里，回执永远不来。凡是负责发回执的
  // 延后回调都经它包一层：抛出即改发失败回执（已发过回执的文档只记 console.error）。
  _restoreCallback: function(callback) {
    var self = this;
    return function() {
      try {
        callback();
      } catch (callbackError) {
        self.notifyRestoreFailed(callbackError);
      }
    };
  },
  createWalker: function(rootNode) {
    var root = rootNode || document.body;
    return document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => this.isFurigana(n) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    });
  },
  getRect: function(target) {
    var rect = target.getClientRects()[0];
    return rect || target.getBoundingClientRect();
  },
  buildNodeOffsets: function() {
    var offsets = new WeakMap();
    var walker = this.createWalker();
    var count = 0;
    var node;
    while (node = walker.nextNode()) {
      offsets.set(node, count);
      count += this.countChars(node.textContent);
    }
    this.nodeStartOffsets = offsets;
    if (this.paginationMetrics !== undefined) this.paginationMetrics = null;
  },
  // BUG-2903：章内文本索引——按文档序列出有可匹配字符的文本节点、各自的章内起始字数与
  // 章总字数。滚动中的进度回报每帧都要「视口边之前有多少字」（onReaderScroll →
  // fushiProgressDetails），旧实现每次对整章做三遍 walk（总字数 / calculateProgress /
  // getLastVisibleCharOffset），后两遍还逐节点 getClientRects——6000 个文本节点的长章
  // 桌面 Chrome 实测一次 150–200ms，滚轮 rAF 缓动（BUG-2830）在其间整段冻住，体感是
  // 「往下滚会卡在某处停一会」。索引只依赖 DOM 文本结构，不依赖几何，建一次即可；
  // 正文 DOM 变化（有声书 span 包裹兜底、注音切换等）由 MutationObserver 记账，取用时
  // 同步 takeRecords 判脏，不吃异步回调的时序。
  //
  // 两个 shell 共用（_sharedJs）：分页的「字符偏移 → 文本节点」（textNodeAtCharOffset：
  // 恢复落页 / 每次进度采样的页上校验 charOffsetOnCurrentPage）、越界判据与扫描兜底此前
  // 也各自从章首逐节点 walk——10 万字单章桌面 Chrome 实测章末一次 fushiProgressDetails
  // 19ms、插图页（caret 落图走扫描兜底）56ms（路线图 m1 / gap-readerjs1-3）。
  _textIndexCache: null,
  _textIndexObserver: null,
  _textIndex: function() {
    var obs = this._textIndexObserver;
    if (obs && obs.takeRecords().length > 0) this._textIndexCache = null;
    var cache = this._textIndexCache;
    if (cache && cache.body === document.body) return cache;
    if (!obs) {
      var self = this;
      obs = new MutationObserver(function() { self._textIndexCache = null; });
      this._textIndexObserver = obs;
    }
    obs.disconnect();
    obs.observe(document.body, {childList: true, characterData: true, subtree: true});
    var nodes = [];
    var starts = [];
    var total = 0;
    var walker = this.createWalker();
    var node;
    while (node = walker.nextNode()) {
      var len = this.countChars(node.textContent);
      if (len <= 0) continue;
      nodes.push(node);
      starts.push(total);
      total += len;
    }
    cache = {body: document.body, nodes: nodes, starts: starts, total: total};
    this._textIndexCache = cache;
    return cache;
  },
  // BUG-492 (TODO-1053 Bug A) 越界判据（分页/连续共用，_sharedJs）：charOffset 是否落在
  // 本章可匹配字符总数之内。恢复端用它护住旧脏收藏——写入端曾把某句错记成相邻章
  // sectionIndex，恢复加载错章后 charOffset 可能超本章字符总数 → 定位静默失败停错位。
  // 越界即回退章首（确定性落点）而非静默停。与 scrollToCharOffset 的走查同口径
  // （countChars / createWalker，furigana 已 REJECT）。>=0 且在范围内返 true。
  charOffsetInRange: function(charOffset) {
    if (typeof charOffset !== 'number' || charOffset < 0) return false;
    return charOffset < this._textIndex().total;
  },
  // 章内第 charOffset 个学习单位落在哪个文本节点：返 {node, remaining}（remaining = 该节点内
  // 目标单位之前的单位数），越界返 null。分页 scrollToCharOffset 与 charOffsetOnCurrentPage
  // 共用这一份走查（countChars / createWalker 口径，furigana 已 REJECT）——两处各写一份时
  // 只改一处就会让「落页」与「页上校验」对同一个偏移给出不同的字。
  // 走章内文本索引二分：索引只收字数 > 0 的节点，与逐节点累加的「第一个 running + 字数 >
  // charOffset 的节点」是同一个（零字节点永远不满足那个条件）。
  textNodeAtCharOffset: function(charOffset) {
    if (typeof charOffset !== 'number' || charOffset < 0) return null;
    var index = this._textIndex();
    if (charOffset >= index.total) return null;
    var starts = index.starts;
    var lo = 0;
    var hi = starts.length - 1;
    while (lo < hi) {
      var mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= charOffset) lo = mid;
      else hi = mid - 1;
    }
    return { node: index.nodes[lo], remaining: charOffset - starts[lo] };
  },
  // WebKit vertical text can give a collapsed caret range an all-zero rect,
  // even for an off-screen character. Measure that character instead; treating
  // the empty rect as a real origin restores every saved anchor to chapter start.
  characterAnchorRect: function(range) {
    var rect = range.getBoundingClientRect();
    if (rect.width > 0 || rect.height > 0) return rect;
    return this.characterGlyphRect(range);
  },
  // BUG-3431：量 range 起点那个字本身的字形盒。塌缩光标落在软换行处时，Chromium 把它
  // 算到上一列 / 上一行的末尾；拿它对齐视口首边，恢复就整列落在上一列，重开一次退一列。
  characterGlyphRect: function(range) {
    var node = range.startContainer;
    if (!node || node.nodeType !== 3) return null;
    var text = node.textContent || '';
    var start = range.startOffset;
    if (start >= text.length) return null;
    var glyph = range.cloneRange();
    // A learning-unit boundary can precede collapsed whitespace. Skip its
    // empty boxes, measuring one code point at a time rather than a union rect.
    while (start < text.length) {
      var end = start + (text.codePointAt(start) > 0xFFFF ? 2 : 1);
      glyph.setStart(node, start);
      glyph.setEnd(node, end);
      var rects = glyph.getClientRects();
      for (var i = 0; i < rects.length; i++) {
        if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
      }
      start = end;
    }
    return null;
  },
  // TODO-736 A-1：连续模式进度的「字符级」分子。移植安卓 reader-continuous.js
  // countCharsBeforeViewport（:92-151）：返回本文本节点里**已滚出视口首边**的可匹配字符
  // 数（与 countChars / isMatchableChar 同口径作分子，calculateProgress 总字符作分母）。
  // 旧连续 calculateProgress 是「整节点 in/out」段落级粗粒度——节点只要有一像素还在视口
  // 就把整节点算未读，跨视口的长节点进度按整节点跳变 → 滚动模式进度感觉「没保存/不动」。
  // 这里对整节点先用 getClientRects 的并集矩形做三态短路（全过=满、全未过=0），仅当节点
  // 跨视口首边时才逐字二分定位首个仍可见字符，O(log n) 不全量遍历。空/零尺寸矩形跳过
  // （图片/折叠盒），代理对用 codePointAt/fromCodePoint 迭代（与 buildSasayakiNormIndex
  // 的码元处理一致），createWalker 已排除 rt/rp 振假名（分子分母同套，不重复计数）。
  //
  // 可选 edge（viewport 量纲）：缺省 = 视口**首边**（横排 0 / 竖排 window.innerWidth），
  // 逐字判据走 isTextOffsetBeforeViewport（TODO-773 守卫钉死其 window 量纲三件套，不加
  // 参数）；显式传入时 = 任意边（连续 getLastVisibleCharOffset 传视口**末边**：横排
  // window.innerHeight / 竖排 0），逐字判据走同算法的通用边版本 isTextOffsetBeforeViewportPaged
  // （名字里的 Paged 是它 body-relative 的出身，语义就是「rect 是否已越过给定边」）。
  countCharsBeforeViewport: function(node, vertical, edge) {
    var text = node.textContent || '';
    var totalChars = this.countChars(text);
    if (totalChars <= 0) return 0;
    var atFirstEdge = edge === undefined;
    if (atFirstEdge) edge = vertical ? window.innerWidth : 0;
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    if (!rects.length) return 0;
    var minStart = Infinity;
    var maxEnd = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      var rect = rects[i];
      if (rect.width <= 0 || rect.height <= 0) continue;
      var start = vertical ? rect.left : rect.top;
      var end = vertical ? rect.right : rect.bottom;
      minStart = Math.min(minStart, start);
      maxEnd = Math.max(maxEnd, end);
    }
    if (vertical) {
      if (minStart >= edge) return totalChars;
      if (maxEnd <= edge || minStart === Infinity) return 0;
    } else {
      if (maxEnd <= edge) return totalChars;
      if (minStart >= edge || minStart === Infinity) return 0;
    }
    var offsets = [];
    var prefixCounts = [0];
    var count = 0;
    var offset = 0;
    while (offset < text.length) {
      offsets.push(offset);
      var char = String.fromCodePoint(text.codePointAt(offset));
      // 学习单位在**串尾**结算，判据吃位置而不是单个字符（见 reader_study_unit_script.dart）。
      if (window.fushiStudyUnits.isUnitEnd(text, offset)) count += 1;
      offset += char.length;
      prefixCounts.push(count);
    }
    var low = 0;
    var high = offsets.length - 1;
    var firstVisible = offsets.length;
    while (low <= high) {
      var mid = Math.floor((low + high) / 2);
      var passed = atFirstEdge
        ? this.isTextOffsetBeforeViewport(node, offsets[mid], text, vertical)
        : this.isTextOffsetBeforeViewportPaged(node, offsets[mid], text, vertical, edge);
      if (passed) {
        low = mid + 1;
      } else {
        firstVisible = mid;
        high = mid - 1;
      }
    }
    return prefixCounts[firstVisible];
  },
  // TODO-736 A-1：单字符是否已滚出视口首边（横排 rect.bottom<=0 / 竖排 rect.left>=innerWidth）。
  // 移植安卓 isTextOffsetBeforeViewport（:142-151）。零尺寸矩形（折叠/不可见）当未过，
  // 让二分把视口首边收敛到首个**真正可见**字符。
  isTextOffsetBeforeViewport: function(node, offset, text, vertical) {
    var char = String.fromCodePoint(text.codePointAt(offset));
    if (!char) return false;
    var range = document.createRange();
    range.setStart(node, offset);
    range.setEnd(node, offset + char.length);
    var rect = this.getRect(range);
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    return vertical ? rect.left >= window.innerWidth : rect.bottom <= 0;
  },
  // TODO-736 A-2：getFirstVisibleCharOffset 的全文扫描兜底。连续模式下 caretRangeFromPoint
  // 在竖排 / ruby / 图片页 / 视口首边落在折叠盒时返 null → getFirstVisibleCharOffset 退化
  // 返 -1（落库丢精确锚、退回章节粒度分数）。本兜底用 countCharsBeforeViewport 全文累加，
  // 返「视口首边之前的可匹配字符总数」= 首个可见字符的绝对字符偏移（与 scrollToCharOffset
  // 的字符坐标系同口径，逆运算），无 caret 几何依赖。仅连续模式调用（分页有 snap/lock）。
  firstVisibleCharOffsetByScan: function() {
    var vertical = this.isVertical();
    // BUG-2903：连续 shell 有章内文本索引，同一个数走二分，不再全章 walk。
    if (typeof this._charsBeforeEdge === 'function') return this._charsBeforeEdge(vertical);
    var walker = this.createWalker();
    var explored = 0;
    var node;
    while (node = walker.nextNode()) {
      if (this.countChars(node.textContent) > 0) {
        explored += this.countCharsBeforeViewport(node, vertical);
      }
    }
    return explored;
  },
  // TODO-773 P0：分页版 getFirstVisibleCharOffset 的扫描兜底。竖排切字号/字体/主题后
  // 页顶常落 ruby / 图片 / 折叠盒 → caretRangeFromPoint 返 null → 分页版三个失败出口
  // 裸 return -1 → beginStyleReanchor 返 -1 → Dart 跳过 commit → CSS 已换但 scrollTop
  // 停残值不滚回 → 文字漂移。连续版在相同三失败点早已回退 firstVisibleCharOffsetByScan，
  // 但**不能裸抄连续版**：连续版沿书写轴的块方向滚动（横排上下 / 竖排左右），首边是
  // window 量纲的 0 / window.innerWidth；分页是 CSS multicol 沿**翻页轴**排列（与
  // getScrollContext / buildPaginationMetrics 同轴：横排列沿 x 左→右、scrollLeft 翻页；
  // 竖排列沿 y 上→下、scrollTop 翻页），前页在横排的**左侧** / 竖排的**上方**，首边是
  // body content-box 的起点（横排 padding-left / 竖排 padding-top，与分页 caret 探点
  // `pl + 2` / `pt + 2` 同量纲）。
  //
  // BUG-2492：此前这三件套抄了连续版的轴（横排比 rect.bottom<=0、竖排比
  // rect.left>=body.clientWidth），在分页几何下前页永远不满足「在首边之前」→ 逐节点累加
  // 恒为 0 → 兜底把任何页都报成章首 0。重锚路径被 scrollToCharOffset 的 `<=0 → 保当前页`
  // 掩住看不出来；统计接入后（fushiProgressDetails 第三/四段）页首角落在插图 / 空行时
  // 整段 [0, 页尾) 被当成本页可见区间，翻走一次就把几千字前文计成已读。仅分页 shell 调用。
  //
  // 走章内文本索引二分（与连续 shell 的 _charsBeforeEdge 同构，只换成翻页轴）：multicol 里
  // 文本节点按文档序沿翻页轴单调排开，二分出第一个不整段在首边之前的节点，再从它起逐个
  // 累加跨边节点的局部计数，遇到整段在首边之后即止。每次只量 O(log n) 个节点的几何。
  firstVisibleCharOffsetByScanPaged: function() {
    var axis = this.pagedAxis();
    var firstEdge = this.pagedFirstEdge(axis);
    var index = this._textIndex();
    var nodes = index.nodes;
    var n = nodes.length;
    if (n === 0) return 0;
    var lo = 0;
    var hi = n;
    while (lo < hi) {
      var mid = (lo + hi) >> 1;
      var j = mid;
      var side = null;
      while (j < hi && (side = this._textNodeTurnSide(nodes[j], axis, firstEdge)) === null) j++;
      if (side === null || side >= 0) hi = mid;
      else lo = j + 1;
    }
    if (lo >= n) return index.total;
    var explored = index.starts[lo];
    for (var k = lo; k < n; k++) {
      var kSide = this._textNodeTurnSide(nodes[k], axis, firstEdge);
      if (kSide === null) continue;
      if (kSide > 0) break;
      explored += this.countCharsBeforeViewportPaged(nodes[k], axis, firstEdge);
    }
    return explored;
  },
  // 文本节点沿翻页轴相对首边的位置：-1 整段在首边之前 / 0 跨边 / 1 整段在首边之后 /
  // null 无几何。判据与 countCharsBeforeViewportPaged 的两个早返回逐条同口径。
  _textNodeTurnSide: function(node, axis, firstEdge) {
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    var minStart = Infinity;
    var maxEnd = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      var rect = rects[i];
      if (rect.width <= 0 || rect.height <= 0) continue;
      var span = this.turnSpan(axis, rect);
      if (span.start < minStart) minStart = span.start;
      if (span.end > maxEnd) maxEnd = span.end;
    }
    if (minStart === Infinity) return null;
    if (maxEnd <= firstEdge) return -1;
    if (minStart >= firstEdge) return 1;
    return 0;
  },
  // 分页翻页轴上「当前页 content-box 起点」（body-relative）：横排 = padding-left、竖排 =
  // padding-top、竖排对开（xr，到 body 右缘的距离）= padding-right。前页的末列在它之前
  // （中间还隔一个列 / 行间距），当前页的首列从它开始。
  // 分页 caret 探点（getFirstVisibleCharOffset 的 `pl + 2` / `pt + 2`）与扫描兜底、
  // 页上校验（charOffsetOnCurrentPage）都以它为首边，三处同量纲。
  // 入参是翻页轴（pagedAxis），兼容旧的布尔 vertical（pagedAxisOf）。
  pagedFirstEdge: function(axisOrVertical) {
    var axis = this.pagedAxisOf(axisOrVertical);
    var cs = getComputedStyle(document.body);
    if (axis === 'xr') return parseFloat(cs.paddingRight) || 0;
    return axis === 'y'
      ? (parseFloat(cs.paddingTop) || 0)
      : (parseFloat(cs.paddingLeft) || 0);
  },
  // 分页翻页轴上「当前页 content-box 终点」（body-relative）：横排 = clientWidth −
  // padding-right、竖排 = clientHeight − padding-bottom、竖排对开（xr）= clientWidth −
  // padding-left（一屏两页的左页左缘，到 body 右缘的距离）。下一页的首列在它之后。
  pagedLastEdge: function(axisOrVertical) {
    var axis = this.pagedAxisOf(axisOrVertical);
    var cs = getComputedStyle(document.body);
    if (axis === 'xr') {
      return document.body.clientWidth - (parseFloat(cs.paddingLeft) || 0);
    }
    return axis === 'y'
      ? document.body.clientHeight - (parseFloat(cs.paddingBottom) || 0)
      : document.body.clientWidth - (parseFloat(cs.paddingRight) || 0);
  },
  // TODO-773 P0：countCharsBeforeViewport 的分页版（body-relative 首边）。与连续版逐字
  // 二分定位同算法，只换轴：分页「在首边之前」= 沿翻页轴落在当前页 content-box 起点之前
  // （turnSpan(axis).end <= firstEdge：横排 rect.right、竖排 rect.bottom、竖排对开到右缘的
  // 距离，BUG-2492），其余三态短路、零尺寸跳过、代理对迭代全部一致。
  countCharsBeforeViewportPaged: function(node, axis, firstEdge) {
    var text = node.textContent || '';
    var totalChars = this.countChars(text);
    if (totalChars <= 0) return 0;
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    if (!rects.length) return 0;
    var minStart = Infinity;
    var maxEnd = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      var rect = rects[i];
      if (rect.width <= 0 || rect.height <= 0) continue;
      // 翻页轴：横排 x（列左→右）、竖排 y（列上→下）、竖排对开 xr（页右→左）。
      var span = this.turnSpan(axis, rect);
      minStart = Math.min(minStart, span.start);
      maxEnd = Math.max(maxEnd, span.end);
    }
    if (maxEnd <= firstEdge) return totalChars;
    if (minStart >= firstEdge || minStart === Infinity) return 0;
    var offsets = [];
    var prefixCounts = [0];
    var count = 0;
    var offset = 0;
    while (offset < text.length) {
      offsets.push(offset);
      var char = String.fromCodePoint(text.codePointAt(offset));
      // 学习单位在**串尾**结算，判据吃位置而不是单个字符（见 reader_study_unit_script.dart）。
      if (window.fushiStudyUnits.isUnitEnd(text, offset)) count += 1;
      offset += char.length;
      prefixCounts.push(count);
    }
    var low = 0;
    var high = offsets.length - 1;
    var firstVisible = offsets.length;
    while (low <= high) {
      var mid = Math.floor((low + high) / 2);
      if (this.isTextOffsetBeforeViewportPaged(node, offsets[mid], text, axis, firstEdge)) {
        low = mid + 1;
      } else {
        firstVisible = mid;
        high = mid - 1;
      }
    }
    return prefixCounts[firstVisible];
  },
  // TODO-773 P0：isTextOffsetBeforeViewport 的分页版（body-relative 首边）。沿翻页轴判
  // 该字是否整个落在当前页 content-box 起点之前：横排 rect.right<=firstEdge（=padding-left）、
  // 竖排 rect.bottom<=firstEdge（=padding-top）、竖排对开到右缘的距离 <= firstEdge
  // （=padding-right）（BUG-2492：不是连续版的 bottom<=0 / left>=clientWidth）。
  // axis 兼容布尔 vertical：连续 shell 的 countCharsBeforeViewport 传任意边时仍按布尔调用。
  isTextOffsetBeforeViewportPaged: function(node, offset, text, axis, firstEdge) {
    var char = String.fromCodePoint(text.codePointAt(offset));
    if (!char) return false;
    var range = document.createRange();
    range.setStart(node, offset);
    range.setEnd(node, offset + char.length);
    var rect = this.getRect(range);
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    return this.turnSpan(axis, rect).end <= firstEdge;
  },
  // BUG-2492：章内偏移 [charOffset] 处那个学习单位是否画在**当前页**上（沿翻页轴与
  // 当前页 content-box [firstEdge, lastEdge) 相交）。fushiProgressDetails 把
  // getFirstVisibleCharOffset 的结果当可见区间起点喂统计账本，而该函数的三条兜底
  // （caret 失败 / 探点落元素 / 节点基址缺失）各自算出的偏移只保证「尽力」，不保证在
  // 本页；起点若不在本页，[起点, 页尾) 就不是一页而是一整段前文，翻走一次整段入账
  // （iOS 真机一页记了 5172 字）。走 scrollToCharOffset 同款的逐节点走查定位到字、取
  // 其 rect 校验；定位不到 / 零尺寸都按「不在本页」返 false——统计宁可不计。
  charOffsetOnCurrentPage: function(charOffset) {
    if (typeof charOffset !== 'number' || charOffset < 0) return false;
    var located = this.textNodeAtCharOffset(charOffset);
    if (!located) return false;
    var targetNode = located.node;
    var remaining = located.remaining;
    var text = targetNode.textContent;
    // 第 k 个单元结束后的下一个码元未必是第 k+1 个单元的首码元：句读 / 括号（「。」）、
    // 西文分词空格、`<p>\n本文` 的前导折叠空白都落在这里，且软换行处它们可能带着一个落在
    // **前页末行**的非零 rect。unitStartOffset 直接给出目标单元首码点（BUG-3651），再交给
    // characterAnchorRect 跳零尺寸盒（scrollToCharOffset 同款）。
    var textOffset = window.fushiStudyUnits.unitStartOffset(text, remaining);
    if (textOffset >= text.length) return false;
    var cpAt = text.codePointAt(textOffset);
    var range = document.createRange();
    range.setStart(targetNode, textOffset);
    range.setEnd(targetNode, textOffset + (cpAt > 0xFFFF ? 2 : 1));
    var rect = this.characterAnchorRect(range);
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    var axis = this.pagedAxis();
    var firstEdge = this.pagedFirstEdge(axis);
    var lastEdge = this.pagedLastEdge(axis);
    var span = this.turnSpan(axis, rect);
    return span.end > firstEdge && span.start < lastEdge;
  },
  buildSentenceAudioNormIndex: function() {
    // 一次性遍历 DOM 文本节点（createWalker 跳过振假名 rt/rp），构建归一化
    // 全文 full 与反查表 map：map[k] = {node,start,end}（第 k 个归一化字符在其
    // 文本节点内的原始 UTF-16 偏移区间）。归一化口径 = isMatchableChar，与
    // normalizeText 同口径（白名单：假名/汉字/字母数字），再经 foldCodePoint
    // 做值折叠（片假名→平假名/大小写/全角→ASCII），与 Dart AudioTextNormalizer 对齐（TODO-630）。
    var walker = this.createWalker();
    var node;
    var map = [];
    var full = '';
    while (node = walker.nextNode()) {
      var text = node.textContent;
      var i = 0;
      var chunk = '';
      while (i < text.length) {
        var ch = String.fromCodePoint(text.codePointAt(i));
        var next = i + ch.length;
        if (this.isMatchableChar(ch)) {
          // full 是 UTF-16 码元串（full.indexOf 返回码元偏移），map 必须与之同粒度：
          // 星平面字符（CJK 扩展 B+，白名单含  0+）占 2 个码元，push 两条
          // 指向同一原始区间的反查项，否则码元偏移索引逐码点 map 会在代理对后错位。
          for (var u = 0; u < ch.length; u++) {
            map.push({ node: node, start: i, end: next });
          }
          // TODO-630/BUG-366：折叠入 full，与 cue needle(foldNormalize) 同口径。
          // 折叠是 1:1 码元，上面 map 的 ch.length 粒度不变。
          chunk += String.fromCodePoint(this.foldCodePoint(text.codePointAt(i)));
        }
        i = next;
      }
      full += chunk;
    }
    return { full: full, map: map };
  },
  rangesForNormSpan: function(map, normStart, normLen) {
    // 把归一化区间 [normStart, normStart+normLen) 映射成按文本节点分组的 DOM
    // 子区间；同一节点内被跨过的非匹配字符（标点等）一并纳入（保持原视觉）。
    var ranges = [];
    if (normLen <= 0 || normStart < 0 || normStart >= map.length) return ranges;
    var endEx = Math.min(normStart + normLen, map.length);
    var curNode = null, curStart = 0, curEnd = 0;
    for (var k = normStart; k < endEx; k++) {
      var e = map[k];
      if (e.node !== curNode) {
        if (curNode) ranges.push({ node: curNode, start: curStart, end: curEnd });
        curNode = e.node; curStart = e.start; curEnd = e.end;
      } else {
        curEnd = e.end;
      }
    }
    if (curNode) ranges.push({ node: curNode, start: curStart, end: curEnd });
    return ranges;
  },
  collectSentenceAudioCueRanges: function(cues) {
    // BUG-060：高亮坐标由实时 DOM 权威定位。匹配时算出的 start/length 仅作
    // 「提示」，运行时用 cue 原文 text 在实时 DOM 的归一化全文里就近、单调地
    // 重新定位 —— 摆脱 package:html(匹配坐标系) 与浏览器 DOM(渲染坐标系) 逐字
    // 不一致导致的累积偏移。不变量：① 游标 cursor 单调不回退（BUG-2204 起允许
    // 回吃前一条命中的尾巴 OVERLAP 字，但不越过其起点）；② 搜索窗口有界
    // (整句 needle + 半径 WINDOW)，不跳远处重复句；③ 紧接前一条命中处
    // （cursor-OVERLAP..cursor+ADJACENT）的「延续」优先，否则窗口内取离 hint
    // 最近者；④ 未命中回落提示偏移，绝不空高亮。与 Dart 影子
    // ReaderPaginationScripts.resolveCueNormSpansForTesting 同算法。
    //
    // BUG-2204：ASR 字幕前句多带下一句首字（「…高い所。と」+「とはいえ、」）时，
    // 前句命中后游标已越过后句真实起点；只按 hint 就近会撞上远处同前缀句（旧数据
    // 的 hint 本身就指着那里），视口跳到下一页、中间十几句无高亮。延续优先 +
    // 回吃尾巴让后句仍在真实位置命中，并把前句的 span 裁到后句起点。
    var out = [];
    if (!cues.length) return out;
    var idx = this.buildSentenceAudioNormIndex();
    var full = idx.full;
    var map = idx.map;
    // 搜索算法（就近 + 单调 + 有界窗口 + 延续优先 + 回落不推进游标）三种 view mode 共用
    // window.fushiSentenceAudioRelocation.resolveSpans（kSentenceAudioRelocationJs）。
    // TODO-630/BUG-366：needle 用 foldNormalize（剥+折叠），与 full(已折叠)、与 Dart
    // matcher 的折叠坐标系对齐，折叠类书才能 indexOf 命中。
    var hints = [];
    for (var ci = 0; ci < cues.length; ci++) {
      var cue = cues[ci];
      hints.push({
        id: cue.id,
        needle: this.foldNormalize(cue.text || ''),
        hint: cue.start,
        length: cue.length
      });
    }
    var spans = window.fushiSentenceAudioRelocation.resolveSpans(full, hints);
    // BUG-2907：句末「。」与句首「「」按 Hoshi 的标点归属并进当前句（只放宽首尾）。
    var isMatchable = this.isMatchableChar.bind(this);
    for (var si = 0; si < spans.length; si++) {
      out.push({ id: spans[si].id, ranges: window.fushiSentenceAudioOwnership.extendSegments(
        this.rangesForNormSpan(map, spans[si].start, spans[si].len), isMatchable) });
    }
    // TODO-630/BUG-366 observability：full 长度 + 多少 cue 算出空 range（全空=路径/折叠未命中）。
    var emptyRanges = 0;
    for (var oi = 0; oi < out.length; oi++) { if (!out[oi].ranges.length) emptyRanges++; }
    try { console.log('[sentence-audio-hl] collectRanges cues=' + cues.length + ' fullLen=' + full.length +
      ' emptyRanges=' + emptyRanges + (out.length ? ' firstNeedleLen=' + (this.foldNormalize(cues[0].text || '').length) : '')); } catch (e) {}
    return out;
  },
  applySentenceAudioCues: function(cues) {
    if (window.fushiSelection) window.fushiSelection.clearSelection();
    this.resetSentenceAudioCues();
    // TODO-630/BUG-366 observability：payload 是否带 cue、CSS highlights 支持与否、
    // sasayaki 背景色变量值（透明/缺失 → 即使 range 命中也看不见）。一次性诊断只打一行。
    try {
      var n = cues && cues.length ? cues.length : 0;
      if (!this.__sentenceAudioDiagLogged) {
        this.__sentenceAudioDiagLogged = true;
        var bg = '';
        try { bg = getComputedStyle(document.documentElement).getPropertyValue('--fushi-sentence-audio-background-color'); } catch (e) {}
        console.log('[sentence-audio-hl] diag cssHighlightsSupported=' + (!!window.__fushiCssHighlightsSupported) +
          ' sentenceAudioBg="' + (bg || '').trim() + '"');
      }
      console.log('[sentence-audio-hl] applySentenceAudioCues payloadCues=' + n);
    } catch (e) {}
    var cueSegments = this.collectSentenceAudioCueRanges(cues);
    // BUG-643：普通正文也不能再走 ::highlight(fushi-sasayaki)。竖排 WebKit 会按
    // line-height 行盒刷背景，导致无振假名的「の顔色が変わった」比 ruby 基字更宽。
    // 改为：ruby 节点继续收集到 cueRubyElements；普通文本包 fushi-sasayaki-cue span，
    // active 时由 CSS 画同一条 1em 正文 lane。倒序包裹，避免先拆前文导致后续 offset 漂移。
    //
    // BUG-2780：同一父节点下**连续**的片段（普通文字 + 整个 <ruby>）合并进同一个 wrapper，
    // 由 wrapper 一次刷背景。旧实现「每段文字一个 span、每个 ruby 各自加 class 刷背景」
    // 拼出整句，长注音（しゃく 比 釈 宽）撑出的间距归谁由引擎决定：iOS 真机上它落在 ruby
    // 背景盒外（高亮在「会|釈|をす」间断开留缝），iOS 26.5 WebKit 又让 ruby 背景盒与后文
    // span 叠 7.7px（半透明色叠深一条）。间距总在父级行内盒里，包进同一个 wrapper 后缝与
    // 叠色都没有了；注音仍在 wrapper 内容区外（BUG-716 的形态不变）。其中「ruby 整颗
    // 包进 wrapper」这一半已被下面的 BUG-2806 取代：ruby 不再移动。
    //
    // BUG-2806：把整颗 <ruby> 移进 wrapper 会**改排版**。WebKit 只在 ruby 与相邻文字同处
    // 一个父级行内盒边缘之外时才让长注音悬挂到邻字上方；ruby 一进 span，悬挂即被取消，
    // 注音撑出的间距回到行内——iOS 模拟器实测「会釈を」+3.9px、「自嘲気味」注音与「気」
    // 叠的 3px 变成 8px 空隙。包裹在章节加载后异步执行（图片就绪之后），用户看到的就是
    // 翻进新章节后正文「突然岔开」。现在 ruby 永远留在原位：ruby 内的基字文本就地包进
    // ruby 内部的 wrapper（排版与原书逐像素一致）。长注音留下的缝不再逐缝补色：底色由窄条层
    // （__fushiLanes）画，同一行里同一句的片段并成一条。
    // 包裹走共享的 wrapSentenceAudioGroup（切开 / 搬移经 __fushiLiveRanges，不用 extractContents）：
    // 收藏 / 搜索高亮等 live Range 不随包裹塌缩。
    //
    // BUG-3518：WebKit 上切开文本节点会丢掉切口处的字距调整、整行后移（句界被「顶开」），
    // 所以那边不包裹：每句登记成 live Range（cueRangesMap），当前句交给 CSS.highlights（见选区脚本
    // window.__fushiCueRanges）。正文 DOM 不动，排版与原书逐像素一致。
    var self = this;
    var cueRanges = window.__fushiCueRanges;
    if (cueRanges && cueRanges.enabled()) {
      this.withLiveRangeBatch(function() {
        for (var c = 0; c < cueSegments.length; c++) {
          var built = cueRanges.build(cueSegments[c].ranges);
          if (built.length) self.cueRangesMap.set(cueSegments[c].id, built);
        }
      });
      cueRanges.track(this.cueRangesMap);
      this._cueLookupIndex = null; // 反查索引作废（见 cueLookupIndex）
      // 让可绘制包裹（BUG-3323，整节点搬进行内元素、不切开）后的文本索引重建。
      this.buildNodeOffsets();
      return;
    }
    this.withLiveRangeBatch(function() {
      for (var i = cueSegments.length - 1; i >= 0; i--) {
        var id = cueSegments[i].id;
        var segments = cueSegments[i].ranges;
        if (!segments.length) continue;
        var items = self.sentenceAudioWrapItems(segments);
        var wrappers = [];
        var rubyElements = [];
        for (var g = items.length - 1; g >= 0; g--) {
          try {
            var wrapper = document.createElement('span');
            wrapper.className = 'fushi-sentence-audio-cue';
            wrappers.push(self.wrapSentenceAudioGroup(items[g], wrapper));
          } catch (e) {
            for (var k = 0; k < items[g].length; k++) {
              var ruby = self.rubyForNode(items[g][k].node);
              if (ruby && rubyElements.indexOf(ruby) < 0) rubyElements.push(ruby);
            }
          }
        }
        wrappers.reverse();
        rubyElements.reverse();
        if (wrappers.length) self.cueWrappers.set(id, wrappers);
        if (rubyElements.length) self.cueRubyElements.set(id, rubyElements);
      }
    });
    this._cueLookupIndex = null; // 反查索引作废（见 cueLookupIndex）
    this.buildNodeOffsets();
  },
  highlightSentenceAudioCue: function(cueId, reveal) {
    this.clearSentenceAudioCue();
    if (window.__fushiCssHighlightsSupported) CSS.highlights.delete('fushi-sentence-audio');
    var wrappers = this.cueWrappers.get(cueId) || [];
    var rubyElements = this.cueRubyElements.get(cueId) || [];
    // BUG-3518：WebKit 上不包裹，当前句是一组 live Range（见 applySentenceAudioCues）。
    var ranges = this.cueRangesMap.get(cueId) || [];
    // TODO-630/BUG-366 observability：本 cue 拿到几个文本 span/ruby；0+0 → 直接 return null（不高亮）。
    try { console.log('[sentence-audio-hl] highlightCue ranges=' + (wrappers.length || ranges.length) + ' ruby=' + rubyElements.length +
      (!wrappers.length && !rubyElements.length && !ranges.length ? ' RETURN_NULL_no_segments' : '')); } catch (e) {}
    if (!wrappers.length && !rubyElements.length && !ranges.length) return null;
    this.activeCueId = cueId;
    if (ranges.length) window.__fushiCueRanges.show(ranges);
    wrappers.forEach(function(wrapper) { wrapper.classList.add('fushi-sentence-audio-active'); });
    // ruby 元素用 class 高亮（避免 ::highlight 对 ruby 双绘，BUG-110）。底色由窄条层（__fushiLanes）
    // 按这些 class 画一个字高的窄条，同一行的片段并成一条（取代逐缝补 box-shadow）。
    rubyElements.forEach(function(ruby) { ruby.classList.add('fushi-sentence-audio-ruby-active'); });
    if (reveal) {
      var target = wrappers.length ? wrappers[0] : (rubyElements.length ? rubyElements[0] : null);
      var targetRange = !target && ranges.length ? ranges[0] : null;
      // 分页 shell：跟读落到相邻页时固定淡入（_alignRangeToPage 读这面旗）。翻页动画
      // 在途时新位置还没写进 DOM，进度按待落定的目标页算（不读几何、不打断动画）。
      this._audioRevealPageTurn = true;
      var revealed = false;
      try {
        // 反馈 tUJsiLpL9d：shell 有 revealAudioCue 时把整句区间一并交给它（分页量跨页句的
        // 翻页时刻、连续做整行对齐）；没有就走原来的单段揭示。
        if (this.revealAudioCue) {
          revealed = !!this.revealAudioCue(cueId, target, targetRange,
            this.audioCueSpan([].concat(wrappers, rubyElements, ranges)));
        } else {
          revealed = targetRange
            ? !!(this.revealRange && this.revealRange(targetRange))
            : !!(target && this.revealElement && this.revealElement(target));
        }
      } finally {
        this._audioRevealPageTurn = false;
      }
      if (revealed) {
        return this.calculateProgress(
          this.pendingPageTurnTarget ? this.pendingPageTurnTarget() : undefined);
      }
    }
    return null;
  },
  // 有声书当前句的整句区间（反馈 tUJsiLpL9d）：一组片段（包裹 span / ruby 元素 / live Range，
  // 顺序不限）并成一个从最早起点到最晚终点的 Range。没有片段回 null。
  audioCueSpan: function(segments) {
    var span = null;
    for (var i = 0; i < segments.length; i++) {
      var seg = segments[i];
      if (!seg) continue;
      var r;
      try {
        if (seg.nodeType === 1) {
          r = document.createRange();
          r.selectNode(seg);
        } else if (typeof seg.cloneRange === 'function') {
          r = seg.cloneRange();
        } else {
          continue;
        }
      } catch (e) {
        continue;
      }
      if (!span) {
        span = r;
        continue;
      }
      if (r.compareBoundaryPoints(Range.START_TO_START, span) < 0) {
        span.setStart(r.startContainer, r.startOffset);
      }
      if (r.compareBoundaryPoints(Range.END_TO_END, span) > 0) {
        span.setEnd(r.endContainer, r.endOffset);
      }
    }
    return span;
  },
  // 整句区间里按文档序列出的可数字符 [文本节点, 偏移, 码元长度]：跳过注音（createWalker 已
  // 排除 rt/rp）、空白与标点（isMatchableChar，与进度字数同口径）——只数念出声的字。
  audioCueChars: function(span) {
    var out = [];
    if (!span) return out;
    var root = span.commonAncestorContainer;
    if (root && root.nodeType === 3) root = root.parentNode;
    if (!root) return out;
    if (root.nodeType === 3 || root.nodeType === 1) {
      var walker = this.createWalker(root);
      var node;
      while ((node = walker.nextNode())) {
        if (!span.intersectsNode(node)) continue;
        var text = node.textContent || '';
        var from = node === span.startContainer ? span.startOffset : 0;
        var to = node === span.endContainer ? span.endOffset : text.length;
        for (var i = from; i < to; ) {
          var len = text.codePointAt(i) > 0xFFFF ? 2 : 1;
          if (this.isMatchableChar(text.substr(i, len))) out.push([node, i, len]);
          i += len;
        }
      }
    }
    return out;
  },
  // 单个可数字符的字形盒（零尺寸盒跳过），量不到回 null。
  audioCueCharRect: function(entry) {
    var r = document.createRange();
    r.setStart(entry[0], entry[1]);
    r.setEnd(entry[0], entry[1] + entry[2]);
    var rects = r.getClientRects();
    for (var i = 0; i < rects.length; i++) {
      if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
    }
    return null;
  },
  // 反查：把屏幕坐标解析到所属 cue 的标识，供中键 seek 用。先认合成书可点的
  // [data-cue-id]（sentenceIndex），否则用 caret 点在 cueRangesMap / cueWrappers
  // （键=textFragmentId）里做包含判定。命中回 JSON.stringify({type,id})，无命中
  // 回 null。复用既有 cue↔DOM 映射，不碰 normChar 反查数学（规避码点代理对错位）。
  cueIdAtPoint: function(x, y) {
    var el = document.elementFromPoint(x, y);
    if (el && el.closest) {
      var sidEl = el.closest('[data-cue-id]');
      if (sidEl) {
        var sid = sidEl.getAttribute('data-cue-id');
        if (sid !== null) return JSON.stringify({ type: 'sid', id: sid });
      }
    }
    if (!window.fushiSelection || !window.fushiSelection.getCaretRange) return null;
    var caret = window.fushiSelection.getCaretRange(x, y);
    if (!caret) return null;
    return this.cueIdAtDomPoint(caret.startContainer, caret.startOffset);
  },
  // Resolve the actual rendered cue, shared by pointer seek and lookup payloads.
  // Study-unit offsets are not subtitle-normalized character offsets.
  //
  // 查词卡顿（P2）：每次查词（buildSelectionPayload）都会调这里。旧实现对三张表逐 cue 线性
  // 判包含（comparePoint / contains），整章几千句时就是几千次 DOM 调用。现在走懒建的反查
  // 索引（cueLookupIndex）：wrapper / ruby 两支沿命中点的祖先链查表（O(树深)），Range 支对
  // 按起点排好序、两两不重叠的 Range 二分（不满足不重叠就退回线性）。返回值与旧线性扫描逐位
  // 相同——同一 cue 的多个候选里仍按 Map 插入序取第一个（见 cueIdAtDomPointLinear，保留作
  // 参照实现与回退）。
  cueIdAtDomPoint: function(node, off) {
    var el = node && node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
    var sidEl = el && el.closest ? el.closest('[data-cue-id]') : null;
    if (sidEl) return JSON.stringify({ type: 'sid', id: sidEl.getAttribute('data-cue-id') });
    var index = this.cueLookupIndex();
    var found = null;
    if (this.cueRangesMap.size) {
      found = index.ranges ? this.cueIdInSortedRanges(index.ranges, node, off) : undefined;
      if (found === undefined) return this.cueIdAtDomPointLinear(node, off);
      if (found) return JSON.stringify({ type: 'frag', id: found });
    }
    if (this.cueRubyElements.size) {
      found = this.cueOwnerOnAncestors(index.rubyOwner, node);
      if (found) return JSON.stringify({ type: 'frag', id: found.id });
    }
    if (this.cueWrappers.size) {
      var best = this.cueOwnerOnAncestors(index.wrapperOwner, node);
      // BUG-2806：点在注音上时按「同一颗 ruby」归属（与线性版同一判据）。
      var pointRuby = this.rubyForNode(node);
      var viaRuby = pointRuby ? index.wrapperRubyOwner.get(pointRuby) : null;
      if (viaRuby && (!best || viaRuby.order < best.order)) best = viaRuby;
      if (best) return JSON.stringify({ type: 'frag', id: best.id });
    }
    return null;
  },
  // 反查索引：三张 cue 表在 applySentenceAudioCues / resetSentenceAudioCues 时整体重建（两处都
  // 直接把 _cueLookupIndex 置空作废本索引）；另按三表 size 自检，防直接改表（测试与旧调用方会 reset 后手工 set）。
  cueLookupIndex: function() {
    var idx = this._cueLookupIndex;
    if (idx && idx.rangesSize === this.cueRangesMap.size &&
        idx.rubySize === this.cueRubyElements.size &&
        idx.wrappersSize === this.cueWrappers.size) {
      return idx;
    }
    var self = this;
    idx = {
      rangesSize: this.cueRangesMap.size,
      rubySize: this.cueRubyElements.size,
      wrappersSize: this.cueWrappers.size,
      ranges: null,
      rubyOwner: new Map(),
      wrapperOwner: new Map(),
      wrapperRubyOwner: new Map()
    };
    var order = 0;
    // 每个元素只记 Map 插入序里第一个拥有它的 cue（= 线性 forEach 先命中的那个）。
    var own = function(map, key, id, rank) {
      if (key && !map.has(key)) map.set(key, { id: id, order: rank });
    };
    this.cueRubyElements.forEach(function(rubyElements, id) {
      var rank = order++;
      for (var i = 0; i < rubyElements.length; i++) own(idx.rubyOwner, rubyElements[i], id, rank);
    });
    order = 0;
    this.cueWrappers.forEach(function(wrappers, id) {
      var rank = order++;
      for (var i = 0; i < wrappers.length; i++) {
        own(idx.wrapperOwner, wrappers[i], id, rank);
        own(idx.wrapperRubyOwner, self.rubyForNode(wrappers[i]), id, rank);
      }
    });
    idx.ranges = this.sortedDisjointCueRanges();
    this._cueLookupIndex = idx;
    return idx;
  },
  // 边界点 (na, oa) 相对 (nb, ob)：-1 在前 / 0 相同 / 1 在后（DOM 边界点序）。
  compareBoundaryPoint: function(na, oa, nb, ob) {
    var probe = document.createRange();
    probe.setStart(nb, ob);
    return probe.comparePoint(na, oa);
  },
  // 全部 cue Range 按起点排序；只有两两不重叠（前一个的终点 <= 后一个的起点）时返回数组，
  // 否则返回 null（让查询退回线性，保住「插入序第一个」的语义）。Live Range 随 DOM 改动
  // 单调移动，排好的序与不重叠性在改动后仍成立。
  sortedDisjointCueRanges: function() {
    if (!this.cueRangesMap.size) return null;
    var all = [];
    this.cueRangesMap.forEach(function(ranges, id) {
      for (var i = 0; i < ranges.length; i++) all.push({ range: ranges[i], id: id });
    });
    var self = this;
    try {
      all.sort(function(a, b) {
        return self.compareBoundaryPoint(a.range.startContainer, a.range.startOffset,
          b.range.startContainer, b.range.startOffset);
      });
      for (var k = 1; k < all.length; k++) {
        var prev = all[k - 1].range, cur = all[k].range;
        if (this.compareBoundaryPoint(prev.endContainer, prev.endOffset,
            cur.startContainer, cur.startOffset) > 0) {
          return null;
        }
      }
    } catch (e) {
      return null;
    }
    return all;
  },
  // 在排好序、不重叠的 Range 里找包含 (node, off) 的那个（start <= p < end，与线性版的
  // 「comparePoint == 0 且不是终点」同一判据）。返回 cue id / null；量不了（跨文档等）返回
  // undefined，调用方退回线性。不重叠保证至多一个 Range 满足，且必是起点 <= p 的最后一个。
  cueIdInSortedRanges: function(sorted, node, off) {
    try {
      var lo = 0, hi = sorted.length - 1, hit = -1;
      while (lo <= hi) {
        var mid = (lo + hi) >> 1;
        var r = sorted[mid].range;
        if (this.compareBoundaryPoint(r.startContainer, r.startOffset, node, off) <= 0) {
          hit = mid; lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }
      if (hit < 0) return null;
      var range = sorted[hit].range;
      if (range.comparePoint(node, off) === 0 &&
          !(range.endContainer === node && range.endOffset === off)) {
        return sorted[hit].id;
      }
      return null;
    } catch (e) {
      return undefined;
    }
  },
  // 沿 node 的祖先链（含自身）找 owner 表里的元素，返回插入序最靠前的 {id, order}。
  // 等价于线性版的 element.contains(node)：contains 为真 ⇔ 元素是 node 自身或其祖先。
  cueOwnerOnAncestors: function(owners, node) {
    var best = null;
    for (var n = node; n; n = n.parentNode) {
      var owner = owners.get(n);
      if (owner && (!best || owner.order < best.order)) best = owner;
    }
    return best;
  },
  // 旧的线性反查原样保留：Range 支不满足二分前提时的回退，也是一致性测试的参照实现。
  cueIdAtDomPointLinear: function(node, off) {
    var el = node && node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
    var sidEl = el && el.closest ? el.closest('[data-cue-id]') : null;
    if (sidEl) return JSON.stringify({ type: 'sid', id: sidEl.getAttribute('data-cue-id') });
    var found = null;
    if (this.cueRangesMap && this.cueRangesMap.size) {
      this.cueRangesMap.forEach(function(ranges, id) {
        if (found) return;
        for (var i = 0; i < ranges.length; i++) {
          try {
            var r = ranges[i];
            if (r.comparePoint(node, off) === 0 &&
                !(r.endContainer === node && r.endOffset === off)) {
              found = id; break;
            }
          }
          catch (e) {}
        }
      });
      if (found) return JSON.stringify({ type: 'frag', id: found });
    }
    if (this.cueRubyElements && this.cueRubyElements.size) {
      this.cueRubyElements.forEach(function(rubyElements, id) {
        if (found) return;
        for (var i = 0; i < rubyElements.length; i++) {
          if (rubyElements[i].contains(node)) { found = id; break; }
        }
      });
      if (found) return JSON.stringify({ type: 'frag', id: found });
    }
    if (this.cueWrappers && this.cueWrappers.size) {
      // BUG-2806：基字 wrapper 在 ruby 内部，不再包住 rt——点在注音上时按「同一颗 ruby」归属。
      var self = this;
      var pointRuby = this.rubyForNode(node);
      this.cueWrappers.forEach(function(wrappers, id) {
        if (found) return;
        for (var i = 0; i < wrappers.length; i++) {
          if (wrappers[i].contains(node) ||
              (pointRuby && self.rubyForNode(wrappers[i]) === pointRuby)) { found = id; break; }
        }
      });
      if (found) return JSON.stringify({ type: 'frag', id: found });
    }
    return null;
  },
  clearSentenceAudioCue: function() {
    if (!this.activeCueId) return;
    if (window.__fushiCueRanges) window.__fushiCueRanges.hide();
    if (window.__fushiCssHighlightsSupported) CSS.highlights.delete('fushi-sentence-audio');
    var rubyElements = this.cueRubyElements.get(this.activeCueId) || [];
    rubyElements.forEach(function(ruby) { ruby.classList.remove('fushi-sentence-audio-ruby-active'); });
    var wrappers = this.cueWrappers.get(this.activeCueId) || [];
    wrappers.forEach(function(wrapper) { wrapper.classList.remove('fushi-sentence-audio-active'); });
    this.activeCueId = null;
  },
  resetSentenceAudioCues: function() {
    if (window.fushiSelection) window.fushiSelection.clearSelection();
    if (window.__fushiCssHighlightsSupported) CSS.highlights.delete('fushi-sentence-audio');
    this.cueRubyElements.forEach(function(rubyElements) {
      rubyElements.forEach(function(ruby) { ruby.classList.remove('fushi-sentence-audio-ruby-active'); });
    });
    this.cueRubyElements.clear();
    if (window.__fushiCueRanges) {
      window.__fushiCueRanges.hide();
      window.__fushiCueRanges.untrack(this.cueRangesMap);
    }
    this.cueRangesMap.clear();
    var self = this;
    this.withLiveRangeBatch(function() {
      self.cueWrappers.forEach(function(wrappers) { self.unwrap(wrappers); });
    });
    this.cueWrappers.clear();
    this.activeCueId = null;
    this._cueLookupIndex = null; // 反查索引作废（见 cueLookupIndex）
  },
  // BUG-3343：拆包裹与合并文本节点都经 __fushiLiveRanges（定义在选区脚本），查词选区的
  // 「节点 + 偏移」与 live Range 换算到合并后的节点，不随被并掉的节点一起失效。
  unwrap: function(wrappers) {
    var guard = window.__fushiLiveRanges;
    wrappers.forEach(function(wrapper) {
      guard.normalize(guard.unwrap(wrapper));
    });
  },
  scrollToSearchMatch: function(query, hintOffset) {
    if (!query) return null;
    var walker = this.createWalker();
    var node;
    var segments = [];
    while (node = walker.nextNode()) {
      segments.push({ node: node, text: node.textContent });
    }
    var fullText = segments.map(function(s) { return s.text; }).join('');
    var lowerQuery = query.toLowerCase();
    var lowerFull = fullText.toLowerCase();
    var matches = [];
    var searchFrom = 0;
    while (searchFrom <= lowerFull.length) {
      var idx = lowerFull.indexOf(lowerQuery, searchFrom);
      if (idx < 0) break;
      matches.push(idx);
      searchFrom = idx + 1;
    }
    if (!matches.length) return null;
    var bestIdx = matches[0];
    var bestDist = Math.abs(bestIdx - hintOffset);
    for (var m = 1; m < matches.length; m++) {
      var dist = Math.abs(matches[m] - hintOffset);
      if (dist < bestDist) { bestIdx = matches[m]; bestDist = dist; }
    }
    var targetStart = bestIdx;
    var targetEnd = targetStart + query.length;
    var charPos = 0;
    var startNode = null, startOffset = 0, endNode = null, endOffset = 0;
    for (var i = 0; i < segments.length; i++) {
      var seg = segments[i];
      var segEnd = charPos + seg.text.length;
      if (!startNode && targetStart < segEnd) {
        startNode = seg.node;
        startOffset = targetStart - charPos;
      }
      if (targetEnd <= segEnd) {
        endNode = seg.node;
        endOffset = targetEnd - charPos;
        break;
      }
      charPos = segEnd;
    }
    if (!startNode || !endNode) return null;
    // BUG-3323: every text node the match covers must be paintable before the
    // Range exists (see __fushiEnsureHighlightPaintable in the selection script).
    if (window.__fushiCssHighlightsSupported &&
        typeof window.__fushiEnsureHighlightPaintable === 'function') {
      var paintFrom = false;
      for (var segIdx = 0; segIdx < segments.length; segIdx++) {
        if (segments[segIdx].node === startNode) paintFrom = true;
        if (paintFrom) window.__fushiEnsureHighlightPaintable(segments[segIdx].node);
        if (segments[segIdx].node === endNode) break;
      }
    }
    var range = document.createRange();
    range.setStart(startNode, startOffset);
    range.setEnd(endNode, endOffset);
    if (window.__fushiCssHighlightsSupported) {
      CSS.highlights.set('fushi-search', new Highlight(range));
    }
    if (this.scrollToRange) {
      this.scrollToRange(range);
    } else if (this.scrollToTarget) {
      // TODO-1308 问题②（BUG-696 根因②）：旧兜底 range.surroundContents(span) 在
      // rb/rtc 形态书（JIS mono-ruby，如 <ruby><rb>貫</rb>…<rb>禄</rb>…）上，命中词
      // 跨相邻 <rb> 基字时 Range 部分包含元素节点 → 抛 InvalidStateError → 滚动被
      // 跳过；跨章搜索经 _applyPendingPreciseLocate（catch 后只记日志）确定性停在
      // 章节开头。scrollToTarget → getRect 用 getClientRects()[0]，Range 原生支持
      // → 直接滚 Range，不做 DOM 手术（旧 span 无高亮 class 只当滚动靶，且
      // surroundContents 还会切开文本节点、永久残留 span、作废 nodeStartOffsets）。
      this.scrollToTarget(range);
    }
    return this.calculateProgress();
  },
  clearSearchHighlight: function() {
    if (window.__fushiCssHighlightsSupported) {
      CSS.highlights.delete('fushi-search');
    }
  },
''';

  // ── Shared init logic (viewport + SVG + images) ────────────────────

  /// BUG-1140 第二阶段①：恢复锚的三选一从「Dart 注入期挑一条语句」搬到运行时。
  ///
  /// 优先级与旧的 Dart 三元式逐条相同：`initialFragment` 非空 → `jumpToFragment`；
  /// 否则 `initialCharOffset >= 0` → `restoreToCharOffset`；否则 `restoreProgress`。
  /// 分页 shell 只用单点句首锚（旧实现也只传一个参数）。
  ///
  /// BUG-4975 续：恢复入口都是 async 函数，第一个 `await` 之后抛的异常只会让它返回的
  /// promise 变成 rejected。这里把那个 promise `return` 给外层
  /// `Promise.all(imagePromises).then(...)`，异步失败才走得到链尾的失败回执
  /// （[_sharedInitialRestoreCatchJs]）；不 return 时链早已 resolve，异常成了无人处理的
  /// rejection，Dart 只能等 8 秒兜底。
  static const String _paginatedInitialRestoreJs = '''
    if (C.initialFragment !== null && C.initialFragment !== undefined) {
      return window.fushiReader.jumpToFragment(C.initialFragment);
    } else if (C.initialCharOffset >= 0) {
      return window.fushiReader.restoreToCharOffset(C.initialCharOffset);
    } else {
      return window.fushiReader.restoreProgress(C.initialProgress);
    }''';

  /// 连续 shell 版：多一条 BUG-461 的句尾区间对齐分支（`initialCharOffsetEnd >
  /// initialCharOffset` 时透传句尾偏移），其余与 [_paginatedInitialRestoreJs] 相同。
  static const String _continuousInitialRestoreJs = '''
    if (C.initialFragment !== null && C.initialFragment !== undefined) {
      return window.fushiReader.jumpToFragment(C.initialFragment);
    } else if (C.initialCharOffset >= 0) {
      if (C.initialCharOffsetEnd > C.initialCharOffset) {
        return window.fushiReader.restoreToCharOffset(C.initialCharOffset, C.initialCharOffsetEnd);
      } else {
        return window.fushiReader.restoreToCharOffset(C.initialCharOffset);
      }
    } else {
      return window.fushiReader.restoreProgress(C.initialProgress);
    }''';

  /// 有声书 cue 下发：旧实现「有 cue 才注入这一行」，现在「有 cue 才调用」。
  ///
  /// gap-readerjs1-2：cue 应用是恢复链上的附属步骤，它抛异常不该连带吞掉位置恢复
  /// （原先一抛，后面的恢复与 onRestoreComplete 都不执行）。单独隔离、在控制台上报
  /// 真实错误后照常往下恢复；cue 高亮缺失只影响跟读，正文与位置照常可用。
  static const String _sharedSentenceAudioInitJs = '''
    if (C.sentenceAudioCues !== null && C.sentenceAudioCues !== undefined) {
      try {
        window.fushiReader.applySentenceAudioCues(C.sentenceAudioCues);
      } catch (cueError) {
        try { if (window.console && console.error) console.error('[FushiReader] applySentenceAudioCues failed', cueError); } catch (_ignored) {}
      }
    }''';

  /// gap-readerjs1-2：初次恢复链（`Promise.all(imagePromises).then(...)`）的失败出口。
  /// 链里任何一步同步抛出（建偏移表 / 恢复函数）都改发失败回执，不再留一条无人处理的
  /// rejected promise 让 Dart 干等兜底。
  static const String _sharedInitialRestoreCatchJs = '''
  }).catch(function(restoreError) {
    window.fushiReader.notifyRestoreFailed(restoreError);
  });''';

  /// 三种 shell 共用的视口 meta 重写（BUG-1688 第二处：VN shell 原先没跑这段）。
  ///
  /// 缺了它，WKWebView 会按**默认的 980 CSS px** 布局再整体缩放到设备宽——iOS 上实测
  /// `innerWidth=980 / innerHeight=1743`，而 Dart 侧下发的 `dartPageWidth=375`、
  /// `chromeTopInset=44` 全是逻辑像素，两个坐标系差 ~2.6 倍：正文被缩到约四成大小，
  /// 所有按 px 下发的量（chrome 预留、页面盒、caret inset、滑动阈值）也全被按错的
  /// 单位解释。Android 的 WebView 默认就是 device-width、桌面窗口又普遍 ≥980，所以
  /// 这个缺口**只在 iOS 上显形**。VN 必须与分页/连续 shell 用同一份，故此常量公开。
  static const String sharedInitViewportJs = _sharedInitViewport;

  /// 阅读器正文的 viewport 声明，唯一真相源。章节 HTML 交付时就带上
  /// [readerViewportMetaTag]（BUG-2639：否则 WKWebView 在 initialize 跑到之前按
  /// 980 CSS px 布局，iPhone 真机上竖排滚动模式停在那个 0.41 倍的布局里），
  /// [sharedInitViewportJs] 再用同一串覆盖书自带的 viewport meta。
  static const String readerViewportContent =
      'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no';

  static const String readerViewportMetaTag =
      '<meta name="viewport" content="$readerViewportContent"/>';

  static const String _sharedInitViewport =
      '''
  var viewport = document.querySelector('meta[name="viewport"]');
  if (viewport) { viewport.remove(); }
  var newViewport = document.createElement('meta');
  newViewport.name = 'viewport';
  newViewport.content = '$readerViewportContent';
  document.head.appendChild(newViewport);
''';

  /// TODO-861④（移植 Hoshi `f286108`）：[blurImages] 为 true 时给标记为 block-img 的
  /// 大图（含 svg 封面）加 `blurred` 类（CSS 盖 24px 模糊），并装一次性点击监听揭开。
  /// 揭开（移除 `blurred`）连同「吞掉本次放大」由 webview.part.dart 的点击派发处统一
  /// 处理（见 `_fushiRevealBlurredImage`），这里只负责加类 + 标记可揭开。
  /// 测试钩子：暴露共享图片初始化脚本，供 live-WebView 测试直接注入。
  @visibleForTesting
  static String initImagesScriptForTesting() => _sharedInitImages();

  /// 三种阅读 shell 共用的防剧透图片身份与会话揭开语义。
  ///
  /// 图片分类/布局仍由各 shell 自己负责；这段只建立稳定 reveal key、消费 Dart
  /// 会话里的 [ReaderEngineConfig.revealedKeys]，并提供 `_fushiBlurImage`。VN
  /// 过去用 no-op media semantics，导致同一 `blur_images` 设置在第三种视图失效。
  static String imageRevealSemanticsScript() => '''
  var _fushiRevealedKeys = Object.create(null);
  if (C.blurImages) {
    var __fushiKeys = C.revealedKeys;
    if (__fushiKeys && __fushiKeys.length) {
      for (var i = 0; i < __fushiKeys.length; i++) { _fushiRevealedKeys[__fushiKeys[i]] = true; }
    }
  }
  // TODO-1367：暴露给有声书桥接（audiobook_bridge）——音频跟随读过某张图时把它的稳定
  // reveal key 登记进本活集，日后该图（含尚未 load 的图）真正 load 走 _fushiBlurImage
  // 时命中 key 跳过遮罩，与点击 / 手柄揭开同一套「已揭开不再遮罩」真相源（会话内存活集）。
  if (C.blurImages) {
    window.__fushiMarkImageRevealed = function(key) {
      if (key) _fushiRevealedKeys[key] = true;
    };
    // 插图册的「恢复遮罩」反向：把 key 移出活集，正文里这张图下次 load（或宿主
    // 立刻补的 classList.add）就重新遮上。没有它，撤销只改了 Drift 与网格，当前
    // 这次阅读会话的正文仍然记得「已揭开」，重载章节照样不遮 —— 两端对同一张图
    // 给出相反答案。
    window.__fushiUnmarkImageRevealed = function(key) {
      if (key) delete _fushiRevealedKeys[key];
    };
  }
  // BUG-898：稳定 reveal key 归一到「extractDir 相对、decode、正斜杠」路径（如
  // OEBPS/images/foo.jpg），与图片库磁盘 File 的相对路径、Dart ImageRevealKey.normalize
  // 完全一致 —— 三端（阅读器 WebView / 图片库 / Drift 持久表）共享同一 key，才能双向同步。
  // 用 new URL(raw, baseURI) 折叠 ../ 并解析相对 src → 剥 fushi.local 的 /epub/ 前缀 +
  // decodeURIComponent → 相对路径。host 非本资源域（不该发生）时回退原始串。
  function _fushiImageRevealKey(element) {
    if (!element) return '';
    var raw = '';
    if (element.tagName === 'IMG') {
      raw = element.getAttribute('src') || element.src || '';
    } else if (element.querySelector) {
      var im = element.querySelector('image');
      if (im) raw = im.getAttribute('xlink:href') || im.getAttribute('href') || '';
    }
    if (!raw) return '';
    try {
      var u = new URL(raw, document.baseURI);
      if (u.host !== 'fushi.local') return raw;
      var path = decodeURIComponent(u.pathname);
      var pfx = '/epub/';
      var i = path.indexOf(pfx);
      if (i < 0) return raw;
      return path.substring(i + pfx.length);
    } catch (e) { return raw; }
  }
  if (C.blurImages) {
    window.__fushiImageRevealKey = _fushiImageRevealKey;
  }
  function _fushiBlurImage(element) {
    var key = _fushiImageRevealKey(element);
    if (key && _fushiRevealedKeys[key]) return;
    element.classList.add('blurred');
  }''';

  static String _sharedInitImages() {
    // TODO-1289：图片防剧透遮罩「点击揭开后又恢复」根因——揭开只删 DOM `blurred`
    // class，章节 (重)载 / 布局设置切换（writing mode / 分栏 / view mode / spread /
    // blur 开关，均经 _reloadWithCurrentSettings→_loadChapterDirectly）会重跑
    // initialize→_sharedInitImages，无条件给所有 block-img 重加 `blurred` → 揭开丢失。
    // 修复：把「本次阅读会话已揭开」的稳定 key（<img> src / <svg><image> href 相对
    // baseURI 解析成绝对 URL）注入成 map，_fushiBlurImage 命中则跳过重新遮罩。揭开
    // 状态的真相源是 Dart 侧 _revealedImageKeys（内存会话集），经 onImageRevealed
    // 回传持久，重载时再嵌入这里。domStorageEnabled=false 故不用 localStorage。
    // BUG-1140 第二阶段①：整块从「blurImages 为假时**整段不注入**」改成「函数照常
    // 定义、副作用照常受 C.blurImages 门控」。行为等价：`window.__fushiMarkImageRevealed`
    // / `window.__fushiImageRevealKey` 两个全局仍**只在开了防剧透遮罩时**才挂上
    // （caret / 有声书桥接都用 `if (window.__fushiImageRevealKey && …)` 探测），
    // `_fushiBlurImage` 也仍只在开关为真时被调用。
    final String blurFn = imageRevealSemanticsScript();
    const String blurSvgCall = 'if (C.blurImages) _fushiBlurImage(svg);';
    const String blurImgCall = 'if (C.blurImages) _fushiBlurImage(img);';
    return '''
$blurFn
  Array.from(document.querySelectorAll('svg')).forEach(function(svg) {
    var svgImage = svg.querySelector('image');
    if (!svgImage) return;
    if (svg.getAttribute('preserveAspectRatio') === 'none') {
      svg.setAttribute('preserveAspectRatio', 'xMidYMid meet');
    }
    if (svg.classList.contains('gaiji') || svg.classList.contains('gaiji-line')) return;
    // Fixed-layout EPUB covers/illustrations ship as <svg><image> instead of
    // <img>. Give large ones the same block treatment as <img> below (centre
    // via .block-img-wrapper + tap-to-zoom) so they don't fall through as
    // inline content that drifts to the page edge in vertical-rl reflow.
    var iw = parseFloat(svgImage.getAttribute('width')) || 0;
    var ih = parseFloat(svgImage.getAttribute('height')) || 0;
    if (iw <= 256 && ih <= 256) {
      var vb = (svg.getAttribute('viewBox') || '').split(/[ ,]+/);
      iw = parseFloat(vb[2]) || iw;
      ih = parseFloat(vb[3]) || ih;
    }
    if ((iw > 256 || ih > 256) && !svg.closest('.block-img-wrapper')) {
      svg.classList.add('block-img');
      var swrap = document.createElement('div');
      swrap.className = 'block-img-wrapper';
      svg.parentNode.insertBefore(swrap, svg);
      swrap.appendChild(svg);
      $blurSvgCall
    }
  });
  // TODO-1074（根因 A）：restore 不再被「所有 <img> 都 decode 完」阻塞——
  // decoding="async" 让解码离主线程；已完成的图同步分类 block-img，未完成的图不 gate
  // restore，等它 load 后补做归类并失效 paginationMetrics、按语义锚重锚。
  // 不加 loading="lazy"：章节几何要计入每张图的真实尺寸，分页远列的懒图永远进不了
  // 视口、保持 0 尺寸，章节被算短，还没翻完插图就会跨到下一章。
  // 竖排 SVG 封面（<svg><image>）走上面 querySelectorAll('svg') 的同步分支（尺寸取
  // 属性/viewBox，无需 onload）→ BUG-025 行为不变。
  function _fushiClassifyBlockImg(img) {
    var isGaiji = img.classList.contains('gaiji') || img.classList.contains('gaiji-line');
    if (isGaiji) return false;
    if (img.naturalWidth > 256 || img.naturalHeight > 256) {
      if (img.closest('.block-img-wrapper')) return false;
      img.classList.add('block-img');
      var wrapper = document.createElement('div');
      wrapper.className = 'block-img-wrapper';
      img.parentNode.insertBefore(wrapper, img);
      wrapper.appendChild(img);
      $blurImgCall
      return true;
    }
    return false;
  }
  Array.from(document.querySelectorAll('img')).forEach(function(img) {
    img.setAttribute('decoding', 'async');
    if (img.complete && img.naturalWidth > 0) {
      _fushiClassifyBlockImg(img);
    } else {
      // 未完成：restore 不等它。真正 load 后补做 block-img 归类并失效 metrics。
      img.addEventListener('load', function() {
        _fushiClassifyBlockImg(img);
        // 任何图 load 都会改变章节几何（不只是 block 图），缓存的 metrics 一律作废。
        var r = window.fushiReader;
        if (r && r.paginationMetrics !== undefined) r.paginationMetrics = null;
        // TODO-1229 案B / BUG-1140 第二轮：迟到的图 load 后整章几何后移，冻结的
        // restore scrollTop 错位（Chromium 只在 scrollTop=0 自愈）。按本次恢复登记的
        // **语义锚**（char / progress / fragment）重算一次落点，终态与「图片本来就在」
        // 等价。属程序化滚动，不污染 TODO-798 userDriven 因果门；有用户输入
        // （paginate 已 clearImageLateAnchor）则不动。三种锚的分派见 reapplyImageLateAnchor。
        if (r && typeof r.reapplyImageLateAnchor === 'function') {
          r.reapplyImageLateAnchor();
        }
      });
    }
  });
  // TODO-1074：restore/buildNodeOffsets 只等已完成的图（几乎瞬时），未完成图不 gate。
  var imagePromises = [];
''';
  }

  // BUG-1017: `initialize()` runs synchronously inside the outer reader-setup
  // IIFE (webview.part.dart), whose tail removes the `#fushi-cloak`
  // `body{visibility:hidden}` FOUC guard. A synchronous throw in initialize()
  // (e.g. on a fixed-layout SVG vertical cover page with zero text nodes)
  // aborted the IIFE before its tail, stranding the cloak -> the whole book
  // stayed `visibility:hidden` (permanent blank). The VN shell already guards
  // its boot for exactly this reason (reader_visual_novel_scripts.dart) but the
  // paginated / continuous shells used a bare call. Contain the throw here so
  // the IIFE always reaches its cloak removal (and later caret / furigana /
  // gesture setup still installs), and surface the real error on the console so
  // the underlying init failure can still be diagnosed and fixed.
  static const String _sharedInitBoot = '''
function _fushiBootInitialize() {
  try {
    window.fushiReader.initialize();
  } catch (e) {
    try { if (window.console && console.error) console.error('[FushiReader] boot initialize failed', e); } catch (_ignored) {}
    // gap-readerjs1-2：initialize 同步抛出时初次恢复链根本没挂上，onRestoreComplete
    // 永远不来。发失败回执让 Dart 立刻收尾，而不是等 8 秒兜底。
    try { window.fushiReader.notifyRestoreFailed(e); } catch (_ignored) {}
  }
}
window.addEventListener('load', function() {
  _fushiBootInitialize();
});
if (document.readyState === 'complete') {
  _fushiBootInitialize();
}
''';

  // ── Paginated mode ─────────────────────────────────────────────────

  /// 分页 shell 的静态源码（零 per-nav 插值，全部参数改由运行时 `C` 读取）。
  static String paginatedShellSource() {
    // BUG-162: 优先精确字符偏移恢复（restoreToCharOffset），无精确锚（旧存档）才
    // 回退粗粒度 restoreProgress；书签/fragment 跳转仍走 jumpToFragment。
    // BUG-1140 第二阶段①：三选一从「Dart 注入期挑一条语句」改成「运行时按同一优先级
    // 读 C 分派」。判据逐条对齐旧实现（fragment 非空 > charOffset >= 0 > progress）。
    const String initialRestoreScript = _paginatedInitialRestoreJs;
    const String sentenceAudioInit = _sharedSentenceAudioInitJs;

    const int bottomOverlapPx = ReaderLayoutDefaults.bottomOverlapPx;
    const double imageWidthRatio = ReaderLayoutDefaults.imageWidthViewportRatio;
    const String spacerHeight = ReaderLayoutDefaults.trailingSpacerHeightCss;
    const String spacerWidth = ReaderLayoutDefaults.trailingSpacerWidthCss;

    final String initImages = _sharedInitImages();

    return '''<script>
window.__fushiShells.paginated = function(C) {
// BUG-3343：逐字副本，唯一出处 kReaderCssHighlightsSupportedJs（旧 Blink 竖排 ::highlight 画错位置）。
window.__fushiCssHighlightsSupported = (!!(window.CSS && CSS.highlights && window.Highlight) && !(function(){var ua=typeof navigator!=="undefined"&&navigator.userAgent||"";var m=/Chrome\\/(\\d+)\\./.exec(ua);return !!m && +m[1] < 120;})());
window.fushiReader = {
  // 跨章分段计时总开关（Dart [ReaderChapterPerfTrace.enabled] → C.perfTraceEnabled）。
  // false = 生产路径，perfMark / perfSnapshot 零开销。
  _perfOn: C.perfTraceEnabled === true,
  pageHeight: 0,
  pageWidth: 0,
  // TODO-734：纯视口高 V（不含 bottomOverlap=O）。竖排列高几何唯一用它（见
  // getScrollContext），与 CSS --reader-viewport-height 成对。必须先声明 0，否则
  // 首帧读到 undefined→NaN→pageStep 退化成 1。initialize/updatePageSize 会赋为 V。
  viewportHeight: 0,
  paginationMetrics: null,
$_sharedJs
$kSentenceAudioRubyGapJs
$kReaderPageTurnJs
  revealElement: function(element) {
    var range = document.createRange();
    range.selectNodeContents(element);
    return this.scrollToRange(range);
  },
  // BUG-3518：WebKit 上有声书当前句是 Range（不包裹），跟读揭示直接按它定位。
  revealRange: function(range) {
    return this.scrollToRange(range.cloneRange());
  },
  // ── 有声书跨页句（反馈 tUJsiLpL9d 方案 A「读到页边就翻」）──────────────────
  // 跟读揭示当前句都走 revealAudioCue（highlightSentenceAudioCue 与 bridge 的
  // __fushiHighlight 两条路）。跨页分界在**翻页之前**量：翻页淡入在途时 getScrollContext
  // 会同步落位、打断动画，所以落点页按 _alignRangeToPage 同一判据（起始边锚 +
  // alignToPage）先算出来，再数整句里落在「落点页及之前」的字，结果存进 _audioCueSplit。
  // Dart 揭示后取走（audioCuePageSplit），按字数比例换成音频时刻挂在播放 tick 上，声音
  // 到达下一页第一个字时调 revealAudioCueTail 翻过去。页仍是整页，页码 / 恢复 / 动效不变。
  _audioCueSplit: null,
  // 已翻到后半截的那句（key + 翻页锚字的 Range）：同一句再次被揭示（暂停后续播等）时
  // 停在后半截所在页，不翻回句首页。换句、或 Dart 判定音频已回到分界之前
  // （dropAudioCueTail）时作废。
  _audioTail: null,
  revealAudioCue: function(key, target, targetRange, span) {
    this._audioCueSplit = null;
    var tail = this._audioTail && this._audioTail.key === key ? this._audioTail : null;
    if (!tail) this._audioTail = null;
    var startRange = null;
    if (tail) {
      startRange = tail.range.cloneRange();
    } else if (targetRange) {
      startRange = targetRange.cloneRange();
    } else if (target) {
      // selectNode 取元素自身盒（与 __fushiRevealTarget 同口径）：bridge 那条路的 cue
      // 元素可能是空的 img，selectNodeContents 对它取不到 rect。
      startRange = document.createRange();
      startRange.selectNode(target);
    }
    if (!startRange) return false;
    try {
      this._audioCueSplit = this._measureAudioCueSplit(key, span, startRange);
    } catch (e) {
      this._audioCueSplit = null;
    }
    return this.scrollToRange(startRange);
  },
  // 以 anchorRange 的起始边所在页为落点页，量整句 span 在落点页之后的第一个字。
  // 返回 {key, span, before, total, tail}：before = 落点页及之前的可数字数，tail = 下一页
  // 第一个字的 Range；整句都在落点页内（或量不到）回 null。字的页号沿文档序单调，二分。
  _measureAudioCueSplit: function(key, span, anchorRange) {
    if (!span) return null;
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return null;
    var currentScroll = this.getPagePosition(context);
    var anchorRect = this.getRect(anchorRange);
    if (!anchorRect) return null;
    var landing = this.alignToPage(context,
      this.turnSpan(context.axis, anchorRect).start + currentScroll);
    var chars = this.audioCueChars(span);
    if (!chars.length) return null;
    var self = this;
    var pageOf = function(k) {
      var rect = self.audioCueCharRect(chars[k]);
      if (!rect) return null;
      return self.alignToPage(context,
        self.turnSpan(context.axis, rect).start + currentScroll);
    };
    var lo = 0;
    var hi = chars.length;
    while (lo < hi) {
      var mid = (lo + hi) >> 1;
      var page = pageOf(mid);
      if (page === null || page <= landing) lo = mid + 1;
      else hi = mid;
    }
    if (lo <= 0 || lo >= chars.length) return null;
    var entry = chars[lo];
    var tail = document.createRange();
    tail.setStart(entry[0], entry[1]);
    tail.setEnd(entry[0], entry[1] + entry[2]);
    return { key: key, span: span, before: lo, total: chars.length, tail: tail };
  },
  // Dart 取本句的跨页分界：JSON {before, total}；不是这句 / 不跨页回 null。
  audioCuePageSplit: function(key) {
    var split = this._audioCueSplit;
    if (!split || split.key !== key) return null;
    return JSON.stringify({ before: split.before, total: split.total });
  },
  // 声音到达下一页第一个字：翻到那一页（跟读淡入），记下后半截，并按新落点页量下一个
  // 分界（一句跨三页时接着挂观察）。返回新分界（同 audioCuePageSplit）或 null。
  revealAudioCueTail: function(key) {
    var split = this._audioCueSplit;
    if (!split || split.key !== key || !split.tail) return null;
    var tail = split.tail;
    this._audioTail = { key: key, range: tail };
    this._audioCueSplit = null;
    try {
      this._audioCueSplit = this._measureAudioCueSplit(key, split.span, tail);
    } catch (e) {
      this._audioCueSplit = null;
    }
    this._audioRevealPageTurn = true;
    try {
      this.scrollToRange(tail.cloneRange());
    } finally {
      this._audioRevealPageTurn = false;
    }
    return this.audioCuePageSplit(key);
  },
  dropAudioCueTail: function() {
    this._audioTail = null;
  },
  getScrollContext: function() {
    // 翻页动画：update 回调还没落位（旧页快照未截）时有人读几何，先同步落位并跳过这次
    // 动画——读方拿到的必须是新页，绝不能是旧位置（见 reader_page_turn_script.dart）。
    this._flushPendingPageTurn();
    // TODO-729：单一量纲（对齐安卓 reader-paginated.js getScrollContext）。
    // 列周期 = column-width + column-gap。CSS column-width 已等于 content-box
    // （reader_content_styles.dart 按书写轴分支扣 turn 轴 padding），单列正好填满
    // content-box，故真实列周期 == content-box + gap == pageStep。pageStep 是唯一的
    // 「整页步进 / 对齐 / maxScroll 减项」量纲，废除旧的「步进量与可视区减项」双量。
    // maxScroll = totalSize - pageStep（安卓 totalSize - pageSize 同形）：减项与对齐量
    // 同源，末页 floor 边界与真实最后一列严格对齐，杜绝「翻一半跳章」（旧实现减项用
    // 含 padding 的可视区，与对齐量差 padding-gap → 末页错位 ±gap）。
    var vertical = this.isVertical();
    var scrollEl = document.body;
    var cs = getComputedStyle(scrollEl);
    // 竖排对开（xr 轴）是另一种页几何，单独成段，竖排单条 / 横排的推导一行不动。
    if (vertical && cs.columnWrap === 'wrap') return this._spreadScrollContext(scrollEl, cs);
    var contentBox;
    // TODO-753/792（横排 + 竖排亚像素 pageStep 统一）：列周期 = used column-width +
    // column-gap。直接取 getComputedStyle(scrollEl).columnWidth —— 浏览器对 CSS
    // column-width（横排 `calc(page-width − <ml>vw − <mr>vw)`、竖排
    // `max(F, calc(V − margins − F − chrome))`，两轴都解析成亚像素 used 列宽/列高）的
    // 单次解析结果，与 column-gap 一起就是真实列周期。令 JS 翻页网格步距 pageStep ==
    // 浏览器真实列周期，paginate 的 N×pageStep 绝对网格与真实列严格对齐，残差恒 0：
    //   · 横排（TODO-753 真机取证）：消除整数化 scrollEl.clientWidth（CSSOM client* 被
    //     规范取整成 1265，真实列宽 1265.33）泄漏的 δ≈0.33px/页。
    //   · 竖排（TODO-792/773）：消除「injectedV − 双 parseFloat(padding) 重建」与浏览器
    //     「单次 calc 解析 column-width」之间的亚像素失配 —— body padding 的 used 值按设备
    //     像素网格独立 snap，重建路径与 column-width 解析的取整粒度不同 → 每页同号 δ 经
    //     N×pageStep 网格累积 → 竖排文字越翻越向下偏。读 used columnWidth 让 contentBox
    //     按定义恒等于浏览器列周期分量（CSS 端 columnWidth==contentBox 由
    //     reader_vertical_pitch_invariant_test 代数证明，这里读权威的那个，消重建残差）。
    // 只有 columnWidth 解析失败（'auto'/空 → NaN）才按轴回退旧路径，绝不引入双量纲。
    var resolvedColumnWidth = parseFloat(cs.columnWidth);
    if (resolvedColumnWidth > 0) {
      contentBox = resolvedColumnWidth;
    } else if (vertical) {
      // 竖排兜底：注入纯视口高 V − 上下 padding（TODO-734 与 --reader-viewport-height 成对）。
      var pt = parseFloat(cs.paddingTop) || 0;
      var pb = parseFloat(cs.paddingBottom) || 0;
      contentBox = (this.viewportHeight || scrollEl.clientHeight || window.innerHeight) - pt - pb;
    } else {
      // 横排兜底：整数 clientWidth − 左右 padding（仅 columnWidth 不可用时）。
      var pl = parseFloat(cs.paddingLeft) || 0;
      var pr = parseFloat(cs.paddingRight) || 0;
      contentBox = (scrollEl.clientWidth || this.pageWidth || window.innerWidth) - pl - pr;
    }
    // TODO-743（P0 坍塌地板）：CSS column-width 在 cT+cB+F≥V 坍塌区夹了
    // max(Fpx, calc(...)) 地板（reader_content_styles.dart 的 verticalColumnWidthCss），这里
    // 必须用同一个字号地板，否则坍塌区 contentBox 仍归 1 → pageStep 与浏览器真实列
    // 周期失配复活「翻一半跳章」。fontSize 用 getComputedStyle(scrollEl).fontSize ——
    // 即 CSS `body { font-size: <settings.fontSize>px }` 应用到正文的同一运行时值，
    // 保证 CSS 地板 == JS 地板（不靠注入常量、不会漂）。
    var fontFloor = parseFloat(cs.fontSize) || 1;
    contentBox = Math.max(fontFloor, contentBox);
    var gap = parseFloat(cs.columnGap) || 0;
    // TODO-1285（每页列数根因修复）：一页含 N 列（CSS column-count），页步 =
    // N × 真实列周期(used column-width + gap)。N 从 getComputedStyle(body).columnCount
    // 直接读——与上面读 column-width/column-gap 同一权威真值源（CSS 由
    // reader_content_styles 按 pageColumns 成对发 column-count:N + 子列宽 column-width），
    // 无需注入 state、绝不与 CSS 失步。pageColumns=0（自动/无 column-count）→ columnCount
    // = 'auto' → parseInt → NaN → columns=1 → pageStep = contentBox + gap，与旧单列字节
    // 等价（零行为变化）。子列宽 contentBox 由浏览器亚像素解析，N×(contentBox+gap) 恒等
    // 整页 content-box + gap，翻页网格仍落真实列边界，无 TODO-753/792 亚像素漂移。
    // TODO-1285 健壮化根因修复（「相邻页/上下页内容全露出来」复诉）：pageStep 曾直接乘
    // parseInt(cs.columnCount)，若回读到有效数字才对；但 column-count 与 column-width 并存时，
    // 个别 WebView 会把 getComputedStyle(body).columnCount 回读成 'auto'（parseInt→NaN）。
    // 旧兜底 `if(!(columns>0)) columns=1` 此时把 columns 塌成 1 → pageStep = contentBox+gap
    // = **单列步长**，而 CSS 仍渲染 N 列 → 每次翻页只前进一列、视口内 N−1 列与上一页重叠
    // 露出（正是复诉的「上一页和下一页内容全露出来」）。根因：pageStep 不该脆弱依赖单个
    // columnCount 回读。columnCount 读不到有效数字时**绝不塌成 1**，改从真实几何反推 N——
    // 一页恒等于整 content-box（turn 轴），故 N = round((整 content-box + gap)/(used 子列宽 +
    // gap))，代数上 == 名义列数且不依赖 columnCount。整 content-box 从 turn 轴亚像素读：横排
    // getBoundingClientRect().width−左右 padding（分数精度，避开 TODO-753 的整数 clientWidth），
    // 竖排 this.viewportHeight−上下 padding（与上面竖排 contentBox 兜底同源）。columnCount 正常
    // 回读为数字时仍走原快路径、字节不变（Chromium/WebView2 实测回读 == N，零回归）；pageColumns=0
    // 单列(columnCount='auto')反推得 N=1、pageStep 退回 contentBox+gap，与旧单列字节等价。不改
    // contentBox（仍是 used columnWidth），TODO-753/792 亚像素列周期原样保留。
    var columns = parseInt(cs.columnCount, 10);
    if (!(columns > 0)) {
      var fullTurnBox = vertical
        ? ((this.viewportHeight || scrollEl.clientHeight || window.innerHeight)
            - (parseFloat(cs.paddingTop) || 0) - (parseFloat(cs.paddingBottom) || 0))
        : ((scrollEl.getBoundingClientRect().width || scrollEl.clientWidth
              || this.pageWidth || window.innerWidth)
            - (parseFloat(cs.paddingLeft) || 0) - (parseFloat(cs.paddingRight) || 0));
      columns = Math.max(1, Math.round((fullTurnBox + gap) / (contentBox + gap)));
    }
    var pageStep = columns * (contentBox + gap);
    // TODO-792（竖排「文字向下偏移」根因修复·已下沉到 CSS）：曾一度在这里给竖排 pageStep += O
    // 补偿「列被 V+O 容器拉伸」造成的 realPitch>pageStep，但那只治页间累积、治不了页内逐列斜置
    // （斜置同源于列拉伸）。根因修法是让多列容器 body 高 == 纯 V（reader_content_styles.dart 的
    // `body{height:var(--reader-viewport-height)}`）→ 列不再拉伸、used 列高回 793、realPitch 回
    // 815 == 名义 pageStep。故这里**不再补偿**：contentBox+gap 已等于真实列周期，加 O 反会过冲。
    var totalSize = vertical ? scrollEl.scrollHeight : scrollEl.scrollWidth;
    var maxScroll = Math.max(0, totalSize - pageStep);
    // maxScroll 是分页网格的逻辑尾界（仍以唯一 pageStep 为减项）；浏览器实际能赋给
    // scrollTop/scrollLeft 的终点则由 scroll extent - client extent 决定。chrome inset
    // 会让 pageStep 小于 client extent，两者因此可相差半页。物理尾界不是第二套步长，
    // 只用于最后一张无法整页对齐的 terminal clamp。
    var viewportExtent = vertical ? scrollEl.clientHeight : scrollEl.clientWidth;
    var physicalMaxScroll = Math.max(0, totalSize - viewportExtent);
    // BUG-1764（有声书下一页第一句不翻页）/ BUG-875（竖排行尾单字凭空前翻）的共同根因：
    // 分页网格的**相位**。滚动坐标原点是 body 的 padding box 起始边，而列内容从 content box
    // 起始边开始 —— 两者恰差一个 turn 轴起始 padding。故列 j 的起始滚动坐标恒为
    // contentStart + j*pageStep，而不是 j*pageStep。判「某个 anchor 属于第几列」必须先减掉
    // contentStart 再除 pageStep（见 alignToPage）。turn 轴由 vertical 决定：竖排（vertical-rl
    // 的 inline 轴竖直、列向下堆叠、滚 scrollTop）取 paddingTop，横排取 paddingLeft，与
    // getPagePosition / 各落页锚的起始边取轴严格同源。
    var contentStart = vertical
      ? (parseFloat(cs.paddingTop) || 0)
      : (parseFloat(cs.paddingLeft) || 0);
    return {
      vertical: vertical,
      axis: vertical ? 'y' : 'x',
      scrollEl: scrollEl,
      pageSize: pageStep,
      maxScroll: maxScroll,
      physicalMaxScroll: physicalMaxScroll,
      viewportExtent: viewportExtent,
      contentStart: contentStart,
      // BUG-2325：列间距。alignToPage 拿它当「落页网格的下侧容差」——gap 带里没有任何
      // 内容，落进去的锚只可能是后一列列顶被网格漂移带到线下的字。见 alignToPage。
      columnGap: gap
    };
  },
  // 竖排对开的分页几何（xr 轴，见 isVerticalSpread）。与横排两栏同构：一屏 = N 个 multicol
  // 行（N = 2：右页 + 左页），页步 = N ×（行的块向尺寸 column-height + 行距 row-gap）=
  // content-box 宽 + 行距。两个量都从计算样式回读（CSS 端 verticalSpreadCss 同源），与横排
  // 读 used column-width / column-gap 同理：网格步距 == 浏览器真实行周期。滚动坐标归一化为
  // −scrollLeft（vertical-rl 的滚动原点在右缘、向左为负），contentStart = padding-right
  // （首页内容从右侧页边距内开始）。
  _spreadScrollContext: function(scrollEl, cs) {
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var fullTurnBox = (scrollEl.getBoundingClientRect().width || scrollEl.clientWidth
        || this.pageWidth || window.innerWidth) - pl - pr;
    var gap = parseFloat(cs.rowGap) || 0;
    var pageBox = parseFloat(cs.columnHeight);
    if (!(pageBox > 0)) pageBox = Math.max(1, (fullTurnBox - gap) / 2);
    var pages = Math.max(1, Math.round((fullTurnBox + gap) / (pageBox + gap)));
    var pageStep = pages * (pageBox + gap);
    var totalSize = scrollEl.scrollWidth;
    var viewportExtent = scrollEl.clientWidth;
    return {
      vertical: true,
      axis: 'xr',
      scrollEl: scrollEl,
      pageSize: pageStep,
      maxScroll: Math.max(0, totalSize - pageStep),
      physicalMaxScroll: Math.max(0, totalSize - viewportExtent),
      viewportExtent: viewportExtent,
      contentStart: pr,
      columnGap: gap
    };
  },
  getPagePosition: function(context) {
    if (context.axis === 'xr') return 0 - context.scrollEl.scrollLeft;
    return context.vertical ? context.scrollEl.scrollTop : context.scrollEl.scrollLeft;
  },
  lockRootViewport: function() {
    var root = document.documentElement;
    var didScroll = false;
    if (root.scrollTop !== 0) {
      root.scrollTop = 0;
      didScroll = true;
    }
    if (root.scrollLeft !== 0) {
      root.scrollLeft = 0;
      didScroll = true;
    }
    if (window.scrollX !== 0 || window.scrollY !== 0) {
      window.scrollTo(0, 0);
      didScroll = true;
    }
    return didScroll;
  },
  assignPagePosition: function(context, position) {
    if (context.axis === 'xr') {
      context.scrollEl.scrollLeft = 0 - position;
    } else if (context.vertical) {
      context.scrollEl.scrollTop = position;
    } else {
      context.scrollEl.scrollLeft = position;
    }
    this.lockRootViewport();
  },
  // 瞬时定位的唯一入口（恢复 / 跳转 / 重锚 / 搜索 / 有声书跨多页）：先结束正在播的翻页
  // 动画（落点已写死），再瞬时赋值。只有相邻翻页经 turnPageAnimated 播动画。
  setPagePosition: function(context, position) {
    this.finishPageTurnAnimation();
    return this._setPagePositionNow(context, position);
  },
  _setPagePositionNow: function(context, position) {
    var before = this.getPagePosition(context);
    var clamped = Math.min(Math.max(0, position), context.physicalMaxScroll);
    window.lastPageScroll = clamped;
    this.assignPagePosition(context, clamped);
    // paginate、进度 / 字符 / fragment 恢复、音频定位共用此收口。
    // 同位置的 settle / rAF 重写不清，避免清掉落点后新建的选区。
    if (this.getPagePosition(context) !== before) {
      this._clearSelectionOnViewportChange(true);
    }
    return clamped;
  },
  registerSnapScroll: function(initialScroll) {
    if (window.snapScrollRegistered) return;
    window.snapScrollRegistered = true;
    window.lastPageScroll = initialScroll;
    this.lockRootViewport();
    window.addEventListener('scroll', () => {
      if (this.lockRootViewport()) {
        requestAnimationFrame(() => this.lockRootViewport());
      }
    }, { passive: true });
    document.body.addEventListener('scroll', () => {
      this.lockRootViewport();
      // 拖动跟手 / 松手待翻 / 回弹期间 scroll 本就停在两页之间，不得被吸回旧页。
      if (this._followDrag || this._followDragRelease || this._followRebound) return;
      var context = this.getScrollContext();
      if (context.pageSize <= 0) return;
      var currentScroll = this.getPagePosition(context);
      var snappedScroll = Math.round(currentScroll / context.pageSize) * context.pageSize;
      snappedScroll = Math.min(Math.max(0, snappedScroll), context.physicalMaxScroll);
      if (Math.abs(currentScroll - snappedScroll) > 1) {
        this.assignPagePosition(context, window.lastPageScroll || 0);
      } else {
        window.lastPageScroll = snappedScroll;
      }
    }, { passive: true });
  },
  alignToPage: function(context, offset) {
    // 相位修正（BUG-1764/BUG-875 同源根因）：列 j 的起始滚动坐标 = contentStart + j*pageSize
    // （见 getScrollContext 的 contentStart），所以列号 = floor((anchor − contentStart)/pageSize)。
    // 裸 floor(anchor/pageSize) 相当于把网格整体平移了 contentStart：
    //   · contentStart > gap 时，每列末尾 (contentStart − gap) 那段内容被判进下一列 → 落页前翻
    //     一页（BUG-875 竖排行尾单字凭空翻页的真正来源）；
    //   · 反过来下一列开头那段被判成仍属本列 → 该翻不翻（BUG-1764）。
    // 减相位后 alignToPage 就是精确的列号函数，两个方向的错判同时消失，不需要任何可见性特例。
    // 返回值仍落在 j*pageSize 的滚动网格上（页对齐后内容起始边露出 contentStart 的页边距，
    // 与 paginate / pageStepPosition / minScroll 的网格严格同源，网格本身零变化）。
    //
    // BUG-2325（真机 HiBreak 竖排：有声书跟随读到「句首恰在列顶」的句子时退回前一页，下
    // 一句又翻回来）：列号函数还必须带**下侧容差**，否则它在列边界上是零余量的等号判据。
    // 根因是 pageStep 与浏览器真实列周期之间存在**每页累积**的亚像素差：
    //   · pageStep 由 `parseFloat(getComputedStyle(body).columnWidth)` 推出，而 CSSOM 把
    //     used 值序列化成 3 位小数字符串；
    //   · 浏览器内部把 used 列宽量化到 LayoutUnit（1/64 px）再排版。
    //   两者只有在列宽恰好是 1/64 的整数倍时才相等。真机 824x1648@300dpi → DPR 1.875 →
    //   CSS 视口高 878.9333…px（小数！）→ used 列宽 832.9333…px 被量化成 832.921875px，
    //   而 JS 读到 "832.933px" → pageStep 每页比真实列周期大 0.0111px。第 j 列的真实起始
    //   坐标因此比网格线 j*pageStep 低 j*0.0111px：第 9 页起就低过 0.1px，第 89 页低近 1px。
    //   列顶首字的 anchor 恰好等于该列真实起始坐标，于是 floor 把它判进**前一列** → 视口
    //   退回上一页；下一句 cue 不在列顶，anchor 远离网格线，又翻回来。整数 CSS 视口（列宽
    //   本就是 1/64 倍数）零漂移，所以这条只在小数 DPR 设备上现形。
    // 网格线之前恰好是 column-gap 那一段，**没有任何内容**（前一列内容盒在 gap 之前就结束
    // 了），所以落进 gap 带的锚只可能是后一列被漂移带下来的列顶字。列号按「gap 归属后一列」
    // 定义即可，容差用的是几何真值 gap(22px)，不是拍脑袋的 ε：按上面的漂移率能兜住约 1900
    // 页，且列内任意位置（含列末最后一像素，anchor−phase+gap < (j+1)*pageSize）仍落本列，
    // BUG-875 / BUG-1764 两个方向都不受影响。
    // 不去改 pageStep 本身（把它量化到 1/64 是 Blink 实现细节、跨引擎不成立；改列周期口径
    // 会动到 paginate/minScroll/restore 全部落页路径，见 TODO-753/792 的历史）。
    var phase = context.contentStart || 0;
    var gapTolerance = context.columnGap || 0;
    return Math.floor(Math.max(0, offset - phase + gapTolerance) / context.pageSize) * context.pageSize;
  },
  alignContentStartToPage: function(context, offset) {
    // TODO-1179：章首落点只能向下偏置到「包含首行内容边」的那一页。firstContentEdge
    // 恰落在页边界下方 <1px（k*pageStep-ε，sub-pixel）时旧 Math.round 会向上取整到页 k，
    // 但首行内容边实际在页 k-1 → minScroll 抬到页 k、手动前进跳章 progress=0 落第二页、
    // 整页首行被跳。内容起始边恒属于它所在页(floor)，floor 对边界上/下方 sub-pixel 都落
    // 「含首行」那页，绝不跳过首行（宁可多显示半列 padding）。与 scrollToCharOffset /
    // scrollToProgressPaged 的 floor(alignToPage) 落页锚同量纲；此函数只被 minScroll
    // 一处调用，无其它场景受影响。
    // BUG-2325：alignToPage 起带 gap 下侧容差（列顶字不再被网格漂移判进前一列）；章首落点
    // **不吃**这条容差——这里的语义是「绝不跳过首行」，首行内容边真落在前一列末时必须留在
    // 前一列，吃了容差反而会把它推进下一列、跳过首行。故保留裸相位 floor。
    var phase = context.contentStart || 0;
    return Math.floor(Math.max(0, offset - phase) / context.pageSize) * context.pageSize;
  },
  pageStepPosition: function(currentScroll, pitch) {
    if (pitch <= 0) return currentScroll;
    var nearestPage = Math.round(currentScroll / pitch) * pitch;
    return Math.abs(currentScroll - nearestPage) <= 1 ? nearestPage : currentScroll;
  },
  scrollToRange: function(range) {
    // BUG-2744：揭示的目标即阅读器此刻的语义落点，替换恢复锚（见 registerImageLateAnchor）。
    // 不论这次是否真的翻页都要登记：跨图暂停滚到尚未 load 的插图时，0 尺寸占位常还在当前
    // 页（不翻），load 撑开后插图才挪到下一页，得靠这个锚把视口带过去。
    this.registerImageLateAnchor({target: range});
    return this._alignRangeToPage(range);
  },
  _alignRangeToPage: function(range) {
    // BUG-5650：卷页预览中（curlPreview 把正文瞬时落到相邻页，Flutter 覆盖层正盖着截下的
    // 原页卷动）页位置归卷页所有。有声书跟读每换一句就揭示一次，旧实现在预览期间照样
    // 落页，把正文写回当前句所在的原页——卷起的纸下面露出的不是下一页而是同一页，看上去
    // 和上一页叠在一起。与 reapplyImageLateAnchor / _realignRevealTarget 同一处理：只记
    // pending，回卷后 curlRevert 按 scrollToRange 已登记的揭示目标补做，提交翻页则作废。
    if (this._curl) {
      this._curlLateAnchorPending = true;
      return false;
    }
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return false;
    var rect = this.getRect(range);
    var currentScroll = this.getPagePosition(context);
    // BUG-4808：下面「落页后下一帧再落一次」的回调按**当时仍登记着的揭示目标**重算，不写
    // 这里捕获的像素值。锚代际在回调前变了（用户翻页 / 新的恢复或揭示替换了目标）= 位置已
    // 归别人所有，回调不动；没变则重量一次 range（迟到图片在这一帧里把目标顶到别的页时，
    // 跟到目标的新页而不是把视口拽回旧页）。
    var anchorGen = this.__imgAnchorGen;
    // TODO-881：落页锚取起始边（竖排 rect.top、横排 rect.left），与
    // restoreToCharOffset / jumpToFragment / scrollToCharOffset 统一。
    // 旧实现用首段 rect 的几何中点（top/bottom 或 left/right 取中），句首落列后
    // 半段时中点越界相邻列 → floor 前翻，下一句又翻回 = 有声书自动读翻页抖动。
    // 起始边锚恒落「句子起点所在页」，不越界。轴向语义已被起始边路径锁定，不自创轴向。
    // 竖排对开（xr 轴）的起始边是 rect.right（归一化到 body 右缘，见 turnSpan）。
    var startEdge = this.turnSpan(context.axis, rect).start;
    var anchor = startEdge + currentScroll;
    var targetScroll = this.alignToPage(context, anchor);
    // BUG-1764（有声书跟随读到下一页第一句时不翻页）：这里曾有一条
    // `if (startEdge >= 0 && startEdge < context.viewportExtent) return false;` 的
    // 「已可见即不翻」短路，是 BUG-875（竖排行尾单字凭空前翻）的旧修法。它用 client 视口
    // extent 当可见判据，而 client 视口比一页真正的内容（contentBox）宽出 turn 轴两侧 padding：
    // 只要**结束边** padding > column-gap（横排 W>1100px 的宽屏、竖排字号>22 或底栏占位 /
    // 移动端系统 inset），下一页开头那段就落在 [pageStep, viewportExtent) 带内被判成「本页可见」
    // → 该翻不翻，要等到再下一句才翻，表现为「下一页第一句不自动翻页」。
    // 而 BUG-875 的行尾单字与本 bug 的下一页首句在 startEdge / targetScroll 上取值完全相同，
    // 单一阈值结构上区分不了两者 —— 说明判据维度本身就错了。真正的根因是 alignToPage 缺列
    // 网格相位（见那里的注释）：补上相位后，`targetScroll === currentScroll` 已经精确表达
    // 「句首就在本页」，两个方向的错判同时消失，这条特例短路不再需要，删除。
    if (targetScroll === currentScroll) return false;
    var self = this;
    // 有声书跟读（highlightSentenceAudioCue 揭示期间才置 _audioRevealPageTurn）落到**相邻页**
    // 时固定淡入；跨多页、搜索命中、插图揭示等其余 reveal 一律瞬时。
    if (this._audioRevealPageTurn === true && this.pageTurnEffect() !== 'none' &&
        Math.round(Math.abs(targetScroll - currentScroll) / context.pageSize) === 1) {
      this.turnPageAnimated(context, targetScroll, targetScroll > currentScroll, 'fade');
      this.whenPageTurnApplied(function() {
        requestAnimationFrame(function() {
          self._realignRevealTarget(range, anchorGen, true);
        });
      });
      return true;
    }
    this.setPagePosition(context, targetScroll);
    requestAnimationFrame(function() {
      self._realignRevealTarget(range, anchorGen, false);
    });
    return true;
  },
  // _alignRangeToPage 落页后下一帧的复核：揭示目标仍是当前语义锚（代际未变）才按它**现在**
  // 的几何重新落页。keepPageTurn = 正在播跟读淡入，只在位置不符时瞬时改写、不打断动画
  // （与旧实现同）；否则经 setPagePosition 无条件重设（防 reflow 把 scroll 归零）。
  // 卷页预览中（curlPreview 不换锚代际，正文暂时落在相邻页）与 reapplyImageLateAnchor 同样
  // 处理：不在预览页上写位置（否则正文被写回揭示页，而 _curl.base / target 仍指着预览），
  // 记 pending，回卷后由 curlRevert 按仍登记着的揭示目标补做，提交翻页则作废。
  _realignRevealTarget: function(range, anchorGen, keepPageTurn) {
    if (this.__imgAnchorGen !== anchorGen) return;
    if (this._curl) {
      this._curlLateAnchorPending = true;
      return;
    }
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return;
    var anchor = this.turnSpan(context.axis, this.getRect(range)).start
      + this.getPagePosition(context);
    var targetScroll = this.alignToPage(context, anchor);
    if (!keepPageTurn) {
      this.setPagePosition(context, targetScroll);
    } else if (this.getPagePosition(context) !== targetScroll) {
      this._setPagePositionNow(context, targetScroll);
    }
  },
  contentLastPageScroll: function(context) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    return metrics.maxScroll;
  },
  contentFirstPageScroll: function(context) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    return metrics.minScroll;
  },
  warmPaginationMetrics: function() {
    if (this.paginationMetrics) return;
    var run = () => {
      if (this.paginationMetrics) return;
      this.buildPaginationMetrics();
    };
    if (window.requestIdleCallback) {
      window.requestIdleCallback(run, { timeout: 1000 });
    } else {
      setTimeout(run, 200);
    }
  },
  buildPaginationMetrics: function() {
    var context = this.getScrollContext();
    var currentScroll = this.getPagePosition(context);
    // TODO-1179：context.maxScroll = totalSize − pageStep，单一量纲下应恰为末列页的
    // 整页倍数；但竖排 vh/chrome-inset sub-pixel 使 totalSize 比 numCols*pageStep 少
    // 零点几 px → 裸 floor 把 P*pageStep−ε 砍成 (P−1)*pageStep，末列整页(含末行)不可达
    // → 手动后退跳章 progress=0.99 落 maxScroll 停在倒数第二页、末行被跳。加 1px 容差吸收
    // sub-pixel 下溢（要真多一页需近乎一整列真实尾随空间，容差绝不越界；下方 maxScroll 仍
    // 被 lastContentScroll 上限夹住不越过末内容页，setPagePosition 再 clamp 到
    // context.physicalMaxScroll，绝不 overscroll）。与 pageStepPosition / alignContentStartToPage
    // 的 1px sub-pixel 归一同口径。
    var maxAlignedScroll = Math.floor((context.maxScroll + 1) / context.pageSize) * context.pageSize;
    if (context.pageSize <= 0) {
      var emptyMetrics = { minScroll: 0, maxScroll: 0, totalChars: 0, progressStops: [] };
      this.paginationMetrics = emptyMetrics;
      return emptyMetrics;
    }
    var lastContentEdge = 0;
    var firstContentEdge = null;
    var progressStops = [];
    var exploredChars = 0;
    var totalChars = 0;
    // 竖排对开（xr 轴）的坐标要减 body 右缘；整个度量循环不滚动、不改样式，右缘不变，
    // 循环外读一次（turnSpan 每次调用都读一遍，全章逐矩形就是上万次重复读）。
    var bodyRight = context.axis === 'xr' ? document.body.getBoundingClientRect().right : 0;
    var walker = this.createWalker();
    var node;
    while (node = walker.nextNode()) {
      var nodeLen = this.countChars(node.textContent);
      totalChars += nodeLen;
      if (nodeLen <= 0) continue;
      var range = document.createRange();
      range.selectNodeContents(node);
      // 每节点只量一次矩形：首矩形就是 getRect(range) 的结果（同一个 getClientRects()[0]，
      // 没有矩形才退回包围盒），不再让 getRect 重量一遍。
      var rects = range.getClientRects();
      var progressRect = rects[0] || range.getBoundingClientRect();
      var nodeStartEdge = progressRect && progressRect.width > 0 && progressRect.height > 0
        ? this.turnSpanWithin(context.axis, progressRect, bodyRight).start + currentScroll
        : null;
      for (var i = 0; i < rects.length; i++) {
        var rect = rects[i];
        if (rect.width <= 0 || rect.height <= 0) continue;
        var span = this.turnSpanWithin(context.axis, rect, bodyRight);
        var startEdge = span.start + currentScroll;
        var endEdge = span.end + currentScroll;
        firstContentEdge = firstContentEdge === null ? startEdge : Math.min(firstContentEdge, startEdge);
        lastContentEdge = Math.max(lastContentEdge, endEdge);
      }
      if (nodeStartEdge !== null) {
        progressStops.push({ scroll: nodeStartEdge, exploredChars: exploredChars + nodeLen });
      }
      exploredChars += nodeLen;
    }
    var media = document.querySelectorAll('img, svg, image, video, canvas');
    for (var j = 0; j < media.length; j++) {
      var mediaRect = media[j].getBoundingClientRect();
      if (mediaRect.width <= 0 || mediaRect.height <= 0) continue;
      var mediaSpan = this.turnSpanWithin(context.axis, mediaRect, bodyRight);
      var mediaStart = mediaSpan.start + currentScroll;
      var mediaEnd = mediaSpan.end + currentScroll;
      firstContentEdge = firstContentEdge === null ? mediaStart : Math.min(firstContentEdge, mediaStart);
      lastContentEdge = Math.max(lastContentEdge, mediaEnd);
    }
    var startAlignedScroll = firstContentEdge === null ? 0 : this.alignContentStartToPage(context, firstContentEdge);
    // BUG-2819：末页 = 最后内容边所在的那一列，列号同样要先减相位 contentStart（与
    // alignToPage / alignContentStartToPage 同源：列 j 的内容从 contentStart + j*pageSize
    // 开始）。裸 floor 把每列末尾 (contentStart − gap) 那段判进下一格——末行接近满行时
    // lastContentScroll 多算一页。旧几何下它被 maxAligned 盖住；WebKit 分页末尾补一栏后
    // maxAligned 跟着变大，末页就被推到补出来的那一栏的空白上。
    var lastContentPhase = context.contentStart || 0;
    var lastContentScroll = lastContentEdge <= 0 ? 0 : Math.floor(Math.max(0, lastContentEdge - 1 - lastContentPhase) / context.pageSize) * context.pageSize;
    var maxScroll = Math.min(maxAlignedScroll, lastContentScroll);
    // The real browser scroll endpoint can fall between two absolute
    // page-grid lines. BUG-2819: WebKit's scroll extent omits the multicol
    // body's inline-end padding (right margin / bottom margin + chrome inset),
    // so the last aligned page was out of reach and every chapter's last page
    // rendered shifted by that margin; the Apple paginated CSS now pads the
    // flow with one trailing column (_webKitPaginatedScrollEndCss), and this
    // branch is only a fallback. If content continues beyond the last
    // reachable aligned line, expose exactly that physical endpoint as one
    // partial terminal page. This keeps every intermediate turn on N*pitch,
    // makes the final turn finite, and never creates a blank page after the
    // actual last-content grid line. A <=1px physical shortfall retains the
    // aligned value so existing sub-pixel boundary normalization still works.
    if (maxScroll > context.physicalMaxScroll + 1) {
      maxScroll = context.physicalMaxScroll;
    }
    if (lastContentScroll > maxScroll + 1 &&
        context.physicalMaxScroll > maxScroll + 1) {
      maxScroll = Math.min(lastContentScroll, context.physicalMaxScroll);
    }
    var minScroll = Math.min(maxScroll, startAlignedScroll);
    progressStops.sort(function(a, b) { return a.scroll - b.scroll; });
    var metrics = {
      minScroll: minScroll,
      maxScroll: maxScroll,
      totalChars: totalChars,
      progressStops: progressStops
    };
    this.paginationMetrics = metrics;
    return metrics;
  },
  // 可选 atScroll：按任意页位置求进度（默认当前页）。getLastVisibleCharOffset 的降级
  // 路径传 `getPagePosition + pageSize`（下一页页首）得「下一页页首之前的累计字数」——
  // 节点粒度、随 scroll 单调，无需临时 setPagePosition 探测（那会触发 snap 监听 /
  // scroll 回传递归 / 闪屏）。
  calculateProgress: function(atScroll) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    if (metrics.totalChars <= 0) return 0;
    return this.exploredCharsBeforeScroll(metrics, atScroll) / metrics.totalChars;
  },
  // progressStops 二分：起始边 <= scroll 的最后一个文本节点的累计字数（含该节点全部）。
  // atScroll 缺省取当前页位置。
  exploredCharsBeforeScroll: function(metrics, atScroll) {
    var scroll = atScroll === undefined
      ? this.getPagePosition(this.getScrollContext())
      : atScroll;
    var stops = metrics.progressStops;
    var low = 0;
    var high = stops.length - 1;
    var exploredChars = 0;
    while (low <= high) {
      var mid = Math.floor((low + high) / 2);
      if (stops[mid].scroll <= scroll) {
        exploredChars = stops[mid].exploredChars;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return exploredChars;
  },
  // 与 exploredCharsBeforeScroll 同口径（节点粒度、含锚字所在节点全部），但按章内
  // 字符偏移查而不按滚动位置：几何锚持有期间进度要描述锚，不描述临时排版的页
  // （BUG-3446）。progressStops 按滚动序排列，exploredChars 单调不减。
  exploredCharsThroughCharOffset: function(charOffset) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    var stops = metrics.progressStops;
    for (var i = 0; i < stops.length; i++) {
      if (stops[i].exploredChars > charOffset) return stops[i].exploredChars;
    }
    return metrics.totalChars;
  },
  // BUG-1241：最后一页的 progress 是「视口首字符 / 全章字符」，只要末页还能显示多行，
  // 它就天然停在 0.99 左右，不能拿来判断用户是否真的到达章末。末页判定必须读分页
  // 几何的 terminal clamp；fushiProgressDetails 会在此为 true 时把持久进度钳到 100%。
  isAtEnd: function() {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    var context = this.getScrollContext();
    return this.getPagePosition(context) >= metrics.maxScroll - 1;
  },
  // 分页 caret 探点 → 章内学习单位偏移（与 getFirstVisibleCharOffset 同口径：
  // nodeStartOffsets 基址 + 节点内 isUnitEnd 累加）。返回 { offset, node, index }
  // （offset = caret 位置之前的单位数，node/index = caret 落点，供调用方判该字是否在页内），
  // caret 失败 / 落点无文本节点 / 基址缺失返 null——调用方各自决定降级路径。
  //
  // textOnly：探点落在**元素**上（插图 `<p><img>` / 空行 / 章容器 / body）也算失败。此时
  // caret 的 startOffset 是子节点下标不是字符下标，取元素子树首个文本节点会在章容器上算出
  // 章首附近的假偏移（BUG-2492）；页首探点（getFirstVisibleCharOffset）必须把它当失败去走
  // 几何扫描。页尾探点（getLastVisibleCharOffset）不传：落在元素上时取子树首个文本节点，
  // 算不准由 `end <= start` 的二分降级兜住。
  _charOffsetAtPoint: function(x, y, textOnly) {
    var range = document.caretRangeFromPoint(x, y);
    if (!range || !range.startContainer) return null;
    var target = range.startContainer;
    if (target.nodeType !== Node.TEXT_NODE) {
      if (textOnly) return null;
      var walker = this.createWalker(target);
      target = walker.nextNode();
      if (!target) return null;
    }
    var baseOffset = this.nodeStartOffsets.get(target);
    if (baseOffset === undefined) {
      this.buildNodeOffsets();
      baseOffset = this.nodeStartOffsets.get(target);
      if (baseOffset === undefined) return null;
    }
    var localChars = 0;
    var text = target.textContent;
    var limit = Math.min(range.startOffset, text.length);
    for (var i = 0; i < limit; i++) {
      var cp = text.codePointAt(i);
      if (window.fushiStudyUnits.isUnitEnd(text, i)) localChars++;
      if (cp > 0xFFFF) i++;
    }
    return { offset: baseOffset + localChars, node: target, index: limit };
  },
  // caret 落点处的那个字是否覆盖探点（沿行轴：横排 x 落在字的 [left,right]、竖排 y 落在
  // [top,bottom]）。caretRangeFromPoint 在探点落于字左半时返「该字之前」、落于右半 / 行尾
  // 空白时返「该字之后」；末字偏移只有前者需要 +1，后者 caret 之前的单位数已是半开区间 end。
  _caretCharCoversPoint: function(caret, x, y, vertical) {
    var text = caret.node.textContent;
    if (caret.index >= text.length) return false;
    var cp = text.codePointAt(caret.index);
    var range = document.createRange();
    range.setStart(caret.node, caret.index);
    range.setEnd(caret.node, caret.index + (cp > 0xFFFF ? 2 : 1));
    var rect = this.getRect(range);
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    return vertical
      ? (rect.top <= y && rect.bottom >= y)
      : (rect.left <= x && rect.right >= x);
  },
  // 当前页可见字符区间的终点（半开 [start, end) 的 end，章内学习单位偏移）。统计口径
  // 「翻走即计 + 覆盖并集」需要每次进度采样同时拿到可见区间两端；起点是
  // getFirstVisibleCharOffset（页首角 caret），这里探页尾角：竖排（列自上而下堆叠、行自右
  // 向左）末字在左下 (paddingLeft+2, clientHeight−paddingBottom−2)，横排末字在右下
  // (clientWidth−paddingRight−2, clientHeight−paddingBottom−2)。探边量纲与
  // getFirstVisibleCharOffset 同为 body-relative（分页 body 填满视口左上角）。
  // 降级：caret 失败或算出 end <= start 时走 exploredCharsBeforeScroll(下一页页首)
  // （节点粒度、单调，见 calculateProgress 注释）；isAtEnd 时 end = 章总字数。
  // 不用 countCharsBeforeViewportPaged：它比较的轴（竖排 rect.left）与分页滚动轴（竖排 y）
  // 不一致，算不出页尾；不用临时 setPagePosition 探测再滚回（snap 监听 / scroll 回传递归 /
  // 闪屏）。startOffset 可选：调用方已算好 getFirstVisibleCharOffset 时传入免二次 caret。
  getLastVisibleCharOffset: function(startOffset) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    if (metrics.totalChars <= 0) return -1;
    // BUG-2492：调用方传入的起点必须真的画在本页，否则 [起点, 页尾) 不是本页可见区间、
    // 不能交给统计（返 -1 → Dart 不 arrive）。先于 isAtEnd 短路：末页起点错时钳到
    // total 同样是整段幻象。
    if (typeof startOffset === 'number' && startOffset >= 0
        && !this.charOffsetOnCurrentPage(startOffset)) {
      return -1;
    }
    if (this.isAtEnd()) return metrics.totalChars;
    var context = this.getScrollContext();
    var start = (typeof startOffset === 'number' && startOffset >= 0)
      ? startOffset
      : this.getFirstVisibleCharOffset();
    var cs = getComputedStyle(document.body);
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var pb = parseFloat(cs.paddingBottom) || 0;
    var x = context.vertical ? (pl + 2) : (document.body.clientWidth - pr - 2);
    var y = document.body.clientHeight - pb - 2;
    var end = -1;
    var caret = this._charOffsetAtPoint(x, y);
    if (caret) {
      end = caret.offset
        + (this._caretCharCoversPoint(caret, x, y, context.vertical) ? 1 : 0);
    }
    if (end <= start) {
      end = this.exploredCharsBeforeScroll(
        metrics, this.getPagePosition(context) + context.pageSize);
    }
    if (end > metrics.totalChars) end = metrics.totalChars;
    return end > start ? end : -1;
  },
  pageInfo: function() {
    // Page numbers only make sense once layout has settled. During a
    // pending re-anchor rAF (page-size / chrome-inset transition) getPagePosition
    // can read a transiently reset scrollTop (see setChromeInsets / HBK-REG-004),
    // which would mis-report page 1 — so bail and let the caller show no page.
    if (this._reanchorPending === true) return null;
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return null;
    // Intermediate pages remain on the absolute pitch grid. The final page may
    // be a physical terminal clamp between grid lines when chrome insets make
    // the next full line unreachable, so count it as one additional page.
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    var span = Math.max(0, metrics.maxScroll - metrics.minScroll);
    var alignedTurns = Math.floor((span + 1) / context.pageSize);
    var alignedEnd = metrics.minScroll + alignedTurns * context.pageSize;
    var hasPartialTerminal = metrics.maxScroll - alignedEnd > 1;
    var totalPages = alignedTurns + 1 + (hasPartialTerminal ? 1 : 0);
    var currentScroll = this.getPagePosition(context);
    var page = hasPartialTerminal && currentScroll >= metrics.maxScroll - 1
      ? totalPages
      : Math.round((currentScroll - metrics.minScroll) / context.pageSize) + 1;
    if (page < 1) page = 1;
    if (page > totalPages) page = totalPages;
    return { currentPage: page, totalPages: totalPages };
  },
  // 恢复/跳锚共用的落点 settle：等一帧让恢复滚动引发的 reflow 落定，重设落点 + 注册
  // snap 基线，然后立刻通知 Dart 恢复完成。
  //
  // TODO-perf（跨章）：旧实现是两层嵌套 setTimeout(16)——第一层重设落点（有实义），
  // **第二层什么都不做**，只为再拖 16ms 才通知 Dart。真机分段计时（[chapter-perf]
  // js.restore 35~44ms vs 跨章总耗时 ~96ms）显示这两层固定延迟占了跨章耗时的三分之一。
  // 落点在第一层回调里已被 setPagePosition 同步写死，Dart 收到通知后读到的就是这个
  // 位置；再空等一帧不改变任何落点，只是让「内容就绪」晚 16ms、遮罩多留一帧。故删掉
  // 第二层，保留第一层的「等一帧再重设」防 reflow 语义。
  //
  // BUG-4808：「重设」的是**语义锚**，不是 16ms 前读到的像素值。旧实现把入口捕获的
  // (context, pos) 原样写回：这 16ms 内若有迟到的图 load（reapplyImageLateAnchor 已按语义锚
  // 把视口挪到正确页）、或程序化揭示换了目标，回调就把旧像素位置盖回去，之后没有第二张图
  // load 就再没人纠正，随后的进度回传还会把错位置落库。现在回调按已登记的锚重算一次
  // （reapplyImageLateAnchor：字符 / progress / fragment / 揭示目标，与图片 load 同一条路，
  // 对稳定排版幂等，等价于「重设落点」）；锚已被清（用户翻页 / 滚动意图）说明位置已归别人
  // 所有，不再写位置。snap 基线一律取**此刻**的真实位置。
  //
  // 重算只在**位置被动过**时做：入口刚落定的位置（landed）只用来比较、绝不写回。位置原封
  // 未动 = 这 16ms 里没有 reflow 把 scroll 归零、也没有别人改写，「重设落点」没有可做的事；
  // 而重算并不便宜——字符锚要从章首走到锚字、progress 锚要两遍全章计数，都排在通知 Dart
  // 之前（实测 11 万字 / 8400 个文本节点的章，桌面 Chromium 上章末字符锚 ~100 ms、progress
  // 中段 ~60 ms，与入口落点本身同量级）。排版在窗口内变了而位置没变的情形各有自己的所有者：
  // 图片 load 监听自己调 reapplyImageLateAnchor（load 事件还在队列里时也一样，轮到它就
  // 重锚）；几何 / 样式变化走各自的重锚 token。
  _settleAndNotify: function() {
    var self = this;
    var landed = this.getPagePosition(this.getScrollContext());
    setTimeout(this._restoreCallback(function() {
      if (self.getPagePosition(self.getScrollContext()) !== landed) {
        self.reapplyImageLateAnchor();
      }
      self.registerSnapScroll(self.getPagePosition(self.getScrollContext()));
      self.notifyRestoreComplete();
    }), 16);
  },
  restoreProgress: async function(progress) {
    this._invalidateGeometryReanchor();
    await document.fonts.ready;
    var context = this.getScrollContext();
    this.scrollToProgressPaged(context, progress);
    // BUG-1140 第二轮：登记本次 progress 落点供迟到的图 load 后语义重锚，**含中段**。
    // progressStops 是字符域，按同一 progress 重算 = 落回同一批字符所在页，严格优于停在
    // 被图片顶走的 scroll 上。任一用户翻页(paginate)清资格。
    this.registerImageLateAnchor({progress: progress});
    this._settleAndNotify();
  },
  // BUG-162: 退出再进的精确恢复——按 section 内绝对字符偏移落到该字符真实所在页
  // （成熟 scrollToCharOffset 路径，是「存→取」不动点），替代粗粒度
  // restoreProgress/scrollToProgressPaged（alignToPage 取整落相邻页）。charOffset<0
  // （旧存档无精确锚）回退章首；调用方在 initialCharOffset<0 时改走 restoreProgress。
  restoreToCharOffset: async function(charOffset) {
    this._invalidateGeometryReanchor();
    await document.fonts.ready;
    var context = this.getScrollContext();
    // BUG-492 (TODO-1053 Bug A) 越界兜底：旧脏收藏 charAnchor 属于相邻错章，恢复加载
    // 本章后可能超本章字符总数 → scrollToCharOffset 静默 no-op 停在页 1 附近。越界回退
    // 章首（scrollToProgressPaged 0），比静默停错位可诊断。范围内走精确定位，行为不变。
    // TODO-1229 (BUG-594)：charOffset 0 == 章节绝对起点（0 字已读）。若本章以插图页开篇，
    // 首个文本字符位于插图之后的下一页，而 scrollToCharOffset 只走文本节点（createWalker）
    // 会落到「首个文本页」跳过插图页。章首语义必须与 restoreProgress(0) 一致——scrollToProgressPaged(0)
    // 走 minScroll，buildPaginationMetrics 的 firstContentEdge 已含前导 block 图，落点即插图页。
    // 故 <=0 一律走 minScroll，绝不越过章首插图（跨章 renav / _syncPageSize 宽变重导以 charOffset 0
    // 重锚时不再跳页）。>0 的精确锚行为不变。
    if (charOffset <= 0 || !this.charOffsetInRange(charOffset)) {
      this.scrollToProgressPaged(context, 0);
      this.registerImageLateAnchor({progress: 0});
    } else {
      this.scrollToCharOffset(charOffset);
      // BUG-1140 第二轮：字符锚是**布局无关**的真相，迟到图片 load 后按同一个 charOffset
      // 重算即回到「图片本来就在」的落点。旧实现在这里什么都不登记 → 精确锚恢复（退出重进 /
      // 收藏跳转 / 有声书 seek 落中段）在图文混排章完全裸奔，位置漂了还会被落库。
      this.registerImageLateAnchor({charOffset: charOffset});
    }
    this._settleAndNotify();
  },
  // fragment 落点的纯几何对齐（jumpToFragment 与迟到图片重锚共用同一份换算，避免
  // 重锚复制一份会漂开的算法）。命中返 true 并已 setPagePosition，未命中返 false。
  alignToFragmentTarget: function(fragment) {
    var context = this.getScrollContext();
    var rawFragment = (fragment || '').trim();
    var target = rawFragment && (document.getElementById(rawFragment) || document.getElementsByName(rawFragment)[0]);
    if (context.pageSize <= 0 || !target) return false;
    var rect = this.getRect(target);
    var currentScroll = this.getPagePosition(context);
    var anchor = this.turnSpan(context.axis, rect).start + currentScroll;
    this.setPagePosition(context, this.alignToPage(context, anchor));
    return true;
  },
  jumpToFragment: async function(fragment) {
    this._invalidateGeometryReanchor();
    await document.fonts.ready;
    var context = this.getScrollContext();
    if (!this.alignToFragmentTarget(fragment)) {
      this.clearImageLateAnchor();
      this.registerSnapScroll(this.getPagePosition(context));
      this.notifyRestoreComplete();
      return false;
    }
    // BUG-1140 第二轮：目录/内链跳转同样在图片 decode 之前落点，登记 fragment 锚让迟到
    // 图片 load 后按同一个目标元素重新对齐。
    this.registerImageLateAnchor({fragment: fragment});
    this._settleAndNotify();
    return true;
  },
  paginate: function(direction) {
    // 卷页（Flutter 覆盖层，page_curl.dart）已经把正文预览到了相邻页：这次 paginate 是
    // 它的提交，消费预览、不再多翻一页。方向对不上就先撤销预览再照常翻。
    var curl = this._curl;
    if (curl) {
      this._curl = null;
      this._curlLateAnchorPending = false;
      if (curl.direction === direction) {
        // 卷页提交 = 用户真翻了页：这里才放弃图片 late-load 重锚资格（预览不放弃）。
        this.clearImageLateAnchor();
        // 先回原位再经 setPagePosition 落到目标：清选区等收口按「真换了页」照常
        // 触发一次。两次赋值在同一个 JS 任务里，中间不会画出原页。
        this.assignPagePosition(curl.context, curl.base);
        this.setPagePosition(curl.context, curl.target);
        return "scrolled";
      }
      this.assignPagePosition(curl.context, curl.base);
    }
    var step = this.adjacentPageStep(direction);
    // TODO-1229 案B：用户翻页即放弃图片 late-load 重锚资格——避免把用户已翻走的位置
    // 拽回恢复锚（重锚只在恢复落地后、用户尚未翻页的窗口内有效）。放在
    // adjacentPageStep 之后：它先落定待决的几何重锚，清资格会把待决 token 一并作废。
    this.clearImageLateAnchor();
    if (!step) return "limit";
    this.turnPageAnimated(step.context, step.target, direction === "forward");
    return "scrolled";
  },
  // 卷页预览：正文瞬时落到相邻页，不记账、不广播进度（pageTurnBusy 期间进度采样
  // 返 null）。返回 'limit' = 那个方向没有相邻页（章首 / 章末）。
  curlPreview: function(direction) {
    this.finishPageTurnAnimation();
    this._resetFollowDragVisual();
    this.curlRevert();
    var step = this.adjacentPageStep(direction);
    if (!step) return "limit";
    this._curl = {
      context: step.context,
      base: this.getPagePosition(step.context),
      target: step.target,
      direction: direction
    };
    this.assignPagePosition(step.context, step.target);
    return "ok";
  },
  curlRevert: function() {
    var curl = this._curl;
    if (!curl) return;
    this._curl = null;
    this.assignPagePosition(curl.context, curl.base);
    // 预览期间到达的迟到图片重锚：回到原页后补做（用户没翻页，资格仍在）。
    if (this._curlLateAnchorPending) {
      this._curlLateAnchorPending = false;
      this.reapplyImageLateAnchor();
    }
  },
  // 相邻整页的落点（paginate 与卷页预览共用）。null = 那个方向已到章首 / 章末。
  // 只算落点、不记翻页账：放弃图片 late-load 重锚资格属于「用户真翻了页」，在
  // paginate 里做，卷页预览后回卷不能把资格弄丢。
  adjacentPageStep: function(direction) {
    // 相对翻页先落定自己的几何补偿；reflow 若暂时把 scroll 归零，不能从章首翻。
    this._settleGeometryReanchor();
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return null;
    var currentScroll = this.getPagePosition(context);
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    var minAlignedScroll = metrics.minScroll;
    var maxAlignedScroll = metrics.maxScroll;
    var pitch = context.pageSize;
    var stepScroll = this.pageStepPosition(currentScroll, pitch);
    var pageCoordinate = stepScroll / pitch;
    var nearestPage = Math.round(pageCoordinate);
    if (Math.abs(pageCoordinate - nearestPage) * pitch <= 1) {
      pageCoordinate = nearestPage;
    }
    // BUG-169：从可能未对齐的 currentScroll 出发先算「严格相邻整页边界」再 clamp，
    // 是否真翻页由 clamp 后的 target 与当前位置比较得出（共用同一 target，首/末页
    // 判定与步长计算一致）。pageCoordinate 延续 1px 页边界契约先规范化近整数商；
    // forward 取 floor(pageCoordinate)+1、backward 取 ceil(pageCoordinate)-1：
    // 对齐时与「当前页 ±1」等价、错位时永远只走一页，
    // 不会像旧 round((cur±pitch)/pitch) 那样把当前页算成相邻页跳 2 页。1px 内的
    // WebView sub-pixel 漂移先经 pageStepPosition 归一化到最近整页，避免连续 backward
    // 把 17955.33 → 17955 误判成 limit。与 Dart 影子 resolvePaginateStepForTesting
    // 同算法。
    //
    // TODO-729：单一量纲（pageStep == 真实列周期 == maxScroll 减项）后，metrics 的
    // max/minScroll 与对齐量同源、永不被低估，安卓式「翻不动即 return "limit" 跨章」
    // 是结构性正确的——不再需要旧的二次 settle 复核（那是双量纲下 maxScroll 低估的
    // 补救，根因消除后即多余）。安卓 reader-paginated.js paginate(814-840) 即直接
    // return "limit"。
    // 相邻翻页落点经 turnPageAnimated（快照动画，reader_page_turn_script.dart）；不支持 /
    // 墨水屏 / 效果为无时退化为与原来逐字等价的瞬时 setPagePosition。
    if (direction === "forward") {
      var targetForward = (Math.floor(pageCoordinate) + 1) * pitch;
      if (targetForward > maxAlignedScroll) targetForward = maxAlignedScroll;
      if (targetForward < minAlignedScroll) targetForward = minAlignedScroll;
      if (targetForward <= stepScroll + 1) return null;
      return { context: context, target: targetForward };
    }
    var targetBack = (Math.ceil(pageCoordinate) - 1) * pitch;
    if (targetBack < minAlignedScroll) targetBack = minAlignedScroll;
    if (targetBack > maxAlignedScroll) targetBack = maxAlignedScroll;
    if (targetBack >= stepScroll - 1) return null;
    return { context: context, target: targetBack };
  },
  getFirstVisibleCharOffset: function() {
    var context = this.getScrollContext();
    var cs = getComputedStyle(document.body);
    var pt = parseFloat(cs.paddingTop) || 0;
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var x = context.vertical ? (document.body.clientWidth - pr - 2) : (pl + 2);
    var y = pt + 2;
    // 三个失败出口——caret 返 null（TODO-773 P0：竖排切字号 / 字体 / 主题后页顶落 ruby /
    // 图片 / 折叠盒；旧实现裸返负一 → beginStyleReanchor 也返负一 → Dart 跳过 commit → CSS
    // 已换但 scrollTop 停残值不滚回 → 文字漂移）、探点落在元素上（BUG-2492，见
    // _charOffsetAtPoint 的 textOnly）、节点基址缺失——都由 _charOffsetAtPoint 返 null 表达，
    // 这里统一回退 firstVisibleCharOffsetByScanPaged 全文累加兜底（body-relative 首边、沿翻页
    // 轴，与分页 caret 探边同量纲；不裸抄连续版 window 量纲的 firstVisibleCharOffsetByScan）。
    // 三出口的行为由 paged_first_visible_scan_axis_behavior_test 用 Node 真跑钉住。
    var caret = this._charOffsetAtPoint(x, y, true);
    return caret ? caret.offset : this.firstVisibleCharOffsetByScanPaged();
  },
  scrollToCharOffset: function(charOffset, hintScroll) {
    // TODO-1229 (BUG-594 第 6 次复诉)：charOffset<=0 == 章首区（fvco 归 0：可能是「用户在前导
    // 插图页」也可能是「用户在首文本页、char0 正在本页顶」——两者语义不同，唯有 hint 能判开）。
    // 本函数只走文本节点（createWalker=SHOW_TEXT），下方 >0 逻辑对 charOffset 0 会算出**首个文本
    // 字符所在页**（前导插图之后）→ 重锚越过插图。旧的 ±1 page-stable hint 只在「前导内容恰占 1
    // 页」时兜住（charPage 与 origPage 差 1）；前导跨 ≥2 页（如扉页图+标题页、多张图）时差 ≥2、
    // ±1 失效 → 越过整段前导跳到首文本（headless 证 2 张前导图 jumped=2）。根治：<=0 时**保住用户
    // 当前页**（有 hint 走 origPage；无 hint 落 minScroll=章首含前导图），绝不按字符页跳——重锚本就
    // 该保位，char0 的文本页不是用户所在页。>0 精确锚 + ±1 hint 逻辑不变。裸落章首会把「在首文本
    // 页」的用户弹回插图页，故必须走 origPage（headless midChapter 守卫）。连续版无 hint，见那里
    // 的 <=0→scrollToChapterStart 归一。
    if (charOffset <= 0) {
      var ctx0 = this.getScrollContext();
      if (ctx0.pageSize > 0 && hintScroll !== undefined) {
        this.setPagePosition(
          ctx0, Math.round(hintScroll / ctx0.pageSize) * ctx0.pageSize);
      } else {
        this.setPagePosition(ctx0, this.contentFirstPageScroll(ctx0));
      }
      return;
    }
    var located = this.textNodeAtCharOffset(charOffset);
    if (!located) return;
    var targetNode = located.node;
    var remaining = located.remaining;
    var text = targetNode.textContent;
    // BUG-3651：落到目标单元的首码点，不是「前一单元结束后的下一码元」——后者可能是句读 /
    // 空白分隔符；页首字紧跟在前一页末行的「。」之后时，量到的是那个「。」的字形，整页
    // 退回前一页（与 charOffsetOnCurrentPage / collapsedRangeAtCharOffset 同一个逆映射）。
    var textOffset = window.fushiStudyUnits.unitStartOffset(text, remaining);
    var range = document.createRange();
    range.setStart(targetNode, Math.min(textOffset, text.length));
    range.collapse(true);
    // BUG-3431（分页侧补齐）：落页对齐的是目标字自己的字形盒，不是塌缩光标——目标字恰是软换行
    // 处的行首时，Chromium 把塌缩光标算到**上一行行尾**；那一行是上一页（竖排单条的上一条、
    // 横排的上一列、竖排对开的上一对开左页）的末行时，光标锚把整页判进前一页，冷启动恢复没有
    // hint（BUG-2205 的 ±1 保原页只在重锚时有）兜，于是每次重开退一页。量不到字形（偏移在节点
    // 末尾等）才退回光标几何。连续 shell 同一处早已如此。
    var rect = this.characterGlyphRect(range) || this.characterAnchorRect(range);
    if (!rect) return;
    var context = this.getScrollContext();
    var scrollOffset = this.getPagePosition(context) + this.turnSpan(context.axis, rect).start;
    // BUG-2325：字符落页走同一个列号函数 alignToPage（减相位 + gap 下侧容差）。旧的裸
    // floor(scrollOffset/pageSize) 既漏了相位 contentStart，也吃不住上面那条每页累积的
    // 网格漂移：精确锚恢复 / 样式重锚 commit 落到「页首字」时同样会退回前一列。
    var charPage = Math.round(this.alignToPage(context, scrollOffset) / context.pageSize);
    var aligned;
    if (hintScroll !== undefined) {
      // Page-stable hint: if the target char is within one page of where we
      // started, keep the original page so a ±1-column repagination doesn't
      // visibly shift the reader; otherwise jump to the char's actual page.
      var origPage = Math.round(hintScroll / context.pageSize);
      if (Math.abs(charPage - origPage) <= 1) {
        aligned = origPage * context.pageSize;
        // BUG-2205：±1 保原页只该兜「页边界舍入抖动」（同一布局下锚字恰在页首、collapsed
        // range 被算到上一列末）。缩字号 / 减边距 / 减行高 / 挤压态藏底栏这类**让每页
        // 装更多字**的重排会把锚字真的推到前一页：仍保原页 = 新页首字越过锚字 = 用户
        // 丢掉锚字到新页首这段正文（缩一步丢一页），且随后的进度刷新把这段当「新读到」
        // 计进统计（分页 progress 按节点粒度、水位只升不降 → 单向棘轮，反复缩放每次多计
        // 一页）。判据不用像素容差（横排末行 collapsed range 的 x 可落在整列任意处），
        // 而是落页后**实测页首字**：原页页首字 > 锚字即锚已丢，改落锚字所在页。
        // 放大字号（charPage > origPage）保原页只会让页首字 ≤ 锚字（多看到已读的几行），
        // 不丢正文、不推进度，维持原行为。
        if (charPage < origPage) {
          this.setPagePosition(context, aligned);
          var firstOnOrig = this.getFirstVisibleCharOffset();
          if (firstOnOrig > charOffset) aligned = charPage * context.pageSize;
        }
      } else {
        aligned = charPage * context.pageSize;
      }
    } else {
      aligned = charPage * context.pageSize;
    }
    this.setPagePosition(context, aligned);
  },
  // 几何变化保留“读到哪里”，直到明确导航或样式变更。不能在每个已落定的
  // inset 事件重新采页首：临时安全区往返会先把锚量化到临时页首，
  // 再把临时页首量化回原排版，形成每轮退一页。字符锚和原逻辑页必须一起保留；
  // 只保其中一个仍会被 scrollToCharOffset 的 ±1 页 hint 再次量化。
  _captureGeometryReanchorAnchor: function() {
    if (this._geometryReanchorAnchor) return this._geometryReanchorAnchor;
    var charOffset = this.getFirstVisibleCharOffset();
    if (charOffset < 0) return null;
    var context = this.getScrollContext();
    var scroll = this.getPagePosition(context);
    // 尾部插图页的扫描锚可能等于全文字数，没有对应文本节点；保留其页面/章尾语义。
    var hasTextAnchor = charOffset <= 0 || this.charOffsetInRange(charOffset);
    this._geometryReanchorAnchor = {
      charOffset: charOffset,
      hasTextAnchor: hasTextAnchor,
      atEnd: !hasTextAnchor && this.isAtEnd(),
      page: context.pageSize > 0 ? Math.round(scroll / context.pageSize) : null,
      scroll: scroll
    };
    return this._geometryReanchorAnchor;
  },
  // 持锚期间「读到哪里」的唯一真值（-1 = 没有可用的文字锚）。几何事件把视口挪到
  // 临时排版上时页首字不是用户读到的位置：安卓切后台时系统栏出现让排版临时缩水，
  // 此刻落库的若是临时页首字，进程在后台被回收后重开就退到前一页。进度组装
  // （fushiProgressDetails）据此上报锚而不是临时页首字。
  heldReadingAnchorCharOffset: function() {
    var anchor = this._geometryReanchorAnchor;
    if (!anchor || !anchor.hasTextAnchor || !(anchor.charOffset >= 0)) return -1;
    return anchor.charOffset;
  },
  _invalidateGeometryReanchor: function() {
    this._geometryReanchorAnchor = null;
    // token 与长期锚分开：取消旧回调只能清自己拥有的 pending，不能清样式重锚的旗。
    if (this._geometryReanchorToken) {
      this._geometryReanchorToken = null;
      this._setReanchorPending(false);
    }
  },
  _settleGeometryReanchor: function() {
    var token = this._geometryReanchorToken;
    if (!token) return;
    var anchor = token.anchor;
    try {
      var context = this.getScrollContext();
      var hint = anchor.page !== null && context.pageSize > 0
        ? anchor.page * context.pageSize : anchor.scroll;
      if (!anchor.hasTextAnchor) {
        this.setPagePosition(context,
          anchor.atEnd ? this.contentLastPageScroll(context) : hint);
      } else {
        // 保留 BUG-2205 防跳字校验，不能靠强留页号把锚字跳过去。
        this.scrollToCharOffset(anchor.charOffset, hint);
      }
    } finally {
      if (this._geometryReanchorToken === token) {
        this._geometryReanchorToken = null;
        this._setReanchorPending(false);
      }
    }
  },
  _queueGeometryReanchor: function(anchor) {
    if (!anchor) return;
    var token = { anchor: anchor };
    this._geometryReanchorToken = token;
    this._setReanchorPending(true);
    var self = this;
    this._reanchorFrame(function() {
      if (self._geometryReanchorToken === token) self._settleGeometryReanchor();
    });
  },
  setChromeInsets: function(topPx, bottomPx) {
    // 无几何变化时不采样、不重锚（BUG-2652）。已有回调负责串行重排，期间不读瞬态页首。
    if (this._chromeInsetsUnchanged(topPx, bottomPx)) return;
    var inFlight = this._reanchorPending === true;
    var anchor = inFlight ? null : this._captureGeometryReanchorAnchor();
    document.documentElement.style.setProperty('--chrome-top-inset', topPx + 'px');
    document.documentElement.style.setProperty('--chrome-bottom-inset', bottomPx + 'px');
    // Chrome insets participate in the paginated column-width/pageStep CSS.
    // Cached min/max bounds were built against the previous pitch; retaining
    // them can stop pagination before the final columns after the bottom bar
    // changes. Invalidate even when a re-anchor is already in flight.
    this.paginationMetrics = null;
    // The image max box (--fushi-image-max-width/height) is the body content
    // box, which the chrome insets just shrank/grew. initialize() sized it
    // against the initial insets (before the bottom bar / header occupied
    // layout), and only style/page-size re-anchors re-derived it — so after the
    // first-load inset re-send (or a squeeze-mode bar toggle) a full-page
    // illustration stayed one chrome height taller than the column and Blink
    // sliced the monolithic <img> across three columns: a strip at the bottom
    // of the previous page, the middle on its own page, a strip at the top of
    // the next. Re-derive it here, before the re-anchor samples the new layout.
    this._resetImageMaxVars();
    if (inFlight) return;
    this._queueGeometryReanchor(anchor);
  },
  // TODO-736 B-1 续（分页缺席根因修复，BUG-849）：样式变更两阶段重锚在分页 shell 曾整体
  // 缺席，导致 beginStyleReanchorInvocation 恒走 `:-1` 兜底、CSS 从不换 → 分页模式下改
  // 字号/边距/主题等纯 CSS 设置不实时生效、必须重开书。补齐与连续 shell 同语义的三方法，
  // 用分页原生 hint 原语：reflow 前记 getPagePosition(getScrollContext())（分页 ±1 列保持
  // 原页，与 setChromeInsets 的成熟重锚同源），配分页 2 参 scrollToCharOffset(off, hint)。
  // 连续 shell 的对应版本另用 _readContinuousScroll（内容轴 raw scroll），各自 this 解析。
  _resetImageMaxVars: function() {
    var box = this._imageMaxBox();
    document.documentElement.style.setProperty('--fushi-image-max-width', box.w + 'px');
    document.documentElement.style.setProperty('--fushi-image-max-height', box.h + 'px');
  },
  beginStyleReanchor: function(styleEl, css) {
    // 显式样式变化开启新基线；在飞回调仍持有旧锚完成这次补偿，不取消其 token。
    this._geometryReanchorAnchor = null;
    if (!this.didInitialize) { if (styleEl) styleEl.textContent = css; return -1; }
    if (this._reanchorPending === true) {
      if (styleEl) styleEl.textContent = css;
      this._resetImageMaxVars();
      return -1;
    }
    var charOffset = this.getFirstVisibleCharOffset();
    // reflow 前记页内位置作 hint：分页 ±1 列时 scrollToCharOffset 保持原页
    // （getPagePosition 是分页专属；连续 shell 版改用内容轴 scroll）。
    var hint = this.getPagePosition(this.getScrollContext());
    if (styleEl) styleEl.textContent = css;
    if (this.paginationMetrics !== undefined) this.paginationMetrics = null;
    this._resetImageMaxVars();
    if (charOffset < 0) return -1;
    this._setReanchorPending(true);
    this._styleReanchorOffset = charOffset;
    this._styleReanchorHint = hint;
    return charOffset;
  },
  commitStyleReanchor: function() {
    var off = this._styleReanchorOffset;
    if (off === undefined || off < 0) return false;
    var hint = this._styleReanchorHint;
    try {
      this.scrollToCharOffset(off, hint);
    } finally {
      this._styleReanchorOffset = undefined;
      this._styleReanchorHint = undefined;
      this._setReanchorPending(false);
    }
    return true;
  }
};
window.fushiReader.initialize = function() {
  if (window.fushiReader.didInitialize) return;
  window.fushiReader.didInitialize = true;
  this.perfMark('initStart');
  document.documentElement.style.setProperty('--chrome-top-inset', C.chromeTopInset + 'px');
  document.documentElement.style.setProperty('--chrome-bottom-inset', C.chromeBottomInset + 'px');
$_sharedInitViewport
  // TODO-736 B-1：存图片宽比值供 _resetImageMaxVars 读（_sharedJs 不插值，见那里注释）。
  this._imageWidthRatio = $imageWidthRatio;
  var dartW = C.dartPageWidth;
  var dartH = C.dartPageHeight;
  var pageWidth = dartW || window.innerWidth;
  // TODO-734：viewportHeight = 纯视口高 V（不加 bottomOverlap）。pageHeight = V + O
  // 仍供图片虚高/scrollHeight 用。竖排列高几何（CSS column-width + JS contentBox）
  // 成对只用 V，杜绝列底边漏出 (O−F) 进底栏。
  var viewportHeight = dartH || window.innerHeight;
  var pageHeight = viewportHeight + $bottomOverlapPx;
  window.__fushiApplyReaderMargins(pageWidth, viewportHeight);
  console.log('[FushiInit] dartW=' + dartW + ' dartH=' + dartH
    + ' innerW=' + window.innerWidth + ' innerH=' + window.innerHeight
    + ' usedW=' + pageWidth + ' usedH=' + pageHeight + ' viewportH=' + viewportHeight);
  document.documentElement.style.setProperty('--page-height', pageHeight + 'px');
  document.documentElement.style.setProperty('--reader-viewport-height', viewportHeight + 'px');
  document.documentElement.style.setProperty('--page-width', pageWidth + 'px');
  this._resetImageMaxVars();
  window.fushiReader.pageHeight = pageHeight;
  window.fushiReader.viewportHeight = viewportHeight;
  window.fushiReader.pageWidth = pageWidth;
$initImages
  var spacer = document.createElement('div');
  spacer.style.height = '$spacerHeight';
  spacer.style.width = '$spacerWidth';
  spacer.style.display = 'block';
  spacer.style.breakInside = 'avoid';
  document.body.appendChild(spacer);
  this.perfMark('initSyncDone');
  Promise.all(imagePromises).then(function() {
    window.fushiReader.perfMark('imagesReady');
    window.fushiReader.buildNodeOffsets();
    window.fushiReader.perfMark('offsetsBuilt');
    // TODO-627：图片可能在初次分页 metrics 建好之后才 decode 完。此前
    // buildPaginationMetrics 枚举到的 <img> 还是 0x0（getBoundingClientRect 全 0），
    // metrics.maxScroll 漏掉图片所占的列 → 偏小 → paginate 在图片页前就误判到末页
    // → _handlePageTurnLimit 跳过插画页跨章。图片 decode 完成后必须失效缓存的
    // paginationMetrics，强制下次 paginate 用纳入图片真实尺寸的几何重建（与
    // updatePageSize / reanchorAfterStyleChange 的 metrics 失效一致）。
    if (window.fushiReader.paginationMetrics !== undefined) {
      window.fushiReader.paginationMetrics = null;
    }
    $sentenceAudioInit
    $initialRestoreScript
$_sharedInitialRestoreCatchJs
};
window.fushiReader.updatePageSize = function(cssWidth, cssHeight) {
  // TODO-734：newViewportHeight = 纯 V（Math.round(cssHeight)），newHeight = V + O。
  var newViewportHeight = Math.round(cssHeight);
  var newHeight = newViewportHeight + $bottomOverlapPx;
  var newWidth = Math.round(cssWidth);
  if (newHeight === this.pageHeight && newWidth === this.pageWidth) return;
  // 与 inset 变化共用精确语义锚，不能退回节点粒度 progress（高度往返会再量化）。
  var inFlight = this._reanchorPending === true;
  var anchor = inFlight ? null : this._captureGeometryReanchorAnchor();
  document.documentElement.style.setProperty('--page-height', newHeight + 'px');
  document.documentElement.style.setProperty('--reader-viewport-height', newViewportHeight + 'px');
  document.documentElement.style.setProperty('--page-width', newWidth + 'px');
  window.__fushiApplyReaderMargins(newWidth, newViewportHeight);
  this._resetImageMaxVars();
  this.pageHeight = newHeight;
  this.viewportHeight = newViewportHeight;
  this.pageWidth = newWidth;
  this.paginationMetrics = null;
  if (inFlight) return;
  this._queueGeometryReanchor(anchor);
};
$_sharedInitBoot
};
</script>''';
  }

  // ── Continuous mode ────────────────────────────────────────────────

  /// 连续 shell 的静态源码（零 per-nav 插值，全部参数改由运行时 `C` 读取）。
  static String continuousShellSource() {
    // BUG-162: 同分页——优先精确字符偏移恢复，旧存档回退分数。BUG-461：收藏句跳转带句尾
    // 偏移（initialCharOffsetEnd>句首）时透传给 restoreToCharOffset 做整句区间对齐。
    // BUG-1140 第二阶段①：判据整体搬到运行时，逐条对齐旧的 Dart 三元式。
    const String initialRestoreScript = _continuousInitialRestoreJs;
    const String sentenceAudioInit = _sharedSentenceAudioInitJs;

    const double imageWidthRatio = ReaderLayoutDefaults.imageWidthViewportRatio;

    final String initImages = _sharedInitImages();

    return '''<script>
window.__fushiShells.continuous = function(C) {
// BUG-3343：逐字副本，唯一出处 kReaderCssHighlightsSupportedJs（旧 Blink 竖排 ::highlight 画错位置）。
window.__fushiCssHighlightsSupported = (!!(window.CSS && CSS.highlights && window.Highlight) && !(function(){var ua=typeof navigator!=="undefined"&&navigator.userAgent||"";var m=/Chrome\\/(\\d+)\\./.exec(ua);return !!m && +m[1] < 120;})());
window.fushiReader = {
  // 跨章分段计时总开关（Dart [ReaderChapterPerfTrace.enabled] → C.perfTraceEnabled）。
  // false = 生产路径，perfMark / perfSnapshot 零开销。
  _perfOn: C.perfTraceEnabled === true,
  // TODO-734：连续模式不用竖排分页几何（无 column），故 initialize/updatePageSize
  // 不注入 --reader-viewport-height、getScrollContext 也不引用它。但属性仍声明 0
  // （补点2 防 stale）：两个 fushiReader 实例属性表保持对齐，避免误读 undefined。
  viewportHeight: 0,
  // BUG-2013：竖排连续模式是**横向**滚动，桌面 WebView2 的水平滚动条是占位式的
  // （移动端是不占位的 overlay，所以这条只在桌面复现），它从视口底部吃掉约 15px。
  // window.innerHeight 与 Dart 传来的 MediaQuery 高度（dartPageHeight /
  // updatePageSize 的 cssHeight）都是**视口外框**高度、不扣这条；而 body 是
  // box-sizing: border-box + height: var(--fushi-continuous-height)
  // （见 reader_content_styles.dart 的 _continuousLayoutCss 竖排分支），于是 body
  // 最底部那 15px 落在滚动条之下，末行文字被裁掉大半——用户截图里每列底部的字
  // 只剩上半个，正是这个。documentElement.clientHeight 是唯一扣掉滚动条的
  // **可视内容**高度。
  //
  // 实测（Chromium 1200x800 + 竖排长文）：innerHeight=705 / clientHeight=690 /
  // 水平滚动条 15px。喂 705 → 文字底 705 > 可视 690（溢出）；改喂 690 → 文字底
  // 690（不溢出）；再量一轮仍 690（不震荡）；内容短到没有滚动条时 clientHeight
  // 回到 705（不误缩）。
  //
  // 不震荡的原因：竖排水平滚动条的有无只由内容宽度（列数）决定，与 body 高度无
  // 关；高度调小只让每列变短、列数变多，滚动条照样在，clientHeight 保持稳定。
  //
  // 刻意**不**改 __fushiApplyReaderMargins / _contH 的入参：那两个要的就是视口外
  // 框高度。本 bug 的根因正是「视口外框高度」和「可视内容高度」被当成同一个数，
  // 修法是把这两个概念分开，而不是把另一处也一起改掉。
  //
  // 夹在 fallback（视口外框高度）以内：可视内容高度按定义不可能超过外框高度。这
  // 不是「保险起见」的兜底，而是这个量的**定义域**——一旦超出就说明读到的不是本
  // 次布局的值：
  //   · iOS：连续 shell 的 initialize 里，共用的 viewport meta 重写（见
  //     sharedInitViewportJs）刚删掉并重建 meta[name=viewport]，隔 5 条语句就读
  //     clientHeight。BUG-1688 实测 WKWebView 在这次重写生效前按
  //     默认 980 CSS px 布局（innerHeight=1743，而 Dart 权威值 667）。若 WebKit 的
  //     重排不是同任务同步生效，这里会量到 1743 → 竖排 body 高度爆到 2.6 倍。而
  //     iOS 是**不占位**的 overlay 滚动条，本修复在 iOS 上收益为零——不能让一个
  //     零收益的平台替桌面的修复背回归。
  //   · quirks mode：章节文档是**书自己给的** XHTML，Fushi 只做净化并注入 style、
  //     全程不补 doctype（webview.part.dart:345 _buildSanitizedChapterHtmlBytes），
  //     而下发的 Content-Type 恒为 text/html（同文件:206-210）⇒ 走 HTML5 解析、
  //     由 doctype 定模式。书没写 doctype 就落 quirks，clientHeight 退化成 html
  //     自身 padding box 高度，不再是视口量。
  // 桌面竖排的正常值 690 <= 705，夹子不改变本 bug 的修复效果。
  _visibleViewportHeight: function(fallback) {
    var visible = document.documentElement.clientHeight;
    return (visible && visible > 0 && visible <= fallback) ? visible : fallback;
  },
  // `--fushi-continuous-height` 的**唯一**写入点（守卫钉死：全 shell 只此一处
  // setProperty 该变量）。调用方三个：initialize / updatePageSize / beginStyleReanchor。
  //
  // 为什么 beginStyleReanchor 也必须写：BUG-2013 之前这个变量只由**视口外框高度**
  // 决定，而外框高度只在 resize 时变，所以两处赋值就够。改取**可视高度**后它变成
  // 内容相关量——水平滚动条的有无由内容宽度（列数）决定，而改字号正是改列数。于是
  // 「首屏内容短 → 无滚动条 → 写 705」的书，用户放大字号后滚动条出现、变量仍是
  // 705，末行照旧被裁，要等下一次 resize 才自愈。写入点必须跟上这个**新出现的**
  // 失效源，否则修复恰好在最常见的「改字号」路径上漏掉。
  _applyContinuousHeight: function(fallback) {
    document.documentElement.style.setProperty(
        '--fushi-continuous-height', this._visibleViewportHeight(fallback) + 'px');
  },
$_sharedJs
$kSentenceAudioRubyGapJs
  scrollToChapterStart: function() {
    var root = document.scrollingElement || document.documentElement;
    window.scrollTo(0, 0);
    root.scrollTop = 0;
    root.scrollLeft = 0;
    document.documentElement.scrollTop = 0;
    document.documentElement.scrollLeft = 0;
    document.body.scrollTop = 0;
    document.body.scrollLeft = 0;
  },
  // TODO-1349：连续模式「章末」落点——把正文最后一个可见内容元素对齐到滚动轴末端。
  // 往前翻上一章走 restoreProgress(0.99)（章尾语义，与分页 contentLastPageScroll=maxScroll
  // 对称）。但 scrollToProgressContinuous 只走文本节点（findNodeAtProgress）：纯图片/封面章
  // 无文本节点 → 返 null → 不滚动 → 停在章首（=封面图），而非封面章节的最后部分（用户报
  // 「从目录往前翻会去到封面」的根因）。这里用最后一个可见内容元素 scrollIntoView(block:'end')：
  // block/inline 轴由 writing-mode 自动映射（横排 block=竖直落到内容底；竖排 vertical-rl
  // block=横向 RTL 落到最左列 = 章末），故横排/竖排统一，且天然含尾部插图。无可见内容元素时
  // 兜底滚到滚动轴物理末端（横排底、竖排 rl 最左）。
  scrollToChapterEnd: function() {
    var body = document.body;
    var last = body.lastElementChild;
    while (last) {
      var tag = last.tagName;
      var rect = last.getBoundingClientRect();
      var visible = rect.width > 0 || rect.height > 0;
      if (tag !== 'SCRIPT' && tag !== 'STYLE' && tag !== 'TEMPLATE' && visible) {
        break;
      }
      last = last.previousElementSibling;
    }
    if (last) {
      last.scrollIntoView({block: 'end', inline: 'nearest', behavior: 'instant'});
    } else {
      this._writeContinuousScroll(this.isVertical() ? -1e9 : 1e9);
    }
  },
  // TODO-1229 (BUG-594 第 6 次复诉·续)：连续模式重锚保位读/写。连续无分页的
  // getScrollContext/getPagePosition（那是分页专属），滚动位就是内容轴 raw scroll：横排
  // 走 scrollTop、竖排走 window.scrollX（与 paginate 的轴判据同源）。重锚在 charOffset<=0
  // （章首区，fvco 二义）时用它保住用户当前滚动位，不弹回章顶前导。
  _readContinuousScroll: function() {
    var root = document.scrollingElement || document.documentElement;
    return this.isVertical() ? window.scrollX : root.scrollTop;
  },
  // 原生 / 转发 / 程序化滚动都按内容轴实际坐标判定；重复或子元素 scroll 不清选区。
  // 先更新快照，即使正在拖选也不把这次位移留到松手后再补清。
  _onContinuousViewportScroll: function() {
    var position = this._readContinuousScroll();
    var previous = this.__selectionViewportScroll;
    this.__selectionViewportScroll = position;
    if (typeof previous === 'number' && position !== previous) {
      this._clearSelectionOnViewportChange();
      this._noteEinkScroll(previous, position);
    }
  },
  // 墨水屏「每 N 页全刷」：连续模式没有「翻页」这个动作，按内容轴累计滚过的距离，
  // 每满一屏回传一次 onEinkScrollPage（Dart 计一页）。一次事件最多算一页：恢复 / 跳转
  // 这类大跳只是一次换屏，不是翻了几十页。恢复在飞期间的回传由 Dart 侧丢弃。
  _noteEinkScroll: function(previous, position) {
    var extent = this.isVertical() ? window.innerWidth : window.innerHeight;
    if (!(extent > 0)) return;
    this.__einkScrollAccum =
      (this.__einkScrollAccum || 0) + Math.abs(position - previous);
    if (this.__einkScrollAccum < extent) return;
    this._noteEinkPage();
  },
  // 回传一页（Dart `onEinkScrollPage` → 计数），并清零拖动累计。
  _noteEinkPage: function() {
    this.__einkScrollAccum = 0;
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      try { window.flutter_inappwebview.callHandler('onEinkScrollPage'); } catch (e) {}
    }
  },
  _writeContinuousScroll: function(pos) {
    if (this.isVertical()) {
      window.scrollTo(pos, 0);
    } else {
      var root = document.scrollingElement || document.documentElement;
      root.scrollTop = pos;
      document.documentElement.scrollTop = pos;
      document.body.scrollTop = pos;
    }
  },
  // TODO-825：连续模式有声书逐句高亮跟随滚动用 behavior:'smooth' 平滑动画（用户要求恢复
  // 动画，禁止砍成 instant——见已撤的 TODO-803）。「滚动结束闪一下屏幕」的根因不是 smooth
  // 动画本身，而是这条**程序化跟随滚动没武装 settle 保护窗**：cue reveal 经 Dart
  // AudiobookBridge.highlight(reveal:true) 触发本函数，但当年只有 恢复/缩放/换样式 三条
  // reanchor commit 武装了 B-3 250ms settle 窗（eaa151581）→ smooth 动画落定那帧 scroll 回弹
  // 回 Dart 触发 _refreshProgress setState 重绘 + 可能命中 TODO-798 非自愿归零判据被反手二次
  // 滚动 = 闪屏。TODO-825 的根因修是在 Dart 跟随滚动调用点（audiobook.part.dart _onCueChanged
  // reveal 分支）武装 _reanchorClearedAt 让 B-3 窗覆盖这条平滑滚动的落定尾沿，从源头消除二次
  // 反弹——动画保留，闪烁靠 settle 窗治住。分页模式 reveal（scrollToRange）走另一路不受影响。
  scrollToTarget: function(target) {
    // BUG-2744：跟读 / 跨图 / 搜索揭示的目标替换恢复锚，迟到的图 load 后按它重对齐，
    // 而不是把视口拽回开章落点（与分页 scrollToRange 同一不变量）。
    this.registerImageLateAnchor({target: target});
    var rect = this.getRect(target);
    var margin = 0.15;
    var wm = window.getComputedStyle(document.body).writingMode;
    // 墨水屏模式（--fushi-reader-eink-mode: 1，由 ReaderContentStyles 的 eink 覆盖块
    // 注入）：跟随滚动退化为瞬时跳——慢刷新屏上 smooth 补间是一整段残影。普通模式
    // 保持 TODO-825 的 smooth（用户点名要动画，settle 窗治闪屏），零行为变化。
    var behavior = (window.getComputedStyle(document.documentElement)
      .getPropertyValue('--fushi-reader-eink-mode').trim() === '1') ? 'auto' : 'smooth';
    // BUG-2466：跨过一整个视口以上的「跟随」不是跟、是跳（重开书音频在几十页外 /
    // 跨章落地 / 手动 seek）——smooth 补间会连续多帧滚过中间所有页，settle 窗（250ms）
    // 关了之后每次 scroll 回传都把途中视口 arrive 进阅读账本，那些从没读过的页全部
    // 入账 = 字数虚增、字/时爆表。一个视口之内（逐句跟读翻到下一屏）仍走 behavior
    // 变量的 smooth（TODO-825 用户点名要的动画一根毛不动），只有跳才瞬时落地。
    var followBehavior = function(delta, viewport) {
      return Math.abs(delta) > viewport ? 'auto' : behavior;
    };
    if (wm.startsWith('vertical')) {
      var vw = window.innerWidth;
      var safe = vw * margin;
      if (rect.left >= safe && rect.right <= vw - safe) return false;
      var dx = (wm === 'vertical-rl') ? rect.right - (vw - safe) : rect.left - safe;
      window.scrollBy({left: dx, behavior: followBehavior(dx, vw)});
    } else {
      var vh = window.innerHeight;
      var safe = vh * margin;
      if (rect.top >= safe && rect.bottom <= vh - safe) return false;
      var dy = rect.top - safe;
      window.scrollBy({top: dy, behavior: followBehavior(dy, vh)});
    }
    return true;
  },
  revealElement: function(element) {
    return this.scrollToTarget(element);
  },
  // BUG-3518：WebKit 上有声书当前句是 Range（不包裹）；getRect 对 Range 同样成立。
  revealRange: function(range) {
    return this.scrollToTarget(range.cloneRange());
  },
  // 有声书跟读揭示（反馈 tUJsiLpL9d 方案 B「整行对齐」，kadoki 的做法）：开关开着
  // （C.audiobookLineAlignFollow，可热更新）时整句在正文带内就不动；否则把句首所在行
  // （竖排 = 列）的行框起始边滚到正文起始边，起始侧不露半行。开关关 = 原来的 15% 边距跟随。
  revealAudioCue: function(key, target, targetRange, span) {
    if (C.audiobookLineAlignFollow === true && span) {
      var aligned = this._lineAlignAudioCue(span, targetRange || target);
      if (aligned !== null) return aligned;
    }
    return targetRange
      ? this.revealRange(targetRange)
      : !!(target && this.revealElement(target));
  },
  // 返回 true = 已滚、false = 整句已在带内不用滚、null = 量不到几何（调用方退回旧跟随）。
  // 「阅读坐标」d 沿阅读方向递增：横排 d = y，竖排 vertical-rl d = −x，vertical-lr d = x。
  _lineAlignAudioCue: function(span, startTarget) {
    var wm = window.getComputedStyle(document.body).writingMode || '';
    var vertical = wm.indexOf('vertical') === 0;
    var rl = wm.indexOf('vertical-rl') === 0;
    var toD = function(rect) {
      if (!vertical) return { s: rect.top, e: rect.bottom };
      return rl ? { s: -rect.right, e: -rect.left } : { s: rect.left, e: rect.right };
    };
    var rects = span.getClientRects();
    var minS = Infinity;
    var maxE = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      if (!(rects[i].width > 0 && rects[i].height > 0)) continue;
      var d = toD(rects[i]);
      if (d.s < minS) minS = d.s;
      if (d.e > maxE) maxE = d.e;
    }
    if (minS === Infinity) return null;
    var cs = window.getComputedStyle(document.body);
    var vw = window.innerWidth;
    var vh = window.innerHeight;
    var bandStart;
    var bandEnd;
    if (!vertical) {
      bandStart = parseFloat(cs.paddingTop) || 0;
      bandEnd = vh - (parseFloat(cs.paddingBottom) || 0);
    } else if (rl) {
      bandStart = -(vw - (parseFloat(cs.paddingRight) || 0));
      bandEnd = -(parseFloat(cs.paddingLeft) || 0);
    } else {
      bandStart = parseFloat(cs.paddingLeft) || 0;
      bandEnd = vw - (parseFloat(cs.paddingRight) || 0);
    }
    if (bandEnd <= bandStart) return null;
    // BUG-2744：跟读目标替换恢复锚（与 scrollToTarget 同一不变量：不滚也登记，迟到的图
    // load 后按当前句重对齐，而不是按上一次滚动时的旧句）。
    if (startTarget) this.registerImageLateAnchor({target: startTarget});
    if (minS >= bandStart && maxE <= bandEnd) return false;
    // 句首所在行的行框起始边 = 首字字形盒起始边 − 半行距（行高 − 字形高）/2。注音落在
    // 行距里，所以对齐行框起始边就把注音一并留在屏内。
    var chars = this.audioCueChars(span);
    var firstRect = chars.length ? this.audioCueCharRect(chars[0]) : null;
    var lineStart = minS;
    if (firstRect) {
      var fd = toD(firstRect);
      var glyph = fd.e - fd.s;
      var host = chars[0][0].parentElement || document.body;
      var lh = parseFloat(window.getComputedStyle(host).lineHeight);
      var halfLeading = lh > glyph ? (lh - glyph) / 2 : 0;
      lineStart = fd.s - halfLeading;
    }
    var delta = lineStart - bandStart;
    if (Math.abs(delta) < 1) return false;
    // 墨水屏瞬时跳；跨过一整屏以上是「跳」不是「跟」，也瞬时落地（BUG-2466 同口径），
    // 其余平滑滚（TODO-825）。
    var eink = window.getComputedStyle(document.documentElement)
      .getPropertyValue('--fushi-reader-eink-mode').trim() === '1';
    var viewport = vertical ? vw : vh;
    var behavior = (eink || Math.abs(delta) > viewport) ? 'auto' : 'smooth';
    if (!vertical) {
      window.scrollBy({top: delta, behavior: behavior});
    } else {
      window.scrollBy({left: rl ? -delta : delta, behavior: behavior});
    }
    return true;
  },
  chapterCharTotal: function() {
    return this._textIndex().total;
  },
  // 文本节点相对视口边的位置：-1 整段在边之前 / 0 跨边 / 1 整段在边之后 / null 无几何。
  // 判据与 countCharsBeforeViewport 的两个早返回逐条同口径（横排沿 top/bottom、竖排
  // vertical-rl 沿 left/right，「之前」在右侧）。
  _textNodeEdgeSide: function(node, vertical, edge) {
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    var minStart = Infinity;
    var maxEnd = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      var rect = rects[i];
      if (rect.width <= 0 || rect.height <= 0) continue;
      var start = vertical ? rect.left : rect.top;
      var end = vertical ? rect.right : rect.bottom;
      if (start < minStart) minStart = start;
      if (end > maxEnd) maxEnd = end;
    }
    if (minStart === Infinity) return null;
    if (vertical) {
      if (minStart >= edge) return -1;
      if (maxEnd <= edge) return 1;
    } else {
      if (maxEnd <= edge) return -1;
      if (minStart >= edge) return 1;
    }
    return 0;
  },
  // 视口边（edge 缺省 = 首边，与 countCharsBeforeViewport 同语义）之前的可匹配字符数。
  // 连续模式单栏顺排，文本节点沿书写轴单调：二分出第一个不整段在边之前的节点 k，
  // 结果 = starts[k] + 从 k 起逐个跨边节点的局部计数，遇到整段在边之后即止。每次只
  // 量 O(log n) 个节点的几何，取代逐节点全章累加。无几何的节点（display:none 等）
  // 借其后最近一个有几何的节点判边。
  _charsBeforeEdge: function(vertical, edge) {
    var index = this._textIndex();
    var nodes = index.nodes;
    var n = nodes.length;
    if (n === 0) return 0;
    var probeEdge = edge === undefined ? (vertical ? window.innerWidth : 0) : edge;
    var lo = 0;
    var hi = n;
    while (lo < hi) {
      var mid = (lo + hi) >> 1;
      var j = mid;
      var side = null;
      while (j < hi && (side = this._textNodeEdgeSide(nodes[j], vertical, probeEdge)) === null) j++;
      if (side === null || side >= 0) hi = mid;
      else lo = j + 1;
    }
    if (lo >= n) return index.total;
    var explored = index.starts[lo];
    for (var k = lo; k < n; k++) {
      var kSide = this._textNodeEdgeSide(nodes[k], vertical, probeEdge);
      if (kSide === null) continue;
      if (kSide > 0) break;
      explored += this.countCharsBeforeViewport(nodes[k], vertical, edge);
    }
    return explored;
  },
  calculateProgress: function() {
    // TODO-736 A-1：字符级进度（对齐安卓 reader-continuous.js calculateProgress:529-541）。
    // 分子是「已滚出视口首边的可匹配字符数」（跨视口的长节点按字计，不整节点跳变），
    // 分母是 countChars 总可匹配字符；createWalker 排除 rt/rp，分子分母同套。
    // BUG-2903：两者都走章内文本索引 + 二分，不再逐帧全章 walk。
    var total = this._textIndex().total;
    if (total <= 0) return 0;
    return this._charsBeforeEdge(this.isVertical()) / total;
  },
  // 文档内换章计数与边界换章的认领（反馈 R7k887yaJI 重开：慢拖跨一章落到下下章）。
  // 连续 shell 自己从不在文档内换章，所以默认计数恒 0、从不认领——换章一律交 Dart 整章
  // 重载。章节无缝衔接模块（reader_seamless_chapters_script.dart）装饰这两个方法，成为
  // 文档内换章的唯一所有者。三条「滚到尽头就换章」的通道（触摸边界拉动、滚轮试滚、
  // 按键 paginate 的 limit）发起换章前都先问 claimBoundaryTurn。
  chapterTurnEpoch: function() { return 0; },
  claimBoundaryTurn: function(direction) { return false; },
  // BUG-1241：连续模式同样以视口首字符算 progress，物理滚到底时分数仍可能小于 1。
  // 横排读 scrollTop；竖排 WebView 在 vertical-rl 下 scrollX 为负，因此用绝对位移
  // 与物理最大滚动量比较。
  isAtEnd: function() {
    var root = document.scrollingElement || document.documentElement;
    if (this.isVertical()) {
      var maxX = Math.max(0, root.scrollWidth - root.clientWidth);
      return Math.abs(window.scrollX || root.scrollLeft || 0) >= maxX - 1;
    }
    var maxY = Math.max(0, root.scrollHeight - root.clientHeight);
    return root.scrollTop >= maxY - 1;
  },
  // 连续模式当前视口可见字符区间的终点（半开 end，章内学习单位偏移；口径与
  // calculateProgress 分子同源）。一次 walk 用 countCharsBeforeViewport 传视口**末边**
  // （横排 window.innerHeight / 竖排 0）求「末边之前的字数」；物理到底（isAtEnd）时
  // end = 章总字数。BUG-2903：同走章内文本索引 + 二分。
  getLastVisibleCharOffset: function() {
    var total = this._textIndex().total;
    if (total <= 0) return -1;
    if (this.isAtEnd()) return total;
    var vertical = this.isVertical();
    return this._charsBeforeEdge(vertical, vertical ? 0 : window.innerHeight);
  },
  // 连续模式恢复落点 settle：等一帧让恢复滚动落定后通知 Dart。
  //
  // TODO-perf（跨章）：旧实现是两层嵌套 setTimeout(16)，而且**两层里都不做任何事**，
  // 纯粹空等 32ms 再通知（分页版第一层至少还重设落点）。这里收敛成单层 16ms，与同
  // shell 的章首/章末分支（`单层 16ms + 重发滚动后立即通知`）时序一致。
  _settleAndNotify: function() {
    var self = this;
    setTimeout(this._restoreCallback(function() { self.notifyRestoreComplete(); }), 16);
  },
  restoreProgress: async function(progress) {
    await document.fonts.ready;
    var self = this;
    // 新的恢复覆盖上一次的精确恢复锚：progress 落点没有字符锚，begin 走采样。
    this._setRestoreCharAnchor(null);
    if (progress <= 0) {
      // BUG-1140 第二轮：章首也登记。内容向下增长不移动 scroll 0，重锚
      // scrollToChapterStart 幂等；但章首之前若有前导插图（合并注入 / 封面），图 load
      // 后正文整体下移，不重锚就会停在图与正文之间的错位。
      this.registerImageLateAnchor({progress: 0});
      this.scrollToChapterStart();
      setTimeout(this._restoreCallback(function() {
        self.scrollToChapterStart();
        self.notifyRestoreComplete();
      }), 16);
      return;
    }
    // TODO-1349：progress>=0.99 = 章末（往前翻到上一章的落点），与分页版
    // scrollToProgressPaged 的 `progress>=0.99 → contentLastPageScroll` 对称。走
    // scrollToChapterEnd 落到正文末端（含纯图片/封面章、尾部插图），不再因
    // scrollToProgressContinuous 只走文本节点而在图片章停回章首（封面）。双发一次
    // 再确认对齐（防恢复后自发 reflow 把落点冲回，与 scrollToChapterStart 同构）。
    if (progress >= 0.99) {
      // 登记章末重锚资格：尾图若迟到，load 后由 _sharedInitImages 的 load 回调重锚
      // scrollToChapterEnd（连续分支）落到含尾图的真实章末。
      this.registerImageLateAnchor({progress: progress});
      this.scrollToChapterEnd();
      setTimeout(this._restoreCallback(function() {
        self.scrollToChapterEnd();
        self.notifyRestoreComplete();
      }), 16);
      return;
    }
    // BUG-1140 第二轮：中段 progress 同样登记（理由见分页版 restoreProgress 长注释）。
    this.registerImageLateAnchor({progress: progress});
    this.scrollToProgressContinuous(progress);
    this._settleAndNotify();
  },
  // fragment 落点的纯几何对齐（jumpToFragment 与迟到图片重锚共用），见分页版同名方法。
  alignToFragmentTarget: function(fragment) {
    var rawFragment = (fragment || '').trim();
    var target = rawFragment && (document.getElementById(rawFragment) || document.getElementsByName(rawFragment)[0]);
    if (!target) return false;
    target.scrollIntoView();
    return true;
  },
  jumpToFragment: async function(fragment) {
    await document.fonts.ready;
    this._setRestoreCharAnchor(null);
    if (!this.alignToFragmentTarget(fragment)) {
      this.clearImageLateAnchor();
      this.notifyRestoreComplete();
      return false;
    }
    this.registerImageLateAnchor({fragment: fragment});
    this._settleAndNotify();
    return true;
  },
  paginate: function(direction) {
    // TODO-1349（续）：用户翻页即放弃 late-load 重锚资格（镜像分页 paginate），
    // 避免图 load 回调把用户已翻走的位置拽回恢复锚。
    this.clearImageLateAnchor();
    this._setRestoreCharAnchor(null);
    var vertical = this.isVertical();
    var before = this._readContinuousScroll();
    var wm = window.getComputedStyle(document.body).writingMode;
    var amount = vertical
      ? Math.max(1, Math.floor(window.innerWidth * 0.9))
      : Math.max(1, Math.floor(window.innerHeight * 0.9));
    var forwardSign = vertical && wm === 'vertical-rl' ? -1 : 1;
    var step = amount * (direction === "forward" ? forwardSign : -forwardSign);
    if (vertical) {
      window.scrollBy({left: step, top: 0, behavior: 'auto'});
    } else {
      window.scrollBy({left: 0, top: step, behavior: 'auto'});
    }
    var after = this._readContinuousScroll();
    // scroll 事件稍后送达时不再重复清理（其间用户可能已经重新选词）。
    this.__selectionViewportScroll = after;
    var moved = Math.abs(after - before) > 1;
    if (moved) this._clearSelectionOnViewportChange(true);
    // 墨水屏「每 N 页全刷」：点击区 / 音量键 / 键盘 / 手柄 / 翻页按钮的一步翻页就是
    // 一页。上面已把快照推进到 after，稍后到达的 scroll 事件不会再进 _noteEinkScroll，
    // 所以这里直接计一页并清掉拖动累计（不与半屏拖动叠成两页）。
    if (moved) this._noteEinkPage();
    if (moved) return "scrolled";
    // 滚到文档尽头：文档内换章的所有者（无缝衔接）认领了就由它换章，不再回 limit 让
    // Dart 从（可能已经换过的）章号再跨一章。认领后视口已对齐到新章，按「滚动了」回报。
    return this.claimBoundaryTurn(direction) ? "scrolled" : "limit";
  },
  getFirstVisibleCharOffset: function() {
    var vertical = this.isVertical();
    var cs = getComputedStyle(document.body);
    var pt = parseFloat(cs.paddingTop) || 0;
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var x = vertical ? (window.innerWidth - pr - 2) : (pl + 2);
    var y = pt + 2;
    var range = document.caretRangeFromPoint(x, y);
    // TODO-736 A-2：caretRangeFromPoint 在竖排 / ruby / 图片页 / 折叠盒落点返 null →
    // 旧实现返 -1，落库丢精确字符锚、退化成章节粒度分数（退出再进/重锚回章首附近）。
    // 改走 firstVisibleCharOffsetByScan 全文累加兜底（无 caret 几何依赖，同字符坐标系）。
    if (!range || !range.startContainer) return this.firstVisibleCharOffsetByScan();
    var target = range.startContainer;
    if (target.nodeType !== Node.TEXT_NODE) {
      var walker = this.createWalker(target);
      target = walker.nextNode();
      if (!target) return this.firstVisibleCharOffsetByScan();
    }
    var baseOffset = this.nodeStartOffsets.get(target);
    if (baseOffset === undefined) {
      this.buildNodeOffsets();
      baseOffset = this.nodeStartOffsets.get(target);
      if (baseOffset === undefined) return this.firstVisibleCharOffsetByScan();
    }
    var localChars = 0;
    var text = target.textContent;
    var limit = Math.min(range.startOffset, text.length);
    for (var i = 0; i < limit; i++) {
      var cp = text.codePointAt(i);
      if (window.fushiStudyUnits.isUnitEnd(text, i)) localChars++;
      if (cp > 0xFFFF) i++;
    }
    return baseOffset + localChars;
  },
  // BUG-162: 连续模式按 section 内绝对字符偏移定位（连续滚动语义：把目标字符滚到
  // 视口首边）。抽自原 setChromeInsets 内联体，供 setChromeInsets 重锚与退出再进
  // 恢复共用（DRY）。
  // BUG-461：把章内绝对可匹配字符索引解析成一个塌缩到该字符起始边的 collapsed range。
  // 抽自 scrollToCharOffset 内联体，供「句首锚」与「句尾锚」共用（DRY），返回 null 表示
  // 该偏移落在正文之外（解析失败）。
  // [afterPreviousUnit]（句尾锚用）：句尾偏移是**开区间**终点（句首 + 句长），塌缩到第
  // charOffset 个单元结束之后（即句子最后一个单元之后、句末「。」之前），而不是下一句的
  // 首字——后者可能已换到下一行。省略时（句首锚）塌缩到目标单元首码点（BUG-3651）。
  collapsedRangeAtCharOffset: function(charOffset, afterPreviousUnit) {
    if (charOffset < 0) return null;
    var walker = this.createWalker();
    var node;
    var runningOffset = 0;
    var targetNode = null;
    while (node = walker.nextNode()) {
      var nodeChars = this.countChars(node.textContent);
      if (runningOffset + nodeChars > charOffset) { targetNode = node; break; }
      runningOffset += nodeChars;
    }
    if (!targetNode) return null;
    var remaining = charOffset - runningOffset;
    var text = targetNode.textContent;
    var textOffset;
    if (afterPreviousUnit) {
      textOffset = 0;
      var charIdx = 0;
      for (var i = 0; i < text.length && charIdx < remaining; i++) {
        var cp = text.codePointAt(i);
        if (window.fushiStudyUnits.isUnitEnd(text, i)) charIdx++;
        if (cp > 0xFFFF) i++;
        textOffset = i + 1;
      }
    } else {
      // BUG-3651：塌缩到目标单元的首码点，不停在它前面的句读 / 空白分隔符上。
      textOffset = window.fushiStudyUnits.unitStartOffset(text, remaining);
    }
    var range = document.createRange();
    range.setStart(targetNode, Math.min(textOffset, text.length));
    range.collapse(true);
    return range;
  },
  // BUG-461：连续模式按章内绝对字符偏移定位（连续滚动语义：把目标字符滚到视口首边）。
  // [endCharOffset]（可选）= 收藏句句尾的绝对字符偏移：传入时把跳转目标当作字符区间
  // [charOffset, endCharOffset]，先把句首贴内容顶，若句尾溢出可见区底沿且整句放得下，
  // 多滚把句尾拉进可见区底沿（continuousFavoriteJumpScrollForTesting 的 JS 实现，整句完整
  // 可见、不被阅读底栏切尾）。不传 endCharOffset（setChromeInsets / 缩放 / 换样式重锚）
  // 时行为与旧版完全一致（句首贴顶，单点锚）。
  scrollToCharOffset: function(charOffset, endCharOffset, hintScroll) {
    // TODO-1229 (BUG-594 第 6 次复诉)：charOffset<=0 == 章节绝对起点区（fvco 归 0）。本函数只走
    // 文本节点（collapsedRangeAtCharOffset→createWalker=SHOW_TEXT），charOffset 0 的 range 落
    // 在**首个文本字符**——若本章以扉页插图开篇，该字符在插图之后，滚到它会跳过前导插图。
    // setChromeInsets / 缩放(commitUiScaleReanchor) / 换样式(commitStyleReanchor) 三条重锚都以
    // getFirstVisibleCharOffset()==0 裸调本函数（restoreToCharOffset 的 <=0 守卫只拦 restore 入口、
    // 拦不到这些 reanchor）→ 初始 restore 落插图页后被它们二次跳到首文本（残留第二跳）。
    //
    // 续修：fvco==0 二义——「用户在章顶前导插图」与「用户在首文本页（char0 正在视口首边）」都
    // 报 0，唯有重锚前采到的滚动位 hintScroll 能判开。裸 scrollToChapterStart 修好了「章顶被弹到
    // 首文本」却把「停在首文本页」的用户弹回章顶前导（headless continuous firstTextPage 守卫）。
    // 故 <=0 时：有正 hint（用户已滚离章顶）→ 保住当前滚动位（重锚只该保位、不移动用户，与分页
    // 版「<=0 保住当前页」同构）；hint 缺席/<=0（章顶前导页 or Dart 直接 scrollToCharOffset(0) 求
    // 章首）→ scrollToChapterStart 滚到顶（含前导图，与 restoreProgress(0) 语义一致）。charOffset>0
    // 精确锚（含收藏句区间 endCharOffset）不变。
    if (charOffset <= 0) {
      // TODO-1308 问题②（BUG-696 根因③）：连续滚动位横排是 scrollTop（>=0），竖排是
      // window.scrollX（vertical-rl 滚离章顶后为**负**，见 _readContinuousScroll /
      // scrollToChapterEnd 的 -1e9）。旧判据 hintScroll > 0 在竖排永假 → TODO-1229 的
      // 「保住当前滚动位」分支在竖排是死代码：任何重锚（setChromeInsets / 缩放 /
      // 换样式）一旦把 fvco 采成 0 就 scrollToChapterStart 把用户钉回章首。轴向归一：
      // 非零即「已滚离章顶」（两轴章顶都是 0），_writeContinuousScroll 原样写回带号位。
      if (typeof hintScroll === 'number' && Math.abs(hintScroll) > 0) {
        this._writeContinuousScroll(hintScroll);
      } else {
        this.scrollToChapterStart();
      }
      return;
    }
    var startRange = this.collapsedRangeAtCharOffset(charOffset);
    if (!startRange) return;
    // BUG-3431：对齐的是目标字自己的字形盒，不是塌缩光标（软换行处光标归上一列末）。
    var rect = this.characterGlyphRect(startRange) ||
        this.characterAnchorRect(startRange);
    if (!rect) return;
    var vertical = this.isVertical();
    var root = document.scrollingElement || document.documentElement;
    var cs = getComputedStyle(document.body);
    if (vertical) {
      var pr = parseFloat(cs.paddingRight) || 0;
      var targetX = window.innerWidth - pr;
      // Align the glyph's right edge with the content band. Aligning its left
      // edge puts the whole glyph outside the viewport after expanding a caret.
      var startScrollV = root.scrollLeft + (rect.right - targetX);
      // 竖排可见区在内容宽度轴（chrome-* inset 仍是顶/底 padding 与本轴正交），无「句尾被
      // 底栏切」语义 → 句首贴右沿即可（与旧版一致）。
      root.scrollLeft = startScrollV;
      return;
    }
    var pt = parseFloat(cs.paddingTop) || 0;
    // 句尾区间锚（BUG-461）：仅横排、且调用方给了句尾偏移时启用。
    if (typeof endCharOffset === 'number' && endCharOffset > charOffset) {
      var endRange = this.collapsedRangeAtCharOffset(endCharOffset, true);
      var endRect = endRange ? this.characterAnchorRect(endRange) : null;
      if (endRect) {
        var lineH = parseFloat(cs.lineHeight);
        if (!(lineH > 0)) lineH = (parseFloat(cs.fontSize) || 16) * 1.5;
        // 句尾远边 = 句尾字符底边（含其所在行高），相对句首起始边的尺寸。
        var sentenceExtent = (endRect.top + lineH) - rect.top;
        var rootStyle = getComputedStyle(document.documentElement);
        var topInset = parseFloat(
          rootStyle.getPropertyValue('--chrome-top-inset')) || 0;
        var bottomInset = parseFloat(
          rootStyle.getPropertyValue('--chrome-bottom-inset')) || 0;
        var vh = window.innerHeight;
        var bandTop = topInset;
        var bandBottom = vh - bottomInset;
        var band = bandBottom - bandTop;
        var startAligned = root.scrollTop + (rect.top - pt);
        if (sentenceExtent > 0 && band > 0 && sentenceExtent <= band) {
          var sentenceBottomInViewport = pt + sentenceExtent;
          var overflow = sentenceBottomInViewport - bandBottom;
          if (overflow < 0) overflow = 0;
          var target = startAligned + overflow;
          root.scrollTop = target < 0 ? 0 : target;
          return;
        }
        root.scrollTop = startAligned < 0 ? 0 : startAligned;
        return;
      }
    }
    root.scrollTop += rect.top - pt;
  },
  // BUG-162: 退出再进的精确恢复（连续）。charOffset<0（旧存档）回退章首；调用方在
  // initialCharOffset<0 时改走 restoreProgress（分数）。BUG-461：endCharOffset（可选）=
  // 收藏句句尾偏移，透传给 scrollToCharOffset 做整句区间对齐（不传则单点句首锚）。
  restoreToCharOffset: async function(charOffset, endCharOffset) {
    await document.fonts.ready;
    // TODO-1229 (BUG-594)：charOffset 0 == 章首（0 字已读）。连续模式章首插图同理不得越过，
    // scrollToChapterStart 滚到顶（含前导图），与 restoreProgress 章首语义一致。>0 走精确锚不变。
    if (charOffset <= 0) {
      this.scrollToChapterStart();
      this.registerImageLateAnchor({progress: 0});
      this._setRestoreCharAnchor(null);
    } else {
      // BUG-492 (TODO-1053 Bug A) 越界兜底：护住旧脏收藏记录。写入端曾把某句错记成
      // 相邻章 sectionIndex（_currentChapter 漂移），恢复端忠实加载该错章 DOM 后，本 charOffset
      // 是「另一章」的绝对偏移，在当前（错）章内可能超出本章可匹配字符总数 →
      // collapsedRangeAtCharOffset 返 null → scrollToCharOffset 静默 return，视口停在恢复瞬态
      // 位置（章首附近的 reflow 落点）→ 用户看不到收藏句、且无任何提示。改为越界即回退章首
      // （确定性落点），比静默停错位可诊断。锚在范围内（含新写入 / 已修数据）走精确对齐，行为不变。
      if (!this.charOffsetInRange(charOffset)) {
        this.scrollToChapterStart();
        this.registerImageLateAnchor({progress: 0});
        this._setRestoreCharAnchor(null);
      } else {
        this.scrollToCharOffset(charOffset, endCharOffset);
        // BUG-1140 第二轮：精确字符锚登记重锚资格（理由见分页版 restoreToCharOffset）。
        this.registerImageLateAnchor(
            {charOffset: charOffset, endCharOffset: endCharOffset});
        // BUG-2744 审查：恢复锚另存一份给 beginRestoreReanchor（见 _setRestoreCharAnchor）。
        this._setRestoreCharAnchor(charOffset, endCharOffset);
      }
    }
    this._settleAndNotify();
  },
  setChromeInsets: function(topPx, bottomPx) {
    // BUG-2652：同分页版——无变化不采样、不重锚（见 _chromeInsetsUnchanged）。
    if (this._chromeInsetsUnchanged(topPx, bottomPx)) return;
    // See the paginated setChromeInsets: re-anchoring is serialised through the
    // shared _reanchorPending flag so a transiently reset scrollTop (from a
    // previous inset/size change's relayout) is never sampled as the chapter
    // start. The rAF clears the flag in a finally{} so an early return from a
    // failed node lookup can never leave the flag stuck. (HBK-REG-004)
    var inFlight = this._reanchorPending === true;
    var charOffset = inFlight ? -1 : this.getFirstVisibleCharOffset();
    // TODO-1229：采样重锚前滚动位（<=0 章首区二义时保住当前位，不弹回章顶前导）。
    var scrollBefore = inFlight ? 0 : this._readContinuousScroll();
    document.documentElement.style.setProperty('--chrome-top-inset', topPx + 'px');
    document.documentElement.style.setProperty('--chrome-bottom-inset', bottomPx + 'px');
    // Same as the paginated shell: the insets are part of the body padding, so
    // the image max box must be re-derived from the new content box.
    this._resetImageMaxVars();
    if (inFlight || charOffset < 0) return;
    this._setReanchorPending(true);
    var self = this;
    this._reanchorFrame(function() {
      try {
        self.scrollToCharOffset(charOffset, undefined, scrollBefore);
      } finally {
        self._setReanchorPending(false);
      }
    });
  },
  // TODO-693: appUiScale（整体界面缩放）变化时，连续模式的阅读位置只是裸 window.scrollY，
  // 没有分页模式的 registerSnapScroll/lockRootViewport 保护。FushiAppUiScale 用新 s 重建
  // 两层 FittedBox/SizedBox → WebView 平台视图 box.size 过渡帧抖动 → 击穿 SetSizeDedup →
  // native put_Bounds → WebView2 reflow 把 document scrollY 瞬时归 0，归零后无任何机制拉回，
  // 于是被章内 scroll 回传通道当作真实滚动落库 progress≈0 → 弹回章节开头。
  //
  // 修复镜像 setChromeInsets 的 _reanchorPending 串行契约，但拆成 Dart 编排的两阶段：缩放是
  // FittedBox 逐帧过渡，box.size 要等过渡帧 settle 才稳定，单个 rAF 不保证捕捉到稳定帧，故由
  // Dart 在缩放重建那一帧同步采样锚 + 置旗（挡住 reflow 自发的归零 scroll 经 onReaderScroll
  // 污染落库），再在 postFrame settle 后提交滚动。两阶段共用同一个 _reanchorPending（与
  // setChromeInsets/updatePageSize/reanchorAfterStyleChange 同一串行旗，HBK-REG-004）。
  beginUiScaleReanchor: function() {
    // 已有重锚在飞（setChromeInsets/updatePageSize 等）→ 让既有序列接管，本次不重复采样，
    // 返回 -1 让 Dart 跳过提交（_uiScaleReanchorOffset 不被本次覆盖）。
    if (this._reanchorPending === true) return -1;
    var charOffset = this.getFirstVisibleCharOffset();
    if (charOffset < 0) return -1;
    this._setReanchorPending(true);
    this._uiScaleReanchorOffset = charOffset;
    // TODO-1229：暂存重锚前滚动位，commit 时用作 <=0 章首区保位 hint。
    this._uiScaleReanchorScroll = this._readContinuousScroll();
    return charOffset;
  },
  // BUG-2652：恢复完成重锚（TODO-718，Dart `_reanchorContinuousAfterRestore`）的锚取
  // **恢复自己的语义锚**，不再现场采样视口。恢复刚写下滚动的头几帧，视口还没落定：
  // iOS 上同一个 WKWebView 原地换章（书内切滚动/分页等结构性重载）后，原生侧会让
  // scrollX/scrollY 瞬时读成 0（Mac 模拟器实测：写入 -1047 后 +16ms 读到 0、约 40ms 后
  // 滚动树里仍是 -1047，这之间没有任何 JS 写入）。此刻 getFirstVisibleCharOffset 采到章首，
  // commit 就 scrollToChapterStart——位置被永久钉回章首并落库，而新开书（全新
  // WebView）没有这个瞬时态，所以只在「书内切换」时坏、退出重进又好。
  // 恢复锚是 restoreToCharOffset 另存的 __restoreCharOffset（_setRestoreCharAnchor），**不是**
  // 迟到图片锚：后者会被跟读揭示替换，而播放中恢复完成时揭示先于本入口执行（BUG-2744 审查）。
  // 恢复落地到用户首次翻页之间有效，此刻用户还碰不到正文；只有精确字符锚能这样取，
  // progress / fragment 恢复仍走采样。
  beginRestoreReanchor: function() {
    var co = this.__restoreCharOffset;
    if (typeof co !== 'number' || co <= 0) return this.beginUiScaleReanchor();
    if (this._reanchorPending === true) return -1;
    this._setReanchorPending(true);
    this._uiScaleReanchorOffset = co;
    this._uiScaleReanchorEnd = this.__restoreCharOffsetEnd;
    this._uiScaleReanchorScroll = this._readContinuousScroll();
    return co;
  },
  commitUiScaleReanchor: function() {
    // beginUiScaleReanchor 必须先成功置旗 + 暂存锚；否则（旗未由本入口置/锚无效）整体 no-op，
    // 绝不误清别处的 _reanchorPending（finally 只在本入口确实拥有旗时执行）。
    var off = this._uiScaleReanchorOffset;
    if (off === undefined || off < 0) return false;
    try {
      // 句尾锚只由 beginRestoreReanchor 带入（收藏句跳转的整句对齐，BUG-461）；缩放入口
      // 不设，undefined 与旧行为一致。
      this.scrollToCharOffset(off, this._uiScaleReanchorEnd, this._uiScaleReanchorScroll);
    } finally {
      this._uiScaleReanchorOffset = undefined;
      this._uiScaleReanchorEnd = undefined;
      this._uiScaleReanchorScroll = undefined;
      this._setReanchorPending(false);
    }
    return true;
  },
  // TODO-736 B-1：图片 max 变量重置共享 helper。换样式后图片 max-width/height 须按当前
  // content-box 重算（否则改字号 reflow 后图片尺寸约束陈旧）。$imageWidthRatio 只能在
  // 各 shell 的 '''
        ' 模板里插值（_sharedJs 是 r'
        ''' 原始串不插值），故每个 shell 的
  // initialize 把比值存到 this._imageWidthRatio，本 helper 读它，begin/reanchor 共用。
  _resetImageMaxVars: function() {
    var box = this._imageMaxBox();
    document.documentElement.style.setProperty('--fushi-image-max-width', box.w + 'px');
    document.documentElement.style.setProperty('--fushi-image-max-height', box.h + 'px');
  },
  // TODO-736 B-1（必补点2）：样式变更专用两阶段重锚的**第一阶段**，由 Dart 在换样式那一
  // 刻调用。与 beginUiScaleReanchor 区别：那对只采锚滚回**不换 CSS**（缩放重建用），改字号
  // 必须在同一入口换 CSS 才能让重排后的 scrollToCharOffset 锚到新排版的真实位置——故新建
  // 这对专入口（不复用 appUiScale 那对）。流程：采锚（getFirstVisibleCharOffset，mode 解析
  // 到分页/连续各自版本，连续含 A-2 兜底）→ 换 CSS + 失效 metrics + 重置 image-max → 置旗
  // _reanchorPending + 暂存 _styleReanchorOffset/_styleReanchorHint。清旗推迟到 commit（由
  // Dart postFrame settle 驱动），挡住 reflow 未落定期的归零 scroll 经 onReaderScroll 污染
  // 落库（翻页多次改字号跳章首的时序根因）。返回采到的偏移；-1 = 无锚/已有重锚在飞 →
  // Dart 跳过 commit。styleEl 由调用方传入（Dart 已 getElementById/createElement 建好）。
  beginStyleReanchor: function(styleEl, css) {
    if (!this.didInitialize) { if (styleEl) styleEl.textContent = css; return -1; }
    // 已有重锚在飞（setChromeInsets/updatePageSize 等）→ 让既有序列接管，只换 CSS 不重采样。
    if (this._reanchorPending === true) {
      if (styleEl) styleEl.textContent = css;
      // BUG-2013：换样式/改字号会改列数 → 改水平滚动条的有无 → 改可视高度。
      // 这里不重写，放大字号后滚动条新出现的书末行照旧被裁，要等 resize 才自愈。
      this._applyContinuousHeight(
          this._contH || C.dartPageHeight || window.innerHeight);
      this._resetImageMaxVars();
      return -1;
    }
    var charOffset = this.getFirstVisibleCharOffset();
    // TODO-1229：连续模式采样 raw scroll 作 <=0 章首区保位 hint（getPagePosition 是分页专属，
    // 连续用内容轴 scroll）。charOffset>0 精确锚不用 hint，故仅 <=0 二义时消歧、不影响正段落。
    var hint = this._readContinuousScroll();
    if (styleEl) styleEl.textContent = css;
    if (this.paginationMetrics !== undefined) this.paginationMetrics = null;
    // BUG-2013：换样式/改字号会改列数 → 改水平滚动条的有无 → 改可视高度。
    // 这里不重写，放大字号后滚动条新出现的书末行照旧被裁，要等 resize 才自愈。
    this._applyContinuousHeight(
          this._contH || C.dartPageHeight || window.innerHeight);
    this._resetImageMaxVars();
    if (charOffset < 0) return -1;
    this._setReanchorPending(true);
    this._styleReanchorOffset = charOffset;
    this._styleReanchorHint = hint;
    return charOffset;
  },
  // TODO-736 B-1：第二阶段——过渡帧 settle 后把暂存锚滚回视口首边并清 _reanchorPending。
  // 仅当 beginStyleReanchor 成功暂存了有效锚时才生效，否则整体 no-op（绝不误清别处的旗，
  // finally 只在本入口确实拥有旗时执行）。TODO-1229：连续 hint=raw scroll，作 3 参 hintScroll
  // 传入（仅 <=0 章首区保位用；off>0 精确锚忽略，endCharOffset 传 undefined 保单点锚语义）。
  commitStyleReanchor: function() {
    var off = this._styleReanchorOffset;
    if (off === undefined || off < 0) return false;
    var hint = this._styleReanchorHint;
    try {
      this.scrollToCharOffset(off, undefined, hint);
    } finally {
      this._styleReanchorOffset = undefined;
      this._styleReanchorHint = undefined;
      this._setReanchorPending(false);
    }
    return true;
  }
};
window.fushiReader.initialize = function() {
  if (window.fushiReader.didInitialize) return;
  window.fushiReader.didInitialize = true;
  this.perfMark('initStart');
  document.documentElement.style.setProperty('--chrome-top-inset', C.chromeTopInset + 'px');
  document.documentElement.style.setProperty('--chrome-bottom-inset', C.chromeBottomInset + 'px');
$_sharedInitViewport
  // TODO-736 B-1：存图片宽比值供 _resetImageMaxVars 读（_sharedJs 不插值，见那里注释）。
  this._imageWidthRatio = $imageWidthRatio;
  var dartH = C.dartPageHeight;
  var contHeight = dartH || window.innerHeight;
  window.__fushiApplyReaderMargins(C.dartPageWidth || window.innerWidth, contHeight);
  // BUG-2013：写进 CSS 的必须是扣掉水平滚动条的可视高度，不是视口外框高度。
  this._applyContinuousHeight(contHeight);
  var __imgBox = this._imageMaxBox();
  document.documentElement.style.setProperty('--fushi-image-max-width', __imgBox.w + 'px');
  document.documentElement.style.setProperty('--fushi-image-max-height', __imgBox.h + 'px');
$initImages
  this.perfMark('initSyncDone');
  Promise.all(imagePromises).then(function() {
    window.fushiReader.perfMark('imagesReady');
    window.fushiReader.buildNodeOffsets();
    window.fushiReader.perfMark('offsetsBuilt');
    // TODO-627：图片可能在初次分页 metrics 建好之后才 decode 完。此前
    // buildPaginationMetrics 枚举到的 <img> 还是 0x0（getBoundingClientRect 全 0），
    // metrics.maxScroll 漏掉图片所占的列 → 偏小 → paginate 在图片页前就误判到末页
    // → _handlePageTurnLimit 跳过插画页跨章。图片 decode 完成后必须失效缓存的
    // paginationMetrics，强制下次 paginate 用纳入图片真实尺寸的几何重建（与
    // updatePageSize / reanchorAfterStyleChange 的 metrics 失效一致）。
    if (window.fushiReader.paginationMetrics !== undefined) {
      window.fushiReader.paginationMetrics = null;
    }
    $sentenceAudioInit
    $initialRestoreScript
$_sharedInitialRestoreCatchJs
};
window.fushiReader.updatePageSize = function(cssWidth, cssHeight) {
  var newHeight = Math.round(cssHeight);
  var newWidth = Math.round(cssWidth);
  var changed = (newHeight !== this._contH || newWidth !== this._contW);
  this._contH = newHeight;
  this._contW = newWidth;
  // Shares _reanchorPending with setChromeInsets (see there): while a re-anchor
  // rAF is in flight, only update the layout and let it restore position.
  var inFlight = this._reanchorPending === true;
  var progress = (changed && !inFlight) ? this.calculateProgress() : 0;
  // BUG-2013：同 initialize——CSS 变量要可视高度，_contH / applyReaderMargins 要外框高度。
  this._applyContinuousHeight(newHeight);
  window.__fushiApplyReaderMargins(newWidth, newHeight);
  var __imgBox = this._imageMaxBox();
  document.documentElement.style.setProperty('--fushi-image-max-width', __imgBox.w + 'px');
  document.documentElement.style.setProperty('--fushi-image-max-height', __imgBox.h + 'px');
  if (inFlight || progress <= 0) return;
  this._setReanchorPending(true);
  var self = this;
  this._reanchorFrame(function() {
    try {
      self.scrollToProgressContinuous(progress);
    } finally {
      self._setReanchorPending(false);
    }
  });
};
// 反馈 R7k887yaJI：连续模式触摸手势控制器（边界拉动跨章 + 斜滑补位）。一个文档只装一次
// （同一文档可能先后装分页 / 连续 shell，重复注册会让补位滚动翻倍），事件时刻现读
// window.__fushiReaderConfig（updateLive 热更新的同一个对象）与当前 shell。
//  ① 判轴：手势沿主轴（书写轴）的偏离角不超过 MAX_OFF_AXIS_TAN 对应的角度即算主轴手势
//     （纯函数影子 ReaderPaginationScripts.continuousGestureDir），不再是 45° 一刀切——
//     拇指弧线斜着滑也能跨章。
//  ② 斜滑补位：Chromium 对起手偏横向（|dx|>|dy|）的手势按交叉轴锁存，正文整段不滚（真
//     Chromium 探针 tool/reader_pitch_headless/continuous_diagonal_pan_probe.mjs 实测：
//     超过约 52° 一律不动）。原生滚动确实没动、手势又仍在角度阈值内时，由这里按主轴分量
//     接管滚动，松手按速度做惯性（纯函数影子 continuousPanAssistShouldEngage /
//     continuousPanAssistFlingVelocity）。原生已经在滚的手势一概不碰。
//  ③ 跨章阻尼（设置 continuousChapterTurnResistance → C.continuousTurnPullPx /
//     C.continuousTurnPinMidGesture）：正文贴在章首 / 章末之后，手指还要朝同一方向再拉
//     continuousTurnPullPx 才跨章（纯函数影子 continuousBoundaryCrossDir）。标准档只认
//     「手势起点就贴在边界」（TODO-656：从章中滚到边界的那一下不跨章）；低阻尼档允许
//     同一手势里滚到边界后继续推，不必松手再滑一次。
(function() {
  if (window.__fushiContinuousTouchInstalled) return;
  window.__fushiContinuousTouchInstalled = true;
  var TAP_SLOP = 12;
  var MAX_OFF_AXIS_TAN = $_kContinuousOffAxisTanJs;
  var ASSIST_MIN_MAIN = $continuousPanAssistMinMainPx;
  var ASSIST_SETTLE_MS = $continuousPanAssistSettleMs;
  var FLING_DECAY_PER_MS = $continuousPanAssistFlingDecayPerMs;
  var FLING_MIN_VELOCITY = $continuousPanAssistFlingMinVelocity;
  var FLING_MAX_VELOCITY = $continuousPanAssistFlingMaxVelocity;
  var downX = 0, downY = 0, downSPos = 0, downSMax = 1, hasDown = false;
  var downEpoch = 0;
  var pinFwdAt = null, pinBackAt = null;
  var slopAt = 0, nativeMovedSinceDown = false;
  var assist = false, assistDecided = false, assistLastPos = 0, assistLastMain = 0;
  var samples = [];
  var flingRaf = 0;
  function _reader() {
    var r = window.fushiReader;
    return (r && r._isContinuousShell && r._isContinuousShell()) ? r : null;
  }
  function _cfg() { return window.__fushiReaderConfig || {}; }
  function _vertical() { var r = window.fushiReader; return !!(r && r.isVertical()); }
  // 手指沿「前进」方向的坐标：横排前进 = 手指上推（-y），竖排 vertical-rl 前进 = 手指右移（+x）。
  function _fingerMain(x, y, vertical) { return vertical ? x : -y; }
  // 正文沿前进方向的滚动量（横排 scrollTop、竖排 |scrollLeft|）与最大可滚量。
  function _axis(vertical) {
    var root = document.scrollingElement || document.documentElement;
    if (vertical) {
      return {pos: Math.abs(root.scrollLeft), max: Math.max(1, root.scrollWidth - window.innerWidth)};
    }
    return {pos: root.scrollTop, max: Math.max(1, root.scrollHeight - window.innerHeight)};
  }
  function _scrollMain(delta, vertical) {
    // 前进 = 横排 scrollTop 增大；竖排 vertical-rl scrollLeft 减小（与 paginate forwardSign=-1 同约定）。
    if (vertical) window.scrollBy({left: -delta, top: 0, behavior: 'auto'});
    else window.scrollBy({left: 0, top: delta, behavior: 'auto'});
  }
  function _stopFling() {
    if (flingRaf) { cancelAnimationFrame(flingRaf); flingRaf = 0; }
  }
  function _notePin(fingerMain, ax) {
    if (pinFwdAt === null && ax.pos >= ax.max - 2) pinFwdAt = fingerMain;
    if (pinBackAt === null && ax.pos <= 2) pinBackAt = fingerMain;
  }
  function _bStart(x, y) {
    _stopFling();
    hasDown = true; downX = x; downY = y;
    var vertical = _vertical();
    // TODO-656：记手势起点(touchstart)沿内容轴的滚动量 + 最大可滚量；起点已贴边界时
    // 拉动距离从起点算起（标准档只认这种）。
    var ax = _axis(vertical);
    downSPos = ax.pos;
    downSMax = ax.max;
    var r0 = _reader();
    downEpoch = r0 ? r0.chapterTurnEpoch() : 0;
    pinFwdAt = null; pinBackAt = null;
    _notePin(_fingerMain(x, y, vertical), ax);
    slopAt = 0; nativeMovedSinceDown = false;
    assist = false; assistDecided = false;
    samples = [];
  }
  function _bMove(x, y, t) {
    if (!hasDown || window.__fushiTextSelectDragActive) return;
    var vertical = _vertical();
    var fm = _fingerMain(x, y, vertical);
    var ax = _axis(vertical);
    var dx = x - downX, dy = y - downY;
    var main = vertical ? dx : -dy;
    var cross = vertical ? dy : dx;
    if (Math.abs(ax.pos - downSPos) > 1 && !assist) nativeMovedSinceDown = true;
    if (!slopAt && (Math.abs(dx) >= TAP_SLOP || Math.abs(dy) >= TAP_SLOP)) slopAt = t;
    if (assist) {
      // 原生滚动也动起来了（引擎晚一步接管）→ 立刻让出，绝不双份滚动。
      if (Math.abs(ax.pos - assistLastPos) > 2) {
        assist = false;
      } else {
        _scrollMain(fm - assistLastMain, vertical);
        assistLastMain = fm;
        assistLastPos = _axis(vertical).pos;
        samples.push({t: t, m: fm});
        while (samples.length > 1 && t - samples[0].t > 100) samples.shift();
      }
    } else if (!assistDecided && slopAt) {
      var since = t - slopAt;
      if (nativeMovedSinceDown) {
        assistDecided = true;
      } else if (since >= ASSIST_SETTLE_MS) {
        assistDecided = true;
        var r = _reader();
        if (r && Math.abs(main) >= ASSIST_MIN_MAIN && Math.abs(cross) > Math.abs(main)
            && Math.abs(cross) <= Math.abs(main) * MAX_OFF_AXIS_TAN) {
          assist = true;
          // 接管时补上手指已走过的主轴位移，正文与手指对齐。
          _scrollMain(main, vertical);
          assistLastMain = fm;
          assistLastPos = _axis(vertical).pos;
          samples = [{t: t, m: fm}];
        }
      }
    }
    if (_cfg().continuousTurnPinMidGesture === true) _notePin(fm, _axis(vertical));
  }
  function _fling(v, vertical) {
    var last = 0;
    function step(ts) {
      if (!last) { last = ts; flingRaf = requestAnimationFrame(step); return; }
      var dt = Math.min(48, ts - last);
      last = ts;
      var before = _axis(vertical).pos;
      _scrollMain(v * dt, vertical);
      v = v * Math.pow(FLING_DECAY_PER_MS, dt);
      if (Math.abs(_axis(vertical).pos - before) < 0.5 || Math.abs(v) < FLING_MIN_VELOCITY) {
        flingRaf = 0;
        return;
      }
      flingRaf = requestAnimationFrame(step);
    }
    flingRaf = requestAnimationFrame(step);
  }
  function _bEnd(x, y, src) {
    if (!hasDown) return;
    hasDown = false;
    var vertical = _vertical();
    var fm = _fingerMain(x, y, vertical);
    if (assist) {
      assist = false;
      if (samples.length > 1) {
        var a = samples[0], b = samples[samples.length - 1];
        var v = b.t > a.t ? (b.m - a.m) / (b.t - a.t) : 0;
        v = Math.max(-FLING_MAX_VELOCITY, Math.min(FLING_MAX_VELOCITY, v));
        if (Math.abs(v) >= FLING_MIN_VELOCITY) _fling(v, vertical);
      }
    }
    // TODO-1317: a mobile long-press drag-select owns this touch; never cross
    // chapters from a selection gesture.
    if (window.__fushiTextSelectDragActive) return;
    if (!_reader()) return;
    var dx = x - downX;
    var dy = y - downY;
    if (Math.abs(dx) < TAP_SLOP && Math.abs(dy) < TAP_SLOP) return;
    var C = _cfg();
    var pullPx = Number(C.continuousTurnPullPx) > 0 ? Number(C.continuousTurnPullPx) : ${ContinuousChapterTurnResistance.standard.pullPx};
    var main = vertical ? dx : -dy;
    var cross = vertical ? dy : dx;
    var gestureDir = null;
    if (Math.abs(main) >= pullPx && Math.abs(cross) <= Math.abs(main) * MAX_OFF_AXIS_TAN) {
      gestureDir = main > 0 ? 'forward' : 'backward';
    }
    if (C.continuousTurnPinMidGesture === true) _notePin(fm, _axis(vertical));
    var downAtStart = downSPos <= 2;
    var downAtEnd = downSPos >= downSMax - 2;
    var dir = null;
    if (gestureDir === 'forward' && pinFwdAt !== null && fm - pinFwdAt >= pullPx) dir = 'forward';
    else if (gestureDir === 'backward' && pinBackAt !== null && pinBackAt - fm >= pullPx) dir = 'backward';
    console.log('[xchapter] bEnd src=' + src + ' vertical=' + (vertical ? 1 : 0)
      + ' gestureDir=' + gestureDir + ' downSPos=' + Math.round(downSPos)
      + ' downSMax=' + Math.round(downSMax)
      + ' downAtStart=' + (downAtStart ? 1 : 0) + ' downAtEnd=' + (downAtEnd ? 1 : 0)
      + ' pull=' + pullPx + ' mid=' + (C.continuousTurnPinMidGesture === true ? 1 : 0)
      + ' dir=' + dir);
    if (!dir) return;
    // 反馈 R7k887yaJI 重开：起点贴边的 pin 记在手势开始那一章的文档几何上。这次手势里
    // 文档内已经换过章（无缝晋升），pin 与距离都不再描述「当前章的边界」，换章已经发生，
    // 这次手势到此为止；否则松手再跨一章就落到下下章。
    var r = _reader();
    if (r.chapterTurnEpoch() !== downEpoch) return;
    if (r.claimBoundaryTurn(dir)) return;
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('onBoundarySwipe', dir);
    }
  }
  document.addEventListener('touchstart', function(e) {
    if (e.touches.length !== 1) { hasDown = false; assist = false; return; }
    _bStart(e.touches[0].clientX, e.touches[0].clientY);
  }, {passive: true});
  document.addEventListener('touchmove', function(e) {
    if (e.touches.length !== 1) { hasDown = false; assist = false; return; }
    _bMove(e.touches[0].clientX, e.touches[0].clientY, e.timeStamp);
  }, {passive: true});
  document.addEventListener('touchend', function(e) {
    if (!e.changedTouches.length) return;
    _bEnd(e.changedTouches[0].clientX, e.changedTouches[0].clientY, 'touch');
  }, {passive: true});
  document.addEventListener('touchcancel', function() {
    hasDown = false; assist = false;
  }, {passive: true});
  // 砍掉 PC 鼠标/触控笔(pointer)的边界手势跨章：连续模式鼠标左键已回归原生选字/划词
  // （见 _fushiReaderMouseDragStartAllowed 连续模式返 false），PC 桌面跨章只走滚轮；
  // 边界手势只保留触摸(touchstart/touchend)给手机。鼠标拖动选词到边界不再误跨章。
})();
// 每次安装 shell 都以当前真实滚动位初始化快照；监听按文档装一次、动态读当前 reader。
// document capture 同时覆盖根文档滚动和元素滚动，后者只有内容轴变化才会清选区。
(function() {
  window.fushiReader.__selectionViewportScroll = window.fushiReader._readContinuousScroll();
  if (window.__fushiContinuousViewportScrollInstalled) return;
  window.__fushiContinuousViewportScrollInstalled = true;
  document.addEventListener('scroll', function() {
    var r = window.fushiReader;
    if (r && r._isContinuousShell && r._isContinuousShell()) {
      r._onContinuousViewportScroll();
    }
  }, {capture: true, passive: true});
})();
// BUG-2748：连续模式用户滚动的输入入口统一在这里认领，调 noteUserScroll（语义见 _sharedJs）。
// 连续模式的视口由原生滚动驱动，没有分页那种单一 paginate 入口：滚轮（webview 层的 wheel
// 处理器自己 scrollBy）、手机原生触摸滚动、拖滚动条（按下点落在根元素上）、WebView 持焦时
// 方向 / 翻页键的原生滚动。捕获阶段 + passive，只记意图、不改任何既有手势行为。按键里不含
// Space（它被桥接成播放 / 暂停或翻页，翻页已由 paginate 清锚）。一个文档只装一次；切到分页
// shell 后监听仍在，所以按 fushiReader 当下是不是连续 shell 判断。
(function() {
  if (window.__fushiUserScrollIntentInstalled) return;
  window.__fushiUserScrollIntentInstalled = true;
  var SCROLL_KEYS = {
    ArrowUp: 1, ArrowDown: 1, ArrowLeft: 1, ArrowRight: 1,
    PageUp: 1, PageDown: 1, Home: 1, End: 1
  };
  function note() {
    var r = window.fushiReader;
    if (r && r._isContinuousShell && r._isContinuousShell() && r.noteUserScroll) {
      r.noteUserScroll();
    }
  }
  var opts = {capture: true, passive: true};
  document.addEventListener('wheel', note, opts);
  document.addEventListener('touchmove', note, opts);
  document.addEventListener('pointerdown', function(e) {
    if (e.target === document.documentElement) note();
  }, opts);
  document.addEventListener('keydown', function(e) {
    if (SCROLL_KEYS[e.key]) note();
  }, opts);
})();
// 反馈 R7k887yaJI ③：章节无缝衔接（只在 C.seamlessChapters === true 时安装，见
// reader_seamless_chapters_script.dart）。必须在 boot 之前装：初次恢复可能同步完成，
// 装饰过的 notifyRestoreComplete 要在那之前就位。
$kSeamlessChaptersInstallJs
$_sharedInitBoot
};
</script>''';
  }

  // BUG-1140 第二阶段①：VN 侧那份手写转义的 `_jsStringLiteral` 已随「shell 不再插值」
  // 一并删除（VN shell 不再从 Dart 造 JS 字符串字面量）。本实现仍供
  // highlightSasayakiCue / scrollToSearchMatch 这类**调用式**注入使用，
  // 输出字节形式由 test/reader/reader_pagination_scripts_test.dart 钉死。
  static String _jsStringLiteral(String value) {
    return jsonEncode(value);
  }
}
