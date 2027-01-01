import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_toc_json.dart';
import 'package:fushi_engine/media/collections/book_series_key.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show readingRestartsOnOpen;
import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/detail/book_detail_source.dart';
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_entry.dart'
    show mangaHasAudio;
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi/src/pages/implementations/media_item_stats_dialog.dart'
    show MediaItemStatsSummary, MediaItemStatsTarget, summarizeMediaItemStats;
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/shelf_ordering.dart'
    show deriveSeriesDefaultName;

/// 「阅读记录」卡的数据：总量 + 最近 14 天每天的阅读时长。
@immutable
class BookReadingStats {
  const BookReadingStats({
    required this.totalMs,
    required this.dayKeys,
    required this.dayMs,
    required this.lookups,
    required this.cards,
    this.perHour,
    this.perHourIsPages = false,
  });

  final int totalMs;

  /// 最近 14 个统计日，升序；[dayMs] 与它等长。
  final List<String> dayKeys;
  final List<int> dayMs;
  final int lookups;
  final int cards;

  /// 每小时读多少（字；[perHourIsPages] 时是页）；样本不足为 null。
  final double? perHour;
  final bool perHourIsPages;
}

/// 目录的一行。
@immutable
class BookTocEntry {
  const BookTocEntry({
    required this.title,
    required this.sectionIndex,
    required this.characters,
    required this.state,
    this.depth = 0,
  });

  final String title;

  /// 层级（0 = 顶层）；后面紧跟着更深的行就是它的子项。
  final int depth;

  /// 点这一行跳到的 spine 章下标。
  final int sectionIndex;

  /// 含子项。
  final int characters;

  /// 卷与它下面的章都可能是「读到这里」。
  final BookTocState state;
}

enum BookTocState { read, current, unread }

/// 「同系列」的一卷。
@immutable
class BookSeriesVolume {
  const BookSeriesVolume({
    required this.bookKey,
    required this.title,
    required this.volume,
    required this.state,
    required this.isCurrent,
    required this.extractDir,
    required this.coverPath,
  });

  final String bookKey;
  final String title;
  final num? volume;
  final BookTocState state;

  /// 就是正在看详情的这一卷。
  final bool isCurrent;
  final String extractDir;
  final String? coverPath;
}

/// 漫画卷**读过的**页（0 .. 读到的那一页），按页序。没读到的页不进这份数据，界面
/// 就不可能把后面的画面剧透出来。
@immutable
class BookReadPages {
  const BookReadPages(this.files);

  final List<File> files;
}

/// 详情页在书架快照与刮削资料之外要的那些：阅读记录、进度、目录、收藏句、同系列、
/// 读过的页。全部现读现算，页面不存镜像。
@immutable
class BookDetailExtras {
  const BookDetailExtras({
    this.stats,
    this.remaining,
    this.totalCharacters = 0,
    this.pageCount = 0,
    this.currentPage,
    this.currentSectionTitle,
    this.completedAt,
    this.toc = const <BookTocEntry>[],
    this.favorites = const <FavoriteSentence>[],
    this.series = const <BookSeriesVolume>[],
    this.readPages,
    this.hasAudio = false,
    this.librarySource,
  });

  static const BookDetailExtras empty = BookDetailExtras();

  final BookReadingStats? stats;

  /// 按阅读速度估的剩余时长；没有速度样本 / 没有篇幅时 null。
  final Duration? remaining;
  final int totalCharacters;

  /// 按页计的书（漫画 / PDF）的页数；流式书为 0。
  final int pageCount;

  /// 读到第几页（1 起，按页计的书）。
  final int? currentPage;
  final String? currentSectionTitle;
  final DateTime? completedAt;
  final List<BookTocEntry> toc;
  final List<FavoriteSentence> favorites;
  final List<BookSeriesVolume> series;
  final BookReadPages? readPages;

  /// 已经配了有声书 / 有声漫画（入口写「更换」）。
  final bool hasAudio;

  /// 从哪个来源扫进来的（详情页的「位置」「重新扫描来源」「查看来源」）；手动导入的为
  /// null。
  final BookLibrarySource? librarySource;
}

/// 估时长至少要的阅读样本：再短的样本算出来的速度不可信。
const int _kMinPaceSampleMs = 10 * 60 * 1000;

/// 读 [bookKey] 这本书的 [BookDetailExtras]。[statKeys] 是它在统计域里的其它身份
/// （字幕书的 uid）。
Future<BookDetailExtras> loadBookDetailExtras(
  FushiDatabase db, {
  required String bookKey,
  required String title,
  Set<String> statKeys = const <String>{},
  DateTime? now,
}) async {
  final EpubBookRow? row = bookKey.isEmpty
      ? null
      : await db.getEpubBook(bookKey);
  final StatWindow window = StatWindow(
    now ?? DateTime.now(),
    await db.resolveActiveStatCalendar(),
  );
  final StatFacts facts = await loadVisibleStatFacts(db, includeCounters: true);
  final MediaItemStatsTarget target = MediaItemStatsTarget(
    mediaKind: kActivityMediaBook,
    mediaKeys: <String>{
      if (bookKey.isNotEmpty) bookKey,
      if (row != null && row.uid.isNotEmpty) row.uid,
      ...statKeys,
    },
    title: title,
  );
  final bool paged =
      row != null && BookFormat.parseOrEpub(row.format) != BookFormat.epub;
  final _Pace own = _Pace();
  final _Pace overall = _Pace();
  final List<String> dayKeys = window.lastDayKeys(14);
  final Map<String, int> msByDay = <String, int>{};
  for (final StatFact f in facts.dailyBooks) {
    if (row != null && f.format == row.format) overall.add(f, paged: paged);
    if (!target.owns(
      mediaKind: f.mediaKind,
      mediaKey: f.mediaKey,
      title: f.title,
    )) {
      continue;
    }
    own.add(f, paged: paged);
    msByDay[f.dateKey] = (msByDay[f.dateKey] ?? 0) + f.ms;
  }
  final MediaItemStatsSummary summary = summarizeMediaItemStats(
    facts,
    target,
    window: window,
  );
  final BookReadingStats? stats =
      summary.totalMs <= 0 && summary.lookups == 0 && summary.cards == 0
      ? null
      : BookReadingStats(
          totalMs: summary.totalMs,
          dayKeys: dayKeys,
          dayMs: <int>[for (final String k in dayKeys) msByDay[k] ?? 0],
          lookups: summary.lookups,
          cards: summary.cards,
          perHour: own.perHour,
          perHourIsPages: paged,
        );
  if (row == null) return BookDetailExtras(stats: stats);

  final bool manga = BookFormat.parseOrEpub(row.format) == BookFormat.manga;
  final ReaderPosition? position = row.uid.isEmpty
      ? null
      : await ReaderProgressStore(db).findByBookUid(row.uid);
  final bool markedRead = row.completedAt != null;
  final List<int> chars = paged
      ? const <int>[]
      : bookSectionCharacters(row.chaptersJson);
  final int total = chars.fold(0, (int a, int b) => a + b);
  final int section = position?.sectionIndex ?? 0;
  int done = 0;
  if (paged) {
    done = position == null ? 0 : math.min(section + 1, row.chapterCount);
  } else if (position != null) {
    for (int i = 0; i < section && i < chars.length; i++) {
      done += chars[i];
    }
    if (section < chars.length) {
      done += chars[section] * position.normCharOffset ~/ 10000;
    }
  }
  // 重读到一半的书按在读算剩余时长与目录，与主按钮的「继续」同一判据。
  final bool completed = paged
      ? readingRestartsOnOpen(
          completed: markedRead,
          position: done,
          duration: row.chapterCount,
          lastScreenUnits: manga ? 2 : 1,
        )
      : readingRestartsOnOpen(
          completed: markedRead,
          position: done,
          duration: total,
        );
  final double? pace = own.perHour ?? overall.perHour;
  final int left = (paged ? row.chapterCount : total) - done;
  final List<BookTocEntry> toc = paged
      ? const <BookTocEntry>[]
      : bookTocEntries(
          chaptersJson: row.chaptersJson,
          tocJson: row.tocJson,
          characters: chars,
          currentSection: position?.sectionIndex,
          completed: completed,
        );
  return BookDetailExtras(
    stats: stats,
    remaining: completed || left <= 0 || pace == null
        ? null
        : Duration(milliseconds: (left / pace * 3600000).round()),
    totalCharacters: total,
    pageCount: paged ? row.chapterCount : 0,
    currentPage: paged && position != null ? done : null,
    currentSectionTitle: toc
        .where((BookTocEntry e) => e.state == BookTocState.current)
        .lastOrNull
        ?.title,
    completedAt: row.completedAt,
    toc: toc,
    favorites: <FavoriteSentence>[
      for (final FavoriteSentence f in await FavoriteSentenceRepository(
        db,
      ).getAll())
        if (f.bookKey == bookKey && f.text.trim().isNotEmpty) f,
    ],
    series: await _loadSeries(db, row),
    readPages: manga && position != null
        ? await _loadReadPages(row, markedRead ? row.chapterCount : done)
        : null,
    hasAudio: manga
        ? await mangaHasAudio(db, bookKey)
        : await AudiobookRepository(db).registrationForBook(bookKey) != null,
    librarySource: await loadBookLibrarySource(db, row),
  );
}

class _Pace {
  int ms = 0;
  int units = 0;

  void add(StatFact f, {required bool paged}) {
    final int n = paged ? f.pages : f.chars;
    if (n <= 0 || f.ms <= 0) return;
    ms += f.ms;
    units += n;
  }

  double? get perHour => ms < _kMinPaceSampleMs || units <= 0
      ? null
      : units / (ms / Duration.millisecondsPerHour);
}

/// 每章字数，与 `chaptersJson` 数组同序；读不出的章记 0（与书架
/// `EpubBookShelfRow.sectionChars` 同口径）。
List<int> bookSectionCharacters(String chaptersJson) => <int>[
  for (final Object? c in _decodeList(chaptersJson))
    switch (c) {
      {'characters': final int n} => n,
      _ => 0,
    },
];

List<Object?> _decodeList(String? raw) {
  if (raw == null || raw.isEmpty) return const <Object?>[];
  try {
    final Object? v = jsonDecode(raw);
    return v is List ? v : const <Object?>[];
  } on FormatException {
    return const <Object?>[];
  }
}

/// 目录行（先序，层级在 [BookTocEntry.depth]）：`tocJson` 的每一项按 href 落到 spine 章，
/// 字数算到下一个同级或更浅的目录项为止。指不到正文的项不出行，子项提到它的层级；与上
/// 一项落在同一章的小节不出行——卷与它的第一章同在一个文件里时两行都留。伴屏的章节表也
/// 用它。
List<BookTocEntry> bookTocEntries({
  required String chaptersJson,
  required String? tocJson,
  required List<int> characters,
  required int? currentSection,
  required bool completed,
}) {
  final EpubBook book = EpubBook(
    title: '',
    rootDirectory: '',
    chapters: <EpubChapter>[
      for (final (int i, Object? c) in _decodeList(chaptersJson).indexed)
        EpubChapter(
          id: '$i',
          href: switch (c) {
            {'href': final String h} => h,
            _ => '',
          },
          mediaType: '',
          html: '',
          spineIndex: i,
        ),
    ],
  );
  final List<({String title, int start, int depth})> rows =
      <({String title, int start, int depth})>[];
  void collect(List<EpubTocItem> items, int depth, {int? parentStart}) {
    // 子项不全在父项那一个文件里：父项是卷，第一章与它同一个文件也是单独一章。
    final bool spansFiles =
        parentStart != null &&
        items.any(
          (EpubTocItem e) => book.chapterIndexForHref(e.href) > parentStart,
        );
    for (final (int i, EpubTocItem item) in items.indexed) {
      final String title = item.label.trim();
      final int start = book.chapterIndexForHref(item.href);
      final bool listed =
          title.isNotEmpty &&
          start >= 0 &&
          (rows.isEmpty ||
              start > rows.last.start ||
              (i == 0 && spansFiles && start == parentStart));
      if (listed) rows.add((title: title, start: start, depth: depth));
      collect(
        item.children,
        listed ? depth + 1 : depth,
        parentStart: listed ? start : null,
      );
    }
  }

  collect(decodeEpubTocJson(tocJson), 0);
  return <BookTocEntry>[
    for (final (int i, ({String title, int start, int depth}) row)
        in rows.indexed)
      () {
        final int start = row.start;
        final int end =
            rows
                .skip(i + 1)
                .where(
                  (({String title, int start, int depth}) r) =>
                      r.depth <= row.depth,
                )
                .firstOrNull
                ?.start ??
            math.max(start + 1, characters.length);
        int chars = 0;
        for (int s = start; s < end && s < characters.length; s++) {
          chars += characters[s];
        }
        return BookTocEntry(
          title: row.title,
          sectionIndex: start,
          characters: chars,
          depth: row.depth,
          state: completed || (currentSection != null && end <= currentSection)
              ? BookTocState.read
              : currentSection != null && start <= currentSection
              ? BookTocState.current
              : BookTocState.unread,
        );
      }(),
  ];
}

/// 本书所在合集里的书（合集内顺序）；不在合集里 / 只有它自己时为空。上锁的卷不列。
Future<List<BookSeriesVolume>> _loadSeries(
  FushiDatabase db,
  EpubBookRow row,
) async {
  final Map<String, int> collections = await db.getPrimaryCollectionIdByEntry(
    kinds: <MediaKind>{MediaKind.epub},
  );
  final int? id = collections['${MediaKind.epub.dbValue}|${row.uid}'];
  if (id == null) return const <BookSeriesVolume>[];
  final List<String> uids = <String>[
    for (final MediaCollectionItemRow m in await db.getCollectionItems(id))
      if (MediaKind.tryParse(m.mediaType) == MediaKind.epub) m.entryKey,
  ];
  if (uids.length < 2) return const <BookSeriesVolume>[];
  final MediaVisibility visibility = await MediaVisibility.load(db);
  final Map<String, EpubBookMeta> metas = <String, EpubBookMeta>{
    for (final EpubBookMeta m in await db.getEpubBookMetas(uids: uids))
      if (m.uid == row.uid || !visibility.hidesBook(m.bookKey)) m.uid: m,
  };
  final ReaderProgressStore progress = ReaderProgressStore(db);
  final bool manga = BookFormat.parseOrEpub(row.format) == BookFormat.manga;
  final List<BookSeriesVolume> out = <BookSeriesVolume>[];
  for (final String uid in uids) {
    final EpubBookMeta? m = metas[uid];
    // 小说与漫画混在一个合集里时只列同一种：「第 N 卷」要能接着读。
    if (m == null ||
        (BookFormat.parseOrEpub(m.format) == BookFormat.manga) != manga) {
      continue;
    }
    final EpubBookShelfRow? shelf = (await db.getEpubBookShelfRows(
      bookKey: m.bookKey,
    )).firstOrNull;
    // 改名是覆盖层，不写 `epub_books.title`：卷名、卷号都从显示名取，与页头一致。
    final String shown = displayTitleForBook(
      bookKey: m.bookKey,
      rawTitle: m.title,
    );
    out.add(
      BookSeriesVolume(
        bookKey: m.bookKey,
        title: shown,
        volume: parseBookSeriesKey(shown)?.volume,
        state: m.completedAt != null
            ? BookTocState.read
            : await progress.findByBookUid(uid) != null
            ? BookTocState.current
            : BookTocState.unread,
        isCurrent: uid == row.uid,
        extractDir: rootRegistry.localPathOrEmpty(m.extractDir),
        coverPath: shelf?.coverPath,
      ),
    );
  }
  return out.length < 2 ? const <BookSeriesVolume>[] : out;
}

/// 读过的页；页清单读不出来（文件不在了 / 写坏了）时只缺这一块，记诊断。
Future<BookReadPages?> _loadReadPages(EpubBookRow row, int readCount) async {
  final String dir = rootRegistry.localPathOrEmpty(row.extractDir);
  if (dir.isEmpty || row.epubPath.isEmpty || readCount <= 0) return null;
  final MokuroPayload payload;
  try {
    payload = await readMangaJsonInBackground(p.join(dir, row.epubPath));
  } on FileSystemException catch (e, st) {
    ErrorLogService.instance.log('book_detail', 'read pages failed: $e', st);
    return null;
  } on FormatException catch (e, st) {
    ErrorLogService.instance.log('book_detail', 'read pages failed: $e', st);
    return null;
  }
  final String root = MangaStorage.imagesDirectory(dir).path;
  final List<File> files = <File>[
    for (final MokuroImage page in payload.images.take(readCount))
      File(
        MangaStorage.pageFileCandidate(
              root,
              MangaStorage.pageRelativePath(page.url),
            ) ??
            '',
      ),
  ];
  return files.isEmpty ? null : BookReadPages(files);
}

/// 书名拆成大标题 / 卷号 / 版本标签：「〇〇 24【特典版】」→ 〇〇、24、特典版。
/// 认不出卷号就整个书名当大标题，只摘掉【】。前面没有书名主干的【…】是书名自己的
/// （「【推しの子】 1」），原样留下。
({String title, num? volume, List<String> editions}) splitBookDetailTitle(
  String raw,
) {
  final RegExp brackets = RegExp(r'(?<=\S\s*)【([^】]*)】');
  final List<String> editions = <String>[
    for (final RegExpMatch m in brackets.allMatches(raw))
      if (m.group(1)!.trim().isNotEmpty) m.group(1)!.trim(),
  ];
  final String bare = raw
      .replaceAll(brackets, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final num? volume = parseBookSeriesKey(bare)?.volume;
  final String name = deriveSeriesDefaultName(<String>[bare], fallback: bare);
  return volume == null || name == bare
      ? (title: bare, volume: null, editions: editions)
      : (title: name, volume: volume, editions: editions);
}
