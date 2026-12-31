/// 漫画书的识别状态层（只读磁盘与库，不碰 UI / AppModel）：每份 `manga.json` 识别了没有、
/// 一本书（在线作品按章 / 本地卷按卷）还剩哪些待识别目标。
///
/// 从 `manga_book_ocr.dart`（排 OCR 的 UI 路径，读 AppModel 解析引擎）拆出：导入后自动识别
/// （`manga_import_auto_ocr`，AppModel 装配期就 import）与 ctl 路由只要「还剩哪些目标」，
/// 不该为此经排队 UI 连进 AppModel 的 import 环（import_cycle_guard_test）。
/// `manga_book_ocr.dart` 原样 re-export 本文件。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi/src/media/manga/library/manga_chapter_storage.dart';
import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:path/path.dart' as p;

export 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart'
    show MangaOcrTarget;

/// 一份 `manga.json` 的识别状态：一个 block 都没有 = 还没识别过（[empty]）；
/// 读不出来单独一态（[unreadable]）——坏文件既不排进批量识别，也不当作「已有
/// 结果」去丢缓存重跑。
enum MangaOcrResultState { empty, hasResult, unreadable }

/// 读 [mangaJson] 的识别状态（见 [MangaOcrResultState]）。整份解析在后台 isolate 里，
/// 只带回这个枚举。
Future<MangaOcrResultState> readMangaOcrResultState(File mangaJson) =>
    runIsolateWithRoots(() => _readOcrResultState(mangaJson));

/// [readMangaOcrResultState] 的本体，批量探测（已在后台 isolate 里）直接调。
Future<MangaOcrResultState> _readOcrResultState(File mangaJson) async {
  try {
    return mangaOcrResultStateOf(
      MangaJsonDocument.scan(await mangaJson.readAsBytes()),
    );
  } on Object {
    return MangaOcrResultState.unreadable;
  }
}

/// [document] 的识别状态（[MangaOcrResultState.empty] / `hasResult`）：只看每页有没有
/// 块，不解码页内容。
MangaOcrResultState mangaOcrResultStateOf(MangaJsonDocument document) {
  bool empty = document.pageCount > 0;
  for (int i = 0; i < document.pageCount; i++) {
    empty &= !document.hasBlocks(i);
  }
  return empty ? MangaOcrResultState.empty : MangaOcrResultState.hasResult;
}

/// [chapterKeys] 里**已有识别结果**的章（章 `manga.json` 至少一个 block，
/// [MangaOcrResultState.hasResult]）。章节列表逐章「已识别文字」标识的唯一来源：
/// 直接读识别结果本身，不另存镜像状态（反馈 wCgL364tgM）。调用方只该传已下载的
/// 章——没下载的章没有 `manga.json`，读失败会被当作 [MangaOcrResultState.unreadable]
/// 排除。
///
/// 每章都要整份解析 `manga.json`（识别过的章带全部 blocks，常见几百 KB 到数
/// MB），已下载章一多就是几十 ms 以上：放后台 isolate 跑，不卡作品页。
Future<Set<String>> ocrCompletedChapterKeys(
  String bookDir,
  Iterable<String> chapterKeys,
) {
  final List<String> keys = chapterKeys.toList(growable: false);
  if (keys.isEmpty) return Future<Set<String>>.value(const <String>{});
  return runIsolateWithRoots(() => _ocrCompletedChapterKeys(bookDir, keys));
}

Future<Set<String>> _ocrCompletedChapterKeys(
  String bookDir,
  List<String> keys,
) async {
  final List<MangaOcrResultState> states =
      await Future.wait(<Future<MangaOcrResultState>>[
        for (final String key in keys)
          _readOcrResultState(
            mangaChapterJsonFile(mangaChapterDirectory(bookDir, key)),
          ),
      ]);
  return <String>{
    for (int i = 0; i < keys.length; i++)
      if (states[i] == MangaOcrResultState.hasResult) keys[i],
  };
}

/// 在线作品某一章的识别目标（章目录约定见 `manga_download_auto_ocr.dart`）。
MangaOcrTarget mangaChapterOcrTarget({
  required String bookKey,
  required String bookDir,
  required OnlineMangaLibraryEntry entry,
  required OnlineMangaChapter chapter,
  bool onlyMissing = true,
  String? language,
}) {
  final Directory chapterDir = mangaChapterDirectory(bookDir, chapter.key);
  return MangaOcrTarget(
    bookKey: bookKey,
    directory: chapterDir.path,
    mangaJsonPath: mangaChapterJsonFile(chapterDir).path,
    title: '${entry.series.title} ${mangaChapterDisplayName(chapter)}',
    onlyMissing: onlyMissing,
    language: language,
  );
}

/// 一个可识别单元（本地卷本身 / 在线作品的一个已下载章）和它当前的识别状态。
@immutable
class MangaOcrUnit {
  const MangaOcrUnit({required this.target, required this.state});

  /// 「只补还没识别的」形态的目标（`onlyMissing: true`）。
  final MangaOcrTarget target;

  final MangaOcrResultState state;
}

/// 一本漫画的识别状态：每个单元的 `manga.json` **只读一次**得出的结果。书卡 /
/// 多选 / 合集的「识别文字」、勾选面板、导入钩子、ctl 路由的「待识别目标」「可识别
/// 数」「整卷重跑目标」都从这一份派生，不各自再读一遍文件。
@immutable
class MangaBookOcrStatus {
  const MangaBookOcrStatus({
    required this.bookKey,
    required this.title,
    required this.units,
  });

  final String bookKey;
  final String title;

  /// 本地卷恰好一个（卷本身）；在线作品 = 已下载的章（旧到新）。未下载的章不在内，
  /// `manga.json` 读不出的单元在内（[MangaOcrResultState.unreadable]）。
  final List<MangaOcrUnit> units;

  /// 还没识别的目标（本地卷至多一个；在线作品是已下载且未识别的章）。
  List<MangaOcrTarget> get pending => <MangaOcrTarget>[
    for (final MangaOcrUnit unit in units)
      if (unit.state == MangaOcrResultState.empty) unit.target,
  ];

  bool get hasPending =>
      units.any((MangaOcrUnit unit) => unit.state == MangaOcrResultState.empty);

  /// 能识别的单元数（含已识别的）：本地卷 0 或 1，在线作品 = 已下载且读得出的章数。
  /// 0 = 这本没有可识别的内容（没下载 / `manga.json` 读不出）。
  int get recognizableCount => units
      .where(
        (MangaOcrUnit unit) => unit.state != MangaOcrResultState.unreadable,
      )
      .length;

  /// 识别目标。[force] 为假 = [pending]；为真 = 连已识别的部分也算进来，且目标带
  /// `onlyMissing: false`（丢掉逐页缓存整卷重跑，阅读器「重新识别本卷」同一语义）。
  /// 读不出的 `manga.json` 两种模式都跳过。
  List<MangaOcrTarget> targets({bool force = false}) {
    if (!force) return pending;
    return <MangaOcrTarget>[
      for (final MangaOcrUnit unit in units)
        if (unit.state != MangaOcrResultState.unreadable)
          MangaOcrTarget(
            bookKey: unit.target.bookKey,
            directory: unit.target.directory,
            mangaJsonPath: unit.target.mangaJsonPath,
            title: unit.target.title,
            onlyMissing: false,
            language: unit.target.language,
          ),
    ];
  }
}

/// 一个候选单元：目标 + 「是否已下载」要查的章（本地卷为 null，卷目录就是书目录）。
typedef _OcrUnitCandidate = ({
  MangaOcrTarget target,
  String? bookDir,
  String? chapterKey,
});

/// 后台 isolate 要读的一个单元：`manga.json` 路径；在线章另带书目录 + 章 key，
/// 「下没下载」与识别状态由同一次解析得出。
typedef _OcrUnitProbe = ({
  String mangaJsonPath,
  String? bookDir,
  String? chapterKey,
});

/// [row] 的候选单元（纯计算，不碰磁盘）：本地卷一个，在线作品每章一个（旧到新）。
List<_OcrUnitCandidate> _ocrUnitCandidates(EpubBookRow row) {
  // [row] 是书架行本身（不是章目录副本），extractDir 就是书目录。
  final String bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
  final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
    row.sourceMetadata,
  );
  if (entry == null) {
    return <_OcrUnitCandidate>[
      (
        target: MangaOcrTarget(
          bookKey: row.bookKey,
          directory: bookDir,
          mangaJsonPath: p.join(bookDir, row.epubPath),
          title: row.title,
          language: row.language,
        ),
        bookDir: null,
        chapterKey: null,
      ),
    ];
  }
  return <_OcrUnitCandidate>[
    for (final OnlineMangaChapter chapter in entry.chapters.reversed)
      (
        target: mangaChapterOcrTarget(
          bookKey: row.bookKey,
          bookDir: bookDir,
          entry: entry,
          chapter: chapter,
          language: row.language,
        ),
        bookDir: bookDir,
        chapterKey: chapter.key,
      ),
  ];
}

/// [row] 的全部识别单元（纯计算，不看下没下载）：本地卷一个，在线作品每章一个，按阅读
/// 顺序（旧到新）——`chapter` 参数的「第几章」就是在这张表里数的。
List<MangaOcrTarget> mangaOcrUnitTargets(EpubBookRow row) => <MangaOcrTarget>[
  for (final _OcrUnitCandidate unit in _ocrUnitCandidates(row)) unit.target,
];

/// 后台 isolate 入口：逐个单元读识别状态，未下载的章回 null。
Future<List<MangaOcrResultState?>> _probeOcrUnits(List<_OcrUnitProbe> probes) =>
    Future.wait(<Future<MangaOcrResultState?>>[
      for (final _OcrUnitProbe probe in probes) _probeOcrUnit(probe),
    ]);

Future<MangaOcrResultState?> _probeOcrUnit(_OcrUnitProbe probe) async {
  final String? bookDir = probe.bookDir;
  final String? chapterKey = probe.chapterKey;
  if (bookDir == null || chapterKey == null) {
    return _readOcrResultState(File(probe.mangaJsonPath));
  }
  // 「已下载」的判据本身就要解析这一章的 `manga.json`（见
  // [readDownloadedChapterPayload]）：判过关的那份直接拿来定识别状态。
  final MangaJsonDocument? document = readDownloadedChapterDocumentSync(
    mangaChapterDirectory(bookDir, chapterKey),
  );
  return document == null ? null : mangaOcrResultStateOf(document);
}

/// [rows]（每行都是漫画）各自的识别状态，顺序与 [rows] 一致。
///
/// 每个单元的 `manga.json` 只读、只解析一次；识别过的卷这份文件常见几百 KB 到数
/// MB，一套合集几十卷就是几十份——与 [ocrCompletedChapterKeys] 同样放后台 isolate，
/// 整批一次往返，不在 UI isolate 上逐卷解析。
Future<List<MangaBookOcrStatus>> readMangaOcrStatuses(
  Iterable<EpubBookRow> rows,
) async {
  final List<EpubBookRow> books = rows.toList(growable: false);
  if (books.isEmpty) return const <MangaBookOcrStatus>[];
  final List<List<_OcrUnitCandidate>> candidates = <List<_OcrUnitCandidate>>[
    for (final EpubBookRow row in books) _ocrUnitCandidates(row),
  ];
  final List<MangaOcrResultState?> states =
      await computeWithRoots(_probeOcrUnits, <_OcrUnitProbe>[
        for (final List<_OcrUnitCandidate> units in candidates)
          for (final _OcrUnitCandidate unit in units)
            (
              mangaJsonPath: unit.target.mangaJsonPath,
              bookDir: unit.bookDir,
              chapterKey: unit.chapterKey,
            ),
      ]);
  final List<MangaBookOcrStatus> statuses = <MangaBookOcrStatus>[];
  int next = 0;
  for (int i = 0; i < books.length; i++) {
    final List<MangaOcrUnit> units = <MangaOcrUnit>[];
    for (final _OcrUnitCandidate unit in candidates[i]) {
      final MangaOcrResultState? state = states[next++];
      if (state != null) {
        units.add(MangaOcrUnit(target: unit.target, state: state));
      }
    }
    statuses.add(
      MangaBookOcrStatus(
        bookKey: books[i].bookKey,
        title: books[i].title,
        units: units,
      ),
    );
  }
  return statuses;
}

/// [bookKeys]（保持给定顺序、去重）里每一本**漫画**的识别状态；不在库里的、不是
/// 漫画格式的直接略过。
Future<List<MangaBookOcrStatus>> loadMangaOcrStatusesForBooks(
  FushiDatabase database,
  Iterable<String> bookKeys,
) async {
  final List<EpubBookRow> rows = <EpubBookRow>[];
  for (final String bookKey in <String>{...bookKeys}) {
    final EpubBookRow? row = await database.getEpubBook(bookKey);
    if (row == null || row.format != BookFormat.manga.dbValue) continue;
    rows.add(row);
  }
  return readMangaOcrStatuses(rows);
}

/// [row] 这本漫画里**还没识别**的目标：在线作品 = 已下载且未识别的章（旧到新），
/// 本地卷 = 未识别的卷本身。已识别 / 未下载 / 读不出的都不在内。
Future<List<MangaOcrTarget>> pendingMangaOcrTargets(EpubBookRow row) =>
    mangaOcrTargetsForBook(row);

/// [pendingMangaOcrTargets] 的一般形态（[force] 见 [MangaBookOcrStatus.targets]）。
/// 未下载的章永远不在内。
Future<List<MangaOcrTarget>> mangaOcrTargetsForBook(
  EpubBookRow row, {
  bool force = false,
}) async {
  final List<MangaBookOcrStatus> statuses = await readMangaOcrStatuses(
    <EpubBookRow>[row],
  );
  return statuses.single.targets(force: force);
}
