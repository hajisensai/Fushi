/// 有声书 cue 表上的纯查找：按播放位置定句、上一句 / 下一句 / 重播的目标、悬浮字幕的
/// 显示句、整书下标、cue 身份判等。播放协调状态机（[AudiobookPlaybackCoordinator]）与
/// 播放控制器共用这一份，都是 O(log n) 或一次线性扫描的轻计算，留在 Dart：它们每次只
/// 读控制器手里已有的 cue 表，不持有状态，搬进 Rust 反而要逐 tick 跨 FFI 传整张表。
///
/// 约定：「章 cue 表」按播放顺序（audioFileIndex，再文件内 startMs）排好。startMs 是
/// 文件内相对值，多文件书整表不单调，所以按位置的二分只在当前文件那一段里做
/// （[AudiobookCueIndex.fileCueSpan]）。
library;

import 'audiobook_model.dart';
import '../matching/subtitle_rematch_codec.dart';
import '../parsers/json_alignment_parser.dart';

abstract final class AudiobookCueIndex {
  /// 两条 cue 是否是同一句：先比对象，再比数据库 id，再比全部定位字段，最后比
  /// textFragmentId。章节重载会换一份新对象的 cue 列表，所以不能只比引用。
  static bool isSameCue(AudioCue a, AudioCue b) {
    if (identical(a, b)) return true;
    final int? aId = a.id;
    final int? bId = b.id;
    if (aId != null && bId != null) return aId == bId;
    if (a.bookKey == b.bookKey &&
        a.chapterHref == b.chapterHref &&
        a.sentenceIndex == b.sentenceIndex &&
        a.audioFileIndex == b.audioFileIndex &&
        a.startMs == b.startMs &&
        a.endMs == b.endMs) {
      return true;
    }
    return a.textFragmentId.isNotEmpty && a.textFragmentId == b.textFragmentId;
  }

  /// 播放顺序比较：(文件下标, 文件内起点)。只按 startMs 排会把多文件书各文件的 cue
  /// 交错在一起；每句一个文件的 TTS 朗读里 startMs 全是 0。
  static int comparePlaybackOrder(AudioCue a, AudioCue b) {
    final int byFile = a.audioFileIndex.compareTo(b.audioFileIndex);
    if (byFile != 0) return byFile;
    return a.startMs.compareTo(b.startMs);
  }

  /// [cues] 按播放顺序排好时，文件 [audioFileIndex] 的 cue 是连续的一段
  /// `[start, end)`；该文件没有 cue 时 `start == end` = 它在表里的插入点。
  static ({int start, int end}) fileCueSpan(
    List<AudioCue> cues,
    int audioFileIndex,
  ) {
    int lowerBound(bool Function(AudioCue cue) before) {
      int lo = 0;
      int hi = cues.length;
      while (lo < hi) {
        final int mid = (lo + hi) >>> 1;
        if (before(cues[mid])) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return lo;
    }

    return (
      start: lowerBound((AudioCue c) => c.audioFileIndex < audioFileIndex),
      end: lowerBound((AudioCue c) => c.audioFileIndex <= audioFileIndex),
    );
  }

  /// [cues] 里属于文件 [audioFileIndex] 的那一段（保持原顺序）。
  static List<AudioCue> cuesOfFile(List<AudioCue> cues, int audioFileIndex) =>
      cues
          .where((AudioCue cue) => cue.audioFileIndex == audioFileIndex)
          .toList();

  /// 文件 [audioFileIndex] 那一段里「此刻在播」的那条的全表下标：起点不晚于
  /// [positionMs] 的最后一条——命中句区间时就是那一句，落在句间静音里是刚播完的那句
  /// （与位置 tick 的「gap 保持上一句」、歌词层 [allBookIndexAt] 同一口径）。该文件里
  /// 还没有任何一句开始（早于首句 / 该文件没有 cue）为 -1。
  static int startedCueIndexInFile({
    required List<AudioCue> cues,
    required int audioFileIndex,
    required int positionMs,
  }) {
    final ({int start, int end}) span = fileCueSpan(cues, audioFileIndex);
    int lo = span.start;
    int hi = span.end;
    while (lo < hi) {
      final int mid = (lo + hi) >>> 1;
      if (cues[mid].startMs <= positionMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo > span.start ? lo - 1 : -1;
  }

  /// 没有当前 cue 时，「播放器停在文件 [audioFileIndex] 的 [positionMs]」对应的全表
  /// 下标：该文件里已开始的最后一句（句间静音里是刚播完的那句）；该文件里还没有句子
  /// 开始时返回该文件那一段的起点（夹到表内）。
  ///
  /// 反馈 Y7g59hUCPn：旧实现只认句区间命中，落在句间静音就退到「该文件首句」——单文件
  /// m4b 的「该文件首句」就是全书第一句，按「重播本句」被拽回书首。
  static int cueIndexAtFilePosition({
    required List<AudioCue> cues,
    required int audioFileIndex,
    required int positionMs,
  }) {
    if (cues.isEmpty) return -1;
    final int started = startedCueIndexInFile(
      cues: cues,
      audioFileIndex: audioFileIndex,
      positionMs: positionMs,
    );
    if (started >= 0) return started;
    final ({int start, int end}) span = fileCueSpan(cues, audioFileIndex);
    return span.start < cues.length ? span.start : cues.length - 1;
  }

  /// 「下一句」的目标下标；null = 已在章尾（触发跨章边界跳句）。
  static int? nextCueIndex({
    required List<AudioCue> cues,
    required int currentCueIndex,
    required int positionMs,
    int audioFileIndex = 0,
  }) {
    if (cues.isEmpty) return null;
    final int idx = currentCueIndex;
    if (idx < 0 || idx >= cues.length) {
      // 没有当前 cue：按位置取当前文件里已开始的最后一句（句间静音里是刚播完的
      // 那句），下一句是它的后一条（反馈 Y7g59hUCPn）。
      final int started = startedCueIndexInFile(
        cues: cues,
        audioFileIndex: audioFileIndex,
        positionMs: positionMs,
      );
      if (started < 0) {
        // 当前文件里还没有句子开始：下一句就是该文件首句；该文件之后已没有 cue
        // 时是章边界。
        final ({int start, int end}) span = fileCueSpan(cues, audioFileIndex);
        return span.start < cues.length ? span.start : null;
      }
      return started + 1 >= cues.length ? null : started + 1;
    }
    if (idx + 1 >= cues.length) return null;
    return idx + 1;
  }

  /// 「上一句」的目标下标（与 [nextCueIndex] 对称），对齐上游 Sasayaki `prevCue()`：
  ///  - 已定位到当前 cue：取它的前一条；已在首句返回 null（= 触发跨章边界）。
  ///  - 未定位到 cue（gap / 开头）：在**当前文件**那一段里按位置二分，取「最近一条
  ///    起点早于当前位置」的 cue；早于该文件全部 cue 时取上一个文件的末句，已是全章
  ///    首个文件时回到首句（索引 0）。
  ///
  /// 始终跳立即邻居，不做「播进本句一段时间先回句首」（BUG-3791）。gap 回退刻意不等同
  /// [JsonAlignmentParser.findCueIndex]（后者在 gap 内返回 -1）。
  static int? prevCueIndex({
    required List<AudioCue> cues,
    required int currentCueIndex,
    required AudioCue? currentCue,
    required int positionMs,
    int audioFileIndex = 0,
  }) {
    if (cues.isEmpty) return null;
    if (currentCue != null) {
      final int curIdx = currentCueIndex >= 0
          ? currentCueIndex
          : cues.indexWhere(
              (AudioCue c) => c.textFragmentId == currentCue.textFragmentId,
            );
      if (curIdx > 0) return curIdx - 1;
      if (curIdx == 0) return null; // 已在首句 → 跨章边界
      // curIdx == -1（未按 fragmentId 命中）：落到下面按位置查找。
    }
    final ({int start, int end}) span = fileCueSpan(cues, audioFileIndex);
    int lo = span.start;
    int hi = span.end;
    while (lo < hi) {
      final int mid = (lo + hi) >>> 1;
      if (cues[mid].startMs < positionMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == 0) return 0;
    return (lo - 1).clamp(0, cues.length - 1);
  }

  /// 「重播当前句」的目标：高亮的那句（句间静音里是刚听完的那句）；还没定位到任何句
  /// 时按位置解析，与 [cueIndexAtFilePosition] 同一起点。-1 = 没有 cue。
  static int replayCueIndex({
    required List<AudioCue> cues,
    required int currentCueIndex,
    required int positionMs,
    int audioFileIndex = 0,
  }) {
    if (cues.isEmpty) return -1;
    if (currentCueIndex >= 0 && currentCueIndex < cues.length) {
      return currentCueIndex;
    }
    return cueIndexAtFilePosition(
      cues: cues,
      audioFileIndex: audioFileIndex,
      positionMs: positionMs,
    );
  }

  /// 悬浮字幕 / 媒体通知副标题 / 书架迷你条的「显示句」（TODO-1065, BUG-509）。[cues]
  /// 须同属当前音频文件且按 startMs 升序；[effectiveMs] 已减音画延迟。
  ///  - 命中某条 cue 区间 → 该 cue；
  ///  - 早于首句 → 首句；句间 gap → 下一条 startMs 严格大于当前位置的 cue；
  ///  - 晚于末句 → 末句。空表返回 null。
  static AudioCue? displayCueFor({
    required List<AudioCue> cues,
    required int effectiveMs,
  }) {
    if (cues.isEmpty) return null;
    final int idx = JsonAlignmentParser.findCueIndex(
      cues: cues,
      positionMs: effectiveMs,
    );
    if (idx >= 0) return cues[idx];
    for (final AudioCue cue in cues) {
      if (cue.startMs > effectiveMs) return cue;
    }
    return cues.last;
  }

  /// 整书 cue 里「此刻在播」的那条的下标：命中区间的那条；落在句间静音里取最近一条
  /// 已开始的（保持上一句，不闪）；本文件里还没有任何一句开始为 -1。
  static int allBookIndexAt({
    required List<AudioCue> cues,
    required int audioFileIndex,
    required int effectiveMs,
  }) {
    int best = -1;
    int bestStart = -1;
    for (int i = 0; i < cues.length; i++) {
      final AudioCue cue = cues[i];
      if (cue.audioFileIndex != audioFileIndex) continue;
      final int start = cue.startMs;
      if (start <= effectiveMs && cue.endMs > effectiveMs) return i;
      if (start <= effectiveMs && start > bestStart) {
        best = i;
        bestStart = start;
      }
    }
    return best;
  }

  /// [currentCue] 在整书列表里的下标（按身份），-1 = 不在。
  static int allBookCueIndex({
    required List<AudioCue> allBookCues,
    required AudioCue currentCue,
  }) {
    for (int i = 0; i < allBookCues.length; i++) {
      if (isSameCue(allBookCues[i], currentCue)) return i;
    }
    return -1;
  }

  /// 正在播的 [cue] 没匹配上正文（textFragmentId 解不出 section）时，文字该不该离开
  /// 当前章 [currentSec]、去哪一章。返回目标章 index，`-1` = 保位。
  ///
  /// 判据只看**播放顺序**上的邻居（[playbackOrderedCues] 须按播放顺序排好）：
  ///   * 往前找最近一条匹配 cue `p`：不存在、或 `p` 不属于当前章 → 保位。
  ///   * 往后找最近一条匹配 cue `n`：`n` 仍属于当前章 → 保位（只是章中间一句没
  ///     匹配上）；`n` 属于更早的章（乱序数据）→ 保位不猜。
  ///   * 否则本章最后一句已播完 → 返回 `currentSec + 1`（下一章）。
  ///
  /// 选「下一章」而不是「`n` 所在章」：中间若有整章没匹配上（图片章 / 后记），音频此刻
  /// 读的是它，文字跟到它才同步。SRT / SMIL 等全书都解不出 section 的 cue 集合：`p`
  /// 恒不存在 → 恒保位。
  static int unmatchedCueCrossChapterTarget({
    required List<AudioCue> playbackOrderedCues,
    required AudioCue cue,
    required int currentSec,
  }) {
    if (currentSec < 0) return -1;
    final int idx = playbackOrderedCues.indexOf(cue);
    if (idx < 0) return -1;
    int? sectionOf(AudioCue c) =>
        SubtitleRematchCodec.tryDecode(c.textFragmentId)?.sectionIndex;
    int? prevSec;
    for (int i = idx - 1; i >= 0; i--) {
      prevSec = sectionOf(playbackOrderedCues[i]);
      if (prevSec != null) break;
    }
    if (prevSec == null || prevSec != currentSec) return -1;
    for (int i = idx + 1; i < playbackOrderedCues.length; i++) {
      final int? nextSec = sectionOf(playbackOrderedCues[i]);
      if (nextSec == null) continue;
      if (nextSec <= currentSec) return -1;
      break;
    }
    return currentSec + 1;
  }

  /// cue 时基（文件内毫秒）→ 音频时基：cue 在音频里真实出现于 `cueMs + delayMs`
  /// （下界 0），与 tick 侧 `effectiveMs = pos - delayMs` 互为逆变换。
  static int cueMsToAudioMs({required int cueMs, required int delayMs}) =>
      (cueMs + delayMs).clamp(0, 1 << 30);

  /// cue 起点在音频里的文件内毫秒；[audioFileIndex] 越界（对齐数据坏了）为 null——
  /// 调用方必须 fail closed，不能退回 0 让「点句播放」跳到书首。
  static int? positionMsForCue({
    required int audioFileIndex,
    required int startMs,
    required int audioFileCount,
    int delayMs = 0,
  }) {
    if (audioFileIndex < 0 || audioFileIndex >= audioFileCount) return null;
    return cueMsToAudioMs(cueMs: startMs, delayMs: delayMs);
  }
}
