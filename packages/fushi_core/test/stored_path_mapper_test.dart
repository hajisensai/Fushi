import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

void main() {
  group('StoredPathMapper.classify', () {
    final StoredPathMapper posix = StoredPathMapper(
      roots: StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: '/home/u/Fushi/data',
        StorageRootId.support: '/home/u/.local/share/fushi',
      }),
      sources: <int, String>{
        7: '/home/u/Fushi/data/anime',
        3: '/mnt/media/anime',
      },
    );

    test('受管根下的路径 → fushi-root，rel 用 / 分隔', () {
      expect(
        posix.classify('/home/u/Fushi/data/video_covers/a.jpg').encode(),
        'fushi-root://documents/video_covers/a.jpg',
      );
      expect(
        posix.classify('/home/u/Fushi/data').encode(),
        'fushi-root://documents/',
      );
    });

    test('最长前缀：嵌在受管根里的来源根优先', () {
      expect(
        posix.classify('/home/u/Fushi/data/anime/ep1.mkv'),
        StoredPath.inSource(7, 'ep1.mkv'),
      );
      expect(
        posix.classify('/mnt/media/anime/s1/ep1.mkv'),
        StoredPath.inSource(3, 's1/ep1.mkv'),
      );
    });

    test('边界：同前缀的兄弟目录不算在根下', () {
      expect(
        posix.classify('/home/u/Fushi/data_extra/x'),
        StoredPath.external('/home/u/Fushi/data_extra/x'),
      );
    });

    test('规范化 . 与 ..', () {
      expect(
        posix.classify('/home/u/Fushi/data/a/../b/./c.txt'),
        StoredPath.inRoot(StorageRootId.documents, 'b/c.txt'),
      );
    });

    test('URI 原样、fushi- 形态重入、外部路径无损', () {
      expect(
        posix.classify('content://media/external/1'),
        StoredPath.uri('content://media/external/1'),
      );
      expect(
        posix.classify('https://x.test/a.jpg'),
        StoredPath.uri('https://x.test/a.jpg'),
      );
      expect(
        posix.classify('fushi-root://documents/a'),
        StoredPath.inRoot(StorageRootId.documents, 'a'),
      );
      expect(posix.classify('/opt/x.mkv'), StoredPath.external('/opt/x.mkv'));
      expect(
        posix.classify('relative.txt'),
        StoredPath.external('relative.txt'),
      );
    });

    test('rel 表达不了（POSIX 文件名里有反斜杠）→ 外部路径', () {
      expect(
        posix.classify(r'/home/u/Fushi/data/a\b.txt'),
        StoredPath.external(r'/home/u/Fushi/data/a\b.txt'),
      );
    });

    test('Windows：大小写不敏感、反斜杠、盘符根', () {
      final StoredPathMapper win = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: r'C:\Users\U\Documents\Fushi',
        }),
        sources: <int, String>{2: r'E:\'},
      );
      expect(
        win.classify(r'c:\users\u\documents\fushi\Video_Covers\A.jpg'),
        StoredPath.inRoot(StorageRootId.documents, 'Video_Covers/A.jpg'),
      );
      expect(
        win.classify(r'E:\Anime\x.mkv'),
        StoredPath.inSource(2, 'Anime/x.mkv'),
      );
      expect(
        win.classify(r'D:\Games\a.exe'),
        StoredPath.external(r'D:\Games\a.exe'),
      );
    });

    test('iOS：换了容器 UUID 的旧路径按当前容器认根；/private 前缀等价', () {
      const String now =
          '/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555';
      const String old =
          '/private/var/mobile/Containers/Data/Application/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE';
      final StoredPathMapper ios = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents:
              '$now/Library/Application Support/Fushi/docs',
          StorageRootId.support: '$now/Library/Application Support',
          StorageRootId.appCache: '$now/Library/Caches',
          StorageRootId.temp: '$now/tmp',
        }),
        legacyHints: const LegacyRootHints(matchIosContainers: true),
      );
      expect(
        ios.classify('$old/Library/Application Support/Fushi/docs/b/x.epub'),
        StoredPath.inRoot(StorageRootId.documents, 'b/x.epub'),
      );
      expect(
        ios.classify('$old/tmp/picked.mp4'),
        StoredPath.inRoot(StorageRootId.temp, 'picked.mp4'),
      );
      expect(
        ios.classify('/private$now/Library/Caches/c.png'),
        StoredPath.inRoot(StorageRootId.appCache, 'c.png'),
      );
    });

    test('iOS：当前容器只从宿主根认，落在旧容器里、比宿主根长的旧根别名不算', () {
      const String now =
          '/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555';
      const String old =
          '/var/mobile/Containers/Data/Application/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE';
      final StoredPathMapper ios = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: '$now/Documents',
          StorageRootId.temp: '$now/tmp',
        }),
        legacyHints: const LegacyRootHints(
          matchIosContainers: true,
          aliases: <LegacyRootAlias>[
            LegacyRootAlias(
              StorageRootId.documents,
              '$old/Library/Application Support/Fushi/relocated/docs',
            ),
          ],
        ),
      );
      // 换容器 UUID 的旧值按宿主根所在的**当前**容器认根，不被旧容器里的别名带偏。
      expect(
        ios.classify('$old/tmp/picked.mp4'),
        StoredPath.inRoot(StorageRootId.temp, 'picked.mp4'),
      );
      expect(
        ios.classify('$old/Documents/b/x.epub'),
        StoredPath.inRoot(StorageRootId.documents, 'b/x.epub'),
      );
    });

    test('iOS 提示关着时旧容器路径落外部路径', () {
      final StoredPathMapper noHints = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.temp:
              '/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555/tmp',
        }),
      );
      const String old =
          '/var/mobile/Containers/Data/Application/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/tmp/a';
      expect(noHints.classify(old), StoredPath.external(old));
    });

    test('iOS 设备的值在非 iOS 宿主上按容器子目录兜底', () {
      final StoredPathMapper elsewhere = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: r'C:\Fushi',
        }),
        legacyHints: const LegacyRootHints(matchIosContainers: true),
      );
      expect(
        elsewhere.classify(
          '/var/mobile/Containers/Data/Application/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/Documents/a.epub',
        ),
        StoredPath.inRoot(StorageRootId.documents, 'a.epub'),
      );
    });

    test('Android：/data/data/<pkg> 与 /data/user/0/<pkg> 互为别名', () {
      final StoredPathMapper android = StoredPathMapper(
        roots: StorageRootTable(
          <StorageRootId, String>{
            StorageRootId.support: '/data/user/0/app.fushi.reader/files',
          },
          pathAliases: const <PathPrefixAlias>[
            PathPrefixAlias(
              '/data/data/app.fushi.reader',
              '/data/user/0/app.fushi.reader',
            ),
          ],
        ),
      );
      expect(
        android.classify('/data/data/app.fushi.reader/files/local_audio.db'),
        StoredPath.inRoot(StorageRootId.support, 'local_audio.db'),
      );
    });

    test('显式登记的旧根别名', () {
      final StoredPathMapper aliased = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: '/new/docs',
        }),
        legacyHints: const LegacyRootHints(
          aliases: <LegacyRootAlias>[
            LegacyRootAlias(StorageRootId.documents, '/old/docs'),
          ],
        ),
      );
      expect(
        aliased.classify('/old/docs/a/b.txt'),
        StoredPath.inRoot(StorageRootId.documents, 'a/b.txt'),
      );
    });

    test('设计 §3.1：当前根与来源先认（第 3 步），旧根别名再认（第 4 步），比来源根长也不抢', () {
      final StoredPathMapper mapper = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: '/new/docs',
        }),
        sources: <int, String>{3: '/mnt/library'},
        legacyHints: const LegacyRootHints(
          aliases: <LegacyRootAlias>[
            // 旧 documents 根恰好在现在的来源根里面（比来源根长）。
            LegacyRootAlias(StorageRootId.documents, '/mnt/library/old_docs'),
          ],
        ),
      );
      expect(
        mapper.classify('/mnt/library/old_docs/a.epub'),
        StoredPath.inSource(3, 'old_docs/a.epub'),
        reason: '文件现在就在来源里，第 3 步已认上，不再按旧根改判',
      );
      expect(
        mapper.classify('/mnt/library/b.epub'),
        StoredPath.inSource(3, 'b.epub'),
      );
    });

    test('与当前宿主根同一处的旧根别名不算旧根：作用域外的值落外部路径，不被别名判进别的根', () {
      // Android：台账里的旧 documents 根恰好是现在的落选书库根（只覆盖并回的顶层项）。
      final StoredPathMapper mapper = StoredPathMapper(
        roots: StorageRootTable(
          <StorageRootId, String>{
            StorageRootId.documents: '/sdcard/Android/data/pkg/files',
            StorageRootId.androidAltDocuments: '/data/user/0/pkg/app_flutter',
          },
          scopes: <StorageRootId, Set<String>>{
            StorageRootId.androidAltDocuments: <String>{'books'},
          },
        ),
        legacyHints: const LegacyRootHints(
          aliases: <LegacyRootAlias>[
            LegacyRootAlias(
              StorageRootId.documents,
              '/data/user/0/pkg/app_flutter',
            ),
          ],
        ),
      );
      expect(
        mapper.classify('/data/user/0/pkg/app_flutter/books/a.epub'),
        StoredPath.inRoot(StorageRootId.androidAltDocuments, 'books/a.epub'),
      );
      expect(
        mapper.classify('/data/user/0/pkg/app_flutter/flutter_assets/x.bin'),
        StoredPath.external(
          '/data/user/0/pkg/app_flutter/flutter_assets/x.bin',
        ),
        reason: '文件留在落选根里（不随散书合并走），按别名判成 documents 就指向不存在的位置',
      );
    });
  });

  group('LegacyRootHints.withDatabaseLedger', () {
    const LegacyRootHints hints = LegacyRootHints(readsSandboxLedger: true);
    final StorageRootTable current = StorageRootTable(<StorageRootId, String>{
      StorageRootId.documents: '/new/Documents',
      StorageRootId.support: '/new/Support',
    });

    test('台账里与当前根不同的旧根成为别名，旧根下的值落到对应根', () {
      final LegacyRootHints withLedger = hints
          .withDatabaseLedger(<StorageRootId, String?>{
            StorageRootId.documents: '/old/Documents',
            StorageRootId.support: '/new/Support',
          }, current);
      expect(withLedger.aliases, hasLength(1));
      final StoredPathMapper mapper = StoredPathMapper(
        roots: current,
        legacyHints: withLedger,
      );
      expect(
        mapper.classify('/old/Documents/books/a/x.epub'),
        StoredPath.inRoot(StorageRootId.documents, 'books/a/x.epub'),
      );
      expect(
        mapper.classify('/new/Documents/books/a/x.epub'),
        StoredPath.inRoot(StorageRootId.documents, 'books/a/x.epub'),
      );
    });

    test('空值、相对路径、与当前根相同或互相嵌套的台账值不加', () {
      for (final String? recorded in <String?>[
        null,
        '',
        'relative/docs',
        '/new/Documents',
        '/new/Documents/Fushi/data',
        '/new',
      ]) {
        expect(
          hints.withDatabaseLedger(<StorageRootId, String?>{
            StorageRootId.documents: recorded,
          }, current).aliases,
          isEmpty,
          reason: '$recorded',
        );
      }
    });
  });

  group('StoredPathMapper.resolve', () {
    test('按宿主分隔符拼回绝对路径；外部路径与 URI 原样', () {
      final StoredPathMapper win = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: r'C:\Fushi',
        }),
        sources: <int, String>{4: '/mnt/a'},
      );
      expect(
        win.resolve(StoredPath.inRoot(StorageRootId.documents, 'a/b.jpg')),
        r'C:\Fushi\a\b.jpg',
      );
      expect(win.resolve(StoredPath.inSource(4, 'x/y.mkv')), '/mnt/a/x/y.mkv');
      expect(win.resolve(StoredPath.external('/z')), '/z');
      expect(win.resolve(StoredPath.uri('http://h/x')), 'http://h/x');
      expect(
        win.resolve(StoredPath.inRoot(StorageRootId.documents, '')),
        r'C:\Fushi',
      );
    });

    test('没有的根 / 来源抛类型化异常', () {
      final StoredPathMapper m = StoredPathMapper(roots: StorageRootTable.none);
      expect(
        () => m.resolve(StoredPath.inRoot(StorageRootId.support, 'a')),
        throwsA(isA<UnresolvableStoredPathException>()),
      );
      expect(m.tryResolve(StoredPath.inSource(9, 'a')), isNull);
    });

    test('classify ∘ resolve 往返', () {
      final StoredPathMapper m = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: '/d',
        }),
        sources: <int, String>{5: '/d/src'},
      );
      for (final String abs in <String>['/d/a/b.txt', '/d/src/c.mkv', '/x/y']) {
        expect(m.resolve(m.classify(abs)), abs);
      }
    });

    test('classify ∘ resolve 往返：正斜杠 / 反斜杠写的 Windows 根各按自己的分隔符拼回', () {
      final StoredPathMapper m = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: 'D:/Fushi',
          StorageRootId.support: r'C:\Fushi\support',
        }),
        sources: <int, String>{6: 'E:/', 7: r'F:\'},
      );
      for (final String abs in <String>[
        'D:/Fushi/a/b.txt',
        r'C:\Fushi\support\c\d.db',
        'E:/Anime/x.mkv',
        r'F:\Movies\y.mkv',
      ]) {
        expect(m.resolve(m.classify(abs)), abs);
      }
    });
  });

  group('根作用域（只覆盖随根搬走的顶层项）', () {
    final StoredPathMapper shared = StoredPathMapper(
      roots: StorageRootTable(
        <StorageRootId, String>{
          StorageRootId.documents: '/home/u/Documents',
          StorageRootId.downloads: '/dl',
        },
        scopes: <StorageRootId, Set<String>>{
          StorageRootId.documents: <String>{'video_covers', 'fushi_books'},
        },
      ),
    );

    test('共享 Documents：自有顶层项归根，用户自己的文件是外部路径', () {
      expect(
        shared.classify('/home/u/Documents/Video_Covers/a.jpg').encode(),
        'fushi-root://documents/Video_Covers/a.jpg',
      );
      expect(
        shared.classify('/home/u/Documents/Movies/x.mkv'),
        isA<ExternalPath>(),
      );
      // 根本身与作用域外的同名前缀都不归根。
      expect(shared.classify('/home/u/Documents'), isA<ExternalPath>());
      expect(
        shared.classify('/home/u/Documents/video_covers2/a.jpg'),
        isA<ExternalPath>(),
      );
    });

    test('下载根天生只覆盖 manga / music（下载根换位置只搬这两个域）', () {
      expect(
        shared.classify('/dl/manga/s/1.cbz').encode(),
        'fushi-root://downloads/manga/s/1.cbz',
      );
      expect(shared.classify('/dl/torrent/a.mkv'), isA<ExternalPath>());
      expect(
        StorageRootTable(
          const <StorageRootId, String>{},
        ).scopeOf(StorageRootId.downloads),
        kDownloadsRootTopLevelEntries,
      );
    });

    test('下载根嵌在 documents 根里：作用域外的落到外层 documents 根', () {
      final StoredPathMapper m = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: '/d',
          StorageRootId.downloads: '/d/downloads',
        }),
      );
      expect(
        m.classify('/d/downloads/manga/a.cbz').encode(),
        'fushi-root://downloads/manga/a.cbz',
      );
      expect(
        m.classify('/d/downloads/torrent/a.mkv').encode(),
        'fushi-root://documents/downloads/torrent/a.mkv',
      );
    });

    test('withRoots 保留作用域', () {
      final StorageRootTable t = StorageRootTable(
        <StorageRootId, String>{StorageRootId.documents: '/a'},
        scopes: <StorageRootId, Set<String>>{
          StorageRootId.documents: <String>{'X'},
        },
      );
      expect(
        t
            .withRoots(<StorageRootId, String>{StorageRootId.support: '/s'})
            .scopeOf(StorageRootId.documents),
        <String>{'x'},
      );
    });
  });
}
