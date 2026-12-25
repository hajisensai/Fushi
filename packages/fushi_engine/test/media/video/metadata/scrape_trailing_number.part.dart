part of 'scrape_matching_contrast_test.dart';

/// BUG-6452：文件名里作品名末尾的裸数字只是季号线索，要跟资料核对。
void _trailingNumber(_Harness Function() harness) {
  group('trailing：文件名末尾的裸数字', () {
    List<VideoMetadataSeason> seasons(int count, {int episodes = 3}) =>
        <VideoMetadataSeason>[
          for (int s = 1; s <= count; s++)
            _season(s, <_Ep>[
              for (int e = 1; e <= episodes; e++) (s * 100 + e, 'T$s-$e', null),
            ]),
        ];
    _FileSpec file(String name) => _FileSpec('$name.mkv', title: name);

    /// [names] 放在一个说明不了作品的目录里，按 [title] 这部作品刮一轮。
    Future<SourceLibraryRow> scrape(
      List<String> names, {
      required String title,
      required int seasonCount,
      VideoMetadataProviderKind primary = _tmdb,
      String folder = 'Downloads',
      String playlist = 'Collection',
      SourceLibraryRow? source,
    }) async {
      final _Harness h = harness();
      final SourceLibraryRow row =
          source ??
          await h.library(
            <_FileSpec>[for (final String name in names) file(name)],
            playlist: playlist,
            folder: folder,
          );
      await h.scrape(
        row,
        primary: primary,
        confirmed: _lookup(primary, '7', _tv),
        // 只有一个成员的合集以文件的标题为作品标题。
        title: names.length == 1 ? names.single : playlist,
        providers: <_Provider>[
          _Provider(primary, <VideoMetadataWork>[
            _work(primary, '7', title: title, seasons: seasons(seasonCount)),
          ]),
        ],
      );
      return row;
    }

    // 数字是作品名的一部分。
    for (final (String name, String title, int count)
        in <(String, String, int)>[
          ('[Sub] Babylon 5 - 01', 'Babylon 5', 5),
          ('[Sub] Babylon 5 - 01 [1080p]', 'Babylon 5', 1),
          ('[Sub] Babylon 5 - 01 (1994)', 'Babylon 5', 5),
          ('[Sub] Babylon 5 (1994) - 01', 'Babylon 5', 5),
          ('[Sub] Mob Psycho 100 - 01', 'Mob Psycho 100', 3),
          ('[Sub] 86 EIGHTY-SIX - 01', '86 EIGHTY-SIX', 2),
          ('[Sub] Area 88 - 01', 'Area 88', 2),
        ]) {
      test('$name（作品 $title，$count 季）→ 第 1 季', () async {
        await scrape(<String>[name], title: title, seasonCount: count);
        expect(await harness().boundKeys(), <String>['S1E1 ← book-0']);
        expect(harness().notes.where((String n) => n.contains('写着第')), isEmpty);
      });
    }

    test('整个作品名就是数字：[Sub] 86 - 01 → 第 1 季', () async {
      await scrape(<String>['[Sub] 86 - 01'], title: '86', seasonCount: 2);
      expect(await harness().boundKeys(), <String>['S1E1 ← book-0']);
    });

    test('正名是别的语言、别名里 Show 与 Show 2 都有：第 2 季不会被判成第 1 季', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(
        <_FileSpec>[
          for (final String name in <String>['Show', 'Show 2'])
            for (int e = 1; e <= 3; e++) file('[Sub] $name - 0$e'),
        ],
        playlist: 'Collection',
        folder: 'Downloads',
      );
      await h.scrape(
        source,
        primary: _tmdb,
        confirmed: _lookup(_tmdb, '7', _tv),
        title: 'Collection',
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(
              _tmdb,
              '7',
              title: '某部作品',
              seasons: seasons(2),
            ).copyWith(aliases: <String>['Show', 'Show 2']),
          ]),
        ],
      );
      expect(await h.boundKeys(), <String>[
        for (int e = 1; e <= 3; e++) 'S1E$e ← book-${e - 1}',
        for (int e = 1; e <= 3; e++) 'S2E$e ← book-${e + 2}',
      ]);
    });

    // 数字是季号。
    for (final String name in <String>[
      '[Sub] Show 2 - 01',
      '[Sub] Show II - 01',
      '[Sub] Show 2nd Season - 01',
      '[Sub] Show S2 - 01',
      '[Sub] Show 第2季 - 01',
    ]) {
      test('$name（作品 Show，3 季）→ 第 2 季', () async {
        await scrape(<String>[name], title: 'Show', seasonCount: 3);
        expect(await harness().boundKeys(), <String>['S2E1 ← book-0']);
        expect(harness().notes.where((String n) => n.contains('写着第')), isEmpty);
      });
    }

    for (final VideoMetadataProviderKind primary in <VideoMetadataProviderKind>[
      _mal,
      _anidb,
    ]) {
      test('${primary.name} 条目本来就叫「Show 2」→ 卡片是第 1 季', () async {
        await scrape(
          <String>['[Sub] Show 2 - 01', '[Sub] Show 2 - 02'],
          title: 'Show 2',
          seasonCount: 1,
          primary: primary,
        );
        expect(await harness().boundKeys(), <String>[
          'S1E1 ← book-0',
          'S1E2 ← book-1',
        ]);
      });
    }

    test('不靠确认过的条目，自己搜也认得出「Babylon 5」', () async {
      final _Harness h = harness();
      await h.scrape(
        await h.library(<_FileSpec>[
          file('[Sub] Babylon 5 - 01'),
        ], folder: 'Downloads'),
        primary: _tmdb,
        providers: <_Provider>[
          _Provider(_tmdb, <VideoMetadataWork>[
            _work(_tmdb, '6', title: 'Babylon', seasons: seasons(1)),
            _work(_tmdb, '7', title: 'Babylon 5', seasons: seasons(5)),
          ]),
        ],
      );
      expect(await h.boundKeys(), <String>['S1E1 ← book-0']);
      expect(await h.episodeIds('tmdb'), hasLength(15));
    });

    test('同一合集里 Show 与 Show 2 各归各季', () async {
      await scrape(
        <String>['[Sub] Show - 01', '[Sub] Show 2 - 01'],
        title: 'Show',
        seasonCount: 2,
      );
      expect(await harness().boundKeys(), <String>[
        'S1E1 ← book-0',
        'S2E1 ← book-1',
      ]);
    });

    // 目录上的季号与文件名末尾的数字同时在。
    for (final (String folder, String name, String title, String bound)
        in <(String, String, String, String)>[
          ('Babylon 5', '[Sub] Babylon 5 - 01', 'Babylon 5', 'S1E1'),
          ('Babylon 5/Season 2', '[Sub] Babylon 5 - 01', 'Babylon 5', 'S2E1'),
          ('Babylon 5 Season 2', '[Sub] Babylon 5 - 01', 'Babylon 5', 'S2E1'),
          ('Show/Season 2', '[Sub] Show 2 - 01', 'Show', 'S2E1'),
          ('Show 2', '[Sub] Show 2 - 01', 'Show', 'S2E1'),
          ('2024年第3季', '[Sub] Show 2 - 01', 'Show', 'S2E1'),
          ('Best Season 3', '[Sub] Show 2 - 01', 'Show', 'S2E1'),
          ('Best Season 3', '[Sub] Babylon 5 - 01', 'Babylon 5', 'S1E1'),
        ]) {
      test('$folder/$name（作品 $title）→ $bound', () async {
        await scrape(
          <String>[name],
          title: title,
          seasonCount: 5,
          folder: folder,
        );
        expect(await harness().boundKeys(), <String>['$bound ← book-0']);
      });
    }

    test('资料里没有那个名字：不当确定的季号，留一条说明', () async {
      await scrape(<String>['[Sub] SH 2 - 01'], title: '剧名', seasonCount: 3);
      expect(await harness().boundKeys(), <String>['S1E1 ← book-0']);
      expect(
        harness().notes.where((String n) => n.startsWith('文件名「SH 2」写着第 2 季')),
        hasLength(1),
      );
    });

    test('上一版绑在第 2 季的「Show 2」重刮：换到第 1 季，进度与指定的集都在', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(
        <_FileSpec>[for (int e = 1; e <= 3; e++) file('[Sub] Show 2 - 0$e')],
        playlist: 'Collection',
        folder: 'Downloads',
      );
      await h.storeWith(
        source,
        _work(
          _mal,
          '7',
          title: 'Show 2',
          seasons: <VideoMetadataSeason>[
            _season(2, <_Ep>[
              for (int e = 1; e <= 3; e++) (100 + e, 'T1-$e', null),
            ]),
          ],
        ),
        const <String, (int, int)>{
          'book-0': (2, 1),
          'book-1': (2, 2),
          'book-2': (2, 3),
        },
      );
      await h.db.customStatement(
        "UPDATE video_progress SET position_ms = 90000 "
        "WHERE video_uid = 'book-0'",
      );
      await scrape(
        const <String>[],
        title: 'Show 2',
        seasonCount: 1,
        primary: _mal,
        source: source,
      );
      expect(await h.boundKeys(), <String>[
        'S1E1 ← book-0',
        'S1E2 ← book-1',
        'S1E3 ← book-2',
      ]);
      expect(await h.episodeIds('mal'), <String>['101', '102', '103']);
      final VideoBookRow book = (await h.db.getVideoBookByBookUid('book-0'))!;
      expect(book.lastPositionMs, 90000);
      expect(
        await loadCollectionGroupKeysForVideos(h.db, <VideoBookRow>[book]),
        <String, String>{'book-0': 's1'},
        reason: '分栏跟着刮削结果',
      );
    });

    test('用户指定在第 2 季的集：重刮后仍在用户指定的那一集', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(
        <_FileSpec>[for (int e = 1; e <= 3; e++) file('[Sub] Show 2 - 0$e')],
        playlist: 'Collection',
        folder: 'Downloads',
      );
      await h.db.setVideoEpisodeBindingOverride(
        'book-0',
        seasonNumber: 2,
        episodeNumber: 3,
      );
      for (int round = 0; round < 2; round++) {
        await scrape(
          const <String>[],
          title: 'Show 2',
          seasonCount: 3,
          source: source,
        );
        expect(await h.boundKeys(), <String>[
          'S1E2 ← book-1',
          'S1E3 ← book-2',
          'S2E3 ← book-0',
        ]);
      }
    });
  });
}
