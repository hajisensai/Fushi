import 'dart:async';

import 'package:fushi_audio/fushi_audio_core.dart'
    show
        AdoptedProgressWrite,
        DecidedAgainst,
        ReaderCharAnchor,
        ReaderProgressStore;
import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/sync/interconnect_register_remote.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_resource_locks.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';
import 'package:fushi_core/fushi_core.dart';

/// 互联书籍进度位置基线在 `sync_baselines` 表里的 dimension（BUG-2506）。
///
/// 与云通道 SyncManager 的 `'progress'`（值是时间戳）**刻意分开**：那条基线描述的
/// 是「本机 ↔ 云盘文件箱」的共同祖先，互联这条描述的是「本机 ↔ host DB」；两条通道
/// 可以同时启用，共用一行会互相污染冲突判定。assetKey 用互联 wire 键 `bookKey`。
const String kInterconnectBookProgressDimension = 'progress_live';

/// 「已发出、尚未确认」的推送位置（BUG-3528）。值形态同基线（[BookProgressBaseline]
/// 编码）；推送成功并记下基线后删除。见 [RegisterSyncKernel.decide]。
const String kInterconnectBookProgressPendingDimension =
    'progress_live_pending';

/// host 端某本书进度的一次读取结果：成功给 [progress]，失败给 [error]（逐本错误
/// 交给轮到这本书时的调用方处理，不在预取里吞掉）。
typedef RemoteBookProgressRead = ({
  RemoteBookProgress? progress,
  Object? error,
  StackTrace? stackTrace,
});

/// 一轮书籍进度 sweep 开头一次读齐的本端状态（见
/// [InterconnectBookProgressSync.loadSweepSnapshot]）：`reader_positions` 按书 uid，
/// 位置基线 / 「待确认」基线按 bookKey（值是 [BookProgressBaseline.encode]）。
typedef BookProgressSweepSnapshot = ({
  Map<String, ReaderPositionRow> positions,
  RegisterBaselineSnapshot registers,
});

/// 互联书籍进度的三方同步（BUG-2506）：[RegisterSyncKernel] 在书阅读位置上的适配。
/// sweep（[SyncOrchestrator]）、退出书的单本同步与冲突对比弹窗（`SyncCompareDialog`）
/// 共用同一份判定 / 推送 / 落地 / 记基线，几处口径不会漂移；这里只写书特有的 IO：
/// 本端是 `reader_positions`（单卷互联漫画还连带那唯一一章的章级进度），远端是 host 的
/// 书进度 live 端点，wire 键见 [hostBookKeyOf]。
///
/// 基线按 host 分槽（BUG-4434）：一个实例一生只绑一台 host（[bind]）；sweep 每轮、
/// 弹窗每次加载各建新实例。
final class InterconnectBookProgressSync
    extends
        RegisterSyncKernel<
          EpubBookRow,
          RemoteBookProgress,
          BookProgressBaseline
        > {
  InterconnectBookProgressSync({
    required FushiDatabase db,
    required InterconnectSyncBackend backend,
  }) : this._(db, _BookProgressRemote(db: db, backend: backend));

  InterconnectBookProgressSync._(FushiDatabase db, _BookProgressRemote remote)
    : _db = db,
      _remote = remote,
      super(
        db: db,
        semantics: kBookProgressRegister,
        local: _BookProgressLocal(db),
        remote: remote,
        lock: const _BookProgressLock(),
      );

  final FushiDatabase _db;
  final _BookProgressRemote _remote;

  /// 绑定的 host（[bind] 之前为 null）。
  InterconnectHostPin? get pin => _remote.pin;

  /// 这本书在 host 上的 wire 键；null = 这本书没有可与 host 对齐的书级进度，
  /// sweep / 退出书同步 / 对比弹窗一律跳过（BUG-5352）。
  ///
  /// 经互联收进本机的漫画行（runtime=interconnect 的在线描述符），本机 bookKey 是
  /// [InterconnectMangaCatalog.localBookKeyFor] 推出的单向哈希（`interconnect-…`），
  /// host 只认描述符里的对端键。此前进度读写直接用本机键，host 永远回空、推上去也
  /// 判 missing：在 host 读到第 44 页，本机接过来仍从第 1 页开始。
  ///
  /// - 单卷条目：唯一一章就是整卷，本机 `reader_positions` 的页码与 host 那一行同一
  ///   口径 → 用对端键同步。
  /// - 章节式条目（`chaptered`）：`reader_positions` 只装「当前章读到第几页」，不带
  ///   是哪一章；两端各自的当前章互不相干，拿它对齐会把 A 章的页码落到 B 章 → 不走
  ///   书级进度（章级进度在 `manga_chapter_states`，见 BUG-5352「未尽事项」）。
  /// - 其余书：本机键就是 wire 键。
  static String? hostBookKeyOf(EpubBookRow book) {
    final OnlineMangaLibraryEntry? entry = interconnectMangaEntryOf(book);
    if (entry == null) return book.bookKey;
    if (entry.series.raw['chaptered'] == true) return null;
    final String peerKey = entry.series.key;
    return peerKey.isEmpty ? null : peerKey;
  }

  /// 这本书是否参与互联书级进度同步（[hostBookKeyOf] 非 null）。
  static bool syncsBookProgress(EpubBookRow book) =>
      hostBookKeyOf(book) != null;

  /// 经互联收下的漫画行的描述符；其它书 null（非漫画不解析 JSON）。
  static OnlineMangaLibraryEntry? interconnectMangaEntryOf(EpubBookRow book) {
    if (BookFormat.parseOrEpub(book.format) != BookFormat.manga) return null;
    final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
      book.sourceMetadata,
    );
    if (entry == null || entry.runtime != OnlineMangaRuntimeKind.interconnect) {
      return null;
    }
    return entry;
  }

  /// [hostBookKeyOf]；不参与同步的书走到 host 读写是调用方漏了过滤。
  static String _hostKey(EpubBookRow book) {
    final String? key = hostBookKeyOf(book);
    if (key == null) {
      throw ArgumentError.value(
        book.bookKey,
        'book',
        'has no book-level progress to sync with the interconnect host',
      );
    }
    return key;
  }

  /// 一次读齐 sweep 判定要用的本端状态：全部 `reader_positions`（按书 uid）、
  /// 全部位置基线与「待确认」基线（按 bookKey），共三条查询，免逐本 N+1。
  Future<BookProgressSweepSnapshot> loadSweepSnapshot() async => (
    positions: <String, ReaderPositionRow>{
      for (final ReaderPositionRow row in await _db.getAllReaderPositions())
        row.bookUid: row,
    },
    registers: await loadBaselineSnapshot(),
  );

  /// 从快照取本端进度（与本端读同口径，零查询）。
  static RemoteBookProgress localProgressFromSnapshot(
    EpubBookRow book,
    BookProgressSweepSnapshot snapshot,
  ) {
    final ReaderPositionRow? row = snapshot.positions[book.uid];
    return row == null ? RemoteBookProgress.empty : _progressOfRow(row);
  }

  static RemoteBookProgress _progressOfRow(ReaderPositionRow row) =>
      RemoteBookProgress(
        sectionIndex: row.sectionIndex,
        normCharOffset: row.normCharOffset,
        charOffset: row.charOffset,
        updatedAtMs: row.updatedAt,
      );

  /// 老 host（无 [kBookProgressBatchPath]）逐本预取的并发上限。只是把同样多的
  /// GET 叠起来发，请求数不变；与云通道逐本列举预取（`SyncManager`）取同一个值。
  static const int remoteReadConcurrency = 4;

  /// 一轮 sweep 要用的 host 端进度，按 [books] 顺序给出每本的读取结果。
  ///
  /// - 新 host：一次 `GET` [kBookProgressBatchPath] 拿全库（反馈 kM-Gb_Xnu-，此前
  ///   每本书一次往返）；不在表里的书 = host 无记录 = empty，与逐本端点同口径。
  /// - 老 host（端点 404）：逐本 GET，但以 [remoteReadConcurrency] 路并发预取，
  ///   不再一本等一本。
  ///
  /// 整批读取失败（网络 / 鉴权 / 5xx）照常抛给调用方，不降级成「全都没进度」。
  /// 返回的每个 future 都不会以错误完成（错误装进 [RemoteBookProgressRead.error]），
  /// 调用方可以按顺序逐个 await，不会有未处理的异步错误。
  Future<List<Future<RemoteBookProgressRead>>> readRemoteForSweep(
    List<EpubBookRow> books,
  ) async {
    await bind();
    final Map<String, RemoteBookProgress>? all = await _remote.backend
        .getLiveBookProgressSnapshot(pin: pin);
    if (all != null) {
      return <Future<RemoteBookProgressRead>>[
        for (final EpubBookRow book in books)
          Future<RemoteBookProgressRead>.value((
            progress: all[_hostKey(book)] ?? RemoteBookProgress.empty,
            error: null,
            stackTrace: null,
          )),
      ];
    }
    final List<Completer<RemoteBookProgressRead>> slots =
        <Completer<RemoteBookProgressRead>>[
          for (int i = 0; i < books.length; i++)
            Completer<RemoteBookProgressRead>(),
        ];
    int next = 0;
    Future<void> worker() async {
      while (next < books.length) {
        final int i = next++;
        try {
          slots[i].complete((
            progress: await remoteValue(books[i]),
            error: null,
            stackTrace: null,
          ));
        } catch (e, stack) {
          slots[i].complete((progress: null, error: e, stackTrace: stack));
        }
      }
    }

    for (int k = 0; k < remoteReadConcurrency; k++) {
      unawaited(worker());
    }
    return <Future<RemoteBookProgressRead>>[
      for (final Completer<RemoteBookProgressRead> c in slots) c.future,
    ];
  }
}

/// 书进度的条目锁：[syncBookResource]（BUG-4432）。
final class _BookProgressLock implements RegisterEntryLock<EpubBookRow> {
  const _BookProgressLock();

  @override
  Future<T> withEntryLock<T>(EpubBookRow book, Future<T> Function() body) =>
      syncResourceLocks.withResources(<String>{
        syncBookResource(book.bookKey),
      }, body);
}

/// 书进度的远端：host 的书进度 live 端点（钉住绑定的 host）。
final class _BookProgressRemote
    extends
        InterconnectRegisterRemote<
          EpubBookRow,
          RemoteBookProgress,
          BookProgressBaseline
        > {
  _BookProgressRemote({required super.db, required super.backend})
    : super(
        logicalDimension: kInterconnectBookProgressDimension,
        logicalPendingDimension: kInterconnectBookProgressPendingDimension,
      );

  @override
  Future<RemoteBookProgress> read(EpubBookRow key) =>
      backend.getLiveBookProgress(
        InterconnectBookProgressSync._hostKey(key),
        pin: pin,
      );

  @override
  Future<({LivePushStatus status, RemoteBookProgress? hostNow})> write(
    EpubBookRow key,
    RemoteBookProgress value, {
    required List<BookProgressBaseline> expected,
  }) => backend.putLiveBookProgress(
    InterconnectBookProgressSync._hostKey(key),
    value,
    expected: expected,
    pin: pin,
  );
}

/// 书进度的本端：`reader_positions`（v82 起子表键是书 uid；wire / 基线键仍是 bookKey）。
final class _BookProgressLocal
    implements RegisterLocalStore<EpubBookRow, RemoteBookProgress> {
  const _BookProgressLocal(this._db);

  final FushiDatabase _db;

  @override
  String assetKeyOf(EpubBookRow key) => key.bookKey;

  @override
  Future<RemoteBookProgress> read(EpubBookRow key) async {
    final ReaderPositionRow? row = await _db.getReaderPosition(key.uid);
    return row == null
        ? RemoteBookProgress.empty
        : InterconnectBookProgressSync._progressOfRow(row);
  }

  @override
  Future<bool> landIfUnchanged(
    EpubBookRow key,
    RemoteBookProgress value, {
    required RemoteBookProgress expected,
  }) => _upsertLocalIfUnchanged(key, value, expected: expected);

  /// 书的「只抬戳」也是整行比较后写入：位置与本端相同，只有时间戳是 host 写后的那个。
  @override
  Future<void> restampIfUnchanged(
    EpubBookRow key,
    RemoteBookProgress landed, {
    required RemoteBookProgress expected,
  }) => _upsertLocalIfUnchanged(key, landed, expected: expected);

  /// 本端落地的唯一写口：仅当本地时间戳仍是判定时读到的 [expected] 才写
  /// （进度仓 [ReaderProgressStore] 的 [DecidedAgainst]，BUG-3537）。
  ///
  /// 单卷互联漫画行还要把位置落进那唯一一章的 `manga_chapter_states`（BUG-5352）：
  /// 书架在线条目开章时起始页只认章级进度，不读书级那行 `reader_positions`
  /// （`MangaFushiPage` 的书架开章路径），只落书级那行，阅读器照样从第 1 页开始。
  ///
  /// 书级比较后写入与章级落地在**同一个事务**里（BUG-5358）：drift 把事务外的语句
  /// 排到事务之后，阅读器存进度（同样一个事务写两张表，先书级后章级）只会整体落在
  /// 这次落地之前（书级戳已变 → 前置条件不成立，两张表都不动）或之后（整体盖掉），
  /// 不会夹在两次写之间让章级退回 host 旧页；章级写失败时书级一并回滚，不留半截。
  Future<bool> _upsertLocalIfUnchanged(
    EpubBookRow book,
    RemoteBookProgress p, {
    required RemoteBookProgress expected,
  }) async => (await ReaderProgressStore(_db).commit(
    AdoptedProgressWrite(
      bookUid: book.uid,
      sectionIndex: p.sectionIndex,
      normCharOffset: p.normCharOffset,
      charAnchor: p.charOffset >= 0
          ? ReaderCharAnchor.exact(p.charOffset)
          : ReaderCharAnchor.none,
      sourceStamp: p.updatedAtMs,
      guard: DecidedAgainst(expected.updatedAtMs),
    ),
    alongside: () => _landInterconnectVolumeChapter(book, p),
  )).written;

  /// 把落到本端的书级位置同步进单卷互联漫画那唯一一章的章级进度；其它书不动。
  ///
  /// 漫画的书级位置：`sectionIndex` = 0-based 页码，`charOffset` = webtoon 页内千分比
  /// （spread 恒 0）；章级进度同编码，只是「无精确偏移」记 -1（与阅读器写法一致）。
  /// 页码与偏移都没变（只对齐了时间戳）就不写，不平白刷新章的 `updatedAt`。
  Future<void> _landInterconnectVolumeChapter(
    EpubBookRow book,
    RemoteBookProgress p,
  ) async {
    if (book.uid.isEmpty) return;
    final OnlineMangaLibraryEntry? entry =
        InterconnectBookProgressSync.interconnectMangaEntryOf(book);
    if (entry == null || entry.series.raw['chaptered'] == true) return;
    if (entry.series.key.isEmpty) return;
    final String chapterKey = InterconnectMangaCatalog.chapterFor(
      entry.series.key,
    ).key;
    final int fraction = p.charOffset > 0 ? p.charOffset : -1;
    final MangaChapterStateRow? existing = await _db.getMangaChapterState(
      bookUid: book.uid,
      chapterKey: chapterKey,
    );
    if (existing != null &&
        existing.lastPage == p.sectionIndex &&
        (existing.lastFraction > 0 ? existing.lastFraction : -1) == fraction) {
      return;
    }
    await _db.saveMangaChapterState(
      bookUid: book.uid,
      chapterKey: chapterKey,
      lastPage: p.sectionIndex,
      lastFraction: fraction,
    );
  }
}
