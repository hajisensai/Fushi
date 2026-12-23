part of '../sync_orchestrator.dart';

/// 书籍域互联 live 内容 / 进度 / 阅读位置同步的私有实现（B2 按域拆出）。
/// 公开入口 [SyncOrchestrator.importRemoteBooks] 留在本体；方法逐字搬自 SyncOrchestrator。
extension _SyncOrchestratorBooks on SyncOrchestrator {
  /// Download content only for existing managed rows whose primary content
  /// disappeared. Remote-only books stay in their explicit download flow.
  Future<void> _recoverMissingLiveBooks(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    final BookContentRecovery recovery = BookContentRecovery(
      db: _db,
      tempDir: _tempDir,
    );
    final List<EpubBookRow> missing = await recovery.missingBooks();
    if (missing.isEmpty) return;

    final InterconnectHostPin pin = (await backend.liveHostScope()).pin;
    await backend.withLiveBookSourcePin(pin, () async {
      final DeletionTombstoneEntries? tombstones =
          await _loadHostPushVetoTombstones(report, backend, 'recover books');
      if (tombstones == null) return;

      final List<RemoteBookInfo> remote = await backend.listRemoteBooks();
      backend.checkHostPin(pin);
      final Map<String, String> aliases = await _db.getPeerToLocalBookKeys();
      final Map<String, List<RemoteBookInfo>> byKey =
          <String, List<RemoteBookInfo>>{};
      for (final RemoteBookInfo item in remote) {
        final String? key = item.bookKey;
        if (key == null ||
            key.isEmpty ||
            item.locked ||
            item.isSubtitleBookBody) {
          continue;
        }
        byKey.putIfAbsent(key, () => <RemoteBookInfo>[]).add(item);
        final String? alias = aliases[key];
        if (alias != null && alias != key) {
          byKey.putIfAbsent(alias, () => <RemoteBookInfo>[]).add(item);
        }
      }

      for (final (int index, EpubBookRow book) in missing.indexed) {
        _checkpoint();
        final List<RemoteBookInfo>? candidates = byKey[book.bookKey];
        if (candidates == null) continue;
        final List<RemoteBookInfo> matches = candidates
            .where((RemoteBookInfo item) => _matchesRecoverySource(book, item))
            .toList();
        if (matches.length != 1) continue;
        final RemoteBookInfo match = matches.single;
        if (_hostVetoesPush(
          tombstones,
          kinds: const <SyncTombstoneKind>[SyncTombstoneKind.book],
          itemKeys: <String>{book.bookKey, match.downloadId},
          presentSinceAt: book.localAddedAt,
        )) {
          continue;
        }

        try {
          _emit(
            SyncPhase.books,
            itemIndex: index,
            itemTotal: missing.length,
            title: book.title,
            itemKind: SyncItemKind.book,
          );
          final bool restored = await recovery.restore(
            book,
            download: (File file) => backend.getRemoteBook(
              match.downloadId,
              file,
              onProgress: (double fraction) => _emit(
                SyncPhase.books,
                itemIndex: index,
                itemTotal: missing.length,
                title: book.title,
                itemKind: SyncItemKind.book,
                fileFraction: fraction,
              ),
            ),
            checkCanPlace: () {
              _checkpoint();
              backend.checkHostPin(pin);
            },
          );
          if (restored) report.booksRecovered++;
        } on InterconnectHostChangedException {
          rethrow;
        } on Exception catch (e) {
          _noteDimensionError(report, 'recover book "${book.title}"', e);
        }
      }
    });
  }

  bool _matchesRecoverySource(EpubBookRow book, RemoteBookInfo item) {
    if (book.title != item.title || book.format != item.format) return false;
    return switch (BookFormat.parseOrEpub(book.format)) {
      BookFormat.epub => item.hasContent,
      BookFormat.manga => item.hasMangaContent,
      BookFormat.pdf => item.hasPdfContent,
    };
  }

  /// 互联书籍内容 live 上传。
  ///
  /// 直打对端 `/api/library/books` 端点，按 `sanitizeTtuFilename(title)` 只处理
  /// toPush：本端有 && 远端无 → `repackageExtractedEpub` 重打包 →
  /// `putRemoteBook` 上传。远端独有书籍留给 compare/interconnect UI 手动下载。
  ///
  /// 仅当 client syncContent / syncMangaContent 任一开时由 [run] 调用；EPUB 等受
  /// syncContent、漫画受 syncMangaContent 门控。进度走 [SyncPhase.books]，
  /// 临时文件 finally 清理，逐项错误进 [report.errors] 不中断整体。
  ///
  /// **删除意图先于推送**（反馈 Et3pmRzo0k）：host 上被「从所有设备删除」的书，本机
  /// 删除前就有的那份不进 diff（[_loadHostPushVetoTombstones]）——否则 host 导入会清掉
  /// 墓碑、删除被静默撤销。本机删后重新导入的（`localAddedAt` 晚于删除）照推，host
  /// 端同一判据放行（[kPeerPushPresentSinceHeader]）。书籍删除本身经
  /// [_syncDeletionTombstonesLive] 双向传播。
  Future<void> _syncBooksContentLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    final DeletionTombstoneEntries? hostTombstones =
        await _loadHostPushVetoTombstones(report, backend, 'live push books');
    if (hostTombstones == null) return;
    final List<RemoteBookInfo> remoteBooks = await backend.listRemoteBooks();
    // 书籍（EPUB 等）与漫画各看各的上传开关（所有者 2026-10-21：书籍和漫画分开）：
    // 开关关着的那类书不进 diff，既不推也不计进度条总数。
    final Map<String, EpubBookRow> booksByKey = <String, EpubBookRow>{};
    for (final EpubBookRow book in await _db.getAllEpubBooks()) {
      if (!isBookContentSyncEnabled(
        book,
        syncContent: syncContent,
        syncMangaContent: syncMangaContent,
      )) {
        continue;
      }
      final String key = sanitizeTtuFilename(book.title);
      if (_hostVetoesPush(
        hostTombstones,
        kinds: const <SyncTombstoneKind>[SyncTombstoneKind.book],
        itemKeys: <String>{book.bookKey, key},
        presentSinceAt: book.localAddedAt,
      )) {
        continue;
      }
      booksByKey.putIfAbsent(key, () => book);
    }
    final Map<String, bool> remoteKeyHasContent = <String, bool>{
      // 「远端已有内容」= EPUB 内容树 ∨ 漫画包内容（互联完整支持批次）∨ PDF 原件
      // （反馈 Jq1_ujHa4t）——否则 host 上已有的漫画 / PDF 会被本端当「远端无」反复推送。
      for (final RemoteBookInfo r in remoteBooks)
        sanitizeTtuFilename(r.title):
            r.hasContent || r.hasMangaContent || r.hasPdfContent,
    };

    // 按 sanitizeTtuFilename(title) union 计算 diff。
    final BookSyncDiff diff = computeBookSyncDiff(
      localKeys: booksByKey.keys.toSet(),
      remoteKeyHasContent: remoteKeyHasContent,
    );

    // BUG-1503：本机用户给这些书改的名字 + LWW 戳，随上传一起走 header。一趟读
    // 完（推多本书只查一次偏好表），没改过名的书查不到 → 不发 header。
    final Map<String, OverrideTitleEntry> overrideTitles =
        await readOverrideTitlesByBookKey(_db);

    final int total = diff.toPush.length;
    int index = 0;
    // host 能否收 PDF（`liveLibrary.pdfBooks`）：轮到第一本 PDF 时才问一次，没有
    // PDF 要推的轮次零额外请求。
    HostCapabilityState? hostPdfState;

    // ── Push：本端独有 → 重打包并上传 ───────────────────────────────────────
    for (final String key in diff.toPush) {
      final EpubBookRow row = booksByKey[key]!;
      final String title = row.title;
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(SyncPhase.books, itemIndex: index, itemTotal: total, title: title);
      File? tmp;
      try {
        if (rootRegistry.localPathOrEmpty(row.extractDir).isEmpty ||
            !Directory(
              rootRegistry.localPathOrEmpty(row.extractDir),
            ).existsSync()) {
          // 本地内容不可用，跳过（与 importRemoteBooks 对称语义）。
          report.errors.add(
            'live push book "$title": extractDir missing or empty',
          );
          index++;
          continue;
        }
        final BookFormat format = BookFormat.parseOrEpub(row.format);
        // PDF（反馈 Jq1_ujHa4t）：包 = 书目录里的 PDF 原件，直接上传，不重打包。
        // 只推给显式宣称能收 PDF 的 host——老 host 会把它当 EPUB 导入失败，宣称不支持
        // 的 host（装配里没有 PDF 导入模块）收不下；这两种对端上 PDF 留在本机，报告里记
        // 一条（每轮至多一条）说清楚：老 host 提示升级，宣称不支持的说明它收不了 PDF（拍板
        // other-sync-peer-version-errors）。
        File? upload;
        if (format == BookFormat.pdf) {
          final HostCapabilityState pdfState = hostPdfState ??=
              (await _roundHostCapabilities(
                report,
                backend,
              )).stateOf(HostCapability.pdfBooks);
          if (pdfState != HostCapabilityState.supported) {
            _notePeerGapFromState(
              report,
              SyncPeerGapDimension.pdfBooks,
              pdfState,
            );
            index++;
            continue;
          }
          if (!hasExportablePdfContent(row)) {
            report.errors.add('live push book "$title": pdf file missing');
            index++;
            continue;
          }
          upload = File(pdfBookFilePath(row));
        }
        // 在线合集只有元数据占位，没有可上传的漫画页图。
        if (format == BookFormat.manga &&
            !hasExportableMangaContent(
              rootRegistry.localPathOrEmpty(row.extractDir),
            )) {
          index++;
          continue;
        }
        // 在线小说占位书（LNReader）同理：推过去是一本补不全的书。
        if (isLnReaderOnlineBookMetadata(row.sourceMetadata)) {
          index++;
          continue;
        }
        if (upload == null) {
          tmp = _tmpFile('.epub');
          // 漫画 → 书目录整树 zip（manga.json 标记，host importBook 内容嗅探分流）；
          // EPUB → 既有 repackage。
          final bool built = format == BookFormat.manga
              ? await repackageMangaBook(
                  rootRegistry.localPathOrEmpty(row.extractDir),
                  tmp.path,
                )
              : await repackageExtractedEpub(
                  rootRegistry.localPathOrEmpty(row.extractDir),
                  tmp.path,
                );
          if (!built) {
            report.errors.add(
              'live push book "$title": repackage produced no output',
            );
            index++;
            continue;
          }
          upload = tmp;
        }
        // 显示名跟着书走，**身份不跟着走**（BUG-1488 定的红线）：端点寻址、
        // host 端 bookKey 派生仍恒用 raw [title]。
        final OverrideTitleEntry? override = overrideTitles[row.bookKey];
        await backend.putRemoteBook(
          title,
          upload,
          displayTitle: override?.title,
          displayTitleAt: override?.updatedAt ?? 0,
          presentSinceAt: row.localAddedAt,
          onProgress: (double f, [int? b]) => _emit(
            SyncPhase.books,
            itemIndex: index,
            itemTotal: total,
            title: title,
            fileFraction: f,
            fileBytes: b,
          ),
        );
      } on Exception catch (e) {
        _noteDimensionError(report, 'live push book "$title"', e);
      } finally {
        _safeDelete(tmp);
      }
      index++;
    }
  }

  /// 互联书籍阅读进度 live 双向同步（TODO-767 → BUG-2506 三方判定）。
  ///
  /// 遍历本地 `epub_books`，对每本书：GET host 真相源进度（[RemoteBookClient
  /// .remoteBookProgress]，host 直读自己的 `reader_positions`）+ 读本地
  /// `reader_positions` + 读上次两端达成一致的**位置基线**，用
  /// [RegisterSyncKernel.decide] 判定：只一端偏离基线 → 那端胜出并落到另一端；
  /// 两端位置一致 → 只对齐时间戳；**两端都偏离且互不相同 → 冲突**，谁都不覆盖，
  /// 记进 [report.conflicts] 交冲突弹窗（[SyncCompareDialog]）让用户选。
  ///
  /// 修复根因（BUG-2506）：此前这里是纯「取较新时间戳」LWW，没有冲突概念——host 上
  /// 只要重开过书（位置没动时间戳也刷新）就在下一轮 sweep 把 client 的位置静默盖掉；
  /// 而带三方冲突门的 SyncManager 路径对互联只比较 host 上的 WebDAV 文件箱
  /// （client 自己写的），冲突条件结构上永远为假。IO 落地在
  /// [InterconnectBookProgressSync]，与冲突弹窗的手动解决共用同一份。
  ///
  /// 逐本错误进 [report.errors] 不中断整体。
  ///
  /// 反馈 kM-Gb_Xnu-：host 端进度改为一次 `GET /api/library/book-progress` 取齐
  /// （老 host 回落逐本 GET，4 路并发预取），不再每本书一次串行往返；判定与落地
  /// 仍逐本、按书架顺序串行（[InterconnectBookProgressSync.syncOne]），本地写入
  /// 顺序与改动前一致。
  Future<void> _syncBookProgressLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    final InterconnectBookProgressSync sync = InterconnectBookProgressSync(
      db: _db,
      backend: backend,
    );
    // 没有书级进度的书（章节式漫画，BUG-5352、设计 §3.9）不进本阶段。
    final List<EpubBookRow> localBooks = <EpubBookRow>[
      for (final EpubBookRow book in await _db.getAllEpubBooks())
        if (book.progressShape.hasBookLevel) book,
    ];
    if (localBooks.isEmpty) return;
    // 先绑定这一轮的 host（BUG-4434）：基线读写落这台 host 的作用域，之后的 host
    // 读写都钉住它，中途换了 host 本阶段就此结束。
    await sync.bind();
    // BUG-1569③：退出书的单本同步不再等整轮 sweep 结束，它在互联上只锁那本书。
    // 下面的批量读与本端快照都是「此刻」的，若在本阶段跑到某本书之前它已被单本
    // 同步改过（推了 host、或落了本地、记了新基线），拿这份旧快照去判定就会把 host
    // 的旧值当成「远端改了」落回本机——进度倒退。所以先记下每本书锁的代数，轮到
    // 这本书时代数变了就不信快照：重读 host、整套重新判定。必须在读快照**之前**记。
    final Map<String, int> lockGenerations = <String, int>{
      for (final EpubBookRow book in localBooks)
        book.bookKey: syncResourceLocks.generationOf(
          syncBookResource(book.bookKey),
        ),
    };
    // 本端进度 / 基线整轮一次读齐（三条查询）；两端已收敛的书在内存里判定后
    // 跳过，其余照旧逐本重读、判定、落地（快照只用来跳过，从不用来写）。
    final BookProgressSweepSnapshot snapshot = await sync.loadSweepSnapshot();
    final List<Future<RemoteBookProgressRead>> remotes;
    remotes = await sync.readRemoteForSweep(localBooks);
    // 两端已一致、只差基线的书，循环结束后一次补齐。
    final Map<EpubBookRow, RemoteBookProgress> agreed =
        <EpubBookRow, RemoteBookProgress>{};
    for (int i = 0; i < localBooks.length; i++) {
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      await _syncOneBookProgressLive(
        report,
        backend: backend,
        sync: sync,
        book: localBooks[i],
        index: i,
        total: localBooks.length,
        lockGeneration: lockGenerations[localBooks[i].bookKey],
        listed: remotes[i],
        snapshot: snapshot,
        agreed: agreed,
      );
    }
    await sync.backfillBaselines(agreed);
  }

  /// [_syncBookProgressLive] 里的一本书。会话换了 host 时
  /// [InterconnectHostChangedException] 原样抛出，由阶段统一结束。
  ///
  /// host 没有的书（progress-only，设计稿 2026-11-28 §6.3）：推送对 [progressOnlyEligibleBook]
  /// 的书带 `createProgressOnly`。host 回「记录已满」→ [SyncRunReport.noteProgressOnlyLimitReached]；
  /// 回「没有这本书」（新式回执 [LivePushStatus.hostMissing]，或兼容层下 host 原本没有进度、
  /// 推了也没落下）→ 按能力位判一次对端是否过旧（[_notePeerGapLive]，支持就不记）。
  Future<void> _syncOneBookProgressLive(
    SyncRunReport report, {
    required InterconnectSyncBackend backend,
    required InterconnectBookProgressSync sync,
    required EpubBookRow book,
    required int index,
    required int total,
    required int? lockGeneration,
    required Future<RemoteBookProgressRead> listed,
    required BookProgressSweepSnapshot snapshot,
    required Map<EpubBookRow, RemoteBookProgress> agreed,
  }) async {
    _emit(
      SyncPhase.readingData,
      itemIndex: index,
      itemTotal: total,
      title: book.title,
      itemKind: SyncItemKind.book,
    );
    final String lockKey = syncBookResource(book.bookKey);
    LivePushStatus? push;
    int remoteUpdatedAtMs = 0;
    try {
      // 判定 + 落地在这本书的锁里做，与退出书的单本同步互斥（见上）。
      await syncResourceLocks.withResources(<String>{lockKey}, () async {
        final bool touched =
            syncResourceLocks.generationOf(lockKey) != lockGeneration;
        final RemoteBookProgress remote;
        if (touched) {
          remote = await sync.remoteValue(book);
        } else {
          final RemoteBookProgressRead read = await listed;
          final Object? readError = read.error;
          if (readError != null) {
            Error.throwWithStackTrace(readError, read.stackTrace!);
          }
          remote = read.progress!;
        }
        // 两端已收敛的书在内存里判定后跳过（快照只用来跳过，从不用来写）；被单本同步
        // 动过的书不信快照。
        if (!touched) {
          final RemoteBookProgress local =
              InterconnectBookProgressSync.localProgressFromSnapshot(
                book,
                snapshot,
              );
          if (sync.isSettled(
            book,
            local: local,
            remote: remote,
            snapshot: snapshot.registers,
          )) {
            return;
          }
          if (sync.lacksOnlyBaseline(
            book,
            local: local,
            remote: remote,
            snapshot: snapshot.registers,
          )) {
            agreed[book] = remote;
            return;
          }
        }
        final RegisterSyncStep<RemoteBookProgress> step = await sync.syncOne(
          book,
          remote: remote,
        );
        push = step.push;
        remoteUpdatedAtMs = step.remote.updatedAtMs;
        if (step.localChanged) report.localBookProgressPulled++;
        // 摘要计数（BUG-4302）只数位置真的挪动了的：落地了 host 的进度 / host 确认
        // 采纳了本机的进度（BUG-4431）。只对齐时间戳（synced）不算变化。
        if (step.action == RegisterSyncAction.applyRemote &&
            step.localChanged) {
          report.bookProgressReceived++;
        } else if (step.push == LivePushStatus.confirmed) {
          report.bookProgressSent++;
        }
        if (step.action == RegisterSyncAction.conflict) {
          report.conflicts.add(
            SyncConflict(
              assetKey: book.bookKey,
              dimension: kInterconnectBookProgressDimension,
              title: book.title,
              localVersion: step.local.updatedAtMs,
              remoteVersion: step.remote.updatedAtMs,
            ),
          );
        }
      });
    } on InterconnectHostChangedException {
      rethrow;
    } catch (e) {
      _noteDimensionError(report, 'live book progress "${book.title}"', e);
      return;
    }
    if (push == LivePushStatus.hostLimitReached) {
      report.noteProgressOnlyLimitReached();
    } else if (progressOnlyEligibleBook(book) &&
        (push == LivePushStatus.hostMissing ||
            (push == LivePushStatus.rejected && remoteUpdatedAtMs <= 0))) {
      await _notePeerGapLive(
        report,
        backend,
        SyncPeerGapDimension.progressOnly,
      );
    }
  }

  /// 章节式漫画的每章阅读进度 live sweep（拍板 design-ic-manga-chapter-progress，反馈 2bNEiehLgw）：
  /// 书进度阶段不带章身份（BUG-5352），这类书的进度在 `manga_chapter_states`，这里逐本按章 LWW。两类书：
  /// - 章节式互联漫画（[InterconnectMangaChapterSync.syncOne]）：host 本来就有这本书；
  /// - 在线源章节式漫画（[progressOnlyEligibleMangaChapters]，Mihon / 网页，
  ///   [InterconnectMangaChapterSync.syncProgressOnly]）：host 书库有同键作品就对它，没有就对 host 替
  ///   配对设备记着的 progress-only 章记录（拍板台 pr4665-chain，设计稿 2026-11-28 §7）。
  ///
  /// 两类都没有时不发任何请求。有的话先看本轮 host 的能力表（整轮至多一次请求，与其它维度共用）：
  /// - 老 host 不报 [kMangaChapterProgressCapability] → 互联漫画静默跳过（拍板：老 host 不提示）；
  /// - 不报 [HostCapability.progressOnlyMangaChapters] → 在线源漫画不发请求（老 host 可能把 PUT 当
  ///   WebDAV 写文件）；本机这类书确有章进度时记一条「对端缺能力」（一轮一条，与书 / 有声书 / 视频的
  ///   progress-only 同一口径）。
  /// 不逐本打一串 404。能力表读不到（网络 / 鉴权）照抛给阶段执行器。host 记录已满的拒建记进
  /// [SyncRunReport.noteProgressOnlyLimitReached]。
  ///
  /// 每本在自己的书锁里做，与退出书的单本同步互斥；逐本错误进 [report.errors] 不中断整体，会话中途
  /// 换了 host 本阶段就此结束。
  Future<void> _syncMangaChapterProgressLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    final List<EpubBookRow> interconnect = <EpubBookRow>[];
    final List<EpubBookRow> online = <EpubBookRow>[];
    for (final EpubBookRow book in await _db.getAllEpubBooks()) {
      if (InterconnectMangaChapterSync.syncsChapterProgress(book)) {
        interconnect.add(book);
      } else if (progressOnlyEligibleMangaChapters(book)) {
        online.add(book);
      }
    }
    if (interconnect.isEmpty && online.isEmpty) return;
    final HostCapabilities capabilities = await _roundHostCapabilities(
      report,
      backend,
    );
    final bool hostHasChapterRoute = capabilities.declaresModule(
      kMangaChapterProgressCapability,
    );
    final HostCapabilityState recordsState = capabilities.stateOf(
      HostCapability.progressOnlyMangaChapters,
    );
    final bool hostKeepsRecords =
        hostHasChapterRoute && recordsState == HostCapabilityState.supported;
    if (online.isNotEmpty && !hostKeepsRecords) {
      final Set<String> withStates = await _db.getMangaChapterStateBookUids();
      if (online.any((EpubBookRow b) => withStates.contains(b.uid))) {
        _notePeerGapFromState(
          report,
          SyncPeerGapDimension.progressOnlyMangaChapters,
          recordsState,
        );
      }
    }
    final List<EpubBookRow> books = <EpubBookRow>[
      if (hostHasChapterRoute) ...interconnect,
      if (hostKeepsRecords) ...online,
    ];
    if (books.isEmpty) return;
    final InterconnectMangaChapterSync sync = InterconnectMangaChapterSync(
      db: _db,
      backend: backend,
    );
    for (int i = 0; i < books.length; i++) {
      _checkpoint();
      final EpubBookRow book = books[i];
      _emit(
        SyncPhase.readingData,
        itemIndex: i,
        itemTotal: books.length,
        title: book.title,
        itemKind: SyncItemKind.book,
      );
      try {
        await syncResourceLocks.withResources(
          <String>{syncBookResource(book.bookKey)},
          () async {
            final MangaChapterSyncStep step =
                InterconnectMangaChapterSync.syncsChapterProgress(book)
                ? await sync.syncOne(book)
                : await sync.syncProgressOnly(
                    book,
                    hostKeepsRecords: () async => true,
                  );
            if (step.limitReached) report.noteProgressOnlyLimitReached();
            if (step.pulled > 0) {
              // 书架的在线漫画进度按章 `readAt` 算，落了章就要刷新。
              report.localBookProgressPulled++;
              report.bookProgressReceived++;
            }
            if (step.pushed > 0) report.bookProgressSent++;
          },
        );
      } on InterconnectHostChangedException {
        rethrow;
      } catch (e) {
        _noteDimensionError(
          report,
          'live manga chapter progress "${book.title}"',
          e,
        );
      }
    }
  }

  /// 断点 sweep 里 host 没有的本地条目（progress-only 候选，设计稿 2026-11-28 §6.2 / §6.3）。
  ///
  /// [candidates] = 调用方按 `progressOnlyEligible*` 筛出、host 清单里没有的本地键（本机没
  /// 进度的也在内：另一台设备可能已经让 host 记下了，要能拉回来）。[localProgress] = 其中本机
  /// 有进度的那些。
  ///
  /// 空集不发请求。host 宣告 `liveLibrary.progressOnly` → 一次批量读出它替配对设备记着的
  /// [kind] 记录（没有记录的候选按 0@0，两端都空的在模板里判定为已收敛）；不支持 → 只在本机
  /// 确有进度要同步时走「对端缺能力」（一轮一条），返回 null，候选不进本轮。能力表 / 批量读
  /// 失败是整段失败（同 PDF / 漫画章阶段读能力表）：照抛给阶段执行器，本维度这一轮按中止
  /// 记、不写冷却戳，下一轮重试——不在这里接住后当「这些候选不存在」继续。
  Future<Map<String, PlaybackPosition>?> _progressOnlyPositionsForSweep(
    SyncRunReport report,
    InterconnectSyncBackend backend, {
    required ProgressOnlyPositionKind kind,
    required Set<String> candidates,
    required Set<String> localProgress,
  }) async {
    if (candidates.isEmpty) return null;
    final HostCapabilityState state = (await _roundHostCapabilities(
      report,
      backend,
    )).stateOf(HostCapability.progressOnly);
    if (state != HostCapabilityState.supported) {
      if (localProgress.isNotEmpty) {
        _notePeerGapFromState(report, SyncPeerGapDimension.progressOnly, state);
      }
      return null;
    }
    final Map<String, PlaybackPosition> records = await backend
        .getProgressOnlyPositions(kind);
    return <String, PlaybackPosition>{
      for (final String key in candidates)
        key: records[key] ?? (positionMs: 0, updatedAtMs: 0),
    };
  }

  /// 互联播放断点 live 双向 sweep 的共享模板（视频 / 有声书）。
  ///
  /// 两条 sweep 只差「哪种条目」与「host 位置从哪读」，读写与基线都在
  /// [InterconnectPlaybackPositionSync]。对 [localKeys] ∩ [hostKeys] 里的每个键：
  /// 读本地位置、[readHost] 取 host 位置、读位置基线，用
  /// [RegisterSyncKernel.decide] 判定（BUG-3367，此前是纯「取较新时间戳」
  /// LWW，两端各自看过时后同步的一端被静默盖掉）：
  /// - 只一端偏离基线 → 那端胜出并落到另一端；
  /// - 两端位置一致 → 只对齐时间戳、记基线；
  /// - **两端都偏离且互不相同 → 冲突**，谁都不覆盖，记进 [report.conflicts] 交
  ///   冲突弹窗让用户选（标题取 [titleOf]）。
  ///
  /// 只对 host 也有的键同步（本地独有条目无 host 真相，跳过）；逐条错误以
  /// `[errorLabel] "<key>": <e>` 进 [report.errors] 不中断整体。host 清单的获取
  /// 与两侧空集合的早退仍在各调用方（保持既有网络行为不变）。
  ///
  /// 每条「重读本端 → 判定 → 落地」在该条目的位置锁里做（BUG-4432），与播放页实时
  /// 上报、冲突弹窗互斥。
  ///
  /// [readHost]（host 清单）只用来跳过已收敛的条目：清单可能是钉住 host 之前取的、
  /// 甚至来自另一台 host 的缓存，也可能在取清单之后被实时上报推进过。所以未收敛的
  /// 条目一律在锁里经 [InterconnectPlaybackPositionSync.remotePosition]（钉住本轮
  /// 绑定的 host）重读再判定（BUG-4434）；跳过是安全的，判定只用重读的值。会话中途
  /// 换了 host 时本阶段就此结束、报一条。
  ///
  /// 例外是「两端已一致、只差基线」的条目（首次配对时几乎全部都是）：它们攒到最后一次
  /// 补齐，不逐条重读。这要写基线，所以清单必须出自本轮绑定的 host——[listedPin] 是取
  /// 清单之前会话所连的 host，与绑定的不是同一次连接时整轮退回逐条重读。
  Future<void> _syncPositionsLive(
    SyncRunReport report, {
    required InterconnectPlaybackPositionSync sync,
    required InterconnectHostPin listedPin,
    required String errorLabel,
    required Set<String> localKeys,
    required Set<String> hostKeys,
    required Future<PlaybackPosition> Function(String key) readHost,
    required String Function(String key) titleOf,
    required PlaybackPosition Function(String key) localFromSnapshot,
  }) async {
    await sync.bind();
    // 整轮一次读齐基线 / 待确认基线（两条查询）；本端位置由调用方从 sweep 开头的
    // 偏好快照里取（零查询）。两端已收敛的条目在内存里判定后直接跳过，不再逐条
    // 读 3 次、写 2 次；其余条目照旧逐条重读、判定、落地（快照只用来跳过，从不
    // 用来写）。基线落本轮绑定的 host 的作用域（BUG-4434）。
    final RegisterBaselineSnapshot baselines = await sync
        .loadBaselineSnapshot();
    final Map<String, PlaybackPosition>? agreed = sync.pin == listedPin
        ? <String, PlaybackPosition>{}
        : null;
    final List<String> keys = <String>[
      for (final String key in localKeys)
        if (hostKeys.contains(key)) key, // host 无此条目：跳过。
    ];
    final SyncItemKind itemKind = switch (sync.kind) {
      PlaybackPositionKind.video => SyncItemKind.video,
      PlaybackPositionKind.audiobook => SyncItemKind.audiobook,
    };
    for (int i = 0; i < keys.length; i++) {
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      await _syncOnePositionLive(
        report,
        sync: sync,
        errorLabel: errorLabel,
        key: keys[i],
        index: i,
        total: keys.length,
        itemKind: itemKind,
        readHost: readHost,
        titleOf: titleOf,
        localFromSnapshot: localFromSnapshot,
        baselines: baselines,
        agreed: agreed,
      );
    }
    if (agreed != null) await sync.backfillBaselines(agreed);
  }

  /// [_syncPositionsLive] 里的一条。会话换了 host 时
  /// [InterconnectHostChangedException] 原样抛出，由阶段统一结束。
  Future<void> _syncOnePositionLive(
    SyncRunReport report, {
    required InterconnectPlaybackPositionSync sync,
    required String errorLabel,
    required String key,
    required int index,
    required int total,
    required SyncItemKind itemKind,
    required Future<PlaybackPosition> Function(String key) readHost,
    required String Function(String key) titleOf,
    required PlaybackPosition Function(String key) localFromSnapshot,
    required RegisterBaselineSnapshot baselines,
    required Map<String, PlaybackPosition>? agreed,
  }) async {
    // 任务面板要能说出「在同步哪个视频 / 哪本有声书」（反馈 kM-Gb_Xnu-）。
    _emit(
      SyncPhase.readingData,
      itemIndex: index,
      itemTotal: total,
      title: titleOf(key),
      itemKind: itemKind,
    );
    try {
      final PlaybackPosition listed = await readHost(key);
      final PlaybackPosition local = localFromSnapshot(key);
      if (sync.isSettled(
        key,
        local: local,
        remote: listed,
        snapshot: baselines,
      )) {
        return;
      }
      if (agreed != null &&
          sync.lacksOnlyBaseline(
            key,
            local: local,
            remote: listed,
            snapshot: baselines,
          )) {
        agreed[key] = listed;
        return;
      }
      final String lockKey = syncPlaybackPositionResource(sync.kind, key);
      await syncResourceLocks.withResources(<String>{lockKey}, () async {
        // 判定与落地与播放页开播共用同一份（BUG-4436）；前置条件 = 本次判定读到
        // 的 host 位置（BUG-4432）。
        final RegisterSyncStep<PlaybackPosition> step = await sync.syncOne(
          key,
          remote: await sync.remoteValue(key),
        );
        // 摘要计数（BUG-4302）：落地了 host 的位置（判定后本端被改写则未落地，
        // BUG-3537）/ host 确认采纳了本机的位置（BUG-4431）。
        if (step.action == RegisterSyncAction.applyRemote &&
            step.localChanged) {
          report.notePlaybackPositionMoved(sync.kind, received: true);
        } else if (step.push == LivePushStatus.confirmed) {
          report.notePlaybackPositionMoved(sync.kind, received: false);
        } else if (step.push == LivePushStatus.hostLimitReached) {
          report.noteProgressOnlyLimitReached();
        }
        if (step.action == RegisterSyncAction.conflict) {
          report.conflicts.add(
            SyncConflict(
              assetKey: key,
              dimension: sync.dimension,
              title: titleOf(key),
              localVersion: step.local.updatedAtMs,
              remoteVersion: step.remote.updatedAtMs,
            ),
          );
        }
      });
    } on InterconnectHostChangedException {
      rethrow;
    } catch (e) {
      _noteDimensionError(report, '$errorLabel "$key"', e);
    }
  }
}

/// 本机这条断点有没有东西可同步（progress-only 候选只收本机播放过的条目）。
bool _hasPlaybackProgress(PlaybackPosition p) =>
    p.positionMs > 0 || p.updatedAtMs > 0;
