import 'package:fushi_audio/fushi_audio.dart';

/// 歌词文档选区盖住的行（JS `window.__lyricsSelectionRows` 的回传，不可信数据）。
///
/// 歌词页是独立文档，没有 `window.fushiReader`，选区拿不到章内音频坐标；它的每一行
/// 就是一条 cue，所以选区直接报「盖住了哪几行」。
class LyricsSelectionRows {
  const LyricsSelectionRows({
    required this.cues,
    this.leadingGapAfter,
    this.trailingGapAfter,
  });

  /// 没带该键（正文文档 / 旧 payload）返回 null；带了但一行 cue 都没盖住时 [cues] 为空。
  static LyricsSelectionRows? fromWire(Object? raw) {
    if (raw is! Map) return null;
    final Object? rows = raw['cues'];
    if (rows is! List) return null;
    return LyricsSelectionRows(
      cues: <({int index, String fragmentId})>[
        for (final Object? row in rows)
          if (row is Map && row['cueIndex'] is num)
            (
              index: (row['cueIndex'] as num).toInt(),
              fragmentId: row['textFragmentId'] is String
                  ? row['textFragmentId'] as String
                  : '',
            ),
      ],
      leadingGapAfter: (raw['leadingGapAfter'] as num?)?.toInt(),
      trailingGapAfter: (raw['trailingGapAfter'] as num?)?.toInt(),
    );
  }

  final List<({int index, String fragmentId})> cues;

  /// 选区首 / 尾落在跳读灰显行（不属于任何 cue 的正文）时，该行前一条 cue 的下标；
  /// 不落在灰显行为 null。
  final int? leadingGapAfter;
  final int? trailingGapAfter;
}

/// 歌词选区解析到的 cue 与选中文本。
class LyricsCueSelection {
  const LyricsCueSelection({
    required this.text,
    required this.cues,
    this.normStart,
    this.normEnd,
  });

  final String text;

  /// 选区盖住的 cue，按行序；只选中跳读灰显行（没有声音）时为空。
  final List<AudioCue> cues;

  /// 含首尾灰显行在内的章内音频坐标区间；cue 没有正文坐标或跨章时为 null。
  final int? normStart;
  final int? normEnd;
}

/// 把 [rows] 对到歌词窗口 [window] 的 cue。行号在滑动窗口拼接后会整体重编，故以行上的
/// fragment id 复核，对不上时按 id 找，仍找不到就丢弃该行，绝不取同下标的另一句。
LyricsCueSelection resolveLyricsCueSelection({
  required LyricsSelectionRows rows,
  required List<AudioCue> window,
  required String text,
}) {
  final List<AudioCue> cues = <AudioCue>[];
  for (final ({int index, String fragmentId}) row in rows.cues) {
    final bool inRange = row.index >= 0 && row.index < window.length;
    if (inRange && window[row.index].textFragmentId == row.fragmentId) {
      cues.add(window[row.index]);
      continue;
    }
    if (row.fragmentId.isEmpty) continue;
    final int found = window.indexWhere(
      (AudioCue c) => c.textFragmentId == row.fragmentId,
    );
    if (found >= 0) cues.add(window[found]);
  }

  SubtitleRematchFragment? fragmentOf(AudioCue cue) =>
      SubtitleRematchCodec.tryDecode(cue.textFragmentId);
  final List<SubtitleRematchFragment> fragments = <SubtitleRematchFragment>[
    for (final AudioCue cue in cues) ?fragmentOf(cue),
  ];
  if (fragments.isEmpty ||
      fragments.length != cues.length ||
      fragments.any(
        (SubtitleRematchFragment f) =>
            f.sectionIndex != fragments.first.sectionIndex,
      )) {
    return LyricsCueSelection(text: text, cues: cues);
  }

  int start = fragments.first.normCharStart;
  int end = fragments.first.normCharEnd;
  for (final SubtitleRematchFragment f in fragments) {
    if (f.normCharStart < start) start = f.normCharStart;
    if (f.normCharEnd > end) end = f.normCharEnd;
  }
  // 首尾选进了灰显行：把那段没念过的正文也算进画面文本（选区的字一个不少）。
  SubtitleRematchFragment? neighbor(int? index) {
    if (index == null || index < 0 || index >= window.length) return null;
    final SubtitleRematchFragment? f = fragmentOf(window[index]);
    return f?.sectionIndex == fragments.first.sectionIndex ? f : null;
  }

  final int? leading = rows.leadingGapAfter;
  final int? trailing = rows.trailingGapAfter;
  final int? gapStart = neighbor(leading)?.normCharEnd;
  final int? gapEnd = neighbor(
    trailing == null ? null : trailing + 1,
  )?.normCharStart;
  if (gapStart != null && gapStart < start) start = gapStart;
  if (gapEnd != null && gapEnd > end) end = gapEnd;
  return LyricsCueSelection(
    text: text,
    cues: cues,
    normStart: start,
    normEnd: end,
  );
}
