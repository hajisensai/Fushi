import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show ChapterTextMap, MatchableOffset, StudySpan;

/// 歌词文档选区盖住的行（JS `window.__lyricsSelectionRows` 的回传，不可信数据）。
///
/// 歌词页是独立文档，没有 `window.fushiReader`，选区拿不到章内音频坐标；它的每一行
/// 就是一条 cue，所以选区直接报「盖住了哪几行」。
class LyricsSelectionRows {
  const LyricsSelectionRows({
    required this.cues,
    this.leadingGapAfter,
    this.trailingGapAfter,
    this.prefix,
    this.suffix,
    this.leadingGapNeighbor,
    this.trailingGapNeighbor,
  });

  /// 没带该键（正文文档 / 旧 payload）返回 null；带了但一行 cue 都没盖住时 [cues] 为空。
  static LyricsSelectionRows? fromWire(Object? raw) {
    if (raw is! Map) return null;
    final Object? rows = raw['cues'];
    if (rows is! List) return null;
    // 端点元数据不合规时保留原来的行身份，仍可复制文字、按 cue 播放和导出。
    final bool hasEdges =
        raw['prefix'] is String &&
        raw['suffix'] is String &&
        raw['leadingGapNeighbor'] is String? &&
        raw['trailingGapNeighbor'] is String?;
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
      prefix: hasEdges ? raw['prefix'] as String : null,
      suffix: hasEdges ? raw['suffix'] as String : null,
      leadingGapNeighbor: hasEdges
          ? raw['leadingGapNeighbor'] as String?
          : null,
      trailingGapNeighbor: hasEdges
          ? raw['trailingGapNeighbor'] as String?
          : null,
    );
  }

  final List<({int index, String fragmentId})> cues;

  /// 选区首 / 尾落在跳读灰显行（不属于任何 cue 的正文）时，该行前一条 cue 的下标；
  /// 不落在灰显行为 null。
  final int? leadingGapAfter;
  final int? trailingGapAfter;

  /// 首行选区之前、尾行选区之后的实际显示正文，不含读音。null 表示旧 payload。
  final String? prefix;
  final String? suffix;

  /// 端点落在灰显行时的外侧邻句。滑动窗口会重编行号，须用 fragment id 复核。
  final String? leadingGapNeighbor;
  final String? trailingGapNeighbor;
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

/// 收藏 / 批注只存选中的正文。导出用的 [LyricsCueSelection.normStart]、normEnd
/// 会扩到整句，不能拿它们直接落库。两端先在可匹配坐标里裁去没选中的字，校对
/// 真实章文本后再经 [ChapterTextMap] 换算到学习单位。
///
/// 章号与章内位置分开给：章号来自 cue 本身（片段坐标 / SRT 的 cue→章映射），行身份对得
/// 上且全在同一章就是已知的；`span` 只在能唯一定位并与正文校对一致时才有，否则为 null，
/// 不猜。旧载荷、行身份对不上或跨章时连章号也说不清，整体返回 null。
({int sectionIndex, ({int offset, int length})? span})?
resolveLyricsStudySelection({
  required LyricsSelectionRows rows,
  required List<AudioCue> window,
  required String text,
  required ChapterTextMap? Function(int section) mapFor,
  required int Function(AudioCue cue) chapterOf,
}) {
  if (rows.prefix == null || rows.suffix == null) return null;
  final LyricsCueSelection selection = resolveLyricsCueSelection(
    rows: rows,
    window: window,
    text: text,
  );
  if (selection.cues.length != rows.cues.length) return null;
  AudioCue? neighbor(String? id) => id == null || id.isEmpty
      ? null
      : window.where((AudioCue c) => c.textFragmentId == id).firstOrNull;
  final AudioCue? left = neighbor(rows.leadingGapNeighbor);
  final AudioCue? right = neighbor(rows.trailingGapNeighbor);
  if ((rows.leadingGapAfter != null) != (left != null) ||
      (rows.trailingGapAfter != null) != (right != null)) {
    return null;
  }
  final List<AudioCue> anchors = <AudioCue>[?left, ...selection.cues, ?right];
  if (anchors.isEmpty) return null;

  SubtitleRematchFragment? fragment(AudioCue cue) =>
      SubtitleRematchCodec.tryDecode(cue.textFragmentId);
  final int section =
      fragment(anchors.first)?.sectionIndex ?? chapterOf(anchors.first);
  if (section < 0) return null;
  if (anchors.any(
    (AudioCue cue) =>
        (fragment(cue)?.sectionIndex ?? chapterOf(cue)) != section,
  )) {
    return null;
  }
  final ChapterTextMap? map = mapFor(section);
  if (map == null) return null;
  return (
    sectionIndex: section,
    span: _lyricsStudySpan(
      map: map,
      anchors: anchors,
      left: left,
      right: right,
      before: AudioTextNormalizer.normalize(rows.prefix!),
      inside: AudioTextNormalizer.normalize(text),
      after: AudioTextNormalizer.normalize(rows.suffix!),
    ),
  );
}

/// 同一章的 [anchors]（含灰显行外侧的邻句 [left] / [right]）里，选中文字 [inside] 的
/// 学习单位区间；[before] / [after] 是首尾行里没选中的部分。定不出唯一位置返回 null。
({int offset, int length})? _lyricsStudySpan({
  required ChapterTextMap map,
  required List<AudioCue> anchors,
  required AudioCue? left,
  required AudioCue? right,
  required String before,
  required String inside,
  required String after,
}) {
  int? first;
  int? last;
  for (final AudioCue cue in anchors) {
    final SubtitleRematchFragment? f = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    final int start;
    final int end;
    if (f != null) {
      start = f.normCharStart;
      end = f.normCharEnd;
    } else {
      // 独立 SRT / SMIL 没有片段坐标，沿用整句在该章唯一命中的限制。
      final String needle = AudioTextNormalizer.normalize(cue.text);
      final List<MatchableOffset> hits = map.matchableOccurrences(needle);
      if (hits.length != 1) return null;
      start = hits.single.value;
      end = start + needle.length;
    }
    if (start < 0 ||
        end <= start ||
        end > map.matchableLength ||
        (last != null && start < last)) {
      return null;
    }
    first ??= left == null ? start : end;
    last = identical(cue, right) ? start : end;
  }
  if (first == null ||
      last == null ||
      last <= first ||
      inside.isEmpty ||
      map.matchableText.substring(first, last) != before + inside + after) {
    return null;
  }
  final StudySpan? span = map.studySpanOfMatchable(
    MatchableOffset(first + before.length),
    MatchableOffset(last - after.length),
  );
  if (span == null || span.length <= 0) return null;
  return (offset: span.offset.value, length: span.length);
}
