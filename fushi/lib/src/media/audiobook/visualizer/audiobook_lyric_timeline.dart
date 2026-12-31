/// 有声书全屏歌词动画的数据侧（纯逻辑，可单测）：把一段有声书 cue 换成全屏歌词动画宿主吃的
/// [LyricTimeline]，并给每句认说话人（群唱样式按说话人分左右气泡、标名字）。
///
/// - **窗口**：一次只取当前句所在章的连续一段（整本几千句全量排版没有意义，聊天流也是按章
///   重新开始才自然）；超长的章按 [kAudiobookVisualizerMaxLines] 切块。
/// - **时间**：行时间以窗口首句为 0（宿主的 `offsetMs` 补回全书位置），气泡上的时间戳就是
///   章内时间，不会显示成「732:05」。
/// - **逐字时间**：cue 带逐 token 时间（[AudioCue.tokenTiming]：语音识别对齐过的，或合成时存下
///   的）就按它给每个字定时间；没有、或对不上原文的句子整句一段，由样式按字数估。
/// - **说话人**：只用现成的选角表（多角色配音时标好的 [TtsCast]），按正文区间认；没有选角的
///   句子只按引号分「台词 / 旁白」两类，不猜是谁说的。没对上正文的字幕（报幕、加词、漏配的对白）
///   按字幕自己认（[TtsCast.cueLines]）。
/// - **表情**：选角表里那句标注的情绪对应到角色的表情图（[BookMood.ofEmotion]），与说话人取自
///   同一行。
/// - **插画**：书中插画在播放走到它的位置时出现，与歌词页的插图卡同一把尺（[LyricsBookPosition]）。
library;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart' show castJointMembers;
import 'package:fushi_engine/tts/cast/cast_line_kind.dart' show CastEmotion;
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_illustrations.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart'
    show BookMood;
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart'
    show LyricVisualizerIllustration;
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_runtime.dart'
    show lyricVisualizerIsCjk;

/// 一个窗口最多装几句。
const int kAudiobookVisualizerMaxLines = 1000;

/// 一段没闭合的引号最多延续几句：正文漏了闭引号时，别让后面整章都算成台词。
const int kAudiobookQuoteMaxCues = 12;

/// 当前句所在的窗口：整书 cue 下标 `[start, end)`。
///
/// [chapterOf] 给出某句的章（认不出为 null）。认不出章的句子跟着相邻的句子走，不单独成段。
({int start, int end}) audiobookVisualizerWindow({
  required int count,
  required int current,
  required int? Function(int index) chapterOf,
  int maxLines = kAudiobookVisualizerMaxLines,
}) {
  if (count <= 0) return (start: 0, end: 0);
  final int at = current.clamp(0, count - 1);
  int? chapter;
  for (int i = at; i >= 0 && chapter == null; i--) {
    chapter = chapterOf(i);
  }
  for (int i = at + 1; i < count && chapter == null; i++) {
    chapter = chapterOf(i);
  }
  bool same(int i) {
    final int? c = chapterOf(i);
    return c == null || c == chapter;
  }

  int start = at;
  while (start > 0 && same(start - 1)) {
    start--;
  }
  // 段首认不出章的句子归上一章（全书开头除外），否则同一句会同时属于两个窗口。
  while (start > 0 && start < at && chapterOf(start) == null) {
    start++;
  }
  int end = at + 1;
  while (end < count && same(end)) {
    end++;
  }
  if (end - start > maxLines) {
    final int block = (at - start) ~/ maxLines;
    start += block * maxLines;
    if (start + maxLines < end) end = start + maxLines;
  }
  return (start: start, end: end);
}

/// 逐句判断「台词 / 旁白」：[texts] 是带标点的正文原文，按播放顺序。引号可以跨句
/// （「……。……」被切成两句），引号里的字过半算台词。
List<bool> audiobookDialogueFlags(List<String> texts) {
  const Map<String, String> pairs = <String, String>{
    '「': '」',
    '『': '』',
    '“': '”',
    '«': '»',
  };
  final List<bool> out = <bool>[];
  final List<String> open = <String>[];
  int carried = 0;
  for (final String text in texts) {
    if (open.isNotEmpty && carried >= kAudiobookQuoteMaxCues) open.clear();
    if (open.isEmpty) carried = 0;
    int inside = 0;
    int total = 0;
    for (final int rune in text.runes) {
      final String c = String.fromCharCode(rune);
      final String? close = pairs[c];
      if (close != null) {
        open.add(close);
        continue;
      }
      if (open.isNotEmpty && c == open.last) {
        open.removeLast();
        continue;
      }
      if (c.trim().isEmpty) continue;
      total++;
      if (open.isNotEmpty) inside++;
    }
    carried = open.isEmpty ? 0 : carried + 1;
    out.add(inside * 2 > total);
  }
  return out;
}

/// 选角表里的一行：从正文哪里开始、谁说的、标注的情绪（没标注为 null）。
typedef _SpeakerRow = ({int start, String speaker, CastEmotion? emotion});

/// 选角表按章排好序的索引：由一句 cue 的正文区间反查是谁说的、什么情绪。
class AudiobookSpeakerIndex {
  AudiobookSpeakerIndex._(
    this._sections,
    this._annotated,
    this._leads,
    this._cueLines,
    this.speakers,
    this.jointMembers,
  );

  factory AudiobookSpeakerIndex.of(TtsCast cast) {
    final Map<int, List<_SpeakerRow>> sections = <int, List<_SpeakerRow>>{};
    final Map<String, int> counts = <String, int>{};
    void count(TtsCastLine line) {
      if (line.speaker == kTtsNarrator || line.speaker == kTtsUnknown) return;
      counts[line.speaker] = (counts[line.speaker] ?? 0) + 1;
    }

    cast.cueLines.values.forEach(count);
    cast.lines.forEach((String key, TtsCastLine line) {
      final int colon = key.indexOf(':');
      final int? section = colon <= 0
          ? null
          : int.tryParse(key.substring(0, colon));
      final int? start = int.tryParse(key.substring(colon + 1));
      if (section == null || start == null) return;
      (sections[section] ??= <_SpeakerRow>[]).add((
        start: start,
        speaker: line.speaker,
        emotion: line.emotion,
      ));
      count(line);
    });
    for (final List<_SpeakerRow> rows in sections.values) {
      rows.sort((a, b) => a.start.compareTo(b.start));
    }
    final List<String> ranked = counts.keys.toList()
      ..sort((String a, String b) {
        final int byCount = counts[b]!.compareTo(counts[a]!);
        return byCount != 0 ? byCount : a.compareTo(b);
      });
    final Set<String> known = counts.keys.toSet();
    final Map<String, List<String>> joint = <String, List<String>>{};
    for (final String name in ranked.toList()) {
      final List<String> members = castJointMembers(
        name,
        cast.roster,
        speakers: known,
      );
      if (members.isEmpty) continue;
      joint[name] = members;
      // 只在合声里开过口的人也要有编号，头像按编号取。
      for (final String member in members) {
        if (!ranked.contains(member)) ranked.add(member);
      }
    }
    return AudiobookSpeakerIndex._(
      sections,
      Set<int>.of(cast.annotatedSections),
      <int, List<String>>{
        for (final int section in <int>{...sections.keys, ...cast.leads.keys})
          section: cast.leadsOf(section),
      },
      Map<String, TtsCastLine>.of(cast.cueLines),
      ranked,
      joint,
    );
  }

  final Map<int, List<_SpeakerRow>> _sections;
  final Set<int> _annotated;
  final Map<int, List<String>> _leads;
  final Map<String, TtsCastLine> _cueLines;

  /// [section] 这一章的主角（[TtsCast.leadsOf]，制作页里定；没有为空）。
  List<String> leadsOf(int section) => _leads[section] ?? const <String>[];

  /// 全书有名字的角色，按台词数从多到少（同数按名字，顺序稳定）；只在合声里开过口的人排在最后。
  final List<String> speakers;

  /// 合声的角色名 → 里面的每个人（都在 [speakers] 里，见 [castJointMembers]）。
  final Map<String, List<String>> jointMembers;

  /// 按字幕自己认：[cue] 没对上正文（或正文那里没标过）时用；没定过为 null。
  ({String speaker, CastEmotion? emotion})? cueLineFor(AudioCue cue) =>
      switch (_cueLines[ttsCueKey(cue.audioFileIndex, cue.startMs, cue.text)]) {
        final TtsCastLine line => (
          speaker: line.speaker,
          emotion: line.emotion,
        ),
        null => null,
      };

  /// 正文 `[start, end)`（归一化坐标）这句是谁说的；选角表说不上来为 null。
  ///
  /// 标注过的章每句都有行，一行管到下一行开头：取重叠最多的那行（有声书按音频切的句子
  /// 和选角按标点切的句子对不齐）。没标注过的章只有用户零星手改的行，行尾在哪不知道，只认
  /// 起点正好相同的。
  String? speakerFor(int section, int start, int end) =>
      lineFor(section, start, end)?.speaker;

  /// 同 [speakerFor]，连同情绪：那位说话人在这个区间里重叠最多的那一行标注的。
  ({String speaker, CastEmotion? emotion})? lineFor(
    int section,
    int start,
    int end,
  ) {
    final List<_SpeakerRow>? rows = _sections[section];
    if (rows == null || rows.isEmpty) return null;
    int lo = 0;
    int hi = rows.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (rows[mid].start <= start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final int first = lo - 1;
    if (!_annotated.contains(section)) {
      return first >= 0 && rows[first].start == start
          ? (speaker: rows[first].speaker, emotion: rows[first].emotion)
          : null;
    }
    final Map<String, int> overlap = <String, int>{};
    final Map<String, ({int length, CastEmotion? emotion})> longest =
        <String, ({int length, CastEmotion? emotion})>{};
    String? best;
    for (int i = first < 0 ? 0 : first; i < rows.length; i++) {
      if (rows[i].start >= end) break;
      final int from = rows[i].start > start ? rows[i].start : start;
      final int rowEnd = i + 1 < rows.length ? rows[i + 1].start : end;
      final int to = rowEnd < end ? rowEnd : end;
      if (to <= from) continue;
      final String who = rows[i].speaker;
      final int sum = overlap[who] = (overlap[who] ?? 0) + to - from;
      if (best == null || sum > overlap[best]!) best = who;
      if (to - from > (longest[who]?.length ?? 0)) {
        longest[who] = (length: to - from, emotion: rows[i].emotion);
      }
    }
    return best == null
        ? null
        : (speaker: best, emotion: longest[best]!.emotion);
  }
}

/// 一个窗口的动画输入。
@immutable
class AudiobookLyricTimeline {
  const AudiobookLyricTimeline({
    required this.timeline,
    required this.start,
    required this.end,
    required this.baseMs,
    required this.leadAgents,
    required this.cueIndices,
    this.agentMembers = const <int, List<int>>{},
    this.lineMoods = const <int, BookMood?>{},
    this.illustrations = const <LyricVisualizerIllustration>[],
  });

  final LyricTimeline timeline;

  /// 整书 cue 下标窗口 `[start, end)`。
  final int start;
  final int end;

  /// 行时间 0 对应的全书位置（毫秒）。
  final int baseMs;

  /// 这一段右侧的「我」（[LyricTimeline.agents] 下标），可以不止一位。
  final Set<int> leadAgents;

  /// 合声的说话人 → 里面的每个人（都是 [LyricTimeline.agents] 下标）。
  final Map<int, List<int>> agentMembers;

  /// 选角表标注过情绪的行（[timeline] 行下标）→ 表情；值为 null = 标注的情绪没有对应的表情。
  final Map<int, BookMood?> lineMoods;

  /// [timeline] 第 i 行对应的整书 cue 下标（空句不成行，所以不是连续的）。
  final List<int> cueIndices;

  /// 这一段里的书中插画，按时间排；id 是插图表下标。
  final List<LyricVisualizerIllustration> illustrations;

  bool covers(int index) => index >= start && index < end;

  /// 宿主的整首偏移：显示时间 = 全书位置 + 本值。[delayMs] 是有声书音画同步偏移
  /// （cue 时间 = 播放位置 − 偏移）。
  int offsetMs(int delayMs) => -delayMs - baseMs;
}

/// 固定的两位：旁白、认不出是谁的台词。其后是有名字的角色（全书台词数排序，下标全书稳定，
/// 同一个人换章不换头像）。
const int kAudiobookNarratorAgent = 0;
const int kAudiobookDialogueAgent = 1;

/// 说话人名字 → [LyricTimeline.agents] 下标。[named] 是 [AudiobookSpeakerIndex.speakers]。
Map<String, int> audiobookAgentIndex(List<String> named) => <String, int>{
  kTtsNarrator: kAudiobookNarratorAgent,
  kTtsUnknown: kAudiobookDialogueAgent,
  for (int i = 0; i < named.length; i++) named[i]: i + 2,
};

/// 把 [cues] 的 `[start, end)` 换成时间轴。[textOf] 取这句的正文原文（带标点），[globalMsOf]
/// 取它在全书时间轴上的起点，[speakers] 是选角表索引（没有选角为 null）。[illustrations] 是
/// 全书插图表，[positionOf] 取这句的书中位置（认不出为 null）。
AudiobookLyricTimeline buildAudiobookLyricTimeline({
  required List<AudioCue> cues,
  required int start,
  required int end,
  required String Function(AudioCue cue) textOf,
  required int Function(AudioCue cue) globalMsOf,
  AudiobookSpeakerIndex? speakers,
  List<LyricsIllustration> illustrations = const <LyricsIllustration>[],
  LyricsBookPosition? Function(AudioCue cue)? positionOf,
}) {
  final RegExp blank = RegExp(r'\s+');
  final List<String> texts = <String>[
    for (int i = start; i < end; i++)
      textOf(cues[i]).replaceAll(blank, ' ').trim(),
  ];
  final List<List<CueCharTime>?> charTimes =
      cueCharTimesBatch(<CueCharTimingRequest>[
        for (int i = start; i < end; i++)
          (
            text: texts[i - start],
            timing: cues[i].tokenTiming,
            durationMs: cues[i].endMs - cues[i].startMs,
          ),
      ]);
  final List<bool> dialogue = audiobookDialogueFlags(texts);
  final List<String> named = speakers?.speakers ?? const <String>[];
  final Map<String, int> agentOf = audiobookAgentIndex(named);
  final Map<int, List<int>> agentMembers = <int, List<int>>{
    if (speakers != null)
      for (final MapEntry<String, List<String>> e
          in speakers.jointMembers.entries)
        agentOf[e.key]!: <int>[for (final String m in e.value) agentOf[m]!],
  };
  final int baseMs = start < end ? globalMsOf(cues[start]) : 0;
  final Map<int, int> counts = <int, int>{};
  final Set<int> chapterLeads = <int>{};
  final List<LyricLine> lines = <LyricLine>[];
  final List<int> cueIndices = <int>[];
  final Map<int, BookMood?> lineMoods = <int, BookMood?>{};
  for (int i = start; i < end; i++) {
    final String text = texts[i - start];
    if (text.isEmpty) continue;
    final AudioCue cue = cues[i];
    final SubtitleRematchFragment? at = speakers == null
        ? null
        : SubtitleRematchCodec.tryDecode(cue.textFragmentId);
    if (at != null) {
      for (final String name in speakers!.leadsOf(at.sectionIndex)) {
        if (agentOf[name] case final int agent) chapterLeads.add(agent);
      }
    }
    final ({String speaker, CastEmotion? emotion})? cast =
        (at == null
            ? null
            : speakers!.lineFor(
                at.sectionIndex,
                at.normCharStart,
                at.normCharEnd,
              )) ??
        speakers?.cueLineFor(cue);
    if (cast?.emotion case final CastEmotion emotion) {
      lineMoods[lines.length] = BookMood.ofEmotion(emotion, text);
    }
    final String who =
        cast?.speaker ?? (dialogue[i - start] ? kTtsUnknown : kTtsNarrator);
    final int agent = agentOf[who]!;
    for (final int who in agentMembers[agent] ?? <int>[agent]) {
      counts[who] = (counts[who] ?? 0) + 1;
    }
    final int from = globalMsOf(cue) - baseMs;
    final int length = cue.endMs - cue.startMs;
    final int to = from + (length > 0 ? length : 1);
    cueIndices.add(i);
    lines.add(
      LyricLine(
        startMs: from,
        endMs: to,
        agent: agent,
        syllables: switch (charTimes[i - start]) {
          final List<CueCharTime> times => audiobookSyllables(
            text,
            times,
            from,
          ),
          null => <LyricSyllable>[
            LyricSyllable(text: text, startMs: from, endMs: to),
          ],
        },
      ),
    );
  }
  final Set<int> leadAgents = _leadAgents(counts, chapterLeads);
  // 合声里全是主角：这句也在主角那一侧。
  agentMembers.forEach((int agent, List<int> members) {
    if (leadAgents.containsAll(members)) leadAgents.add(agent);
  });
  return AudiobookLyricTimeline(
    start: start,
    end: end,
    baseMs: baseMs,
    leadAgents: leadAgents,
    cueIndices: cueIndices,
    agentMembers: agentMembers,
    lineMoods: lineMoods,
    illustrations: positionOf == null || illustrations.isEmpty
        ? const <LyricVisualizerIllustration>[]
        : <LyricVisualizerIllustration>[
            for (final ({int cue, int item}) m in audiobookIllustrationMarks(
              start: start,
              end: end,
              positionOf: (int i) => positionOf(cues[i]),
              items: illustrations,
            ))
              LyricVisualizerIllustration(
                id: m.item,
                atMs: globalMsOf(cues[m.cue]) - baseMs,
                image: illustrations[m.item].image,
                aspect: illustrations[m.item].aspect ?? 1,
              ),
          ],
    timeline: LyricTimeline(
      format: 'audiobook',
      source: 'audiobook',
      agents: <LyricAgent>[
        const LyricAgent(id: kTtsNarrator, kind: LyricAgentKind.other),
        const LyricAgent(id: kTtsUnknown, kind: LyricAgentKind.other),
        for (final String name in named) LyricAgent(id: name, name: name),
      ],
      lines: lines,
    ),
  );
}

/// 一句的逐字时间 [times]（相对句首，按 UTF-16 码元）→ 音节，行内时间加上句首 [fromMs]。
/// 汉字 / 假名 / 标点一字一个；连写的拉丁词一词一个（样式按音节认词，不能把词拆开）。
List<LyricSyllable> audiobookSyllables(
  String text,
  List<CueCharTime> times,
  int fromMs,
) {
  final RegExp wordChar = RegExp(r"[\p{L}\p{N}\p{M}'’-]", unicode: true);
  final List<LyricSyllable> out = <LyricSyllable>[];
  bool lastInWord = false;
  int at = 0;
  for (final String ch in text.characters) {
    final int startMs = fromMs + times[at].startMs;
    at += ch.length;
    final int endMs = fromMs + times[at - 1].endMs;
    final bool inWord = !lyricVisualizerIsCjk(ch) && wordChar.hasMatch(ch);
    if (inWord && lastInWord) {
      final LyricSyllable word = out.removeLast();
      out.add(word.copyWith(text: word.text + ch, endMs: endMs));
    } else {
      out.add(LyricSyllable(text: ch, startMs: startMs, endMs: endMs));
    }
    lastInWord = inWord;
  }
  return out;
}

/// 窗口 `[start, end)` 里要出现的插画：每张挂在第一句书中位置不早于它的 cue 上（与歌词页
/// 「听到了这张图」同一判据）。夹在两章之间的图归后一章开头。[items] 按书中顺序。
List<({int cue, int item})> audiobookIllustrationMarks({
  required int start,
  required int end,
  required LyricsBookPosition? Function(int index) positionOf,
  required List<LyricsIllustration> items,
}) {
  LyricsBookPosition? before;
  for (int i = start - 1; i >= 0 && before == null; i--) {
    before = positionOf(i);
  }
  int reached = before == null
      ? -1
      : lastReachedLyricsIllustration(items, before);
  final List<({int cue, int item})> out = <({int cue, int item})>[];
  for (int i = start; i < end && reached < items.length - 1; i++) {
    final LyricsBookPosition? at = positionOf(i);
    if (at == null) continue;
    final int next = lastReachedLyricsIllustration(items, at);
    while (reached < next) {
      out.add((cue: i, item: ++reached));
    }
  }
  return out;
}

/// 这一段右侧的「我」：制作页里定的本章主角（要在这一段开过口，可以多位）。都没开口时取这一段
/// 台词最多的角色；一个有名字的都没有时是台词那一侧。
Set<int> _leadAgents(Map<int, int> counts, Set<int> chapterLeads) {
  final Set<int> speaking = chapterLeads.where(counts.containsKey).toSet();
  if (speaking.isNotEmpty) return speaking;
  int lead = kAudiobookDialogueAgent;
  counts.forEach((int agent, int n) {
    if (agent <= kAudiobookDialogueAgent) return;
    if (lead == kAudiobookDialogueAgent ||
        n > counts[lead]! ||
        (n == counts[lead]! && agent < lead)) {
      lead = agent;
    }
  });
  return <int>{lead};
}
