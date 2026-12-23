/// 从 Drift 表反向装载 [VideoMetadataWork]。
///
/// 这是 `VideoMetadataDatabaseStore.apply` 的逆操作：apply 把领域模型拆进
/// works / seasons / episodes / provider_identities / terms / credits+people+
/// characters / images / extras 九张表，这里整批读回（每张表一条语句）拼成作品。互联 host 用它
/// 把已刮好的资料整块搬上 wire（spec `2026-09-12-interconnect-scrape-metadata.md`
/// §1.2）。
///
/// 已知不可逆之处（apply 写了但读不回来、或模型有字段而 DB 没列）集中记在
/// [loadVideoMetadataWork] 的文档里，改 schema 前先看那份清单。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';

/// 把 [row] 及其全部子表装载成领域模型；作品还没有可用的 provider 身份时返回 null。
///
/// - `provider`：取 work 级主身份（`isPrimary`）的 provider；没有主身份取第一条
///   身份。一条可用身份都没有（扫描器写的 `local` 骨架 / 没有 uniqueid 的 NFO）
///   是合法的「还没刮削」状态，不是元数据条目——返回 null，不抛：以前抛
///   [StateError] 让互联 host 每轮同步都往用户的错误日志里记一条（spec
///   `2026-09-12-interconnect-scrape-metadata.md` §93：骨架不上 wire）。
/// - `kind`：`row.mediaType`；非法值是真损坏，抛 [StateError]。
///
/// 与 apply 的差异清单（读回来的东西和当初写进去的不一样）：
/// 1. `aliases` / `seasonCount` / `episodeCount`：`VideoMetadataWorks` 没这三列，
///    读回恒为空 / null（`episodeCount` 只进了旧投影 `collection_scrape_meta`）。
/// 2. `rawPayload`：进的是 `video_metadata_raw_snapshots`，这里不读（本来就不
///    上 wire）。
/// 3. `VideoMetadataId.isDefault`：apply 不存它，存的是「type == 主 provider」
///    算出来的 `isPrimary`；读回用 `isPrimary` 回填。id 的 type 被 apply 小写、
///    value 被 trim。
/// 4. terms：apply 按 `TitleNormalizer` 归一化去重，同一种类里归一化后相同的词
///    只剩第一条；`name` 保留原文。
/// 5. credits：apply 把 `roleName ?? character.name ?? ''` 写进 `roleName` 列，
///    所以原本 null 的 roleName 读回变成角色名；按 (person, kind, roleName) 去重。
///    `VideoMetadataPerson.id` / `VideoMetadataCharacter.id` 没列，读回 null
///    （`VideoMetadataCharacter.originalName` 自 v119 有列，照读）。人物 / 角色的 ids
///    是跨作品累积合并的（`_mergeEntityIdentities`），可能比当初这一部作品给
///    的多。
/// 6. images：`likes` / `seasonNumber` / `episodeNumber` 没列，读回 null；
///    `rating` ← `voteAverage`。DB 按 (kind, position) 排序，所以跨图种的原始
///    交错顺序丢失、同图种内顺序保留。被字段锁保住的旧图行会照读出来。
/// 7. extras：只有 `remoteUrl != null` 的在线附件进了库；本地附件
///    （`sourceKind == 'local'`，绑 host 自己的 bookUid）对客户端没意义，这里
///    不读。
/// 8. seasons / episodes：DB 的 `title` 可空，模型必填——读回 `?? ''`；
///    `VideoMetadataSeasons.endDate` 列模型没有，读不回。
/// 9. `lockedFields` / `updatedAt`：模型没有，由 wire entry 另行携带。
Future<VideoMetadataWork?> loadVideoMetadataWork(
  FushiDatabase db,
  VideoMetadataWorkRow row,
) async {
  final VideoMetadataWorkLoad load = (await loadVideoMetadataWorks(
    db,
    <VideoMetadataWorkRow>[row],
  )).single;
  final StateError? damaged = load.damaged;
  if (damaged != null) throw damaged;
  return load.work;
}

/// 一部作品的装载结果（[loadVideoMetadataWorks]）。
final class VideoMetadataWorkLoad {
  const VideoMetadataWorkLoad._(
    this.row, {
    this.work,
    this.lookup,
    this.damaged,
  });

  final VideoMetadataWorkRow row;

  /// null = 没有可用身份（还没刮削），或 [damaged]。
  final VideoMetadataWork? work;

  /// 主身份对应的 lookup，见 [videoMetadataLookupOf]。
  final VideoMetadataLookup? lookup;

  /// 行本身是坏的（mediaType 不在枚举里）。只影响这一部，不拖累整批。
  final StateError? damaged;
}

/// 整批装载 [rows] 及其全部子表，结果与 [rows] 一一对应、同序；每部的语义见
/// [loadVideoMetadataWork]。
///
/// 从属表由 [FushiDatabase.getVideoMetadataWorkGraphRows] 各读一次，人物 / 角色在整批
/// 里共用一份模型：语句数与作品数、集数、演职员数无关。
Future<List<VideoMetadataWorkLoad>> loadVideoMetadataWorks(
  FushiDatabase db,
  List<VideoMetadataWorkRow> rows,
) async {
  if (rows.isEmpty) return const <VideoMetadataWorkLoad>[];
  final _WorkAssembler assembler = _WorkAssembler(
    await db.getVideoMetadataWorkGraphRows(<int>[
      for (final VideoMetadataWorkRow row in rows) row.id,
    ]),
  );
  return <VideoMetadataWorkLoad>[
    for (final VideoMetadataWorkRow row in rows) assembler.load(row),
  ];
}

/// 按 workId 取主身份对应的 lookup（判据见 [videoMetadataLookupOf]）；作品不存在返回
/// null。
Future<VideoMetadataLookup?> lookupOfWork(FushiDatabase db, int workId) async {
  final VideoMetadataWorkRow? row = await db.getVideoMetadataWorkById(workId);
  return row == null
      ? null
      : videoMetadataLookupOf(
          row,
          await db.getVideoMetadataProviderIdentities(workId: workId),
        );
}

/// 作品 [row] 的主身份对应的 lookup：没有主身份、provider 非法或为 `fanart` /
/// `mediaserver`（服务器自带资料，没有能「按已确认身份续刮」的 provider）、mediaType
/// 非法都返回 null。
VideoMetadataLookup? videoMetadataLookupOf(
  VideoMetadataWorkRow row,
  List<VideoMetadataProviderIdentityRow> identities,
) {
  final VideoMetadataProviderIdentityRow? identity = identities
      .where((VideoMetadataProviderIdentityRow value) => value.isPrimary)
      .firstOrNull;
  if (identity == null) return null;
  final VideoMetadataProviderKind? provider = VideoMetadataProviderKind.values
      .asNameMap()[identity.provider];
  final VideoMetadataMediaKind? kind = VideoMetadataMediaKind.values
      .asNameMap()[row.mediaType];
  if (provider == null ||
      provider == VideoMetadataProviderKind.fanart ||
      provider == VideoMetadataProviderKind.mediaserver ||
      kind == null) {
    return null;
  }
  return VideoMetadataLookup(
    provider: provider,
    externalId: identity.externalId,
    mediaKind: kind,
    episodeGroupId: row.episodeGroupId,
  );
}

// ─── 组装 ────────────────────────────────────────────────────────────

/// 把一批作品的从属行（[VideoMetadataWorkGraphRows]）拼成领域模型。只算不查库。
final class _WorkAssembler {
  _WorkAssembler(this._graph);

  final VideoMetadataWorkGraphRows _graph;
  final Map<String, VideoMetadataPerson?> _people =
      <String, VideoMetadataPerson?>{};
  final Map<String, VideoMetadataCharacter?> _characters =
      <String, VideoMetadataCharacter?>{};

  VideoMetadataWorkLoad load(VideoMetadataWorkRow row) {
    final VideoMetadataMediaKind? kind = VideoMetadataMediaKind.values
        .asNameMap()[row.mediaType];
    if (kind == null) {
      return VideoMetadataWorkLoad._(
        row,
        damaged: StateError('work ${row.id} 的 mediaType 非法: ${row.mediaType}'),
      );
    }
    final List<VideoMetadataProviderIdentityRow> identities =
        _graph.identitiesByWork[row.id] ??
        const <VideoMetadataProviderIdentityRow>[];
    // 身份组内按 isPrimary DESC 排：主身份在最前。
    final VideoMetadataProviderIdentityRow? primary = identities.firstOrNull;
    final VideoMetadataProviderKind? provider = primary == null
        ? null
        : VideoMetadataProviderKind.values.asNameMap()[primary.provider];
    if (provider == null) return VideoMetadataWorkLoad._(row);
    final Map<String, List<String>> terms = <String, List<String>>{};
    for (final VideoMetadataTermRow term
        in _graph.termsByWork[row.id] ?? const <VideoMetadataTermRow>[]) {
      terms.putIfAbsent(term.kind, () => <String>[]).add(term.name);
    }
    return VideoMetadataWorkLoad._(
      row,
      lookup: videoMetadataLookupOf(row, identities),
      work: VideoMetadataWork(
        provider: provider,
        kind: kind,
        title: row.title,
        originalTitle: row.originalTitle,
        tagline: row.tagline,
        year: row.year,
        premiered: row.premiereDate,
        endDate: row.endDate,
        plot: row.overview,
        rating: row.rating,
        ratingVotes: row.ratingCount,
        runtimeMinutes: row.runtimeMinutes,
        contentRating: row.contentRating,
        status: row.status,
        originalLanguage: row.originalLanguage,
        homepage: row.homepage,
        episodeGroupId: row.episodeGroupId,
        genres: terms['genre'] ?? const <String>[],
        studios: terms['studio'] ?? const <String>[],
        countries: terms['country'] ?? const <String>[],
        keywords: terms['keyword'] ?? const <String>[],
        ids: _idsOf(identities),
        credits: _creditsOf(_graph.creditsByWork[row.id]),
        images: _imagesOf(_graph.imagesByWork[row.id]),
        seasons: <VideoMetadataSeason>[
          for (final VideoMetadataSeasonRow season
              in _graph.seasonsByWork[row.id] ??
                  const <VideoMetadataSeasonRow>[])
            _season(season),
        ],
        extras: _extrasOf(_graph.extrasByWork[row.id]),
      ),
    );
  }

  VideoMetadataSeason _season(VideoMetadataSeasonRow season) =>
      VideoMetadataSeason(
        seasonNumber: season.seasonNumber,
        title: season.title ?? '',
        plot: season.overview,
        airDate: season.premiereDate,
        year: season.year,
        episodeCount: season.episodeCount,
        rating: season.rating,
        ids: _idsOf(_graph.identitiesBySeason[season.id]),
        images: _imagesOf(_graph.imagesBySeason[season.id]),
        episodes: <VideoMetadataEpisode>[
          for (final VideoMetadataEpisodeRow episode
              in _graph.episodesBySeason[season.id] ??
                  const <VideoMetadataEpisodeRow>[])
            _episode(season.seasonNumber, episode),
        ],
      );

  VideoMetadataEpisode _episode(
    int seasonNumber,
    VideoMetadataEpisodeRow episode,
  ) => VideoMetadataEpisode(
    seasonNumber: seasonNumber,
    episodeNumber: episode.episodeNumber,
    title: episode.title ?? '',
    plot: episode.overview,
    airDate: episode.airDate,
    year: episode.year,
    absoluteNumber: episode.absoluteNumber,
    rating: episode.rating,
    ratingVotes: episode.ratingCount,
    runtimeMinutes: episode.runtimeMinutes,
    ids: _idsOf(_graph.identitiesByEpisode[episode.id]),
    credits: _creditsOf(_graph.creditsByEpisode[episode.id]),
    images: _imagesOf(_graph.imagesByEpisode[episode.id]),
  );

  /// 一个 owner（work 或 episode）的职员表。kind 不认识、或人物行被级联删掉（理论上
  /// 不会——credits 引用它们）的条目跳过；角色行没了只丢角色。
  List<VideoMetadataCredit> _creditsOf(
    List<VideoMetadataCreditRow>? rows,
  ) => <VideoMetadataCredit>[
    for (final VideoMetadataCreditRow credit
        in rows ?? const <VideoMetadataCreditRow>[])
      if ((_creditKindOf(credit.creditKind), _person(credit.personKey)) case (
        final VideoMetadataCreditKind kind,
        final VideoMetadataPerson person,
      ))
        VideoMetadataCredit(
          kind: kind,
          person: person,
          character: switch (credit.characterKey) {
            null => null,
            final String key => _character(key),
          },
          language: credit.language,
          roleName: credit.roleName.isEmpty ? null : credit.roleName,
          department: credit.department,
          job: credit.job,
          providerCreditId: credit.providerCreditId,
          order: credit.sortOrder,
        ),
  ];

  VideoMetadataPerson? _person(String key) => _people.putIfAbsent(key, () {
    final VideoMetadataPersonRow? row = _graph.cast.people[key];
    if (row == null) return null;
    return VideoMetadataPerson(
      name: row.name,
      originalName: row.originalName,
      biography: row.biography,
      birthday: row.birthday,
      deathday: row.deathday,
      gender: row.gender,
      placeOfBirth: row.placeOfBirth,
      profileUrl: row.profileUrl,
      ids: _idsOf(_graph.cast.personIdentities[key]),
    );
  });

  VideoMetadataCharacter? _character(String key) =>
      _characters.putIfAbsent(key, () {
        final VideoMetadataCharacterRow? row = _graph.cast.characters[key];
        if (row == null) return null;
        return VideoMetadataCharacter(
          name: row.name,
          originalName: row.originalName,
          description: row.description,
          imageUrl: row.imageUrl,
          ids: _idsOf(_graph.cast.characterIdentities[key]),
        );
      });
}

// ─── 行 → 模型 ───────────────────────────────────────────────────────

List<VideoMetadataId> _idsOf(List<VideoMetadataProviderIdentityRow>? rows) =>
    <VideoMetadataId>[
      for (final VideoMetadataProviderIdentityRow row
          in rows ?? const <VideoMetadataProviderIdentityRow>[])
        VideoMetadataId(
          type: row.provider,
          value: row.externalId,
          isDefault: row.isPrimary,
        ),
    ];

/// provider / kind 列值不在枚举内的图行跳过（历史 provider 只读兼容）。
List<VideoMetadataImage> _imagesOf(List<VideoMetadataImageRow>? rows) =>
    <VideoMetadataImage>[
      for (final VideoMetadataImageRow row
          in rows ?? const <VideoMetadataImageRow>[])
        if ((
              VideoMetadataImageKind.values.asNameMap()[row.kind],
              VideoMetadataProviderKind.values.asNameMap()[row.provider],
            )
            case (
              final VideoMetadataImageKind kind,
              final VideoMetadataProviderKind provider,
            ))
          VideoMetadataImage(
            kind: kind,
            url: row.remoteUrl,
            provider: provider,
            language: row.language,
            voteAverage: row.rating,
            voteCount: row.voteCount,
          ),
    ];

/// 只读在线附件；kind 列值不在枚举内的行跳过。
List<VideoMetadataExtra> _extrasOf(List<VideoMetadataExtraRow>? rows) =>
    <VideoMetadataExtra>[
      for (final VideoMetadataExtraRow row
          in rows ?? const <VideoMetadataExtraRow>[])
        if (row.sourceKind == 'online')
          if (_extraKindOf(row.kind) case final VideoMetadataExtraKind kind)
            VideoMetadataExtra(
              kind: kind,
              title: row.title,
              provider: row.provider == null
                  ? null
                  : VideoMetadataProviderKind.values.asNameMap()[row.provider!],
              providerVideoId: row.providerVideoId,
              site: row.site,
              remoteUrl: row.remoteUrl,
              thumbnailUrl: row.thumbnailUrl,
              durationMs: row.durationMs,
              official: row.official,
              language: row.language,
              publishedAt: row.publishedAt,
              order: row.sortOrder,
            ),
    ];

/// `_creditKind` 的逆：`voice_actor` → [VideoMetadataCreditKind.voiceActor]，
/// 其余按枚举名。
VideoMetadataCreditKind? _creditKindOf(String value) => switch (value) {
  'voice_actor' => VideoMetadataCreditKind.voiceActor,
  _ => VideoMetadataCreditKind.values.asNameMap()[value],
};

/// `_extraKind` 的逆：snake_case 的两个值映回枚举，其余按枚举名。
VideoMetadataExtraKind? _extraKindOf(String value) => switch (value) {
  'behind_the_scenes' => VideoMetadataExtraKind.behindTheScenes,
  'deleted_scene' => VideoMetadataExtraKind.deletedScene,
  _ => VideoMetadataExtraKind.values.asNameMap()[value],
};
