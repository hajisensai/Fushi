import 'package:fushi_engine/sync/collection_book_identity_index.dart';
import 'package:fushi_engine/media/collections/book_series_grouper.dart'
    show BookSeriesOrder;
import 'package:fushi_engine/media/video/download/downloaded_collection_order.dart';
import 'package:fushi_engine/media/collections/library_organize/organize_convergence.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_settled_tombstones.dart';
import 'package:drift/drift.dart' show ResultSetImplementation, Value;
import 'package:fushi_core/fushi_core.dart';

/// 合集同步引擎（多端库联合视图 §2.3 任务4）。
///
/// 纯函数核心：输入本地合集全量快照 + 远端清单（都是 [CollectionManifest]），
/// 输出合并后清单 + 本地变更集。IO（清单读写、DB 落盘）由调用方注入——云后端走
/// SyncOrchestrator 的 `__collections__/collections.json` 读-合并-写；互联 host
/// API（任务5/6）就绪后走同一引擎，仅通道不同。
///
/// 合并语义（spec §2.3，全部已拍板）：
/// - 合集按 (name, collectionType) 自然键对齐（复用备份合并的成熟语义）；
/// - 成员**并集 + 移出墓碑**：墓碑 removedAt 晚于本端最后同步基线
///   (lastSyncedAtMs) ⇒「新闻」⇒ 成员删除生效；早于基线 ⇒ 本端早已见过并
///   裁决过该墓碑，此刻成员仍在 ⇒ 是之后的**重新加入**，成员胜、墓碑清除。
///   基线是本端与共享清单的因果分界（「参照 git」模型里的共同祖先时刻）：没有
///   per-成员 addedAt 列，靠它区分「未见过的移出」与「移出后的重加」。基线判不准
///   本机自己刚发布 / 刚收下的那几条（对端的发布戳晚于基线），由 `settled` 点名补上
///   （BUG-6443，见 `collection_settled_tombstones.dart`）。
/// - **手动序整合集 LWW**：orderUpdatedAt 新者整表覆盖成员 sortIndex；平手取
///   远端（共享清单）序——两端从未手动排序(=0)时也能收敛到同一顺序，而不是各
///   持己序永久 ping-pong。不做逐成员位置合并（两个排列不存在有意义的合并）。
///   例外（BUG-2941）：[CollectionManifestEntry.episodeOrdered]（下载管理的合集）且
///   两端都为 0 时，视频成员按成员键里的季/集重排——远端序只是另一端的下载到达
///   顺序，不是任何人的意图；重排只依赖 wire 成员键，各端结果逐字节相同。
///   书系列合集同理（BUG-3657）：两端都为 0 时远端序也不是意图，调用方注入的
///   [CollectionRuleOrder]（本机书名 → 卷号，见 [loadBookSeriesRuleOrder]）给合并
///   结果定规则序。书的 wire 成员键不带书名，只能由持有书架的一端解；本机解不了
///   （有本机没有的书 / 混了外传）就保持 LWW 结果。
/// - **成员 pinned**（v159，AI 库管家设计稿 §7）：「用户亲手放进来、AI 不再移出」
///   随成员条目走，合并取或（单调只升不降），缺字段按 false；成员被移出后跟着成员
///   一起消失，用户再加回来重新置位。
/// - **作品默认内容语言**（v189，[CollectionManifestEntry.contentLanguage]）：值与戳整份
///   LWW，新者胜（[_newerContentLanguage]）；只动合集这一层，单集自己的语言不参与同步。
/// - **合集删除墓碑**（deletedAt，清单 entry 级）防复活；与成员墓碑同一基线
///   规则：晚于基线 ⇒ 删除生效；早于基线且对端活着 ⇒ 对端重建了，合集复活。
class CollectionSyncEngine {
  CollectionSyncEngine._(); // 纯静态引擎，禁实例化。

  /// 合并本地快照与远端清单。[lastSyncedAtMs] 是本端上次**成功**合集同步的毫秒
  /// 戳（0 = 从未同步过：一切墓碑都是新闻，移出/删除全部生效——首次同步语义）。
  ///
  /// [nowMs] 是「发布时刻」——本端首次把一条远端清单里尚无的墓碑/删除写进合并结果时
  /// 给它盖上 publishedAt=now（缺省取当前墙钟）。[localIsPeer] 为 true 时把 [local] 侧
  /// 也当**对端已发布**清单裁决（用 publishedAt 而非 removedAt），供 [combinePeers] 折叠
  /// 多份 per-device 清单；缺省 false（[local] 是本端未发布快照，用 removedAt 本端裁决）。
  /// [stampPublish] 为 false 时不盖 publishedAt（折叠对端清单时保真，不冒充本端发布）。
  /// [ruleOrder] 给无人手动排序（orderUpdatedAt == 0）的活合集定规则序（见类注释）；
  /// 三个同步入口（云 / 互联 live / host POST）都必须传同一个
  /// [loadBookSeriesRuleOrder]，否则本地归组自愈出的卷序会被平手取远端冲回旧序。
  /// [settled] 是本机在这条通道上已裁决过的墓碑（[settledAfterMerge]）：远端同一条墓碑
  /// 不论发布戳多新都按旧闻处理。
  static CollectionSyncOutcome merge({
    required CollectionManifest local,
    required CollectionManifest remote,
    required int lastSyncedAtMs,
    int? nowMs,
    bool localIsPeer = false,
    bool stampPublish = true,
    CollectionRuleOrder? ruleOrder,
    Set<CollectionTombstoneId> settled = const <CollectionTombstoneId>{},
  }) => _merge(
    local: local,
    remote: remote,
    lastSyncedAtMs: lastSyncedAtMs,
    nowMs: nowMs,
    localIsPeer: localIsPeer,
    stampPublish: stampPublish,
    ruleOrder: ruleOrder,
    settled: settled,
    remoteWinsOrderTie: true,
  );

  /// 合并结果 [merged] 落库之后，本机要记住的已裁决墓碑（下一轮 [merge] 的 `settled`）。
  /// 只留时间戳判不准的：远端还没有的（对端收到才盖戳，必晚于本轮基线），和远端的发布戳
  /// 晚于 [lastSyncedAtMs] 的。基线追上发布戳、或远端不再有它之后自动出账，不随历史增长。
  ///
  /// [settled] 是合并前的账：加回后的推送可能失败，远端仍挂着那条墓碑时要继续记着。
  static Set<CollectionTombstoneId> settledAfterMerge({
    required CollectionManifest merged,
    required CollectionManifest remote,
    required int lastSyncedAtMs,
    required Set<CollectionTombstoneId> settled,
  }) {
    final Map<CollectionTombstoneId, int?> remoteTombs = _tombstonesOf(remote);
    bool looksNew(CollectionTombstoneId t) =>
        (remoteTombs[t] ?? t.removedAt) > lastSyncedAtMs;
    return <CollectionTombstoneId>{
      for (final CollectionTombstoneId t in _tombstonesOf(merged).keys)
        if (!remoteTombs.containsKey(t) || looksNew(t)) t,
      for (final CollectionTombstoneId t in settled)
        if (remoteTombs.containsKey(t) && looksNew(t)) t,
    };
  }

  /// 清单里全部墓碑（成员移出 + 合集删除）→ 发布戳。
  static Map<CollectionTombstoneId, int?> _tombstonesOf(
    CollectionManifest m,
  ) => <CollectionTombstoneId, int?>{
    for (final CollectionManifestEntry e in m.collections)
      if (e.deletedAt case final int deletedAt)
        _deletionId(e.name, e.collectionType, deletedAt): e.deletedPublishedAt
      else
        for (final CollectionMemberTombstone t in e.memberTombstones)
          (
            name: e.name,
            collectionType: e.collectionType,
            mediaType: t.mediaType,
            entryKey: t.entryKey,
            removedAt: t.removedAt,
          ): t.publishedAt,
  };

  static CollectionTombstoneId _deletionId(
    String name,
    String collectionType,
    int deletedAt,
  ) => (
    name: name,
    collectionType: collectionType,
    mediaType: FushiDatabase.collectionTombstoneSentinel,
    entryKey: FushiDatabase.collectionTombstoneSentinel,
    removedAt: deletedAt,
  );

  /// 没有共同基线的「只并集」合并（备份合并导入用，架构重构 B7）：把 [remote]（另一份
  /// 库物化出的清单）并进本机快照 [local]，**只增不删**。
  ///
  /// 与 [merge] 是同一个内核，只差三处显式参数，都由「备份没有共同祖先」推出：
  /// - **对侧的墓碑 / 删除一律不认**：备份成员行不带加入时刻，本机此刻在的成员可能是
  ///   备份那次移出之后又加回来的，没有基线就分不清「没见过的移出」与「移出后的重加」，
  ///   认了就会把本机现有成员当成删除（审计「方案风险 ②」）。对侧清单剥掉成员墓碑与死
  ///   条目再并。
  /// - **本机的墓碑 / 删除照常生效**（基线 = 0，本端墓碑一律是新闻）：备份不复活本机
  ///   已移出的成员、已删的合集。
  /// - **对侧的手动序**：[adoptRemoteOrder] 为 true 时与 [merge] 同一个整合集 LWW——对侧
  ///   序戳**严格新于**本机（[compareSyncStamps]，毒戳按 0）才整表采纳对侧顺序，平手保留
  ///   本机（单向导入不需要收敛，不像 [merge] 平手取远端）。为 false 时对侧序戳当 0、一律
  ///   不采纳（只补缺：不改本机任何既有合集的顺序）。拍板台 `design-b7-backup-collection-order`
  ///   （2026-12-02 已拍板：备份严格更新时采纳，平手保留本机）。
  ///
  /// 对侧「用户建的空合集」（[CollectionManifestEntry.createdEmptyAt]，BUG-5715）照常并入：
  /// 本机没有、也没有比它新的移出知识时建出空合集。
  ///
  /// 变更集里不会有删除（死条目 / 移空的活壳都滤掉）：只并集的导入不解散本机任何合集。
  /// [nowMs] 是跨设备时间戳纪律的「现在」（同 [merge]）。
  static CollectionSyncOutcome mergeUnionOnly({
    required CollectionManifest local,
    required CollectionManifest remote,
    required bool adoptRemoteOrder,
    CollectionRuleOrder? ruleOrder,
    int? nowMs,
  }) {
    final CollectionManifest unionOnly = CollectionManifest(
      collections: <CollectionManifestEntry>[
        for (final CollectionManifestEntry e in remote.collections)
          if (e.deletedAt == null)
            e.copyWith(
              orderUpdatedAt: adoptRemoteOrder ? e.orderUpdatedAt : 0,
              memberTombstones: const <CollectionMemberTombstone>[],
            ),
      ],
    );
    final CollectionSyncOutcome outcome = _merge(
      local: local,
      remote: unionOnly,
      lastSyncedAtMs: 0,
      nowMs: nowMs,
      stampPublish: false,
      ruleOrder: ruleOrder,
      remoteWinsOrderTie: false,
    );
    return CollectionSyncOutcome(
      merged: outcome.merged,
      changes: CollectionLocalChanges(<CollectionManifestEntry>[
        for (final CollectionManifestEntry e in outcome.changes.entries)
          if (e.deletedAt == null &&
              (e.members.isNotEmpty || e.createdEmptyAt != null))
            e,
      ]),
    );
  }

  static CollectionSyncOutcome _merge({
    required CollectionManifest local,
    required CollectionManifest remote,
    required int lastSyncedAtMs,
    required bool remoteWinsOrderTie,
    int? nowMs,
    bool localIsPeer = false,
    bool stampPublish = true,
    CollectionRuleOrder? ruleOrder,
    Set<CollectionTombstoneId> settled = const <CollectionTombstoneId>{},
  }) {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    // 本端侧（未发布快照）的发布戳一律不读：本地 DB 的 publishedAt 是「进入本库的时刻」，
    // 只服务本机作互联 host 时的清单输出（见 [loadLocalCollectionManifest]），与本端此刻
    // 要发布到的这条通道无关。读了会让它冒充本通道的首发戳（不再盖 now），或在两侧都无
    // 成员时以 min 压低远端已定的戳 → 合并结果与远端字节不等、每轮回写。本端侧裁决只用
    // removedAt/deletedAt，这里剥掉后与 DB 存不存该列无关、行为不变。
    final Map<String, _NormalizedEntry> lSide = _normalize(
      local,
      keepPublished: localIsPeer,
    );
    final Map<String, _NormalizedEntry> rSide = _normalize(remote);
    final Set<String> allKeys = <String>{...lSide.keys, ...rSide.keys};
    // 自然键排序遍历：合并结果与遍历顺序无关，但排序让输出/调试稳定。
    final List<String> orderedKeys = allKeys.toList()..sort();

    final List<CollectionManifestEntry> mergedEntries =
        <CollectionManifestEntry>[];
    final List<CollectionManifestEntry> toReconcile =
        <CollectionManifestEntry>[];

    for (final String key in orderedKeys) {
      final _NormalizedEntry? l = lSide[key];
      final _NormalizedEntry? r = rSide[key];
      CollectionManifestEntry? merged = _mergeOne(
        l,
        r,
        lastSyncedAtMs: lastSyncedAtMs,
        nowMs: now,
        lPeer: localIsPeer,
        remoteWinsOrderTie: remoteWinsOrderTie,
        settled: settled,
      );
      if (merged == null) continue; // 双方都无知识（不可达）或全空壳被剪枝。
      merged = _withEpisodeOrder(merged);
      if (ruleOrder != null) merged = _withRuleOrder(merged, ruleOrder);
      // 首次发布盖时戳：只给**远端清单还没有**的墓碑/删除（本端带进共享清单的新知识）
      // 标记 now，供对端用「基线 vs publishedAt」判新旧（§2.3 因果修复）。远端已有的
      // 知识不是本端首次发布，publishedAt 照远端原样（含 null）。
      if (stampPublish) merged = _stampEntry(merged, now, remote: r);
      mergedEntries.add(merged);
      if (!_localMatches(l, merged)) toReconcile.add(merged);
    }

    return CollectionSyncOutcome(
      merged: CollectionManifest(collections: mergedEntries),
      changes: CollectionLocalChanges(toReconcile),
    );
  }

  /// 折叠多份**对端已发布**清单（per-device `collections-<id>.json` + 旧单文件）成
  /// 一份「远端并集」，供编排器再与本端快照 [merge]。
  ///
  /// finding 1 因果修复：折叠里**不**用本端基线裁决墓碑——基线每轮推进，一条本端上轮
  /// 刚发布（publishedAt==上轮基线）的墓碑到了下轮会 `publishedAt > 基线` 判 false → 判
  /// 旧闻 → 陈旧对端文件里的活成员「重加胜」→ 已移出/删除/改名的成员在全网复活。改用
  /// **文件级 [CollectionManifest.lastWrittenAt]**：一个活成员仅当其所在文件的 lastWrittenAt
  /// **晚于**该成员墓碑的 publishedAt 才算「看过墓碑后的有意重加」，否则墓碑默认获胜。
  /// 旧文件/旧单文件缺 lastWrittenAt（=0）的活成员恒陈旧，永远输给任何已发布墓碑。
  ///
  /// 折叠对折叠顺序不变（每项聚合都用 max/min，与顺序无关），不盖新 publishedAt（保真
  /// 对端发布戳）。合集级删除同理：某文件在删除发布戳之后（lastWrittenAt > deletePublishedAt）
  /// 仍把合集列为活的 ⇒ 重建胜；否则删除胜。
  ///
  /// 手动序的「最新」按 [compareSyncStamps]（毒戳按 0，与 [merge] 同一口径）；[nowMs]
  /// 缺省取当前时刻。
  static CollectionManifest combinePeers(
    List<CollectionManifest> peers, {
    int? nowMs,
  }) {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final Map<String, _FoldGroup> groups = <String, _FoldGroup>{};
    for (final CollectionManifest peer in peers) {
      final int fileTime = peer.lastWrittenAt;
      final Map<String, _NormalizedEntry> norm = _normalize(peer);
      for (final MapEntry<String, _NormalizedEntry> e in norm.entries) {
        (groups[e.key] ??= _FoldGroup(
          e.value.name,
          e.value.collectionType,
          now,
        )).observe(e.value, fileTime);
      }
    }
    final List<CollectionManifestEntry> out = <CollectionManifestEntry>[];
    for (final _FoldGroup g in groups.values) {
      final CollectionManifestEntry? entry = g.resolve();
      if (entry != null) out.add(entry);
    }
    return CollectionManifest(collections: out);
  }

  /// 给合并结果条目里**本端首次发布**的墓碑/删除盖上 [nowMs]。
  ///
  /// 「首次发布」= publishedAt 尚空 **且** [remote]（同键的远端清单条目）还不含这条
  /// 知识。远端已有该合集删除 / 该成员墓碑时，它早已在共享清单里、本端不是发布者，
  /// publishedAt 照远端原样保留（远端是 null 就保持 null，对端裁决回退
  /// removedAt/deletedAt）。
  ///
  /// 不能给「远端已有但 publishedAt 为 null」的知识盖戳：互联 host 的 NULL 是「host
  /// 用户亲手移出 / 升级前存量行」（v125 起 host 只给经同步进库的新知识存戳，见
  /// [applyCollectionLocalChanges]），GET 照实回 null；本端若每轮都盖 now，合并结果就
  /// 永远与 host 清单字节不等 ⇒ 稳态每轮整份 POST。这个戳对 host 也没有信息量：host
  /// 本地已有该墓碑/删除，按本端侧 removedAt/deletedAt 裁决，用不到 incoming 的
  /// publishedAt。云通道的远端是对端文件折叠，受影响的只有旧版写出的无戳知识——给它
  /// 伪造「now 才发布」反而会让对端把旧闻当新闻。
  ///
  /// publishedAt 已有值（来自对端清单）的原样保留——发布时刻一经确定绝不刷新，
  /// 否则每轮都重盖会破坏「字节相等 ⇒ 跳过回写」的幂等。
  static CollectionManifestEntry _stampEntry(
    CollectionManifestEntry e,
    int nowMs, {
    required _NormalizedEntry? remote,
  }) {
    final Map<String, _Tomb> remoteTombs =
        remote?.tombstones ?? const <String, _Tomb>{};
    bool stampTomb(CollectionMemberTombstone t) =>
        t.publishedAt == null &&
        !remoteTombs.containsKey(_memberKey(t.mediaType, t.entryKey));
    final bool deadNeedsStamp =
        e.deletedAt != null &&
        e.deletedPublishedAt == null &&
        remote?.deletedAt == null;
    bool tombNeedsStamp = false;
    for (final CollectionMemberTombstone t in e.memberTombstones) {
      if (stampTomb(t)) {
        tombNeedsStamp = true;
        break;
      }
    }
    if (!deadNeedsStamp && !tombNeedsStamp) return e;
    return e.copyWith(
      deletedPublishedAt: deadNeedsStamp ? nowMs : e.deletedPublishedAt,
      memberTombstones: <CollectionMemberTombstone>[
        for (final CollectionMemberTombstone t in e.memberTombstones)
          stampTomb(t)
              ? CollectionMemberTombstone(
                  mediaType: t.mediaType,
                  entryKey: t.entryKey,
                  removedAt: t.removedAt,
                  publishedAt: nowMs,
                )
              : t,
      ],
    );
  }

  /// 合并单个自然键。返回 null = 该键在合并后不携带任何知识（剪枝）。
  /// [lPeer]/[rPeer] 分别标记 l/r 侧是否为「对端已发布」清单：对端侧用 publishedAt
  /// 判新旧（回退 removedAt 兼容旧清单），本端侧用 removedAt（与本端基线同一时钟轴）。
  static CollectionManifestEntry? _mergeOne(
    _NormalizedEntry? l,
    _NormalizedEntry? r, {
    required int lastSyncedAtMs,
    required int nowMs,
    bool lPeer = false,
    bool rPeer = true,
    bool remoteWinsOrderTie = true,
    Set<CollectionTombstoneId> settled = const <CollectionTombstoneId>{},
  }) {
    // 单侧知识：原样并入（对侧从未见过该合集/墓碑）。
    if (l == null && r == null) return null;
    if (l == null) return _prune(r!.toEntry(), nowMs: nowMs);
    if (r == null) return _prune(l.toEntry(), nowMs: nowMs);

    final int? lDead = l.deletedAt;
    final int? rDead = r.deletedAt;

    // ── 合集级死活裁决 ─────────────────────────────────────────────
    if (lDead != null && rDead != null) {
      // 双死：取新 deletedAt（知识合并），publishedAt 取较早的真·首发戳。
      final int deadAt = lDead >= rDead ? lDead : rDead;
      return _deadEntry(
        l,
        deadAt,
        _minPublished(l.deletedPublishedAt, r.deletedPublishedAt),
        organizeKey: _minKey(l.organizeKey, r.organizeKey),
        organizeMerged: l.organizeMerged && r.organizeMerged,
        // v186：较新的那次删除说了算；平手取或（旧客户端转发丢字段、deletedAt 原样）。
        autoPruned: lDead == rDead
            ? l.autoPruned || r.autoPruned
            : (lDead > rDead ? l.autoPruned : r.autoPruned),
      );
    }
    if (rDead != null) {
      // v124：对侧是整理器把它「并掉」、本端用户已经接手了它 ⇒ 用户胜（两端同时发生：
      // 用户在这边改它，那边的整理器还按旧状态把它当整理器合集并掉了）。用户的合集
      // 永不当败方（AI 整理库 spec §8）。
      if (r.organizeMerged && _isUserOwned(l)) {
        return _prune(l.toEntry(), nowMs: nowMs);
      }
      // v186（BUG-5601）：对侧是存量清理删的、本端有成员被钉住（用户认领过）⇒ 活胜。
      // 清理只按「本机没人动过」判，看不到别的设备上的「加入媒体库」/ 下载。
      if (r.autoPruned && _hasPinnedMember(l)) {
        return _prune(l.toEntry(), nowMs: nowMs);
      }
      // 本端活 / 对侧死：删除是新闻 ⇒ 生效；旧闻且本端活着 ⇒ 本端重建 ⇒ 活胜。
      return !settled.contains(_deletionId(r.name, r.collectionType, rDead)) &&
              _deleteIsNews(
                rDead,
                r.deletedPublishedAt,
                peer: rPeer,
                baseline: lastSyncedAtMs,
              )
          ? _deadEntry(
              l,
              rDead,
              r.deletedPublishedAt,
              organizeKey: r.organizeKey ?? l.organizeKey,
              organizeMerged: r.organizeMerged,
              autoPruned: r.autoPruned,
            )
          : _prune(l.toEntry(), nowMs: nowMs);
    }
    if (lDead != null) {
      if (l.organizeMerged && _isUserOwned(r)) {
        return _prune(r.toEntry(), nowMs: nowMs);
      }
      if (l.autoPruned && _hasPinnedMember(r)) {
        return _prune(r.toEntry(), nowMs: nowMs);
      }
      // 本端死 / 对侧活：本端删除未发布(新闻) ⇒ 死胜；已发布过 ⇒ 对侧重建 ⇒ 活胜。
      return _deleteIsNews(
            lDead,
            l.deletedPublishedAt,
            peer: lPeer,
            baseline: lastSyncedAtMs,
          )
          ? _deadEntry(
              l,
              lDead,
              l.deletedPublishedAt,
              organizeKey: l.organizeKey ?? r.organizeKey,
              organizeMerged: l.organizeMerged,
              autoPruned: l.autoPruned,
            )
          : _prune(r.toEntry(), nowMs: nowMs);
    }

    // ── 双活：成员并集 + 墓碑裁决 + 手动序整合集 LWW ────────────────
    final Set<String> memberKeys = <String>{
      ...l.membersByKey.keys,
      ...r.membersByKey.keys,
      ...l.tombstones.keys,
      ...r.tombstones.keys,
    };
    final Set<String> aliveMembers = <String>{};
    final Map<String, _Tomb> mergedTombstones = <String, _Tomb>{};
    for (final String mk in memberKeys) {
      final bool lm = l.membersByKey.containsKey(mk);
      final bool rm = r.membersByKey.containsKey(mk);
      final _Tomb? lt = l.tombstones[mk];
      final _Tomb? rt = r.tombstones[mk];
      if (lm && rm) {
        aliveMembers.add(mk);
      } else if (lm) {
        // 本端有成员，对侧没有：无墓碑 = 纯本端独有 ⇒ 并集保留；有墓碑按对侧模式裁决。
        if (rt == null ||
            settled.contains((
              name: r.name,
              collectionType: r.collectionType,
              mediaType: _memberMediaType(mk),
              entryKey: _memberEntryKey(mk),
              removedAt: rt.removedAt,
            )) ||
            !_tombIsNews(rt, peer: rPeer, baseline: lastSyncedAtMs)) {
          aliveMembers.add(mk); // 旧闻墓碑 + 成员仍在 ⇒ 重加胜，墓碑清除。
        } else {
          mergedTombstones[mk] = rt;
        }
      } else if (rm) {
        // 对侧有成员，本端没有：对称——本端墓碑未发布(新闻)则移出胜，否则重加胜。
        if (lt == null ||
            !_tombIsNews(lt, peer: lPeer, baseline: lastSyncedAtMs)) {
          aliveMembers.add(mk);
        } else {
          mergedTombstones[mk] = lt;
        }
      } else {
        // 两侧都无成员：墓碑纯知识合并（removedAt 取新、publishedAt 取较早真·首发）。
        mergedTombstones[mk] = _mergeTomb(lt, rt);
      }
    }

    // 手动序整合集 LWW：新者的整表顺序为准；平手取远端（共享态）保证收敛。单向导入
    // （[mergeUnionOnly]）不需要收敛，平手保留本机。「新」按 [compareSyncStamps]（毒戳
    // 按 0，BUG-3367）：时钟走快的设备排过的序不会把合集的顺序永远钉死；合并结果的序戳
    // 截到 [capFutureSyncStamp]（单值 LWW 的落地口径），毒戳不随结果扩散。
    final int orderCmp = compareSyncStamps(
      l.orderUpdatedAt,
      r.orderUpdatedAt,
      nowMs: nowMs,
    );
    final bool localOrderWins = remoteWinsOrderTie
        ? orderCmp > 0
        : orderCmp >= 0;
    final _NormalizedEntry winner = localOrderWins ? l : r;
    final _NormalizedEntry loser = localOrderWins ? r : l;
    final List<String> orderedAlive = <String>[
      for (final String mk in winner.memberOrder)
        if (aliveMembers.contains(mk)) mk,
      for (final String mk in loser.memberOrder)
        if (aliveMembers.contains(mk) && !winner.membersByKey.containsKey(mk))
          mk,
    ];

    final int mergedOrderUpdatedAt = capFutureSyncStamp(
      orderCmp >= 0 ? l.orderUpdatedAt : r.orderUpdatedAt,
      nowMs: nowMs,
    );
    final ({String? key, Set<String> aliases}) identity = mergeOrganizeIdentity(
      keyA: l.organizeKey,
      aliasesA: l.organizeAliases,
      keyB: r.organizeKey,
      aliasesB: r.organizeAliases,
    );
    final _ContentLanguage contentLanguage = _newerContentLanguage(
      l.contentLanguage,
      r.contentLanguage,
      nowMs: nowMs,
    );
    return _prune(
      CollectionManifestEntry(
        name: l.name,
        collectionType: l.collectionType,
        orderUpdatedAt: mergedOrderUpdatedAt,
        // v159 pinned 取或（单调，只升不降）：任一侧说了就是。
        members: _reindexed(orderedAlive, <String>{
          for (final String mk in orderedAlive)
            if ((l.membersByKey[mk]?.pinned ?? false) ||
                (r.membersByKey[mk]?.pinned ?? false))
              mk,
        }),
        memberTombstones: <CollectionMemberTombstone>[
          for (final MapEntry<String, _Tomb> e in mergedTombstones.entries)
            CollectionMemberTombstone(
              mediaType: _memberMediaType(e.key),
              entryKey: _memberEntryKey(e.key),
              removedAt: e.value.removedAt,
              publishedAt: e.value.publishedAt,
            ),
        ],
        // 双活标签并集（只增不删；确定性排序供 canonicalJson 幂等）。
        tagNames: <String>{...l.tagNames, ...r.tagNames}.toList()..sort(),
        episodeOrdered: l.episodeOrdered || r.episodeOrdered,
        // v124（AI 整理库 spec §8）：来源按秩取大、分组键取规范键、别名并集——三者
        // 都是交换 / 结合 / 幂等的，两端以任意顺序合并都落到同一结果。
        origin: mergeWireOrigin(l.origin, r.origin),
        organizeKey: identity.key,
        organizeAliases: identity.aliases.toList()..sort(),
        // BUG-5715：两侧「空合集」标记取新；留不留由 [_prune] 对照移出墓碑裁决。
        createdEmptyAt: newerSyncStamp(
          l.createdEmptyAt,
          r.createdEmptyAt,
          nowMs: nowMs,
        ),
        contentLanguage: contentLanguage.language,
        contentLanguageUpdatedAt: contentLanguage.updatedAt,
      ),
      nowMs: nowMs,
    );
  }

  /// 两份作品级内容语言取新的那份（[compareSyncStamps]，毒戳按 0）；戳相同时按值定序
  /// （有值胜过没有、再按字典序），与参数顺序无关。落地的戳截到 [capFutureSyncStamp]。
  static _ContentLanguage _newerContentLanguage(
    _ContentLanguage a,
    _ContentLanguage b, {
    required int nowMs,
  }) {
    int cmp = compareSyncStamps(a.updatedAt, b.updatedAt, nowMs: nowMs);
    if (cmp == 0) cmp = (a.language ?? '').compareTo(b.language ?? '');
    final _ContentLanguage winner = cmp >= 0 ? a : b;
    return (
      language: winner.language,
      updatedAt: capFutureSyncStamp(winner.updatedAt, nowMs: nowMs),
    );
  }

  /// 集号序合集（[CollectionManifestEntry.episodeOrdered]）在无人手动排序时，
  /// 视频成员按集号重排（BUG-2941）。有人手动排过（orderUpdatedAt > 0）的照旧
  /// LWW，其它合集原样返回。
  static CollectionManifestEntry _withEpisodeOrder(CollectionManifestEntry e) {
    if (!e.episodeOrdered || e.orderUpdatedAt != 0 || e.deletedAt != null) {
      return e;
    }
    final List<CollectionManifestMember> current =
        List<CollectionManifestMember>.of(e.members)..sort(
          (CollectionManifestMember a, CollectionManifestMember b) =>
              a.sortIndex.compareTo(b.sortIndex),
        );
    final List<CollectionMemberKey> ordered =
        orderDownloadedCollectionMembers(<CollectionMemberKey>[
          for (final CollectionManifestMember m in current)
            (mediaType: m.mediaType, entryKey: m.entryKey),
        ]);
    return e.copyWith(
      members: _reindexed(<String>[
        for (final CollectionMemberKey m in ordered)
          _memberKey(m.mediaType, m.entryKey),
      ], _pinnedKeys(e.members)),
    );
  }

  /// 无人手动排序的活合集按 [ruleOrder] 重排（BUG-3657 书系列卷序）。规则序只换
  /// 成员先后：返回的不是同一组成员是调用方的契约错误，直接抛，不静默吞掉。
  static CollectionManifestEntry _withRuleOrder(
    CollectionManifestEntry e,
    CollectionRuleOrder ruleOrder,
  ) {
    if (e.orderUpdatedAt != 0 || e.deletedAt != null || e.members.length < 2) {
      return e;
    }
    final List<String> current = <String>[
      for (final CollectionManifestMember m
          in List<CollectionManifestMember>.of(e.members)..sort(
            (CollectionManifestMember a, CollectionManifestMember b) =>
                a.sortIndex.compareTo(b.sortIndex),
          ))
        _memberKey(m.mediaType, m.entryKey),
    ];
    final List<CollectionMemberKey>? ordered = ruleOrder(e);
    if (ordered == null) return e;
    final List<String> next = <String>[
      for (final CollectionMemberKey m in ordered)
        _memberKey(m.mediaType, m.entryKey),
    ];
    if (next.length != current.length || !next.toSet().containsAll(current)) {
      throw StateError(
        'rule order for "${e.name}" is not a permutation of its members',
      );
    }
    bool same = true;
    for (int i = 0; i < next.length; i++) {
      if (next[i] != current[i]) {
        same = false;
        break;
      }
    }
    if (same) return e;
    return e.copyWith(members: _reindexed(next, _pinnedKeys(e.members)));
  }

  /// 一条墓碑「对本端是不是新闻」：对端侧用 publishedAt（首次进共享清单的时刻，回退
  /// removedAt 兼容旧清单）判 `> 基线`；本端侧用 removedAt（与本端基线同一时钟轴，
  /// 本端未发布=removedAt>基线=新闻）。
  static bool _tombIsNews(
    _Tomb t, {
    required bool peer,
    required int baseline,
  }) {
    final int at = peer ? (t.publishedAt ?? t.removedAt) : t.removedAt;
    return at > baseline;
  }

  /// 合集级删除「对本端是不是新闻」：同 [_tombIsNews]，用 deletedPublishedAt/deletedAt。
  static bool _deleteIsNews(
    int deletedAt,
    int? deletedPublishedAt, {
    required bool peer,
    required int baseline,
  }) {
    final int at = peer ? (deletedPublishedAt ?? deletedAt) : deletedAt;
    return at > baseline;
  }

  /// 合并两条同键墓碑：removedAt 取较大（较新移出墙钟），publishedAt 取较早的非空
  /// 首发戳（都空 → null，留待 [_stampEntry] 盖本端 now）。显式 null 展开，不用
  /// `?? -1` 哨兵——负 removedAt（已在 codec 拒绝）+ 哨兵曾触发 `!` 空断言崩溃。
  static _Tomb _mergeTomb(_Tomb? a, _Tomb? b) {
    if (a == null) return b!;
    if (b == null) return a;
    final int removedAt = a.removedAt >= b.removedAt
        ? a.removedAt
        : b.removedAt;
    return (
      removedAt: removedAt,
      publishedAt: _minPublished(a.publishedAt, b.publishedAt),
    );
  }

  /// 两个可空发布戳取较早的非空值（首次真发布时刻收敛，与折叠顺序无关）。
  static int? _minPublished(int? a, int? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a <= b ? a : b;
  }

  /// 合并结果条目的收尾：先裁「用户建的空合集」标记（BUG-5715，
  /// [CollectionManifestEntry.createdEmptyAt]），再剪掉不携带知识的全空活壳。
  ///
  /// - 死条目（合集墓碑）永远保留——它就是知识本身，不带标记。
  /// - 有成员的活条目不带标记：它以后再被移空就是「移空的壳」，照常解散。
  /// - 不是用户的合集（合并后的 [CollectionManifestEntry.origin] 不是 `user`）不带标记：
  ///   空合集只有用户建的才算数，整理器的空行不是意图（与本机清单同一判据）。
  /// - 无成员的活条目：标记比条目里最新的成员移出戳严格新（[compareSyncStamps]，毒戳
  ///   按 0）才留——那是移空之后又建了一个空合集；否则是旧的空合集后来被移空过，标记
  ///   作废。留下的标记截到 [capFutureSyncStamp]，毒戳不随结果扩散。
  /// - 剩下无成员、无墓碑、无标记的活壳：从清单剪掉，防止清单无限膨胀。
  ///
  /// 与参数顺序无关（标记已按 [newerSyncStamp] 取新，墓碑集合是合并后的），两端以任意
  /// 顺序合并落到同一结果。
  static CollectionManifestEntry? _prune(
    CollectionManifestEntry e, {
    required int nowMs,
  }) {
    if (e.deletedAt != null) {
      return e.createdEmptyAt == null ? e : e.copyWith(createdEmptyAt: null);
    }
    final int? marker = e.createdEmptyAt;
    int? keptMarker;
    if (marker != null &&
        e.members.isEmpty &&
        CollectionOrigin.parse(e.origin) == CollectionOrigin.user) {
      int? newestRemoval;
      for (final CollectionMemberTombstone t in e.memberTombstones) {
        newestRemoval = newerSyncStamp(
          newestRemoval,
          t.removedAt,
          nowMs: nowMs,
        );
      }
      if (newestRemoval == null ||
          compareSyncStamps(marker, newestRemoval, nowMs: nowMs) > 0) {
        keptMarker = capFutureSyncStamp(marker, nowMs: nowMs);
      }
    }
    if (e.members.isEmpty && e.memberTombstones.isEmpty && keptMarker == null) {
      return null;
    }
    return keptMarker == marker ? e : e.copyWith(createdEmptyAt: keptMarker);
  }

  static CollectionManifestEntry _deadEntry(
    _NormalizedEntry key,
    int at,
    int? publishedAt, {
    String? organizeKey,
    bool organizeMerged = false,
    bool autoPruned = false,
  }) => CollectionManifestEntry(
    name: key.name,
    collectionType: key.collectionType,
    deletedAt: at,
    deletedPublishedAt: publishedAt,
    organizeKey: organizeKey,
    organizeMerged: organizeMerged,
    autoPruned: autoPruned,
  );

  /// 活条目里有成员被钉住（`pinned`：用户亲手放进来 / 认领过）。
  static bool _hasPinnedMember(_NormalizedEntry e) =>
      e.deletedAt == null &&
      e.membersByKey.values.any((CollectionManifestMember m) => m.pinned);

  /// 活条目明确说了「归用户」（旧对端没说 = 未知，不算）。
  static bool _isUserOwned(_NormalizedEntry e) =>
      e.origin != null &&
      CollectionOrigin.parse(e.origin) == CollectionOrigin.user;

  /// 两个可空分组键取规范的那个（与顺序无关）。
  static String? _minKey(String? a, String? b) {
    if (a == null) return b;
    if (b == null) return a;
    return compareOrganizeKeys(a, b) <= 0 ? a : b;
  }

  /// 本地现状 [l]（null = 本地全然不知）是否已与合并结果 [merged] 一致（一致则
  /// 无需产出本地变更；比较忽略 sortIndex 的具体数值，只看序列——本地可能是
  /// 0,5,7 的历史稀疏值，展示序相同就不值得为归一化写库）。
  static bool _localMatches(_NormalizedEntry? l, CollectionManifestEntry m) {
    if (l == null) {
      // 本地一无所知：仅当合并结果也不要求任何本地物化时才算一致。
      return m.deletedAt == null &&
          m.members.isEmpty &&
          m.memberTombstones.isEmpty &&
          m.createdEmptyAt == null;
    }
    if (m.deletedAt != null) {
      return l.deletedAt == m.deletedAt &&
          l.membersByKey.isEmpty &&
          l.tombstones.isEmpty &&
          (m.organizeKey == null || l.organizeKey == m.organizeKey) &&
          l.organizeMerged == m.organizeMerged &&
          l.autoPruned == m.autoPruned;
    }
    if (l.deletedAt != null) return false;
    // BUG-5715：无成员时，本地有没有合集行（本地清单里有行的空合集恒带标记）要与合并
    // 结果说的一致——结果留着空合集而本地只有移出墓碑 ⇒ 要建行；结果不留而本地有空行
    // ⇒ 要解散。标记的具体值不比（建行时刻各端本就不同）。
    if (m.members.isEmpty &&
        l.memberOrder.isEmpty &&
        (m.createdEmptyAt == null) != (l.createdEmptyAt == null)) {
      return false;
    }
    // 成员序列一致？
    final List<String> mergedOrder = <String>[
      for (final CollectionManifestMember mm in m.members)
        _memberKey(mm.mediaType, mm.entryKey),
    ];
    if (l.memberOrder.length != mergedOrder.length) return false;
    for (int i = 0; i < mergedOrder.length; i++) {
      if (l.memberOrder[i] != mergedOrder[i]) return false;
    }
    // v159：合并结果说 pinned、本地还没有 ⇒ 要落盘（反向不会发生：取或）。
    for (final CollectionManifestMember mm in m.members) {
      if (mm.pinned &&
          !(l.membersByKey[_memberKey(mm.mediaType, mm.entryKey)]?.pinned ??
              false)) {
        return false;
      }
    }
    // orderUpdatedAt 一致？（空壳无合集行可承载时间戳，忽略之，防止每轮空转）
    if (m.members.isNotEmpty && l.orderUpdatedAt != m.orderUpdatedAt) {
      return false;
    }
    // 墓碑集合一致？只比 removedAt。本地 DB 的 publishedAt 是「进入本库的时刻」，由
    // 应用端只给新知识盖、已有行原值保留（[applyCollectionLocalChanges]），与合并结果里
    // 本通道的发布戳本就不是一个量；[merge] 也已把本端侧的戳剥掉（[l] 里恒 null）。比它
    // 只会让每轮都判「需变更」空转写库。
    if (l.tombstones.length != m.memberTombstones.length) return false;
    for (final CollectionMemberTombstone t in m.memberTombstones) {
      if (l.tombstones[_memberKey(t.mediaType, t.entryKey)]?.removedAt !=
          t.removedAt) {
        return false;
      }
    }
    // 标签集合一致？（合并只增不删，本地 ⊊ 合并 ⇒ 需落盘物化新标签）。
    final Set<String> localTags = l.tagNames;
    if (localTags.length != m.tagNames.length) return false;
    for (final String tn in m.tagNames) {
      if (!localTags.contains(tn)) return false;
    }
    // 作品默认内容语言一致？（v189；空壳没有合集行可承载，忽略）
    if ((m.members.isNotEmpty || m.createdEmptyAt != null) &&
        (l.contentLanguage.language != m.contentLanguage ||
            l.contentLanguage.updatedAt != m.contentLanguageUpdatedAt)) {
      return false;
    }
    // 整理身份一致？（v124）合并结果没说的字段不算差异——本地有值即可。
    if (m.origin != null && l.origin != m.origin) return false;
    if (m.organizeKey != null && l.organizeKey != m.organizeKey) return false;
    if (!l.organizeAliases.containsAll(m.organizeAliases) ||
        l.organizeAliases.length != m.organizeAliases.toSet().length) {
      return false;
    }
    return true;
  }

  /// [pinned]：成员键集合，其中的成员带 `pinned`（v159）。
  static List<CollectionManifestMember> _reindexed(
    List<String> orderedKeys, [
    Set<String> pinned = const <String>{},
  ]) => <CollectionManifestMember>[
    for (int i = 0; i < orderedKeys.length; i++)
      CollectionManifestMember(
        mediaType: _memberMediaType(orderedKeys[i]),
        entryKey: _memberEntryKey(orderedKeys[i]),
        sortIndex: i,
        pinned: pinned.contains(orderedKeys[i]),
      ),
  ];

  /// 一组成员里带 `pinned` 的成员键。
  static Set<String> _pinnedKeys(Iterable<CollectionManifestMember> members) =>
      <String>{
        for (final CollectionManifestMember m in members)
          if (m.pinned) _memberKey(m.mediaType, m.entryKey),
      };

  /// 归一化一侧清单：按自然键成 map；死条目丢弃成员与墓碑（已无意义）；活条目
  /// 丢弃与在册成员同键的墓碑（DAO 不变量「加成员清墓碑」的防御性兜底）。
  /// 重复自然键（历史 schema 无唯一约束）取先见者，与备份合并的对齐方向一致。
  ///
  /// [keepPublished] 为 false 时丢弃该侧全部发布戳（本端未发布快照，见 [merge]）。
  static Map<String, _NormalizedEntry> _normalize(
    CollectionManifest m, {
    bool keepPublished = true,
  }) {
    final Map<String, _NormalizedEntry> out = <String, _NormalizedEntry>{};
    for (final CollectionManifestEntry e in m.collections) {
      final String key = _naturalKey(e.name, e.collectionType);
      if (out.containsKey(key)) continue;
      if (e.deletedAt != null) {
        out[key] = _NormalizedEntry(
          name: e.name,
          collectionType: e.collectionType,
          deletedAt: e.deletedAt,
          deletedPublishedAt: keepPublished ? e.deletedPublishedAt : null,
          orderUpdatedAt: 0,
          memberOrder: const <String>[],
          membersByKey: const <String, CollectionManifestMember>{},
          tombstones: const <String, _Tomb>{},
          tagNames: const <String>{}, // 死合集不带标签。
          organizeKey: e.organizeKey,
          organizeMerged: e.organizeMerged,
          autoPruned: e.autoPruned,
        );
        continue;
      }
      final List<CollectionManifestMember> sorted =
          List<CollectionManifestMember>.of(e.members)..sort(
            (CollectionManifestMember a, CollectionManifestMember b) =>
                a.sortIndex.compareTo(b.sortIndex),
          );
      final Map<String, CollectionManifestMember> byKey =
          <String, CollectionManifestMember>{};
      final List<String> order = <String>[];
      for (final CollectionManifestMember mm in sorted) {
        final String mk = _memberKey(mm.mediaType, mm.entryKey);
        if (byKey.containsKey(mk)) continue;
        byKey[mk] = mm;
        order.add(mk);
      }
      final Map<String, _Tomb> tombs = <String, _Tomb>{
        for (final CollectionMemberTombstone t in e.memberTombstones)
          if (!byKey.containsKey(_memberKey(t.mediaType, t.entryKey)))
            _memberKey(t.mediaType, t.entryKey): (
              removedAt: t.removedAt,
              publishedAt: keepPublished ? t.publishedAt : null,
            ),
      };
      out[key] = _NormalizedEntry(
        name: e.name,
        collectionType: e.collectionType,
        deletedAt: null,
        deletedPublishedAt: null,
        orderUpdatedAt: e.orderUpdatedAt,
        memberOrder: order,
        membersByKey: byKey,
        tombstones: tombs,
        tagNames: e.tagNames.toSet(),
        episodeOrdered: e.episodeOrdered,
        origin: e.origin,
        organizeKey: e.organizeKey,
        organizeAliases: e.organizeAliases.toSet(),
        createdEmptyAt: e.createdEmptyAt,
        contentLanguage: (
          language: e.contentLanguage,
          updatedAt: e.contentLanguageUpdatedAt,
        ),
      );
    }
    return out;
  }

  // 键编码：NUL 分隔（两段都不含 NUL），同 backup_merge_engine._collectionKey。
  static String _naturalKey(String name, String type) => '$name\u0000$type';
  static String _memberKey(String mediaType, String entryKey) =>
      '$mediaType\u0000$entryKey';
  static String _memberMediaType(String memberKey) =>
      memberKey.substring(0, memberKey.indexOf('\u0000'));
  static String _memberEntryKey(String memberKey) =>
      memberKey.substring(memberKey.indexOf('\u0000') + 1);
}

/// 两份清单各自说的来源 wire 值合并（v124）：只认说了的那份；都说了按
/// [CollectionOrigin.rank] 取大。都没说返回 null（未知，落库时当 user）。
String? mergeWireOrigin(String? a, String? b) {
  if (a == null) return b;
  if (b == null) return a;
  return CollectionOrigin.merge(
    CollectionOrigin.parse(a),
    CollectionOrigin.parse(b),
  ).dbValue;
}

/// 合并后给无人手动排序的活合集定规则序：返回该合集成员（wire 键）的新顺序，
/// null = 本机定不了序，保持合并结果。
typedef CollectionRuleOrder =
    List<CollectionMemberKey>? Function(CollectionManifestEntry entry);

/// 书系列合集的规则卷序（BUG-3657），给 [CollectionSyncEngine.merge] 的 `ruleOrder`。
///
/// 与书架归组自愈（`BookSeriesGrouper` 的 `_healSeriesOrder`）同一判据
/// [BookSeriesOrder]：wire 成员键经 [CollectionBookIdentityIndex] 换回本地键再判，
/// 排好后按位置换回原 wire 键。本机只能解自己书架上有的书——合集里有本机没有的书
/// （透传成员）就不定序，交给持有全套书的一端排。须在合并的同一把同步状态锁内、
/// 读本地清单的同时加载，书架快照与本地清单同一时刻。
Future<CollectionRuleOrder> loadBookSeriesRuleOrder(FushiDatabase db) async {
  final CollectionBookIdentityIndex identities =
      await CollectionBookIdentityIndex.load(db, withGames: false);
  final BookSeriesOrder series = await BookSeriesOrder.load(db);
  return (CollectionManifestEntry entry) {
    final List<CollectionManifestMember> wire =
        List<CollectionManifestMember>.of(entry.members)..sort(
          (CollectionManifestMember a, CollectionManifestMember b) =>
              a.sortIndex.compareTo(b.sortIndex),
        );
    final Map<String, CollectionMemberKey> wireByLocal =
        <String, CollectionMemberKey>{};
    final List<CollectionMemberKey> local = <CollectionMemberKey>[];
    for (final CollectionManifestMember m in wire) {
      final CollectionMemberKey key = (
        mediaType: m.mediaType,
        entryKey: identities.localKey(m.mediaType, m.entryKey),
      );
      // 两个 wire 键换到同一本地键（别名）：本地无法区分先后，不定序。
      if (wireByLocal.containsKey('${key.mediaType}|${key.entryKey}')) {
        return null;
      }
      wireByLocal['${key.mediaType}|${key.entryKey}'] = (
        mediaType: m.mediaType,
        entryKey: m.entryKey,
      );
      local.add(key);
    }
    final List<CollectionMemberKey>? ordered = series.orderOf(local);
    if (ordered == null) return null;
    return <CollectionMemberKey>[
      for (final CollectionMemberKey k in ordered)
        wireByLocal['${k.mediaType}|${k.entryKey}']!,
    ];
  };
}

/// [CollectionSyncEngine.merge] 的产物：合并后清单（写回远端）+ 本地变更集。
class CollectionSyncOutcome {
  const CollectionSyncOutcome({required this.merged, required this.changes});

  final CollectionManifest merged;
  final CollectionLocalChanges changes;
}

/// 本地变更集：需要把本地 DB 物化成的目标态（合并结果里与本地现状不一致的
/// 合集条目，活=调和成员/序/墓碑，死=删合集+镜像合集墓碑）。声明式目标态而非
/// 操作列表——应用器按目标态调和，天然幂等（重放安全）。
class CollectionLocalChanges {
  const CollectionLocalChanges(this.entries);

  /// 目标态条目（每条即合并后清单里的对应 entry）。
  final List<CollectionManifestEntry> entries;

  bool get isEmpty => entries.isEmpty;

  /// 变更合集数（计入 SyncRunReport）。
  int get changedCollections => entries.length;
}

/// [loadLocalCollectionManifest] 读的表里，**任何写入都可能改变清单**的那些。互联
/// host 的合集清单缓存（`host_manifest_bodies.dart`）在这些表有写入时作废。
///
/// loader 读的表 = 本清单 ∪ [collectionManifestProjectedTables]；loader（含
/// [CollectionBookIdentityIndex.load]）多读一张表就要登记进其中之一，否则缓存会在
/// 那张表变化后继续交出旧清单（`host_manifest_body_test.dart` 录 SQL 逐表钉住）。
///
/// `epub_books` 留在这里（评估见 BUG-5606「审查后修正」）：清单只用它的 uid /
/// bookKey / sourceMetadata 换算书键，但它没有高频写入（阅读进度不在这张表），
/// 而要按列收窄就得在每次写入后重读全表这三列做比对，代价与重算清单里读它的那一
/// 步相同，省不下什么。
List<ResultSetImplementation<dynamic, dynamic>> collectionManifestSourceTables(
  FushiDatabase db,
) => <ResultSetImplementation<dynamic, dynamic>>[
  db.mediaCollections,
  db.mediaCollectionItems,
  db.collectionMemberTombstones,
  db.epubBooks,
  db.collectionBookAliases,
  db.bookTags,
  db.tagAssignments,
];

/// [loadLocalCollectionManifest] 读的表里，清单只依赖**一小块投影**的那些：下载任务
/// 与订阅只贡献「哪些合集由下载管理」（[collectionManifestProjection]）。下载进行中
/// 租约续期 / 阶段推进 / 进度会频繁写这两张表，但几乎从不改这块投影——缓存对它们
/// 只在投影真变了时作废（[HostManifestBodyCache] 的 `projection`）。
List<ResultSetImplementation<dynamic, dynamic>>
collectionManifestProjectedTables(FushiDatabase db) =>
    <ResultSetImplementation<dynamic, dynamic>>[
      db.videoDownloadJobs,
      db.videoDownloadSubscriptions,
    ];

/// [collectionManifestProjectedTables] 对清单的全部贡献，编成可比较的字符串：由下载
/// 管理（按集序排）的合集 id，升序。loader 里只经
/// [FushiDatabase.downloadManagedCollectionIds] 读这两张表。结果只有几十个 int，在
/// 调用方 isolate 读也不费事。
Future<String> collectionManifestProjection(FushiDatabase db) async {
  final List<int> ids = (await db.downloadManagedCollectionIds()).toList()
    ..sort();
  return ids.join(',');
}

/// 合集清单合并的纯计算部分：读本地清单 + 卷序规则，跑 [CollectionSyncEngine.merge]。
/// 互联 host 的 POST 在后台所有者 isolate 里调它（只把变更集与合并后清单交回），
/// 进程内调用方直接在调用方 isolate 调；落库（[applyCollectionLocalChanges]）与基线
/// 推进由调用方在同一把同步状态锁内完成。
Future<CollectionSyncOutcome> mergeIncomingCollectionManifest(
  FushiDatabase db,
  CollectionManifest incoming, {
  required int lastSyncedAtMs,
}) async {
  final CollectionManifest local = await loadLocalCollectionManifest(db);
  return CollectionSyncEngine.merge(
    local: local,
    remote: incoming,
    lastSyncedAtMs: lastSyncedAtMs,
    // BUG-3657：书系列合集按卷号定序，与书架归组自愈同一判据；返回给
    // client 的合并清单因此也是卷序。
    ruleOrder: await loadBookSeriesRuleOrder(db),
  );
}

/// 从本地 DB 构建合集全量快照清单。成员 sortIndex 用**位置序号 0..n-1**（而非
/// 历史稀疏 sortIndex 原值）：清单只关心序列，归一化让「内容相等 ⇒ 字节相等」。
Future<CollectionManifest> loadLocalCollectionManifest(FushiDatabase db) async {
  final List<MediaCollectionRow> rows = await db.getAllMediaCollections();
  final List<CollectionMemberTombstoneRow> tombRows = await db
      .getAllCollectionMemberTombstones();

  // v83：成员表 epub 域 entryKey = 本机 epub_books.uid（本地书）或对端 bookKey
  // （透传行）。wire 冻结面要求清单里 epub entryKey 恒为 bookKey——出 wire 前经
  // uid→bookKey 换算（一趟全表 map，免逐成员反查）。查不上照抄：透传行的
  // entry_key 本就是对端 bookKey，照抄即闭环。仅 epub 门控——srt/video/game 键
  // 天然稳定且不在 uid 值域，误换算即数据损坏。
  // 墓碑（CollectionMemberTombstones.entryKey）已拍板冻结在 bookKey 域（写墓碑
  // 时由 removeFromCollectionRaw 反查）；存量本地键墓碑也经同一索引规范化。
  final CollectionBookIdentityIndex identities =
      await CollectionBookIdentityIndex.load(db, withGames: false);
  String wireEntryKey(String mediaType, String entryKey) =>
      identities.wireKey(mediaType, entryKey);

  // 墓碑按自然键分组；哨兵行单独归为合集级 deletedAt。
  final Map<String, List<CollectionMemberTombstoneRow>> memberTombsByKey =
      <String, List<CollectionMemberTombstoneRow>>{};
  final Map<String, int> deletedAtByKey = <String, int>{};
  // v125：哨兵行的进库时刻 → 清单 deletedPublishedAt（本机作互联 host 时对端据此判新旧）。
  final Map<String, int> deletedPubByKey = <String, int>{};
  final Map<String, String> deletedKeyByKey = <String, String>{};
  final Set<String> deletedMergedKeys = <String>{};
  final Set<String> deletedAutoPrunedKeys = <String>{};
  String nk(String name, String type) => '$name\u0000$type';
  for (final CollectionMemberTombstoneRow t in tombRows) {
    final String key = nk(t.collectionName, t.collectionType);
    final bool isSentinel =
        t.mediaType == FushiDatabase.collectionTombstoneSentinel &&
        t.entryKey == FushiDatabase.collectionTombstoneSentinel;
    if (isSentinel) {
      deletedAtByKey[key] = t.deletedAt;
      if (t.publishedAt != null) deletedPubByKey[key] = t.publishedAt!;
      if (t.organizeKey != null) deletedKeyByKey[key] = t.organizeKey!;
      if (t.organizeMerged) deletedMergedKeys.add(key);
      if (t.autoPruned) deletedAutoPrunedKeys.add(key);
    } else {
      (memberTombsByKey[key] ??= <CollectionMemberTombstoneRow>[]).add(t);
    }
  }

  // 历史重名行去重方向必须与 applyCollectionLocalChanges 用的
  // getMediaCollectionByNaturalKey(min id) 一致——否则同名两行每轮各选一行、判不
  // 一致永不收敛。getAllMediaCollections 按 sortOrder,id 排序，先见者未必是 min id；
  // 这里显式按 id 升序取先见者，与应用端对齐（BUG 修复）。
  final List<MediaCollectionRow> byId = List<MediaCollectionRow>.of(
    rows,
  )..sort((MediaCollectionRow a, MediaCollectionRow b) => a.id.compareTo(b.id));

  final Set<int> episodeOrderedIds = await db.downloadManagedCollectionIds();
  // 成员与合集标签各一趟批查后按合集 id 分组（组内序与逐合集
  // getCollectionItems / getTagsForCollection 同口径）。逐合集各查一次是 2N 次 DB
  // 往返：用户库 3k 合集 / 85k 成员时约 6000 次，互联 host 每个 GET 都要现算一遍。
  final Map<int, List<MediaCollectionItemRow>> itemsByCollection =
      <int, List<MediaCollectionItemRow>>{};
  for (final MediaCollectionItemRow item in await db.getAllCollectionItems()) {
    (itemsByCollection[item.collectionId] ??= <MediaCollectionItemRow>[]).add(
      item,
    );
  }
  final Map<int, List<BookTagRow>> tagsByCollection = await db
      .getTagsForAllCollections();
  final List<CollectionManifestEntry> entries = <CollectionManifestEntry>[];
  final Set<String> seen = <String>{};
  for (final MediaCollectionRow row in byId) {
    // 空自然键行是脏数据（正常合集名恒非空）：绝不发布，否则对端 fromJson 抛
    // FormatException 拖垮整份清单解析。
    if (row.name.isEmpty || row.collectionType.isEmpty) continue;
    final String key = nk(row.name, row.collectionType);
    if (!seen.add(key)) continue; // 历史重名行：取 min id 者（同应用端对齐方向）。
    final List<MediaCollectionItemRow> items = <MediaCollectionItemRow>[
      for (final MediaCollectionItemRow it
          in itemsByCollection[row.id] ?? const <MediaCollectionItemRow>[])
        // 空成员键是脏数据：跳过（对端 codec 会拒空键）。
        if (it.mediaType.isNotEmpty && it.entryKey.isNotEmpty) it,
    ];
    // 合集标签进清单（只增不删并集载荷；空清单键由 toJson 省略保幂等）。
    final List<BookTagRow> rowTags =
        tagsByCollection[row.id] ?? const <BookTagRow>[];
    entries.add(
      CollectionManifestEntry(
        name: row.name,
        collectionType: row.collectionType,
        orderUpdatedAt: row.orderUpdatedAt,
        members: <CollectionManifestMember>[
          for (int i = 0; i < items.length; i++)
            CollectionManifestMember(
              mediaType: items[i].mediaType,
              // epub：本地 uid → wire bookKey（透传行照抄，见上）。
              entryKey: wireEntryKey(items[i].mediaType, items[i].entryKey),
              sortIndex: i,
              pinned: items[i].pinnedByUser,
            ),
        ],
        memberTombstones: <CollectionMemberTombstone>[
          for (final CollectionMemberTombstoneRow t
              in memberTombsByKey[key] ??
                  const <CollectionMemberTombstoneRow>[])
            // 空键 / 负 deletedAt 是脏数据：跳过（对端 codec 会拒之）。
            // 墓碑仍冻结 wire 域；升级前遗留的本地键在可解析时规范化。
            if (t.mediaType.isNotEmpty &&
                t.entryKey.isNotEmpty &&
                t.deletedAt >= 0)
              CollectionMemberTombstone(
                mediaType: t.mediaType,
                entryKey: wireEntryKey(t.mediaType, t.entryKey),
                removedAt: t.deletedAt,
                publishedAt: t.publishedAt,
              ),
        ],
        tagNames: <String>[for (final BookTagRow t in rowTags) t.name],
        episodeOrdered: episodeOrderedIds.contains(row.id),
        // v124：本地行恒有来源；目录合集（folder）的目录身份不跨端，wire 上照实说
        // folder，对端据此知道它不是整理器管的。
        origin: row.origin,
        organizeKey: row.organizeKey,
        organizeAliases: (decodeOrganizeAliases(row.organizeAliases).toList()
          ..sort()),
        // BUG-5715：用户的合集（`origin == user`）有行、没成员 = 用户建的空合集
        // （移空的会被移空自删，留不下行）。整理器 / 目录合集（ai / rule / folder）
        // 的空行不是谁的意图（归组器重建、整理落空），不带标记——否则用户移空的系列
        // 合集会被归组器重建成空行、带着标记扩散到所有设备。
        createdEmptyAt:
            items.isEmpty &&
                CollectionOrigin.parse(row.origin) == CollectionOrigin.user
            ? row.createdAt
            : null,
        contentLanguage: row.contentLanguage,
        contentLanguageUpdatedAt: row.contentLanguageUpdatedAt ?? 0,
      ),
    );
  }

  // 无合集行但有墓碑知识的自然键：死壳（哨兵）或活壳（仅成员墓碑——移空自删后
  // 留下的移出知识，必须进清单否则对端并集会复活刚移出的成员）。
  final Set<String> tombOnlyKeys = <String>{
    ...memberTombsByKey.keys,
    ...deletedAtByKey.keys,
  }..removeAll(seen);
  for (final String key in tombOnlyKeys) {
    final int nul = key.indexOf('\u0000');
    final String name = key.substring(0, nul);
    final String type = key.substring(nul + 1);
    // 空自然键的墓碑壳是脏数据：跳过（绝不发布空 name/type 毒害对端）。
    if (name.isEmpty || type.isEmpty) continue;
    final int? deadAt = deletedAtByKey[key];
    entries.add(
      CollectionManifestEntry(
        name: name,
        collectionType: type,
        deletedAt: deadAt,
        deletedPublishedAt: deadAt != null ? deletedPubByKey[key] : null,
        organizeKey: deadAt != null ? deletedKeyByKey[key] : null,
        organizeMerged: deadAt != null && deletedMergedKeys.contains(key),
        autoPruned: deadAt != null && deletedAutoPrunedKeys.contains(key),
        memberTombstones: deadAt != null
            ? const <CollectionMemberTombstone>[]
            : <CollectionMemberTombstone>[
                for (final CollectionMemberTombstoneRow t
                    in memberTombsByKey[key]!)
                  if (t.mediaType.isNotEmpty &&
                      t.entryKey.isNotEmpty &&
                      t.deletedAt >= 0)
                    CollectionMemberTombstone(
                      mediaType: t.mediaType,
                      entryKey: wireEntryKey(t.mediaType, t.entryKey),
                      removedAt: t.deletedAt,
                      publishedAt: t.publishedAt,
                    ),
              ],
      ),
    );
  }

  return CollectionManifest(collections: entries);
}

/// 把 [changes]（目标态）调和进本地 DB。整体一个事务：中途失败全量回滚，不留
/// 半套合集。返回实际处理的合集条目数（计入 SyncRunReport.collectionsUpdated）。
///
/// 与用户路径的关键差异：这里**镜像**清单里的时间戳/墓碑，绝不写 now、绝不经
/// [FushiDatabase.removeFromCollection]/[FushiDatabase.deleteMediaCollection]
/// （那两条会写全新墓碑，把同步应用伪装成本端的人为操作）。
///
/// 墓碑行的 `publishedAt`（v125）= 这条知识**进入本库**的时刻，只服务本机作互联 host
/// 时的清单输出：本库已有同键、同 deletedAt 的行原值保留（含 NULL——本机用户亲手移出的
/// 进库时刻就是 deletedAt），一经确定不刷新；否则是经同步新进库的知识，盖
/// [publishedAtMs]（缺省当前墙钟）。不抄合并结果里的发布戳：那是**别的通道**（云文件 /
/// 对端 host）的首发时刻，早于它进本库的时刻；本机的互联 client 若基线落在两者之间，
/// 拿早的那个会把没见过的墓碑判成旧闻、成员复活（BUG-3743 后续）。
Future<int> applyCollectionLocalChanges(
  FushiDatabase db,
  CollectionLocalChanges changes, {
  int? publishedAtMs,
}) async {
  if (changes.isEmpty) return 0;
  final int stampMs = publishedAtMs ?? DateTime.now().millisecondsSinceEpoch;
  // 被本轮解散的整理器合集快照（成员转给吸收它的合集）。自有封面 / 附加图文件不在这里
  // 回收：删行触发器释放受管文件账本的引用，由唯一回收器 `ManagedFileKeeper` 删。
  final List<DissolvedOrganizerCollection> dissolvedOrganizer =
      <DissolvedOrganizerCollection>[];
  // v83：wire 清单 epub entryKey 恒为 bookKey，成员表本地面貌是 uid——落地前经
  // bookKey→uid 换算（一趟全表 map）。查不上**必须照抄透传，绝不丢弃**：合集清单
  // 是跨端 union，本机没有这本书也要替对端转发其归属（透传行，entry_key 保持
  // 对端 bookKey）；书下载 / 推送落地时由 `insertEpubBook`（及入口自愈
  // `reconcileEpubCollectionMemberKeys`）立即把透传行升格为 uid 并去重，不依赖
  // 「后续必须出现新成员变更才能触发 apply」的偶然调和。
  // 仅 epub 门控——srt/video/game 键误换算即数据损坏。事务内不增删书行，map
  // 在事务外构建一次是安全的。
  final CollectionBookIdentityIndex identities =
      await CollectionBookIdentityIndex.load(db);
  String localEntryKey(String mediaType, String entryKey) =>
      identities.localKey(mediaType, entryKey);
  await db.transaction(() async {
    MediaCollectionNaturalKey keyOf(CollectionManifestEntry e) =>
        (name: e.name, type: e.collectionType);
    // 要读的一次读齐（条数与变更条目数无关），要写的攒齐再按表成批写：首次落地是上百个
    // 合集、几千个成员，逐条往返会让整库排队几秒。
    //
    // 本库现有墓碑（事务内读，与后面的整体替换同一快照）：同键同 deletedAt 的行沿用其
    // publishedAt，其余新知识盖 [stampMs]。
    final Map<
      MediaCollectionNaturalKey,
      Map<_MemberKey, CollectionMemberTombstoneRow>
    >
    existingTombs =
        <
          MediaCollectionNaturalKey,
          Map<_MemberKey, CollectionMemberTombstoneRow>
        >{};
    for (final CollectionMemberTombstoneRow t
        in await db.getAllCollectionMemberTombstones()) {
      (existingTombs[(name: t.collectionName, type: t.collectionType)] ??=
              <_MemberKey, CollectionMemberTombstoneRow>{})[(
            mediaType: t.mediaType,
            entryKey: t.entryKey,
          )] =
          t;
    }
    final Map<
      MediaCollectionNaturalKey,
      List<CollectionMemberTombstonesCompanion>
    >
    tombWrites =
        <
          MediaCollectionNaturalKey,
          List<CollectionMemberTombstonesCompanion>
        >{};
    // 目标墓碑与库里现有的一样就不写。
    void mirrorTombstones(
      CollectionManifestEntry e,
      List<CollectionMemberTombstone> wanted, {
      String? organizeKey,
      bool organizeMerged = false,
      bool autoPruned = false,
    }) {
      final Map<_MemberKey, CollectionMemberTombstoneRow> current =
          existingTombs[keyOf(e)] ??
          const <_MemberKey, CollectionMemberTombstoneRow>{};
      bool same = current.length == wanted.length;
      final List<CollectionMemberTombstonesCompanion> rows =
          <CollectionMemberTombstonesCompanion>[];
      for (final CollectionMemberTombstone t in wanted) {
        final CollectionMemberTombstoneRow? old =
            current[(mediaType: t.mediaType, entryKey: t.entryKey)];
        final bool known = old != null && old.deletedAt == t.removedAt;
        same =
            same &&
            known &&
            old.organizeKey == organizeKey &&
            old.organizeMerged == organizeMerged &&
            old.autoPruned == autoPruned;
        rows.add(
          CollectionMemberTombstonesCompanion.insert(
            collectionName: e.name,
            collectionType: e.collectionType,
            mediaType: t.mediaType,
            entryKey: t.entryKey,
            deletedAt: t.removedAt,
            publishedAt: Value<int?>(known ? old.publishedAt : stampMs),
            organizeKey: Value<String?>(organizeKey),
            organizeMerged: Value<bool>(organizeMerged),
            autoPruned: Value<bool>(autoPruned),
          ),
        );
      }
      if (!same) tombWrites[keyOf(e)] = rows;
    }

    final Map<MediaCollectionNaturalKey, MediaCollectionRow> rows = await db
        .getMediaCollectionsByNaturalKeys(changes.entries.map(keyOf));
    final List<CollectionManifestEntry> live = <CollectionManifestEntry>[];
    for (final CollectionManifestEntry e in changes.entries) {
      final MediaCollectionRow? row = rows[keyOf(e)];
      if (e.deletedAt case final int deletedAt) {
        // 目标态 = 已删：删本地行（若有），墓碑表只留哨兵（镜像 deletedAt）。
        if (row != null) {
          // v124：整理器合集被对端「并掉」时，本机这份可能多出对端没见过的成员
          // （本机也在并别的合集进来），删前快照，事务后转给吸收了它的合集。
          if (CollectionOrigin.parse(row.origin).isOrganizerManaged) {
            dissolvedOrganizer.add(
              DissolvedOrganizerCollection(
                row: row,
                members: await db.getCollectionItems(row.id),
                deadKey: e.organizeKey,
                deadMerged: e.organizeMerged,
              ),
            );
          }
          await db.deleteMediaCollectionRaw(row.id);
        }
        mirrorTombstones(
          e,
          <CollectionMemberTombstone>[
            CollectionMemberTombstone(
              mediaType: FushiDatabase.collectionTombstoneSentinel,
              entryKey: FushiDatabase.collectionTombstoneSentinel,
              removedAt: deletedAt,
            ),
          ],
          // v124：镜像被删合集的分组键与「是否并掉」；v186：镜像「存量清理删的」。
          organizeKey: e.organizeKey,
          organizeMerged: e.organizeMerged,
          autoPruned: e.autoPruned,
        );
        continue;
      }
      // v83：墓碑镜像零换算——本地墓碑表 entryKey 冻结在 bookKey 域（= wire 域），
      // 合集级删除哨兵 '' 同样原样镜像，绝不过 localEntryKey。
      mirrorTombstones(e, e.memberTombstones);
      // 目标态 = 活：成员序列/序时间戳/成员墓碑全部镜像清单。
      if (e.members.isEmpty && e.createdEmptyAt == null) {
        // 活壳（全成员被移出）：本地沿用「移空自删」语义，不留 0 成员合集卡。用户建的
        // 空合集带 [CollectionManifestEntry.createdEmptyAt]，照常建行（BUG-5715）。
        if (row != null) await db.deleteMediaCollectionRaw(row.id);
      } else {
        live.add(e);
      }
    }
    await db.createMediaCollections(<MediaCollectionDraft>[
      for (final CollectionManifestEntry e in live)
        MediaCollectionDraft(
          e.name,
          collectionType: e.collectionType,
          // v124：新建行按清单来源落库（默认 user 再按秩合并会把 ai 吞掉）。
          origin: CollectionOrigin.parse(e.origin),
          organizeKey: e.organizeKey,
          // BUG-5715：空合集按清单里的建行时刻落库，各端同一个值。
          createdAt: e.createdEmptyAt,
        ),
    ]);
    final Map<MediaCollectionNaturalKey, MediaCollectionRow> targets = await db
        .getMediaCollectionsByNaturalKeys(live.map(keyOf));
    final Map<int, Map<_MemberKey, MediaCollectionItemRow>> members =
        <int, Map<_MemberKey, MediaCollectionItemRow>>{};
    for (final MediaCollectionItemRow it in (await db.getItemsOfCollections(
      <int>[for (final MediaCollectionRow row in targets.values) row.id],
    )).values.expand((List<MediaCollectionItemRow> rows) => rows)) {
      (members[it.collectionId] ??= <_MemberKey, MediaCollectionItemRow>{})[(
            mediaType: it.mediaType,
            entryKey: it.entryKey,
          )] =
          it;
    }
    final List<({int collectionId, String mediaType, String entryKey})>
    itemDeletes = <({int collectionId, String mediaType, String entryKey})>[];
    final List<CollectionItemWrite> itemWrites = <CollectionItemWrite>[];
    final Map<int, MediaCollectionsCompanion> rowWrites =
        <int, MediaCollectionsCompanion>{};
    final List<RemoteHostMarks> tagNames = <RemoteHostMarks>[];
    for (final CollectionManifestEntry e in live) {
      final MediaCollectionRow row = targets[keyOf(e)]!;
      final Map<_MemberKey, MediaCollectionItemRow> current =
          members[row.id] ?? const <_MemberKey, MediaCollectionItemRow>{};
      // 调和成员：删多余、按位置写（sortIndex = 清单位置序号），已经是目标态的不写。
      // v83：在**本地键域**比较——wire 成员先经 localEntryKey 换域（epub bookKey→uid，
      // 查不上照抄透传），与 current 行同域直比。
      final Map<_MemberKey, CollectionItemWrite> desired =
          <_MemberKey, CollectionItemWrite>{};
      for (int i = 0; i < e.members.length; i++) {
        final CollectionManifestMember m = e.members[i];
        final String entryKey = localEntryKey(m.mediaType, m.entryKey);
        final _MemberKey key = (mediaType: m.mediaType, entryKey: entryKey);
        desired[key] = (
          collectionId: row.id,
          mediaType: m.mediaType,
          entryKey: entryKey,
          sortIndex: i,
          pinnedByUser: m.pinned || (desired[key]?.pinnedByUser ?? false),
        );
      }
      for (final _MemberKey key in current.keys) {
        if (desired.containsKey(key)) continue;
        itemDeletes.add((
          collectionId: row.id,
          mediaType: key.mediaType,
          entryKey: key.entryKey,
        ));
      }
      for (final MapEntry<_MemberKey, CollectionItemWrite> d
          in desired.entries) {
        final MediaCollectionItemRow? old = current[d.key];
        if (old == null ||
            old.sortIndex != d.value.sortIndex ||
            (d.value.pinnedByUser && !old.pinnedByUser)) {
          itemWrites.add(d.value);
        }
      }
      // v124：整理身份。清单没说的保留本地值（未知不是清空）；别名本地 ∪ 清单。
      final String? organizeKey = e.organizeKey ?? row.organizeKey;
      final String language = e.contentLanguage?.trim() ?? '';
      final MediaCollectionRow wanted = row.copyWith(
        orderUpdatedAt: e.orderUpdatedAt,
        contentLanguage: Value<String?>(language.isEmpty ? null : language),
        contentLanguageUpdatedAt: Value<int?>(
          e.contentLanguageUpdatedAt == 0 ? null : e.contentLanguageUpdatedAt,
        ),
        origin: CollectionOrigin.parse(
          mergeWireOrigin(row.origin, e.origin),
        ).dbValue,
        organizeKey: Value<String?>(organizeKey),
        organizeAliases: encodeOrganizeAliases(
          <String>{
            ...decodeOrganizeAliases(row.organizeAliases),
            ...e.organizeAliases,
          }..remove(organizeKey),
        ),
      );
      if (wanted != row) {
        rowWrites[row.id] = MediaCollectionsCompanion(
          orderUpdatedAt: Value<int>(wanted.orderUpdatedAt),
          contentLanguage: Value<String?>(wanted.contentLanguage),
          contentLanguageUpdatedAt: Value<int?>(
            wanted.contentLanguageUpdatedAt,
          ),
          origin: Value<String>(wanted.origin),
          organizeKey: Value<String?>(wanted.organizeKey),
          organizeAliases: Value<String>(wanted.organizeAliases),
        );
      }
      // 合集清单里的标签名没有时钟：弱并入（addedAt=1），本机移除过的不复活；
      // 增删 / 改名的真实传播走互联标签清单（tag_sync.dart）的 LWW 时钟。
      if (e.tagNames.isNotEmpty) {
        tagNames.add((
          kind: TagHostKind.collection,
          entryKey: collectionTagEntryKey(row.id),
          tags: (
            addedAt: <String, int>{
              for (final String n in e.tagNames)
                if (n.isNotEmpty) n: 1,
            },
            tombstones: const <String, int>{},
          ),
          privacy: null,
          nsfw: null,
          locked: null,
        ));
      }
    }
    await db.writeCollectionItems(deletes: itemDeletes, upserts: itemWrites);
    await db.updateMediaCollectionRows(rowWrites);
    if (tagNames.isNotEmpty) await db.mergeRemoteHostMarks(tagNames);
    await db.replaceCollectionTombstones(tombWrites);
  });
  // 被解散合集的自有封面 / 附加图：删行时受管文件账本的触发器已释放引用，由回收器
  // （`ManagedFileKeeper`）在事务外删，这里不碰文件。
  await rehomeDissolvedOrganizerCollections(db, dissolvedOrganizer);
  return changes.changedCollections;
}

/// 合集里一个成员的身份（本地键域）。
typedef _MemberKey = ({String mediaType, String entryKey});

/// 合集同步一轮**推进基线之后**调：把对端带来的同系列整理器合集在本机合成一个
/// （v124，AI 整理库 spec §8.4，[convergeOrganizedCollections]）。
///
/// 必须在基线推进之后，且败方墓碑时刻**严格晚于**刚写下的基线 [baselineMs]：只有
/// 晚于基线才是「新闻」，下一轮同步才会把删除推给对端；早于或同毫秒时墓碑被判成
/// 旧闻、对端的活副本「重建胜」，败方复活又被并掉，两端永远来回。调用方须持与落盘
/// 同一把同步状态锁。
Future<int> convergeCollectionsAfterSync(
  FushiDatabase db, {
  required int baselineMs,
}) => convergeOrganizedCollections(db, notBeforeMs: baselineMs + 1);

/// 一条墓碑的知识：移出墙钟 [removedAt] + 首次进共享清单的发布戳 [publishedAt]
/// （null = 本端尚未发布，一律视为新闻）。
typedef _Tomb = ({int removedAt, int? publishedAt});

/// 作品默认内容语言与它的改动戳（见 [CollectionManifestEntry.contentLanguage]）。
typedef _ContentLanguage = ({String? language, int updatedAt});

/// 引擎内部使用的归一化条目（一侧清单里某自然键的知识）。
class _NormalizedEntry {
  const _NormalizedEntry({
    required this.name,
    required this.collectionType,
    required this.deletedAt,
    required this.deletedPublishedAt,
    required this.orderUpdatedAt,
    required this.memberOrder,
    required this.membersByKey,
    required this.tombstones,
    required this.tagNames,
    this.episodeOrdered = false,
    this.origin,
    this.organizeKey,
    this.organizeAliases = const <String>{},
    this.organizeMerged = false,
    this.autoPruned = false,
    this.createdEmptyAt,
    this.contentLanguage = (language: null, updatedAt: 0),
  });

  /// 见 [CollectionManifestEntry.contentLanguage]（死条目恒空）。
  final _ContentLanguage contentLanguage;

  final String name;
  final String collectionType;

  /// 见 [CollectionManifestEntry.createdEmptyAt]（死条目恒 null）。
  final int? createdEmptyAt;

  /// v124 整理身份（见 [CollectionManifestEntry.origin] 等）。死条目只带 [organizeKey]。
  final String? origin;
  final String? organizeKey;
  final Set<String> organizeAliases;
  final bool organizeMerged;

  /// 见 [CollectionManifestEntry.autoPruned]（活条目恒 false）。
  final bool autoPruned;

  /// 见 [CollectionManifestEntry.episodeOrdered]（死条目恒 false）。
  final bool episodeOrdered;

  /// 非 null = 该侧认为合集已删（deletedAt 毫秒戳）。
  final int? deletedAt;

  /// 合集级删除的首次发布戳（null = 未发布，对端裁决回退 deletedAt）。
  final int? deletedPublishedAt;

  final int orderUpdatedAt;

  /// 成员键（mediaType NUL entryKey）按该侧 sortIndex 的顺序。
  final List<String> memberOrder;

  final Map<String, CollectionManifestMember> membersByKey;

  /// 成员键 → 墓碑知识（removedAt + publishedAt）。
  final Map<String, _Tomb> tombstones;

  /// 合集标签名集合（只增不删并集载荷；死条目为空——标签只属于活合集）。
  final Set<String> tagNames;

  CollectionManifestEntry toEntry() => CollectionManifestEntry(
    name: name,
    collectionType: collectionType,
    orderUpdatedAt: orderUpdatedAt,
    deletedAt: deletedAt,
    deletedPublishedAt: deletedPublishedAt,
    members: <CollectionManifestMember>[
      for (int i = 0; i < memberOrder.length; i++)
        CollectionManifestMember(
          mediaType: CollectionSyncEngine._memberMediaType(memberOrder[i]),
          entryKey: CollectionSyncEngine._memberEntryKey(memberOrder[i]),
          sortIndex: i,
          pinned: membersByKey[memberOrder[i]]?.pinned ?? false,
        ),
    ],
    memberTombstones: <CollectionMemberTombstone>[
      for (final MapEntry<String, _Tomb> e in tombstones.entries)
        CollectionMemberTombstone(
          mediaType: CollectionSyncEngine._memberMediaType(e.key),
          entryKey: CollectionSyncEngine._memberEntryKey(e.key),
          removedAt: e.value.removedAt,
          publishedAt: e.value.publishedAt,
        ),
    ],
    tagNames: tagNames.toList()..sort(),
    episodeOrdered: episodeOrdered,
    origin: origin,
    organizeKey: organizeKey,
    organizeAliases: organizeAliases.toList()..sort(),
    organizeMerged: organizeMerged,
    autoPruned: autoPruned,
    createdEmptyAt: createdEmptyAt,
    contentLanguage: contentLanguage.language,
    contentLanguageUpdatedAt: contentLanguage.updatedAt,
  );
}

/// [CollectionSyncEngine.combinePeers] 的按自然键聚合器：把 N 份对端清单里同一合集的
/// 知识折叠成一条。裁决全用**文件级 lastWrittenAt**（finding 1 因果修复），不碰本端基线。
///
/// 聚合项都用 max/min（与折叠顺序无关，保证两端读同一批文件收敛到同一并集）：
/// - 成员活/死：`aliveFileTimeMax`（该成员被列为活的文件中最新 lastWrittenAt）> 该成员墓碑
///   的最新 publishedAt ⇒ 活（有意重加）；否则墓碑胜。缺 publishedAt 回退 removedAt。
/// - 合集删/活：任一文件在删除发布之后仍把它列为活 ⇒ 重建胜；否则删除胜。
/// - 手动序 LWW：取最大 orderUpdatedAt 的成员顺序；多份平手取字典序最小者（对折叠顺序不变）。
class _FoldGroup {
  _FoldGroup(this.name, this.collectionType, this._nowMs);

  final String name;
  final String collectionType;

  /// 跨设备时间戳纪律的「现在」（手动序按 [compareSyncStamps] 取最新）。
  final int _nowMs;

  // ── 合集级删除聚合 ──
  bool _sawDelete = false;
  bool _sawDeleteAt = false; // 已记下过一次 deletedAt（区分「最大值 0」与「还没有」）。
  int _deleteRemovedMax = 0; // 删除胜时落盘的 deletedAt（取最新移除墙钟）。
  int? _deletePubMin; // 删除胜时落盘的 deletedPublishedAt（首发戳，取最早非空）。
  int _deletePubMaxDecision = -1; // 决策用：最新删除发布戳（回退 deletedAt）。

  // ── 活条目聚合 ──
  int _aliveFileTimeMax = -1; // 把本合集列为活的文件中最新 lastWrittenAt。
  int? _orderCandidateAt; // 当前候选顺序对应的 orderUpdatedAt（原始戳；null = 还没有）。
  final List<List<String>> _orderCandidates = <List<String>>[];

  final Map<String, int> _memberAliveTime = <String, int>{}; // 成员键 → 最新活文件时戳。
  final Map<String, int> _tombRemovedMax =
      <String, int>{}; // 成员键 → 最新 removedAt。
  final Map<String, int?> _tombPubMin =
      <String, int?>{}; // 成员键 → 最早非空 publishedAt。
  final Map<String, int> _tombPubMaxDecision =
      <String, int>{}; // 决策用 max(pub??removed)。

  final Set<String> _tagNames = <String>{}; // 各活文件标签并集（只增不删）。
  final Set<String> _pinned = <String>{}; // v159 任一活文件说 pinned 的成员键（取或）。
  // v124 整理身份：来源秩取大（只认说了的文件）、分组键规范化合并、别名并集；
  // 死条目的键单独记（拒绝 / 合并去向）。都与折叠顺序无关。
  String? _origin;
  String? _organizeKey;
  final Set<String> _organizeAliases = <String>{};
  String? _deadOrganizeKey;
  bool _deadOrganizeMerged = true; // 取与：任一份说「用户删的」就是用户删的。
  // v186：最新那次删除（deletedAt 最大）是不是存量清理删的；平手取或。
  bool _deadAutoPruned = false;
  // 标了集号序（BUG-2941）的活文件中最新 lastWrittenAt；-1 = 没有。
  int _episodeOrderedFileTimeMax = -1;
  // BUG-5715：各活文件「空合集」标记里最新的那只（原始戳，[newerSyncStamp]）；留不留由
  // [CollectionSyncEngine._prune] 对照折叠后的移出墓碑裁决。
  int? _createdEmptyAt;
  // v189：各活文件里最新的作品默认内容语言（与折叠顺序无关）。
  _ContentLanguage _contentLanguage = (language: null, updatedAt: 0);

  void observe(_NormalizedEntry e, int fileTime) {
    if (e.deletedAt != null) {
      _sawDelete = true;
      final int d = e.deletedAt!;
      if (!_sawDeleteAt || d > _deleteRemovedMax) {
        _deleteRemovedMax = d;
        _deadAutoPruned = e.autoPruned;
      } else if (d == _deleteRemovedMax) {
        _deadAutoPruned = _deadAutoPruned || e.autoPruned;
      }
      _sawDeleteAt = true;
      final int pubDecision = e.deletedPublishedAt ?? d;
      if (pubDecision > _deletePubMaxDecision) {
        _deletePubMaxDecision = pubDecision;
      }
      final int? p = e.deletedPublishedAt;
      if (p != null && (_deletePubMin == null || p < _deletePubMin!)) {
        _deletePubMin = p;
      }
      _deadOrganizeKey = CollectionSyncEngine._minKey(
        _deadOrganizeKey,
        e.organizeKey,
      );
      _deadOrganizeMerged = _deadOrganizeMerged && e.organizeMerged;
      return; // 归一化后的死条目不携带成员/墓碑/标签。
    }
    _tagNames.addAll(e.tagNames); // 活文件标签并集。
    _origin = mergeWireOrigin(_origin, e.origin);
    final ({String? key, Set<String> aliases}) identity = mergeOrganizeIdentity(
      keyA: _organizeKey,
      aliasesA: _organizeAliases,
      keyB: e.organizeKey,
      aliasesB: e.organizeAliases,
    );
    _organizeKey = identity.key;
    _organizeAliases
      ..clear()
      ..addAll(identity.aliases);
    if (e.episodeOrdered && fileTime > _episodeOrderedFileTimeMax) {
      _episodeOrderedFileTimeMax = fileTime;
    }
    if (fileTime > _aliveFileTimeMax) _aliveFileTimeMax = fileTime;
    _createdEmptyAt = newerSyncStamp(
      _createdEmptyAt,
      e.createdEmptyAt,
      nowMs: _nowMs,
    );
    _contentLanguage = CollectionSyncEngine._newerContentLanguage(
      _contentLanguage,
      e.contentLanguage,
      nowMs: _nowMs,
    );
    final int orderCmp = _orderCandidateAt == null
        ? 1
        : compareSyncStamps(
            e.orderUpdatedAt,
            _orderCandidateAt!,
            nowMs: _nowMs,
          );
    if (orderCmp > 0) {
      _orderCandidateAt = e.orderUpdatedAt;
      _orderCandidates
        ..clear()
        ..add(e.memberOrder);
    } else if (orderCmp == 0) {
      _orderCandidates.add(e.memberOrder);
    }
    for (final String mk in e.memberOrder) {
      final int prev = _memberAliveTime[mk] ?? -1;
      if (fileTime > prev) _memberAliveTime[mk] = fileTime;
      if (e.membersByKey[mk]?.pinned ?? false) _pinned.add(mk);
    }
    for (final MapEntry<String, _Tomb> t in e.tombstones.entries) {
      final String mk = t.key;
      final int r = t.value.removedAt;
      final int prevR = _tombRemovedMax[mk] ?? -1;
      if (r > prevR) _tombRemovedMax[mk] = r;
      final int pubDecision = t.value.publishedAt ?? r;
      final int prevMax = _tombPubMaxDecision[mk] ?? -1;
      if (pubDecision > prevMax) _tombPubMaxDecision[mk] = pubDecision;
      final int? p = t.value.publishedAt;
      if (p != null) {
        final int? prevMin = _tombPubMin[mk];
        if (prevMin == null || p < prevMin) _tombPubMin[mk] = p;
      } else {
        _tombPubMin.putIfAbsent(mk, () => null);
      }
    }
  }

  /// 折叠出该合集在远端并集里的最终条目（剪枝空壳返回 null）。
  CollectionManifestEntry? resolve() {
    // 合集级死活：任一文件在最新删除发布之后仍把它列为活（活文件时戳更晚）⇒ 重建胜。
    // v124：整理器「并掉」的删除压不过用户接手（同 _mergeOne）。
    final bool userKeeps =
        _deadOrganizeMerged &&
        _origin != null &&
        CollectionOrigin.parse(_origin) == CollectionOrigin.user;
    // v186：存量清理删的压不过成员被钉住的活合集（用户在别的设备上认领过，同 _mergeOne）。
    final bool pinnedKeeps = _deadAutoPruned && _pinned.isNotEmpty;
    if (_sawDelete &&
        !userKeeps &&
        !pinnedKeeps &&
        !(_aliveFileTimeMax > _deletePubMaxDecision)) {
      return CollectionManifestEntry(
        name: name,
        collectionType: collectionType,
        deletedAt: _deleteRemovedMax,
        deletedPublishedAt: _deletePubMin,
        organizeKey: _deadOrganizeKey ?? _organizeKey,
        organizeMerged: _deadOrganizeMerged,
        autoPruned: _deadAutoPruned,
      );
    }

    final Set<String> keys = <String>{
      ..._memberAliveTime.keys,
      ..._tombRemovedMax.keys,
    };
    final Set<String> aliveMembers = <String>{};
    final Map<String, _Tomb> tombs = <String, _Tomb>{};
    for (final String mk in keys) {
      final int? aliveT = _memberAliveTime[mk];
      final bool hasTomb = _tombRemovedMax.containsKey(mk);
      final int tombPubDecision = _tombPubMaxDecision[mk] ?? -1;
      // 活成员仅当其文件时戳晚于墓碑最新发布戳（有意重加）；无墓碑则活着即保留。
      final bool alive =
          aliveT != null && (!hasTomb || aliveT > tombPubDecision);
      if (alive) {
        aliveMembers.add(mk);
      } else if (hasTomb) {
        tombs[mk] = (
          removedAt: _tombRemovedMax[mk]!,
          publishedAt: _tombPubMin[mk],
        );
      }
    }

    // 顺序：候选（最大 orderUpdatedAt 的 memberOrder）里字典序最小者为准（折叠顺序无关），
    // 过滤到 alive，再追加不在候选里的剩余 alive（按 key 排序，确定性）。
    final List<String> winnerOrder = _pickCanonicalOrder();
    final List<String> ordered = <String>[
      for (final String mk in winnerOrder)
        if (aliveMembers.contains(mk)) mk,
    ];
    final Set<String> placed = ordered.toSet();
    final List<String> rest = <String>[
      for (final String mk in aliveMembers)
        if (!placed.contains(mk)) mk,
    ]..sort();
    ordered.addAll(rest);

    return CollectionSyncEngine._prune(
      CollectionManifestEntry(
        name: name,
        collectionType: collectionType,
        orderUpdatedAt: capFutureSyncStamp(
          _orderCandidateAt ?? 0,
          nowMs: _nowMs,
        ),
        members: CollectionSyncEngine._reindexed(
          ordered,
          _pinned.intersection(aliveMembers),
        ),
        memberTombstones: <CollectionMemberTombstone>[
          for (final MapEntry<String, _Tomb> e in tombs.entries)
            CollectionMemberTombstone(
              mediaType: CollectionSyncEngine._memberMediaType(e.key),
              entryKey: CollectionSyncEngine._memberEntryKey(e.key),
              removedAt: e.value.removedAt,
              publishedAt: e.value.publishedAt,
            ),
        ],
        // 折叠活分支标签并集（确定性排序）；死分支上方 return 不带标签。
        tagNames: _tagNames.toList()..sort(),
        // 与「删除后重建」同一判据：只认删除发布之后写的文件里的标记——否则长期
        // 离线设备的旧文件会把已删下载合集的标记带给同名新建的普通合集。
        episodeOrdered:
            _episodeOrderedFileTimeMax >
            (_sawDelete ? _deletePubMaxDecision : -1),
        origin: _origin,
        organizeKey: _organizeKey,
        organizeAliases: _organizeAliases.toList()..sort(),
        createdEmptyAt: _createdEmptyAt,
        contentLanguage: _contentLanguage.language,
        contentLanguageUpdatedAt: _contentLanguage.updatedAt,
      ),
      nowMs: _nowMs,
    );
  }

  List<String> _pickCanonicalOrder() {
    if (_orderCandidates.isEmpty) return const <String>[];
    List<String> best = _orderCandidates.first;
    for (final List<String> c in _orderCandidates.skip(1)) {
      if (_lexLess(c, best)) best = c;
    }
    return best;
  }

  static bool _lexLess(List<String> a, List<String> b) {
    final int n = a.length < b.length ? a.length : b.length;
    for (int i = 0; i < n; i++) {
      final int c = a[i].compareTo(b[i]);
      if (c != 0) return c < 0;
    }
    return a.length < b.length;
  }
}
