/// TXT 书恢复正文时换了分章写法：把按「第几章 + 章内偏移」存的东西迁到新的章上。
///
/// 怎么分章都不增删正文（标题也在正文里，`TextToEpub`），所以「全书第几个字」不变：旧章的
/// 边界由原行 `chapters_json` 的每章字数给出，不需要已经丢掉的旧正文。阅读位置、书签、
/// 收藏、制卡历史走 [remapBookBodyAnchors]；有声书 cue 的 `fushi-cue://` 位置用的是可匹配
/// 字符口径，经新正文的 [ChapterTextMap] 换算后一起迁。
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show ChapterTextMap, ReaderSanitizeNative, StudyOffset;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/audiobook/subtitle_body_anchor_remap.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_rule_resolver.dart';

/// 每章字数 → 每章起点（全书偏移）。
List<int> _startsOf(List<int> counts) {
  final List<int> starts = <int>[];
  int at = 0;
  for (final int count in counts) {
    starts.add(at);
    at += count;
  }
  return starts;
}

/// 全书偏移 [global] 落在哪一章：起点不超过它的最后一章。
int _sectionAt(List<int> starts, int global) {
  int section = 0;
  for (int i = 1; i < starts.length && starts[i] <= global; i++) {
    section = i;
  }
  return section;
}

/// 同一份正文、两种切法之间的坐标换算，单位是学习单位。
final class TextSplitRemapper extends BodyAnchorRemapper {
  TextSplitRemapper({required this.before, required this.after})
    : _beforeStarts = _startsOf(before),
      _afterStarts = _startsOf(after);

  /// 旧 / 新切法每章的学习单位数。
  final List<int> before;
  final List<int> after;
  final List<int> _beforeStarts;
  final List<int> _afterStarts;

  @override
  int studyUnitCountBefore(int section) =>
      section >= 0 && section < before.length ? before[section] : 0;

  @override
  int studyUnitCountAfter(int section) =>
      section >= 0 && section < after.length ? after[section] : 0;

  @override
  RemappedBodyOffset? remap(int section, int offset) {
    if (section < 0 || section >= before.length || after.isEmpty) return null;
    final int count = before[section];
    // 读到章末（偏移 = 章字数）仍算在那一章最后一个字之后，不跳到下一章开头。
    final bool atEnd = count > 0 && offset >= count;
    final int global =
        _beforeStarts[section] +
        (atEnd ? count - 1 : (offset < 0 ? 0 : offset));
    final int target = _sectionAt(_afterStarts, global);
    final int moved = global - _afterStarts[target] + (atEnd ? 1 : 0);
    return RemappedBodyOffset(
      section: target,
      offset: moved < after[target] ? moved : after[target],
      sameSentence: true,
    );
  }
}

/// 书行 [existing] 的正文刚换成 [extractDir] 里 TXT 转出的新树（写法 [rule]、每章字数
/// [characterCounts]）：切法变了就迁位置。切法没变、或分不出旧切法时不动。
Future<void> remapAnchorsAfterTextSplit({
  required FushiDatabase db,
  required EpubBookRow existing,
  required String extractDir,
  required TextChapterRule rule,
  required List<int> characterCounts,
}) async {
  final int total = characterCounts.fold(0, (int a, int b) => a + b);
  final List<int>? before = _storedCounts(existing.chaptersJson, total: total);
  if (before == null || _sameCounts(before, characterCounts)) return;
  // 写法没变、字数却对不上：TXT 自己改过。章还是那几章，按章存的位置比按全书字数准。
  if (textChapterRuleOfRow(existing) == rule &&
      before.fold(0, (int a, int b) => a + b) != total) {
    return;
  }
  final TextSplitRemapper remapper = TextSplitRemapper(
    before: before,
    after: characterCounts,
  );
  final SubtitleBodyAnchorRemapReport report = await remapBookBodyAnchors(
    db: db,
    bookUid: existing.uid,
    bookKey: existing.bookKey,
    remapper: remapper,
  );
  try {
    await _remapCues(db, existing.bookKey, extractDir, remapper);
  } on Exception catch (e, stack) {
    engineLog.log('remapAnchorsAfterTextSplit.cues', e, stack);
  }
  fushiDebugPrint(
    '[fushi-import] text book re-split key=${existing.bookKey} '
    'chapters=${before.length}->${characterCounts.length} $report',
  );
}

bool _sameCounts(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 原行每章的字数；没有字数返回 null。旧口径记的按新总数 [total] 折算。
List<int>? _storedCounts(String chaptersJson, {required int total}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(chaptersJson);
  } on FormatException {
    return null;
  }
  if (decoded is! List<Object?>) return null;
  final List<int> counts = <int>[];
  bool current = true;
  for (final Object? chapter in decoded) {
    if (chapter is! Map<String, Object?>) return null;
    final Object? count = chapter['characters'];
    if (count is! int || count < 0) return null;
    counts.add(count);
    current = current && chapter['charCaliber'] == kChapterCharCountCaliber;
  }
  final int sum = counts.fold(0, (int a, int b) => a + b);
  if (sum == 0) return null;
  if (current) return counts;
  // 按累计值折算再取差，各章之和恰好是 [total]。
  final List<int> scaled = <int>[];
  int seen = 0;
  int placed = 0;
  for (final int count in counts) {
    seen += count;
    final int end = (seen * total / sum).round();
    scaled.add(end - placed);
    placed = end;
  }
  return scaled;
}

Future<void> _remapCues(
  FushiDatabase db,
  String bookKey,
  String extractDir,
  TextSplitRemapper remapper,
) async {
  final List<AudioCueRow> rows = await db.getCuesForBook(bookKey);
  if (!rows.any(
    (AudioCueRow r) => SubtitleRematchCodec.tryDecode(r.textFragmentId) != null,
  )) {
    return;
  }
  final _MatchableSplit split =
      await _readMatchableSplit(extractDir, <(int, int)>[
        for (int s = 0; s < remapper.before.length; s++)
          switch (remapper.remap(s, 0)) {
            final RemappedBodyOffset at => (at.section, at.offset),
            null => (0, 0),
          },
      ]);
  final List<int> starts = _startsOf(split.lengths);
  await db.replaceCuesForBook(bookKey, <AudioCuesCompanion>[
    for (final AudioCueRow row in rows)
      // 去掉行号：cue 的版本按行号认（[FushiDatabase.audioCueVersion]），换过就得是新行。
      row
          .copyWith(
            textFragmentId: _movedFragment(row.textFragmentId, split, starts),
          )
          .toCompanion(true)
          .copyWith(id: const Value<int>.absent()),
  ]);
}

String _movedFragment(String raw, _MatchableSplit split, List<int> starts) {
  final SubtitleRematchFragment? old = SubtitleRematchCodec.tryDecode(raw);
  if (old == null ||
      old.sectionIndex < 0 ||
      old.sectionIndex >= split.oldStarts.length) {
    return raw;
  }
  final int from = split.oldStarts[old.sectionIndex];
  final int section = _sectionAt(starts, from + old.normCharStart);
  final int start = from + old.normCharStart - starts[section];
  final int end = from + old.normCharEnd - starts[section];
  final int length = split.lengths[section];
  return SubtitleRematchCodec.encodeHit(
    sectionIndex: section,
    normCharStart: start,
    normCharEnd: end < length ? end : length,
  );
}

/// 可匹配字符口径下：新正文每章的长度、每个旧章起点的全书偏移。
typedef _MatchableSplit = ({List<int> lengths, List<int> oldStarts});

/// [oldStarts] 是旧章起点在新正文里的（章, 学习单位偏移）。原生调用，放后台 isolate。
Future<_MatchableSplit> _readMatchableSplit(
  String extractDir,
  List<(int, int)> oldStarts,
) => runIsolateWithRoots(() {
  final EpubBook book = EpubParser.parseFromExtracted(extractDir);
  final List<ChapterTextMap?> maps = <ChapterTextMap?>[
    for (final EpubChapter chapter in book.chapters)
      ReaderSanitizeNative.instance.chapterTextMapOfText(chapter.html),
  ];
  final List<int> lengths = <int>[
    for (final ChapterTextMap? map in maps) map?.matchableLength ?? 0,
  ];
  final List<int> starts = _startsOf(lengths);
  return (
    lengths: lengths,
    oldStarts: <int>[
      for (final (int section, int offset) in oldStarts)
        starts[section] +
            (maps[section]?.matchableFrom(StudyOffset(offset)).value ?? 0),
    ],
  );
}, debugName: 'text-split-cues');
