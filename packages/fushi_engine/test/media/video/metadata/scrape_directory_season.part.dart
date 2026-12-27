part of 'scrape_matching_contrast_test.dart';

void _directorySeasonTests(_Harness Function() harness) {
  group('目录指定季号', () {
    test('覆盖旧绑定和明写的季号，新增文件继承，逐文件指定始终优先', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Show S01E01.mkv'),
        _FileSpec('Show S01E02.mkv'),
      ], playlist: 'Show');
      final StoredPath folder = rootRegistry.toStored(
        p.join(source.rootPath, 'Show'),
      );
      await _eventScrape(h, _tmdb)(source);
      expect(await h.placed(), <String, String>{
        'book-0': 'S1E1',
        'book-1': 'S1E2',
      });
      await h.pin('book-1', (3, 2));
      expect(
        await assignDirectorySeason(h.db, directory: folder, seasonNumber: 2),
        <String>['book-0'],
      );
      await h.addFile(source, 'new', 'Show/Show S01E03.mkv');
      expect(
        await loadCollectionGroupKeysForVideos(
          h.db,
          await h.db.allVideoBooks(),
        ),
        <String, String>{'book-0': 's2', 'book-1': 's3', 'new': 's2'},
      );
      for (int i = 0; i < 2; i++) {
        await _eventScrape(h, _tmdb)(source);
        expect(await h.placed(), <String, String>{
          'book-0': 'S2E1',
          'book-1': 'S3E2',
          'new': 'S2E3',
        });
      }
      expect(
        await assignDirectorySeason(
          h.db,
          directory: folder,
          seasonNumber: null,
        ),
        unorderedEquals(<String>['book-0', 'new']),
      );
      await _eventScrape(h, _tmdb)(source);
      expect(await h.placed(), <String, String>{
        'book-0': 'S1E1',
        'book-1': 'S3E2',
        'new': 'S1E3',
      });
    });

    test('只匹配完整路径分量，最近的指定优先，取消子目录后继承父目录', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Vol/Disc/Show - 01.mkv'),
        _FileSpec('Vol2/Show - 02.mkv'),
      ], playlist: 'Show');
      final String folder = p.join(source.rootPath, 'Show', 'Vol');
      final StoredPath parent = rootRegistry.toStored(folder);
      final StoredPath child = rootRegistry.toStored(p.join(folder, 'Disc'));
      final List<VideoBookRow> videos = await h.db.allVideoBooks();
      await assignDirectorySeason(h.db, directory: child, seasonNumber: 0);
      expect(
        await assignDirectorySeason(h.db, directory: parent, seasonNumber: 2),
        isEmpty,
      );
      expect(await assignedDirectorySeasonsOf(h.db, videos), <String, int>{
        'book-0': 0,
      });
      await _eventScrape(h, _tmdb)(source);
      expect(await h.placed(), <String, String>{
        'book-0': 'S0E1',
        'book-1': 'S1E2',
      });
      expect(
        await assignDirectorySeason(h.db, directory: child, seasonNumber: null),
        <String>['book-0'],
      );
      expect(await assignedDirectorySeasonsOf(h.db, videos), <String, int>{
        'book-0': 2,
      });
    });

    test('离线重建占位卡片时保留逐文件指定的落点', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Show S01E01.mkv'),
        _FileSpec('Show S01E02.mkv'),
      ], playlist: 'Show');
      final VideoSourceMetadataIndexer indexer = VideoSourceMetadataIndexer(
        h.db,
      );
      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        h.db,
      ).plan(source);
      await indexer.rebuildUnidentified(
        source,
        works,
        changedBooks: const <String>{},
      );
      await h.pin('book-1', (1, 2));
      await assignDirectorySeason(
        h.db,
        directory: rootRegistry.toStored(p.join(source.rootPath, 'Show')),
        seasonNumber: 2,
      );
      await indexer.rebuildUnidentified(
        source,
        works,
        changedBooks: const <String>{'book-0'},
      );
      expect(await h.placed(), <String, String>{
        'book-0': 'S2E1',
        'book-1': 'S1E2',
      });
      expect(await h.pinRow('book-1'), (1, 2));
    });

    test('主身份是停用的资料源：只重排改了季号的文件，资料、逐文件指定、别的文件不动', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Arc/Show - 01.mkv'),
        _FileSpec('Arc/Show - 02.mkv'),
        _FileSpec('Arc/Show - 03.mkv'),
        _FileSpec('Show - 13.mkv'),
      ], playlist: 'Show');
      await h.storeWith(
        source,
        _work(
          VideoMetadataProviderKind.anilist,
          '9',
          seasons: <VideoMetadataSeason>[
            _season(1, <_Ep>[
              (1, 'Departure', null),
              (2, 'Crossroads', null),
              (3, 'Reunion', null),
            ]),
            _season(2, <_Ep>[(1, 'Return', null)]),
          ],
        ),
        const <String, (int, int)>{
          'book-0': (1, 1),
          'book-1': (1, 2),
          'book-2': (1, 3),
          // 绝对集号，当初按资料换算过：文件名看不出来。
          'book-3': (2, 1),
        },
      );
      await h.pin('book-1', (1, 2));
      final VideoMetadataWorkRow before =
          (await h.db.select(h.db.videoMetadataWorks).get()).single;
      final List<String> changed = await assignDirectorySeason(
        h.db,
        directory: rootRegistry.toStored(
          p.join(source.rootPath, 'Show', 'Arc'),
        ),
        seasonNumber: 3,
      );
      expect(changed, unorderedEquals(<String>['book-0', 'book-2']));
      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        h.db,
      ).plan(source);
      final VideoSourceMetadataIndexer indexer = VideoSourceMetadataIndexer(
        h.db,
      );
      await indexer.rebuildUnidentified(
        source,
        works,
        changedBooks: changed.toSet(),
      );
      // 资料里没有第 3 季：旧绑定解开，不回落到第 1 季。
      expect(await h.placed(), <String, String>{
        'book-1': 'S1E2',
        'book-3': 'S2E1',
      });
      expect(await h.pinRow('book-1'), (1, 2));
      expect(
        (await h.db.select(h.db.videoMetadataWorks).get()).single,
        before,
        reason: '作品资料一个字不动',
      );
      // 撤掉指定：回到文件名说的那一集。
      final List<String> restored = await assignDirectorySeason(
        h.db,
        directory: rootRegistry.toStored(
          p.join(source.rootPath, 'Show', 'Arc'),
        ),
        seasonNumber: null,
      );
      expect(restored, unorderedEquals(<String>['book-0', 'book-2']));
      await indexer.rebuildUnidentified(
        source,
        works,
        changedBooks: restored.toSet(),
      );
      expect(await h.placed(), <String, String>{
        'book-0': 'S1E1',
        'book-1': 'S1E2',
        'book-2': 'S1E3',
        'book-3': 'S2E1',
      });
    });

    test('互联：合集与单条视频的目标标识都含目录指定，撤掉后回到原值', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Arc/Show - 01.mkv'),
        _FileSpec('Other/Show - 02.mkv'),
      ], playlist: 'Show');
      const VideoMetadataWorkKey collection = VideoMetadataWorkKey.collection(
        name: 'Show',
        collectionType: 'playlist',
      );
      const VideoMetadataWorkKey inside = VideoMetadataWorkKey.book('book-0');
      const VideoMetadataWorkKey outside = VideoMetadataWorkKey.book('book-1');
      Future<Map<VideoMetadataWorkKey, int>> targets() =>
          localVideoMetadataTargets(h.db, const <VideoMetadataWorkKey>[
            collection,
            inside,
            outside,
          ]);
      final StoredPath arc = rootRegistry.toStored(
        p.join(source.rootPath, 'Show', 'Arc'),
      );

      final Map<VideoMetadataWorkKey, int> before = await targets();
      expect(before.keys, <VideoMetadataWorkKey>{collection, inside, outside});
      await assignDirectorySeason(h.db, directory: arc, seasonNumber: 2);
      final Map<VideoMetadataWorkKey, int> second = await targets();
      expect(second[collection], isNot(before[collection]));
      expect(second[inside], isNot(before[inside]));
      expect(second[outside], before[outside]);
      await assignDirectorySeason(h.db, directory: arc, seasonNumber: 3);
      final Map<VideoMetadataWorkKey, int> third = await targets();
      expect(third[collection], isNot(second[collection]));
      expect(third[inside], isNot(second[inside]));
      await assignDirectorySeason(h.db, directory: arc, seasonNumber: null);
      expect(await targets(), before);
    });

    test('资料缺指定的季时不回落到原来的季', () async {
      final _Harness h = harness();
      final SourceLibraryRow source = await h.library(const <_FileSpec>[
        _FileSpec('Show S01E01.mkv'),
      ], playlist: 'Show');
      await _eventScrape(h, _tmdb)(source);
      expect(await h.placed(), <String, String>{'book-0': 'S1E1'});
      await assignDirectorySeason(
        h.db,
        directory: rootRegistry.toStored(p.join(source.rootPath, 'Show')),
        seasonNumber: 9,
      );
      await _eventScrape(h, _tmdb)(source);
      expect(await h.placed(), isEmpty);
    });
  });
}
