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
/// 探盘只在这里做一遍（每本书两三次 stat）；书架订阅 [watchBookSourceConditions]，书卡
/// build 只查表，不逐卡探盘。
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';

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
}) async =>
    (await _probeConditions(db, exists: exists, onProbe: null))!.conditions;

/// [loadBookSourceConditions] 的活表：订阅时全量算一次并发出，之后书行
/// （`epub_books`）或来源成员表（`source_entries`）有写入就重算再发。
///
/// 导入 / 删除 / 就地恢复正文 / 回填来源改书行，扫描收尾与「从原件刷新」改成员行，都在
/// 这两张表上。用 `tableUpdates` 而不是书键 `.watch()` 流：状况取决于书行的内容，同键
/// 就地恢复正文（BUG-5569）后书键不变，只订书键会让「不可用」停在旧值；`tableUpdates`
/// 也不经 drift 的查询流缓存（BUG-1495 那类卸载时残留零延时 timer 的挂死）。
///
/// 扫描一个来源每入库一本书就写一次这两张表，逐次整表探盘是「新书数 × 书库」次 stat：
/// - 一次重算结束后 [interval] 内的写入合成一次（尾沿补算，最后一次写入不会漏）；
/// - 静默不到 [quietGap] 的连续写入里只重探**事实变了**的书，外加当前标着不可用的书
///   （同键恢复正文时书行的事实可以一字不变）；静默之后的第一次写入照旧全量重探，
///   盘上被外部动过的书在那时、以及重新订阅（用户刷新书架）时认出来。
///
/// 取消订阅会让做到一半的重算停在当前这本书上，不再探下一本。
Stream<Map<String, BookSourceCondition>> watchBookSourceConditions(
  FushiDatabase db, {
  bool Function(String path)? exists,
  Duration interval = const Duration(milliseconds: 500),
  Duration quietGap = const Duration(seconds: 5),
  @visibleForTesting void Function(String bookKey)? onProbe,
}) {
  final StreamController<Map<String, BookSourceCondition>> out =
      StreamController<Map<String, BookSourceCondition>>();
  final Stopwatch clock = Stopwatch()..start();
  StreamSubscription<Set<TableUpdate>>? updates;
  Timer? timer;
  _ConditionPass? previous;
  Duration? lastChange;
  Duration? lastPassEnd;
  bool probeAll = true;
  bool running = false;
  bool pending = false;

  Future<void> pass() async {
    timer = null;
    running = true;
    pending = false;
    final _ConditionPass? baseline = probeAll ? null : previous;
    probeAll = false;
    try {
      final _ConditionPass? next = await _probeConditions(
        db,
        exists: exists,
        previous: baseline,
        onProbe: onProbe,
        cancelled: () => out.isClosed,
      );
      if (next == null) return;
      final _ConditionPass? shown = previous;
      previous = next;
      // 结论没变就不再发：订阅方一收到新表就整页重建。
      if (!out.isClosed &&
          (shown == null ||
              !_sameConditions(shown.conditions, next.conditions))) {
        out.add(next.conditions);
      }
    } catch (e, stack) {
      previous = null;
      if (!out.isClosed) out.addError(e, stack);
    }
    running = false;
    lastPassEnd = clock.elapsed;
    if (pending && !out.isClosed) timer = Timer(interval, pass);
  }

  void onChanged(Set<TableUpdate> _) {
    final Duration now = clock.elapsed;
    final Duration? last = lastChange;
    lastChange = now;
    if (last == null || now - last >= quietGap) probeAll = true;
    pending = true;
    if (running || timer != null) return;
    final Duration? end = lastPassEnd;
    final Duration wait = end == null || last == null
        ? Duration.zero
        : interval - (now - end);
    if (wait <= Duration.zero) {
      unawaited(pass());
    } else {
      timer = Timer(wait, pass);
    }
  }

  out.onListen = () {
    updates = db
        .tableUpdates(
          TableUpdateQuery.onAllTables(
            <ResultSetImplementation<dynamic, dynamic>>[
              db.epubBooks,
              db.sourceEntries,
            ],
          ),
        )
        .listen(onChanged);
    unawaited(pass());
  };
  out.onCancel = () async {
    timer?.cancel();
    timer = null;
    final Future<void>? cancelled = updates?.cancel();
    unawaited(out.close());
    await cancelled;
  };
  return out.stream;
}

bool _sameConditions(
  Map<String, BookSourceCondition> a,
  Map<String, BookSourceCondition> b,
) =>
    a.length == b.length &&
    a.entries.every((MapEntry<String, BookSourceCondition> e) {
      final BookSourceCondition? other = b[e.key];
      return other != null &&
          other.unavailable == e.value.unavailable &&
          other.changedSourceId == e.value.changedSourceId;
    });

/// 一次重算的结果，连同每本书当时的事实（下一次增量重算据此判断要不要重探）。
typedef _ConditionPass = ({
  Map<String, BookSourceCondition> conditions,
  Map<String, String> factsByBookKey,
});

/// 算一遍状况表。[previous] 非空时，事实与上一遍相同、且上一遍没标不可用的书沿用上一遍
/// 的结论，不再探盘。[cancelled] 变成 true 之后不再探下一本，返回 null。
Future<_ConditionPass?> _probeConditions(
  FushiDatabase db, {
  required bool Function(String path)? exists,
  required void Function(String bookKey)? onProbe,
  _ConditionPass? previous,
  bool Function()? cancelled,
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

  // 一本书的状况由哪些库内事实决定（盘上的事实只能探）。
  String factsOf(BookSourceRow row) {
    final MediaSourceRow? source = sources[row.sourceId];
    return <Object?>[
      row.uid,
      row.format,
      row.extractDir,
      row.epubPath,
      row.sourceId,
      placeholders.contains(row.uid),
      source?.transport,
      source?.rootPath,
      source?.configJson,
      for (final SourceEntryRow e
          in claims[row.uid] ?? const <SourceEntryRow>[]) ...<Object?>[
        e.sourceId,
        e.relPath,
        e.state,
      ],
    ].join('\u0000');
  }

  final Map<String, BookSourceCondition> result =
      <String, BookSourceCondition>{};
  final Map<String, String> facts = <String, String>{};
  for (final BookSourceRow row in rows) {
    if (cancelled != null && cancelled()) return null;
    final String fact = facts[row.bookKey] = factsOf(row);
    if (previous != null && previous.factsByBookKey[row.bookKey] == fact) {
      final BookSourceCondition? known = previous.conditions[row.bookKey];
      if (known?.unavailable == null) {
        if (known != null) result[row.bookKey] = known;
        continue;
      }
    }
    onProbe?.call(row.bookKey);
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
  return (conditions: result, factsByBookKey: facts);
}
