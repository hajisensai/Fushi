/// 字幕书正文按 cue 重建后，把锚在旧正文上的书内坐标按**句子身份**迁到新正文
/// （拍板台 design-srtbook-body-rebuild-anchor-remap，方案 a；来源 PR #4890）。
///
/// 独立字幕书的正文由 cue 生成（[CuesToEpub]），每句一个 `data-cue-id` span。换字幕、
/// 重新下载、分章规则变化都经 [rebuildGeneratedSubtitleBody] 重写正文，章的划分随之变。
/// 书内锚点却按「第几章 + 章内偏移」存，原样沿用就落到别的章、别的句子上。这里：
///
/// 1. 重建前读旧正文、重建后读新正文，各建一份 [GeneratedBodyLayout]：每句的章号与章内
///    学习单位区间（坐标口径与阅读器同一张 [ChapterTextMap]）。
/// 2. 旧句 → 新句（[SubtitleBodyAnchorRemapper]）：同一个 `data-cue-id` 且文本相同即同一句
///    （只改了分章 / 重新下载）；否则按文本相同、起点时间最近找（换了字幕，编号整体挪动）；
///    都找不到（这句被删 / 改写）落到**最近的前一句**并记日志。
/// 3. 每张锚点表各有一个「按句子迁移」的处理器（[SubtitleBodyAnchorTable]，`switch` 穷尽）；
///    库里新增带书内锚点（`section_index` 列）的表没在这里登记——要么给处理器、要么写进
///    [kSubtitleBodyAnchorTablesNotRemapped] 说明为什么不迁——守卫
///    `subtitle_body_anchor_table_registry_test.dart` 就红。
///
/// 只迁本机：别的设备在自己重建正文时（互联收包、重新下载都经同一个入口）按同一规则迁。
library;

import 'package:drift/drift.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show ChapterTextMap, MatchableOffset, ReaderSanitizeNative, StudySpan;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/foundation/engine_log.dart';

// ── 正文布局 ─────────────────────────────────────────────────────────────────

/// 生成正文里的一句（一个 cue span）在本正文里的位置。
final class BodyCue {
  const BodyCue({
    required this.cueId,
    required this.startMs,
    required this.norm,
    required this.section,
    required this.studyStart,
    required this.studyEnd,
  });

  /// `data-cue-id`。
  final int cueId;

  /// `data-start`（毫秒）。
  final int startMs;

  /// 句子文本按可匹配口径归一化（[AudioTextNormalizer]）：比较「是不是同一句话」用。
  final String norm;

  /// 所在章（spine 下标，= 阅读器的 sectionIndex）。
  final int section;

  /// 章内学习单位区间 `[studyStart, studyEnd)`；在章里定位不到的句（纯标点等）是空区间，
  /// 落在前一句末尾。
  final int studyStart;
  final int studyEnd;

  int get studyLength => studyEnd - studyStart;
}

/// 一章：学习单位总数（阅读位置 / 书签的 0..10000 章内分数的分母）与本章的句子（文档序）。
final class BodyChapter {
  const BodyChapter({required this.studyUnitCount, required this.cues});

  final int studyUnitCount;
  final List<BodyCue> cues;
}

/// 一份生成正文的句子布局（spine 序）。
final class GeneratedBodyLayout {
  const GeneratedBodyLayout(this.chapters);

  final List<BodyChapter> chapters;

  bool get hasCues => chapters.any((BodyChapter c) => c.cues.isNotEmpty);

  /// 从各章 XHTML 建布局。章内坐标经 [ReaderSanitizeNative.chapterTextMapOfText]（阅读器
  /// 同一张映射表），每句的文本按文档序在本章可匹配文本里顺次找到、换算成学习单位区间。
  /// 原生调用，>1 ms：在后台 isolate 跑（[readGeneratedBodyLayout]）。
  static GeneratedBodyLayout fromChapterHtmls(List<String> chapterHtmls) {
    final ReaderSanitizeNative native = ReaderSanitizeNative.instance;
    final List<BodyChapter> chapters = <BodyChapter>[];
    for (int section = 0; section < chapterHtmls.length; section++) {
      final String html = chapterHtmls[section];
      final List<GeneratedBodyCueSpan> spans = readGeneratedBodyCueSpans(html);
      final ChapterTextMap? map = native.chapterTextMapOfText(html);
      final List<String> norms = spans.isEmpty
          ? const <String>[]
          : AudioTextNormalizer.normalizeBatch(<String>[
              for (final GeneratedBodyCueSpan s in spans) s.text,
            ]);
      final List<BodyCue> cues = <BodyCue>[];
      int cursor = 0;
      int lastEnd = 0;
      for (int i = 0; i < spans.length; i++) {
        final String needle = norms[i];
        int start = lastEnd;
        int end = lastEnd;
        if (map != null && needle.isNotEmpty) {
          final int at = map.matchableText.indexOf(needle, cursor);
          if (at >= 0) {
            final StudySpan? span = map.studySpanOfMatchable(
              MatchableOffset(at),
              MatchableOffset(at + needle.length),
            );
            if (span != null) {
              start = span.offset.value;
              end = start + span.length;
            }
            cursor = at + needle.length;
          }
        }
        lastEnd = end;
        cues.add(
          BodyCue(
            cueId: spans[i].cueId,
            startMs: spans[i].startMs,
            norm: needle,
            section: section,
            studyStart: start,
            studyEnd: end,
          ),
        );
      }
      chapters.add(
        BodyChapter(
          studyUnitCount: map?.studyUnitCount ?? lastEnd,
          cues: List<BodyCue>.unmodifiable(cues),
        ),
      );
    }
    return GeneratedBodyLayout(List<BodyChapter>.unmodifiable(chapters));
  }

  /// 解压目录里那本正文的布局（同步 IO + 原生调用；后台 isolate 入口）。解析失败返回 null。
  static GeneratedBodyLayout? readExtracted(String extractDir) {
    final EpubBook book;
    try {
      book = EpubParser.parseFromExtracted(extractDir);
    } on FormatException catch (e, stack) {
      engineLog.log('GeneratedBodyLayout.readExtracted', e, stack);
      return null;
    }
    return fromChapterHtmls(<String>[
      for (final EpubChapter chapter in book.chapters) chapter.html,
    ]);
  }
}

/// [GeneratedBodyLayout.readExtracted] 放到后台 isolate 跑。
Future<GeneratedBodyLayout?> readGeneratedBodyLayout(String extractDir) =>
    runIsolateWithRoots(
      () => GeneratedBodyLayout.readExtracted(extractDir),
      debugName: 'subtitle-body-layout',
    );

// ── 句子身份映射 ─────────────────────────────────────────────────────────────

/// 一个锚点迁移后的位置。
final class RemappedBodyOffset {
  const RemappedBodyOffset({
    required this.section,
    required this.offset,
    required this.sameSentence,
  });

  /// 新正文里的章。
  final int section;

  /// 新章内学习单位偏移。
  final int offset;

  /// 锚点所在的那句在新正文里找到了（false = 那句没了，落在最近的前一句 / 书首）。
  final bool sameSentence;
}

/// 旧正文坐标 → 新正文坐标，按句子身份（纯计算，不碰库）。
final class SubtitleBodyAnchorRemapper {
  SubtitleBodyAnchorRemapper(this.before, this.after) {
    final Map<int, BodyCue> byId = <int, BodyCue>{};
    final Map<String, List<BodyCue>> byNorm = <String, List<BodyCue>>{};
    for (final BodyChapter chapter in after.chapters) {
      for (final BodyCue cue in chapter.cues) {
        byId.putIfAbsent(cue.cueId, () => cue);
        if (cue.norm.isNotEmpty) {
          (byNorm[cue.norm] ??= <BodyCue>[]).add(cue);
        }
      }
    }
    // 旧正文按文档序逐句定新句；找不到的沿用最近一个找到的前一句。
    BodyCue? carried;
    for (final BodyChapter chapter in before.chapters) {
      for (final BodyCue old in chapter.cues) {
        final BodyCue? found = _sameSentence(old, byId, byNorm);
        if (found != null) {
          carried = found;
          _target[old] = (cue: found, same: true);
        } else {
          _target[old] = (cue: carried, same: false);
        }
      }
    }
  }

  final GeneratedBodyLayout before;
  final GeneratedBodyLayout after;

  final Map<BodyCue, ({BodyCue? cue, bool same})> _target =
      Map<BodyCue, ({BodyCue? cue, bool same})>.identity();

  /// 旧句在新正文里的同一句：同 id 同文本；否则同文本里起点时间最近的（再比 id 距离）。
  static BodyCue? _sameSentence(
    BodyCue old,
    Map<int, BodyCue> byId,
    Map<String, List<BodyCue>> byNorm,
  ) {
    final BodyCue? sameId = byId[old.cueId];
    if (sameId != null && sameId.norm == old.norm) return sameId;
    if (old.norm.isEmpty) return null;
    final List<BodyCue>? candidates = byNorm[old.norm];
    if (candidates == null) return null;
    BodyCue best = candidates.first;
    for (final BodyCue c in candidates.skip(1)) {
      final int dt = (c.startMs - old.startMs).abs();
      final int bestDt = (best.startMs - old.startMs).abs();
      if (dt < bestDt ||
          (dt == bestDt &&
              (c.cueId - old.cueId).abs() < (best.cueId - old.cueId).abs())) {
        best = c;
      }
    }
    return best;
  }

  /// 新章的学习单位总数（越界 = 0）。
  int studyUnitCountAfter(int section) =>
      section >= 0 && section < after.chapters.length
      ? after.chapters[section].studyUnitCount
      : 0;

  /// 旧章的学习单位总数（越界 = 0）。
  int studyUnitCountBefore(int section) =>
      section >= 0 && section < before.chapters.length
      ? before.chapters[section].studyUnitCount
      : 0;

  /// 旧正文 [section] 章内学习单位偏移 [offset] 迁到新正文。旧正文里没有这一章、或两份
  /// 正文都没有句子时返回 null（无从迁移，调用方保留原值）。
  RemappedBodyOffset? remap(int section, int offset) {
    if (section < 0 || section >= before.chapters.length) return null;
    if (!after.hasCues) return null;
    final List<BodyCue> cues = before.chapters[section].cues;
    // 章内没有句子（空章）：当作下一句之前，落到它的新位置。
    if (cues.isEmpty) {
      final BodyCue? next = _firstCueFrom(section + 1);
      return next == null ? _bookStart() : _sentenceStart(next);
    }
    // 偏移在第一句之前（章标题）：落到这一句的新位置的句首（新章章首时取 0，标题也在）。
    if (offset < cues.first.studyStart) return _sentenceStart(cues.first);
    BodyCue anchor = cues.first;
    for (final BodyCue cue in cues) {
      if (cue.studyStart > offset) break;
      anchor = cue;
    }
    final ({BodyCue? cue, bool same}) target = _target[anchor]!;
    final BodyCue? moved = target.cue;
    if (moved == null) return _bookStart();
    if (!target.same) {
      return RemappedBodyOffset(
        section: moved.section,
        offset: moved.studyStart,
        sameSentence: false,
      );
    }
    final int delta = offset - anchor.studyStart;
    return RemappedBodyOffset(
      section: moved.section,
      offset:
          moved.studyStart +
          (delta < moved.studyLength ? delta : moved.studyLength),
      sameSentence: true,
    );
  }

  /// 区间 `[offset, offset + length)` 迁到新正文：起点照 [remap]；首尾两句都还在、落在同一
  /// 新章时长度按新坐标重算，否则保留原长度。
  ({RemappedBodyOffset start, int? length})? remapSpan(
    int section,
    int offset,
    int? length,
  ) {
    final RemappedBodyOffset? start = remap(section, offset);
    if (start == null) return null;
    if (length == null || length <= 0) return (start: start, length: length);
    final RemappedBodyOffset? last = remap(section, offset + length - 1);
    if (last != null &&
        start.sameSentence &&
        last.sameSentence &&
        last.section == start.section &&
        last.offset >= start.offset) {
      return (start: start, length: last.offset + 1 - start.offset);
    }
    return (start: start, length: length);
  }

  RemappedBodyOffset _sentenceStart(BodyCue old) {
    final ({BodyCue? cue, bool same}) target = _target[old]!;
    final BodyCue? moved = target.cue;
    if (moved == null) return _bookStart();
    final bool firstInChapter = identical(
      after.chapters[moved.section].cues.first,
      moved,
    );
    return RemappedBodyOffset(
      section: moved.section,
      offset: firstInChapter ? 0 : moved.studyStart,
      sameSentence: target.same,
    );
  }

  BodyCue? _firstCueFrom(int section) {
    for (int s = section; s < before.chapters.length; s++) {
      if (before.chapters[s].cues.isNotEmpty) {
        return before.chapters[s].cues.first;
      }
    }
    return null;
  }

  static const RemappedBodyOffset _start = RemappedBodyOffset(
    section: 0,
    offset: 0,
    sameSentence: false,
  );

  RemappedBodyOffset _bookStart() => _start;
}

// ── 锚点表登记 ───────────────────────────────────────────────────────────────

/// 存「章 + 章内偏移」书内锚点、要随字幕书正文重建按句子迁移的表。每一项在
/// [remapSubtitleBodyAnchors] 的 `switch` 里有自己的处理器（穷尽，漏了编译不过）。
enum SubtitleBodyAnchorTable {
  /// 阅读位置（键 = 正文 `epub_books.uid`；0..10000 章内分数 + 精确学习单位偏移）。经书级
  /// 进度仓 [ReaderProgressStore] 的 [RelocatedProgressWrite] 落库（单一写者）。
  readerPositions('reader_positions'),

  /// 书签（键 = 正文 uid；同阅读位置的两套坐标；页码是旧章的，迁移后清空）。
  bookmarks('bookmarks'),

  /// 收藏句 / 高亮（键 = 正文 bookKey；学习单位偏移 + 长度；书域来源）。锚点是跨设备内容
  /// 键的一部分，经 [FavoriteSentenceRepository.relocateAnchor] 连墓碑一起改。
  favoriteSentences('favorite_sentences'),

  /// 收藏词的原句锚点（键 = 正文 bookKey；`sourceType = book`；设备本地）。
  favoriteWords('favorite_words'),

  /// 制卡历史（键 = 正文 bookKey；书域来源；学习单位偏移 + 长度）。
  minedSentences('mined_sentences');

  const SubtitleBodyAnchorTable(this.sqlName);

  /// 库里的表名。
  final String sqlName;
}

/// 有 `section_index` 列、但**不**随字幕书正文重建迁移的表，及原因。
const Map<String, String> kSubtitleBodyAnchorTablesNotRemapped =
    <String, String>{
      'progress_only_books':
          '互联 host 上「只存进度」的书：只给不在本机书库里的书（典型是 .mokuro 漫画卷）记'
          '进度，字幕书的正文一定在书库里，不会有这里的行',
    };

/// 收藏句 / 制卡历史里坐标是书内字符偏移的来源（视频 / 音乐同名列存的是毫秒，不迁）。
const Set<String> _bookDomainSources = <String>{
  kFavoriteSentenceSourceBook,
  kFavoriteSentenceSourceAudiobook,
  kFavoriteSentenceSourceLyrics,
};

/// 一次迁移的结果：每张表迁了几条、其中几条那句已不在（落到前一句）。
final class SubtitleBodyAnchorRemapReport {
  final Map<SubtitleBodyAnchorTable, int> moved =
      <SubtitleBodyAnchorTable, int>{};
  final Map<SubtitleBodyAnchorTable, int> fellBack =
      <SubtitleBodyAnchorTable, int>{};

  void _count(SubtitleBodyAnchorTable table, RemappedBodyOffset to) {
    moved[table] = (moved[table] ?? 0) + 1;
    if (!to.sameSentence) fellBack[table] = (fellBack[table] ?? 0) + 1;
  }

  @override
  String toString() =>
      'moved=${{for (final MapEntry<SubtitleBodyAnchorTable, int> e in moved.entries) e.key.sqlName: e.value}} '
      'fellBack=${{for (final MapEntry<SubtitleBodyAnchorTable, int> e in fellBack.entries) e.key.sqlName: e.value}}';
}

int _fractionOf(int offset, int count) {
  if (count <= 0) return 0;
  final int f = (offset * 10000 / count).round();
  return f < 0 ? 0 : (f > 10000 ? 10000 : f);
}

int _offsetOfFraction(int fraction, int count) =>
    (fraction.clamp(0, 10000) * count / 10000).floor();

/// 把正文 [bookUid] / [bookKey] 的全部书内锚点按 [remapper] 迁到新正文。每张登记的表
/// 各自迁移、各自记日志；一张表失败不挡其余的表。
Future<SubtitleBodyAnchorRemapReport> remapSubtitleBodyAnchors({
  required FushiDatabase db,
  required String bookUid,
  required String bookKey,
  required SubtitleBodyAnchorRemapper remapper,
}) async {
  final SubtitleBodyAnchorRemapReport report = SubtitleBodyAnchorRemapReport();
  void logFallback(
    SubtitleBodyAnchorTable table,
    Object id,
    RemappedBodyOffset to,
  ) {
    if (to.sameSentence) return;
    fushiDebugPrint(
      '[fushi-import] subtitle body anchor fell back to previous sentence '
      'table=${table.sqlName} id=$id book=$bookKey '
      '-> section=${to.section} offset=${to.offset}',
    );
  }

  for (final SubtitleBodyAnchorTable table in SubtitleBodyAnchorTable.values) {
    try {
      switch (table) {
        case SubtitleBodyAnchorTable.readerPositions:
          if (bookUid.isEmpty) break;
          final ReaderProgressStore store = ReaderProgressStore(db);
          final ReaderPosition? pos = await store.findByBookUid(bookUid);
          if (pos == null) break;
          final int? exact = pos.charOffset;
          final int offset = exact != null && exact >= 0
              ? exact
              : _offsetOfFraction(
                  pos.normCharOffset,
                  remapper.studyUnitCountBefore(pos.sectionIndex),
                );
          final RemappedBodyOffset? to = remapper.remap(
            pos.sectionIndex,
            offset,
          );
          if (to == null) break;
          final ReaderProgressOutcome outcome = await store.commit(
            RelocatedProgressWrite(
              bookUid: bookUid,
              sectionIndex: to.section,
              normCharOffset: _fractionOf(
                to.offset,
                remapper.studyUnitCountAfter(to.section),
              ),
              charAnchor: ReaderCharAnchor.exact(to.offset),
              expectedUpdatedAt: pos.updatedAt,
            ),
          );
          if (outcome.written) {
            report._count(table, to);
            logFallback(table, bookUid, to);
          }
        case SubtitleBodyAnchorTable.bookmarks:
          if (bookUid.isEmpty) break;
          final List<BookmarkRow> rows =
              await (db.select(db.bookmarks)..where(
                    (t) => t.bookUid.equals(bookUid) & t.chapterKey.isNull(),
                  ))
                  .get();
          for (final BookmarkRow row in rows) {
            final int offset = row.charOffset >= 0
                ? row.charOffset
                : _offsetOfFraction(
                    row.normCharOffset,
                    remapper.studyUnitCountBefore(row.sectionIndex),
                  );
            final RemappedBodyOffset? to = remapper.remap(
              row.sectionIndex,
              offset,
            );
            if (to == null) continue;
            final int n =
                await (db.update(db.bookmarks)..where(
                      (t) =>
                          t.id.equals(row.id) &
                          t.sectionIndex.equals(row.sectionIndex) &
                          t.normCharOffset.equals(row.normCharOffset) &
                          t.charOffset.equals(row.charOffset),
                    ))
                    .write(
                      BookmarksCompanion(
                        sectionIndex: Value<int>(to.section),
                        normCharOffset: Value<int>(
                          _fractionOf(
                            to.offset,
                            remapper.studyUnitCountAfter(to.section),
                          ),
                        ),
                        charOffset: Value<int>(to.offset),
                        // 页码是旧章分页的结果，新章里没有意义；阅读器下次按字符锚重算。
                        pageInChapter: const Value<int?>(null),
                        totalPagesInChapter: const Value<int?>(null),
                      ),
                    );
            if (n > 0) {
              report._count(table, to);
              logFallback(table, row.id, to);
            }
          }
        case SubtitleBodyAnchorTable.favoriteSentences:
          if (bookKey.isEmpty) break;
          final FavoriteSentenceRepository repo = FavoriteSentenceRepository(
            db,
          );
          final List<FavoriteSentenceRow> rows = await db
              .getFavoriteSentenceRowsAnchoredInBook(
                bookKey,
                sources: _bookDomainSources,
              );
          for (final FavoriteSentenceRow row in rows) {
            final ({RemappedBodyOffset start, int? length})? to = remapper
                .remapSpan(
                  row.sectionIndex!,
                  row.normCharOffset!,
                  row.normCharLength,
                );
            if (to == null) continue;
            if (await repo.relocateAnchor(
              row,
              sectionIndex: to.start.section,
              normCharOffset: to.start.offset,
              normCharLength: to.length,
            )) {
              report._count(table, to.start);
              logFallback(table, row.id, to.start);
            }
          }
        case SubtitleBodyAnchorTable.favoriteWords:
          if (bookKey.isEmpty) break;
          final List<FavoriteWordRow> rows =
              await (db.select(db.favoriteWords)..where(
                    (t) =>
                        t.bookKey.equals(bookKey) &
                        t.sourceType.equals(kStatSourceBook) &
                        t.sectionIndex.isNotNull() &
                        t.normCharOffset.isNotNull(),
                  ))
                  .get();
          for (final FavoriteWordRow row in rows) {
            final ({RemappedBodyOffset start, int? length})? to = remapper
                .remapSpan(
                  row.sectionIndex!,
                  row.normCharOffset!,
                  row.normCharLength,
                );
            if (to == null) continue;
            final int n =
                await (db.update(db.favoriteWords)..where(
                      (t) =>
                          t.id.equals(row.id) &
                          t.sectionIndex.equals(row.sectionIndex!) &
                          t.normCharOffset.equals(row.normCharOffset!),
                    ))
                    .write(
                      FavoriteWordsCompanion(
                        sectionIndex: Value<int?>(to.start.section),
                        normCharOffset: Value<int?>(to.start.offset),
                        normCharLength: Value<int?>(to.length),
                      ),
                    );
            if (n > 0) {
              report._count(table, to.start);
              logFallback(table, row.id, to.start);
            }
          }
        case SubtitleBodyAnchorTable.minedSentences:
          if (bookKey.isEmpty) break;
          final List<MinedSentenceRow> rows =
              await (db.select(db.minedSentences)..where(
                    (t) =>
                        t.bookKey.equals(bookKey) &
                        t.source.isIn(_bookDomainSources) &
                        t.sectionIndex.isNotNull() &
                        t.normCharOffset.isNotNull(),
                  ))
                  .get();
          for (final MinedSentenceRow row in rows) {
            final ({RemappedBodyOffset start, int? length})? to = remapper
                .remapSpan(
                  row.sectionIndex!,
                  row.normCharOffset!,
                  row.normCharLength,
                );
            if (to == null) continue;
            final int n =
                await (db.update(db.minedSentences)..where(
                      (t) =>
                          t.id.equals(row.id) &
                          t.sectionIndex.equals(row.sectionIndex!) &
                          t.normCharOffset.equals(row.normCharOffset!),
                    ))
                    .write(
                      MinedSentencesCompanion(
                        sectionIndex: Value<int?>(to.start.section),
                        normCharOffset: Value<int?>(to.start.offset),
                        normCharLength: Value<int?>(to.length),
                      ),
                    );
            if (n > 0) {
              report._count(table, to.start);
              logFallback(table, row.id, to.start);
            }
          }
      }
    } on Exception catch (e, stack) {
      engineLog.log('remapSubtitleBodyAnchors.${table.sqlName}', e, stack);
    }
  }
  return report;
}
