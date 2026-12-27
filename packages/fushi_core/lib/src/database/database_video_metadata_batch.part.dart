part of 'database.dart';

/// 一批作品的全部从属行（[FushiDatabase.getVideoMetadataWorkGraphRows]）。
///
/// 每张从属表只读一次，按归属分好组；人物、角色和它们的身份不属于某部作品，整批
/// 共用一份。没有行的归属不出现在表里，取的时候用 `?? const []`。
class VideoMetadataWorkGraphRows {
  const VideoMetadataWorkGraphRows({
    required this.seasonsByWork,
    required this.episodesBySeason,
    required this.identitiesByWork,
    required this.identitiesBySeason,
    required this.identitiesByEpisode,
    required this.creditsByWork,
    required this.creditsByEpisode,
    required this.imagesByWork,
    required this.imagesBySeason,
    required this.imagesByEpisode,
    required this.termsByWork,
    required this.extrasByWork,
    required this.cast,
  });

  final Map<int, List<VideoMetadataSeasonRow>> seasonsByWork;
  final Map<int, List<VideoMetadataEpisodeRow>> episodesBySeason;
  final Map<int, List<VideoMetadataProviderIdentityRow>> identitiesByWork;
  final Map<int, List<VideoMetadataProviderIdentityRow>> identitiesBySeason;
  final Map<int, List<VideoMetadataProviderIdentityRow>> identitiesByEpisode;
  final Map<int, List<VideoMetadataCreditRow>> creditsByWork;
  final Map<int, List<VideoMetadataCreditRow>> creditsByEpisode;
  final Map<int, List<VideoMetadataImageRow>> imagesByWork;
  final Map<int, List<VideoMetadataImageRow>> imagesBySeason;
  final Map<int, List<VideoMetadataImageRow>> imagesByEpisode;
  final Map<int, List<VideoMetadataTermRow>> termsByWork;
  final Map<int, List<VideoMetadataExtraRow>> extrasByWork;

  /// 上面全部 credits 引用到的人物与角色。
  final VideoMetadataCastRows cast;
}

/// 一批人物 / 角色和各自的 provider 身份（[FushiDatabase.getVideoMetadataCastRows]）。
/// 行已不在的键不出现。
class VideoMetadataCastRows {
  const VideoMetadataCastRows({
    required this.people,
    required this.characters,
    required this.personIdentities,
    required this.characterIdentities,
  });

  final Map<String, VideoMetadataPersonRow> people;
  final Map<String, VideoMetadataCharacterRow> characters;
  final Map<String, List<VideoMetadataProviderIdentityRow>> personIdentities;
  final Map<String, List<VideoMetadataProviderIdentityRow>> characterIdentities;
}

/// 一季和它的分集（[FushiDatabase.getVideoMetadataSeasonsWithEpisodes]）。
typedef VideoMetadataSeasonEpisodes = ({
  VideoMetadataSeasonRow season,
  List<VideoMetadataEpisodeRow> episodes,
});

/// 视频资料表的**批量读口**：按一个键集合一条语句取齐，结果按键分组，组内排序与
/// 对应的单条读口（`getVideoMetadata*` / `getMediaImagesForBook` / …）相同。
///
/// 手里有一串键（合集成员、全部作品、一部作品的各季……）时用这里的，不要在循环里
/// `await` 单条读口：条数会随库增长，每条都要跨 isolate 往返一次。
/// `fushi_loop_db_reads` 规则（`packages/fushi_lints`）挡这种写法。
mixin _FushiDbVideoMetadataBatch
    on
        _$FushiDatabase,
        _FushiDbLibrary,
        _FushiDbPrefsMedia,
        _FushiDbVideoDomain {
  /// 合集 [collectionId] 的视频成员行，按合集内顺序；非视频成员、本机没有行的成员
  /// 不在里面。
  Future<List<VideoBookRow>> getCollectionVideoBooks(int collectionId) async {
    final List<String> uids = <String>[
      for (final MediaCollectionItemRow item in await getCollectionItems(
        collectionId,
      ))
        if (item.mediaType == MediaKind.video.dbValue) item.entryKey,
    ];
    final Map<String, VideoBookRow> rows = await videoBooksByUids(uids);
    return <VideoBookRow>[for (final String uid in uids) ?rows[uid]];
  }

  /// [ids] 这些合集行（同 [getMediaCollectionById]，不含虚拟合集），按 id 索引；没有的
  /// 不在表里。
  Future<Map<int, MediaCollectionRow>> getMediaCollectionsByIds(
    Iterable<int> ids,
  ) async => <int, MediaCollectionRow>{
    if (ids.isNotEmpty)
      for (final MediaCollectionRow row in await (select(
        mediaCollections,
      )..where(($MediaCollectionsTable t) => t.id.isInKeys(ids))).get())
        row.id: row,
  };

  /// [uids] 这些书行，按 `uid` 索引；没有的不在表里。
  Future<Map<String, EpubBookRow>> getEpubBooksByUids(
    Iterable<String> uids,
  ) async => <String, EpubBookRow>{
    if (uids.isNotEmpty)
      for (final EpubBookRow row in await (select(
        epubBooks,
      )..where(($EpubBooksTable t) => t.uid.isInIndexedKeys(uids))).get())
        row.uid: row,
  };

  /// [uids] 这些字幕书行，按 `uid` 索引；没有的不在表里。
  Future<Map<String, SrtBookRow>> getSrtBooksByUids(
    Iterable<String> uids,
  ) async => <String, SrtBookRow>{
    if (uids.isNotEmpty)
      for (final SrtBookRow row in await (select(
        srtBooks,
      )..where(($SrtBooksTable t) => t.uid.isInKeys(uids))).get())
        row.uid: row,
  };

  /// [bookUids] 各自的附加图，组内按 kind → position（同 [getMediaImagesForBook]）。
  Future<Map<String, List<MediaImageRow>>> getMediaImagesForBooks(
    Iterable<String> bookUids,
  ) => _rowsByOwner<MediaImages, MediaImageRow, String>(
    mediaImages,
    bookUids,
    mediaImages.bookUid.isInKeys,
    <Expression<Object>>[mediaImages.kind, mediaImages.position],
    (MediaImageRow row) => row.bookUid,
  );

  /// [entryKeys] 这些 [mediaType] 条目各自的附加图，组内按 kind → position
  /// （同 `getItemImages`）。
  Future<Map<String, List<ItemImageRow>>> getItemImagesForEntries(
    MediaKind mediaType,
    Iterable<String> entryKeys,
  ) => _rowsByOwner<ItemImages, ItemImageRow, String>(
    itemImages,
    entryKeys,
    (Iterable<String> keys) =>
        itemImages.mediaType.equals(mediaType.dbValue) &
        itemImages.entryKey.isInKeys(keys),
    <Expression<Object>>[itemImages.kind, itemImages.position],
    (ItemImageRow row) => row.entryKey,
  );

  /// [bookUids] 各自绑定的分集，组内按 season_id → 集号
  /// （同 `getVideoMetadataEpisodesByBook`）。
  Future<Map<String, List<VideoMetadataEpisodeRow>>>
  getVideoMetadataEpisodesOfBooks(Iterable<String> bookUids) =>
      _rowsByOwner<VideoMetadataEpisodes, VideoMetadataEpisodeRow, String>(
        videoMetadataEpisodes,
        bookUids,
        videoMetadataEpisodes.bookUid.isInKeys,
        <Expression<Object>>[
          videoMetadataEpisodes.seasonId,
          videoMetadataEpisodes.episodeNumber,
        ],
        (VideoMetadataEpisodeRow row) => row.bookUid,
      );

  /// 作品 [workId] 的各季与每季的分集，季按季号、集按集号。
  Future<List<VideoMetadataSeasonEpisodes>> getVideoMetadataSeasonsWithEpisodes(
    int workId,
  ) async =>
      (await getVideoMetadataSeasonsWithEpisodesOfWorks(<int>[
        workId,
      ]))[workId] ??
      const <VideoMetadataSeasonEpisodes>[];

  /// [workIds] 各自的各季与每季的分集，组内排序同
  /// [getVideoMetadataSeasonsWithEpisodes]；没有季的作品不在表里。
  Future<Map<int, List<VideoMetadataSeasonEpisodes>>>
  getVideoMetadataSeasonsWithEpisodesOfWorks(Iterable<int> workIds) async {
    final Map<int, List<VideoMetadataSeasonRow>> seasons =
        await _seasonsOfWorks(workIds);
    final Map<int, List<VideoMetadataEpisodeRow>> episodes =
        await _episodesOfSeasons(<int>[
          for (final List<VideoMetadataSeasonRow> rows in seasons.values)
            for (final VideoMetadataSeasonRow season in rows) season.id,
        ]);
    return <int, List<VideoMetadataSeasonEpisodes>>{
      for (final MapEntry<int, List<VideoMetadataSeasonRow>> work
          in seasons.entries)
        work.key: <VideoMetadataSeasonEpisodes>[
          for (final VideoMetadataSeasonRow season in work.value)
            (
              season: season,
              episodes:
                  episodes[season.id] ?? const <VideoMetadataEpisodeRow>[],
            ),
        ],
    };
  }

  /// [identities]（`(provider, externalId)`）各自确认的作品，取法同
  /// [getVideoMetadataWorkByProviderIdentity]（只认作品级身份，主身份在前、其余按
  /// identityKey）；没有的不在表里。
  Future<Map<(String, String), VideoMetadataWorkRow>>
  getVideoMetadataWorksByProviderIdentities(
    Iterable<(String, String)> identities,
  ) async {
    final Set<(String, String)> wanted = identities.toSet();
    if (wanted.isEmpty) return const <(String, String), VideoMetadataWorkRow>{};
    // 两列各按键集合筛（走 (provider, external_id) 索引），多出来的交叉组合在这里
    // 按成对的键去掉。
    final List<VideoMetadataProviderIdentityRow> rows =
        await (select(videoMetadataProviderIdentities)
              ..where(
                ($VideoMetadataProviderIdentitiesTable t) =>
                    t.workId.isNotNull() &
                    t.provider.isInKeys(<String>{
                      for (final (String provider, _) in wanted) provider,
                    }) &
                    t.externalId.isInKeys(<String>{
                      for (final (_, String externalId) in wanted) externalId,
                    }),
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
    final Map<(String, String), int> workIds = <(String, String), int>{};
    for (final VideoMetadataProviderIdentityRow row in rows) {
      final (String, String) key = (row.provider, row.externalId);
      if (wanted.contains(key)) workIds.putIfAbsent(key, () => row.workId!);
    }
    if (workIds.isEmpty) {
      return const <(String, String), VideoMetadataWorkRow>{};
    }
    final Map<int, VideoMetadataWorkRow> works = <int, VideoMetadataWorkRow>{
      for (final VideoMetadataWorkRow work
          in await (select(videoMetadataWorks)..where(
                ($VideoMetadataWorksTable t) =>
                    t.id.isInKeys(workIds.values.toSet()),
              ))
              .get())
        work.id: work,
    };
    return <(String, String), VideoMetadataWorkRow>{
      for (final MapEntry<(String, String), int> entry in workIds.entries)
        entry.key: ?works[entry.value],
    };
  }

  /// [workIds] 各自的 provider 身份，组内主身份在前、其余按 provider
  /// （同 `getVideoMetadataProviderIdentities`）。
  Future<Map<int, List<VideoMetadataProviderIdentityRow>>>
  getVideoMetadataIdentitiesOfWorks(Iterable<int> workIds) =>
      _identitiesByOwner<int>(
        workIds,
        videoMetadataProviderIdentities.workId.isInKeys,
        (VideoMetadataProviderIdentityRow row) => row.workId,
      );

  /// [seasonIds] 各自的 provider 身份，组内排序同 [getVideoMetadataIdentitiesOfWorks]。
  Future<Map<int, List<VideoMetadataProviderIdentityRow>>>
  getVideoMetadataIdentitiesOfSeasons(Iterable<int> seasonIds) =>
      _identitiesByOwner<int>(
        seasonIds,
        videoMetadataProviderIdentities.seasonId.isInKeys,
        (VideoMetadataProviderIdentityRow row) => row.seasonId,
      );

  /// [episodeIds] 各自的 provider 身份，组内排序同 [getVideoMetadataIdentitiesOfWorks]。
  Future<Map<int, List<VideoMetadataProviderIdentityRow>>>
  getVideoMetadataIdentitiesOfEpisodes(Iterable<int> episodeIds) =>
      _identitiesByOwner<int>(
        episodeIds,
        videoMetadataProviderIdentities.episodeId.isInKeys,
        (VideoMetadataProviderIdentityRow row) => row.episodeId,
      );

  /// 记下分集行 [episodeIds] 是哪一集，供之后（卡片可能换过编号）用 [findVideoEpisode] 找回。
  Future<Map<int, VideoEpisodeRef>> videoEpisodeRefs(
    Iterable<int> episodeIds,
  ) async {
    final Set<int> wanted = episodeIds.toSet();
    if (wanted.isEmpty) return const <int, VideoEpisodeRef>{};
    final Map<int, List<VideoMetadataProviderIdentityRow>> ids =
        await getVideoMetadataIdentitiesOfEpisodes(wanted);
    return <int, VideoEpisodeRef>{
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
                  videoMetadataEpisodes.id,
                  videoMetadataEpisodes.episodeNumber,
                  videoMetadataEpisodes.title,
                  videoMetadataSeasons.seasonNumber,
                  videoMetadataSeasons.workId,
                ])
                ..where(videoMetadataEpisodes.id.isInKeys(wanted)))
              .get())
        row.read(videoMetadataEpisodes.id)!: VideoEpisodeRef(
          workId: row.read(videoMetadataSeasons.workId)!,
          rowId: row.read(videoMetadataEpisodes.id)!,
          season: row.read(videoMetadataSeasons.seasonNumber)!,
          episode: row.read(videoMetadataEpisodes.episodeNumber)!,
          ids: <(String, String)>{
            for (final VideoMetadataProviderIdentityRow id
                in ids[row.read(videoMetadataEpisodes.id)!] ??
                    const <VideoMetadataProviderIdentityRow>[])
              (id.provider, id.externalId),
          },
          title: row.read(videoMetadataEpisodes.title),
        ),
    };
  }

  /// [ref] 那一集现在在卡片的哪里，见 [findVideoEpisodes]。
  Future<VideoEpisodePlace?> findVideoEpisode(VideoEpisodeRef ref) async =>
      (await findVideoEpisodes(<VideoEpisodeRef>[ref]))[ref.rowId];

  /// [refs] 各自现在在卡片的哪里（键是当时的行 id）：先按资料源的分集 id 认，认不出时看原来的
  /// 编号。原来的编号上已经是别的内容则为 null：资料源给的 id 不同（媒体服务器的不算，见
  /// [kMediaServerEpisodeIdProvider]），集名又对不上。
  Future<Map<int, VideoEpisodePlace?>> findVideoEpisodes(
    Iterable<VideoEpisodeRef> refs,
  ) async {
    final Map<int, List<VideoEpisodeRef>> byWork =
        <int, List<VideoEpisodeRef>>{};
    for (final VideoEpisodeRef ref in refs) {
      (byWork[ref.workId] ??= <VideoEpisodeRef>[]).add(ref);
    }
    final Map<int, VideoEpisodePlace?> places = <int, VideoEpisodePlace?>{};
    for (final MapEntry<int, List<VideoEpisodeRef>> work in byWork.entries) {
      final Map<int, (int, int)> keys = <int, (int, int)>{};
      final Map<int, String> titles = <int, String>{};
      for (final VideoMetadataSeasonEpisodes stored
          in await getVideoMetadataSeasonsWithEpisodes(work.key)) {
        for (final VideoMetadataEpisodeRow row in stored.episodes) {
          keys[row.id] = (stored.season.seasonNumber, row.episodeNumber);
          titles[row.id] = row.title?.trim() ?? '';
        }
      }
      final Map<int, Set<(String, String)>> ids = <int, Set<(String, String)>>{
        for (final MapEntry<int, List<VideoMetadataProviderIdentityRow>> row
            in (await getVideoMetadataIdentitiesOfEpisodes(keys.keys)).entries)
          row.key: <(String, String)>{
            for (final VideoMetadataProviderIdentityRow id in row.value)
              (id.provider, id.externalId),
          },
      };
      for (final VideoEpisodeRef ref in work.value) {
        places[ref.rowId] = _placeOf(ref, keys, ids, titles);
      }
    }
    return places;
  }

  static VideoEpisodePlace? _placeOf(
    VideoEpisodeRef ref,
    Map<int, (int, int)> keys,
    Map<int, Set<(String, String)>> ids,
    Map<int, String> titles,
  ) {
    final int? sameNumber = keys.entries
        .where((MapEntry<int, (int, int)> row) => row.value == ref.key)
        .firstOrNull
        ?.key;
    bool isSame(int rowId) => ids[rowId]?.any(ref.ids.contains) ?? false;
    if (sameNumber != null && isSame(sameNumber)) {
      return (rowId: sameNumber, key: ref.key);
    }
    final List<int> found = keys.keys.where(isSame).toList();
    if (found.length == 1) {
      return (rowId: found.single, key: keys[found.single]!);
    }
    final String title = ref.title?.trim() ?? '';
    if (title.isNotEmpty &&
        !isGenericVideoEpisodeTitle(title) &&
        titles[sameNumber] == title &&
        titles.values.where((String value) => value == title).length == 1) {
      return (rowId: sameNumber, key: ref.key);
    }
    final Set<String> providers = <String>{
      for (final (String provider, _) in ref.ids)
        if (provider != kMediaServerEpisodeIdProvider) provider,
    };
    final bool other =
        ids[sameNumber]?.any(
          ((String, String) id) => providers.contains(id.$1),
        ) ??
        false;
    return other ? null : (rowId: sameNumber, key: ref.key);
  }

  /// 把 [bookUid] 指定到 [picked] 那一集并立刻改绑，一个事务。[picked] 是用户挑选时卡片上的那
  /// 一集：挑的时候卡片可能被刮削换了编号，按内容找它现在的位置。那一集已经不在卡片上返回 false，
  /// 什么都不写。
  Future<bool> pinVideoEpisode({
    required String bookUid,
    required VideoEpisodeRef picked,
  }) => transaction(() async {
    final VideoEpisodePlace? now = await findVideoEpisode(picked);
    if (now == null || now.rowId == null) return false;
    final (int season, int episode) = now.key;
    await setVideoEpisodeBindingOverride(
      bookUid,
      seasonNumber: season,
      episodeNumber: episode,
    );
    return rebindVideoEpisodeToBook(
      workId: picked.workId,
      bookUid: bookUid,
      seasonNumber: season,
      episodeNumber: episode,
    );
  });

  /// [workIds] 各自的作品图，组内按 kind → position → id
  /// （同 `getVideoMetadataImages`）。
  Future<Map<int, List<VideoMetadataImageRow>>> getVideoMetadataImagesOfWorks(
    Iterable<int> workIds,
  ) => _metadataImagesByOwner(
    workIds,
    videoMetadataImages.workId,
    (VideoMetadataImageRow row) => row.workId,
  );

  /// [seasonIds] 各自的季图，组内排序同 [getVideoMetadataImagesOfWorks]。
  Future<Map<int, List<VideoMetadataImageRow>>> getVideoMetadataImagesOfSeasons(
    Iterable<int> seasonIds,
  ) => _metadataImagesByOwner(
    seasonIds,
    videoMetadataImages.seasonId,
    (VideoMetadataImageRow row) => row.seasonId,
  );

  /// [episodeIds] 各自的分集图，组内排序同 [getVideoMetadataImagesOfWorks]。
  Future<Map<int, List<VideoMetadataImageRow>>>
  getVideoMetadataImagesOfEpisodes(Iterable<int> episodeIds) =>
      _metadataImagesByOwner(
        episodeIds,
        videoMetadataImages.episodeId,
        (VideoMetadataImageRow row) => row.episodeId,
      );

  /// [personKeys] 这些人物行，按键索引；没有的不在表里。
  Future<Map<String, VideoMetadataPersonRow>> getVideoMetadataPeopleByKeys(
    Iterable<String> personKeys,
  ) async => <String, VideoMetadataPersonRow>{
    if (personKeys.isNotEmpty)
      for (final VideoMetadataPersonRow row
          in await (select(videoMetadataPeople)..where(
                ($VideoMetadataPeopleTable t) =>
                    t.personKey.isInKeys(personKeys),
              ))
              .get())
        row.personKey: row,
  };

  /// [characterKeys] 这些角色行，按键索引；没有的不在表里。
  Future<Map<String, VideoMetadataCharacterRow>>
  getVideoMetadataCharactersByKeys(Iterable<String> characterKeys) async =>
      <String, VideoMetadataCharacterRow>{
        if (characterKeys.isNotEmpty)
          for (final VideoMetadataCharacterRow row
              in await (select(videoMetadataCharacters)..where(
                    ($VideoMetadataCharactersTable t) =>
                        t.characterKey.isInKeys(characterKeys),
                  ))
                  .get())
            row.characterKey: row,
      };

  /// [personKeys] 各自的 provider 身份。
  Future<Map<String, List<VideoMetadataProviderIdentityRow>>>
  getVideoMetadataIdentitiesOfPeople(Iterable<String> personKeys) =>
      _identitiesByOwner<String>(
        personKeys,
        videoMetadataProviderIdentities.personKey.isInKeys,
        (VideoMetadataProviderIdentityRow row) => row.personKey,
      );

  /// [characterKeys] 各自的 provider 身份。
  Future<Map<String, List<VideoMetadataProviderIdentityRow>>>
  getVideoMetadataIdentitiesOfCharacters(Iterable<String> characterKeys) =>
      _identitiesByOwner<String>(
        characterKeys,
        videoMetadataProviderIdentities.characterKey.isInKeys,
        (VideoMetadataProviderIdentityRow row) => row.characterKey,
      );

  /// [credits] 引用到的全部人物与角色，连同各自的 provider 身份。
  Future<VideoMetadataCastRows> getVideoMetadataCastRows(
    Iterable<VideoMetadataCreditRow> credits,
  ) async {
    final Set<String> personKeys = <String>{};
    final Set<String> characterKeys = <String>{};
    for (final VideoMetadataCreditRow credit in credits) {
      personKeys.add(credit.personKey);
      if (credit.characterKey case final String key) characterKeys.add(key);
    }
    final (
      Map<String, VideoMetadataPersonRow> people,
      Map<String, VideoMetadataCharacterRow> characters,
      Map<String, List<VideoMetadataProviderIdentityRow>> personIdentities,
      Map<String, List<VideoMetadataProviderIdentityRow>> characterIdentities,
    ) = await (
      getVideoMetadataPeopleByKeys(personKeys),
      getVideoMetadataCharactersByKeys(characterKeys),
      getVideoMetadataIdentitiesOfPeople(personKeys),
      getVideoMetadataIdentitiesOfCharacters(characterKeys),
    ).wait;
    return VideoMetadataCastRows(
      people: people,
      characters: characters,
      personIdentities: personIdentities,
      characterIdentities: characterIdentities,
    );
  }

  /// [workIds] 这些作品的全部从属行。语句数固定（每张从属表按归属各一条），与作品
  /// 数、集数、演职员数无关。
  Future<VideoMetadataWorkGraphRows> getVideoMetadataWorkGraphRows(
    Iterable<int> workIds,
  ) async {
    final Set<int> works = workIds.toSet();
    final Map<int, List<VideoMetadataSeasonRow>> seasons =
        await _seasonsOfWorks(works);
    final List<int> seasonIds = <int>[
      for (final List<VideoMetadataSeasonRow> group in seasons.values)
        for (final VideoMetadataSeasonRow row in group) row.id,
    ];
    final Map<int, List<VideoMetadataEpisodeRow>> episodes =
        await _episodesOfSeasons(seasonIds);
    final List<int> episodeIds = <int>[
      for (final List<VideoMetadataEpisodeRow> group in episodes.values)
        for (final VideoMetadataEpisodeRow row in group) row.id,
    ];
    final (
      Map<int, List<VideoMetadataProviderIdentityRow>> workIdentities,
      Map<int, List<VideoMetadataProviderIdentityRow>> seasonIdentities,
      Map<int, List<VideoMetadataProviderIdentityRow>> episodeIdentities,
      Map<int, List<VideoMetadataImageRow>> workImages,
      Map<int, List<VideoMetadataImageRow>> seasonImages,
      Map<int, List<VideoMetadataImageRow>> episodeImages,
    ) = await (
      getVideoMetadataIdentitiesOfWorks(works),
      _identitiesByOwner<int>(
        seasonIds,
        videoMetadataProviderIdentities.seasonId.isInKeys,
        (VideoMetadataProviderIdentityRow row) => row.seasonId,
      ),
      _identitiesByOwner<int>(
        episodeIds,
        videoMetadataProviderIdentities.episodeId.isInKeys,
        (VideoMetadataProviderIdentityRow row) => row.episodeId,
      ),
      getVideoMetadataImagesOfWorks(works),
      getVideoMetadataImagesOfSeasons(seasonIds),
      getVideoMetadataImagesOfEpisodes(episodeIds),
    ).wait;
    final (
      Map<int, List<VideoMetadataCreditRow>> workCredits,
      Map<int, List<VideoMetadataCreditRow>> episodeCredits,
      Map<int, List<VideoMetadataTermRow>> terms,
      Map<int, List<VideoMetadataExtraRow>> extras,
    ) = await (
      _creditsByOwner(
        works,
        videoMetadataCredits.workId,
        (VideoMetadataCreditRow row) => row.workId,
      ),
      _creditsByOwner(
        episodeIds,
        videoMetadataCredits.episodeId,
        (VideoMetadataCreditRow row) => row.episodeId,
      ),
      _termsOfWorks(works),
      _rowsByOwner<VideoMetadataExtras, VideoMetadataExtraRow, int>(
        videoMetadataExtras,
        works,
        videoMetadataExtras.workId.isInKeys,
        <Expression<Object>>[
          videoMetadataExtras.sortOrder,
          videoMetadataExtras.title,
        ],
        (VideoMetadataExtraRow row) => row.workId,
      ),
    ).wait;
    return VideoMetadataWorkGraphRows(
      seasonsByWork: seasons,
      episodesBySeason: episodes,
      identitiesByWork: workIdentities,
      identitiesBySeason: seasonIdentities,
      identitiesByEpisode: episodeIdentities,
      creditsByWork: workCredits,
      creditsByEpisode: episodeCredits,
      imagesByWork: workImages,
      imagesBySeason: seasonImages,
      imagesByEpisode: episodeImages,
      termsByWork: terms,
      extrasByWork: extras,
      cast: await getVideoMetadataCastRows(
        workCredits.values
            .followedBy(episodeCredits.values)
            .expand((List<VideoMetadataCreditRow> group) => group),
      ),
    );
  }

  Future<Map<int, List<VideoMetadataSeasonRow>>> _seasonsOfWorks(
    Iterable<int> workIds,
  ) => _rowsByOwner<VideoMetadataSeasons, VideoMetadataSeasonRow, int>(
    videoMetadataSeasons,
    workIds,
    videoMetadataSeasons.workId.isInKeys,
    <Expression<Object>>[videoMetadataSeasons.seasonNumber],
    (VideoMetadataSeasonRow row) => row.workId,
  );

  Future<Map<int, List<VideoMetadataEpisodeRow>>> _episodesOfSeasons(
    Iterable<int> seasonIds,
  ) => _rowsByOwner<VideoMetadataEpisodes, VideoMetadataEpisodeRow, int>(
    videoMetadataEpisodes,
    seasonIds,
    videoMetadataEpisodes.seasonId.isInKeys,
    <Expression<Object>>[videoMetadataEpisodes.episodeNumber],
    (VideoMetadataEpisodeRow row) => row.seasonId,
  );

  Future<Map<K, List<VideoMetadataProviderIdentityRow>>>
  _identitiesByOwner<K extends Object>(
    Iterable<K> keys,
    Expression<bool> Function(Iterable<K> keys) where,
    K? Function(VideoMetadataProviderIdentityRow row) ownerOf,
  ) =>
      _rowsByOwner<
        VideoMetadataProviderIdentities,
        VideoMetadataProviderIdentityRow,
        K
      >(
        videoMetadataProviderIdentities,
        keys,
        where,
        <Expression<Object>>[videoMetadataProviderIdentities.provider],
        ownerOf,
        descendingFirst: videoMetadataProviderIdentities.isPrimary,
      );

  Future<Map<int, List<VideoMetadataImageRow>>> _metadataImagesByOwner(
    Iterable<int> keys,
    Expression<int> owner,
    int? Function(VideoMetadataImageRow row) ownerOf,
  ) => _rowsByOwner<VideoMetadataImages, VideoMetadataImageRow, int>(
    videoMetadataImages,
    keys,
    owner.isInKeys,
    <Expression<Object>>[
      videoMetadataImages.kind,
      videoMetadataImages.position,
      videoMetadataImages.id,
    ],
    ownerOf,
  );

  Future<Map<int, List<VideoMetadataCreditRow>>> _creditsByOwner(
    Iterable<int> keys,
    Expression<int> owner,
    int? Function(VideoMetadataCreditRow row) ownerOf,
  ) => _rowsByOwner<VideoMetadataCredits, VideoMetadataCreditRow, int>(
    videoMetadataCredits,
    keys,
    owner.isInKeys,
    <Expression<Object>>[
      videoMetadataCredits.sortOrder,
      videoMetadataCredits.id,
    ],
    ownerOf,
  );

  Future<Map<int, List<VideoMetadataTermRow>>> _termsOfWorks(
    Iterable<int> workIds,
  ) async {
    final Map<int, List<VideoMetadataTermRow>> out =
        <int, List<VideoMetadataTermRow>>{};
    if (workIds.isEmpty) return out;
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        select(videoMetadataTerms).join(<Join<HasResultSet, dynamic>>[
            innerJoin(
              videoMetadataWorkTerms,
              videoMetadataWorkTerms.termKey.equalsExp(
                videoMetadataTerms.termKey,
              ),
            ),
          ])
          ..where(videoMetadataWorkTerms.workId.isInKeys(workIds))
          ..orderBy(<OrderingTerm>[
            OrderingTerm(expression: videoMetadataWorkTerms.sortOrder),
            OrderingTerm(expression: videoMetadataTerms.name),
          ]);
    for (final TypedResult row in await query.get()) {
      out
          .putIfAbsent(
            row.readTable(videoMetadataWorkTerms).workId,
            () => <VideoMetadataTermRow>[],
          )
          .add(row.readTable(videoMetadataTerms));
    }
    return out;
  }

  /// 一条语句取齐 [keys] 名下的行，按 [ownerOf] 分组。[keys] 空时不查库。
  /// 组内顺序：[descendingFirst]（降序，可选）→ [orderBy]（升序）。
  Future<Map<K, List<D>>> _rowsByOwner<T extends Table, D, K extends Object>(
    TableInfo<T, D> table,
    Iterable<K> keys,
    Expression<bool> Function(Iterable<K> keys) where,
    List<Expression<Object>> orderBy,
    K? Function(D row) ownerOf, {
    Expression<Object>? descendingFirst,
  }) async {
    final Map<K, List<D>> out = <K, List<D>>{};
    final Set<K> wanted = keys.toSet();
    if (wanted.isEmpty) return out;
    final List<D> rows =
        await (select(table)
              ..where((T _) => where(wanted))
              ..orderBy(<OrderingTerm Function(T)>[
                if (descendingFirst != null)
                  (T _) => OrderingTerm.desc(descendingFirst),
                for (final Expression<Object> term in orderBy)
                  (T _) => OrderingTerm(expression: term),
              ]))
            .get();
    for (final D row in rows) {
      if (ownerOf(row) case final K owner) {
        out.putIfAbsent(owner, () => <D>[]).add(row);
      }
    }
    return out;
  }
}
