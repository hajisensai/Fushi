/// v77 规范视频资料的 Drift 映射与旧详情页兼容投影。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart'
    show
        BooleanExpressionOperators,
        Table,
        TableInfo,
        UpdateKind,
        Value,
        Variable;
import 'package:fushi_engine/media/video/metadata/mal_video_metadata_provider.dart'
    show hasIncompleteMalCredits;
import 'package:fushi_engine/media/video/metadata/stored_video_card.dart';
import 'package:fushi_engine/media/video/metadata/tmdb_episode_matcher.dart'
    show isVerifiedVideoMatchRating;
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_work_loader.dart'
    show videoMetadataLookupOf;
import 'package:fushi_engine/media/video/metadata/video_collection_relation_sync.dart';
import 'package:fushi_engine/media/video/metadata/video_related_works.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart'
    show kSelectableVideoMetadataProviders;
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/video/metadata/video_metadata_locked_fields.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_manual_edit.dart';

/// 成员视频的本地 (季, 集) 键：优先协调器给出的覆盖（多季合集 / 绝对集号重定向），
/// 否则按所在目录指定的季号（[directorySeasons]）和路径解析（[localEpisodeOfPath]）；解不出集号
/// 返回 null。入库、sidecar、旧投影、
/// 暂定索引、字幕目标必须用同一把键，否则同一集会在几个地方绑到不同文件。
LocalEpisodeKey? localEpisodeKeyFor(
  VideoBookRow book,
  Map<String, (int, int)> episodeOverrides,
  AssignedDirectorySeasons directorySeasons,
) {
  final (int, int)? override = episodeOverrides[book.bookUid];
  return override != null
      ? LocalEpisodeKey.assigned(override)
      : localEpisodeOfPath(
          storedPathNamingText(book.videoPath),
          directorySeason: directorySeasons.seasonOf(book.videoPath),
        );
}

/// 分集行 `anidb_match_rating` 的「用户手动钉死」值（Shoko `MatchRating.UserVerified`）；
/// 其余值是 `TmdbEpisodeMatchRating.name`。
const String kUserVerifiedMatchRating = 'userVerified';

/// 一条用户指定这一轮怎么落：[pin] = 读到的指定（当时卡片上的编号），[at] = 同一集在要落的新
/// 卡片上的编号。
typedef VideoEpisodePinPlacement = ({(int, int) pin, (int, int) at});

/// [unclear] 里的季这一轮不写。要换到这种季里去的分集（[moves]：库里的位置 → 新位置）换不过去，
/// 它现在所在的季也只能跟着不写，否则别的内容会盖到它那一行上。
void keepSeasonsMovingInto(
  Set<int> unclear,
  Map<(int, int), (int, int)?> moves,
) {
  bool grew = unclear.isNotEmpty;
  while (grew) {
    grew = false;
    moves.forEach(((int, int) from, (int, int)? to) {
      if (to != null && unclear.contains(to.$1) && unclear.add(from.$1)) {
        grew = true;
      }
    });
  }
}

/// 用户在这一轮取资料期间改了某个成员的季集指定：手里的结果是按旧指定算的，不能落。
/// [VideoMetadataDatabaseStore.apply] 在写任何东西之前抛出，调用方按新的指定重算。
class VideoEpisodePinsChanged implements Exception {
  const VideoEpisodePinsChanged();

  @override
  String toString() => 'VideoEpisodePinsChanged';
}

/// 一个文件的 AniDB 集身份 + 它与 TMDB 集链接的评级（Shoko
/// `CrossRef_AniDB_TMDB_Episode`），随绑定写到分集行。[matchRating] 为 null =
/// 没经 TMDB 逐集链接（无 TMDB 剧 / 没对上），只记 AniDB 原生身份。
class AnidbEpisodeXref {
  const AnidbEpisodeXref({
    required this.episodeId,
    required this.episodeNumber,
    this.matchRating,
  });
  final int episodeId;
  final String episodeNumber;
  final String? matchRating;
}

/// 一个文件覆盖的**额外**分集（AniDB FILE other episodes，Shoko
/// `CrossRef_File_Episode` 一文件多集）：成员 `bookUid` → 额外卡片 (季, 集) →
/// 那一集的 AniDB 身份。主集仍由 [localEpisodeKeyFor] 决定；这里的键只多绑、
/// 不改主键，sidecar / 旧投影只跟主集。
typedef AnidbAdditionalEpisodeBindings =
    Map<String, Map<(int, int), AnidbEpisodeXref>>;

class PersistedVideoMetadata {
  const PersistedVideoMetadata({
    required this.workId,
    required this.seasonIds,
    required this.episodeIds,
    required this.episodesByBookUid,
    this.skippedSeasons = const <int>{},
  });

  final int workId;
  final Map<int, int> seasonIds;
  final Map<(int, int), int> episodeIds;
  final Map<String, VideoMetadataEpisode> episodesByBookUid;

  /// 资料里有、这一次没有写的季：那里有手动指定，又认不出指定的是新资料的哪一集
  /// （[StoredVideoCard.recognize]）。它们的行、图都原样留着，也不在 [seasonIds] 里。
  final Set<int> skippedSeasons;
}

/// 一条绑定：哪个文件绑在哪一集。
typedef VideoBindingSlot = ({String bookUid, int season, int episode});

/// 作品行上现有的资料与这次要落的是什么关系。
enum _IdentityChange {
  /// 还没有资料源认出过它。
  unscraped,
  same,

  /// 换了资料源，两边没有共同的 id：说不清是不是同一部。绑定当作别的作品的，不沿用。
  unknown,

  /// 同一个资料源给出了另一个 id：换了作品。
  changed,
}

/// [VideoMetadataDatabaseStore.applyPlaceholders] 批量新建的一部。
class _NewPlaceholder {
  _NewPlaceholder({
    required this.index,
    required this.work,
    required this.metadata,
    required this.absorbed,
    required this.bookByEpisode,
  });

  final int index;
  final VideoSourceScrapeWork work;
  final VideoMetadataWork metadata;

  /// 归进这部合集作品的视频（见 [VideoMetadataDatabaseStore._absorbedMembers]）。
  final Set<String> absorbed;
  final Map<(int, int), VideoBookRow> bookByEpisode;
  late final int workId;

  /// 单视频作品的归属；合集作品为 null。
  String? get bookUid =>
      work.collection == null ? work.members.single.bookUid : null;

  VideoBookRow? bookOf(VideoMetadataEpisode episode) =>
      bookByEpisode[(episode.seasonNumber, episode.episodeNumber)];
}

class VideoMetadataDatabaseStore {
  const VideoMetadataDatabaseStore(this.database);

  final FushiDatabase database;

  /// Returns every persisted work identity, with the primary identity first.
  ///
  /// The canonical MAL/TMDB binding and its secondary cross-references must
  /// survive independently of generated NFO files. Callers can therefore
  /// reuse an already-confirmed TMDB id/episode group without title-searching
  /// and potentially rebinding the same work on every rescrape. A secondary
  /// identity must never be promoted merely because the old primary retired.
  Future<List<VideoMetadataLookup>> lookupsForWork(
    VideoSourceScrapeWork localWork,
  ) => _lookupsForWork(localWork, primaryOnly: false);

  /// 仅返回被标为 `isPrimary` 的作品身份；没有主身份（例如只由本地 NFO 索引
  /// 出交叉引用、尚未被任何主源识别过的作品）返回 null。调用方据此区分「旧主源
  /// 已退役，需要重识别」与「从来没有主身份，交叉引用只是提示」——后者不该被
  /// 当成退役主源而把提示一起丢掉。
  Future<VideoMetadataLookup?> primaryLookupForWork(
    VideoSourceScrapeWork localWork,
  ) async => (await _lookupsForWork(localWork, primaryOnly: true)).firstOrNull;

  Future<List<VideoMetadataLookup>> _lookupsForWork(
    VideoSourceScrapeWork localWork, {
    required bool primaryOnly,
  }) async {
    final VideoMetadataWorkRow? row = await _workRow(localWork);
    if (row == null) return const <VideoMetadataLookup>[];
    return lookupsForWorkRow(row, primaryOnly: primaryOnly);
  }

  Future<VideoMetadataWorkRow?> _workRow(VideoSourceScrapeWork localWork) =>
      localWork.collection == null
      ? database.getVideoMetadataWorkByBook(localWork.members.single.bookUid)
      : database.getVideoMetadataWorkByCollection(localWork.collection!.id);

  /// 指定按 [localWork] 这张卡片编号的全部文件：计划里的成员，和同一张卡片上别的来源的文件——
  /// 合集整个共用一张卡片，计划却只含本来源的成员（[VideoSourceWorkPlanner]）。卡片换编号、核对
  /// 指定变没变，都要按这些文件算。
  ///
  /// 别的来源的文件绑在卡片上的都算；没绑上却有指定的（那一集被占着），归属按计划器的口径判。
  /// 所以同一个合集不论从哪个来源刮，算出来的是同一批。
  Future<Set<String>> pinScope(VideoSourceScrapeWork localWork) async {
    final VideoMetadataWorkRow? row = await _workRow(localWork);
    final Set<String> scope = <String>{
      for (final VideoBookRow member in localWork.members) member.bookUid,
      if (row != null) ..._bookUidsOf(await _boundRows(row.id)).values,
    };
    final MediaCollectionRow? collection = localWork.collection;
    if (collection == null) return scope;
    final Set<String> unbound = (await database.getVideoEpisodeBindingOverrides(
      (await _absorbedMembers(<VideoSourceScrapeWork>[
        localWork,
      ]))[0].difference(scope),
    )).keys.toSet();
    if (unbound.isEmpty) return scope;
    final Map<String, int> owners = await primaryVideoWorkCollections(database);
    return <String>{
      ...scope,
      for (final String uid in unbound)
        if (owners[uid] == collection.id) uid,
    };
  }

  /// 库里现在各集绑着谁：`(季, 集) → bookUid`。落的是另一部作品、或从没被资料源认出过
  /// （扫描建的占位，绑定只是照文件名抄的）时为空：那种绑定不算「先绑上的」。
  Future<Map<(int, int), String>> boundEpisodes(
    VideoSourceScrapeWork localWork,
    VideoMetadataWork metadata,
  ) async {
    final VideoMetadataWorkRow? row = await _workRow(localWork);
    if (row == null ||
        await _identityChange(row, metadata) != _IdentityChange.same) {
      return const <(int, int), String>{};
    }
    return _bookUidsOf(await _boundRows(row.id));
  }

  Future<Map<(int, int), VideoMetadataEpisodeRow>> _boundRows(
    int workId,
  ) async => <(int, int), VideoMetadataEpisodeRow>{
    for (final VideoMetadataSeasonEpisodes stored
        in await database.getVideoMetadataSeasonsWithEpisodes(workId))
      for (final VideoMetadataEpisodeRow row in stored.episodes)
        if (row.bookUid != null)
          (stored.season.seasonNumber, row.episodeNumber): row,
  };

  static Map<(int, int), String> _bookUidsOf(
    Map<(int, int), VideoMetadataEpisodeRow> rows,
  ) => <(int, int), String>{
    for (final MapEntry<(int, int), VideoMetadataEpisodeRow> row
        in rows.entries)
      row.key: row.value.bookUid!,
  };

  /// [row] 上现有的资料与这次要落的 [metadata] 是不是同一部。
  Future<_IdentityChange> _identityChange(
    VideoMetadataWorkRow row,
    VideoMetadataWork metadata,
  ) async {
    final List<VideoMetadataLookup> stored = await lookupsForWorkRow(row);
    if (stored.isEmpty) return _IdentityChange.unscraped;
    final Set<(String, String)> next = <(String, String)>{
      for (final VideoMetadataId id in metadata.ids) (id.type, id.value),
    };
    bool shared(VideoMetadataLookup lookup) =>
        next.contains((lookup.provider.name, lookup.externalId));
    final VideoMetadataLookup? own = stored
        .where(
          (VideoMetadataLookup lookup) => lookup.provider == metadata.provider,
        )
        .firstOrNull;
    if (own != null &&
        next.any(((String, String) id) => id.$1 == own.provider.name)) {
      return shared(own) && row.mediaType == metadata.kind.name
          ? _IdentityChange.same
          : _IdentityChange.changed;
    }
    return next.isEmpty || stored.any(shared)
        ? _IdentityChange.same
        : _IdentityChange.unknown;
  }

  /// 库里现存的卡片，供这一轮认旧绑定（[StoredVideoCard.locate]）。[entryProvider] = 逐季一个条目
  /// 的资料源（MAL / AniDB）：多季展开时，追加的每一季都记着自己的条目 id。
  Future<StoredVideoCard> storedCard(
    VideoSourceScrapeWork localWork, {
    VideoMetadataProviderKind? entryProvider,
  }) async {
    final VideoMetadataWorkRow? row = await _workRow(localWork);
    if (row == null) return const StoredVideoCard();
    final List<VideoMetadataSeasonEpisodes> seasons = await database
        .getVideoMetadataSeasonsWithEpisodes(row.id);
    final Map<int, List<VideoMetadataProviderIdentityRow>> seasonIds =
        entryProvider == null
        ? const <int, List<VideoMetadataProviderIdentityRow>>{}
        : await database.getVideoMetadataIdentitiesOfSeasons(<int>[
            for (final VideoMetadataSeasonEpisodes stored in seasons)
              if (stored.season.seasonNumber > 0) stored.season.id,
          ]);
    final Map<int, List<VideoMetadataProviderIdentityRow>> episodeIds =
        await database.getVideoMetadataIdentitiesOfEpisodes(<int>[
          for (final VideoMetadataSeasonEpisodes stored in seasons)
            for (final VideoMetadataEpisodeRow episode in stored.episodes)
              episode.id,
        ]);
    return StoredVideoCard(
      entryProvider: entryProvider,
      entries: <int, StoredSeasonEntry>{
        if (entryProvider != null)
          for (final VideoMetadataSeasonEpisodes(
                :VideoMetadataSeasonRow season,
                :List<VideoMetadataEpisodeRow> episodes,
              )
              in seasons)
            if (season.seasonNumber > 0)
              season.seasonNumber: (
                id: seasonIds[season.id]
                    ?.where(
                      (VideoMetadataProviderIdentityRow value) =>
                          value.provider == entryProvider.name,
                    )
                    .firstOrNull
                    ?.externalId,
                episodes: season.episodeCount ?? episodes.length,
              ),
      },
      episodeIds: <(int, int), Set<(String, String)>>{
        for (final VideoMetadataSeasonEpisodes stored in seasons)
          for (final VideoMetadataEpisodeRow episode in stored.episodes)
            if (episodeIds[episode.id]
                case final List<VideoMetadataProviderIdentityRow> ids)
              (
                stored.season.seasonNumber,
                episode.episodeNumber,
              ): <(String, String)>{
                for (final VideoMetadataProviderIdentityRow id in ids)
                  (id.provider, id.externalId),
              },
      },
      titles: <(int, int), String>{
        for (final VideoMetadataSeasonEpisodes stored in seasons)
          for (final VideoMetadataEpisodeRow episode in stored.episodes)
            (stored.season.seasonNumber, episode.episodeNumber):
                episode.title ?? '',
      },
    );
  }

  /// [row] 这部已落库作品的全部可联网身份（主身份在前；[primaryOnly] 只要主身份）。
  /// 本地 / 媒体服务器 / fanart 身份不算（没有可再拉的源）。「横幅…」面板按它找
  /// TMDB 身份去列全部背景图。
  Future<List<VideoMetadataLookup>> lookupsForWorkRow(
    VideoMetadataWorkRow row, {
    bool primaryOnly = false,
  }) async {
    final VideoMetadataMediaKind? kind = VideoMetadataMediaKind.values
        .asNameMap()[row.mediaType];
    if (kind == null) return const <VideoMetadataLookup>[];
    final List<VideoMetadataProviderIdentityRow> identities = await database
        .getVideoMetadataProviderIdentities(workId: row.id);
    final List<VideoMetadataProviderIdentityRow> ordered =
        <VideoMetadataProviderIdentityRow>[
          ...identities.where(
            (VideoMetadataProviderIdentityRow value) => value.isPrimary,
          ),
          if (!primaryOnly)
            ...identities.where(
              (VideoMetadataProviderIdentityRow value) => !value.isPrimary,
            ),
        ];
    final List<VideoMetadataLookup> result = <VideoMetadataLookup>[];
    for (final VideoMetadataProviderIdentityRow identity in ordered) {
      final VideoMetadataProviderKind? provider = VideoMetadataProviderKind
          .values
          .asNameMap()[identity.provider];
      if (provider == null ||
          provider == VideoMetadataProviderKind.local ||
          provider == VideoMetadataProviderKind.mediaserver ||
          provider == VideoMetadataProviderKind.fanart) {
        continue;
      }
      result.add(
        VideoMetadataLookup(
          provider: provider,
          externalId: identity.externalId,
          mediaKind: kind,
          episodeGroupId: provider == VideoMetadataProviderKind.tmdb
              ? row.episodeGroupId
              : null,
        ),
      );
    }
    return result;
  }

  Future<VideoMetadataLookup?> confirmedLookup(
    VideoSourceScrapeWork localWork,
  ) async {
    final VideoMetadataWorkRow? row = localWork.collection == null
        ? await database.getVideoMetadataWorkByBook(
            localWork.members.single.bookUid,
          )
        : await database.getVideoMetadataWorkByCollection(
            localWork.collection!.id,
          );
    return row == null
        ? null
        : videoMetadataLookupOf(
            row,
            await database.getVideoMetadataProviderIdentities(workId: row.id),
          );
  }

  /// [confirmedLookup] 里还能拿去重刮的：主身份属于停用的资料源（Douban / AniList，早年刮的）时为
  /// null。那种作品有资料、却没有源可请求。
  Future<VideoMetadataLookup?> reusableLookup(
    VideoSourceScrapeWork localWork,
  ) async {
    final VideoMetadataLookup? lookup = await confirmedLookup(localWork);
    return lookup != null &&
            kSelectableVideoMetadataProviders.contains(lookup.provider)
        ? lookup
        : null;
  }

  /// [bookUids] 按现在的季号重新落到 [localWork] 这张卡片已有的分集上；卡片上没有那一集的解开
  /// 绑定。资料和别的文件的绑定都不动，逐文件指定过的、那一集已经有别的文件的也不动。
  ///
  /// 给没有源可重刮的作品用（[reusableLookup] 为 null 而作品有资料）：重建占位会把资料换成空壳。
  Future<void> rebindMovedBooks(
    VideoSourceScrapeWork localWork,
    Set<String> bookUids,
  ) => database.transaction(() async {
    final VideoMetadataWorkRow? work = await _workRow(localWork);
    if (work == null) return;
    final Map<String, (int, int)> pins = await database.settleVideoEpisodePins(
      bookUids,
    );
    final List<VideoBookRow> moving = <VideoBookRow>[
      for (final VideoBookRow member in localWork.members)
        if (bookUids.contains(member.bookUid) &&
            !pins.containsKey(member.bookUid))
          member,
    ];
    final Set<String> movingUids = <String>{
      for (final VideoBookRow book in moving) book.bookUid,
    };
    final Map<(int, int), VideoMetadataEpisodeRow> card =
        <(int, int), VideoMetadataEpisodeRow>{
          for (final VideoMetadataSeasonEpisodes stored
              in await database.getVideoMetadataSeasonsWithEpisodes(work.id))
            for (final VideoMetadataEpisodeRow row in stored.episodes)
              (stored.season.seasonNumber, row.episodeNumber): row,
        };
    final Map<(int, int), VideoBookRow> placed = localEpisodeBooks(
      moving,
      const <String, (int, int)>{},
      const <String, Map<(int, int), AnidbEpisodeXref>>{},
      directorySeasons: await AssignedDirectorySeasons.load(database),
      incumbents: <(int, int), String>{
        for (final MapEntry<(int, int), VideoMetadataEpisodeRow> slot
            in card.entries)
          slot.key: ?slot.value.bookUid,
      },
    );
    await database.unbindVideoMetadataEpisodes(
      movingUids,
      keepEpisodeIds: <int>{
        for (final MapEntry<(int, int), VideoBookRow> slot in placed.entries)
          if (card[slot.key] case final VideoMetadataEpisodeRow row
              when row.bookUid == slot.value.bookUid)
            row.id,
      },
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    await database.upsertVideoMetadataEpisodes(<VideoMetadataEpisodesCompanion>[
      for (final MapEntry<(int, int), VideoBookRow> slot in placed.entries)
        if (card[slot.key] case final VideoMetadataEpisodeRow row
            when row.bookUid != slot.value.bookUid &&
                (row.bookUid == null || movingUids.contains(row.bookUid)))
          VideoMetadataEpisodesCompanion.insert(
            seasonId: row.seasonId,
            episodeNumber: row.episodeNumber,
            bookUid: Value<String?>(slot.value.bookUid),
            // AniDB 集身份跟着文件走，换了文件就作废。
            anidbEpisodeId: const Value<int?>(null),
            anidbEpisodeNumber: const Value<String?>(null),
            anidbMatchRating: const Value<String?>(null),
            updatedAt: now,
          ),
    ]);
  });

  /// [episodeOverrides]：成员 `bookUid` → 本地 (季, 集)。多季合集 / 绝对集号
  /// 重定向后由协调器给出，覆盖单纯按文件名解析的键；没有条目的成员照旧解析。
  ///
  /// [additionalEpisodeBindings]：一文件多集的额外绑定（见
  /// [AnidbAdditionalEpisodeBindings]）；同一文件因此出现在多条分集行上，
  /// v110 起 `book_uid` 不再唯一。
  ///
  /// [preserveExistingLegacyProjection]：只补写还不存在的旧投影行
  /// （`collection_scrape_meta` / `video_scrape_meta`），已有的一行不动。本地索引给
  /// 没有 NFO 的作品建占位作品时传 true：占位只有文件名推出的标题、没有任何外部
  /// 身份，而库里已有的旧刮削行带着在线来源的身份（`source` / `subjectId`，Bangumi
  /// 追番映射靠它）、简介与分集资料——占位覆盖上去就是把用户的刮削资料换成空壳
  /// （BUG-5418 审查）。
  ///
  /// [updatedAt]：作品行的 `updated_at`，缺省本机此刻。互联落地传 host 的戳（与资料同
  /// 一个事务）：写本机 now 会让两台互为 host 的设备无限乒乓、也让 host 下一次更新被误判
  /// 为旧（审查 #3）。有季没写（[PersistedVideoMetadata.skippedSeasons]）时这份资料没落完，保留
  /// 原来的戳：撤掉或改了指定之后，同一份资料还能再落一次。
  ///
  /// [pinPlacements]：调用方按哪些用户指定算的、各自落在新卡片的哪一集（要包含 [pinScope] 里
  /// 全部有指定的文件，不只是 [localWork] 的成员）。事务里先核对库里的指定还是这些，变了就抛 [VideoEpisodePinsChanged]、什么都不写。
  /// null = 调用方没有考虑过指定，由这里读出来按内容换算。两种情况下指定都压过别的绑定，卡片
  /// 换了编号的，指定行在同一个事务里改写成新编号，所以指定始终说的是现在这张卡片。
  ///
  /// [verifiedBooks]、[additionalEpisodeBindings] 里别的来源的文件与成员一样参与绑定。
  /// [displacedBooks] = 别的来源的文件里，核对过的那一集确定已经不在卡片上的：旧号码上现在是别的
  /// 内容，不能再绑着。只解绑：不照文件名替它另找一集，那会顶掉别人。
  ///
  /// [directorySeasons]：调用方按哪些目录指定算的。成员里有哪个文件的目录指定在这之后变了，
  /// 同样抛 [VideoEpisodePinsChanged]。null = 调用方没有考虑过，用事务里现读的。
  ///
  /// 整部作品一个事务、按表成批写：语句数与季数、集数、演职员数无关。
  Future<PersistedVideoMetadata> apply(
    VideoSourceScrapeWork localWork,
    VideoMetadataWork metadata, {
    bool preserveExistingLegacyProjection = false,
    bool seasonEpisodesAuthoritative = true,
    Map<String, (int, int)> episodeOverrides = const <String, (int, int)>{},
    Map<String, AnidbEpisodeXref> anidbEpisodeXrefs =
        const <String, AnidbEpisodeXref>{},
    AnidbAdditionalEpisodeBindings additionalEpisodeBindings =
        const <String, Map<(int, int), AnidbEpisodeXref>>{},
    Map<String, VideoEpisodePinPlacement>? pinPlacements,
    AssignedDirectorySeasons? directorySeasons,
    Set<String> verifiedBooks = const <String>{},
    Set<String> tentativeBooks = const <String>{},
    Set<String> staleBooks = const <String>{},
    Set<String> displacedBooks = const <String>{},
    Set<VideoBindingSlot> replacedBindings = const <VideoBindingSlot>{},
    int? updatedAt,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    late int workId;
    final Map<int, int> seasonIds = <int, int>{};
    final Map<(int, int), int> episodeIds = <(int, int), int>{};
    final Map<String, VideoMetadataEpisode> episodesByBookUid =
        <String, VideoMetadataEpisode>{};
    Set<int> skippedSeasons = const <int>{};
    // 指定的那一集不在资料里：删多余季集时留下它。
    Set<(int, int)> keptSlots = const <(int, int)>{};

    await database.transaction(() async {
      final Map<String, (int, int)> pins = await database
          .settleVideoEpisodePins(await pinScope(localWork));
      if (pinPlacements != null &&
          (pins.length != pinPlacements.length ||
              pins.entries.any(
                (MapEntry<String, (int, int)> pin) =>
                    pinPlacements[pin.key]?.pin != pin.value,
              ))) {
        throw const VideoEpisodePinsChanged();
      }
      final AssignedDirectorySeasons assignedSeasons =
          await AssignedDirectorySeasons.load(database);
      if (directorySeasons != null &&
          localWork.members.any(
            (VideoBookRow member) =>
                directorySeasons.seasonOf(member.videoPath) !=
                assignedSeasons.seasonOf(member.videoPath),
          )) {
        throw const VideoEpisodePinsChanged();
      }
      final Map<String, VideoEpisodePinPlacement> placements;
      if (pinPlacements != null) {
        placements = pinPlacements;
      } else {
        final (
          placements: Map<String, VideoEpisodePinPlacement> placed,
          :Set<int> unclear,
          :Set<(int, int)> kept,
        ) = await _placePins(
          localWork,
          metadata,
          pins,
        );
        placements = placed;
        skippedSeasons = unclear;
        keptSlots = kept;
        if (unclear.isNotEmpty) {
          metadata = metadata.copyWith(
            seasons: <VideoMetadataSeason>[
              for (final VideoMetadataSeason season in metadata.seasons)
                if (!unclear.contains(season.seasonNumber)) season,
            ],
          );
          await recordSkippedSeasons(metadata.title, unclear);
        }
      }
      final Map<String, (int, int)> episodeKeys = <String, (int, int)>{
        ...episodeOverrides,
        for (final MapEntry<String, VideoEpisodePinPlacement> entry
            in placements.entries)
          entry.key: entry.value.at,
      };
      final Set<String> pinnedBooks = placements.keys.toSet();
      final Set<String> memberUids = <String>{
        for (final VideoBookRow member in localWork.members) member.bookUid,
      };
      final Set<String> otherUids = <String>{
        ...pinnedBooks,
        ...verifiedBooks,
        ...additionalEpisodeBindings.keys,
      }.difference(memberUids);
      // 位置由这一轮定下来的全部文件：本来源的成员，加上别的来源里绑定不许丢的。
      final List<VideoBookRow> placedBooks = <VideoBookRow>[
        ...localWork.members,
        if (otherUids.isNotEmpty)
          ...(await database.videoBooksByUids(otherUids)).values.toList()..sort(
            (VideoBookRow a, VideoBookRow b) => a.bookUid.compareTo(b.bookUid),
          ),
      ];
      // v99 字段锁：先读旧行，被锁字段一律保留旧值。必须在
      // 清成员作品行之前读——那一步只删「归进合集作品的成员自己拥有的作品行」，但把读
      // 放在最前面才不用去推理它到底删了谁。
      VideoMetadataWorkRow? existingWork = localWork.collection == null
          ? await database.getVideoMetadataWorkByBook(
              localWork.members.single.bookUid,
            )
          : await database.getVideoMetadataWorkByCollection(
              localWork.collection!.id,
            );
      // BUG-5110：单集作品长成合集（下到第二集）后第一次按合集刮——合集还没有
      // 自己的行、成员上恰好挂着一条作品行时，把那一行升格成合集行（改归属，
      // 不删），用户手填的值、字段锁、锁住的图 / 词条随行保留；下面的整组替换
      // 按「同一作品重刮」的语义作用在这条行上。
      final Set<String> absorbed = localWork.collection == null
          ? const <String>{}
          : (await _absorbedMembers(<VideoSourceScrapeWork>[localWork]))[0];
      if (existingWork == null) {
        if (localWork.collection case final MediaCollectionRow collection) {
          existingWork = await _promoteSoleMemberWork(collection.id, absorbed);
        }
      }
      final _IdentityChange identityChange = existingWork == null
          ? _IdentityChange.unscraped
          : await _identityChange(existingWork, metadata);
      final Set<VideoMetadataLockableField> locked = parseLockedFields(
        existingWork?.lockedFields,
      );
      bool isLocked(VideoMetadataLockableField field) =>
          existingWork != null && locked.contains(field);

      if (absorbed.isNotEmpty) {
        await database.deleteVideoMetadataWorksOfBooks(absorbed);
        // 成员自己那部作品（散装电影）刮来的系列关系随作品一起作废（v162 单视频起点）。
        await database.deleteVideoBookRelations(absorbed);
      }
      workId = await database.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          collectionId: Value<int?>(localWork.collection?.id),
          bookUid: Value<String?>(
            localWork.collection == null
                ? localWork.members.single.bookUid
                : null,
          ),
          mediaType: metadata.kind.name,
          title: isLocked(VideoMetadataLockableField.title)
              ? existingWork!.title
              : metadata.title,
          originalTitle: Value<String?>(
            isLocked(VideoMetadataLockableField.originalTitle)
                ? existingWork!.originalTitle
                : metadata.originalTitle,
          ),
          overview: Value<String?>(
            isLocked(VideoMetadataLockableField.overview)
                ? existingWork!.overview
                : metadata.plot,
          ),
          tagline: Value<String?>(
            isLocked(VideoMetadataLockableField.tagline)
                ? existingWork!.tagline
                : metadata.tagline,
          ),
          premiereDate: Value<String?>(metadata.premiered),
          endDate: Value<String?>(metadata.endDate),
          year: Value<int?>(
            isLocked(VideoMetadataLockableField.year)
                ? existingWork!.year
                : metadata.year,
          ),
          rating: Value<double?>(
            isLocked(VideoMetadataLockableField.rating)
                ? existingWork!.rating
                : metadata.rating,
          ),
          ratingCount: Value<int?>(metadata.ratingVotes),
          runtimeMinutes: Value<int?>(metadata.runtimeMinutes),
          contentRating: Value<String?>(metadata.contentRating),
          status: Value<String?>(metadata.status),
          originalLanguage: Value<String?>(metadata.originalLanguage),
          homepage: Value<String?>(metadata.homepage),
          episodeGroupId: Value<String?>(
            isLocked(VideoMetadataLockableField.episodeGroup)
                ? existingWork!.episodeGroupId
                : metadata.episodeGroupId,
          ),
          updatedAt: switch (updatedAt) {
            null => now,
            final int stamp when skippedSeasons.isEmpty => stamp,
            final int stamp => existingWork?.updatedAt ?? stamp - 1,
          },
        ),
      );

      final _RowOwner workOwner = _RowOwner.work(workId);
      // 作品自己的身份先落：原始快照行引用它，系列关系按它找。
      await _writeIdentities(
        <_RowOwner, List<VideoMetadataId>>{workOwner: metadata.ids},
        primaryProvider: metadata.provider,
        now: now,
      );
      await _replaceRawSnapshot(workId, metadata, now);
      // 系列关系（续作 / 前传 / 外传…）：起点是作品的归属——合集，或挂在单个
      // 视频上的作品（散装电影，v162）。只用本次响应里本来就有的关系（TMDB 电影
      // 的合集成员由 provider 在刮削时随详情附上）；载荷没带关系信息（AniDB 只有
      // 目录、TMDB 剧集、合集请求失败）时不动已有行。
      final MediaCollectionRow? ownerCollection = localWork.collection;
      final VideoRelationOwner relationOwner = ownerCollection != null
          ? VideoRelationOwner.collection(ownerCollection.id)
          : VideoRelationOwner.video(localWork.members.single.bookUid);
      final List<VideoRelatedWork>? related = relatedWorksFromRawPayload(
        metadata.provider.name,
        metadata.rawPayload,
      );
      if (related != null) {
        await syncScrapedCollectionRelations(
          database,
          owner: relationOwner,
          source: metadata.provider.name,
          related: related,
        );
      }
      // 别处指向本作品外部 id 的纯刮削行升级成已绑定。
      await bindCollectionRelationsToWork(
        database,
        owner: relationOwner,
        identities: <(String, String)>[
          for (final VideoMetadataId id in _uniqueIds(metadata.ids))
            if (canBindRelationIdentity(
              provider: id.type.trim().toLowerCase(),
              mediaType: metadata.kind.name,
            ))
              (id.type.trim().toLowerCase(), id.value),
        ],
      );
      // 锁住的整组词（genres / studios）保留旧集合；其余种类照常整体替换。
      final Map<String, List<String>> lockedTerms =
          isLocked(VideoMetadataLockableField.genres) ||
              isLocked(VideoMetadataLockableField.studios)
          ? await _termsByKind(workId)
          : const <String, List<String>>{};
      await _replaceTerms(
        workId,
        countries: metadata.countries,
        keywords: metadata.keywords,
        genres: isLocked(VideoMetadataLockableField.genres)
            ? (lockedTerms['genre'] ?? const <String>[])
            : metadata.genres,
        studios: isLocked(VideoMetadataLockableField.studios)
            ? (lockedTerms['studio'] ?? const <String>[])
            : metadata.studios,
      );
      // 来源本轮人物表残缺（MAL characters / staff 端点抖动）而库里已有上一轮
      // 的表：只补不覆盖，否则一次 504 就把整张声优表清空（BUG-2612）。
      final bool keepExistingCredits =
          hasIncompleteMalCredits(metadata) &&
          (await database.getVideoMetadataCredits(workId: workId)).isNotEmpty;
      if (keepExistingCredits) {
        await _writeCredits(
          <_RowOwner, List<VideoMetadataCredit>>{workOwner: metadata.credits},
          now: now,
          keepExisting: true,
        );
      }
      // 作品 / 各季 / 各集要整组替换的从属行：先收齐，季与集的行 id 都有了再按表各写
      // 一次。
      final Map<_RowOwner, List<VideoMetadataId>> ownedIds =
          <_RowOwner, List<VideoMetadataId>>{};
      final Map<_RowOwner, List<VideoMetadataCredit>> ownedCredits =
          <_RowOwner, List<VideoMetadataCredit>>{
            if (!keepExistingCredits) workOwner: metadata.credits,
          };
      final Map<_RowOwner, List<VideoMetadataImage>> ownedImages =
          <_RowOwner, List<VideoMetadataImage>>{workOwner: metadata.images};
      await database.replaceOnlineVideoMetadataExtras(
        workId,
        <VideoMetadataExtrasCompanion>[
          for (final VideoMetadataExtra extra in metadata.extras)
            if (extra.remoteUrl != null)
              VideoMetadataExtrasCompanion.insert(
                extraKey: _extraKey(extra),
                workId: workId,
                kind: _extraKind(extra.kind),
                sourceKind: 'online',
                title: extra.title,
                provider: Value<String?>(extra.provider?.name),
                providerVideoId: Value<String?>(extra.providerVideoId),
                site: Value<String?>(extra.site),
                remoteUrl: Value<String?>(extra.remoteUrl),
                thumbnailUrl: Value<String?>(extra.thumbnailUrl),
                durationMs: Value<int?>(extra.durationMs),
                official: Value<bool>(extra.official),
                language: Value<String?>(extra.language),
                publishedAt: Value<String?>(extra.publishedAt),
                sortOrder: Value<int>(extra.order),
                updatedAt: now,
              ),
        ],
      );

      final Map<int, VideoMetadataSeasonRow> existingSeasons =
          <int, VideoMetadataSeasonRow>{
            for (final VideoMetadataSeasonRow row
                in await database.getVideoMetadataSeasons(workId))
              row.seasonNumber: row,
          };
      final List<VideoMetadataSeasonsCompanion> seasonRows =
          <VideoMetadataSeasonsCompanion>[
            for (final VideoMetadataSeason season in metadata.seasons)
              VideoMetadataSeasonsCompanion.insert(
                workId: workId,
                seasonNumber: season.seasonNumber,
                title: Value<String?>(season.title),
                overview: Value<String?>(
                  season.plot ??
                      (!seasonEpisodesAuthoritative
                          ? existingSeasons[season.seasonNumber]?.overview
                          : null),
                ),
                premiereDate: Value<String?>(
                  season.airDate ??
                      (!seasonEpisodesAuthoritative
                          ? existingSeasons[season.seasonNumber]?.premiereDate
                          : null),
                ),
                year: Value<int?>(
                  season.year ??
                      (!seasonEpisodesAuthoritative
                          ? existingSeasons[season.seasonNumber]?.year
                          : null),
                ),
                episodeCount: Value<int?>(
                  season.episodeCount ??
                      (!seasonEpisodesAuthoritative
                          ? existingSeasons[season.seasonNumber]?.episodeCount
                          : null),
                ),
                rating: Value<double?>(
                  season.rating ??
                      (!seasonEpisodesAuthoritative
                          ? existingSeasons[season.seasonNumber]?.rating
                          : null),
                ),
                updatedAt: now,
              ),
          ];
      await database.replaceVideoMetadataSeasons(
        workId,
        seasonRows,
        prune: seasonEpisodesAuthoritative,
        keepSeasons: <int>{
          ...skippedSeasons,
          for (final (int season, _) in keptSlots) season,
        },
      );
      for (final VideoMetadataSeasonRow row
          in await database.getVideoMetadataSeasons(workId)) {
        seasonIds[row.seasonNumber] = row.id;
      }

      // 换了作品：各季各集上旧作品的条目 id 全部作废，不管这一轮资料取没取全；拿到新 id 的
      // 在下面写回来。留着的话，以后会拿旧作品的续作条目来判断新作品的季。
      if (identityChange == _IdentityChange.changed) {
        for (final VideoMetadataSeasonEpisodes stored
            in await database.getVideoMetadataSeasonsWithEpisodes(workId)) {
          ownedIds[_RowOwner.season(stored.season.id)] =
              const <VideoMetadataId>[];
          for (final VideoMetadataEpisodeRow row in stored.episodes) {
            ownedIds[_RowOwner.episode(row.id)] = const <VideoMetadataId>[];
          }
        }
      } else if (identityChange == _IdentityChange.unknown) {
        // 说不清是不是同一部：只清这个资料源以前留在各季上的条目 id，别的源的还是那一季的。
        final Map<int, List<VideoMetadataProviderIdentityRow>> stored =
            await database.getVideoMetadataIdentitiesOfSeasons(
              seasonIds.values,
            );
        for (final MapEntry<int, int>(key: int season, value: int seasonId)
            in seasonIds.entries) {
          if (skippedSeasons.contains(season)) continue;
          ownedIds[_RowOwner.season(seasonId)] = <VideoMetadataId>[
            for (final VideoMetadataProviderIdentityRow id
                in stored[seasonId] ??
                    const <VideoMetadataProviderIdentityRow>[])
              if (id.provider != metadata.provider.name)
                VideoMetadataId(type: id.provider, value: id.externalId),
          ];
        }
      }

      // 这一轮动手之前各集绑着谁：抢同一集时原来那个不让位，没换文件的保留 AniDB 身份与
      // 评级。都要在下面解绑之前读。别的作品、占位行上的绑定不作数。
      final Map<(int, int), VideoMetadataEpisodeRow> boundBefore =
          identityChange == _IdentityChange.same
          ? await _boundRows(workId)
          : const <(int, int), VideoMetadataEpisodeRow>{};
      final Map<(int, int), VideoMetadataEpisodeRow> storedBindings =
          switch (identityChange) {
            _IdentityChange.same => boundBefore,
            _IdentityChange.unknown => await _boundRows(workId),
            _ => const <(int, int), VideoMetadataEpisodeRow>{},
          };
      // 绑在没写的那几季上的文件原样留着，不再另找一集；指定到别处的跟着指定走。
      final Set<String> settledBooks = <String>{
        for (final MapEntry<(int, int), VideoMetadataEpisodeRow> row
            in storedBindings.entries)
          if (skippedSeasons.contains(row.key.$1))
            if (placements[row.value.bookUid]?.at case final (int, int) at
                when !skippedSeasons.contains(at.$1))
              ...const <String>[]
            else
              row.value.bookUid!,
      };
      final Map<(int, int), VideoBookRow> localEpisodeBooks =
          VideoMetadataDatabaseStore.localEpisodeBooks(
            placedBooks,
            episodeKeys,
            additionalEpisodeBindings,
            directorySeasons: assignedSeasons,
            userVerifiedBooks: pinnedBooks,
            verifiedBooks: verifiedBooks,
            tentativeBooks: tentativeBooks,
            unplacedBooks: <String>{...displacedBooks, ...settledBooks},
            incumbents: _bookUidsOf(boundBefore),
          );
      await _unbindMovedBooks(
        placedBooks.where(
          (VideoBookRow book) => !settledBooks.contains(book.bookUid),
        ),
        displacedBooks: displacedBooks,
        storedBindings: storedBindings,
        localEpisodeBooks: localEpisodeBooks,
        episodeOverrides: episodeKeys,
        directorySeasons: assignedSeasons,
        staleBooks: staleBooks,
        metadata: metadata,
        seasonEpisodesAuthoritative: seasonEpisodesAuthoritative,
      );
      // 解绑之后再读：保留旧绑定的判断要看解绑后的行。
      final Map<int, Map<int, VideoMetadataEpisodeRow>> storedEpisodes =
          await _episodesBySeasonAndNumber(workId);
      final Map<int, List<VideoMetadataEpisodesCompanion>> episodeWrites =
          <int, List<VideoMetadataEpisodesCompanion>>{};
      for (final VideoMetadataSeason season in metadata.seasons) {
        final int? seasonId = seasonIds[season.seasonNumber];
        if (seasonId == null) continue;
        final _RowOwner seasonOwner = _RowOwner.season(seasonId);
        if (seasonEpisodesAuthoritative || season.ids.isNotEmpty) {
          ownedIds[seasonOwner] = season.ids;
        }
        if (seasonEpisodesAuthoritative || season.images.isNotEmpty) {
          ownedImages[seasonOwner] = season.images;
        }
        final Map<int, VideoMetadataEpisodeRow> existingEpisodes =
            storedEpisodes[seasonId] ?? const <int, VideoMetadataEpisodeRow>{};
        final List<VideoMetadataEpisodesCompanion>
        episodeRows = <VideoMetadataEpisodesCompanion>[
          for (final VideoMetadataEpisode episode in season.episodes)
            () {
              final String? bookUid =
                  localEpisodeBooks[(
                        episode.seasonNumber,
                        episode.episodeNumber,
                      )]
                      ?.bookUid ??
                  existingEpisodes[episode.episodeNumber]?.bookUid;
              // AniDB 集身份跟着绑定的文件走：这一轮有身份就写，没有身份但书还
              // 是原来那本就保留旧值，换了书 / 解绑就清掉。一文件多集时，额外
              // 绑定的那一集用它自己的 AniDB 身份，不是主集的。
              final AnidbEpisodeXref? xref = bookUid == null
                  ? null
                  : additionalEpisodeBindings[bookUid]?[(
                          episode.seasonNumber,
                          episode.episodeNumber,
                        )] ??
                        anidbEpisodeXrefs[bookUid];
              final (int, int) slot = (
                episode.seasonNumber,
                episode.episodeNumber,
              );
              // 没有新评级不等于降级：还是那一集（没算哈希，或 AniDB 集 id 相同）就沿用；
              // 文件换过内容、集 id 变了的不沿用。
              // 指定的换了编号，比的是它原来那一行。
              final (int, int) heldAt = switch (placements[bookUid]) {
                (:final (int, int) pin, :final (int, int) at) when at == slot =>
                  pin,
                _ => slot,
              };
              final VideoMetadataEpisodeRow? before = boundBefore[heldAt];
              final VideoMetadataEpisodeRow? kept =
                  before != null &&
                      before.bookUid == bookUid &&
                      (xref == null
                          ? !replacedBindings.contains((
                              bookUid: before.bookUid!,
                              season: heldAt.$1,
                              episode: heldAt.$2,
                            ))
                          : before.anidbEpisodeId == xref.episodeId)
                  ? before
                  : null;
              // 用户指定的绑定不论有没有 AniDB 身份都标出来，而且只标指定的那一集；指定撤掉
              // 之后不再留着，那一行从此只是照资料绑的。这一轮没有重新绑（别的来源的文件），只是
              // 沿用旧绑定的，「指定撤掉了」的标记也沿用：它的位置还没有重新判过。
              final VideoMetadataEpisodeRow? carried =
                  localEpisodeBooks[slot] == null
                  ? existingEpisodes[episode.episodeNumber]
                  : null;
              final bool pinnedHere =
                  placements[bookUid]?.at == slot &&
                  localEpisodeBooks[slot]?.bookUid == bookUid;
              final String? rating = pinnedHere
                  ? kUserVerifiedMatchRating
                  : carried?.anidbMatchRating == kReleasedVideoMatchRating
                  ? kReleasedVideoMatchRating
                  : <String?>[xref?.matchRating, kept?.anidbMatchRating]
                        .where(
                          (String? value) =>
                              value != null &&
                              value != kUserVerifiedMatchRating &&
                              value != kReleasedVideoMatchRating,
                        )
                        .firstOrNull;
              return VideoMetadataEpisodesCompanion.insert(
                seasonId: seasonId,
                bookUid: Value<String?>(bookUid),
                anidbEpisodeId: Value<int?>(
                  xref?.episodeId ?? kept?.anidbEpisodeId,
                ),
                anidbEpisodeNumber: Value<String?>(
                  xref?.episodeNumber ?? kept?.anidbEpisodeNumber,
                ),
                anidbMatchRating: Value<String?>(rating),
                episodeNumber: episode.episodeNumber,
                absoluteNumber: Value<int?>(
                  episode.absoluteNumber ??
                      (!seasonEpisodesAuthoritative
                          ? existingEpisodes[episode.episodeNumber]
                                ?.absoluteNumber
                          : null),
                ),
                title: Value<String?>(episode.title),
                overview: Value<String?>(
                  episode.plot ??
                      (!seasonEpisodesAuthoritative
                          ? existingEpisodes[episode.episodeNumber]?.overview
                          : null),
                ),
                airDate: Value<String?>(
                  episode.airDate ??
                      (!seasonEpisodesAuthoritative
                          ? existingEpisodes[episode.episodeNumber]?.airDate
                          : null),
                ),
                year: Value<int?>(
                  episode.year ??
                      (!seasonEpisodesAuthoritative
                          ? existingEpisodes[episode.episodeNumber]?.year
                          : null),
                ),
                rating: Value<double?>(
                  episode.rating ??
                      (!seasonEpisodesAuthoritative
                          ? existingEpisodes[episode.episodeNumber]?.rating
                          : null),
                ),
                ratingCount: Value<int?>(
                  episode.ratingVotes ??
                      (!seasonEpisodesAuthoritative
                          ? existingEpisodes[episode.episodeNumber]?.ratingCount
                          : null),
                ),
                runtimeMinutes: Value<int?>(
                  episode.runtimeMinutes ??
                      (!seasonEpisodesAuthoritative
                          ? existingEpisodes[episode.episodeNumber]
                                ?.runtimeMinutes
                          : null),
                ),
                updatedAt: now,
              );
            }(),
        ];
        // 同一季号可能来两条（AniDB 续季带特典时不重映射季号，与多季扩展补进来的那一季
        // 撞号）：整季替换时后一条说了算，只补不删时两条的集都要落。
        if (seasonEpisodesAuthoritative) {
          episodeWrites[seasonId] = episodeRows;
        } else {
          (episodeWrites[seasonId] ??= <VideoMetadataEpisodesCompanion>[])
              .addAll(episodeRows);
        }
      }
      final Set<int> keptEpisodeIds = <int>{};
      for (final (int season, int episode) in keptSlots) {
        final int? seasonId = seasonIds[season];
        if (seasonId == null) continue;
        if (storedEpisodes[seasonId]?[episode]?.id case final int id) {
          keptEpisodeIds.add(id);
        }
        // 资料里没有这一季：季留下，季里别的集照样是多余的。
        episodeWrites[seasonId] ??= const <VideoMetadataEpisodesCompanion>[];
      }
      await database.replaceVideoMetadataEpisodesOfSeasons(
        episodeWrites,
        prune: seasonEpisodesAuthoritative,
        keepEpisodeIds: keptEpisodeIds,
      );
      await database.moveVideoEpisodePins(<String, (int, int)>{
        for (final MapEntry<String, VideoEpisodePinPlacement> entry
            in placements.entries)
          if (entry.value.at != entry.value.pin) entry.key: entry.value.at,
      });
      final Map<int, Map<int, VideoMetadataEpisodeRow>> writtenEpisodes =
          await _episodesBySeasonAndNumber(workId);
      for (final VideoMetadataSeason season in metadata.seasons) {
        final int? seasonId = seasonIds[season.seasonNumber];
        if (seasonId == null) continue;
        final Map<int, VideoMetadataEpisodeRow> written =
            writtenEpisodes[seasonId] ?? const <int, VideoMetadataEpisodeRow>{};
        for (final VideoMetadataEpisodeRow row in written.values) {
          episodeIds[(season.seasonNumber, row.episodeNumber)] = row.id;
        }
        for (final VideoMetadataEpisode episode in season.episodes) {
          final int? episodeId = written[episode.episodeNumber]?.id;
          if (episodeId == null) continue;
          final _RowOwner episodeOwner = _RowOwner.episode(episodeId);
          if (seasonEpisodesAuthoritative || episode.ids.isNotEmpty) {
            ownedIds[episodeOwner] = episode.ids;
          }
          if (seasonEpisodesAuthoritative || episode.credits.isNotEmpty) {
            ownedCredits[episodeOwner] = episode.credits;
          }
          if (seasonEpisodesAuthoritative || episode.images.isNotEmpty) {
            ownedImages[episodeOwner] = episode.images;
          }
          final VideoBookRow? book =
              localEpisodeBooks[(episode.seasonNumber, episode.episodeNumber)];
          // 旧投影 / 改书名只跟主集：一文件多集的额外绑定不进 bookUid → 集表。
          if (book != null &&
              additionalEpisodeBindings[book.bookUid]?.containsKey((
                    episode.seasonNumber,
                    episode.episodeNumber,
                  )) !=
                  true) {
            episodesByBookUid[book.bookUid] = episode;
          }
        }
      }
      await _writeIdentities(
        ownedIds,
        primaryProvider: metadata.provider,
        now: now,
      );
      await _writeCredits(ownedCredits, now: now);
      await _writeImages(
        ownedImages,
        now: now,
        lockedWorkKinds: <VideoMetadataImageKind>{
          if (isLocked(VideoMetadataLockableField.cover))
            VideoMetadataImageKind.cover,
          if (isLocked(VideoMetadataLockableField.backdrop))
            VideoMetadataImageKind.backdrop,
        },
      );
      await _writeLegacyProjection(
        localWork,
        metadata,
        episodesByBookUid,
        preserveExisting: preserveExistingLegacyProjection,
      );
    });

    return PersistedVideoMetadata(
      workId: workId,
      seasonIds: Map<int, int>.unmodifiable(<int, int>{
        for (final MapEntry<int, int> season in seasonIds.entries)
          if (!skippedSeasons.contains(season.key)) season.key: season.value,
      }),
      skippedSeasons: Set<int>.unmodifiable(skippedSeasons),
      episodeIds: Map<(int, int), int>.unmodifiable(episodeIds),
      episodesByBookUid: Map<String, VideoMetadataEpisode>.unmodifiable(
        episodesByBookUid,
      ),
    );
  }

  /// 调用方没有考虑过的用户指定（扫描的占位、NFO、媒体服务器、互联落地）：按内容换算到
  /// [metadata] 这张卡片上（[StoredVideoCard.recognize]）。
  ///
  /// `unclear` = 说不清指定的是不是同一集的季：不写，库里的行与绑定原样留着，不拿旧号码去碰运气。
  /// 内容从这种季挪进别的季、或从别的季挪进来的，那一季也一起不写：只写一半，同一集会在卡片上
  /// 出现两次。`kept` = 不在要写的资料里的指定，库里那一行不能当成多余的删掉。
  Future<
    ({
      Map<String, VideoEpisodePinPlacement> placements,
      Set<int> unclear,
      Set<(int, int)> kept,
    })
  >
  _placePins(
    VideoSourceScrapeWork localWork,
    VideoMetadataWork metadata,
    Map<String, (int, int)> pins,
  ) async {
    if (pins.isEmpty) {
      return (
        placements: const <String, VideoEpisodePinPlacement>{},
        unclear: const <int>{},
        kept: const <(int, int)>{},
      );
    }
    final VideoMetadataWorkRow? row = await _workRow(localWork);
    // 换了作品、或从没被资料源认出过（占位行照文件名抄的）的，库里的行说明不了内容。
    final StoredVideoCard card = switch (row == null
        ? _IdentityChange.unscraped
        : await _identityChange(row, metadata)) {
      _IdentityChange.unscraped ||
      _IdentityChange.changed => const StoredVideoCard(),
      _IdentityChange.same || _IdentityChange.unknown => await storedCard(
        localWork,
        entryProvider: metadata.provider == VideoMetadataProviderKind.tmdb
            ? null
            : metadata.provider,
      ),
    };
    final Map<String, StoredSlotLocation> located =
        <String, StoredSlotLocation>{
          for (final MapEntry<String, (int, int)> pin in pins.entries)
            pin.key: card.recognize(pin.value, metadata),
        };
    final Set<int> unclear = <int>{
      for (final MapEntry<String, StoredSlotLocation> at in located.entries)
        if (at.value.conflict) pins[at.key]!.$1,
    };
    if (unclear.isNotEmpty) {
      final Map<(int, int), (int, int)> moves = card.placesIn(metadata);
      bool grew = true;
      while (grew) {
        grew = false;
        moves.forEach(((int, int) from, (int, int) to) {
          if (unclear.contains(from.$1) != unclear.contains(to.$1)) {
            unclear.addAll(<int>[from.$1, to.$1]);
            grew = true;
          }
        });
      }
    }
    bool written((int, int)? key) => key != null && !unclear.contains(key.$1);
    return (
      placements: <String, VideoEpisodePinPlacement>{
        for (final MapEntry<String, (int, int)> pin in pins.entries)
          if (located[pin.key]!.key case final (int, int) key when written(key))
            pin.key: (pin: pin.value, at: key)
          else if (card.titles.containsKey(pin.value))
            pin.key: (pin: pin.value, at: pin.value),
      },
      unclear: unclear,
      kept: <(int, int)>{
        for (final MapEntry<String, (int, int)> pin in pins.entries)
          if (card.titles.containsKey(pin.value) &&
              !unclear.contains(pin.value.$1) &&
              !written(located[pin.key]!.key))
            pin.value,
      },
    );
  }

  /// 直接落 [metadata]（不给 `pinPlacements` 的 [apply]）时会有哪几季因为手动指定认不出来而不写。
  /// 落一半不如不落的调用方（NFO：文件还在，之后随时能再读）先问这个。
  Future<Set<int>> unclearSeasons(
    VideoSourceScrapeWork localWork,
    VideoMetadataWork metadata,
  ) => database.transaction(
    () async => (await _placePins(
      localWork,
      metadata,
      await database.settleVideoEpisodePins(await pinScope(localWork)),
    )).unclear,
  );

  /// 告诉用户 [workTitle] 的 [seasons] 这几季没有更新、怎样才会更新。
  Future<void> recordSkippedSeasons(String workTitle, Set<int> seasons) =>
      database.recordVideoEpisodePinNotices(<VideoEpisodePinNotice>[
        (
          work: workTitle,
          message:
              '第 ${(seasons.toList()..sort()).join('、')} 季没有更新：里面有手动指定过季集的文件，'
              '而新资料里同号的那一集对不上。请先清除指定，等它更新后再重新指定；或者刮削一次。',
          path: null,
        ),
      ]);

  /// 作品 [workId] 的已存分集：season_id → 集号 → 行。
  Future<Map<int, Map<int, VideoMetadataEpisodeRow>>>
  _episodesBySeasonAndNumber(int workId) async =>
      <int, Map<int, VideoMetadataEpisodeRow>>{
        for (final VideoMetadataSeasonEpisodes stored
            in await database.getVideoMetadataSeasonsWithEpisodes(workId))
          stored.season.id: <int, VideoMetadataEpisodeRow>{
            for (final VideoMetadataEpisodeRow row in stored.episodes)
              row.episodeNumber: row,
          },
      };

  /// 给 [works] 各建一部占位作品（只有文件名推出的标题与季集），返回同序的作品行 id。结果与逐部调
  /// `apply(preserveExistingLegacyProjection: true)` 相同，查询与写入是整批一次，不随
  /// 部数、集数涨——来源首扫有多少部作品就要建多少部占位。
  ///
  /// 只有「归属与成员此刻都没有作品行」的才走批量；要升格 / 清理成员作品的、同一集有几个
  /// 文件的、与本批别的作品共用成员的，照走 [apply]。
  Future<List<int>> applyPlaceholders(
    List<({VideoSourceScrapeWork work, VideoMetadataWork metadata})> works, {
    Map<String, (int, int)?>? precomputedLocalKeys,
  }) => database.transaction(() async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final Set<int> collectionIds = <int>{
      for (final (:work, metadata: _) in works) ?work.collection?.id,
    };
    final List<Set<String>> absorbed = await _absorbedMembers(
      <VideoSourceScrapeWork>[for (final (:work, metadata: _) in works) work],
    );
    Set<String> booksOf(int i) => <String>{
      for (final VideoBookRow book in works[i].work.members) book.bookUid,
      ...absorbed[i],
    };
    final Set<int> establishedCollections = <int>{};
    final Set<String> establishedBooks = <String>{};
    for (final VideoMetadataWorkRow row
        in await database.getVideoMetadataWorksFor(
          collectionIds: collectionIds,
          bookUids: <String>{
            for (int i = 0; i < works.length; i++) ...booksOf(i),
          },
        )) {
      if (row.collectionId case final int id) establishedCollections.add(id);
      if (row.bookUid case final String uid) establishedBooks.add(uid);
    }

    final AssignedDirectorySeasons directorySeasons =
        await AssignedDirectorySeasons.load(database);
    final List<_NewPlaceholder> fresh = <_NewPlaceholder>[];
    final List<int> others = <int>[];
    final Set<String> claimed = <String>{};
    for (int i = 0; i < works.length; i++) {
      final (:VideoSourceScrapeWork work, :VideoMetadataWork metadata) =
          works[i];
      final Set<String> books = booksOf(i);
      final List<VideoMetadataEpisode> episodes = <VideoMetadataEpisode>[
        for (final VideoMetadataSeason season in metadata.seasons)
          ...season.episodes,
      ];
      final bool onePerEpisode =
          <(int, int)>{
            for (final VideoMetadataEpisode e in episodes)
              (e.seasonNumber, e.episodeNumber),
          }.length ==
          episodes.length;
      if (!onePerEpisode ||
          establishedCollections.contains(work.collection?.id) ||
          books.any(establishedBooks.contains) ||
          books.any(claimed.contains)) {
        others.add(i);
        continue;
      }
      claimed.addAll(books);
      fresh.add(
        _NewPlaceholder(
          index: i,
          work: work,
          metadata: metadata,
          absorbed: absorbed[i],
          bookByEpisode: localEpisodeBooks(
            work.members,
            const <String, (int, int)>{},
            const <String, Map<(int, int), AnidbEpisodeXref>>{},
            directorySeasons: directorySeasons,
            precomputedLocalKeys: precomputedLocalKeys,
          ),
        ),
      );
    }

    final List<int> ids = List<int>.filled(works.length, 0);
    if (fresh.isNotEmpty) {
      await _insertPlaceholders(fresh, now);
      for (final _NewPlaceholder placeholder in fresh) {
        ids[placeholder.index] = placeholder.workId;
      }
    }
    for (final int i in others) {
      ids[i] = (await apply(
        works[i].work,
        works[i].metadata,
        preserveExistingLegacyProjection: true,
        seasonEpisodesAuthoritative: works[i].metadata.seasons.isNotEmpty,
      )).workId;
    }
    return ids;
  });

  Future<void> _insertPlaceholders(
    List<_NewPlaceholder> placeholders,
    int now,
  ) async {
    // 成员从前那部作品（散装电影）刮来的系列关系随改归合集作废，与 [apply] 同。
    await database.deleteVideoBookRelations(<String>{
      for (final _NewPlaceholder p in placeholders) ...p.absorbed,
    });
    await database.insertVideoMetadataWorks(<VideoMetadataWorksCompanion>[
      for (final _NewPlaceholder p in placeholders)
        VideoMetadataWorksCompanion.insert(
          collectionId: Value<int?>(p.work.collection?.id),
          bookUid: Value<String?>(p.bookUid),
          mediaType: p.metadata.kind.name,
          title: p.metadata.title,
          updatedAt: now,
        ),
    ]);
    final Map<int, int> idByCollection = <int, int>{};
    final Map<String, int> idByBook = <String, int>{};
    for (final VideoMetadataWorkRow row
        in await database.getVideoMetadataWorksFor(
          collectionIds: <int>[
            for (final _NewPlaceholder p in placeholders)
              ?p.work.collection?.id,
          ],
          bookUids: <String>[
            for (final _NewPlaceholder p in placeholders) ?p.bookUid,
          ],
        )) {
      if (row.collectionId case final int id) idByCollection[id] = row.id;
      if (row.bookUid case final String uid) idByBook[uid] = row.id;
    }
    for (final _NewPlaceholder p in placeholders) {
      p.workId = p.work.collection == null
          ? idByBook[p.bookUid]!
          : idByCollection[p.work.collection!.id]!;
    }

    await database.upsertVideoMetadataSeasons(<VideoMetadataSeasonsCompanion>[
      for (final _NewPlaceholder p in placeholders)
        for (final VideoMetadataSeason season in p.metadata.seasons)
          VideoMetadataSeasonsCompanion.insert(
            workId: p.workId,
            seasonNumber: season.seasonNumber,
            title: Value<String?>(season.title),
            episodeCount: Value<int?>(season.episodeCount),
            updatedAt: now,
          ),
    ]);
    final Map<(int, int), int> seasonIds = <(int, int), int>{
      for (final VideoMetadataSeasonRow row
          in await database.getVideoMetadataSeasonsOfWorks(<int>[
            for (final _NewPlaceholder p in placeholders) p.workId,
          ]))
        (row.workId, row.seasonNumber): row.id,
    };
    // 这些文件从前绑在别的作品的分集上：先解绑，再绑到占位作品。指定留着，位置先记准。
    await database.settleVideoEpisodePins(<String>{
      for (final _NewPlaceholder p in placeholders)
        for (final VideoBookRow book in p.work.members) book.bookUid,
    });
    await database.unbindVideoMetadataEpisodes(<String>{
      for (final _NewPlaceholder p in placeholders)
        for (final VideoBookRow book in p.bookByEpisode.values) book.bookUid,
    });
    await database.upsertVideoMetadataEpisodes(<VideoMetadataEpisodesCompanion>[
      for (final _NewPlaceholder p in placeholders)
        for (final VideoMetadataSeason season in p.metadata.seasons)
          for (final VideoMetadataEpisode episode in season.episodes)
            VideoMetadataEpisodesCompanion.insert(
              seasonId: seasonIds[(p.workId, season.seasonNumber)]!,
              bookUid: Value<String?>(p.bookOf(episode)?.bookUid),
              episodeNumber: episode.episodeNumber,
              title: Value<String?>(episode.title),
              updatedAt: now,
            ),
    ]);

    // 旧投影只补空位（与 [apply] 的 `preserveExistingLegacyProjection` 同）。
    final DateTime scrapedAt = DateTime.now();
    final Set<int> projectedCollections = await database
        .collectionIdsWithScrapeMeta(idByCollection.keys);
    await database.upsertCollectionScrapeMetas(<CollectionScrapeMetaCompanion>[
      for (final _NewPlaceholder p in placeholders)
        if (p.work.collection case final MediaCollectionRow collection)
          if (!projectedCollections.contains(collection.id))
            _collectionProjection(collection.id, p.metadata, scrapedAt),
    ]);
    final Map<String, VideoScrapeMetaCompanion> projections =
        <String, VideoScrapeMetaCompanion>{
          for (final _NewPlaceholder p in placeholders)
            if (p.bookUid case final String uid)
              uid: _bookProjection(uid, p.metadata, scrapedAt)
            else
              for (final VideoMetadataSeason season in p.metadata.seasons)
                for (final VideoMetadataEpisode episode in season.episodes)
                  if (p.bookOf(episode) case final VideoBookRow book)
                    book.bookUid: _episodeProjection(
                      book.bookUid,
                      episode,
                      p.metadata,
                      scrapedAt,
                    ),
        };
    final Map<String, VideoScrapeMetaRow> projected = await database
        .getVideoScrapeMetaForBooks(projections.keys);
    await database.upsertVideoScrapeMetas(<VideoScrapeMetaCompanion>[
      for (final MapEntry<String, VideoScrapeMetaCompanion> e
          in projections.entries)
        if (!projected.containsKey(e.key)) e.value,
    ]);
  }

  /// 删掉合集自己拥有的作品行（成员按 AniDB 作品拆成各自的电影作品后，合集级
  /// 的那一行是残留——否则合集详情页会继续展示旧身份）。与
  /// [apply] 清被吸收成员的作品行对称；季 / 集 / 身份 / 图随 FK 级联。
  /// 那部作品刮来的系列关系（合集起点、非 `local` 的行）一并删掉——它们描述的是
  /// 已经不存在的身份；按季拆分建的 `local` 行是用户结构，不动。
  Future<void> removeCollectionOwnedWork(int collectionId) async {
    await (database.delete(
      database.videoMetadataWorks,
    )..where((table) => table.collectionId.equals(collectionId))).go();
    await (database.delete(database.collectionRelations)..where(
          (table) =>
              table.collectionId.equals(collectionId) &
              table.source.equals('local').not(),
        ))
        .go();
  }

  /// [collectionId] 没有合集行、它吸收的成员（[memberBookUids]，见 [_absorbedMembers]；
  /// 自成一部作品的成员不算，否则剧场版的资料会变成整部剧的）里恰好一个自己挂着作品行
  /// 时，把那一行
  /// 改归属到合集（`book_uid` → `collection_id`），返回升格后的行；不满足（0 个
  /// 或多个成员各有作品——那是各自独立的作品，没有哪一条能代表合集）返回 null。
  /// 那部作品起点的系列关系一并改挂到合集（合集已有同 `(source, subject_id)` 的
  /// 行时保留合集的，成员那条随后由 [apply] 清掉）。
  /// 调用方须在事务里。
  Future<VideoMetadataWorkRow?> _promoteSoleMemberWork(
    int collectionId,
    Set<String> memberBookUids,
  ) async {
    if (memberBookUids.isEmpty) return null;
    final List<VideoMetadataWorkRow> owned = await (database.select(
      database.videoMetadataWorks,
    )..where((table) => table.bookUid.isIn(memberBookUids))).get();
    if (owned.length != 1) return null;
    final VideoMetadataWorkRow work = owned.single;
    final String memberUid = work.bookUid!;
    await (database.update(
      database.videoMetadataWorks,
    )..where((table) => table.id.equals(work.id))).write(
      VideoMetadataWorksCompanion(
        collectionId: Value<int?>(collectionId),
        bookUid: const Value<String?>(null),
      ),
    );
    await database.customUpdate(
      'UPDATE OR IGNORE collection_relations '
      'SET collection_id = ?, book_uid = NULL WHERE book_uid = ?',
      variables: <Variable<Object>>[
        Variable<int>(collectionId),
        Variable<String>(memberUid),
      ],
      updates: <TableInfo<Table, dynamic>>{database.collectionRelations},
      updateKind: UpdateKind.update,
    );
    return database.getVideoMetadataWorkByCollection(collectionId);
  }

  /// 每个合集作品吸收了哪些视频（单条作品为空集）：本次刮削单元里的成员，加上合集里其余
  /// 属于这部作品的成员（[videoBookBelongsToCollectionWork]）——计划只含本来源的那些，
  /// 别的来源的集也归它。它们自己名下的作品行、系列关系由合集作品取代。
  ///
  /// 自成一部作品的成员（放在剧集合集里的剧场版、解不出集号的文件）不在其中：把它们也当
  /// 成被吸收的，每次给合集建档都会删掉它们已经刮好的资料。
  Future<List<Set<String>>> _absorbedMembers(
    List<VideoSourceScrapeWork> works,
  ) async {
    final Map<int, List<MediaCollectionItemRow>> items = await database
        .getItemsOfCollections(<int>{
          for (final VideoSourceScrapeWork work in works) ?work.collection?.id,
        });
    final List<Set<String>> absorbed = <Set<String>>[
      for (final VideoSourceScrapeWork work in works)
        if (work.collection == null)
          const <String>{}
        else
          <String>{for (final VideoBookRow book in work.members) book.bookUid},
    ];
    Iterable<String> othersOf(int i) => <String>[
      for (final MediaCollectionItemRow item
          in items[works[i].collection?.id] ?? const <MediaCollectionItemRow>[])
        if (item.mediaType == MediaKind.video.dbValue &&
            !absorbed[i].contains(item.entryKey))
          item.entryKey,
    ];
    final Set<String> belonging = <String>{
      for (final VideoBookRow book in (await database.videoBooksByUids(<String>{
        for (int i = 0; i < works.length; i++) ...othersOf(i),
      })).values)
        if (videoBookBelongsToCollectionWork(book)) book.bookUid,
    };
    for (int i = 0; i < works.length; i++) {
      if (works[i].collection == null) continue;
      absorbed[i].addAll(othersOf(i).where(belonging.contains).toList());
    }
    return absorbed;
  }

  /// 写分集之前解开旧绑定：这一轮重新绑上的，和这一轮知道该在哪、却没绑上的（那一集给了别的
  /// 文件；资料取全了也没有那一集；[staleBooks]）。后一种不解开就会停在上一轮的结论里，说明却
  /// 写着未绑定。资料没取全、又找不到那一集的不动：可能只是这一轮没拿到。一文件多集逐集算：
  /// 这一轮仍归它、资料里却没有的那一集（[storedBindings] 里的行）没有东西会重写，不能跟着
  /// 别的集一起解开。
  Future<void> _unbindMovedBooks(
    Iterable<VideoBookRow> members, {
    required Set<String> displacedBooks,
    required Map<(int, int), VideoMetadataEpisodeRow> storedBindings,
    required Map<(int, int), VideoBookRow> localEpisodeBooks,
    required Map<String, (int, int)> episodeOverrides,
    required AssignedDirectorySeasons directorySeasons,
    required Set<String> staleBooks,
    required VideoMetadataWork metadata,
    required bool seasonEpisodesAuthoritative,
  }) async {
    final Set<(int, int)> card = <(int, int)>{
      for (final VideoMetadataSeason season in metadata.seasons)
        for (final VideoMetadataEpisode episode in season.episodes)
          (episode.seasonNumber, episode.episodeNumber),
    };
    final Set<String> moved = <String>{
      ...displacedBooks,
      for (final (int, int) key in card) ?localEpisodeBooks[key]?.bookUid,
      if (metadata.kind == VideoMetadataMediaKind.tv)
        for (final VideoBookRow member in members)
          if (localEpisodeKeyFor(
                member,
                episodeOverrides,
                directorySeasons,
              )?.key
              case final (int, int) key
              when seasonEpisodesAuthoritative ||
                  card.contains(key) ||
                  staleBooks.contains(member.bookUid))
            member.bookUid,
    };
    if (moved.isEmpty) return;
    await database.unbindVideoMetadataEpisodes(
      moved,
      keepEpisodeIds: <int>{
        for (final MapEntry<(int, int), VideoMetadataEpisodeRow> stored
            in storedBindings.entries)
          if (!card.contains(stored.key) &&
              localEpisodeBooks[stored.key]?.bookUid == stored.value.bookUid)
            stored.value.id,
      },
    );
  }

  Future<void> updateCanonicalImagePaths({
    required PersistedVideoMetadata persisted,
    required VideoMetadataWork metadata,
    required Map<String, String> localPathByRemoteUrl,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    // 下载落盘后这一趟会整体重写作品级图行；锁住的图种必须在这里也守住，否则
    // apply() 保住的旧封面会被同一次刮削的第二步又换掉。
    final VideoMetadataWorkRow? workRow = await database
        .getVideoMetadataWorkById(persisted.workId);
    final Set<VideoMetadataLockableField> locked = parseLockedFields(
      workRow?.lockedFields,
    );
    final Map<_RowOwner, List<VideoMetadataImage>> images =
        <_RowOwner, List<VideoMetadataImage>>{
          _RowOwner.work(persisted.workId): metadata.images,
        };
    for (final VideoMetadataSeason season in metadata.seasons) {
      final int? seasonId = persisted.seasonIds[season.seasonNumber];
      if (seasonId == null) continue;
      images[_RowOwner.season(seasonId)] = season.images;
      for (final VideoMetadataEpisode episode in season.episodes) {
        final int? episodeId =
            persisted.episodeIds[(episode.seasonNumber, episode.episodeNumber)];
        if (episodeId == null) continue;
        images[_RowOwner.episode(episodeId)] = episode.images;
      }
    }
    await _writeImages(
      images,
      now: now,
      localPathByRemoteUrl: localPathByRemoteUrl,
      lockedWorkKinds: <VideoMetadataImageKind>{
        if (locked.contains(VideoMetadataLockableField.cover))
          VideoMetadataImageKind.cover,
        if (locked.contains(VideoMetadataLockableField.backdrop))
          VideoMetadataImageKind.backdrop,
      },
    );
  }

  /// 把每个归属名下的 provider 身份整组换成给出的那些。
  Future<void> _writeIdentities(
    Map<_RowOwner, List<VideoMetadataId>> idsByOwner, {
    required VideoMetadataProviderKind primaryProvider,
    required int now,
  }) => database.replaceVideoMetadataIdentitiesOf(
    _RowOwner.ownersOf(idsByOwner.keys),
    <VideoMetadataProviderIdentitiesCompanion>[
      for (final MapEntry<_RowOwner, List<VideoMetadataId>> e
          in idsByOwner.entries)
        for (final VideoMetadataId id in _uniqueIds(e.value))
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: '${e.key.identityPrefix}:${id.type}',
            workId: Value<int?>(e.key.workId),
            seasonId: Value<int?>(e.key.seasonId),
            episodeId: Value<int?>(e.key.episodeId),
            provider: id.type,
            externalId: id.value,
            isPrimary: Value<bool>(id.type == primaryProvider.name),
            updatedAt: now,
          ),
    ],
  );

  Future<void> _replaceRawSnapshot(
    int workId,
    VideoMetadataWork metadata,
    int now,
  ) async {
    final Map<String, Object?>? payload = metadata.rawPayload;
    if (payload == null) return;
    final List<VideoMetadataProviderIdentityRow> identities = await database
        .getVideoMetadataProviderIdentities(workId: workId);
    final VideoMetadataProviderIdentityRow? primary = identities
        .where(
          (VideoMetadataProviderIdentityRow row) =>
              row.provider == metadata.provider.name,
        )
        .firstOrNull;
    if (primary == null) return;
    await database.replaceVideoMetadataRawSnapshots(
      primary.identityKey,
      <VideoMetadataRawSnapshotsCompanion>[
        VideoMetadataRawSnapshotsCompanion.insert(
          identityKey: primary.identityKey,
          snapshotKind: 'details',
          rawJson: jsonEncode(payload),
          fetchedAt: now,
        ),
      ],
    );
  }

  /// 编辑对话框的初值：目标作品行的当前值；还没有作品行时只有标题（取
  /// [fallbackTitle]，即合集名 / 视频名），其余为空。
  Future<VideoWorkManualEdit> currentManualEdit(
    VideoWorkManualTarget target, {
    required String fallbackTitle,
  }) async {
    if (target case VideoWorkManualTargetExisting(
      :final VideoMetadataWorkRow work,
    )) {
      final VideoMetadataWorkRow row =
          await database.getVideoMetadataWorkById(work.id) ?? work;
      final Map<String, List<String>> terms = await _termsByKind(row.id);
      return VideoWorkManualEdit(
        title: row.title,
        originalTitle: row.originalTitle,
        overview: row.overview,
        tagline: row.tagline,
        year: row.year,
        genres: terms['genre'] ?? const <String>[],
        studios: terms['studio'] ?? const <String>[],
      );
    }
    return VideoWorkManualEdit(title: fallbackTitle);
  }

  /// 落库用户手填的作品资料（BUG-5082），返回作品行 id。
  ///
  /// 逐字段判断「用户改没改」：**改过**的字段写新值并进字段锁（之后刮削保留手填值，
  /// 与封面锁同一语义）；**改成空**的字段清值并解锁（撤回手填，下次刮削回填）；
  /// 没改的字段值与锁状态都不动（保留库里此刻的值）。标题列非空：清空标题 = 回到
  /// [fallbackTitle] 并解锁。目标还没有作品行（刮削全失败）时按 [target] 的归属
  /// 新建一行，不写 provider 身份——作品仍算未识别，自动补刮照常会去找它。
  ///
  /// 「改没改」以 [baseline] 为准——对话框打开时展示给用户的那份值
  /// （[currentManualEdit]）。对话框开着时自动补刮可能已经落库：拿库里的新值当
  /// 基准，用户没碰过的旧初值会被当成「改过」，把刚刮到的简介 / 类型清空或锁成
  /// 旧值（丢失更新）。不传 [baseline] 时以库里当前值为基准（程序化调用）。
  Future<int> applyManualEdit(
    VideoWorkManualTarget target,
    VideoWorkManualEdit edit, {
    required String fallbackTitle,
    VideoWorkManualEdit? baseline,
  }) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    return database.transaction<int>(() async {
      final VideoMetadataWorkRow? existing = switch (target) {
        VideoWorkManualTargetExisting(:final VideoMetadataWorkRow work) =>
          await database.getVideoMetadataWorkById(work.id),
        VideoWorkManualTargetCollection(:final int collectionId) =>
          await database.getVideoMetadataWorkByCollection(collectionId),
        VideoWorkManualTargetBook(:final String bookUid) =>
          await database.getVideoMetadataWorkByBook(bookUid),
      };
      if (existing == null && target is VideoWorkManualTargetExisting) {
        throw StateError(
          'video metadata work ${target.work.id} no longer exists',
        );
      }
      final Set<VideoMetadataLockableField> locked = parseLockedFields(
        existing?.lockedFields,
      );
      final Map<String, List<String>> currentTerms = existing == null
          ? const <String, List<String>>{}
          : await _termsByKind(existing.id);
      final String fallback =
          normalizeManualText(fallbackTitle) ?? fallbackTitle;

      // 基准：对话框初值；没给时取库里当前值。
      final VideoWorkManualEdit base =
          baseline ??
          VideoWorkManualEdit(
            title: existing?.title ?? fallback,
            originalTitle: existing?.originalTitle,
            overview: existing?.overview,
            tagline: existing?.tagline,
            year: existing?.year,
            genres: currentTerms['genre'] ?? const <String>[],
            studios: currentTerms['studio'] ?? const <String>[],
          );

      // 改过（与基准不同）→ 写 [after] 并按空 / 非空解锁 / 上锁；没改 → 原值原锁。
      T? resolve<T>(
        VideoMetadataLockableField field,
        T? before,
        T? after,
        T? current,
      ) {
        if (before == after) return current;
        if (after == null) {
          locked.remove(field);
        } else {
          locked.add(field);
        }
        return after;
      }

      final String? typedTitle = normalizeManualText(edit.title);
      final String baseTitle = normalizeManualText(base.title) ?? fallback;
      final String currentTitle = existing?.title ?? fallback;
      final String title;
      if (typedTitle == null) {
        locked.remove(VideoMetadataLockableField.title);
        title = fallback;
      } else if (typedTitle != baseTitle) {
        locked.add(VideoMetadataLockableField.title);
        title = typedTitle;
      } else {
        title = currentTitle;
      }
      final String? originalTitle = resolve<String>(
        VideoMetadataLockableField.originalTitle,
        normalizeManualText(base.originalTitle),
        normalizeManualText(edit.originalTitle),
        existing?.originalTitle,
      );
      final String? overview = resolve<String>(
        VideoMetadataLockableField.overview,
        normalizeManualText(base.overview),
        normalizeManualText(edit.overview),
        existing?.overview,
      );
      final String? tagline = resolve<String>(
        VideoMetadataLockableField.tagline,
        normalizeManualText(base.tagline),
        normalizeManualText(edit.tagline),
        existing?.tagline,
      );
      final int? year = resolve<int>(
        VideoMetadataLockableField.year,
        base.year,
        edit.year,
        existing?.year,
      );

      // 列表按「逐项相同且同序」比较；空列表与 null 同义（没有手填值）。
      String? termsKey(List<String> values) =>
          values.isEmpty ? null : values.join('\u0000');
      List<String> resolveTerms(
        VideoMetadataLockableField field,
        List<String> before,
        List<String> after,
        List<String> current,
      ) {
        final List<String> normalizedAfter = normalizeManualTerms(after);
        final String? beforeKey = termsKey(normalizeManualTerms(before));
        final String? afterKey = termsKey(normalizedAfter);
        if (beforeKey == afterKey) return current;
        resolve<String>(field, beforeKey, afterKey, null);
        return normalizedAfter;
      }

      final List<String> currentGenres =
          currentTerms['genre'] ?? const <String>[];
      final List<String> currentStudios =
          currentTerms['studio'] ?? const <String>[];
      final List<String> genres = resolveTerms(
        VideoMetadataLockableField.genres,
        base.genres,
        edit.genres,
        currentGenres,
      );
      final List<String> studios = resolveTerms(
        VideoMetadataLockableField.studios,
        base.studios,
        edit.studios,
        currentStudios,
      );
      final bool termsChanged =
          !identical(genres, currentGenres) ||
          !identical(studios, currentStudios);

      final int workId;
      if (existing != null) {
        workId = existing.id;
        await (database.update(
          database.videoMetadataWorks,
        )..where((table) => table.id.equals(workId))).write(
          VideoMetadataWorksCompanion(
            title: Value<String>(title),
            originalTitle: Value<String?>(originalTitle),
            overview: Value<String?>(overview),
            tagline: Value<String?>(tagline),
            year: Value<int?>(year),
            lockedFields: Value<String?>(encodeLockedFields(locked)),
            updatedAt: Value<int>(now),
          ),
        );
      } else {
        final (
          int? collectionId,
          String? bookUid,
          String mediaType,
        ) = switch (target) {
          VideoWorkManualTargetCollection(:final int collectionId) => (
            collectionId,
            null,
            VideoMetadataMediaKind.tv.name,
          ),
          VideoWorkManualTargetBook(:final String bookUid) => (
            null,
            bookUid,
            VideoMetadataMediaKind.movie.name,
          ),
          VideoWorkManualTargetExisting() => throw StateError(
            'existing target without a row',
          ),
        };
        workId = await database.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            collectionId: Value<int?>(collectionId),
            bookUid: Value<String?>(bookUid),
            mediaType: mediaType,
            title: title,
            originalTitle: Value<String?>(originalTitle),
            overview: Value<String?>(overview),
            tagline: Value<String?>(tagline),
            year: Value<int?>(year),
            lockedFields: Value<String?>(encodeLockedFields(locked)),
            updatedAt: now,
          ),
        );
      }
      if (termsChanged) {
        await _replaceTerms(
          workId,
          genres: genres,
          studios: studios,
          countries: currentTerms['country'] ?? const <String>[],
          keywords: currentTerms['keyword'] ?? const <String>[],
        );
      }
      return workId;
    });
  }

  /// 读回本作品当前的词条，按 kind 分组（字段锁保留整组词 / 手填时用）。
  Future<Map<String, List<String>>> _termsByKind(int workId) async {
    final Map<String, List<String>> out = <String, List<String>>{};
    for (final VideoMetadataTermRow row
        in await database.getVideoMetadataTermsForWork(workId)) {
      out.putIfAbsent(row.kind, () => <String>[]).add(row.name);
    }
    return out;
  }

  /// 四种词整体替换。[genres] / [studios] 由调用方给出：字段锁生效时传旧集合，
  /// 否则传 `metadata` 自己的；手填（[applyManualEdit]）传用户填的、country /
  /// keyword 原样传回旧集合。
  Future<void> _replaceTerms(
    int workId, {
    required List<String> genres,
    required List<String> studios,
    required List<String> countries,
    required List<String> keywords,
  }) async {
    final List<(String, String)> values = <(String, String)>[
      for (final String value in genres) ('genre', value),
      for (final String value in studios) ('studio', value),
      for (final String value in countries) ('country', value),
      for (final String value in keywords) ('keyword', value),
    ];
    final List<VideoMetadataTermsCompanion> terms =
        <VideoMetadataTermsCompanion>[];
    final List<VideoMetadataWorkTermsCompanion> mappings =
        <VideoMetadataWorkTermsCompanion>[];
    final Set<String> seen = <String>{};
    for (final (String kind, String name) in values) {
      final String normalized = TitleNormalizer.normalize(name);
      if (normalized.isEmpty || !seen.add('$kind:$normalized')) continue;
      final String key = '$kind:${_digest(normalized)}';
      terms.add(
        VideoMetadataTermsCompanion.insert(
          termKey: key,
          kind: kind,
          name: name,
          normalizedName: normalized,
        ),
      );
      mappings.add(
        VideoMetadataWorkTermsCompanion.insert(
          workId: workId,
          termKey: key,
          sortOrder: Value<int>(mappings.length),
        ),
      );
    }
    await database.replaceVideoMetadataTermsForWork(
      workId: workId,
      terms: terms,
      mappings: mappings,
    );
  }

  /// 把每个归属的职员表整组换成给出的那些，连同它们引用的人物、角色和各自的 provider
  /// 身份。[keepExisting] 见 [FushiDatabase.replaceVideoMetadataCredits]。
  Future<void> _writeCredits(
    Map<_RowOwner, List<VideoMetadataCredit>> creditsByOwner, {
    required int now,
    bool keepExisting = false,
  }) async {
    final Map<String, VideoMetadataPeopleCompanion> people =
        <String, VideoMetadataPeopleCompanion>{};
    final Map<String, VideoMetadataCharactersCompanion> characters =
        <String, VideoMetadataCharactersCompanion>{};
    // 人物 / 角色键 → 这一轮带来的外部 id（provider 小写 → id，同 provider 后来的覆盖）。
    final Map<String, Map<String, VideoMetadataId>> personIds =
        <String, Map<String, VideoMetadataId>>{};
    final Map<String, Map<String, VideoMetadataId>> characterIds =
        <String, Map<String, VideoMetadataId>>{};
    final List<VideoMetadataCreditsCompanion> rows =
        <VideoMetadataCreditsCompanion>[];
    void collectIds(
      Map<String, Map<String, VideoMetadataId>> into,
      String key,
      List<VideoMetadataId> ids,
    ) {
      if (ids.isEmpty) return;
      final Map<String, VideoMetadataId> known = into.putIfAbsent(
        key,
        () => <String, VideoMetadataId>{},
      );
      for (final VideoMetadataId id in ids) {
        known[id.type.toLowerCase()] = id;
      }
    }

    for (final MapEntry<_RowOwner, List<VideoMetadataCredit>> owned
        in creditsByOwner.entries) {
      final Set<String> seenCredits = <String>{};
      for (final VideoMetadataCredit credit in owned.value) {
        final String personKey = _personKey(credit.person);
        // 与表上 UNIQUE(owner, person_key, credit_kind, role_name) 同一判据。去重丢掉的
        // 那条 credit 整条不收：它的人物 / 角色行没写，给它写 provider identity 会撞外键、
        // 让整部作品刮削失败（BUG-5281：AniDB 同一部作品里两个同名角色由同一位声优配音）。
        final String creditKey = <String>[
          personKey,
          credit.kind.name,
          credit.roleName ?? credit.character?.name ?? '',
        ].join('\u0000');
        if (!seenCredits.add(creditKey)) continue;
        people[personKey] = _personRow(
          personKey,
          credit.person,
          people[personKey],
          now,
        );
        collectIds(personIds, personKey, credit.person.ids);
        String? characterKey;
        if (credit.character case final VideoMetadataCharacter character) {
          characterKey = _characterKey(character);
          characters[characterKey] = _characterRow(
            characterKey,
            character,
            characters[characterKey],
            now,
          );
          collectIds(characterIds, characterKey, character.ids);
        }
        rows.add(
          VideoMetadataCreditsCompanion.insert(
            workId: Value<int?>(owned.key.workId),
            seasonId: Value<int?>(owned.key.seasonId),
            episodeId: Value<int?>(owned.key.episodeId),
            personKey: personKey,
            characterKey: Value<String?>(characterKey),
            creditKind: _creditKind(credit.kind),
            roleName: Value<String>(
              credit.roleName ?? credit.character?.name ?? '',
            ),
            department: Value<String?>(credit.department),
            job: Value<String?>(credit.job),
            language: Value<String?>(credit.language),
            providerCreditId: Value<String?>(credit.providerCreditId),
            sortOrder: Value<int>(credit.order),
          ),
        );
      }
    }
    if (rows.isNotEmpty) {
      await database.upsertVideoMetadataPeople(people.values.toList());
      await database.upsertVideoMetadataCharacters(characters.values.toList());
    }
    await database.replaceVideoMetadataCreditsOf(
      _RowOwner.ownersOf(creditsByOwner.keys),
      rows,
      keepExisting: keepExisting,
    );
    await _mergeCastIdentities(personIds, characterIds, now: now);
  }

  /// 同一批里同一个人出现多次时折成一行：名字取后来的，描述字段后来的非空优先——与
  /// [FushiDatabase.upsertVideoMetadataPeople] 逐条写的结果相同。
  static VideoMetadataPeopleCompanion _personRow(
    String key,
    VideoMetadataPerson person,
    VideoMetadataPeopleCompanion? earlier,
    int now,
  ) => VideoMetadataPeopleCompanion.insert(
    personKey: key,
    name: person.name,
    originalName: Value<String?>(
      person.originalName ?? earlier?.originalName.value,
    ),
    biography: Value<String?>(person.biography ?? earlier?.biography.value),
    birthday: Value<String?>(person.birthday ?? earlier?.birthday.value),
    deathday: Value<String?>(person.deathday ?? earlier?.deathday.value),
    gender: Value<int?>(person.gender ?? earlier?.gender.value),
    placeOfBirth: Value<String?>(
      person.placeOfBirth ?? earlier?.placeOfBirth.value,
    ),
    profileUrl: Value<String?>(person.profileUrl ?? earlier?.profileUrl.value),
    updatedAt: now,
  );

  /// 角色版 [_personRow]。
  static VideoMetadataCharactersCompanion _characterRow(
    String key,
    VideoMetadataCharacter character,
    VideoMetadataCharactersCompanion? earlier,
    int now,
  ) => VideoMetadataCharactersCompanion.insert(
    characterKey: key,
    name: character.name,
    originalName: Value<String?>(
      character.originalName ?? earlier?.originalName.value,
    ),
    description: Value<String?>(
      character.description ?? earlier?.description.value,
    ),
    imageUrl: Value<String?>(character.imageUrl ?? earlier?.imageUrl.value),
    updatedAt: now,
  );

  /// 人物 / 角色的外部 id 是跨作品累积的：库里已有的保留，这一轮带来的按 provider 覆盖。
  Future<void> _mergeCastIdentities(
    Map<String, Map<String, VideoMetadataId>> personIds,
    Map<String, Map<String, VideoMetadataId>> characterIds, {
    required int now,
  }) async {
    if (personIds.isEmpty && characterIds.isEmpty) return;
    final Map<String, List<VideoMetadataProviderIdentityRow>> personRows =
        await database.getVideoMetadataIdentitiesOfPeople(personIds.keys);
    final Map<String, List<VideoMetadataProviderIdentityRow>> characterRows =
        await database.getVideoMetadataIdentitiesOfCharacters(
          characterIds.keys,
        );
    Iterable<VideoMetadataId> merged(
      List<VideoMetadataProviderIdentityRow>? existing,
      Map<String, VideoMetadataId> incoming,
    ) => <String, VideoMetadataId>{
      for (final VideoMetadataProviderIdentityRow row
          in existing ?? const <VideoMetadataProviderIdentityRow>[])
        row.provider: VideoMetadataId(
          type: row.provider,
          value: row.externalId,
          isDefault: row.isPrimary,
        ),
      ...incoming,
    }.values;
    VideoMetadataProviderIdentitiesCompanion row(
      String owner,
      VideoMetadataId id, {
      String? personKey,
      String? characterKey,
    }) => VideoMetadataProviderIdentitiesCompanion.insert(
      identityKey: '$owner:${id.type.toLowerCase()}',
      personKey: Value<String?>(personKey),
      characterKey: Value<String?>(characterKey),
      provider: id.type.toLowerCase(),
      externalId: id.value,
      isPrimary: Value<bool>(id.isDefault),
      updatedAt: now,
    );
    await database.replaceVideoMetadataIdentitiesOf(
      VideoMetadataOwners(
        personKeys: personIds.keys.toSet(),
        characterKeys: characterIds.keys.toSet(),
      ),
      <VideoMetadataProviderIdentitiesCompanion>[
        for (final MapEntry<String, Map<String, VideoMetadataId>> e
            in personIds.entries)
          for (final VideoMetadataId id in merged(personRows[e.key], e.value))
            row('person:${e.key}', id, personKey: e.key),
        for (final MapEntry<String, Map<String, VideoMetadataId>> e
            in characterIds.entries)
          for (final VideoMetadataId id in merged(
            characterRows[e.key],
            e.value,
          ))
            row('character:${e.key}', id, characterKey: e.key),
      ],
    );
  }

  /// 把每个归属的图片候选整组换成给出的那些；已经落地过的本地文件路径按
  /// (provider, 图种, 远端 url) 接着用。
  ///
  /// [lockedWorkKinds]：作品级字段锁住的图种。这些种类的旧行**原样留下**（远端 url、本地
  /// 缓存路径、评分都不动），新抓到的同种图整批丢弃——锁的语义是「不换」，不是
  /// 「抓不到才不换」。
  Future<void> _writeImages(
    Map<_RowOwner, List<VideoMetadataImage>> imagesByOwner, {
    required int now,
    Map<String, String> localPathByRemoteUrl = const <String, String>{},
    Set<VideoMetadataImageKind> lockedWorkKinds =
        const <VideoMetadataImageKind>{},
  }) async {
    final VideoMetadataOwners owners = _RowOwner.ownersOf(imagesByOwner.keys);
    final Map<int, List<VideoMetadataImageRow>> ofWorks = await database
        .getVideoMetadataImagesOfWorks(owners.workIds);
    final Map<int, List<VideoMetadataImageRow>> ofSeasons = await database
        .getVideoMetadataImagesOfSeasons(owners.seasonIds);
    final Map<int, List<VideoMetadataImageRow>> ofEpisodes = await database
        .getVideoMetadataImagesOfEpisodes(owners.episodeIds);
    final List<VideoMetadataImagesCompanion> rows =
        <VideoMetadataImagesCompanion>[];
    for (final MapEntry<_RowOwner, List<VideoMetadataImage>> owned
        in imagesByOwner.entries) {
      final _RowOwner owner = owned.key;
      final List<VideoMetadataImageRow> existing =
          ofWorks[owner.workId] ??
          ofSeasons[owner.seasonId] ??
          ofEpisodes[owner.episodeId] ??
          const <VideoMetadataImageRow>[];
      final Set<String> lockedKindNames = <String>{
        if (owner.workId != null)
          for (final VideoMetadataImageKind kind in lockedWorkKinds) kind.name,
      };
      final Map<(String, String, String), String> existingLocalPaths =
          <(String, String, String), String>{
            for (final VideoMetadataImageRow row in existing)
              if (rootRegistry.tryResolveNullable(row.localPath)
                  case final String localPath when localPath.isNotEmpty)
                (row.provider, row.kind, row.remoteUrl): localPath,
          };
      final Map<VideoMetadataImageKind, int> positions =
          <VideoMetadataImageKind, int>{};
      for (final VideoMetadataImageRow row in existing) {
        if (!lockedKindNames.contains(row.kind)) continue;
        rows.add(
          VideoMetadataImagesCompanion.insert(
            workId: Value<int?>(owner.workId),
            seasonId: Value<int?>(owner.seasonId),
            episodeId: Value<int?>(owner.episodeId),
            provider: row.provider,
            kind: row.kind,
            position: Value<int>(row.position),
            language: Value<String?>(row.language),
            remoteUrl: row.remoteUrl,
            localPath: Value<StoredPath?>(row.localPath),
            rating: Value<double?>(row.rating),
            voteCount: Value<int?>(row.voteCount),
            updatedAt: row.updatedAt,
          ),
        );
      }
      for (final VideoMetadataImage image in owned.value) {
        if (lockedKindNames.contains(image.kind.name)) continue;
        final int position = positions.update(
          image.kind,
          (int value) => value + 1,
          ifAbsent: () => 0,
        );
        rows.add(
          VideoMetadataImagesCompanion.insert(
            workId: Value<int?>(owner.workId),
            seasonId: Value<int?>(owner.seasonId),
            episodeId: Value<int?>(owner.episodeId),
            provider: image.provider.name,
            kind: image.kind.name,
            position: Value<int>(position),
            language: Value<String?>(image.language),
            remoteUrl: image.url,
            localPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(
                localPathByRemoteUrl[image.url] ??
                    existingLocalPaths[(
                      image.provider.name,
                      image.kind.name,
                      image.url,
                    )],
              ),
            ),
            rating: Value<double?>(image.voteAverage),
            voteCount: Value<int?>(image.voteCount),
            updatedAt: now,
          ),
        );
      }
    }
    await database.replaceVideoMetadataImagesOf(owners, rows);
  }

  /// [preserveExisting] 为 true 时只补写不存在的行（见
  /// [apply] 的 `preserveExistingLegacyProjection`）。
  Future<void> _writeLegacyProjection(
    VideoSourceScrapeWork localWork,
    VideoMetadataWork metadata,
    Map<String, VideoMetadataEpisode> episodeByBook, {
    required bool preserveExisting,
  }) async {
    final DateTime scrapedAt = DateTime.now();
    final MediaCollectionRow? collection = localWork.collection;
    if (collection == null) {
      final String bookUid = localWork.members.single.bookUid;
      if (preserveExisting &&
          await database.getVideoScrapeMeta(bookUid) != null) {
        return;
      }
      await database.upsertVideoScrapeMeta(
        _bookProjection(bookUid, metadata, scrapedAt),
      );
      return;
    }
    final bool keepCollectionRow =
        preserveExisting &&
        await database.getCollectionScrapeMeta(collection.id) != null;
    if (!keepCollectionRow) {
      await database.upsertCollectionScrapeMeta(
        _collectionProjection(collection.id, metadata, scrapedAt),
      );
    }
    final List<VideoBookRow> bound = <VideoBookRow>[
      for (final VideoBookRow book in localWork.members)
        if (episodeByBook.containsKey(book.bookUid)) book,
    ];
    if (bound.isEmpty) return;
    final Map<String, VideoScrapeMetaRow> previousByBook = await database
        .getVideoScrapeMetaForBooks(
          bound.map((VideoBookRow book) => book.bookUid),
        );
    final List<VideoScrapeMetaCompanion> rows = <VideoScrapeMetaCompanion>[];
    final Map<String, String> renamed = <String, String>{};
    for (final VideoBookRow book in bound) {
      final VideoMetadataEpisode episode = episodeByBook[book.bookUid]!;
      final VideoScrapeMetaRow? previous = previousByBook[book.bookUid];
      if (preserveExisting && previous != null) continue;
      rows.add(_episodeProjection(book.bookUid, episode, metadata, scrapedAt));
      final String episodeTitle = episode.title.trim();
      if (episodeTitle.isNotEmpty &&
          episodeTitle != book.title &&
          episodeTitle != metadata.title &&
          (_isImportedFilenameTitle(book) ||
              (previous?.episodeNumber != null &&
                  previous!.title.trim() == book.title.trim()))) {
        // MoviePilot 会整理磁盘文件名；Fushi 明确不移动用户媒体，所以只把
        // provider 的真实分集名投影到 VideoBook 展示标题。用户手动改过的标题
        // 不满足“原始文件 stem/上一版刮削标题”判据，永远保留。
        renamed[book.bookUid] = episodeTitle;
      }
    }
    await database.upsertVideoScrapeMetas(rows);
    if (renamed.isNotEmpty) await database.updateVideoBookTitles(renamed);
  }

  static CollectionScrapeMetaCompanion _collectionProjection(
    int collectionId,
    VideoMetadataWork metadata,
    DateTime scrapedAt,
  ) => CollectionScrapeMetaCompanion.insert(
    collectionId: Value<int>(collectionId),
    source: metadata.provider.name,
    subjectId: _projectedSubjectId(metadata),
    title: metadata.title,
    originalTitle: Value<String?>(metadata.originalTitle),
    summary: Value<String?>(metadata.plot),
    airDate: Value<String?>(metadata.premiered),
    rating: Value<double?>(metadata.rating),
    ratingCount: Value<int?>(metadata.ratingVotes),
    episodeCount: Value<int?>(metadata.episodeCount),
    tagsJson: Value<String?>(_projectedTags(metadata)),
    infoboxJson: Value<String?>(_legacyInfobox(metadata)),
    backdropPath: const Value<StoredPath?>(null),
    detailUrl: Value<String?>(_detailUrl(metadata)),
    scrapedAt: scrapedAt,
  );

  static VideoScrapeMetaCompanion _episodeProjection(
    String bookUid,
    VideoMetadataEpisode episode,
    VideoMetadataWork metadata,
    DateTime scrapedAt,
  ) => VideoScrapeMetaCompanion.insert(
    bookUid: bookUid,
    source: metadata.provider.name,
    subjectId:
        _primaryIdFrom(episode.ids, preferred: metadata.provider.name)?.value ??
        _projectedSubjectId(metadata),
    title: episode.title,
    summary: Value<String?>(episode.plot),
    airDate: Value<String?>(episode.airDate),
    rating: Value<double?>(episode.rating),
    episodeNumber: Value<int?>(episode.episodeNumber),
    detailUrl: Value<String?>(_detailUrl(metadata)),
    scrapedAt: scrapedAt,
  );

  static VideoScrapeMetaCompanion _bookProjection(
    String bookUid,
    VideoMetadataWork metadata,
    DateTime scrapedAt,
  ) => VideoScrapeMetaCompanion.insert(
    bookUid: bookUid,
    source: metadata.provider.name,
    subjectId: _projectedSubjectId(metadata),
    title: metadata.title,
    originalTitle: Value<String?>(metadata.originalTitle),
    summary: Value<String?>(metadata.plot),
    airDate: Value<String?>(metadata.premiered),
    rating: Value<double?>(metadata.rating),
    ratingCount: Value<int?>(metadata.ratingVotes),
    episodeCount: Value<int?>(metadata.episodeCount),
    tagsJson: Value<String?>(_projectedTags(metadata)),
    infoboxJson: Value<String?>(_legacyInfobox(metadata)),
    detailUrl: Value<String?>(_detailUrl(metadata)),
    scrapedAt: scrapedAt,
  );

  static String _projectedSubjectId(VideoMetadataWork metadata) =>
      _primaryId(metadata)?.value ?? metadata.title;

  static String? _projectedTags(VideoMetadataWork metadata) =>
      metadata.genres.isEmpty && metadata.keywords.isEmpty
      ? null
      : jsonEncode(<Map<String, Object?>>[
          for (final String value in <String>{
            ...metadata.genres,
            ...metadata.keywords,
          })
            <String, Object?>{'name': value},
        ]);

  /// 卡片 (季, 集) → 成员文件。优先级：用户钉死（UserVerified，[userVerifiedBooks]）
  /// > 显式指定的季集号（[episodeOverrides]，如媒体服务器当前有效分集 / 外部绑定）
  /// > 其余按文件名解析的行 > 季号只是暂按的（[tentativeBooks]，见 `judgeVideoSeasons`）；
  /// 同一级先到先得，一集只能有一本书。再把一文件多集的额外键补进去
  /// （同样先到先得，不抢别的文件的主集）。
  ///
  /// 同一级里几个文件抢一集时，[incumbents]（`(季, 集) → 现在绑着它的文件`）优先：合集里多放
  /// 进一个版本，不该按排列顺序把原来那个挤掉。
  static Map<(int, int), VideoBookRow> localEpisodeBooks(
    Iterable<VideoBookRow> books,
    Map<String, (int, int)> episodeOverrides,
    AnidbAdditionalEpisodeBindings additionalEpisodeBindings, {
    required AssignedDirectorySeasons directorySeasons,
    Map<String, (int, int)?>? precomputedLocalKeys,
    Set<String> userVerifiedBooks = const <String>{},
    Set<String> verifiedBooks = const <String>{},
    Set<String> tentativeBooks = const <String>{},
    Set<String> unplacedBooks = const <String>{},
    Map<(int, int), String> incumbents = const <(int, int), String>{},
  }) {
    final Map<(int, int), VideoBookRow> result = <(int, int), VideoBookRow>{};
    final List<List<VideoBookRow>> ranks = <List<VideoBookRow>>[
      for (int rank = 0; rank < 5; rank++) <VideoBookRow>[],
    ];
    (int, int)? keyOf(VideoBookRow book) {
      if (episodeOverrides.containsKey(book.bookUid)) {
        return episodeOverrides[book.bookUid];
      }
      if (precomputedLocalKeys != null &&
          precomputedLocalKeys.containsKey(book.bookUid)) {
        return precomputedLocalKeys[book.bookUid];
      }
      return localEpisodeKeyFor(book, episodeOverrides, directorySeasons)?.key;
    }

    bool holds(VideoBookRow book) => incumbents[keyOf(book)] == book.bookUid;
    for (final VideoBookRow book in books) {
      if (unplacedBooks.contains(book.bookUid)) continue;
      ranks[userVerifiedBooks.contains(book.bookUid)
              ? 0
              : verifiedBooks.contains(book.bookUid)
              ? 1
              : tentativeBooks.contains(book.bookUid) && !holds(book)
              ? 4
              : episodeOverrides.containsKey(book.bookUid)
              ? 2
              : 3]
          .add(book);
    }
    // 一文件多集里核对过、现在就绑着的额外集，与主集一样不让给后放进来的文件。
    void placeVerifiedExtras() {
      for (final VideoBookRow book in books) {
        additionalEpisodeBindings[book.bookUid]?.forEach((
          (int, int) key,
          AnidbEpisodeXref xref,
        ) {
          if (incumbents[key] == book.bookUid &&
              isVerifiedVideoMatchRating(xref.matchRating)) {
            result.putIfAbsent(key, () => book);
          }
        });
      }
    }

    for (final (int index, List<VideoBookRow> rank) in ranks.indexed) {
      if (index == 2) placeVerifiedExtras();
      final Map<(int, int), VideoBookRow> taken = <(int, int), VideoBookRow>{};
      for (final VideoBookRow book in rank) {
        final (int, int)? key = keyOf(book);
        if (key == null) continue;
        if (!taken.containsKey(key) || incumbents[key] == book.bookUid) {
          taken[key] = book;
        }
      }
      taken.forEach(
        ((int, int) key, VideoBookRow book) =>
            result.putIfAbsent(key, () => book),
      );
    }
    for (final VideoBookRow book in books) {
      final Map<(int, int), AnidbEpisodeXref>? extra =
          additionalEpisodeBindings[book.bookUid];
      if (extra == null) continue;
      for (final (int, int) key in extra.keys) {
        result.putIfAbsent(key, () => book);
      }
    }
    return result;
  }

  static bool _isImportedFilenameTitle(VideoBookRow book) {
    final String stem = p
        .basenameWithoutExtension(rootRegistry.localPathOrEmpty(book.videoPath))
        .trim();
    return stem.isNotEmpty &&
        stem.toLowerCase() == book.title.trim().toLowerCase();
  }

  static List<VideoMetadataId> _uniqueIds(Iterable<VideoMetadataId> ids) {
    final Map<String, VideoMetadataId> result = <String, VideoMetadataId>{};
    for (final VideoMetadataId id in ids) {
      final String type = id.type.trim().toLowerCase();
      final String value = id.value.trim();
      if (type.isNotEmpty && value.isNotEmpty) {
        result[type] = id.copyWith(type: type, value: value);
      }
    }
    return result.values.toList();
  }

  static String _creditKind(VideoMetadataCreditKind kind) => switch (kind) {
    VideoMetadataCreditKind.voiceActor => 'voice_actor',
    _ => kind.name,
  };

  /// 人物行主键（`person:<provider>:<id>` / 按名字摘要），与 apply 写
  /// `video_metadata_people` 时用的同一把键——人物照片落地要按它回写 `profilePath`。
  static String personKeyFor(VideoMetadataPerson person) => _personKey(person);

  static String _personKey(VideoMetadataPerson person) {
    final VideoMetadataId? id = _primaryIdFrom(person.ids);
    return id == null
        ? 'person:name:${_digest(TitleNormalizer.normalize(person.name))}'
        : 'person:${id.type.toLowerCase()}:${id.value}';
  }

  static String _characterKey(VideoMetadataCharacter character) {
    final VideoMetadataId? id = _primaryIdFrom(character.ids);
    return id == null
        ? 'character:name:${_digest(TitleNormalizer.normalize(character.name))}'
        : 'character:${id.type.toLowerCase()}:${id.value}';
  }

  static VideoMetadataId? _primaryId(VideoMetadataWork work) =>
      _primaryIdFrom(work.ids, preferred: work.provider.name);

  static VideoMetadataId? _primaryIdFrom(
    Iterable<VideoMetadataId> ids, {
    String? preferred,
  }) {
    final List<VideoMetadataId> values = ids.toList();
    if (preferred != null) {
      final String normalizedPreferred = preferred.trim().toLowerCase();
      for (final VideoMetadataId id in values) {
        if (id.type.trim().toLowerCase() == normalizedPreferred) return id;
      }
    }
    for (final VideoMetadataId id in values) {
      if (id.isDefault) return id;
    }
    return values.firstOrNull;
  }

  static String? _detailUrl(VideoMetadataWork work) {
    final VideoMetadataId? id = _primaryId(work);
    if (id == null) return null;
    return switch (work.provider) {
      VideoMetadataProviderKind.local => null,
      VideoMetadataProviderKind.anidb => 'https://anidb.net/anime/${id.value}',
      VideoMetadataProviderKind.mal =>
        'https://myanimelist.net/anime/${id.value}',
      VideoMetadataProviderKind.tmdb =>
        'https://www.themoviedb.org/${work.kind.name}/${id.value}',
      VideoMetadataProviderKind.bangumi => 'https://bgm.tv/subject/${id.value}',
      VideoMetadataProviderKind.anilist =>
        'https://anilist.co/anime/${id.value}',
      VideoMetadataProviderKind.douban =>
        'https://movie.douban.com/subject/${id.value}/',
      VideoMetadataProviderKind.fanart => null,
      // 服务器网页地址带登录态、换线路就变，不落库。
      VideoMetadataProviderKind.mediaserver => null,
    };
  }

  static String? _legacyInfobox(VideoMetadataWork work) {
    final List<Map<String, String>> values = <Map<String, String>>[
      if (work.studios.isNotEmpty)
        <String, String>{'key': 'Studio', 'value': work.studios.join(' / ')},
      if (work.countries.isNotEmpty)
        <String, String>{'key': 'Country', 'value': work.countries.join(' / ')},
      if (work.runtimeMinutes != null)
        <String, String>{
          'key': 'Runtime',
          'value': '${work.runtimeMinutes} min',
        },
      if (work.contentRating != null)
        <String, String>{'key': 'Certification', 'value': work.contentRating!},
    ];
    return values.isEmpty ? null : jsonEncode(values);
  }

  static String _extraKey(VideoMetadataExtra extra) {
    final String provider = extra.provider?.name ?? 'online';
    final String value =
        extra.providerVideoId ??
        sha1.convert(utf8.encode(extra.remoteUrl ?? extra.title)).toString();
    return '$provider:$value';
  }

  static String _extraKind(VideoMetadataExtraKind kind) => switch (kind) {
    VideoMetadataExtraKind.behindTheScenes => 'behind_the_scenes',
    VideoMetadataExtraKind.deletedScene => 'deleted_scene',
    _ => kind.name,
  };

  static String _digest(String value) =>
      sha1.convert(utf8.encode(value)).toString();
}

/// 刮削资料从属行的一个归属：作品、季、集三选一。
final class _RowOwner {
  const _RowOwner.work(int id) : workId = id, seasonId = null, episodeId = null;
  const _RowOwner.season(int id)
    : workId = null,
      seasonId = id,
      episodeId = null;
  const _RowOwner.episode(int id)
    : workId = null,
      seasonId = null,
      episodeId = id;

  final int? workId;
  final int? seasonId;
  final int? episodeId;

  /// `video_metadata_provider_identities.identity_key` 的前缀。
  String get identityPrefix => workId != null
      ? 'work:$workId'
      : seasonId != null
      ? 'season:$seasonId'
      : 'episode:$episodeId';

  static VideoMetadataOwners ownersOf(Iterable<_RowOwner> owners) =>
      VideoMetadataOwners(
        workIds: <int>{for (final _RowOwner o in owners) ?o.workId},
        seasonIds: <int>{for (final _RowOwner o in owners) ?o.seasonId},
        episodeIds: <int>{for (final _RowOwner o in owners) ?o.episodeId},
      );

  @override
  bool operator ==(Object other) =>
      other is _RowOwner &&
      other.workId == workId &&
      other.seasonId == seasonId &&
      other.episodeId == episodeId;

  @override
  int get hashCode => Object.hash(workId, seasonId, episodeId);
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull {
    final Iterator<T> iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}
