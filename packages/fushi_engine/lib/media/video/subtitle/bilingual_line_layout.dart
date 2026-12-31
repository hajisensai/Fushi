/// 双语字幕「每句两行」的版式识别与逐句分界（纯函数，拍板 3g6YdW5W91-rest 第 3 项）。
///
/// 与 `bilingual_subtitle_split.dart` 的分工：那边只挑日语行、另存一份新文件；这里认出
/// 上行是哪种文字、下行是哪种文字，给播放时按上下行拆主副用，任意两种文字都认。
library;

import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart';

/// 一行字幕的文字种类。只有汉字、没有假名的行一律算 [chinese]（纯汉字的日语句由
/// 版式兜底，见 [bilingualLineBoundary]）。
enum SubtitleLineScript {
  japanese,
  chinese,
  korean,
  devanagari,
  latin,
  neutral,
}

SubtitleLineScript classifySubtitleLine(String line) {
  bool han = false;
  bool hangul = false;
  bool devanagari = false;
  bool latin = false;
  for (final int rune in line.runes) {
    if (isSubtitleKanaRune(rune)) return SubtitleLineScript.japanese;
    if (isSubtitleHanRune(rune)) {
      han = true;
    } else if (rune >= 0xAC00 && rune <= 0xD7A3) {
      hangul = true;
    } else if (isSubtitleDevanagariRune(rune)) {
      devanagari = true;
    } else if ((rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A) ||
        (rune >= 0xC0 && rune <= 0x24F && rune != 0xD7 && rune != 0xF7)) {
      latin = true;
    }
  }
  if (hangul) return SubtitleLineScript.korean;
  if (devanagari) return SubtitleLineScript.devanagari;
  if (han) return SubtitleLineScript.chinese;
  return latin ? SubtitleLineScript.latin : SubtitleLineScript.neutral;
}

/// 全片版式：上行、下行各是什么文字。
class BilingualLineLayout {
  const BilingualLineLayout({required this.top, required this.bottom});

  final SubtitleLineScript top;
  final SubtitleLineScript bottom;

  @override
  bool operator ==(Object other) =>
      other is BilingualLineLayout &&
      other.top == top &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(top, bottom);

  @override
  String toString() => 'BilingualLineLayout(${top.name}/${bottom.name})';
}

/// 认定「这份字幕每句两种文字」至少要有这么多句给出同一个版式。
const int kBilingualLayoutMinCues = 3;

/// 从逐句的各行（[cues]，每项是同屏的一句，从上到下）认出版式；不是双语 → null。
///
/// 要同时满足：同一种「上 X 下 Y」至少 [kBilingualLayoutMinCues] 句、占有字句子的五分之一
/// 以上（与正文语言检测的双语门槛一致）、且是反过来那种版式的两倍以上。日语里零星的
/// 「英文歌名 + 换行 + 日文」「两行日语」都够不到。
BilingualLineLayout? detectBilingualLineLayout(Iterable<List<String>> cues) {
  final Map<BilingualLineLayout, int> votes = <BilingualLineLayout, int>{};
  int content = 0;
  for (final List<String> lines in cues) {
    final List<SubtitleLineScript> scripts = <SubtitleLineScript>[
      for (final String line in lines) classifySubtitleLine(line),
    ];
    if (scripts.every((SubtitleLineScript s) => s == _neutral)) continue;
    content++;
    if (scripts.length < 2) continue;
    final SubtitleLineScript top = scripts.first;
    final SubtitleLineScript bottom = scripts.last;
    if (top == bottom || top == _neutral || bottom == _neutral) continue;
    final BilingualLineLayout layout = BilingualLineLayout(
      top: top,
      bottom: bottom,
    );
    votes[layout] = (votes[layout] ?? 0) + 1;
  }
  BilingualLineLayout? best;
  int bestVotes = 0;
  votes.forEach((BilingualLineLayout layout, int n) {
    if (n > bestVotes) {
      best = layout;
      bestVotes = n;
    }
  });
  final BilingualLineLayout? layout = best;
  if (layout == null || bestVotes < kBilingualLayoutMinCues) return null;
  if (bestVotes * 5 < content) return null;
  final int reversed =
      votes[BilingualLineLayout(top: layout.bottom, bottom: layout.top)] ?? 0;
  return bestVotes >= reversed * 2 ? layout : null;
}

const SubtitleLineScript _neutral = SubtitleLineScript.neutral;

/// 一句的 [scripts]（从上到下）里，上半与下半的分界：返回 k，`[0, k)` 归上、`[k, n)`
/// 归下；这一句不是两种文字（单行、或几行都是同一种）→ null，整句归主字幕。
///
/// 按版式 [layout] 找对得上的行最多的那个 k，并列时取最靠中间的。纯汉字句是例外：日语
/// 「了解」这类句子也没有假名，版式里有中文时，几行全是汉字仍从中间分开。
int? bilingualLineBoundary(
  List<SubtitleLineScript> scripts,
  BilingualLineLayout layout,
) {
  final int n = scripts.length;
  if (n < 2) return null;
  final Set<SubtitleLineScript> kinds = scripts.toSet()..remove(_neutral);
  final bool hanOnly =
      kinds.length == 1 &&
      kinds.single == SubtitleLineScript.chinese &&
      (layout.top == SubtitleLineScript.chinese ||
          layout.bottom == SubtitleLineScript.chinese);
  if (kinds.length < 2 && !hanOnly) return null;
  int best = 1;
  int bestScore = -1;
  for (int k = 1; k < n; k++) {
    int score = 0;
    for (int i = 0; i < n; i++) {
      if (scripts[i] == (i < k ? layout.top : layout.bottom)) score++;
    }
    final bool closer = (2 * k - n).abs() < (2 * best - n).abs();
    if (score > bestScore || (score == bestScore && closer)) {
      best = k;
      bestScore = score;
    }
  }
  // 没有一行落在版式对应的那一侧（日语句里夹一行英文）：不是上下对照。
  return bestScore > 0 ? best : null;
}
