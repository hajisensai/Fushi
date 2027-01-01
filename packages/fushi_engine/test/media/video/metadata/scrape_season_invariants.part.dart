part of 'scrape_matching_contrast_test.dart';

/// 判定规则对任何输入都要成立的几条性质，在「目录写法 × 资料源 × 之后发生的事」上逐格跑：
///
/// * 同一输入连续重刮，绑定与说明都不变；
/// * 改动、钉死、增删一个文件，同目录其他文件原本绑对的不变；
/// * 跨站映射表暂缺后恢复，结果等于一开始就有它；
/// * 同一批文件不论分几次、按什么顺序放进来，结果等于一次放齐（[_seasonBatches]）；
/// * 拆分决策模块那一版绑对的文件不变差；
/// * 说明说的就是实际绑到的季，确定又绑对的不发说明。
///
/// 每格都是同一目录三个文件（第 1～3 集）。

/// 名字本身就足以下结论的写法：绑对时不得发说明。
const Set<String> _certainLayouts = <String>{
  '作品名+季',
  '归档：播出季度',
  '祖父：作品名+季',
  '祖父：归档',
  '无作品名：季目录',
  '无作品名：播出季度',
  '裸数字：作品名',
};

/// 比基线差、而且没有新字段就改不了的格子。基线那时从不看已有绑定：名字对不上一律按第 1 季，
/// 归档目录恰好对，缩写目录（同一资料源的「原本绑对」）每次重刮都被改错。两种目录的输入除了
/// 名字完全一样，保住后者就会留住前者。
const Set<String> _traded = <String>{
  // 库里原来就错绑在第 2 季：没有证据说它错，待在原处并说明。
  '归档：分卷|tmdb|原本绑错',
  '无作品名：分卷|tmdb|原本绑错',
  '裸数字：归档|tmdb|原本绑错',
  '裸数字：归档|bangumi|原本绑错',
  // 条目换成首季后，第 2 季的文件本该都不绑；基线恰好让第 1 集的给放进来的那个挤掉，缩写目录
  // 则一个都没绑过。现在首刮就暂按第 1 季绑上，季号结论相同时先绑上的不让位。换成让位，归档
  // 目录（说的就是首季）原来绑对的会被一个 v2 挤掉，两种目录只有名字不同。
  '译名+季|bangumi|加入首季同集',
  '缩写+季|bangumi|加入首季同集',
  '缩写/季目录|bangumi|加入首季同集',
  '收藏夹/季目录|bangumi|加入首季同集',
  '祖父：缩写+季|bangumi|加入首季同集',
};

/// 首刮之后发生的事。
enum _SeasonEvent {
  /// 什么都没变。
  again('重刮'),

  /// 首刮没有指定作品，靠搜索认出来。
  automatic('自动识别'),

  /// 三个文件原本都绑在正确的季上。
  storedRight('原本绑对'),

  /// 三个文件原本都绑在另一季上。
  storedWrong('原本绑错'),

  /// 用户把第三个文件钉到特典。
  pinSpecial('钉到特典'),

  /// 用户把第三个文件钉到第 3 季。
  pinThird('钉到第 3 季'),

  /// 用户把第三个文件钉到它正确的位置。
  pinRight('钉到正确位置'),

  /// 首季目录里多了第 1 集的另一个版本。
  addDuplicate('加入首季同集'),

  /// 移走第三个文件。
  remove('移走一个'),

  /// 同一目录多了第 4 集。
  addNext('加入下一集'),

  /// 首刮时跨站映射表打不开。
  mappingDown('映射表打不开后恢复'),

  /// 首刮时跨站映射表还没收录续作。
  mappingShort('映射表收录续作');

  const _SeasonEvent(this.label);
  final String label;
}

extension on _Harness {
  Future<MediaCollectionRow> get _collection async =>
      (await db.getAllMediaCollections()).first;

  /// 再建一个来源；用 [addFile] 往里放的文件进同一个合集。
  Future<SourceLibraryRow> addSource() async {
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Other',
        mediaKind: 'video',
        rootPath: p.join(directory.path, 'Other'),
        createdAt: 1,
      ),
    );
    await db.upsertVideoSourceScrapeSettings(
      VideoSourceScrapeSettingsCompanion.insert(
        sourceId: Value<int>(id),
        writeNfo: const Value<bool>(false),
        writeImages: const Value<bool>(false),
        fanartEnabled: const Value<bool>(false),
        updatedAt: 1,
      ),
    );
    return (await db.getMediaSourceById(id))!;
  }

  /// 往已有合集里加一个文件，[name] 相对来源根目录。
  Future<void> addFile(SourceLibraryRow source, String uid, String name) async {
    final File file = File(
      p.joinAll(<String>[source.rootPath, ...name.split('/')]),
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes(<int>[0]);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>(uid),
        title: Value<String>(p.basename(name)),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(file.path)),
        sourceId: Value<int?>(source.id),
      ),
    );
    await db.addToCollection((await _collection).id, MediaKind.video, uid);
  }

  Future<void> removeFile(String uid) async {
    await db.removeAllFromCollection(
      (await _collection).id,
      <CollectionMemberKey>[
        (mediaType: MediaKind.video.dbValue, entryKey: uid),
      ],
      userIntent: false,
    );
    await db.customStatement(
      'DELETE FROM video_books WHERE book_uid = ?',
      <Object?>[uid],
    );
  }

  /// `文件 → S季E集`。
  Future<Map<String, String>> placed() async => <String, String>{
    for (final String line in await boundKeys())
      line.split(' ← ')[1]: line.split(' ← ')[0],
  };

  /// `文件 → 匹配评级`，没有评级的不列。
  Future<Map<String, String>> ratings() async => <String, String>{
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT book_uid, anidb_match_rating FROM video_metadata_episodes '
              'WHERE book_uid IS NOT NULL AND anidb_match_rating IS NOT NULL',
            )
            .get())
      row.read<String>('book_uid'): row.read<String>('anidb_match_rating'),
  };

  /// 把现有绑定都标成「文件自己的 AniDB 身份逐集核对过」。
  Future<void> markVerified(Iterable<String> uids) async {
    for (final String uid in uids) {
      await db.customStatement(
        "UPDATE video_metadata_episodes SET anidb_match_rating = 'title', "
        'anidb_episode_id = 300 + episode_number, '
        'anidb_episode_number = episode_number WHERE book_uid = ?',
        <Object?>[uid],
      );
    }
  }

  /// 文件现在的内容是 AniDB 首季第 [episode] 集；null = AniDB 没收录。
  Future<void> setContent(String uid, int? episode) async {
    final String path = rootRegistry.localPathOrEmpty(
      (await db.videoBooksByUids(<String>[uid])).values.single.videoPath,
    );
    if (episode == null) {
      _hashes.remove(path);
    } else {
      _hashes[path] = _id(episode, '$episode', 'T1-$episode');
    }
  }

  /// `S季E集 文件 AniDB集 评级`，每条绑定一行。
  Future<List<String>> anidbBindings() async => <String>[
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT s.season_number s, e.episode_number e, e.book_uid u, '
              'e.anidb_episode_id i, e.anidb_match_rating r '
              'FROM video_metadata_episodes e '
              'JOIN video_metadata_seasons s ON s.id = e.season_id '
              'WHERE e.book_uid IS NOT NULL ORDER BY 1, 2',
            )
            .get())
      'S${row.data['s']}E${row.data['e']} ${row.data['u']} '
          '${row.data['i']} ${row.data['r']}',
  ];

  /// 文件现在的内容换成 [identity]。
  Future<void> setIdentity(String uid, AnidbFileIdentity identity) async {
    final VideoBookRow book = (await db.videoBooksByUids(<String>[
      uid,
    ])).values.single;
    _hashes[rootRegistry.localPathOrEmpty(book.videoPath)] = identity;
  }

  /// 本轮的季号说明。
  List<String> get seasonNotes => <String>[
    for (final String note in notes)
      if (note.startsWith('目录「')) note,
  ];
}

/// 三季、每季三集，外加两集特典；MAL / AniDB 拆成两个条目，Bangumi 一个条目一季。
Future<void> Function(SourceLibraryRow, {String? fribb, bool automatic})
_eventScrape(
  _Harness h,
  VideoMetadataProviderKind primary, {
  _LockedRound? round,
  Set<int> malIds = const <int>{42},
}) {
  List<VideoMetadataSeason> seasons(String prefix, Iterable<int> numbers) =>
      <VideoMetadataSeason>[
        for (final int s in numbers)
          _season(s, <_Ep>[
            for (int e = 1; e <= 3; e++) (s * 100 + e, '$prefix$s-$e', null),
          ]),
      ];
  final bool perSeason = primary == _mal || primary == _anidb;
  final String first = primary == _anidb ? '100' : '42';
  final String second = primary == _anidb ? '101' : '43';
  return (
    SourceLibraryRow source, {
    String? fribb = _fribbCours,
    bool automatic = false,
  }) => h.scrape(
    source,
    primary: primary,
    confirmed: automatic ? null : _lookup(primary, first, _tv),
    fribb: perSeason ? fribb : null,
    malIds: round == null ? const <int>{} : malIds,
    hashing: round == null ? null : round != _LockedRound.noHash,
    providers: <_Provider>[
      if (round != null && primary != _tmdb)
        _Provider(
          _tmdb,
          <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: seasons('T', const <int>[0, 1, 2, 3])),
          ],
          worksDown: <String>{if (round == _LockedRound.hashNoTmdb) '7'},
          episodesDown: <String>{if (round == _LockedRound.hashNoTmdb) '7'},
        ),
      _Provider(
        primary,
        <VideoMetadataWork>[
          _work(
            primary,
            first,
            episodeCount: perSeason ? 3 : null,
            originalTitle: primary == _tmdb ? '无职转生' : null,
            seasons: seasons('T', switch (primary) {
              _tmdb => const <int>[0, 1, 2, 3],
              _bangumi => const <int>[1],
              _ => const <int>[0, 1],
            }),
          ),
          if (perSeason)
            _work(
              primary,
              second,
              title: 'Show Sequel',
              episodeCount: 3,
              seasons: seasons('U', const <int>[1]),
            ),
        ],
        unlisted: <String>{second},
      ),
    ],
  );
}

String _eventKey(
  _MatrixLayout layout,
  VideoMetadataProviderKind primary,
  _SeasonEvent event,
) => '${layout.name}|${primary.name}|${event.label}';

void _seasonInvariants(_Harness Function() harness) {
  group('matrix：季号判定的不变量', () {
    for (final _MatrixLayout layout in _matrixLayouts) {
      for (final VideoMetadataProviderKind primary in _matrixPrimaries) {
        final bool perSeason = primary == _mal || primary == _anidb;
        for (final _SeasonEvent event in _SeasonEvent.values) {
          // 只有逐季条目的资料源用跨站映射表。
          if (!perSeason &&
              (event == _SeasonEvent.mappingDown ||
                  event == _SeasonEvent.mappingShort)) {
            continue;
          }
          test(_eventKey(layout, primary, event), () async {
            await _runSeasonEvent(harness(), layout, primary, event);
          });
        }
      }
    }
  });
}

/// 一轮刮削拿得到哪些核对用的证据。
enum _LockedRound { noHash, hash, hashNoTmdb }

/// 用户指定的、文件自己的 AniDB 身份核对过的绑定，不论目录怎么写、之后放进来什么、刮几轮，
/// 位置和评级都不变；有哈希、有哈希但 TMDB 失败、没哈希的轮次按固定种子打乱。库里全绑在首季：每个资料源的主源条目都有它。
void _lockedInvariants(_Harness Function() harness) {
  group('undecided：指定与核对过的绑定任何一轮都不丢不降级', () {
    for (final _MatrixLayout layout in _matrixLayouts) {
      for (final VideoMetadataProviderKind primary in _matrixPrimaries) {
        for (final bool pinned in <bool>[false, true]) {
          test(
            '${layout.name}|${primary.name}|${pinned ? '指定' : '核对过'}',
            () async {
              final _Harness h = harness();
              final SourceLibraryRow source = await h.library(
                <_FileSpec>[
                  for (int e = 1; e <= 3; e++)
                    _FileSpec('${layout.folder}/${layout.file}0$e.mkv'),
                ],
                playlist: 'Show',
                folder: '',
              );
              final Map<String, (int, int)> keys = <String, (int, int)>{
                for (int e = 1; e <= 3; e++) 'book-${e - 1}': (1, e),
              };
              await h.storeWith(
                source,
                _work(
                  primary,
                  primary == _anidb ? '100' : '42',
                  seasons: <VideoMetadataSeason>[
                    _season(1, <_Ep>[
                      for (int e = 1; e <= 3; e++) (100 + e, 'T1-$e', null),
                    ]),
                  ],
                ),
                keys,
              );
              if (pinned) {
                for (final MapEntry<String, (int, int)> pin in keys.entries) {
                  await h.db.setVideoEpisodeBindingOverride(
                    pin.key,
                    seasonNumber: pin.value.$1,
                    episodeNumber: pin.value.$2,
                  );
                }
              } else {
                await h.markVerified(keys.keys);
              }
              for (int e = 1; e <= 3; e++) {
                await h.setContent('book-${e - 1}', e);
              }
              final math.Random random = math.Random(
                Object.hash(layout.name.length, primary.index, pinned ? 1 : 0),
              );
              final List<List<String>> batches = <List<String>>[
                <String>[],
                <String>['Show/[Sub] Show - 01v2.mkv'],
                <String>[
                  'Show/[Sub] Show - 02.mkv',
                  'Show/[Sub] Show - 03.mkv',
                ],
                <String>['AoT Season 2/[Sub] Show - 01.mkv'],
                <String>['${layout.folder}/${layout.file}04.mkv'],
              ];
              int added = 0;
              for (final List<String> batch in batches) {
                for (final String file in batch) {
                  await h.addFile(source, 'added-${added++}', file);
                }
                for (final _LockedRound round in <_LockedRound>[
                  ..._LockedRound.values,
                ]..shuffle(random)) {
                  await _eventScrape(h, primary, round: round)(source);
                  final Map<String, String> placed = await h.placed();
                  final Map<String, String> ratings = await h.ratings();
                  for (int e = 1; e <= 3; e++) {
                    final String uid = 'book-${e - 1}';
                    final String reason =
                        '$batch ${round.name} $placed $ratings';
                    expect(placed[uid], 'S1E$e', reason: reason);
                    expect(
                      ratings[uid],
                      pinned
                          ? kUserVerifiedMatchRating
                          : anyOf('title', 'dateAndTitle'),
                      reason: reason,
                    );
                  }
                }
              }
            },
          );
        }
      }
    }
  });
}

/// 两个条目就是同一 TMDB 剧的第 1、2 季。
const String _fribbSeasons =
    '[{"anidb_id":100,"mal_id":42,"themoviedb_id":{"tv":7},'
    '"season":{"tvdb":1,"tmdb":1},"type":"TV"},'
    '{"anidb_id":101,"mal_id":43,"themoviedb_id":{"tv":7},'
    '"season":{"tvdb":2,"tmdb":2},"type":"TV"}]';

/// 一轮里哪些资料取不到。
enum _Outage {
  /// 都取得到。
  none,

  /// TMDB 整部取不到。
  tmdbWork,

  /// TMDB 只有绑定所在的那一季分集取不到。
  tmdbSeason,

  /// 主源的续作（或 TMDB 主源的那一季）取不到。
  sequel,

  /// 跨站映射表打不开。
  mapping,
}

/// 核对过的（以及用户指定、已经生效的）绑定落在首季以外：那一季只有 TMDB 才有，或文件名看不出
/// 是那一季。哪一份资料取不到，位置、评级和库里那一季都在。
void _unseenSeasonInvariants(_Harness Function() harness) {
  group('unseen：绑在第 0 季 / 第 2 季的，资料没取到的一轮不丢', () {
    List<VideoMetadataSeason> seasons(String prefix, Iterable<int> numbers) =>
        <VideoMetadataSeason>[
          for (final int s in numbers)
            _season(s, <_Ep>[
              for (int e = 1; e <= (s == 1 ? 12 : 3); e++)
                (s * 100 + e, '$prefix$s-$e', null),
            ]),
        ];

    Future<void> scrape(
      _Harness h,
      SourceLibraryRow source,
      VideoMetadataProviderKind primary,
      _Outage outage, {
      required int season,
      required bool hashing,
    }) {
      final bool perSeason = primary == _mal || primary == _anidb;
      final String first = primary == _anidb ? '100' : '42';
      final String second = primary == _anidb ? '101' : '43';
      return h.scrape(
        source,
        primary: primary,
        confirmed: _lookup(primary, first, _tv),
        fribb: !perSeason
            ? null
            : outage == _Outage.mapping
            ? 'not json'
            : _fribbSeasons,
        malIds: const <int>{42},
        hashing: hashing,
        providers: <_Provider>[
          if (primary != _tmdb)
            _Provider(
              _tmdb,
              <VideoMetadataWork>[
                _work(_tmdb, '7', seasons: seasons('T', const <int>[0, 1, 2])),
              ],
              worksDown: <String>{if (outage == _Outage.tmdbWork) '7'},
              seasonsDown: <(String, int)>{
                if (outage == _Outage.tmdbSeason) ('7', season),
              },
            ),
          _Provider(
            primary,
            <VideoMetadataWork>[
              _work(
                primary,
                first,
                episodeCount: perSeason ? 12 : null,
                extraIds: primary == _tmdb
                    ? const <(String, String)>[]
                    : const <(String, String)>[('tmdb', '7')],
                seasons: seasons(
                  'T',
                  primary == _tmdb ? const <int>[0, 1, 2] : const <int>[1],
                ),
              ),
              if (perSeason)
                _work(
                  primary,
                  second,
                  title: 'Show Kai',
                  episodeCount: 3,
                  seasons: <VideoMetadataSeason>[
                    _season(1, <_Ep>[
                      for (int e = 1; e <= 3; e++) (200 + e, 'T2-$e', null),
                    ]),
                  ],
                ),
            ],
            unlisted: <String>{second},
            worksDown: <String>{if (outage == _Outage.sequel) second},
            seasonsDown: <(String, int)>{
              if (primary == _tmdb && outage != _Outage.none) (first, season),
            },
          ),
        ],
      );
    }

    /// 库里那一季有几集。
    Future<int> episodesIn(_Harness h, int season) async =>
        (await h.db
                .customSelect(
                  'SELECT COUNT(*) c FROM video_metadata_episodes e '
                  'JOIN video_metadata_seasons s ON s.id = e.season_id '
                  'WHERE s.season_number = $season',
                )
                .getSingle())
            .read<int>('c');

    for (final VideoMetadataProviderKind primary in _matrixPrimaries) {
      for (final int season in <int>[0, 2]) {
        for (final _Outage outage in _Outage.values) {
          for (final bool pinned in <bool>[false, true]) {
            for (final bool hashing in <bool>[false, true]) {
              test(
                '${primary.name}|S$season|${outage.name}|'
                '${pinned ? '指定' : '核对过'}|${hashing ? '有哈希' : '没哈希'}',
                () async {
                  final _Harness h = harness();
                  // 文件名编号：S0 那个是第 1 季第 13 集（首季没有），S2 那个是第 1 季第 1 集。
                  final SourceLibraryRow source = await h.library(
                    <_FileSpec>[
                      _FileSpec(
                        season == 0
                            ? 'Show/Show - 13.mkv'
                            : 'Show/Show Kai - 01.mkv',
                      ),
                      const _FileSpec('Show/Show - 02.mkv'),
                    ],
                    playlist: 'Show',
                    folder: '',
                  );
                  await h.storeWith(
                    source,
                    _work(
                      primary,
                      primary == _anidb ? '100' : '42',
                      extraIds: primary == _tmdb
                          ? const <(String, String)>[]
                          : const <(String, String)>[('tmdb', '7')],
                      seasons: seasons('T', const <int>[0, 1, 2]),
                    ),
                    <String, (int, int)>{
                      'book-0': (season, 1),
                      'book-1': (1, 2),
                    },
                  );
                  await h.markVerified(<String>['book-0', 'book-1']);
                  if (pinned) {
                    await h.db.setVideoEpisodeBindingOverride(
                      'book-0',
                      seasonNumber: season,
                      episodeNumber: 1,
                    );
                  }
                  if (hashing) {
                    // 特典的集号在 AniDB 那边是 S1。
                    await h.setIdentity(
                      'book-0',
                      season == 0 ? _id(1, 'S1', 'T0-1') : _id(1, '13', 'T2-1'),
                    );
                    await h.setContent('book-1', 2);
                  }
                  for (final _Outage round in <_Outage>[
                    outage,
                    outage,
                    _Outage.none,
                    outage,
                  ]) {
                    await scrape(
                      h,
                      source,
                      primary,
                      round,
                      season: season,
                      hashing: hashing,
                    );
                    final String reason =
                        '${round.name}\n${await h.anidbBindings()}\n${h.notes}';
                    expect(await h.placed(), <String, String>{
                      'book-0': 'S${season}E1',
                      'book-1': 'S1E2',
                    }, reason: reason);
                    final Map<String, String> ratings = await h.ratings();
                    if (!pinned || round == _Outage.none) {
                      expect(
                        ratings['book-0'],
                        pinned
                            ? kUserVerifiedMatchRating
                            : anyOf('title', 'dateAndTitle'),
                        reason: reason,
                      );
                    }
                    expect(ratings['book-1'], isNotNull, reason: reason);
                    expect(await episodesIn(h, season), 3, reason: reason);
                  }
                },
              );
            }
          }
        }
      }
    }

    for (final _Outage outage in <_Outage>[
      _Outage.tmdbWork,
      _Outage.tmdbSeason,
    ]) {
      for (final bool mainUnseen in <bool>[false, true]) {
        test('一文件多集，${mainUnseen ? '主集' : '其余集'}在没取到的那一季：'
            '${outage.name}', () async {
          final _Harness h = harness();
          final SourceLibraryRow source = await h.library(
            const <_FileSpec>[_FileSpec('Show/Show - 01.mkv')],
            playlist: 'Show',
            folder: '',
          );
          await h.storeWith(
            source,
            _work(
              _bangumi,
              '42',
              extraIds: const <(String, String)>[('tmdb', '7')],
              seasons: seasons('T', const <int>[0, 1]),
            ),
            const <String, (int, int)>{'book-0': (1, 1)},
          );
          await h.db.customStatement(
            "UPDATE video_metadata_episodes SET book_uid = 'book-0' "
            'WHERE episode_number = 2 AND season_id = '
            '(SELECT id FROM video_metadata_seasons WHERE season_number = 0)',
          );
          await h.markVerified(<String>['book-0']);
          final AnidbFileIdentity regular = _id(1, '1', 'T1-1');
          final AnidbFileIdentity special = _id(2, 'S2', 'T0-2');
          AnidbEpisodeShare share(AnidbFileIdentity of) => AnidbEpisodeShare(
            episodeId: of.episodeId,
            percentage: 50,
            episodeNumber: of.episodeNumber,
            englishTitle: of.episodeTitle,
          );
          await h.setIdentity(
            'book-0',
            mainUnseen
                ? _id(
                    2,
                    'S2',
                    'T0-2',
                    others: <AnidbEpisodeShare>[share(regular)],
                  )
                : _id(
                    1,
                    '1',
                    'T1-1',
                    others: <AnidbEpisodeShare>[share(special)],
                  ),
          );
          for (final bool hashing in <bool>[true, false, true]) {
            await scrape(
              h,
              source,
              _bangumi,
              outage,
              season: 0,
              hashing: hashing,
            );
            expect(await h.anidbBindings(), <String>[
              'S0E2 book-0 302 title',
              'S1E1 book-0 301 title',
            ], reason: '$hashing\n${h.notes}');
            expect(await episodesIn(h, 0), 3);
          }
        });
      }
    }

    test('资料取全了、确实没有那一集：核对过的绑定才让开', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[_FileSpec('Show/Show - 01.mkv')],
        playlist: 'Show',
        folder: '',
      );
      await h.storeWith(
        source,
        _work(_tmdb, '42', seasons: seasons('T', const <int>[0, 1, 2])),
        const <String, (int, int)>{'book-0': (2, 1)},
      );
      await h.markVerified(<String>['book-0']);
      await h.scrape(
        source,
        primary: _tmdb,
        confirmed: _lookup(_tmdb, '42', _tv),
        hashing: false,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '42', seasons: seasons('T', const <int>[1])),
          ]),
        ],
      );
      expect(await h.placed(), <String, String>{'book-0': 'S1E1'});
      expect(await episodesIn(h, 2), 0);
    });
  });
}

/// 取资料要联网，期间用户随时会改季集指定：落库的始终是用户最后的选择。
void _livePinInvariants(_Harness Function() harness) {
  group('live-pin：刮削途中改指定', () {
    Future<void> scrape(
      _Harness h,
      SourceLibraryRow source,
      VideoMetadataProviderKind primary, {
      Future<void> Function()? during,
    }) {
      final String id = primary == _anidb ? '100' : '42';
      return h.scrape(
        source,
        primary: primary,
        confirmed: _lookup(primary, id, _tv),
        hashing: false,
        during: during,
        providers: <_Provider>[
          _Provider(primary, <VideoMetadataWork>[
            _work(
              primary,
              id,
              episodeCount: 6,
              seasons: <VideoMetadataSeason>[
                _season(1, <_Ep>[
                  for (int e = 1; e <= 6; e++) (100 + e, 'T$e', null),
                ]),
              ],
            ),
          ]),
        ],
      );
    }

    for (final VideoMetadataProviderKind primary in _matrixPrimaries) {
      /// 两个文件照文件名绑在第 1、2 集；[pin] 不为空则 book-0 再指定到那一集并刮一轮。
      Future<SourceLibraryRow> prepare(_Harness h, [int? pin]) async {
        final SourceLibraryRow source = await h.library(
          const <_FileSpec>[
            _FileSpec('Show/Show - 01.mkv'),
            _FileSpec('Show/Show - 02.mkv'),
          ],
          playlist: 'Show',
          folder: '',
        );
        await scrape(h, source, primary);
        if (pin != null) {
          await h.pin('book-0', (1, pin));
          await scrape(h, source, primary);
          expect(await h.boundKeys(), <String>[
            'S1E2 ← book-1',
            'S1E$pin ← book-0',
          ]);
        }
        return source;
      }

      Future<void> stays(
        _Harness h,
        SourceLibraryRow source,
        int episode, {
        required bool pinned,
      }) async {
        for (int round = 0; round < 3; round++) {
          expect(
            await h.boundKeys(),
            unorderedEquals(<String>['S1E2 ← book-1', 'S1E$episode ← book-0']),
            reason: '第 $round 轮',
          );
          expect(await h.ratings(), <String, String>{
            if (pinned) 'book-0': kUserVerifiedMatchRating,
          });
          expect(await h.pinRow('book-0'), pinned ? (1, episode) : null);
          await scrape(h, source, primary);
        }
      }

      test('${primary.name}：指定 X 途中改成 Y，停在 Y', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 4);
        await scrape(h, source, primary, during: () => h.pin('book-0', (1, 5)));
        await stays(h, source, 5, pinned: true);
      });

      test('${primary.name}：指定行换了、还没改绑就落库，也停在 Y', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 4);
        await scrape(
          h,
          source,
          primary,
          during: () => h.db.setVideoEpisodeBindingOverride(
            'book-0',
            seasonNumber: 1,
            episodeNumber: 5,
          ),
        );
        await stays(h, source, 5, pinned: true);
      });

      test('${primary.name}：途中撤掉指定，回到照文件名', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 4);
        await scrape(
          h,
          source,
          primary,
          during: () => h.db.clearVideoEpisodeBindingOverride('book-0'),
        );
        await stays(h, source, 1, pinned: false);
      });

      test('${primary.name}：途中第一次指定，这一轮就按它落', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h);
        await scrape(h, source, primary, during: () => h.pin('book-0', (1, 6)));
        await stays(h, source, 6, pinned: true);
      });

      test('${primary.name}：旧版本留下的、分不清先后的指定，补齐时说明一次', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 4);
        // 旧版本途中改指定到第 5 集、之后没再刮：指定行是 5，绑着的是 4。
        await h.db.moveVideoEpisodePins(const <String, (int, int)>{
          'book-0': (1, 5),
        });
        List<String> repaired() => <String>[
          for (final String note in h.notes)
            if (note.contains('重新指定一次')) note,
        ];
        // 这一轮途中还改了别的文件的指定、要重算一遍：说明也不能丢。
        await scrape(h, source, primary, during: () => h.pin('book-1', (1, 6)));
        expect(
          repaired().single,
          allOf(contains('记着第 1 季第 5 集'), contains('绑在了第 1 季第 4 集')),
        );
        expect(await h.pinRow('book-0'), (1, 4));
        await scrape(h, source, primary);
        expect(repaired(), isEmpty);
        // 照说明重新指定一次就停在那里。
        await h.pin('book-0', (1, 5));
        await scrape(h, source, primary);
        expect((await h.placed())['book-0'], 'S1E5');
        expect(repaired(), isEmpty);
      });

      test('${primary.name}：不管指定的写入口（扫描、互联落地）也不抹掉它', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 4);
        await h.storeWith(
          source,
          _work(
            primary,
            primary == _anidb ? '100' : '42',
            seasons: <VideoMetadataSeason>[
              _season(1, <_Ep>[
                for (int e = 1; e <= 6; e++) (100 + e, 'T$e', null),
              ]),
            ],
          ),
          const <String, (int, int)>{},
        );
        await stays(h, source, 4, pinned: true);
      });
    }

    test('用户答过确认之后改了指定，重算时不再问一次', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[_FileSpec('Show/Show S01E01.mkv')],
        playlist: 'Show',
        folder: '',
      );
      await h.addFile(source, 'book-1', 'Show/Show S01E02.mkv');
      int asked = 0;
      await h.scrape(
        source,
        primary: _tmdb,
        hashing: false,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '42', seasons: _plainSeason(6)),
            _work(_tmdb, '43', seasons: _plainSeason(6)),
          ]),
        ],
        onConfirmation: (VideoSourceScrapeConfirmation confirmation) async {
          asked++;
          // 问完、资料还没落库，用户改了指定。
          await h.db.setVideoEpisodeBindingOverride(
            'book-0',
            seasonNumber: 1,
            episodeNumber: 5,
          );
          return confirmation.candidates.firstWhere(
            (VideoSourceScrapeConfirmationCandidate c) =>
                c.lookup.externalId == '43',
          );
        },
      );
      expect(asked, 1);
      // 确实重算过一遍。
      expect(
        h.log.where((String line) => line == 'tmdb.fetch tv 43'),
        hasLength(2),
      );
      expect((await h.placed())['book-0'], 'S1E5');
    });

    test('直接落的卡片两边都没有 id：集名挪走了就不写，只是改了集名照常更新', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[
          _FileSpec('Show/Show - 01.mkv'),
          _FileSpec('Show/Show - 02.mkv'),
        ],
        playlist: 'Show',
        folder: '',
      );
      Future<void> land(List<String> titles) => h.storeWith(
        source,
        _work(
          _tmdb,
          '42',
          seasons: <VideoMetadataSeason>[
            _season(1, <_Ep>[
              for (final String title in titles) (0, title, null),
            ]),
          ],
        ),
        const <String, (int, int)>{},
      );
      await land(<String>['A', 'B', 'C']);
      await h.pin('book-0', (1, 3));
      await land(<String>['A', 'B', 'C2']);
      expect(await h.bindings(), contains('S1E3 C2 ← book-0'));
      await land(<String>['Z', 'A', 'B', 'C2']);
      expect(await h.bindings(), <String>[
        'S1E1 A ← null',
        'S1E2 B ← book-1',
        'S1E3 C2 ← book-0',
      ]);
      expect(await h.pinRow('book-0'), (1, 3));
    });
  });
}

/// 不经刮削直接落的卡片（NFO、媒体服务器、互联）：有手动指定的季认不出来就不写，但不当成落完了。
void _directLandingInvariants(_Harness Function() harness) {
  group('landing：直接落的卡片与手动指定', () {
    /// 库里：第 1 季 A1～A3、第 2 季 B1～B3、第 4 季 D1；book-0 指定在 S2E1（B1）。
    Future<SourceLibraryRow> prepare(_Harness h) async {
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[
          _FileSpec('Show/Show - 01.mkv'),
          _FileSpec('Show/Show - 02.mkv'),
        ],
        playlist: 'Show',
        folder: '',
      );
      await h.store(
        source,
        _work(
          _tmdb,
          '42',
          seasons: <VideoMetadataSeason>[
            _season(1, const <_Ep>[
              (101, 'A1', null),
              (102, 'A2', null),
              (103, 'A3', null),
            ]),
            _season(2, const <_Ep>[
              (201, 'B1', null),
              (202, 'B2', null),
              (203, 'B3', null),
            ]),
            _season(4, const <_Ep>[(401, 'D1', null)]),
          ],
        ),
      );
      await h.pin('book-0', (2, 1));
      return source;
    }

    /// 对面换了编号：第 2 季是别的内容，原来的 B2、B3 排在第 3 季，没有 B1，也没有第 4 季。
    VideoMetadataWork renumbered() => _work(
      _tmdb,
      '42',
      seasons: <VideoMetadataSeason>[
        _season(1, const <_Ep>[
          (101, 'A1 new', null),
          (102, 'A2', null),
          (103, 'A3', null),
        ]),
        _season(2, const <_Ep>[(501, 'C1', null), (502, 'C2', null)]),
        _season(3, const <_Ep>[(202, 'B2', null), (203, 'B3', null)]),
      ],
    );

    const List<String> held = <String>[
      'S1E1 A1 new ← null',
      'S1E2 A2 ← book-1',
      'S1E3 A3 ← null',
      'S2E1 B1 ← book-0',
      'S2E2 B2 ← null',
      'S2E3 B3 ← null',
    ];

    Future<List<String>> notices(_Harness h) async => <String>[
      for (final VideoSourceScrapeRunRow run
          in await h.db.getVideoSourceScrapeRuns())
        if (run.scope == kVideoEpisodePinNoticeScope)
          for (final SourceScrapeIssue issue in decodeSourceScrapeReport(
            run.summaryJson,
          )!.warnings)
            '${issue.workTitle}：${issue.message}',
    ];

    test('互联：认不出的季不写、没有重复的集、不推进时刻；清掉指定后同一份再落一次', () async {
      final _Harness h = harness();
      await prepare(h);
      final int before =
          (await h.db.getAllVideoMetadataWorks()).single.updatedAt;
      const VideoMetadataWorkKey key = VideoMetadataWorkKey.collection(
        name: 'Show',
        collectionType: 'playlist',
      );
      final VideoMetadataWorkEntry entry = VideoMetadataWorkEntry(
        key: key,
        updatedAt: before + 1000,
        lockedFields: const <String>[],
        lookup: _lookup(_tmdb, '42', _tv),
        work: renumbered(),
      );
      Future<int> land() async => (await applyRemoteVideoMetadata(
        h.db,
        <VideoMetadataWorkEntry>[entry],
        onError: (Object error, StackTrace stack) =>
            Error.throwWithStackTrace(error, stack),
      )).applied;
      Future<int?> target() async => (await localVideoMetadataTargets(
        h.db,
        <VideoMetadataWorkKey>[key],
      ))[key];

      for (int round = 0; round < 2; round++) {
        expect(await land(), 1);
        expect(await h.bindings(), held);
        expect((await h.ratings())['book-0'], kUserVerifiedMatchRating);
        expect(
          (await h.db.getAllVideoMetadataWorks()).single.updatedAt,
          before,
        );
      }
      // 说一次就够，不是每次同步都记一条。
      expect(
        (await notices(h)).single,
        allOf(contains('第 2、3 季没有更新'), contains('先清除指定')),
      );

      final int? pinned = await target();
      expect(await target(), pinned);
      await h.db.clearVideoEpisodeBindingOverride('book-0');
      // 目标标识变了，按账会把这一份补拉回来。
      expect(await target(), isNot(pinned));
      expect(await land(), 1);
      expect(await h.bindings(), <String>[
        'S1E1 A1 new ← book-0',
        'S1E2 A2 ← book-1',
        'S1E3 A3 ← null',
        'S2E1 C1 ← null',
        'S2E2 C2 ← null',
        'S3E1 B2 ← null',
        'S3E2 B3 ← null',
      ]);
      expect(
        (await h.db.getAllVideoMetadataWorks()).single.updatedAt,
        before + 1000,
      );
      expect(await land(), 0);
    });

    test('互联：单条视频的目标标识也含它的指定，指定变了就补拉', () async {
      final _Harness h = harness();
      await prepare(h);
      Future<int?> target(String uid) async {
        final VideoMetadataWorkKey key = VideoMetadataWorkKey.book(uid);
        return (await localVideoMetadataTargets(h.db, <VideoMetadataWorkKey>[
          key,
        ]))[key];
      }

      final int? pinned = await target('book-0');
      final int? other = await target('book-1');
      expect(await target('book-0'), pinned);
      await h.pin('book-0', (2, 2));
      final int? moved = await target('book-0');
      expect(moved, isNot(pinned));
      await h.db.clearVideoEpisodeBindingOverride('book-0');
      expect(await target('book-0'), isNot(anyOf(pinned, moved)));
      expect(await target('book-1'), other);
    });

    test('指定的那一集资料里没有：只留它那一行，别的多余季集照删', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await prepare(h);
      await h.storeWith(
        source,
        _work(
          _tmdb,
          '42',
          seasons: <VideoMetadataSeason>[
            _season(1, const <_Ep>[(101, 'A1', null), (102, 'A2', null)]),
          ],
        ),
        const <String, (int, int)>{},
      );
      expect(await h.bindings(), <String>[
        'S1E1 A1 ← null',
        'S1E2 A2 ← book-1',
        'S2E1 B1 ← book-0',
      ]);
      expect(await notices(h), isEmpty);
    });

    test('资料源给同一集换了 id：集名没变就是同一集，新的集也写进来', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await prepare(h);
      await h.storeWith(
        source,
        _work(
          _tmdb,
          '42',
          seasons: <VideoMetadataSeason>[
            _season(2, const <_Ep>[
              (901, 'B1', null),
              (902, 'B2', null),
              (903, 'B3', null),
              (904, 'B4', null),
            ]),
          ],
        ),
        const <String, (int, int)>{},
      );
      expect(await h.bindings(), <String>[
        'S2E1 B1 ← book-0',
        'S2E2 B2 ← null',
        'S2E3 B3 ← null',
        'S2E4 B4 ← null',
      ]);
      expect(await h.episodeIds(_tmdb.name), contains('901'));
    });

    test('只是号码的集名不算数：id 不同就认不出', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await prepare(h);
      VideoMetadataWork named(int id) => _work(
        _tmdb,
        '42',
        seasons: <VideoMetadataSeason>[
          _season(2, <_Ep>[(id, 'Episode 1', null)]),
        ],
      );
      await h.storeWith(source, named(201), const <String, (int, int)>{});
      expect(await h.bindings(), <String>['S2E1 Episode 1 ← book-0']);
      await h.storeWith(source, named(901), const <String, (int, int)>{});
      expect(await h.episodeIds(_tmdb.name), <String>['201']);
      expect(await notices(h), hasLength(1));
    });

    test('NFO：认不出就整份先不落，每次启动零写入；清掉指定后再索引就落', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await prepare(h);
      final String folder = p.join(source.rootPath, 'Show');
      await File(p.join(folder, 'tvshow.nfo')).writeAsString(
        '<tvshow><title>From NFO</title>'
        '<uniqueid type="tmdb" default="true">42</uniqueid></tvshow>',
      );
      for (final (String name, int season, int episode, String title)
          in <(String, int, int, String)>[
            ('Show - 01', 2, 1, 'Other'),
            ('Show - 02', 1, 2, 'A2 nfo'),
          ]) {
        await File(p.join(folder, '$name.nfo')).writeAsString(
          '<episodedetails><title>$title</title><season>$season</season>'
          '<episode>$episode</episode></episodedetails>',
        );
      }
      final int before = DateTime.now().millisecondsSinceEpoch - 60000;
      await h.db.customStatement(
        'UPDATE video_metadata_works SET updated_at = ?',
        <Object?>[before],
      );
      Future<bool> index() => VideoSourceMetadataIndexer(h.db).index(source);
      final List<String> rows = await h.bindings();
      for (int round = 0; round < 2; round++) {
        expect(await index(), isFalse);
        expect(await h.bindings(), rows);
        final VideoMetadataWorkRow work =
            (await h.db.getAllVideoMetadataWorks()).single;
        expect((work.title, work.updatedAt), ('Show', before));
      }
      expect((await notices(h)).single, contains('第 2 季没有更新'));

      await h.db.clearVideoEpisodeBindingOverride('book-0');
      expect(await index(), isTrue);
      expect((await h.db.getAllVideoMetadataWorks()).single.title, 'From NFO');
      expect(await h.bindings(), contains('S2E1 Other ← null'));
      expect(await index(), isFalse);
    });

    test('确定没有它那一集的别的来源的文件只解绑，不照文件名去顶掉别人', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await prepare(h);
      await h.db.clearVideoEpisodeBindingOverride('book-0');
      final SourceLibraryRow other = await h.addSource();
      await h.addFile(other, 'book-9', 'Show/Show - 02.mkv');
      await h.db.rebindVideoEpisodeToBook(
        workId: (await h.db.getAllVideoMetadataWorks()).single.id,
        bookUid: 'book-9',
        seasonNumber: 2,
        episodeNumber: 3,
      );
      // book-1 还没绑上：它只是暂按文件名放，排在别的文件后面。
      await h.db.customStatement(
        'UPDATE video_metadata_episodes SET book_uid = NULL '
        "WHERE book_uid = 'book-1'",
      );
      await VideoMetadataDatabaseStore(h.db).apply(
        (await VideoSourceWorkPlanner(h.db).plan(source)).single,
        renumbered(),
        tentativeBooks: const <String>{'book-1'},
        displacedBooks: const <String>{'book-9'},
      );
      expect(await h.placed(), <String, String>{
        'book-0': 'S1E1',
        'book-1': 'S1E2',
      });
    });

    /// 只带 TMDB 交叉 id 的 NFO：与 MAL 身份说的不是一回事，也不矛盾。
    Future<void> writeNfo(SourceLibraryRow source) =>
        File(p.join(source.rootPath, 'Show', 'tvshow.nfo')).writeAsString(
          '<tvshow><title>Show</title><plot>NFO plot</plot>'
          '<uniqueid type="tmdb">7</uniqueid></tvshow>',
        );

    /// 两个来源共用的合集，MAL 主源：book-0、book-1 在 source，book-9 在 other。
    Future<(SourceLibraryRow, SourceLibraryRow)> shared(_Harness h) async {
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[
          _FileSpec('Show/Show S01E01.mkv'),
          _FileSpec('Show/Show S01E02.mkv'),
        ],
        playlist: 'Show',
        folder: '',
      );
      final SourceLibraryRow other = await h.addSource();
      await h.addFile(other, 'book-9', 'Show/Show S01E03.mkv');
      return (source, other);
    }

    VideoMetadataWork show(
      VideoMetadataProviderKind provider,
      String id, [
      String mark = '',
    ]) => _work(
      provider,
      id,
      seasons: <VideoMetadataSeason>[
        _season(1, <_Ep>[
          (101, 'A1$mark', null),
          (102, 'A2$mark', null),
          (103, 'A3$mark', null),
        ]),
      ],
    ).copyWith(plot: 'plot$mark');

    List<_Provider> malAndTmdb() => <_Provider>[
      _Provider(_mal, <VideoMetadataWork>[show(_mal, '42')]),
      _Provider(_tmdb, <VideoMetadataWork>[show(_tmdb, '7')]),
    ];

    /// 首季 42、续作 43，集名与简介带 [mark]。
    List<_Provider> marked(String mark) => <_Provider>[
      _Provider(_mal, <VideoMetadataWork>[
        show(_mal, '42', mark),
        _work(
          _mal,
          '43',
          title: 'Show 2nd Season',
          seasons: <VideoMetadataSeason>[
            _season(1, <_Ep>[(201, 'W1$mark', null)]),
          ],
        ),
      ]),
      _Provider(_tmdb, <VideoMetadataWork>[
        _work(
          _tmdb,
          '7',
          seasons: <VideoMetadataSeason>[
            _season(1, <_Ep>[
              (101, 'A1$mark', null),
              (102, 'A2$mark', null),
              (103, 'A3$mark', null),
              (201, 'W1$mark', null),
            ]),
          ],
        ).copyWith(plot: 'plot$mark'),
      ]),
    ];

    test('一批里后一个来源沿用认出来的作品，不当成用户这次的指定去否定它的 NFO', () async {
      final _Harness h = harness();
      final (SourceLibraryRow source, SourceLibraryRow other) = await shared(h);
      await writeNfo(other);
      await h.scrape(
        source,
        primary: _mal,
        hashing: false,
        providers: malAndTmdb(),
        then: <SourceLibraryRow>[other],
      );
      expect(h.notes, isNot(contains(contains('作品身份不一致'))));
      expect(
        (await h.db.getAllVideoMetadataWorks()).single.overview,
        'NFO plot',
      );
    });

    test('途中改了指定要重算：认出来的作品同样不去否定 NFO', () async {
      final _Harness h = harness();
      final (SourceLibraryRow source, _) = await shared(h);
      await writeNfo(source);
      Future<void> scrape({Future<void> Function()? during}) => h.scrape(
        source,
        primary: _mal,
        hashing: false,
        providers: malAndTmdb(),
        during: during,
      );
      await scrape();
      h.log.clear();
      await scrape(during: () => h.pin('book-0', (1, 3)));
      expect(
        h.log.where((String request) => request == 'mal.fetch tv 42'),
        hasLength(2),
      );
      expect(h.notes, isNot(contains(contains('作品身份不一致'))));
      expect(
        (await h.db.getAllVideoMetadataWorks()).single.overview,
        'NFO plot',
      );
    });

    test('一批里两个来源语言不同：整张卡片用先刮的那个来源的语言', () async {
      final _Harness h = harness();
      final (SourceLibraryRow source, SourceLibraryRow other) = await shared(h);
      // 续作只有 other 里有：先刮 source 时没问过，轮到 other 才去取。
      await h.addFile(other, 'book-10', 'Show/Show S02E01.mkv');
      for (final (SourceLibraryRow of, String locale)
          in <(SourceLibraryRow, String)>[(source, 'en'), (other, 'ja')]) {
        await h.db.customStatement(
          'UPDATE video_source_scrape_settings SET metadata_locale = ? '
          'WHERE source_id = ?',
          <Object?>[locale, of.id],
        );
      }
      for (final (SourceLibraryRow first, SourceLibraryRow second, String mark)
          in <(SourceLibraryRow, SourceLibraryRow, String)>[
            (source, other, ' en'),
            (other, source, ' ja'),
          ]) {
        await h.scrape(
          first,
          primary: _mal,
          fribb: _fribbCours,
          hashing: false,
          providers: marked(''),
          localized: <String, List<_Provider>>{
            for (final String locale in <String>['en', 'ja'])
              locale: marked(' $locale'),
          },
          then: <SourceLibraryRow>[second],
        );
        expect(
          (await h.db.getAllVideoMetadataWorks()).single.overview,
          'plot$mark',
        );
        expect(await h.bindings(), <String>[
          'S1E1 A1$mark ← book-0',
          'S1E2 A2$mark ← book-1',
          'S1E3 A3$mark ← book-9',
          'S2E1 W1$mark ← book-10',
        ]);
      }
    });

    for (final bool batched in <bool>[true, false]) {
      test('别的来源绑着续作：${batched ? '同一批' : '分开'}后刮只有首季的来源，续作那一季不被删', () async {
        final _Harness h = harness();
        final (SourceLibraryRow source, SourceLibraryRow other) = await shared(
          h,
        );
        await h.addFile(other, 'book-10', 'Show/Show S02E01.mkv');
        Future<void> scrape(
          SourceLibraryRow of, [
          List<SourceLibraryRow> then = const <SourceLibraryRow>[],
        ]) => h.scrape(
          of,
          primary: _mal,
          fribb: _fribbCours,
          hashing: false,
          providers: marked(''),
          then: then,
        );
        if (batched) {
          await scrape(other, <SourceLibraryRow>[source]);
        } else {
          await scrape(other);
          await scrape(source);
        }
        expect(await h.bindings(), <String>[
          'S1E1 A1 ← book-0',
          'S1E2 A2 ← book-1',
          'S1E3 A3 ← book-9',
          'S2E1 W1 ← book-10',
        ]);
      });
    }

    test('清掉指定后先刮别的来源：「指定撤掉了」不能洗掉，轮到它时重新判定', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await prepare(h);
      final SourceLibraryRow other = await h.addSource();
      await h.addFile(other, 'book-9', 'Show/Show S01E03.mkv');
      Future<void> scrape(SourceLibraryRow of) => h.scrape(
        of,
        primary: _tmdb,
        hashing: false,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(
              _tmdb,
              '42',
              seasons: <VideoMetadataSeason>[
                _season(1, const <_Ep>[
                  (101, 'A1', null),
                  (102, 'A2', null),
                  (103, 'A3', null),
                ]),
                _season(2, const <_Ep>[
                  (201, 'B1', null),
                  (202, 'B2', null),
                  (203, 'B3', null),
                ]),
              ],
            ),
          ]),
        ],
      );
      await scrape(source);
      expect((await h.placed())['book-0'], 'S2E1');
      await h.db.clearVideoEpisodeBindingOverride('book-0');
      await scrape(other);
      expect((await h.placed())['book-0'], 'S2E1');
      expect((await h.ratings())['book-0'], kReleasedVideoMatchRating);
      await scrape(source);
      expect((await h.placed())['book-0'], 'S1E1');
      expect((await h.ratings())['book-0'], isNull);
    });
  });
}

/// 条目序号和 TMDB 季号对不上的映射表：0 是首季，第 2 季没有收录，第 3 季拆成 2（前半）/ 1（后半）两个条目。
/// 排出来是 0、2、1（第 2 季的条目 3 收录后是 0、3、2、1）。
String _fribbSplit([Set<int> listed = const <int>{0, 1, 2}]) =>
    jsonEncode(<Object?>[
      for (final (int index, int season, int offset) in <(int, int, int)>[
        (0, 1, 0),
        (1, 3, 12),
        (2, 3, 0),
        (3, 2, 0),
      ])
        if (listed.contains(index))
          <String, Object?>{
            'anidb_id': 100 + index,
            'mal_id': 42 + index,
            'themoviedb_id': <String, int>{'tv': 7},
            'season': <String, int>{'tvdb': season, 'tmdb': season},
            'episode_offset': <String, int>{'tvdb': offset, 'tmdb': offset},
            'type': 'TV',
          },
    ]);

/// 绑定跟着内容走，不跟着号码走：卡片按 TMDB 编号还是按条目序号编，随这一轮展没展开变，绑着的
/// 那一集始终是同一集。
void _renumberedInvariants(_Harness Function() harness) {
  group('renumbered：卡片换编号，绑定还是那一集', () {
    List<_Ep> episodes(int season, int from, int to, int idBase) => <_Ep>[
      for (int e = from; e <= to; e++)
        (idBase + season * 100 + e, 'T$season-$e', null),
    ];

    Future<void> scrape(
      _Harness h,
      SourceLibraryRow source,
      VideoMetadataProviderKind primary, {
      required bool hashing,
      Set<int> listed = const <int>{0, 1, 2},
      bool tmdbDown = false,
      Set<int> entriesDown = const <int>{},
      Future<void> Function()? during,
      bool automatic = false,
      List<SourceLibraryRow> then = const <SourceLibraryRow>[],
    }) {
      final int first = primary == _anidb ? 100 : 42;
      VideoMetadataWork entry(int index, List<_Ep> own) => _work(
        primary,
        '${first + index}',
        title: index == 0 ? 'Show' : 'Show Part $index',
        episodeCount: own.length,
        extraIds: const <(String, String)>[('tmdb', '7')],
        seasons: <VideoMetadataSeason>[
          _season(1, own).copyWith(
            ids: <VideoMetadataId>[
              VideoMetadataId(type: primary.name, value: '${first + index}'),
            ],
          ),
        ],
      );
      return h.scrape(
        source,
        primary: primary,
        confirmed: automatic ? null : _lookup(primary, '$first', _tv),
        then: then,
        fribb: primary == _bangumi ? null : _fribbSplit(listed),
        malIds: const <int>{42},
        hashing: hashing,
        during: during,
        providers: <_Provider>[
          _Provider(
            _tmdb,
            <VideoMetadataWork>[
              _work(
                _tmdb,
                '7',
                seasons: <VideoMetadataSeason>[
                  _season(1, episodes(1, 1, 12, 7000)),
                  _season(2, episodes(2, 1, 3, 7000)),
                  _season(3, episodes(3, 1, 24, 7000)),
                ],
              ),
            ],
            worksDown: <String>{if (tmdbDown) '7'},
          ),
          _Provider(
            primary,
            <VideoMetadataWork>[
              entry(0, episodes(1, 1, 12, 0)),
              entry(1, episodes(3, 13, 24, 0)),
              entry(2, episodes(3, 1, 12, 0)),
              entry(3, episodes(2, 1, 3, 0)),
            ],
            unlisted: <String>{for (int i = 1; i <= 3; i++) '${first + i}'},
            worksDown: <String>{
              for (final int index in entriesDown) '${first + index}',
            },
          ),
        ],
      );
    }

    for (final (VideoMetadataProviderKind primary, bool pinned, bool hashing)
        in <(VideoMetadataProviderKind, bool, bool)>[
          for (final VideoMetadataProviderKind primary
              in <VideoMetadataProviderKind>[_mal, _anidb, _bangumi])
            for (final (bool pinned, bool hashing) in <(bool, bool)>[
              (true, false),
              (true, true),
              (false, false),
            ])
              (primary, pinned, hashing),
        ]) {
      final String label =
          '${primary.name}|${pinned ? '指定' : '核对过'}|'
          '${hashing ? '有哈希' : '没哈希'}';

      /// 首轮照文件名刮好（只有第 1 季，不展开），再像季集对话框那样把 book-0 绑到第 [season] 季
      /// 第 1 集。
      Future<SourceLibraryRow> prepare(_Harness h, int season) async {
        final SourceLibraryRow source = await h.library(
          const <_FileSpec>[
            _FileSpec('Show/Show - 01.mkv'),
            _FileSpec('Show/Show - 02.mkv'),
          ],
          playlist: 'Show',
          folder: '',
        );
        await scrape(h, source, primary, hashing: false);
        expect(await h.bindings(), contains('S${season}E1 T$season-1 ← null'));
        if (pinned) {
          await h.db.setVideoEpisodeBindingOverride(
            'book-0',
            seasonNumber: season,
            episodeNumber: 1,
          );
        }
        await h.db.rebindVideoEpisodeToBook(
          workId: (await h.db.getAllVideoMetadataWorks()).single.id,
          bookUid: 'book-0',
          seasonNumber: season,
          episodeNumber: 1,
        );
        if (!pinned) await h.markVerified(<String>['book-0']);
        if (hashing) {
          await h.setIdentity('book-0', _id(1, '13', 'T$season-1'));
        }
        return source;
      }

      Future<void> expectBound(_Harness h, String slot, String title) async {
        final List<String> rows = await h.bindings();
        final String reason = '$rows\n${h.notes}';
        expect(rows.where((String row) => row.endsWith('← book-0')), <String>[
          '$slot $title ← book-0',
        ], reason: reason);
        // 没有别的集顶着它的名字。
        expect(
          rows.where((String row) => row.contains(' $title ')),
          hasLength(1),
          reason: reason,
        );
        expect(
          (await h.ratings())['book-0'],
          pinned ? kUserVerifiedMatchRating : anyOf('title', 'dateAndTitle'),
          reason: reason,
        );
      }

      test('$label：TMDB 的季号不当成条目序号', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 3);
        for (int round = 0; round < 2; round++) {
          await scrape(h, source, primary, hashing: hashing);
          await expectBound(h, 'S3E1', 'T3-1');
          expect(await h.bindings(), contains('S1E2 T1-2 ← book-1'));
        }
      });
      if (primary == _bangumi) continue;

      /// 另外两个文件写明季号，卡片展开成条目编号：第 3 季在卡片第 2 季，第 3 季后半在卡片第 3 季。
      Future<void> addOthers(_Harness h, SourceLibraryRow source) async {
        await h.addFile(source, 'book-2', 'Show/Show S03E02.mkv');
        await h.addFile(source, 'book-3', 'Show/Show S03E13.mkv');
      }

      test('$label：别的文件让卡片展开，绑定换到新编号', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 3);
        await addOthers(h, source);
        for (final bool tmdbDown in <bool>[false, false, true, false]) {
          await scrape(
            h,
            source,
            primary,
            hashing: hashing,
            tmdbDown: tmdbDown,
          );
          await expectBound(h, 'S2E1', 'T3-1');
          expect(
            await h.bindings(),
            containsAll(<String>['S2E2 T3-2 ← book-2', 'S3E1 T3-13 ← book-3']),
          );
        }
      });

      /// 同上，这两个文件在另一个来源里。
      Future<SourceLibraryRow> addOtherSource(_Harness h) async {
        final SourceLibraryRow other = await h.addSource();
        await addOthers(h, other);
        return other;
      }

      test('$label：同一合集里别的来源刮出新编号，这个来源的绑定也跟着换', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 3);
        final SourceLibraryRow other = await addOtherSource(h);
        for (final SourceLibraryRow scraped in <SourceLibraryRow>[
          other,
          other,
          source,
          other,
        ]) {
          await scrape(h, scraped, primary, hashing: hashing);
          await expectBound(h, 'S2E1', 'T3-1');
          if (pinned) expect(await h.pinRow('book-0'), (2, 1));
          expect(
            await h.bindings(),
            containsAll(<String>[
              'S1E2 T1-2 ← book-1',
              'S2E2 T3-2 ← book-2',
              'S3E1 T3-13 ← book-3',
            ]),
          );
        }
      });

      test('$label：一批刮两个来源，后一个用现成的结果，不重取', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 3);
        final SourceLibraryRow other = await addOtherSource(h);
        await scrape(h, other, primary, hashing: hashing);
        if (pinned) await h.pin('book-3', (3, 2));
        Future<int> requests(List<SourceLibraryRow> then) async {
          h.log.clear();
          await scrape(
            h,
            other,
            primary,
            hashing: hashing,
            automatic: true,
            then: then,
          );
          await expectBound(h, 'S2E1', 'T3-1');
          expect(
            await h.bindings(),
            containsAll(<String>[
              'S1E2 T1-2 ← book-1',
              'S2E2 T3-2 ← book-2',
              pinned ? 'S3E2 T3-14 ← book-3' : 'S3E1 T3-13 ← book-3',
            ]),
          );
          return h.log.length;
        }

        final int alone = await requests(const <SourceLibraryRow>[]);
        expect(alone, greaterThan(0));
        expect(await requests(<SourceLibraryRow>[source]), alone);
      });

      test('$label：一批刮两个来源，后一个的新文件按它自己的编号落', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 3);
        await addOthers(h, source);
        await scrape(h, source, primary, hashing: hashing);
        final SourceLibraryRow other = await h.addSource();
        await h.addFile(other, 'book-4', 'Show/Show S03E03.mkv');
        await h.addFile(other, 'book-5', 'Show/Show S03E14.mkv');
        await scrape(
          h,
          source,
          primary,
          hashing: hashing,
          automatic: true,
          then: <SourceLibraryRow>[other],
        );
        await expectBound(h, 'S2E1', 'T3-1');
        expect(
          await h.bindings(),
          containsAll(<String>[
            'S2E2 T3-2 ← book-2',
            'S2E3 T3-3 ← book-4',
            'S3E1 T3-13 ← book-3',
            'S3E2 T3-14 ← book-5',
          ]),
        );
      });

      if (pinned) {
        test('$label：别的来源的指定暂时没绑上，换编号时指定行也改写', () async {
          final _Harness h = harness();
          await prepare(h, 3);
          final SourceLibraryRow other = await addOtherSource(h);
          await h.db.unbindVideoMetadataEpisodes(<String>['book-0']);
          await scrape(h, other, primary, hashing: hashing);
          expect(await h.pinRow('book-0'), (2, 1));
          await expectBound(h, 'S2E1', 'T3-1');
        });

        test('$label：直接落的卡片换了编号、又没有可比的 id，那一季不写', () async {
          final _Harness h = harness();
          final SourceLibraryRow source = await prepare(h, 3);
          await scrape(h, source, primary, hashing: hashing);
          VideoMetadataSeason bare(int season, String from, int count) =>
              _season(season, <_Ep>[
                for (int e = 1; e <= count; e++) (0, '$from-$e', null),
              ]);
          Future<void> land(List<VideoMetadataSeason> seasons) => h.storeWith(
            source,
            _work(primary, primary == _anidb ? '100' : '42', seasons: seasons),
            const <String, (int, int)>{},
          );
          // 对面按条目编号：第 3 季在它的第 2 季，它的第 3 季是第 3 季后半。
          await land(<VideoMetadataSeason>[
            bare(1, 'N1', 12),
            bare(2, 'N3', 3),
            bare(3, 'N1b', 12),
          ]);
          List<String> rows = await h.bindings();
          expect(rows, contains('S3E1 T3-1 ← book-0'));
          expect(rows, isNot(contains(contains('N1b'))));
          expect(rows, contains('S1E2 N1-2 ← book-1'));
          expect((await h.ratings())['book-0'], kUserVerifiedMatchRating);
          // 那一季整个没提到，也不能当成没有。
          await land(<VideoMetadataSeason>[bare(1, 'N1', 12)]);
          rows = await h.bindings();
          expect(rows, contains('S3E1 T3-1 ← book-0'));
          expect(await h.pinRow('book-0'), (3, 1));
        });

        test('$label：改绑时被挤走的文件，它的指定还是那一集', () async {
          final _Harness h = harness();
          final SourceLibraryRow source = await prepare(h, 3);
          await addOthers(h, source);
          await scrape(h, source, primary, hashing: hashing);
          // 旧版本留下的样子：换过编号，指定行还是旧号。
          await h.db.moveVideoEpisodePins(const <String, (int, int)>{
            'book-0': (3, 1),
          });
          await h.pin('book-1', (2, 1));
          expect(await h.pinRow('book-0'), (2, 1));
          await h.pin('book-1', (1, 5));
          await scrape(h, source, primary, hashing: hashing);
          await expectBound(h, 'S2E1', 'T3-1');
        });

        test('$label：换编号时指定行一起改写，旧编号上另有内容也不认它', () async {
          final _Harness h = harness();
          final SourceLibraryRow source = await prepare(h, 3);
          await addOthers(h, source);
          await scrape(h, source, primary, hashing: hashing);
          expect(await h.pinRow('book-0'), (2, 1));
          // 分集行没了，位置也不丢。
          await h.db.unbindVideoMetadataEpisodes(<String>['book-0']);
          await scrape(h, source, primary, hashing: hashing);
          await expectBound(h, 'S2E1', 'T3-1');
        });

        test('$label：换过编号再挪走、撤销，还是那一集', () async {
          final _Harness h = harness();
          final SourceLibraryRow source = await prepare(h, 3);
          await addOthers(h, source);
          await scrape(h, source, primary, hashing: hashing);
          final VideoRegroupResult moved = await h.moveOut('book-0');
          expect(await h.pinRow('book-0'), isNull);
          final VideoRegroupRevert back = await revertVideoRegroup(
            h.db,
            jsonDecode(jsonEncode(moved.undo)),
          );
          expect(back.reverted, 1);
          for (int round = 0; round < 2; round++) {
            await scrape(h, source, primary, hashing: hashing);
            await expectBound(h, 'S2E1', 'T3-1');
          }
        });

        test('$label：挪走期间卡片换了编号，撤销时按内容找回', () async {
          final _Harness h = harness();
          final SourceLibraryRow source = await prepare(h, 3);
          // 先把别的文件加进来，挪走之后作品仍是这个合集。
          await addOthers(h, source);
          final VideoRegroupResult moved = await h.moveOut('book-0');
          await scrape(h, source, primary, hashing: hashing);
          expect(
            await h.bindings(),
            containsAll(<String>['S2E1 T3-1 ← null', 'S3E1 T3-13 ← book-3']),
          );
          final VideoRegroupRevert back = await revertVideoRegroup(
            h.db,
            jsonDecode(jsonEncode(moved.undo)),
          );
          expect(back.reverted, 1);
          expect(await h.pinRow('book-0'), (2, 1));
          expect(await h.bindings(), contains('S2E1 T3-1 ← book-0'));
          await scrape(h, source, primary, hashing: hashing);
          await expectBound(h, 'S2E1', 'T3-1');
          expect(await h.bindings(), contains('S3E1 T3-13 ← book-3'));
        });

        test('$label：换编号的一轮途中改了指定，按新指定的那一集落', () async {
          final _Harness h = harness();
          final SourceLibraryRow source = await prepare(h, 3);
          await addOthers(h, source);
          await scrape(
            h,
            source,
            primary,
            hashing: hashing,
            during: () => h.pin('book-0', (3, 3)),
          );
          for (int round = 0; round < 2; round++) {
            await expectBound(h, 'S2E3', 'T3-3');
            expect(await h.pinRow('book-0'), (2, 3));
            await scrape(h, source, primary, hashing: hashing);
          }
        });

        for (final bool repinned in <bool>[false, true]) {
          test('$label：撤销认领，指定跟着回到旧卡片'
              '${repinned ? '，期间改过的以新的为准' : ''}', () async {
            final _Harness h = harness();
            final SourceLibraryRow source = await prepare(h, 3);
            await addOthers(h, source);
            final Directory backups = await Directory.systemTemp.createTemp(
              'fushi_pin_claim_',
            );
            addTearDown(() => backups.delete(recursive: true));
            final int collection =
                (await h.db.getAllVideoMetadataWorks()).single.collectionId!;
            final VideoWorkClaimSnapshot snapshot =
                await captureVideoWorkClaimSnapshot(
                  h.db,
                  'collection:$collection',
                  backupDirectory: backups,
                );
            await scrape(h, source, primary, hashing: hashing);
            if (repinned) await h.pin('book-0', (2, 3));
            expect(
              (await revertVideoWorkClaim(
                h.db,
                snapshot,
                claimedIdentity:
                    '${primary.name}:${primary == _anidb ? 100 : 42}',
                stagingParent: backups,
              )).status,
              VideoWorkClaimRevertStatus.restored,
            );
            final int episode = repinned ? 3 : 1;
            expect(await h.pinRow('book-0'), (3, episode));
            await scrape(h, source, primary, hashing: hashing);
            await expectBound(h, 'S2E$episode', 'T3-$episode');
          });
        }

        test('$label：以前的版本换了编号没改写指定行，照样认得', () async {
          final _Harness h = harness();
          final SourceLibraryRow source = await prepare(h, 3);
          await addOthers(h, source);
          await scrape(h, source, primary, hashing: hashing);
          await h.db.moveVideoEpisodePins(const <String, (int, int)>{
            'book-0': (3, 1),
          });
          await scrape(h, source, primary, hashing: hashing);
          await expectBound(h, 'S2E1', 'T3-1');
          expect(await h.pinRow('book-0'), (2, 1));
        });
      }

      test('$label：展开的一轮 TMDB 取不到，别的集不盖上来', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 3);
        await h.addFile(source, 'book-3', 'Show/Show S03E13.mkv');
        await h.addFile(source, 'book-2', 'Show/Show S03E02.mkv');
        for (int round = 0; round < 2; round++) {
          await scrape(h, source, primary, hashing: hashing, tmdbDown: true);
          final List<String> rows = await h.bindings();
          expect(rows, contains('S3E1 T3-1 ← book-0'), reason: '$rows');
        }
        await scrape(h, source, primary, hashing: hashing);
        await expectBound(h, 'S2E1', 'T3-1');
        expect(await h.bindings(), contains('S3E1 T3-13 ← book-3'));
      });

      test('$label：展开的一轮有条目取不到，旧集名不贴到别的集上', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 3);
        await addOthers(h, source);
        await scrape(
          h,
          source,
          primary,
          hashing: hashing,
          entriesDown: const <int>{1},
        );
        await expectBound(h, 'S2E1', 'T3-1');
        expect(await h.bindings(), contains('S3E1 T3-13 ← book-3'));
      });

      test('$label：只有 TMDB 有的季在展开的卡片里没有位置，绑定留在原处', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 2);
        await addOthers(h, source);
        for (int round = 0; round < 2; round++) {
          await scrape(h, source, primary, hashing: hashing);
          await expectBound(h, 'S2E1', 'T2-1');
        }
      });

      test('$label：映射表里多出一个条目，已绑的条目往后挪', () async {
        final _Harness h = harness();
        final SourceLibraryRow source = await prepare(h, 3);
        await h.addFile(source, 'book-2', 'Show/Show S03E02.mkv');
        await scrape(h, source, primary, hashing: hashing);
        await expectBound(h, 'S2E1', 'T3-1');
        await h.removeFile('book-2');
        for (int round = 0; round < 2; round++) {
          await scrape(
            h,
            source,
            primary,
            hashing: hashing,
            listed: const <int>{0, 1, 2, 3},
          );
          await expectBound(h, 'S3E1', 'T3-1');
        }
      });
    }
  });
}

Future<void> _runSeasonEvent(
  _Harness h,
  _MatrixLayout layout,
  VideoMetadataProviderKind primary,
  _SeasonEvent event,
) async {
  final bool perSeason = primary == _mal || primary == _anidb;
  final String key = _eventKey(layout, primary, event);
  String inLayout(int episode) =>
      '${layout.folder}/${layout.file}0$episode.mkv';
  final SourceLibraryRow source = await h.library(
    <_FileSpec>[for (int e = 1; e <= 3; e++) _FileSpec(inLayout(e))],
    playlist: 'Show',
    folder: '',
  );
  final Future<void> Function(SourceLibraryRow, {String? fribb, bool automatic})
  scrape = _eventScrape(h, primary);
  // Bangumi 一个条目只是一季：合集里有了首季的文件，这个条目就归首季，第 2 季的集它没有。
  final bool absent =
      primary == _bangumi &&
      layout.season == 2 &&
      event == _SeasonEvent.addDuplicate;
  String? truth(int episode) => absent ? null : 'S${layout.season}E$episode';

  if (event == _SeasonEvent.storedRight || event == _SeasonEvent.storedWrong) {
    final int season = event == _SeasonEvent.storedRight
        ? layout.season
        : 3 - layout.season;
    await h.storeWith(
      source,
      _work(
        primary,
        primary == _anidb ? '100' : '42',
        seasons: <VideoMetadataSeason>[
          for (int s = 1; s <= 2; s++)
            _season(s, <_Ep>[
              for (int e = 1; e <= 3; e++) (s * 100 + e, 'T$s-$e', null),
            ]),
        ],
      ),
      <String, (int, int)>{
        for (int e = 1; e <= 3; e++) 'book-${e - 1}': (season, e),
      },
    );
  }
  await scrape(
    source,
    fribb: switch (event) {
      _SeasonEvent.mappingDown => 'not json',
      _SeasonEvent.mappingShort => _fribbShow,
      _ => _fribbCours,
    },
    automatic: event == _SeasonEvent.automatic,
  );
  final Map<String, String> before = await h.placed();

  final Set<String> touched = <String>{};
  switch (event) {
    case _SeasonEvent.pinSpecial:
    case _SeasonEvent.pinThird:
    case _SeasonEvent.pinRight:
      touched.add('book-2');
      await h.db.setVideoEpisodeBindingOverride(
        'book-2',
        seasonNumber: switch (event) {
          _SeasonEvent.pinSpecial => 0,
          _SeasonEvent.pinThird => 3,
          _ => layout.season,
        },
        episodeNumber: event == _SeasonEvent.pinRight ? 3 : 1,
      );
    case _SeasonEvent.addDuplicate:
      touched.add('added');
      await h.addFile(source, 'added', 'Show/[Sub] Show - 01v2.mkv');
    case _SeasonEvent.addNext:
      touched.add('added');
      await h.addFile(source, 'added', inLayout(4));
    case _SeasonEvent.remove:
      touched.add('book-2');
      await h.removeFile('book-2');
    case _:
      break;
  }
  await scrape(source);
  final Map<String, String> after = await h.placed();
  final List<String> notes = h.seasonNotes;
  final List<int> judged = <int>[
    for (int e = 1; e <= 3; e++)
      if (!touched.contains('book-${e - 1}')) e,
  ];
  final String right = <String>[
    for (final int e in judged) after['book-${e - 1}'] == truth(e) ? '1' : '0',
  ].join();
  final String? dump = Platform.environment['SEASON_MATRIX_DUMP'];
  if (dump != null) {
    _dumpMatrixCell(
      dump,
      key,
      right: right,
      noted: notes.isNotEmpty,
      detail: 'before=$before after=$after',
    );
    return;
  }

  final String state = '首刮 $before\n之后 $after\n说明 $notes';
  await scrape(source);
  expect(await h.placed(), after, reason: '同一输入再刮一次变了：$state');
  expect(h.seasonNotes, notes, reason: '同一输入再刮一次说明变了');

  if (touched.isNotEmpty) {
    for (final int e in judged) {
      final String uid = 'book-${e - 1}';
      if (!absent && before[uid] == truth(e)) {
        expect(after[uid], truth(e), reason: '动了别的文件，$uid 跟着变：$state');
      }
    }
  }

  if (event == _SeasonEvent.mappingDown || event == _SeasonEvent.mappingShort) {
    final _Harness fresh = await _Harness.create();
    addTearDown(fresh.dispose);
    final SourceLibraryRow same = await fresh.library(
      <_FileSpec>[for (int e = 1; e <= 3; e++) _FileSpec(inLayout(e))],
      playlist: 'Show',
      folder: '',
    );
    await _eventScrape(fresh, primary)(same);
    expect(after, await fresh.placed(), reason: '与一开始就有映射表不同：$state');
    expect(notes, fresh.seasonNotes);
  }

  // 说明的内容就是实际绑到的季。
  for (final String note in notes) {
    expect(note, contains('写着第 2 季'), reason: note);
    for (final Match season in RegExp('暂按第 (\\d+) 季').allMatches(note)) {
      expect(
        after.values.any((String at) => at.startsWith('S${season.group(1)}E')),
        isTrue,
        reason: '说明与绑定不符：$state',
      );
    }
  }
  _checkMatrixCell(
    key,
    right: right,
    noted: notes.isNotEmpty,
    certain:
        _certainLayouts.contains(layout.name) ||
        (layout.name == '译名+季' && primary == _tmdb),
    reason: state,
  );
  if (perSeason && event == _SeasonEvent.again) {
    // 映射表里有那一季、首季也装得下的目录都绑到同一季，不拆开。
    expect(
      <String>{for (final String at in after.values) at.split('E').first},
      hasLength(1),
      reason: state,
    );
  }
}

void _dumpMatrixCell(
  String path,
  String key, {
  required String right,
  required bool noted,
  required String detail,
}) => File(path).writeAsStringSync(
  '$key\t$right\t$noted\t${detail.replaceAll(RegExp(r'\s+'), ' ')}\n',
  mode: FileMode.append,
);

/// 一格的三条判据：基线绑对的文件现在也对；没绑对的必须发了说明并且登记在
/// [seasonMatrixUnresolved]（登记了又绑对的要划掉）；确定又绑对的不发说明。
void _checkMatrixCell(
  String key, {
  required String right,
  required bool noted,
  required bool certain,
  required String reason,
}) {
  final String base = seasonMatrixBaseline[key]!;
  expect(base, hasLength(right.length), reason: '基线表过期：$key');
  final bool worse = <bool>[
    for (int i = 0; i < right.length; i++) base[i] == '1' && right[i] == '0',
  ].contains(true);
  expect(worse, _traded.contains(key), reason: '基线 $base，现在 $right：$reason');
  final bool resolved = !right.contains('0');
  expect(
    seasonMatrixUnresolved.contains(key),
    !resolved,
    reason: resolved ? '已经绑对，从未解决清单里划掉' : '没绑对又不在未解决清单里：$reason',
  );
  if (!resolved) {
    expect(noted, isTrue, reason: '没绑对也没说明：$reason');
  } else if (certain) {
    expect(noted, isFalse, reason: '确定又绑对，不该发说明：$reason');
  }
}

/// 具体的回归样本；上面的性质一格三个文件、各季等长，够不着的形状放这里。
void _seasonRegressions(_Harness Function() harness) {
  List<VideoMetadataSeason> seasons(String prefix, Map<int, int> counts) =>
      <VideoMetadataSeason>[
        for (final MapEntry<int, int> season in counts.entries)
          _season(season.key, <_Ep>[
            for (int e = 1; e <= season.value; e++)
              (season.key * 100 + e, '$prefix${season.key}-$e', null),
          ]),
      ];
  Future<SourceLibraryRow> library(List<String> names) => harness().library(
    <_FileSpec>[for (final String name in names) _FileSpec(name)],
    playlist: 'Show',
    folder: '',
  );

  /// 首季 [firstCount] 集、续作 [sequelCount] 集；[tmdb] 给出时补充源也有这部剧。
  Future<void> mal(
    SourceLibraryRow source, {
    int firstCount = 3,
    int sequelEpisodes = 3,
    int? sequelCount = 3,
    String fribb = _fribbCours,
    bool sequelDown = false,
    bool sequelGone = false,
    Map<int, int>? tmdb,
    _Harness? on,
  }) => (on ?? harness()).scrape(
    source,
    primary: _mal,
    confirmed: _lookup(_mal, '42', _tv),
    fribb: fribb,
    providers: <_Provider>[
      _Provider(
        _mal,
        <VideoMetadataWork>[
          _work(
            _mal,
            '42',
            episodeCount: firstCount,
            seasons: seasons('M', <int, int>{1: firstCount}),
            extraIds: <(String, String)>[if (tmdb != null) ('tmdb', '7')],
          ),
          if (!sequelGone)
            _work(
              _mal,
              '43',
              title: 'Show Sequel',
              episodeCount: sequelCount,
              seasons: seasons('N', <int, int>{1: sequelEpisodes}),
            ),
        ],
        worksDown: <String>{if (sequelDown) '43'},
      ),
      if (tmdb != null)
        _Provider(_tmdb, <VideoMetadataWork>[
          _work(_tmdb, '7', seasons: seasons('T', tmdb)),
        ]),
    ],
  );
  Future<void> tmdb(
    SourceLibraryRow source, {
    int count = 12,
    _Harness? on,
    bool? hashing,
  }) => (on ?? harness()).scrape(
    source,
    primary: _tmdb,
    confirmed: _lookup(_tmdb, '60', _tv),
    hashing: hashing,
    providers: <_Provider>[
      _Provider(_tmdb, <VideoMetadataWork>[
        _work(
          _tmdb,
          '60',
          seasons: seasons('T', <int, int>{0: 2, 1: count, 2: count, 3: count}),
        ),
      ]),
    ],
  );
  const String archive = 'Best Anime S02/[Sub] Show - ';
  const String short = 'AoT Season 2/[Sub] Show - ';

  group('undecided：猜测不当证据', () {
    test('review-pin 归档目录里一个文件钉到特典，其余 11 个不动', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 12; e++)
          '$archive${e.toString().padLeft(2, '0')}.mkv',
      ]);
      await tmdb(source);
      await harness().db.setVideoEpisodeBindingOverride(
        'book-2',
        seasonNumber: 0,
        episodeNumber: 1,
      );
      for (int round = 0; round < 2; round++) {
        await tmdb(source);
        expect(await harness().placed(), <String, String>{
          'book-2': 'S0E1',
          for (int e = 1; e <= 12; e++)
            if (e != 3) 'book-${e - 1}': 'S1E$e',
        });
      }
    });

    test('review-dup 12 集归档目录之外多一个第 1 集的 v2，加入移走都不动', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 12; e++)
          '$archive${e.toString().padLeft(2, '0')}.mkv',
      ]);
      final Map<String, String> right = <String, String>{
        for (int e = 1; e <= 12; e++) 'book-${e - 1}': 'S1E$e',
      };
      await tmdb(source);
      expect(await harness().placed(), right);
      await harness().addFile(source, 'v2', 'Show/[Sub] Show - 01v2.mkv');
      for (int round = 0; round < 2; round++) {
        await tmdb(source);
        expect(await harness().placed(), right);
        expect(harness().seasonNotes.single, contains('其中 1 集另有文件写明是它'));
      }
      await harness().removeFile('v2');
      await tmdb(source);
      expect(await harness().placed(), right);
    });

    test('review-unpin 撤掉指定后重新判定，不停在指定过的那一集', () async {
      final SourceLibraryRow source = await library(<String>[
        '${archive}01.mkv',
      ]);
      await harness().db.setVideoEpisodeBindingOverride(
        'book-0',
        seasonNumber: 3,
        episodeNumber: 1,
      );
      await tmdb(source);
      expect(await harness().placed(), <String, String>{'book-0': 'S3E1'});
      await harness().db.clearVideoEpisodeBindingOverride('book-0');
      await tmdb(source);
      expect(await harness().placed(), <String, String>{'book-0': 'S1E1'});
    });

    for (final (String name, String fribb) in <(String, String)>[
      ('打不开', 'not json'),
      ('还没收录续作', _fribbShow),
    ]) {
      test('review-map 首刮时映射表$name，恢复后按第 2 季', () async {
        final SourceLibraryRow source = await library(<String>[
          '${short}01.mkv',
        ]);
        await mal(source, fribb: fribb);
        expect(await harness().placed(), <String, String>{'book-0': 'S1E1'});
        expect(harness().seasonNotes.single, contains('暂按第 1 季'));
        for (int round = 0; round < 2; round++) {
          await mal(source);
          expect(await harness().placed(), <String, String>{'book-0': 'S2E1'});
          expect(harness().seasonNotes.single, contains('暂按第 2 季'));
        }
      });
    }

    test('review-verified 按 AniDB 身份核对过的绑定不被映射表改写，也不带动别的文件', () async {
      final SourceLibraryRow source = await library(<String>[
        '${archive}01.mkv',
        '${archive}02.mkv',
      ]);
      await harness().storeWith(
        source,
        _work(_mal, '42', seasons: seasons('M', const <int, int>{1: 3})),
        const <String, (int, int)>{'book-0': (1, 1), 'book-1': (1, 2)},
      );
      await harness().db.customStatement(
        "UPDATE video_metadata_episodes SET anidb_match_rating = 'title' "
        "WHERE book_uid = 'book-0'",
      );
      for (int round = 0; round < 2; round++) {
        await mal(source);
        expect(await harness().placed(), <String, String>{
          'book-0': 'S1E1',
          'book-1': 'S2E2',
        });
      }
    });

    test('review-map-down 映射表这一轮打不开：库里的第 2 季与绑定保留', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
        'Show Season 2/[Sub] Show - 01.mkv',
      ]);
      await mal(source);
      final List<String> rows = await harness().bindings();
      expect(await harness().placed(), <String, String>{
        'book-0': 'S1E1',
        'book-1': 'S2E1',
      });
      await mal(source, fribb: 'not json');
      expect(await harness().bindings(), rows);
    });

    test('review-dir 续作只有 3 集、目录里有 4 集：整个目录按第 2 季', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 4; e++) '${short}0$e.mkv',
      ]);
      await mal(source);
      expect(await harness().placed(), <String, String>{
        'book-0': 'S2E1',
        'book-1': 'S2E2',
        'book-2': 'S2E3',
      });
      expect(
        harness().seasonNotes.single,
        allOf(contains('3 个暂按第 2 季'), contains('1 个资料里没有对应的分集')),
      );
    });

    test('review-dir 首季装得下整个目录、续作只装得下一半：按第 1 季', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 6; e++) '${archive}0$e.mkv',
      ]);
      await mal(source, firstCount: 6);
      expect(await harness().placed(), <String, String>{
        for (int e = 1; e <= 6; e++) 'book-${e - 1}': 'S1E$e',
      });
    });

    test('review-held 核对过的第 3 季绑定不被目录上的第 2 季改掉', () async {
      final SourceLibraryRow source = await library(<String>['${short}01.mkv']);
      await harness().storeWith(
        source,
        _work(_tmdb, '60', seasons: seasons('T', const <int, int>{1: 3, 3: 3})),
        const <String, (int, int)>{'book-0': (3, 1)},
      );
      await harness().db.customStatement(
        "UPDATE video_metadata_episodes SET anidb_match_rating = 'title' "
        "WHERE book_uid = 'book-0'",
      );
      for (int round = 0; round < 2; round++) {
        await tmdb(source);
        expect(await harness().placed(), <String, String>{'book-0': 'S3E1'});
      }
    });

    test('review-yield 季号结论相同时先绑上的不让位，一起放进来时写明的优先', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 4; e++) '${short}0$e.mkv',
      ]);
      await tmdb(source);
      expect(await harness().placed(), hasLength(4));
      await harness().addFile(source, 'first', 'Show/[Sub] Show - 01.mkv');
      for (int round = 0; round < 2; round++) {
        await tmdb(source);
        expect(await harness().placed(), <String, String>{
          for (int e = 1; e <= 4; e++) 'book-${e - 1}': 'S1E$e',
        });
        expect(
          harness().seasonNotes.single,
          allOf(contains('4 个文件暂按第 1 季'), contains('其中 1 集另有文件')),
        );
      }
      final _Harness fresh = await _Harness.create();
      addTearDown(fresh.dispose);
      final SourceLibraryRow same = await fresh.library(
        <_FileSpec>[
          for (int e = 1; e <= 4; e++) _FileSpec('${short}0$e.mkv'),
          const _FileSpec('Show/[Sub] Show - 01.mkv'),
        ],
        playlist: 'Show',
        folder: '',
      );
      for (int round = 0; round < 2; round++) {
        await tmdb(same, on: fresh);
        expect(await fresh.placed(), <String, String>{
          'book-4': 'S1E1',
          for (int e = 2; e <= 4; e++) 'book-${e - 1}': 'S1E$e',
        });
        expect(
          fresh.seasonNotes.single,
          allOf(contains('3 个暂按第 1 季'), contains('1 个要占的那一集已经有别的文件、未绑定')),
        );
      }
    });

    for (final (String name, int size) in <(String, int)>[
      ('一起', 3),
      ('逐个', 1),
    ]) {
      test('review-keep 核对过的绑定不因$name放进来的首季文件丢掉或降级', () async {
        final SourceLibraryRow source = await library(<String>[
          for (int e = 1; e <= 3; e++) '${archive}0$e.mkv',
        ]);
        await tmdb(source);
        await harness().markVerified(<String>['book-0', 'book-1', 'book-2']);
        final Map<String, String> right = <String, String>{
          for (int e = 1; e <= 3; e++) 'book-${e - 1}': 'S1E$e',
        };
        for (int from = 1; from <= 3; from += size) {
          for (int e = from; e < from + size; e++) {
            await harness().addFile(
              source,
              'first-$e',
              'Show/[Sub] Show - 0$e.mkv',
            );
          }
          for (int round = 0; round < 2; round++) {
            await tmdb(source);
            expect(await harness().placed(), right);
            expect(await harness().ratings(), <String, String>{
              for (final String uid in right.keys) uid: 'title',
            });
            expect(harness().seasonNotes, isEmpty);
          }
        }
      });
    }

    test('review-keep 核对过的特典、集号与文件名不同的绑定也留着', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 3; e++) '${archive}0$e.mkv',
      ]);
      const Map<String, (int, int)> keys = <String, (int, int)>{
        'book-0': (0, 1),
        'book-1': (1, 5),
        'book-2': (3, 2),
      };
      await harness().storeWith(
        source,
        _work(
          _tmdb,
          '60',
          seasons: seasons('T', const <int, int>{0: 2, 1: 12, 2: 12, 3: 12}),
        ),
        keys,
      );
      await harness().markVerified(keys.keys);
      for (int round = 0; round < 2; round++) {
        await tmdb(source);
        expect(await harness().placed(), <String, String>{
          'book-0': 'S0E1',
          'book-1': 'S1E5',
          'book-2': 'S3E2',
        });
        expect(await harness().ratings(), hasLength(3));
      }
    });

    for (final VideoMetadataProviderKind primary in <VideoMetadataProviderKind>[
      _bangumi,
      _mal,
      _anidb,
    ]) {
      test('review-hash TMDB 失败的一轮不丢评级，之后也不丢绑定：${primary.name}', () async {
        final SourceLibraryRow source = await library(<String>[
          '${archive}01.mkv',
          '${archive}02.mkv',
        ]);
        await harness().storeWith(
          source,
          _work(
            primary,
            primary == _anidb ? '100' : '42',
            seasons: seasons('T', const <int, int>{1: 3}),
          ),
          const <String, (int, int)>{'book-0': (1, 1), 'book-1': (1, 2)},
        );
        await harness().markVerified(<String>['book-0', 'book-1']);
        for (int e = 1; e <= 2; e++) {
          await harness().setContent('book-${e - 1}', e);
        }
        Future<void> check(_LockedRound round) async {
          await _eventScrape(harness(), primary, round: round)(source);
          expect(
            await harness().placed(),
            allOf(
              containsPair('book-0', 'S1E1'),
              containsPair('book-1', 'S1E2'),
            ),
            reason: round.name,
          );
          expect(await harness().ratings(), <String, String>{
            'book-0': 'title',
            'book-1': 'title',
          }, reason: round.name);
        }

        await check(_LockedRound.hashNoTmdb);
        for (int e = 1; e <= 2; e++) {
          await harness().addFile(
            source,
            'first-$e',
            'Show/[Sub] Show - 0$e.mkv',
          );
        }
        await check(_LockedRound.hashNoTmdb);
        await check(_LockedRound.noHash);
        await check(_LockedRound.noHash);
      });
    }

    test('review-content 换成 AniDB 没收录的内容：旧核对作废；没算哈希的一轮照留', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
      ]);
      await harness().storeWith(
        source,
        _work(_tmdb, '42', seasons: seasons('T', const <int, int>{1: 12})),
        const <String, (int, int)>{'book-0': (1, 4)},
      );
      await harness().markVerified(<String>['book-0']);
      Future<void> scrape({required bool hashing}) => harness().scrape(
        source,
        primary: _tmdb,
        confirmed: _lookup(_tmdb, '42', _tv),
        hashing: hashing,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '42', seasons: seasons('T', const <int, int>{1: 12})),
          ]),
        ],
      );
      await scrape(hashing: false);
      expect(await harness().placed(), <String, String>{'book-0': 'S1E4'});
      expect(await harness().ratings(), <String, String>{'book-0': 'title'});
      for (final bool hashing in <bool>[true, false, true]) {
        await scrape(hashing: hashing);
        expect(await harness().placed(), <String, String>{'book-0': 'S1E1'});
        expect(await harness().ratings(), isEmpty);
      }
      // 又换成认得出的内容。
      await harness().setContent('book-0', 5);
      await scrape(hashing: true);
      expect(await harness().placed(), <String, String>{'book-0': 'S1E5'});
      expect(await harness().ratings(), hasLength(1));
    });

    // 哈希指向的作品与已确认的不是同一部时，这一轮不按哈希写 AniDB 身份；旧的仍然作废。
    for (final VideoMetadataProviderKind primary in _matrixPrimaries) {
      for (final bool whole in <bool>[true, false]) {
        test('review-foreign 换成另一部作品的内容：旧核对不留在新内容上：${primary.name}'
            '${whole ? '' : '，另一个文件没换'}', () async {
          final SourceLibraryRow source = await library(<String>[
            'Show/[Sub] Show - 01.mkv',
            'Show/[Sub] Show - 02.mkv',
          ]);
          await harness().storeWith(
            source,
            _work(
              primary,
              primary == _anidb ? '100' : '42',
              seasons: seasons('T', const <int, int>{1: 3}),
            ),
            const <String, (int, int)>{'book-0': (1, 1), 'book-1': (1, 2)},
          );
          await harness().markVerified(<String>['book-0', 'book-1']);
          await harness().setIdentity('book-0', _id(9, '1', 'X-1', aid: 200));
          await harness().setIdentity(
            'book-1',
            whole ? _id(10, '2', 'X-2', aid: 200) : _id(2, '2', 'T1-2'),
          );
          // Bangumi / TMDB 主源没有 id 可比，整部换掉时看不出打架，照新身份写。
          final bool foreign = !whole || primary == _mal || primary == _anidb;
          final List<String> expected = <String>[
            'S1E1 book-0 ${foreign ? null : 309} null',
            whole
                ? 'S1E2 book-1 ${foreign ? null : 310} null'
                : 'S1E2 book-1 302 title',
          ];
          for (final _LockedRound round in <_LockedRound>[
            _LockedRound.hashNoTmdb,
            _LockedRound.noHash,
            _LockedRound.hashNoTmdb,
            _LockedRound.noHash,
          ]) {
            await _eventScrape(
              harness(),
              primary,
              round: round,
              malIds: const <int>{99},
            )(source);
            expect(
              await harness().anidbBindings(),
              expected,
              reason: round.name,
            );
          }
        });
      }
    }

    test('review-foreign 同时换了主源、仍是同一部：旧核对也不留', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
      ]);
      await harness().storeWith(
        source,
        _work(_tmdb, '7', seasons: seasons('T', const <int, int>{1: 3})),
        const <String, (int, int)>{'book-0': (1, 1)},
      );
      await harness().markVerified(<String>['book-0']);
      await harness().setIdentity('book-0', _id(9, '1', 'X-1', aid: 200));
      for (final bool hashing in <bool>[true, false]) {
        await harness().scrape(
          source,
          primary: _mal,
          confirmed: _lookup(_mal, '42', _tv),
          fribb: _fribbCours,
          malIds: const <int>{99},
          hashing: hashing,
          providers: <_Provider>[
            _Provider(_mal, <VideoMetadataWork>[
              _work(
                _mal,
                '42',
                episodeCount: 3,
                seasons: seasons('T', const <int, int>{1: 3}),
                extraIds: const <(String, String)>[('tmdb', '7')],
              ),
            ]),
          ],
        );
        expect(await harness().anidbBindings(), <String>[
          'S1E1 book-0 null null',
        ], reason: '$hashing');
      }
    });

    test('review-foreign 用户指定的：位置和评级不变，旧内容的 AniDB 集不留', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
      ]);
      await harness().db.setVideoEpisodeBindingOverride(
        'book-0',
        seasonNumber: 1,
        episodeNumber: 2,
      );
      await harness().setContent('book-0', 1);
      Future<void> scrape(_LockedRound round) =>
          _eventScrape(harness(), _mal, round: round)(source);
      await scrape(_LockedRound.hash);
      expect(await harness().anidbBindings(), <String>[
        'S1E2 book-0 301 $kUserVerifiedMatchRating',
      ]);
      await harness().setContent('book-0', null);
      for (final _LockedRound round in <_LockedRound>[
        _LockedRound.hash,
        _LockedRound.noHash,
      ]) {
        await scrape(round);
        expect(await harness().anidbBindings(), <String>[
          'S1E2 book-0 null $kUserVerifiedMatchRating',
        ], reason: round.name);
      }
    });

    test('review-foreign 一文件多集只有一集换掉：还在的那一集不受影响', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
        'Show/[Sub] Show - 03.mkv',
      ]);
      await harness().storeWith(
        source,
        _work(_mal, '42', seasons: seasons('T', const <int, int>{1: 3})),
        const <String, (int, int)>{'book-0': (1, 1), 'book-1': (1, 3)},
      );
      await harness().db.customStatement(
        "UPDATE video_metadata_episodes SET book_uid = 'book-0' "
        'WHERE episode_number = 2',
      );
      await harness().markVerified(<String>['book-0', 'book-1']);
      // 主集只按文件名绑上，记着 AniDB 集、没有评级。
      await harness().db.customStatement(
        'UPDATE video_metadata_episodes SET anidb_match_rating = NULL '
        'WHERE episode_number = 1',
      );
      // 现在的内容只剩第 1 集；另一个文件换成了别的作品。
      await harness().setContent('book-0', 1);
      await harness().setIdentity('book-1', _id(9, '1', 'X-1', aid: 200));
      for (final _LockedRound round in <_LockedRound>[
        _LockedRound.hashNoTmdb,
        _LockedRound.noHash,
      ]) {
        await _eventScrape(harness(), _mal, round: round)(source);
        expect(await harness().anidbBindings(), <String>[
          'S1E1 book-0 301 null',
          'S1E3 book-1 null null',
        ], reason: round.name);
      }
    });

    test('review-content 旧核对的正好是文件名那一集，换内容后评级也不留', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
      ]);
      await tmdb(source);
      await harness().markVerified(<String>['book-0']);
      await tmdb(source, hashing: true);
      expect(await harness().placed(), <String, String>{'book-0': 'S1E1'});
      expect(await harness().ratings(), isEmpty);
    });

    for (final bool named in <bool>[true, false]) {
      test(
        'review-multi 一文件多集：核对过的每一集都留着${named ? '' : '，主集只按文件名绑上的也是'}',
        () async {
          final SourceLibraryRow source = await library(<String>[
            'Show/[Sub] Show - 01.mkv',
          ]);
          await harness().storeWith(
            source,
            _work(
              _bangumi,
              '42',
              seasons: seasons('T', const <int, int>{1: 3}),
            ),
            const <String, (int, int)>{'book-0': (1, 1)},
          );
          await harness().db.customStatement(
            "UPDATE video_metadata_episodes SET book_uid = 'book-0' "
            'WHERE episode_number = 2',
          );
          await harness().markVerified(<String>['book-0']);
          if (!named) {
            await harness().db.customStatement(
              'UPDATE video_metadata_episodes SET anidb_match_rating = NULL '
              'WHERE episode_number = 1',
            );
          }
          final String path = rootRegistry.localPathOrEmpty(
            (await harness().db.videoBooksByUids(<String>[
              'book-0',
            ])).values.single.videoPath,
          );
          harness()._hashes[path] = _id(
            1,
            '1',
            'T1-1',
            others: <AnidbEpisodeShare>[
              const AnidbEpisodeShare(
                episodeId: 302,
                percentage: 50,
                episodeNumber: '2',
                englishTitle: 'T1-2',
              ),
            ],
          );
          Future<Object?> stored() async => <String>[
            for (final QueryRow row
                in await harness().db
                    .customSelect(
                      'SELECT episode_number e, anidb_episode_id i, '
                      'anidb_match_rating r FROM video_metadata_episodes '
                      "WHERE book_uid = 'book-0' ORDER BY episode_number",
                    )
                    .get())
              '${row.data['e']} ${row.data['i']} ${row.data['r']}',
          ];
          final Object? before = await stored();
          for (final _LockedRound round in <_LockedRound>[
            _LockedRound.noHash,
            _LockedRound.hashNoTmdb,
            _LockedRound.noHash,
          ]) {
            await _eventScrape(harness(), _bangumi, round: round)(source);
            expect(await stored(), before, reason: round.name);
          }
          await harness().addFile(source, 'second', 'Show/[Sub] Show - 02.mkv');
          for (final _LockedRound round in _LockedRound.values) {
            await _eventScrape(harness(), _bangumi, round: round)(source);
            // 查得到 TMDB 的那一轮，主集也核对上了。
            expect(
              await stored(),
              round == _LockedRound.noHash
                  ? before
                  : <String>['1 301 title', '2 302 title'],
              reason: round.name,
            );
          }
        },
      );
    }

    test('review-map-down 目录季号是映射表定的：映射表坏一轮，绑定不动、新加的先不绑', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 3; e++) 'Show/[Sub] Show - 0$e.mkv',
        for (int e = 1; e <= 11; e++)
          '$short${e.toString().padLeft(2, '0')}.mkv',
      ]);
      Future<void> scrape(String fribb) => mal(
        source,
        firstCount: 24,
        sequelEpisodes: 12,
        sequelCount: 12,
        fribb: fribb,
      );
      await scrape(_fribbCours);
      final List<String> rows = await harness().bindings();
      expect(rows.where((String row) => row.startsWith('S2')), hasLength(12));
      expect(await harness().placed(), containsPair('book-3', 'S2E1'));
      for (final String fribb in <String>['not json', _fribbShow, '[]']) {
        await scrape(fribb);
        expect(await harness().bindings(), rows, reason: fribb);
        expect(harness().seasonNotes.single, contains('11 个文件暂按第 2 季'));
      }
      await harness().addFile(source, 'added', '${short}12.mkv');
      await scrape('not json');
      expect(await harness().bindings(), rows);
      expect(harness().seasonNotes.single, contains('1 个那一季的资料这一轮没拿到'));
      await scrape(_fribbCours);
      expect(await harness().placed(), containsPair('added', 'S2E12'));
    });

    test('review-keep 卡片换过编号时，核对过的绑定换到同一集并留着评级', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
        'Show/[Sub] Show - 04.mkv',
      ]);
      const Map<String, (int, int)> keys = <String, (int, int)>{
        'book-0': (1, 1),
        'book-1': (1, 4),
      };
      await harness().storeWith(
        source,
        _work(_mal, '42', seasons: seasons('old', const <int, int>{1: 6})),
        keys,
      );
      await harness().markVerified(keys.keys);
      for (int round = 0; round < 2; round++) {
        await mal(source, tmdb: const <int, int>{1: 6});
        expect(await harness().placed(), <String, String>{
          'book-0': 'S1E1',
          'book-1': 'S2E1',
        });
        expect(await harness().ratings(), <String, String>{
          'book-0': 'title',
          'book-1': 'title',
        });
      }
    });

    test('review-votes 同一集的 v2 不是另一票', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
        '${short}01.mkv',
        '${short}02.mkv',
      ]);
      const Map<String, String> right = <String, String>{
        'book-0': 'S1E1',
        'book-2': 'S1E2',
      };
      await tmdb(source);
      expect(await harness().placed(), right);
      await harness().addFile(source, 'v2', '${short}01v2.mkv');
      await tmdb(source);
      expect(await harness().placed(), right);
    });

    test('review-votes 落不落得进续作也按集数，不按文件数', () async {
      final SourceLibraryRow source = await library(<String>[
        '${short}01.mkv',
        '${short}02.mkv',
        '${short}03.mkv',
        '${short}03v2.mkv',
        '${short}03v3.mkv',
      ]);
      await mal(source, firstCount: 24, sequelEpisodes: 2, sequelCount: 2);
      expect(await harness().placed(), <String, String>{
        'book-0': 'S2E1',
        'book-1': 'S2E2',
      });
    });

    test('review-rename 换成另一部作品：旧作品各季的条目 id 不留下', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 3; e++) 'Show Season 2/[Sub] Show - 0$e.mkv',
      ]);
      await mal(source);
      Future<void> other() => harness().scrape(
        source,
        primary: _mal,
        confirmed: _lookup(_mal, '99', _tv),
        fribb: 'not json',
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(
              _mal,
              '99',
              episodeCount: 3,
              seasons: seasons('X', const <int, int>{1: 3}),
            ),
          ]),
        ],
      );
      for (int round = 0; round < 3; round++) {
        await other();
        // 资料没取全的一轮不删行，旧作品的空集要等取全了才清。
        expect(
          (await harness().bindings()).where(
            (String row) => !row.endsWith('← null'),
          ),
          <String>[for (int e = 1; e <= 3; e++) 'S2E$e X1-$e ← book-${e - 1}'],
        );
        expect(
          await harness().db
              .customSelect(
                'SELECT external_id FROM video_metadata_provider_identities '
                "WHERE external_id IN ('42', '43')",
              )
              .get(),
          isEmpty,
        );
      }
    });

    test('review-rename 换成别的资料源、说不清是不是同一部：只清那个源留下的季条目', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show Season 2/[Sub] Show - 01.mkv',
      ]);
      const Map<String, (int, int)> keys = <String, (int, int)>{
        'book-0': (2, 1),
      };
      await harness().storeWith(
        source,
        _work(
          _tmdb,
          '60',
          seasons: <VideoMetadataSeason>[
            for (final VideoMetadataSeason season in seasons(
              'T',
              const <int, int>{1: 1, 2: 1},
            ))
              season.copyWith(
                ids: <VideoMetadataId>[
                  VideoMetadataId(
                    type: 'mal',
                    value: '4${season.seasonNumber}',
                  ),
                  VideoMetadataId(
                    type: 'tmdb',
                    value: '600${season.seasonNumber}',
                  ),
                ],
              ),
          ],
        ),
        keys,
      );
      await VideoMetadataDatabaseStore(harness().db).apply(
        (await VideoSourceWorkPlanner(harness().db).plan(source)).single,
        _work(_mal, '99', seasons: seasons('X', const <int, int>{1: 1})),
        seasonEpisodesAuthoritative: false,
        episodeOverrides: keys,
      );
      expect(<String>[
        for (final QueryRow row
            in await harness().db
                .customSelect(
                  'SELECT external_id FROM video_metadata_provider_identities '
                  'WHERE season_id IS NOT NULL ORDER BY external_id',
                )
                .get())
          row.read<String>('external_id'),
      ], isNot(anyElement(startsWith('4'))));
      expect(
        await harness().db
            .customSelect(
              'SELECT 1 FROM video_metadata_provider_identities '
              "WHERE external_id = '6002'",
            )
            .get(),
        hasLength(1),
      );
    });

    test('review-lapsed 续作从映射表消失后新加的一集有说明，恢复后绑上', () async {
      final SourceLibraryRow source = await library(<String>[
        'Show/[Sub] Show - 01.mkv',
        'Show Season 2/[Sub] Show - 01.mkv',
        'Show Season 2/[Sub] Show - 02.mkv',
      ]);
      await mal(source);
      final Map<String, String> before = await harness().placed();
      expect(before, hasLength(3));
      await harness().addFile(
        source,
        'added',
        'Show Season 2/[Sub] Show - 03.mkv',
      );
      for (final String fribb in <String>[_fribbShow, _fribbShow, 'not json']) {
        await mal(source, fribb: fribb);
        expect(await harness().placed(), before);
        expect(
          harness().notes.where((String note) => note.contains('暂未绑定')).single,
          allOf(contains('第 2 季的资料这一轮没拿到'), contains('1 个新文件')),
        );
      }
      await mal(source);
      expect(await harness().placed(), <String, String>{
        ...before,
        'added': 'S2E3',
      });
      expect(harness().notes.join(), isNot(contains('暂未绑定')));
    });

    test('review-title 只有第 2 季的合集，映射表打不开的一轮不把首季的集名盖上去', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 1; e <= 3; e++) 'Show Season 2/[Sub] Show - 0$e.mkv',
      ]);
      await mal(source);
      final List<String> rows = await harness().bindings();
      expect(rows, contains('S2E1 N1-1 ← book-0'));
      for (final String fribb in <String>['not json', _fribbShow]) {
        await mal(source, fribb: fribb);
        expect(await harness().bindings(), rows);
      }
      await mal(source);
      expect(await harness().bindings(), rows);
    });

    test('review-dir 目录里写的是总集号：折算到续作', () async {
      final SourceLibraryRow source = await library(<String>[
        for (int e = 4; e <= 6; e++) '${short}0$e.mkv',
      ]);
      await mal(source);
      expect(await harness().placed(), <String, String>{
        'book-0': 'S2E1',
        'book-1': 'S2E2',
        'book-2': 'S2E3',
      });
    });

    for (final (String name, int? count, bool gone, bool down, bool clean)
        in <(String, int?, bool, bool, bool)>[
          ('没写集数', null, false, false, true),
          ('条目已下架', 3, true, false, true),
          ('拉取失败', 3, false, true, false),
        ]) {
      test('review-stale 续作$name：旧的重复空集${clean ? '清掉' : '保留'}', () async {
        final SourceLibraryRow source = await library(<String>[
          'Show/[Sub] Show - 01.mkv',
          'Show/[Sub] Show - 04.mkv',
        ]);
        await harness().storeWith(
          source,
          _work(
            _mal,
            '42',
            seasons: seasons('old', const <int, int>{1: 6, 2: 1}),
          ),
          const <String, (int, int)>{'book-0': (1, 1), 'book-1': (2, 1)},
        );
        await mal(
          source,
          sequelCount: count,
          sequelGone: gone,
          sequelDown: down,
          tmdb: const <int, int>{1: 6},
        );
        final List<String> rows = await harness().bindings();
        expect(
          rows.where((String row) => row.endsWith('book-1')),
          hasLength(1),
          reason: rows.join('\n'),
        );
        // 第 4 集只该有一行：要么在首季按 TMDB 编号，要么在第 2 季。
        expect(
          rows.length,
          clean ? 6 : greaterThan(6),
          reason: rows.join('\n'),
        );
      });
    }
  });

  _seasonBatches(mal: mal, tmdb: tmdb);
}

typedef _BatchScrape =
    Future<void> Function(
      _Harness h,
      SourceLibraryRow source, {
      required bool early,
    });

/// 同一批文件一次放齐，与分几次、换顺序放进来、集数后来才知道，最后绑在同一处、说明也相同。
void _seasonBatches({
  required Future<void> Function(
    SourceLibraryRow source, {
    int firstCount,
    int sequelEpisodes,
    int? sequelCount,
    _Harness? on,
  })
  mal,
  required Future<void> Function(SourceLibraryRow source, {_Harness? on}) tmdb,
}) {
  List<String> run(String prefix, int from, int to) => <String>[
    for (int e = from; e <= to; e++)
      '$prefix${e.toString().padLeft(2, '0')}.mkv',
  ];
  Map<String, String> at(String prefix, int from, int to, int season) =>
      <String, String>{
        for (int e = from; e <= to; e++)
          '$prefix${e.toString().padLeft(2, '0')}.mkv': 'S${season}E$e',
      };
  const String show = 'Show/[Sub] Show - ';
  const String best = 'Best Anime S02/[Sub] Show - ';
  const String aot = 'AoT Season 2/[Sub] Show - ';
  const String foo = 'Foo Season 3/[Sub] Show - ';

  // 一个条目一季，合集里有了首季它就归首季。
  Future<void> onBangumi(
    _Harness h,
    SourceLibraryRow source, {
    required bool early,
  }) => h.scrape(
    source,
    primary: _bangumi,
    confirmed: _lookup(_bangumi, '60', _tv),
    providers: <_Provider>[
      _Provider(_bangumi, <VideoMetadataWork>[
        _work(
          _bangumi,
          '60',
          seasons: <VideoMetadataSeason>[
            _season(1, <_Ep>[
              for (int e = 1; e <= 12; e++) (100 + e, 'T1-$e', null),
            ]),
          ],
        ),
      ]),
    ],
  );

  Future<void> onTmdb(
    _Harness h,
    SourceLibraryRow source, {
    required bool early,
  }) => tmdb(source, on: h);
  // 首季 24 集、续作 12 集。[late] 是集数补上之前资料源说的。
  _BatchScrape onMal({int? late = 12, int first = 24, int sequel = 12}) =>
      (_Harness h, SourceLibraryRow source, {required bool early}) => mal(
        source,
        on: h,
        firstCount: first,
        sequelEpisodes: sequel,
        sequelCount: early ? late : sequel,
      );

  // 两边季号结论相同的同一集：一起放进来归写明的那个，分开放归先绑上的那个。
  const Map<String, Set<int>> shared = <String, Set<int>>{
    '撞号：归档目录只有第 1 集撞上': <int>{1},
    '撞号：归档目录后几集里撞上一集': <int>{5},
    '撞号：首季只有零星两集': <int>{1, 2},
    '撞号：首季的集数正好是续季的一半': <int>{1, 2, 3, 4, 5, 6},
  };

  final List<(String, _BatchScrape, List<String>, Map<String, String>)> cases =
      <(String, _BatchScrape, List<String>, Map<String, String>)>[
        (
          '撞号：首季的集数正好是续季的一半',
          onTmdb,
          <String>[...run(show, 1, 6), ...run(aot, 1, 12)],
          <String, String>{...at(show, 1, 6, 1), ...at(aot, 7, 12, 1)},
        ),
        (
          '越界：续作装得下一半多',
          onMal(sequel: 13, late: 13),
          run(best, 1, 24),
          at(best, 1, 13, 2),
        ),
        (
          '撞号：归档目录只有第 1 集撞上',
          onTmdb,
          <String>[...run(show, 1, 1), ...run(best, 1, 12)],
          <String, String>{...at(show, 1, 1, 1), ...at(best, 2, 12, 1)},
        ),
        (
          '撞号：归档目录后几集里撞上一集',
          onTmdb,
          <String>[...run(best, 1, 6), ...run(show, 5, 5)],
          <String, String>{
            ...at(best, 1, 4, 1),
            ...at(show, 5, 5, 1),
            ...at(best, 6, 6, 1),
          },
        ),
        (
          '撞号：首季整季都在',
          onTmdb,
          <String>[...run(show, 1, 12), ...run(aot, 1, 12)],
          <String, String>{...at(show, 1, 12, 1), ...at(aot, 1, 12, 2)},
        ),
        (
          '撞号：首季整季都在，资料源一个条目只有一季',
          onBangumi,
          <String>[...run(show, 1, 12), ...run(aot, 1, 12)],
          at(show, 1, 12, 1),
        ),
        (
          '撞号：首季只有零星两集',
          onTmdb,
          <String>[...run(show, 1, 2), ...run(aot, 1, 6)],
          <String, String>{...at(show, 1, 2, 1), ...at(aot, 3, 6, 1)},
        ),
        (
          '撞号：两个目录都说不清',
          onTmdb,
          <String>[...run(aot, 1, 3), ...run(foo, 1, 3)],
          <String, String>{...at(aot, 1, 3, 2), ...at(foo, 1, 3, 3)},
        ),
        ('越界：续作多出一个文件', onMal(), run(aot, 1, 13), at(aot, 1, 12, 2)),
        ('越界：首季也装不下', onMal(first: 12), run(aot, 1, 13), at(aot, 1, 12, 2)),
        ('越界：续作只装得下一半', onMal(), run(best, 1, 24), at(best, 1, 24, 1)),
        (
          '越界：续作只装得下一半，首季整季都在',
          onMal(),
          <String>[...run(show, 1, 24), ...run(aot, 1, 24)],
          <String, String>{...at(show, 1, 24, 1), ...at(aot, 1, 12, 2)},
        ),
        (
          '集数后补：先不知道有几集，多出一个文件',
          onMal(late: null),
          run(aot, 1, 13),
          at(aot, 1, 12, 2),
        ),
        (
          '集数后补：先不知道有几集，只装得下一半',
          onMal(late: null),
          run(best, 1, 24),
          at(best, 1, 24, 1),
        ),
        ('集数后补：先少报', onMal(late: 3), run(aot, 1, 12), at(aot, 1, 12, 2)),
      ];

  /// 放文件的几种顺序，每个元素是一批。
  Map<String, List<List<String>>> orders(List<String> files) {
    List<List<String>> chunks(List<String> list, int size) => <List<String>>[
      for (int i = 0; i < list.length; i += size)
        list.sublist(i, math.min(i + size, list.length)),
    ];
    final List<String> shuffled = <String>[...files]..shuffle(math.Random(7));
    return <String, List<List<String>>>{
      '先一个再其余': <List<String>>[files.sublist(0, 1), files.sublist(1)],
      '先其余再最后一个': <List<String>>[
        files.sublist(0, files.length - 1),
        files.sublist(files.length - 1),
      ],
      '逐个按序': chunks(files, 1),
      '倒着分批': chunks(files.reversed.toList(), 5),
      '打乱分批': chunks(shuffled, 4),
    };
  }

  group('batches：分批加入与一次放齐结果相同', () {
    for (final (
          String name,
          _BatchScrape scrape,
          List<String> files,
          Map<String, String> expected,
        )
        in cases) {
      final Set<String> contested = <String>{
        for (final int e in shared[name] ?? const <int>{}) 'S1E$e',
      };
      // 共占的那几集不写是哪个文件。
      Map<String, String> settled(Map<String, String> placed) =>
          <String, String>{
            for (final MapEntry<String, String> e in placed.entries)
              contested.contains(e.value) ? '有人占着 ${e.value}' : e.key: e.value,
          };
      Future<(Map<String, String>, List<String>)> put(
        List<List<String>> batches,
      ) async {
        final _Harness h = await _Harness.create();
        addTearDown(h.dispose);
        final SourceLibraryRow source = await h.library(
          <_FileSpec>[for (final String f in batches.first) _FileSpec(f)],
          playlist: 'Show',
          folder: '',
        );
        final Map<String, String> names = <String, String>{
          for (int i = 0; i < batches.first.length; i++)
            'book-$i': batches.first[i],
        };
        // 资料源最后一轮才说准集数；一次放齐的从头就准。
        await scrape(h, source, early: batches.length > 1);
        Map<String, String> last = await h.placed();
        for (int i = 1; i < batches.length; i++) {
          for (final String file in batches[i]) {
            final String uid = 'more-${names.length}';
            names[uid] = file;
            await h.addFile(source, uid, file);
          }
          await scrape(h, source, early: i < batches.length - 1);
          final Map<String, String> now = await h.placed();
          for (final MapEntry<String, String> e in last.entries) {
            // 先绑上的只会跟着整个目录换季，不会让给别的文件。
            if (contested.contains(e.value) && now[e.key] == null) {
              expect(
                now.values,
                isNot(contains(e.value)),
                reason: '${names[e.key]} 让出了 ${e.value}',
              );
            }
          }
          last = now;
        }
        return (
          <String, String>{
            for (final MapEntry<String, String> e in (await h.placed()).entries)
              names[e.key]!: e.value,
          },
          <String>[...h.seasonNotes]..sort(),
        );
      }

      test(name, () async {
        final (Map<String, String> whole, List<String> notes) = await put(
          <List<String>>[files],
        );
        expect(whole, expected, reason: '一次放齐：$notes');
        for (final MapEntry<String, List<List<String>>> order in orders(
          files,
        ).entries) {
          final (Map<String, String> placed, List<String> said) = await put(
            order.value,
          );
          expect(settled(placed), settled(whole), reason: '${order.key}：$said');
          if (placed.entries.every(
            (MapEntry<String, String> e) => whole[e.key] == e.value,
          )) {
            expect(said, notes, reason: order.key);
          }
        }
      });
    }
  });
}
