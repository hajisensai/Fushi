/// 书架上一本书相对它的来源原件 / 受管内容的状况（拍板台 1DaVBFXQEIb、1DaVBFXQEIc）。
///
/// 两件事，全部由库里已有的事实 + 一次探盘**派生**，不另存状态：
/// - **原件已变更**：来源成员行 `state = changed`（扫描记下的，见
///   `SourceEntryState.changed`）——库里的内容还是旧那份，等用户手动「从原件刷新」；
/// - **不可用**：开书必需的受管内容不在了（`bookManagedContentIntact`，与扫描修复、导入
///   就地恢复同一判据），按「原件现在拿不拿得到」分原因（[BookUnavailableReason]）。
///
/// 有声书登记的音频不在（「引用原地」来源掉线 / 原件被删）不在这里：那是配对字幕书行上
/// 的事实，书架已有「音频文件丢失」判定（`SrtBookRepository.probeMissingAudioUids`）与
/// 「重新定位 / 不再提示」的出路，正文照常能读。
///
/// 探盘只在这里做一遍（每本书两三次 stat），由调用方按书单变化 / 扫描结束触发并缓存
/// 结果；书卡 build 只查表，不逐卡探盘。
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/epub/book_content_restore.dart';
import 'package:fushi_engine/media/source_library/book_library_prune.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';

/// 一本书打不开的原因（受管内容已不在时）。
enum BookUnavailableReason {
  /// 它的来源现在读不到（本地来源根目录不存在：SD 卡 / 同步盘 / 外接盘没挂上）。
  /// 来源回来后重新扫描即可从原件重建。
  sourceOffline,

  /// 来源读得到，但原件已不在来源里。
  originalMissing,

  /// 原件还在来源里：重新扫描这个来源就能从原件重建（BUG-5569）。
  needsRescan,

  /// 不是来源扫描进来的书（手动导入等）：只能重新导入原件，同名导入会恢复到原条目。
  needsReimport,
}

/// 一本书的状况；两项都没有的书不进结果表。
class BookSourceCondition {
  const BookSourceCondition({this.unavailable, this.changedSourceId});

  /// 非 null = 这本书现在打不开，以及为什么。
  final BookUnavailableReason? unavailable;

  /// 非 null = 这个来源里的原件在入库之后被换过（`media_sources.id`，「从原件刷新」
  /// 的作用对象）。
  final int? changedSourceId;

  /// 原件在入库之后被换过、库里内容还没刷新。
  bool get sourceChanged => changedSourceId != null;
}

/// 全库书（EPUB / PDF / 漫画行）的状况表：`book_key` → 状况。没有任何状况的书不在表里。
///
/// [exists]：探「路径上有没有东西」的替身（测试用）；默认现探文件系统。
Future<Map<String, BookSourceCondition>> loadBookSourceConditions(
  FushiDatabase db, {
  bool Function(String path)? exists,
}) async {
  final bool Function(String path) present =
      exists ??
      (String path) =>
          FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
  final List<BookSourceRow> rows = await loadBookSourceRows(db);
  final Set<String> placeholders = await db.mangaIndexPlaceholderUids();
  final Map<int, MediaSourceRow> sources = <int, MediaSourceRow>{
    for (final MediaSourceRow s in await db.select(db.mediaSources).get())
      s.id: s,
  };
  final Map<String, List<SourceEntryRow>> claims =
      <String, List<SourceEntryRow>>{};
  final List<SourceEntryRow> primaries =
      await (db.select(db.sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.entryRole.equals(SourceEntryRole.primary.dbValue) &
                t.mediaUid.isNotNull(),
          ))
          .get();
  for (final SourceEntryRow entry in primaries) {
    (claims[entry.mediaUid!] ??= <SourceEntryRow>[]).add(entry);
  }
  final Map<int, bool> rootReachable = <int, bool>{};
  bool reachable(MediaSourceRow source) =>
      rootReachable[source.id] ??= present(source.rootPath);

  BookUnavailableReason reasonFor(BookSourceRow row) {
    final List<SourceEntryRow> mine = <SourceEntryRow>[
      for (final SourceEntryRow e
          in claims[row.uid] ?? const <SourceEntryRow>[])
        if (e.sourceId == row.sourceId) e,
    ];
    final MediaSourceRow? source = sources[row.sourceId];
    if (source == null || mine.isEmpty) {
      return BookUnavailableReason.needsReimport;
    }
    if (source.transport != 'local') {
      // 网络来源不在这里联网探：按最近一轮扫描的结论。
      return mine.any(
            (SourceEntryRow e) => e.state != SourceEntryState.missing.dbValue,
          )
          ? BookUnavailableReason.needsRescan
          : BookUnavailableReason.originalMissing;
    }
    if (!reachable(source)) return BookUnavailableReason.sourceOffline;
    return mine.any(
          (SourceEntryRow e) =>
              present(bookSourceAbsPath(source.rootPath, e.relPath)),
        )
        ? BookUnavailableReason.needsRescan
        : BookUnavailableReason.originalMissing;
  }

  // 打开时会自己向来源现取的漫画卷不是「不可用」：没下载过的占位行，以及「仅索引」来源
  // 下载过、内容又丢了的卷（重扫不会重建它，首开才下载）。原件不在来源里了照常报。
  bool fetchedOnOpen(BookSourceRow row) {
    final MediaSourceRow? source = sources[row.sourceId];
    return source != null &&
        row.format == BookFormat.manga.dbValue &&
        mangaContentFetchedOnOpen(
          sourceMetadata: placeholders.contains(row.uid)
              ? kRemoteMangaIndexMetadata
              : null,
          transport: source.transport,
          sourceConfigJson: source.configJson,
        );
  }

  final Map<String, BookSourceCondition> result =
      <String, BookSourceCondition>{};
  for (final BookSourceRow row in rows) {
    final bool intact = await bookManagedContentIntact(
      format: row.format,
      extractDir: row.extractDir,
      epubPath: row.epubPath,
    );
    int? changedSourceId;
    for (final SourceEntryRow e
        in claims[row.uid] ?? const <SourceEntryRow>[]) {
      if (e.sourceId == row.sourceId &&
          e.state == SourceEntryState.changed.dbValue) {
        changedSourceId = e.sourceId;
      }
    }
    BookUnavailableReason? unavailable = intact ? null : reasonFor(row);
    if (unavailable == BookUnavailableReason.needsRescan &&
        fetchedOnOpen(row)) {
      unavailable = null;
    }
    if (unavailable == null && changedSourceId == null) continue;
    result[row.bookKey] = BookSourceCondition(
      unavailable: unavailable,
      changedSourceId: changedSourceId,
    );
  }
  return result;
}
