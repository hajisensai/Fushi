// 视频域：刮削资料 / 元数据 / 相关作品 / 图组 / 下载流水线（God 类拆分 2026-08：part+mixin，仓库 reader_fushi
// part 先例；mixin 是真类成员——可被测试子类 override、虚分派正常
// （extension 方案在此翻车过）；私有 mixin 不进公共 API 面。
part of 'database.dart';

/// 一个文件的一条刮削绑定：绑在哪一集，凭什么绑的（`anidb_match_rating`），当时文件是 AniDB
/// 的哪一集。
typedef ScrapedVideoBinding = ({
  int season,
  int episode,
  String? rating,
  int? anidbEpisodeId,
  String? anidbEpisodeNumber,
});

typedef _BoundVideoEpisode = ({
  int workId,
  int season,
  int episode,
  String bookUid,
  String? rating,
  int? anidbEpisodeId,
  String? anidbEpisodeNumber,
});

/// 分集行 `anidb_match_rating`：按用户指定绑的（引擎侧同值 `kUserVerifiedMatchRating`）。
const String _kPinnedMatchRating = 'userVerified';

/// 分集行 `anidb_match_rating`：当初按用户指定绑的，那条指定已经撤掉 / 换掉。绑定先留着，但它
/// 从此没有任何依据（值同 `TmdbEpisodeMatchRating.none`）：不是用户的选择，也说明不了这个文件
/// 本来是第几季，下一轮照资料重新判。留空做不到这一点——空的是照文件名绑上的，算上一轮的结论。
const String kReleasedVideoMatchRating = 'none';

/// 一条指定从 [from] 改写到了 [to]（见 [FushiDatabase.settleVideoEpisodePins]）。
typedef VideoEpisodePinMove = ({(int, int) from, (int, int) to});

/// 补齐一条指定时给用户的说明。
String videoEpisodePinRepairNote(VideoEpisodePinMove move) =>
    '手动指定的季集记着第 ${move.from.$1} 季第 ${move.from.$2} 集，但以前的版本刮削时把这个文件'
    '绑在了第 ${move.to.$1} 季第 ${move.to.$2} 集；现在按绑着的那一集算。如果前者才是你最后的'
    '选择，请在分集里重新指定一次。';

/// 运行记录里最多留这么多条指定说明。
const int kVideoEpisodePinNoticesKept = 50;

/// 与手动指定有关的说明记成一条运行记录时的 `scope`：刮削记录列表里看得到，不属于任何来源。
const String kVideoEpisodePinNoticeScope = 'pins';

/// 一条与手动指定有关的说明，见 [FushiDatabase.recordVideoEpisodePinNotices]。
typedef VideoEpisodePinNotice = ({String work, String message, String? path});

/// 媒体服务器给分集的 id 的来源名。它标识的是服务器上的条目，不是内容：重建索引、换文件都会给
/// 同一集换一个，所以 id 相同能说明是同一集，不同什么也说明不了。
const String kMediaServerEpisodeIdProvider = 'mediaserver';

/// 集号：各种文字的数字（含全角）与汉字数字。
final RegExp _episodeNumerals = RegExp(
  r'[\p{Nd}〇零一二三四五六七八九十百千两]+',
  unicode: true,
);

final RegExp _notLetters = RegExp(r'[^\p{L}\p{M}]+', unicode: true);

/// 各语言里「第几集」的「集」和跟着它的序数字样，小写。
const Set<String> _episodeWords = <String>{
  // 英 / 法 / 西 / 葡 / 意 / 罗
  'episode', 'episodes', 'ep', 'eps', 'épisode', 'épisodes', 'épi',
  'episodio', 'episódio', 'capítulo', 'capitulo', 'cap', 'puntata',
  'episodul', 'no', 'nr',
  // 德 / 荷 / 北欧
  'folge', 'aflevering', 'afl', 'avsnitt', 'afsnit', 'jakso', 'osa',
  // 波 / 捷 / 斯洛伐克 / 匈 / 克 / 土
  'odcinek', 'odc', 'epizoda', 'epizóda', 'díl', 'diel', 'epizód', 'rész',
  'bölüm', 'bolum',
  // 俄 / 乌 / 保 / 希
  'серия', 'серія', 'эпизод', 'епізод', 'епизод', 'επεισόδιο',
  // 越 / 印尼 / 泰 / 阿 / 希伯来 / 印地
  'tập', 'ตอนที่', 'ตอน', 'الحلقة', 'حلقة', 'פרק', 'एपिसोड',
  // 中 / 日 / 韩
  '第', '话', '話', '集', '回', 'エピソード', '제', '화', '회', '에피소드',
};

/// `Episode 5`、`第五話`、`Folge 5`、`5` 这种只是号码的集名，说明不了是哪一集：去掉集号和各语言的
/// 「集」字样之后什么也不剩。
bool isGenericVideoEpisodeTitle(String title) {
  final List<String> words = title
      .toLowerCase()
      .replaceAll(_episodeNumerals, ' ')
      .split(_notLetters)
      .where((String word) => word.isNotEmpty)
      .toList();
  return words.every(_episodeWords.contains) &&
      (words.isNotEmpty || _episodeNumerals.hasMatch(title));
}

/// 一集现在在卡片上的位置；`rowId` 为 null = 卡片上现在没有那一行。
typedef VideoEpisodePlace = ({int? rowId, (int, int) key});

/// 某一刻卡片上的一集：在哪、是谁。季集号会随卡片换编号，资料源的分集 id 不会，所以留着它才认得
/// 回来（[FushiDatabase.findVideoEpisode]）。进撤销载荷，[toJson] 的字段名不改。
class VideoEpisodeRef {
  const VideoEpisodeRef({
    required this.workId,
    required this.rowId,
    required this.season,
    required this.episode,
    required this.ids,
    this.title,
  });

  final int workId;
  final int rowId;
  final int season;
  final int episode;

  /// 各资料源给这一集的 (provider, id)。
  final Set<(String, String)> ids;

  /// 当时的集名；旧版本的载荷没有。
  final String? title;

  (int, int) get key => (season, episode);

  Map<String, Object?> toJson() => <String, Object?>{
    'work': workId,
    'row': rowId,
    'season': season,
    'episode': episode,
    'ids': <List<String>>[
      for (final (String provider, String id) in ids) <String>[provider, id],
    ],
    'title': ?title,
  };

  /// 认不出来（旧版本的载荷没有这一段）返回 null。
  static VideoEpisodeRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? ids = raw['ids'];
    if (raw['work'] is! num ||
        raw['row'] is! num ||
        raw['season'] is! num ||
        raw['episode'] is! num ||
        ids is! List) {
      return null;
    }
    return VideoEpisodeRef(
      workId: (raw['work'] as num).toInt(),
      rowId: (raw['row'] as num).toInt(),
      season: (raw['season'] as num).toInt(),
      episode: (raw['episode'] as num).toInt(),
      ids: <(String, String)>{
        for (final Object? id in ids)
          if (id is List && id.length == 2) ('${id[0]}', '${id[1]}'),
      },
      title: switch (raw['title']) {
        final String title => title,
        _ => null,
      },
    );
  }
}

/// 全量清理与仍在写入的来源刮削不能并行。
/// 下载任务列表的统一顺序：优先级高的在前，同优先级新建的在前，再按 id 定序。
final List<OrderingTerm Function($VideoDownloadJobsTable)>
_videoDownloadJobOrder = <OrderingTerm Function($VideoDownloadJobsTable)>[
  ($VideoDownloadJobsTable t) => OrderingTerm.desc(t.priority),
  ($VideoDownloadJobsTable t) => OrderingTerm.desc(t.createdAt),
  ($VideoDownloadJobsTable t) => OrderingTerm(expression: t.jobId),
];

/// [_videoDownloadJobOrder] 的内存版（按主键分批取回后重排用）。
int _compareVideoDownloadJobs(VideoDownloadJobRow a, VideoDownloadJobRow b) {
  final int byPriority = b.priority.compareTo(a.priority);
  if (byPriority != 0) return byPriority;
  final int byCreated = b.createdAt.compareTo(a.createdAt);
  if (byCreated != 0) return byCreated;
  return a.jobId.compareTo(b.jobId);
}

/// 文件还没进受管来源的阶段：种子排队中或下载中（BUG-2755）。只是判据的一半，完整
/// 判据见 [VideoDownloadJobPlacement.filesOutsideManagedSource]。
const List<String> _videoDownloadPreOrganizeStages = <String>[
  VideoDownloadJobStage.enqueue,
  VideoDownloadJobStage.download,
];

/// 整理还没做完的阶段（BUG-2755）。只是判据的一半，完整判据见
/// [VideoDownloadJobPlacement.targetSourceRebindable]。
const List<String> _videoDownloadPreSourceStages = <String>[
  VideoDownloadJobStage.enqueue,
  VideoDownloadJobStage.download,
  VideoDownloadJobStage.organize,
];

/// 下载任务的文件此刻落没落进受管来源——订阅改目标来源、来源失效改绑都只看这里
/// （BUG-2755；边下边播 `design-b3-n1-play-while-dl`）。
///
/// 阶段本身不够：边下边播提前入库过的任务（`imported_early_at` 非空）仍停在
/// `download` 阶段被跟踪进度，文件却已改名进了来源。行上的判据与 SQL 判据
/// （[VideoDownloadJobPlacementColumns]）成对写在这里，消费端不再自己拼阶段表。
extension VideoDownloadJobPlacement on VideoDownloadJobRow {
  /// 文件还没进受管来源：入队 / 下载中，且没提前入库。改订阅目标来源只带走这些任务
  /// ——已进整理（或已提前入库）的任务可能已把文件改名进旧来源，中途换根会拆散它。
  bool get filesOutsideManagedSource =>
      importedEarlyAt == null &&
      _videoDownloadPreOrganizeStages.contains(stage);

  /// 目标来源失效时还能重绑到别的来源：整理没做完、文件还没最终落进来源目录，且没
  /// 提前入库。来源都没了，整理只能在新来源里重来；提前入库过的文件已在旧来源里，
  /// 重绑只会让整理去新来源找不存在的文件。
  bool get targetSourceRebindable =>
      importedEarlyAt == null && _videoDownloadPreSourceStages.contains(stage);
}

/// [VideoDownloadJobPlacement] 的 SQL 版（同一判据，查询 / 批量改写用）。
extension VideoDownloadJobPlacementColumns on $VideoDownloadJobsTable {
  /// 见 [VideoDownloadJobPlacement.filesOutsideManagedSource]。
  Expression<bool> get filesOutsideManagedSource =>
      importedEarlyAt.isNull() &
      stage.isInKeys(_videoDownloadPreOrganizeStages);

  /// 见 [VideoDownloadJobPlacement.targetSourceRebindable]。
  Expression<bool> get targetSourceRebindable =>
      importedEarlyAt.isNull() & stage.isInKeys(_videoDownloadPreSourceStages);
}

class VideoScrapeRecordsBusyException implements Exception {
  const VideoScrapeRecordsBusyException();

  @override
  String toString() => 'VideoScrapeRecordsBusyException';
}

/// 刮削资料从属行（身份 / 职员表 / 图片）的一批归属：作品、季、集、人物、角色。
class VideoMetadataOwners {
  const VideoMetadataOwners({
    this.workIds = const <int>{},
    this.seasonIds = const <int>{},
    this.episodeIds = const <int>{},
    this.personKeys = const <String>{},
    this.characterKeys = const <String>{},
  });

  final Set<int> workIds;
  final Set<int> seasonIds;
  final Set<int> episodeIds;
  final Set<String> personKeys;
  final Set<String> characterKeys;

  bool get isEmpty =>
      workIds.isEmpty &&
      seasonIds.isEmpty &&
      episodeIds.isEmpty &&
      personKeys.isEmpty &&
      characterKeys.isEmpty;

  /// 对每种非空的归属交出「这一行归它们」的条件（逐列一条，各走各的索引）。
  void _forEach(
    Expression<int> workId,
    Expression<int> seasonId,
    Expression<int> episodeId,
    Expression<String>? personKey,
    Expression<String>? characterKey,
    void Function(Expression<bool> owned) visit,
  ) {
    if (workIds.isNotEmpty) visit(workId.isInKeys(workIds));
    if (seasonIds.isNotEmpty) visit(seasonId.isInKeys(seasonIds));
    if (episodeIds.isNotEmpty) visit(episodeId.isInKeys(episodeIds));
    if (personKeys.isNotEmpty) visit(personKey!.isInKeys(personKeys));
    if (characterKeys.isNotEmpty) {
      visit(characterKey!.isInKeys(characterKeys));
    }
  }
}

mixin _FushiDbVideoDomain
    on _$FushiDatabase, _FushiDbLibrary, _FushiDbTagsSync {
  // ── video_scrape_meta（条目刮削资料，v54）─────────────────────────

  /// 写入/覆盖一本视频的刮削资料（bookUid 主键，重刮即覆盖）。
  Future<void> upsertVideoScrapeMeta(VideoScrapeMetaCompanion meta) =>
      upsertVideoScrapeMetas(<VideoScrapeMetaCompanion>[meta]);

  /// [upsertVideoScrapeMeta] 的批量版。
  Future<void> upsertVideoScrapeMetas(
    List<VideoScrapeMetaCompanion> metas,
  ) async {
    if (metas.isEmpty) return;
    await batch(
      (Batch b) => b.insertAllOnConflictUpdate(videoScrapeMeta, metas),
    );
  }

  /// 取单本刮削资料；未刮过返回 null。
  Future<VideoScrapeMetaRow?> getVideoScrapeMeta(String bookUid) =>
      (select(videoScrapeMeta)
            ..where(($VideoScrapeMetaTable t) => t.bookUid.equals(bookUid)))
          .getSingleOrNull();

  /// 批量取多本的刮削资料（bookUid → 行；未刮过的不在表里）。详情页一次取完一部
  /// 作品所有成员，替代逐本 [getVideoScrapeMeta] 的 N+1（打开系列详情页时一集一次
  /// 往返）。按 SQLite 参数上限分块。
  Future<Map<String, VideoScrapeMetaRow>> getVideoScrapeMetaForBooks(
    Iterable<String> bookUids,
  ) async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    final Map<String, VideoScrapeMetaRow> result =
        <String, VideoScrapeMetaRow>{};
    const int chunk = 500;
    for (int i = 0; i < uids.length; i += chunk) {
      final List<String> part = uids.sublist(
        i,
        i + chunk > uids.length ? uids.length : i + chunk,
      );
      final List<VideoScrapeMetaRow> rows = await (select(
        videoScrapeMeta,
      )..where(($VideoScrapeMetaTable t) => t.bookUid.isInKeys(part))).get();
      for (final VideoScrapeMetaRow row in rows) {
        result[row.bookUid] = row;
      }
    }
    return result;
  }

  /// 已刮削过的 bookUid 集合。自动刮削扫描用它一次性排除已刮的，避免逐本查询
  /// （N+1）。返回 Set 供 O(1) 判断。
  Future<Set<String>> scrapedVideoBookUids() async {
    final List<VideoScrapeMetaRow> rows = await select(videoScrapeMeta).get();
    return <String>{for (final VideoScrapeMetaRow r in rows) r.bookUid};
  }

  /// 删除单本刮削资料（用户「重新刮削」前先清，或纠错后作废）。
  Future<void> deleteVideoScrapeMeta(String bookUid) =>
      deleteVideoScrapeMetas(<String>[bookUid]);

  /// [deleteVideoScrapeMeta] 的批量版，返回删掉的行数。
  Future<int> deleteVideoScrapeMetas(Iterable<String> bookUids) => (delete(
    videoScrapeMeta,
  )..where(($VideoScrapeMetaTable t) => t.bookUid.isInKeys(bookUids))).go();

  /// 全量条目刮削资料（TODO-2486 视频首页年份筛选）。库页一次拉全表内存建
  /// uid → 行映射，替代逐本 [getVideoScrapeMeta] 的 N+1。
  Future<List<VideoScrapeMetaRow>> getAllVideoScrapeMeta() =>
      select(videoScrapeMeta).get();

  // ── collection_scrape_meta（合集级刮削资料，schema v64 / BUG-1310）────────

  /// 写入/覆盖合集刮削资料（同 collectionId 覆盖，重刮即替换）。
  Future<void> upsertCollectionScrapeMeta(CollectionScrapeMetaCompanion meta) =>
      upsertCollectionScrapeMetas(<CollectionScrapeMetaCompanion>[meta]);

  /// [upsertCollectionScrapeMeta] 的批量版。
  Future<void> upsertCollectionScrapeMetas(
    List<CollectionScrapeMetaCompanion> metas,
  ) async {
    if (metas.isEmpty) return;
    await batch(
      (Batch b) => b.insertAllOnConflictUpdate(collectionScrapeMeta, metas),
    );
  }

  /// [collectionIds] 里已有刮削资料行的那些。
  Future<Set<int>> collectionIdsWithScrapeMeta(
    Iterable<int> collectionIds,
  ) async =>
      (await (selectOnly(collectionScrapeMeta)
                ..addColumns(<Expression<Object>>[
                  collectionScrapeMeta.collectionId,
                ])
                ..where(
                  collectionScrapeMeta.collectionId.isInKeys(collectionIds),
                ))
              .map(
                (TypedResult r) => r.read(collectionScrapeMeta.collectionId)!,
              )
              .get())
          .toSet();

  /// 取合集刮削资料；未刮过返回 null（详情页据此回落到「只有标题 + 进度」的旧形态）。
  Future<CollectionScrapeMetaRow?> getCollectionScrapeMeta(int collectionId) =>
      (select(collectionScrapeMeta)..where(
            ($CollectionScrapeMetaTable t) =>
                t.collectionId.equals(collectionId),
          ))
          .getSingleOrNull();

  /// 监听单个合集的刮削资料。详情页据此在刮削落库后自动重建 hero，无需手动刷新
  /// （与合集封面同一次写入事务，用户点「使用」后资料与背景图一起出现）。
  Stream<CollectionScrapeMetaRow?> watchCollectionScrapeMeta(
    int collectionId,
  ) =>
      (select(collectionScrapeMeta)..where(
            ($CollectionScrapeMetaTable t) =>
                t.collectionId.equals(collectionId),
          ))
          .watchSingleOrNull();

  /// 全量合集刮削资料（TODO-2486 视频首页 hero 轮播：backdrop / 简介 / airDate）。
  /// 首页一次拉全表内存建 collectionId → 行映射，替代逐合集查询的 N+1。
  Future<List<CollectionScrapeMetaRow>> getAllCollectionScrapeMeta() =>
      select(collectionScrapeMeta).get();

  /// 删除合集刮削资料（「重新刮削」前先清，或纠错后作废）。
  Future<void> deleteCollectionScrapeMeta(int collectionId) =>
      (delete(collectionScrapeMeta)..where(
            ($CollectionScrapeMetaTable t) =>
                t.collectionId.equals(collectionId),
          ))
          .go();

  // ── collection_relations（合集相关作品，schema v66 / TODO-2484）──────

  /// 整体替换某合集的相关作品边（重刮即替换）。
  ///
  /// 事务内 delete + insert 而非逐条 upsert：关系列表来自源的一次完整响应，
  /// 逐条 upsert 会留下上次刮削已不存在的残边（源侧撤销的关联永远删不掉）。
  Future<void> replaceCollectionRelations(
    int collectionId,
    List<CollectionRelationsCompanion> relations,
  ) => transaction(() async {
    await (delete(collectionRelations)..where(
          ($CollectionRelationsTable t) => t.collectionId.equals(collectionId),
        ))
        .go();
    for (final CollectionRelationsCompanion c in relations) {
      await into(collectionRelations).insert(c);
    }
  });

  /// 按展示顺序（sortIndex → id）列出某合集的相关作品。
  Future<List<CollectionRelationRow>> getCollectionRelations(
    int collectionId,
  ) =>
      (select(collectionRelations)
            ..where(
              ($CollectionRelationsTable t) =>
                  t.collectionId.equals(collectionId),
            )
            ..orderBy([
              ($CollectionRelationsTable t) =>
                  OrderingTerm(expression: t.sortIndex),
              ($CollectionRelationsTable t) => OrderingTerm(expression: t.id),
            ]))
          .get();

  /// 监听某合集的相关作品（详情页据此在刮削落库后自动出现该区块）。
  Stream<List<CollectionRelationRow>> watchCollectionRelations(
    int collectionId,
  ) =>
      (select(collectionRelations)
            ..where(
              ($CollectionRelationsTable t) =>
                  t.collectionId.equals(collectionId),
            )
            ..orderBy([
              ($CollectionRelationsTable t) =>
                  OrderingTerm(expression: t.sortIndex),
              ($CollectionRelationsTable t) => OrderingTerm(expression: t.id),
            ]))
          .watch();

  /// 删除某合集的全部相关作品边（「重新刮削」前先清，或纠错后作废）。
  Future<void> deleteCollectionRelations(int collectionId) =>
      (delete(collectionRelations)..where(
            ($CollectionRelationsTable t) =>
                t.collectionId.equals(collectionId),
          ))
          .go();

  /// 升级绑定：把一条纯刮削目标边绑定为本地合集（[targetCollectionId] 传 null
  /// 即解绑退回纯刮削态）。目标只能有一个（v162 CHECK），同时清掉单视频目标。
  Future<void> bindCollectionRelationTarget(
    int relationId,
    int? targetCollectionId,
  ) =>
      (update(
        collectionRelations,
      )..where(($CollectionRelationsTable t) => t.id.equals(relationId))).write(
        CollectionRelationsCompanion(
          targetCollectionId: Value<int?>(targetCollectionId),
          targetBookUid: const Value<String?>(null),
        ),
      );

  /// 删掉**单视频起点**（v162）是 [bookUids] 的全部相关作品行。
  Future<int> deleteVideoBookRelations(Iterable<String> bookUids) => (delete(
    collectionRelations,
  )..where((t) => t.bookUid.isInKeys(bookUids))).go();

  /// 按展示顺序（sortIndex → id）列出**单视频起点**（v162：挂在单个视频上的
  /// 作品，散装电影）[bookUid] 的相关作品。
  Future<List<CollectionRelationRow>> getVideoBookRelations(String bookUid) =>
      (select(collectionRelations)
            ..where(($CollectionRelationsTable t) => t.bookUid.equals(bookUid))
            ..orderBy([
              ($CollectionRelationsTable t) =>
                  OrderingTerm(expression: t.sortIndex),
              ($CollectionRelationsTable t) => OrderingTerm(expression: t.id),
            ]))
          .get();

  /// [replaceSourceCollectionRelations] 的单视频起点版（v162）：整体替换单视频
  /// [bookUid] 来自 [source] 的相关作品边，别的源的行不动。
  Future<void> replaceSourceVideoBookRelations(
    String bookUid,
    String source,
    List<CollectionRelationsCompanion> relations,
  ) => transaction(() async {
    await (delete(collectionRelations)..where(
          ($CollectionRelationsTable t) =>
              t.bookUid.equals(bookUid) & t.source.equals(source),
        ))
        .go();
    for (final CollectionRelationsCompanion c in relations) {
      await into(collectionRelations).insert(c);
    }
  });

  /// [bindCollectionRelationsBySubject] 的单视频目标版（v162）：把指向
  /// `(source, subjectId)`、尚未绑定的纯刮削边绑定到本地单视频 [targetBookUid]
  /// （散装电影入库 / 刮削完成时调）。起点就是该视频自己的边不绑（自环）。
  /// 返回绑定的行数。
  Future<int> bindCollectionRelationsBySubjectToVideo(
    String source,
    String subjectId,
    String targetBookUid,
  ) =>
      (update(collectionRelations)..where(
            ($CollectionRelationsTable t) =>
                t.source.equals(source) &
                t.subjectId.equals(subjectId) &
                t.targetCollectionId.isNull() &
                t.targetBookUid.isNull() &
                (t.bookUid.isNull() | t.bookUid.equals(targetBookUid).not()),
          ))
          .write(
            CollectionRelationsCompanion(
              targetBookUid: Value<String?>(targetBookUid),
            ),
          );

  /// 反查：已把 (source, subjectId) 刮成资料的本地合集 id 列表（抓取层用它把
  /// 「纯刮削目标」自动升级绑定为本地合集）。
  Future<List<int>> collectionIdsByScrapeSubject(
    String source,
    String subjectId,
  ) async {
    final List<CollectionScrapeMetaRow> rows =
        await (select(collectionScrapeMeta)..where(
              ($CollectionScrapeMetaTable t) =>
                  t.source.equals(source) & t.subjectId.equals(subjectId),
            ))
            .get();
    return <int>[for (final CollectionScrapeMetaRow r in rows) r.collectionId];
  }

  /// 整体替换某合集**来自 [source] 这一个源**的相关作品边（作品资料写库时按主源
  /// 的完整关系列表替换）。只动该源的行：`local`（按季拆分建的前后作）与别的源
  /// 留下的行不受影响；该源本轮已不存在的关系随之删除，重刮不重复、不残留。
  Future<void> replaceSourceCollectionRelations(
    int collectionId,
    String source,
    List<CollectionRelationsCompanion> relations,
  ) => transaction(() async {
    await (delete(collectionRelations)..where(
          ($CollectionRelationsTable t) =>
              t.collectionId.equals(collectionId) & t.source.equals(source),
        ))
        .go();
    for (final CollectionRelationsCompanion c in relations) {
      await into(collectionRelations).insertOnConflictUpdate(c);
    }
  });

  /// 升级绑定（批量）：把指向 `(source, subjectId)`、尚未绑定的纯刮削边绑定到本地
  /// 合集 [targetCollectionId]（目标作品入库 / 刮削完成时调）。起点就是目标合集
  /// 自己的边不绑（自环）。返回绑定的行数。
  Future<int> bindCollectionRelationsBySubject(
    String source,
    String subjectId,
    int targetCollectionId,
  ) =>
      (update(collectionRelations)..where(
            ($CollectionRelationsTable t) =>
                t.source.equals(source) &
                t.subjectId.equals(subjectId) &
                t.targetCollectionId.isNull() &
                t.targetBookUid.isNull() &
                (t.collectionId.isNull() |
                    t.collectionId.equals(targetCollectionId).not()),
          ))
          .write(
            CollectionRelationsCompanion(
              targetCollectionId: Value<int?>(targetCollectionId),
            ),
          );

  /// 全部相关作品边（作品图快照整表一次读，按 collectionId → sortIndex → id）。
  Future<List<CollectionRelationRow>> getAllCollectionRelations() =>
      (select(collectionRelations)..orderBy([
            ($CollectionRelationsTable t) =>
                OrderingTerm(expression: t.collectionId),
            ($CollectionRelationsTable t) =>
                OrderingTerm(expression: t.sortIndex),
            ($CollectionRelationsTable t) => OrderingTerm(expression: t.id),
          ]))
          .get();

  // ── media_images（媒体附加图组，schema v68 / Jellyfin 图组对齐）──────

  /// 整体替换某合集**刮削所属**的附加图组（重刮即替换；空列表 = 清空）。刮削口径：
  /// 只由视频刮削写回调用。
  ///
  /// 事务内 delete + insert（与 [replaceCollectionRelations] 同理由）：图组来自
  /// 源的一次完整响应，逐条 upsert 会留下上次刮削已不存在的残图行。只删
  /// [MediaImageKind.scrapeOwned] 的种类：原盘盘面图（[MediaImageKind.discArt] /
  /// [MediaImageKind.discCover]）由源库扫描写入，重刮不能把它清掉。
  ///
  /// v187 段 8 来源锁：某种图里已有用户亲手选的（`user_chosen`，[setUserMediaImage]）
  /// 时，这一种整组让路——旧行不删、[images] 里这一种的行不插；其余种类照常替换。
  /// 查锁与替换在同一个事务里，与用户的并发换图不会互相踩掉。
  Future<void> replaceMediaImagesForCollection(
    int collectionId,
    List<MediaImagesCompanion> images,
  ) => _replaceScrapedMediaImages(
    ($MediaImagesTable t) => t.collectionId.equals(collectionId),
    images,
  );

  /// 整体替换某视频刮削所属的附加图组（散装电影 / 分集刮削用；空列表 = 清空），口径
  /// （含 v187 段 8 来源锁）同 [replaceMediaImagesForCollection]。
  Future<void> replaceMediaImagesForBook(
    String bookUid,
    List<MediaImagesCompanion> images,
  ) => _replaceScrapedMediaImages(
    ($MediaImagesTable t) => t.bookUid.equals(bookUid),
    images,
  );

  Future<void> _replaceScrapedMediaImages(
    Expression<bool> Function($MediaImagesTable t) owner,
    List<MediaImagesCompanion> images,
  ) => transaction(() async {
    final Set<String> locked = await _userChosenMediaImageKinds(owner);
    await (delete(mediaImages)..where(
          ($MediaImagesTable t) =>
              owner(t) &
              _scrapeOwnedKind(t) &
              (locked.isEmpty
                  ? const Constant<bool>(true)
                  : t.kind.isNotInKeys(locked)),
        ))
        .go();
    for (final MediaImagesCompanion c in images) {
      if (locked.contains(c.kind.value)) continue;
      await into(
        mediaImages,
      ).insert(c.copyWith(userChosen: const Value<bool>(false)));
    }
  });

  Future<Set<String>> _userChosenMediaImageKinds(
    Expression<bool> Function($MediaImagesTable t) owner,
  ) async => <String>{
    for (final MediaImageRow row
        in await (select(mediaImages)..where(
              ($MediaImagesTable t) => owner(t) & t.userChosen.equals(true),
            ))
            .get())
      row.kind,
  };

  Expression<bool> _mediaImageOwner(
    $MediaImagesTable t, {
    int? collectionId,
    String? bookUid,
  }) {
    if ((collectionId == null) == (bookUid == null)) {
      throw ArgumentError('exactly one of collectionId / bookUid is required');
    }
    return collectionId != null
        ? t.collectionId.equals(collectionId)
        : t.bookUid.equals(bookUid!);
  }

  /// 用户口径（v187 段 8 来源锁）：把合集（[collectionId]）或视频（[bookUid]，二选一）的
  /// [kind] 图换成 [path] 这一张（position 0，替换这一种的全部旧行，刮削的也换），并上锁
  /// ——之后的刮削整组重写跳过这一种。[sourceUrl] = 在线图 / 链接的原地址（本地图为
  /// null）。
  ///
  /// [materialize] 让 [path] 指着的文件就位，在改行之后、同一个事务里跑（与
  /// `replaceItemImageSlot` 同理：改行先拿到写锁，受管文件回收器插不进「文件就位」与
  /// 「行指着它」之间）；它抛错整个事务回滚，旧图不动。被换下的旧文件不由这里删：库触发器
  /// 释放引用，引用数归零后由唯一回收器 `ManagedFileKeeper` 删（第 3 批 D3）。
  Future<void> setUserMediaImage({
    int? collectionId,
    String? bookUid,
    required MediaImageKind kind,
    required StoredPath path,
    String? sourceUrl,
    Future<void> Function()? materialize,
  }) => transaction(() async {
    await (delete(mediaImages)..where(
          ($MediaImagesTable t) =>
              _mediaImageOwner(
                t,
                collectionId: collectionId,
                bookUid: bookUid,
              ) &
              t.kind.equals(kind.dbValue),
        ))
        .go();
    await into(mediaImages).insert(
      MediaImagesCompanion.insert(
        collectionId: Value<int?>(collectionId),
        bookUid: Value<String?>(bookUid),
        kind: kind.dbValue,
        path: path,
        sourceUrl: Value<String?>(sourceUrl),
        userChosen: const Value<bool>(true),
      ),
    );
    if (materialize != null) await materialize();
  });

  /// 用户口径（v187 段 8）：移除合集 / 视频的 [kind] 图里用户选的那张并解锁（刮削的图
  /// 不在这里删——它们归刮削管，下一次刮削整组重写）。文件随行进受管文件账本的回收。
  /// 返回删了几行。
  Future<int> clearUserMediaImage({
    int? collectionId,
    String? bookUid,
    required MediaImageKind kind,
  }) =>
      (delete(mediaImages)..where(
            ($MediaImagesTable t) =>
                _mediaImageOwner(
                  t,
                  collectionId: collectionId,
                  bookUid: bookUid,
                ) &
                t.kind.equals(kind.dbValue) &
                t.userChosen.equals(true),
          ))
          .go();

  Expression<bool> _scrapeOwnedKind($MediaImagesTable t) =>
      t.kind.isInKeys(<String>[
        for (final MediaImageKind kind in MediaImageKind.scrapeOwned)
          kind.dbValue,
      ]);

  /// 设置某合集的一张原盘盘面图（[kind] 只能是 [MediaImageKind.discArt] /
  /// [MediaImageKind.discCover]，每合集每种一张）：替换旧行，`sourceUrl` 为 null。
  Future<void> setCollectionDiscImage(
    int collectionId,
    MediaImageKind kind,
    StoredPath path,
  ) {
    if (kind != MediaImageKind.discArt && kind != MediaImageKind.discCover) {
      throw ArgumentError.value(kind, 'kind', 'not a disc image kind');
    }
    return transaction(() async {
      await (delete(mediaImages)..where(
            ($MediaImagesTable t) =>
                t.collectionId.equals(collectionId) &
                t.kind.equals(kind.dbValue),
          ))
          .go();
      await into(mediaImages).insert(
        MediaImagesCompanion.insert(
          collectionId: Value<int?>(collectionId),
          kind: kind.dbValue,
          path: path,
        ),
      );
    });
  }

  /// 某合集的附加图组（kind 组内按 position 升序，backdrop 轮换序即此序）。
  Future<List<MediaImageRow>> getMediaImagesForCollection(int collectionId) =>
      (select(mediaImages)
            ..where(
              ($MediaImagesTable t) => t.collectionId.equals(collectionId),
            )
            ..orderBy([
              ($MediaImagesTable t) => OrderingTerm(expression: t.kind),
              ($MediaImagesTable t) => OrderingTerm(expression: t.position),
            ]))
          .get();

  /// 某视频的附加图组。
  Future<List<MediaImageRow>> getMediaImagesForBook(String bookUid) =>
      (select(mediaImages)
            ..where(($MediaImagesTable t) => t.bookUid.equals(bookUid))
            ..orderBy([
              ($MediaImagesTable t) => OrderingTerm(expression: t.kind),
              ($MediaImagesTable t) => OrderingTerm(expression: t.position),
            ]))
          .get();

  /// 某一种附加图的全部行（如首页只要原盘竖版盘面图时，不必拉整表）。
  Future<List<MediaImageRow>> getMediaImagesOfKind(MediaImageKind kind) =>
      (select(mediaImages)
            ..where(($MediaImagesTable t) => t.kind.equals(kind.dbValue))
            ..orderBy([
              ($MediaImagesTable t) => OrderingTerm(expression: t.position),
            ]))
          .get();

  /// 全表附加图组（库页/首页批量预取，替代逐归属查询的 N+1；调用方按
  /// collectionId / bookUid 内存分组）。
  /// 排序与 [compareMediaImagesForDisplay] 同一口径（id 兜底，同位次也有确定顺序，
  /// 库页增量重读才能与整表重读逐项一致）。
  Future<List<MediaImageRow>> getAllMediaImages() =>
      (select(mediaImages)..orderBy([
            ($MediaImagesTable t) => OrderingTerm(expression: t.kind),
            ($MediaImagesTable t) => OrderingTerm(expression: t.position),
            ($MediaImagesTable t) => OrderingTerm(expression: t.id),
          ]))
          .get();

  // ── video metadata（schema v69 / 来源规范刮削）────────────────────

  /// 新增或更新一部规范作品并返回稳定行 id。调用方必须提供 collectionId/bookUid
  /// 之一；DB CHECK 再锁死「恰好一个」的最终不变量。
  Future<int> upsertVideoMetadataWork(VideoMetadataWorksCompanion work) async {
    final List<Column<Object>> conflictTarget;
    if (work.collectionId.present && work.collectionId.value != null) {
      conflictTarget = <Column<Object>>[videoMetadataWorks.collectionId];
    } else if (work.bookUid.present && work.bookUid.value != null) {
      conflictTarget = <Column<Object>>[videoMetadataWorks.bookUid];
    } else if (work.id.present) {
      conflictTarget = <Column<Object>>[videoMetadataWorks.id];
    } else {
      throw ArgumentError(
        'VideoMetadataWorksCompanion must identify a collection or book',
      );
    }
    await into(
      videoMetadataWorks,
    ).insert(work, onConflict: DoUpdate((_) => work, target: conflictTarget));
    if (work.collectionId.present && work.collectionId.value != null) {
      final VideoMetadataWorkRow? row = await getVideoMetadataWorkByCollection(
        work.collectionId.value!,
      );
      if (row != null) return row.id;
    }
    if (work.bookUid.present && work.bookUid.value != null) {
      final VideoMetadataWorkRow? row = await getVideoMetadataWorkByBook(
        work.bookUid.value!,
      );
      if (row != null) return row.id;
    }
    if (work.id.present) {
      final VideoMetadataWorkRow? row =
          await (select(videoMetadataWorks)..where(
                ($VideoMetadataWorksTable t) => t.id.equals(work.id.value),
              ))
              .getSingleOrNull();
      if (row != null) return row.id;
    }
    throw StateError('upserted video metadata work cannot be read back');
  }

  /// 刮削资料认出的「这部视频是哪部剧的」：book_uid → 剧名。作品行直接挂在视频上的电视作品，以及按集绑定
  /// （`video_metadata_episodes.book_uid`）到的作品；两者都有时以前者为准。
  Future<Map<String, String>> getVideoShowTitlesByBook() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT e.book_uid AS uid, w.title AS title '
      'FROM video_metadata_episodes e '
      'JOIN video_metadata_seasons s ON s.id = e.season_id '
      'JOIN video_metadata_works w ON w.id = s.work_id '
      "WHERE e.book_uid IS NOT NULL AND w.media_type = 'tv' "
      'UNION ALL '
      'SELECT w.book_uid AS uid, w.title AS title '
      'FROM video_metadata_works w '
      "WHERE w.book_uid IS NOT NULL AND w.media_type = 'tv'",
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        videoMetadataEpisodes,
        videoMetadataSeasons,
        videoMetadataWorks,
      },
    ).get();
    return <String, String>{
      for (final QueryRow r in rows)
        r.read<String>('uid'): r.read<String>('title'),
    };
  }

  /// 批量新建作品行（归属此刻都还没有作品；已有的唯一键冲突抛出）。id 用
  /// [getVideoMetadataWorksFor] 读回。
  Future<void> insertVideoMetadataWorks(
    List<VideoMetadataWorksCompanion> works,
  ) => batch((Batch b) => b.insertAll(videoMetadataWorks, works));

  /// 删掉直接挂在 [bookUids] 这些视频上的作品行，返回删掉的行数。
  Future<int> deleteVideoMetadataWorksOfBooks(Iterable<String> bookUids) =>
      (delete(videoMetadataWorks)..where(
            ($VideoMetadataWorksTable t) => t.bookUid.isInKeys(bookUids),
          ))
          .go();

  /// 归属在 [collectionIds] 任一合集或 [bookUids] 任一视频上的作品行，一次取齐。
  Future<List<VideoMetadataWorkRow>> getVideoMetadataWorksFor({
    required Iterable<int> collectionIds,
    required Iterable<String> bookUids,
  }) =>
      (select(videoMetadataWorks)..where(
            ($VideoMetadataWorksTable t) =>
                t.collectionId.isInKeys(collectionIds) |
                t.bookUid.isInKeys(bookUids),
          ))
          .get();

  Future<VideoMetadataWorkRow?> getVideoMetadataWorkByCollection(
    int collectionId,
  ) =>
      (select(videoMetadataWorks)..where(
            ($VideoMetadataWorksTable t) => t.collectionId.equals(collectionId),
          ))
          .getSingleOrNull();

  /// 合集在界面上对应的作品资料（只读）。
  ///
  /// 刮削计划器对合集有两种合法表示：多成员合集整体是一部作品（行挂在合集
  /// 上），单成员合集按单集刮（行挂在那一集的 bookUid 上）。只按合集查会让
  /// 「刚下完第一集」的剧集页一直显示「尚未刮削」——资料其实已经在库。所以：
  /// 合集行优先；没有时，视频成员上**恰好一条**作品行就是它。多条（按集各自
  /// 刮的播放列表）不猜，返回 null。
  ///
  /// 写路径（upsert 回读、索引器判断合集行在不在）仍用
  /// [getVideoMetadataWorkByCollection]，不能换成这里。
  Future<VideoMetadataWorkRow?> resolveVideoMetadataWorkForCollection(
    int collectionId,
  ) async {
    final VideoMetadataWorkRow? own = await getVideoMetadataWorkByCollection(
      collectionId,
    );
    if (own != null) return own;
    final List<VideoMetadataWorkRow> memberWorks =
        await (select(videoMetadataWorks).join(<Join>[
              innerJoin(
                mediaCollectionItems,
                mediaCollectionItems.entryKey.equalsExp(
                      videoMetadataWorks.bookUid,
                    ) &
                    mediaCollectionItems.collectionId.equals(collectionId) &
                    mediaCollectionItems.mediaType.equals('video'),
              ),
            ])..limit(2))
            .map((TypedResult row) => row.readTable(videoMetadataWorks))
            .get();
    return memberWorks.length == 1 ? memberWorks.single : null;
  }

  Future<VideoMetadataWorkRow?> getVideoMetadataWorkByBook(String bookUid) =>
      (select(videoMetadataWorks)
            ..where(($VideoMetadataWorksTable t) => t.bookUid.equals(bookUid)))
          .getSingleOrNull();

  /// 改作品行的 `updatedAt`。
  Future<void> setVideoMetadataWorkUpdatedAt(int workId, int updatedAt) async {
    await (update(videoMetadataWorks)
          ..where(($VideoMetadataWorksTable t) => t.id.equals(workId)))
        .write(VideoMetadataWorksCompanion(updatedAt: Value<int>(updatedAt)));
  }

  /// 用户选定的 TMDB 备选排序（`episode_group_id`；`null` = TMDB 默认排序），
  /// 同时把 `episodeGroup` 加进字段锁——之后刮削不再用自动挑的分组覆盖它
  /// （Shoko `PreferredAlternateOrderingID`）。锁字段名与
  /// `VideoMetadataLockableField.episodeGroup.name` 同一 wire 值。
  Future<void> setVideoMetadataWorkEpisodeGroup(
    int workId,
    String? episodeGroupId,
  ) async {
    final VideoMetadataWorkRow? row = await getVideoMetadataWorkById(workId);
    if (row == null) return;
    final List<String> locked = <String>[
      for (final String part in (row.lockedFields ?? '').split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
    if (!locked.contains('episodeGroup')) locked.add('episodeGroup');
    await (update(
      videoMetadataWorks,
    )..where(($VideoMetadataWorksTable t) => t.id.equals(workId))).write(
      VideoMetadataWorksCompanion(
        episodeGroupId: Value<String?>(episodeGroupId),
        lockedFields: Value<String?>(locked.join(',')),
      ),
    );
  }

  /// 写作品级字段锁（schema v99）。`null` = 清空全部锁。锁是纯用户意图，独立于
  /// 刮削产物，所以是自己的原语而不是 `upsertVideoMetadataWork` 的一个字段。
  Future<void> setVideoMetadataWorkLockedFields(
    int workId,
    String? lockedFields,
  ) async {
    await (update(
      videoMetadataWorks,
    )..where(($VideoMetadataWorksTable t) => t.id.equals(workId))).write(
      VideoMetadataWorksCompanion(lockedFields: Value<String?>(lockedFields)),
    );
  }

  Future<VideoMetadataWorkRow?> getVideoMetadataWorkById(int workId) =>
      (select(videoMetadataWorks)
            ..where(($VideoMetadataWorksTable t) => t.id.equals(workId)))
          .getSingleOrNull();

  /// Resolves a canonical work from the confirmed provider identity used by
  /// discovery/download subscriptions. Only work-level identities qualify;
  /// season/episode/person identities may reuse the same external id without
  /// owning the collection that contains local episodes.
  Future<VideoMetadataWorkRow?> getVideoMetadataWorkByProviderIdentity({
    required String provider,
    required String externalId,
  }) async {
    final List<VideoMetadataProviderIdentityRow> identities =
        await (select(videoMetadataProviderIdentities)
              ..where(
                ($VideoMetadataProviderIdentitiesTable t) =>
                    t.workId.isNotNull() &
                    t.provider.equals(provider) &
                    t.externalId.equals(externalId),
              )
              ..orderBy(
                <OrderingTerm Function($VideoMetadataProviderIdentitiesTable)>[
                  ($VideoMetadataProviderIdentitiesTable t) =>
                      OrderingTerm.desc(t.isPrimary),
                  ($VideoMetadataProviderIdentitiesTable t) =>
                      OrderingTerm(expression: t.identityKey),
                ],
              ))
            .get();
    final int? workId = identities.isEmpty ? null : identities.first.workId;
    return workId == null ? null : getVideoMetadataWorkById(workId);
  }

  /// [identities]（同一部作品的各个作品级身份，一条查询）认得出的作品：排在前面的身份优先，
  /// 同一身份内的先后与 [getVideoMetadataWorkByProviderIdentity] 相同。
  Future<VideoMetadataWorkRow?> getVideoMetadataWorkByProviderIdentities(
    List<({String provider, String externalId})> identities,
  ) async {
    if (identities.isEmpty) return null;
    final List<VideoMetadataProviderIdentityRow> rows =
        await (select(videoMetadataProviderIdentities)
              ..where(
                ($VideoMetadataProviderIdentitiesTable t) =>
                    t.workId.isNotNull() &
                    Expression.or(<Expression<bool>>[
                      for (final ({String provider, String externalId}) identity
                          in identities)
                        t.provider.equals(identity.provider) &
                            t.externalId.equals(identity.externalId),
                    ]),
              )
              ..orderBy(
                <OrderingTerm Function($VideoMetadataProviderIdentitiesTable)>[
                  ($VideoMetadataProviderIdentitiesTable t) =>
                      OrderingTerm.desc(t.isPrimary),
                  ($VideoMetadataProviderIdentitiesTable t) =>
                      OrderingTerm(expression: t.identityKey),
                ],
              ))
            .get();
    for (final ({String provider, String externalId}) identity in identities) {
      for (final VideoMetadataProviderIdentityRow row in rows) {
        if (row.provider == identity.provider &&
            row.externalId == identity.externalId) {
          return getVideoMetadataWorkById(row.workId!);
        }
      }
    }
    return null;
  }

  Future<List<VideoMetadataWorkRow>> getAllVideoMetadataWorks() =>
      (select(videoMetadataWorks)
            ..orderBy(<OrderingTerm Function($VideoMetadataWorksTable)>[
              ($VideoMetadataWorksTable t) => OrderingTerm(expression: t.id),
            ]))
          .get();

  Future<int> upsertVideoMetadataSeason(
    VideoMetadataSeasonsCompanion season,
  ) async {
    if (!season.workId.present || !season.seasonNumber.present) {
      throw ArgumentError('season requires workId and seasonNumber');
    }
    await upsertVideoMetadataSeasons(<VideoMetadataSeasonsCompanion>[season]);
    final VideoMetadataSeasonRow row =
        await (select(videoMetadataSeasons)..where(
              ($VideoMetadataSeasonsTable t) =>
                  t.workId.equals(season.workId.value) &
                  t.seasonNumber.equals(season.seasonNumber.value),
            ))
            .getSingle();
    return row.id;
  }

  /// 批量新增或更新季行（键 = 作品 + 季号），一批提交。
  Future<void> upsertVideoMetadataSeasons(
    List<VideoMetadataSeasonsCompanion> seasons,
  ) async {
    if (seasons.isEmpty) return;
    await batch((Batch b) {
      for (final VideoMetadataSeasonsCompanion season in seasons) {
        b.insert(
          videoMetadataSeasons,
          season,
          onConflict: DoUpdate(
            (_) => season,
            target: <Column<Object>>[
              videoMetadataSeasons.workId,
              videoMetadataSeasons.seasonNumber,
            ],
          ),
        );
      }
    });
  }

  /// 用一次完整源响应替换作品的季集合；同季号走 UPSERT 保留 id 与下游绑定，源已
  /// 不再返回的季才删除（[prune] 为 false 时只补不删）。
  Future<void> replaceVideoMetadataSeasons(
    int workId,
    List<VideoMetadataSeasonsCompanion> seasons, {
    bool prune = true,
    Set<int> keepSeasons = const <int>{},
  }) async {
    final Set<int> numbers = <int>{...keepSeasons};
    for (final VideoMetadataSeasonsCompanion season in seasons) {
      if (!season.seasonNumber.present) {
        throw ArgumentError('seasonNumber must be present');
      }
      numbers.add(season.seasonNumber.value);
    }
    await batch((Batch batch) {
      for (final VideoMetadataSeasonsCompanion season in seasons) {
        final VideoMetadataSeasonsCompanion row = season.copyWith(
          workId: Value<int>(workId),
        );
        batch.insert(
          videoMetadataSeasons,
          row,
          onConflict: DoUpdate(
            (_) => row,
            target: <Column<Object>>[
              videoMetadataSeasons.workId,
              videoMetadataSeasons.seasonNumber,
            ],
          ),
        );
      }
      if (!prune) return;
      batch.deleteWhere(
        videoMetadataSeasons,
        ($VideoMetadataSeasonsTable t) =>
            t.workId.equals(workId) & t.seasonNumber.isNotInKeys(numbers),
      );
    });
  }

  Future<List<VideoMetadataSeasonRow>> getVideoMetadataSeasons(int workId) =>
      (select(videoMetadataSeasons)
            ..where(($VideoMetadataSeasonsTable t) => t.workId.equals(workId))
            ..orderBy(<OrderingTerm Function($VideoMetadataSeasonsTable)>[
              ($VideoMetadataSeasonsTable t) =>
                  OrderingTerm(expression: t.seasonNumber),
            ]))
          .get();

  /// [workIds] 这些作品的全部季行（无序）。
  Future<List<VideoMetadataSeasonRow>> getVideoMetadataSeasonsOfWorks(
    Iterable<int> workIds,
  ) => (select(
    videoMetadataSeasons,
  )..where(($VideoMetadataSeasonsTable t) => t.workId.isInKeys(workIds))).get();

  Future<List<VideoMetadataSeasonRow>> getAllVideoMetadataSeasons() =>
      (select(videoMetadataSeasons)
            ..orderBy(<OrderingTerm Function($VideoMetadataSeasonsTable)>[
              ($VideoMetadataSeasonsTable t) =>
                  OrderingTerm(expression: t.workId),
              ($VideoMetadataSeasonsTable t) =>
                  OrderingTerm(expression: t.seasonNumber),
            ]))
          .get();

  Future<int> upsertVideoMetadataEpisode(
    VideoMetadataEpisodesCompanion episode,
  ) async {
    if (!episode.seasonId.present || !episode.episodeNumber.present) {
      throw ArgumentError('episode requires seasonId and episodeNumber');
    }
    await upsertVideoMetadataEpisodes(<VideoMetadataEpisodesCompanion>[
      episode,
    ]);
    final VideoMetadataEpisodeRow row =
        await (select(videoMetadataEpisodes)..where(
              ($VideoMetadataEpisodesTable t) =>
                  t.seasonId.equals(episode.seasonId.value) &
                  t.episodeNumber.equals(episode.episodeNumber.value),
            ))
            .getSingle();
    return row.id;
  }

  /// 批量新增或更新分集行（键 = 季 + 集号；同键出现多次时后一条盖前一条），一批提交。
  Future<void> upsertVideoMetadataEpisodes(
    List<VideoMetadataEpisodesCompanion> episodes,
  ) async {
    if (episodes.isEmpty) return;
    await batch((Batch b) {
      for (final VideoMetadataEpisodesCompanion episode in episodes) {
        b.insert(
          videoMetadataEpisodes,
          episode,
          onConflict: DoUpdate(
            (_) => episode,
            target: <Column<Object>>[
              videoMetadataEpisodes.seasonId,
              videoMetadataEpisodes.episodeNumber,
            ],
          ),
        );
      }
    });
  }

  /// 解开绑在 [bookUids] 这些视频上的分集绑定，返回改到的行数。[keepMatchRating]：
  /// 评级是它的绑定不动。[keepEpisodeIds]：这些分集行不动。
  Future<int> unbindVideoMetadataEpisodes(
    Iterable<String> bookUids, {
    String? keepMatchRating,
    Set<int> keepEpisodeIds = const <int>{},
  }) =>
      (update(videoMetadataEpisodes)..where(($VideoMetadataEpisodesTable t) {
            final Expression<bool> bound = keepEpisodeIds.isEmpty
                ? t.bookUid.isInKeys(bookUids)
                : t.bookUid.isInKeys(bookUids) &
                      t.id.isNotInKeys(keepEpisodeIds);
            return keepMatchRating == null
                ? bound
                : bound &
                      (t.anidbMatchRating.isNull() |
                          t.anidbMatchRating.equals(keepMatchRating).not());
          }))
          .write(
            const VideoMetadataEpisodesCompanion(bookUid: Value<String?>(null)),
          );

  /// 用一次完整源响应替换某季分集；同集号走 UPSERT，因此重复刮削不会令本地
  /// bookUid 绑定或 sidecar owner 无谓漂移。
  Future<void> replaceVideoMetadataEpisodes(
    int seasonId,
    List<VideoMetadataEpisodesCompanion> episodes,
  ) => replaceVideoMetadataEpisodesOfSeasons(
    <int, List<VideoMetadataEpisodesCompanion>>{seasonId: episodes},
  );

  /// [replaceVideoMetadataEpisodes] 的批量版：[episodesBySeason] 是 season_id → 该季
  /// 全部分集，整批一次写完（[prune] 为 false 时只补不删；[keepEpisodeIds] 那几行不删）。
  Future<void> replaceVideoMetadataEpisodesOfSeasons(
    Map<int, List<VideoMetadataEpisodesCompanion>> episodesBySeason, {
    bool prune = true,
    Set<int> keepEpisodeIds = const <int>{},
  }) async {
    for (final List<VideoMetadataEpisodesCompanion> episodes
        in episodesBySeason.values) {
      for (final VideoMetadataEpisodesCompanion episode in episodes) {
        if (!episode.episodeNumber.present) {
          throw ArgumentError('episodeNumber must be present');
        }
      }
    }
    if (episodesBySeason.isEmpty) return;
    await batch((Batch batch) {
      for (final MapEntry<int, List<VideoMetadataEpisodesCompanion>> season
          in episodesBySeason.entries) {
        final Set<int> numbers = <int>{};
        for (final VideoMetadataEpisodesCompanion episode in season.value) {
          numbers.add(episode.episodeNumber.value);
          final VideoMetadataEpisodesCompanion row = episode.copyWith(
            seasonId: Value<int>(season.key),
          );
          batch.insert(
            videoMetadataEpisodes,
            row,
            onConflict: DoUpdate(
              (_) => row,
              target: <Column<Object>>[
                videoMetadataEpisodes.seasonId,
                videoMetadataEpisodes.episodeNumber,
              ],
            ),
          );
        }
        if (!prune) continue;
        batch.deleteWhere(
          videoMetadataEpisodes,
          ($VideoMetadataEpisodesTable t) =>
              t.seasonId.equals(season.key) &
              t.episodeNumber.isNotInKeys(numbers) &
              t.id.isNotInKeys(keepEpisodeIds),
        );
      }
    });
  }

  Future<List<VideoMetadataEpisodeRow>> getVideoMetadataEpisodes(
    int seasonId,
  ) =>
      (select(videoMetadataEpisodes)
            ..where(
              ($VideoMetadataEpisodesTable t) => t.seasonId.equals(seasonId),
            )
            ..orderBy(<OrderingTerm Function($VideoMetadataEpisodesTable)>[
              ($VideoMetadataEpisodesTable t) =>
                  OrderingTerm(expression: t.episodeNumber),
            ]))
          .get();

  /// 全库分集的窄投影（见 [VideoEpisodeSlotRow]），按 season_id → 集号 → id。
  ///
  /// [boundOnly]：只要绑着本机文件的分集。库里绝大多数分集行没有本机文件，按文件
  /// 聚合的读取方不该把它们连同简介一起搬过来。
  Future<List<VideoEpisodeSlotRow>> getVideoEpisodeSlots({
    required bool boundOnly,
  }) => _videoEpisodeSlots(
    boundOnly ? videoMetadataEpisodes.bookUid.isNotNull() : null,
  );

  Future<List<VideoEpisodeSlotRow>> _videoEpisodeSlots(
    Expression<bool>? where,
  ) {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(videoMetadataEpisodes)
          ..addColumns(<Expression<Object>>[
            videoMetadataEpisodes.id,
            videoMetadataEpisodes.seasonId,
            videoMetadataEpisodes.bookUid,
            videoMetadataEpisodes.episodeNumber,
            videoMetadataEpisodes.title,
            videoMetadataEpisodes.runtimeMinutes,
          ])
          ..orderBy(<OrderingTerm>[
            OrderingTerm(expression: videoMetadataEpisodes.seasonId),
            OrderingTerm(expression: videoMetadataEpisodes.episodeNumber),
            OrderingTerm(expression: videoMetadataEpisodes.id),
          ]);
    if (where != null) query.where(where);
    return query
        .map(
          (TypedResult row) => VideoEpisodeSlotRow(
            id: row.read(videoMetadataEpisodes.id)!,
            seasonId: row.read(videoMetadataEpisodes.seasonId)!,
            bookUid: row.read(videoMetadataEpisodes.bookUid),
            episodeNumber: row.read(videoMetadataEpisodes.episodeNumber)!,
            title: row.read(videoMetadataEpisodes.title),
            runtimeMinutes: row.read(videoMetadataEpisodes.runtimeMinutes),
          ),
        )
        .get();
  }

  // ── video_episode_binding_overrides（v111，Shoko UserVerified）──

  /// 某文件的手动季集指定；没有 → null。
  Future<VideoEpisodeBindingOverrideRow?> getVideoEpisodeBindingOverride(
    String bookUid,
  ) =>
      (select(videoEpisodeBindingOverrides)..where(
            ($VideoEpisodeBindingOverridesTable t) => t.bookUid.equals(bookUid),
          ))
          .getSingleOrNull();

  /// 一批文件的手动季集指定（刮削一个作品单元时按成员批量取）。
  Future<Map<String, VideoEpisodeBindingOverrideRow>>
  getVideoEpisodeBindingOverrides(Iterable<String> bookUids) async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    if (uids.isEmpty) return const <String, VideoEpisodeBindingOverrideRow>{};
    final Map<String, VideoEpisodeBindingOverrideRow> out =
        <String, VideoEpisodeBindingOverrideRow>{};
    // SQLite 变量上限：互联 host 清单按整库取（BUG-5084），分块。
    for (int i = 0; i < uids.length; i += 500) {
      final List<String> chunk = uids.sublist(
        i,
        i + 500 > uids.length ? uids.length : i + 500,
      );
      for (final VideoEpisodeBindingOverrideRow row
          in await (select(videoEpisodeBindingOverrides)..where(
                ($VideoEpisodeBindingOverridesTable t) =>
                    t.bookUid.isInKeys(chunk),
              ))
              .get()) {
        out[row.bookUid] = row;
      }
    }
    return out;
  }

  /// 一批文件的手动季集指定**现在落在卡片的哪一集**；没有指定的文件不在表里。
  ///
  /// 展示、对话框初值、分栏用：不写库，所以以前版本留下的、没跟着卡片改写的指定行也要在这里
  /// 换算。要按指定去绑定、或要把指定记进快照的用 [settleVideoEpisodePins]。
  Future<Map<String, (int season, int episode)>> getPinnedVideoEpisodes(
    Iterable<String> bookUids,
  ) async {
    final Map<String, VideoEpisodeBindingOverrideRow> pins =
        await getVideoEpisodeBindingOverrides(bookUids);
    return _resolvedVideoPins(pins);
  }

  /// 全库配对时只读有指定的行，不需要枚举全部视频。
  Future<Map<String, (int, int)>> getAllPinnedVideoEpisodes() async =>
      _resolvedVideoPins(<String, VideoEpisodeBindingOverrideRow>{
        for (final VideoEpisodeBindingOverrideRow row in await select(
          videoEpisodeBindingOverrides,
        ).get())
          row.bookUid: row,
      });

  Future<Map<String, (int, int)>> _resolvedVideoPins(
    Map<String, VideoEpisodeBindingOverrideRow> pins,
  ) async {
    if (pins.isEmpty) return const <String, (int, int)>{};
    final Map<String, List<((int, int), String?)>> bound =
        <String, List<((int, int), String?)>>{};
    for (final _BoundVideoEpisode row in await _boundVideoEpisodes(pins.keys)) {
      (bound[row.bookUid] ??= <((int, int), String?)>[]).add((
        (row.season, row.episode),
        row.rating,
      ));
    }
    return <String, (int, int)>{
      for (final VideoEpisodeBindingOverrideRow pin in pins.values)
        pin.bookUid: _pinnedEpisodeOf((
          pin.seasonNumber,
          pin.episodeNumber,
        ), bound[pin.bookUid] ?? const <((int, int), String?)>[]),
    };
  }

  /// 一批文件**刮削后**绑到的正片季号；没绑、只绑在特典季、或所在作品从没被资料源认出过
  /// （扫描建的占位行，那种绑定只是照文件名抄的）的文件不在表里。
  ///
  /// 一个文件绑多集时取最小的正片季号：同时绑着特典不代表它属于第 0 季。
  Future<Map<String, int>> getScrapedVideoSeasons(
    Iterable<String> bookUids,
  ) async => _regularSeasonsOf(await getScrapedVideoBindings(bookUids));

  /// 全库版本的 [getScrapedVideoSeasons]（库页一次性建映射用）。
  Future<Map<String, int>> getAllScrapedVideoSeasons() async =>
      _regularSeasonsOf(await _scrapedVideoBindings(null));

  static Map<String, int> _regularSeasonsOf(
    Map<String, List<ScrapedVideoBinding>> bindings,
  ) => <String, int>{
    for (final MapEntry<String, List<ScrapedVideoBinding>> entry
        in bindings.entries)
      entry.key: ?entry.value
          .map((ScrapedVideoBinding binding) => binding.season)
          .where((int season) => season > 0)
          .fold<int?>(
            null,
            (int? least, int season) =>
                least == null || season < least ? season : least,
          ),
  };

  /// 一批文件刮削后的全部绑定，带着匹配评级（`anidb_match_rating`）：绑定是凭什么来的只有
  /// 它知道。哪些文件不在表里同 [getScrapedVideoSeasons]。
  Future<Map<String, List<ScrapedVideoBinding>>> getScrapedVideoBindings(
    Iterable<String> bookUids,
  ) => _scrapedVideoBindings(bookUids);

  Future<Map<String, List<ScrapedVideoBinding>>> _scrapedVideoBindings(
    Iterable<String>? bookUids,
  ) async {
    final List<_BoundVideoEpisode> bound = await _boundVideoEpisodes(bookUids);
    if (bound.isEmpty) return const <String, List<ScrapedVideoBinding>>{};
    final Set<int> scraped = <int>{
      for (final VideoMetadataProviderIdentityRow identity
          in await (select(videoMetadataProviderIdentities)..where(
                ($VideoMetadataProviderIdentitiesTable t) =>
                    t.workId.isInKeys(<int>{
                      for (final _BoundVideoEpisode row in bound) row.workId,
                    }) &
                    t.isPrimary.equals(true) &
                    t.provider.isNotInKeys(const <String>[
                      'local',
                      'mediaserver',
                      'fanart',
                    ]),
              ))
              .get())
        ?identity.workId,
    };
    final Map<String, List<ScrapedVideoBinding>> bindings =
        <String, List<ScrapedVideoBinding>>{};
    for (final _BoundVideoEpisode row in bound) {
      if (!scraped.contains(row.workId)) continue;
      (bindings[row.bookUid] ??= <ScrapedVideoBinding>[]).add((
        season: row.season,
        episode: row.episode,
        rating: row.rating,
        anidbEpisodeId: row.anidbEpisodeId,
        anidbEpisodeNumber: row.anidbEpisodeNumber,
      ));
    }
    return bindings;
  }

  /// 绑着 [bookUids]（null = 全部文件）的分集。只取要用的几列：全库一次读几万行。
  Future<List<_BoundVideoEpisode>> _boundVideoEpisodes(
    Iterable<String>? bookUids,
  ) async => <_BoundVideoEpisode>[
    for (final TypedResult row
        in await (selectOnly(videoMetadataEpisodes)
              ..join(<Join>[
                innerJoin(
                  videoMetadataSeasons,
                  videoMetadataSeasons.id.equalsExp(
                    videoMetadataEpisodes.seasonId,
                  ),
                  useColumns: false,
                ),
              ])
              ..addColumns(<Expression<Object>>[
                videoMetadataSeasons.workId,
                videoMetadataSeasons.seasonNumber,
                videoMetadataEpisodes.episodeNumber,
                videoMetadataEpisodes.bookUid,
                videoMetadataEpisodes.anidbMatchRating,
                videoMetadataEpisodes.anidbEpisodeId,
                videoMetadataEpisodes.anidbEpisodeNumber,
              ])
              ..where(
                bookUids == null
                    ? videoMetadataEpisodes.bookUid.isNotNull()
                    : videoMetadataEpisodes.bookUid.isInKeys(bookUids),
              ))
            .get())
      (
        workId: row.read(videoMetadataSeasons.workId)!,
        season: row.read(videoMetadataSeasons.seasonNumber)!,
        episode: row.read(videoMetadataEpisodes.episodeNumber)!,
        bookUid: row.read(videoMetadataEpisodes.bookUid)!,
        rating: row.read(videoMetadataEpisodes.anidbMatchRating),
        anidbEpisodeId: row.read(videoMetadataEpisodes.anidbEpisodeId),
        anidbEpisodeNumber: row.read(videoMetadataEpisodes.anidbEpisodeNumber),
      ),
  ];

  /// 一批文件的手动指定 `bookUid → (季, 集)`，编号就是它们各自作品**现在这张卡片**上的编号；
  /// 没有指定的文件不在表里。
  ///
  /// 指定行与卡片同步是写入口保证的：刮削给卡片换编号时在落库的同一个事务里改写指定行
  /// （[moveVideoEpisodePins]），改指定时抹掉旧指定在分集行上的痕迹
  /// （[setVideoEpisodeBindingOverride]）。以前的版本换编号不改写指定行，那种行在这里就地补上：
  /// 指定的位置上不是它，而它有唯一一行标着「按指定绑的」，那一行就是指定现在的位置。
  ///
  /// 以前的版本里，刮削途中改过指定、之后又没再刮的，库里留下的样子和上面那种一模一样，会被改回
  /// 旧的选择。两者分不出来，所以每补一条都要告诉用户：给了 [onMoved] 的由调用方说
  /// （[VideoEpisodePinMove.from] 是指定行原来写的），没给的在同一个事务里记一条运行记录
  /// （[recordVideoEpisodePinNotices]）。
  Future<Map<String, (int season, int episode)>> settleVideoEpisodePins(
    Iterable<String> bookUids, {
    void Function(Map<String, VideoEpisodePinMove> moved)? onMoved,
  }) => transaction(() async {
    final Map<String, (int, int)> pins = <String, (int, int)>{
      for (final VideoEpisodeBindingOverrideRow row
          in (await getVideoEpisodeBindingOverrides(bookUids)).values)
        row.bookUid: (row.seasonNumber, row.episodeNumber),
    };
    if (pins.isEmpty) return pins;
    final Map<String, Set<(int, int)>> bound = <String, Set<(int, int)>>{};
    final Map<String, Set<(int, int)>> pinned = <String, Set<(int, int)>>{};
    for (final _BoundVideoEpisode row in await _boundVideoEpisodes(pins.keys)) {
      final (int, int) key = (row.season, row.episode);
      (bound[row.bookUid] ??= <(int, int)>{}).add(key);
      if (row.rating == _kPinnedMatchRating) {
        (pinned[row.bookUid] ??= <(int, int)>{}).add(key);
      }
    }
    final Map<String, (int, int)> moved = <String, (int, int)>{
      for (final MapEntry<String, Set<(int, int)>> entry in pinned.entries)
        if (entry.value.length == 1 &&
            !bound[entry.key]!.contains(pins[entry.key]))
          entry.key: entry.value.single,
    };
    await moveVideoEpisodePins(moved);
    if (moved.isNotEmpty) {
      final Map<String, VideoEpisodePinMove> moves =
          <String, VideoEpisodePinMove>{
            for (final MapEntry<String, (int, int)> entry in moved.entries)
              entry.key: (from: pins[entry.key]!, to: entry.value),
          };
      if (onMoved != null) {
        onMoved(moves);
      } else {
        final Map<String, VideoBookRow> books = <String, VideoBookRow>{
          for (final VideoBookRow book in await (select(
            videoBookEntries,
          )..where((t) => t.bookUid.isInKeys(moves.keys))).get())
            book.bookUid: book,
        };
        await recordVideoEpisodePinNotices(<VideoEpisodePinNotice>[
          for (final MapEntry<String, VideoEpisodePinMove> move
              in moves.entries)
            (
              work: books[move.key]?.title ?? move.key,
              message: videoEpisodePinRepairNote(move.value),
              path: rootRegistry.tryResolveNullable(books[move.key]?.videoPath),
            ),
        ]);
      }
    }
    return <String, (int, int)>{...pins, ...moved};
  });

  /// 把 [notices] 记成一条运行记录（scope = [kVideoEpisodePinNoticeScope]，与刮削共用
  /// `summary_json` 的形状），刮削记录列表和命令行的刮削状态都看得到。刮削以外的入口（扫描、
  /// 改绑、挪文件、迁移、媒体服务器、NFO、互联）没有自己的报告，都走这里。
  ///
  /// 记录里已经有一模一样的就不再记：同一个原因每次启动、每次同步都会再碰到。
  Future<void> recordVideoEpisodePinNotices(
    List<VideoEpisodePinNotice> notices,
  ) async {
    if (notices.isEmpty) return;
    final String summary = jsonEncode(<String, Object?>{
      'warnings': <Object?>[
        for (final VideoEpisodePinNotice notice in notices)
          <String, Object?>{
            'work': notice.work,
            'message': notice.message,
            'path': ?notice.path,
          },
      ],
    });
    await transaction(() async {
      final bool known =
          await (select(videoSourceScrapeRuns)
                ..where(
                  ($VideoSourceScrapeRunsTable t) =>
                      t.scope.equals(kVideoEpisodePinNoticeScope) &
                      t.summaryJson.equals(summary),
                )
                ..limit(1))
              .getSingleOrNull() !=
          null;
      if (known) return;
      final int now = DateTime.now().millisecondsSinceEpoch;
      await insertVideoSourceScrapeRun(
        VideoSourceScrapeRunsCompanion.insert(
          scope: kVideoEpisodePinNoticeScope,
          status: 'completed',
          summaryJson: Value<String?>(summary),
          lastError: Value<String?>(
            '${notices.first.work}：${notices.first.message}',
          ),
          startedAt: now,
          updatedAt: now,
          finishedAt: Value<int?>(now),
        ),
      );
      final List<int> kept = <int>[
        for (final VideoSourceScrapeRunRow row
            in await (select(videoSourceScrapeRuns)
                  ..where(
                    ($VideoSourceScrapeRunsTable t) =>
                        t.scope.equals(kVideoEpisodePinNoticeScope),
                  )
                  ..orderBy(
                    <OrderingTerm Function($VideoSourceScrapeRunsTable)>[
                      ($VideoSourceScrapeRunsTable t) =>
                          OrderingTerm.desc(t.id),
                    ],
                  )
                  ..limit(kVideoEpisodePinNoticesKept))
                .get())
          row.id,
      ];
      await (delete(videoSourceScrapeRuns)..where(
            ($VideoSourceScrapeRunsTable t) =>
                t.scope.equals(kVideoEpisodePinNoticeScope) &
                t.id.isNotInKeys(kept),
          ))
          .go();
    });
  }

  /// 卡片换了编号：把已有的指定改写成同一集的新编号。用户的选择没变，所以不动 `updated_at`；
  /// 没有指定的文件不会因此多出一条。
  Future<void> moveVideoEpisodePins(Map<String, (int, int)> moved) async {
    if (moved.isEmpty) return;
    await batch((Batch b) {
      moved.forEach((String uid, (int, int) key) {
        b.update(
          videoEpisodeBindingOverrides,
          VideoEpisodeBindingOverridesCompanion(
            seasonNumber: Value<int>(key.$1),
            episodeNumber: Value<int>(key.$2),
          ),
          where: ($VideoEpisodeBindingOverridesTable t) =>
              t.bookUid.equals(uid),
        );
      });
    });
  }

  /// 手动指定的绑定优先级最高，所以文件绑在哪一集，指定就落在哪一集。一个文件可以绑
  /// 多集：指定的编号还在其中就是它，否则取评级记着 `userVerified` 的，再否则取唯一一条；
  /// 都不成立（还没刮过、绑定有歧义）时照指定行。
  (int, int) _pinnedEpisodeOf(
    (int, int) pin,
    List<((int, int), String?)> bound,
  ) {
    if (bound.any((((int, int), String?) row) => row.$1 == pin)) return pin;
    for (final ((int, int) key, String? rating) in bound) {
      if (rating == _kPinnedMatchRating) return key;
    }
    return bound.length == 1 ? bound.single.$1 : pin;
  }

  /// 写 / 覆盖某文件的手动季集指定，编号按作品现在的卡片。别的位置上「按指定绑的」标记一并抹掉：
  /// 那是上一条指定留下的，留着会被当成这一条指定换过编号之后的位置。
  ///
  /// [updatedAt]：用户作出选择的时刻，缺省此刻；把同一个选择搬到另一行时传原来的。
  Future<void> setVideoEpisodeBindingOverride(
    String bookUid, {
    required int seasonNumber,
    required int episodeNumber,
    int? updatedAt,
  }) => transaction(() async {
    await into(videoEpisodeBindingOverrides).insertOnConflictUpdate(
      VideoEpisodeBindingOverridesCompanion.insert(
        bookUid: bookUid,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await _unmarkPinnedEpisodes(bookUid, except: (seasonNumber, episodeNumber));
  });

  /// [bookUid] 各分集行上「按指定绑的」标记换成 [kReleasedVideoMatchRating]，[except] 那一集除外。
  Future<void> _unmarkPinnedEpisodes(
    String bookUid, {
    (int, int)? except,
  }) async {
    final List<VideoMetadataEpisodeRow> marked = <VideoMetadataEpisodeRow>[
      for (final VideoMetadataEpisodeRow row
          in await getVideoMetadataEpisodesByBook(bookUid))
        if (row.anidbMatchRating == _kPinnedMatchRating) row,
    ];
    if (marked.isEmpty) return;
    final Set<int> here = <int>{
      for (final VideoMetadataSeasonRow season
          in await (select(videoMetadataSeasons)..where(
                ($VideoMetadataSeasonsTable t) => t.id.isInKeys(<int>{
                  for (final VideoMetadataEpisodeRow row in marked)
                    row.seasonId,
                }),
              ))
              .get())
        if (season.seasonNumber == except?.$1) season.id,
    };
    await (update(videoMetadataEpisodes)..where(
          ($VideoMetadataEpisodesTable t) => t.id.isInKeys(<int>{
            for (final VideoMetadataEpisodeRow row in marked)
              if (!here.contains(row.seasonId) ||
                  row.episodeNumber != except?.$2)
                row.id,
          }),
        ))
        .write(
          const VideoMetadataEpisodesCompanion(
            anidbMatchRating: Value<String?>(kReleasedVideoMatchRating),
          ),
        );
  }

  /// 清除手动季集指定；下次刮削回到自动链接。分集行上「按指定绑的」标记同时抹掉：绑定先留着，
  /// 但它从此不再代表用户的选择，不能被之后的指定当成自己换过编号的位置。
  Future<void> clearVideoEpisodeBindingOverride(String bookUid) =>
      transaction(() async {
        await (delete(videoEpisodeBindingOverrides)..where(
              ($VideoEpisodeBindingOverridesTable t) =>
                  t.bookUid.equals(bookUid),
            ))
            .go();
        await _unmarkPinnedEpisodes(bookUid);
      });

  // ── video_directory_seasons（v193）──

  /// 用户给目录指定的全部季号。哪个文件归哪一条由引擎的 `VideoDirectorySeasons` 判，这里
  /// 不按路径前缀查：同一个目录可能有不止一种库内写法。
  Future<List<VideoDirectorySeasonRow>> getVideoDirectorySeasons() =>
      (select(videoDirectorySeasons)
            ..orderBy(<OrderingTerm Function($VideoDirectorySeasonsTable)>[
              ($VideoDirectorySeasonsTable t) => OrderingTerm.asc(t.updatedAt),
              ($VideoDirectorySeasonsTable t) =>
                  OrderingTerm.asc(t.directoryPath),
            ]))
          .get();

  /// 写 / 覆盖 [directory] 的季号。[aliases]：同一个目录已有的别种库内写法，同一事务里清掉。
  Future<void> setVideoDirectorySeason(
    StoredPath directory, {
    required int seasonNumber,
    Iterable<StoredPath> aliases = const <StoredPath>[],
  }) => transaction(() async {
    await clearVideoDirectorySeasons(<StoredPath>[
      for (final StoredPath alias in aliases)
        if (alias != directory) alias,
    ]);
    await into(videoDirectorySeasons).insertOnConflictUpdate(
      VideoDirectorySeasonsCompanion.insert(
        directoryPath: directory,
        seasonNumber: seasonNumber,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  });

  /// 取消这些目录（按库内写法点名）的季号指定。
  Future<void> clearVideoDirectorySeasons(
    Iterable<StoredPath> directories,
  ) async {
    for (final StoredPath directory in directories) {
      await (delete(videoDirectorySeasons)..where(
            ($VideoDirectorySeasonsTable t) =>
                t.directoryPath.equalsValue(directory),
          ))
          .go();
    }
  }

  // ── video_collection_section_overrides（v167，拍板台 iR6ccUys9H）──

  /// 一批文件的手动分栏（`book_uid → section_key`）；没指定的不在结果里。
  Future<Map<String, String>> getVideoCollectionSectionOverrides(
    Iterable<String> bookUids,
  ) async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    if (uids.isEmpty) return const <String, String>{};
    final Map<String, String> out = <String, String>{};
    // SQLite 变量上限：大合集分块取。
    for (int i = 0; i < uids.length; i += 500) {
      final List<String> chunk = uids.sublist(
        i,
        i + 500 > uids.length ? uids.length : i + 500,
      );
      for (final VideoCollectionSectionOverrideRow row
          in await (select(videoCollectionSectionOverrides)..where(
                ($VideoCollectionSectionOverridesTable t) =>
                    t.bookUid.isInKeys(chunk),
              ))
              .get()) {
        out[row.bookUid] = row.sectionKey;
      }
    }
    return out;
  }

  /// 写 / 覆盖一批文件的手动分栏（同一事务）。键形状由调用方校验。
  Future<void> setVideoCollectionSectionOverrides(
    Iterable<String> bookUids,
    String sectionKey,
  ) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    return transaction(() async {
      for (final String uid in bookUids.toSet()) {
        await into(videoCollectionSectionOverrides).insertOnConflictUpdate(
          VideoCollectionSectionOverridesCompanion.insert(
            bookUid: uid,
            sectionKey: sectionKey,
            updatedAt: now,
          ),
        );
      }
    });
  }

  /// 条件写（compare-and-set）：只有 [bookUid] 当前的手动分栏仍是 [expected]
  /// （null = 没有指定）时才改成 [replacement]（null = 清掉），返回是否命中。
  ///
  /// 比较与写入是同一条 SQL，撤销不必「先读再写」：读和写之间别的写入方（同进程
  /// 另一任务、控制通道、另一进程的连接）提交的新值不会被旧快照无声盖掉。
  /// [expected] 为 null 写入时文件行已被删除（外键不在）同样算没命中。
  Future<bool> compareAndSetVideoCollectionSectionOverride(
    String bookUid, {
    required String? expected,
    required String? replacement,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final Set<ResultSetImplementation<dynamic, dynamic>> touched =
        <ResultSetImplementation<dynamic, dynamic>>{
          videoCollectionSectionOverrides,
        };
    if (expected == null && replacement == null) {
      final QueryRow? row = await customSelect(
        'SELECT 1 FROM video_collection_section_overrides '
        'WHERE book_uid = ? LIMIT 1',
        variables: <Variable<Object>>[Variable<String>(bookUid)],
        readsFrom: touched,
      ).getSingleOrNull();
      return row == null;
    }
    if (expected == null) {
      return await customUpdate(
            'INSERT INTO video_collection_section_overrides '
            '(book_uid, section_key, updated_at) '
            'SELECT ?1, ?2, ?3 WHERE EXISTS '
            '(SELECT 1 FROM video_books WHERE book_uid = ?1) '
            'ON CONFLICT(book_uid) DO NOTHING',
            variables: <Variable<Object>>[
              Variable<String>(bookUid),
              Variable<String>(replacement!),
              Variable<int>(now),
            ],
            updates: touched,
            updateKind: UpdateKind.insert,
          ) ==
          1;
    }
    if (replacement == null) {
      return await customUpdate(
            'DELETE FROM video_collection_section_overrides '
            'WHERE book_uid = ? AND section_key = ?',
            variables: <Variable<Object>>[
              Variable<String>(bookUid),
              Variable<String>(expected),
            ],
            updates: touched,
            updateKind: UpdateKind.delete,
          ) ==
          1;
    }
    return await customUpdate(
          'UPDATE video_collection_section_overrides '
          'SET section_key = ?, updated_at = ? '
          'WHERE book_uid = ? AND section_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(replacement),
            Variable<int>(now),
            Variable<String>(bookUid),
            Variable<String>(expected),
          ],
          updates: touched,
          updateKind: UpdateKind.update,
        ) ==
        1;
  }

  /// 清除一批文件的手动分栏（回到按文件名 / 手动季集派生）。
  Future<void> clearVideoCollectionSectionOverrides(
    Iterable<String> bookUids,
  ) async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    for (int i = 0; i < uids.length; i += 500) {
      final List<String> chunk = uids.sublist(
        i,
        i + 500 > uids.length ? uids.length : i + 500,
      );
      await (delete(videoCollectionSectionOverrides)..where(
            ($VideoCollectionSectionOverridesTable t) =>
                t.bookUid.isInKeys(chunk),
          ))
          .go();
    }
  }

  /// 把 [bookUid] 立刻改绑到 [workId] 下的 (季, 集) 分集行：原先绑它的行解绑
  /// （AniDB 身份三列随之清），目标行绑上并继承该文件的 AniDB eid / 原生集号、
  /// 评级写 `userVerified`。目标行不存在返回 false（UI 只让选已有的集）。
  Future<bool> rebindVideoEpisodeToBook({
    required int workId,
    required String bookUid,
    required int seasonNumber,
    required int episodeNumber,
  }) => transaction(() async {
    final VideoMetadataSeasonRow? season =
        await (select(videoMetadataSeasons)..where(
              ($VideoMetadataSeasonsTable t) =>
                  t.workId.equals(workId) & t.seasonNumber.equals(seasonNumber),
            ))
            .getSingleOrNull();
    if (season == null) return false;
    final VideoMetadataEpisodeRow? target =
        await (select(videoMetadataEpisodes)..where(
              ($VideoMetadataEpisodesTable t) =>
                  t.seasonId.equals(season.id) &
                  t.episodeNumber.equals(episodeNumber),
            ))
            .getSingleOrNull();
    if (target == null) return false;
    // 原来占着这一集的文件要丢掉它的分集行，它的指定不能跟着丢。
    if (target.bookUid case final String occupant when occupant != bookUid) {
      await settleVideoEpisodePins(<String>[occupant]);
    }
    final List<VideoMetadataEpisodeRow> bound =
        await getVideoMetadataEpisodesByBook(bookUid);
    final VideoMetadataEpisodeRow? primary = bound.firstOrNull;
    final int now = DateTime.now().millisecondsSinceEpoch;
    for (final VideoMetadataEpisodeRow row in bound) {
      if (row.id == target.id) continue;
      await (update(
        videoMetadataEpisodes,
      )..where(($VideoMetadataEpisodesTable t) => t.id.equals(row.id))).write(
        VideoMetadataEpisodesCompanion(
          bookUid: const Value<String?>(null),
          anidbEpisodeId: const Value<int?>(null),
          anidbEpisodeNumber: const Value<String?>(null),
          anidbMatchRating: const Value<String?>(null),
          updatedAt: Value<int>(now),
        ),
      );
    }
    await (update(
      videoMetadataEpisodes,
    )..where(($VideoMetadataEpisodesTable t) => t.id.equals(target.id))).write(
      VideoMetadataEpisodesCompanion(
        bookUid: Value<String?>(bookUid),
        anidbEpisodeId: Value<int?>(primary?.anidbEpisodeId),
        anidbEpisodeNumber: Value<String?>(primary?.anidbEpisodeNumber),
        anidbMatchRating: const Value<String?>(_kPinnedMatchRating),
        updatedAt: Value<int>(now),
      ),
    );
    return true;
  });

  /// 绑到同一个文件的全部分集行（v110 起一文件可绑多集：AniDB FILE 的 other
  /// episodes），按季、集排序。
  Future<List<VideoMetadataEpisodeRow>> getVideoMetadataEpisodesByBook(
    String bookUid,
  ) =>
      (select(videoMetadataEpisodes)
            ..where(
              ($VideoMetadataEpisodesTable t) => t.bookUid.equals(bookUid),
            )
            ..orderBy(<OrderingTerm Function($VideoMetadataEpisodesTable)>[
              ($VideoMetadataEpisodesTable t) =>
                  OrderingTerm(expression: t.seasonId),
              ($VideoMetadataEpisodesTable t) =>
                  OrderingTerm(expression: t.episodeNumber),
            ]))
          .get();

  /// 人物 upsert：名字与时间戳照新值写，描述性字段（照片、简介、生卒、性别、
  /// 出生地、原名）**只补空不抹掉**——同一人会被多个来源、多次刮削反复写入，
  /// AniDB 职员没有照片、NFO 回灌没有 id，一次带 null 的写入不该把上一轮拿到的
  /// 照片抹成空（Shoko 对 creator 同样是 fill-if-empty，BUG-2612）。
  Future<void> upsertVideoMetadataPeople(
    List<VideoMetadataPeopleCompanion> people,
  ) => batch((Batch batch) {
    batch.insertAll(
      videoMetadataPeople,
      people,
      onConflict: DoUpdate.withExcluded(
        ($VideoMetadataPeopleTable old, $VideoMetadataPeopleTable excluded) =>
            VideoMetadataPeopleCompanion.custom(
              name: excluded.name,
              originalName: coalesce(<Expression<String>>[
                excluded.originalName,
                old.originalName,
              ]),
              biography: coalesce(<Expression<String>>[
                excluded.biography,
                old.biography,
              ]),
              birthday: coalesce(<Expression<String>>[
                excluded.birthday,
                old.birthday,
              ]),
              deathday: coalesce(<Expression<String>>[
                excluded.deathday,
                old.deathday,
              ]),
              gender: coalesce(<Expression<int>>[excluded.gender, old.gender]),
              placeOfBirth: coalesce(<Expression<String>>[
                excluded.placeOfBirth,
                old.placeOfBirth,
              ]),
              profileUrl: coalesce(<Expression<String>>[
                excluded.profileUrl,
                old.profileUrl,
              ]),
              updatedAt: excluded.updatedAt,
            ),
      ),
    );
  });

  /// 人物照片落地后回写本地路径（Shoko `AutoDownloadStaffImages`）；行不存在不写。
  Future<void> updateVideoMetadataPersonProfilePath(
    String personKey,
    StoredPath? profilePath,
  ) =>
      (update(videoMetadataPeople)..where(
            ($VideoMetadataPeopleTable t) => t.personKey.equals(personKey),
          ))
          .write(
            VideoMetadataPeopleCompanion(
              profilePath: Value<StoredPath?>(profilePath),
            ),
          );

  Future<VideoMetadataPersonRow?> getVideoMetadataPerson(String personKey) =>
      (select(videoMetadataPeople)..where(
            ($VideoMetadataPeopleTable t) => t.personKey.equals(personKey),
          ))
          .getSingleOrNull();

  /// 角色 upsert：与 [upsertVideoMetadataPeople] 同规则，简介与角色图只补空。
  Future<void> upsertVideoMetadataCharacters(
    List<VideoMetadataCharactersCompanion> characters,
  ) => batch((Batch batch) {
    batch.insertAll(
      videoMetadataCharacters,
      characters,
      onConflict: DoUpdate.withExcluded(
        (
          $VideoMetadataCharactersTable old,
          $VideoMetadataCharactersTable excluded,
        ) => VideoMetadataCharactersCompanion.custom(
          name: excluded.name,
          // v119：日文原名同样只补空——这一轮没取到（MAL 角色详情被限流 /
          // 只给主要角色取）不能把上一轮取到的冲掉。
          originalName: coalesce(<Expression<String>>[
            excluded.originalName,
            old.originalName,
          ]),
          description: coalesce(<Expression<String>>[
            excluded.description,
            old.description,
          ]),
          imageUrl: coalesce(<Expression<String>>[
            excluded.imageUrl,
            old.imageUrl,
          ]),
          updatedAt: excluded.updatedAt,
        ),
      ),
    );
  });

  Future<VideoMetadataCharacterRow?> getVideoMetadataCharacter(
    String characterKey,
  ) =>
      (select(videoMetadataCharacters)..where(
            ($VideoMetadataCharactersTable t) =>
                t.characterKey.equals(characterKey),
          ))
          .getSingleOrNull();

  /// 整体替换单一 owner 的 provider identities。五种 owner 必须恰好提供一个。
  Future<void> replaceVideoMetadataProviderIdentities({
    int? workId,
    int? seasonId,
    int? episodeId,
    String? personKey,
    String? characterKey,
    required List<VideoMetadataProviderIdentitiesCompanion> identities,
  }) {
    _requireOneVideoMetadataOwner(
      workId: workId,
      seasonId: seasonId,
      episodeId: episodeId,
      personKey: personKey,
      characterKey: characterKey,
    );
    return replaceVideoMetadataIdentitiesOf(
      VideoMetadataOwners(
        workIds: <int>{?workId},
        seasonIds: <int>{?seasonId},
        episodeIds: <int>{?episodeId},
        personKeys: <String>{?personKey},
        characterKeys: <String>{?characterKey},
      ),
      <VideoMetadataProviderIdentitiesCompanion>[
        for (final VideoMetadataProviderIdentitiesCompanion identity
            in identities)
          identity.copyWith(
            workId: Value<int?>(workId),
            seasonId: Value<int?>(seasonId),
            episodeId: Value<int?>(episodeId),
            personKey: Value<String?>(personKey),
            characterKey: Value<String?>(characterKey),
          ),
      ],
    );
  }

  /// 把 [owners] 名下的 provider 身份整组换成 [identities]（每行自带归属列），一次写完。
  Future<void> replaceVideoMetadataIdentitiesOf(
    VideoMetadataOwners owners,
    List<VideoMetadataProviderIdentitiesCompanion> identities,
  ) async {
    if (owners.isEmpty) return;
    await batch((Batch batch) {
      owners._forEach(
        videoMetadataProviderIdentities.workId,
        videoMetadataProviderIdentities.seasonId,
        videoMetadataProviderIdentities.episodeId,
        videoMetadataProviderIdentities.personKey,
        videoMetadataProviderIdentities.characterKey,
        (Expression<bool> owned) =>
            batch.deleteWhere(videoMetadataProviderIdentities, (_) => owned),
      );
      batch.insertAllOnConflictUpdate(
        videoMetadataProviderIdentities,
        identities,
      );
    });
  }

  Future<List<VideoMetadataProviderIdentityRow>>
  getVideoMetadataProviderIdentities({
    int? workId,
    int? seasonId,
    int? episodeId,
    String? personKey,
    String? characterKey,
  }) {
    _requireOneVideoMetadataOwner(
      workId: workId,
      seasonId: seasonId,
      episodeId: episodeId,
      personKey: personKey,
      characterKey: characterKey,
    );
    final SimpleSelectStatement<
      $VideoMetadataProviderIdentitiesTable,
      VideoMetadataProviderIdentityRow
    >
    query = select(videoMetadataProviderIdentities);
    if (workId != null) {
      query.where(
        ($VideoMetadataProviderIdentitiesTable t) => t.workId.equals(workId),
      );
    } else if (seasonId != null) {
      query.where(
        ($VideoMetadataProviderIdentitiesTable t) =>
            t.seasonId.equals(seasonId),
      );
    } else if (episodeId != null) {
      query.where(
        ($VideoMetadataProviderIdentitiesTable t) =>
            t.episodeId.equals(episodeId),
      );
    } else if (personKey != null) {
      query.where(
        ($VideoMetadataProviderIdentitiesTable t) =>
            t.personKey.equals(personKey),
      );
    } else {
      query.where(
        ($VideoMetadataProviderIdentitiesTable t) =>
            t.characterKey.equals(characterKey!),
      );
    }
    query
        .orderBy(<OrderingTerm Function($VideoMetadataProviderIdentitiesTable)>[
          ($VideoMetadataProviderIdentitiesTable t) =>
              OrderingTerm.desc(t.isPrimary),
          ($VideoMetadataProviderIdentitiesTable t) =>
              OrderingTerm(expression: t.provider),
        ]);
    return query.get();
  }

  /// 已经以 AniDB 作为规范主身份完成刮削的合集 id。
  ///
  /// [VideoMetadataWorks] 也承载来源扫描生成的 `local` provisional 作品，单凭
  /// work 行存在不能证明「已经刮削」。系列页只认 work 级、primary 的 AniDB
  /// identity；TMDB 是补充映射，不能单独把一个文件夹候选晋升成系列。
  Future<Set<int>> aniDbScrapedVideoCollectionIds() async {
    final query = selectOnly(videoMetadataWorks, distinct: true)
      ..addColumns(<Expression<Object>>[videoMetadataWorks.collectionId])
      ..join(<Join>[
        innerJoin(
          videoMetadataProviderIdentities,
          videoMetadataProviderIdentities.workId.equalsExp(
            videoMetadataWorks.id,
          ),
        ),
      ])
      ..where(
        videoMetadataWorks.collectionId.isNotNull() &
            videoMetadataProviderIdentities.provider.equals('anidb') &
            videoMetadataProviderIdentities.isPrimary.equals(true),
      );
    return <int>{
      for (final TypedResult row in await query.get())
        if (row.read(videoMetadataWorks.collectionId) case final int id) id,
    };
  }

  /// 已经以 AniDB 作为规范主身份完成刮削、且不依赖合集承载的独立视频 uid。
  Future<Set<String>> aniDbScrapedVideoBookUids() async {
    final query = selectOnly(videoMetadataWorks, distinct: true)
      ..addColumns(<Expression<Object>>[videoMetadataWorks.bookUid])
      ..join(<Join>[
        innerJoin(
          videoMetadataProviderIdentities,
          videoMetadataProviderIdentities.workId.equalsExp(
            videoMetadataWorks.id,
          ),
        ),
      ])
      ..where(
        videoMetadataWorks.bookUid.isNotNull() &
            videoMetadataProviderIdentities.provider.equals('anidb') &
            videoMetadataProviderIdentities.isPrimary.equals(true),
      );
    return <String>{
      for (final TypedResult row in await query.get())
        if (row.read(videoMetadataWorks.bookUid) case final String uid) uid,
    };
  }

  Future<void> replaceVideoMetadataRawSnapshots(
    String identityKey,
    List<VideoMetadataRawSnapshotsCompanion> snapshots,
  ) => transaction(() async {
    await (delete(videoMetadataRawSnapshots)..where(
          ($VideoMetadataRawSnapshotsTable t) =>
              t.identityKey.equals(identityKey),
        ))
        .go();
    for (final VideoMetadataRawSnapshotsCompanion snapshot in snapshots) {
      await into(
        videoMetadataRawSnapshots,
      ).insert(snapshot.copyWith(identityKey: Value<String>(identityKey)));
    }
  });

  Future<List<VideoMetadataRawSnapshotRow>> getVideoMetadataRawSnapshots(
    String identityKey,
  ) =>
      (select(videoMetadataRawSnapshots)
            ..where(
              ($VideoMetadataRawSnapshotsTable t) =>
                  t.identityKey.equals(identityKey),
            )
            ..orderBy(<OrderingTerm Function($VideoMetadataRawSnapshotsTable)>[
              ($VideoMetadataRawSnapshotsTable t) =>
                  OrderingTerm(expression: t.snapshotKind),
            ]))
          .get();

  /// Terms 是全局去重词典，replace 只替换本作品映射，不会删除其它作品仍引用的词。
  Future<void> replaceVideoMetadataTermsForWork({
    required int workId,
    required List<VideoMetadataTermsCompanion> terms,
    required List<VideoMetadataWorkTermsCompanion> mappings,
  }) => batch((Batch batch) {
    batch.insertAllOnConflictUpdate(videoMetadataTerms, terms);
    batch.deleteWhere(
      videoMetadataWorkTerms,
      ($VideoMetadataWorkTermsTable t) => t.workId.equals(workId),
    );
    batch.insertAll(videoMetadataWorkTerms, <VideoMetadataWorkTermsCompanion>[
      for (final VideoMetadataWorkTermsCompanion mapping in mappings)
        mapping.copyWith(workId: Value<int>(workId)),
    ]);
  });

  Future<List<VideoMetadataTermRow>> getVideoMetadataTermsForWork(
    int workId,
  ) async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        select(videoMetadataTerms).join(<Join<HasResultSet, dynamic>>[
            innerJoin(
              videoMetadataWorkTerms,
              videoMetadataWorkTerms.termKey.equalsExp(
                videoMetadataTerms.termKey,
              ),
            ),
          ])
          ..where(videoMetadataWorkTerms.workId.equals(workId))
          ..orderBy(<OrderingTerm>[
            OrderingTerm(expression: videoMetadataWorkTerms.sortOrder),
            OrderingTerm(expression: videoMetadataTerms.name),
          ]);
    final List<TypedResult> rows = await query.get();
    return <VideoMetadataTermRow>[
      for (final TypedResult row in rows) row.readTable(videoMetadataTerms),
    ];
  }

  /// 整体替换 work / season / episode 之一的职员表。人物与角色实体需先 upsert。
  ///
  /// [keepExisting] = true 时不删旧行，只追加库里还没有的关系（按唯一键
  /// `{owner, personKey, creditKind, roleName}` 判重）：来源本轮人物表残缺
  /// （MAL characters 端点抖动）时用它，免得残缺表覆盖上一轮的完整表。
  Future<void> replaceVideoMetadataCredits({
    int? workId,
    int? seasonId,
    int? episodeId,
    required List<VideoMetadataCreditsCompanion> credits,
    bool keepExisting = false,
  }) {
    _requireOneVideoMetadataOwner(
      workId: workId,
      seasonId: seasonId,
      episodeId: episodeId,
    );
    return replaceVideoMetadataCreditsOf(
      VideoMetadataOwners(
        workIds: <int>{?workId},
        seasonIds: <int>{?seasonId},
        episodeIds: <int>{?episodeId},
      ),
      <VideoMetadataCreditsCompanion>[
        for (final VideoMetadataCreditsCompanion credit in credits)
          credit.copyWith(
            workId: Value<int?>(workId),
            seasonId: Value<int?>(seasonId),
            episodeId: Value<int?>(episodeId),
          ),
      ],
      keepExisting: keepExisting,
    );
  }

  /// 把 [owners]（作品 / 季 / 集）名下的职员表整组换成 [credits]（每行自带归属列），
  /// 一次写完。[keepExisting] 见 [replaceVideoMetadataCredits]。
  Future<void> replaceVideoMetadataCreditsOf(
    VideoMetadataOwners owners,
    List<VideoMetadataCreditsCompanion> credits, {
    bool keepExisting = false,
  }) async {
    if (owners.isEmpty) return;
    await batch((Batch batch) {
      if (!keepExisting) {
        owners._forEach(
          videoMetadataCredits.workId,
          videoMetadataCredits.seasonId,
          videoMetadataCredits.episodeId,
          null,
          null,
          (Expression<bool> owned) =>
              batch.deleteWhere(videoMetadataCredits, (_) => owned),
        );
      }
      batch.insertAll(
        videoMetadataCredits,
        credits,
        mode: keepExisting ? InsertMode.insertOrIgnore : InsertMode.insert,
      );
    });
  }

  Future<List<VideoMetadataCreditRow>> getVideoMetadataCredits({
    int? workId,
    int? seasonId,
    int? episodeId,
  }) {
    _requireOneVideoMetadataOwner(
      workId: workId,
      seasonId: seasonId,
      episodeId: episodeId,
    );
    final SimpleSelectStatement<
      $VideoMetadataCreditsTable,
      VideoMetadataCreditRow
    >
    query = select(videoMetadataCredits);
    if (workId != null) {
      query.where(($VideoMetadataCreditsTable t) => t.workId.equals(workId));
    } else if (seasonId != null) {
      query.where(
        ($VideoMetadataCreditsTable t) => t.seasonId.equals(seasonId),
      );
    } else {
      query.where(
        ($VideoMetadataCreditsTable t) => t.episodeId.equals(episodeId!),
      );
    }
    query.orderBy(<OrderingTerm Function($VideoMetadataCreditsTable)>[
      ($VideoMetadataCreditsTable t) => OrderingTerm(expression: t.sortOrder),
      ($VideoMetadataCreditsTable t) => OrderingTerm(expression: t.id),
    ]);
    return query.get();
  }

  /// 整体替换 work / season / episode / person / character 之一的图片候选集。
  Future<void> replaceVideoMetadataImages({
    int? workId,
    int? seasonId,
    int? episodeId,
    String? personKey,
    String? characterKey,
    required List<VideoMetadataImagesCompanion> images,
  }) {
    _requireOneVideoMetadataOwner(
      workId: workId,
      seasonId: seasonId,
      episodeId: episodeId,
      personKey: personKey,
      characterKey: characterKey,
    );
    return replaceVideoMetadataImagesOf(
      VideoMetadataOwners(
        workIds: <int>{?workId},
        seasonIds: <int>{?seasonId},
        episodeIds: <int>{?episodeId},
        personKeys: <String>{?personKey},
        characterKeys: <String>{?characterKey},
      ),
      <VideoMetadataImagesCompanion>[
        for (final VideoMetadataImagesCompanion image in images)
          image.copyWith(
            workId: Value<int?>(workId),
            seasonId: Value<int?>(seasonId),
            episodeId: Value<int?>(episodeId),
            personKey: Value<String?>(personKey),
            characterKey: Value<String?>(characterKey),
          ),
      ],
    );
  }

  /// 把 [owners] 名下的图片候选整组换成 [images]（每行自带归属列），一次写完。
  Future<void> replaceVideoMetadataImagesOf(
    VideoMetadataOwners owners,
    List<VideoMetadataImagesCompanion> images,
  ) async {
    if (owners.isEmpty) return;
    await batch((Batch batch) {
      owners._forEach(
        videoMetadataImages.workId,
        videoMetadataImages.seasonId,
        videoMetadataImages.episodeId,
        videoMetadataImages.personKey,
        videoMetadataImages.characterKey,
        (Expression<bool> owned) =>
            batch.deleteWhere(videoMetadataImages, (_) => owned),
      );
      batch.insertAll(videoMetadataImages, images);
    });
  }

  Future<List<VideoMetadataImageRow>> getVideoMetadataImages({
    int? workId,
    int? seasonId,
    int? episodeId,
    String? personKey,
    String? characterKey,
  }) {
    _requireOneVideoMetadataOwner(
      workId: workId,
      seasonId: seasonId,
      episodeId: episodeId,
      personKey: personKey,
      characterKey: characterKey,
    );
    final SimpleSelectStatement<
      $VideoMetadataImagesTable,
      VideoMetadataImageRow
    >
    query = select(videoMetadataImages);
    if (workId != null) {
      query.where(($VideoMetadataImagesTable t) => t.workId.equals(workId));
    } else if (seasonId != null) {
      query.where(($VideoMetadataImagesTable t) => t.seasonId.equals(seasonId));
    } else if (episodeId != null) {
      query.where(
        ($VideoMetadataImagesTable t) => t.episodeId.equals(episodeId),
      );
    } else if (personKey != null) {
      query.where(
        ($VideoMetadataImagesTable t) => t.personKey.equals(personKey),
      );
    } else {
      query.where(
        ($VideoMetadataImagesTable t) => t.characterKey.equals(characterKey!),
      );
    }
    query.orderBy(<OrderingTerm Function($VideoMetadataImagesTable)>[
      ($VideoMetadataImagesTable t) => OrderingTerm(expression: t.kind),
      ($VideoMetadataImagesTable t) => OrderingTerm(expression: t.position),
      ($VideoMetadataImagesTable t) => OrderingTerm(expression: t.id),
    ]);
    return query.get();
  }

  /// 整体替换一部作品的在线附件，同时保留扫描器绑定的本地附件。
  Future<void> replaceOnlineVideoMetadataExtras(
    int workId,
    List<VideoMetadataExtrasCompanion> extras,
  ) => batch((Batch batch) {
    batch.deleteWhere(
      videoMetadataExtras,
      ($VideoMetadataExtrasTable t) =>
          t.workId.equals(workId) & t.sourceKind.equals('online'),
    );
    batch.insertAllOnConflictUpdate(
      videoMetadataExtras,
      <VideoMetadataExtrasCompanion>[
        for (final VideoMetadataExtrasCompanion extra in extras)
          extra.copyWith(workId: Value<int>(workId)),
      ],
    );
  });

  /// 新增或更新本地附件；同一个 VideoBook 只能绑定一部作品。
  Future<void> upsertVideoMetadataExtra(VideoMetadataExtrasCompanion extra) =>
      upsertVideoMetadataExtras(<VideoMetadataExtrasCompanion>[extra]);

  /// [upsertVideoMetadataExtra] 的批量版。
  Future<void> upsertVideoMetadataExtras(
    List<VideoMetadataExtrasCompanion> extras,
  ) async {
    if (extras.isEmpty) return;
    await batch(
      (Batch b) => b.insertAllOnConflictUpdate(videoMetadataExtras, extras),
    );
  }

  Future<List<VideoMetadataExtraRow>> getVideoMetadataExtras(int workId) =>
      (select(videoMetadataExtras)
            ..where(($VideoMetadataExtrasTable t) => t.workId.equals(workId))
            ..orderBy(<OrderingTerm Function($VideoMetadataExtrasTable)>[
              ($VideoMetadataExtrasTable t) =>
                  OrderingTerm(expression: t.sortOrder),
              ($VideoMetadataExtrasTable t) =>
                  OrderingTerm(expression: t.title),
            ]))
          .get();

  Future<List<VideoMetadataImageRow>> getAllVideoMetadataImages() =>
      (select(videoMetadataImages)
            ..orderBy(<OrderingTerm Function($VideoMetadataImagesTable)>[
              ($VideoMetadataImagesTable t) => OrderingTerm(expression: t.id),
            ]))
          .get();

  Future<List<VideoMetadataExtraRow>> getAllVideoMetadataExtras() =>
      (select(videoMetadataExtras)
            ..orderBy(<OrderingTerm Function($VideoMetadataExtrasTable)>[
              ($VideoMetadataExtrasTable t) =>
                  OrderingTerm(expression: t.workId),
              ($VideoMetadataExtrasTable t) =>
                  OrderingTerm(expression: t.sortOrder),
            ]))
          .get();

  Future<VideoMetadataExtraRow?> getVideoMetadataExtraByBook(
    String bookUid,
  ) async => (await getVideoMetadataExtrasByBooks(<String>[bookUid]))[bookUid];

  /// [bookUids] 各自绑定的附件行（没绑的不在结果里）。
  Future<Map<String, VideoMetadataExtraRow>> getVideoMetadataExtrasByBooks(
    Iterable<String> bookUids,
  ) async => <String, VideoMetadataExtraRow>{
    for (final VideoMetadataExtraRow row
        in await (select(videoMetadataExtras)..where(
              ($VideoMetadataExtrasTable t) => t.bookUid.isInKeys(bookUids),
            ))
            .get())
      row.bookUid!: row,
  };

  // ── video source scrape settings / runs / sidecar artifacts ───────

  Future<VideoSourceScrapeSettingRow?> getVideoSourceScrapeSettings(
    int sourceId,
  ) =>
      (select(videoSourceScrapeSettings)..where(
            ($VideoSourceScrapeSettingsTable t) => t.sourceId.equals(sourceId),
          ))
          .getSingleOrNull();

  Future<void> upsertVideoSourceScrapeSettings(
    VideoSourceScrapeSettingsCompanion settings,
  ) => into(videoSourceScrapeSettings).insertOnConflictUpdate(settings);

  Future<int> insertVideoSourceScrapeRun(VideoSourceScrapeRunsCompanion run) =>
      into(videoSourceScrapeRuns).insert(run);

  Future<void> updateVideoSourceScrapeRun(
    int runId,
    VideoSourceScrapeRunsCompanion patch,
  ) =>
      (update(videoSourceScrapeRuns)
            ..where(($VideoSourceScrapeRunsTable t) => t.id.equals(runId)))
          .write(patch.copyWith(id: const Value<int>.absent()));

  /// 每个来源保留的自动巡检运行记录条数：全部成功的与失败的各留这么多。
  static const int kVideoScrapeSweepRunsKeptPerSource = 50;

  /// 收尾一次运行：写终态 [patch]，并在同一事务里把运行记录裁到保留上限。正常收尾的
  /// 终态只经这里写，记录就不会只增不删；启动时补记的「中断」终态直接写（不在这里裁），下一次
  /// 收尾一并裁掉。
  ///
  /// 只裁自动巡检（scope = `sweep`）里已经结束、没有待确认项的运行，分两类各自计数，每个
  /// 来源（含 `source_id IS NULL` 那一组）每类留最近 [kVideoScrapeSweepRunsKeptPerSource] 条：
  /// 完整跑完且无失败的；带失败项或整次失败的。分开计数，成功的巡检再多也挤不掉失败记录。
  /// 带待确认项的、用户手动发起的、没有失败项的中断 / 取消都不删。
  ///
  /// 失败回看（[getUnresolvedVideoSourceScrapeRuns]）每个来源只读最近 20 条；被裁的失败运行
  /// 前面至少还有 [kVideoScrapeSweepRunsKeptPerSource] 条更新的，所以回看结果不变。
  ///
  /// 一次裁全部来源，所以旧库积压的记录在升级后第一次运行结束时就裁到位。被裁运行名下的
  /// sidecar 所有权记录只断开 `run_id`（外键 SET NULL），记录本身保留。
  Future<void> finishVideoSourceScrapeRun(
    int runId,
    VideoSourceScrapeRunsCompanion patch,
  ) => transaction(() async {
    await updateVideoSourceScrapeRun(runId, patch);
    await (delete(videoSourceScrapeRuns)..where(
          (_) => const CustomExpression<bool>(
            'id IN (SELECT id FROM (SELECT id, ROW_NUMBER() OVER ('
            "PARTITION BY source_id, (failed_works > 0 OR status = 'failed') "
            'ORDER BY started_at DESC, id DESC) AS age '
            'FROM video_source_scrape_runs '
            "WHERE scope = 'sweep' AND pending_confirmations = 0 "
            "AND (status IN ('completed', 'failed') OR (failed_works > 0 "
            "AND status IN ('interrupted', 'cancelled')))) "
            'WHERE age > $kVideoScrapeSweepRunsKeptPerSource)',
          ),
        ))
        .go();
  });

  /// 运行记录条数；[excludingId] 那条不算。
  Future<int> countVideoSourceScrapeRuns({int? excludingId}) async {
    final Expression<int> count = videoSourceScrapeRuns.id.count();
    final JoinedSelectStatement<HasResultSet, dynamic> query = selectOnly(
      videoSourceScrapeRuns,
    )..addColumns(<Expression<Object>>[count]);
    if (excludingId != null) {
      query.where(videoSourceScrapeRuns.id.equals(excludingId).not());
    }
    return (await query.getSingle()).read(count) ?? 0;
  }

  Future<VideoSourceScrapeRunRow?> getVideoSourceScrapeRun(int runId) =>
      (select(videoSourceScrapeRuns)
            ..where(($VideoSourceScrapeRunsTable t) => t.id.equals(runId)))
          .getSingleOrNull();

  Future<List<VideoSourceScrapeRunRow>> getVideoSourceScrapeRuns({
    int? sourceId,
    int limit = 50,
  }) {
    final SimpleSelectStatement<
      $VideoSourceScrapeRunsTable,
      VideoSourceScrapeRunRow
    >
    query = select(videoSourceScrapeRuns);
    if (sourceId != null) {
      query.where(
        ($VideoSourceScrapeRunsTable t) => t.sourceId.equals(sourceId),
      );
    }
    query
      ..orderBy(<OrderingTerm Function($VideoSourceScrapeRunsTable)>[
        ($VideoSourceScrapeRunsTable t) => OrderingTerm.desc(t.startedAt),
        ($VideoSourceScrapeRunsTable t) => OrderingTerm.desc(t.id),
      ])
      ..limit(limit);
    return query.get();
  }

  /// 某来源最近的、留下了待确认或失败作品的运行（新 → 旧）。只有这种运行带
  /// 挂起原因标记；全部成功的运行（如逐个导入时的单作品刮削）不占回看窗口。
  /// [sourceId] 为 null 取无来源本机视频那条刮削范围的运行（`source_id IS NULL`）。
  Future<List<VideoSourceScrapeRunRow>> getUnresolvedVideoSourceScrapeRuns({
    required int? sourceId,
    int limit = 20,
  }) =>
      (select(videoSourceScrapeRuns)
            ..where(
              ($VideoSourceScrapeRunsTable t) =>
                  (sourceId == null
                      ? t.sourceId.isNull()
                      : t.sourceId.equals(sourceId)) &
                  (t.pendingConfirmations.isBiggerThanValue(0) |
                      t.failedWorks.isBiggerThanValue(0)),
            )
            ..orderBy(<OrderingTerm Function($VideoSourceScrapeRunsTable)>[
              ($VideoSourceScrapeRunsTable t) => OrderingTerm.desc(t.startedAt),
              ($VideoSourceScrapeRunsTable t) => OrderingTerm.desc(t.id),
            ])
            ..limit(limit))
          .get();

  /// 是否仍有联网视频刮削正在写入。全局清理用它 fail closed，避免清完后活动任务
  /// 又把 work / sidecar ledger 写回来。
  Future<bool> hasRunningVideoSourceScrapeRun() async =>
      await (select(videoSourceScrapeRuns)
            ..where(
              ($VideoSourceScrapeRunsTable t) => t.status.equals('running'),
            )
            ..limit(1))
          .getSingleOrNull() !=
      null;

  /// 上一个进程留下的 `running` 刮削 run 一律收成 `interrupted`，返回收了几条。
  ///
  /// 硬退出跑不到 HomePage.dispose，`running` 行否则永远挂着「进行中」；真在跑的任务
  /// 活不过进程边界，终态行不动。由**宿主进程**在发起本进程任何刮削批次之前调一次：
  /// app 主进程开好主库会话后（`AppModel.initialise`）、服务端开库后
  /// （`runWithServerRuntime`）。F8 之前它挂在开库的 beforeOpen 里按 `isMainProcess`
  /// 跑——开库层替业务表做事，且任何一次主进程侧开库（备份恢复 / 路径改写 / 数据根迁移
  /// 临时开的库）都会把同进程里正在跑的 run 误收成中断。
  Future<int> interruptStaleVideoSourceScrapeRuns({int? finishedAt}) {
    final int now = finishedAt ?? DateTime.now().millisecondsSinceEpoch;
    return (update(
          videoSourceScrapeRuns,
        )..where(($VideoSourceScrapeRunsTable t) => t.status.equals('running')))
        .write(
          VideoSourceScrapeRunsCompanion(
            status: const Value<String>('interrupted'),
            phase: const Value<String?>('interrupted'),
            lastError: const Value<String?>(
              'Application ended before the scrape completed',
            ),
            updatedAt: Value<int>(now),
            finishedAt: Value<int?>(now),
          ),
        );
  }

  Future<VideoSidecarArtifactRow?> getVideoSidecarArtifactByPath(
    StoredPath path,
  ) =>
      (select(
            videoSidecarArtifacts,
          )..where(($VideoSidecarArtifactsTable t) => t.path.equalsValue(path)))
          .getSingleOrNull();

  Future<int> upsertVideoSidecarArtifact(
    VideoSidecarArtifactsCompanion artifact,
  ) async {
    if (!artifact.path.present) {
      throw ArgumentError('artifact path must be present');
    }
    await into(videoSidecarArtifacts).insert(
      artifact,
      onConflict: DoUpdate(
        (_) => artifact,
        target: <Column<Object>>[videoSidecarArtifacts.path],
      ),
    );
    final VideoSidecarArtifactRow row =
        await (select(videoSidecarArtifacts)..where(
              ($VideoSidecarArtifactsTable t) =>
                  t.path.equalsValue(artifact.path.value),
            ))
            .getSingle();
    return row.id;
  }

  Future<List<VideoSidecarArtifactRow>> getVideoSidecarArtifacts({
    int? sourceId,
    int? runId,
  }) {
    final SimpleSelectStatement<
      $VideoSidecarArtifactsTable,
      VideoSidecarArtifactRow
    >
    query = select(videoSidecarArtifacts);
    if (sourceId != null) {
      query.where(
        ($VideoSidecarArtifactsTable t) => t.sourceId.equals(sourceId),
      );
    }
    if (runId != null) {
      query.where(($VideoSidecarArtifactsTable t) => t.runId.equals(runId));
    }
    query.orderBy(<OrderingTerm Function($VideoSidecarArtifactsTable)>[
      ($VideoSidecarArtifactsTable t) => OrderingTerm(expression: t.path),
    ]);
    return query.get();
  }

  /// 原子清空全部视频刮削记录与可重建投影。
  ///
  /// 明确保留真实媒体结构与用户配置：不删 [VideoBooks]、[MediaCollections]、
  /// [MediaCollectionItems]、观看/字幕/标签数据，也不删
  /// [VideoSourceScrapeSettings]。合集可能是用户手动创建后再刮削，当前 schema
  /// 没有可靠 provenance，因此绝不能把「有 scrape meta」误当成刮削器拥有合集。
  /// 系列页是否展示由 primary AniDB identity 决定；本事务清掉 identity 后系列结果
  /// 自然消失，底层分组仍可供以后重新刮削。
  ///
  /// 封面文件的磁盘所有权只能由 app 层在事务前校验。调用方把已经证明是 Fushi
  /// 生成物的「当前路径」传进来，本方法只在路径仍与快照一致时原子清引用；其间
  /// 用户若换过封面，条件更新不会覆盖新选择。
  Future<void> clearAllVideoScrapeRecords({
    Map<String, StoredPath> clearBookCoverPaths = const <String, StoredPath>{},
    Map<int, StoredPath> clearCollectionCoverPaths = const <int, StoredPath>{},
    Map<int, StoredPath> clearLegacyScrapedMediaImagePaths =
        const <int, StoredPath>{},
    bool preserveAllSidecarArtifacts = false,
    Set<int>? clearSidecarArtifactIds,
  }) => transaction(() async {
    if (await hasRunningVideoSourceScrapeRun()) {
      throw const VideoScrapeRecordsBusyException();
    }
    for (final MapEntry<String, StoredPath> entry
        in clearBookCoverPaths.entries) {
      await (update(videoBooks)..where(
            ($VideoBooksTable t) =>
                t.bookUid.equals(entry.key) &
                t.coverPath.equalsValue(entry.value),
          ))
          .write(
            const VideoBooksCompanion(coverPath: Value<StoredPath?>(null)),
          );
    }
    for (final MapEntry<int, StoredPath> entry
        in clearCollectionCoverPaths.entries) {
      await (update(mediaCollections)..where(
            ($MediaCollectionsTable t) =>
                t.id.equals(entry.key) & t.coverPath.equalsValue(entry.value),
          ))
          .write(
            const MediaCollectionsCompanion(
              coverPath: Value<StoredPath?>(null),
            ),
          );
    }

    // sidecar ledger 对 canonical owner/run 使用 SET NULL，不会随父行级联，必须
    // 显式清；先删它也避免后续父表删除制造一批短暂的无主记录。
    if (preserveAllSidecarArtifacts) {
      // 文件校验前的事务预检：保留全部 ledger 作为所有权证据。
    } else if (clearSidecarArtifactIds case final Set<int> ids) {
      // 不用 `NOT IN(全部保护 ID)`：大型动画库会超过 Android/旧 SQLite
      // 常见的 999 绑定变量上限。这里只按固定小批次删除已确认可清的 ID。
      final List<int> orderedIds = ids.toList(growable: false)..sort();
      const int batchSize = 400;
      for (int offset = 0; offset < orderedIds.length; offset += batchSize) {
        final int end = (offset + batchSize < orderedIds.length)
            ? offset + batchSize
            : orderedIds.length;
        await (delete(videoSidecarArtifacts)..where(
              ($VideoSidecarArtifactsTable t) =>
                  t.id.isInKeys(orderedIds.sublist(offset, end)),
            ))
            .go();
      }
    } else {
      await delete(videoSidecarArtifacts).go();
    }
    await delete(videoSourceScrapeRuns).go();

    // `source='local'` 是用户在合集详情中“按季拆分”后建立的前传/续作结构，
    // 不属于刮削缓存；全量清理只能删外部 provider 关系。
    await (delete(collectionRelations)..where(
          ($CollectionRelationsTable t) => t.source.equals('local').not(),
        ))
        .go();
    await delete(collectionScrapeMeta).go();
    await delete(videoScrapeMeta).go();
    // v68 会把旧 collection_scrape_meta.backdrop_path 搬入 media_images，
    // 但迁移行没有 sourceUrl。调用方携带清理前 meta 快照作精确 CAS，避免把
    // 这类遗留刮削投影误认成手工附加图；其余 sourceUrl=null 仍全部保留。
    for (final MapEntry<int, StoredPath> entry
        in clearLegacyScrapedMediaImagePaths.entries) {
      await (delete(mediaImages)..where(
            ($MediaImagesTable t) =>
                t.collectionId.equals(entry.key) &
                t.path.equalsValue(entry.value) &
                t.kind.equals('backdrop') &
                t.sourceUrl.isNull() &
                t.userChosen.equals(false),
          ))
          .go();
    }
    // 有远端来源的行是可重建刮削投影；无来源且未被上方精确命中的行是手工图。
    // 用户亲手选的图（v187 段 8 来源锁，可能带在线原地址）不是刮削投影，一律保留。
    await (delete(mediaImages)..where(
          ($MediaImagesTable t) =>
              t.sourceUrl.isNotNull() & t.userChosen.equals(false),
        ))
        .go();

    // work 删除会级联 seasons / episodes / owner identities / snapshots /
    // work_terms / credits / images / extras；people / characters / terms 是独立
    // 字典根，必须随后显式清掉，否则全量清理仍会留下孤儿资料。
    await delete(videoMetadataWorks).go();
    await delete(videoMetadataPeople).go();
    await delete(videoMetadataCharacters).go();
    await delete(videoMetadataTerms).go();
  });

  /// 视频库刮削展示层依赖的任一表变化信号。与 uid watcher 正交：清资料/封面时
  /// VideoBooks 的 uid 集合不变，单靠 uid 流会被消费方去重，系列页便停在旧快照。
  Stream<void> watchVideoScrapePresentationChanged() {
    late final StreamController<void> controller;
    StreamSubscription<void>? updatesSub;
    controller = StreamController<void>(
      onListen: () {
        updatesSub =
            tableUpdates(
              TableUpdateQuery.onAllTables(
                <ResultSetImplementation<dynamic, dynamic>>[
                  videoScrapeMeta,
                  collectionScrapeMeta,
                  videoSourceScrapeRuns,
                  mediaImages,
                  videoMetadataWorks,
                  videoMetadataProviderIdentities,
                  videoMetadataSeasons,
                  videoMetadataEpisodes,
                  videoMetadataImages,
                  videoMetadataExtras,
                ],
              ),
            ).listen((_) {
              if (!controller.isClosed) controller.add(null);
            });
      },
      onCancel: () async {
        await updatesSub?.cancel();
      },
    );
    return controller.stream;
  }

  // ── durable video download pipeline（schema v78）──────────────────

  Future<void> upsertVideoDownloadJob(VideoDownloadJobsCompanion job) async {
    if (!job.jobId.present) {
      throw ArgumentError('video download job requires jobId');
    }
    await into(videoDownloadJobs).insert(
      job,
      onConflict: DoUpdate(
        (_) => job,
        target: <Column<Object>>[videoDownloadJobs.jobId],
      ),
    );
  }

  Future<VideoDownloadJobRow?> getVideoDownloadJob(String jobId) =>
      (select(videoDownloadJobs)
            ..where(($VideoDownloadJobsTable t) => t.jobId.equals(jobId)))
          .getSingleOrNull();

  Future<VideoDownloadJobRow?> findVideoDownloadJobByFingerprintAndTorrentHash(
    String fingerprint,
    String torrentHash,
  ) =>
      (select(videoDownloadJobs)..where(
            ($VideoDownloadJobsTable t) =>
                t.fingerprint.equals(fingerprint) &
                t.torrentHash.equals(torrentHash),
          ))
          .getSingleOrNull();

  /// 全部任务（任务面板、互联 host 列表、备份这类确实要列全表的读者）。按某个身份找
  /// 任务走下面的定向查询，不要拿全表再在内存里过滤。
  Future<List<VideoDownloadJobRow>> getVideoDownloadJobs() =>
      (select(videoDownloadJobs)..orderBy(_videoDownloadJobOrder)).get();

  /// 同一指纹（同一作品 + 同一发布范围）下的全部任务，走
  /// `idx_video_download_jobs_fingerprint_torrent` 的前缀列。
  Future<List<VideoDownloadJobRow>> getVideoDownloadJobsByFingerprint(
    String fingerprint,
  ) =>
      (select(videoDownloadJobs)
            ..where(
              ($VideoDownloadJobsTable t) => t.fingerprint.equals(fingerprint),
            )
            ..orderBy(_videoDownloadJobOrder))
          .get();

  /// 种子身份（info hash 或后端任务 id）命中 [torrentIds] 任一的任务，大小写不敏感；
  /// 走 v184 的 `lower(torrent_hash)` / `lower(backend_task_id)` 表达式索引。
  Future<List<VideoDownloadJobRow>> getVideoDownloadJobsByTorrentIds(
    Iterable<String> torrentIds,
  ) async {
    final List<String> ids = <String>{
      for (final String id in torrentIds)
        if (id.trim().isNotEmpty) id.trim().toLowerCase(),
    }.toList();
    if (ids.isEmpty) return const <VideoDownloadJobRow>[];
    final List<VideoDownloadJobRow> out = <VideoDownloadJobRow>[];
    // SQLite 绑定参数上限按 900 一批。
    for (int start = 0; start < ids.length; start += 900) {
      final List<String> chunk = ids.sublist(
        start,
        (start + 900).clamp(0, ids.length),
      );
      out.addAll(
        await (select(videoDownloadJobs)
              ..where(
                ($VideoDownloadJobsTable t) =>
                    (t.torrentHash.isNotNull() &
                        t.torrentHash.lower().isInKeys(chunk)) |
                    (t.backendTaskId.isNotNull() &
                        t.backendTaskId.lower().isInKeys(chunk)),
              )
              ..orderBy(_videoDownloadJobOrder))
            .get(),
      );
    }
    return out;
  }

  /// 元数据身份（`metadata_provider` + `external_id`）按 [videoIdentityFold] 与 [identities]
  /// 任一相等的任务；走 v184 的 `idx_video_download_jobs_metadata_identity` 表达式索引
  /// （`lower(trim(…))`，查询经 [videoIdentityFoldSql] 发出同一表达式）。
  ///
  /// [videoIdentityFold] 就是 SQLite `lower(trim(x))` 的 Dart 版，所以返回的行与「两边
  /// [videoIdentityFold] 相等」的行完全一致；口径比它严的调用方（在场判定的外部 id 只按
  /// [videoIdentityTrim] 比、区分大小写）在返回的行上收窄即可，不会漏行。规范化后空
  /// provider / 空 id 的身份忽略。顺序同 [getVideoDownloadJobs]。
  Future<List<VideoDownloadJobRow>> getVideoDownloadJobsByMetadataIdentities(
    Iterable<({String provider, String externalId})> identities,
  ) async {
    final List<({String provider, String externalId})> keys =
        <({String provider, String externalId})>{
          for (final ({String provider, String externalId}) identity
              in identities)
            if ((
                  provider: videoIdentityFold(identity.provider),
                  externalId: videoIdentityFold(identity.externalId),
                )
                case final ({String provider, String externalId}) key
                when key.provider.isNotEmpty && key.externalId.isNotEmpty)
              key,
        }.toList();
    if (keys.isEmpty) return const <VideoDownloadJobRow>[];
    final List<VideoDownloadJobRow> out = <VideoDownloadJobRow>[];
    // 每个身份两个绑定参数，SQLite 绑定参数上限按 900 一批。
    for (int start = 0; start < keys.length; start += 450) {
      final List<({String provider, String externalId})> chunk = keys.sublist(
        start,
        (start + 450).clamp(0, keys.length),
      );
      out.addAll(
        await (select(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) => Expression.or(<Expression<bool>>[
                for (final ({String provider, String externalId}) key in chunk)
                  videoIdentityFoldSql(
                        t.metadataProvider,
                      ).equals(key.provider) &
                      videoIdentityFoldSql(t.externalId).equals(key.externalId),
              ]),
            ))
            .get(),
      );
    }
    out.sort(_compareVideoDownloadJobs);
    return out;
  }

  /// 目标来源已解除绑定（来源被删，外键置空）或不在 [liveSourceIds] 里的已完成任务。
  Future<List<VideoDownloadJobRow>> getCompletedVideoDownloadJobsOutsideSources(
    Set<int> liveSourceIds,
  ) =>
      (select(videoDownloadJobs)
            ..where(
              ($VideoDownloadJobsTable t) =>
                  t.lifecycle.equals(VideoDownloadJobLifecycle.completed) &
                  (t.targetSourceId.isNull() |
                      t.targetSourceId.isNotInKeys(liveSourceIds)),
            )
            ..orderBy(_videoDownloadJobOrder))
          .get();

  /// 按任务 id 取（主键），顺序同 [getVideoDownloadJobs]；不存在的 id 跳过。
  Future<List<VideoDownloadJobRow>> getVideoDownloadJobsByIds(
    Iterable<String> jobIds,
  ) async {
    final List<String> ids = jobIds.toSet().toList();
    if (ids.isEmpty) return const <VideoDownloadJobRow>[];
    final List<VideoDownloadJobRow> out = <VideoDownloadJobRow>[];
    for (int start = 0; start < ids.length; start += 900) {
      out.addAll(
        await (select(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) => t.jobId.isInKeys(
                ids.sublist(start, (start + 900).clamp(0, ids.length)),
              ),
            ))
            .get(),
      );
    }
    out.sort(_compareVideoDownloadJobs);
    return out;
  }

  Stream<List<VideoDownloadJobRow>> watchVideoDownloadJobs() =>
      (select(videoDownloadJobs)
            ..orderBy(<OrderingTerm Function($VideoDownloadJobsTable)>[
              ($VideoDownloadJobsTable t) => OrderingTerm.desc(t.priority),
              ($VideoDownloadJobsTable t) => OrderingTerm.desc(t.createdAt),
              ($VideoDownloadJobsTable t) => OrderingTerm(expression: t.jobId),
            ]))
          .watch();

  Future<int> updateVideoDownloadJob(
    String jobId,
    VideoDownloadJobsCompanion patch,
  ) => (update(
    videoDownloadJobs,
  )..where(($VideoDownloadJobsTable t) => t.jobId.equals(jobId))).write(patch);

  Future<int> deleteVideoDownloadJob(String jobId) => (delete(
    videoDownloadJobs,
  )..where(($VideoDownloadJobsTable t) => t.jobId.equals(jobId))).go();

  /// 原子领取下一条到期任务。lifecycle 保持 active；worker 是否正在处理完全由 lease
  /// 字段表达。lease 已过期即允许新进程接管，更新带完整 CAS 条件，两个 worker 不能
  /// 同时拿到同一任务。
  ///
  /// [dueAt] 是判到期（含租约过期）的截止时刻，缺省 [nowAt]：一轮领到空的调用方传本轮
  /// 起点（`due_work_round.dart`），本轮里处理过又排到之后的就不会再领。
  Future<VideoDownloadJobRow?> claimNextVideoDownloadJob({
    required String workerId,
    required int nowAt,
    int? dueAt,
    required int leaseDurationMs,
  }) async {
    if (workerId.isEmpty) throw ArgumentError.value(workerId, 'workerId');
    if (leaseDurationMs <= 0) {
      throw ArgumentError.value(leaseDurationMs, 'leaseDurationMs');
    }
    final int claimExpiresAt = nowAt + leaseDurationMs;
    final int cutoff = dueAt ?? nowAt;
    return transaction(() async {
      for (int attempt = 0; attempt < 4; attempt++) {
        final VideoDownloadJobRow? candidate =
            await (select(videoDownloadJobs)
                  ..where(($VideoDownloadJobsTable t) {
                    final Expression<bool> due =
                        t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                        (t.nextAttemptAt.isNull() |
                            t.nextAttemptAt.isSmallerOrEqualValue(cutoff));
                    final Expression<bool> unclaimed = t.claimedBy.isNull();
                    final Expression<bool> abandoned =
                        t.claimExpiresAt.isNotNull() &
                        t.claimExpiresAt.isSmallerOrEqualValue(cutoff);
                    return due & (unclaimed | abandoned);
                  })
                  ..orderBy(<OrderingTerm Function($VideoDownloadJobsTable)>[
                    ($VideoDownloadJobsTable t) =>
                        OrderingTerm.desc(t.priority),
                    ($VideoDownloadJobsTable t) =>
                        OrderingTerm(expression: t.createdAt),
                    ($VideoDownloadJobsTable t) =>
                        OrderingTerm(expression: t.jobId),
                  ])
                  ..limit(1))
                .getSingleOrNull();
        if (candidate == null) return null;

        final int changed =
            await (update(videoDownloadJobs)
                  ..where(($VideoDownloadJobsTable t) {
                    final Expression<bool> due =
                        t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                        (t.nextAttemptAt.isNull() |
                            t.nextAttemptAt.isSmallerOrEqualValue(cutoff));
                    final Expression<bool> unclaimed = t.claimedBy.isNull();
                    final Expression<bool> abandoned =
                        t.claimExpiresAt.isNotNull() &
                        t.claimExpiresAt.isSmallerOrEqualValue(cutoff);
                    return t.jobId.equals(candidate.jobId) &
                        due &
                        (unclaimed | abandoned);
                  }))
                .write(
                  VideoDownloadJobsCompanion(
                    nextAttemptAt: const Value<int?>(null),
                    claimedBy: Value<String?>(workerId),
                    claimExpiresAt: Value<int?>(claimExpiresAt),
                    lastError: const Value<String?>(null),
                    updatedAt: Value<int>(nowAt),
                  ),
                );
        if (changed == 1) return getVideoDownloadJob(candidate.jobId);
      }
      return null;
    });
  }

  Future<bool> renewVideoDownloadJobClaim({
    required String jobId,
    required String workerId,
    required int nowAt,
    required int leaseDurationMs,
  }) async {
    if (workerId.isEmpty) throw ArgumentError.value(workerId, 'workerId');
    if (leaseDurationMs <= 0) {
      throw ArgumentError.value(leaseDurationMs, 'leaseDurationMs');
    }
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                  t.claimedBy.equals(workerId) &
                  t.claimExpiresAt.isBiggerThanValue(nowAt),
            ))
            .write(
              VideoDownloadJobsCompanion(
                claimExpiresAt: Value<int?>(nowAt + leaseDurationMs),
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  }

  /// 当前 worker 失败后按 maxAttempts 决定继续 active 退避还是进入终态 failed。
  Future<bool> retryVideoDownloadJob({
    required String jobId,
    required String workerId,
    required String error,
    required int nowAt,
    required int nextAttemptAt,
  }) => transaction(() async {
    final VideoDownloadJobRow? row = await getVideoDownloadJob(jobId);
    if (row == null ||
        row.lifecycle != VideoDownloadJobLifecycle.active ||
        row.claimedBy != workerId) {
      return false;
    }
    final int nextAttemptCount = row.attemptCount + 1;
    final bool exhausted = nextAttemptCount >= row.maxAttempts;
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                  t.claimedBy.equals(workerId),
            ))
            .write(
              VideoDownloadJobsCompanion(
                lifecycle: Value<String>(
                  exhausted
                      ? VideoDownloadJobLifecycle.failed
                      : VideoDownloadJobLifecycle.active,
                ),
                attemptCount: Value<int>(nextAttemptCount),
                nextAttemptAt: Value<int?>(exhausted ? null : nextAttemptAt),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: Value<String?>(error),
                updatedAt: Value<int>(nowAt),
                completedAt: Value<int?>(exhausted ? nowAt : null),
              ),
            );
    return changed == 1;
  });

  Future<bool> completeVideoDownloadJob({
    required String jobId,
    required String workerId,
    required int completedAt,
  }) async {
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                  t.claimedBy.equals(workerId),
            ))
            .write(
              VideoDownloadJobsCompanion(
                lifecycle: const Value<String>(
                  VideoDownloadJobLifecycle.completed,
                ),
                stageProgress: const Value<double>(1.0),
                nextAttemptAt: const Value<int?>(null),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: const Value<String?>(null),
                updatedAt: Value<int>(completedAt),
                completedAt: Value<int?>(completedAt),
              ),
            );
    return changed == 1;
  }

  /// CAS 推进到下一业务阶段并释放 lease，让调度器立即领取下一阶段。lifecycle 不随
  /// 阶段切换；只有 completed/failed/cancelled 等生命周期 API 才改它。
  ///
  /// [resetAttempts] defaults to true because reaching a new stage is real
  /// progress. A caller that only regains ground it already held (re-adding a
  /// backend task that disappeared) passes false, otherwise the retry budget
  /// is refunded on every lap of a stuck cycle and no attempt limit can ever
  /// be reached.
  Future<bool> advanceVideoDownloadJobStage({
    required String jobId,
    required String workerId,
    required String stage,
    required int nowAt,
    double? progress,
    String? backendTaskId,
    String? torrentHash,
    StoredPath? observedSavePath,
    String? targetRelativeRoot,
    bool resetAttempts = true,
  }) async {
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                  t.claimedBy.equals(workerId),
            ))
            .write(
              VideoDownloadJobsCompanion(
                stage: Value<String>(stage),
                stageProgress: progress == null
                    ? const Value<double>.absent()
                    : Value<double>(progress),
                backendTaskId: backendTaskId == null
                    ? const Value<String?>.absent()
                    : Value<String?>(backendTaskId),
                torrentHash: torrentHash == null
                    ? const Value<String?>.absent()
                    : Value<String?>(torrentHash),
                observedSavePath: observedSavePath == null
                    ? const Value<StoredPath?>.absent()
                    : Value<StoredPath?>(observedSavePath),
                targetRelativeRoot: targetRelativeRoot == null
                    ? const Value<String?>.absent()
                    : Value<String?>(targetRelativeRoot),
                attemptCount: resetAttempts
                    ? const Value<int>(0)
                    : const Value<int>.absent(),
                nextAttemptAt: const Value<int?>(null),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: const Value<String?>(null),
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  }

  /// 需要用户处理的可恢复状态。保持 stage 原样，释放 lease，避免后台继续抢占。
  Future<bool> markVideoDownloadJobNeedsAttention({
    required String jobId,
    required String workerId,
    required String error,
    required int nowAt,
  }) async {
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                  t.claimedBy.equals(workerId),
            ))
            .write(
              VideoDownloadJobsCompanion(
                lifecycle: const Value<String>(
                  VideoDownloadJobLifecycle.needsAttention,
                ),
                nextAttemptAt: const Value<int?>(null),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: Value<String?>(error),
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  }

  /// Explicit user retry. Only recoverable terminal/actionable states may
  /// become active; a running or completed job is never silently rewound.
  Future<bool> retryVideoDownloadJobByUser({
    required String jobId,
    required int nowAt,
    bool rewindToEnqueue = false,
  }) async {
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.isInKeys(<String>[
                    VideoDownloadJobLifecycle.needsAttention,
                    VideoDownloadJobLifecycle.failed,
                  ]),
            ))
            .write(
              VideoDownloadJobsCompanion(
                lifecycle: const Value<String>(
                  VideoDownloadJobLifecycle.active,
                ),
                stage: rewindToEnqueue
                    ? const Value<String>(VideoDownloadJobStage.enqueue)
                    : const Value<String>.absent(),
                stageProgress: rewindToEnqueue
                    ? const Value<double>(0)
                    : const Value<double>.absent(),
                backendTaskId: rewindToEnqueue
                    ? const Value<String?>(null)
                    : const Value<String?>.absent(),
                attemptCount: const Value<int>(0),
                nextAttemptAt: const Value<int?>(null),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: const Value<String?>(null),
                completedAt: const Value<int?>(null),
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  }

  /// 订阅自动重派：把既有的 `failed` / `needsAttention` 任务放回 `active`，
  /// 而**不是**再克隆一份新任务。
  ///
  /// 为什么不复用 [retryVideoDownloadJobByUser]：它把 `attemptCount` 清零，语义是
  /// 「人按了重试按钮」——人每按一次，人自己就是那道闸门。自动重派没有这道闸门，
  /// 清零等于无上限重试。
  ///
  /// 上限的账本就是 [VideoDownloadJobs] 的 `attemptCount` 本身，不新增列：它的
  /// 定义就是「这个任务累计消耗了多少次重试预算」，而一次自动重派确实是一次重试。
  /// `maxAttempts` 是流水线进程内退避的预算，`attemptCount - maxAttempts` 即自动
  /// 重派已经额外借走的格数；借满 [autoRetryBudget] 之后本方法返回 false，任务
  /// 原样停在 `failed` / `needsAttention` 等用户处理。面板的重试按钮走
  /// [retryVideoDownloadJobByUser] 把 `attemptCount` 清零，于是人工干预天然地把
  /// 自动预算也一起恢复了——不需要第二处状态，也就没有第二处会写歪的地方。
  ///
  /// 入口状态被归一化：`failed` 的任务 `attemptCount` 已经等于 `maxAttempts`，而
  /// `needsAttention` 的任务可能还是 0（[markVideoDownloadJobNeedsAttention] 不
  /// 消耗预算）。统一写成 `maxAttempts + 已借用 + 1`，两条路径每次自动重派各消耗
  /// 一格，不用为 needsAttention 单开一个分支。
  ///
  /// `stage` / `backendTaskId` / `torrentHash` 一律保留，不倒回 enqueue：
  /// `needsAttention` 的后端 torrent 可能还在跑，重新推一遍等于让同一个 infohash
  /// 挂上第二条工作流。`lastError` 也保留——故障还没排除时它是唯一的诊断线索。
  Future<bool> reviveVideoDownloadJobForSubscription({
    required String jobId,
    required int autoRetryBudget,
    required int nowAt,
  }) {
    if (autoRetryBudget <= 0) {
      throw ArgumentError.value(autoRetryBudget, 'autoRetryBudget');
    }
    return transaction(() async {
      final VideoDownloadJobRow? row = await getVideoDownloadJob(jobId);
      if (row == null) return false;
      if (row.lifecycle != VideoDownloadJobLifecycle.failed &&
          row.lifecycle != VideoDownloadJobLifecycle.needsAttention) {
        return false;
      }
      final int borrowed = row.attemptCount > row.maxAttempts
          ? row.attemptCount - row.maxAttempts
          : 0;
      if (borrowed >= autoRetryBudget) return false;
      final int changed =
          await (update(videoDownloadJobs)..where(
                ($VideoDownloadJobsTable t) =>
                    t.jobId.equals(jobId) &
                    t.lifecycle.isInKeys(<String>[
                      VideoDownloadJobLifecycle.failed,
                      VideoDownloadJobLifecycle.needsAttention,
                    ]),
              ))
              .write(
                VideoDownloadJobsCompanion(
                  lifecycle: const Value<String>(
                    VideoDownloadJobLifecycle.active,
                  ),
                  attemptCount: Value<int>(row.maxAttempts + borrowed + 1),
                  nextAttemptAt: const Value<int?>(null),
                  claimedBy: const Value<String?>(null),
                  claimExpiresAt: const Value<int?>(null),
                  completedAt: const Value<int?>(null),
                  updatedAt: Value<int>(nowAt),
                ),
              );
      return changed == 1;
    });
  }

  /// 用户显式调整单个任务的排队优先级。
  ///
  /// `priority` 早就参与取任务的排序（三处 `OrderingTerm.desc(t.priority)` +
  /// 索引 `(lifecycle, next_attempt_at, priority DESC, created_at)`），但在此之前
  /// **没有任何写入口**：它只在建任务时从请求里带一次，而请求方从不传非默认值。
  /// 于是这一列一直恒为 0，「排队顺序」实际退化成纯粹的 created_at 先来后到，
  /// 用户报障「没办法设置每个任务的优先权」说的就是这个。
  ///
  /// 只改 priority 与 updatedAt：优先级是排队意图，不该顺带改动生命周期、阶段
  /// 或重试预算——那些各有各的入口。
  Future<bool> setVideoDownloadJobPriority({
    required String jobId,
    required int priority,
    required int nowAt,
  }) async {
    final int changed =
        await (update(
          videoDownloadJobs,
        )..where(($VideoDownloadJobsTable t) => t.jobId.equals(jobId))).write(
          VideoDownloadJobsCompanion(
            priority: Value<int>(priority),
            updatedAt: Value<int>(nowAt),
          ),
        );
    return changed == 1;
  }

  /// 写 / 清任务的字幕条目钉选（v185 `subtitle_pin_json`，[pin] 为 null = 清掉，回到全局
  /// 字幕语言自动匹配）。只改钉选与 updatedAt。返回任务是否存在。
  Future<bool> setVideoDownloadJobSubtitlePin({
    required String jobId,
    required VideoDownloadSubtitlePin? pin,
    required int nowAt,
  }) async {
    final int changed =
        await (update(
          videoDownloadJobs,
        )..where(($VideoDownloadJobsTable t) => t.jobId.equals(jobId))).write(
          VideoDownloadJobsCompanion(
            subtitlePin: Value<VideoDownloadSubtitlePin?>(pin),
            updatedAt: Value<int>(nowAt),
          ),
        );
    return changed == 1;
  }

  /// 记下任务在下载途中已提前整理进受管来源（v185 `imported_early_at`，边下边播；种子
  /// 挪进来源那一步之后立刻写，不等入库成败——入库失败的由下完后的整理认领再入）。只在还没
  /// 记过时写（第一次提前入库的时刻不被后来的重放覆盖），任务的阶段 / 生命周期不动——
  /// 它仍在 `download` 阶段被跟踪进度。返回这次是否写下了标记（任务不存在或已记过为 false）。
  Future<bool> markVideoDownloadJobImportedEarly({
    required String jobId,
    required int at,
  }) async {
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) & t.importedEarlyAt.isNull(),
            ))
            .write(
              VideoDownloadJobsCompanion(
                importedEarlyAt: Value<int?>(at),
                updatedAt: Value<int>(at),
              ),
            );
    return changed == 1;
  }

  /// Explicit user resume. A cancelled job is paused durable state, not a
  /// failed retry: preserve its current stage when the backend task still
  /// exists, or rewind only when the embedded fast-resume entry disappeared.
  Future<bool> resumeCancelledVideoDownloadJobByUser({
    required String jobId,
    required int nowAt,
    bool rewindToEnqueue = false,
  }) async {
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.equals(VideoDownloadJobLifecycle.cancelled),
            ))
            .write(
              VideoDownloadJobsCompanion(
                lifecycle: const Value<String>(
                  VideoDownloadJobLifecycle.active,
                ),
                stage: rewindToEnqueue
                    ? const Value<String>(VideoDownloadJobStage.enqueue)
                    : const Value<String>.absent(),
                stageProgress: rewindToEnqueue
                    ? const Value<double>(0)
                    : const Value<double>.absent(),
                backendTaskId: rewindToEnqueue
                    ? const Value<String?>(null)
                    : const Value<String?>.absent(),
                attemptCount: const Value<int>(0),
                nextAttemptAt: const Value<int?>(null),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: const Value<String?>(null),
                completedAt: const Value<int?>(null),
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  }

  /// The embedded engine can lose a task when its fast-resume snapshot is
  /// missing after an unclean process exit. Rewind the claimed durable job so
  /// the original resource selection is resolved and enqueued again.
  ///
  /// A rewind is a retry, not a fresh start: it consumes one attempt and turns
  /// into [VideoDownloadJobLifecycle.failed] once the budget is exhausted.
  /// Without that cap a task the engine can never hold (full disk, invalid
  /// torrent, a fast-resume entry that never survives a round) re-enqueues
  /// itself forever while the surface reports an eternally running job.
  /// [error] stays visible as `lastError` so the loop is diagnosable while it
  /// is still retrying.
  Future<bool> rewindVideoDownloadJobToEnqueue({
    required String jobId,
    required String workerId,
    required String error,
    required int nowAt,
    required int nextAttemptAt,
  }) => transaction(() async {
    final VideoDownloadJobRow? row = await getVideoDownloadJob(jobId);
    if (row == null ||
        row.lifecycle != VideoDownloadJobLifecycle.active ||
        row.claimedBy != workerId) {
      return false;
    }
    final int nextAttemptCount = row.attemptCount + 1;
    final bool exhausted = nextAttemptCount >= row.maxAttempts;
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                  t.claimedBy.equals(workerId),
            ))
            .write(
              VideoDownloadJobsCompanion(
                lifecycle: Value<String>(
                  exhausted
                      ? VideoDownloadJobLifecycle.failed
                      : VideoDownloadJobLifecycle.active,
                ),
                stage: const Value<String>(VideoDownloadJobStage.enqueue),
                stageProgress: const Value<double>(0),
                backendTaskId: const Value<String?>(null),
                attemptCount: Value<int>(nextAttemptCount),
                nextAttemptAt: Value<int?>(exhausted ? null : nextAttemptAt),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: Value<String?>(error),
                completedAt: Value<int?>(exhausted ? nowAt : null),
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  });

  /// Explicit user cancellation. Files and backend tasks are deliberately not
  /// deleted here; the app layer pauses a matching backend task first when the
  /// backend exposes that capability.
  Future<bool> cancelVideoDownloadJobByUser({
    required String jobId,
    required int nowAt,
  }) async {
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.isInKeys(<String>[
                    VideoDownloadJobLifecycle.active,
                    VideoDownloadJobLifecycle.needsAttention,
                    VideoDownloadJobLifecycle.failed,
                  ]),
            ))
            .write(
              VideoDownloadJobsCompanion(
                lifecycle: const Value<String>(
                  VideoDownloadJobLifecycle.cancelled,
                ),
                nextAttemptAt: const Value<int?>(null),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: const Value<String?>(null),
                completedAt: Value<int?>(nowAt),
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  }

  /// 不推进 stage 的主动让权；nextAttemptAt 为 null 表示立即可重领。
  ///
  /// [lastError] 缺省不动该列；给值时一并写入（等下载后端答复时记下在等什么，
  /// 不计重试次数、不进终态）。
  Future<bool> releaseVideoDownloadJobClaim({
    required String jobId,
    required String workerId,
    required int nowAt,
    int? nextAttemptAt,
    Value<String?> lastError = const Value<String?>.absent(),
  }) async {
    final int changed =
        await (update(videoDownloadJobs)..where(
              ($VideoDownloadJobsTable t) =>
                  t.jobId.equals(jobId) &
                  t.lifecycle.equals(VideoDownloadJobLifecycle.active) &
                  t.claimedBy.equals(workerId),
            ))
            .write(
              VideoDownloadJobsCompanion(
                nextAttemptAt: Value<int?>(nextAttemptAt),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                lastError: lastError,
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  }

  Future<void> upsertVideoDownloadJobFile(
    VideoDownloadJobFilesCompanion file,
  ) => writeVideoDownloadJobFiles(
    upserts: <VideoDownloadJobFilesCompanion>[file],
  );

  /// 一批任务文件行一次写齐（一个事务、监听者收到一次变更），返回真正写了的行数。
  /// 多行不在循环里逐行调单行写口（lint `fushi_batch_db_writes`）。
  ///
  /// [updates]（行 id → 改动）只写内容真变了的行：除 `updatedAt` 外每一列都与库里相同的
  /// 跳过、不推进 `updatedAt`；已不在库里的 id 跳过。[upserts] 按 `(jobId, 种子内路径)`
  /// 新建或覆盖。
  Future<int> writeVideoDownloadJobFiles({
    Map<int, VideoDownloadJobFilesCompanion> updates =
        const <int, VideoDownloadJobFilesCompanion>{},
    List<VideoDownloadJobFilesCompanion> upserts =
        const <VideoDownloadJobFilesCompanion>[],
  }) async {
    for (final VideoDownloadJobFilesCompanion file in upserts) {
      if (!file.jobId.present || !file.originalRelativePath.present) {
        throw ArgumentError(
          'download job file requires jobId and original path',
        );
      }
    }
    if (updates.isEmpty && upserts.isEmpty) return 0;
    return transaction(() async {
      final Map<int, VideoDownloadJobFilesCompanion> changed =
          <int, VideoDownloadJobFilesCompanion>{
            if (updates.isNotEmpty)
              for (final VideoDownloadJobFileRow row in await (select(
                videoDownloadJobFiles,
              )..where((t) => t.id.isInKeys(updates.keys))).get())
                if (_changesJobFile(row, updates[row.id]!))
                  row.id: updates[row.id]!,
          };
      if (changed.isEmpty && upserts.isEmpty) return 0;
      await batch((Batch b) {
        for (final MapEntry<int, VideoDownloadJobFilesCompanion> e
            in changed.entries) {
          b.update(
            videoDownloadJobFiles,
            e.value,
            where: ($VideoDownloadJobFilesTable t) => t.id.equals(e.key),
          );
        }
        for (final VideoDownloadJobFilesCompanion file in upserts) {
          b.insert(
            videoDownloadJobFiles,
            file,
            onConflict: DoUpdate(
              (_) => file,
              target: <Column<Object>>[
                videoDownloadJobFiles.jobId,
                videoDownloadJobFiles.originalRelativePath,
              ],
            ),
          );
        }
      });
      return changed.length + upserts.length;
    });
  }

  /// [patch] 会不会改动 [row]（`updatedAt` 自己不算改动）。按落库形态逐列比。
  bool _changesJobFile(
    VideoDownloadJobFileRow row,
    VideoDownloadJobFilesCompanion patch,
  ) {
    final Map<String, Expression<Object>> stored = row.toColumns(false);
    return patch
        .toColumns(false)
        .entries
        .any(
          (MapEntry<String, Expression<Object>> e) =>
              e.key != videoDownloadJobFiles.updatedAt.name &&
              (e.value as Variable<Object>).value !=
                  (stored[e.key]! as Variable<Object>).value,
        );
  }

  /// 所有任务里已经落进库的视频文件（`kind = video` 且有最终路径）。「这部作品
  /// 是哪条下载任务下来的」按它反查，一次查完，不逐任务查。
  Future<List<VideoDownloadJobFileRow>> getImportedVideoDownloadJobFiles() =>
      (select(videoDownloadJobFiles)
            ..where(
              ($VideoDownloadJobFilesTable t) =>
                  t.kind.equals('video') & t.finalAbsolutePath.isNotNull(),
            )
            ..orderBy(<OrderingTerm Function($VideoDownloadJobFilesTable)>[
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.jobId),
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.backendFileIndex),
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.originalRelativePath),
            ]))
          .get();

  /// 所有任务里按整盘落位的原盘文件（BUG-4245：`kind = other` 且有整理目标与最终
  /// 路径——普通 `other` 行不排布、没有目标路径）。盘形态由调用方按路径确证。
  Future<List<VideoDownloadJobFileRow>> getPlacedDiscVideoDownloadJobFiles() =>
      (select(videoDownloadJobFiles)
            ..where(
              ($VideoDownloadJobFilesTable t) =>
                  t.kind.equals('other') &
                  t.finalAbsolutePath.isNotNull() &
                  t.targetRelativePath.isNotNull(),
            )
            ..orderBy(<OrderingTerm Function($VideoDownloadJobFilesTable)>[
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.jobId),
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.backendFileIndex),
            ]))
          .get();

  Future<List<VideoDownloadJobFileRow>> getVideoDownloadJobFiles(
    String jobId,
  ) =>
      (select(videoDownloadJobFiles)
            ..where(($VideoDownloadJobFilesTable t) => t.jobId.equals(jobId))
            ..orderBy(<OrderingTerm Function($VideoDownloadJobFilesTable)>[
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.backendFileIndex),
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.originalRelativePath),
            ]))
          .get();

  /// 一批任务的文件行（`job_id` 索引）；组间顺序不定，同一任务内的顺序与
  /// [getVideoDownloadJobFiles] 相同。
  Future<List<VideoDownloadJobFileRow>> getVideoDownloadJobFilesByJobIds(
    Iterable<String> jobIds,
  ) async {
    final List<String> ids = jobIds.toSet().toList();
    final List<VideoDownloadJobFileRow> out = <VideoDownloadJobFileRow>[];
    for (int start = 0; start < ids.length; start += 900) {
      out.addAll(
        await (select(videoDownloadJobFiles)
              ..where(
                ($VideoDownloadJobFilesTable t) => t.jobId.isInKeys(
                  ids.sublist(start, (start + 900).clamp(0, ids.length)),
                ),
              )
              ..orderBy(<OrderingTerm Function($VideoDownloadJobFilesTable)>[
                ($VideoDownloadJobFilesTable t) =>
                    OrderingTerm(expression: t.backendFileIndex),
                ($VideoDownloadJobFilesTable t) =>
                    OrderingTerm(expression: t.originalRelativePath),
              ]))
            .get(),
      );
    }
    return out;
  }

  /// 落在 [paths]（库内形态）上的下载文件行，不管任务挂在哪个作品身份下。先后按更新时间，
  /// 同一路径下过几回的最后一回在最后。
  Future<List<VideoDownloadJobFileRow>> getVideoDownloadJobFilesByFinalPaths(
    Iterable<StoredPath> paths,
  ) async {
    final List<StoredPath> all = paths.toSet().toList();
    final List<VideoDownloadJobFileRow> out = <VideoDownloadJobFileRow>[];
    for (int start = 0; start < all.length; start += 900) {
      out.addAll(
        await (select(videoDownloadJobFiles)..where(
              ($VideoDownloadJobFilesTable t) => t.finalAbsolutePath.isInValues(
                all.sublist(start, (start + 900).clamp(0, all.length)),
              ),
            ))
            .get(),
      );
    }
    return out..sort(
      (VideoDownloadJobFileRow a, VideoDownloadJobFileRow b) =>
          a.updatedAt != b.updatedAt
          ? a.updatedAt.compareTo(b.updatedAt)
          : a.id.compareTo(b.id),
    );
  }

  /// 全部下载任务的文件行，一次读完按 `jobId` 分组；组内顺序与
  /// [getVideoDownloadJobFiles] 相同。给「对每个任务看一眼它的文件」的批量路径用
  /// ——逐任务调 [getVideoDownloadJobFiles] 是「任务数」次查询（BUG-4748）。
  Future<Map<String, List<VideoDownloadJobFileRow>>>
  getAllVideoDownloadJobFilesByJob() async {
    final List<VideoDownloadJobFileRow> rows =
        await (select(videoDownloadJobFiles)
              ..orderBy(<OrderingTerm Function($VideoDownloadJobFilesTable)>[
                ($VideoDownloadJobFilesTable t) =>
                    OrderingTerm(expression: t.backendFileIndex),
                ($VideoDownloadJobFilesTable t) =>
                    OrderingTerm(expression: t.originalRelativePath),
              ]))
            .get();
    final Map<String, List<VideoDownloadJobFileRow>> byJob =
        <String, List<VideoDownloadJobFileRow>>{};
    for (final VideoDownloadJobFileRow row in rows) {
      (byJob[row.jobId] ??= <VideoDownloadJobFileRow>[]).add(row);
    }
    return byJob;
  }

  Stream<List<VideoDownloadJobFileRow>> watchVideoDownloadJobFiles(
    String jobId,
  ) =>
      (select(videoDownloadJobFiles)
            ..where(($VideoDownloadJobFilesTable t) => t.jobId.equals(jobId))
            ..orderBy(<OrderingTerm Function($VideoDownloadJobFilesTable)>[
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.backendFileIndex),
              ($VideoDownloadJobFilesTable t) =>
                  OrderingTerm(expression: t.originalRelativePath),
            ]))
          .watch();

  Future<int> updateVideoDownloadJobFile(
    int id,
    VideoDownloadJobFilesCompanion patch,
  ) => (update(
    videoDownloadJobFiles,
  )..where(($VideoDownloadJobFilesTable t) => t.id.equals(id))).write(patch);

  Future<int> deleteVideoDownloadJobFile(int id) => (delete(
    videoDownloadJobFiles,
  )..where(($VideoDownloadJobFilesTable t) => t.id.equals(id))).go();

  Future<void> replaceVideoDownloadJobFiles(
    String jobId,
    List<VideoDownloadJobFilesCompanion> files,
  ) => transaction(() async {
    await (delete(
      videoDownloadJobFiles,
    )..where(($VideoDownloadJobFilesTable t) => t.jobId.equals(jobId))).go();
    if (files.isEmpty) return;
    await batch(
      (Batch b) =>
          b.insertAll(videoDownloadJobFiles, <VideoDownloadJobFilesCompanion>[
            for (final VideoDownloadJobFilesCompanion file in files)
              file.copyWith(jobId: Value<String>(jobId)),
          ]),
    );
  });

  Future<void> upsertVideoDownloadJobSubtitle(
    VideoDownloadJobSubtitlesCompanion subtitle,
  ) async {
    if (!subtitle.subtitleId.present) {
      throw ContractError('download job subtitle requires subtitleId');
    }
    await into(videoDownloadJobSubtitles).insert(
      subtitle,
      onConflict: DoUpdate(
        (_) => subtitle,
        target: <Column<Object>>[videoDownloadJobSubtitles.subtitleId],
      ),
    );
  }

  Future<List<VideoDownloadJobSubtitleRow>> getVideoDownloadJobSubtitles(
    String jobId,
  ) =>
      (select(videoDownloadJobSubtitles)
            ..where(
              ($VideoDownloadJobSubtitlesTable t) => t.jobId.equals(jobId),
            )
            ..orderBy(<OrderingTerm Function($VideoDownloadJobSubtitlesTable)>[
              ($VideoDownloadJobSubtitlesTable t) =>
                  OrderingTerm(expression: t.season),
              ($VideoDownloadJobSubtitlesTable t) =>
                  OrderingTerm(expression: t.episode),
              ($VideoDownloadJobSubtitlesTable t) =>
                  OrderingTerm(expression: t.subtitleId),
            ]))
          .get();

  /// 全部下载任务已装好的字幕行，一次读完（不逐任务查）。
  Future<List<VideoDownloadJobSubtitleRow>>
  getPlacedVideoDownloadJobSubtitles() =>
      (select(videoDownloadJobSubtitles)..where(
            ($VideoDownloadJobSubtitlesTable t) =>
                t.status.equals(VideoDownloadJobSubtitleStatus.placed),
          ))
          .get();

  Stream<List<VideoDownloadJobSubtitleRow>> watchVideoDownloadJobSubtitles(
    String jobId,
  ) =>
      (select(videoDownloadJobSubtitles)
            ..where(
              ($VideoDownloadJobSubtitlesTable t) => t.jobId.equals(jobId),
            )
            ..orderBy(<OrderingTerm Function($VideoDownloadJobSubtitlesTable)>[
              ($VideoDownloadJobSubtitlesTable t) =>
                  OrderingTerm(expression: t.season),
              ($VideoDownloadJobSubtitlesTable t) =>
                  OrderingTerm(expression: t.episode),
              ($VideoDownloadJobSubtitlesTable t) =>
                  OrderingTerm(expression: t.subtitleId),
            ]))
          .watch();

  Future<int> updateVideoDownloadJobSubtitle(
    String subtitleId,
    VideoDownloadJobSubtitlesCompanion patch,
  ) =>
      (update(videoDownloadJobSubtitles)..where(
            ($VideoDownloadJobSubtitlesTable t) =>
                t.subtitleId.equals(subtitleId),
          ))
          .write(patch);

  Future<int> deleteVideoDownloadJobSubtitle(String subtitleId) =>
      (delete(videoDownloadJobSubtitles)..where(
            ($VideoDownloadJobSubtitlesTable t) =>
                t.subtitleId.equals(subtitleId),
          ))
          .go();

  /// 下载流水线当时没装上、值得稍后再找一次的字幕行，连同它的视频文件行。
  ///
  /// 只认**自动选片**的 `unavailable` 行（`selectedSubtitleId` 为空：用户手选的
  /// 失效是另一类问题，交给任务面板）、所属任务已 `completed`、视频已落到最终路径；
  /// 行首次记录不早于 [createdAfter]（重试窗口），上次尝试早于 [updatedBefore]
  /// （退避间隔）。连载番的字幕常比片源晚一两天上传，下载那一刻搜不到不代表永远没有。
  Future<
    List<({VideoDownloadJobSubtitleRow subtitle, VideoDownloadJobFileRow file})>
  >
  getRetryableUnavailableDownloadSubtitles({
    required int createdAfter,
    required int updatedBefore,
  }) async {
    final List<TypedResult> rows =
        await (select(videoDownloadJobSubtitles).join(<Join>[
                innerJoin(
                  videoDownloadJobFiles,
                  videoDownloadJobFiles.id.equalsExp(
                    videoDownloadJobSubtitles.jobFileId,
                  ),
                ),
                innerJoin(
                  videoDownloadJobs,
                  videoDownloadJobs.jobId.equalsExp(
                    videoDownloadJobSubtitles.jobId,
                  ),
                ),
              ])
              ..where(
                videoDownloadJobSubtitles.status.equals(
                      VideoDownloadJobSubtitleStatus.unavailable,
                    ) &
                    videoDownloadJobSubtitles.selectedSubtitleId.isNull() &
                    videoDownloadJobSubtitles.createdAt.isBiggerOrEqualValue(
                      createdAfter,
                    ) &
                    videoDownloadJobSubtitles.updatedAt.isSmallerThanValue(
                      updatedBefore,
                    ) &
                    videoDownloadJobs.lifecycle.equals(
                      VideoDownloadJobLifecycle.completed,
                    ) &
                    videoDownloadJobFiles.finalAbsolutePath.isNotNull(),
              )
              ..orderBy(<OrderingTerm>[
                OrderingTerm(expression: videoDownloadJobSubtitles.updatedAt),
              ]))
            .get();
    return <
      ({VideoDownloadJobSubtitleRow subtitle, VideoDownloadJobFileRow file})
    >[
      for (final TypedResult row in rows)
        (
          subtitle: row.readTable(videoDownloadJobSubtitles),
          file: row.readTable(videoDownloadJobFiles),
        ),
    ];
  }

  Future<void> upsertVideoDownloadSubscription(
    VideoDownloadSubscriptionsCompanion subscription,
  ) async {
    if (!subscription.subscriptionId.present) {
      throw ContractError('video download subscription requires id');
    }
    await into(videoDownloadSubscriptions).insert(
      subscription,
      onConflict: DoUpdate(
        (_) => subscription,
        target: <Column<Object>>[videoDownloadSubscriptions.subscriptionId],
      ),
    );
  }

  Future<VideoDownloadSubscriptionRow?> getVideoDownloadSubscription(
    String subscriptionId,
  ) =>
      (select(videoDownloadSubscriptions)..where(
            ($VideoDownloadSubscriptionsTable t) =>
                t.subscriptionId.equals(subscriptionId),
          ))
          .getSingleOrNull();

  Future<List<VideoDownloadSubscriptionRow>> getVideoDownloadSubscriptions() =>
      (select(videoDownloadSubscriptions)
            ..orderBy(<OrderingTerm Function($VideoDownloadSubscriptionsTable)>[
              ($VideoDownloadSubscriptionsTable t) =>
                  OrderingTerm.desc(t.createdAt),
              ($VideoDownloadSubscriptionsTable t) =>
                  OrderingTerm(expression: t.subscriptionId),
            ]))
          .get();

  Stream<List<VideoDownloadSubscriptionRow>>
  watchVideoDownloadSubscriptions() =>
      (select(videoDownloadSubscriptions)
            ..orderBy(<OrderingTerm Function($VideoDownloadSubscriptionsTable)>[
              ($VideoDownloadSubscriptionsTable t) =>
                  OrderingTerm.desc(t.createdAt),
              ($VideoDownloadSubscriptionsTable t) =>
                  OrderingTerm(expression: t.subscriptionId),
            ]))
          .watch();

  /// 订阅表「变了」的纯信号（不带行），给长驻页面「重算一次」用。
  ///
  /// 不要直接 listen [watchVideoDownloadSubscriptions]：那是 drift 的
  /// QueryStream，取消订阅时 `StreamQueryStore.markAsClosed` 会排一个
  /// `Timer.run`；widget 测试里页面 dispose 之后它仍 pending，直接撞
  /// `!timersPending` 断言（BUG-834）。凡「initState 订阅 / dispose 取消」的
  /// 场景一律走 tableUpdates + 手写 controller，与
  /// [watchVideoScrapePresentationChanged] 同范式。
  Stream<void> watchVideoDownloadSubscriptionsChanged() {
    late final StreamController<void> controller;
    StreamSubscription<void>? updatesSub;
    controller = StreamController<void>(
      onListen: () {
        updatesSub =
            tableUpdates(
              TableUpdateQuery.onAllTables(
                <ResultSetImplementation<dynamic, dynamic>>[
                  videoDownloadSubscriptions,
                ],
              ),
            ).listen((_) {
              if (!controller.isClosed) controller.add(null);
            });
      },
      onCancel: () async {
        await updatesSub?.cancel();
      },
    );
    return controller.stream;
  }

  Future<int> updateVideoDownloadSubscription(
    String subscriptionId,
    VideoDownloadSubscriptionsCompanion patch,
  ) => updateVideoDownloadSubscriptions(<String>[subscriptionId], patch);

  /// 给 [subscriptionIds] 写同一份 [patch]（全部检查 / 唤醒）：一条 UPDATE。
  Future<int> updateVideoDownloadSubscriptions(
    Iterable<String> subscriptionIds,
    VideoDownloadSubscriptionsCompanion patch,
  ) =>
      (update(videoDownloadSubscriptions)..where(
            ($VideoDownloadSubscriptionsTable t) =>
                t.subscriptionId.isInKeys(subscriptionIds),
          ))
          .write(patch);

  /// 写 / 清订阅的字幕条目钉选（v185 `subtitle_pin_json`；订阅派生的任务继承它）。只改
  /// 钉选与 updatedAt。返回订阅是否存在。
  Future<bool> setVideoDownloadSubscriptionSubtitlePin({
    required String subscriptionId,
    required VideoDownloadSubtitlePin? pin,
    required int nowAt,
  }) async {
    final int changed = await updateVideoDownloadSubscription(
      subscriptionId,
      VideoDownloadSubscriptionsCompanion(
        subtitlePin: Value<VideoDownloadSubtitlePin?>(pin),
        updatedAt: Value<int>(nowAt),
      ),
    );
    return changed == 1;
  }

  Future<int> deleteVideoDownloadSubscription(String subscriptionId) =>
      (delete(videoDownloadSubscriptions)..where(
            ($VideoDownloadSubscriptionsTable t) =>
                t.subscriptionId.equals(subscriptionId),
          ))
          .go();

  /// 一次删掉一批订阅（items 随 FK cascade 一起清）。返回删除行数。
  Future<int> deleteVideoDownloadSubscriptions(
    Iterable<String> subscriptionIds,
  ) {
    final List<String> ids = subscriptionIds.toSet().toList();
    if (ids.isEmpty) return Future<int>.value(0);
    return (delete(videoDownloadSubscriptions)..where(
          ($VideoDownloadSubscriptionsTable t) =>
              t.subscriptionId.isInKeys(ids),
        ))
        .go();
  }

  /// 归属 [collectionIds] 这些合集的下载订阅，供「删合集时连订阅一起删」用。
  ///
  /// **必须在删合集之前调用**：三条归属线里有两条随删合集消失——
  /// `video_metadata_works` 行 FK cascade 删掉、`video_download_jobs.collection_id`
  /// FK 置 NULL。删完再查恒为空，订阅照旧启用、继续轮询往一个已不存在的合集里下。
  ///
  /// 三条线任一命中即算（订阅自己的 `collection_id` 实际几乎不被写入，只靠它
  /// 会漏掉绝大多数订阅）：
  /// 1. 订阅行的 `collection_id`；
  /// 2. 订阅派生的任务（`subscription_items.job_id`）整理进了这个合集；
  /// 3. 订阅的作品身份（provider + externalId）就是这个合集刮削到的作品——
  ///    仅当该身份不同时挂在别的合集下、且订阅没有任务落进别的合集时才算，
  ///    否则删 A 会把给 B 追更的订阅一起删掉。
  Future<List<VideoDownloadSubscriptionRow>>
  getVideoDownloadSubscriptionsOwnedByCollections(
    Iterable<int> collectionIds,
  ) async {
    final List<int> ids = collectionIds.toSet().toList();
    if (ids.isEmpty) return const <VideoDownloadSubscriptionRow>[];
    final List<TypedResult> jobRows =
        await (select(videoDownloadSubscriptionItems).join(<Join>[
          innerJoin(
            videoDownloadJobs,
            videoDownloadJobs.jobId.equalsExp(
              videoDownloadSubscriptionItems.jobId,
            ),
          ),
        ])..where(videoDownloadJobs.collectionId.isNotNull())).get();
    // 订阅派生任务落进的合集：落进被删合集的算归属（线 2）；落进别的合集的
    // 订阅不再凭作品身份认领（线 3）——它在给另一个合集追更。
    final Set<String> viaJobs = <String>{};
    final Set<String> feedsOthers = <String>{};
    for (final TypedResult row in jobRows) {
      final String id = row
          .readTable(videoDownloadSubscriptionItems)
          .subscriptionId;
      final int? target = row.readTable(videoDownloadJobs).collectionId;
      (ids.contains(target) ? viaJobs : feedsOthers).add(id);
    }
    final List<TypedResult> identityRows =
        await (select(videoMetadataProviderIdentities).join(<Join>[
          innerJoin(
            videoMetadataWorks,
            videoMetadataWorks.id.equalsExp(
              videoMetadataProviderIdentities.workId,
            ),
          ),
        ])..where(videoMetadataWorks.collectionId.isNotNull())).get();
    // 同一作品身份也挂在别的合集下时，身份分不清订阅属于谁，不认领。
    final Set<String> identities = <String>{};
    final Set<String> sharedIdentities = <String>{};
    for (final TypedResult row in identityRows) {
      final VideoMetadataProviderIdentityRow identity = row.readTable(
        videoMetadataProviderIdentities,
      );
      final String key = _subscriptionIdentityKey(
        identity.provider,
        identity.externalId,
      );
      final int? owner = row.readTable(videoMetadataWorks).collectionId;
      (ids.contains(owner) ? identities : sharedIdentities).add(key);
    }
    identities
      ..removeAll(sharedIdentities)
      ..remove('');
    return <VideoDownloadSubscriptionRow>[
      for (final VideoDownloadSubscriptionRow sub in await select(
        videoDownloadSubscriptions,
      ).get())
        if (ids.contains(sub.collectionId) ||
            viaJobs.contains(sub.subscriptionId) ||
            (!feedsOthers.contains(sub.subscriptionId) &&
                identities.contains(
                  _subscriptionIdentityKey(
                    sub.metadataProvider,
                    sub.externalId,
                  ),
                )))
          sub,
    ];
  }

  /// 作品身份归一键（provider 经 [videoIdentityFold]、externalId 经 [videoIdentityTrim]，
  /// 与 `resolveVideoLibraryPresence` 同口径）；任一缺失返回 `''`，不与任何身份相等。
  String _subscriptionIdentityKey(String? provider, String? externalId) {
    final String p = videoIdentityFold(provider ?? '');
    final String e = videoIdentityTrim(externalId ?? '');
    return p.isEmpty || e.isEmpty ? '' : '$p\u0000$e';
  }

  /// 改订阅并把它派生、尚未进整理的任务一起改到新目标来源（BUG-2755）。
  ///
  /// 只改订阅行时，已经派出去的集还固化着旧 `targetSourceId`，下载完照样整理进
  /// 旧来源——用户看到的是「改了来源仍在旧位置下载」。这里在同一事务里经
  /// `subscription_items.job_id` 找到该订阅的任务，把未完成且仍在
  /// [VideoDownloadJobPlacement.filesOutsideManagedSource] 的改写过去。已交给下载器的种子不强制搬：
  /// 整理阶段会把它移进新来源。[patch] 未带 `targetSourceId` 时等同
  /// [updateVideoDownloadSubscription]。返回被改写的任务数。
  Future<int> updateVideoDownloadSubscriptionRetargetingJobs(
    String subscriptionId,
    VideoDownloadSubscriptionsCompanion patch, {
    required int nowAt,
  }) => transaction(() async {
    final int changed = await updateVideoDownloadSubscription(
      subscriptionId,
      patch,
    );
    final int? target = patch.targetSourceId.present
        ? patch.targetSourceId.value
        : null;
    if (changed == 0 || target == null) return 0;
    final List<String> jobIds = await getVideoDownloadSubscriptionJobIds(
      subscriptionId,
    );
    if (jobIds.isEmpty) return 0;
    return (update(videoDownloadJobs)..where(
          ($VideoDownloadJobsTable t) =>
              t.jobId.isInKeys(jobIds) &
              t.lifecycle.equals(VideoDownloadJobLifecycle.completed).not() &
              t.filesOutsideManagedSource,
        ))
        .write(
          VideoDownloadJobsCompanion(
            targetSourceId: Value<int?>(target),
            updatedAt: Value<int>(nowAt),
          ),
        );
  });

  /// 订阅 [subscriptionId] 派生过的全部任务 id（经 `subscription_items.job_id`，去重）。
  Future<List<String>> getVideoDownloadSubscriptionJobIds(
    String subscriptionId,
  ) =>
      (selectOnly(videoDownloadSubscriptionItems, distinct: true)
            ..addColumns(<Expression<Object>>[
              videoDownloadSubscriptionItems.jobId,
            ])
            ..where(
              videoDownloadSubscriptionItems.subscriptionId.equals(
                    subscriptionId,
                  ) &
                  videoDownloadSubscriptionItems.jobId.isNotNull(),
            ))
          .map(
            (TypedResult row) =>
                row.read(videoDownloadSubscriptionItems.jobId)!,
          )
          .get();

  /// 认领任务 [jobId] 的订阅（经 `subscription_items.job_id`）；非订阅任务为 null。
  Future<VideoDownloadSubscriptionRow?> getVideoDownloadSubscriptionForJob(
    String jobId,
  ) async {
    final VideoDownloadSubscriptionItemRow? item =
        await (select(videoDownloadSubscriptionItems)
              ..where(
                ($VideoDownloadSubscriptionItemsTable t) =>
                    t.jobId.equals(jobId),
              )
              ..orderBy(
                <OrderingTerm Function($VideoDownloadSubscriptionItemsTable)>[
                  ($VideoDownloadSubscriptionItemsTable t) =>
                      OrderingTerm.desc(t.updatedAt),
                ],
              )
              ..limit(1))
            .getSingleOrNull();
    if (item == null) return null;
    return getVideoDownloadSubscription(item.subscriptionId);
  }

  /// 同 torrent 的新任务接管一条来源已失效的旧任务（BUG-2755）。
  ///
  /// `(fingerprint, torrent_hash)` 唯一：旧任务停在 failed / needsAttention、目标
  /// 来源又被删了时，同一集重新入队会被它永远拦成「already managed」。这里在一个
  /// 事务里把认领旧任务的订阅条目改指 [byJobId]，再删掉旧任务行（文件行随 FK
  /// 级联删除，后端里的种子不动——新任务按同 hash 接着用）。只接管文件还没落进
  /// 来源的旧任务（[VideoDownloadJobPlacement.targetSourceRebindable]）；条件不满足返回 false。
  Future<bool> supersedeVideoDownloadJob({
    required String supersededJobId,
    required String byJobId,
  }) => transaction(() async {
    if (supersededJobId == byJobId) return false;
    final VideoDownloadJobRow? old = await getVideoDownloadJob(supersededJobId);
    if (old == null ||
        (old.lifecycle != VideoDownloadJobLifecycle.failed &&
            old.lifecycle != VideoDownloadJobLifecycle.needsAttention) ||
        !old.targetSourceRebindable) {
      return false;
    }
    await (update(videoDownloadSubscriptionItems)..where(
          ($VideoDownloadSubscriptionItemsTable t) =>
              t.jobId.equals(supersededJobId),
        ))
        .write(
          VideoDownloadSubscriptionItemsCompanion(
            jobId: Value<String?>(byJobId),
          ),
        );
    return await deleteVideoDownloadJob(supersededJobId) == 1;
  });

  /// 原子领取一个到期订阅检查。订阅没有 job lifecycle/stage；enabled、nextCheckAt
  /// 与 lease 正交表达「是否调度 / 何时调度 / 谁正在调度」。
  /// [dueAt] 同 [claimNextVideoDownloadJob]。
  Future<VideoDownloadSubscriptionRow?> claimNextVideoDownloadSubscription({
    required String workerId,
    required int nowAt,
    int? dueAt,
    required int leaseDurationMs,
  }) async {
    if (workerId.isEmpty) throw ArgumentError.value(workerId, 'workerId');
    if (leaseDurationMs <= 0) {
      throw ArgumentError.value(leaseDurationMs, 'leaseDurationMs');
    }
    final int claimExpiresAt = nowAt + leaseDurationMs;
    final int cutoff = dueAt ?? nowAt;
    return transaction(() async {
      for (int attempt = 0; attempt < 4; attempt++) {
        final VideoDownloadSubscriptionRow? candidate =
            await (select(videoDownloadSubscriptions)
                  ..where(($VideoDownloadSubscriptionsTable t) {
                    final Expression<bool> due =
                        t.enabled.equals(true) &
                        (t.nextCheckAt.isNull() |
                            t.nextCheckAt.isSmallerOrEqualValue(cutoff));
                    final Expression<bool> unclaimed = t.claimedBy.isNull();
                    final Expression<bool> abandoned =
                        t.claimExpiresAt.isNotNull() &
                        t.claimExpiresAt.isSmallerOrEqualValue(cutoff);
                    return due & (unclaimed | abandoned);
                  })
                  ..orderBy(
                    <OrderingTerm Function($VideoDownloadSubscriptionsTable)>[
                      ($VideoDownloadSubscriptionsTable t) =>
                          OrderingTerm(expression: t.nextCheckAt),
                      ($VideoDownloadSubscriptionsTable t) =>
                          OrderingTerm(expression: t.createdAt),
                      ($VideoDownloadSubscriptionsTable t) =>
                          OrderingTerm(expression: t.subscriptionId),
                    ],
                  )
                  ..limit(1))
                .getSingleOrNull();
        if (candidate == null) return null;

        final int changed =
            await (update(videoDownloadSubscriptions)
                  ..where(($VideoDownloadSubscriptionsTable t) {
                    final Expression<bool> due =
                        t.enabled.equals(true) &
                        (t.nextCheckAt.isNull() |
                            t.nextCheckAt.isSmallerOrEqualValue(cutoff));
                    final Expression<bool> unclaimed = t.claimedBy.isNull();
                    final Expression<bool> abandoned =
                        t.claimExpiresAt.isNotNull() &
                        t.claimExpiresAt.isSmallerOrEqualValue(cutoff);
                    return t.subscriptionId.equals(candidate.subscriptionId) &
                        due &
                        (unclaimed | abandoned);
                  }))
                .write(
                  VideoDownloadSubscriptionsCompanion(
                    claimedBy: Value<String?>(workerId),
                    claimExpiresAt: Value<int?>(claimExpiresAt),
                    updatedAt: Value<int>(nowAt),
                  ),
                );
        if (changed == 1) {
          return getVideoDownloadSubscription(candidate.subscriptionId);
        }
      }
      return null;
    });
  }

  /// 全部启用订阅中最早的一个可领取时刻；没有可调度的订阅时返回 null。
  ///
  /// 调度器据此把「固定周期唤醒」换成「睡到下一条真正到期」。被别的 worker
  /// 占着的行要等 lease 过期才轮得到，所以它的可领取时刻取 nextCheckAt 与
  /// claimExpiresAt 的较晚者；nextCheckAt 为 NULL 表示立即到期（新建订阅）。
  Future<int?> nextVideoDownloadSubscriptionDueAt() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT MIN(CASE WHEN claimed_by IS NULL '
      'THEN COALESCE(next_check_at, 0) '
      'ELSE MAX(COALESCE(next_check_at, 0), COALESCE(claim_expires_at, 0)) '
      'END) AS due FROM video_download_subscriptions WHERE enabled = 1',
      readsFrom: <TableInfo<Table, Object?>>{videoDownloadSubscriptions},
    ).get();
    if (rows.isEmpty) return null;
    return rows.first.read<int?>('due');
  }

  /// 一条订阅最近若干条目的发布时刻（降序，已滤掉缺失值）。
  ///
  /// 订阅检查节奏据此推断每周更新点，见 `subscription_check_schedule.dart`。
  Future<List<int>> getVideoDownloadSubscriptionPublishedAt(
    String subscriptionId, {
    int limit = 5,
  }) async {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit');
    final List<QueryRow> rows = await customSelect(
      'SELECT published_at AS at FROM video_download_subscription_items '
      'WHERE subscription_id = ?1 AND published_at IS NOT NULL '
      'ORDER BY published_at DESC LIMIT ?2',
      variables: <Variable<Object>>[
        Variable<String>(subscriptionId),
        Variable<int>(limit),
      ],
      readsFrom: <TableInfo<Table, Object?>>{videoDownloadSubscriptionItems},
    ).get();
    return <int>[for (final QueryRow row in rows) row.read<int>('at')];
  }

  Future<bool> renewVideoDownloadSubscriptionClaim({
    required String subscriptionId,
    required String workerId,
    required int nowAt,
    required int leaseDurationMs,
  }) async {
    if (workerId.isEmpty) throw ArgumentError.value(workerId, 'workerId');
    if (leaseDurationMs <= 0) {
      throw ArgumentError.value(leaseDurationMs, 'leaseDurationMs');
    }
    final int changed =
        await (update(videoDownloadSubscriptions)..where(
              ($VideoDownloadSubscriptionsTable t) =>
                  t.subscriptionId.equals(subscriptionId) &
                  t.enabled.equals(true) &
                  t.claimedBy.equals(workerId) &
                  t.claimExpiresAt.isBiggerThanValue(nowAt),
            ))
            .write(
              VideoDownloadSubscriptionsCompanion(
                claimExpiresAt: Value<int?>(nowAt + leaseDurationMs),
                updatedAt: Value<int>(nowAt),
              ),
            );
    return changed == 1;
  }

  Future<bool> completeVideoDownloadSubscriptionCheck({
    required String subscriptionId,
    required String workerId,
    required int checkedAt,
    required int nextCheckAt,
    int? matchedAt,
    bool fulfillOneShot = false,
    bool disable = false,
  }) async {
    final int changed =
        await (update(videoDownloadSubscriptions)..where(
              ($VideoDownloadSubscriptionsTable t) =>
                  t.subscriptionId.equals(subscriptionId) &
                  t.claimedBy.equals(workerId),
            ))
            .write(
              VideoDownloadSubscriptionsCompanion(
                enabled: fulfillOneShot || disable
                    ? const Value<bool>(false)
                    : const Value<bool>.absent(),
                nextCheckAt: Value<int?>(nextCheckAt),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                retryCount: const Value<int>(0),
                lastCheckedAt: Value<int?>(checkedAt),
                lastMatchedAt: matchedAt == null
                    ? const Value<int?>.absent()
                    : Value<int?>(matchedAt),
                fulfilledAt: fulfillOneShot
                    ? Value<int?>(checkedAt)
                    : const Value<int?>.absent(),
                lastError: const Value<String?>(null),
                updatedAt: Value<int>(checkedAt),
              ),
            );
    return changed == 1;
  }

  Future<bool> retryVideoDownloadSubscriptionCheck({
    required String subscriptionId,
    required String workerId,
    required String error,
    required int failedAt,
    required int nextCheckAt,
  }) => transaction(() async {
    final VideoDownloadSubscriptionRow? row =
        await getVideoDownloadSubscription(subscriptionId);
    if (row == null || row.claimedBy != workerId) {
      return false;
    }
    final int changed =
        await (update(videoDownloadSubscriptions)..where(
              ($VideoDownloadSubscriptionsTable t) =>
                  t.subscriptionId.equals(subscriptionId) &
                  t.claimedBy.equals(workerId),
            ))
            .write(
              VideoDownloadSubscriptionsCompanion(
                nextCheckAt: Value<int?>(nextCheckAt),
                claimedBy: const Value<String?>(null),
                claimExpiresAt: const Value<int?>(null),
                retryCount: Value<int>(row.retryCount + 1),
                lastCheckedAt: Value<int?>(failedAt),
                lastError: Value<String?>(error),
                updatedAt: Value<int>(failedAt),
              ),
            );
    return changed == 1;
  });

  Future<void> upsertVideoDownloadSubscriptionItem(
    VideoDownloadSubscriptionItemsCompanion item,
  ) async {
    if (!item.subscriptionId.present ||
        !item.logicalItemKey.present ||
        !item.resourceProvider.present ||
        !item.selectedResourceId.present) {
      throw ArgumentError(
        'subscription item requires subscription and resource identity',
      );
    }
    await into(videoDownloadSubscriptionItems).insert(
      item,
      onConflict: DoUpdate(
        (_) => item,
        target: <Column<Object>>[
          videoDownloadSubscriptionItems.subscriptionId,
          videoDownloadSubscriptionItems.logicalItemKey,
        ],
      ),
    );
  }

  /// 元数据身份按 [videoIdentityFold] 与 [identities] 任一相等的全部订阅记过的条目。
  Future<List<VideoDownloadSubscriptionItemRow>>
  getVideoDownloadSubscriptionItemsByMetadataIdentities(
    Iterable<({String provider, String externalId})> identities,
  ) async {
    if (identities.isEmpty) return const <VideoDownloadSubscriptionItemRow>[];
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        select(
            videoDownloadSubscriptionItems,
          ).join(<Join<HasResultSet, dynamic>>[
            innerJoin(
              videoDownloadSubscriptions,
              videoDownloadSubscriptions.subscriptionId.equalsExp(
                videoDownloadSubscriptionItems.subscriptionId,
              ),
              useColumns: false,
            ),
          ])
          ..where(
            Expression.or(<Expression<bool>>[
              for (final ({String provider, String externalId}) identity
                  in identities)
                videoIdentityFoldSql(
                      videoDownloadSubscriptions.metadataProvider,
                    ).equals(videoIdentityFold(identity.provider)) &
                    videoIdentityFoldSql(
                      videoDownloadSubscriptions.externalId,
                    ).equals(videoIdentityFold(identity.externalId)),
            ]),
          );
    return <VideoDownloadSubscriptionItemRow>[
      for (final TypedResult row in await query.get())
        row.readTable(videoDownloadSubscriptionItems),
    ];
  }

  Future<List<VideoDownloadSubscriptionItemRow>>
  getVideoDownloadSubscriptionItems(String subscriptionId) =>
      (select(videoDownloadSubscriptionItems)
            ..where(
              ($VideoDownloadSubscriptionItemsTable t) =>
                  t.subscriptionId.equals(subscriptionId),
            )
            ..orderBy(
              <OrderingTerm Function($VideoDownloadSubscriptionItemsTable)>[
                ($VideoDownloadSubscriptionItemsTable t) =>
                    OrderingTerm(expression: t.season),
                ($VideoDownloadSubscriptionItemsTable t) =>
                    OrderingTerm(expression: t.episode),
                ($VideoDownloadSubscriptionItemsTable t) =>
                    OrderingTerm(expression: t.discoveredAt),
              ],
            ))
          .get();

  /// 拉起这条下载任务的订阅条目；null = 手动下载。
  ///
  /// v101 更新提醒的番剧侧判据：手动下载是用户自己刚点的，下载完成再提醒一次
  /// 只是复述他刚做过的动作；订阅下载则是他没盯着的时候悄悄完成的，那一条才值
  /// 得提醒。`video_download_jobs` 本身没有来源标记，唯一的关联是订阅条目回填的
  /// `jobId`，所以判据只能反查这张边表。返回整行而不是 bool：提醒还要它的
  /// `publishedAt`（资源发布时刻）。
  Future<VideoDownloadSubscriptionItemRow?> videoDownloadSubscriptionItemForJob(
    String jobId,
  ) =>
      (select(videoDownloadSubscriptionItems)
            ..where(
              ($VideoDownloadSubscriptionItemsTable t) => t.jobId.equals(jobId),
            )
            ..limit(1))
          .getSingleOrNull();

  Stream<List<VideoDownloadSubscriptionItemRow>>
  watchVideoDownloadSubscriptionItems(String subscriptionId) =>
      (select(videoDownloadSubscriptionItems)
            ..where(
              ($VideoDownloadSubscriptionItemsTable t) =>
                  t.subscriptionId.equals(subscriptionId),
            )
            ..orderBy(
              <OrderingTerm Function($VideoDownloadSubscriptionItemsTable)>[
                ($VideoDownloadSubscriptionItemsTable t) =>
                    OrderingTerm(expression: t.season),
                ($VideoDownloadSubscriptionItemsTable t) =>
                    OrderingTerm(expression: t.episode),
                ($VideoDownloadSubscriptionItemsTable t) =>
                    OrderingTerm(expression: t.discoveredAt),
              ],
            ))
          .watch();

  /// 每个订阅的 items 状态计数（外层 map 键 = subscriptionId，内层键 =
  /// [VideoDownloadSubscriptionItemStatus] 值）。订阅面板卡片的
  /// 「N 已入库 · M 排队中 · K 失败」摘要用；一条 GROUP BY 拿全量，
  /// 避免面板对每张卡各发一查。
  Future<Map<String, Map<String, int>>>
  getVideoDownloadSubscriptionItemStatusCounts() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT subscription_id AS sid, status AS st, COUNT(*) AS cnt '
      'FROM video_download_subscription_items '
      'GROUP BY subscription_id, status',
      readsFrom: <TableInfo<Table, Object?>>{videoDownloadSubscriptionItems},
    ).get();
    final Map<String, Map<String, int>> out = <String, Map<String, int>>{};
    for (final QueryRow row in rows) {
      final String sid = row.read<String>('sid');
      out.putIfAbsent(sid, () => <String, int>{})[row.read<String>('st')] = row
          .read<int>('cnt');
    }
    return out;
  }

  /// 每个订阅最近一次发现新集的时刻（items 的 `discovered_at` 最大值，键 =
  /// subscriptionId）。追更订阅「多久没更新」按它算：`last_matched_at` 只要搜到
  /// 符合规则的资源（含早已下过的旧集）就会刷新，不能代表有新集。
  Future<Map<String, int>>
  getVideoDownloadSubscriptionLatestDiscoveredAt() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT subscription_id AS sid, MAX(discovered_at) AS latest '
      'FROM video_download_subscription_items '
      'GROUP BY subscription_id',
      readsFrom: <TableInfo<Table, Object?>>{videoDownloadSubscriptionItems},
    ).get();
    return <String, int>{
      for (final QueryRow row in rows)
        row.read<String>('sid'): row.read<int>('latest'),
    };
  }

  Future<int> updateVideoDownloadSubscriptionItem(
    int id,
    VideoDownloadSubscriptionItemsCompanion patch,
  ) =>
      (update(
            videoDownloadSubscriptionItems,
          )..where(($VideoDownloadSubscriptionItemsTable t) => t.id.equals(id)))
          .write(patch);

  Future<int> deleteVideoDownloadSubscriptionItem(int id) => (delete(
    videoDownloadSubscriptionItems,
  )..where(($VideoDownloadSubscriptionItemsTable t) => t.id.equals(id))).go();

  /// 仅发出 video_books 表级更新通知，不改任何业务列。
  ///
  /// 架构重构 H5 之后已没有听众：`video_books` 的表级监听只剩书库行读缓存
  /// （`VideoLibraryProjection`），它只认逐行变更日志，这一声对它是一次空增量；首页
  /// 等汇总视图改为按数据订阅（行变化走读缓存、合集走合集两表）。调用点随
  /// BUG-5701 一次删掉（其中下载管线三处在 arch/video-intake 的地盘里，等它合入）。
  void notifyVideoLibraryChanged() {
    notifyUpdates(<TableUpdate>{
      TableUpdate.onTable(videoBooks, kind: UpdateKind.update),
    });
  }

  Future<void> updateVideoBookEpisode(String bookUid, int episodeIndex) =>
      (update(videoBooks)..where((t) => t.bookUid.equals(bookUid))).write(
        VideoBooksCompanion(currentEpisode: Value(episodeIndex)),
      );

  /// 更新用户选中的字幕源（null = 无偏好，按默认自动选）。
  Future<void> updateVideoBookSubtitleSource(
    String bookUid,
    StoredSubtitleSource? subtitleSource,
  ) => (update(videoBooks)..where((t) => t.bookUid.equals(bookUid))).write(
    VideoBooksCompanion(subtitleSource: Value(subtitleSource)),
  );

  /// 换掉主字幕的落库三列（外挂源 / 格式 / 内嵌轨），行不存在就什么都不做——不是
  /// 入库：只改已在库的行（互联 host 收字幕 / 清字幕）。[embeddedSubtitleTrack] 不给
  /// 时不动该列。
  Future<void> updateVideoBookPrimarySubtitle(
    String bookUid, {
    required StoredSubtitleSource? subtitleSource,
    required String? subtitleFormat,
    Value<int?> embeddedSubtitleTrack = const Value<int?>.absent(),
  }) => (update(videoBooks)..where((t) => t.bookUid.equals(bookUid))).write(
    VideoBooksCompanion(
      subtitleSource: Value<StoredSubtitleSource?>(subtitleSource),
      subtitleFormat: Value<String?>(subtitleFormat),
      embeddedSubtitleTrack: embeddedSubtitleTrack,
    ),
  );

  /// 换掉一行的流规格（`stream_spec_json`），行不存在就什么都不做——不是入库：只改已在
  /// 库的行（同一地址再次「从 URL 导入」时把这次填的字幕 / 请求头并进原行，撤销时还原）。
  /// 返回改到的行数。
  Future<int> updateVideoBookStreamSpec(
    String bookUid,
    String? streamSpecJson,
  ) => (update(videoBooks)..where((t) => t.bookUid.equals(bookUid))).write(
    VideoBooksCompanion(streamSpecJson: Value<String?>(streamSpecJson)),
  );

  /// 更新视频封面图绝对路径（用户在书架/视频库长按菜单手动设置）。
  Future<void> updateVideoBookCover(String bookUid, StoredPath coverPath) =>
      (update(videoBooks)..where((t) => t.bookUid.equals(bookUid))).write(
        VideoBooksCompanion(coverPath: Value<StoredPath?>(coverPath)),
      );

  /// 清空视频封面图路径（回落到「无封面」占位）。
  ///
  /// 与 [updateVideoBookCover] 分开而不是给它塞 null：清空是**独立动作**（存量
  /// 子篇作品海报摘除，见 `member_cover_cleanup.dart`），可空参数会让「忘了传」
  /// 和「有意清空」在类型上无法区分。
  Future<void> clearVideoBookCover(String bookUid) =>
      (update(videoBooks)..where((t) => t.bookUid.equals(bookUid))).write(
        const VideoBooksCompanion(coverPath: Value<StoredPath?>(null)),
      );

  /// 更新视频/播放列表标题（用户在视频库长按菜单「重命名」）。title 列已存在，
  /// 无 schema 变更。
  Future<void> updateVideoBookTitle(String bookUid, String title) =>
      (update(videoBooks)..where((t) => t.bookUid.equals(bookUid))).write(
        VideoBooksCompanion(title: Value(title)),
      );

  /// [updateVideoBookTitle] 的批量版：[titles] 是 book_uid → 新标题。
  Future<void> updateVideoBookTitles(Map<String, String> titles) =>
      batch((Batch batch) {
        for (final MapEntry<String, String> e in titles.entries) {
          batch.update(
            videoBooks,
            VideoBooksCompanion(title: Value<String>(e.value)),
            where: ($VideoBooksTable t) => t.bookUid.equals(e.key),
          );
        }
      });

  /// 把 [bookUids] 标成「已归档」（v187 `video_books.archived_at`，见该列说明），时刻为
  /// [atMs]。已归档的行原样保留首次归档的时刻；返回这次新标上的行数。
  ///
  /// 只写标记：删原件是调用方的事（`VideoBookRepository.archiveVideoBooks`），本方法不碰文件。
  ///
  /// [share] = 用户选了「把标记同步到其他设备」：这些行（含之前就已归档的）的归档标记记进
  /// 同步账本（[VideoArchiveMark]）。不管同不同步，本机这次决定的时刻都记账，更早的同步标记
  /// 之后盖不掉它。
  Future<int> markVideoBooksArchived(
    Iterable<String> bookUids,
    int atMs, {
    bool share = false,
    int? nowMs,
  }) => transaction(() async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    final Map<String, int> already = await videoBooksArchivedAt(uids);
    await _writeVideoBooksArchivedAt(<String>[
      for (final String uid in uids)
        if (!already.containsKey(uid)) uid,
    ], atMs);
    final Map<String, int> archived = await videoBooksArchivedAt(uids);
    await _recordVideoArchiveDecision(
      changed: archived.keys.where((String uid) => !already.containsKey(uid)),
      shared: share ? <String, int?>{...archived} : const <String, int?>{},
      nowMs: nowMs,
    );
    return archived.length - already.length;
  });

  /// 取消 [bookUids] 的「已归档」标记（手动取消归档，或入库单一入口认回了这一行的文件）；
  /// 没归档的行不动。返回这次清掉标记的行数。
  ///
  /// [share] = 用户选了「把取消归档同步到其他设备」：这次清掉的行，以及同步账本里还记着
  /// 「已归档」的 [bookUids]，都记成同步的「取消归档」。本机决定的时刻同
  /// [markVideoBooksArchived]，总是记账。
  ///
  /// [reimported] = 入库单一入口认回了文件（不是用户点的「取消归档」）：标记是本机归档时同步
  /// 出去的，就另记一笔「还没问要不要取消其他设备上的标记」（[VideoArchiveMark.recallPending]），
  /// 界面据 [videoArchiveRecallPending] 问一次。入库可能在后台扫描里发生，只记账、不自动取消。
  Future<int> clearVideoBooksArchived(
    Iterable<String> bookUids, {
    bool share = false,
    bool reimported = false,
    int? nowMs,
  }) async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    // 入库每条都会问一次：没归档、也不同步就没有要写的，不开事务。
    if (!share && (await videoBooksArchivedAt(uids)).isEmpty) return 0;
    return transaction(() async {
      final Set<String> archived = (await videoBooksArchivedAt(
        uids,
      )).keys.toSet();
      await _writeVideoBooksArchivedAt(archived, null);
      final Map<String, VideoArchiveMark> marks = share
          ? await videoArchiveMarks()
          : const <String, VideoArchiveMark>{};
      await _recordVideoArchiveDecision(
        changed: archived,
        shared: <String, int?>{
          if (share)
            for (final String uid in uids)
              if (archived.contains(uid) ||
                  (marks[uid]?.isSharedArchived ?? false))
                uid: null,
        },
        nowMs: nowMs,
        reimported: reimported,
      );
      return archived.length;
    });
  }

  /// 只发布同步标记（uid → 归档时刻，null = 取消归档），不动 `archived_at`：撤销「取消归档并
  /// 同步」时把「已归档」重新同步出去用。戳取现在，盖过撤销的那一次。
  Future<void> shareVideoArchiveMarks(Map<String, int?> marks, {int? nowMs}) =>
      transaction(
        () => _recordVideoArchiveDecision(
          changed: const <String>[],
          shared: marks,
          nowMs: nowMs,
        ),
      );

  /// 重新导入后等着问「同时取消其他设备上的归档标记？」的条目（[VideoArchiveMark.recallPending]），
  /// 按 uid 排序。只给还在库里、此刻没归档的；问题随账本变化，听
  /// [FushiDatabase.watchPrefChanged]（[kVideoArchiveMarksPrefName]）重读。
  Future<List<({String bookUid, String title})>>
  videoArchiveRecallPending() async {
    final List<String> uids = <String>[
      for (final MapEntry<String, VideoArchiveMark> e
          in (await videoArchiveMarks()).entries)
        if (e.value.recallPending && e.value.isSharedArchived) e.key,
    ]..sort();
    final List<({String bookUid, String title})> out =
        <({String bookUid, String title})>[];
    for (final List<String> part in _chunkForSqlVariables<String>(
      uids,
      _kVideoDeleteChunkSize,
    )) {
      for (final TypedResult r
          in await (selectOnly(videoBooks)
                ..addColumns(<Expression<Object>>[
                  videoBooks.bookUid,
                  videoBooks.title,
                ])
                ..where(
                  videoBooks.bookUid.isInKeys(part) &
                      videoBooks.archivedAt.isNull(),
                )
                ..orderBy(<OrderingTerm>[OrderingTerm.asc(videoBooks.bookUid)]))
              .get()) {
        out.add((
          bookUid: r.read(videoBooks.bookUid)!,
          title: r.read(videoBooks.title)!,
        ));
      }
    }
    return out;
  }

  /// 用户答了「不取消」：[bookUids] 不再问，其他设备上的标记照旧。
  Future<void> dismissVideoArchiveRecall(Iterable<String> bookUids) =>
      transaction(() async {
        final Map<String, VideoArchiveMark> marks = await videoArchiveMarks();
        bool changed = false;
        for (final String uid in bookUids.toSet()) {
          final VideoArchiveMark? held = marks[uid];
          if (held == null || !held.recallPending) continue;
          marks[uid] = VideoArchiveMark(
            localAt: held.localAt,
            sharedArchivedAt: held.sharedArchivedAt,
            sharedAt: held.sharedAt,
          );
          changed = true;
        }
        if (changed) await _writeVideoArchiveMarks(marks);
      });

  /// 归档标记的同步账本（`video_archive_marks.dart`）：视频 uid → 账。
  Future<Map<String, VideoArchiveMark>> videoArchiveMarks() async =>
      decodeVideoArchiveMarks(
        await (this as FushiDatabase).getPref(kVideoArchiveMarksPrefName),
      );

  /// 要同步的归档标记变了就发一次（自动同步观察者用）；只在本机的归档不发。
  Stream<void> watchSharedVideoArchiveMarks() {
    final Future<String> baseline = _sharedVideoArchiveMarksText()..ignore();
    String? last;
    return (this as FushiDatabase)
        .watchPrefChanged(kVideoArchiveMarksPrefName)
        .asyncMap((_) async {
          final String before = last ?? await baseline;
          return (last = await _sharedVideoArchiveMarksText()) != before;
        })
        .where((bool changed) => changed);
  }

  /// 账本里只属于同步标记的那部分（去掉本机的 [VideoArchiveMark.localAt]），比变没变用。
  Future<String> _sharedVideoArchiveMarksText() async =>
      encodeVideoArchiveMarks(<String, VideoArchiveMark>{
        for (final MapEntry<String, VideoArchiveMark> e
            in (await videoArchiveMarks()).entries)
          if (e.value.isShared)
            e.key: VideoArchiveMark(
              sharedArchivedAt: e.value.sharedArchivedAt,
              sharedAt: e.value.sharedAt,
            ),
      });

  /// 把对端的归档标记（uid → 归档时刻，null = 取消归档；戳）并进同步账本：逐条按
  /// [syncStampToLand] 严格较新才收，返回收下的条数。只动账本，不动 `archived_at`
  /// （落不落到本机行由引擎看过原件之后经 [landVideoBooksArchivedAt] 写）。
  Future<int> mergeSharedVideoArchiveMarks(
    Map<String, ({int? archivedAtMs, int stampAt})> incoming, {
    int? nowMs,
  }) {
    if (incoming.isEmpty) return Future<int>.value(0);
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return transaction(() async {
      final Map<String, VideoArchiveMark> marks = await videoArchiveMarks();
      int changed = 0;
      incoming.forEach((String uid, ({int? archivedAtMs, int stampAt}) e) {
        final VideoArchiveMark held = marks[uid] ?? const VideoArchiveMark();
        final int? landed = syncStampToLand(
          e.stampAt,
          held.sharedAt,
          nowMs: now,
        );
        if (landed == null) return;
        marks[uid] = VideoArchiveMark(
          localAt: held.localAt,
          sharedArchivedAt: e.archivedAtMs,
          sharedAt: landed,
        );
        changed++;
      });
      if (changed > 0) await _writeVideoArchiveMarks(marks);
      return changed;
    });
  }

  /// 把同步来的标记落到本机行（uid → 归档时刻，null = 清掉），返回改到的行数。[basis] 是
  /// 调用方判定时读到的那份账：账在判定之后变过的（本机刚又归档 / 取消、另一轮同步并入了更新
  /// 的标记）跳过，下一轮再判。不算本机的决定，不动账本。
  Future<int> landVideoBooksArchivedAt(
    Map<String, int?> target, {
    required Map<String, VideoArchiveMark> basis,
  }) {
    if (target.isEmpty) return Future<int>.value(0);
    return transaction(() async {
      final Map<String, VideoArchiveMark> marks = await videoArchiveMarks();
      int changed = 0;
      for (final MapEntry<String, int?> e in target.entries) {
        if (marks[e.key] != basis[e.key]) continue;
        changed += await _writeVideoBooksArchivedAt(<String>[e.key], e.value);
      }
      return changed;
    });
  }

  /// `archived_at` 的唯一写语句：[atMs] 非 null 只写还没归档的行，null 只清已归档的行。
  Future<int> _writeVideoBooksArchivedAt(
    Iterable<String> bookUids,
    int? atMs,
  ) async {
    int changed = 0;
    for (final List<String> part in _chunkForSqlVariables<String>(
      bookUids.toList(growable: false),
      _kVideoDeleteChunkSize,
    )) {
      changed +=
          await (update(videoBooks)..where(
                (t) =>
                    t.bookUid.isInKeys(part) &
                    (atMs == null
                        ? t.archivedAt.isNotNull()
                        : t.archivedAt.isNull()),
              ))
              .write(VideoBooksCompanion(archivedAt: Value<int?>(atMs)));
    }
    return changed;
  }

  /// 本机的一次归档 / 取消归档决定记账：[changed] 是这次真的变了的行，[shared] 是选了同步的
  /// 标记。戳严格大于这一条已知的任何戳（[localSyncStampAfter]）。[reimported] 见
  /// [clearVideoBooksArchived]：只有同步出去的那次「已归档」是本机决定的（本机戳不比同步戳旧）
  /// 才记待问；标记是别的设备归档带来的，不由这台设备问。
  Future<void> _recordVideoArchiveDecision({
    required Iterable<String> changed,
    required Map<String, int?> shared,
    required int? nowMs,
    bool reimported = false,
  }) async {
    final Set<String> uids = <String>{...changed, ...shared.keys};
    if (uids.isEmpty) return;
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final Map<String, VideoArchiveMark> marks = await videoArchiveMarks();
    for (final String uid in uids) {
      final VideoArchiveMark held = marks[uid] ?? const VideoArchiveMark();
      final int stamp = localSyncStampAfter(
        newerSyncStamp(held.localAt, held.sharedAt, nowMs: now) ?? 0,
        nowMs: now,
      );
      marks[uid] = shared.containsKey(uid)
          ? VideoArchiveMark(
              localAt: stamp,
              sharedArchivedAt: shared[uid],
              sharedAt: stamp,
            )
          : VideoArchiveMark(
              localAt: stamp,
              sharedArchivedAt: held.sharedArchivedAt,
              sharedAt: held.sharedAt,
              recallPending:
                  reimported &&
                  held.isSharedArchived &&
                  !syncStampNewer(held.sharedAt, held.localAt, nowMs: now),
            );
    }
    await _writeVideoArchiveMarks(marks);
  }

  Future<void> _writeVideoArchiveMarks(Map<String, VideoArchiveMark> marks) =>
      (this as FushiDatabase).setPref(
        kVideoArchiveMarksPrefName,
        encodeVideoArchiveMarks(marks),
      );

  /// [bookUids] 里已归档的那些 → 归档时刻（撤销「取消归档」原样恢复时刻用）。
  Future<Map<String, int>> videoBooksArchivedAt(
    Iterable<String> bookUids,
  ) async {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    final Map<String, int> out = <String, int>{};
    for (int i = 0; i < uids.length; i += 500) {
      final List<String> part = uids.sublist(
        i,
        i + 500 > uids.length ? uids.length : i + 500,
      );
      for (final TypedResult r
          in await (selectOnly(videoBooks)
                ..addColumns(<Expression<Object>>[
                  videoBooks.bookUid,
                  videoBooks.archivedAt,
                ])
                ..where(
                  videoBooks.bookUid.isInKeys(part) &
                      videoBooks.archivedAt.isNotNull(),
                ))
              .get()) {
        out[r.read(videoBooks.bookUid)!] = r.read(videoBooks.archivedAt)!;
      }
    }
    return out;
  }

  /// 删除视频书：标签映射（v77 起逻辑外键）与 audio_cues 的 bookKey 都不是 DB
  /// 外键（cue 的 owner key 对有声书/SRT/视频共用一个字符串，无法挂 FK），必须
  /// 在同一事务里显式清（BUG-276：否则删视频后 cue 行永久残留）。
  ///
  /// 单条删是 [deleteVideoBooks] 的一元特例（不动合集成员——合集引用由调用方
  /// 决定是否清，保持本方法一贯语义）。
  Future<void> deleteVideoBook(String bookUid) =>
      deleteVideoBooks(<String>[bookUid], removeFromCollections: false);

  /// 清掉 [bookUids] 的 `video_progress` 行。删视频行刻意不带走断点（同 uid 重新导入要
  /// 接上），只有「这些视频根本不该出现在这份库里」（剪导出副本）时才一起清。
  Future<void> deleteVideoProgressOf(Iterable<String> bookUids) =>
      (delete(videoProgressRecords)..where(
            ($VideoProgressRecordsTable t) => t.videoUid.isInKeys(bookUids),
          ))
          .go();

  /// 在**一个事务**里批量删视频书（BUG-2754），返回删前快照的行（不存在的 uid
  /// 不在返回值里）。
  ///
  /// 覆盖单条删的全部清理：audio_cues、shelf_entry、标签映射、规格缓存
  /// （v95，按主视频 + 播放列表各集路径）、**本地花絮行**、逐条播放设置（v183）、行本身；
  /// [removeFromCollections] 为真时再同事务清合集成员（等价
  /// [removeEntriesFromAllCollections]，被清空的合集随之删除）。
  ///
  /// 本地花絮必须先删：`video_metadata_extras.book_uid` 的外键是 `SET NULL`，
  /// 而 CHECK 要求 `source_kind='local'` 的行 `book_uid` 非空——让 FK 去置空，
  /// CHECK 当场失败、整个删除事务回滚（BUG-2754：被扫描器挂成 `Extras/` 花絮的
  /// 视频永远删不掉）。本地花絮就是这条视频本身，视频没了它也该没；在线花絮
  /// 不挂 book_uid，不受影响。
  ///
  /// [dismissFromSources]：用户从库里移除、文件留在原处时为真——同事务在来源成员表记
  /// 「已移除」，扫描来源文件夹不再把它们加回来。对账回收、换版替换、连文件一起删时不传。
  ///
  /// 所有 `IN (...)` 按 [_kVideoDeleteChunkSize] 分块，避开旧 SQLite 的 999 绑定
  /// 变量上限（全选几千条是真实场景）。
  Future<List<VideoBookRow>> deleteVideoBooks(
    Iterable<String> bookUids, {
    bool removeFromCollections = true,
    bool dismissFromSources = false,
  }) {
    final List<String> uids = bookUids.toSet().toList(growable: false);
    if (uids.isEmpty) return Future<List<VideoBookRow>>.value(<VideoBookRow>[]);
    return transaction(() async {
      final List<List<String>> uidChunks = _chunkForSqlVariables<String>(
        uids,
        _kVideoDeleteChunkSize,
      );
      // v95：规格缓存以**文件路径**为键、与 book 无 FK，不在这里清就永远不会被
      // 清——`video_file_specs` 会随「每个曾经扫描过的文件」单调增长，删片子也
      // 不缩。路径须在删行前取（主视频 + 播放列表里的每一集）。
      final List<VideoBookRow> rows = <VideoBookRow>[];
      for (final List<String> chunk in uidChunks) {
        rows.addAll(
          await (select(
            videoBookEntries,
          )..where((t) => t.bookUid.isInKeys(chunk))).get(),
        );
      }
      if (dismissFromSources) {
        await dismissSourceEntriesOf(
          mediaTypes: <String>{SourceLibraryKind.video.dbValue},
          uids: uids,
          extraPaths: <String, Set<(int, String)>>{
            for (final VideoBookRow row in rows)
              row.bookUid: <(int, String)>{
                for (final StoredPath path in videoBookFilePaths(row))
                  if (path is SourcePath)
                    (
                      path.sourceId,
                      path.rel.isEmpty ? kSourceEntryRootRel : path.rel,
                    ),
              },
          },
        );
      }
      for (final List<String> chunk in uidChunks) {
        // cue 的 owner key 对有声书/SRT/视频共用，无法挂 FK（BUG-276）。
        await (delete(audioCues)..where((t) => t.bookKey.isInKeys(chunk))).go();
        // TODO-616：同事务清 shelf_entry（mediaType='video'、entryKey=bookUid）。
        await (delete(shelfEntries)..where(
              (t) =>
                  t.mediaType.equals(MediaKind.video.dbValue) &
                  t.entryKey.isInKeys(chunk),
            ))
            .go();
        await (delete(tagAssignments)..where(
              (t) =>
                  t.mediaKind.equals(TagHostKind.video.dbValue) &
                  t.entryKey.isInKeys(chunk),
            ))
            .go();
        await (delete(videoMetadataExtras)..where(
              (t) => t.sourceKind.equals('local') & t.bookUid.isInKeys(chunk),
            ))
            .go();
        // v131：OP / ED 声纹比对缓存（无外键，见 theme_song_span_tables.dart）。
        await (delete(
          videoThemeSongSpans,
        )..where((t) => t.bookUid.isInKeys(chunk))).go();
        // v165：内容指纹缓存（无外键，见 video_content_fingerprint_tables.dart）。
        await (delete(
          videoContentFingerprints,
        )..where((t) => t.bookUid.isInKeys(chunk))).go();
        // v183 F5b：逐条播放设置（`video_uid` 也承载远端 id，不挂外键）。
        await (delete(
          videoPlaybackSettings,
        )..where((t) => t.videoUid.isInKeys(chunk))).go();
      }
      final List<StoredPath> filePaths = <StoredPath>{
        for (final VideoBookRow row in rows) ...videoBookFilePaths(row),
      }.toList(growable: false);
      for (final List<StoredPath> chunk in _chunkForSqlVariables<StoredPath>(
        filePaths,
        _kVideoDeleteChunkSize,
      )) {
        await (delete(
          videoFileSpecs,
        )..where((t) => t.filePath.isInValues(chunk))).go();
      }
      if (removeFromCollections) {
        await removeEntriesFromAllCollections(MediaKind.video, uids);
      }
      for (final List<String> chunk in uidChunks) {
        await (delete(
          videoBooks,
        )..where((t) => t.bookUid.isInKeys(chunk))).go();
      }
      return rows;
    });
  }

  /// 把同一集视频换身份（如媒体服务器重建索引导致条目 id 变更）前的用户状态迁到新行
  /// [toBookUid]（不覆盖目标行已有的记录）。观看进度归唯一写口 `VideoProgressStore`，
  /// 由调用方在同流程经 `VideoProgressStore` 合并，这里不直写 `video_progress`。
  Future<void> migrateVideoBookUserState({
    required String fromBookUid,
    required String toBookUid,
  }) {
    if (fromBookUid == toBookUid) return Future<void>.value();
    return transaction(() async {
      final VideoBookRow? fromBook = await (select(
        videoBookEntries,
      )..where((t) => t.bookUid.equals(fromBookUid))).getSingleOrNull();
      final VideoBookRow? toBook = await (select(
        videoBookEntries,
      )..where((t) => t.bookUid.equals(toBookUid))).getSingleOrNull();
      if (fromBook == null || toBook == null) return;

      final String videoKind = MediaKind.video.dbValue;
      final String videoTagKind = TagHostKind.video.dbValue;

      // 1. 逐条播放设置（调轴 / 音轨 / 副字幕 / 音量 / 倍速 / 方向 / 弹幕）。
      final VideoPlaybackSettingsRow? fromSettings = await (select(
        videoPlaybackSettings,
      )..where((t) => t.videoUid.equals(fromBookUid))).getSingleOrNull();
      final VideoPlaybackSettingsRow? toSettings = await (select(
        videoPlaybackSettings,
      )..where((t) => t.videoUid.equals(toBookUid))).getSingleOrNull();
      if (fromSettings != null && toSettings == null) {
        await into(videoPlaybackSettings).insert(
          fromSettings.copyWith(videoUid: toBookUid),
          mode: InsertMode.insertOrIgnore,
        );
      }

      // 2. 标签归属。
      for (final BookTagRow tag in await getTagsForVideoBook(fromBookUid)) {
        await addTagToVideoBook(toBookUid, tag.id);
      }

      // 3. 合集成员（含改名后的剧合集与用户自定义合集），保留 sortIndex 与 pinned。
      final List<MediaCollectionItemRow> fromMemberships =
          await (select(mediaCollectionItems)..where(
                (t) =>
                    t.mediaType.equals(videoKind) &
                    t.entryKey.equals(fromBookUid),
              ))
              .get();
      for (final MediaCollectionItemRow item in fromMemberships) {
        await into(mediaCollectionItems).insert(
          MediaCollectionItemsCompanion.insert(
            collectionId: item.collectionId,
            mediaType: item.mediaType,
            entryKey: toBookUid,
            sortIndex: Value<int>(item.sortIndex),
            pinnedByUser: Value<bool>(item.pinnedByUser),
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }

      // 4. 播放学习时长覆盖窗。
      final MediaPlayCoverageRow? fromCoverage =
          await (select(mediaPlayCoverage)..where(
                (t) =>
                    t.mediaType.equals(videoKind) &
                    t.mediaUid.equals(fromBookUid),
              ))
              .getSingleOrNull();
      if (fromCoverage != null) {
        await into(mediaPlayCoverage).insert(
          fromCoverage.copyWith(mediaUid: toBookUid),
          mode: InsertMode.insertOrIgnore,
        );
      }

      // 5. 手动分栏 / 手动分集绑定覆盖。
      final VideoCollectionSectionOverrideRow? fromSection = await (select(
        videoCollectionSectionOverrides,
      )..where((t) => t.bookUid.equals(fromBookUid))).getSingleOrNull();
      if (fromSection != null) {
        await into(videoCollectionSectionOverrides).insert(
          fromSection.copyWith(bookUid: toBookUid),
          mode: InsertMode.insertOrIgnore,
        );
      }
      await settleVideoEpisodePins(<String>[fromBookUid]);
      final Map<String, VideoEpisodeBindingOverrideRow> bindings =
          await getVideoEpisodeBindingOverrides(<String>[
            fromBookUid,
            toBookUid,
          ]);
      if (bindings[fromBookUid]
          case final VideoEpisodeBindingOverrideRow fromBinding
          when !bindings.containsKey(toBookUid)) {
        await setVideoEpisodeBindingOverride(
          toBookUid,
          seasonNumber: fromBinding.seasonNumber,
          episodeNumber: fromBinding.episodeNumber,
          updatedAt: fromBinding.updatedAt,
        );
      }

      // 6. 字幕文本手改覆盖。
      final List<VideoSubtitleTextOverrideRow> fromTextOverrides =
          await (select(
            videoSubtitleTextOverrides,
          )..where((t) => t.videoKey.equals(fromBookUid))).get();
      for (final VideoSubtitleTextOverrideRow row in fromTextOverrides) {
        await into(videoSubtitleTextOverrides).insert(
          row.copyWith(videoKey: toBookUid),
          mode: InsertMode.insertOrIgnore,
        );
      }

      // 7. 私密 / NSFW / 上锁标记。
      final MediaPrivacyFlagRow? fromPrivacy =
          await (select(mediaPrivacyFlags)..where(
                (t) =>
                    t.mediaKind.equals(videoTagKind) &
                    t.entryKey.equals(fromBookUid),
              ))
              .getSingleOrNull();
      if (fromPrivacy != null) {
        await into(mediaPrivacyFlags).insert(
          fromPrivacy.copyWith(entryKey: toBookUid),
          mode: InsertMode.insertOrIgnore,
        );
      }
      final MediaNsfwFlagRow? fromNsfw =
          await (select(mediaNsfwFlags)..where(
                (t) =>
                    t.mediaKind.equals(videoTagKind) &
                    t.entryKey.equals(fromBookUid),
              ))
              .getSingleOrNull();
      if (fromNsfw != null) {
        await into(mediaNsfwFlags).insert(
          fromNsfw.copyWith(entryKey: toBookUid),
          mode: InsertMode.insertOrIgnore,
        );
      }
      final MediaLockedFlagRow? fromLocked =
          await (select(mediaLockedFlags)..where(
                (t) =>
                    t.mediaKind.equals(videoTagKind) &
                    t.entryKey.equals(fromBookUid),
              ))
              .getSingleOrNull();
      if (fromLocked != null) {
        await into(mediaLockedFlags).insert(
          fromLocked.copyWith(entryKey: toBookUid),
          mode: InsertMode.insertOrIgnore,
        );
      }

      // 8. 字幕选择与缓存 cue（目标行尚未选过字幕时沿用）。
      if (fromBook.subtitleSource != null && toBook.subtitleSource == null) {
        await updateVideoBookSubtitleSource(toBookUid, fromBook.subtitleSource);
        final List<AudioCueRow> toCues = await getCuesForBook(toBookUid);
        if (toCues.isEmpty) {
          final List<AudioCueRow> fromCues = await getCuesForBook(fromBookUid);
          if (fromCues.isNotEmpty) {
            await replaceCuesForBook(toBookUid, <AudioCuesCompanion>[
              for (final AudioCueRow cue in fromCues)
                AudioCuesCompanion.insert(
                  bookKey: toBookUid,
                  chapterHref: cue.chapterHref,
                  sentenceIndex: cue.sentenceIndex,
                  textFragmentId: cue.textFragmentId,
                  cueText: cue.cueText,
                  startMs: cue.startMs,
                  endMs: cue.endMs,
                  audioFileIndex: cue.audioFileIndex,
                  tokenTimingJson: Value<String?>(cue.tokenTimingJson),
                ),
            ]);
          }
        }
      }
    });
  }

  /// 清掉 `book_uid` 指向已不存在的 `video_books` 的行（BUG-5545）：正常删除走
  /// [deleteVideoBooks]，这些行由外键级联 / 显式清理带走；但库文件在 checkpoint
  /// 中途被杀、之后又丢了 WAL 这类页级撕裂，会留下父行没了、子树还在的「孤儿」——
  /// 用户库里实测 79 部作品、148 条刮削快照、1 条本地花絮。孤儿作品被库管家
  /// ⑤ 的系列关系补填当成 owner 往 `collection_relations` 插行，外键失败
  /// （SqliteException 787）。schema v182 迁移跑一次；幂等，返回动到的行数。
  ///
  /// 语义与外键一致：CASCADE 的删掉，SET NULL 的置空；`source_kind='local'` 的本地
  /// 花絮直接删（它就是那条视频本身，置空会撞 CHECK，见 [deleteVideoBooks]）。作品
  /// 子树（季 / 集 / 身份 / 演职员 / 图 / 词条 / 花絮）随作品行级联——生产连接都开着
  /// `foreign_keys`（`_applyOpenPragmas`）。没有外键的逻辑引用（标签、书架条目、合集
  /// 成员——其中合集成员的远端集本来就允许不在本机）不在这里动。
  Future<int> purgeDanglingVideoBookRefs() => transaction(() async {
    const String dead = 'NOT IN (SELECT book_uid FROM video_books)';
    int n = 0;
    Future<void> run(
      String sql,
      TableInfo<Table, Object?> table,
      UpdateKind kind,
    ) async {
      n += await customUpdate(
        sql,
        updates: <TableInfo<Table, Object?>>{table},
        updateKind: kind,
      );
    }

    await run(
      "DELETE FROM video_metadata_extras WHERE source_kind = 'local' "
      'AND book_uid IS NOT NULL AND book_uid $dead',
      videoMetadataExtras,
      UpdateKind.delete,
    );
    await run(
      'UPDATE video_metadata_extras SET book_uid = NULL '
      'WHERE book_uid IS NOT NULL AND book_uid $dead',
      videoMetadataExtras,
      UpdateKind.update,
    );
    await run(
      'UPDATE video_metadata_episodes SET book_uid = NULL '
      'WHERE book_uid IS NOT NULL AND book_uid $dead',
      videoMetadataEpisodes,
      UpdateKind.update,
    );
    await run(
      'UPDATE collection_relations SET target_book_uid = NULL '
      'WHERE target_book_uid IS NOT NULL AND target_book_uid $dead',
      collectionRelations,
      UpdateKind.update,
    );
    for (final (String sqlTable, TableInfo<Table, Object?> table)
        in <(String, TableInfo<Table, Object?>)>[
          ('collection_relations', collectionRelations),
          ('video_episode_binding_overrides', videoEpisodeBindingOverrides),
          (
            'video_collection_section_overrides',
            videoCollectionSectionOverrides,
          ),
          ('media_images', mediaImages),
          ('video_scrape_meta', videoScrapeMeta),
          // 最后删作品：它的子树经外键级联一并带走。
          ('video_metadata_works', videoMetadataWorks),
        ]) {
      await run(
        'DELETE FROM $sqlTable WHERE book_uid IS NOT NULL AND book_uid $dead',
        table,
        UpdateKind.delete,
      );
    }
    return n;
  });

  // ── video_file_specs（v95 规格探测缓存）────────────────────────────

  /// 读一个文件的规格；没探过返回 null。
  Future<VideoFileSpecRow?> videoFileSpec(StoredPath filePath) => (select(
    videoFileSpecs,
  )..where((t) => t.filePath.equalsValue(filePath))).getSingleOrNull();

  /// 批量读一屏卡片的规格。
  ///
  /// 库页一次要渲染几十张卡，逐张 `videoFileSpec` 会打出几十条查询；这里一条
  /// `IN` 拿全。返回 **map 而不是 list**：调用方要按路径查，返回 list 会逼每个
  /// 调用方自己再 build 一次 map（还容易写成 O(n²) 的 firstWhere）。
  Future<Map<StoredPath, VideoFileSpecRow>> videoFileSpecsByPath(
    Iterable<StoredPath> filePaths,
  ) async {
    final List<StoredPath> paths = filePaths.toSet().toList();
    if (paths.isEmpty) return const <StoredPath, VideoFileSpecRow>{};
    final List<VideoFileSpecRow> rows = await (select(
      videoFileSpecs,
    )..where((t) => t.filePath.isInValues(paths))).get();
    return <StoredPath, VideoFileSpecRow>{
      for (final VideoFileSpecRow row in rows) row.filePath: row,
    };
  }

  /// 写入/覆盖一个文件的规格。
  ///
  /// 整行覆盖（`InsertMode.insertOrReplace`）是**有意**的：一次 ffprobe 产出的是
  /// 该文件的完整事实快照，没有「只更新其中几列」的场景；用 upsert-merge 反而会让
  /// 上次探到、这次探不到的列留下过期值（比如换了个没有内封字幕的同名文件，旧的
  /// 字幕轨 JSON 会赖着不走）。
  Future<void> upsertVideoFileSpec(VideoFileSpecsCompanion spec) =>
      into(videoFileSpecs).insert(spec, mode: InsertMode.insertOrReplace);

  /// 删一个文件的规格缓存（文件被删/被移出库时）。
  Future<void> deleteVideoFileSpec(StoredPath filePath) => (delete(
    videoFileSpecs,
  )..where((t) => t.filePath.equalsValue(filePath))).go();

  // ── anidb_file_identities（v106 AniDB 文件级身份）────────────────────

  /// 按内容键取身份；没查过返回 null。
  Future<AnidbFileIdentityRow?> anidbFileIdentityByHash({
    required String ed2k,
    required int fileSize,
  }) =>
      (select(anidbFileIdentities)..where(
            (t) =>
                t.ed2k.equals(ed2k.toLowerCase()) & t.fileSize.equals(fileSize),
          ))
          .getSingleOrNull();

  /// 按「路径 + 大小」取最近一次记下的身份（免重算哈希的快路径）；调用方
  /// 还要再比 `fileModifiedAt`——同名同大小但内容换过的文件靠这个判出来。
  Future<AnidbFileIdentityRow?> anidbFileIdentityByPath({
    required StoredPath filePath,
    required int fileSize,
  }) =>
      (select(anidbFileIdentities)
            ..where(
              (t) =>
                  t.filePath.equalsValue(filePath) &
                  t.fileSize.equals(fileSize),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])
            ..limit(1))
          .getSingleOrNull();

  /// 一批路径里哪些已经有身份行（补刮排队用）：返回有行的路径集合。
  Future<Set<StoredPath>> anidbFileIdentityPaths(
    Iterable<StoredPath> filePaths,
  ) async {
    final List<StoredPath> paths = filePaths.toSet().toList();
    if (paths.isEmpty) return const <StoredPath>{};
    final List<AnidbFileIdentityRow> rows = await (select(
      anidbFileIdentities,
    )..where((t) => t.filePath.isInValues(paths))).get();
    return <StoredPath>{
      for (final AnidbFileIdentityRow row in rows)
        if (row.filePath != null) row.filePath!,
    };
  }

  /// [filePaths] 各自最近一次记下的身份行；没有的不在表里。
  Future<Map<StoredPath, AnidbFileIdentityRow>> anidbFileIdentitiesByPaths(
    Iterable<StoredPath> filePaths,
  ) async {
    final List<StoredPath> paths = filePaths.toSet().toList();
    final Map<StoredPath, AnidbFileIdentityRow> out =
        <StoredPath, AnidbFileIdentityRow>{};
    for (int start = 0; start < paths.length; start += 900) {
      for (final AnidbFileIdentityRow row
          in await (select(anidbFileIdentities)
                ..where(
                  (t) => t.filePath.isInValues(
                    paths.sublist(start, (start + 900).clamp(0, paths.length)),
                  ),
                )
                ..orderBy([(t) => OrderingTerm(expression: t.updatedAt)]))
              .get()) {
        out[row.filePath!] = row;
      }
    }
    return out;
  }

  /// 写入/覆盖一份内容的身份。整行覆盖是有意的：一次 FILE 响应就是该内容的
  /// 完整事实快照，路径 / mtime 也随之更新到最近一次看到它的位置。
  Future<void> upsertAnidbFileIdentity(AnidbFileIdentitiesCompanion row) =>
      into(anidbFileIdentities).insert(
        // 内容键统一小写：读侧按小写查，写侧不归一化就会同一哈希两行。
        row.copyWith(ed2k: Value(row.ed2k.value.toLowerCase())),
        mode: InsertMode.insertOrReplace,
      );

  // ── video_subtitle_glossaries（v119 视频字幕 AI 校对专名表）──────────

  /// 按作品键取专名表行；没有返回 null。
  Future<VideoSubtitleGlossaryRow?> getVideoSubtitleGlossary(String workKey) =>
      (select(videoSubtitleGlossaries)..where(
            ($VideoSubtitleGlossariesTable t) => t.workKey.equals(workKey),
          ))
          .getSingleOrNull();

  /// 全部专名表行（给「共用哪份专名表」的选择列表）。
  Future<List<VideoSubtitleGlossaryRow>> getAllVideoSubtitleGlossaries() =>
      select(videoSubtitleGlossaries).get();

  /// 整行写入 / 覆盖一部作品的专名表（JSON 是整份快照，覆盖是有意的）。
  Future<void> upsertVideoSubtitleGlossary(
    VideoSubtitleGlossariesCompanion row,
  ) => into(videoSubtitleGlossaries).insertOnConflictUpdate(row);

  // ── video_subtitle_text_overrides（v143 用户手改的单条字幕文本）──────────

  /// 一个「视频 + 字幕源」下的全部手改字幕。
  Future<List<VideoSubtitleTextOverrideRow>> getVideoSubtitleTextOverrides({
    required String videoKey,
    required String sourceKey,
  }) =>
      (select(videoSubtitleTextOverrides)..where(
            ($VideoSubtitleTextOverridesTable t) =>
                t.videoKey.equals(videoKey) & t.sourceKey.equals(sourceKey),
          ))
          .get();

  /// 写入 / 覆盖一条手改字幕（同一句再改一次就是覆盖）。
  Future<void> upsertVideoSubtitleTextOverride(
    VideoSubtitleTextOverridesCompanion row,
  ) => into(videoSubtitleTextOverrides).insertOnConflictUpdate(row);

  /// 删掉一条手改字幕 = 该句还原原文。返回删掉的行数。
  Future<int> deleteVideoSubtitleTextOverride({
    required String videoKey,
    required String sourceKey,
    required int startMs,
    required String originalText,
  }) =>
      (delete(videoSubtitleTextOverrides)..where(
            ($VideoSubtitleTextOverridesTable t) =>
                t.videoKey.equals(videoKey) &
                t.sourceKey.equals(sourceKey) &
                t.startMs.equals(startMs) &
                t.originalText.equals(originalText),
          ))
          .go();
}

/// 一本视频书涉及的全部本地文件路径：主视频 + 播放列表里的每一集。
///
/// 规格缓存以**文件路径**为键、与 `video_books` 之间没有外键（键的粒度本就比 book 细，
/// 见 `video_file_specs` 表注释），所以删书时必须由调用方按这份清单去清，否则那些行
/// 永远没人回收。
///
/// 播放列表各集的 `path` 与 `videoPath` 同语义，都是库里的 [StoredPath]（缓存表的键形态）。
/// 只收可读的集：读不出路径的集（[UnreadablePathElement]）不指向任何文件、也不可能是缓存表的
/// 键，类型上就进不了这份清单；整份坏掉的播放列表在读出时已读成 null
/// （[StoredPlaylistConverter]），只清主视频。删书事务绝不能因为一条脏缓存键而整个回滚。
List<StoredPath> videoBookFilePaths(VideoBookRow row) =>
    List<StoredPath>.unmodifiable(<StoredPath>{
      ?row.videoPath,
      for (final StoredPlaylistEntry e
          in row.playlistJson ?? const <StoredPlaylistEntry>[])
        if (e.path case final StoredPath path) path,
    });

/// 批量删除类 `IN (...)` 每块的绑定变量数。低于旧 SQLite（Android 老系统库）
/// 999 的上限并给同条语句里其余谓词留余量，与 sidecar ledger 清理同一口径。
const int _kVideoDeleteChunkSize = 400;

/// 把 [items] 切成至多 [size] 个一块（最后一块可以更短；空输入返回空列表）。
List<List<T>> _chunkForSqlVariables<T>(List<T> items, int size) {
  final List<List<T>> chunks = <List<T>>[];
  for (int offset = 0; offset < items.length; offset += size) {
    final int end = offset + size < items.length ? offset + size : items.length;
    chunks.add(items.sublist(offset, end));
  }
  return chunks;
}
