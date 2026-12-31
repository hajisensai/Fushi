import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_controller.dart'
    show kRestorePointReasonSyncDownload, takePreOperationRestorePoint;
import 'package:fushi/src/sync/book_change_gate.dart'
    show publishOwnBookManifestAfterBookSync;
import 'package:fushi/src/sync/cloud_book_content_names.dart';
import 'package:fushi/src/sync/interconnect_book_progress_sync.dart';
import 'package:fushi/src/sync/interconnect_playback_position_sync.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_audiobook_fetch.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart'
    show remoteAudiobookRevisionKeyForBook;
import 'package:fushi/src/sync/remote_audiobook_revision_store.dart'
    show recordRemoteAudiobookPackageDownload;
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi/src/sync/sync_resource_locks.dart';
import 'package:fushi/src/sync/sync_state_apply_lock.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi/src/sync/progress_only_eligibility.dart';
import 'package:fushi/src/sync/paged_book_sync_position.dart';
import 'package:fushi/src/sync/position_converter.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/sync_baseline_scope.dart'
    show SyncRemoteIdentityUnavailableError, progressBaselineStorageFor;
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/sync/sync_message_dialog.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_peer_gap_ui.dart';
import 'package:fushi/src/sync/sync_progress_resolver.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_folder_recovery.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/sync/synced_book_import.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';

enum SyncChoice { skip, useLocal, useRemote }

class SyncCompareEntry {
  SyncCompareEntry({
    required this.title,
    required this.bookKey,
    this.remoteFolderId,
    this.remoteLiveTitle,
    this.syncsBookProgress = true,
    this.remoteHasContent = true,
    this.remoteAudioBookId,
    this.remoteLiveAudiobookKey,
    this.localProgress,
    this.localUpdatedAt,
    this.remoteProgress,
    this.remoteUpdatedAt,
    this.localStatsCount,
    this.remoteStatsCount,
    this.localAudioPosMs,
    this.remoteAudioPosSec,
    this.base,
    this.liveAction,
    this.liveLocalProgress,
    this.liveRemoteProgress,
    this.liveLocalAudio,
    this.liveRemoteAudio,
    this.liveHostPin,
    this.localPage,
    this.remotePage,
    this.pageCount,
  });

  final String title;
  final String? bookKey;

  /// 远端书籍文件夹的原生定位符（删除整本远端书用）；本端独有书为 null。
  final String? remoteFolderId;

  /// Fushi 互联 live library 里的书名。它没有 WebDAV 书文件夹，下载必须走
  /// `/api/library/books/<title>`，不能交给 [importRemoteBookFolder]。
  final String? remoteLiveTitle;

  /// 这一行的书级进度是否参与同步（BUG-5359）。两个通道、sweep、退出书同步同一个判据
  /// [BookProgressShape.hasBookLevel]：章节式漫画没有书级进度（设计 §3.9）。为 false
  /// 时书级进度不判方向、不报冲突（[hasConflict] / [isSynced] / [autoDirection]），
  /// 「应用」也不碰书级端点；有声书断点照常走它自己的维度。
  final bool syncsBookProgress;

  /// 该远端文件夹是否含可下载的书内容（`.epub` / `.manga.zip`）。仅对「远端独有」书有意义：为 false
  /// 时是只剩同步元数据的孤儿，不能当可下载书（避免 BUG-049 幽灵下载），但条目保留
  /// 以便删除。本端已有书 / 本端独有书恒为 true（不参与远端下载判定）。
  final bool remoteHasContent;

  /// 远端独有且确有内容可下载（[remoteFolderId] 非空且 [remoteHasContent]）。
  bool get isDownloadableRemoteOnly =>
      bookKey == null &&
      (remoteFolderId != null || remoteLiveTitle != null) &&
      remoteHasContent;

  /// 远端有声书资产（audiobook.fushiaudio）的原生定位符；无远端有声书为 null。
  final String? remoteAudioBookId;

  /// 互联 host 上与这本书对应的有声书身份（[RemoteAudiobookInfo.identity]）；host
  /// 没有这本书的有声书、或不是互联通道时为 null。有它，「应用」才会按选择把有声书
  /// 断点经 live 端点落到 host / 本机。
  final String? remoteLiveAudiobookKey;

  final double? localProgress;
  final int? localUpdatedAt;
  final double? remoteProgress;
  final int? remoteUpdatedAt;
  final int? localStatsCount;
  final int? remoteStatsCount;
  final int? localAudioPosMs;
  final double? remoteAudioPosSec;

  /// 页式书（漫画 / PDF）两侧的 0-based 页码；EPUB / 该侧无记录为 null。
  /// 页式书的分数只是页序 ÷ 总页数，用户要看的是「读到第几页」（见
  /// paged_book_sync_position）。
  final int? localPage;
  final int? remotePage;

  /// 页式书总页数；在线漫画（`sectionIndex` 是章内页码）与 EPUB 为 null。
  final int? pageCount;

  /// 共同祖先基线（progress 维度时间戳）；用于把「时间戳不等」收紧为「真分叉」。
  final int? base;

  /// 互联 live 进度的三方判定结论（BUG-2506）。非 null 表示这一行的远端进度
  /// 来自 host DB（`/api/library/books/<key>/progress`）而不是 WebDAV 文件箱，
  /// 冲突 / 方向 / 应用都按它走：文件箱里 `progress_*.json` 只有 client 自己写、
  /// host 从不读回，对互联通道它描述不了「host 与本机的分歧」。
  final RegisterSyncAction? liveAction;

  /// 加载时 live 探测读到的本机 / host 书进度（[liveAction] 的判定输入，BUG-4432）。
  /// 「应用」按用户**在这一行看到的** host 值落地：选本机时它是推送的前置条件，
  /// 选远端时 host 已不是它就不落地。加载时探测失败为 null。
  final RemoteBookProgress? liveLocalProgress;
  final RemoteBookProgress? liveRemoteProgress;

  /// 加载时读到的本机 / host 有声书断点（带时间戳，只在互联通道填）。有声书断点
  /// 有自己的三方判定，「应用」不把书的选择直接套给它：只有真分叉、且 host 仍是
  /// 用户在这一行看到的 [liveRemoteAudio] 时才按这一行的选择落地。host 没有这本书
  /// 的有声书或从没记过断点时为 null。
  final PlaybackPosition? liveLocalAudio;
  final PlaybackPosition? liveRemoteAudio;

  /// 加载这一行的 live 值时会话所连的 host（BUG-4434，只在互联通道填）。「应用」时
  /// 会话已换了 host，这一行看到的 host 值就不属于现在这台 host：不落地。
  final InterconnectHostPin? liveHostPin;

  bool get hasLocal => localUpdatedAt != null;
  bool get hasRemote => remoteUpdatedAt != null;

  /// 冲突 = 双边都偏离共同祖先 base（真分叉），不再是简单的时间戳不等。
  /// 单边改动（一边等于 base）由 [decideFileBoxProgress] 判为自动方向，不算冲突。
  /// 互联 live 行按位置基线三方判定（[liveAction]，BUG-2506）。
  bool get hasConflict => !syncsBookProgress
      ? false
      : liveAction != null
      ? liveAction == RegisterSyncAction.conflict
      : decideFileBoxProgress(
              local: localUpdatedAt,
              remote: remoteUpdatedAt,
              base: base,
            ) ==
            RegisterSyncAction.conflict;
  bool get isSynced => !syncsBookProgress
      ? true
      : liveAction != null
      ? liveAction == RegisterSyncAction.synced
      : hasLocal && hasRemote && localUpdatedAt == remoteUpdatedAt;
  bool get needsManualChoice => hasConflict;

  SyncDirection get autoDirection {
    if (!syncsBookProgress) return SyncDirection.synced;
    switch (liveAction) {
      case RegisterSyncAction.synced:
        return SyncDirection.synced;
      case RegisterSyncAction.pushLocal:
        return SyncDirection.exportToTtu;
      case RegisterSyncAction.applyRemote:
        return SyncDirection.importFromTtu;
      case RegisterSyncAction.conflict:
      case null:
        break;
    }
    if (!hasLocal && !hasRemote) return SyncDirection.synced;
    if (!hasLocal) return SyncDirection.importFromTtu;
    if (!hasRemote) return SyncDirection.exportToTtu;
    if (localUpdatedAt! > remoteUpdatedAt!) return SyncDirection.exportToTtu;
    if (remoteUpdatedAt! > localUpdatedAt!) return SyncDirection.importFromTtu;
    return SyncDirection.synced;
  }
}

/// 一条词典对比项：按词典名对齐本端与远端的存在性。
class SyncDictEntry {
  SyncDictEntry({
    required this.name,
    required this.hasLocal,
    this.remoteAssetId,
    this.displayName,
  });

  final String name;
  final bool hasLocal;

  /// 词典改名（v95）：本地那本改过名时的显示名，只用于渲染这一行的标题。
  /// [name] 是身份（远端资产名 `<name>.fushidict`、本地删除的键），永不翻译。
  /// 远端独有的条目本地没有元数据行 → null → 显示 [name]。
  final String? displayName;

  String get shownName =>
      (displayName?.trim().isNotEmpty ?? false) ? displayName!.trim() : name;

  /// 远端词典资产（`<name>.fushidict`）定位符；远端没有则 null。
  final String? remoteAssetId;

  bool get hasRemote => remoteAssetId != null;

  /// Every side that actually holds this dictionary, local first. A bare
  /// "Remote" for a dictionary that is also installed locally made it look
  /// identical to a cloud-only one (#1473).
  String get presenceLabel => <String>[
    if (hasLocal) t.sync_compare_local,
    if (hasRemote) t.sync_compare_remote,
  ].join(' · ');
}

/// True if a remote book folder holds a downloadable book content asset
/// (`.epub`, or a manga package `.manga.zip` — [isRemoteBookContentName]).
/// Mirrors [importRemoteBookFolder]'s content lookup so the compare list never
/// offers a download it can't fulfil (BUG-049). Errs toward *showing* the entry
/// when the listing fails, so a transient error never hides a real remote book.
Future<bool> _remoteFolderHasContent(
  SyncRemote backend,
  String folderId,
) async {
  try {
    final List<AssetEntry> children = await backend.listChildren(folderId);
    return children.any(
      (AssetEntry e) => !e.isFolder && isRemoteBookContentName(e.name),
    );
  } catch (e) {
    developer.log(
      'Failed to check remote content for "$folderId"',
      error: e,
      name: 'SyncCompare',
    );
    return true;
  }
}

/// host 是否宣告 progress-only 记录（`liveLibrary.progressOnly`）。能力表读不到时按不支持
/// 处理、记诊断：这只决定对比弹窗多不多列几行 live 行，与 bind 失败同纪律。
Future<bool> _hostKeepsProgressOnly(InterconnectSyncBackend backend) async {
  try {
    return (await backend.hostCapabilities()).has(HostCapability.progressOnly);
  } catch (e) {
    developer.log(
      'Failed to read host capabilities for progress-only rows',
      error: e,
      name: 'SyncCompare',
    );
    return false;
  }
}

/// Test seam for [_fetchCompareData] (the production builder is private).
@visibleForTesting
Future<List<SyncCompareEntry>> fetchCompareDataForTest(
  FushiDatabase db,
  SyncRemote backend,
) => _fetchCompareData(db, backend);

Future<List<SyncCompareEntry>> _fetchCompareData(
  FushiDatabase db,
  SyncRemote backend,
) async {
  final repo = SyncRepository(db);
  final InterconnectSyncBackend? host = liveHostOf(backend);
  // 文件箱通道才有书文件夹；互联后端在类型上就没有那一半。
  final SyncBackend? store = fileStoreOf(backend);

  // 反馈 kM-Gb_Xnu-：互联通道的真相源是 host 数据库：远端书 = host 书库，进度 / 统计 /
  // 有声书断点都取 host 的。
  final List<SyncFileRef> remoteBooks;
  if (store == null) {
    remoteBooks = const <SyncFileRef>[];
  } else {
    await _restoreFolderCache(store, repo);
    // Reserved asset namespaces (e.g. __dictionaries__) live alongside book
    // folders under the root; they are not books and must not appear as
    // phantom compare entries.
    remoteBooks = (await withSyncRoot(
      store,
      repo,
      store.listBooks,
    )).where((SyncFileRef f) => !isReservedSyncFolderName(f.name)).toList();
    store.cacheBookFolderIds(remoteBooks);
  }
  final List<RemoteBookInfo> liveBooks = host != null
      ? await host.listRemoteBooks()
      : [];
  final localBooks = await db.getAllEpubBooks();

  final allTitles = <String>{};
  final localByTitle = <String, EpubBookRow>{};
  for (final b in localBooks) {
    localByTitle[b.title] = b;
    allTitles.add(b.title);
  }

  final remoteByTitle = <String, SyncFileRef>{};
  for (final f in remoteBooks) {
    remoteByTitle[f.name] = f;
    final cleaned = unsanitizeTtuFilename(f.name);
    if (cleaned != f.name) remoteByTitle[cleaned] = f;
    allTitles.add(cleaned);
  }
  final liveByTitle = <String, RemoteBookInfo>{};
  for (final RemoteBookInfo book in liveBooks) {
    liveByTitle[book.title] = book;
    allTitles.add(book.title);
  }

  final allStats = await db.getAllReadingStatistics();
  final statCountByTitle = <String, int>{};
  for (final r in allStats) {
    statCountByTitle[r.title] = (statCountByTitle[r.title] ?? 0) + 1;
  }

  // Fetch remote data in parallel batches to avoid Drive API rate limits
  final remoteDataMap = <String, _RemoteBookData>{};
  final remoteJobs = <MapEntry<String, String>>[];
  for (final title in allTitles) {
    final sanitized = sanitizeTtuFilename(title);
    final remote = remoteByTitle[title] ?? remoteByTitle[sanitized];
    if (remote != null) {
      remoteJobs.add(MapEntry(title, remote.id));
    }
  }
  const batchSize = 5;
  for (var i = 0; i < remoteJobs.length; i += batchSize) {
    final batch = remoteJobs.skip(i).take(batchSize).toList();
    final results = await Future.wait(
      // remoteJobs 来自 remoteBooks：只有文件箱通道（store 非空）才有。
      batch.map(
        (e) => store == null
            ? Future<_RemoteBookData>.value(const _RemoteBookData())
            : _fetchRemoteBookData(store, e.value),
      ),
    );
    for (var j = 0; j < batch.length; j++) {
      remoteDataMap[batch[j].key] = results[j];
    }
  }

  // BUG-2506：互联通道的书进度真相在 host DB，不在 WebDAV 文件箱。对「本机有、
  // host 也有」的书按 live 端点取 host 进度 + 位置基线做三方判定，与 sweep
  // （SyncOrchestrator._syncBookProgressLive）同一份纯函数、同一份 IO 层，弹出来
  // 的冲突和 sweep 报出来的冲突才是同一批。
  final Map<String, _LiveProgressRow> liveProgressByTitle =
      <String, _LiveProgressRow>{};
  InterconnectHostPin? liveHostPin;
  if (host != null) {
    final InterconnectBookProgressSync liveSync = InterconnectBookProgressSync(
      db: db,
      backend: host,
    );
    // 这次加载绑在此刻所连的 host 上（BUG-4434）；绑不上（连不到 host）时 live 行
    // 都退回文件箱口径，与逐本 GET 失败同纪律。
    bool bound = true;
    try {
      await liveSync.bind();
      liveHostPin = liveSync.pin;
    } catch (e) {
      bound = false;
      developer.log(
        'Failed to bind live progress to the connected host',
        error: e,
        name: 'SyncCompare',
      );
    }
    // host 没有的书：host 宣告了 progress-only（设计稿 2026-11-28 §6.4）时，可记录的书
    // （[progressOnlyEligibleBook]）照样按 live 行判定——两台设备首次同步前各读过一段，
    // 那份冲突只在这里能解；不列的话 sweep 报了冲突、弹窗里却什么都没有。
    final bool progressOnly =
        bound &&
        localBooks.any(
          (EpubBookRow b) =>
              !liveByTitle.containsKey(b.title) && progressOnlyEligibleBook(b),
        ) &&
        await _hostKeepsProgressOnly(host);
    final List<EpubBookRow> liveJobs = <EpubBookRow>[
      if (bound)
        for (final EpubBookRow b in localBooks)
          if ((liveByTitle.containsKey(b.title) ||
                  (progressOnly && progressOnlyEligibleBook(b))) &&
              b.progressShape.hasBookLevel)
            b,
    ];
    for (var i = 0; i < liveJobs.length; i += batchSize) {
      final List<EpubBookRow> batch = liveJobs.skip(i).take(batchSize).toList();
      final List<_LiveProgressRow?> rows = await Future.wait(
        batch.map((EpubBookRow b) => _fetchLiveProgress(liveSync, b)),
      );
      for (var j = 0; j < batch.length; j++) {
        final _LiveProgressRow? row = rows[j];
        if (row != null) liveProgressByTitle[batch[j].title] = row;
      }
    }
  }

  // 互联：统计数与有声书断点同样取 host 的（host 聚合快照 / host 有声书清单）。
  final _LiveCompareExtras? liveExtras = host != null
      ? await _fetchLiveCompareExtras(host, localBooks)
      : null;

  // 文件箱进度基线的存储维度（BUG-4434）：挂在当前远端名下，与 SyncManager 读写
  // 的是同一行。认不出远端账号（[SyncRemoteIdentityUnavailableError]）时没有可用
  // 的共同祖先，按无基线展示（时间戳不等即冲突），不挑别人的槽。
  String? fileBoxBaseDimension;
  try {
    fileBoxBaseDimension = store == null
        ? null
        : await progressBaselineStorageFor(db, store);
  } on SyncRemoteIdentityUnavailableError {
    fileBoxBaseDimension = null;
  }

  final Map<String, int> fileBoxBases = fileBoxBaseDimension == null
      ? const <String, int>{}
      : await db.getSyncBaselinesForDimension(fileBoxBaseDimension);
  final Map<String, BookPosition> localPositions = await db.getBookPositionsFor(
    localBooks.map((EpubBookRow b) => b.uid),
  );
  final Map<String, AudiobookPosition> localAudioPositions =
      await AudiobookStateStore(db).allPositions();

  final entries = <SyncCompareEntry>[];

  for (final title in allTitles) {
    final local = localByTitle[title];

    double? localProg;
    int? localPage;
    int? localUpdatedAt;
    int? localStatsCount;
    int? localAudioMs;
    PlaybackPosition? liveLocalAudio;

    if (local != null) {
      try {
        final BookPosition? pos = localPositions[local.uid];
        if (pos != null) {
          if (isPagedSyncBook(local)) {
            // 漫画 / PDF：sectionIndex 是页码，字符表为空（按字符折算恒 0%）。
            localPage = pos.sectionIndex < 0 ? 0 : pos.sectionIndex;
            localProg = pagedProgressFraction(
              pageIndex: localPage,
              pageCount: pagedSyncPageCount(local),
            );
          } else {
            final chapters = parseChaptersJson(local.chaptersJson);
            final total = totalCharacterCount(chapters);
            final explored = toExploredCharCount(
              sectionIndex: pos.sectionIndex,
              normCharOffset: pos.normCharOffset,
              chapters: chapters,
            );
            localProg = total > 0 ? explored / total : 0;
          }
          localUpdatedAt = pos.updatedAt;
        }
        localStatsCount = statCountByTitle[title];
        final String? liveAudioKey =
            liveExtras?.audiobookKeyByBookKey[local.bookKey];
        if (liveAudioKey != null) {
          // 互联：带时间戳读，「应用」按有声书自己的三方判定落地要用它。
          liveLocalAudio = await InterconnectPlaybackPositionSync(
            db: db,
            backend: host!,
            kind: PlaybackPositionKind.audiobook,
          ).localValue(liveAudioKey);
          localAudioMs = liveLocalAudio.positionMs;
        } else {
          localAudioMs = localAudioPositions[local.bookKey]?.positionMs ?? 0;
        }
        if (localAudioMs == 0) localAudioMs = null;
      } catch (e) {
        developer.log(
          'Failed to parse local data for "$title"',
          error: e,
          name: 'SyncCompare',
        );
      }
    }

    final remoteData = remoteDataMap[title];
    final remote =
        remoteByTitle[title] ?? remoteByTitle[sanitizeTtuFilename(title)];
    final live = liveByTitle[title];

    // Whether this remote book folder actually holds downloadable book content.
    // Only meaningful (and only checked, to save a round-trip) for remote-only
    // books: a folder with no local book and no .epub is an orphan that holds
    // only sync metadata, so it must NOT be offered as a download that
    // importRemoteBookFolder can never satisfy — the phantom "download" row
    // that never clears (BUG-049). The row is still kept so it can be deleted.
    final bool remoteHasContent = local == null
        ? (remote != null
              ? await _remoteFolderHasContent(backend, remote.id)
              // 互联 live 条目：host 对漫画 / PDF 恒 hasContent=false（那是 EPUB
              // 内容树判据），漫画内容走 hasMangaContent、PDF 走 hasPdfContent ——
              // 只看 hasContent 会让它们在对比弹窗里连下载入口都不出现。与
              // _syncBooksContentLive 同判据取并。
              : (live == null
                    ? true
                    : (live.hasBookShelfContent || live.hasMangaContent)))
        : true;

    // 跨设备资产身份与 SyncManager 一致：sanitizeTtuFilename(title)。读共同祖先
    // 基线，让「时间戳不等」收紧为「真分叉」冲突判定。基线行按通道分槽
    // 并挂在远端名下（见上方 fileBoxBaseDimension），与 SyncManager 读写的是同一行。
    final int? base = kFileBoxProgressStampRegister.baselineFromStored(
      fileBoxBases[sanitizeTtuFilename(title)],
    );

    // 互联 live 行：远端进度 / 时间戳换成 host DB 的（BUG-2506）；host 无记录时
    // 远端显示「无数据」而不是文件箱里 client 自己上次导出的旧值。
    final _LiveProgressRow? liveRow = liveProgressByTitle[title];
    final bool paged = local != null && isPagedSyncBook(local);
    final int? pageCount = local == null ? null : pagedSyncPageCount(local);
    // 页式书远端页码：互联取 host 的 sectionIndex，云文件箱取 exploredCharCount
    // （页式书里它就是页码，见 paged_book_sync_position）。
    final int? remotePage = !paged
        ? null
        : liveRow != null
        ? (liveRow.remote.updatedAtMs > 0
              ? clampPagedSyncPageIndex(liveRow.remote.sectionIndex, pageCount)
              : null)
        : (remoteData?.exploredCharCount == null
              ? null
              : clampPagedSyncPageIndex(
                  remoteData!.exploredCharCount!,
                  pageCount,
                ));
    final double? remoteProg = liveRow != null
        ? (liveRow.remote.updatedAtMs > 0 && local != null
              ? _fractionOf(liveRow.remote, local)
              : null)
        : paged && remotePage != null
        // 按本机总页数重算：修复前导出的旧文件 progress 恒 0。
        ? pagedProgressFraction(pageIndex: remotePage, pageCount: pageCount)
        : remoteData?.progress;
    final int? remoteUpdatedAt = liveRow != null
        ? (liveRow.remote.updatedAtMs > 0 ? liveRow.remote.updatedAtMs : null)
        : remoteData?.updatedAt;

    entries.add(
      SyncCompareEntry(
        title: title,
        bookKey: local?.bookKey,
        remoteFolderId: remote?.id,
        remoteLiveTitle: live?.title,
        syncsBookProgress: local == null || local.progressShape.hasBookLevel,
        remoteHasContent: remoteHasContent,
        remoteAudioBookId: remoteData?.audioBookId,
        remoteLiveAudiobookKey: local == null
            ? null
            : liveExtras?.audiobookKeyByBookKey[local.bookKey],
        localProgress: localProg,
        localUpdatedAt: localUpdatedAt,
        remoteProgress: remoteProg,
        remoteUpdatedAt: remoteUpdatedAt,
        localStatsCount: localStatsCount,
        remoteStatsCount: liveExtras != null
            ? liveExtras.statCountByTitle[title]
            : remoteData?.statsCount,
        localAudioPosMs: localAudioMs,
        remoteAudioPosSec: liveExtras != null
            ? (local == null
                  ? null
                  : liveExtras.audioPosSecByBookKey[local.bookKey])
            : remoteData?.audioPosSec,
        base: base,
        liveAction: liveRow?.action,
        liveLocalProgress: liveRow?.local,
        liveRemoteProgress: liveRow?.remote,
        liveLocalAudio: liveLocalAudio,
        liveRemoteAudio: local == null
            ? null
            : liveExtras?.audioPositionByBookKey[local.bookKey],
        liveHostPin: liveHostPin,
        localPage: localPage,
        remotePage: remotePage,
        pageCount: pageCount,
      ),
    );
  }

  // BUG-1576：folder 缓存按通道分槽落盘。对比对话框拿的是**某一条**已解析通道的
  // 后端（冲突提示器注入的就是出冲突那条通道），写回全局单份键会把另一条通道的
  // 目录布局覆盖掉。
  // 互联没有文件箱，也就没有 folder 缓存要写回。
  if (store != null) {
    final SyncChannelScope scope = syncChannelScopeOf(store);
    final rootIdNow = store.cachedRootFolderId;
    if (rootIdNow != null) await repo.setRootFolderId(scope, rootIdNow);
    final cache = store.cachedFolderIds;
    if (cache.isNotEmpty) await repo.setFolderCache(scope, cache);
  }

  return entries;
}

/// 互联对比表格里统计数 / 有声书列的 host 真相（反馈 kM-Gb_Xnu-）。
class _LiveCompareExtras {
  const _LiveCompareExtras({
    required this.statCountByTitle,
    required this.audiobookKeyByBookKey,
    required this.audioPosSecByBookKey,
    required this.audioPositionByBookKey,
  });

  /// 书名 → host `reading_statistics` 里这本书的行数（与本机列同口径：按天一行）。
  /// 老 host（无聚合端点）/ 取数失败时为空 → 表格显示「无数据」。
  final Map<String, int> statCountByTitle;

  /// 本机 bookKey → host 上这本书的有声书身份。
  final Map<String, String> audiobookKeyByBookKey;

  /// 本机 bookKey → host 有声书断点（秒）。host 有有声书但从没记过断点时不在表里。
  final Map<String, double> audioPosSecByBookKey;

  /// 本机 bookKey → host 有声书断点（带时间戳），与 [audioPosSecByBookKey] 同口径
  /// 同条目；「应用」以它为用户看到的 host 值（[SyncCompareEntry.liveRemoteAudio]）。
  final Map<String, PlaybackPosition> audioPositionByBookKey;
}

/// 取 host 的统计与有声书断点。两样各自容错：一样取不到只让那一列显示「无数据」，
/// 不让整个对比弹窗失败（与 [_fetchLiveProgress] 同纪律）。
Future<_LiveCompareExtras> _fetchLiveCompareExtras(
  InterconnectSyncBackend backend,
  List<EpubBookRow> localBooks,
) async {
  final Map<String, int> statCountByTitle = <String, int>{};
  try {
    // HBK-AUDIT-028：整份快照在后台解码，只回「每本书几条统计」的小表；顶层非
    // object 当空快照（无统计）。host 没有聚合端点 = 这一列无数据。
    if (await backend.getRemoteAggregateBody() case AggregateRemoteSnapshot(
      :final Uint8List body,
    )) {
      statCountByTitle.addAll(
        await AggregateSyncService.readingStatCountsByTitle(body),
      );
    }
  } catch (e) {
    developer.log(
      'Failed to fetch host statistics for compare',
      error: e,
      name: 'SyncCompare',
    );
  }

  final Map<String, String> audiobookKeyByBookKey = <String, String>{};
  final Map<String, double> audioPosSecByBookKey = <String, double>{};
  final Map<String, PlaybackPosition> audioPositionByBookKey =
      <String, PlaybackPosition>{};
  try {
    final Map<String, RemoteAudiobookInfo> hostById =
        <String, RemoteAudiobookInfo>{
          for (final RemoteAudiobookInfo info
              in await backend.listRemoteAudiobooks())
            if (info.identity.isNotEmpty) info.identity: info,
        };
    final List<String> needsGet = <String>[];
    for (final EpubBookRow book in localBooks) {
      final RemoteAudiobookInfo? info = hostById[book.bookKey];
      if (info == null) continue;
      audiobookKeyByBookKey[book.bookKey] = info.identity;
      if (info.positionUpdatedAtMs > 0) {
        audioPosSecByBookKey[book.bookKey] = info.positionMs / 1000;
        audioPositionByBookKey[book.bookKey] = (
          positionMs: info.positionMs,
          updatedAtMs: info.positionUpdatedAtMs,
        );
      } else {
        // 老 host 的清单不内联断点：逐本问（与 sweep 的回落同口径）。
        needsGet.add(book.bookKey);
      }
    }
    const int batchSize = 5;
    for (int i = 0; i < needsGet.length; i += batchSize) {
      final List<String> batch = needsGet.skip(i).take(batchSize).toList();
      final List<({int positionMs, int updatedAtMs})> positions =
          await Future.wait(
            batch.map(
              (String key) =>
                  backend.remoteAudiobookPosition(audiobookKeyByBookKey[key]!),
            ),
          );
      for (int j = 0; j < batch.length; j++) {
        if (positions[j].updatedAtMs > 0) {
          audioPosSecByBookKey[batch[j]] = positions[j].positionMs / 1000;
          audioPositionByBookKey[batch[j]] = positions[j];
        }
      }
    }
  } catch (e) {
    developer.log(
      'Failed to fetch host audiobooks for compare',
      error: e,
      name: 'SyncCompare',
    );
  }
  return _LiveCompareExtras(
    statCountByTitle: statCountByTitle,
    audiobookKeyByBookKey: audiobookKeyByBookKey,
    audioPosSecByBookKey: audioPosSecByBookKey,
    audioPositionByBookKey: audioPositionByBookKey,
  );
}

Future<List<SyncDictEntry>> _fetchDictEntries(
  FushiDatabase db,
  SyncRemote backend,
) async {
  final String ns = await backend.ensureNamespace(kSyncDictionaryNamespace);
  final List<AssetEntry> remote = await backend.listChildren(ns);
  // 写侧只产新后缀；读侧必须同时认 Hibiki 时代的旧后缀 —— 云根迁移只改根文件夹
  // 名、内容原样保留，只认新后缀会让远端已有词典在对比里整片消失（表现为「远端
  // 没有、需要全量上传」）。与 sync_orchestrator 的 _isDictionaryAsset 同源口径。
  const String suffix = '.fushidict';
  const String legacySuffix = '.hibikidict';

  final Map<String, String> remoteByName = <String, String>{};
  for (final AssetEntry e in remote) {
    if (e.isFolder) continue;
    if (e.name.endsWith(suffix)) {
      remoteByName[e.name.substring(0, e.name.length - suffix.length)] = e.id;
    } else if (e.name.endsWith(legacySuffix)) {
      remoteByName[e.name.substring(0, e.name.length - legacySuffix.length)] =
          e.id;
    }
  }
  final List<DictionaryMetaRow> localRows = await db.getAllDictionaryMetadata();
  final Set<String> localNames = <String>{
    for (final DictionaryMetaRow d in localRows) d.name,
  };
  // 只用于这张列表的显示；同步身份仍是真名。
  final Map<String, String> localDisplayNames = <String, String>{
    for (final DictionaryMetaRow d in localRows)
      if (d.displayName != null && d.displayName!.trim().isNotEmpty)
        d.name: d.displayName!.trim(),
  };

  final Set<String> allNames = <String>{...localNames, ...remoteByName.keys};
  final List<SyncDictEntry> out = <SyncDictEntry>[
    for (final String n in allNames)
      SyncDictEntry(
        name: n,
        hasLocal: localNames.contains(n),
        remoteAssetId: remoteByName[n],
        displayName: localDisplayNames[n],
      ),
  ];
  // 纯本地项（远端没有、这里没得删）曾被「词典同步开关关着」过滤掉，理由是别用
  // 无关本地词典刷屏。开关没了之后这个过滤反而有害：本地独有 = 「还没上传的那些」，
  // 正是用户点设置页那个上传按钮之前要看的清单。远端项本来就始终保留（要删它）。
  out.sort(
    (SyncDictEntry a, SyncDictEntry b) =>
        a.name.toLowerCase().compareTo(b.name.toLowerCase()),
  );
  return out;
}

class _RemoteBookData {
  const _RemoteBookData({
    this.progress,
    this.exploredCharCount,
    this.updatedAt,
    this.statsCount,
    this.audioPosSec,
    this.audioBookId,
  });

  final double? progress;

  /// 云文件箱 `TtuProgress.exploredCharCount`；页式书里它是 0-based 页码。
  final int? exploredCharCount;
  final int? updatedAt;
  final int? statsCount;
  final double? audioPosSec;

  /// 远端有声书资产（audiobook.fushiaudio）的原生定位符；无则 null。
  final String? audioBookId;
}

/// 互联 live 行的取数结果（BUG-2506）：host 进度 + 本机进度 + 三方判定结论。
class _LiveProgressRow {
  const _LiveProgressRow({
    required this.local,
    required this.remote,
    required this.action,
  });

  final RemoteBookProgress local;
  final RemoteBookProgress remote;
  final RegisterSyncAction action;
}

/// 取一本书的 host 进度并做三方判定；网络失败返回 null（这一行退回文件箱口径，
/// 不让一本书的 GET 失败把整个对比弹窗炸掉）。
Future<_LiveProgressRow?> _fetchLiveProgress(
  InterconnectBookProgressSync sync,
  EpubBookRow book,
) async {
  try {
    final RemoteBookProgress remote = await sync.remoteValue(book);
    final RemoteBookProgress local = await sync.localValue(book);
    return _LiveProgressRow(
      local: local,
      remote: remote,
      action: await sync.decide(book, local: local, remote: remote),
    );
  } catch (e) {
    developer.log(
      'Failed to fetch live progress for "${book.title}"',
      error: e,
      name: 'SyncCompare',
    );
    return null;
  }
}

/// host 进度 → 阅读分数（与本机列同一算法：按本机书的章节字符表折算）。
double? _fractionOf(RemoteBookProgress progress, EpubBookRow book) {
  if (isPagedSyncBook(book)) {
    return pagedProgressFraction(
      pageIndex: progress.sectionIndex,
      pageCount: pagedSyncPageCount(book),
    );
  }
  final chapters = parseChaptersJson(book.chaptersJson);
  final int total = totalCharacterCount(chapters);
  if (total <= 0) return 0;
  final int explored = toExploredCharCount(
    sectionIndex: progress.sectionIndex,
    normCharOffset: progress.normCharOffset,
    chapters: chapters,
  );
  return explored / total;
}

Future<_RemoteBookData> _fetchRemoteBookData(
  SyncBackend backend,
  String folderId,
) async {
  try {
    final syncFiles = await backend.listSyncFiles(folderId);

    double? progress;
    int? exploredCharCount;
    int? updatedAt;
    int? statsCount;
    double? audioPosSec;
    String? audioBookId;

    final futures = <Future<void>>[];

    if (syncFiles.progress != null) {
      futures.add(
        backend.getProgressFile(syncFiles.progress!.id).then((p) {
          progress = p.progress;
          exploredCharCount = p.exploredCharCount;
          updatedAt = p.lastBookmarkModified;
        }),
      );
    }
    if (syncFiles.statistics != null) {
      futures.add(
        backend.getStatsFile(syncFiles.statistics!.id).then((s) {
          statsCount = s.length;
        }),
      );
    }
    if (syncFiles.audioBook != null) {
      audioBookId = syncFiles.audioBook!.id;
      futures.add(
        backend.getAudioBookFile(syncFiles.audioBook!.id).then((a) {
          audioPosSec = a.playbackPositionSec;
        }),
      );
    }

    await Future.wait(futures);

    return _RemoteBookData(
      progress: progress,
      exploredCharCount: exploredCharCount,
      updatedAt: updatedAt,
      statsCount: statsCount,
      audioPosSec: audioPosSec,
      audioBookId: audioBookId,
    );
  } catch (e) {
    developer.log(
      'Failed to fetch remote data for folder $folderId',
      error: e,
      name: 'SyncCompare',
    );
    return const _RemoteBookData();
  }
}

Future<void> _restoreFolderCache(
  SyncBackend backend,
  SyncRepository repo,
) async {
  if (backend.cachedRootFolderId != null) return;
  // BUG-1576：只读**本通道**那格。读全局键时，互联通道上一轮写下的绝对 URL 会被
  // 云后端当成 fileId / 被 WebDAV 当成自己的路径直接请求出去。
  final SyncChannelScope scope = syncChannelScopeOf(backend);
  final savedRoot = await repo.getRootFolderId(scope);
  final savedCache = await repo.getFolderCache(scope);
  backend.restoreCache(rootFolderId: savedRoot, titleToFolderId: savedCache);
}

/// 比较用的后端：同步真正会跑的通道里第一条认证通过的（云通道在前、互联在后）；
/// 一条都没有 = 没配过同步。设置页对话框与控制通道（`fushi_cli sync compare`）共用。
/// 理由见 [showSyncCompareDialog] 里的 BUG-1566 / BUG-047 / BUG-083 注释。
Future<SyncRemote?> resolveSyncCompareBackend(
  SyncRepository repo,
) => runExclusiveWithSync<SyncRemote?>(() async {
  for (final SyncChannel channel in await enabledSyncChannelBackends(repo)) {
    try {
      await channel.backend.restoreAuth(repo);
      if (await channel.backend.isAuthenticated) return channel.backend;
    } catch (e) {
      // 单条通道鉴权炸了只算它自己没通过：云盘令牌失效不得挡住互联通道被选中。
      developer.log(
        'Compare channel auth failed (interconnect=${channel.isInterconnect})',
        error: e,
        name: 'SyncCompare',
      );
    }
  }
  return null;
});

/// 拉一次对比数据（书 + 词典）。在同步互斥锁下跑：它会重新列远端并改写单例后端的
/// 文件夹缓存，与在途同步并发会搅乱同步的视图（BUG-083）。
Future<({List<SyncCompareEntry> books, List<SyncDictEntry> dicts})>
loadSyncCompareData(FushiDatabase db, SyncRemote backend) async {
  final results = await runExclusiveWithSync(
    () => Future.wait(<Future<Object>>[
      _fetchCompareData(db, backend),
      _fetchDictEntries(db, backend),
    ]),
  );
  return (
    books: results[0] as List<SyncCompareEntry>,
    dicts: results[1] as List<SyncDictEntry>,
  );
}

/// 每本书的默认选择（按 [SyncCompareEntry.title] 索引）：两端已一致 / 远端独有默认
/// 跳过，其余（含真分叉）按 [SyncCompareEntry.autoDirection] 取时间戳较新的一侧。
Map<String, SyncChoice> defaultSyncCompareChoices(
  List<SyncCompareEntry> entries,
) {
  final choices = <String, SyncChoice>{};
  for (final e in entries) {
    if (e.bookKey == null) {
      // remote-only 书改成行内点击下载，不再默认纳入 Apply 批量对账。
      // 只剩同步元数据的孤儿也保持 skip，避免无法完成的幽灵下载（BUG-049）。
      choices[e.title] = SyncChoice.skip;
    } else if (e.isSynced) {
      choices[e.title] = SyncChoice.skip;
    } else if (e.autoDirection == SyncDirection.importFromTtu) {
      choices[e.title] = SyncChoice.useRemote;
    } else if (e.autoDirection == SyncDirection.exportToTtu) {
      choices[e.title] = SyncChoice.useLocal;
    } else {
      choices[e.title] = SyncChoice.skip;
    }
  }
  return choices;
}

/// 按跨通道裁决簿 [decided]（见 [SyncCompareDialog.decisions]）定本通道的选择：先取
/// [defaultSyncCompareChoices]，再用簿上前一条通道已裁决过的书覆盖。返回调整后的选择与
/// **仍要裁决的冲突书名**（[decided] 为 null 时 = 全部冲突书）。冲突弹窗与非交互裁决器
/// （`sync_conflict_decider.dart`）共用这一份规则。
({Map<String, SyncChoice> choices, Set<String> undecided})
seedSyncCompareChoices(
  List<SyncCompareEntry> entries,
  Map<String, SyncChoice>? decided,
) {
  final Map<String, SyncChoice> choices = defaultSyncCompareChoices(entries);
  final Set<String> undecided = <String>{};
  for (final SyncCompareEntry e in entries) {
    final SyncChoice? prior = e.bookKey == null ? null : decided?[e.bookKey!];
    if (prior == null) {
      if (e.hasConflict) undecided.add(e.title);
      continue;
    }
    switch (prior) {
      case SyncChoice.skip:
      case SyncChoice.useLocal:
        // 「跳过」两端都不动；「用本地」是用户点名要本机这份，对哪条通道
        // 都成立——推过去就是。
        choices[e.title] = prior;
      case SyncChoice.useRemote:
        // 用户采纳的是**前一条通道**的远端，本机现在就是那个值。本通道
        // 的远端若自己也动过（只远端动 / 双方都动），那是用户从没见过的第
        // 三个值——按簿把本机推过去等于把它盖掉，正是本轮要消灭的倒灌
        // （PC 既是互联 host 又往云盘导出：选了云盘的旧值，host 自己更新
        // 的进度就这么没了）。只有本通道判「远端没动」时才沿用；真分叉照
        // 旧弹给用户看。
        final bool remoteMoved =
            e.hasConflict || e.autoDirection == SyncDirection.importFromTtu;
        if (!remoteMoved) {
          choices[e.title] = SyncChoice.useLocal;
        } else if (e.hasConflict) {
          undecided.add(e.title);
        }
    }
  }
  return (choices: choices, undecided: undecided);
}

/// [applySyncCompareChoices] 的结果。
class SyncCompareApplyResult {
  const SyncCompareApplyResult({
    required this.applied,
    required this.errors,
    this.failureReasons = const <String, String>{},
  });

  /// 真正写了东西的书数。
  final int applied;

  /// 失败的书名。
  final List<String> errors;

  /// 失败书名 → 失败原因（拿得到原因的才有）。对比弹窗把它原样显示给用户，不能
  /// 只报书名（BUG-4337：扩展源漫画「立即同步」失败时用户看不到任何原因）。
  final Map<String, String> failureReasons;

  /// 给用户看的失败明细：每本一行「书名: 原因」，没有原因的只列书名。
  String describeFailures() => errors
      .map((String title) {
        final String? reason = failureReasons[title];
        return reason == null ? title : '$title: $reason';
      })
      .join('\n');
}

/// 按 [choices]（书名 → 选择）应用 [actionable] 里的书：选本地 = 推本机这份过去，
/// 选远端 = 拉远端这份回来。云通道走 [SyncManager.syncBook]；互联通道只走 live
/// 端点（书进度、有声书断点按选择落地，统计按并集与 host 合并，反馈 kM-Gb_Xnu-），
/// 不再读写 host 上没人读的文件箱。整段在 [runExclusiveWithSync] 下跑（真实网络读写，
/// BUG-083），每本书再拿它自己的锁——互联通道的退出书同步只锁书，不等整轮。
///
/// [onProgress]：`(总进度 0..1 或 null, 当前书标签或 null = 不变)`。
/// [decisions]：跨通道裁决簿（见 [SyncCompareDialog.decisions]），null = 不记。
Future<SyncCompareApplyResult> applySyncCompareChoices({
  required FushiDatabase db,
  required SyncRemote backend,
  required List<SyncCompareEntry> actionable,
  required Map<String, SyncChoice> choices,
  required Directory tempDir,
  Map<String, SyncChoice>? decisions,
  void Function(double? progress, String? label)? onProgress,
}) {
  final total = actionable.length;
  return runExclusiveWithSync(() async {
    final repo = SyncRepository(db);
    final InterconnectSyncBackend? host = liveHostOf(backend);
    // BUG-988：手动「解决冲突并应用」与自动同步走**同一份** [resolveChannelSyncFlags]。
    // 原来只有 content 在这里做了分通道三元式，统计仍读云备份的 sync_stats_enabled
    // ——用户关掉互联「共享统计」后，手动应用一本书仍会把它的 `statistics_*.json`
    // 推给互联 host 再 merge 回本地。整份 flags 一起解析就没有漏项可言。
    final ChannelSyncFlags flags = await resolveChannelSyncFlags(
      repo,
      isInterconnect: host != null,
    );
    final bool syncStats = flags.syncStats;
    final bool syncAudioBook = flags.syncAudioBookPosition;
    final bool syncContent = flags.syncContent;
    final bool syncMangaContent = flags.syncMangaContent;
    // 互联这一轮有没有应用过本机已有的书（有才需要与 host 合并一次统计）。
    bool liveBooksTouched = false;

    var done = 0;
    // Blend per-file transfer fraction into the overall book progress so the
    // bar advances smoothly during large content downloads/uploads.
    final SyncBackend? store = fileStoreOf(backend);
    final SyncManager? manager = store == null
        ? null
        : SyncManager(
            db: db,
            backend: store,
            onContentProgress: (double fraction, [int? _]) {
              if (total > 0) {
                onProgress?.call(
                  (done + fraction.clamp(0.0, 1.0)) / total,
                  null,
                );
              }
            },
          );

    int applied = 0;
    final errors = <String>[];
    final Map<String, String> failureReasons = <String, String>{};
    for (final entry in actionable) {
      final choice = choices[entry.title]!;

      if (entry.bookKey == null) {
        // remote-only：下载并导入本地（显式用户动作，不受 syncContent 门控）。
        onProgress?.call(done / total, '(${done + 1}/$total) ${entry.title}');
        try {
          final bool imported = await importRemoteBookFolder(
            db: db,
            backend: backend,
            folderId: entry.remoteFolderId!,
            tempDir: tempDir,
          );
          if (imported) applied++;
        } on DuplicateImportCancelledException {
          // 良性：本机已有同名书，跳过。
        } on NativeLibraryUnavailableError {
          rethrow;
        } catch (e, stack) {
          errors.add(entry.title);
          failureReasons[entry.title] = friendlySyncErrorDetail(e);
          ErrorLogService.instance.log(
            'SyncCompare.download',
            'title="${entry.title}": $e',
            stack,
          );
        }
        done++;
        onProgress?.call(done / total, null);
        continue;
      }

      final book = await db.getEpubBook(entry.bookKey!);
      if (book == null) {
        done++;
        continue;
      }

      onProgress?.call(done / total, '(${done + 1}/$total) ${entry.title}');

      final direction = choice == SyncChoice.useLocal
          ? SyncDirection.exportToTtu
          : SyncDirection.importFromTtu;
      // 记到跨通道裁决簿的是用户的**真实选择**（见 [SyncCompareDialog
      // .decisions]）：「用本地」对后续通道一律推本机；「用远端」只是采纳了
      // 这一条通道的远端，后续通道的远端若自己动过仍要问用户。
      decisions?[entry.bookKey!] = choice;

      SyncApplyOutcome outcome;
      // 失败原因：syncBook 把异常收进 [SyncBookResult.error]（它自己已记进 app 日志），
      // 这里抛出来的（锁 / 互联 live）在下面 catch 里记。
      String? failureReason;
      try {
        outcome = await syncResourceLocks.withResources(
          <String>{syncBookResource(book.bookKey)},
          () async {
            if (host != null) {
              return _applyLiveChoice(
                db: db,
                backend: host,
                book: book,
                entry: entry,
                useLocal: choice == SyncChoice.useLocal,
                syncAudioBook: syncAudioBook,
              );
            }
            if (manager == null) {
              throw StateError('file-store apply on a live-host channel');
            }
            final SyncBookResult bookResult = await manager.syncBook(
              book: book,
              direction: direction,
              syncStats: syncStats,
              statsSyncMode: StatisticsSyncMode.merge,
              syncAudioBook: syncAudioBook,
              syncContent: syncContent,
              syncMangaContent: syncMangaContent,
            );
            failureReason = bookResult.error;
            return classifySyncApply(bookResult);
          },
        );
      } catch (e, stack) {
        outcome = SyncApplyOutcome.failed;
        failureReason = friendlySyncErrorDetail(e);
        ErrorLogService.instance.log(
          'SyncCompare.apply',
          'book=${book.bookKey} source=${syncBookSourceKind(book)} '
              'title="${entry.title}": $e',
          stack,
        );
      }
      if (host != null) liveBooksTouched = true;
      switch (outcome) {
        case SyncApplyOutcome.applied:
          applied++;
        case SyncApplyOutcome.failed:
          errors.add(entry.title);
          final String? reason = failureReason;
          if (reason != null) failureReasons[entry.title] = reason;
        case SyncApplyOutcome.noop:
          // 良性跳过（无可传输内容）：既不计成功也不报错，避免误报「同步错误」。
          break;
      }
      done++;
      onProgress?.call(done / total, null);
    }
    // 统计不分方向（按天并集、值取大），与 sweep 的互联聚合阶段同一份实现，只合并
    // 统计这一族。
    if (store != null && applied > 0) {
      // wiO0nN8aiG：手动应用改了书文件夹，让对端下一轮按书级清单看见。
      await publishOwnBookManifestAfterBookSync(db: db, backend: store);
    }
    if (host != null && syncStats && liveBooksTouched) {
      try {
        final AggregateLiveSyncOutcome outcome =
            await AggregateSyncService(
              db,
              scope: syncChannelScopeOf(backend),
              localApplyLock: runExclusiveWithSyncStateApply,
            ).syncOverClient(
              fetchRemote: host.getRemoteAggregateBody,
              pushMerged: host.putRemoteAggregateBody,
              shareStats: true,
              shareFavorites: false,
              shareWebHistory: false,
            );
        if (outcome == AggregateLiveSyncOutcome.endpointMissing) {
          // 与同步编排记的同一条「对端版本过旧」：统计没同步，原因是 host 太旧。
          errors.add(t.sync_statistics);
          failureReasons[t.sync_statistics] = syncPeerGapLine(
            const SyncPeerGap(
              dimension: SyncPeerGapDimension.aggregate,
              outdated: true,
            ),
          );
        }
      } catch (e, stack) {
        errors.add(t.sync_statistics);
        failureReasons[t.sync_statistics] = friendlySyncErrorDetail(e);
        ErrorLogService.instance.log('SyncCompare.mergeStatistics', e, stack);
      }
    }
    return SyncCompareApplyResult(
      applied: applied,
      errors: errors,
      failureReasons: failureReasons,
    );
  });
}

/// 互联通道上应用一本书的选择：书进度按选择经 live 端点落地；有声书断点走它自己的
/// 三方判定（[_applyLiveAudioChoice]，BUG-4433），不跟随书的选择。
///
/// 书进度的门槛是「host 有这本书」（[SyncCompareEntry.remoteLiveTitle]），不是
/// 「加载期那次 live 探测成功」（[SyncCompareEntry.liveAction]）：一次 GET 失败会让
/// 这一行没有 liveAction，若只按它放行，用户选的那一侧根本落不下去、下一轮 sweep
/// 照旧报同一条冲突（用户报告 2026-09-22）。
Future<SyncApplyOutcome> _applyLiveChoice({
  required FushiDatabase db,
  required InterconnectSyncBackend backend,
  required EpubBookRow book,
  required SyncCompareEntry entry,
  required bool useLocal,
  required bool syncAudioBook,
}) async {
  bool wrote = false;
  // 书级进度资格与加载期同一个判据（[BookProgressShape.hasBookLevel]，BUG-5359）：章节式
  // 互联漫画没有书级进度，走到 host 读写会抛 ArgumentError，连带短路下面的有声书。
  if (book.progressShape.hasBookLevel &&
      (entry.liveAction != null || entry.remoteLiveTitle != null)) {
    wrote = await _applyLiveProgressChoice(
      db: db,
      backend: backend,
      book: book,
      entry: entry,
      useLocal: useLocal,
    );
  }
  final String? audiobookKey = entry.remoteLiveAudiobookKey;
  if (syncAudioBook && audiobookKey != null) {
    final InterconnectPlaybackPositionSync audio =
        InterconnectPlaybackPositionSync(
          db: db,
          backend: backend,
          kind: PlaybackPositionKind.audiobook,
        );
    await audio.bind();
    _requireSeenHost(audio.pin, entry.liveHostPin);
    // 已持有书锁，再拿这条有声书断点的位置锁（书 → 位置，合法顺序，BUG-4432）。
    final bool audioWrote = await syncResourceLocks.withResources(
      <String>{
        syncPlaybackPositionResource(
          PlaybackPositionKind.audiobook,
          audiobookKey,
        ),
      },
      () => _applyLiveAudioChoice(
        audio: audio,
        audiobookKey: audiobookKey,
        seenRemote: entry.liveRemoteAudio,
        useLocal: useLocal,
      ),
    );
    wrote = audioWrote || wrote;
  }
  return wrote ? SyncApplyOutcome.applied : SyncApplyOutcome.noop;
}

/// 有声书断点在对比弹窗「应用」时走它自己的三方判定（BUG-4433），不跟随用户对
/// 书进度的选择：书与有声书是两个维度，各自的基线、各自的分叉。
///
/// - 单边变化（[RegisterSyncAction.pushLocal] / [RegisterSyncAction.applyRemote]
///   / [RegisterSyncAction.synced]）按三方结论落地，与这一行的选择无关——与
///   sweep 同一结论，前置条件是这次重读的 host 值。
/// - 真分叉：只有重读的 host 值仍是用户在这一行看到的 [seenRemote] 时才按这一行的
///   选择落地；host 期间又变了（或加载时没读到 host 断点）就两端都不动、基线不动，
///   交给播放位置冲突弹窗按新事实再问。
///
/// 返回是否真的写了东西（host 确认的推送 / 本端被改写）。调用方持有这条断点的
/// [syncPlaybackPositionResource] 锁。
Future<bool> _applyLiveAudioChoice({
  required InterconnectPlaybackPositionSync audio,
  required String audiobookKey,
  required PlaybackPosition? seenRemote,
  required bool useLocal,
}) async {
  final PlaybackPosition local = await audio.localValue(audiobookKey);
  final PlaybackPosition remote = await audio.remoteValue(audiobookKey);
  final RegisterSyncAction action = await audio.decide(
    audiobookKey,
    local: local,
    remote: remote,
  );
  switch (action) {
    case RegisterSyncAction.synced:
      return audio.alignSynced(
        audiobookKey,
        local: local,
        remote: remote,
        expected: <int>[remote.positionMs],
      );
    case RegisterSyncAction.pushLocal:
      // BUG-4431：host 确认采纳才算写成功。
      return (await audio.pushLocal(
            audiobookKey,
            local: local,
            remote: remote,
            expected: <int>[remote.positionMs],
          )).status ==
          LivePushStatus.confirmed;
    case RegisterSyncAction.applyRemote:
      return audio.applyRemote(audiobookKey, remote, local: local);
    case RegisterSyncAction.conflict:
      if (seenRemote == null || seenRemote != remote) return false;
      if (useLocal) {
        return (await audio.pushLocal(
              audiobookKey,
              local: local,
              remote: remote,
              expected: <int>[seenRemote.positionMs],
            )).status ==
            LivePushStatus.confirmed;
      }
      return audio.applyRemote(audiobookKey, remote, local: local);
  }
}

/// 互联 live 行的书进度按用户选择落地（BUG-2506）：选本机 → 推给 host（时间戳
/// 抬到严格新于 host，见 [InterconnectBookProgressSync.pushLocal]）；选远端 →
/// host 进度落回本机。两者都记下新的位置基线，这本书不再以同一分叉重复弹出。
/// 返回是否真的写了东西（host 无记录且本机也无记录时无事可做）。
///
/// 按「用户在这一行看到的 host 值」[SyncCompareEntry.liveRemoteProgress] 落地
/// （BUG-4432）：选本机 → 推送重读的本机进度（加载后本机又读了也照推，那正是用户
/// 要保留的一侧），前置条件是看到的 host 值，host 期间又被别的设备改了就不覆盖；
/// 选远端 → 重读的 host 与看到的位置或戳不同就不落地（用户没见过新值）。加载时
/// 探测失败（没有看到的值）时退回应用时重读的 host 值作前置条件，只关掉读写之间
/// 的窗口。调用方持有这本书的书锁。
Future<bool> _applyLiveProgressChoice({
  required FushiDatabase db,
  required InterconnectSyncBackend backend,
  required EpubBookRow book,
  required SyncCompareEntry entry,
  required bool useLocal,
}) async {
  final InterconnectBookProgressSync sync = InterconnectBookProgressSync(
    db: db,
    backend: backend,
  );
  await sync.bind();
  _requireSeenHost(sync.pin, entry.liveHostPin);
  final RemoteBookProgress local = await sync.localValue(book);
  final RemoteBookProgress remote = await sync.remoteValue(book);
  final RemoteBookProgress? seen = entry.liveRemoteProgress;
  if (useLocal) {
    if (local.updatedAtMs <= 0) return false;
    // BUG-4431：host 确认采纳才算写成功。
    return (await sync.pushLocal(
          book,
          local: local,
          remote: remote,
          expected: <BookProgressBaseline>[
            BookProgressBaseline.of(seen ?? remote),
          ],
        )).status ==
        LivePushStatus.confirmed;
  }
  if (seen != null &&
      (!BookProgressBaseline.of(seen).matches(remote) ||
          seen.updatedAtMs != remote.updatedAtMs)) {
    return false;
  }
  if (remote.updatedAtMs <= 0) return false;
  return sync.applyRemote(book, remote, local: local);
}

/// 应用时绑定的 host [bound] 必须是加载这一行时的 host [seen]（BUG-4434）：否则这一行
/// 展示的 host 值来自另一台 host，抛 [InterconnectHostChangedException]、不落地。
/// [seen] 为 null（加载时没绑上）时不核对，退回应用时重读的 host 值（取舍 T7）。
void _requireSeenHost(InterconnectHostPin? bound, InterconnectHostPin? seen) {
  if (seen == null || bound == seen) return;
  throw InterconnectHostChangedException(
    expected: seen,
    actual: bound?.identity,
  );
}

/// 750a：互联下载远端独有书时补下其有声书包（若有）。
///
/// 远端有声书键 = host 清单里该书的真实 [RemoteAudiobookInfo.bookKey]（按
/// `title == entry.title` 匹配），不再按书名重算 ttu 文件名：书名重名/迁移时算出
/// 的 key 在 host `Audiobooks` 表不存在会 404（BUG-414）。先查
/// host 有声书清单确认存在（避免对没声书的书发无意义请求），再下载 `.fushiaudio` 经
/// [SyncAssetPackageService.importAudioDatabasePackage] 用本地 [localBookKey] 作
/// `bookKeyOverride` 解包落盘。[audioDatabaseRoot] 为 null（调用方未注入根目录）
/// 时跳过有声书补下，只保留 EPUB（旧行为）。
Future<void> _downloadLiveAudiobookFor(
  FushiDatabase db,
  InterconnectSyncBackend backend,
  SyncCompareEntry entry,
  String localBookKey, {
  required Directory tempDir,
  required Directory? audioRoot,
}) async {
  if (audioRoot == null) return;

  final List<RemoteAudiobookInfo> remote = await backend.listRemoteAudiobooks();
  // host 清单条目带真实 bookKey（= Audiobooks.bookKey）+ title（= srt.title）。
  // 按 title 找到该书，用其真实 bookKey 下载——不要按书名重算 ttu 文件名（BUG-414）。
  String? remoteBookKey;
  for (final RemoteAudiobookInfo a in remote) {
    // 只匹配 srt-backed（bookKey 非空）：本函数是给 EPUB 书补音频，纯 SRT
    // standalone 项（bookKey 空、身份=uid）不参与，避免同名误匹配到空 bookKey。
    if (a.bookKey.isNotEmpty && a.title == entry.title) {
      remoteBookKey = a.bookKey;
      break;
    }
  }
  if (remoteBookKey == null) return;

  final Directory dir = tempDir;
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final File audioTmp = File(
    p.join(
      dir.path,
      'fushi-compare-audio-'
      '${DateTime.now().microsecondsSinceEpoch}.fushiaudio',
    ),
  );
  try {
    final SyncAssetPackageService packages = SyncAssetPackageService(db: db);
    await fetchRemoteAudiobook(
      client: backend,
      packages: packages,
      remoteIdentity: remoteBookKey,
      localIdentity: localBookKey,
      dest: audioTmp,
      install: () => packages.importAudioDatabasePackage(
        packageFile: audioTmp,
        audioDatabaseRoot: audioRoot,
        bookKeyOverride: localBookKey,
        // 用户自己点的下载：本机这本正在播的话，新文件就绪后停下再换（BUG-6374）。
        stopPlayback: true,
      ),
    );
    await recordRemoteAudiobookPackageDownload(
      db: db,
      client: backend,
      key: remoteAudiobookRevisionKeyForBook(localBookKey),
      package: audioTmp,
    );
  } finally {
    try {
      if (audioTmp.existsSync()) audioTmp.deleteSync();
    } catch (_) {
      // best-effort temp cleanup
    }
  }
}

/// 下载并导入一本远端独有的书（同对话框行内「下载」；互联 live 书连带补下有声书）。
/// 返回是否导入了；本机已有同名书时抛 [DuplicateImportCancelledException]。
/// 调用方负责持有同步互斥锁（[runExclusiveWithSync]）。
Future<bool> downloadSyncCompareRemoteOnly({
  required FushiDatabase db,
  required SyncRemote backend,
  required SyncCompareEntry entry,
  required Directory tempDir,
  Directory? audioDatabaseRoot,
}) async {
  if (!entry.isDownloadableRemoteOnly) return false;
  final InterconnectSyncBackend? host = liveHostOf(backend);
  if (entry.remoteLiveTitle != null && host != null) {
    final Directory dir = tempDir;
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final File tmp = File(
      p.join(
        dir.path,
        'fushi-compare-${DateTime.now().microsecondsSinceEpoch}.epub',
      ),
    );
    try {
      await host.getRemoteBook(entry.remoteLiveTitle!, tmp);
      // 互联 host 的书内容端点对 EPUB、漫画包与 PDF 原件共用 `.epub` 名（内容即
      // 真相），故按内容嗅探分流——与书架页下载同一个入口（[importSyncedBookFile]），
      // 此前两处各写一份，这里曾漏过漫画。标题用远端 raw title（bookKey 由它派生），
      // 不用本地临时文件名。
      final String localBookKey = await importSyncedBookFile(
        db: db,
        file: tmp,
        title: entry.remoteLiveTitle,
        epubFileName: '${entry.title}.epub',
      );
      // 750a：EPUB 导入成功后，若该远端书带有声书则一并补下音频包（与书架
      // 互联下载同接线）。bookKeyOverride 绑定到本地刚导入 EPUB 的 bookKey。
      await _downloadLiveAudiobookFor(
        db,
        host,
        entry,
        localBookKey,
        tempDir: tempDir,
        audioRoot: audioDatabaseRoot,
      );
      return true;
    } finally {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {
        // best-effort temp cleanup
      }
    }
  }
  final String? folderId = entry.remoteFolderId;
  if (folderId == null) return false;
  return importRemoteBookFolder(
    db: db,
    backend: backend,
    folderId: folderId,
    tempDir: tempDir,
    // 云后端下载远端书时一并补下其有声书包（修复云有声书「只上传拿不回」缺口）。
    audioDatabaseRoot: audioDatabaseRoot,
  );
}

Future<void> showSyncCompareDialog(
  BuildContext context,
  FushiDatabase db, {
  bool conflictsOnly = false,
  Directory? tempDir,
  Directory? audioDatabaseRoot,
}) async {
  final repo = SyncRepository(db);
  // BUG-1566：比较入口原来只按「云备份 backendType」解析出的那一条通道去认证。
  // 用户只开互联、云后端从没配过时，它拿到的是一个永远认证不了的云后端，
  // 于是对话框恒报「请先设置同步」，整个互联比较入口不可达。通道枚举改为复用同步真正
  // 跑的那一份（云通道在前、互联在后 → 云用户行为零变化），取第一条认证通过的后端作为
  // 比较后端；一条都没有才是「没配过同步」。（此处不写枚举函数名：守卫按函数体扫描，
  // 注释里出现的标识符会让正向断言被注释满足、真删掉调用也照样绿。）
  //
  // Rehydrate the saved session first — opening compare straight after a cold
  // start would otherwise read a not-yet-restored auth state and wrongly report
  // "set up sync first" (mobile google_sign_in / desktop refresh) (BUG-047).
  // Do it under the sync mutex so the auth restore (which can reconnect/clear a
  // backend's cache) never races an in-flight sync (BUG-083).
  final SyncRemote? backend = await resolveSyncCompareBackend(repo);
  if (backend == null) {
    if (!context.mounted) return;
    // The compare precondition is "a sync target is configured" — not an
    // account login. The Fushi interconnect (and WebDAV/FTP/SFTP) have no
    // sign-in, so "not signed in" was wrong there; use a backend-neutral
    // "set up sync first" message that reads correctly for every backend.
    showSyncMessage(context, t.sync_compare_unavailable);
    return;
  }

  if (!context.mounted) return;

  final applied = await showAppDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (_) => SyncCompareDialog(
      db: db,
      backend: backend,
      conflictsOnly: conflictsOnly,
      tempDir: tempDir,
      audioDatabaseRoot: audioDatabaseRoot,
    ),
  );
  if (applied != null && applied > 0 && context.mounted) {
    showSyncMessage(context, t.sync_compare_applied(count: applied));
  }
}

/// 同步对比对话框：列出本端/远端书籍、词典差异并支持逐行删除远端副本。
///
/// 构造直接注入 [backend]，因此天生可测——widget 测试可注入 fake backend 直接
/// `pumpWidget` 它，无需走 [showSyncCompareDialog] 的解析/导航路径。生产入口仍是
/// [showSyncCompareDialog]。
@visibleForTesting
class SyncCompareDialog extends StatefulWidget {
  const SyncCompareDialog({
    required this.db,
    required this.backend,
    this.conflictsOnly = false,
    this.tempDir,
    this.audioDatabaseRoot,
    this.decisions,
    super.key,
  });
  final FushiDatabase db;
  final SyncRemote backend;

  /// 只显示真分叉冲突项（隐藏自动可解的书与词典分组）。冲突解决弹窗用。
  final bool conflictsOnly;

  /// 跨通道共享的裁决簿（bookKey → 选择；用户报告 2026-09-22）。
  ///
  /// 一次手动同步跑云备份 + 互联两条通道，同一本书在两条通道上都分叉时此前会
  /// **逐通道各弹一次**同样的弹窗：第一次点「立即同步」后，第二条通道的弹窗紧跟着
  /// 又弹出来，用户看到的就是「点了同步还继续弹」。同一本书用户只裁决一次：
  /// - 加载时若簿上已有这本书的裁决，直接采用（不再让用户重选）；[conflictsOnly]
  ///   下参与集合**全部**已裁决时不等用户，立即应用并关闭；
  /// - 应用时把每本参与书的裁决写回簿上。「用本地 / 用远端」都记成 **用本地**：
  ///   用户选定的那一侧应用完就已经在本机了，对后续通道要做的事就是把本机推过去。
  /// null = 单次独立弹窗（设置页入口、测试），行为与此前逐字节相同。
  final Map<String, SyncChoice>? decisions;

  /// 下载远端独有书时的临时目录；为 null 时落回系统临时目录。
  final Directory? tempDir;

  /// 有声书解包落盘根目录（`<appDirectory>/audiobooks`）。下载远端独有书时若该书
  /// 带有声书，据此一并补下音频包（750a）。为 null 时跳过有声书补下（仅导 EPUB），
  /// 保留旧行为，供不关心有声书的测试构造。
  final Directory? audioDatabaseRoot;

  @override
  State<SyncCompareDialog> createState() => _SyncCompareDialogState();
}

class _SyncCompareDialogState extends State<SyncCompareDialog> {
  List<SyncCompareEntry>? _entries;
  List<SyncDictEntry>? _dicts;
  Map<String, SyncChoice> _choices = {};
  String? _error;
  bool _applying = false;
  double? _progress;
  String? _progressLabel;

  /// 上一次应用里真正写了东西的书数。应用有失败时弹窗不关（失败原因留在框里给用户
  /// 看），用户再点关闭时把它带回去——[SyncConflictPrompter] 按它判「解决了没有」。
  int? _appliedCount;

  /// 「只看冲突」筛选（C3）：默认模式下用户可开关；冲突解决弹窗
  /// （[SyncCompareDialog.conflictsOnly]）恒为只看冲突。参与渲染 / 计数 / Apply 的
  /// 集合都跟着它走——渲染集 = 应用集，不给「看到的和应用的不一样」留口子。
  bool _filterConflicts = false;
  bool get _showOnlyConflicts => widget.conflictsOnly || _filterConflicts;

  int get _conflictCount =>
      _entries?.where((SyncCompareEntry e) => e.hasConflict).length ?? 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 解析下载用临时目录：优先注入值，否则专属临时根。
  Directory _resolveTempDir() => widget.tempDir ?? scratchSessionDirectory();

  Future<void> _load() async {
    try {
      // Fetch the remote listing under the sync mutex: this re-lists the remote
      // and rewrites the singleton backend's folder-id cache, so running it
      // concurrently with an in-flight sync corrupted the sync's view and made
      // this load contend on the same connection (slow / timeout) (BUG-083).
      final data = await loadSyncCompareData(widget.db, widget.backend);
      final entries = data.books;
      final dicts = data.dicts;
      // 跨通道裁决簿：前一条通道已裁决过的书直接沿用（见 [SyncCompareDialog
      // .decisions] 与 [seedSyncCompareChoices]）。
      final Map<String, SyncChoice>? decided = widget.decisions;
      final ({Map<String, SyncChoice> choices, Set<String> undecided}) seeded =
          seedSyncCompareChoices(entries, decided);
      final choices = seeded.choices;
      final bool allDecided = decided != null && seeded.undecided.isEmpty;
      if (mounted) {
        setState(() {
          _entries = entries;
          _dicts = dicts;
          _choices = choices;
        });
        // 冲突解决弹窗里参与集合全是已裁决的书 → 不再问一遍，直接应用并关闭。
        if (widget.conflictsOnly && allDecided && _entriesInPlay.isNotEmpty) {
          await _applyChoices();
        }
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e) {
      if (mounted) setState(() => _error = friendlySyncError(e));
    }
  }

  /// 单一真相源：哪些 entries 参与渲染/计数/Apply。
  ///
  /// conflictsOnly 模式下（冲突解决弹窗）只有真分叉冲突项参与——非冲突书既不显示
  /// 也不会被 Apply 同步，消除「渲染集 vs 应用集」漂移。默认（false）路径逐字节不变。
  List<SyncCompareEntry> get _entriesInPlay {
    final entries = _entries;
    if (entries == null) return const <SyncCompareEntry>[];
    if (!_showOnlyConflicts) return entries;
    return entries.where((e) => e.hasConflict).toList();
  }

  /// 一条 entry 是否参与 Apply：选了非 skip，且要么本地已有（bookId，做进度同步），
  /// 要么远端独有且确有内容可下载（[isDownloadableRemoteOnly]）。只剩同步元数据的
  /// 远端孤儿不可下载，故不参与 Apply（仍可经行内删除清理）（BUG-049）。
  bool _isActionable(SyncCompareEntry e) {
    final c = _choices[e.title];
    if (c == null || c == SyncChoice.skip) return false;
    return e.bookKey != null;
  }

  Future<void> _applyChoices() async {
    if (_entries == null) return;
    final entries = _entriesInPlay;
    // 用户明确「跳过」的书也记进跨通道裁决簿：这一轮同步里后续通道不再为它弹
    // （非 skip 的在下面逐本应用时记）。
    final Map<String, SyncChoice>? decisions = widget.decisions;
    if (decisions != null) {
      for (final entry in entries) {
        if (entry.bookKey != null && _choices[entry.title] == SyncChoice.skip) {
          decisions[entry.bookKey!] = SyncChoice.skip;
        }
      }
    }

    // Only the books the user chose to sync count toward progress.
    final actionable = entries.where(_isActionable).toList();
    final total = actionable.length;
    // 「用远端」会拿远端的进度 / 内容覆盖本机：先拍一个操作前还原点，覆盖错了能从还原点页回去。
    final bool overwritesLocal = actionable.any(
      (SyncCompareEntry e) => _choices[e.title] == SyncChoice.useRemote,
    );

    setState(() {
      _applying = true;
      _progress = total == 0 ? null : 0.0;
      _progressLabel = null;
    });
    try {
      if (overwritesLocal) {
        await takePreOperationRestorePoint(kRestorePointReasonSyncDownload);
      }
      // Apply runs real network writes (downloads/uploads/deletes) on the shared
      // singleton backend, so it is serialized against any in-flight sync inside
      // [applySyncCompareChoices] (BUG-083).
      final SyncCompareApplyResult result = await applySyncCompareChoices(
        db: widget.db,
        backend: widget.backend,
        actionable: actionable,
        choices: _choices,
        decisions: widget.decisions,
        tempDir: _resolveTempDir(),
        onProgress: (double? progress, String? label) {
          if (!mounted) return;
          setState(() {
            if (label != null) _progressLabel = label;
            _progress = progress;
          });
        },
      );
      if (mounted) {
        if (result.errors.isNotEmpty) {
          // BUG-4337：失败不再「提示一下就关框」——SnackBar 只有书名、没有原因，
          // 关框后用户看到的就是「点了没反应」。弹窗留着，把每本的失败原因显示在框里。
          setState(() {
            _applying = false;
            _progress = null;
            _progressLabel = null;
            _appliedCount = result.applied;
            _error = t.sync_error(message: result.describeFailures());
          });
          return;
        }
        Navigator.pop(context, result.applied);
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e) {
      if (mounted) {
        setState(() {
          _applying = false;
          _error = friendlySyncError(e);
        });
      }
    }
  }

  Future<void> _downloadRemoteOnlyFromRow(SyncCompareEntry entry) async {
    if (_applying) return;
    setState(() {
      _applying = true;
      _progress = null;
      _progressLabel = entry.title;
    });
    try {
      bool imported = false;
      await runExclusiveWithSync(() async {
        imported = await downloadSyncCompareRemoteOnly(
          db: widget.db,
          backend: widget.backend,
          entry: entry,
          tempDir: _resolveTempDir(),
          audioDatabaseRoot: widget.audioDatabaseRoot,
        );
      });
      if (!mounted) return;
      setState(() {
        _applying = false;
        _progress = null;
        _progressLabel = null;
        if (imported) {
          _entries?.remove(entry);
          _choices.remove(entry.title);
        }
      });
    } on DuplicateImportCancelledException {
      if (mounted) {
        setState(() {
          _applying = false;
          _progress = null;
          _progressLabel = null;
        });
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e) {
      if (mounted) {
        setState(() {
          _applying = false;
          _progress = null;
          _progressLabel = null;
          _error = friendlySyncError(e);
        });
      }
    }
  }

  /// 删除前确认框：用户确认才返回 true。删除是不可逆的远端副作用。
  Future<bool> _confirmDelete(String name) async {
    final bool? ok = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => FushiDialogFrame(
        maxWidth: 420,
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(t.sync_compare_delete_confirm(name: name)),
            const SizedBox(height: 16),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              children: <Widget>[
                FushiTextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t.dialog_cancel),
                ),
                FushiFilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t.dialog_delete),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    return ok ?? false;
  }

  /// 删除远端某项；成功后调用 [onSuccess] 做乐观本地移除并 setState。失败如实提示且不移除。
  Future<void> _deleteRemote({
    required String name,
    required String id,
    required bool isFolder,
    required VoidCallback onSuccess,
  }) async {
    if (!await _confirmDelete(name)) return;
    try {
      await widget.backend.deleteAsset(id, isFolder: isFolder);
      final SyncBackend? store = fileStoreOf(widget.backend);
      if (isFolder && store != null) {
        // 删的是整本书文件夹：逐出书名→folderId 内存缓存里这个 folderId，再把
        // 逐出后的缓存重写回持久层。否则陈旧条目（书名仍映射到已删/已 trash 的
        // folderId）会被 ensureBookFolder 命中，上传打向 trashed 文件夹 → 复传石沉
        // （BUG-202）。DB 写不依赖 UI，放在 mounted 检查前以保证一定落盘。
        store.evictFolderId(id);
        await SyncRepository(
          widget.db,
        ).setFolderCache(syncChannelScopeOf(store), store.cachedFolderIds);
      }
      if (!mounted) return;
      setState(onSuccess);
      showSyncMessage(context, t.sync_compare_deleted);
    } catch (e) {
      if (mounted) showSyncMessage(context, friendlySyncError(e));
    }
  }

  /// 复制 entry 但清掉远端有声书 id（删完远端有声书后用，书籍行其它信息保留）。
  static SyncCompareEntry _copyWithoutAudio(SyncCompareEntry e) =>
      SyncCompareEntry(
        title: e.title,
        bookKey: e.bookKey,
        remoteFolderId: e.remoteFolderId,
        remoteLiveTitle: e.remoteLiveTitle,
        syncsBookProgress: e.syncsBookProgress,
        // Carry the content flag: dropping it would reset to the default true
        // and re-expose the phantom download on a content-less orphan after its
        // remote audiobook is deleted (BUG-049 regression).
        remoteHasContent: e.remoteHasContent,
        remoteAudioBookId: null,
        remoteLiveAudiobookKey: e.remoteLiveAudiobookKey,
        localProgress: e.localProgress,
        localUpdatedAt: e.localUpdatedAt,
        remoteProgress: e.remoteProgress,
        remoteUpdatedAt: e.remoteUpdatedAt,
        localStatsCount: e.localStatsCount,
        remoteStatsCount: e.remoteStatsCount,
        localAudioPosMs: e.localAudioPosMs,
        remoteAudioPosSec: e.remoteAudioPosSec,
        base: e.base,
        liveLocalProgress: e.liveLocalProgress,
        liveRemoteProgress: e.liveRemoteProgress,
        liveLocalAudio: e.liveLocalAudio,
        liveRemoteAudio: e.liveRemoteAudio,
        liveHostPin: e.liveHostPin,
        localPage: e.localPage,
        remotePage: e.remotePage,
        pageCount: e.pageCount,
      );

  int get _actionableCount {
    if (_entries == null) return 0;
    return _entriesInPlay.where(_isActionable).length;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = FushiDesignTokens.of(context);
    final FushiTypography type = context.fushiType;
    final size = MediaQuery.sizeOf(context);

    Widget body;
    if (_error != null) {
      // M3E 错误态：errorContainer 图标色块 + 原始错误串（文本保持原样，测试与
      // 用户反馈都按它认）。
      body = Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(tokens.spacing.card),
          child: FushiPlaceholderMessage(
            icon: FushiIcons.error,
            message: _error!,
            tone: FushiPlaceholderTone.error,
          ),
        ),
      );
    } else if (_entries == null) {
      body = const FushiLoadingView();
    } else if (_showOnlyConflicts
        ? _entriesInPlay.isEmpty
        : (_entries!.isEmpty && (_dicts?.isEmpty ?? true))) {
      // 空态判定按「参与项」：只看冲突时基于冲突项，无冲突即「无可解冲突」。
      body = Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(tokens.spacing.card),
          child: FushiPlaceholderMessage(
            icon: FushiIcons.success,
            message: t.sync_compare_empty,
          ),
        ),
      );
    } else {
      final conflicts = _entriesInPlay.where((e) => e.hasConflict).toList();
      // 只看冲突时只渲染冲突分组：隐藏自动可解的书与全部词典分组。
      final others = _showOnlyConflicts
          ? const <SyncCompareEntry>[]
          : _entries!.where((e) => !e.hasConflict).toList();
      final bool showDicts = !_showOnlyConflicts;
      final List<SyncDictEntry> dicts = showDicts
          ? (_dicts ?? const <SyncDictEntry>[])
          : const [];

      // M3E 错峰进场：三段共用一条递增序号，首屏内的卡片依次弹入（窗口外滚出来
      // 的瞬间出现，见 FushiEntranceScope）；墨水屏 / 减弱动态效果下静止。
      int stagger = 0;
      Widget staggered(Widget child) =>
          FushiStaggeredEntrance(index: stagger++, child: child);

      // C3：段头 pinned 在滚动容器顶上并带计数，长列表滚到哪都知道在看哪一段；
      // 批量选择挪到冲突段头——它只作用于需要人工裁决的冲突项，放标题行是错位。
      // 每段是一组 M3E 分段卡片（首尾大圆角、中间小圆角、行间 2px）。
      body = FushiEntranceScope(
        replayKey: _showOnlyConflicts,
        child: CustomScrollView(
          slivers: <Widget>[
            if (conflicts.isNotEmpty) ...<Widget>[
              _stickyHeader(
                t.sync_compare_conflicts,
                theme,
                count: conflicts.length,
                isConflict: true,
                trailing: _bulkChoiceMenu(conflicts),
              ),
              SliverList.list(
                children: <Widget>[
                  for (int i = 0; i < conflicts.length; i++)
                    staggered(
                      _buildEntry(
                        conflicts[i],
                        theme,
                        index: i,
                        count: conflicts.length,
                      ),
                    ),
                ],
              ),
            ],
            if (others.isNotEmpty) ...<Widget>[
              _stickyHeader(
                t.sync_compare_all_books,
                theme,
                count: others.length,
              ),
              SliverList.list(
                children: <Widget>[
                  for (int i = 0; i < others.length; i++)
                    staggered(
                      _buildEntry(
                        others[i],
                        theme,
                        index: i,
                        count: others.length,
                      ),
                    ),
                ],
              ),
            ],
            if (dicts.isNotEmpty) ...<Widget>[
              _stickyHeader(
                t.sync_compare_dictionaries,
                theme,
                count: dicts.length,
              ),
              SliverList.list(
                children: <Widget>[
                  for (int i = 0; i < dicts.length; i++)
                    staggered(
                      _buildDictEntry(
                        dicts[i],
                        theme,
                        index: i,
                        count: dicts.length,
                      ),
                    ),
                ],
              ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 8)),
          ],
        ),
      );
    }

    final applyCount = _actionableCount;
    final canApply = applyCount > 0 && !_applying && _entries != null;
    final maxWidth = (size.width * 0.7).clamp(400.0, 720.0);
    final maxBodyHeight = (size.height * 0.7).clamp(400.0, 640.0);
    final FushiMotionScheme motion = context.fushiMotion;

    return FushiDialogFrame(
      maxWidth: maxWidth,
      scrollable: false,
      padding: EdgeInsets.all(tokens.spacing.card + 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // M3E 对话框图标徽标：冲突解决弹窗用 error 色饼干底 + 警示，
              // 设置页入口用 primary 色 + 云同步（Apple 下退化为单色字形）。
              FushiDialogHeroIcon(
                icon: widget.conflictsOnly
                    ? FushiIcons.warning
                    : FushiIcons.cloudSync,
                tone: widget.conflictsOnly
                    ? FushiHeroTone.destructive
                    : FushiHeroTone.primary,
                size: 48,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  t.sync_compare_title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: type.headlineSmallEmphasized,
                ),
              ),
              // 冲突解决弹窗本就只有冲突，筛选无意义；默认模式下有冲突才给开关。
              // `|| _filterConflicts`：一个开关不能在自己是 ON 的时候把自己的 OFF
              // 入口删掉。可达路径：开着筛选时把最后一条冲突的远端副本删掉
              // （冲突行本身就带删除菜单），_conflictCount 归零、chip 消失，而
              // _filterConflicts 仍是 true —— 于是 _showOnlyConflicts 恒真、
              // _entriesInPlay 为空，非冲突的书和词典段全部不可见也不可达，
              // Apply 恒为 0，只能关掉对话框重开。
              if (!widget.conflictsOnly &&
                  (_conflictCount > 0 || _filterConflicts)) ...<Widget>[
                const SizedBox(width: 8),
                _conflictFilterChip(theme),
              ],
            ],
          ),
          SizedBox(height: tokens.spacing.card),
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxBodyHeight),
              child: body,
            ),
          ),
          SizedBox(height: tokens.spacing.card),
          // 应用进度：M3E 波浪进度条 + 当前步骤，弹簧展开 / 收起。
          FushiAnimatedSize(
            duration: motion.spatialDefault.duration,
            curve: motion.spatialDefault.curve,
            alignment: AlignmentDirectional.topStart,
            child: _applying
                ? Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacing.card),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        FushiLinearProgressIndicator(value: _progress),
                        const SizedBox(height: 6),
                        Text(
                          _progressLabel ??
                              t.sync_compare_apply(count: _actionableCount),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.bodySmall.tabular.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: tokens.spacing.gap,
            overflowSpacing: tokens.spacing.gap,
            children: [
              FushiTextButton(
                // 应用期间也保持可点：本框是 `barrierDismissible: false`，iOS 上既
                // 没有系统返回键、对话框路由也没有侧滑返回，而 `_applyChoices` 先
                // 抢全局同步互斥锁（后台自动云同步在跑就一直等）、拿到锁后逐本做
                // 网络传输，全程没有取消令牌——禁用这颗按钮等于把用户锁死在框里。
                // 由 [SyncConflictPrompter] 自动弹出的那条更严重：用户根本没主动
                // 进来。关闭只解绑 UI，传输继续在后台跑完（下面每处 setState /
                // Navigator.pop 都有 mounted 守卫）。
                onPressed: () => Navigator.pop(context, _appliedCount),
                child: Text(
                  _applying ? t.dialog_background_close : t.sync_compare_close,
                ),
              ),
              if (_entries != null && _entries!.isNotEmpty)
                FushiFilledButton(
                  onPressed: canApply ? _applyChoices : null,
                  busy: _applying,
                  child: Text(t.sync_compare_apply(count: applyCount)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 「只看冲突」筛选 chip。与 [FushiOverflowMenu] 同款接线：在焦点根下注册成方向
  /// 导航目标，Activate（Enter / 手柄 A）即切换；否则裸 chip 对手柄不可达。
  /// M3E：error 色标签 chip（选中铺满 error、未选淡色块），与冲突段头同色。
  Widget _conflictFilterChip(ThemeData theme) {
    final Widget chip = FushiFilterChip(
      label: Text('${t.sync_compare_only_conflicts} · $_conflictCount'),
      selected: _filterConflicts,
      tone: FushiFilterChipTone.alert,
      onSelected: (bool value) => setState(() => _filterConflicts = value),
    );
    if (FushiFocusRoot.maybeControllerOf(context) == null) return chip;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            setState(() => _filterConflicts = !_filterConflicts);
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: const FushiFocusId('sync-compare-only-conflicts'),
        child: chip,
      ),
    );
  }

  /// 批量裁决菜单：只作用于需要人工选择的冲突项，故挂在冲突段头上（C3）。
  /// 批量裁决作用于 [targets]——**调用方段头下面渲染的那一批**，不是全集。
  ///
  /// 菜单挂在冲突段头上，语义就该是「把这个段头下面的都裁了」。原来写成遍历
  /// `_entries!` 全集再靠 `needsManualChoice` 兜住，正确性押在「needsManualChoice
  /// 恒等于 hasConflict」这条没人写下来的约定上（今天成立：前者就是后者的字面
  /// 别名）。哪天有人把它放宽——比如把 remote-only 也算「需人工确认」——批量就会
  /// 静默改写被筛选隐藏的行的裁决，而且没有任何测试会红。作用域交给调用方，
  /// 这条约定就不必再存在。
  Widget _bulkChoiceMenu(List<SyncCompareEntry> targets) {
    return FushiOverflowMenu<SyncChoice>(
      iconWidget: const FushiIcon(FushiIcons.checklist, size: 20),
      tooltip: t.sync_compare_select_all,
      onSelected: (choice) {
        setState(() {
          for (final e in targets) {
            if (e.bookKey != null && e.needsManualChoice) {
              _choices[e.title] = choice;
            }
          }
        });
      },
      items: [
        FushiPopupMenuItem<SyncChoice>(
          label: t.sync_compare_all_local,
          icon: FushiIcons.devices,
          value: SyncChoice.useLocal,
        ),
        FushiPopupMenuItem<SyncChoice>(
          label: t.sync_compare_all_remote,
          icon: FushiIcons.cloud,
          value: SyncChoice.useRemote,
        ),
        FushiPopupMenuItem<SyncChoice>(
          label: t.sync_compare_all_skip,
          icon: FushiIcons.block,
          value: SyncChoice.skip,
        ),
      ],
    );
  }

  /// pinned 段头：tonal 图标块 + 标题 + 计数 chip（+ 可选行尾控件）。背景取对话框
  /// 底色，滚动时内容从它下面穿过而不透出来。
  Widget _stickyHeader(
    String text,
    ThemeData theme, {
    required int count,
    bool isConflict = false,
    Widget? trailing,
  }) {
    final ColorScheme cs = theme.colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color accent = isConflict
        ? (FushiRoleColors.of(context).destructive)
        : cs.primary;
    return SliverPersistentHeader(
      pinned: true,
      delegate: _CompareSectionHeaderDelegate(
        height: 48,
        child: Container(
          // 与对话框同底色：先跟主题的 DialogTheme，否则回落到 token（M3 对话框
          // 默认底色 surfaceContainerHigh 在 token 里就是 surfaces.search 那一档）。
          color:
              DialogTheme.of(context).backgroundColor ?? tokens.surfaces.search,
          padding: const EdgeInsetsDirectional.only(start: 4, end: 0),
          alignment: AlignmentDirectional.centerStart,
          child: Row(
            children: <Widget>[
              Expanded(
                child: Row(
                  children: <Widget>[
                    if (isConflict) ...<Widget>[
                      FushiIcon(FushiIcons.warning, size: 18, color: accent),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.fushiType.titleSmallEmphasized.copyWith(
                          color: accent,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FushiTag(
                      text: '$count',
                      backgroundColor: isConflict
                          ? cs.errorContainer
                          : cs.secondaryContainer,
                      foregroundColor: isConflict
                          ? cs.onErrorContainer
                          : cs.onSecondaryContainer,
                    ),
                  ],
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
        ),
      ),
    );
  }

  /// 这一行最终会被应用到的那一侧：手动裁决优先，否则按自动方向；跳过 /
  /// 已同步 / 未裁决的冲突都没有「胜出侧」。用于两栏对比卡的差异高亮。
  bool? _winnerIsLocal(SyncCompareEntry entry) {
    final SyncChoice? choice = _choices[entry.title];
    if (choice == SyncChoice.useLocal) return true;
    if (choice == SyncChoice.useRemote) return false;
    if (entry.needsManualChoice) return null;
    return switch (entry.autoDirection) {
      SyncDirection.exportToTtu => entry.hasLocal ? true : null,
      SyncDirection.importFromTtu => entry.hasRemote ? false : null,
      SyncDirection.synced => null,
    };
  }

  Widget _buildEntry(
    SyncCompareEntry entry,
    ThemeData theme, {
    required int index,
    required int count,
  }) {
    final choice = _choices[entry.title] ?? SyncChoice.skip;
    final isConflict = entry.hasConflict;
    final ColorScheme cs = theme.colorScheme;
    final FushiTypography type = context.fushiType;

    // Apple：iOS 不铺粉色错误底块——冲突条目只用 destructive 细描边 + 标题旁
    // 单色警示图标区分。M3E：分段卡片（组内首尾大圆角、行间 2px），冲突行
    // errorContainer 描边 + 警示徽标。
    final bool? winnerLocal = _winnerIsLocal(entry);
    return FushiCard(
      grouped: true,
      borderRadius: fushiGroupedItemRadius(context, index, count),
      margin: EdgeInsets.only(
        bottom: index < count - 1 ? fushiGroupedListGap(context) : 0,
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      borderColor: !isConflict
          ? null
          : FushiRoleColors.of(context).conflictOutline,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _directionIcon(entry, theme),
              const SizedBox(width: 10),
              // 书名是这一行唯一的身份（`_choices` 也按 title 索引），而轻小说 /
              // 有声书标题动辄二三十字。单行省略后同一系列的多条冲突只剩下
              // 同一个前缀（「無職転生 ～異世界行った…」），用户无法分辨自己在给
              // 哪一本裁决。改成换行展示，3 行封顶以免异常长的标题把卡片拉得无界。
              Expanded(
                child: Text(
                  entry.title,
                  style: type.titleSmallEmphasized,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (isConflict)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 4),
                  child: FushiIcon(
                    FushiIcons.warning,
                    size: 18,
                    color: FushiRoleColors.of(context).destructive,
                  ),
                ),
              if (entry.remoteFolderId != null ||
                  entry.remoteAudioBookId != null)
                FushiOverflowMenu<String>(
                  iconWidget: const FushiIcon(FushiIcons.delete, size: 18),
                  tooltip: t.dialog_delete,
                  onSelected: (String sel) {
                    if (sel == 'book' && entry.remoteFolderId != null) {
                      _deleteRemote(
                        name: entry.title,
                        id: entry.remoteFolderId!,
                        isFolder: true,
                        onSuccess: () => _entries!.remove(entry),
                      );
                    } else if (sel == 'audiobook' &&
                        entry.remoteAudioBookId != null) {
                      _deleteRemote(
                        name: entry.title,
                        id: entry.remoteAudioBookId!,
                        isFolder: false,
                        onSuccess: () {
                          // 删除成功那一刻才取索引，避免在 await 前预捕获索引
                          // 而期间列表变动导致的 stale 写入（与 book/dict 删除
                          // 一致的对象引用写法）。
                          final int idx = _entries!.indexOf(entry);
                          if (idx >= 0) {
                            _entries![idx] = _copyWithoutAudio(entry);
                          }
                        },
                      );
                    }
                  },
                  items: <PopupMenuEntry<String>>[
                    if (entry.remoteFolderId != null)
                      FushiPopupMenuItem<String>(
                        label: t.sync_compare_delete_book,
                        icon: FushiIcons.books,
                        value: 'book',
                      ),
                    if (entry.remoteAudioBookId != null)
                      FushiPopupMenuItem<String>(
                        label: t.sync_compare_delete_audiobook,
                        icon: FushiIcons.audiobook,
                        value: 'audiobook',
                      ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 8),
          // 本地 / 远端两栏对比：宽时并排，窄时上下堆叠。将被应用的那一侧铺
          // primaryContainer 色块，差异一眼可见；另一侧保持中性 surfaceContainerHigh。
          // 需要人工裁决的条目里这两张卡本身就是选择控件（点哪张用哪侧），见
          // [_choicePair]；其余条目只做展示。
          if (entry.bookKey != null && entry.needsManualChoice)
            _choicePair(entry, choice)
          else
            _comparePair(entry, winnerLocal: winnerLocal),
          if (entry.bookKey != null && entry.needsManualChoice) ...[
            const SizedBox(height: 4),
            _skipRow(entry.title, choice),
          ] else if (entry.isDownloadableRemoteOnly) ...[
            const SizedBox(height: 10),
            _downloadRow(entry, theme),
          ] else if (entry.bookKey == null &&
              (entry.remoteFolderId != null ||
                  entry.remoteLiveTitle != null)) ...[
            // Orphan remote folder: only sync metadata on the cloud, no book to
            // download. Show why (the delete menu above can clean it up) instead
            // of a download checkbox that could never succeed (BUG-049).
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                FushiIcon(
                  FushiIcons.info,
                  size: 16,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    t.sync_compare_no_content,
                    style: type.labelMedium.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _downloadRow(SyncCompareEntry entry, ThemeData theme) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: FushiFilledButton.tonalIcon(
        onPressed: _applying ? null : () => _downloadRemoteOnlyFromRow(entry),
        size: FushiButtonSize.xs,
        icon: const FushiIcon(FushiIcons.cloudDownload, size: 18),
        label: Text(t.sync_compare_download),
      ),
    );
  }

  Widget _buildDictEntry(
    SyncDictEntry d,
    ThemeData theme, {
    required int index,
    required int count,
  }) {
    final ColorScheme cs = theme.colorScheme;
    return FushiCard(
      grouped: true,
      borderRadius: fushiGroupedItemRadius(context, index, count),
      margin: EdgeInsets.only(
        bottom: index < count - 1 ? fushiGroupedListGap(context) : 0,
      ),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      child: Row(
        children: <Widget>[
          const FushiListLeadingIcon(
            FushiIcons.dictionary,
            shape: FushiLeadingShape.square,
            size: 36,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  d.shownName,
                  style: context.fushiType.titleSmallEmphasized,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  d.presenceLabel,
                  style: context.fushiType.bodySmall.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (d.hasRemote)
            FushiOverflowMenu<String>(
              iconWidget: const FushiIcon(FushiIcons.delete, size: 18),
              tooltip: t.dialog_delete,
              onSelected: (String _) => _deleteRemote(
                name: d.name,
                id: d.remoteAssetId!,
                isFolder: false,
                onSuccess: () => _dicts!.remove(d),
              ),
              items: <PopupMenuEntry<String>>[
                FushiPopupMenuItem<String>(
                  label: t.sync_compare_delete_dict,
                  icon: FushiIcons.delete,
                  value: 'dict',
                ),
              ],
            ),
        ],
      ),
    );
  }

  /// 行首方向徽标：36 见方的 tonal 圆块 + 方向图标，颜色随方向 / 裁决弹簧过渡。
  Widget _directionIcon(SyncCompareEntry entry, ThemeData theme) {
    final cs = theme.colorScheme;
    final _DirectionGlyphStyle style = fushiStyleBySkin<_DirectionGlyphStyle>(
      context,
      // MD3：tonal 圆块上的 on-container 色。
      material: () => _DirectionGlyphStyle(
        upload: cs.onTertiaryContainer,
        download: cs.onPrimaryContainer,
      ),
      // Apple：tertiary 映射成系统橙（警示色），上传不是警示——上传用强调色、下载用
      // primary，靠图标形状区分。
      apple: () => _DirectionGlyphStyle(
        upload: appleColorsOf(context).accent,
        download: cs.primary,
      ),
    );
    final choice = _choices[entry.title] ?? SyncChoice.skip;
    final IconData icon;
    final Color color;
    final Color container;
    if (choice == SyncChoice.useLocal) {
      icon = FushiIcons.cloudUpload;
      color = style.upload;
      container = cs.tertiaryContainer;
    } else if (choice == SyncChoice.useRemote) {
      icon = FushiIcons.cloudDownload;
      color = style.download;
      container = cs.primaryContainer;
    } else {
      switch (entry.autoDirection) {
        case SyncDirection.importFromTtu:
          icon = FushiIcons.cloudDownload;
          color = style.download;
          container = cs.primaryContainer;
        case SyncDirection.exportToTtu:
          icon = FushiIcons.cloudUpload;
          color = style.upload;
          container = cs.tertiaryContainer;
        case SyncDirection.synced:
          icon = FushiIcons.success;
          color = cs.onSurfaceVariant;
          container = cs.surfaceContainerHighest;
      }
    }
    final Widget glyph = FushiIcon(icon, size: 18, color: color);
    // Apple 与墨水屏只画字形；M3E 落在随方向弹簧过渡的 tonal 圆块里。
    return FushiSkinSwitch(
      apple: (_) => glyph,
      material: (BuildContext context) {
        if (isEinkTheme(context)) return glyph;
        final FushiMotionScheme motion = context.fushiMotion;
        return AnimatedContainer(
          duration: motion.effectsDefault.duration,
          curve: motion.effectsDefault.curve,
          width: 32,
          height: 32,
          decoration: BoxDecoration(color: container, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: glyph,
        );
      },
    );
  }

  /// 本地 / 远端两张卡的排布：宽时并排，窄时上下堆叠。
  Widget _comparePair(
    SyncCompareEntry entry, {
    required bool? winnerLocal,
    ValueChanged<SyncChoice>? onSelected,
  }) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool stacked = constraints.maxWidth < 360;
        final Widget local = _dataColumn(
          entry,
          isLocal: true,
          highlighted: winnerLocal == true,
          stacked: stacked,
          onSelected: onSelected == null
              ? null
              : () => onSelected(SyncChoice.useLocal),
        );
        final Widget remote = _dataColumn(
          entry,
          isLocal: false,
          highlighted: winnerLocal == false,
          stacked: stacked,
          onSelected: onSelected == null
              ? null
              : () => onSelected(SyncChoice.useRemote),
        );
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[local, const SizedBox(height: 2), remote],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(child: local),
              const SizedBox(width: 2),
              Expanded(child: remote),
            ],
          ),
        );
      },
    );
  }

  /// 人工裁决条目的选择控件：本地 / 远端两张卡就是「用这一侧」的按钮（一对分段块 + 勾选徽标），
  /// 不再另画一条同义的三段按钮（以前卡片只能看、下面的三段条才能点，同一个状态画了两遍）。
  ///
  /// 手柄 / 键盘：整对卡片仍是一个焦点站（[FushiAdjustableSegmented]），左右键按
  /// 本地 / 跳过 / 远端循环；每张卡本身也可聚焦，Enter 选中。
  Widget _choicePair(SyncCompareEntry entry, SyncChoice choice) {
    void select(SyncChoice value) {
      setState(() => _choices[entry.title] = value);
    }

    return FushiAdjustableSegmented<SyncChoice>(
      focusIdPrefix: 'sync-choice',
      values: const <SyncChoice>[
        SyncChoice.useLocal,
        SyncChoice.skip,
        SyncChoice.useRemote,
      ],
      selected: choice,
      onChanged: select,
      child: _comparePair(
        entry,
        winnerLocal: switch (choice) {
          SyncChoice.useLocal => true,
          SyncChoice.useRemote => false,
          SyncChoice.skip => null,
        },
        onSelected: select,
      ),
    );
  }

  /// 卡片下方的「跳过」：撤销已选的一侧（这一条不同步）；还没选时不可点。
  Widget _skipRow(String title, SyncChoice choice) {
    final bool skipped = choice == SyncChoice.skip;
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: FushiTextButton(
        key: ValueKey<String>('sync-choice-skip-$title'),
        onPressed: skipped
            ? null
            : () => setState(() => _choices[title] = SyncChoice.skip),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const FushiIcon(FushiIcons.block, size: 16),
            const SizedBox(width: 6),
            Text(t.sync_compare_skip),
          ],
        ),
      ),
    );
  }

  /// 两栏对比卡的一侧：标题行（设备 / 云图标 + 本地 / 远端）、进度大号等宽数字、
  /// 时间与统计 / 有声书位置。[highlighted] = 这一侧将被应用：M3E 铺
  /// primaryContainer（颜色弹簧过渡），Apple 用强调色淡染。
  ///
  /// [onSelected] 非 null = 这张卡是选择控件（人工裁决条目）：可点、可聚焦、button 语义，
  /// 与另一张收成一对分段块（相邻内角收小）并在选中时弹出勾选徽标。为 null 时只做展示：
  /// 四角同圆角、没有勾选徽标，不装成可选的样子。
  Widget _dataColumn(
    SyncCompareEntry e, {
    required bool isLocal,
    bool highlighted = false,
    bool stacked = false,
    VoidCallback? onSelected,
  }) {
    final bool selectable = onSelected != null;
    final progress = isLocal ? e.localProgress : e.remoteProgress;
    final int? page = isLocal ? e.localPage : e.remotePage;
    final updatedAt = isLocal ? e.localUpdatedAt : e.remoteUpdatedAt;
    final statsCount = isLocal ? e.localStatsCount : e.remoteStatsCount;
    final hasAudio = isLocal
        ? e.localAudioPosMs != null
        : e.remoteAudioPosSec != null;

    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final FushiMotionScheme motion = context.fushiMotion;
    final bool eink = isEinkTheme(context);
    final Color container;
    final Color onContainer;
    if (highlighted) {
      final _PickedBlockStyle picked = fushiStyleBySkin<_PickedBlockStyle>(
        context,
        // M3E：primaryContainer 色块；墨水屏纸色底 + 正文色。
        material: () => eink
            ? _PickedBlockStyle(fill: cs.surface, ink: cs.onSurface)
            : _PickedBlockStyle(
                fill: cs.primaryContainer,
                ink: cs.onPrimaryContainer,
              ),
        // Apple：强调色 15% 淡染 + 强调色字。
        apple: () {
          final Color accent = appleColorsOf(context).accent;
          return _PickedBlockStyle(
            fill: accent.withValues(alpha: 0.15),
            ink: accent,
          );
        },
      );
      container = picked.fill;
      onContainer = picked.ink;
    } else {
      container = eink ? cs.surface : cs.surfaceContainerHigh;
      onContainer = cs.onSurfaceVariant;
    }
    // 一对分段块：外侧 16、相邻内侧 4（宽时左右相邻，窄时上下相邻）；只展示的卡四角同圆角。
    const Radius outer = Radius.circular(16);
    const Radius inner = Radius.circular(4);
    final BorderRadius radius = !selectable
        ? const BorderRadius.all(Radius.circular(12))
        : stacked
        ? (isLocal
              ? const BorderRadius.vertical(top: outer, bottom: inner)
              : const BorderRadius.vertical(top: inner, bottom: outer))
        : (isLocal
              ? const BorderRadiusDirectional.horizontal(
                  start: outer,
                  end: inner,
                ).resolve(Directionality.of(context))
              : const BorderRadiusDirectional.horizontal(
                  start: inner,
                  end: outer,
                ).resolve(Directionality.of(context)));

    final TextStyle detail = type.bodySmall.copyWith(color: onContainer);
    final Widget content = DefaultTextStyle(
      style: detail,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: <Widget>[
              FushiIcon(
                isLocal ? FushiIcons.devices : FushiIcons.cloud,
                size: 16,
                color: onContainer,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  isLocal ? t.sync_compare_local : t.sync_compare_remote,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.labelLargeEmphasized.copyWith(color: onContainer),
                ),
              ),
              // 出现走 spatial 弹簧（轻回弹），收起走 effects（不过冲，避免
              // 缩放越过 0 翻面）。只展示的卡没有勾选徽标。
              if (selectable)
                AnimatedScale(
                  scale: highlighted ? 1 : 0,
                  duration: highlighted
                      ? motion.spatialFast.duration
                      : motion.effectsFast.duration,
                  curve: highlighted
                      ? motion.spatialFast.curve
                      : motion.effectsFast.curve,
                  child: FushiIcon(
                    FushiIcons.filled(FushiIcons.success),
                    size: 18,
                    color: onContainer,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          if (progress != null)
            Text(
              '${(progress * 100).toStringAsFixed(1)}%',
              style: type.titleLargeEmphasized.tabular.copyWith(
                color: highlighted ? onContainer : cs.onSurface,
              ),
            )
          else if (page == null)
            Text(t.sync_compare_no_data),
          // 页式书（漫画 / PDF）：百分比之外给出具体页码；在线漫画没有总页数时
          // 只有页码，这时它就是主数字。
          if (page != null)
            Text(
              e.pageCount != null
                  ? t.sync_compare_page_of_total(
                      page: page + 1,
                      total: e.pageCount!,
                    )
                  : t.sync_compare_page(page: page + 1),
              style: progress == null
                  ? type.titleLargeEmphasized.tabular.copyWith(
                      color: highlighted ? onContainer : cs.onSurface,
                    )
                  : null,
            ),
          if (updatedAt != null) Text(_formatTime(updatedAt)),
          if (statsCount != null && statsCount > 0)
            Text('${t.sync_statistics}: $statsCount ${t.sync_compare_days}'),
          if (hasAudio)
            Text(
              '${t.sync_audiobook}: ${isLocal ? _formatDuration(e.localAudioPosMs! ~/ 1000) : _formatDuration(e.remoteAudioPosSec!.round())}',
            ),
        ],
      ),
    );
    const EdgeInsets padding = EdgeInsets.fromLTRB(12, 10, 12, 10);
    final Widget card = AnimatedContainer(
      duration: motion.effectsDefault.duration,
      curve: motion.effectsDefault.curve,
      padding: selectable ? EdgeInsets.zero : padding,
      decoration: BoxDecoration(
        color: container,
        borderRadius: radius,
        border: eink
            ? Border.all(color: highlighted ? cs.onSurface : cs.outline)
            : null,
      ),
      child: !selectable
          ? content
          : FushiSkinSwitch(
              material: (BuildContext context) => Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: ValueKey<String>(
                    'sync-choice-${isLocal ? 'local' : 'remote'}-${e.title}',
                  ),
                  borderRadius: radius,
                  onTap: onSelected,
                  child: Padding(padding: padding, child: content),
                ),
              ),
              apple: (BuildContext context) => FushiAppleRow(
                key: ValueKey<String>(
                  'sync-choice-${isLocal ? 'local' : 'remote'}-${e.title}',
                ),
                borderRadius: radius,
                onTap: onSelected,
                child: Padding(padding: padding, child: content),
              ),
            ),
    );
    if (!selectable) return card;
    final Widget choice = Semantics(
      button: true,
      selected: highlighted,
      label: isLocal ? t.sync_compare_use_local : t.sync_compare_use_remote,
      child: FushiPressScale(child: card),
    );
    // Apple 行自带按钮语义：并成一个节点，名称 / 选中 / 点按不拆成两处。
    return FushiSkinSwitch(
      material: (_) => choice,
      apple: (_) => MergeSemantics(child: choice),
    );
  }

  static String _formatTime(int ms) =>
      FushiTimeFormat.dateHourMinute(DateTime.fromMillisecondsSinceEpoch(ms));

  static String _pad(int n) => n.toString().padLeft(2, '0');

  static String _formatDuration(int totalSeconds) {
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final s = totalSeconds % 60;
    if (h > 0) return '${h}h${_pad(m)}m';
    return '${m}m${_pad(s)}s';
  }
}

/// 固定高度的 pinned 段头（[CustomScrollView] 用）。
class _CompareSectionHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _CompareSectionHeaderDelegate({
    required this.child,
    required this.height,
  });

  final Widget child;
  final double height;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => child;

  @override
  bool shouldRebuild(_CompareSectionHeaderDelegate oldDelegate) =>
      oldDelegate.child != child || oldDelegate.height != height;
}

/// 行首方向徽标的字形色（上传 / 下载）。
@immutable
final class _DirectionGlyphStyle implements FushiSkinStyle {
  const _DirectionGlyphStyle({required this.upload, required this.download});

  final Color upload;
  final Color download;
}

/// 被选中（将要采用的）一侧分段块的底与字色。
@immutable
final class _PickedBlockStyle implements FushiSkinStyle {
  const _PickedBlockStyle({required this.fill, required this.ink});

  final Color fill;
  final Color ink;
}
