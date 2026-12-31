/// 歌词自动对时：拿这首歌的本机 ASR 转录（音乐库「生成日语字幕」，歌曲档位先做人声分离）当时间
/// 参照。显示的仍是拿到的歌词原文，转录只当时钟。
/// - 纯文本（拍板台 niQk_Ns4OV，Genius 这类来源没有时间轴）：逐行定时间，存成本地 LRC。
/// - 已有时间轴（拍板台 vvXkGg78Ab，网上的时间常常不准）：对得上的行当锚点，其余时刻——没对上的行、
///   和声、行尾、逐字——按两侧锚点连续换算（[musicRetimedLyrics]），原来的结构一样不丢，存成 TTML。
///
/// 结果是 `music_lyrics` 的 `user` 行，原来的歌词留着可换回（`keepReplacedMusicLyrics`）。
///
/// 对齐算法（拖音、和声、重复段）在上游 `fushi-subtitles` 的 `alignLyricsToTranscript`；
/// 本文件只做装配：时间轴 ↔ 上游输入、上游结果 → LRC 原文。存取在 `MusicLyricsService`。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_asr_subtitles/asr_subtitles.dart'
    show
        AlignedLyricsLine,
        LyricsAlignment,
        LyricsLineKind,
        LyricsLineTiming,
        RetimingTranscription,
        SubtitleCue,
        alignLyricsToTranscript;
import 'package:fushi_asr_core/asr_core.dart' show AsrCueTokenTiming;
import 'package:fushi_engine/media/music/lyrics/music_lyrics_sources.dart'
    show MusicLyricsSource;
import 'package:fushi_music/fushi_music.dart';

export 'package:fushi_engine/media/music/lyrics/music_lyrics_sources.dart'
    show
        kMusicLyricsAutoSyncFormat,
        kMusicLyricsAutoSyncTimedFormat,
        musicLyricsFormatIsAutoSynced;

/// 一次自动对时的结局。
enum MusicLyricsAutoSyncStatus {
  /// 对好并存下了（已是这首的手动指定）。
  synced,

  /// 这首还没有生成字幕（ASR 转录）：要先生成。
  needsTranscript,

  /// 转录与歌词对不上（多半不是同一首、没人声或识别全错），没存。
  unreliable,

  /// 没有可对的歌词行（没有字 / 全是段落标记 / 当前就是生成字幕）。
  noLines,

  /// 转录落库后接着跑的对时出错（对齐超限、解析失败等），错误在 [MusicLyricsAutoSyncOutcome.error]。
  failed,
}

/// 一次自动对时的结果（界面据此提示）。
class MusicLyricsAutoSyncOutcome {
  const MusicLyricsAutoSyncOutcome(
    this.status, {
    this.lines = 0,
    this.anchoredLines = 0,
    this.error,
  });

  final MusicLyricsAutoSyncStatus status;

  /// 对好的行数（[MusicLyricsAutoSyncStatus.synced] 时）。
  final int lines;

  /// 其中逐字对上、可信的行数。
  final int anchoredLines;

  /// [MusicLyricsAutoSyncStatus.failed] 时的错误说明。
  final String? error;
}

/// 后台对时（转录完成后才跑）的结果事件。
typedef MusicLyricsAutoSyncEvent = ({
  String trackUid,
  MusicLyricsAutoSyncOutcome outcome,
});

/// 纯函数：时间轴能不能拿来自动对时——有字，且不是生成字幕本身（它就是那个时钟）。
bool musicLyricsCanAutoSync(LyricTimeline? timeline) =>
    timeline != null &&
    timeline.source != MusicLyricsSource.asr &&
    timeline.lines.any((LyricLine l) => l.text.trim().isNotEmpty);

/// 纯函数：拿去和转录对的行（[LyricTimeline.lines] 下标，按唱的顺序）。纯文本全要；有时间轴的只取
/// 领唱行：和声、与前一行同时起的行（双语字幕里另写成一行的译文）不单独占转录的位置，跟着换算。
List<int> musicAutoSyncLeadLines(LyricTimeline timeline) {
  if (!timeline.isSynced) {
    return <int>[for (int i = 0; i < timeline.lines.length; i++) i];
  }
  final List<int> order =
      <int>[
        for (int i = 0; i < timeline.lines.length; i++)
          if (!timeline.lines[i].isBackground &&
              timeline.lines[i].text.trim().isNotEmpty)
            i,
      ]..sort((int a, int b) {
        final int t = timeline.lines[a].startMs - timeline.lines[b].startMs;
        return t != 0 ? t : a - b;
      });
  final List<int> out = <int>[];
  for (final int i in order) {
    if (out.isEmpty ||
        timeline.lines[i].startMs > timeline.lines[out.last].startMs) {
      out.add(i);
    }
  }
  return out;
}

/// 一个时间锚点：原来的时刻 → 该在的时刻。
typedef MusicTimeAnchor = ({int from, int to});

/// 纯函数：锚点之间按比例换算，两端整体平移。[anchors] 两列都严格递增、非空。
int Function(int ms) musicTimeWarp(List<MusicTimeAnchor> anchors) => (int ms) {
  if (ms <= anchors.first.from) {
    return ms + anchors.first.to - anchors.first.from;
  }
  for (int i = 1; i < anchors.length; i++) {
    final MusicTimeAnchor b = anchors[i];
    if (ms > b.from) continue;
    final MusicTimeAnchor a = anchors[i - 1];
    return a.to + ((ms - a.from) * (b.to - a.to) / (b.from - a.from)).round();
  }
  return ms + anchors.last.to - anchors.last.from;
};

/// 纯函数：整条时间轴（行、逐字）过一遍 [warp]。文字、译文、注音、声部都不动。
LyricTimeline musicWarpLyrics(LyricTimeline timeline, int Function(int) warp) {
  int at(int ms) {
    final int v = warp(ms);
    return v < 0 ? 0 : v;
  }

  final List<LyricLine> lines = <LyricLine>[
    for (final LyricLine l in timeline.lines)
      l.copyWith(
        startMs: at(l.startMs),
        endMs: at(l.endMs),
        syllables: <LyricSyllable>[
          for (final LyricSyllable s in l.syllables)
            s.copyWith(startMs: at(s.startMs), endMs: at(s.endMs)),
        ],
      ),
  ];
  return timeline.copyWith(lines: lines);
}

/// 纯函数：已有时间轴的歌词按对齐结果重新对时。[lead] 是送去对齐的行（[musicAutoSyncLeadLines]），
/// 与 [alignment] 逐一对应。只有逐字对上的行当锚点：没对上的行，原来的时间换算过来比按字数估的准。
/// 没有锚点返回 null。
LyricTimeline? musicRetimedLyrics(
  LyricTimeline timeline,
  List<int> lead,
  LyricsAlignment alignment,
) {
  final List<MusicTimeAnchor> anchors = <MusicTimeAnchor>[];
  for (final AlignedLyricsLine l in alignment.lines) {
    final int? to = l.startMs;
    if (l.timing != LyricsLineTiming.anchored || to == null) continue;
    final int from = timeline.lines[lead[l.index]].startMs;
    if (anchors.isEmpty || (from > anchors.last.from && to > anchors.last.to)) {
      anchors.add((from: from, to: to));
    }
  }
  return anchors.isEmpty
      ? null
      : musicWarpLyrics(timeline, musicTimeWarp(anchors));
}

/// 纯函数：生成字幕（ASR）时间轴 → 上游对齐的转录输入。只取有字、有时长的行，按起点排。
RetimingTranscription musicTranscriptOf(LyricTimeline transcript) =>
    _Transcript(<SubtitleCue>[
      for (final (int i, LyricLine l) in (List<LyricLine>.of(
        transcript.lines,
      )..sort((LyricLine a, LyricLine b) => a.startMs - b.startMs)).indexed)
        if (l.text.trim().isNotEmpty && l.endMs > l.startMs)
          SubtitleCue(
            index: i + 1,
            startMs: l.startMs < 0 ? 0 : l.startMs,
            endMs: l.endMs,
            text: l.text,
          ),
    ]);

class _Transcript implements RetimingTranscription {
  const _Transcript(this.cues);

  @override
  final List<SubtitleCue> cues;

  // 生成字幕只落了 SRT / TTML，逐 token 时间在任务目录里、与切片后的行对不上：不用。
  @override
  List<AsrCueTokenTiming>? get tokenTimings => null;
}

/// 后台 isolate 里对齐（上游纯 Dart 算法）。
Future<LyricsAlignment> alignMusicLyrics(
  LyricTimeline lyrics,
  List<int> lead,
  LyricTimeline transcript, {
  int? durationMs,
}) => alignLyricsToTranscript(
  <String>[for (final int i in lead) lyrics.lines[i].text],
  musicTranscriptOf(transcript),
  durationMs: durationMs,
);

/// LRC 的一行：起点 + 原文。
typedef MusicLrcLine = ({int startMs, String text});

/// 纯函数：对齐结果里有时间的行（段落标记、空行不唱、不进 LRC）。
List<MusicLrcLine> musicAlignedLrcLines(LyricsAlignment alignment) =>
    <MusicLrcLine>[
      for (final AlignedLyricsLine l in alignment.lines)
        if (l.kind == LyricsLineKind.sung && l.startMs != null)
          (startMs: l.startMs!, text: l.text.trim()),
    ];

/// 纯函数：最后一行的终点（LRC 用一行空时间戳收尾，最后一句不会一直亮到曲终）。
int? musicAlignedLrcEndMs(LyricsAlignment alignment) {
  int? end;
  for (final AlignedLyricsLine l in alignment.lines) {
    if (l.kind == LyricsLineKind.sung && l.endMs != null) end = l.endMs;
  }
  return end;
}

/// 纯函数：写 LRC 原文。时间戳 `[mm:ss.xx]`（百分之一秒），起点严格递增（取整撞在同一
/// 百分秒上时往后挪一格）；[endMs] 非 null 时末尾补一行空时间戳。[title] / [artist] 写成
/// `[ti:]` / `[ar:]` 头。
String buildMusicLrc(
  List<MusicLrcLine> lines, {
  int? endMs,
  String? title,
  String? artist,
}) {
  final StringBuffer out = StringBuffer();
  final String? ti = _header(title);
  final String? ar = _header(artist);
  if (ti != null) out.writeln('[ti:$ti]');
  if (ar != null) out.writeln('[ar:$ar]');
  int previous = -1;
  for (final MusicLrcLine l in lines) {
    int cs = (l.startMs < 0 ? 0 : l.startMs) ~/ 10;
    if (cs <= previous) cs = previous + 1;
    previous = cs;
    out.writeln('${_stamp(cs)}${l.text.replaceAll(RegExp(r'[\r\n]+'), ' ')}');
  }
  if (endMs != null && lines.isNotEmpty) {
    int cs = endMs ~/ 10;
    if (cs <= previous) cs = previous + 1;
    out.writeln(_stamp(cs));
  }
  return out.toString();
}

String? _header(String? value) {
  final String? v = value
      ?.replaceAll(RegExp(r'[\r\n\[\]]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return v == null || v.isEmpty ? null : v;
}

String _stamp(int centiseconds) {
  final int m = centiseconds ~/ 6000;
  final int s = (centiseconds ~/ 100) % 60;
  final int c = centiseconds % 100;
  return '[${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}'
      '.${c.toString().padLeft(2, '0')}]';
}

/// 纯函数：对齐结果 → LRC 原文字节（UTF-8）。没有一行有时间返回 null。
Uint8List? musicAlignedLrc(
  LyricsAlignment alignment, {
  String? title,
  String? artist,
}) {
  final List<MusicLrcLine> lines = musicAlignedLrcLines(alignment);
  if (lines.isEmpty) return null;
  return utf8.encode(
    buildMusicLrc(
      lines,
      endMs: musicAlignedLrcEndMs(alignment),
      title: title,
      artist: artist,
    ),
  );
}

/// 纯函数（字幕工作台逐行微调）：把一份逐行时间轴的第 [index] 行起点改成 [startMs]，夹在
/// 前一行起点之后、后一行起点之前（不改行序），重写成 LRC。[index] 越界或时间轴不是逐行
/// 时间返回 null。
Uint8List? musicLrcWithLineStart(
  LyricTimeline timeline,
  int index,
  int startMs, {
  String? title,
  String? artist,
}) {
  final List<LyricLine> lines = timeline.lines;
  if (index < 0 || index >= lines.length || !timeline.isSynced) return null;
  final int lo = index == 0 ? 0 : lines[index - 1].startMs + 10;
  final int? hi = index + 1 < lines.length
      ? lines[index + 1].startMs - 10
      : null;
  int start = startMs < lo ? lo : startMs;
  if (hi != null && start > hi) start = hi < lo ? lo : hi;
  final List<MusicLrcLine> out = <MusicLrcLine>[
    for (int i = 0; i < lines.length; i++)
      (startMs: i == index ? start : lines[i].startMs, text: lines[i].text),
  ];
  final int lastEnd = lines.last.endMs;
  return utf8.encode(
    buildMusicLrc(
      out,
      endMs: lastEnd > out.last.startMs ? lastEnd : null,
      title: title,
      artist: artist,
    ),
  );
}

/// 纯函数（字幕工作台逐行微调，[kMusicLyricsAutoSyncTimedFormat] 那种）：把第 [index] 行的起点改成
/// [startMs]，夹在前后两行之间；同时起的行一起动，逐字与行尾跟着换算，再往外的行不动。[index] 越界
/// 返回 null。
LyricTimeline? musicTimelineWithLineStart(
  LyricTimeline timeline,
  int index,
  int startMs,
) {
  if (index < 0 || index >= timeline.lines.length) return null;
  final int from = timeline.lines[index].startMs;
  int? before;
  int? after;
  for (final LyricLine l in timeline.lines) {
    if (l.startMs < from && (before == null || l.startMs > before)) {
      before = l.startMs;
    }
    if (l.startMs > from && (after == null || l.startMs < after)) {
      after = l.startMs;
    }
  }
  final int lo = before == null ? 0 : before + 10;
  final int? hi = after == null ? null : after - 10;
  int to = startMs < lo ? lo : startMs;
  if (hi != null && to > hi) to = hi < lo ? lo : hi;
  return musicWarpLyrics(
    timeline,
    musicTimeWarp(<MusicTimeAnchor>[
      if (before != null) (from: before, to: before),
      (from: from, to: to),
      if (after != null) (from: after, to: after),
    ]),
  );
}
