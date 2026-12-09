import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/zero_based_episode_alignment.dart';
import 'package:test/test.dart';

VideoBookRow _book(String uid, String path) => VideoBookRow(
  bookUid: uid,
  title: uid,
  videoPath: rootRegistry.toStored(path),
  lastPositionMs: 0,
  currentEpisode: 0,
);

VideoMetadataWork _tvWork({
  required List<VideoMetadataSeason> seasons,
  VideoMetadataMediaKind kind = VideoMetadataMediaKind.tv,
}) => VideoMetadataWork(
  provider: VideoMetadataProviderKind.tmdb,
  kind: kind,
  title: 'Kiss×sis OAD',
  ids: const <VideoMetadataId>[VideoMetadataId(type: 'tmdb', value: '253007')],
  seasons: seasons,
);

List<VideoMetadataEpisode> _numberedEpisodes(
  int seasonNumber,
  int count, {
  required String Function(int episodeNumber) titleFor,
}) => <VideoMetadataEpisode>[
  for (int i = 1; i <= count; i++)
    VideoMetadataEpisode(
      seasonNumber: seasonNumber,
      episodeNumber: i,
      title: titleFor(i),
    ),
];

void main() {
  setUp(() => rootRegistry.registerRoots(StorageRootTable.none));

  group('extractLeadingEpisodeNumber', () {
    test('提取各类显式集号前缀与全角数字/汉字零', () {
      expect(extractLeadingEpisodeNumber('第0話ゼロから始めよう'), 0);
      expect(extractLeadingEpisodeNumber('第00話 序'), 0);
      expect(extractLeadingEpisodeNumber('第０話 序'), 0);
      expect(extractLeadingEpisodeNumber('第零話 序章'), 0);
      expect(extractLeadingEpisodeNumber('第〇話 はじまり'), 0);
      expect(extractLeadingEpisodeNumber('第10話あるやなしやは、十人十色'), 10);
      expect(extractLeadingEpisodeNumber('0話 プロローグ'), 0);
      expect(extractLeadingEpisodeNumber('Episode 0'), 0);
      expect(extractLeadingEpisodeNumber('Ep. 00: Beginning'), 0);
      expect(extractLeadingEpisodeNumber('#0 Zero'), 0);
      expect(extractLeadingEpisodeNumber('＃０ ゼロ'), 0);
    });

    test('拒绝裸数字、期数和数字前缀单词等误判场景', () {
      expect(extractLeadingEpisodeNumber('007: Casino Royale'), isNull);
      expect(extractLeadingEpisodeNumber('100日後に死ぬワニ'), isNull);
      expect(extractLeadingEpisodeNumber('Episode 0a'), isNull);
      expect(extractLeadingEpisodeNumber('#0x10'), isNull);
      expect(extractLeadingEpisodeNumber('第1期'), isNull);
      expect(extractLeadingEpisodeNumber('Wonderful Days'), isNull);
      expect(extractLeadingEpisodeNumber('   '), isNull);
    });
  });

  group('resolveZeroBasedEpisodeOverrides', () {
    test('规则 1：Kiss×sis OAD 全 12 集（[00]..[11] -> 1..12）', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 12; i++)
          _book(
            'oad-$i',
            '/anime/kiss/[VCB-Studio] kiss×sis OAD [${i.toString().padLeft(2, '0')}].mkv',
          ),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'シーズン1',
            episodeCount: 12,
            episodes: _numberedEpisodes(
              1,
              12,
              titleFor: (int e) => '第${e - 1}話タイトル',
            ),
          ),
        ],
      );

      final Map<String, (int, int)> overrides =
          resolveZeroBasedEpisodeOverrides(members: members, metadata: work);

      expect(overrides, <String, (int, int)>{
        for (int i = 0; i < 12; i++) 'oad-$i': (1, i + 1),
      });
    });

    test('规则 1：部分下载（[00]..[05]）在标题证实 0-based 时也对齐 1..6', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 6; i++)
          _book('oad-$i', '/anime/kiss/kiss×sis OAD [0$i].mkv'),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 12,
            episodes: _numberedEpisodes(
              1,
              12,
              titleFor: (int e) => '第${e - 1}話タイトル',
            ),
          ),
        ],
      );

      final Map<String, (int, int)> overrides =
          resolveZeroBasedEpisodeOverrides(members: members, metadata: work);

      expect(overrides, <String, (int, int)>{
        for (int i = 0; i < 6; i++) 'oad-$i': (1, i + 1),
      });
    });

    test('规则 1：E01 为无编号 Prologue、E02/E03 分别为第1話/第2話时仍证实 0-based', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 3; i++)
          _book('ep-$i', '/anime/show/Show - 0$i.mkv'),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 3,
            episodes: <VideoMetadataEpisode>[
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 1,
                title: 'Prologue',
              ),
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 2,
                title: '第1話 はじまり',
              ),
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 3,
                title: '第2話 つづき',
              ),
            ],
          ),
        ],
      );

      final Map<String, (int, int)> overrides =
          resolveZeroBasedEpisodeOverrides(members: members, metadata: work);

      expect(overrides, <String, (int, int)>{
        'ep-0': (1, 1),
        'ep-1': (1, 2),
        'ep-2': (1, 3),
      });
    });

    test('规则 1：Season 0 特典季（S00E00..S00E11）在标题证实 0-based 时对齐 1..12', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 12; i++)
          _book(
            'sp-$i',
            '/anime/kiss/Specials/kiss×sis - S00E${i.toString().padLeft(2, '0')}.mkv',
          ),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 0,
            title: '特別編',
            episodeCount: 13,
            episodes: <VideoMetadataEpisode>[
              ..._numberedEpisodes(
                0,
                12,
                titleFor: (int e) => '第${e - 1}話 タイトル',
              ),
              VideoMetadataEpisode(
                seasonNumber: 0,
                episodeNumber: 13,
                title: '苦しいときは神頼み(On Air Ver.)',
              ),
            ],
          ),
        ],
      );

      final Map<String, (int, int)> overrides =
          resolveZeroBasedEpisodeOverrides(members: members, metadata: work);

      expect(overrides, <String, (int, int)>{
        for (int i = 0; i < 12; i++) 'sp-$i': (0, i + 1),
      });
    });

    test('规则 2：无编号标题（如 MAL/英文 TMDB）在无特典季且严格 0..N-1 <-> 1..N 双射时对齐', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 12; i++)
          _book(
            'ep-$i',
            '/anime/oad/Show [${i.toString().padLeft(2, '0')}].mkv',
          ),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 12,
            episodes: _numberedEpisodes(
              1,
              12,
              titleFor: (int e) => 'Episode Title $e',
            ),
          ),
        ],
      );

      final Map<String, (int, int)> overrides =
          resolveZeroBasedEpisodeOverrides(members: members, metadata: work);

      expect(overrides, <String, (int, int)>{
        for (int i = 0; i < 12; i++) 'ep-$i': (1, i + 1),
      });
    });

    test('安全拒绝：普通 1-based（01..12）不偏移', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 1; i <= 12; i++)
          _book(
            'ep-$i',
            '/anime/show/Show [${i.toString().padLeft(2, '0')}].mkv',
          ),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 12,
            episodes: _numberedEpisodes(1, 12, titleFor: (int e) => '第$e話'),
          ),
        ],
      );

      expect(
        resolveZeroBasedEpisodeOverrides(members: members, metadata: work),
        isEmpty,
      );
    });

    test('安全拒绝：12 集正片 + 00 序章完整包（13 文件 vs 12 集）绝不越界偏移', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i <= 12; i++)
          _book(
            'ep-$i',
            '/anime/witch/Witch [${i.toString().padLeft(2, '0')}].mkv',
          ),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 12,
            episodes: _numberedEpisodes(
              1,
              12,
              titleFor: (int e) => 'Story Title $e',
            ),
          ),
        ],
      );

      expect(
        resolveZeroBasedEpisodeOverrides(members: members, metadata: work),
        isEmpty,
      );
    });

    test('安全拒绝：带 Season 0 序章且标题无编号的剧集缺最后一集（00..11 vs S1 1..12 + S0）不偏移', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 12; i++)
          _book(
            'ep-$i',
            '/anime/witch/Witch [${i.toString().padLeft(2, '0')}].mkv',
          ),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 0,
            title: 'Specials',
            episodeCount: 1,
            episodes: <VideoMetadataEpisode>[
              VideoMetadataEpisode(
                seasonNumber: 0,
                episodeNumber: 1,
                title: 'PROLOGUE',
              ),
            ],
          ),
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 12,
            episodes: _numberedEpisodes(
              1,
              12,
              titleFor: (int e) => 'Story Title $e',
            ),
          ),
        ],
      );

      expect(
        resolveZeroBasedEpisodeOverrides(members: members, metadata: work),
        isEmpty,
      );
    });

    test('安全拒绝：资料源标题明确 1-based（E01=第1話）不偏移', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 6; i++)
          _book('ep-$i', '/anime/show/Show [0$i].mkv'),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 12,
            episodes: _numberedEpisodes(1, 12, titleFor: (int e) => '第$e話'),
          ),
        ],
      );

      expect(
        resolveZeroBasedEpisodeOverrides(members: members, metadata: work),
        isEmpty,
      );
    });

    test('安全拒绝：资料源本身已含 episodeNumber == 0 不偏移', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 3; i++)
          _book('ep-$i', '/anime/show/Show [0$i].mkv'),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 3,
            episodes: <VideoMetadataEpisode>[
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 0,
                title: '第0話',
              ),
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 1,
                title: '第1話',
              ),
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: 2,
                title: '第2話',
              ),
            ],
          ),
        ],
      );

      expect(
        resolveZeroBasedEpisodeOverrides(members: members, metadata: work),
        isEmpty,
      );
    });

    test('锁定成员与 UserVerified 槽位保护：不二次偏移且不撞槽', () {
      final List<VideoBookRow> members = <VideoBookRow>[
        for (int i = 0; i < 12; i++)
          _book(
            'ep-$i',
            '/anime/oad/Show [${i.toString().padLeft(2, '0')}].mkv',
          ),
      ];
      final VideoMetadataWork work = _tvWork(
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: 12,
            episodes: _numberedEpisodes(
              1,
              12,
              titleFor: (int e) => 'Episode Title $e',
            ),
          ),
        ],
      );

      // 场景 1：UserVerified 把 [00] 钉在 (0, 1)，S1 只剩 [01]..[11]，不再含 0 → 不偏移。
      expect(
        resolveZeroBasedEpisodeOverrides(
          members: members,
          metadata: work,
          existingOverrides: const <String, (int, int)>{'ep-0': (0, 1)},
          lockedMembers: const <String>{'ep-0'},
          reservedKeys: const <(int, int)>{(0, 1)},
        ),
        isEmpty,
      );

      // 场景 2：UserVerified 把 [05] 钉在 (1, 6)，其余未锁 [00]..[04],[06]..[11] 无冲突对齐。
      final Map<String, (int, int)> partial = resolveZeroBasedEpisodeOverrides(
        members: members,
        metadata: work,
        existingOverrides: const <String, (int, int)>{'ep-5': (1, 6)},
        lockedMembers: const <String>{'ep-5'},
        reservedKeys: const <(int, int)>{(1, 6)},
      );
      expect(partial.containsKey('ep-5'), isFalse);
      expect(partial['ep-0'], (1, 1));
      expect(partial['ep-4'], (1, 5));
      expect(partial['ep-6'], (1, 7));
      expect(partial['ep-11'], (1, 12));

      // 场景 3：识别词已经把全员偏移成 1..12 并锁定，不再二次偏移。
      expect(
        resolveZeroBasedEpisodeOverrides(
          members: members,
          metadata: work,
          existingOverrides: <String, (int, int)>{
            for (int i = 0; i < 12; i++) 'ep-$i': (1, i + 1),
          },
          lockedMembers: <String>{for (int i = 0; i < 12; i++) 'ep-$i'},
          reservedKeys: <(int, int)>{for (int i = 0; i < 12; i++) (1, i + 1)},
        ),
        isEmpty,
      );
    });

    test('电影或仅有单个 [00] 且标题无编号时不偏移', () {
      final VideoBookRow single = _book('ep-0', '/anime/show/Show [00].mkv');
      expect(
        resolveZeroBasedEpisodeOverrides(
          members: <VideoBookRow>[single],
          metadata: _tvWork(
            kind: VideoMetadataMediaKind.movie,
            seasons: const <VideoMetadataSeason>[],
          ),
        ),
        isEmpty,
      );
      expect(
        resolveZeroBasedEpisodeOverrides(
          members: <VideoBookRow>[single],
          metadata: _tvWork(
            seasons: <VideoMetadataSeason>[
              VideoMetadataSeason(
                seasonNumber: 1,
                title: 'Season 1',
                episodeCount: 1,
                episodes: <VideoMetadataEpisode>[
                  VideoMetadataEpisode(
                    seasonNumber: 1,
                    episodeNumber: 1,
                    title: 'Prologue',
                  ),
                ],
              ),
            ],
          ),
        ),
        isEmpty,
      );
    });
  });
}
