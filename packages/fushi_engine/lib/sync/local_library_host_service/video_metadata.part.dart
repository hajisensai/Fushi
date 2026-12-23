part of '../local_library_host_service.dart';

/// 视频刮削元数据域（`docs/specs/2026-09-12-interconnect-scrape-metadata.md`）：
/// 7c 列出 host 作品、7a 代客户端搜候选 / 重刮、7b 接收客户端代刮结果落库。
///
/// 落库只有一条路：`VideoMetadataDatabaseStore.apply`（字段锁、旧投影、成员集号
/// 绑定全在那里），本文件不写任何元数据表。
@hostAssembly
final class LocalVideoMetadataHost extends _LibraryHostModule
    implements VideoMetadataHost, VideoMetadataOrderingHost {
  LocalVideoMetadataHost({
    required LibraryHostContext context,
    required LibraryScrapeControllerResolver scrapeController,
  }) : _scrapeController = scrapeController,
       super(context);

  /// 7a 远程刮削用的 host 刮削控制器解析器。控制器归 UI 层（HomePage）
  /// 持有并按偏好重建，host 不自造第二个协调器（两个协调器会各自抢
  /// `VideoScrapeOperationGate`），只在请求到来时取一次。此刻解析出 null →
  /// candidates 回空、scrape 回 notPlanned。
  final LibraryScrapeControllerResolver _scrapeController;
  // ── 7c：列出 ──────────────────────────────────────────────────────────────

  @override
  Future<List<VideoMetadataWorkEntry>> listVideoMetadata({
    int? since,
    String? bookUid,
  }) async {
    if (bookUid != null) {
      final VideoMetadataWorkRow? row = await _db.getVideoMetadataWorkByBook(
        bookUid,
      );
      if (row == null || (since != null && row.updatedAt <= since)) {
        return const <VideoMetadataWorkEntry>[];
      }
      final VideoMetadataWorkEntry? entry = await _entryForWorkRow(row);
      return <VideoMetadataWorkEntry>[if (entry != null) entry];
    }
    final List<VideoMetadataWorkEntry> entries = <VideoMetadataWorkEntry>[];
    for (final VideoMetadataWorkRow row
        in await _db.getAllVideoMetadataWorks()) {
      if (since != null && row.updatedAt <= since) continue;
      final VideoMetadataWorkEntry? entry = await _entryForWorkRow(row);
      if (entry != null) entries.add(entry);
    }
    return entries;
  }

  @override
  Future<List<VideoMetadataWorkEntry>> getVideoMetadataByKeys(
    List<VideoMetadataWorkKey> keys,
  ) async {
    final List<VideoMetadataWorkEntry> entries = <VideoMetadataWorkEntry>[];
    for (final VideoMetadataWorkKey key in keys.toSet()) {
      final VideoMetadataWorkRow? row;
      if (key.bookUid case final String bookUid) {
        row = await _db.getVideoMetadataWorkByBook(bookUid);
      } else {
        final MediaCollectionRow? collection = await _db
            .getMediaCollectionByNaturalKey(
              key.collectionName!,
              key.collectionType!,
            );
        row = collection == null
            ? null
            : await _db.getVideoMetadataWorkByCollection(collection.id);
      }
      final VideoMetadataWorkEntry? entry = row == null
          ? null
          : await _entryForWorkRow(row);
      if (entry != null) entries.add(entry);
    }
    return entries;
  }

  /// 作品行 → wire 条目；键解析不到（悬空合集 / 无 bookUid）、还没刮削（无可用
  /// 身份的骨架，静默跳过）或装载失败（mediaType 损坏，记日志）→ null，跳过而不是
  /// 让整份清单 500。
  Future<VideoMetadataWorkEntry?> _entryForWorkRow(
    VideoMetadataWorkRow row,
  ) async {
    final VideoMetadataWorkKey? key = await metadataWorkKeyOf(_db, row);
    if (key == null) return null;
    final VideoMetadataWork? work;
    try {
      work = await loadVideoMetadataWork(_db, row);
    } on StateError catch (e, stack) {
      engineLog.log('sync.videoMetadata.load', e, stack);
      return null;
    }
    if (work == null) return null;
    return VideoMetadataWorkEntry(
      key: key,
      updatedAt: row.updatedAt,
      lockedFields: <String>[
        for (final VideoMetadataLockableField f in parseLockedFields(
          row.lockedFields,
        ))
          f.name,
      ],
      lookup: await lookupOfWork(_db, row.id),
      work: work,
    );
  }

  Future<VideoMetadataWorkEntry?> _entryForTarget(
    VideoSourceScrapeWork target,
  ) async {
    final VideoMetadataWorkRow? row = target.collection == null
        ? await _db.getVideoMetadataWorkByBook(target.members.single.bookUid)
        : await _db.getVideoMetadataWorkByCollection(target.collection!.id);
    return row == null ? null : _entryForWorkRow(row);
  }

  // ── 7a：在 host 上搜候选 / 重刮 ───────────────────────────────────────────

  @override
  Future<List<VideoMetadataCandidateEntry>> searchVideoMetadataCandidates({
    required VideoMetadataWorkKey key,
    required String query,
  }) async {
    final VideoSourceScrapeTaskController? controller =
        await _scrapeController();
    if (controller == null) return const <VideoMetadataCandidateEntry>[];
    final _PlannedUnitResolution resolved = await _plannedUnitForKey(key);
    final VideoPendingScrapeWork? unit = resolved.unit;
    // 多单元时候选搜索只需要作品形态，取第一个单元的来源设置即可；真正写身份的
    // scrape 才要求唯一。
    final VideoPendingScrapeWork? seed = unit ?? resolved.ambiguous.firstOrNull;
    if (seed == null) return const <VideoMetadataCandidateEntry>[];
    final List<VideoSourceScrapeConfirmationCandidate> candidates =
        await controller.searchManualCandidates(
          source: seed.source,
          workTitle: seed.work.title,
          workStableKey: seed.work.stableKey,
          query: query,
        );
    return <VideoMetadataCandidateEntry>[
      for (final VideoSourceScrapeConfirmationCandidate c in candidates)
        VideoMetadataCandidateEntry(lookup: c.lookup, work: c.work),
    ];
  }

  @override
  Future<VideoMetadataWriteResult> scrapeVideoMetadata({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
  }) async {
    final VideoSourceScrapeTaskController? controller =
        await _scrapeController();
    if (controller == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.notPlanned,
      );
    }
    final _PlannedUnitResolution resolved = await _plannedUnitForKey(key);
    if (resolved.ambiguous.isNotEmpty) {
      return VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.ambiguousWork,
        ambiguousWorks: <VideoMetadataWorkKey>[
          for (final VideoPendingScrapeWork u in resolved.ambiguous)
            VideoMetadataWorkKey.book(u.work.members.single.bookUid),
        ],
      );
    }
    final VideoPendingScrapeWork? unit = resolved.unit;
    if (unit == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.notPlanned,
      );
    }
    final SourceScrapeReport scrapeReport = await controller
        .rescrapeWorkWithLookup(
          source: unit.source,
          workTitle: unit.work.title,
          workStableKey: unit.work.stableKey,
          lookup: lookup,
        );
    // 刮削链的失败不抛、进 report（provider 挂 / 封禁 / 候选被类型门拒）；不能
    // 因为库里还躺着上次的旧行就回 ok（审查 PR#1431 #5）。
    if (scrapeReport.failedWorks > 0 ||
        scrapeReport.errors.isNotEmpty ||
        scrapeReport.succeededWorks == 0) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.scrapeFailed,
      );
    }
    final VideoMetadataWorkEntry? entry = await _entryForTarget(unit.work);
    if (entry == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.scrapeFailed,
      );
    }
    return VideoMetadataWriteResult.ok(entry);
  }

  // ── TMDB 备选排序（Shoko PreferredAlternateOrderingID 的互联面）──────────

  @override
  Future<VideoMetadataEpisodeGroupListing?> listVideoMetadataEpisodeGroups({
    required VideoMetadataWorkKey key,
  }) async {
    final _PlannedUnitResolution resolved = await _plannedUnitForKey(key);
    if (resolved.ambiguous.isNotEmpty) return null;
    final VideoPendingScrapeWork? unit = resolved.unit;
    const VideoMetadataEpisodeGroupListing empty =
        VideoMetadataEpisodeGroupListing(
          groups: <VideoMetadataEpisodeGroupSummary>[],
          current: null,
        );
    if (unit == null) return empty;
    final VideoMetadataWorkRow? row = await _workRowForTarget(unit.work);
    if (row == null || row.mediaType != VideoMetadataMediaKind.tv.name) {
      return empty;
    }
    final VideoMetadataProviderIdentityRow? tmdb =
        (await _db.getVideoMetadataProviderIdentities(workId: row.id))
            .where(
              (VideoMetadataProviderIdentityRow i) =>
                  i.provider == VideoMetadataProviderKind.tmdb.name,
            )
            .firstOrNull;
    final VideoSourceScrapeTaskController? controller =
        await _scrapeController();
    if (tmdb == null || controller == null) {
      return VideoMetadataEpisodeGroupListing(
        groups: const <VideoMetadataEpisodeGroupSummary>[],
        current: row.episodeGroupId,
      );
    }
    return VideoMetadataEpisodeGroupListing(
      groups: await controller.listEpisodeGroups(
        VideoMetadataLookup(
          provider: VideoMetadataProviderKind.tmdb,
          externalId: tmdb.externalId,
          mediaKind: VideoMetadataMediaKind.tv,
        ),
      ),
      current: row.episodeGroupId,
    );
  }

  @override
  Future<VideoMetadataWriteResult> setVideoMetadataEpisodeGroup({
    required VideoMetadataWorkKey key,
    required String? groupId,
  }) async {
    final _PlannedUnitResolution resolved = await _plannedUnitForKey(key);
    if (resolved.ambiguous.isNotEmpty) {
      return VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.ambiguousWork,
        ambiguousWorks: <VideoMetadataWorkKey>[
          for (final VideoPendingScrapeWork u in resolved.ambiguous)
            VideoMetadataWorkKey.book(u.work.members.single.bookUid),
        ],
      );
    }
    final VideoPendingScrapeWork? unit = resolved.unit;
    final VideoMetadataWorkRow? row = unit == null
        ? null
        : await _workRowForTarget(unit.work);
    if (unit == null || row == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.notPlanned,
      );
    }
    // 先把「能不能重刮」判完再落库：控制器没接 / 作品没有身份时回 409，此时
    // 分组锁不能已经写进去——否则对端看到失败、库里却换了 episode_group_id，
    // 下一次任何重刮都按新分组走。
    final VideoSourceScrapeTaskController? controller =
        await _scrapeController();
    if (controller == null || await lookupOfWork(_db, row.id) == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.notPlanned,
      );
    }
    await _runExclusive(
      () => _db.setVideoMetadataWorkEpisodeGroup(row.id, groupId),
    );
    // lookup 自带行上的 episodeGroupId：写完再读，重刮才按新分组走。
    final VideoMetadataLookup? lookup = await lookupOfWork(_db, row.id);
    if (lookup == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.notPlanned,
      );
    }
    return scrapeVideoMetadata(key: key, lookup: lookup);
  }

  Future<VideoMetadataWorkRow?> _workRowForTarget(
    VideoSourceScrapeWork target,
  ) => target.collection == null
      ? _db.getVideoMetadataWorkByBook(target.members.single.bookUid)
      : _db.getVideoMetadataWorkByCollection(target.collection!.id);

  /// 自然键 → 计划器里的作品单元。
  ///
  /// 合集键走 `planScrapeWorksForCollection`（BUG-2433：可能是一个合集级单元，
  /// 也可能是 N 个成员级单元）；单条目键在全部本地视频来源的计划里找
  /// `book:<uid>`。
  Future<_PlannedUnitResolution> _plannedUnitForKey(
    VideoMetadataWorkKey key,
  ) async {
    if (key.isCollection) {
      final MediaCollectionRow? collection = await _db
          .getMediaCollectionByNaturalKey(
            key.collectionName!,
            key.collectionType!,
          );
      if (collection == null) return const _PlannedUnitResolution.none();
      final List<VideoPendingScrapeWork> planned =
          await planScrapeWorksForCollection(_db, collection.id);
      if (planned.isEmpty) return const _PlannedUnitResolution.none();
      if (planned.length == 1) {
        return _PlannedUnitResolution.single(planned.single);
      }
      return _PlannedUnitResolution.ambiguous(planned);
    }
    final String stableKey = 'book:${key.bookUid}';
    final List<SourceLibraryRow> sources = await localVideoScrapeScopes(_db);
    for (final SourceLibraryRow source in sources) {
      for (final VideoSourceScrapeWork work in await VideoSourceWorkPlanner(
        _db,
      ).plan(source)) {
        if (work.stableKey == stableKey) {
          return _PlannedUnitResolution.single(
            VideoPendingScrapeWork(source: source, work: work),
          );
        }
      }
    }
    return const _PlannedUnitResolution.none();
  }

  // ── 7b：接收客户端代刮结果 ────────────────────────────────────────────────

  @override
  Future<VideoMetadataWriteResult> putVideoMetadata({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
    required VideoMetadataWork work,
    bool replaceIdentity = false,
  }) async {
    // 作品形态必须与计划器一致（BUG-2433 / 审查 PR#1431 #2）：一个合集在计划里
    // 可能是 N 个成员级作品，直接按合集单元 apply 会新建合集级作品并**物理删掉**
    // 全部成员作品行。所以先问计划器；多单元 → ambiguousWork 让客户端用户选；
    // 单条目键没进计划（例如 host 上传的散片）才退回按行解析——单条目 apply
    // 只动它自己的作品行。
    final _PlannedUnitResolution resolved = await _plannedUnitForKey(key);
    if (resolved.ambiguous.isNotEmpty) {
      return VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.ambiguousWork,
        ambiguousWorks: <VideoMetadataWorkKey>[
          for (final VideoPendingScrapeWork u in resolved.ambiguous)
            VideoMetadataWorkKey.book(u.work.members.single.bookUid),
        ],
      );
    }
    final VideoSourceScrapeWork? target =
        resolved.unit?.work ??
        (key.isCollection ? null : await resolveMetadataWorkTarget(_db, key));
    if (target == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.notPlanned,
      );
    }
    final VideoMetadataDatabaseStore store = VideoMetadataDatabaseStore(_db);
    // 手动指定的 MAL/TMDB ID 不得静默换源：host 已有主身份且与入站不同，必须由
    // 客户端用户明确说「换」。
    final VideoMetadataLookup? current = await store.confirmedLookup(target);
    if (current != null &&
        !replaceIdentity &&
        (current.provider != lookup.provider ||
            current.externalId != lookup.externalId)) {
      return VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.identity,
        currentLookup: current,
      );
    }
    // 与 host 本地刮削同一道门：清理刮削资料期间拒绝新写入（审查 #7）。
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.scrapeFailed,
      );
    }
    try {
      await _runExclusive(() async {
        await store.apply(target, withLookupIdentity(work, lookup));
      });
    } finally {
      lease.release();
    }
    final VideoMetadataWorkEntry? entry = await _entryForTarget(target);
    if (entry == null) {
      return const VideoMetadataWriteResult.conflict(
        VideoMetadataConflict.notPlanned,
      );
    }
    return VideoMetadataWriteResult.ok(entry);
  }
}

/// [_LocalLibraryHostVideoMetadata._plannedUnitForKey] 的三态结果。
class _PlannedUnitResolution {
  const _PlannedUnitResolution.none()
    : unit = null,
      ambiguous = const <VideoPendingScrapeWork>[];
  const _PlannedUnitResolution.single(VideoPendingScrapeWork this.unit)
    : ambiguous = const <VideoPendingScrapeWork>[];
  const _PlannedUnitResolution.ambiguous(this.ambiguous) : unit = null;

  final VideoPendingScrapeWork? unit;
  final List<VideoPendingScrapeWork> ambiguous;
}
