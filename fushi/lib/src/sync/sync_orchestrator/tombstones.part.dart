part of '../sync_orchestrator.dart';

/// 删除墓碑（deletion tombstones）互联 live 推送/拉取的私有实现（B2 按域拆出）。
/// 公开入口 [SyncOrchestrator.syncDeletionTombstones] 留在本体；方法逐字搬自 SyncOrchestrator。
extension _SyncOrchestratorTombstones on SyncOrchestrator {
  /// 收集本设备当前在库的资产（按 mediaType 分组 → `itemKey → 存在起始时刻`），供删除
  /// 墓碑消费端算 deleteLocal 候选（远端有删除标记 ∧ 本地仍在库 ∧ 标记管得着这条）。
  /// itemKey 与写墓碑点严格一致：book/audiobook = bookKey（[writeSyncDeletionTombstone]
  /// 调用点 reader_fushi_source / audiobook），video = bookUid（video_book_repository），
  /// localaudio = 内容身份 contentId（HBK-AUDIT-022，见下），srtbook = srt_books.uid
  /// （仅 standalone，见下）。
  ///
  /// 键一律用 [SyncTombstoneKind.dbValue] 而非裸字符串字面量：这张 map 与写墓碑点必须
  /// 逐字一致，拼错一个字符的后果是「对端删了、本地永远不弹确认」这种静默失效。
  ///
  /// BUG-2044：值是**存在起始时刻**而不再是单纯的「在不在库」。删除后又重新加回来的条目
  /// 时刻晚于墓碑 deletedAt，[tombstoneAppliesTo] 据此把它排除在候选之外——否则本机自己
  /// 取消收藏产生、发布到远端后再也不会被 GC 的那条墓碑，会在用户重新收藏同一句之后被读
  /// 回来，弹「其他设备已删除」问用户要不要删掉自己刚收藏的东西。
  ///
  /// book / srtbook / video 的时刻取 `localAddedAt`（v118，本机开始拥有的时刻），**不是**
  /// `importedAt`：互联下载把后者写成对端的入库时刻（BUG-3452 / BUG-2463），第三台设备在
  /// 「对端入库之后、本机下载之前」做的「从所有设备删除」会因此被当成「删除发生在本机拥有
  /// 之后」，本机刚下载完就弹删除确认。
  Future<DeletionPresentEntries> _collectPresentDeletionKeys() async {
    return <String, Map<String, int?>>{
      SyncTombstoneKind.book.dbValue: <String, int?>{
        for (final EpubBookRow r in await _db.getAllEpubBooks())
          r.bookKey: r.localAddedAt,
      },
      // 有声书表没有自己的拥有时刻列，且与 epub 共享 bookKey——借 epub 的 localAddedAt
      // 会把「书早就在、有声书是后加的」记成前者。宁可 null（多问一次），不编造时刻。
      SyncTombstoneKind.audiobook.dbValue: <String, int?>{
        for (final AudiobookRow r in await _db.getAllAudiobooks())
          r.bookKey: null,
      },
      // 纯字幕书（standalone SRT）身份 = uid。**只收 [ownsSrtbookTombstone] 的行**：与
      // [SrtBookRepository.delete] 的写墓碑判据同源——srt-backed 行的身份是 bookKey，
      // 已由上面的 book 键覆盖，重复收进来会让同一资产在对端弹两条确认（TODO-2470）。
      SyncTombstoneKind.srtbook.dbValue: <String, int?>{
        for (final SrtBookRow r in await _db.getAllSrtBooks())
          if (ownsSrtbookTombstone(r)) r.uid: r.localAddedAt,
      },
      SyncTombstoneKind.video.dbValue: <String, int?>{
        for (final VideoBookRow r in await _db.allVideoBooks())
          r.bookUid: r.localAddedAt,
      },
      // localaudio 键是**内容身份**（HBK-AUDIT-022）：同一份库各端可以叫不同的名字，
      // 同名的可能是另一份库，按显示名求交会把删除落到另一份库上。读不出身份的条目
      // （文件不在本机且没存身份）不进候选——确认不了是哪份库就不提议删。旧版本按
      // 显示名写的墓碑因此不再命中任何条目（宁可漏删，不删错）。
      // localaudio 条目不记录加入时刻 → null = 无从仲裁，保持「只看在不在库」的旧语义。
      SyncTombstoneKind.localaudio.dbValue: <String, int?>{
        for (final String id in <String?>[
          for (final LocalAudioDbEntry e in localAudioEntries)
            await resolveLocalAudioContentId(e),
        ].nonNulls)
          id: null,
      },
      SyncTombstoneKind.favoriteword.dbValue: <String, int?>{
        for (final FavoriteWordRow r in await _db.getAllFavoriteWords())
          FushiDatabase.favoriteWordItemKey(
            r.expression,
            r.reading,
            r.sourceType,
          ): r.createdAt,
      },
      // 收藏句无稳定 id，用内容键（[FavoriteSentenceRepository.itemKeyOf]）；与写墓碑点、
      // aggregate 去重键同源。时刻取 createdAt——重新收藏会生成新的 createdAt，正是
      // BUG-2044 仲裁所依据的那个时刻。
      SyncTombstoneKind.favoritesentence.dbValue: <String, int?>{
        for (final FavoriteSentence s in await FavoriteSentenceRepository(
          _db,
        ).getAll())
          FavoriteSentenceRepository.itemKeyOf(s):
              s.createdAt.millisecondsSinceEpoch,
      },
    };
  }

  /// 读 host 的删除墓碑，供本轮自动内容推送（书 / 有声书 / 视频）先过一遍删除意图
  /// （反馈 Et3pmRzo0k）。
  ///
  /// 内容推送是「本端有 ∧ host 无 → 推」，而 host「无」可能正是某台设备「从所有设备
  /// 删除」的结果。删除候选的消费（[_syncDeletionTombstonesLive]）排在整轮最后、还要等
  /// 用户逐条确认，推送时本机那份旧副本一定还在——不先看墓碑就推，host 导入会顺手清掉
  /// 自己的墓碑，删除意图在 host 与第三台设备上一起蒸发，本机也永远等不到那条确认。
  /// 所以每个推送阶段开推之前都先读一次 host 墓碑，用 [_hostVetoesPush] 把「删除之前就
  /// 在本机的那份」挡在推送清单外；删除之后才在本机重新加入的照推（时刻仲裁同删除
  /// 候选，[peerTombstoneVetoesPush]）。
  ///
  /// 返回值三态：
  /// * 墓碑表（可能为空）——正常；对端书键与本机不同的书已按别名换算到本机键
  ///   （[aliasPeerBookTombstones]，与删除候选同一套）。
  /// * 空表——老 host 没有 `/api/tombstones`（404）：它也就没有可守护的墓碑。
  /// * `null`——读失败（异常已记进 [report]）。调用方**跳过本阶段推送**：不知道删除
  ///   意图就推，正是本 bug；下一轮读到了再推，什么都不会丢。
  Future<DeletionTombstoneEntries?> _loadHostPushVetoTombstones(
    SyncRunReport report,
    InterconnectSyncBackend backend,
    String phase,
  ) async {
    try {
      final List<({String mediaType, String itemKey, int deletedAt})>? remote =
          await backend.getRemoteDeletionTombstones();
      final DeletionTombstoneEntries out = <String, Map<String, int>>{};
      if (remote == null) return out;
      for (final r in remote) {
        final Map<String, int> byKey = out.putIfAbsent(
          r.mediaType,
          () => <String, int>{},
        );
        final int? prev = byKey[r.itemKey];
        if (prev == null || r.deletedAt > prev) byKey[r.itemKey] = r.deletedAt;
      }
      // 别名换算只看「本机有哪些键」，时刻在这里用不到（裁决在 _hostVetoesPush）。
      final DeletionPresentEntries present = <String, Map<String, int?>>{
        SyncTombstoneKind.book.dbValue: <String, int?>{
          for (final EpubBookRow r in await _db.getAllEpubBooks())
            r.bookKey: null,
        },
        SyncTombstoneKind.audiobook.dbValue: <String, int?>{
          for (final AudiobookRow r in await _db.getAllAudiobooks())
            r.bookKey: null,
        },
      };
      aliasPeerBookTombstones(
        out,
        present,
        peerToLocalBookKey: await _db.getPeerToLocalBookKeys(),
      );
      return out;
    } catch (e) {
      _noteDimensionError(
        report,
        '$phase: host deletion tombstones unreadable, push skipped',
        e,
      );
      return null;
    }
  }

  /// host 墓碑是否否决把本机这条推上去（见 [_loadHostPushVetoTombstones]）。
  bool _hostVetoesPush(
    DeletionTombstoneEntries hostTombstones, {
    required List<SyncTombstoneKind> kinds,
    required Iterable<String> itemKeys,
    required int? presentSinceAt,
  }) => peerTombstoneVetoesPush(
    peerTombstones: hostTombstones,
    mediaTypes: <String>[for (final SyncTombstoneKind k in kinds) k.dbValue],
    itemKeys: itemKeys,
    presentSinceAt: presentSinceAt,
  );

  /// 删除墓碑同步（互联 host API 通道），**双向**：
  ///
  /// 1. 推送（client→host，[_pushDeletionTombstonesLive]）：把本机「从所有设备删除」
  ///    产生的墓碑真的删到对端 host 上。host 自己的 delete 会写它自己的墓碑，于是
  ///    第三台设备下轮照常收到确认提示——链路闭合（书 / 有声书 / 字幕书的 host
  ///    删除此前漏写墓碑，链路在 host 断掉，BUG-2945）。
  /// 2. 消费（host→client）：GET host 墓碑（老 host 404 → null 优雅跳过）→ 与本地在库键
  ///    求交 deleteLocal 候选 → 过基线守卫 → 塞 report，UI 弹逐条确认。
  ///
  /// 此处曾是 GET-only（注释原文「client 自身删除不经此推给 host，各端自行确认删除」），
  /// 后果是勾了「从所有设备删除」对互联对端完全无效——墓碑只留在本地表里没人发布。
  /// 消费语义仍与云 [syncDeletionTombstones] 一致；推送是互联独有（云通道的对应动作是
  /// 往 `__tombstones__` 写标记，两者各记各的基线，见
  /// [SyncRepository.getDeletionTombstonesPushBaselineMs]）。
  Future<void> _syncDeletionTombstonesLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    final int nextBaseline = DateTime.now().millisecondsSinceEpoch;
    // 先推后拉：本机的删除意图先发出去，再看对端有什么要删的。两步共用同一个
    // nextBaseline（预取，防 IO 期间时钟漂移造成窗口空洞）。推送整段自带 try，
    // 失败不挡消费。
    await _pushDeletionTombstonesLive(report, backend, nextBaseline);

    final List<({String mediaType, String itemKey, int deletedAt})>? remote =
        await backend.getRemoteDeletionTombstones();
    if (remote == null) {
      // 老 host 无 /api/tombstones 端点：跳过消费，但记一条「对端版本过旧」——
      // host 上的删除传不过来，用户要看得见（拍板 other-sync-peer-version-errors）。
      await _notePeerGapLive(
        report,
        backend,
        SyncPeerGapDimension.deletionTombstones,
      );
      return;
    }

    final DeletionTombstoneEntries remoteTombstones =
        <String, Map<String, int>>{};
    for (final r in remote) {
      final Map<String, int> byKey = remoteTombstones.putIfAbsent(
        r.mediaType,
        () => <String, int>{},
      );
      final int? prev = byKey[r.itemKey];
      if (prev == null || r.deletedAt > prev) {
        byKey[r.itemKey] = r.deletedAt;
      }
    }

    final SyncRepository repo = SyncRepository(_db);
    final DeletionPresentEntries present = await _collectPresentDeletionKeys();
    // 同一本书两端键不同（互联收下的在线漫画 / 落地键不同的下载书），对端墓碑先换算。
    aliasPeerBookTombstones(
      remoteTombstones,
      present,
      peerToLocalBookKey: await _db.getPeerToLocalBookKeys(),
    );
    // 旧版复核记录仅作迁移下限，新版不再推进这个标量。
    final String reviewDimension = deletionReviewDimension(_scope);
    final Map<String, int> reviewed = await _db.getSyncBaselinesForDimension(
      reviewDimension,
    );
    int baseline = await repo.getDeletionTombstonesBaselineMs(_scope);
    if (baseline > nextBaseline) baseline = nextBaseline;

    final List<DeletionPropagationCandidate> raw = computeDeletionPropagation(
      localTombstones: const <String, Map<String, int>>{},
      remoteTombstones: remoteTombstones,
      localPresent: present,
      remotePresent: const <String, Map<String, int?>>{},
    );
    for (final DeletionPropagationCandidate c in raw) {
      if (c.direction != DeletionPropagationDirection.deleteLocal) continue;
      final int? at = remoteTombstones[c.mediaType]?[c.itemKey];
      if (at == null || at <= baseline) continue;
      final String asset = deletionReviewAsset(c.mediaType, c.itemKey);
      if ((reviewed[asset] ?? 0) >= at) continue;
      report.deletionReviews.add((
        dimension: reviewDimension,
        asset: asset,
        version: at,
      ));
      report.deletionCandidates.add(c);
      report.noteDeletionHighWater(_scope, at);
    }
  }

  /// 把本机未推送的删除墓碑推给对端 host（client→host，「从所有设备删除」的落地端）。
  ///
  /// 墓碑只在用户显式选 [DeleteScope.syncEverywhere] 时才写（各实体删除路径的门控），
  /// 所以走到这里的每一条都是用户明确要求「所有设备都删」的条目——推送不需要再问一次。
  ///
  /// 因果轴用 [SyncRepository.getDeletionTombstonesPushBaselineMs]：只推
  /// `baseline < deletedAt <= nextBaseline` 的墓碑，整批成功才推进基线。**不碰墓碑行上的
  /// `remotePublishedAt`**——那是云通道 `__tombstones__` 的账，互联去标它会让同时配了云
  /// 备份的设备永远跳过这条、只连云的第三台设备再也收不到这次删除。
  ///
  /// 每条墓碑对这台 host 的推送进度记在 [DeletionPushLedger] 里，四个显式状态：
  /// * 未发 → host 支持回执就记「待回包」（带操作 ID 与 host 时钟上限）再发，
  ///   否则记「结果不明」再发；拿到回包记「已确认」。先落状态再发，崩溃或回包
  ///   丢失也留得下这次派发。
  /// * 待回包 → 同一个操作 ID 和上限原样重发，host 按回执去重。
  /// * 结果不明 → 不原样重发（host 无从去重，会误删删后重新入库的同键条目），
  ///   按证据终结（[resolveUnacknowledged]）：host 墓碑里有这条 → 已确认；host
  ///   现在支持回执 → 带回执重发；两样都没有 → 留着不动、**不阻塞**别的删除，经
  ///   [_notePeerGapLive] 记一条「对端版本过旧」，host 升级或墓碑出现后自动了结。
  ///
  /// 没终结的操作（待回包 / 结果不明）每轮都再看一次，不论它的墓碑落在基线窗口
  /// 哪一侧：基线只决定「哪些墓碑是新闻」。
  ///
  /// 两类失败区别对待：
  /// * **异常**（网络 / host 5xx）→ 本轮记错，不推进整批基线。
  /// * **host 不支持**（视频 DELETE 端点 404/405）→ 经 [_notePeerGapLive] 记一条（每轮
  ///   至多一条：对端版本过旧 / 对端不支持，拍板 other-sync-peer-version-errors）但
  ///   **不**阻塞基线。能力缺失不是暂时性故障，为它永久卡住基线会让书 / 有声书的
  ///   删除每轮无谓重推。代价是对端升级前的这条视频删除会漏掉——UI 侧长按删除路径会
  ///   直接提示「对端版本过旧」，同步路径则留在日志里。
  Future<void> _pushDeletionTombstonesLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
    int nextBaseline,
  ) async {
    final SyncRepository repo = SyncRepository(_db);
    int baseline = await repo.getDeletionTombstonesPushBaselineMs();
    // 时钟回拨钳制：基线晚于本轮取的 now 时按 now 算，否则一次回拨会把窗口永久关死。
    if (baseline > nextBaseline) baseline = nextBaseline;

    final List<({SyncDeletionTombstoneRow row, SyncTombstoneKind kind})>
    pushable = <({SyncDeletionTombstoneRow row, SyncTombstoneKind kind})>[
      for (final SyncDeletionTombstoneRow row
          in await _db.getSyncDeletionTombstones())
        // 晚于 nextBaseline 的（本地时钟超前写出的未来戳）留到下轮，否则推进基线
        // 会把它一并盖掉、这条删除就此蒸发。未知 kind = 比本端新的版本写的墓碑，
        // 本端不认识就别猜着删（前向兼容）。
        if (row.deletedAt <= nextBaseline)
          if (SyncTombstoneKind.tryParse(row.mediaType)
              case final SyncTombstoneKind kind
              when _hasInterconnectDeletionChannel(kind))
            (row: row, kind: kind),
    ];
    if (pushable.isEmpty) {
      await repo.setDeletionTombstonesPushBaselineMs(nextBaseline);
      return;
    }

    bool retryable = false;
    // 本轮至多各问一次；只在真有要发 / 要核对的操作时才问。host 钉点与推送账本
    // 也只取一次，但在逐条的 try 里取：取不到时每条照常记错、本轮不推进基线，
    // 消费一侧照做（失败不变成「这一段正常结束」）。
    Future<({InterconnectHostPin target, DeletionPushLedger ledger})>? session;
    Future<int?>? receiptClock;
    Future<Set<(String, String)>?>? hostTombstones;
    for (final (:SyncDeletionTombstoneRow row, :SyncTombstoneKind kind)
        in pushable) {
      final String operationId = DeletionPushLedger.operationIdOf(
        deviceId,
        row,
      );
      try {
        final (:InterconnectHostPin target, :DeletionPushLedger ledger) =
            await (session ??= _openDeletionPush(backend));
        if (row.deletedAt <= baseline && !ledger.isOpen(operationId)) continue;
        DeletionPushState state = ledger.stateOf(operationId);
        if (state is DeletionPushConfirmed) continue;
        final int? clock = await (receiptClock ??= backend.deletionReceiptClock(
          target,
        ));
        // 待回包的操作遇上不发回执的 host（降级 / 换了实现）：那个操作 ID 没人去重，
        // 与「结果不明」是同一件事，走同一条终结路径。
        if (state is DeletionPushPending && clock == null) {
          state = const DeletionPushUnacknowledged();
          await ledger.mark(operationId, state, deletedAt: row.deletedAt);
        }
        if (state is DeletionPushUnacknowledged) {
          final Set<(String, String)>? onHost = await (hostTombstones ??=
              _hostDeletionTombstoneKeys(backend));
          switch (resolveUnacknowledged(
            hostHasTombstone:
                onHost?.contains((row.mediaType, row.itemKey)) ?? false,
            hostIssuesReceipts: clock != null,
          )) {
            case UnacknowledgedDeletionStep.confirm:
              await ledger.mark(
                operationId,
                const DeletionPushConfirmed(),
                deletedAt: row.deletedAt,
              );
              continue;
            case UnacknowledgedDeletionStep.park:
              await _notePeerGapLive(
                report,
                backend,
                SyncPeerGapDimension.deletionReceipts,
              );
              continue;
            case UnacknowledgedDeletionStep.resendWithReceipt:
              state = const DeletionPushUnsent();
          }
        }
        final PeerDeleteOperation? operation = switch (state) {
          DeletionPushPending(:final int hostCutoff) => PeerDeleteOperation(
            operationId,
            hostCutoff,
          ),
          _ => clock == null ? null : PeerDeleteOperation(operationId, clock),
        };
        if (state is! DeletionPushPending) {
          await ledger.mark(
            operationId,
            operation == null
                ? const DeletionPushUnacknowledged()
                : DeletionPushPending(operation.cutoff),
            deletedAt: row.deletedAt,
          );
        }
        final bool supported = await backend.dispatchPeerDeletion(
          target,
          operation,
          () => _pushOneDeletionLive(backend, kind, row.itemKey),
        );
        await ledger.mark(
          operationId,
          const DeletionPushConfirmed(),
          deletedAt: row.deletedAt,
        );
        // 只有视频会报「不支持」（[_pushOneDeletionLive]）。
        if (!supported) {
          await _notePeerGapLive(
            report,
            backend,
            SyncPeerGapDimension.videoDeletion,
          );
        }
      } catch (e) {
        retryable = true;
        _noteDimensionError(
          report,
          'deletion push ${row.mediaType}/${row.itemKey}',
          e,
        );
      }
    }
    if (!retryable) {
      await repo.setDeletionTombstonesPushBaselineMs(nextBaseline);
    }
  }

  /// 这一轮删除推送的对象（host 钉点）与它的推送账本。
  Future<({InterconnectHostPin target, DeletionPushLedger ledger})>
  _openDeletionPush(InterconnectSyncBackend backend) async {
    final InterconnectHostPin target = (await backend.liveHostScope()).pin;
    return (
      target: target,
      ledger: await DeletionPushLedger.load(_db, target.tag),
    );
  }

  /// host 此刻的删除墓碑键 `(mediaType, itemKey)`；host 没有墓碑端点 → null。
  /// 只用来核对「结果不明」的删除推送：host 重新入库一条时会清掉它自己的墓碑，
  /// 所以墓碑在 = 这条现在就是删除状态，不必比两台设备的时钟。
  Future<Set<(String, String)>?> _hostDeletionTombstoneKeys(
    InterconnectSyncBackend backend,
  ) async {
    final List<({String mediaType, String itemKey, int deletedAt})>? remote =
        await backend.getRemoteDeletionTombstones();
    if (remote == null) return null;
    return <(String, String)>{for (final r in remote) (r.mediaType, r.itemKey)};
  }

  /// 该 kind 在互联 live 通道上有没有删除端点。
  ///
  /// 收藏词 / 收藏句没有：它们经聚合快照通道同步，而 `applyAggregateBody` 按设计
  /// 只做 MAX / 并集（删除不跨端传播）。这里如实跳过——不假装推过（那会静默丢删除），
  /// 也不算作失败（那会为一件永远做不成的事永久卡住基线）。
  static bool _hasInterconnectDeletionChannel(SyncTombstoneKind kind) {
    switch (kind) {
      case SyncTombstoneKind.book:
      case SyncTombstoneKind.audiobook:
      case SyncTombstoneKind.srtbook:
      case SyncTombstoneKind.localaudio:
      case SyncTombstoneKind.video:
        return true;
      case SyncTombstoneKind.favoriteword:
      case SyncTombstoneKind.favoritesentence:
      // v128 浏览器历史 / 书签同理：只经聚合快照传播。
      case SyncTombstoneKind.webhistory:
      case SyncTombstoneKind.webbookmark:
      // 音乐曲库（v130）还没有互联删除端点：曲库目录是本机重扫出来的，P0 不跨端传播删除。
      case SyncTombstoneKind.music:
        return false;
    }
  }

  /// 按 kind 分派到对应的 host 删除端点。返回 host 是否支持该删除（false = 对端版本
  /// 过旧，端点 404/405）；其余失败照常抛给调用方计入 retryable。
  ///
  /// 纯字幕书（srtbook）与有声书共用 `DELETE /api/library/audiobooks/<identity>`：host
  /// 端 identity 解析同时查 `Audiobooks(bookKey)` 与 `SrtBooks(uid)`，两种键都能命中。
  Future<bool> _pushOneDeletionLive(
    InterconnectSyncBackend backend,
    SyncTombstoneKind kind,
    String itemKey,
  ) async {
    switch (kind) {
      case SyncTombstoneKind.book:
        await backend.deleteRemoteBook(itemKey);
        return true;
      case SyncTombstoneKind.audiobook:
      case SyncTombstoneKind.srtbook:
        await backend.deleteRemoteAudiobook(itemKey);
        return true;
      case SyncTombstoneKind.localaudio:
        // 只推内容身份键（HBK-AUDIT-022）。升级前按显示名写下的旧墓碑不推：对端
        // 只能按名删，同名的可能是另一份库；新 host 也不认按名删除。
        if (isLocalAudioContentId(itemKey)) {
          await backend.deleteRemoteLocalAudio(itemKey);
        }
        return true;
      case SyncTombstoneKind.video:
        // 唯一会如实报「不支持」的一条：视频删除端点是本次新增的，旧 host 没有。
        return backend.deleteRemoteVideo(itemKey);
      case SyncTombstoneKind.favoriteword:
      case SyncTombstoneKind.favoritesentence:
      case SyncTombstoneKind.webhistory:
      case SyncTombstoneKind.webbookmark:
      case SyncTombstoneKind.music:
        // [_hasInterconnectDeletionChannel] 已挡在前面，走不到这里。
        return true;
    }
  }
}
