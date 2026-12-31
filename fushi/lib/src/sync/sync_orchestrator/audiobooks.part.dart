part of '../sync_orchestrator.dart';

/// 有声书域互联 live 进度 / 文件同步的私有实现（B2 按域拆出）。
/// 公开入口 [SyncOrchestrator.syncAudiobookPackages] 留在本体；方法逐字搬自 SyncOrchestrator。
extension _SyncOrchestratorAudiobooks on SyncOrchestrator {
  /// 互联有声书播放进度 live 双向同步（BUG-471）。
  ///
  /// 与视频 [_syncVideoProgressLive] 完全对称（共享模板 [_syncPositionsLive]）。
  /// client 听的远端有声书进度落 `audiobook_progress` 行（[AudiobookStateStore]），
  /// 但互联角色非对称：host 只跑 server，从不回灌自己的进度，故「立即同步」点了
  /// 进度不过去（云后端经 SyncManager 双向文件箱正常，互联缺这一段）。
  ///
  /// 同步基底 = 「本地有进度行的 progress key」∪「本地 Audiobooks 行的 bookKey」，只对
  /// host 也有的身份同步（host 无该有声书时其 PUT 端点 404 / 闸门 no-op，且 GET 无真相
  /// 可拉，跳过省一次网络）。本地进度真相 = 进度行的位置与戳（时刻未知记 0）；写回
  /// 落同一行（同 resume / 播放写）。
  Future<void> _syncAudiobookProgressLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    // 同步基底：本地 Audiobooks 行 ∪ 本地有进度行的 progress key。
    final AudiobookStateStore state = AudiobookStateStore(_db);
    final Map<String, AudiobookPosition> localPositions = await state
        .allPositions();
    final List<AudiobookRow> audiobookRows = await _db.getAllAudiobooks();
    final Set<String> localKeys = <String>{
      for (final AudiobookRow ab in audiobookRows) ab.bookKey,
      ...localPositions.keys,
    };
    if (localKeys.isEmpty) return;

    // 有声书进度是 host-truth 模型：只对 host 也有的有声书同步。先取 host 有声书
    // 清单，只同步两端都有的键；本地独有有声书无 host 真相，跳过。
    //
    // 键必须用 [RemoteAudiobookInfo.identity]（srt-backed=bookKey；纯 SRT=uid），
    // 不能用裸 bookKey：纯 SRT standalone 的 bookKey 恒空串，用它建交集会让这类书
    // 的进度行（键 = uid）永远落不进 hostKeys → 听书进度跨设备完全不同步——
    // 而 host 端 get/putAudiobookPosition 本就按 identity（bookKey ∪ SrtBooks.uid）
    // 命中（BUG-1637）。空 identity（异常行）跳过不进集合。
    final InterconnectHostPin listedPin = (await backend.liveHostScope()).pin;
    final Map<String, RemoteAudiobookInfo> hostById =
        <String, RemoteAudiobookInfo>{
          for (final RemoteAudiobookInfo info
              in await backend.listRemoteAudiobooks())
            if (info.identity.isNotEmpty) info.identity: info,
        };
    // host 没有、但可以请 host 记 progress-only 记录的本地有声书：host 支持就把它们并进
    // 本轮，从批量读出的记录取 host 侧（设计稿 2026-11-28 §6.2）。
    final Set<String> progressOnlyCandidates = <String>{
      for (final AudiobookRow ab in audiobookRows)
        if (progressOnlyEligibleAudiobook(ab) &&
            !hostById.containsKey(ab.bookKey))
          ab.bookKey,
    };
    final Map<String, PlaybackPosition>? progressOnly =
        await _progressOnlyPositionsForSweep(
          report,
          backend,
          kind: ProgressOnlyPositionKind.audiobook,
          candidates: progressOnlyCandidates,
          localProgress: <String>{
            for (final String key in progressOnlyCandidates)
              if (_hasPlaybackProgress(
                localPositions[key] ?? (positionMs: 0, updatedAtMs: 0),
              ))
                key,
          },
        );
    if (hostById.isEmpty && progressOnly == null) return;

    // 两端字幕不同（host 换了字幕而本机这份推迟到下一轮才拉、或停在冲突里）时，同一个全书
    // 毫秒在两端指向不同的地方：会被读错的这一对断点本轮不交换，等内容对齐后再同步。只对
    // 两端断点不同的书查本机 cue。
    final Set<String> misaligned = <String>{};
    for (final String key in localKeys) {
      final RemoteAudiobookInfo? info = hostById[key];
      final List<int>? hostDurations = info?.fileDurationsMs;
      final int localMs = localPositions[key]?.positionMs ?? 0;
      if (info == null || hostDurations == null || info.positionMs == localMs) {
        continue;
      }
      final List<int> localDurations = await audiobookStoredFileDurations(
        _db,
        key,
      );
      if (localDurations.isNotEmpty &&
          !audiobookPositionsInterchangeable(
            localMs: localMs,
            localDurationsMs: localDurations,
            remoteMs: info.positionMs,
            remoteDurationsMs: hostDurations,
          )) {
        misaligned.add(key);
      }
    }

    final InterconnectPlaybackPositionSync sync =
        InterconnectPlaybackPositionSync(
          db: _db,
          backend: backend,
          kind: PlaybackPositionKind.audiobook,
          progressOnlyKeys: progressOnly?.keys.toSet() ?? const <String>{},
        );
    await _syncPositionsLive(
      report,
      sync: sync,
      listedPin: listedPin,
      // 与 [InterconnectPlaybackPositionSync.localValue] 同口径，读上面已取来
      // 的进度快照，零查询。
      localFromSnapshot: (String identity) =>
          localPositions[identity] ?? (positionMs: 0, updatedAtMs: 0),
      errorLabel: 'live audiobook progress',
      localKeys: localKeys.difference(misaligned),
      hostKeys: <String>{...hostById.keys, ...?progressOnly?.keys},
      titleOf: (String identity) {
        final String? title = hostById[identity]?.title;
        return title == null || title.isEmpty ? identity : title;
      },
      // 新 host 清单已内联断点（互联完整支持批次）→ 免逐本 GET；旧 host 清单无此
      // 字段（[RemoteAudiobookInfo.inlinesPosition]）→ 退回逐本 GET。
      // progress-only 记录取上面那次批量读。
      readHost: (String bookKey) async {
        final PlaybackPosition? record = progressOnly?[bookKey];
        if (record != null) return record;
        final RemoteAudiobookInfo info = hostById[bookKey]!;
        if (info.inlinesPosition) {
          return (
            positionMs: info.positionMs,
            updatedAtMs: info.positionUpdatedAtMs,
          );
        }
        return backend.remoteAudiobookPosition(bookKey);
      },
    );

    // 有声书调轴双向收敛（互联完整支持批次；与视频 delay sweep 同范式）。
    // 「严格较新时间戳者胜」；两侧都无戳（旧数据/从未调过）无事可做。旧 host 无
    // /delay 端点 → push 404 静默吞（best-effort，不刷 report 噪音）。
    final Map<String, AudiobookDelay> delaySnapshot = await state.allDelays();
    for (final String identity in localKeys) {
      final RemoteAudiobookInfo? info = hostById[identity];
      if (info == null) continue;
      try {
        // 快照里两端调轴戳相等（既不推也不写回）→ 跳过，免每本每轮一次查询；
        // 否则照旧重读本地再判定、落地（快照只用来跳过，从不用来写）。
        final int snapshotAt = delaySnapshot[identity]?.updatedAtMs ?? 0;
        if (snapshotAt == info.delayUpdatedAtMs) continue;
        final AudiobookDelay local = await state.delay(identity);
        final int localDelay = local.delayMs;
        final int localAt = local.updatedAtMs;
        // 推 / 拉判定与落地原语同一判据（[syncStampNewer]：两侧毒戳按 0，BUG-3367 /
        // BUG-5716）：本机存着毒戳时不再每轮推它，远端是毒戳时不再每轮白进拉取分支；
        // 推上去的戳截到未来余量内。
        final int now = DateTime.now().millisecondsSinceEpoch;
        if (syncStampNewer(localAt, info.delayUpdatedAtMs, nowMs: now)) {
          try {
            await backend.putRemoteAudiobookDelay(
              identity,
              localDelay,
              capFutureSyncStamp(localAt, nowMs: now),
            );
          } catch (e) {
            _rethrowIfAbortsRound(e);
            debugPrint(
              '[SyncOrchestrator] audiobook delay push "$identity" failed: $e',
            );
          }
        } else if (syncStampNewer(info.delayUpdatedAtMs, localAt, nowMs: now)) {
          // 比较与写入同一事务（BUG-5610）：本轮清单是拉取前的快照，期间本机调轴
          // 写下的更新值不能被它盖掉；值与戳同一行一次写下。
          await state.applyDelayIfNewer(
            identity,
            delayMs: info.delayMs,
            stampMs: info.delayUpdatedAtMs,
          );
        }
      } catch (e) {
        _noteDimensionError(report, 'live audiobook delay "$identity"', e);
      }
    }
  }

  /// 互联有声书包 live 双向同步（TODO-809：立即/自动同步双向拉取）。
  ///
  /// 直打对端 `/api/library/audiobooks` 端点，按 `bookKey` union：
  /// - Push（本端有 ∧ 远端无）→ `exportAudioDatabasePackage` 打包 → `putRemoteAudiobook`。
  /// - Pull（远端有 ∧ 本端无有声书）→ `getRemoteAudiobook` 下载 →
  ///   `importAudioDatabasePackage` 解包落盘。
  ///
  /// **Pull 防孤儿约束**：`importAudioDatabasePackage` 只 upsert Audiobooks/SrtBooks
  /// 行，不创建 EpubBooks 行。故只对「本端已有同 bookKey 的 EPUB、但当前缺音频」的
  /// 远端项拉取——否则会落下没有书可绑的孤儿有声书行（这正是历史上选 push-only 的
  /// 动机）。无对应本地 EPUB 的远端有声书跳过并记一条 info 级 error，留给手动下载
  /// （书架远端书卡 / 同步对比对话框）补音频。拉取时用本地 EPUB 的 bookKey 作
  /// `bookKeyOverride`，保证写入行与本地 EPUB 字节相等可配对（徽章亮）。
  ///
  /// 由 [SyncStageId.audiobookFilesLive] 阶段调用：只有互联通道的计划里有它，且受
  /// [SyncToggle.audiobookFiles] 开关放行（见种类登记表）。
  /// 进度走 [SyncPhase.audiobooks]，临时文件 finally 清理，逐项错误进 report.errors 不中断。
  Future<void> _syncAudiobooksLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    // 列举远端要走网络：先换掉上一阶段最后一本书的进度行（见 [_emitPhaseStart]）。
    _emitPhaseStart(SyncPhase.audiobooks);
    final List<RemoteAudiobookInfo> remoteAudiobooks = await backend
        .listRemoteAudiobooks();
    final List<AudiobookRow> localAudiobooks = await _db.getAllAudiobooks();
    final List<EpubBookRow> localBooks = await _db.getAllEpubBooks();

    // union 两侧的判据都是「音频**文件**在不在」，不是「有没有行」（BUG-2551）。
    //
    // 本端：一本零音频 / 断链的 Audiobooks 行（坏包落地、或引用导入后原文件被移走）
    // 在表里和正常有声书长得一模一样。把它算进 localKeys 会同时坏两件事——它挡住
    // 从 host 拉回音频（key 在 localKeys 里 → 永不进 toPull），又会被当成本端独有
    // 推给 host（推上去的还是个零音频包）。当成「本端缺」才对。
    final Set<String> localKeys = <String>{};
    for (final AudiobookRow ab in localAudiobooks) {
      if (await audiobookAudioIsIntact(
        audioPathsJson: ab.audioPathsJson,
        audioRoot: rootRegistry.tryResolveNullable(ab.audioRoot),
      )) {
        localKeys.add(ab.bookKey);
      }
    }
    // 纯 SRT（standalone）远端有声书（bookKey 空、身份=uid）**不进自动 union**：与
    // 远端独有 EPUB 一样是「手动下载才落地」（TODO-1291 / 书架远端占位卡），自动
    // sweep 只处理 srt-backed（bookKey 非空）有声书文件补拉，避免把独有 standalone
    // 书自动灌进对端，也避免空 bookKey 污染 diff。
    //
    // 远端：`hasAudio == false` 的项同样不算「远端有」，否则 host 上的一本坏书会把
    // 该 key 永久挡在 toPush 之外，client 再点多少次「立即同步」都补不上音频。
    // `hasAudio == null` 是旧 host 不下发该字段 = 未知，按旧行为放行（不能当 false，
    // 否则每轮 sweep 都会朝旧 host 重推所有有声书）。
    final Set<String> remoteKeys = <String>{
      for (final RemoteAudiobookInfo r in remoteAudiobooks)
        if (r.bookKey.isNotEmpty && r.hasAudio != false) r.bookKey,
    };
    // 本端已有 EPUB 的 bookKey 集合：Pull 只对「本端有书但缺音频」的远端项动作，
    // 避免落下无 EpubBooks 行可绑的孤儿有声书（importAudioDatabasePackage 不建书行）。
    final Set<String> localBookKeys = <String>{
      for (final EpubBookRow b in localBooks) b.bookKey,
    };

    final SyncKeyDiff diff = computeKeyUnionDiff(
      localKeys: localKeys,
      remoteKeys: remoteKeys,
    );

    // toPullAudioOnly（场景B）= 远端有 ∧ 本端无有声书 ∧ 本端已有同 bookKey
    // EPUB → 只补音频不重导 EPUB。这是「同步有声书文件」开关下**唯一**的 pull
    // 语义：只对本端已在库的书补/拉其音频文件。
    //
    // TODO-1291（用户决策 A · 解耦）：远端独有（本端完全没有这本书）的书
    // **不**在自动同步里导入/灌书架，即便远端书带有声书且 hasContent。这类书回归
    // 手动下载入口（compare 对比页 / 书架远端卡），与本类文档契约（见类头
    // :126-130「remote-only EPUBs stay remote until the user explicitly
    // downloads them」）一致。历史 TODO-873 的 toPullFullBook 自动灌书路径已在此
    // 摘除——它把「开启同步有声书文件」误当成「自动把远端独有书拉进书架」。
    //
    // 两端都有音频的书按对齐记录判谁改过（BUG-6374）：只有本机改过 → 进推送，只有
    // host 改过 → 进拉取（同一条拉取路径覆盖本机这份），都改过 → 报冲突、两边不动。
    // 两个方向都把「判定时看到的那一版」当前提带到真正覆盖的那一刻（host 收包 / 本机
    // 解包各自在写库事务里核对）：打包、传输要几分钟，期间被覆盖的那一端又改了的话，
    // 「只有一边改过」就不成立了，那次改动不能丢（BUG-6374）。
    // 以前只比「有没有」，两端都有就当已同步：本机补做了章节、换了字幕，host 和
    // 其它设备永远停在第一次上传的那一版。
    final _AudiobookUpdatePlan updates = await _planAudiobookUpdates(
      report,
      backend,
      remoteAudiobooks: remoteAudiobooks,
      bothHaveAudio: localKeys.intersection(remoteKeys),
    );
    final Map<String, RemoteAudiobookInfo> remoteByBookKey =
        <String, RemoteAudiobookInfo>{
          for (final RemoteAudiobookInfo r in remoteAudiobooks)
            if (r.bookKey.isNotEmpty) r.bookKey: r,
        };
    final List<String> toPullAudioOnly = <String>[
      for (final String key in diff.toPull)
        if (localBookKeys.contains(key)) key,
      ...updates.pull.keys,
    ];

    // 删除意图先于推送（反馈 Et3pmRzo0k，同 [_syncBooksContentLive]）：host 上被「从
    // 所有设备删除」的有声书——或它所属的书（删书只立 `book` 墓碑，却连带删掉 host 的
    // 有声书）——本机删除前就有的那份不推。存在起始时刻取 srt 行的 localAddedAt：
    // srt-backed 有声书推送必有 srt 行（下方缺了就跳过），删有声书 / 删书都连它一起删，
    // 重新导入才会新建，正好是「本机这份从什么时候起有」。读墓碑失败 → 本轮不推
    // （拉取照常）。
    final List<({String key, SrtBookRow? srt})> toPush =
        <({String key, SrtBookRow? srt})>[];
    final List<String> pushCandidates = <String>[
      ...diff.toPush,
      ...updates.push,
    ];
    if (pushCandidates.isNotEmpty) {
      final DeletionTombstoneEntries? hostTombstones =
          await _loadHostPushVetoTombstones(
            report,
            backend,
            'live push audiobooks',
          );
      if (hostTombstones != null) {
        for (final String key in pushCandidates) {
          // key 是 wire 身份（srt-backed 有声书 = 正文 bookKey）：经单一身份换算出它名下的
          // 配对行（v183 I1），不按 book_key 猜。
          final SrtBookRow? srt =
              (await loadAudiobookIdentityRowsByWireIdentity(
                _db,
                key,
              ))?.srtBook;
          if (_hostVetoesPush(
            hostTombstones,
            kinds: const <SyncTombstoneKind>[
              SyncTombstoneKind.audiobook,
              SyncTombstoneKind.book,
            ],
            itemKeys: <String>[key],
            presentSinceAt: srt?.localAddedAt,
          )) {
            continue;
          }
          toPush.add((key: key, srt: srt));
        }
      }
    }

    final int total = toPush.length + toPullAudioOnly.length;
    int index = 0;

    // ── Push：本端独有或只有本端改过 → 打包并上传 ───────────────────────────
    // 每推成功一本当场记对齐点：本轮之后被取消 / 中断，已推的那几本不会下一轮再推一次。
    for (final ({String key, SrtBookRow? srt}) item in toPush) {
      final String key = item.key;
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.audiobooks,
        itemIndex: index,
        itemTotal: total,
        title: key,
      );
      File? tmp;
      try {
        final SrtBookRow? srt = item.srt;
        if (srt == null) {
          report.errors.add(
            'live push audiobook "$key": srtBook not found, skipping',
          );
          index++;
          continue;
        }
        // host 自己正在播这本（[RemoteAudiobookInfo.inUse]）：它会拒收，不白打包、不白传，
        // 下一轮再推。
        final RemoteAudiobookInfo? remote = remoteByBookKey[key];
        if (remote?.inUse ?? false) {
          debugPrint(
            '[SyncOrchestrator] audiobook "$key" is playing on the peer; '
            'push deferred',
          );
          index++;
          continue;
        }
        // 打包**之前**算本机版本：打包期间本机又改了，下一轮看到版本不同再推一次。
        final String? localRevision = await localAudiobookContentRevision(
          _db,
          remoteAudiobookRevisionKeyForBook(key),
        );
        final File package = tmp = _tmpFile('.fushiaudio');
        final int itemIndex = index;
        Future<AudiobookPushResult> push(Set<AudiobookPackageFile> omit) async {
          await _packages.exportAudioDatabasePackage(
            bookKey: key,
            srtBookUid: srt.uid,
            outputFile: package,
            omit: omit,
          );
          return backend.putRemoteAudiobook(
            key,
            package,
            presentSinceAt: srt.localAddedAt,
            expected: remote == null
                ? const AudiobookExpectedContent(null)
                : AudiobookExpectedContent.fromWire(remote.contentRevision),
            onProgress: (double f, [int? b]) => _emit(
              SyncPhase.audiobooks,
              itemIndex: itemIndex,
              itemTotal: total,
              title: key,
              fileFraction: f,
              fileBytes: b,
            ),
          );
        }

        // host 已有这本：只传它没有的文件（补一章就只传那一章）。一个都没有时
        // [omit] 为空，就是整包。
        final Set<AudiobookPackageFile> omit = remote == null
            ? const <AudiobookPackageFile>{}
            : await _audiobookFilesOnHost(backend, key);
        AudiobookPushResult pushed = await push(omit);
        if (pushed is AudiobookPushReuseMissing && omit.isNotEmpty) {
          debugPrint(
            '[SyncOrchestrator] audiobook "$key": the peer lost a file it had; '
            'pushing the whole package',
          );
          pushed = await push(const <AudiobookPackageFile>{});
        }
        switch (pushed) {
          case AudiobookPushReuseMissing():
            // 整包不指明任何文件，不会得到这个回答。
            throw SyncBackendError(
              'Peer asked for files a whole audiobook package already has',
            );
          case AudiobookPushDeferred(:final String reason):
            // host 拒收、它那份没动（正在播 / 刚被改过）：下一轮按新的清单重新判。
            debugPrint(
              '[SyncOrchestrator] push audiobook "$key" deferred: $reason',
            );
          case AudiobookPushed(:final String? hostRevision):
            report.audiobooksExported++;
            // 先按应答记账：旧 host 不回版本时这一笔是删掉旧记录，之后读清单失败也只是
            // 「没有对齐记录」，下一轮重新对齐，不会拿旧记录误判成「host 改过」。
            await recordRemoteAudiobookPush(
              db: _db,
              client: backend,
              key: remoteAudiobookRevisionKeyForBook(key),
              hostRevision: hostRevision,
              localRevision: localRevision,
            );
            if (hostRevision == null) {
              await _recordHostRevisionFromList(
                backend,
                bookKey: key,
                localRevision: localRevision,
              );
            }
        }
      } on Exception catch (e) {
        _noteDimensionError(report, 'live push audiobook "$key"', e);
      } finally {
        _safeDelete(tmp);
      }
      index++;
    }

    // ── Pull A（场景B）：远端有、本端有书但缺音频，或只有远端改过 → 下载并解包落盘 ──
    //
    // B5trcDxSnf：补拉经 app 级下载任务表（[audiobookPullTasks]）——书架上正在手动
    // 拉同一本书的（补拉 / 重拉 / 整书下载的有声书阶段）这轮跳过，不并跑两条写同一
    // 本书；自己拉的也登记成任务，书架本地卡与后台任务环看得到进度。
    final SyncAudiobookPullTasks? tasks = audiobookPullTasks;
    final Map<String, String> localTitles = <String, String>{
      for (final EpubBookRow b in localBooks) b.bookKey: b.title,
    };
    // 任务表里失败的任务可在下载中心重试（同一个本体再跑一遍），那时本轮同步早已
    // 结束：本体只在本轮还在进行时才往同步进度行报进度。
    bool sweepActive = true;
    try {
      for (final String key in toPullAudioOnly) {
        // 安全检查点：上一项已完整落地，这一项还没开始。
        _checkpoint();
        if (tasks != null && tasks.isBookDownloadRunning(key)) {
          index++;
          continue;
        }
        // 正装在播放器里的书这一轮不拉（[SyncAudiobookPlayback]），连下载都省掉；下载
        // 期间才开始播的由安装点拒绝（见下面的 `refused`）。对齐记录不动，下一轮判定照旧
        // 是「拉」，那时再拉。
        if (audiobookPlayback?.holdsAudiobook(key) ?? false) {
          debugPrint(
            '[SyncOrchestrator] audiobook "$key" is in the player; pull deferred',
          );
          index++;
          continue;
        }
        final int itemIndex = index;
        _emit(
          SyncPhase.audiobooks,
          itemIndex: itemIndex,
          itemTotal: total,
          title: key,
        );
        // 覆盖的前提：本机仍是判定时那一版；补音频的书（本机没有音频）取此刻的。
        final AudiobookExpectedContent expected = AudiobookExpectedContent(
          updates.pull[key] ??
              await localAudiobookContentRevision(
                _db,
                remoteAudiobookRevisionKeyForBook(key),
              ),
        );
        AudiobookInstallRefused? refused;
        Future<void> pull({
          void Function(double fraction)? onProgress,
          void Function(int received, int? total)? onBytes,
        }) async {
          File? tmp;
          try {
            final File package = tmp = resumableTmpFile(
              'audiobook',
              key,
              '.fushiaudio',
            );
            await fetchRemoteAudiobook(
              client: backend,
              packages: _packages,
              remoteIdentity: key,
              localIdentity: key,
              dest: package,
              onProgress: (double f, [int? b]) {
                onProgress?.call(f);
                // 与书架手动补拉同一口径：总量 = 已传 ÷ 比例（比例为 0 时未知）。
                if (b != null) onBytes?.call(b, f > 0 ? (b / f).round() : null);
                if (!sweepActive) return;
                _emit(
                  SyncPhase.audiobooks,
                  itemIndex: itemIndex,
                  itemTotal: total,
                  title: key,
                  fileFraction: f,
                  fileBytes: b,
                );
              },
              // 用本地 EPUB 的 bookKey 作 override：远端 key 已等于本地 EPUB 的 bookKey
              // （toPull 已由 localBookKeys 筛过），显式 override 保写入行与 EPUB 可配对。
              // 下载期间用户开始播这本 / 改了这本：本机那份没动，不算失败（任务卡上也不
              // 写「下载失败」），下一轮重新判。
              install: () async => refused = await _packages
                  .installAudioDatabasePackageIfUnchanged(
                    packageFile: package,
                    audioDatabaseRoot: _audioDatabaseRoot,
                    bookKeyOverride: key,
                    expected: expected,
                  ),
            );
            if (refused != null) return;
            // 与书架手动下载同一个记录入口：记下这份包是 host 哪一版，之后 host 换了
            // 音频 / 字幕书架才会提示「对端有更新」。
            await recordRemoteAudiobookPackageDownload(
              db: _db,
              client: backend,
              key: remoteAudiobookRevisionKeyForBook(key),
              package: package,
            );
          } finally {
            _safeDelete(tmp);
          }
        }

        try {
          if (tasks == null) {
            await pull();
          } else {
            final bool ran = await tasks.runAudiobookPull(
              bookKey: key,
              title: localTitles[key] ?? key,
              dest: resumableTmpFile('audiobook', key, '.fushiaudio'),
              body:
                  ({
                    required void Function(double fraction) onProgress,
                    required void Function(int received, int? total) onBytes,
                  }) => pull(onProgress: onProgress, onBytes: onBytes),
            );
            if (!ran) {
              // 判忙到登记之间手动任务抢先起跑了：同样让给它。
              index++;
              continue;
            }
          }
          if (refused == null) {
            report.audiobooksImported++;
          } else {
            debugPrint(
              '[SyncOrchestrator] pull audiobook "$key" deferred: $refused',
            );
          }
        } catch (e) {
          _noteDimensionError(report, 'live pull audiobook "$key"', e);
        }
        index++;
      }
    } finally {
      sweepActive = false;
    }
  }

  /// 本机有声书 [bookKey] 的文件里 host 那本已有的，推的时候不必再传。host 不支持增量包 →
  /// 空集。
  Future<Set<AudiobookPackageFile>> _audiobookFilesOnHost(
    InterconnectSyncBackend backend,
    String bookKey,
  ) async {
    final Set<AudiobookPackageFile> own = await reusableAudiobookFiles(
      backend,
      _packages,
      bookKey,
    );
    return own.isEmpty ? own : backend.checkRemoteAudiobookFiles(bookKey, own);
  }

  /// 两端都有音频的书（[bothHaveAudio]，wire 身份 = bookKey）这一轮各该推、该拉还是
  /// 不动：按对齐记录（`interconnect_audiobook_revisions`）、两端此刻的内容版本与指纹，
  /// 交 [decideRemoteAudiobookUpdate] 判。该对齐的当场记下（不传输）；冲突记进记录（书架
  /// 据此给出「保留本机这份」），**新**冲突另报一句，已报过的同一冲突不每轮再报。旧 host
  /// 不报内容版本 → 什么都不判（与这项功能之前一样）。
  Future<_AudiobookUpdatePlan> _planAudiobookUpdates(
    SyncRunReport report,
    InterconnectSyncBackend backend, {
    required List<RemoteAudiobookInfo> remoteAudiobooks,
    required Set<String> bothHaveAudio,
  }) async {
    final List<String> push = <String>[];
    final Map<String, String> pull = <String, String>{};
    final Map<String, RemoteAudiobookInfo> remoteByKey =
        <String, RemoteAudiobookInfo>{
          for (final RemoteAudiobookInfo r in remoteAudiobooks)
            if (r.bookKey.isNotEmpty && (r.contentRevision ?? '').isNotEmpty)
              r.bookKey: r,
        };
    final Set<String> candidates = bothHaveAudio.intersection(
      remoteByKey.keys.toSet(),
    );
    if (candidates.isEmpty) {
      return const _AudiobookUpdatePlan(
        push: <String>[],
        pull: <String, String>{},
      );
    }
    final String sourceId = await remoteAudiobookRevisionSource(_db, backend);
    final Map<String, RemoteAudiobookRevisionRecord> stored =
        (await RemoteAudiobookRevisionStore(_db).load()).forSource(sourceId);
    for (final String bookKey in candidates) {
      final String key = remoteAudiobookRevisionKeyForBook(bookKey);
      try {
        final LocalAudiobookContent? local = await localAudiobookContent(
          _db,
          key,
        );
        if (local == null) continue;
        final RemoteAudiobookInfo remote = remoteByKey[bookKey]!;
        final String remoteRevision = remote.contentRevision!;
        final RemoteAudiobookRevisionRecord? record = stored[key];
        switch (decideRemoteAudiobookUpdate(
          stored: record,
          sourceId: sourceId,
          localRevision: local.revision,
          remoteRevision: remoteRevision,
          localFingerprint: local.fingerprint,
          remoteFingerprint: remote.contentFingerprint,
        )) {
          case RemoteAudiobookUpdate.none:
            break;
          case RemoteAudiobookUpdate.adopt:
            await recordRemoteAudiobookAdopted(
              db: _db,
              client: backend,
              key: key,
              hostRevision: remoteRevision,
              localRevision: local.revision,
            );
          case RemoteAudiobookUpdate.push:
            push.add(bookKey);
          case RemoteAudiobookUpdate.pull:
            pull[bookKey] = local.revision;
          case RemoteAudiobookUpdate.conflict:
            if (record?.conflictRevision == remoteRevision) break;
            await recordRemoteAudiobookConflict(
              db: _db,
              client: backend,
              key: key,
              hostRevision: remoteRevision,
            );
            report.errors.add(
              'live audiobook "$bookKey": this device and the peer have '
              'different versions and both changed since they last matched; '
              'kept both. In the book\'s menu, choose "Download update" to use '
              'the peer\'s version or "Keep this device\'s version" to send '
              'yours.',
            );
        }
      } on Exception catch (e) {
        _noteDimensionError(report, 'live audiobook update "$bookKey"', e);
      }
    }
    return _AudiobookUpdatePlan(push: push, pull: pull);
  }

  /// 旧 host 的 PUT 应答不带内容版本（[kAssetContentRevisionHeader]）：推完再读一次清单
  /// 取 [bookKey] 此刻的版本，经 [recordRemoteAudiobookPush] 记对齐点（host 落盘后按它
  /// 自己的路径 / 修改时刻重算，本机算不出来）。清单里没有这本或没有版本 → 不记。读清单
  /// 失败原样抛给逐本的边界：这一本记一条错误，其余书照常。
  Future<void> _recordHostRevisionFromList(
    InterconnectSyncBackend backend, {
    required String bookKey,
    required String? localRevision,
  }) async {
    for (final RemoteAudiobookInfo r in await backend.listRemoteAudiobooks()) {
      if (r.bookKey != bookKey) continue;
      if (r.contentRevision == null) return;
      await recordRemoteAudiobookPush(
        db: _db,
        client: backend,
        key: remoteAudiobookRevisionKeyForBook(bookKey),
        hostRevision: r.contentRevision,
        localRevision: localRevision,
      );
      return;
    }
  }
}

/// [_SyncOrchestratorAudiobooks._planAudiobookUpdates] 的结果：两端都有音频、只有
/// 一端改过的书（wire 身份 = bookKey）。
class _AudiobookUpdatePlan {
  const _AudiobookUpdatePlan({required this.push, required this.pull});

  /// 只有本机改过：推给 host。
  final List<String> push;

  /// 只有 host 改过：拉回本机。bookKey → 判定时本机的内容版本（覆盖的前提）。
  final Map<String, String> pull;
}
