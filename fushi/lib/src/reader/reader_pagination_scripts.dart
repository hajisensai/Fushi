import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter/services.dart';
import 'package:fushi_compute/fushi_compute.dart'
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
  /// （`assets/reader_engine/sentence_audio_relocation.js`，分页 / 连续 / VN 三种 view mode 共用）的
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
        (c >= 0x0900 && c <= 0x0963) ||
        (c >= 0x0966 && c <= 0x096F) ||
        (c >= 0x0971 && c <= 0x097F) ||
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
  // 的值转换同口径。改用 fushi_compute 共享码点原语（`jp_codepoint_fold.dart`）后
  // 与 AudioTextNormalizer 同源；在白名单域（`_jsIsMatchableCodePoint` 为 true
  // 的码点）与 JS 分段平移逐码点等价。运行期 JS 副本（`sentence_audio_relocation.js` 的
  // `HW_KATA_TO_FW` 查表）由 `fushi/test/utils/jp_codepoint_fold_test.dart` 的
  // parity 测试逐项锁定。
  static int _jsFoldCodePoint(int cp) {
    int out = fullwidthAsciiToHalfwidth(cp);
    if (out >= 0x0966 && out <= 0x096F) {
      out -= 0x0936;
    }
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
  /// 不分页的 mode（宿主契约里明确返回 'limit'）与没有正文引擎的文档都是 'limit'，
  /// 调用方回落普通翻页。
  static String curlPreviewInvocation(ReaderNavigationDirection direction) =>
      "window.fushiReader ? window.fushiReader.curlPreview('${direction.jsValue}')"
      " : 'limit'";

  /// 撤销卷页预览，正文回到原页。
  static const String curlRevertInvocation =
      'window.fushiReader && window.fushiReader.curlRevert()';

  static String progressInvocation() =>
      'window.fushiReader && window.fushiReader.calculateProgress()';

  static String stableProgressInvocation() =>
      'window.fushiReader && !window.fushiReader._reanchorPending '
      // 翻页动画回调还没落位 / 拖动跟手中：几何停在旧页或两页之间，返 null 等落定后的
      // 滚动事件补刷（part_page_turn.js 的 pageTurnBusy）。
      '&& !window.fushiReader.pageTurnBusy() '
      '&& window.fushiProgressDetails ? window.fushiProgressDetails() : null';

  /// 正文视口变了：宽、高与四边 chrome 预留一次下发，引擎只重排一次并按阅读锚落回。
  static String updatePageSizeInvocation(
    double width,
    double height, {
    required EdgeInsets chromeInsets,
  }) =>
      'window.fushiReader && window.fushiReader.updatePageSize($width, $height, '
      '${chromeInsets.top}, ${chromeInsets.bottom}, '
      '${chromeInsets.left}, ${chromeInsets.right})';

  /// 即将主动改正文区尺寸（侧板让位）：在旧排版上先采阅读锚，并挡住重排期间的进度回传。
  /// 返回锚字的章内偏移（拿不到为 -1）。必须配对 [endViewportResizeInvocation]。
  static String beginViewportResizeInvocation() =>
      'window.fushiReader ? window.fushiReader.beginViewportResize() : -1';

  /// 尺寸最终没变时放开 [beginViewportResizeInvocation] 的挡板；已被 updatePageSize
  /// 接手时为空操作。
  static String endViewportResizeInvocation() =>
      'window.fushiReader && window.fushiReader.endViewportResize()';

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

  /// 只判 `window.fushiReader` 是否在场（spread / 歌词等没有正文引擎的文档）；方法本身是
  /// 宿主契约（`assets/reader_engine/core.js` 的 `R.INTERFACE`，boot 前逐项核对，jsdom
  /// 测试对三种 mode 各执行一次），不再逐方法 typeof 兜底（BUG-1743 的根因是缺方法时
  /// 静默，现在缺方法在 boot 就失败）。
  static String scrollToSearchMatchInvocation(String query, int hintOffset) =>
      'window.fushiReader '
      '? window.fushiReader.scrollToSearchMatch('
      '${_jsStringLiteral(query)}, $hintOffset) : null';

  static String clearSearchHighlightInvocation() =>
      'window.fushiReader ? window.fushiReader.clearSearchHighlight() : null';

  /// Returns the current page / total pages within the loaded chapter as a JSON
  /// string (`{"currentPage":N,"totalPages":M}`), or the literal `"null"` when
  /// the reader is in a non-paged mode (continuous / VN return null from the
  /// host-contract `pageInfo`) where pages don't apply.
  static String pageInfoInvocation() =>
      'JSON.stringify(window.fushiReader '
      '? window.fushiReader.pageInfo() : null)';

  static String setChromeInsetsInvocation(
    double topPx,
    double bottomPx, [
    double leftPx = 0,
    double rightPx = 0,
    bool preserveDockedPosition = false,
  ]) =>
      'window.fushiReader && window.fushiReader.setChromeInsets('
      '$topPx, $bottomPx, $leftPx, $rightPx'
      '${preserveDockedPosition ? ', true' : ''})';

  /// TODO-693: 连续模式 appUiScale 缩放重锚的第一阶段——在缩放重建那一帧同步采样首个
  /// 可见字符偏移并置 `_reanchorPending`（挡住 reflow 归零 scroll 污染落库）。返回采到
  /// 的字符偏移；-1 = 无可用锚 / 已有重锚在飞 → 调用方跳过提交阶段。
  /// 不原生滚动的 mode（分页 / VN）在宿主契约里明确返回 -1（分页有 snap/lock 保护，
  /// 无需此重锚），调用方因此整体跳过。
  static String beginUiScaleReanchorInvocation() =>
      'window.fushiReader ? window.fushiReader.beginUiScaleReanchor() : -1';

  /// TODO-693: 第二阶段——过渡帧 settle 后把暂存锚滚回视口首边并清 `_reanchorPending`。
  /// 仅当第一阶段成功暂存了有效锚时才生效，否则 no-op（绝不误清别处的重锚旗）。
  /// BUG-2652：恢复完成重锚的第一阶段——锚取恢复自己的精确字符锚（无精确锚时退回
  /// [beginUiScaleReanchorInvocation] 的现场采样），commit 仍是
  /// [commitUiScaleReanchorInvocation]。
  static String beginRestoreReanchorInvocation() =>
      'window.fushiReader ? window.fushiReader.beginRestoreReanchor() : -1';

  static String commitUiScaleReanchorInvocation() =>
      'window.fushiReader ? window.fushiReader.commitUiScaleReanchor() : false';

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
      'if (window.fushiReader) {'
      'return window.fushiReader.beginStyleReanchor(el, css);'
      '}'
      'if (el) el.textContent = css;'
      'return -1;'
      '})()';

  /// TODO-736 B-1：第二阶段——过渡帧 settle 后把暂存锚滚回视口首边并清 `_reanchorPending`。
  /// 仅当第一阶段成功暂存了有效锚时才生效，否则 no-op（绝不误清别处的重锚旗）。
  static String commitStyleReanchorInvocation() =>
      'window.fushiReader ? window.fushiReader.commitStyleReanchor() : false';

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

  /// 阅读器正文的 viewport 声明，唯一真相源。章节 HTML 交付时就带上
  /// [readerViewportMetaTag]（BUG-2639：否则 WKWebView 在 initialize 跑到之前按
  /// 980 CSS px 布局，iPhone 真机上竖排滚动模式停在那个 0.41 倍的布局里），引擎
  /// core 的 `R.initViewport` 再用同一串（`K.viewportContent`）覆盖书自带的 viewport
  /// meta（BUG-1688：缺了它 WKWebView 按默认 980 CSS px 布局）。
  static const String readerViewportContent =
      'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no';

  static const String readerViewportMetaTag =
      '<meta name="viewport" content="$readerViewportContent"/>';

  // BUG-1140 第二阶段①：VN 侧那份手写转义的 `_jsStringLiteral` 已随「shell 不再插值」
  // 一并删除（VN shell 不再从 Dart 造 JS 字符串字面量）。本实现仍供
  // highlightSasayakiCue / scrollToSearchMatch 这类**调用式**注入使用，
  // 输出字节形式由 test/reader/reader_pagination_scripts_test.dart 钉死。
  static String _jsStringLiteral(String value) {
    return jsonEncode(value);
  }
}
