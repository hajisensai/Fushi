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
      await indexer.rebuildUnidentified(source, works);
      await h.pin('book-1', (1, 2));
      await assignDirectorySeason(
        h.db,
        directory: rootRegistry.toStored(p.join(source.rootPath, 'Show')),
        seasonNumber: 2,
      );
      await indexer.rebuildUnidentified(source, works);
      expect(await h.placed(), <String, String>{
        'book-0': 'S2E1',
        'book-1': 'S1E2',
      });
      expect(await h.pinRow('book-1'), (1, 2));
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
