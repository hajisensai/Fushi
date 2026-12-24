// #5557：把协调器里的纯匹配决策与分集链接拆进 `video_scrape_identity_policy.dart` /
// `video_scrape_episode_linker.dart` 时的对照样本（特典 / 剧场版 / 多季 / 绝对集数 / 合集）。
//
// 每个样本从协调器的公开入口跑完整一轮刮削，把资料源请求序列、落库的作品 / 身份 / 分集绑定、
// 说明文案与挂起原因编码整份快照下来，和 `scrape_matching_contrast_expected.dart` 逐行比。
// 那份期望值取自拆分前的协调器（见该文件头），不是新模块的输出：改匹配规则时按规则改期望，
// 不要拿当前输出整份覆盖。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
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
            workTitle: 'Show',
            lookup: confirmed,
            cancellationToken: token,
            onProgress: (_) {},
          );
  }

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
  _Provider(this.providerKind, this.works, {this.unlisted = const <String>{}});

  @override
  final VideoMetadataProviderKind providerKind;
  final List<VideoMetadataWork> works;

  /// 能按 id 直取、标题搜索里不出现的作品。
  final Set<String> unlisted;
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
  ) async => _find(lookup)?.seasons ?? const <VideoMetadataSeason>[];

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async => <VideoMetadataEpisode>[
    for (final VideoMetadataSeason season
        in _find(lookup)?.seasons ?? const <VideoMetadataSeason>[])
      if (season.seasonNumber == seasonNumber) ...season.episodes,
  ];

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
