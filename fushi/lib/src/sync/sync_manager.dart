import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart' show AssetEntry;
import 'package:fushi_engine/sync/online_novel_book.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/sync/book_change_gate.dart';
import 'package:fushi/src/sync/cloud_book_content_names.dart';
import 'package:fushi/src/sync/position_converter.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_round_abort.dart';
import 'package:fushi/src/sync/sync_baseline_scope.dart'
    show SyncRemoteIdentityUnavailableError, progressBaselineStorageFor;
import 'package:fushi/src/sync/sync_remote_listing.dart';
import 'package:fushi/src/sync/paged_book_sync_position.dart';
import 'package:fushi/src/sync/sync_progress_resolver.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart'
    show RegisterSyncAction;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_folder_recovery.dart';
import 'package:fushi/src/sync/sync_resource_locks.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show
        AdoptedProgressWrite,
        DecidedAgainst,
        ReaderCharAnchor,
        ReaderProgressStore;
import 'package:path/path.dart' as p;
import 'package:fushi_engine/sync/epub_repackage.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

export 'package:fushi_engine/sync/epub_repackage.dart'
    show repackageExtractedEpub, resolveExtractedEpubRoot;

/// 文件箱（`progress_*.json`）进度基线在 `sync_baselines` 表里的 dimension，
/// **按通道分槽**（用户报告 2026-09-22：同步冲突弹窗「立即同步」后反复再弹）。
///
/// 这条基线描述的是「本机 ↔ 某一个远端文件箱」的共同祖先。云备份与互联是两条
/// 并存的 client 通道、各有各的文件箱（互联的在 host 的 WebDAV 面上），此前两条
/// 通道对同一本书读写同一行 `(assetKey, 'progress')`：云通道导出后把基线抬到本机
/// 时间戳，互联通道再来看它的文件箱时 `local == base` → 判成「只远端动了」，把
/// 自己上一轮导出的旧进度**倒灌回本机**；用户再读一段，两条通道的远端与基线全都
/// 对不上 → 每轮 sweep 都报同一本书冲突、每次「立即同步」之后还会再弹。
///
/// 返回的是**逻辑维度**（冲突上报、裁决簿用它）：云通道 `'progress'`，互联通道
/// 另开一行（[SyncChannelScope.key] 后缀，与 folder 缓存 / 删除水位的分槽同一套
/// 命名，BUG-1576 族）。落库的**存储维度**还要挂到当前远端名下（换云类型 / 账号 /
/// 服务器、互联换 host 都是另一个共同祖先，BUG-4434），一律经
/// `progressBaselineStorageFor`（`sync_baseline_scope.dart`）取，不要直接拿本函数
/// 的返回值读写 `sync_baselines`。与互联 host
/// DB 进度的**位置**基线（`kInterconnectBookProgressDimension`）仍是不同的行：
/// 那条描述的是本机 ↔ host DB，这条描述的是本机 ↔ host 上的文件箱。
const String kFileBoxProgressDimension = 'progress';

/// 云盘书文件夹里承载「书标签名列表」的 sidecar 资产名（TODO-1165）。
///
/// 标签是每设备本地数据（[BookTags].id 各设备不一致），跨设备只能按名传递。云盘
/// 后端的书走 per-book 文件夹（`<title>.epub` + progress/statistics/audioBook_
/// 前缀的 json），此 sidecar 与它们同级，仅带标签名。命名不撞任何前缀分类
/// （`progress_`/`statistics_`/`audioBook_`），也不是 `.epub`，故 [listSyncFiles]
/// / [importRemoteBookFolder] / 内容探针都不会把它误判为进度或内容。
const String kSyncBookTagsAssetName = 'tags.json';

/// per-book 自定义 CSS sidecar 名（与 tags.json 同级、同不撞前缀分类）。存
/// `{schemaVersion:1, files:{relativePath: {content, deleted, updatedAt}}}`，供跨端
/// LWW 同步用户改写的书内 CSS。
const String kSyncBookCssAssetName = 'book_css.json';

/// Per-manga reader overrides sidecar (LWW by updatedAt).
const String kSyncMangaReaderAssetName = 'manga_reader.json';

/// [SyncManager.syncBook] 一本书走到的阶段：失败时随错误进 app 日志，定位挂在哪一步
/// （BUG-4337：以前失败只回一个 error 字符串，用户日志里什么都看不到）。
enum SyncBookStage {
  /// 解析根目录 / 本书远端文件夹。
  folder,

  /// 列举本书远端同步文件。
  listing,

  /// 判定方向并传输进度 / 统计 / 有声书断点。
  progress,

  /// 补传书文件 / 元数据 sidecar。
  content,
}

/// 同步日志里的来源类型：在线扩展源漫画带运行时，在线小说单列，其余按书格式。
String syncBookSourceKind(EpubBookRow book) {
  final OnlineMangaLibraryEntry? online = OnlineMangaLibraryEntry.tryParse(
    book.sourceMetadata,
  );
  if (online != null) return 'online-manga:${online.runtime.wireValue}';
  if (isLnReaderOnlineBookMetadata(book.sourceMetadata)) return 'online-novel';
  return BookFormat.parseOrEpub(book.format).dbValue;
}

class SyncBookResult {
  const SyncBookResult({
    required this.direction,
    required this.title,
    this.characterCount,
    this.error,
    this.conflictAssetKey,
    this.conflictDimension,
    this.conflictLocalVersion,
    this.conflictRemoteVersion,
    this.contentError,
    this.remoteFileNames,
  });

  final SyncResult direction;
  final String title;
  final int? characterCount;
  final String? error;

  /// 进度已判定（[direction] 照实）之后，补传书文件 / 元数据失败的原因。与 [error]
  /// 分开：内容失败不能把已落地的导入 / 导出改判成失败（[classifySyncApply] 不看它），
  /// 由编排器单独计入报告的错误。
  final String? contentError;

  // Populated only when `direction == SyncResult.conflict`. The local/remote
  // versions are the diverging progress timestamps; downstream UI uses them
  // (with assetKey+dimension) as a dedup fingerprint for the resolution prompt.
  final String? conflictAssetKey;
  final String? conflictDimension;
  final int? conflictLocalVersion;
  final int? conflictRemoteVersion;

  /// 这次判定所依据的那次列举看到的书文件夹完整文件名（[SyncFileTrio.fileNames]）；
  /// 列举方给不出完整清单时为 null。书级变更筛选（[BookChangeGate]）记一致指纹用。
  final Set<String>? remoteFileNames;

  SyncBookResult withContentError(String message) => SyncBookResult(
    direction: direction,
    title: title,
    characterCount: characterCount,
    error: error,
    conflictAssetKey: conflictAssetKey,
    conflictDimension: conflictDimension,
    conflictLocalVersion: conflictLocalVersion,
    conflictRemoteVersion: conflictRemoteVersion,
    contentError: message,
    remoteFileNames: remoteFileNames,
  );

  SyncBookResult withRemoteFileNames(Set<String>? names) => SyncBookResult(
    direction: direction,
    title: title,
    characterCount: characterCount,
    error: error,
    conflictAssetKey: conflictAssetKey,
    conflictDimension: conflictDimension,
    conflictLocalVersion: conflictLocalVersion,
    conflictRemoteVersion: conflictRemoteVersion,
    contentError: contentError,
    remoteFileNames: names,
  );
}

/// [SyncManager.syncAllBooks] 整段跑完、但云后端这一轮认不出账号（评审 compat-2）：
/// 需要共同祖先才判得了的书被跳过、其余书照常同步，也没有写任何进度基线。带着
/// 本段的逐本结果抛出，调用方照常收冲突 / 内容错误，再把 [cause] 记成一条错误。
class SyncBooksIncompleteError implements Exception {
  const SyncBooksIncompleteError({required this.results, required this.cause});

  final List<SyncBookResult> results;
  final SyncRemoteIdentityUnavailableError cause;

  @override
  String toString() => cause.toString();
}

/// 本书生效的「上传文件」开关：漫画（[BookFormat.manga]）看 [syncMangaContent]，
/// 其它格式看 [syncContent]（所有者 2026-10-21：书籍和漫画分开）。云盘补缺路径与互联
/// live 上传共用这一个判据。
bool isBookContentSyncEnabled(
  EpubBookRow book, {
  required bool syncContent,
  required bool syncMangaContent,
}) => BookFormat.parseOrEpub(book.format) == BookFormat.manga
    ? syncMangaContent
    : syncContent;

/// 单本书一次同步的归类结果：成功应用 / 真失败 / 良性空操作。
///
/// [SyncResult.skipped] 既可能是「无可传输内容」的良性跳过（`error == null`，
/// 例如导出方向但本地无阅读位置且未开内容同步），也可能是 [SyncManager.syncBook]
/// 把真实异常吞进 [SyncBookResult.error] 后返回的失败。两者不能都当成「同步错误」，
/// 否则良性跳过会误报为失败（BUG-014）。
enum SyncApplyOutcome { applied, failed, noop }

/// 把 [SyncBookResult] 归类为 [SyncApplyOutcome]。先看 [SyncBookResult.error]
/// 区分真失败，再按 [SyncResult] 区分实际发生传输（imported/exported）与无操作
/// （synced/良性 skipped/conflict 跳过）。纯函数，便于单测覆盖分类边界。
SyncApplyOutcome classifySyncApply(SyncBookResult result) {
  if (result.error != null) return SyncApplyOutcome.failed;
  switch (result.direction) {
    case SyncResult.imported:
    case SyncResult.exported:
      return SyncApplyOutcome.applied;
    case SyncResult.synced:
    case SyncResult.skipped:
    case SyncResult.conflict:
      // 进度冲突不应用位置变更；书文件可独立补传，进度仍交由 compare 对话框裁决。
      return SyncApplyOutcome.noop;
  }
}

class SyncManager {
  SyncManager({
    required FushiDatabase db,
    required SyncBackend backend,
    this.onContentProgress,
  }) : _db = db,
       _repo = SyncRepository(db),
       _backend = backend,
       _scope = syncChannelScopeOf(backend);

  final FushiDatabase _db;
  final SyncRepository _repo;
  final SyncBackend _backend;

  /// 本 manager 这条通道的持久化槽位（BUG-1576）。folder 缓存描述的是**某一个
  /// 远端**的目录布局，绝不能与另一条通道共用一份键——互联/WebDAV 的 folderId 是
  /// 绝对 URL，串槽后会让本通道把书籍 JSON 连同自己的凭据 PUT 到对端主机。
  final SyncChannelScope _scope;

  /// 本通道文件箱进度基线落在 `sync_baselines` 里的存储维度与互联钉住的 host
  /// （BUG-4434，见 [progressBaselineStorageFor]）：逻辑维度
  /// [kFileBoxProgressDimension] 挂到**当前远端**名下。惰性取一次，本 manager
  /// 一生只对一个远端判定；冲突上报的 `conflictDimension` 仍用逻辑名。
  Future<String>? _progressStorage;

  Future<String> _progressBaseline() =>
      _progressStorage ??= progressBaselineStorageFor(_db, _backend).catchError(
        (Object e, StackTrace st) {
          _progressStorage = null;
          Error.throwWithStackTrace(e, st);
        },
      );

  /// 云后端这一轮认不出账号（[SyncRemoteIdentityUnavailableError]）时的那个错误；
  /// [_progressBaselineIfKnown] 记下，[syncAllBooks] 收尾时整段报一次。
  SyncRemoteIdentityUnavailableError? _identityUnavailable;

  /// [_progressBaseline]，但认不出远端时返回 null（记进 [_identityUnavailable]）
  /// 而不是抛出（评审 compat-2）：挑不出基线槽只影响「需要共同祖先」的那部分
  /// 判定（两端都有戳且不同）与基线写入；单边变化、两端一致的书照常同步，书内容 /
  /// 统计 / 有声书断点跟着方向照常传，不因一次取邮箱失败整段跳过。
  Future<String?> _progressBaselineIfKnown() async {
    try {
      return await _progressBaseline();
    } on SyncRemoteIdentityUnavailableError catch (e) {
      _identityUnavailable = e;
      return null;
    }
  }

  /// Reports content-file (EPUB/audio) transfer progress as a fraction 0..1,
  /// plus the bytes done when the transport counts them.
  /// Only fires when content sync is enabled and a file is being transferred.
  final SyncTransferProgress? onContentProgress;

  /// 同步单本书。返回同步结果。
  Future<SyncBookResult> syncBook({
    required EpubBookRow book,
    SyncDirection? direction,
    required bool syncStats,
    required StatisticsSyncMode statsSyncMode,
    required bool syncAudioBook,
    bool syncContent = false,
    bool syncMangaContent = false,
    bool importOnly = false,
    RemoteListingSnapshot? listing,
    BookFolderListingObservations? observations,
    Map<String, Future<SyncFileTrio?>> prefetchedSyncFiles =
        const <String, Future<SyncFileTrio?>>{},
  }) async {
    // 书籍与漫画各有自己的「上传文件」开关：这里一次定下本书生效的那个，下游补缺 /
    // 导出 sidecar 的门一律只看它（漫画开关关时这本漫画的书文件与 sidecar 都不碰）。
    final bool contentEnabled = isBookContentSyncEnabled(
      book,
      syncContent: syncContent,
      syncMangaContent: syncMangaContent,
    );
    SyncBookResult? progressResult;
    SyncBookStage stage = SyncBookStage.folder;
    void onStage(SyncBookStage next) => stage = next;
    // 进度已判定后才失败 = 失败的是补传书文件 / 元数据：保留已落地的进度结果（导入 /
    // 导出 / 冲突都照实上报），失败原因记进 contentError；进度判定前就失败才是整本失败。
    // 两种失败都进 app 日志（书 key / 来源类型 / 阶段），不能只留在返回值里——单本路径
    // （对比弹窗 / 退出书）的调用方以前只 developer.log，用户日志里查无此事（BUG-4337）。
    SyncBookResult failure(String error, StackTrace stack) {
      ErrorLogService.instance.log(
        'SyncManager.syncBook',
        'book=${book.bookKey} source=${syncBookSourceKind(book)} '
            'stage=${stage.name} title="${book.title}": $error',
        stack,
      );
      final SyncBookResult? decided = progressResult;
      if (decided != null) return decided.withContentError(error);
      return SyncBookResult(
        direction: SyncResult.skipped,
        title: book.title,
        error: error,
      );
    }

    // 第一遍用本轮的快照 / 预取；重跑时它们多半已陈旧（或就是它们惹的祸），不再复用，
    // 逐本列举拿最新状态。
    bool firstPass = true;
    bool retriedTransient = false;
    bool forgotRoot = false;
    bool forgotFolder = false;
    while (true) {
      String? cachedRoot;
      String? cachedFolder;
      try {
        await _restoreDriveCache();
        cachedRoot = _backend.cachedRootFolderId;
        cachedFolder =
            _backend.cachedFolderIds[sanitizeTtuFilename(book.title)];
        final SyncBookResult result = await _syncBookOnce(
          book: book,
          direction: direction,
          syncStats: syncStats,
          statsSyncMode: statsSyncMode,
          syncAudioBook: syncAudioBook,
          syncContent: contentEnabled,
          importOnly: importOnly,
          listing: firstPass ? listing : null,
          observations: observations,
          prefetchedSyncFiles: firstPass
              ? prefetchedSyncFiles
              : const <String, Future<SyncFileTrio?>>{},
          onStage: onStage,
          onProgressResult: (SyncBookResult result) => progressResult = result,
        );
        await _persistDriveCache();
        return result;
      } on SyncBackendError catch (e, stack) {
        // [SyncPeerUnreachableError] 也是 SyncBackendError：对端整个探不到，重试与逐本
        // 记失败都没有意义。
        if (syncErrorAbortsRound(e)) rethrow;
        firstPass = false;
        // 「不存在」而定位符来自缓存：文件夹在别处被删 / 被换掉了，内存与磁盘上的旧值
        // 一起作废，按名重新解析再跑。每种最多一次——作废之后就不再是缓存值，这一遍里
        // 刚解析出来的仍回「不存在」就是真失败（BUG-2169）。
        if (e is SyncNotFoundError) {
          if (stage == SyncBookStage.folder &&
              cachedRoot != null &&
              !forgotRoot) {
            forgotRoot = true;
            await forgetSyncRoot(_backend, _repo);
            _persistedRootFolderId = null;
            _persistedFolderCache = const <String, String>{};
            continue;
          }
          if (stage != SyncBookStage.folder &&
              cachedFolder != null &&
              !forgotFolder) {
            forgotFolder = true;
            await forgetBookFolder(_backend, _repo, cachedFolder);
            _persistedFolderCache = Map<String, String>.unmodifiable(
              _backend.cachedFolderIds,
            );
            continue;
          }
        }
        if (e.isRetryable && !retriedTransient) {
          // 仅丢内存态让重试重新解析；不清磁盘 folder 缓存。否则一次瞬时错误
          // （网络超时等）会逼着重试及之后每个会话对每本书全量重做文件夹查找，
          // 直到下次完全成功。陈旧 ID 走上面那条「不存在」的路。
          // 后端切换/登出仍显式 clearFolderCache（那才是有意失效）。
          retriedTransient = true;
          _backend.clearCache();
          continue;
        }
        return failure(e.message, stack);
      } on SyncAuthError {
        rethrow;
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (e, stack) {
        // 取消 / 对端整个探不到不是这一本书的失败：记成逐本失败会让后面每本书各撞一遍，
        // 取消也形同虚设。判据与编排器的阶段错误边界是同一个（BUG-5614）。
        if (syncErrorAbortsRound(e)) rethrow;
        return failure(e.toString(), stack);
      }
    }
  }

  /// 同步所有已导入的 EPUB 书籍。
  ///
  /// [listing] 非空时，每本书的远端三件套直接从这份**一次问来的**快照里取，不再逐本
  /// 发 `listSyncFiles`。每本书照常走完全相同的方向判定——判据是同一批文件名，只是
  /// 获取方式从 O(书数) 次请求变成 1 次。快照缺席（后端不支持 / 拉取失败）时逐本
  /// 列举，行为与改动前逐字一致。
  Future<List<SyncBookResult>> syncAllBooks({
    required bool syncStats,
    required StatisticsSyncMode statsSyncMode,
    required bool syncAudioBook,
    bool syncContent = false,
    bool syncMangaContent = false,
    bool importOnly = false,
    RemoteListingSnapshot? listing,
    BookFolderListingObservations? observations,
    Set<String> skipBookKeys = const <String>{},
    BookChangeGate? changeGate,
    void Function(int done, int total, String title)? onBookProgress,
  }) async {
    // 全部书都命中索引时，下面的循环一次 `_syncBookOnce` 都不会进，而 folder 缓存
    // 的恢复原本就藏在那个方法里。缺了它，末尾的 `_persistDriveCache` 会拿一个空的
    // 内存缓存去覆盖磁盘上的 title→folderId 映射（`isNotEmpty` 兜住了覆盖，但
    // rootFolderId 同样会失去回写机会），下一轮就得重新解析所有文件夹。
    await _restoreDriveCache();
    // BUG-4434：开轮先钉住远端作用域（互联：本轮的 host；云：账号 + 服务器）。
    // 认不出远端（[SyncRemoteIdentityUnavailableError]）不换槽：需要共同祖先才判得
    // 了的书本轮跳过，其余照常（见 [_progressBaselineIfKnown]），收尾整段报一次错。
    _identityUnavailable = null;
    await _progressBaselineIfKnown();

    final List<EpubBookRow> allBooks = await _db.getAllEpubBooks();
    // wiO0nN8aiG：有书级变更筛选时，上次亲眼看到两端一致、之后本地与远端证据都没变的
    // 书不进逐本阶段（结果必然仍是 synced、什么都不做），也不计进度。
    final _BookChangePlan? plan = changeGate == null
        ? null
        : await _planBookChanges(
            allBooks,
            changeGate,
            syncContent: syncContent,
            syncMangaContent: syncMangaContent,
            importOnly: importOnly,
            skipBookKeys: skipBookKeys,
            observations: observations,
          );
    final List<EpubBookRow> books = plan?.toSync ?? allBooks;
    // 没有整树快照时，把「每本书列一次文件夹」从串行改成有界并发的预取：请求数不变
    // （仍是每本一次），但不再一本接一本地排队等往返（jHQpTfjrNB：36 本书 ×
    // 一次 PROPFIND 串行就是十几秒）。
    //
    // 循环一旦提前退出（鉴权失效 / 同步模块被关掉的取消检查点抛出），预取 worker 不得
    // 再领新活：此时调用方马上要放掉这条通道的后端锁，别的同步随即接手这个无锁单例，
    // 被丢下的 worker 若还在发列举请求就是在锁外用它。
    bool loopExited = false;
    final Map<String, Future<SyncFileTrio?>> prefetched = listing == null
        ? await _prefetchSyncFileLists(
            books,
            skipBookKeys,
            stopped: () => loopExited,
          )
        : const <String, Future<SyncFileTrio?>>{};
    final results = <SyncBookResult>[];
    try {
      await _syncBooksInOrder(
        books: books,
        results: results,
        prefetched: prefetched,
        syncStats: syncStats,
        statsSyncMode: statsSyncMode,
        syncAudioBook: syncAudioBook,
        syncContent: syncContent,
        syncMangaContent: syncMangaContent,
        importOnly: importOnly,
        listing: listing,
        observations: observations,
        skipBookKeys: skipBookKeys,
        changeGate: changeGate,
        plan: plan,
        onBookProgress: onBookProgress,
      );
    } finally {
      loopExited = true;
    }
    // TODO-1332: 不在此（书阶段末尾 / 整轮 sweep 中途）记录同步冷却时间戳。整轮 sweep
    // 还有词典 / 本地音频 / 有声书 / live 进度 / 聚合等后续阶段；若在这里记 lastSyncMs，
    // 书阶段后被中断（app 退出 / 进程被杀 / 异常）的残缺同步会误记冷却、压制下次
    // app-open 重试。改由 SyncOrchestrator.run() 在整轮完成后记录（见其结尾 TODO-1332）。
    await _persistDriveCache();
    final SyncRemoteIdentityUnavailableError? unidentified =
        _identityUnavailable;
    if (unidentified != null) {
      throw SyncBooksIncompleteError(results: results, cause: unidentified);
    }
    return results;
  }

  /// [syncAllBooks] 的逐本循环：按顺序同步每本书，结果追加进 [results]。
  Future<void> _syncBooksInOrder({
    required List<EpubBookRow> books,
    required List<SyncBookResult> results,
    required Map<String, Future<SyncFileTrio?>> prefetched,
    required bool syncStats,
    required StatisticsSyncMode statsSyncMode,
    required bool syncAudioBook,
    required bool syncContent,
    required bool syncMangaContent,
    required bool importOnly,
    required RemoteListingSnapshot? listing,
    required BookFolderListingObservations? observations,
    required Set<String> skipBookKeys,
    required BookChangeGate? changeGate,
    required _BookChangePlan? plan,
    required void Function(int done, int total, String title)? onBookProgress,
  }) async {
    for (int i = 0; i < books.length; i++) {
      final book = books[i];
      onBookProgress?.call(i, books.length, book.title);

      // 云通道的推送否决（反馈 R8duEiqRuy，见 `SyncOrchestrator` 的
      // `_cloudPushVetoedBookKeys`）：这本书在云盘上有管得着它的删除墓碑，同步它会
      // `ensureBookFolder` 把被删的书文件夹建回去、替用户撤销那次删除。整本跳过；
      // 本机这份是否删掉由墓碑阶段的确认框问用户。
      if (skipBookKeys.contains(book.bookKey)) {
        results.add(
          SyncBookResult(direction: SyncResult.skipped, title: book.title),
        );
        continue;
      }

      // 这本书的判定 + 落地与别的路径（互联通道上的退出书同步、对比弹窗应用）互斥：
      // 那些路径不再等整轮 sweep 结束（BUG-1569③），只排这本书的锁。
      final SyncBookResult result = await syncResourceLocks.withResources(
        <String>{syncBookResource(book.bookKey)},
        () => syncBook(
          book: book,
          syncStats: syncStats,
          statsSyncMode: statsSyncMode,
          syncAudioBook: syncAudioBook,
          syncContent: syncContent,
          syncMangaContent: syncMangaContent,
          importOnly: importOnly,
          listing: listing,
          observations: observations,
          prefetchedSyncFiles: prefetched,
        ),
      );
      results.add(result);
      if (changeGate == null || plan == null) continue;
      if (result.direction != SyncResult.synced ||
          result.error != null ||
          result.contentError != null) {
        // 没亲眼看到一致（导入 / 导出 / 冲突 / 失败）：旧指纹不再可信，删掉，这本书
        // 下一轮照常逐本确认。全扫里某本失败也因此不会被「全扫已跑完」掩盖过去。
        await changeGate.forget(_db, sanitizeTtuFilename(book.title));
      } else {
        // 只在亲眼看到两端一致时记指纹（设计文档 §2.1）。本地时间戳取开轮读到的那个：
        // 判定途中本地又动过时指纹对不上，下一轮照常逐本确认，只会多做不会漏做。
        await changeGate.recordAgreement(
          db: _db,
          assetKey: sanitizeTtuFilename(book.title),
          localStamp: plan.localStamps[book.uid],
          contentChecked: _contentChecked(
            book,
            syncContent: syncContent,
            syncMangaContent: syncMangaContent,
            importOnly: importOnly,
          ),
          remoteFileNames: result.remoteFileNames,
        );
      }
    }
  }

  /// 这本书的逐本阶段会不会做「远端缺书文件就补传」（与 [_syncBookOnce] 的门同一判据）。
  bool _contentChecked(
    EpubBookRow book, {
    required bool syncContent,
    required bool syncMangaContent,
    required bool importOnly,
  }) =>
      !importOnly &&
      isBookContentSyncEnabled(
        book,
        syncContent: syncContent,
        syncMangaContent: syncMangaContent,
      );

  /// 按 [gate] 把本轮的书分成「要进逐本阶段」与「未变、跳过」。
  ///
  /// 本地阅读位置一条查询读齐。被跳过的书若上次一致时见过有声书包，把这个观测喂给
  /// 同轮有声书包阶段（只对 title→folderId 已缓存的书，拿 folderId 不发请求），不退回
  /// 逐本 HEAD 探针。
  Future<_BookChangePlan> _planBookChanges(
    List<EpubBookRow> books,
    BookChangeGate gate, {
    required bool syncContent,
    required bool syncMangaContent,
    required bool importOnly,
    required Set<String> skipBookKeys,
    required BookFolderListingObservations? observations,
  }) async {
    final Map<String, int> stamps = <String, int>{
      for (final BookPosition position
          in (await _db.getAllBookPositions()).values)
        position.bookUid: position.updatedAt,
    };
    // 没有书级进度的书（章节式漫画）逐本阶段只交换阅读统计（[_syncStatisticsOnly]），
    // 「本地动没动过」看统计行的最新时刻；不给戳的话指纹认不出本机新读的统计，
    // 一致过一次就再也不导出。
    if (books.any((EpubBookRow b) => !b.progressShape.hasBookLevel)) {
      final Map<String, int> statsStamps = await _db
          .getReadingStatisticsLatestModifiedByTitle();
      for (final EpubBookRow book in books) {
        if (book.progressShape.hasBookLevel) continue;
        final int? stamp = statsStamps[book.title];
        if (stamp != null) stamps[book.uid] = stamp;
      }
    }
    final Map<String, String> cached = _backend.cachedFolderIds;
    String? rootId;
    final List<EpubBookRow> toSync = <EpubBookRow>[];
    for (final EpubBookRow book in books) {
      final String assetKey = sanitizeTtuFilename(book.title);
      final bool skip =
          assetKey.isNotEmpty &&
          !skipBookKeys.contains(book.bookKey) &&
          gate.canSkip(
            assetKey: assetKey,
            localStamp: stamps[book.uid],
            contentChecked: _contentChecked(
              book,
              syncContent: syncContent,
              syncMangaContent: syncMangaContent,
              importOnly: importOnly,
            ),
          );
      if (!skip) {
        toSync.add(book);
        continue;
      }
      gate.skipped++;
      if (observations != null &&
          gate.audioPackageSeen(assetKey) &&
          cached.containsKey(assetKey)) {
        rootId ??= await _backend.findOrCreateRootFolder();
        final String folderId = await _backend.ensureBookFolder(
          bookTitle: book.title,
          rootFolderId: rootId,
        );
        observations.noteSeenFromFingerprint(folderId, gate.audioPackageNames);
      }
    }
    gate.checked += toSync.length;
    return _BookChangePlan(toSync: toSync, localStamps: stamps);
  }

  /// 逐本列举预取的并发上限。只是把同样多的请求叠起来发，不改变请求数；取小值是为了
  /// 不触发云盘的并发限流（OneDrive 429 / 部分 WebDAV 503）。
  static const int _listingPrefetchConcurrency = 4;

  /// 为本轮要同步的书预取各自书文件夹的列举（folderId → 那次 `listSyncFiles`）。
  ///
  /// 和整树快照同一个立场：拿到的是**同一批文件名**，只是提前、并发地拿；每本书的
  /// 方向判定一字不改。只预取满足下面全部条件的书，其余照旧在轮到它时现列：
  /// - 文件夹已在 title→folderId 缓存里（拿 folderId 不需要任何网络，也不会因预取
  ///   而提前建文件夹）；
  /// - 本轮没有别的书落在同一个文件夹（同名书：前一本的导出会改这个文件夹，后一本
  ///   必须看到改后的样子，不能用开轮时的列举）；
  /// - 不在推送否决名单里（[syncAllBooks] 会整本跳过它）。
  ///
  /// 预取失败的那本得到 null，轮到它时走与改动前完全相同的现列路径——错误在那里照常
  /// 抛出、照常进重试 / 失败结果，不会被这里吞掉。
  ///
  /// [stopped] 为 true 后 worker 不再领新活（[syncAllBooks] 的循环已提前退出，见那里）。
  Future<Map<String, Future<SyncFileTrio?>>> _prefetchSyncFileLists(
    List<EpubBookRow> books,
    Set<String> skipBookKeys, {
    required bool Function() stopped,
  }) async {
    final Map<String, String> cached = _backend.cachedFolderIds;
    if (cached.isEmpty) return const <String, Future<SyncFileTrio?>>{};
    final Map<String, int> booksPerFolder = <String, int>{};
    for (final EpubBookRow book in books) {
      final String key = sanitizeTtuFilename(book.title);
      if (key.isEmpty) continue;
      booksPerFolder[key] = (booksPerFolder[key] ?? 0) + 1;
    }
    final String rootId = await _backend.findOrCreateRootFolder();
    final List<String> folderIds = <String>[];
    for (final EpubBookRow book in books) {
      final String key = sanitizeTtuFilename(book.title);
      if (key.isEmpty ||
          booksPerFolder[key] != 1 ||
          skipBookKeys.contains(book.bookKey) ||
          !cached.containsKey(key)) {
        continue;
      }
      // 缓存命中：后端直接返回规范化后的 folderId，不发请求、不读封面（与
      // [_syncBookOnce] 稍后拿到的是同一个值）。
      folderIds.add(
        await _backend.ensureBookFolder(
          bookTitle: book.title,
          rootFolderId: rootId,
        ),
      );
    }
    if (folderIds.isEmpty) return const <String, Future<SyncFileTrio?>>{};

    final Map<String, Completer<SyncFileTrio?>> slots =
        <String, Completer<SyncFileTrio?>>{
          for (final String id in folderIds) id: Completer<SyncFileTrio?>(),
        };
    final Iterator<String> pending = slots.keys.iterator;
    Future<void> worker() async {
      while (!stopped() && pending.moveNext()) {
        final String id = pending.current;
        try {
          slots[id]!.complete(await _backend.listSyncFiles(id));
        } catch (_) {
          // 交给轮到这本书时的现列路径：那里会把同一个错误照常抛出并处理。
          slots[id]!.complete(null);
        }
      }
    }

    for (int k = 0; k < _listingPrefetchConcurrency; k++) {
      unawaited(worker());
    }
    return <String, Future<SyncFileTrio?>>{
      for (final MapEntry<String, Completer<SyncFileTrio?>> e in slots.entries)
        e.key: e.value.future,
    };
  }

  /// 进度分数 tie-break 的相等容差（[_determineSyncDirection] 专用）。
  static const double _progressTieEpsilon = 1e-6;

  Future<SyncBookResult> _syncBookOnce({
    required EpubBookRow book,
    SyncDirection? direction,
    required bool syncStats,
    required StatisticsSyncMode statsSyncMode,
    required bool syncAudioBook,
    bool syncContent = false,
    bool importOnly = false,
    RemoteListingSnapshot? listing,
    BookFolderListingObservations? observations,
    Map<String, Future<SyncFileTrio?>> prefetchedSyncFiles =
        const <String, Future<SyncFileTrio?>>{},
    required void Function(SyncBookStage stage) onStage,
    required void Function(SyncBookResult result) onProgressResult,
  }) async {
    onStage(SyncBookStage.folder);
    // BUG-619 / TODO-1329: an empty sanitized title has no unique bookKey and no
    // per-book folder — `ensureBookFolder('')` collapses onto the sync root and
    // scatters this book's progress_/statistics_/audioBook_ JSON (plus cover /
    // epub) straight into `fushi-data/` next to real book folders. Such a book
    // is not syncable, skip it.
    if (sanitizeTtuFilename(book.title).isEmpty) {
      return SyncBookResult(direction: SyncResult.skipped, title: book.title);
    }

    final rootId = await _backend.findOrCreateRootFolder();

    // TODO-2657: 封面字节惰性提供，不再在调用前预读。`ensureBookFolder` 在书名→
    // folderId 缓存命中时直接 return、封面根本用不上；旧代码却每本书每轮都
    // `readAsBytesSync()` 读完整张图再丢弃。回调只在后端真的要上传封面（新建/首次
    // 确认文件夹）时才被调用，cache-miss 分支拿到的字节与从前逐字节相同。
    final String? coverPath = book.coverPath;
    final folderId = await _backend.ensureBookFolder(
      bookTitle: book.title,
      rootFolderId: rootId,
      readCoverData: coverPath == null
          ? null
          : () => _readCoverBytes(coverPath),
    );

    // 书的远端文件夹名与它的 assetKey 是同一个值（都是 sanitize 后的书名，见
    // `requireBookFolderName`），所以它既是快照的键，也是同步基线的键。
    final String assetKey = sanitizeTtuFilename(book.title);

    onStage(SyncBookStage.listing);
    // 整个增量同步收敛到这一行：三件套要么来自本轮那一次全量列举快照，要么照旧为
    // 这本书单独问一次。两条路给出的是**同一批文件名**（快照的 trioFor 与各后端的
    // listSyncFiles 共用同一个 canonical matcher），所以下面的方向判定一个字都不用
    // 改，也不存在「快照说没变就跳过」这种需要被信任的中间结论。
    //
    // BUG-3743：快照只在**明确列出了这本书的文件夹**时才采信。快照按远端返回的
    // 文件夹名逐字比对，而逐本列举是按路径去问——大小写不敏感（Windows host /
    // Drive）或 Unicode 规范化不同的文件系统上，路径能问到、名字却对不上；把这种
    // 「对不上」当成「远端没有任何文件」会按本地旧进度覆盖远端。查不到就回落逐本
    // 列举：新书本就要付这一次（文件夹刚由 ensureBookFolder 建出），稳态仍是 O(1)。
    final RemoteListingSnapshot? folderListing =
        listing != null && listing.hasFolder(assetKey) ? listing : null;
    final Future<SyncFileTrio?>? prefetch = prefetchedSyncFiles[folderId];
    final SyncFileTrio syncFiles = folderListing != null
        ? folderListing.trioFor(assetKey)
        : (prefetch == null ? null : await prefetch) ??
              await _backend.listSyncFiles(folderId);
    // 这次列举（快照或逐本）看到的完整文件名：下面补传书文件直接拿它判「远端有没
    // 有」，同轮有声书包阶段也拿它判 `.fushiaudio` 在不在——同一个文件夹不再重列 /
    // 逐个探针（jHQpTfjrNB）。列举方给不出完整清单时为 null，下游照旧自己去问。
    final Set<String>? remoteFileNames = syncFiles.fileNames;
    if (remoteFileNames != null) {
      observations?.record(
        folderId,
        remoteFileNames,
        sizes: syncFiles.fileSizes,
      );
    }

    onStage(SyncBookStage.progress);
    final SyncBookResult result = (await _syncBookProgress(
      book: book,
      assetKey: assetKey,
      folderId: folderId,
      syncFiles: syncFiles,
      direction: direction,
      syncStats: syncStats,
      statsSyncMode: statsSyncMode,
      syncAudioBook: syncAudioBook,
      syncContent: syncContent,
      importOnly: importOnly,
    )).withRemoteFileNames(remoteFileNames);

    // 内容失败仍须上报已判定的进度冲突，不能被外层错误包装成普通 skipped。
    onProgressResult(result);

    // 阅读进度与书文件是独立维度：未读 / 同进度 / 进度冲突都不能证明远端
    // 已有 EPUB。只补缺失的文件，不改进度、不覆盖已有 sidecar；仅导入模式禁止上传。
    // 放在进度落地之后，文件上传失败也不会阻断已确定的进度与基线更新。
    if (syncContent && !importOnly) {
      onStage(SyncBookStage.content);
      await _exportContentIfMissing(
        book: book,
        folderId: folderId,
        remoteFileNames: remoteFileNames,
        remoteFileSizes: syncFiles.fileSizes,
        observations: observations,
      );
    }
    return result;
  }

  Future<SyncBookResult> _syncBookProgress({
    required EpubBookRow book,
    required String assetKey,
    required String folderId,
    required SyncFileTrio syncFiles,
    required SyncDirection? direction,
    required bool syncStats,
    required StatisticsSyncMode statsSyncMode,
    required bool syncAudioBook,
    required bool syncContent,
    required bool importOnly,
  }) async {
    // 章节式漫画没有书级进度（设计 §3.9，[BookProgressShape]）：进度只在各章上，云盘的
    // 书级进度文件装不下「哪一章」，此前同步的「上一章读到哪」会把 A 章的页码落到 B 章
    // （BUG-5352 同类）。书级进度不收也不发，阅读统计照常交换，方向按统计自己的时刻定。
    if (!book.progressShape.hasBookLevel) {
      return _syncStatisticsOnly(
        book: book,
        syncFiles: syncFiles,
        folderId: folderId,
        direction: direction,
        syncStats: syncStats,
        statsSyncMode: statsSyncMode,
        importOnly: importOnly,
      );
    }
    // v82：子表键 = 书稳定 uid（wire/assetKey 仍是 title 派生键，不动）。单卷漫画的书级
    // 进度是它那一章状态的投影。
    final BookPosition? localPosition = await _db.getBookPosition(book.uid);
    // BUG-3537：有声书断点随本书进度方向一起导入，它的「决策时快照」就在这里取，
    // 落地时据此比较后写入（中间可能有互联对端 PUT 进更新的断点）。
    final int audiobookStamp = syncAudioBook
        ? (await AudiobookStateStore(_db).position(book.bookKey)).updatedAtMs
        : 0;
    // BUG-4337：页式书（含在线扩展源漫画）不解析 chaptersJson，见 [syncChapterCharTable]。
    final chapters = syncChapterCharTable(book);

    // HBK-AUDIT-047: compute the local progress fraction so a timestamp tie
    // can be broken by actual content instead of silently declaring 'synced'.
    final double? localProgress = localPosition != null
        ? _localProgressFraction(book, localPosition, chapters)
        : null;

    final int? remoteTimestamp = syncFiles.progress != null
        ? parseProgressTimestamp(syncFiles.progress!.name)
        : null;

    // BUG-4434：基线挂在当前远端名下；互联读完远端文件箱、判定之前核对 host 没换。
    // 手动路径（对比弹窗）落地后必写基线，认不出远端就整本失败；自动路径认不出
    // 远端时 storage 为 null：只判不需要共同祖先的情形，不读不写基线（评审 compat-2）。
    final String? storage = direction != null
        ? await _progressBaseline()
        : await _progressBaselineIfKnown();
    final String? progressDimension = storage;

    final SyncDirection syncDir;
    // 自动路径读到的共同祖先；手动路径不读（null），落基线时照旧无条件写。
    int? autoBase;
    if (direction != null) {
      // Manual (compare-dialog) path: caller owns the direction, so no
      // three-way conflict gate here. The baseline IS still written after the
      // transfer lands below, so a user-resolved conflict records its new
      // common ancestor and stops re-surfacing as a conflict.
      syncDir = direction;
    } else {
      // Auto path: gate on the common-ancestor baseline. A genuine fork
      // (both sides moved off base) must surface as a conflict instead of
      // silently last-write-wins clobbering one side.
      final int? base = progressDimension == null
          ? null
          : await fileBoxProgressBaselines(
              _db,
              progressDimension,
            ).read(assetKey);
      autoBase = base;
      final RegisterSyncAction res = decideFileBoxProgress(
        local: localPosition?.updatedAt,
        remote: remoteTimestamp,
        base: base,
      );
      final SyncRemoteIdentityUnavailableError? unidentified =
          _identityUnavailable;
      if (res == RegisterSyncAction.conflict &&
          progressDimension == null &&
          unidentified != null) {
        // 两端都有戳且不同，判不了谁动过（不知道该读哪个远端的共同祖先）：这本书
        // 本轮跳过，不报冲突（基线槽找到后可能根本不是冲突），不落地。
        return SyncBookResult(
          direction: SyncResult.skipped,
          title: book.title,
          error: unidentified.message,
        );
      }
      if (res == RegisterSyncAction.conflict) {
        return SyncBookResult(
          direction: SyncResult.conflict,
          title: book.title,
          conflictAssetKey: assetKey,
          conflictDimension: kFileBoxProgressDimension,
          conflictLocalVersion: localPosition?.updatedAt,
          conflictRemoteVersion: remoteTimestamp,
        );
      }
      // Non-conflict: honour the resolver's direction. It agrees with the
      // legacy last-write-wins outcome for single-sided / unanimous cases;
      // when both timestamps are equal it returns `synced`, so fall back to
      // the content-aware tie-break for the genuine same-ms collision.
      syncDir =
          res == RegisterSyncAction.synced &&
              localPosition?.updatedAt != null &&
              remoteTimestamp != null
          ? _determineSyncDirection(
              localUpdatedAt: localPosition?.updatedAt,
              localProgress: localProgress,
              remoteProgressFile: syncFiles.progress,
              chapters: chapters,
            )
          : fileBoxDirectionOf(res);
    }

    if (syncDir == SyncDirection.synced) {
      // Both sides already agree on this timestamp: record it as the new base
      // so a later single-sided edit is recognised instead of re-colliding.
      // Written on both auto and manual paths — once both sides agree, the
      // common ancestor is this timestamp regardless of who decided it.
      //
      // jHQpTfjrNB：自动路径上基线已经等于这个时间戳（两端都没动过的书——每轮绝大
      // 多数书都是这样）时不再重写同一个值：旧实现每本未变的书每轮都落一次库。
      final int? agreed = localPosition?.updatedAt;
      if (agreed != null &&
          storage != null &&
          (direction != null || autoBase != agreed)) {
        await fileBoxProgressBaselines(_db, storage).record(assetKey, agreed);
      }
      return SyncBookResult(direction: SyncResult.synced, title: book.title);
    }
    if (importOnly && syncDir != SyncDirection.importFromTtu) {
      return SyncBookResult(direction: SyncResult.skipped, title: book.title);
    }

    final progressFileId = syncFiles.progress?.id;
    final statsFileId = syncStats ? syncFiles.statistics?.id : null;
    final audioBookFileId = syncAudioBook ? syncFiles.audioBook?.id : null;

    switch (syncDir) {
      case SyncDirection.importFromTtu:
        // BUG-201: the progress baseline is written INSIDE _handleImport, right
        // after the authoritative progress transfer lands (the reader-position
        // upsert) — not here after the method returns. Persisting it here left a
        // kill-window spanning the stats/audio/content transfers that follow the
        // progress write: if the process died after the remote progress was
        // applied but before the (then post-return) baseline write, the baseline
        // stayed at the stale common ancestor while local+remote had both moved
        // off it → the next app-open sweep read a genuine fork and surfaced a
        // false conflict. `assetKey` is passed in so the handler owns the write.
        return await _handleImport(
          book: book,
          assetKey: assetKey,
          // BUG-3537：决策所依据的本地时间戳（无行 = 0）。落地时比较后写入。
          expectedLocalUpdatedAt: localPosition?.updatedAt ?? 0,
          expectedAudiobookStamp: audiobookStamp,
          folderId: folderId,
          chapters: chapters,
          progressFileId: progressFileId,
          statsFileId: statsFileId,
          audioBookFileId: audioBookFileId,
          statsSyncMode: statsSyncMode,
          syncStats: syncStats,
          syncAudioBook: syncAudioBook,
          syncContent: syncContent,
        );

      case SyncDirection.exportToTtu:
        if (localPosition == null && !syncContent) {
          return SyncBookResult(
            direction: SyncResult.skipped,
            title: book.title,
          );
        }
        // BUG-201: see _handleImport above — the export baseline is written
        // inside _handleExport immediately after the remote progress file
        // upload returns (so once remote == localPosition.updatedAt, that value
        // is recorded as the new common ancestor before any further await) — not
        // after the trailing stats/audio/content uploads + method return.
        return await _handleExport(
          book: book,
          assetKey: assetKey,
          folderId: folderId,
          chapters: chapters,
          localPosition: localPosition,
          progressFileId: progressFileId,
          statsFileId: statsFileId,
          audioBookFileId: audioBookFileId,
          syncStats: syncStats,
          syncAudioBook: syncAudioBook,
          statsSyncMode: statsSyncMode,
          syncContent: syncContent,
        );

      case SyncDirection.synced:
        return SyncBookResult(direction: SyncResult.synced, title: book.title);
    }
  }

  /// 没有书级进度的书（章节式漫画）的逐本同步：只交换阅读统计。
  ///
  /// 有书级进度的书，统计随进度方向一起收发（[_handleImport] / [_handleExport]）；这里没有
  /// 进度方向可借，方向由统计自己定：
  /// - [StatisticsSyncMode.merge]：逐日取大的并集与方向无关——两端时刻不同就读远端、并成
  ///   一份，本地缺的落库、远端缺的上传，一轮收敛（手动路径按 [direction] 只做那一侧）；
  /// - [StatisticsSyncMode.replace]：整份以时刻较新的一端为准（本地取各行
  ///   `lastStatisticModified` 的最大值，远端取统计文件名里的同一口径），平手不动。
  ///
  /// 两端时刻相同就判一致、不读远端文件；变更门（[_planBookChanges]）用同一个本地时刻当
  /// 这本书的本地戳。有声书断点不在这里：它按书键挂在有声书上，章节式在线漫画没有配对的
  /// 有声书。
  Future<SyncBookResult> _syncStatisticsOnly({
    required EpubBookRow book,
    required SyncFileTrio syncFiles,
    required String folderId,
    required SyncDirection? direction,
    required bool syncStats,
    required StatisticsSyncMode statsSyncMode,
    required bool importOnly,
  }) async {
    if (!syncStats) {
      return SyncBookResult(direction: SyncResult.skipped, title: book.title);
    }
    final SyncFileRef? remoteFile = syncFiles.statistics;
    final int? remoteStamp = remoteFile == null
        ? null
        : parseStatisticsTimestamp(remoteFile.name);
    final List<TtuStatistics> localStats = await _getLocalStatsForBook(
      book.title,
    );
    final int? localStamp = _latestStatisticModified(localStats);
    if (direction == null && localStamp == remoteStamp) {
      return SyncBookResult(direction: SyncResult.synced, title: book.title);
    }
    final bool mayLand = direction != SyncDirection.exportToTtu;
    final bool mayUpload =
        !importOnly && direction != SyncDirection.importFromTtu;
    final List<TtuStatistics> remoteStats = remoteFile == null
        ? const <TtuStatistics>[]
        : await _backend.getStatsFile(remoteFile.id);

    final List<TtuStatistics> toLand;
    final List<TtuStatistics> toUpload;
    if (statsSyncMode == StatisticsSyncMode.merge) {
      final List<TtuStatistics> union = _mergeStatistics(
        localStats,
        remoteStats,
        statsSyncMode,
      );
      toLand = mayLand && !_sameStatistics(union, localStats)
          ? union
          : const <TtuStatistics>[];
      toUpload = mayUpload && !_sameStatistics(union, remoteStats)
          ? union
          : const <TtuStatistics>[];
    } else {
      final SyncDirection winner =
          direction ??
          ((remoteStamp ?? -1) > (localStamp ?? -1)
              ? SyncDirection.importFromTtu
              : SyncDirection.exportToTtu);
      toLand = mayLand && winner == SyncDirection.importFromTtu
          ? _mergeStatistics(localStats, remoteStats, statsSyncMode)
          : const <TtuStatistics>[];
      toUpload = mayUpload && winner == SyncDirection.exportToTtu
          ? _mergeStatistics(remoteStats, localStats, statsSyncMode)
          : const <TtuStatistics>[];
    }

    // 互联不是文件箱后端（统计走互联 live 同步），这里只有云 / WebDAV 文件箱，没有
    // 「会话中途换 host」要核对。
    if (toLand.isNotEmpty) await _writeStatisticsToDb(toLand);
    if (toUpload.isNotEmpty) {
      await _backend.updateStatsFile(
        folderId: folderId,
        fileId: remoteFile?.id,
        stats: toUpload,
      );
    }
    return SyncBookResult(
      direction: toUpload.isNotEmpty
          ? SyncResult.exported
          : toLand.isNotEmpty
          ? SyncResult.imported
          : SyncResult.synced,
      title: book.title,
    );
  }

  /// 统计行的最新 `lastStatisticModified`；没有行时为 null。
  static int? _latestStatisticModified(List<TtuStatistics> stats) {
    int? latest;
    for (final TtuStatistics stat in stats) {
      if (latest == null || stat.lastStatisticModified > latest) {
        latest = stat.lastStatisticModified;
      }
    }
    return latest;
  }

  /// 两份统计按本地落库的精度（逐日字数、毫秒阅读时长、修改时刻）是否一致。本地行
  /// 不存速度列，比较也不看速度，否则远端带速度的文件永远「不一致」。
  static bool _sameStatistics(List<TtuStatistics> a, List<TtuStatistics> b) {
    if (a.length != b.length) return false;
    final Map<String, TtuStatistics> byDay = <String, TtuStatistics>{
      for (final TtuStatistics stat in b) stat.dateKey: stat,
    };
    for (final TtuStatistics stat in a) {
      final TtuStatistics? other = byDay[stat.dateKey];
      if (other == null ||
          other.charactersRead != stat.charactersRead ||
          (other.readingTimeSec * 1000).round() !=
              (stat.readingTimeSec * 1000).round() ||
          other.lastStatisticModified != stat.lastStatisticModified) {
        return false;
      }
    }
    return true;
  }

  // ── Direction ─────────────────────────────────────────────────────

  /// 云通道书籍进度的同步方向判定——「取较新时间戳」LWW 范式，与互联侧统一的
  /// `resolvePositionLww`（fushi_library_host_service.dart）同族。差异（故命名统一
  /// 轮未并入，合并需单独评审）：本函数返回**同步方向枚举**而非胜者值；两侧「无记录」
  /// 用 null 表达并各自导出/导入；tie-break 比的是阅读分数且带存储网格量化
  /// （BUG-162），不是单维位置取大。
  SyncDirection _determineSyncDirection({
    required int? localUpdatedAt,
    required double? localProgress,
    required SyncFileRef? remoteProgressFile,
    required List<ChapterCharInfo> chapters,
  }) {
    final int? remoteTimestamp = remoteProgressFile != null
        ? parseProgressTimestamp(remoteProgressFile.name)
        : null;

    if (localUpdatedAt == null && remoteTimestamp == null) {
      return SyncDirection.synced;
    }
    if (localUpdatedAt == null) return SyncDirection.importFromTtu;
    if (remoteTimestamp == null) return SyncDirection.exportToTtu;

    if (localUpdatedAt > remoteTimestamp) return SyncDirection.exportToTtu;
    if (remoteTimestamp > localUpdatedAt) return SyncDirection.importFromTtu;

    // HBK-AUDIT-047: timestamps collide to the same millisecond. Wall-clock
    // ties are realistic (two devices saving within the same ms, clock-equal
    // restores), and the progress fraction is encoded in the remote filename,
    // so break the tie on actual content instead of silently skipping. Whoever
    // has read further wins — the larger reading position is the value worth
    // keeping. Only fall back to 'synced' when both sides genuinely agree (or
    // the remote fraction is unparseable / local content unknown).
    final double? remoteProgress = _parseRemoteProgressFraction(
      remoteProgressFile!.name,
    );
    if (localProgress == null || remoteProgress == null) {
      return SyncDirection.synced;
    }
    // BUG-162: 在我们**实际能存储**的分辨率上比对，而非裸 1e-6 分数。导入后会抄下
    // 远端时间戳（见 _handleImport），下次同步必然时间戳撞 tie 落到这里；而 localProgress
    // 是由量化后的 normCharOffset 二次换算来的，与远端文件名里的原始分数会差「< 一个
    // normCharOffset 步长」——若按 1e-6 比就误判「本地更靠后」→ 多余地原样重导出，把云端
    // 原值改写成近似（用户报的「差几个字符」）。把远端分数先过同一套存储网格量化，使
    // 「导入后没动」稳定判为 synced、不重导出，云端原值原样保留。
    final double remoteOnGrid = _quantizeToStorageGrid(
      remoteProgress,
      chapters,
    );
    final double delta = localProgress - remoteOnGrid;
    if (delta.abs() <= _progressTieEpsilon) return SyncDirection.synced;
    return delta > 0 ? SyncDirection.exportToTtu : SyncDirection.importFromTtu;
  }

  /// BUG-162: 把任意进度分数投影到本地存储网格（`(sectionIndex, normCharOffset)`，
  /// 章内 0-10000 量化）所能表示的最近分数。本地进度本就走 `toExploredCharCount`
  /// 落在该网格上，故远端分数过一遍同样的 round-trip 后即可同分辨率比对。
  double _quantizeToStorageGrid(
    double fraction,
    List<ChapterCharInfo> chapters,
  ) {
    final int total = totalCharacterCount(chapters);
    if (total <= 0) return fraction;
    final int explored = (fraction * total).round();
    final pos = fromExploredCharCount(
      exploredCharCount: explored,
      chapters: chapters,
    );
    return toExploredCharCount(
          sectionIndex: pos.sectionIndex,
          normCharOffset: pos.normCharOffset,
          chapters: chapters,
        ) /
        total;
  }

  /// HBK-AUDIT-047: local reading progress as a 0..1 fraction, mirroring the
  /// fraction embedded in the remote progress filename. BUG-162: 直接由
  /// `(sectionIndex, normCharOffset)` 换算（旧的 ttuCharOffset 精确缓存列已删，合并到
  /// 单一阅读位置列；同步精度退化为 normCharOffset 的 0-10000 粒度，可接受）。
  double? _localProgressFraction(
    EpubBookRow book,
    BookPosition localPosition,
    List<ChapterCharInfo> chapters,
  ) {
    // 页式书（漫画 / PDF）没有字符表，按页折算（见 paged_book_sync_position）。
    if (isPagedSyncBook(book)) {
      return pagedProgressFraction(
        pageIndex: localPosition.sectionIndex,
        pageCount: pagedSyncPageCount(book),
      );
    }
    final int total = totalCharacterCount(chapters);
    if (total <= 0) return null;
    final int exploredChars = toExploredCharCount(
      sectionIndex: localPosition.sectionIndex,
      normCharOffset: localPosition.normCharOffset,
      chapters: chapters,
    );
    return exploredChars / total;
  }

  /// HBK-AUDIT-047: progress filenames are `progress_1_6_{timestamp}_{fraction}.json`;
  /// extract the trailing fraction so a timestamp tie can compare content.
  double? _parseRemoteProgressFraction(String fileName) {
    if (!fileName.startsWith('progress_')) return null;
    final String base = fileName.endsWith('.json')
        ? fileName.substring(0, fileName.length - '.json'.length)
        : fileName;
    final List<String> parts = base.split('_');
    if (parts.length < 5) return null;
    return double.tryParse(parts[4]);
  }

  // ── Import ────────────────────────────────────────────────────────

  Future<SyncBookResult> _handleImport({
    required EpubBookRow book,
    required String assetKey,
    required int expectedLocalUpdatedAt,
    required int expectedAudiobookStamp,
    required String folderId,
    required List<ChapterCharInfo> chapters,
    required String? progressFileId,
    required String? statsFileId,
    required String? audioBookFileId,
    required StatisticsSyncMode statsSyncMode,
    required bool syncStats,
    required bool syncAudioBook,
    bool syncContent = false,
  }) async {
    TtuProgress? remoteProgress;
    if (progressFileId != null) {
      remoteProgress = await _backend.getProgressFile(progressFileId);
    }
    if (remoteProgress == null) {
      return SyncBookResult(direction: SyncResult.skipped, title: book.title);
    }
    // 认不出远端（评审 compat-2）时为 null：照常落地，不写基线（云通道没有 pin）。
    final String? storage = await _progressBaselineIfKnown();

    // Import progress → (sectionIndex, normCharOffset)。BUG-162: 不再缓存精确
    // exploredCharCount（ttuCharOffset 列已删）；下次导出由 normCharOffset 重算。
    // 页式书（漫画 / PDF）的 exploredCharCount 是 0-based 页码：走字符表换算会恒得
    // 第 1 页，把读到一半的漫画重置回开头。
    final pos = isPagedSyncBook(book)
        ? (
            sectionIndex: clampPagedSyncPageIndex(
              remoteProgress.exploredCharCount,
              pagedSyncPageCount(book),
            ),
            normCharOffset: 0,
          )
        : fromExploredCharCount(
            exploredCharCount: remoteProgress.exploredCharCount,
            chapters: chapters,
          );
    // BUG-3537：比较后写入。决策（_syncBookOnce 读本地）与这里之间隔着网络
    // `getProgressFile`；这期间本机作为互联 host 可能已落下对端 PUT 的更新进度
    // （host PUT 只持同步状态窄锁，不再排在整轮同步锁后），本机阅读器也可能刚存过
    // 进度。本地时间戳一变，这次导入的决策就作废：放弃落地、不记基线，下一轮按
    // 新的本地事实重新判定——绝不能用远端旧值盖掉它。
    //
    // 远端只带 (章, 章内比例)，没有章内精确锚：文字书不留本地旧锚（恢复回退比例，否则重开书
    // 按旧锚恢复，TODO-1292 同一不变量）；页式书（PDF）锚记 0（页首）：-1 在页式书上是
    // 「重置阅读状态」的标记（`isPageBasedResetPosition`）。落地一律经书级进度仓
    // [ReaderProgressStore]（BUG-5655；文字书的 `reader_positions` 行与单卷漫画那一章的章状态
    // 由数据层按形态分派）。BUG-3367：远端文件名里的戳原样交出，进度仓截到未来余量内再落
    // 本端，毒戳不进本端；下面的基线照记远端原值。章节式漫画没有书级进度，不经文件箱进度
    // 文件同步。
    final bool landed =
        book.progressShape.hasBookLevel &&
        (await ReaderProgressStore(_db).commit(
          AdoptedProgressWrite(
            bookUid: book.uid,
            sectionIndex: pos.sectionIndex,
            normCharOffset: pos.normCharOffset,
            charAnchor: isPagedSyncBook(book)
                ? const ReaderCharAnchor.exact(0)
                : ReaderCharAnchor.none,
            sourceStamp: remoteProgress.lastBookmarkModified,
            guard: DecidedAgainst(expectedLocalUpdatedAt),
          ),
        )).written;
    if (!landed) {
      return SyncBookResult(direction: SyncResult.skipped, title: book.title);
    }

    // BUG-201: the authoritative progress transfer is the upsert above — after
    // it both sides agree on the remote progress filename timestamp, so that
    // value is the new common ancestor. (BUG-3367: when the remote stamp was a
    // poisoned future stamp the local copy is capped; the baseline still
    // records the remote value so the next round pushes the capped stamp back
    // and heals the remote — see [decideFileBoxProgress]'s file header.) Record the baseline NOW, before the (network)
    // stats/audio imports below, so a process kill in those trailing transfers
    // can never leave a stale baseline that a later sweep reads as a fork
    // (false "本地远端冲突" on app re-open). Two consecutive local Drift writes
    // with no await between them ≈ atomic; the only un-recoverable gap shrinks
    // to that, instead of spanning every trailing remote call. Written on both
    // the auto path and the manual (compare useRemote→import) path so a
    // user-resolved conflict's new ancestor is also persisted here.
    if (storage != null) {
      await fileBoxProgressBaselines(
        _db,
        storage,
      ).record(assetKey, remoteProgress.lastBookmarkModified);
    }

    // Import statistics
    if (syncStats && statsFileId != null) {
      final remoteStats = await _backend.getStatsFile(statsFileId);
      final localStats = await _getLocalStatsForBook(book.title);
      final merged = _mergeStatistics(localStats, remoteStats, statsSyncMode);
      await _writeStatisticsToDb(merged);
    }

    // Import audiobook position
    if (syncAudioBook && audioBookFileId != null) {
      final remoteAudio = await _backend.getAudioBookFile(audioBookFileId);
      final posMs = (remoteAudio.playbackPositionSec * 1000).round();
      // BUG-3537：同上，比较后写入——断点时间戳已被别的写者推进就放弃。云端文件只带
      // 位置不带戳，落位置、戳保持原值（与 v182 只写位置键一致）。
      await AudiobookStateStore(_db).compareAndSetPosition(
        book.bookKey,
        expectedStampMs: expectedAudiobookStamp,
        positionMs: posMs,
      );
    }

    return SyncBookResult(
      direction: SyncResult.imported,
      title: book.title,
      characterCount: remoteProgress.exploredCharCount,
    );
  }

  // ── Export ─────────────────────────────────────────────────────────

  Future<SyncBookResult> _handleExport({
    required EpubBookRow book,
    required String assetKey,
    required String folderId,
    required List<ChapterCharInfo> chapters,
    required BookPosition? localPosition,
    required String? progressFileId,
    required String? statsFileId,
    required String? audioBookFileId,
    required bool syncStats,
    required bool syncAudioBook,
    required StatisticsSyncMode statsSyncMode,
    bool syncContent = false,
  }) async {
    int? exploredChars;

    // Export progress (only if we have a local reading position)
    if (localPosition != null) {
      // BUG-162: 由 (sectionIndex, normCharOffset) 直接换算（精确缓存列 ttuCharOffset
      // 已删，合并为单一阅读位置列）。
      // 页式书（漫画 / PDF）：exploredCharCount 写 0-based 页码、progress 写按页
      // 分数（见 paged_book_sync_position）；字符表换算对它们恒为 0。
      final double progress;
      if (isPagedSyncBook(book)) {
        exploredChars = localPosition.sectionIndex < 0
            ? 0
            : localPosition.sectionIndex;
        progress =
            pagedProgressFraction(
              pageIndex: exploredChars,
              pageCount: pagedSyncPageCount(book),
            ) ??
            0.0;
      } else {
        exploredChars = toExploredCharCount(
          sectionIndex: localPosition.sectionIndex,
          normCharOffset: localPosition.normCharOffset,
          chapters: chapters,
        );
        final total = totalCharacterCount(chapters);
        progress = total > 0 ? exploredChars / total : 0.0;
      }
      final timestampMs = localPosition.updatedAt;

      final wireProgress = TtuProgress(
        dataId: 0,
        exploredCharCount: exploredChars,
        progress: progress,
        lastBookmarkModified: timestampMs,
      );

      await _backend.updateProgressFile(
        folderId: folderId,
        fileId: progressFileId,
        progress: wireProgress,
      );

      // BUG-201: the call above is the authoritative remote progress transfer —
      // once it returns, remote == timestampMs (== localPosition.updatedAt),
      // which the export also wrote back locally, so that value is now the
      // common ancestor. Persist the baseline NOW, before the (network)
      // stats/audio/content uploads below, so a process kill during those
      // trailing transfers can never leave a stale baseline that a later
      // app-open sweep reads as a fork (the reported false "本地远端冲突" after
      // exiting a book then killing the app). The remaining un-recoverable gap
      // is just this single local Drift write right after the await returns,
      // not the whole tail of remote calls. Written on both the auto path and
      // the manual (compare useLocal→export) path so a user-resolved conflict's
      // new ancestor is also recorded.
      final String? storage = await _progressBaselineIfKnown();
      if (storage != null) {
        await fileBoxProgressBaselines(
          _db,
          storage,
        ).record(assetKey, timestampMs);
      }

      // Export statistics
      if (syncStats) {
        final localStats = await _getLocalStatsForBook(book.title);
        List<TtuStatistics>? remoteStats;
        if (statsFileId != null) {
          remoteStats = await _backend.getStatsFile(statsFileId);
        }
        final merged = _mergeStatistics(
          remoteStats ?? [],
          localStats,
          statsSyncMode,
        );
        // 没有新统计就不重写：每次导出进度都把同一份统计再传一遍，按文件名寻址的后端
        // 还会「传新删旧」删到刚传的同名文件。
        if (merged.isNotEmpty &&
            (remoteStats == null || !_sameStatistics(merged, remoteStats))) {
          await _backend.updateStatsFile(
            folderId: folderId,
            fileId: statsFileId,
            stats: merged,
          );
        }
      }

      // Export audiobook position
      if (syncAudioBook) {
        final int posMs = (await AudiobookStateStore(
          _db,
        ).position(book.bookKey)).positionMs;
        if (posMs > 0) {
          final audioBook = TtuAudioBook(
            title: book.title,
            playbackPositionSec: posMs / 1000.0,
            lastAudioBookModified: DateTime.now().millisecondsSinceEpoch,
          );
          await _backend.updateAudioBookFile(
            folderId: folderId,
            fileId: audioBookFileId,
            audioBook: audioBook,
          );
        }
      }

      // BUG-162: 导出不再回写精确缓存（ttuCharOffset 列已删）；本地阅读位置不变，无需写库。
    }

    // 权威 sidecar 只随导出覆盖写入；补传路径只补缺失的（见 [_exportContentIfMissing]），
    // 不能覆盖冲突 / 导入方向的元数据。
    if (syncContent) {
      await _exportBookMetadata(book: book, folderId: folderId);
    }

    return SyncBookResult(
      direction: SyncResult.exported,
      title: book.title,
      characterCount: exploredChars,
    );
  }

  // ── Content file sync ─────────────────────────────────────────────

  /// 补齐远端书文件夹里缺失的书文件与元数据 sidecar（与阅读进度无关）。
  ///
  /// [remoteFileNames] 是本轮列举快照里这本书文件夹的文件名；`null` = 没有快照（WebDAV /
  /// FTP / 单本同步路径），此时在确有东西要补时列一次目录，而不是逐个文件探针。快照
  /// 说缺的书文件上传前再实时确认一次（快照可能早于同轮的并发上传 / 重试，避免传出
  /// 两份）。书文件夹里只放书内容资产（EPUB `<title>.epub` / 漫画包
  /// `<title>.manga.zip`，命名见 `cloud_book_content_names.dart`）与 sidecar：读取方
  /// （`importRemoteBookFolder` / 对比弹窗）只认这两种内容名与 `.fushiaudio`，有声书
  /// 音频由 `.fushiaudio` 包负责，原始音频文件不往这里传。
  ///
  /// [remoteFileSizes] 是同一次列举里知道大小的文件：旧版本往 SFTP / FTP 传到一半断线
  /// 留下的残缺书文件也会「在」，明显小于本地内容时照缺失处理、原名重传（BUG-6811）。
  Future<void> _exportContentIfMissing({
    required EpubBookRow book,
    required String folderId,
    required Set<String>? remoteFileNames,
    Map<String, int> remoteFileSizes = const <String, int>{},
    BookFolderListingObservations? observations,
  }) async {
    Set<String>? names = remoteFileNames;
    Future<Set<String>> remoteNames() async => names ??= <String>{
      for (final AssetEntry e in await _backend.listChildren(folderId))
        if (!e.isFolder) e.name,
    };

    // Export EPUB. There is NO standalone .epub on disk — books are stored
    // extracted, and book.epubPath is only the original filename (it never
    // resolves to a real file, so the old `File(book.epubPath).existsSync()`
    // guard silently skipped every upload — BUG-088). Re-package the extracted
    // directory into a temp .epub and upload that.
    final BookFormat format = BookFormat.parseOrEpub(book.format);
    // PDF 无云盘内容同步通道：不打包、不上传（互联侧已有 PDF 原件通道，见
    // pdf_sync_package.dart / BUG-4381；云盘通道刻意未扩，见该 BUG 记录）。
    // 在线小说占位书（LNReader）不上传：对端拿到的会是一本补不全的书。
    // 漫画先判本地有没有可导出的页（在线漫画占位书没有）再问远端，否则这类书每轮
    // 白发一次探针（与互联 books.part 同顺序）。
    final bool exportable =
        format != BookFormat.pdf &&
        !isLnReaderOnlineBookMetadata(book.sourceMetadata) &&
        rootRegistry.localPathOrEmpty(book.extractDir).isNotEmpty &&
        Directory(
          rootRegistry.localPathOrEmpty(book.extractDir),
        ).existsSync() &&
        (format != BookFormat.manga ||
            hasExportableMangaContent(
              rootRegistry.localPathOrEmpty(book.extractDir),
            ));
    if (exportable) {
      // 漫画包用漫画专属名 `<title>.manga.zip`（所有者 2026-10-21：书籍和漫画分开），
      // EPUB 仍是 `<title>.epub`。旧版本把漫画包也传成 `<title>.epub`：远端已有那份
      // 旧名就算已有，不再传第二份（读取方新旧名都认，导入一律按内容嗅探分流）。
      final bool isManga = format == BookFormat.manga;
      final String fileName = isManga
          ? cloudMangaContentFileName(book.title)
          : cloudEpubContentFileName(book.title);
      final String legacyMangaName = cloudEpubContentFileName(book.title);
      final List<String> presentNames = <String>[
        fileName,
        if (isManga) legacyMangaName,
      ];
      final Set<String> listed = await remoteNames();
      String? presentName;
      for (final String name in presentNames) {
        if (listed.contains(name)) {
          presentName = name;
          break;
        }
      }
      for (final String name in presentNames) {
        if (presentName != null) break;
        if (await _backend.findContentFile(folderId, name) != null) {
          presentName = name;
        }
      }
      final int? presentSize = remoteFileSizes[presentName];
      final bool present =
          presentName != null &&
          !(presentSize != null &&
              await isTruncatedBookPackage(
                extractDir: rootRegistry.localPathOrEmpty(book.extractDir),
                packageBytes: presentSize,
              ));
      // 远端只有旧名 `<title>.epub` 的漫画包：本机知道它是漫画，补写格式标记，让各端
      // 远端清单把它归到漫画书架（ecNgkRQcTk）。不改名、不删旧包、不重传——还没升级
      // 的客户端只按 `<title>.epub` 找内容，重传一份整包又白占一倍云盘空间。
      if (isManga &&
          presentName == legacyMangaName &&
          !listed.contains(kCloudLegacyMangaMarkerAssetName)) {
        await _backend.putJsonAsset(
          folderId,
          kCloudLegacyMangaMarkerAssetName,
          <String, Object?>{
            'schemaVersion': 1,
            'format': BookFormat.manga.dbValue,
            'contentFile': legacyMangaName,
          },
        );
      }
      if (!present) {
        final Directory tmpDir = createScratchTempSync('fushi_epub_export');
        final File epubTmp = File(p.join(tmpDir.path, fileName));
        // 残缺的旧名漫画包原名换掉：还没升级的客户端只认旧名。
        final String uploadName = presentName ?? fileName;
        try {
          // 漫画 → 书目录整树 zip（manga.json 标记 + 页图）；EPUB → 既有重打包。
          // 此前恒走 repackageExtractedEpub：漫画目录无 EPUB 根 → 恒 false →
          // 漫画在所有云盘后端静默永不上传。
          final bool built = format == BookFormat.manga
              ? await repackageMangaBook(
                  rootRegistry.localPathOrEmpty(book.extractDir),
                  epubTmp.path,
                )
              : await repackageExtractedEpub(
                  rootRegistry.localPathOrEmpty(book.extractDir),
                  epubTmp.path,
                );
          if (built) {
            await _backend.uploadContentFile(
              folderId: folderId,
              fileName: uploadName,
              file: epubTmp,
              onProgress: onContentProgress,
            );
            observations?.noteUploaded(folderId, uploadName);
          }
        } finally {
          try {
            tmpDir.deleteSync(recursive: true);
          } catch (_) {
            /* best-effort temp cleanup */
          }
        }
      }
    }

    // 书文件夹元数据：只补远端缺的，已有的绝不覆盖（覆盖写只归导出方向，见
    // [_exportBookMetadata]）。此前它们只随导出写：未读的书 EPUB 补上了，下载端
    // （importRemoteBookFolder）却永远读不到标签 / 自定义 CSS / 漫画阅读设置。
    await _exportBookMetadata(
      book: book,
      folderId: folderId,
      skip: (String assetName) async =>
          (await remoteNames()).contains(assetName),
    );
  }

  /// 只在已决定导出时发布可变元数据；缺失文件修复不拥有这些 sidecar。
  ///
  /// [skip] 非空时逐个 sidecar 问一次：返回 true 就不写（补缺路径用它跳过远端已有的）。
  Future<void> _exportBookMetadata({
    required EpubBookRow book,
    required String folderId,
    Future<bool> Function(String assetName)? skip,
  }) async {
    Future<bool> wanted(String assetName) async =>
        skip == null || !await skip(assetName);
    // TODO-1165 / tags 稳健档：书标签 sidecar（LWW-element-set v2）。标签每设备本地，
    // 跨设备按名带、落地端按名归一。与内容同属「书文件夹元数据」，同受 syncContent 门控
    // （本方法仅在 syncContent 开时被 _handleExport 调用）。putJsonAsset 覆盖写权威全量
    // 快照：tagsAddedAt=当前标签名→加入戳；tagTombstones=移除墓碑名→移除戳，让远端按
    // max(add) vs max(removed) 裁决，删除/改名（旧名进墓碑+新名进 add）跨端传播、防复活。
    // v1 兼容字段 tags 仍是名单供旧端只增读取。有标签或有墓碑才写（否则无谓 PUT）。
    final Map<String, int> tagAddedAt = await _db.bookTagAddedAtByName(
      book.bookKey,
    );
    final Map<String, int> tagTombstones = await _db.tagTombstonesByName(
      book.bookKey,
      MediaKind.epub,
    );
    if ((tagAddedAt.isNotEmpty || tagTombstones.isNotEmpty) &&
        await wanted(kSyncBookTagsAssetName)) {
      await _backend
          .putJsonAsset(folderId, kSyncBookTagsAssetName, <String, Object?>{
            'schemaVersion': 2,
            'tags': tagAddedAt.keys.toList(),
            'tagsAddedAt': tagAddedAt,
            'tagTombstones': tagTombstones,
          });
    }

    // per-book 自定义 CSS sidecar（LWW by updatedAt）。用户改写的书内 CSS 存 book_css.json
    // 权威全量快照（含重置墓碑 deleted），供他端按 updatedAt 取较新落地。有行才写。
    final List<BookCustomCssRow> cssRows = await _db.getBookCssRows(book.uid);
    if (cssRows.isNotEmpty && await wanted(kSyncBookCssAssetName)) {
      await _backend.putJsonAsset(
        folderId,
        kSyncBookCssAssetName,
        <String, Object?>{
          'schemaVersion': 1,
          'files': <String, Object?>{
            for (final BookCustomCssRow r in cssRows)
              r.relativePath: <String, Object?>{
                'content': r.content,
                'deleted': r.deleted,
                'updatedAt': r.updatedAt,
              },
          },
        },
      );
    }

    final MangaReaderOverrideRow? readerOverride = await _db
        .getMangaReaderOverride(book.uid);
    if (readerOverride != null && await wanted(kSyncMangaReaderAssetName)) {
      await _backend
          .putJsonAsset(folderId, kSyncMangaReaderAssetName, <String, Object?>{
            'schemaVersion': 1,
            'overrides': jsonDecode(readerOverride.overridesJson),
            'updatedAt': readerOverride.updatedAt,
            'deleted': readerOverride.deleted,
          });
    }
  }

  // ── Statistics merge ──────────────────────────────────────────────

  List<TtuStatistics> _mergeStatistics(
    List<TtuStatistics> localStats,
    List<TtuStatistics> externalStats,
    StatisticsSyncMode mode,
  ) => mergeStatistics(localStats, externalStats, mode);

  // ── DB helpers ────────────────────────────────────────────────────

  Future<List<TtuStatistics>> _getLocalStatsForBook(String title) async {
    // 只读这本书的行：旧实现每导入 / 导出一本书就把整张统计表读进来再按书名过滤，
    // N 本书一轮是 O(N × 全表)（jHQpTfjrNB）。
    final rows = await _db.getReadingStatisticsForTitle(title);
    return rows
        .map(
          (r) => TtuStatistics(
            title: r.title,
            dateKey: r.dateKey,
            charactersRead: r.charactersRead,
            readingTimeSec: r.readingTimeMs / 1000.0,
            minReadingSpeed: 0,
            altMinReadingSpeed: 0,
            lastReadingSpeed: 0,
            maxReadingSpeed: 0,
            lastStatisticModified: r.lastStatisticModified,
          ),
        )
        .toList();
  }

  Future<void> _writeStatisticsToDb(List<TtuStatistics> stats) async {
    if (stats.isEmpty) return;
    await _db.transaction(() async {
      for (final stat in stats) {
        await _db.setReadingStatistic(
          ReadingStatisticsCompanion(
            title: Value(stat.title),
            dateKey: Value(stat.dateKey),
            charactersRead: Value(stat.charactersRead),
            readingTimeMs: Value((stat.readingTimeSec * 1000).round()),
            lastStatisticModified: Value(stat.lastStatisticModified),
          ),
        );
      }
    });
  }

  /// 读一本书的封面字节；路径不存在或读失败一律返回 `null`（与旧的
  /// `coverData == null` 同义，后端据此跳过封面上传）。只被
  /// [SyncCoverDataProvider] 回调调用，即只在后端真要上传封面时才执行。
  static Future<Uint8List?> _readCoverBytes(String coverPath) async {
    try {
      final File file = File(coverPath);
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (e) {
      debugPrint('[sync] cover image read failed: $e');
      return null;
    }
  }

  // ── Drive cache persistence ───────────────────────────────────────

  /// 上次真正落盘的根 folderId / 书名→folderId 映射（TODO-2657 脏判定基线）。
  ///
  /// [_persistDriveCache] 每本书都被调一次。稳态（所有书都缓存命中）下这张映射表
  /// 一字不变，旧实现却每本书都 `jsonEncode` 整表 + upsert 一次外加一次
  /// `setRootFolderId`，N 本书写出 O(N²) 字节的纯重复。只在内容真变时写。
  ///
  /// **崩溃安全语义逐字不变**：这不是「攒到整轮结束再落盘」。任何新学到的
  /// folderId 都让映射表相对基线变脏，因而仍在该书 `syncBook` 返回前落盘；中途
  /// 崩溃时已同步书的 folderId 一个都不会丢。被跳过的只有「内容与磁盘完全相同」
  /// 的重写，跳过它按定义不可能丢信息。
  String? _persistedRootFolderId;
  Map<String, String> _persistedFolderCache = const <String, String>{};

  Future<void> _restoreDriveCache() async {
    if (_backend.cachedRootFolderId != null) return;
    final rootId = await _repo.getRootFolderId(_scope);
    final folderCache = await _repo.getFolderCache(_scope);
    _backend.restoreCache(rootFolderId: rootId, titleToFolderId: folderCache);
    // 刚读出来的就是磁盘现值，直接当脏判定基线，省掉「恢复后第一次落盘」的无谓
    // 整表重写。刻意用**未经 normalizeFolderId 归一化**的原值：这样 restoreCache
    // 的尾斜杠自愈（BUG-845）仍会被判为「变脏」并写回磁盘，被污染的持久化缓存照旧
    // 在下一次落盘时清干净。
    _persistedRootFolderId = rootId;
    _persistedFolderCache = Map<String, String>.unmodifiable(folderCache);
  }

  Future<void> _persistDriveCache() async {
    final rootId = _backend.cachedRootFolderId;
    if (rootId != null && rootId != _persistedRootFolderId) {
      await _repo.setRootFolderId(_scope, rootId);
      _persistedRootFolderId = rootId;
    }
    final cache = _backend.cachedFolderIds;
    if (cache.isNotEmpty && !_sameFolderCache(cache, _persistedFolderCache)) {
      await _repo.setFolderCache(_scope, cache);
      _persistedFolderCache = Map<String, String>.unmodifiable(cache);
    }
  }

  static bool _sameFolderCache(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final MapEntry<String, String> entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }
}

List<TtuStatistics> mergeStatistics(
  List<TtuStatistics> localStats,
  List<TtuStatistics> externalStats,
  StatisticsSyncMode mode,
) {
  if (mode == StatisticsSyncMode.replace) return externalStats;

  final grouped = <String, TtuStatistics>{};
  for (final stat in localStats) {
    grouped[stat.dateKey] = stat;
  }
  for (final stat in externalStats) {
    final existing = grouped[stat.dateKey];
    if (existing == null) {
      grouped[stat.dateKey] = stat;
    } else {
      grouped[stat.dateKey] = TtuStatistics(
        title: stat.title,
        dateKey: stat.dateKey,
        charactersRead: max(existing.charactersRead, stat.charactersRead),
        readingTimeSec: max(existing.readingTimeSec, stat.readingTimeSec),
        minReadingSpeed:
            existing.minReadingSpeed > 0 && stat.minReadingSpeed > 0
            ? min(existing.minReadingSpeed, stat.minReadingSpeed)
            : max(existing.minReadingSpeed, stat.minReadingSpeed),
        altMinReadingSpeed:
            existing.altMinReadingSpeed > 0 && stat.altMinReadingSpeed > 0
            ? min(existing.altMinReadingSpeed, stat.altMinReadingSpeed)
            : max(existing.altMinReadingSpeed, stat.altMinReadingSpeed),
        lastReadingSpeed: max(existing.lastReadingSpeed, stat.lastReadingSpeed),
        maxReadingSpeed: max(existing.maxReadingSpeed, stat.maxReadingSpeed),
        lastStatisticModified: max(
          existing.lastStatisticModified,
          stat.lastStatisticModified,
        ),
        // 「读完」标记两侧谁有就留谁的（合并不得替 ッツ 抹掉读完）。
        completedBook: stat.completedBook ?? existing.completedBook,
        completedData: stat.completedData ?? existing.completedData,
      );
    }
  }
  return grouped.values.toList();
}

/// [SyncManager._planBookChanges] 的结果：要进逐本阶段的书 + 开轮读到的本地时间戳。
class _BookChangePlan {
  const _BookChangePlan({required this.toSync, required this.localStamps});

  final List<EpubBookRow> toSync;

  /// bookUid → 本地戳：有书级进度的书取书级进度 updatedAt，章节式漫画取它统计行的最新
  /// `lastStatisticModified`（没有就不在表里）。
  final Map<String, int> localStamps;
}
