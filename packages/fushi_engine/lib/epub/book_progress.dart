/// 全书进度的唯一算法：书架进度条与媒体服务器进度换算共用。
library;

/// 书架阅读进度（position / duration，字符为单位）。TODO-1346：书架进度条以前只按
/// `sectionIndex` 累加「之前各章字数」、完全忽略当前章内的 `charOffset`，读到某章开头
/// （charOffset 再大也不计）时书架显示极低%，让用户以为「进度没了」。
///
/// - `sectionChars`：每章字数（来自 `epubBooks.chaptersJson[i].characters`，缺则 0）。
/// - `charOffset` 与 `characters` **同单位**（都是字符计数；已核实每条真实进度
///   `charOffset ≤ 当前章 characters`）。`-1` 是「仅章节、章内偏移未知」哨兵 → 当 0。
///
/// 计算：
/// - 有每章字数（全书字数>0）：`position = Σ前面各章字数 + 章内偏移`，
///   `duration = 全书字数`；position clamp 到 [0, 全书字数]（防 >100%）。
///   章内偏移优先用精确 `charOffset`（与章字数同单位）；`charOffset < 0`
///   （听书 cue 派生位置无精确偏移的哨兵，见 `ReaderPositions.charOffset` 注释）
///   时回退到归一化 `normCharOffset` 分数——`intra = normCharOffset/10000 × 本章字数`，
///   与阅读器 restore 的回退口径一致（BUG-728：书架旧实现漏了这条回退，听书进度
///   停在章边界甚至显 0%）。
/// - 老书无 `characters`（全书字数=0）但有章结构：回退章级 `sectionIndex / 章数`，
///   避免恒显 0%。
/// - 完全无章结构：`(0, 1)`（0%，不崩）。
({int position, int duration}) computeBookProgress({
  required List<int> sectionChars,
  required int? sectionIndex,
  required int charOffset,
  int normCharOffset = 0,
}) {
  final int totalChars = sectionChars.fold<int>(0, (int a, int b) => a + b);
  final int chapterCount = sectionChars.length;
  if (totalChars > 0) {
    if (sectionIndex == null || chapterCount == 0) {
      return (position: 0, duration: totalChars);
    }
    final int clampedSection = sectionIndex.clamp(0, chapterCount - 1);
    int charsRead = 0;
    for (int i = 0; i < clampedSection; i++) {
      charsRead += sectionChars[i];
    }
    final int sectionSize = sectionChars[clampedSection];
    // 精确偏移（charOffset >= 0）直接用；否则回退归一化分数（0-10000）还原听书
    // 时的章内进度。normCharOffset 也 clamp 到 [0,10000] 防脏数据越界。
    //
    // 分数满 10000 = 阅读器确认到了章末（`fushiProgressDetails` 的 atEnd 钳位），此时
    // charOffset 仍是末屏**首字**：照它算，短篇读完只到「全书减一屏」，会被当成没读完。
    final int intra = normCharOffset >= 10000
        ? sectionSize
        : charOffset >= 0
        ? charOffset.clamp(0, sectionSize)
        : (normCharOffset.clamp(0, 10000) * sectionSize / 10000).round();
    return (
      position: (charsRead + intra).clamp(0, totalChars),
      duration: totalChars,
    );
  }
  if (chapterCount > 0 && sectionIndex != null) {
    return (
      position: sectionIndex.clamp(0, chapterCount),
      duration: chapterCount,
    );
  }
  return (position: 0, duration: 1);
}
