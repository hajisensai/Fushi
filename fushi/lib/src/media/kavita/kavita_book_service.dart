/// Kavita EPUB 的「打开即缓存」与「下载（持久副本）」。
///
/// 流程：打开一章 EPUB →
/// 1. 先按绑定查本地是否已有这一章（同服务器 + 同 chapterId）→ 有就直接返回 bookKey，
///    不重复下载；
/// 2. 没有就把原文件流式下载到临时目录，交给既有 EPUB 导入器入库（和手动导入、
///    发现页下载走同一条导入路径，零新导入逻辑），再把绑定写进书行；
/// 3. 临时文件无论成败都清掉。
///
/// 两态（区别只在绑定的 `cachedOnly`）：
/// - **缓存副本**（「阅读」产生）：最多保留 [kKavitaCachedBookLimit] 本，超出按最近使用
///   淘汰（[KavitaBookService.trimCache]），设置里可一键清理
///   （[KavitaBookService.clearCache]）；
/// - **持久副本**（用户显式「下载」= [KavitaBookService.pin]）：只有「移除下载」
///   （[KavitaBookService.removeDownload]）才删。
///
/// 所有删除都走书架删书原语 `ReaderFushiSource.deleteBook`（删行 + 解压目录 + 有声书
/// 副本，与书架单删同一条路），不裸删目录。删之前若本地阅读位置还没同步到服务器，先
/// 推一次（[KavitaProgressSync]，带「不覆盖更新的服务器进度」校验）；推不出去（离线 /
/// 无服务器配置 / 两侧进度分叉、要用户裁决）就**保留**这本书，不丢本地进度。服务器进度本身在服务器上，绑定靠
/// 「服务器配置 id + chapterId」由 Kavita 页重建，所以删掉本地行不丢同步身份。
///
/// 删书原语会连带删掉书签 / 单书 CSS / 有声书与字幕配对 / 标签 / 合集成员身份，以及
/// 用户自定义的显示书名 / 封面（HBK-AUDIT-032），这些只在本机、服务器上没有副本，所以
/// **带这些用户数据的缓存副本不参与自动淘汰与一键清理**（只有用户显式「移除下载」或
/// 在书架删书才删）。删除与打开 / 固定共用一把锁，且每本删前在锁内按最新状态复核
/// （见 [KavitaBookService.trimCache]）。
library;

import 'dart:io';

import 'package:drift/drift.dart'
    show
        BooleanExpressionOperators,
        Expression,
        GeneratedColumn,
        HasResultSet,
        JoinedSelectStatement,
        ResultSetImplementation,
        StringExpressionOperators,
        TypedResult;
import 'package:fushi_audio/fushi_audio_core.dart'
    show
        LocalProgressWrite,
        ReaderCharAnchor,
        ReaderProgressOutcome,
        ReaderProgressStore;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart'
    show DuplicatePolicy;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding_store.dart';
import 'package:fushi/src/media/kavita/kavita_open_books.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_progress_sync.dart';
import 'package:fushi/src/media/remote_progress_ownership.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';

/// 「阅读」产生的缓存副本最多留几本（按最近使用淘汰）。显式「下载」的不计入。
const int kKavitaCachedBookLimit = 8;

/// 把磁盘上的 EPUB 导入书库，返回 bookKey。生产实现走 `EpubImporter.importFromPath`。
typedef KavitaEpubImporter =
    Future<String> Function(String filePath, String fileName);

/// 删一本本地书，返回是否真删了。生产实现走 `ReaderFushiSource.deleteBook`，且
/// **不**回收数据库空间——一轮删除结束后由 [KavitaDatabaseCompactor] 统一回收一次。
typedef KavitaBookDeleter = Future<bool> Function(String bookKey);

/// 一轮删除（淘汰 / 一键清理 / 移除下载）真删掉至少一本后回收一次数据库空间。生产
/// 实现走 `ReaderFushiSource.compactAfterBookDeleteBestEffort`（整库 VACUUM）。
typedef KavitaDatabaseCompactor = Future<void> Function();

/// 这本书有没有用户自定义的显示书名 / 封面（只在本机，删书原语会一起清掉）。生产
/// 实现走 `ReaderFushiSource.hasBookCustomization`（HBK-AUDIT-032）。
typedef KavitaBookCustomizationProbe = bool Function(String bookKey);

/// 按服务器配置 id 取协议层客户端；服务器已删除 / 停用时返回 null。
typedef KavitaApiResolver = KavitaApi? Function(String serverConfigId);

/// 删一本 Kavita 本地书的结果。
enum KavitaLocalRemoval {
  /// 本地文件与书架条目已删。
  removed,

  /// 本地有尚未同步到服务器的进度、且这次推不出去（离线，或与服务器分叉、等用户打开时
  /// 裁决）：书保留。
  keptUnsynced,

  /// 本地有服务器上没有的进度，而且永远同步不了：服务器章数与本机副本对不上，章号换算不
  /// 过去。书原样保留；要删只能由用户确认放弃这份进度（`discardUnsyncable`）。
  keptUnsyncable,

  /// 不是 Kavita 书 / 删除原语失败。
  failed,
}

/// 一次清理（淘汰 / 一键清理）的计数。
class KavitaCacheCleanup {
  const KavitaCacheCleanup({
    this.removed = 0,
    this.keptUnsynced = 0,
    this.unsyncable = const <String>[],
    this.failed = 0,
  });

  final int removed;
  final int keptUnsynced;

  /// 见 [KavitaLocalRemoval.keptUnsyncable]。
  int get keptUnsyncable => unsyncable.length;

  /// 上面那些书的 bookKey：用户确认放弃进度后只处理这一批。
  final List<String> unsyncable;
  final int failed;

  KavitaCacheCleanup add(String bookKey, KavitaLocalRemoval outcome) =>
      KavitaCacheCleanup(
        removed: removed + (outcome == KavitaLocalRemoval.removed ? 1 : 0),
        keptUnsynced:
            keptUnsynced + (outcome == KavitaLocalRemoval.keptUnsynced ? 1 : 0),
        unsyncable: <String>[
          ...unsyncable,
          if (outcome == KavitaLocalRemoval.keptUnsyncable) bookKey,
        ],
        failed: failed + (outcome == KavitaLocalRemoval.failed ? 1 : 0),
      );
}

/// 书已绑定但本地行/文件不见了、服务器不可用等“可恢复”的失败。
class KavitaBookOpenException implements Exception {
  const KavitaBookOpenException(this.message);
  final String message;

  @override
  String toString() => 'KavitaBookOpenException($message)';
}

/// 一本 Kavita 本地书此刻的状态快照（书行 + 绑定 + 本地阅读位置）。删除分三步——
/// 锁内选中、锁外推进度、锁内复核再删——复核时拿新快照和选中时的比，判断推进度那段
/// 时间里有没有人打开 / 读过 / 固定过这本书。
typedef _Entry = ({
  EpubBookRow row,
  KavitaBookBinding binding,
  ReaderPositionRow? position,
});

/// 一本未固定的 Kavita 书行 + 绑定（候选快照的中间形态）。
typedef _Cached = ({EpubBookRow row, KavitaBookBinding binding});

/// 一次受保护删除的结局（比 [KavitaLocalRemoval] 多两种「不删」的情形）。
enum _GuardedRemoval {
  removed,
  keptUnsynced,
  keptUnsyncable,
  failed,

  /// 复核时书已经不在了（别的删除先删了）。
  gone,

  /// 推进度期间这本书被打开 / 读过 / 固定 / 加了用户数据：不删。
  changed,
}

/// 删之前 [KavitaBookService] 对本地进度的判定。
enum _Settled {
  /// 本地没有独有的进度，或服务器已经包含它：可删。
  yes,

  /// 这次没能确认（离线 / 分叉 / 正在读）。
  notNow,

  /// 永远确认不了：两侧章数对不上。
  never,
}

class KavitaBookService {
  /// [appModel] 只有会删书的实例（详情页、设置页）需要：删书原语要它清 override
  /// 封面，判「有没有用户数据」要它查 override 书名 / 封面。只做绑定读写 / 记同步的
  /// 实例（进度同步、进度刷新）不给，对它调删除类方法或用户数据判定抛 [StateError]。
  KavitaBookService({
    required FushiDatabase db,
    AppModel? appModel,
    Directory? tempRoot,
    KavitaEpubImporter? importEpub,
    KavitaBookDeleter? deleteBook,
    KavitaBookCustomizationProbe? hasCustomization,
    KavitaDatabaseCompactor? compactDatabase,
    KavitaApiResolver? apiFor,
    int cacheLimit = kKavitaCachedBookLimit,
    Duration pushTimeout = const Duration(seconds: 8),
    int Function()? nowMs,
  }) : _db = db,
       _tempRoot = tempRoot,
       _importEpub = importEpub ?? _defaultImport(db),
       _deleteBook =
           deleteBook ??
           (appModel == null ? null : _defaultDelete(db, appModel)),
       _hasCustomization =
           hasCustomization ??
           (appModel == null ? null : _defaultCustomizationProbe(appModel)),
       _compactDatabase =
           compactDatabase ??
           (() => ReaderFushiSource.compactAfterBookDeleteBestEffort(db)),
       _apiFor = apiFor,
       _cacheLimit = cacheLimit,
       _pushTimeout = pushTimeout,
       _nowMs = nowMs ?? _wallClockMs,
       bindings = KavitaBookBindingStore(db: db, nowMs: nowMs ?? _wallClockMs);

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  final FushiDatabase _db;

  /// 书上的 Kavita 绑定读写（读绑定、记同步戳、固定 / 记使用的读-改-写）。
  final KavitaBookBindingStore bindings;

  /// 下载临时目录；只有 [openOrImport] 需要（绑定读写不需要）。
  final Directory? _tempRoot;
  final KavitaEpubImporter _importEpub;
  final KavitaBookDeleter? _deleteBook;
  final KavitaBookCustomizationProbe? _hasCustomization;
  final KavitaDatabaseCompactor _compactDatabase;

  /// 删之前推未同步进度用；null = 推不了（有未同步进度的书一律保留）。
  final KavitaApiResolver? _apiFor;
  final int _cacheLimit;
  final Duration _pushTimeout;
  final int Function() _nowMs;

  /// 进程内一把锁，串行化「改变一本书去留」的短临界区：选删除目标、复核并删、
  /// 打开时的查找 + 记使用（[openOrImport]）、固定 / 取消固定。详情页、设置页与进度
  /// 同步各自的服务实例共用它（static）。推进度这种可能等网络的步骤**不在锁里**，
  /// 所以淘汰再慢也不挡开书；代价是删前必须在锁内复核（[_removeGuarded]）。
  /// 不可重入：锁内只调 `*Unlocked` 版本。
  static Future<void> _lock = Future<void>.value();

  static Future<T> _serialized<T>(Future<T> Function() body) {
    final Future<T> run = _lock.then((_) => body());
    _lock = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// 「可清理集合或最近使用排位」经本服务改变的代际（static，与 [_lock] 同范围）。
  /// 记使用（[_touchUnlocked]）、固定 / 取消固定、新导入一本缓存副本时 +1；淘汰 /
  /// 清理循环据此判断开头拍的候选快照是否还作数，变了才重拍（HBK-AUDIT-041）。
  /// 只在 [_lock] 内改。
  static int _evictionEpoch = 0;

  static KavitaEpubImporter _defaultImport(FushiDatabase db) =>
      (String filePath, String fileName) => EpubImporter.importFromPath(
        db: db,
        filePath: filePath,
        fileName: fileName,
        // 与手动导入一致：同名书留副本，不静默吞掉 Kavita 这本。
        policy: const DuplicatePolicy.suffix(),
      );

  static KavitaBookDeleter _defaultDelete(FushiDatabase db, AppModel app) =>
      (String bookKey) async => (await ReaderFushiSource.instance.deleteBook(
        db: db,
        bookKey: bookKey,
        thumbnailsDirectory: app.thumbnailsDirectory,
        compactDatabase: false,
      )).deleted;

  static KavitaBookCustomizationProbe _defaultCustomizationProbe(
    AppModel app,
  ) =>
      (String bookKey) => ReaderFushiSource.instance.hasBookCustomization(
        appModel: app,
        bookKey: bookKey,
      );

  /// 本地已绑定这一章的书的 bookKey；没有返回 null。
  Future<String?> findBookKey({
    required String serverConfigId,
    required int chapterId,
  }) async {
    for (final EpubBookRow row in await _kavitaRows()) {
      final KavitaBookBinding? binding = KavitaBookBinding.tryParse(
        row.sourceMetadata,
      );
      if (binding != null && binding.sameChapterAs(serverConfigId, chapterId)) {
        return row.bookKey;
      }
    }
    return null;
  }

  /// 一次取出 [serverConfigId] 上所有已绑定的章：chapterId → 绑定（含 pin 状态）。
  /// 详情页一次查询渲染整列「已下载 / 已缓存」徽标，免得逐章查库。
  Future<Map<int, ({String bookKey, KavitaBookBinding binding})>> boundChapters(
    String serverConfigId,
  ) async {
    final Map<int, ({String bookKey, KavitaBookBinding binding})> out =
        <int, ({String bookKey, KavitaBookBinding binding})>{};
    for (final EpubBookRow row in await _kavitaRows()) {
      final KavitaBookBinding? binding = KavitaBookBinding.tryParse(
        row.sourceMetadata,
      );
      if (binding != null && binding.serverConfigId == serverConfigId) {
        out[binding.chapterId] = (bookKey: row.bookKey, binding: binding);
      }
    }
    return out;
  }

  /// 打开（必要时下载并导入）一章 EPUB，返回 bookKey。新导入的是缓存副本；
  /// 调用方随后应 [trimCache]（`keep` = 返回的 bookKey）把缓存收回上限。
  ///
  /// 「查本地有没有 + 记一次使用」在删除锁里一步完成：要么删除先发生（这里查不到，
  /// 重新下载），要么先记上使用（删除复核看到使用变了就不删），不会返回一本马上被删
  /// 掉的书。
  Future<String> openOrImport({
    required String serverConfigId,
    required KavitaApi api,
    required KavitaSeries series,
    required KavitaChapter chapter,
    void Function(int received, int? total)? onProgress,
    KavitaCancelToken? cancelToken,
  }) async {
    final String? existing = await _serialized(() async {
      final String? key = await findBookKey(
        serverConfigId: serverConfigId,
        chapterId: chapter.id,
      );
      if (key != null) await _touchUnlocked(key);
      return key;
    });
    if (existing != null) return existing;

    final Directory? root = _tempRoot;
    if (root == null) {
      throw StateError('KavitaBookService.openOrImport needs a tempRoot');
    }
    await root.create(recursive: true);
    final Directory work = await root.createTemp('kavita_epub_');
    try {
      final File target = File(p.join(work.path, 'book.epub'));
      final KavitaDownloadResult downloaded = await api.downloadChapter(
        chapter.id,
        target,
        onProgress: onProgress,
        token: cancelToken,
      );
      final String fileName = _safeFileName(
        downloaded.fileName,
        fallback: '${series.displayName}.epub',
      );
      final String bookKey = await _importEpub(downloaded.file.path, fileName);
      final KavitaBookBinding binding = KavitaBookBinding(
        serverConfigId: serverConfigId,
        seriesId: series.id,
        volumeId: chapter.volumeId,
        chapterId: chapter.id,
        libraryId: series.libraryId,
        format: KavitaFormat.epub,
        cachedOnly: true,
        lastOpenedAt: _nowMs(),
      );
      await _serialized(() async {
        await bindings.write(bookKey, binding);
        _evictionEpoch++;
      });
      return bookKey;
    } finally {
      try {
        await work.delete(recursive: true);
      } on FileSystemException {
        // 临时目录清不掉不影响已入库的书。
      }
    }
  }

  /// 固定（用户点「下载」）：缓存副本转为持久副本。书没绑定时返回 false。
  Future<bool> pin(String bookKey) =>
      _serialized(() => _setCachedOnlyUnlocked(bookKey, false));

  /// 取消固定：回到可清理的缓存副本（不删任何东西）。
  Future<bool> unpin(String bookKey) =>
      _serialized(() => _setCachedOnlyUnlocked(bookKey, true));

  Future<bool> _setCachedOnlyUnlocked(String bookKey, bool cachedOnly) async {
    final bool changed = await bindings.update(
      bookKey,
      (KavitaBookBinding b) => b.copyWith(cachedOnly: cachedOnly),
    );
    if (changed) _evictionEpoch++;
    return changed;
  }

  /// 后台对账（首页 / 书架）采用服务器进度：[remote] 是锁外刚拉到的服务器进度，
  /// [decide] 是与开书时同一个判定（[resolveKavitaProgress]）。
  ///
  /// 决策与写入都在 [_serialized] 里、基于**锁内重读**的绑定与本地位置：拉取期间
  /// 本地可能已被阅读器 / 互联对端 / 标记操作改写，用候选阶段的快照做决定会把那些
  /// 更新盖掉。阅读器正开着这本书（[KavitaOpenBooks.isOpen]）时整本跳过——位置归
  /// 阅读器自己的同步会话管。阅读器存进度、互联落地不走这把锁，所以写入是进度仓的
  /// 比较后写入（[KavitaBookBindingStore.adoptServerPage]）：「决策时读到的那一行」在写入时必须仍是
  /// 现行值，否则放弃（下个窗口重判）。
  ///
  /// 时间戳规则见 [KavitaBookBindingStore.adoptServerPage]。返回是否写入。
  Future<bool> adoptServerProgress({
    required String bookKey,
    required KavitaProgress remote,
    required KavitaSyncAction Function(
      KavitaBookBinding binding,
      ReaderPositionRow? local,
    )
    decide,
  }) => _serialized(() async {
    if (KavitaOpenBooks.isOpen(bookKey)) return false;
    final DateTime? serverAt = remote.lastModifiedUtc;
    if (serverAt == null) return false;
    final EpubBookRow? row = await _db.getEpubBook(bookKey);
    if (row == null || row.uid.isEmpty) return false;
    final KavitaBookBinding? binding = KavitaBookBinding.tryParse(
      row.sourceMetadata,
    );
    if (binding == null) return false;
    final ReaderPositionRow? local = await _db.getReaderPosition(row.uid);
    switch (decide(binding, local)) {
      case KavitaSyncAction.adoptServer:
        final int lastSection = row.chapterCount > 0 ? row.chapterCount - 1 : 0;
        return bindings.adoptServerPage(
          row,
          page: remote.pageNum.clamp(0, lastSection),
          audioBehind: true,
          serverAt: serverAt,
          decidedAgainst: local,
        );
      case KavitaSyncAction.inSync:
        if (binding.lastPushedPage != remote.pageNum) {
          await bindings.confirmAgreed(
            bookKey,
            remote.pageNum,
            section: local?.sectionIndex,
          );
        }
        return false;
      case KavitaSyncAction.none:
      case KavitaSyncAction.pushLocal:
      case KavitaSyncAction.conflict:
        return false;
    }
  });

  /// 章节在服务器上被手动标已读 / 未读后，对齐本地副本（没有本地副本就什么都不做）。
  ///
  /// 本地阅读位置与同步基线必须一起改：只改服务器的话，下次打开时本地位置（旧页）
  /// 与基线不同会被 [resolveKavitaProgress] 当成「本地动过」而把旧进度推回去。
  /// - 标未读：位置回书首（严格新于旧行的时间戳）、基线回 0；
  /// - 标已读：位置与基线都落到本机副本的最后一章；副本章数未知才用服务器章节页数
  ///   [totalPages]（两边对不上时照服务器的写会指到副本里没有的章）。
  ///
  /// 返回两侧从此一致的页；没有本地副本为 null。只经 `markKavitaChapters` 调用。
  Future<int?> alignLocalWithServerMark({
    required String serverConfigId,
    required int chapterId,
    required bool read,
    required int totalPages,
  }) => _serialized(() async {
    final String? bookKey = await findBookKey(
      serverConfigId: serverConfigId,
      chapterId: chapterId,
    );
    if (bookKey == null) return null;
    final EpubBookRow? row = await _db.getEpubBook(bookKey);
    if (row == null) return null;
    final int sections = row.chapterCount > 0 ? row.chapterCount : totalPages;
    final int page = read && sections > 0 ? sections - 1 : 0;
    await bindings.landServerMark(row, page: page, read: read);
    return page;
  });

  /// 可被清理的缓存副本（未固定、且没有用户数据）的 bookKey 列表。设置页「清理缓存」
  /// 按钮上的数字用它——与 [clearCache] 实际会动的范围一致。
  Future<List<String>> cachedBookKeys() async => <String>[
    for (final _Entry e in await _evictableEntries()) e.row.bookKey,
  ];

  /// 把缓存副本收回到上限以内：按最近使用（打开时刻 / 阅读位置更新时刻 / 导入时刻
  /// 取最新）留前 `cacheLimit` 本，其余删除。[keep] 是刚打开的那本，无论如何不删。
  ///
  /// 只淘汰**可清理**的缓存副本：带书签 / 单书 CSS / 有声书或字幕配对 / 标签 / 合集
  /// 成员身份 / 自定义书名或封面的书不参与淘汰、也不占上限——这些是用户在本机产生、
  /// 服务器上没有副本的数据，删书原语会把它们连同书一起删掉，自动淘汰不能替用户做
  /// 这个决定。有未同步进度且推不出去的书保留，下一轮再试。
  ///
  /// 候选在锁内拍一次快照（批量查询，查询数与书数无关），之后逐本删、每本删前只在
  /// 锁内复核这一本（[_evictCandidates]）。淘汰期间经本服务被打开 / 固定 / 新导入的
  /// 书会让快照作废、按最新状态重新排位（[_evictionEpoch]）。
  Future<KavitaCacheCleanup> trimCache({String? keep}) =>
      _evictCandidates(() => _trimVictims(keep));

  /// 一键清理全部可清理的缓存副本（显式下载的、带用户数据的不动）。
  Future<KavitaCacheCleanup> clearCache() =>
      _evictCandidates(_evictableEntries);

  /// 用户已确认放弃 [bookKeys]（[KavitaCacheCleanup.unsyncable] 那一批）的本机进度：只
  /// 清理它们，别的书一本不动。其中仍可清理的才删；章数其实对得上的照常先推。
  Future<KavitaCacheCleanup> discardUnsyncable(Iterable<String> bookKeys) {
    final Set<String> confirmed = bookKeys.toSet();
    return _evictCandidates(
      () async => <_Entry>[
        for (final _Entry e in await _evictableEntries())
          if (confirmed.contains(e.row.bookKey)) e,
      ],
      discardUnsyncable: true,
    );
  }

  /// 淘汰 / 一键清理的共同循环（HBK-AUDIT-041）。
  ///
  /// 以前每删一本都在「选目标」与「锁内复核」各跑一次 [plan]（扫整个 Kavita 书架，
  /// 逐本查阅读位置与 6 张用户数据表），清 M 本、N 本缓存时约 O(M·N) 次查询。现在：
  /// - [plan] 在锁内跑一次得候选快照，按序逐本删；
  /// - 每本删前在锁内只复核这一本：使用没变（[_sameUse]：仍是缓存副本、没被打开、
  ///   阅读位置没动）且仍没有用户数据——都只查这一本的行；
  /// - 快照作废才重拍：经本服务的打开 / 固定 / 新导入（[_evictionEpoch] 变了），或
  ///   复核发现这本被别处改了 / 已被删（排位可能整体变了）。
  ///
  /// 已知边界：别的子系统（阅读器加书签等）在淘汰进行中给**另一本**未入选的书加了
  /// 用户数据，可清理集合少了一本、快照不知道——最多多淘汰一本没有用户数据、进度已
  /// 保住的缓存副本，不丢任何本机数据，下次打开时重新缓存。
  Future<KavitaCacheCleanup> _evictCandidates(
    Future<List<_Entry>> Function() plan, {
    bool discardUnsyncable = false,
  }) async {
    KavitaCacheCleanup result = const KavitaCacheCleanup();
    final Set<String> attempted = <String>{};
    List<_Entry> candidates = const <_Entry>[];
    int cursor = 0;
    int? plannedAt;
    try {
      while (true) {
        final _Entry? victim = await _serialized(() async {
          if (plannedAt != _evictionEpoch) {
            plannedAt = _evictionEpoch;
            candidates = await plan();
            cursor = 0;
          }
          while (cursor < candidates.length) {
            final _Entry e = candidates[cursor++];
            if (!attempted.contains(e.row.bookKey)) return e;
          }
          return null;
        });
        if (victim == null) return result;
        attempted.add(victim.row.bookKey);
        final _GuardedRemoval outcome = await _removeGuarded(
          victim,
          discardUnsyncable: discardUnsyncable,
          stillRemovable: (_Entry fresh) async =>
              _sameUse(victim, fresh) && !await _hasUserData(fresh.row),
        );
        if (outcome == _GuardedRemoval.changed ||
            outcome == _GuardedRemoval.gone) {
          plannedAt = null;
        }
        result = _tally(result, victim.row.bookKey, outcome);
      }
    } finally {
      if (result.removed > 0) await _compactDatabase();
    }
  }

  /// 这本书是否带着「移除下载」会一并删掉的本机用户数据（书签 / 单书 CSS / 有声书或
  /// 字幕配对 / 标签 / 合集）。确认框据此决定是否警告——不能只说「进度留在服务器」。
  Future<bool> hasLocalUserData(String bookKey) async {
    final EpubBookRow? row = await _db.getEpubBook(bookKey);
    return row != null && await _hasUserData(row);
  }

  /// 「移除下载」：用户显式删这本书（与书架单删同义，书签等随书删除）。本地进度推
  /// 不出去时不删，而是降回缓存副本（之后进度同步了，照常按上限淘汰或被一键清理
  /// 带走），返回 [KavitaLocalRemoval.keptUnsynced]。推进度期间本地位置又动了（正在
  /// 读）同样按未同步处理。
  ///
  /// 进度永远同步不了的（[KavitaLocalRemoval.keptUnsyncable]）什么都不动，由调用方问过
  /// 用户后带 [discardUnsyncable] 再调一次。
  Future<KavitaLocalRemoval> removeDownload(
    String bookKey, {
    bool discardUnsyncable = false,
  }) async {
    final _Entry? entry = await _serialized(() => _entryFor(bookKey));
    if (entry == null) return KavitaLocalRemoval.failed;
    final _GuardedRemoval outcome = await _removeGuarded(
      entry,
      discardUnsyncable: discardUnsyncable,
      stillRemovable: (_Entry fresh) async =>
          _samePosition(entry.position, fresh.position),
    );
    switch (outcome) {
      case _GuardedRemoval.removed:
        await _compactDatabase();
        return KavitaLocalRemoval.removed;
      case _GuardedRemoval.gone:
        return KavitaLocalRemoval.removed;
      case _GuardedRemoval.failed:
        return KavitaLocalRemoval.failed;
      case _GuardedRemoval.keptUnsyncable:
        return KavitaLocalRemoval.keptUnsyncable;
      case _GuardedRemoval.keptUnsynced:
      case _GuardedRemoval.changed:
        await _serialized(() async {
          final KavitaBookBinding? now = await bindings.bindingFor(bookKey);
          if (now != null && !now.cachedOnly) {
            await _setCachedOnlyUnlocked(bookKey, true);
          }
        });
        return KavitaLocalRemoval.keptUnsynced;
    }
  }

  static KavitaCacheCleanup _tally(
    KavitaCacheCleanup result,
    String bookKey,
    _GuardedRemoval outcome,
  ) => switch (outcome) {
    _GuardedRemoval.removed => result.add(bookKey, KavitaLocalRemoval.removed),
    _GuardedRemoval.keptUnsynced => result.add(
      bookKey,
      KavitaLocalRemoval.keptUnsynced,
    ),
    _GuardedRemoval.keptUnsyncable => result.add(
      bookKey,
      KavitaLocalRemoval.keptUnsyncable,
    ),
    _GuardedRemoval.failed => result.add(bookKey, KavitaLocalRemoval.failed),
    _GuardedRemoval.gone || _GuardedRemoval.changed => result,
  };

  /// 先保住进度（锁外，可能等网络），再在锁内按最新状态复核：书还在、
  /// [stillRemovable] 仍成立才走删书原语。复核与删除同在锁内，[openOrImport] /
  /// [pin] 不可能插进这两步之间。
  Future<_GuardedRemoval> _removeGuarded(
    _Entry victim, {
    required bool discardUnsyncable,
    required Future<bool> Function(_Entry fresh) stillRemovable,
  }) async {
    switch (await _settleProgress(victim.row, victim.binding)) {
      case _Settled.yes:
        break;
      case _Settled.notNow:
        return _GuardedRemoval.keptUnsynced;
      case _Settled.never:
        if (!discardUnsyncable) return _GuardedRemoval.keptUnsyncable;
    }
    return _serialized(() async {
      final _Entry? fresh = await _entryFor(victim.row.bookKey);
      if (fresh == null) return _GuardedRemoval.gone;
      if (KavitaOpenBooks.isOpen(fresh.row.bookKey) ||
          !await stillRemovable(fresh)) {
        return _GuardedRemoval.changed;
      }
      final KavitaBookDeleter? delete = _deleteBook;
      if (delete == null) {
        throw StateError('KavitaBookService 构造时没给 appModel / deleteBook，不能删书');
      }
      return await delete(fresh.row.bookKey)
          ? _GuardedRemoval.removed
          : _GuardedRemoval.failed;
    });
  }

  /// 选中后到复核前，这本书的「使用」没变：仍是同一行、去留状态没翻、没被经 Kavita
  /// 页打开过、本地阅读位置没动（动了 = 正在读，且推出去的进度已过时）。
  static bool _sameUse(_Entry a, _Entry b) =>
      a.row.uid == b.row.uid &&
      a.binding.cachedOnly == b.binding.cachedOnly &&
      a.binding.lastOpenedAt == b.binding.lastOpenedAt &&
      _samePosition(a.position, b.position);

  static bool _samePosition(ReaderPositionRow? a, ReaderPositionRow? b) {
    if (a == null || b == null) return a == b;
    return a.sectionIndex == b.sectionIndex &&
        a.normCharOffset == b.normCharOffset &&
        a.updatedAt == b.updatedAt;
  }

  /// 按淘汰规则此刻该删的缓存副本（最旧的在后）。
  Future<List<_Entry>> _trimVictims(String? keep) async {
    final List<_Entry> evictable = await _evictableEntries();
    if (evictable.length <= _cacheLimit) return const <_Entry>[];
    int order(_Entry a, _Entry b) {
      if (a.row.bookKey == keep) return -1;
      if (b.row.bookKey == keep) return 1;
      return _recencyOf(b).compareTo(_recencyOf(a));
    }

    evictable.sort(order);
    return <_Entry>[
      for (final _Entry e in evictable.skip(_cacheLimit))
        if (e.row.bookKey != keep) e,
    ];
  }

  Future<List<EpubBookRow>> _kavitaRows() => (_db.select(
    _db.epubBooks,
  )..where((t) => t.sourceMetadata.like('%$kKavitaBookMarker%'))).get();

  Future<_Entry> _entryOf(EpubBookRow row, KavitaBookBinding binding) async => (
    row: row,
    binding: binding,
    position: row.uid.isEmpty ? null : await _db.getReaderPosition(row.uid),
  );

  Future<_Entry?> _entryFor(String bookKey) async {
    final EpubBookRow? row = await _db.getEpubBook(bookKey);
    final KavitaBookBinding? binding = KavitaBookBinding.tryParse(
      row?.sourceMetadata,
    );
    if (row == null || binding == null) return null;
    return _entryOf(row, binding);
  }

  /// 可被自动淘汰 / 一键清理的缓存副本：未固定、且没有用户数据。一次书架扫描 +
  /// 按表批量查用户数据与阅读位置，查询数与书数无关（HBK-AUDIT-041）。
  Future<List<_Entry>> _evictableEntries() async {
    final List<_Cached> cached = <_Cached>[
      for (final EpubBookRow row in await _kavitaRows())
        if (KavitaBookBinding.tryParse(row.sourceMetadata)
            case final KavitaBookBinding binding when binding.cachedOnly)
          (row: row, binding: binding),
    ];
    if (cached.isEmpty) return const <_Entry>[];
    final Set<String> withData = await _bookKeysWithUserData(<EpubBookRow>[
      for (final _Cached c in cached) c.row,
    ]);
    final List<_Cached> evictable = <_Cached>[
      for (final _Cached c in cached)
        if (!withData.contains(c.row.bookKey)) c,
    ];
    final Map<String, ReaderPositionRow> positions = await _positionsOf(
      <String>[
        for (final _Cached c in evictable)
          if (c.row.uid.isNotEmpty) c.row.uid,
      ],
    );
    return <_Entry>[
      for (final _Cached c in evictable)
        (
          row: c.row,
          binding: c.binding,
          position: c.row.uid.isEmpty ? null : positions[c.row.uid],
        ),
    ];
  }

  Future<Map<String, ReaderPositionRow>> _positionsOf(List<String> uids) =>
      _db.getReaderPositionsFor(uids);

  /// 这本书是否带着删书原语（`deleteEpubBook` + override 清理）会一并删掉、而服务器
  /// 上没有副本的用户数据。判据只在 [_bookKeysWithUserData] 写一次。
  Future<bool> _hasUserData(EpubBookRow row) async =>
      (await _bookKeysWithUserData(<EpubBookRow>[row])).isNotEmpty;

  /// [rows] 里带用户数据的书的 bookKey：书签、单书自定义 CSS、合集成员身份、有声书 /
  /// 字幕配对、标签，以及自定义显示书名 / 封面（HBK-AUDIT-032：删书原语按 bookKey 清
  /// override，自动淘汰曾借此把用户换的封面一起删掉）。阅读位置不算——它由
  /// [_settleProgress] 先推到服务器。每张表一条按键批量的查询，与 [rows] 多少无关。
  Future<Set<String>> _bookKeysWithUserData(List<EpubBookRow> rows) async {
    final KavitaBookCustomizationProbe? customized = _hasCustomization;
    if (customized == null) {
      throw StateError(
        'KavitaBookService 构造时没给 appModel / hasCustomization，判不了用户数据',
      );
    }
    final Set<String> out = <String>{
      for (final EpubBookRow row in rows)
        if (customized(row.bookKey)) row.bookKey,
    };
    final Map<String, String> keyByUid = <String, String>{
      for (final EpubBookRow row in rows)
        if (row.uid.isNotEmpty && !out.contains(row.bookKey))
          row.uid: row.bookKey,
    };
    final List<String> uids = keyByUid.keys.toList();
    final Set<String> uidsWithData = <String>{
      ...await _distinct(
        _db.bookmarks,
        _db.bookmarks.bookUid,
        uids,
        (List<String> k) => _db.bookmarks.bookUid.isIn(k),
      ),
      ...await _distinct(
        _db.bookCustomCss,
        _db.bookCustomCss.bookUid,
        uids,
        (List<String> k) =>
            _db.bookCustomCss.bookUid.isIn(k) &
            _db.bookCustomCss.deleted.equals(false),
      ),
      ...await _distinct(
        _db.mediaCollectionItems,
        _db.mediaCollectionItems.entryKey,
        uids,
        (List<String> k) =>
            _db.mediaCollectionItems.mediaType.equals(MediaKind.epub.dbValue) &
            _db.mediaCollectionItems.entryKey.isIn(k),
      ),
    };
    out.addAll(<String>[
      for (final String uid in uidsWithData)
        if (keyByUid[uid] case final String key) key,
    ]);
    final List<String> keys = <String>[
      for (final EpubBookRow row in rows)
        if (!out.contains(row.bookKey)) row.bookKey,
    ];
    out
      ..addAll(
        await _distinct(
          _db.audiobooks,
          _db.audiobooks.bookKey,
          keys,
          (List<String> k) => _db.audiobooks.bookKey.isIn(k),
        ),
      )
      ..addAll(
        await _distinct(
          _db.srtBooks,
          _db.srtBooks.bookKey,
          keys,
          (List<String> k) => _db.srtBooks.bookKey.isIn(k),
        ),
      )
      ..addAll(
        await _distinct(
          _db.tagAssignments,
          _db.tagAssignments.entryKey,
          keys,
          (List<String> k) =>
              _db.tagAssignments.mediaKind.equals(TagHostKind.epub.dbValue) &
              _db.tagAssignments.entryKey.isIn(k),
        ),
      );
    return out;
  }

  /// [table] 里 [column] 落在一批键中的去重值；[where] 给出按一批键的过滤。
  Future<Set<String>> _distinct(
    ResultSetImplementation<HasResultSet, Object?> table,
    GeneratedColumn<String> column,
    List<String> keys,
    Expression<bool> Function(List<String> chunk) where,
  ) async {
    final Set<String> out = <String>{};
    for (final List<String> chunk in _chunks(keys)) {
      final JoinedSelectStatement<HasResultSet, Object?> q =
          _db.selectOnly(table, distinct: true)
            ..addColumns(<Expression<Object>>[column])
            ..where(where(chunk));
      for (final TypedResult r in await q.get()) {
        final String? v = r.read(column);
        if (v != null) out.add(v);
      }
    }
    return out;
  }

  /// SQLite 绑定变量有上限，按块分批。
  static Iterable<List<String>> _chunks(List<String> xs) sync* {
    const int size = 500;
    for (int i = 0; i < xs.length; i += size) {
      yield xs.sublist(i, i + size > xs.length ? xs.length : i + size);
    }
  }

  static int _recencyOf(_Entry e) {
    int latest = e.row.importedAt;
    for (final int? at in <int?>[
      e.binding.lastOpenedAt,
      e.position?.updatedAt,
    ]) {
      if (at != null && at > latest) latest = at;
    }
    return latest;
  }

  /// 删本地副本之前的唯一判定：确认本地没有独有的进度，或服务器已经包含它。
  ///
  /// 基线是绑定里的 `lastPushedPage`（最近一次两侧一致的脊柱页；从没同步过 = 0，即
  /// 书首）。本地停在基线上 = 没有要推的。动过就推一次：成功 = 已同步；其余都
  /// 保留（[_Settled.notNow]）：离线 / 超时 / 无服务器配置，以及服务器停在别的页（[KavitaProgressSync]
  /// 拒推）——两侧分叉由用户下次打开时裁决，在这里删掉等于替用户选了服务器那份。旧版本
  /// 留下的绑定（有同步时刻、没有一致的页）走同一条：打开时会问，选完就有了基线，照常能清。
  ///
  /// 服务器章数与本机副本对不上时章号换算不过去，不推，返回 [_Settled.never]。章数是推送前
  /// 向服务器现问的，不靠绑定里存过什么。
  ///
  /// 阅读器正开着这本书时跳过（[_Settled.notNow]）：位置归阅读会话推。这里的推送也不接手写入，
  /// 推的途中书被打开，剩下的归那个会话。
  Future<_Settled> _settleProgress(
    EpubBookRow row,
    KavitaBookBinding binding,
  ) async {
    if (KavitaOpenBooks.isOpen(row.bookKey)) return _Settled.notNow;
    final ReaderPositionRow? local = row.uid.isEmpty
        ? null
        : await _db.getReaderPosition(row.uid);
    if (local == null) return _Settled.yes;
    final int page = binding.pageAt(local.sectionIndex);
    final bool unmoved = page == (binding.lastPushedPage ?? 0);
    final KavitaApi? api = _apiFor?.call(binding.serverConfigId);
    // 服务器都删了：没停在一致的页、或有推送没得到答复，都对不上账。
    if (api == null) {
      return unmoved && binding.unansweredPages.isEmpty
          ? _Settled.yes
          : _Settled.notNow;
    }
    final RemoteProgressOwnership ownership = RemoteProgressOwnership.join(
      api,
      binding.chapterId,
    )..recallUnanswered(binding.unansweredPages);
    // 有推送没得到答复时，服务器可能还停在本机翻走了的那一页，得先对上。
    if (unmoved && ownership.unansweredPages.isEmpty) return _Settled.yes;
    // 上面读位置的功夫可能刚被打开：读到的位置随时过时，不推。这里到建推送器之间没有
    // 异步间隙，之后才打开的书会接手写入，让这次推送作废。
    if (KavitaOpenBooks.isOpen(row.bookKey)) return _Settled.notNow;
    final KavitaProgressSync sync = KavitaProgressSync(
      api: api,
      target: KavitaProgressTarget(
        seriesId: binding.seriesId,
        volumeId: binding.volumeId,
        chapterId: binding.chapterId,
        libraryId: binding.libraryId,
        totalPages: row.chapterCount,
      ),
      debounce: Duration.zero,
      agreedPage: binding.lastPushedPage,
      pageCountVerified: false,
      ownership: ownership,
      nowMs: _nowMs,
      stillLocal: (int _) async =>
          (await _db.getReaderPosition(row.uid))?.sectionIndex ==
          local.sectionIndex,
      onSending: (int page) => bindings.noteSending(row.bookKey, page),
    );
    try {
      // 音频带回来的旧章要用户点头才能盖掉服务器：这里没人可问，推不成、书留着。
      sync.offerLocalPage(page, ledByAudio: binding.audioBehind);
      final bool pushed = await sync.flush().timeout(
        _pushTimeout,
        onTimeout: () => false,
      );
      if (sync.pageCountMismatched) return _Settled.never;
      if (!pushed) return _Settled.notNow;
      await bindings.confirmAgreed(
        row.bookKey,
        page,
        section: local.sectionIndex,
        pushed: true,
      );
      return _Settled.yes;
    } finally {
      sync.dispose();
    }
  }

  /// 记一次经 Kavita 页打开（缓存淘汰按它排最近使用）。调用方须已持锁。
  Future<void> _touchUnlocked(String bookKey) async {
    if (await bindings.update(
      bookKey,
      (KavitaBookBinding b) => b.copyWith(lastOpenedAt: _nowMs()),
    )) {
      _evictionEpoch++;
    }
  }

  /// 服务器给的文件名可能带路径片段 / 缺失：取 basename，保证 `.epub` 结尾。
  static String _safeFileName(String? name, {required String fallback}) {
    String base = (name ?? '').trim();
    base = p.basename(base.replaceAll('\\', '/'));
    if (base.isEmpty || base == '.' || base == '..') base = fallback;
    if (!base.toLowerCase().endsWith('.epub')) base = '$base.epub';
    return base;
  }
}
