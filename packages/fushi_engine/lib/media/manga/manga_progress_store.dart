/// 漫画章状态的读写口（设计 §3.9 L1 漫画进度单表）。
///
/// 漫画的进度只在 `manga_chapter_states`（每章一行）：在线章节式作品每章一行；本地卷是
/// 单章作品，那一章的 key 是冻结常量 [kLocalVolumeChapterKey]；互联单卷的那一章是对端
/// bookKey（[BookProgressShape]）。不再有 `reader_positions` 里的第二份「书级」漫画位置
/// （v183 起那张表拒收漫画书）。
///
/// 每种书的进度只有一个所有者、一条写路径：
/// - **单章作品**（本地卷、互联单卷）的那一章就是它的书级进度，归书级进度仓
///   `ReaderProgressStore`（`fushi_audio`）：阅读器会话、重置、同步 / 互联落地、host 收
///   PUT、远程回填都经它裁决、落库、广播落地（BUG-5655）。本类的章会话、对端落地与
///   Kavita 采用都拒收这种书；作品页标已读 / 未读（[markChaptersRead]）按形态转交给它。
/// - **章节式作品**没有书级进度，各章状态的一切写入都经本类：阅读器的章会话
///   （[openChapterSession]）、互联按章 LWW 落地（[landWhere]）、Kavita 采用服务器
///   （[adoptChapter] / [adoptChapters]）、作品页标已读 / 未读（[markChaptersRead]）、备份
///   合并（[adoptBackupStates]，按形态分派，单章作品那一章转交书级进度仓）。每次
///   写进去都在 [landings] 上广播，开着的章会话据此判断要不要跟过去——与书级进度仓的会话
///   同一条裁决（fushi_core 的 [decideSessionWrite]）：阅读器在某章上没翻过，关书 flush 不会
///   把会话期间别的写者落进来的更新章状态盖回去。
///
/// 读不分形态：[chapter] 读任一章（开章恢复、作品页续读）。
///
/// 书已删（`epub_books` 里没有这个 uid）不是违约：删书与 Kavita 对账 / 作品页标记 / 开着的
/// 阅读器提交本来就可能交错。写入口按结果回 [MangaBookGone]，不写、不广播，由调用方按结果
/// 跳过；书在库但形态不对（单章作品、文字书）才是调用方违约，抛 [ContractError]。
///
/// 同一个数据库只有一个实例（[MangaProgressStore.new] 按库复用），[landings] 才能把每次
/// 落地广播给同进程里所有订阅者。
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio_core.dart'
    show
        AbsentLocally,
        AdoptedProgressWrite,
        DecidedAgainst,
        LocalProgressWrite,
        ReaderCharAnchor,
        ReaderPosition,
        ReaderProgressGuard,
        ReaderProgressStore,
        ReaderProgressWrite,
        RelocatedProgressWrite,
        SourceNewer;
import 'package:fushi_core/fushi_core.dart';

/// 一章读到哪。
typedef MangaChapterProgress = ({
  String chapterKey,
  int page,

  /// webtoon 页内千分比（0..1000）；翻页 / 双页恒 0；-1 = 「重置进度」写回的开头。
  int fraction,

  /// 该章总页数；没拉过页表时 null。
  int? pageCount,

  /// 读完时刻（毫秒）；null = 没读完。
  int? readAt,
  int updatedAt,
});

/// 经 [MangaProgressStore] 写进库的一章状态（被裁决挡下的不发）。
final class MangaChapterLanding {
  const MangaChapterLanding._(this.bookUid, this.progress, this._origin);

  final String bookUid;
  final MangaChapterProgress progress;
  final MangaChapterSession? _origin;

  /// 这次落地是不是 [session] 自己写的（会话不跟自己的写入）。
  bool fromSession(MangaChapterSession session) => identical(_origin, session);
}

/// 外来写者（Kavita 采用 / 对账、作品页标已读 / 未读）一次写入的结果。
sealed class MangaChapterWriteResult {
  const MangaChapterWriteResult();
}

/// 写进去了；[chapterKeys] 是真的落了库的章（可能为空：单章作品只认它那一章的 key）。
final class MangaChaptersWritten extends MangaChapterWriteResult {
  const MangaChaptersWritten(this.chapterKeys);

  final List<String> chapterKeys;
}

/// 书已不在库（删书与这次写入交错）：什么都没写、没广播。外来写入与章会话提交共用这一个
/// 结论（[MangaChapterWriteResult] / [MangaChapterCommitOutcome] 两边都是它）。
final class MangaBookGone extends MangaChapterWriteResult
    implements MangaChapterCommitOutcome {
  const MangaBookGone(this.bookUid);

  final String bookUid;

  /// 书都不在了，会话的位置当然不在库里。
  @override
  bool get inPlace => false;
}

/// 章会话一次提交的结果。
sealed class MangaChapterCommitOutcome {
  const MangaChapterCommitOutcome();

  /// 会话的位置此刻在库里（写进去了，或库里本来就是）。
  bool get inPlace;
}

/// 写进去了；[progress] 是落地后的行。
final class MangaChapterWritten extends MangaChapterCommitOutcome {
  const MangaChapterWritten(this.progress);

  final MangaChapterProgress progress;

  @override
  bool get inPlace => true;
}

/// 库里已经是会话的位置（别的写者写过同一位置）：没写，基线挪到现行行 [current]。
final class MangaChapterAligned extends MangaChapterCommitOutcome {
  const MangaChapterAligned(this.current);

  final MangaChapterProgress current;

  @override
  bool get inPlace => true;
}

/// 被裁决挡下：会话期间别的写者落了更新的状态，而会话没动过。[current] 是现行行。
final class MangaChapterKept extends MangaChapterCommitOutcome {
  const MangaChapterKept(this.current);

  final MangaChapterProgress? current;

  @override
  bool get inPlace => false;
}

/// 漫画章状态的读写口（见库文档）。
final class MangaProgressStore {
  /// [db] 的章状态仓（同一个库恒为同一个实例）。
  factory MangaProgressStore(FushiDatabase db) =>
      _byDatabase[db] ??= MangaProgressStore._(db);

  MangaProgressStore._(this._db);

  static final Expando<MangaProgressStore> _byDatabase =
      Expando<MangaProgressStore>('MangaProgressStore');

  final FushiDatabase _db;

  final StreamController<MangaChapterLanding> _landings =
      StreamController<MangaChapterLanding>.broadcast(sync: false);

  /// 经本仓写进库的每一行章状态。
  Stream<MangaChapterLanding> get landings => _landings.stream;

  /// [bookUid] 的 [chapterKey] 那一章读到哪；没读过返回 null。
  Future<MangaChapterProgress?> chapter({
    required String bookUid,
    required String chapterKey,
  }) async {
    if (bookUid.isEmpty || chapterKey.isEmpty) return null;
    final MangaChapterStateRow? row = await _db.getMangaChapterState(
      bookUid: bookUid,
      chapterKey: chapterKey,
    );
    return row == null ? null : _progressOf(row);
  }

  /// 阅读器开章：章节式作品 [bookUid] 的 [chapterKey] 那一章的会话。[opened] 是开章时读到
  /// 的那一行（没有 = null），成为会话的基线。
  ///
  /// [fractionOf] 把库里的偏移列换到阅读器此刻的坐标（翻页模式恒 0，webtoon 是千分比；
  /// 每次比较都现算，跟随阅读器当下的模式）。会话提交 / 外部落地按 [decideSessionWrite]
  /// 裁决；[onExternalLanding] 收别的写者落到这一章的状态。
  MangaChapterSession openChapterSession({
    required String bookUid,
    required String chapterKey,
    required MangaChapterProgress? opened,
    required int Function(int storedFraction) fractionOf,
    void Function(MangaChapterProgress landed)? onExternalLanding,
  }) => MangaChapterSession._(
    this,
    bookUid,
    chapterKey,
    fractionOf,
    _MangaChapterMark.of(opened),
    onExternalLanding,
  );

  /// 互联按章 LWW 落地（`landMangaChapterStates`：host 合并 PUT、client 落地 host 那份）：
  /// 一个事务内逐行问 [replaces]，为真才整行写下；返回写下的章 key，并逐行广播。
  ///
  /// 只收章节式作品：单章作品那一章是书级进度，经书级通道与书级进度仓落地，这里不写
  /// （返回空）。
  Future<List<String>> landWhere({
    required String bookUid,
    required List<MangaChapterStateRow> rows,
    required bool Function(
      MangaChapterStateRow? existing,
      MangaChapterStateRow incoming,
    )
    replaces,
  }) async {
    if (bookUid.isEmpty || rows.isEmpty) return const <String>[];
    final List<String> written = await _db.transaction(() async {
      // 书已删 / 单章作品都不写（返回空）。
      if (await _shapeOf(bookUid) is! MangaChapteredProgress) {
        return const <String>[];
      }
      return _db.upsertMangaChapterStatesWhere(
        bookUid: bookUid,
        rows: rows,
        replaces: replaces,
      );
    });
    await _broadcast(bookUid, written, origin: null);
    return written;
  }

  /// 备份合并带来的章状态（BUG-5841）：按书分组，每本书按形态走它唯一的写路径——
  ///
  /// - **章节式作品**：经 [landWhere] 落（一个事务、写下的每章广播给开着的章会话）；
  /// - **单章作品**：只认它那一章的 key。那一章是书级进度，经书级进度仓
  ///   （`ReaderProgressStore`）提交，裁决与落地广播都在那里，篇幅 / 读完标记作为附带写入
  ///   随同一事务落；阅读时刻随书级进度（书级进度仓的落库原语：阅读时刻 = 这份进度的时刻）；
  /// - **书不在库 / 是文字书**：不落（备份里这本书没跟着进来，不留孤儿章状态）。
  ///
  /// [guard] 只收 [SourceNewer]（备份那一章的戳严格新于本机、或本机没有这一章）与
  /// [AbsentLocally]（只补本机没有的）；[DecidedAgainst] 是网络往返的比较后写入，备份合并
  /// 没有这种基线，传来是调用方违约（[ContractError]）。戳的纪律与书级进度仓同一套：两边
  /// 按可信戳比较（超限毒戳按 0），落地截到未来余量内。章节式作品落行时阅读时刻取两边较大
  /// 的（[FushiDatabase.upsertMangaChapterStatesWhere]）。
  ///
  /// 返回真的落了库的章数。
  Future<int> adoptBackupStates(
    List<MangaChapterStateRow> rows, {
    required ReaderProgressGuard guard,
  }) async {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    int landed = 0;
    for (final MapEntry<String, List<MangaChapterStateRow>> book
        in _backupRowsByBook(rows).entries) {
      switch (await _shapeOf(book.key)) {
        case MangaChapteredProgress():
          final Map<String, int> sourceStamps = <String, int>{
            for (final MangaChapterStateRow row in book.value)
              row.chapterKey: row.updatedAt,
          };
          landed += (await landWhere(
            bookUid: book.key,
            rows: <MangaChapterStateRow>[
              for (final MangaChapterStateRow row in book.value)
                _cappedBackupRow(row, nowMs: nowMs),
            ],
            replaces:
                (MangaChapterStateRow? existing, MangaChapterStateRow row) =>
                    _backupReplaces(
                      existing,
                      sourceStamps[row.chapterKey]!,
                      guard,
                      nowMs: nowMs,
                    ),
          )).length;
        case MangaVolumeProgress(:final String chapterKey):
          final MangaChapterStateRow? row = _volumeRow(book.value, chapterKey);
          if (row == null) continue;
          final bool written = await _commitVolume(
            _volumeWrite(row, guard),
            chapterKey: chapterKey,
            pageCount: row.pageCount,
            readAt: row.readAt,
            unread: row.readAt == null,
          );
          if (written) landed++;
        case TextBookProgress() || null:
          continue;
      }
    }
    return landed;
  }

  /// [adoptBackupStates] 按现在的库会落几章（只读：不开事务、不写；备份合并的预览）。
  /// 与 [adoptBackupStates] 同一套分派与裁决。
  Future<int> countBackupLandings(
    List<MangaChapterStateRow> rows, {
    required ReaderProgressGuard guard,
  }) async {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    int landed = 0;
    for (final MapEntry<String, List<MangaChapterStateRow>> book
        in _backupRowsByBook(rows).entries) {
      switch (await _shapeOf(book.key)) {
        case MangaChapteredProgress():
          final Map<String, MangaChapterStateRow> existing = await _db
              .getMangaChapterStates(book.key);
          for (final MangaChapterStateRow row in book.value) {
            if (_backupReplaces(
              existing[row.chapterKey],
              row.updatedAt,
              guard,
              nowMs: nowMs,
            )) {
              landed++;
            }
          }
        case MangaVolumeProgress(:final String chapterKey):
          final MangaChapterStateRow? row = _volumeRow(book.value, chapterKey);
          if (row == null) continue;
          landed += await ReaderProgressStore(
            _db,
          ).countLandings(<AdoptedProgressWrite>[_volumeWrite(row, guard)]);
        case TextBookProgress() || null:
          continue;
      }
    }
    return landed;
  }

  /// 备份行按书分组（空 uid / 空章 key 的行不收；同一章出现多次取最后一行）。
  static Map<String, List<MangaChapterStateRow>> _backupRowsByBook(
    List<MangaChapterStateRow> rows,
  ) {
    final Map<String, Map<String, MangaChapterStateRow>> byBook =
        <String, Map<String, MangaChapterStateRow>>{};
    for (final MangaChapterStateRow row in rows) {
      if (row.bookUid.isEmpty || row.chapterKey.isEmpty) continue;
      (byBook[row.bookUid] ??=
              <String, MangaChapterStateRow>{})[row.chapterKey] =
          row;
    }
    return <String, List<MangaChapterStateRow>>{
      for (final MapEntry<String, Map<String, MangaChapterStateRow>> e
          in byBook.entries)
        e.key: e.value.values.toList(growable: false),
    };
  }

  /// 备份那一章（来源戳 [sourceStamp]，原值）该不该盖掉本机的 [existing]（见
  /// [adoptBackupStates] 的 [ReaderProgressGuard] 口径）。
  static bool _backupReplaces(
    MangaChapterStateRow? existing,
    int sourceStamp,
    ReaderProgressGuard guard, {
    required int nowMs,
  }) => switch (guard) {
    AbsentLocally() => existing == null,
    SourceNewer() =>
      existing == null ||
          syncStampNewer(sourceStamp, existing.updatedAt, nowMs: nowMs),
    DecidedAgainst() => throw ContractError.value(
      guard,
      'guard',
      'a backup merge has no decided-against baseline',
    ),
  };

  /// 备份行落地前把戳截到未来余量内（毒戳不随合并扩散进本库）。
  static MangaChapterStateRow _cappedBackupRow(
    MangaChapterStateRow row, {
    required int nowMs,
  }) {
    final int? viewedAt = row.viewedAt;
    return row.copyWith(
      updatedAt: capFutureSyncStamp(row.updatedAt, nowMs: nowMs),
      viewedAt: Value<int?>(
        viewedAt == null ? null : capFutureSyncStamp(viewedAt, nowMs: nowMs),
      ),
    );
  }

  /// 单章作品 [chapterKey] 那一章的备份行（别的 key 不是这本书的进度，不收）。
  static MangaChapterStateRow? _volumeRow(
    List<MangaChapterStateRow> rows,
    String chapterKey,
  ) {
    for (final MangaChapterStateRow row in rows) {
      if (row.chapterKey == chapterKey) return row;
    }
    return null;
  }

  /// 单章作品那一章的备份行 → 交给书级进度仓的外来写入（书级进度是那一章的无损投影：
  /// 页 = 段号，页内偏移 = 精确锚，-1「回到开头」标记 = 无锚；来源时刻原样交出，截断在进度仓）。
  static AdoptedProgressWrite _volumeWrite(
    MangaChapterStateRow row,
    ReaderProgressGuard guard,
  ) => AdoptedProgressWrite(
    bookUid: row.bookUid,
    sectionIndex: row.lastPage,
    normCharOffset: 0,
    charAnchor: row.lastFraction >= 0
        ? ReaderCharAnchor.exact(row.lastFraction)
        : ReaderCharAnchor.none,
    sourceStamp: row.updatedAt,
    guard: guard,
  );

  /// Kavita 采用服务器一章的进度（[clearRead] 同时撤掉已读标记，同一个事务）。只收章节式
  /// 作品（Kavita 漫画条目恒是章节式）；书已删回 [MangaBookGone]。
  Future<MangaChapterWriteResult> adoptChapter({
    required String bookUid,
    required String chapterKey,
    required int lastPage,
    int? pageCount,
    int? readAt,
    bool clearRead = false,
  }) async {
    if (bookUid.isEmpty || chapterKey.isEmpty) {
      return const MangaChaptersWritten(<String>[]);
    }
    final bool present = await _db.transaction(() async {
      if (!await _chapteredUnlessGone(bookUid)) return false;
      await _db.saveMangaChapterState(
        bookUid: bookUid,
        chapterKey: chapterKey,
        lastPage: lastPage,
        pageCount: pageCount,
        readAt: readAt,
      );
      if (clearRead) {
        await _db.clearMangaChapterRead(
          bookUid: bookUid,
          chapterKey: chapterKey,
        );
      }
      return true;
    });
    if (!present) return MangaBookGone(bookUid);
    await _broadcast(bookUid, <String>[chapterKey], origin: null);
    return MangaChaptersWritten(<String>[chapterKey]);
  }

  /// Kavita 对账 / 标记一批章（一个事务、同一个戳，`FushiDatabase.saveMangaChapterStates`）。
  /// 只收章节式作品；书已删回 [MangaBookGone]。
  Future<MangaChapterWriteResult> adoptChapters({
    required String bookUid,
    required List<MangaChapterStateWrite> writes,
  }) async {
    if (bookUid.isEmpty || writes.isEmpty) {
      return const MangaChaptersWritten(<String>[]);
    }
    final bool present = await _db.transaction(() async {
      if (!await _chapteredUnlessGone(bookUid)) return false;
      await _db.saveMangaChapterStates(bookUid: bookUid, writes: writes);
      return true;
    });
    if (!present) return MangaBookGone(bookUid);
    final List<String> keys = <String>[
      for (final MangaChapterStateWrite w in writes) w.chapterKey,
    ];
    await _broadcast(bookUid, keys, origin: null);
    return MangaChaptersWritten(keys);
  }

  /// 作品页把 [chapterKeys] 标为已读（[read]）/ 未读：位置不动，读完标记置上 / 撤掉，戳
  /// 刷新（是一次本机用户动作，按戳的同步随之推出去）。
  ///
  /// 按书的形态走它唯一的写路径：章节式作品经本仓写章状态并广播；单章作品那一章是书级
  /// 进度，经书级进度仓（`ReaderProgressStore`）提交，读完标记作为附带写入随同一事务落——
  /// 开着的阅读器会话收到它的落地广播。单章作品只认它那一章的 key，别的 key 不写。书已删
  /// 回 [MangaBookGone]；书在库却不是漫画是调用方违约，抛 [ContractError]。
  Future<MangaChapterWriteResult> markChaptersRead({
    required String bookUid,
    required List<String> chapterKeys,
    required bool read,
  }) async {
    final List<String> keys = <String>[
      for (final String key in chapterKeys)
        if (key.isNotEmpty) key,
    ];
    if (bookUid.isEmpty || keys.isEmpty) {
      return const MangaChaptersWritten(<String>[]);
    }
    switch (await _shapeOf(bookUid)) {
      case null:
        return MangaBookGone(bookUid);
      case MangaVolumeProgress(:final String chapterKey):
        if (!keys.contains(chapterKey)) {
          return const MangaChaptersWritten(<String>[]);
        }
        await _markVolumeRead(bookUid, chapterKey, read: read);
        return MangaChaptersWritten(<String>[chapterKey]);
      case MangaChapteredProgress():
        if (read) {
          await _db.markMangaChaptersRead(bookUid: bookUid, chapterKeys: keys);
        } else {
          await _db.clearMangaChaptersRead(bookUid: bookUid, chapterKeys: keys);
        }
        await _broadcast(bookUid, keys, origin: null);
        return MangaChaptersWritten(keys);
      case TextBookProgress():
        throw ContractError.value(bookUid, 'bookUid', 'not a manga book');
    }
  }

  /// 单章作品的标已读 / 未读：位置原样、戳刷新（本机动作），读完标记随同一事务改。
  Future<void> _markVolumeRead(
    String bookUid,
    String chapterKey, {
    required bool read,
  }) async {
    final ReaderPosition? current = await ReaderProgressStore(
      _db,
    ).findByBookUid(bookUid);
    final int? anchor = current?.charOffset;
    await _commitVolume(
      LocalProgressWrite(
        bookUid: bookUid,
        sectionIndex: current?.sectionIndex ?? 0,
        normCharOffset: current?.normCharOffset ?? 0,
        charAnchor: anchor != null && anchor >= 0
            ? ReaderCharAnchor.exact(anchor)
            : ReaderCharAnchor.none,
        // 标未读一本没读过的书：本来就是未读，不凭空造一行。
        onlyIfPresent: !read,
      ),
      chapterKey: chapterKey,
      readAt: read ? DateTime.now().millisecondsSinceEpoch : null,
      unread: !read,
    );
  }

  /// 单章作品 [bookUid] 的页表换了一版（来源里的卷加页 / 换图后就地更新）：把读到的页按
  /// [pageOf] 换成新页号，篇幅换成 [pageCount]。是换坐标、不是阅读：戳与读完标记原样；
  /// 途中别的写者落了新位置就不写。没读过 / 书已删 / 不是单章作品是空操作。
  Future<void> relocateVolumePages({
    required String bookUid,
    required int Function(int page) pageOf,
    required int pageCount,
  }) async {
    final BookProgressShape? shape = await _shapeOf(bookUid);
    if (shape is! MangaVolumeProgress) return;
    final ReaderPosition? current = await ReaderProgressStore(
      _db,
    ).findByBookUid(bookUid);
    if (current == null) return;
    final int page = pageOf(current.sectionIndex);
    final int? anchor = current.charOffset;
    await _commitVolume(
      RelocatedProgressWrite(
        bookUid: bookUid,
        sectionIndex: page,
        normCharOffset: current.normCharOffset,
        charAnchor: anchor != null && anchor >= 0
            ? ReaderCharAnchor.exact(anchor)
            : ReaderCharAnchor.none,
        expectedUpdatedAt: current.updatedAt,
      ),
      chapterKey: shape.chapterKey,
      pageCount: pageCount,
    );
  }

  /// 单章作品那一章的唯一写路径（本仓转交书级进度仓的那一处）：[write] 交书级进度仓裁决、
  /// 落库、广播落地；写进去时篇幅 [pageCount] / 读完标记（[readAt]，[unread] 撤掉）作为附带
  /// 写入随同一事务落。返回写进去没有。
  Future<bool> _commitVolume(
    ReaderProgressWrite write, {
    required String chapterKey,
    int? pageCount,
    int? readAt,
    bool unread = false,
  }) async => (await ReaderProgressStore(_db).commit(
    write,
    alongside: () => _db.updateMangaChapterExtent(
      bookUid: write.bookUid,
      chapterKey: chapterKey,
      pageCount: pageCount,
      readAt: readAt,
      unread: unread,
    ),
  )).written;

  /// 会话提交：读现行行、按 [decideSessionWrite] 裁决、需要时写入，同一个事务。
  Future<MangaChapterCommitOutcome> _commitSession(
    MangaChapterSession session, {
    required int page,
    required int fraction,
    required int? pageCount,
    required int? readAt,
  }) async {
    final MangaChapterCommitOutcome outcome = await _db.transaction(() async {
      if (!await _chapteredUnlessGone(session.bookUid)) {
        return MangaBookGone(session.bookUid);
      }
      final MangaChapterStateRow? row = await _db.getMangaChapterState(
        bookUid: session.bookUid,
        chapterKey: session.chapterKey,
      );
      final MangaChapterProgress? current = row == null
          ? null
          : _progressOf(row);
      switch (session._decide(current, page: page, fraction: fraction)) {
        case ReaderSessionVerdict.keepCurrent:
          return MangaChapterKept(current);
        // 位置已在位：篇幅 / 读完标记没有新东西就不写；有（读到末页、头一回拿到页数）就
        // 是这一章状态真实的变化，照常写。
        case ReaderSessionVerdict.aligned
            when !_extends(current!, pageCount: pageCount, readAt: readAt):
          return MangaChapterAligned(current);
        case ReaderSessionVerdict.aligned:
        case ReaderSessionVerdict.keepSession:
          await _db.saveMangaChapterState(
            bookUid: session.bookUid,
            chapterKey: session.chapterKey,
            lastPage: page,
            lastFraction: fraction,
            pageCount: pageCount,
            readAt: readAt,
            viewed: true,
          );
          final MangaChapterStateRow landed = (await _db.getMangaChapterState(
            bookUid: session.bookUid,
            chapterKey: session.chapterKey,
          ))!;
          return MangaChapterWritten(_progressOf(landed));
      }
    });
    if (outcome case MangaChapterWritten(
      :final MangaChapterProgress progress,
    )) {
      _landings.add(MangaChapterLanding._(session.bookUid, progress, session));
    }
    return outcome;
  }

  static bool _extends(
    MangaChapterProgress current, {
    required int? pageCount,
    required int? readAt,
  }) =>
      (readAt != null && current.readAt == null) ||
      (pageCount != null && pageCount != current.pageCount);

  /// [bookUid] 在库时的书级进度形态；书已不在库（删了）返回 null。判据就是书行的
  /// [BookProgressShape.of]（`progressShape`），不经把「不在库」当文字书的
  /// `bookProgressShapeOf`——那个口径对本仓会把删书误报成违约。
  Future<BookProgressShape?> _shapeOf(String bookUid) async =>
      (await _db.getEpubBookByUid(bookUid))?.progressShape;

  /// 本仓的写入只收章节式作品（单章作品那一章归书级进度仓，见库文档）：章节式返回 true；
  /// 书已删返回 false（调用方回 [MangaBookGone]）；书在库却不是章节式是违约，抛。
  Future<bool> _chapteredUnlessGone(String bookUid) async {
    final BookProgressShape? shape = await _shapeOf(bookUid);
    if (shape == null) return false;
    if (shape is! MangaChapteredProgress) {
      throw ContractError.value(
        bookUid,
        'bookUid',
        'a single-chapter work keeps its progress at book level '
            '(ReaderProgressStore), not per chapter',
      );
    }
    return true;
  }

  /// 把刚写下的 [chapterKeys] 现读出来逐行广播。
  Future<void> _broadcast(
    String bookUid,
    List<String> chapterKeys, {
    required MangaChapterSession? origin,
  }) async {
    if (chapterKeys.isEmpty) return;
    final Map<String, MangaChapterStateRow> rows = await _db
        .getMangaChapterStates(bookUid);
    for (final String key in chapterKeys.toSet()) {
      final MangaChapterStateRow? row = rows[key];
      if (row == null) continue;
      _landings.add(MangaChapterLanding._(bookUid, _progressOf(row), origin));
    }
  }

  static MangaChapterProgress _progressOf(MangaChapterStateRow row) => (
    chapterKey: row.chapterKey,
    page: row.lastPage,
    fraction: row.lastFraction,
    pageCount: row.pageCount,
    readAt: row.readAt,
    updatedAt: row.updatedAt,
  );
}

/// 会话最后看见的那一行：戳与位置（库里的偏移列，未换坐标）。没有行 = 章首、戳 0。
final class _MangaChapterMark {
  _MangaChapterMark.of(MangaChapterProgress? row)
    : updatedAt = row?.updatedAt ?? 0,
      page = row?.page ?? 0,
      fraction = row?.fraction ?? 0;

  final int updatedAt;
  final int page;
  final int fraction;
}

/// 章节式漫画阅读器开着的一章在 [MangaProgressStore] 里的写口（BUG-5655 的章级等价物）。
///
/// 会话记着它最后看见的库里那一行（基线）：提交按 [decideSessionWrite] 裁决，外部落地
/// 按同一规则裁决——会话开着时别的写者（互联按章 LWW、Kavita、作品页标记）落进来，没翻过
/// 的会话不会在关书时把它盖回去，而是跟过去。
final class MangaChapterSession {
  MangaChapterSession._(
    this._store,
    this.bookUid,
    this.chapterKey,
    this._fractionOf,
    this._base,
    void Function(MangaChapterProgress landed)? onExternalLanding,
  ) {
    if (onExternalLanding != null) {
      _landings = _store.landings
          .where(
            (MangaChapterLanding l) =>
                l.bookUid == bookUid &&
                l.progress.chapterKey == chapterKey &&
                !l.fromSession(this),
          )
          .listen((MangaChapterLanding l) => onExternalLanding(l.progress));
    }
  }

  final MangaProgressStore _store;
  final String bookUid;
  final String chapterKey;
  final int Function(int storedFraction) _fractionOf;
  _MangaChapterMark _base;
  StreamSubscription<MangaChapterLanding>? _landings;

  /// 会话结束（换章 / 页面销毁）：不再收外部落地。
  Future<void> close() async {
    await _landings?.cancel();
    _landings = null;
  }

  /// 提交会话当前的位置：[page] 0 起，[fraction] 是阅读器坐标里的偏移（翻页 0，webtoon
  /// 千分比），按原值落库。[readAt] 只在读完该章时传（null = 不改已读状态）；[pageCount]
  /// 为 null 沿用既有值。写进去了基线挪到新行；库里本来就是这个位置时基线挪到现行行；被
  /// 挡下时基线不动（之后同一个没动过的位置再写仍让位给外部落地）；书已删回 [MangaBookGone]，
  /// 什么都不写。
  Future<MangaChapterCommitOutcome> commit({
    required int page,
    required int fraction,
    int? pageCount,
    int? readAt,
  }) async {
    final MangaChapterCommitOutcome outcome = await _store._commitSession(
      this,
      page: page,
      fraction: fraction,
      pageCount: pageCount,
      readAt: readAt,
    );
    switch (outcome) {
      case MangaChapterWritten(progress: final MangaChapterProgress row):
      case MangaChapterAligned(current: final MangaChapterProgress row):
        _base = _MangaChapterMark.of(row);
      case MangaChapterKept():
      // 书已删：没写，基线不动（会话所在的阅读器随书一起失效）。
      case MangaBookGone():
    }
    return outcome;
  }

  /// 外部落地 [landed] 到达时，会话停在 ([page], [fraction])：按同一条规则裁决。
  /// [ReaderSessionVerdict.aligned] 当场把基线挪到 [landed]；
  /// [ReaderSessionVerdict.keepCurrent] 表示会话应跟到 [landed]——页面真的跳过去了再调
  /// [follow]。
  ReaderSessionVerdict reconcile(
    MangaChapterProgress landed, {
    required int page,
    required int fraction,
  }) {
    final ReaderSessionVerdict verdict = _decide(
      landed,
      page: page,
      fraction: fraction,
    );
    if (verdict == ReaderSessionVerdict.aligned) {
      _base = _MangaChapterMark.of(landed);
    }
    return verdict;
  }

  /// 页面已跟到外部落地的 [landed]：它成为会话最后看见的那一行。
  void follow(MangaChapterProgress landed) =>
      _base = _MangaChapterMark.of(landed);

  ReaderSessionVerdict _decide(
    MangaChapterProgress? current, {
    required int page,
    required int fraction,
  }) => decideSessionWrite(
    baseStamp: _base.updatedAt,
    currentStamp: current?.updatedAt,
    currentAtSession: () =>
        current!.page == page && _fractionOf(current.fraction) == fraction,
    baseAtSession: () =>
        _base.page == page && _fractionOf(_base.fraction) == fraction,
  );
}
