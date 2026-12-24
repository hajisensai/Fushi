// #5557：把协调器里的纯匹配决策与分集链接拆进 `video_scrape_identity_policy.dart` /
// `video_scrape_episode_linker.dart` 时的对照样本（特典 / 剧场版 / 多季 / 绝对集数 / 合集）。
//
// 每个样本从协调器的公开入口跑完整一轮刮削，把资料源请求序列、落库的作品 / 身份 / 分集绑定、
// 说明文案与挂起原因编码整份快照下来，和 `scrape_matching_contrast_expected.dart` 逐行比。
// 那份期望值取自拆分前的协调器，之后只在改规则时逐条改（见该文件头），不是新模块的输出：改匹配规则时按规则改期望，
// 不要拿当前输出整份覆盖。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/collection_section_loader.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/anidb_ed2k.dart';
import 'package:fushi_engine/media/video/metadata/anidb_hash_identity_service.dart';
import 'package:fushi_engine/media/video/metadata/anidb_udp_file_client.dart';
import 'package:fushi_engine/media/video/metadata/anime_episode_relations.dart';
import 'package:fushi_engine/media/video/metadata/anime_identity_mapping.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_transport.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ai_identity.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/scraper/scrape_identifier_words.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'scrape_matching_contrast_expected.dart';

const VideoMetadataProviderKind _anidb = VideoMetadataProviderKind.anidb;
const VideoMetadataProviderKind _mal = VideoMetadataProviderKind.mal;
const VideoMetadataProviderKind _tmdb = VideoMetadataProviderKind.tmdb;
const VideoMetadataProviderKind _bangumi = VideoMetadataProviderKind.bangumi;
const VideoMetadataMediaKind _tv = VideoMetadataMediaKind.tv;
const VideoMetadataMediaKind _movie = VideoMetadataMediaKind.movie;

/// 一条 Fribb 行：AniDB 100 / MAL 42 = TMDB 剧 7 的第一季。
const String _fribbShow =
    '[{"anidb_id":100,"mal_id":42,"themoviedb_id":{"tv":7},'
    '"season":{"tvdb":1,"tmdb":1},"type":"TV"}]';

/// Frieren 形状：两个 MAL cour 是同一 TMDB 剧同一季的前后两段。
const String _fribbCours =
    '[{"anidb_id":100,"mal_id":42,"themoviedb_id":{"tv":7},'
    '"season":{"tvdb":1,"tmdb":1},"type":"TV"},'
    '{"anidb_id":101,"mal_id":43,"themoviedb_id":{"tv":7},'
    '"season":{"tvdb":2,"tmdb":1},"episode_offset":{"tmdb":3},"type":"TV"}]';

void main() {
  late _Harness h;
  setUp(() async => h = await _Harness.create());
  tearDown(() => h.dispose());

  void contrast(String name, Future<void> Function() run) {
    test(name, () async {
      await run();
      expect(await h.snapshot(), scrapeMatchingContrastExpected[name]);
    });
  }

  group('特典', () {
    final List<VideoMetadataSeason> tmdbSeasons = <VideoMetadataSeason>[
      _season(0, <_Ep>[
        (71, 'Beach Special', '2024-03-01'),
        (72, 'Hot Spring Special', '2024-03-08'),
      ]),
      _season(1, <_Ep>[
        (81, 'Departure', '2024-01-05'),
        (82, 'Crossroads', '2024-01-12'),
        (83, 'Reunion', '2024-01-19'),
      ]),
    ];
    final List<_FileSpec> files = <_FileSpec>[
      _FileSpec('Show S01E01.mkv', hash: _id(1, '1', 'Departure')),
      // 一个文件装两集：主集 2、其余集 3，外加一条还没问到集号的。
      _FileSpec(
        'Show S01E02.mkv',
        hash: _id(
          2,
          '2',
          'Crossroads',
          others: <AnidbEpisodeShare>[
            AnidbEpisodeShare(
              episodeId: 303,
              percentage: 40,
              episodeNumber: '3',
              airedAt: DateTime.utc(2024, 1, 19),
              englishTitle: 'Reunion',
            ),
            const AnidbEpisodeShare(episodeId: 399, percentage: 10),
          ],
        ),
      ),
      _FileSpec('Show S01E13.mkv', hash: _id(3, 'S2', 'Hot Spring Special')),
      _FileSpec('Show S01E14.mkv', hash: _id(4, 'S1', 'Beach Special')),
      _FileSpec('Show S01E15.mkv', hash: _id(5, 'C1', 'Opening')),
      _FileSpec('Show S01E16.mkv', hash: _id(6, 'T1', 'Departure')),
      _FileSpec('Show S01E17.mkv', hash: _id(7, 'S9', 'Unknown Special')),
    ];

    contrast('special.anidb-primary', () async {
      final SourceLibraryRow source = await h.library(files, playlist: 'Show');
      await h.scrape(
        source,
        fribb: _fribbShow,
        providers: <_Provider>[
          _Provider(_anidb, <VideoMetadataWork>[
            _work(
              _anidb,
              '100',
              seasons: <VideoMetadataSeason>[
                _season(0, <_Ep>[
                  (304, 'Beach Special', '2024-03-01'),
                  (303, 'Hot Spring Special', '2024-03-08'),
                ]),
                _season(1, <_Ep>[
                  (301, 'Departure', '2024-01-05'),
                  (302, 'Crossroads', '2024-01-12'),
                  (303, 'Reunion', '2024-01-19'),
                ]),
              ],
            ),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: tmdbSeasons),
          ]),
        ],
      );
    });

    contrast('special.tmdb-primary-user-verified', () async {
      final SourceLibraryRow source = await h.library(files, playlist: 'Show');
      // 用户把 S1 特典那个文件钉到第 0 季第 2 集：自动链接不得再占这一格。
      await h.db.setVideoEpisodeBindingOverride(
        'book-3',
        seasonNumber: 0,
        episodeNumber: 2,
      );
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: tmdbSeasons),
          ]),
        ],
      );
    });

    contrast('special.mal-primary-linked-by-merged-ids', () async {
      // MAL 主源、没有映射表切片：靠补充时并进卡片的 TMDB 分集 id 落位。
      final SourceLibraryRow source = await h.library(files, playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(
              _mal,
              '42',
              seasons: <VideoMetadataSeason>[
                _season(1, <_Ep>[
                  (1, 'Something Else', null),
                  (2, 'Entirely Different', null),
                ]),
              ],
            ),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: tmdbSeasons),
          ]),
        ],
      );
    });

    contrast('special.unplaceable-link-keeps-file-key', () async {
      // TMDB 分集没带 id、也没有切片：链接成立但落不到卡片，只记说明、保留文件名的季集。
      final SourceLibraryRow source = await h.library(
        files.sublist(0, 3),
        playlist: 'Show',
      );
      await h.scrape(
        source,
        primary: _mal,
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(_mal, '42', seasons: _plainSeason(2)),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(
              _tmdb,
              '7',
              seasons: <VideoMetadataSeason>[
                _season(0, <_Ep>[(0, 'Hot Spring Special', null)]),
                _season(1, <_Ep>[
                  (0, 'Departure', null),
                  (0, 'Crossroads', null),
                  (0, 'Reunion', null),
                ]),
              ],
            ),
          ]),
        ],
      );
    });
  });

  group('剧场版', () {
    _Provider movieAndTv(VideoMetadataProviderKind kind) =>
        _Provider(kind, <VideoMetadataWork>[
          _work(kind, '500', kind: _movie, year: 2001),
          _work(kind, '7', year: 1979, seasons: _plainSeason(2)),
        ]);

    contrast('movie.filename-keyword', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show Movie 01 (2001).mkv'),
      ]);
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[movieAndTv(_tmdb)],
      );
    });

    contrast('movie.year-from-directory', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show [1920x1080].mkv'),
      ], folder: 'Show (2001)');
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[movieAndTv(_tmdb)],
      );
    });

    contrast('movie.anidb-type-overrides-episode-number', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        _FileSpec('Show 05.mkv', hash: _id(1, '1', 'Movie', type: 'Movie')),
      ]);
      await h.scrape(
        source,
        providers: <_Provider>[
          _Provider(_anidb, <VideoMetadataWork>[
            _work(_anidb, '100', kind: _movie),
          ]),
          movieAndTv(_tmdb),
        ],
      );
    });

    contrast('movie.anidb-type-ova-stays-episodic', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        _FileSpec('Show.mkv', hash: _id(1, '1', 'Chapter 1', type: 'OVA')),
      ]);
      await h.scrape(
        source,
        primary: _mal,
        fribb: _fribbShow,
        malIds: const <int>{42},
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(_mal, '42', seasons: _plainSeason(1)),
          ]),
          movieAndTv(_tmdb),
        ],
      );
    });

    contrast('movie.nfo-default-id', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec(
          'Show.mkv',
          nfo:
              '<movie><title>Show NFO</title><year>2001</year>'
              '<uniqueid type="tmdb" default="true">500</uniqueid>'
              '<uniqueid type="imdb">tt1</uniqueid></movie>',
        ),
      ]);
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[movieAndTv(_tmdb)],
      );
    });

    contrast('movie.nfo-retired-source', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec(
          'Show.mkv',
          nfo:
              '<movie><title>Show NFO</title>'
              '<uniqueid type="anilist" default="true">9</uniqueid>'
              '<uniqueid type="tmdb">501</uniqueid></movie>',
        ),
      ]);
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '500', kind: _movie),
            _work(_tmdb, '501', kind: _movie, title: 'Unrelated'),
          ]),
        ],
      );
    });

    contrast('movie.nfo-conflicts-with-confirmed', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec(
          'Show.mkv',
          nfo:
              '<movie><title>Show NFO</title>'
              '<uniqueid type="tmdb" default="true">501</uniqueid></movie>',
        ),
      ]);
      await h.scrape(
        source,
        primary: _tmdb,
        confirmed: _lookup(_tmdb, '500', _movie),
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '500', kind: _movie),
            _work(_tmdb, '501', kind: _movie, title: 'Unrelated'),
          ]),
        ],
      );
    });
  });

  group('多季', () {
    final List<VideoMetadataSeason> tmdbCours = <VideoMetadataSeason>[
      _season(1, <_Ep>[
        (81, 'Departure', '2024-01-05'),
        (82, 'Crossroads', '2024-01-12'),
        (83, 'Reunion', '2024-01-19'),
        (84, 'Winter', '2024-10-04'),
        (85, 'Spring', '2024-10-11'),
      ]),
    ];

    contrast('season.mal-cours-with-slices', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show S01E01.mkv'),
        const _FileSpec('Show S02E01.mkv'),
        const _FileSpec('Show S02E02.mkv'),
        const _FileSpec('Show S03E01.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        fribb: _fribbCours,
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(_mal, '42', episodeCount: 3, seasons: _plainSeason(3)),
            _work(
              _mal,
              '43',
              title: 'Show 2nd Season',
              episodeCount: 2,
              seasons: <VideoMetadataSeason>[_season(1, const <_Ep>[])],
            ),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: tmdbCours),
          ]),
        ],
      );
    });

    /// 映射表认得两个 cour、没给它们在 TMDB 里的位置：第二季要逐集核对。
    const String fribbWithoutSlices =
        '[{"anidb_id":100,"mal_id":42,"themoviedb_id":{"tv":7},'
        '"season":{"tvdb":1},"type":"TV"},'
        '{"anidb_id":101,"mal_id":43,"themoviedb_id":{"tv":7},'
        '"season":{"tvdb":2},"type":"TV"}]';

    contrast('season.cour-matched-by-episode-title', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show S01E01.mkv'),
        const _FileSpec('Show S02E01.mkv'),
        const _FileSpec('Show S02E02.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        fribb: fribbWithoutSlices,
        providers: <_Provider>[
          _Provider(
            _mal,
            <VideoMetadataWork>[
              _work(_mal, '42', episodeCount: 3, seasons: _plainSeason(3)),
              _work(
                _mal,
                '43',
                title: 'Show 2nd Season',
                episodeCount: 2,
                seasons: <VideoMetadataSeason>[
                  _season(1, <_Ep>[(1, 'Winter', null), (2, 'Spring', null)]),
                ],
              ),
            ],
            unlisted: const <String>{'43'},
          ),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: tmdbCours),
          ]),
        ],
      );
    });

    contrast('season.empty-cour-matched-by-file-identity', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show S01E01.mkv'),
        _FileSpec('Show S02E02.mkv', hash: _id(1, '1', 'Winter')),
        _FileSpec('Show S02E01.mkv', hash: _id(2, '2', 'Spring')),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        fribb: fribbWithoutSlices,
        malIds: const <int>{42},
        providers: <_Provider>[
          _Provider(
            _mal,
            <VideoMetadataWork>[
              _work(_mal, '42', episodeCount: 3, seasons: _plainSeason(3)),
              _work(
                _mal,
                '43',
                title: 'Show 2nd Season',
                episodeCount: 2,
                seasons: <VideoMetadataSeason>[_season(1, const <_Ep>[])],
              ),
            ],
            unlisted: const <String>{'43'},
          ),
          _Provider(_tmdb, <VideoMetadataWork>[
            // 不带分集 id：补充时没被别的季认走，才轮得到按文件身份核对。
            _work(
              _tmdb,
              '7',
              seasons: <VideoMetadataSeason>[
                _season(1, <_Ep>[
                  (0, 'Departure', null),
                  (0, 'Crossroads', null),
                  (0, 'Reunion', null),
                  (0, 'Winter', null),
                  (0, 'Spring', null),
                ]),
              ],
            ),
          ]),
        ],
      );
    });

    contrast('season.tmdb-primary-hash-corrects-names', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        _FileSpec('Show S02E01.mkv', hash: _id(1, '2', 'Crossroads')),
        _FileSpec('Show S02E02.mkv', hash: _id(2, '1', 'Departure')),
        _FileSpec(
          'Show S01E03.mkv',
          hash: _id(3, '3', '', aired: '2024-01-19'),
        ),
        const _FileSpec('Show S02E04.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(
              _tmdb,
              '7',
              seasons: <VideoMetadataSeason>[
                ...tmdbCours,
                _season(2, <_Ep>[
                  (91, 'Second A', '2025-01-05'),
                  (92, 'Second B', '2025-01-12'),
                ]),
              ],
            ),
          ]),
        ],
      );
    });

    contrast('season.empty-season-filled-from-file-identity', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        _FileSpec('Show S01E07.mkv', hash: _id(1, '1', 'Departure')),
        _FileSpec('Show S01E08.mkv', hash: _id(2, '2', 'Crossroads')),
        _FileSpec('Show S01E09.mkv', hash: _id(3, 'S1', 'Beach')),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        malIds: const <int>{42},
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(
              _mal,
              '42',
              seasons: <VideoMetadataSeason>[_season(1, const <_Ep>[])],
            ),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: tmdbCours),
          ]),
        ],
      );
    });

    contrast('season.number-from-directory', () async {
      final SourceLibraryRow source = await h.library(
        <_FileSpec>[
          const _FileSpec('[Sub] Show - 01.mkv'),
          const _FileSpec('[Sub] Show - 02.mkv'),
        ],
        playlist: 'Show',
        folder: 'Show Season 2',
      );
      await h.scrape(
        source,
        primary: _bangumi,
        providers: <_Provider>[
          _Provider(_bangumi, <VideoMetadataWork>[
            _work(_bangumi, '60', seasons: _plainSeason(2)),
          ]),
        ],
      );
    });
  });

  group('绝对集数', () {
    contrast('absolute.anime-relations', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('[Sub] Show - 01.mkv'),
        const _FileSpec('[Sub] Show - 03.mkv'),
        const _FileSpec('[Sub] Show - 04.mkv'),
        const _FileSpec('[Sub] Show - 99.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        fribb: _fribbCours,
        relations:
            '::meta\n- version: 1\n\n::rules\n- 42|1|2:4-5 -> 43|3|4:1-2!\n',
        providers: <_Provider>[
          _Provider(
            _mal,
            <VideoMetadataWork>[
              _work(_mal, '42', episodeCount: 3, seasons: _plainSeason(3)),
              _work(
                _mal,
                '43',
                title: 'Show 2nd Season',
                episodeCount: 2,
                seasons: _plainSeason(2),
              ),
            ],
            unlisted: const <String>{'43'},
          ),
        ],
      );
    });

    contrast('absolute.single-entry-offset', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('[Sub] Show - 25.mkv'),
        const _FileSpec('[Sub] Show - 26.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _bangumi,
        providers: <_Provider>[
          _Provider(_bangumi, <VideoMetadataWork>[
            _work(
              _bangumi,
              '60',
              seasons: <VideoMetadataSeason>[
                _season(1, <_Ep>[
                  (1, 'A', null),
                  (2, 'B', null),
                ], absoluteOffset: 24),
              ],
            ),
          ]),
        ],
      );
    });

    contrast('absolute.identifier-word-offset', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('[Sub] Show - 25.mkv'),
        const _FileSpec('[Sub] Show - 26.mkv'),
        // 偏移后 ≤ 0：保留原编号，不写覆盖。
        const _FileSpec('[Sub] Show - 02.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _bangumi,
        words: r'Show -  <> \.mkv >> EP-24',
        providers: <_Provider>[
          _Provider(_bangumi, <VideoMetadataWork>[
            _work(_bangumi, '60', seasons: _plainSeason(4)),
          ]),
        ],
      );
    });

    contrast('absolute.hash-links-long-season', () async {
      // 文件用总集号命名，AniDB 说是续作第 1/2 集，映射表切片把它落到卡片唯一一季。
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        _FileSpec('[Sub] Show - 04.mkv', hash: _id(1, '1', 'Winter')),
        _FileSpec('[Sub] Show - 05.mkv', hash: _id(2, '2', 'Spring')),
      ], playlist: 'Show');
      await h.scrape(
        source,
        fribb:
            '[{"anidb_id":100,"mal_id":43,"themoviedb_id":{"tv":7},'
            '"season":{"tvdb":2,"tmdb":1},"episode_offset":{"tmdb":3},'
            '"type":"TV"}]',
        providers: <_Provider>[
          _Provider(_anidb, <VideoMetadataWork>[
            _work(
              _anidb,
              '100',
              seasons: <VideoMetadataSeason>[
                _season(1, <_Ep>[
                  (301, 'Winter', '2024-10-04'),
                  (302, 'Spring', '2024-10-11'),
                ]),
              ],
            ),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(
              _tmdb,
              '7',
              seasons: <VideoMetadataSeason>[
                _season(1, <_Ep>[
                  (81, 'Departure', '2024-01-05'),
                  (82, 'Crossroads', '2024-01-12'),
                  (83, 'Reunion', '2024-01-19'),
                  (84, 'Winter', '2024-10-04'),
                  (85, 'Spring', '2024-10-11'),
                ]),
              ],
            ),
          ]),
        ],
      );
    });
  });

  group('合集', () {
    final List<_FileSpec> mixed = <_FileSpec>[
      _FileSpec('Show S01E01.mkv', hash: _id(1, '1', 'Departure')),
      _FileSpec('Show S01E02.mkv', hash: _id(2, '1', 'Other', aid: 101)),
      _FileSpec(
        'Show S01E03.mkv',
        hash: _id(3, '1', 'Film', aid: 102, type: 'Movie'),
      ),
    ];

    contrast('collection.hash-splits-works', () async {
      final SourceLibraryRow source = await h.library(mixed, playlist: 'Show');
      await h.scrape(
        source,
        providers: <_Provider>[
          _Provider(_anidb, <VideoMetadataWork>[
            _work(_anidb, '100', seasons: _plainSeason(1)),
            _work(_anidb, '101', title: 'Other', seasons: _plainSeason(1)),
            _work(_anidb, '102', title: 'Film', kind: _movie),
          ]),
        ],
      );
    });

    contrast('collection.confirmed-identity-never-split', () async {
      final SourceLibraryRow source = await h.library(mixed, playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        confirmed: _lookup(_mal, '42', _tv),
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(_mal, '42', seasons: _plainSeason(3)),
          ]),
        ],
      );
    });

    contrast('collection.hash-contradicts-confirmed-mal', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        _FileSpec('Show S01E01.mkv', hash: _id(1, '1', 'Departure')),
        _FileSpec('Show S01E02.mkv', hash: _id(2, '2', 'Crossroads')),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        malIds: const <int>{99},
        confirmed: _lookup(_mal, '42', _tv),
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(_mal, '42', seasons: _plainSeason(2)),
          ]),
        ],
      );
    });

    contrast('collection.one-to-many-mal-mapping-pending', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        _FileSpec('Show S01E01.mkv', hash: _id(1, '1', 'Departure')),
        _FileSpec('Show S01E02.mkv', hash: _id(2, '2', 'Crossroads')),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        malIds: const <int>{43, 42},
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(_mal, '42', seasons: _plainSeason(2)),
            _work(_mal, '43', title: 'Show 2'),
          ]),
        ],
      );
    });

    contrast('collection.ai-declines-ambiguous-candidates', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show S01E01.mkv'),
        const _FileSpec('Show S01E02.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        advisor: _DecliningAdvisor(h.log),
        providers: <_Provider>[
          _Provider(_anidb, <VideoMetadataWork>[
            for (final (String id, Object? type) in <(String, Object?)>[
              ('100', 'TV Series'),
              ('101', 'Movie'),
              ('102', 'OVA'),
              ('103', null),
            ])
              _work(
                _anidb,
                id,
                originalTitle: 'ショウ$id',
                payload: type == null ? null : <String, Object?>{'type': type},
              ),
          ]),
        ],
      );
    });

    contrast('collection.not-found', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show S01E01.mkv'),
        const _FileSpec('Show S01E02.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[_Provider(_tmdb, const <VideoMetadataWork>[])],
      );
    });

    contrast('collection.movie-nfo-not-canonical-for-episodes', () async {
      const String nfo =
          '<movie><title>Show</title>'
          '<uniqueid type="tmdb" default="true">500</uniqueid></movie>';
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show S01E01.mkv', nfo: nfo),
        const _FileSpec('Show S01E02.mkv', nfo: nfo),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '500', kind: _movie),
            _work(_tmdb, '7', seasons: _plainSeason(2)),
          ]),
        ],
      );
    });

    contrast('collection.identity-changed-drops-old-references', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show S01E01.mkv'),
        const _FileSpec('Show S01E02.mkv'),
      ], playlist: 'Show');
      await h.store(
        source,
        _work(
          _mal,
          '41',
          extraIds: const <(String, String)>[
            ('tmdb', '6'),
            ('anidb', '99'),
            ('anilist', '5'),
          ],
        ),
      );
      await h.scrape(
        source,
        primary: _mal,
        confirmed: _lookup(_mal, '42', _tv),
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(_mal, '42', seasons: _plainSeason(2)),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: _plainSeason(2)),
          ]),
        ],
      );
    });

    contrast('collection.stored-identity-keeps-references', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        const _FileSpec('Show S01E01.mkv'),
        const _FileSpec('Show S01E02.mkv'),
      ], playlist: 'Show');
      await h.store(
        source,
        _work(
          _mal,
          '42',
          extraIds: const <(String, String)>[
            ('tmdb', '7'),
            ('anidb', '99'),
            ('anilist', '5'),
          ],
        ),
      );
      await h.scrape(
        source,
        providers: <_Provider>[
          _Provider(_anidb, const <VideoMetadataWork>[]),
          _Provider(_mal, <VideoMetadataWork>[
            _work(_mal, '42', seasons: _plainSeason(2)),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: _plainSeason(2)),
          ]),
        ],
      );
    });

    contrast('collection.disc-set-ordinals', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        for (final int volume in <int>[1, 2])
          for (final int item in <int>[1, 2])
            _FileSpec(
              'Show Vol.$volume/BDMV/PLAYLIST/00001.p0$item.mpls',
              title: 'Show - 0$item',
            ),
        const _FileSpec('Show S01E09.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _tmdb,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: _plainSeason(9)),
          ]),
        ],
      );
    });
  });

  // 下面两组是修规则时写的行为断言（BUG-6445 / BUG-6446），期望值直接写在用例里。
  group('目录季号', () {
    Future<void> scrapeDirectory(
      String folder,
      VideoMetadataProviderKind provider,
      List<VideoMetadataSeason> seasons, {
      String file = '[Sub] Show',
      String title = 'Show',
    }) async {
      final SourceLibraryRow source = await h.library(
        <_FileSpec>[_FileSpec('$file - 01.mkv'), _FileSpec('$file - 02.mkv')],
        playlist: title,
        folder: folder,
      );
      await h.scrape(
        source,
        primary: provider,
        confirmed: _lookup(provider, '60', _tv),
        title: title,
        providers: <_Provider>[
          _Provider(provider, <VideoMetadataWork>[
            _work(provider, '60', title: title, seasons: seasons),
          ]),
        ],
      );
    }

    final List<VideoMetadataSeason> threeSeasons = <VideoMetadataSeason>[
      _season(0, const <_Ep>[(1, 'Extra A', null), (2, 'Extra B', null)]),
      for (int season = 1; season <= 5; season++)
        _season(season, <_Ep>[
          (season * 10 + 1, 'S$season A', null),
          (season * 10 + 2, 'S$season B', null),
        ]),
    ];

    for (final VideoMetadataProviderKind provider
        in <VideoMetadataProviderKind>[_bangumi, _mal, _anidb]) {
      for (final String folder in <String>[
        'Show Season 2',
        'Show/Season 2',
        'Show/S02',
        'Show 第2季',
        'Show Season 2/Disc 1',
      ]) {
        test('单条目 ${provider.name}：$folder', () async {
          await scrapeDirectory(folder, provider, _plainSeason(2));
          expect(await h.bindings(), <String>[
            'S2E1 Chapter 1 ← book-0',
            'S2E2 Chapter 2 ← book-1',
          ]);
        });
      }
    }

    test('AniDB 续季带特典：主季改到目录季号，特典季不动', () async {
      await scrapeDirectory('Show Season 2', _anidb, <VideoMetadataSeason>[
        ..._plainSeason(2),
        _season(0, const <_Ep>[(950, 'Extra', null)]),
      ]);
      expect(await h.bindings(), <String>[
        'S0E1 Extra ← null',
        'S2E1 Chapter 1 ← book-0',
        'S2E2 Chapter 2 ← book-1',
      ]);
    });

    for (final (String folder, int season) in <(String, int)>[
      ('Show Season 2', 2),
      ('Show/Season 2', 2),
      ('Show/Season 00', 0),
      ('Show/Season 1', 1),
      ('Show', 1),
      ('Show 2', 2),
    ]) {
      test('TMDB 主源：$folder → 第 $season 季', () async {
        await scrapeDirectory(folder, _tmdb, threeSeasons);
        expect(await h.boundKeys(), <String>[
          'S${season}E1 ← book-0',
          'S${season}E2 ← book-1',
        ]);
      });
    }

    test('目录名里的数字是作品名的一部分，不当季号', () async {
      await scrapeDirectory(
        'Babylon 5',
        _tmdb,
        threeSeasons,
        file: 'Ep',
        title: 'Babylon 5',
      );
      expect(await h.boundKeys(), <String>['S1E1 ← book-0', 'S1E2 ← book-1']);
    });

    test('目录名像季号、资料里没有这一季：整部作品只有一个目录时按第 1 季', () async {
      await scrapeDirectory(
        'The 4th Season',
        _tmdb,
        _plainSeason(2),
        title: 'The 4th Season',
      );
      expect(await h.boundKeys(), <String>['S1E1 ← book-0', 'S1E2 ← book-1']);
    });

    test('文件名季号优先于目录季号', () async {
      await scrapeDirectory(
        'Show Season 2',
        _tmdb,
        threeSeasons,
        file: 'Show S01',
      );
      expect(await h.boundKeys(), <String>['S1E1 ← book-0', 'S1E2 ← book-1']);
    });

    test('一个合集里几个季目录各归各季；资料里没有的那一季不抢第 1 季', () async {
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Season 1/01.mkv'),
        _FileSpec('Season 2/01.mkv'),
        _FileSpec('Season 7/02.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _tmdb,
        confirmed: _lookup(_tmdb, '60', _tv),
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '60', seasons: threeSeasons),
          ]),
        ],
      );
      expect(await h.boundKeys(), <String>['S1E1 ← book-0', 'S2E1 ← book-1']);
    });

    test('识别词偏移与目录季号同时生效', () async {
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[_FileSpec('[Sub] Show - 13.mkv')],
        playlist: 'Show',
        folder: 'Show Season 2',
      );
      await h.scrape(
        source,
        primary: _bangumi,
        confirmed: _lookup(_bangumi, '60', _tv),
        words: r'Show -  <> \.mkv >> EP-12',
        providers: <_Provider>[
          _Provider(_bangumi, <VideoMetadataWork>[
            _work(_bangumi, '60', seasons: _plainSeason(2)),
          ]),
        ],
      );
      expect(await h.boundKeys(), <String>['S2E1 ← book-0']);
    });
  });

  group('续作不与 TMDB 整季重复', () {
    final List<_Ep> wholeSeason = <_Ep>[
      (81, 'Departure', '2024-01-05'),
      (82, 'Crossroads', '2024-01-12'),
      (83, 'Reunion', '2024-01-19'),
      (84, 'Winter', '2024-10-04'),
      (85, 'Spring', '2024-10-11'),
    ];
    final List<VideoMetadataSeason> sequel = <VideoMetadataSeason>[
      _season(1, const <_Ep>[
        (301, 'Winter', '2024-10-04'),
        (302, 'Spring', '2024-10-11'),
      ]),
    ];
    const List<String> bound = <String>[
      'S1E1 Winter ← book-0',
      'S1E2 Spring ← book-1',
    ];
    const String slicedSequel =
        '[{"anidb_id":100,"mal_id":43,"themoviedb_id":{"tv":7},'
        '"season":{"tvdb":2,"tmdb":1},"episode_offset":{"tmdb":3},'
        '"type":"TV"}]';

    Future<void> scrapeSequel(
      SourceLibraryRow source, {
      VideoMetadataProviderKind primary = _anidb,
      String? fribb = slicedSequel,
    }) => h.scrape(
      source,
      primary: primary,
      confirmed: _lookup(primary, primary == _anidb ? '100' : '43', _tv),
      fribb: fribb,
      providers: <_Provider>[
        _Provider(primary, <VideoMetadataWork>[
          _work(
            primary,
            primary == _anidb ? '100' : '43',
            seasons: sequel,
            extraIds: const <(String, String)>[('tmdb', '7')],
          ),
        ]),
        _Provider(_tmdb, <VideoMetadataWork>[
          _work(
            _tmdb,
            '7',
            seasons: <VideoMetadataSeason>[_season(1, wholeSeason)],
          ),
        ]),
      ],
    );

    const List<_FileSpec> plain = <_FileSpec>[
      _FileSpec('[Sub] Show - 01.mkv'),
      _FileSpec('[Sub] Show - 02.mkv'),
    ];
    const List<_FileSpec> absolute = <_FileSpec>[
      _FileSpec('[Sub] Show - 04.mkv'),
      _FileSpec('[Sub] Show - 05.mkv'),
    ];

    for (final VideoMetadataProviderKind primary in <VideoMetadataProviderKind>[
      _anidb,
      _mal,
    ]) {
      for (final (String name, String? fribb) in <(String, String?)>[
        ('映射表给了切片', slicedSequel),
        ('没有映射表，靠集名与播出日认出位置', null),
      ]) {
        test('${primary.name} 续作条目：$name', () async {
          await scrapeSequel(
            await h.library(plain, playlist: 'Show'),
            primary: primary,
            fribb: fribb,
          );
          expect(await h.bindings(), bound);
          // 每一集挂的是自己那条 TMDB 分集，不是同号的首季分集。
          expect(await h.episodeIds('tmdb'), <String>['84', '85']);
        });
      }
    }

    test('文件按 TMDB 整季的集号命名也落到同一行', () async {
      await scrapeSequel(await h.library(absolute, playlist: 'Show'));
      expect(await h.bindings(), bound);
    });

    test('库里已有的重复空集重刮后清掉，观看进度与书目不变', () async {
      final SourceLibraryRow source = await h.library(<_FileSpec>[
        _FileSpec('[Sub] Show - 04.mkv', hash: _id(1, '1', 'Winter')),
        _FileSpec('[Sub] Show - 05.mkv', hash: _id(2, '2', 'Spring')),
      ], playlist: 'Show');
      // 修前刮出来的样子：续作两集压在首季前两集上，整季五集都在。
      await h.store(
        source,
        _work(
          _tmdb,
          '7',
          seasons: <VideoMetadataSeason>[_season(1, wholeSeason)],
        ),
      );
      expect(await h.boundKeys(), <String>['S1E4 ← book-0', 'S1E5 ← book-1']);
      await h.db.customStatement(
        "UPDATE video_progress SET position_ms = 4321 WHERE video_uid = 'book-0'",
      );
      await scrapeSequel(source);
      expect(await h.bindings(), bound);
      final VideoBookRow book = (await h.db.getVideoBookByBookUid('book-0'))!;
      expect(book.lastPositionMs, 4321);
      expect(
        (await h.db.allVideoBooks()).map((VideoBookRow b) => b.bookUid),
        unorderedEquals(<String>['book-0', 'book-1']),
      );
    });

    test('用户钉在旧编号上的分集跟着换算，不丢绑定', () async {
      final SourceLibraryRow source = await h.library(plain, playlist: 'Show');
      await h.db.setVideoEpisodeBindingOverride(
        'book-1',
        seasonNumber: 1,
        episodeNumber: 4,
      );
      await scrapeSequel(source);
      expect(await h.boundKeys(), <String>['S1E1 ← book-1']);
      final VideoEpisodeBindingOverrideRow pin = (await h.db
          .getVideoEpisodeBindingOverride('book-1'))!;
      expect((pin.seasonNumber, pin.episodeNumber), (1, 4));
    });

    test('主条目是带特典的续季、合集里还有首季：季号各自唯一（BUG-6397）', () async {
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Show S01E01.mkv'),
        _FileSpec('Show S02E01.mkv'),
        _FileSpec('Show S02E02.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        confirmed: _lookup(_anidb, '101', _tv),
        fribb: _fribbCours,
        providers: <_Provider>[
          _Provider(_anidb, <VideoMetadataWork>[
            _work(
              _anidb,
              '100',
              episodeCount: 3,
              seasons: <VideoMetadataSeason>[
                _season(1, wholeSeason.sublist(0, 3)),
              ],
            ),
            _work(
              _anidb,
              '101',
              title: 'Show 2nd Season',
              episodeCount: 2,
              seasons: <VideoMetadataSeason>[
                ...sequel,
                _season(0, const <_Ep>[(950, 'Extra', null)]),
              ],
            ),
          ]),
        ],
      );
      expect(await h.bindings(), <String>[
        'S0E1 Extra ← null',
        'S1E1 Departure ← book-0',
        'S1E2 Crossroads ← null',
        'S1E3 Reunion ← null',
        'S2E1 Winter ← book-1',
        'S2E2 Spring ← book-2',
      ]);
    });
  });
  // #5764 审查指出的回归与缺口。
  group('季号来源与位置证据', () {
    List<VideoMetadataSeason> named(
      int seasons,
      int count,
      String Function(int season, int episode) title,
    ) => <VideoMetadataSeason>[
      for (int s = 1; s <= seasons; s++)
        _season(s, <_Ep>[
          for (int e = 1; e <= count; e++) (s * 100 + e, title(s, e), null),
        ]),
    ];

    Future<void> scrapeTmdb(
      String folder,
      List<VideoMetadataSeason> seasons, {
      String words = '',
    }) async {
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[_FileSpec('[Sub] Show - 01.mkv')],
        playlist: 'Show',
        folder: folder,
      );
      await h.scrape(
        source,
        primary: _tmdb,
        confirmed: _lookup(_tmdb, '60', _tv),
        words: words,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '60', originalTitle: '剧名', seasons: seasons),
          ]),
        ],
      );
    }

    for (final (String folder, String expected) in <(String, String)>[
      // 作品目录外面的归档目录：数字不是这部作品的季号。
      ('2024年第2季度/Show', 'S1E1 ← book-0'),
      ('2024年第2季/Show', 'S1E1 ← book-0'),
      ('2024 Season 2/Show', 'S1E1 ← book-0'),
      ('Part 2/Show', 'S1E1 ← book-0'),
      ('第2期/Show', 'S1E1 ← book-0'),
      // 文件直接放在季度目录里。
      ('2024年第2季度', 'S1E1 ← book-0'),
      // 季目录里再套盘目录 / 画质目录 / 同名目录：数字仍是这部作品的。
      ('Show Season 2/Disc 1', 'S2E1 ← book-0'),
      ('Show/Season 2/[1080p]', 'S2E1 ← book-0'),
      ('Show Season 2/Show', 'S2E1 ← book-0'),
      // 换一批写法：同样是「别的东西的第 2」。
      ('2024年第2季', 'S1E1 ← book-0'),
      ('第2期', 'S1E1 ← book-0'),
      ('Part 2', 'S1E1 ← book-0'),
      ('Best Anime S02', 'S1E1 ← book-0'),
      ('Winter Picks Season 2', 'S1E1 ← book-0'),
      ('2nd Season', 'S1E1 ← book-0'),
      ('Season 2/Show', 'S1E1 ← book-0'),
      ('Backup III/Show', 'S1E1 ← book-0'),
      ('Batch 2', 'S1E1 ← book-0'),
      ('2024年第2季/Disc 1', 'S1E1 ← book-0'),
      ('Other Season 3/Show Season 2', 'S2E1 ← book-0'),
      ('2024年第3季/Show/Season 2', 'S2E1 ← book-0'),
      ('Show/第2季 [1080p]', 'S2E1 ← book-0'),
      // 目录是译名、文件是罗马字：资料里有这个译名才认。
      ('剧名 第2季', 'S2E1 ← book-0'),
      ('剧名/Season 2', 'S2E1 ← book-0'),
      ('剧名 2', 'S2E1 ← book-0'),
      ('别的剧 第2季', 'S1E1 ← book-0'),
      ('别的剧 2', 'S1E1 ← book-0'),
    ]) {
      test('TMDB 主源：$folder → $expected', () async {
        await scrapeTmdb(folder, named(3, 2, (int s, int e) => 'T$s-$e'));
        expect(await h.boundKeys(), <String>[expected]);
      });
    }

    test('MAL 主源、已确认首季：归档目录的数字不带出续作', () async {
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[_FileSpec('[Sub] Show - 01.mkv')],
        playlist: 'Show',
        folder: '2024年第2季度/Show',
      );
      await h.scrape(
        source,
        primary: _mal,
        confirmed: _lookup(_mal, '42', _tv),
        fribb: _fribbCours,
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            for (final String id in <String>['42', '43'])
              _work(
                _mal,
                id,
                episodeCount: 3,
                seasons: named(1, 3, (_, int e) => 'M$id-$e'),
              ),
          ]),
        ],
      );
      expect(await h.bindings(), <String>[
        'S1E1 M42-1 ← book-0',
        'S1E2 M42-2 ← null',
        'S1E3 M42-3 ← null',
      ]);
    });

    test('识别词偏移 + 目录季号，TMDB 把几季排成一季 → 按第 1 季', () async {
      await scrapeTmdb(
        'Show 2nd Season',
        named(1, 5, (int s, int e) => 'T$s-$e'),
        words: r'Show -  <> \.mkv >> EP+3',
      );
      expect(await h.boundKeys(), <String>['S1E4 ← book-0']);
    });

    for (final (String name, String Function(int) title)
        in <(String, String Function(int))>[
          ('Chapter 1', (int e) => 'Chapter $e'),
          ('第一話', (int e) => '第${'一二三'[e - 1]}話'),
          ('#1', (int e) => '#$e'),
          ('第1回', (int e) => '第$e回'),
          ('Part A', (int e) => 'Part ${'ABC'[e - 1]}'),
          (
            'Mission: One',
            (int e) => 'Mission: ${<String>['One', 'Two', 'Three'][e - 1]}',
          ),
          ('其之壹', (int e) => '其之${'壹贰叁'[e - 1]}'),
        ]) {
      for (final (int tmdbSeasons, List<String> ids) in <(int, List<String>)>[
        (2, <String>['101', '102', '103', '201', '202', '203']),
        // TMDB 还没收第 2 季：编号集名在候选池里各只有一个，也不能算首季就是它。
        (1, <String>['101', '102', '103']),
      ]) {
        for (final bool dated in <bool>[false, true]) {
          test('各季重复的编号式集名「$name」不当位置证据：TMDB $tmdbSeasons 季'
              '${dated ? '，播出日差 3 天' : ''}', () async {
            List<VideoMetadataSeason> withDates(
              List<VideoMetadataSeason> seasons, {
              required int firstYear,
              required int earlier,
            }) => <VideoMetadataSeason>[
              for (final VideoMetadataSeason season in seasons)
                season.copyWith(
                  episodes: <VideoMetadataEpisode>[
                    for (final VideoMetadataEpisode episode in season.episodes)
                      episode.copyWith(
                        airDate: dated
                            ? DateTime.utc(
                                firstYear + season.seasonNumber,
                                1,
                                10 + episode.episodeNumber * 7 - earlier,
                              ).toIso8601String().substring(0, 10)
                            : null,
                      ),
                  ],
                ),
            ];

            final SourceLibraryRow source = await h.library(
              const <_FileSpec>[_FileSpec('[Sub] Show - 01.mkv')],
              playlist: 'Show',
              folder: 'Show Season 2',
            );
            await h.scrape(
              source,
              primary: _bangumi,
              confirmed: _lookup(_bangumi, '60', _tv),
              providers: <_Provider>[
                _Provider(_bangumi, <VideoMetadataWork>[
                  _work(
                    _bangumi,
                    '60',
                    extraIds: const <(String, String)>[('tmdb', '7')],
                    seasons: withDates(
                      named(1, 3, (_, int e) => title(e)),
                      firstYear: 2021,
                      earlier: 3,
                    ),
                  ),
                ]),
                _Provider(_tmdb, <VideoMetadataWork>[
                  _work(
                    _tmdb,
                    '7',
                    seasons: withDates(
                      named(tmdbSeasons, 3, (_, int e) => title(e)),
                      firstYear: 2020,
                      earlier: 0,
                    ),
                  ),
                ]),
              ],
            );
            expect(await h.boundKeys(), <String>['S2E1 ← book-0']);
            // 首季的分集 id 留在首季，不贴到第 2 季上。
            expect((await h.episodeIds('tmdb')).take(3), <String>[
              '101',
              '102',
              '103',
            ]);
            expect(await h.bindings(), hasLength(6));
            if (tmdbSeasons == 2) expect(await h.episodeIds('tmdb'), ids);
          });
        }
      }
    }

    test('多出来的集先扣住，逐集核对后没被别季用掉的才补回', () async {
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Show S01E01.mkv'),
        _FileSpec('Show S02E01.mkv'),
      ], playlist: 'Show');
      await h.scrape(
        source,
        primary: _mal,
        confirmed: _lookup(_mal, '42', _tv),
        // 映射表只说两条属于同一部剧，没说各在哪一段。
        fribb:
            '[{"anidb_id":100,"mal_id":42,"themoviedb_id":{"tv":7},"type":"TV"},'
            '{"anidb_id":101,"mal_id":43,"themoviedb_id":{"tv":7},"type":"TV"}]',
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(
              _mal,
              '42',
              episodeCount: 2,
              extraIds: const <(String, String)>[('tmdb', '7')],
              seasons: <VideoMetadataSeason>[
                _season(1, const <_Ep>[
                  (11, 'Departure', null),
                  (12, 'Crossroads', null),
                ]),
              ],
            ),
            _work(
              _mal,
              '43',
              episodeCount: 1,
              seasons: <VideoMetadataSeason>[
                _season(1, const <_Ep>[(21, 'Winter', null)]),
              ],
            ),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(
              _tmdb,
              '7',
              seasons: <VideoMetadataSeason>[
                _season(1, const <_Ep>[
                  (81, 'Departure', null),
                  (82, 'Crossroads', null),
                  (83, 'Winter', null),
                  (84, 'Omake', null),
                ]),
              ],
            ),
          ]),
        ],
      );
      expect(await h.bindings(), <String>[
        'S1E1 Departure ← book-0',
        'S1E2 Crossroads ← null',
        'S1E4 Omake ← null',
        'S2E1 Winter ← book-1',
      ]);
      expect(await h.episodeIds('tmdb'), <String>['81', '82', '84', '83']);
    });

    test('只补不删的一轮：旧行只有一个身份命中、另一个是别的集 → 不删', () async {
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Show S01E01.mkv'),
        _FileSpec('Show S02E01.mkv'),
      ], playlist: 'Show');
      List<VideoMetadataSeason> cour(String name) =>
          named(1, 3, (_, int e) => '$name $e');
      final VideoMetadataWork stored = _work(
        _mal,
        '42',
        seasons: named(
          2,
          3,
          (int s, int e) => '${s == 1 ? 'First' : 'Second'} $e',
        ),
      );
      // 旧版刮出来的样子：第 2 季各集还带着首季同号集的 TMDB id。
      await h.store(
        source,
        stored.copyWith(
          seasons: <VideoMetadataSeason>[
            for (final VideoMetadataSeason season in stored.seasons)
              season.copyWith(
                episodes: <VideoMetadataEpisode>[
                  for (final VideoMetadataEpisode episode in season.episodes)
                    episode.copyWith(
                      ids: <VideoMetadataId>[
                        ...episode.ids,
                        VideoMetadataId(
                          type: 'tmdb',
                          value: '${80 + episode.episodeNumber}',
                        ),
                      ],
                    ),
                ],
              ),
          ],
        ),
      );
      await h.scrape(
        source,
        primary: _mal,
        confirmed: _lookup(_mal, '42', _tv),
        fribb: _fribbCours,
        providers: <_Provider>[
          _Provider(
            _mal,
            <VideoMetadataWork>[
              _work(
                _mal,
                '42',
                episodeCount: 3,
                extraIds: const <(String, String)>[('tmdb', '7')],
                seasons: cour('First'),
              ),
              _work(_mal, '43', episodeCount: 3, seasons: cour('Second')),
            ],
            episodesDown: const <String>{'43'},
          ),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(
              _tmdb,
              '7',
              seasons: <VideoMetadataSeason>[
                _season(1, <_Ep>[
                  for (int e = 1; e <= 3; e++) (80 + e, 'First $e', null),
                  (84, 'Second 1', null),
                ]),
              ],
            ),
          ]),
        ],
      );
      expect(await h.bindings(), <String>[
        'S1E1 First 1 ← book-0',
        'S1E2 First 2 ← null',
        'S1E3 First 3 ← null',
        'S2E1 Second 1 ← book-1',
        'S2E2 Second 2 ← null',
        'S2E3 Second 3 ← null',
      ]);
    });

    for (final String folder in <String>['Show 2', 'Show Season 2']) {
      test('MAL 主源、映射表没有季号信息：$folder 的资料与文件同在第 2 季', () async {
        final SourceLibraryRow source = await h.library(
          const <_FileSpec>[_FileSpec('[Sub] Show - 01.mkv')],
          playlist: 'Show',
          folder: folder,
        );
        await h.scrape(
          source,
          primary: _mal,
          confirmed: _lookup(_mal, '43', _tv),
          fribb:
              '[{"anidb_id":100,"mal_id":42,"themoviedb_id":{"tv":7},"type":"TV"},'
              '{"anidb_id":101,"mal_id":43,"themoviedb_id":{"tv":7},"type":"TV"}]',
          providers: <_Provider>[
            _Provider(_mal, <VideoMetadataWork>[
              for (final String id in <String>['42', '43'])
                _work(
                  _mal,
                  id,
                  episodeCount: 3,
                  seasons: named(1, 3, (_, int e) => 'M$id-$e'),
                ),
            ]),
          ],
        );
        expect(await h.boundKeys(), <String>['S2E1 ← book-0']);
      });
    }

    test('MAL 条目本身就叫「Babylon 5」：目录末尾的数字不当季号', () async {
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[_FileSpec('[Sub] B5 - 01.mkv')],
        playlist: 'Show',
        folder: 'Babylon 5',
      );
      await h.scrape(
        source,
        primary: _mal,
        confirmed: _lookup(_mal, '42', _tv),
        fribb: _fribbCours,
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(
              _mal,
              '42',
              title: 'Babylon 5',
              episodeCount: 3,
              seasons: named(1, 3, (_, int e) => 'B$e'),
            ),
          ]),
        ],
      );
      expect(await h.boundKeys(), <String>['S1E1 ← book-0']);
    });

    test('钉死的分集换过编号后，对话框与分栏读到的是现在的位置', () async {
      final SourceLibraryRow source = await h.library(
        const <_FileSpec>[_FileSpec('[Sub] Show - 01.mkv')],
        playlist: 'Show',
        folder: 'Show Season 2',
      );
      // 用户在旧卡片上钉的是 TMDB 编号 S1E4。
      await h.db.setVideoEpisodeBindingOverride(
        'book-0',
        seasonNumber: 1,
        episodeNumber: 4,
      );
      await h.scrape(
        source,
        primary: _mal,
        confirmed: _lookup(_mal, '43', _tv),
        fribb: _fribbCours,
        providers: <_Provider>[
          _Provider(_mal, <VideoMetadataWork>[
            _work(
              _mal,
              '43',
              episodeCount: 3,
              extraIds: const <(String, String)>[('tmdb', '7')],
              seasons: named(1, 3, (_, int e) => 'Second $e'),
            ),
          ]),
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '7', seasons: named(1, 6, (_, int e) => 'T$e')),
          ]),
        ],
      );
      expect(await h.boundKeys(), <String>['S2E1 ← book-0']);
      final VideoBookRow book = (await h.db.getVideoBookByBookUid('book-0'))!;
      expect(
        await loadCollectionGroupKeysForVideos(h.db, <VideoBookRow>[book]),
        <String, String>{'book-0': 's2'},
      );
    });
  });
}

/// 资料源上的一集：(id，0 = 没有, 集名, 播出日)。
typedef _Ep = (int, String, String?);

VideoMetadataSeason _season(
  int number,
  List<_Ep> episodes, {
  int? absoluteOffset,
}) => VideoMetadataSeason(
  seasonNumber: number,
  title: 'Season $number',
  episodeCount: episodes.length,
  episodes: <VideoMetadataEpisode>[
    for (int i = 0; i < episodes.length; i++)
      VideoMetadataEpisode(
        seasonNumber: number,
        episodeNumber: i + 1,
        absoluteNumber: absoluteOffset == null ? null : absoluteOffset + i + 1,
        title: episodes[i].$2,
        airDate: episodes[i].$3,
        ids: <VideoMetadataId>[
          // 类型由 [_work] 换成资料源自己的。
          if (episodes[i].$1 != 0)
            VideoMetadataId(type: '', value: '${episodes[i].$1}'),
        ],
      ),
  ],
);

/// 第 1 季 [count] 集、没有播出日的普通季。
List<VideoMetadataSeason> _plainSeason(int count) => <VideoMetadataSeason>[
  _season(1, <_Ep>[
    for (int i = 1; i <= count; i++) (900 + i, 'Chapter $i', null),
  ]),
];

VideoMetadataWork _work(
  VideoMetadataProviderKind provider,
  String id, {
  VideoMetadataMediaKind kind = _tv,
  String title = 'Show',
  String? originalTitle,
  int? year,
  int? episodeCount,
  List<VideoMetadataSeason> seasons = const <VideoMetadataSeason>[],
  List<(String, String)> extraIds = const <(String, String)>[],
  Map<String, Object?>? payload,
}) => VideoMetadataWork(
  provider: provider,
  kind: kind,
  title: title,
  originalTitle: originalTitle,
  year: year,
  plot: '${provider.name} plot $id',
  episodeCount: episodeCount,
  rawPayload: payload,
  ids: <VideoMetadataId>[
    VideoMetadataId(type: provider.name, value: id, isDefault: true),
    for (final (String type, String value) in extraIds)
      VideoMetadataId(type: type, value: value),
  ],
  seasons: <VideoMetadataSeason>[
    for (final VideoMetadataSeason season in seasons)
      season.copyWith(
        episodes: <VideoMetadataEpisode>[
          for (final VideoMetadataEpisode episode in season.episodes)
            episode.copyWith(
              ids: <VideoMetadataId>[
                for (final VideoMetadataId id in episode.ids)
                  VideoMetadataId(type: provider.name, value: id.value),
              ],
            ),
        ],
      ),
  ],
);

VideoMetadataLookup _lookup(
  VideoMetadataProviderKind provider,
  String id,
  VideoMetadataMediaKind kind,
) => VideoMetadataLookup(provider: provider, externalId: id, mediaKind: kind);

/// 一份 AniDB 文件身份；[aired] 是 `yyyy-MM-dd`。
AnidbFileIdentity _id(
  int fileId,
  String epno,
  String title, {
  int aid = 100,
  String type = 'TV Series',
  String? aired,
  List<AnidbEpisodeShare> others = const <AnidbEpisodeShare>[],
}) => AnidbFileIdentity(
  fileId: fileId,
  animeId: aid,
  episodeId: 300 + fileId,
  episodeNumber: epno,
  romajiTitle: 'Show',
  kanjiTitle: '',
  englishTitle: '',
  episodeTitle: title,
  episodeRomajiTitle: '',
  episodeKanjiTitle: '',
  animeType: type,
  episodeAiredAt: aired == null ? null : DateTime.parse('${aired}T00:00:00Z'),
  otherEpisodes: others,
);

/// 库里的一个文件：[name] 相对作品目录（`/` 分隔），[hash] 是它的 AniDB 身份。
class _FileSpec {
  const _FileSpec(this.name, {this.title = 'Show', this.hash, this.nfo});

  final String name;
  final String title;
  final AnidbFileIdentity? hash;

  /// 同名 `.nfo` 的内容。
  final String? nfo;
}

class _Harness {
  _Harness._(this.db, this.directory);

  static Future<_Harness> create() async => _Harness._(
    FushiDatabase.forTesting(NativeDatabase.memory()),
    await Directory.systemTemp.createTemp('scrape-contrast-'),
  );

  final FushiDatabase db;
  final Directory directory;

  /// 资料源请求与 AI 提问，按发生顺序。
  final List<String> log = <String>[];
  final Map<String, AnidbFileIdentity> _hashes = <String, AnidbFileIdentity>{};
  SourceScrapeReport? _report;

  Future<void> dispose() async {
    await db.close();
    await directory.delete(recursive: true);
  }

  /// 建来源与文件；`book-<序号>` 对应 [files] 的下标。临时目录名是随机的，文件放在它下面
  /// 两层，标题 / 年份 / 季号的父目录与祖父目录推断都读不到它。
  Future<SourceLibraryRow> library(
    List<_FileSpec> files, {
    String? playlist,
    String folder = 'Show',
  }) async {
    final String root = p.join(directory.path, 'Library');
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Source',
        mediaKind: 'video',
        rootPath: root,
        createdAt: 1,
      ),
    );
    final int? collectionId = playlist == null
        ? null
        : await db.createMediaCollection(playlist, collectionType: 'playlist');
    for (int index = 0; index < files.length; index++) {
      final _FileSpec spec = files[index];
      final File file = File(
        p.joinAll(<String>[root, folder, ...spec.name.split('/')]),
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(<int>[0]);
      if (spec.nfo case final String nfo) {
        await File(p.setExtension(file.path, '.nfo')).writeAsString(nfo);
      }
      if (spec.hash case final AnidbFileIdentity hash) {
        _hashes[file.path] = hash;
      }
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>('book-$index'),
          title: Value<String>(spec.title),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(file.path)),
          sourceId: Value<int?>(sourceId),
        ),
      );
      if (collectionId != null) {
        await db.addToCollection(collectionId, MediaKind.video, 'book-$index');
      }
    }
    await db.upsertVideoSourceScrapeSettings(
      VideoSourceScrapeSettingsCompanion.insert(
        sourceId: Value<int>(sourceId),
        writeNfo: const Value<bool>(false),
        writeImages: const Value<bool>(false),
        fanartEnabled: const Value<bool>(false),
        updatedAt: 1,
      ),
    );
    return (await db.getMediaSourceById(sourceId))!;
  }

  /// 刮削前库里已有的资料。
  Future<void> store(SourceLibraryRow source, VideoMetadataWork work) async =>
      VideoMetadataDatabaseStore(
        db,
      ).apply((await VideoSourceWorkPlanner(db).plan(source)).single, work);

  Future<void> scrape(
    SourceLibraryRow source, {
    required List<_Provider> providers,
    VideoMetadataProviderKind primary = _anidb,
    VideoMetadataLookup? confirmed,
    Set<int> malIds = const <int>{},
    String? fribb,
    String? relations,
    String words = '',
    AiVideoIdentityAdvisor? advisor,
    String title = 'Show',
  }) async {
    for (final _Provider provider in providers) {
      provider.log = log;
    }
    final _HashService hash = _HashService(_hashes, malIds);
    final VideoSourceScrapeCoordinator coordinator =
        VideoSourceScrapeCoordinator(
          database: db,
          primaryProvider: primary,
          config: VideoSourceScrapeGlobalConfig(
            identifierWords: ScrapeIdentifierWords.parse(words).identifierWords,
          ),
          registry: VideoMetadataProviderRegistry(providers),
          hashIdentityService: hash,
          identityMapping: fribb == null
              ? null
              : AnimeIdentityMapping(httpClient: _client(fribb)),
          episodeRelations: relations == null
              ? null
              : AnimeEpisodeRelationsCatalog(httpClient: _client(relations)),
          aiIdentityAdvisor: advisor,
        );
    addTearDown(hash.close);
    addTearDown(coordinator.close);
    final VideoSourceScrapeCancellationToken token =
        VideoSourceScrapeCancellationToken();
    _report = confirmed == null
        ? await coordinator.scrapeSource(
            source,
            cancellationToken: token,
            onProgress: (_) {},
          )
        : await coordinator.rescrapeWorkWithLookup(
            source: source,
            workTitle: title,
            lookup: confirmed,
            cancellationToken: token,
            onProgress: (_) {},
          );
  }

  /// 全部分集行 `S季E集 集名 ← 文件`，按季集号排。
  Future<List<String>> bindings() async => <String>[
    for (final (int season, VideoMetadataEpisodeRow row) in await _episodes())
      'S${season}E${row.episodeNumber} ${row.title} ← ${row.bookUid}',
  ];

  /// 只列绑了文件的分集 `S季E集 ← 文件`。
  Future<List<String>> boundKeys() async => <String>[
    for (final (int season, VideoMetadataEpisodeRow row) in await _episodes())
      if (row.bookUid != null)
        'S${season}E${row.episodeNumber} ← ${row.bookUid}',
  ];

  /// 各分集在 [provider] 的 id，按季集号排。
  Future<List<String>> episodeIds(String provider) async => <String>[
    for (final (_, VideoMetadataEpisodeRow row) in await _episodes())
      for (final VideoMetadataProviderIdentityRow id
          in await db.getVideoMetadataProviderIdentities(episodeId: row.id))
        if (id.provider == provider) id.externalId,
  ];

  Future<List<(int, VideoMetadataEpisodeRow)>> _episodes() async =>
      <(int, VideoMetadataEpisodeRow)>[
        for (final VideoMetadataWorkRow work
            in await db.getAllVideoMetadataWorks())
          for (final VideoMetadataSeasonRow season
              in await db.getVideoMetadataSeasons(work.id))
            for (final VideoMetadataEpisodeRow row
                in await db.getVideoMetadataEpisodes(season.id))
              (season.seasonNumber, row),
      ];

  static VideoMetadataHttpClient _client(String body) =>
      VideoMetadataHttpClient(
        client: MockClient((_) async => http.Response(body, 200)),
      );

  Future<List<String>> snapshot() async {
    final SourceScrapeReport report = _report!;
    final Map<int, String> collections = <int, String>{
      for (final MediaCollectionRow row in await db.getAllMediaCollections())
        row.id: row.name,
    };
    return <String>[
      for (final String line in log) '请求 $line',
      '结果 total=${report.totalWorks} ok=${report.succeededWorks} '
          'failed=${report.failedWorks} pending=${report.pendingConfirmations}',
      for (final MapEntry<int, String> collection in collections.entries)
        '合集 ${collection.value}: ${(await db.getCollectionItems(collection.key)).map((MediaCollectionItemRow i) => i.entryKey).join(',')}',
      for (final VideoMetadataWorkRow work
          in await db.getAllVideoMetadataWorks())
        ...await _workLines(work, collections),
      // 逐文件的哈希应答说明只是把上面喂进去的身份念一遍，不进对照。
      for (final SourceScrapeIssue issue in report.warnings)
        if (!issue.message.startsWith('AniDB ED2K 文件识别')) '说明 ${_issue(issue)}',
      for (final SourceScrapeIssue issue in report.errors)
        '错误 ${_issue(issue)}',
    ];
  }

  Future<List<String>> _workLines(
    VideoMetadataWorkRow work,
    Map<int, String> collections,
  ) async {
    final List<String> ids = <String>[
      for (final VideoMetadataProviderIdentityRow id
          in await db.getVideoMetadataProviderIdentities(workId: work.id))
        '${id.provider}:${id.externalId}${id.isPrimary ? '*' : ''}',
    ]..sort();
    final String owner =
        work.bookUid ?? '合集「${collections[work.collectionId]}」';
    return <String>[
      '作品 $owner ${work.mediaType} ${work.title} ${work.year} '
          '${work.overview} [${ids.join(' ')}]',
      for (final VideoMetadataSeasonRow season
          in await db.getVideoMetadataSeasons(work.id))
        for (final VideoMetadataEpisodeRow episode
            in await db.getVideoMetadataEpisodes(season.id))
          '  S${season.seasonNumber}E${episode.episodeNumber} ${episode.title} '
              '← ${episode.bookUid} eid=${episode.anidbEpisodeId} '
              'epno=${episode.anidbEpisodeNumber} ${episode.anidbMatchRating}',
    ];
  }

  String _issue(SourceScrapeIssue issue) {
    final String? path = issue.path;
    return '${issue.workTitle}${path == null ? '' : ' <${p.basename(path)}>'}: '
        '${issue.message}';
  }
}

/// 固定资料的资料源：搜索返回同形态的全部作品，按 id 直取。
class _Provider
    implements VideoMetadataProvider, VideoMetadataEpisodeAliasProvider {
  _Provider(
    this.providerKind,
    this.works, {
    this.unlisted = const <String>{},
    this.episodesDown = const <String>{},
  });

  @override
  final VideoMetadataProviderKind providerKind;
  final List<VideoMetadataWork> works;

  /// 能按 id 直取、标题搜索里不出现的作品。
  final Set<String> unlisted;

  /// 作品拿得到、分集拉取失败的作品 id。
  final Set<String> episodesDown;
  late List<String> log;

  VideoMetadataWork? _find(VideoMetadataLookup lookup) => works
      .where(
        (VideoMetadataWork work) =>
            work.ids.first.value == lookup.externalId &&
            work.kind == lookup.mediaKind,
      )
      .firstOrNull;

  @override
  bool get isAvailable => true;

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async {
    log.add(
      '${providerKind.name}.search "${request.title}" '
      '${request.mediaKind.name} year=${request.year} '
      'season=${request.seasonNumber}',
    );
    return <VideoMetadataWork>[
      for (final VideoMetadataWork work in works)
        if (work.kind == request.mediaKind &&
            !unlisted.contains(work.ids.first.value))
          work,
    ];
  }

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) async {
    log.add(
      '${providerKind.name}.fetch ${lookup.mediaKind.name} '
      '${lookup.externalId}',
    );
    return _find(lookup);
  }

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(
    VideoMetadataLookup lookup,
  ) async {
    _checkEpisodes(lookup);
    return _find(lookup)?.seasons ?? const <VideoMetadataSeason>[];
  }

  void _checkEpisodes(VideoMetadataLookup lookup) {
    if (!episodesDown.contains(lookup.externalId)) return;
    throw const VideoMetadataNetworkException('episodes unavailable');
  }

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async {
    _checkEpisodes(lookup);
    return <VideoMetadataEpisode>[
      for (final VideoMetadataSeason season
          in _find(lookup)?.seasons ?? const <VideoMetadataSeason>[])
        if (season.seasonNumber == seasonNumber) ...season.episodes,
    ];
  }

  @override
  Future<Map<int, List<String>>> fetchEpisodeTitleAliases(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async {
    log.add('${providerKind.name}.aliases S$seasonNumber');
    return const <int, List<String>>{};
  }

  @override
  void close() {}
}

class _HashService extends AnidbHashIdentityService {
  _HashService(this.identities, this.malIds)
    : super(
        enabled: identities.isNotEmpty,
        config: const AnidbUdpConfig(
          username: 'user',
          password: 'test',
          apiKey: 'udp-key',
          clientName: 'testclient',
          clientVersion: 1,
        ),
      );

  /// 绝对路径 → 文件身份。
  final Map<String, AnidbFileIdentity> identities;
  final Set<int> malIds;

  @override
  bool get isConfigured => true;

  @override
  Future<AnidbHashIdentityResult> identifyFile(
    String path, {
    bool Function()? isCancelled,
    void Function(int, int)? onProgress,
  }) async {
    final AnidbFileIdentity? identity = identities[path];
    if (identity == null) {
      return const AnidbHashIdentityResult(
        status: AnidbHashIdentityStatus.notFound,
      );
    }
    return AnidbHashIdentityResult(
      status: AnidbHashIdentityStatus.matched,
      hash: AnidbEd2kHash(
        ed2k: '0123456789abcdef0123456789abcdef',
        size: 1,
        modifiedAt: DateTime(2026),
        changedAt: DateTime(2026),
      ),
      identity: identity,
      mapping: AnimeIdentityMappingResult(
        anidbId: identity.animeId,
        malIds: malIds,
      ),
    );
  }
}

/// 记下收到的提问，只给低置信度倾向。
class _DecliningAdvisor implements AiVideoIdentityAdvisor {
  _DecliningAdvisor(this.log);

  final List<String> log;

  @override
  String? get capabilityKey => 'provider|model';

  @override
  Future<AiVideoIdentityDecision> decide(AiVideoIdentityQuery query) async {
    log.add(
      'ai ${query.localTitles} season=${query.season} '
      'episodes=${query.episodeCount} year=${query.year} '
      'files=${query.sampleFileNames}',
    );
    for (final AiVideoIdentityCandidate candidate in query.candidates) {
      log.add(
        'ai 候选 ${candidate.key} ${candidate.titles} '
        '${candidate.mediaKind?.name}',
      );
    }
    return AiVideoIdentityDecision(
      key: query.candidates.last.key,
      confidence: 0.3,
      reason: 'unsure',
    );
  }

  @override
  Future<List<String>> suggestSearchTitles(AiVideoIdentityQuery query) async =>
      const <String>[];
}
