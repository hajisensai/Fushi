/// TXT 书恢复正文时换了分章写法：把按「第几章 + 章内偏移」存的东西迁到新的章上。
///
/// 怎么分章都不增删正文（标题也在正文里，`TextToEpub`），所以「全书第几个字」不变：旧章的
/// 边界由原行 `chapters_json` 的每章字数给出，不需要已经丢掉的旧正文。阅读位置、书签、
/// 收藏、制卡历史、TTS 断点走 [remapBookBodyAnchors]；有声书 cue 的 `fushi-cue://` 位置、
/// TTS 断点与朗读选角的逐句指定用的是可匹配字符口径，经新正文的 [ChapterTextMap] 换算；
/// cue 自带的章节文件名跟着换成新章的。
///
/// 先算（[planTextSplit]，只读新树）再写（[applyTextSplit]，在恢复正文的那个事务里）。
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show ChapterTextMap, ReaderSanitizeNative, StudyOffset;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/media/audiobook/subtitle_body_anchor_remap.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_rule_resolver.dart';
import 'package:fushi_engine/tts/cast/text_split_cast_remap.dart';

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

/// 可匹配字符口径下：新正文每章的长度、每个旧章起点的全书偏移。
typedef MatchableSplit = ({List<int> lengths, List<int> oldStarts});

/// 两种切法各章的文件名（href），按章序；读不到的为 null。
typedef SplitHrefs = ({List<String?> before, List<String?> after});

/// 同一份正文、两种切法之间的坐标换算。
final class TextSplitRemapper extends BodyAnchorRemapper
    implements CastSectionRemapper {
  TextSplitRemapper({
    required this.before,
    required this.after,
    required this.matchable,
    this.hrefs = (before: const <String?>[], after: const <String?>[]),
  }) : _beforeStarts = _startsOf(before),
       _afterStarts = _startsOf(after),
       _matchableStarts = _startsOf(matchable.lengths);

  /// 旧 / 新切法每章的学习单位数。
  final List<int> before;
  final List<int> after;

  /// 同一对切法的可匹配字符口径。
  final MatchableSplit matchable;
  final SplitHrefs hrefs;
  final List<int> _beforeStarts;
  final List<int> _afterStarts;
  final List<int> _matchableStarts;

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

  @override
  RemappedBodyOffset? remapMatchable(int section, int offset) {
    if (section < 0 ||
        section >= matchable.oldStarts.length ||
        matchable.lengths.isEmpty) {
      return null;
    }
    final int global = matchable.oldStarts[section] + offset;
    final int target = _sectionAt(_matchableStarts, global);
    return RemappedBodyOffset(
      section: target,
      offset: global - _matchableStarts[target],
      sameSentence: true,
    );
  }

  @override
  ({int section, int offset})? castPositionOf(int section, int offset) =>
      switch (remapMatchable(section, offset)) {
        final RemappedBodyOffset to => (section: to.section, offset: to.offset),
        null => null,
      };

  @override
  int get castSectionCount => after.length;

  @override
  List<int> castSourcesOf(int section) {
    final int start = _afterStarts[section];
    final int end = start + after[section];
    return <int>[
      for (int old = 0; old < before.length; old++)
        if (_beforeStarts[old] < end &&
            _beforeStarts[old] + before[old] > start)
          old,
    ];
  }

  /// cue 自带的章节文件名 [href] 换成它现在所在的章；[moved] 是它的正文位置迁到的章，没有
  /// 正文位置的按那一章的开头算。不是旧切法里的文件名（字幕导入的默认值等）原样返回。
  String cueHref(String href, int? moved) {
    final int old = hrefs.before.indexOf(href);
    if (old < 0) return href;
    final int? to = moved ?? remap(old, 0)?.section;
    return to == null || to >= hrefs.after.length
        ? href
        : hrefs.after[to] ?? href;
  }
}

/// 恢复正文之前算好的迁移方案（[planTextSplit]）。
sealed class TextSplitPlan {
  const TextSplitPlan();
}

/// 还是原来那几章：位置不动。
final class TextSplitUnchanged extends TextSplitPlan {
  const TextSplitUnchanged();
}

/// 切法变了，但旧行没有每章字数、算不出旧章边界：位置原样留着，可能指到别处。
final class TextSplitUnmappable extends TextSplitPlan {
  const TextSplitUnmappable();
}

/// 切法变了，按 [remapper] 迁。
final class TextSplitMoved extends TextSplitPlan {
  const TextSplitMoved(this.remapper);

  final TextSplitRemapper remapper;
}

/// 书行 [existing] 要换上 [newTree] 里 TXT 转出的新树（写法 [rule]、每章字数
/// [characterCounts]）时，它的位置怎么迁。只读，在动库和旧目录之前调。
Future<TextSplitPlan> planTextSplit({
  required EpubBookRow existing,
  required String newTree,
  required TextChapterRule rule,
  required List<int> characterCounts,
}) async {
  final bool sameRule = textChapterRuleOfRow(existing) == rule;
  // 同一种写法切出同样多的章就是那几章。旧口径的字数折算后必然差几个字，不能拿来判。
  if (sameRule && existing.chapterCount == characterCounts.length) {
    return const TextSplitUnchanged();
  }
  final int total = characterCounts.fold(0, (int a, int b) => a + b);
  final List<int>? before = _storedCounts(existing.chaptersJson, total: total);
  if (before == null) return const TextSplitUnmappable();
  if (_sameCounts(before, characterCounts)) return const TextSplitUnchanged();
  // 写法没变、字数却对不上：TXT 自己改过。章还是那几章，按章存的位置比按全书字数准。
  if (sameRule && before.fold(0, (int a, int b) => a + b) != total) {
    return const TextSplitUnchanged();
  }
  final List<int> afterStarts = _startsOf(characterCounts);
  final (
    :MatchableSplit matchable,
    :List<String> hrefs,
  ) = await _readMatchableSplit(newTree, <(int, int)>[
    for (final int start in _startsOf(before))
      switch (_sectionAt(afterStarts, start)) {
        final int section => (section, start - afterStarts[section]),
      },
  ]);
  return TextSplitMoved(
    TextSplitRemapper(
      before: before,
      after: characterCounts,
      matchable: matchable,
      hrefs: (before: _storedHrefs(existing.chaptersJson), after: hrefs),
    ),
  );
}

/// 按 [remapper] 迁 [existing] 在库里的全部位置与有声书 cue。在调用方的事务里跑：任何一处
/// 失败都抛出，由事务整体回滚——旧章字数已经被新的盖掉，只迁一半就再也补不回来。选角表是
/// 文件，另走 [remapCastsAfterTextSplit]。
Future<void> applyTextSplit({
  required FushiDatabase db,
  required EpubBookRow existing,
  required TextSplitRemapper remapper,
}) async {
  final SubtitleBodyAnchorRemapReport report = await remapBookBodyAnchors(
    db: db,
    bookUid: existing.uid,
    bookKey: existing.bookKey,
    remapper: remapper,
    allOrNothing: true,
  );
  await _remapCues(db, existing.bookKey, remapper);
  fushiDebugPrint(
    '[fushi-import] text book re-split key=${existing.bookKey} '
    'chapters=${remapper.before.length}->${remapper.after.length} $report',
  );
}

bool _sameCounts(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 原行每章的文件名（[_storedCounts] 已经确认过是一张章节表）。
List<String?> _storedHrefs(String chaptersJson) => <String?>[
  for (final Object? chapter in jsonDecode(chaptersJson) as List<Object?>)
    chapter is Map<String, Object?> && chapter['href'] is String
        ? chapter['href']! as String
        : null,
];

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
  TextSplitRemapper remapper,
) async {
  final List<AudioCueRow> rows = await db.getCuesForBook(bookKey);
  bool changed = false;
  final List<AudioCuesCompanion> moved = <AudioCuesCompanion>[];
  for (final AudioCueRow row in rows) {
    final String fragment = _movedFragment(row.textFragmentId, remapper);
    final String href = remapper.cueHref(
      row.chapterHref,
      SubtitleRematchCodec.tryDecode(fragment)?.sectionIndex,
    );
    changed =
        changed || fragment != row.textFragmentId || href != row.chapterHref;
    moved.add(
      // 去掉行号：cue 的版本按行号认（[FushiDatabase.audioCueVersion]），换过就得是新行。
      // 句号（sentenceIndex）是整本书的序号，与章无关，不动。
      row
          .copyWith(textFragmentId: fragment, chapterHref: href)
          .toCompanion(true)
          .copyWith(id: const Value<int>.absent()),
    );
  }
  if (changed) await db.replaceCuesForBook(bookKey, moved);
}

String _movedFragment(String raw, TextSplitRemapper remapper) {
  final SubtitleRematchFragment? old = SubtitleRematchCodec.tryDecode(raw);
  if (old == null) return raw;
  final RemappedBodyOffset? to = remapper.remapMatchable(
    old.sectionIndex,
    old.normCharStart,
  );
  if (to == null) return raw;
  final int end = to.offset + old.normCharEnd - old.normCharStart;
  final int length = remapper.matchable.lengths[to.section];
  return SubtitleRematchCodec.encodeHit(
    sectionIndex: to.section,
    normCharStart: to.offset,
    normCharEnd: end < length ? end : length,
  );
}

/// [oldStarts] 是旧章起点在新正文里的（章, 学习单位偏移）。原生调用，放后台 isolate。
Future<({MatchableSplit matchable, List<String> hrefs})> _readMatchableSplit(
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
    matchable: (
      lengths: lengths,
      oldStarts: <int>[
        for (final (int section, int offset) in oldStarts)
          starts[section] +
              (maps[section]?.matchableFrom(StudyOffset(offset)).value ?? 0),
      ],
    ),
    hrefs: <String>[for (final EpubChapter c in book.chapters) c.href],
  );
}, debugName: 'text-split-cues');
