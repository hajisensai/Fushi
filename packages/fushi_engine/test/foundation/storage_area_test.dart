import 'dart:io';

import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 测试用区域（宿主正常是增强枚举；这里用普通类拼出违规组合）。
class _Area implements StorageArea {
  const _Area(
    this.id,
    this.relativePath, {
    this.root = StorageRootId.documents,
    this.legacyNames = const <String>[],
    this.lifecycle = StorageLifecycle.userData,
    this.deletabilityOverride,
    this.countsAsLibraryEvidence = true,
    this.staysBehindOnDataRootMove = false,
  });

  @override
  final String id;
  @override
  final StorageRootId root;
  @override
  final String relativePath;
  @override
  final List<String> legacyNames;
  @override
  StorageCategoryId get category => StorageCategoryId.other;
  @override
  final StorageLifecycle lifecycle;
  @override
  final StorageEntryDeletability? deletabilityOverride;
  @override
  final bool countsAsLibraryEvidence;
  @override
  final bool staysBehindOnDataRootMove;
}

void main() {
  group('StorageAreaRegistry 构造期校验', () {
    test('引擎区域自身合法', () {
      expect(
        () => StorageAreaRegistry(EngineStorageArea.values),
        returnsNormally,
      );
    });

    test('重复 id 抛', () {
      expect(
        () => StorageAreaRegistry(const <StorageArea>[
          _Area('a', 'x'),
          _Area('a', 'y'),
        ]),
        throwsArgumentError,
      );
    });

    test('同一根下同一路径被两个区域认领抛', () {
      expect(
        () => StorageAreaRegistry(const <StorageArea>[
          _Area('a', 'x'),
          _Area('b', 'x'),
        ]),
        throwsArgumentError,
      );
    });

    test('顶层名与别的区域的旧名撞（大小写不敏感）抛', () {
      expect(
        () => StorageAreaRegistry(const <StorageArea>[
          _Area('a', 'books', legacyNames: <String>['OldBooks']),
          _Area('b', 'oldbooks'),
        ]),
        throwsArgumentError,
      );
    });

    test('不同根下同名不冲突', () {
      expect(
        () => StorageAreaRegistry(const <StorageArea>[
          _Area('a', 'logs'),
          _Area('b', 'logs', root: StorageRootId.support),
        ]),
        returnsNormally,
      );
    });

    test('非缓存区域声明进一键清缓存抛', () {
      for (final StorageLifecycle lifecycle in StorageLifecycle.values) {
        if (lifecycle == StorageLifecycle.cache) continue;
        expect(
          () => StorageAreaRegistry(<StorageArea>[
            _Area(
              'a',
              'x',
              lifecycle: lifecycle,
              deletabilityOverride: StorageEntryDeletability.cacheBulk,
            ),
          ]),
          throwsArgumentError,
          reason: lifecycle.name,
        );
      }
    });

    test('整根都是缓存的根下只许挂缓存区域', () {
      // 这种根下没登记的东西直接进一键清缓存；往里挂一个非缓存区域 = 它的兄弟子项
      // 会被当成缓存清掉，而它自己又声明不是缓存——登记表构造期就拒绝。
      for (final StorageRootId root in StorageRootId.values) {
        if (!root.wholeRootIsCache) continue;
        for (final StorageLifecycle lifecycle in StorageLifecycle.values) {
          StorageAreaRegistry build() => StorageAreaRegistry(<StorageArea>[
            _Area('a', 'x', root: root, lifecycle: lifecycle),
          ]);
          if (lifecycle == StorageLifecycle.cache) {
            expect(build().areas, hasLength(1));
          } else {
            expect(
              build,
              throwsArgumentError,
              reason: '${root.name}/$lifecycle',
            );
          }
        }
      }
    });

    test('没登记的子项的可删性只由根决定：缓存根 = 纯缓存，其余只读', () {
      expect(
        <StorageRootId>{
          for (final StorageRootId root in StorageRootId.values)
            if (root.wholeRootIsCache) root,
        },
        <StorageRootId>{
          StorageRootId.temp,
          StorageRootId.scratch,
          StorageRootId.appCache,
        },
      );
      for (final StorageRootId root in StorageRootId.values) {
        expect(
          root.unregisteredEntryDeletability,
          root.wholeRootIsCache
              ? StorageEntryDeletability.cacheBulk
              : StorageEntryDeletability.no,
          reason: root.name,
        );
      }
    });

    test('坏相对路径 / 多段区域带旧名抛', () {
      for (final String bad in <String>['', 'a//b', '../x', 'a/./b', r'a\b']) {
        expect(
          () => StorageAreaRegistry(<StorageArea>[_Area('a', bad)]),
          throwsArgumentError,
          reason: bad,
        );
      }
      expect(
        () => StorageAreaRegistry(const <StorageArea>[
          _Area('a', 'torrent/resume', legacyNames: <String>['old']),
        ]),
        throwsArgumentError,
      );
    });
  });

  group('派生量', () {
    final StorageAreaRegistry registry = StorageAreaRegistry(
      const <StorageArea>[
        _Area('books', 'books', legacyNames: <String>['old_books']),
        _Area('export', 'export', countsAsLibraryEvidence: false),
        _Area('db', 'models', root: StorageRootId.support),
        _Area('clips', 'clips', root: StorageRootId.userExports),
      ],
    );

    test('迁移白名单 = documents 根下顶层名 + 旧名', () {
      expect(registry.dataRootDocumentsEntries, <String>{
        'books',
        'old_books',
        'export',
      });
      expect(registry.libraryEvidenceIgnoredDocumentsEntries, <String>{
        'export',
      });
    });

    test('随数据根迁移 = 根随数据根走，且区域没声明留在旧根', () {
      expect(
        registry.areas.map((StorageArea a) => a.migratesWithDataRoot),
        <bool>[true, true, true, false],
      );
      expect(
        const _Area(
          'marker',
          '.marker',
          staysBehindOnDataRootMove: true,
        ).migratesWithDataRoot,
        isFalse,
      );
    });

    test('声明留在旧根的区域不进迁移白名单；登记它前后白名单逐项相同', () {
      const List<StorageArea> before = <StorageArea>[
        _Area('books', 'books', legacyNames: <String>['old_books']),
        _Area('export', 'export', countsAsLibraryEvidence: false),
      ];
      final StorageAreaRegistry after = StorageAreaRegistry(<StorageArea>[
        ...before,
        const _Area(
          'marker',
          '.marker',
          countsAsLibraryEvidence: false,
          staysBehindOnDataRootMove: true,
        ),
        // 留在旧根、但算书库证据的：同样不进白名单，也不是记账物。
        const _Area('pinned', 'pinned', staysBehindOnDataRootMove: true),
        ...TreeImportStagingArea.allOf(before.first),
      ]);
      expect(
        after.dataRootDocumentsEntries,
        StorageAreaRegistry(before).dataRootDocumentsEntries,
      );
      expect(after.dataRootDocumentsEntries, <String>{
        'books',
        'old_books',
        'export',
      });
      // 证据豁免是白名单的子集，登记记账物前后同样逐项相同。
      expect(after.libraryEvidenceIgnoredDocumentsEntries, <String>{'export'});
      // 书库根里 app 自己的记账物：不算证据、也不随根走的顶层项。
      expect(after.libraryRootBookkeepingNames, <String>{
        '.marker',
        'books.import-tmp',
        'books.import-old',
      });
      expect(
        StorageAreaRegistry(before).libraryRootBookkeepingNames,
        isEmpty,
        reason: '只是不算证据（export）不够：它随根走，是白名单里的普通目录',
      );
    });

    test('留在旧根只对 documents 根顶层区域有意义，别处声明就抛', () {
      expect(
        () => StorageAreaRegistry(const <StorageArea>[
          _Area(
            'a',
            'a',
            root: StorageRootId.support,
            staysBehindOnDataRootMove: true,
          ),
        ]),
        throwsArgumentError,
        reason: 'support 根搬不搬由迁移请求整体决定',
      );
      expect(
        () => StorageAreaRegistry(const <StorageArea>[
          _Area('a', 'outer/inner', staysBehindOnDataRootMove: true),
        ]),
        throwsArgumentError,
        reason: '白名单按根下顶层项搬，嵌在里面的跟外层目录走',
      );
    });

    test('覆盖导入的暂存目录：名字与导入方拼的路径同一个定义，落点跟目标走', () {
      const _Area books = _Area('books', 'books');
      final List<TreeImportStagingArea> staging = TreeImportStagingArea.allOf(
        books,
      );
      expect(staging.map((StorageArea a) => a.relativePath), <String>[
        'books.import-tmp',
        'books.import-old',
      ], reason: '冻结名：升级前崩溃留下的残留仍要认得、清得掉');
      expect(staging.map((StorageArea a) => a.id), <String>[
        'books.import_tmp',
        'books.import_old',
      ]);
      for (final TreeImportStagingArea a in staging) {
        expect(
          a.pathUnder('root'),
          a.staging.siblingOf(books.pathUnder('root')),
          reason: '登记的路径 = 导入方实际用的路径',
        );
        expect(a.root, books.root);
        expect(a.category, books.category);
        expect(a.entryDeletability, StorageEntryDeletability.no);
        expect(a.countsAsLibraryEvidence, isFalse);
        expect(a.staysBehindOnDataRootMove, isTrue);
      }
      // 目标不在 documents 根顶层：暂存目录整体跟着所在的根 / 外层目录走，不单独声明。
      const _Area media = _Area('media', 'media', root: StorageRootId.support);
      const _Area nested = _Area('nested', 'outer/inner');
      for (final StorageArea target in const <StorageArea>[media, nested]) {
        for (final TreeImportStagingArea a in TreeImportStagingArea.allOf(
          target,
        )) {
          expect(a.staysBehindOnDataRootMove, isFalse);
        }
        expect(
          () => StorageAreaRegistry(<StorageArea>[
            target,
            ...TreeImportStagingArea.allOf(target),
          ]),
          returnsNormally,
        );
      }
    });

    test('区域可删性默认取生命周期，覆盖优先', () {
      expect(
        const _Area('a', 'a').entryDeletability,
        StorageEntryDeletability.no,
      );
      expect(
        const _Area(
          'a',
          'a',
          lifecycle: StorageLifecycle.cache,
        ).entryDeletability,
        StorageEntryDeletability.cacheBulk,
      );
      expect(
        const _Area(
          'a',
          'a',
          deletabilityOverride: StorageEntryDeletability.confirm,
        ).entryDeletability,
        StorageEntryDeletability.confirm,
      );
    });

    test('pathUnder 按段拼', () {
      expect(
        const _Area('t', 'torrent/resume').pathUnder('/data/support'),
        p.join('/data/support', 'torrent', 'resume'),
      );
    });
  });

  group('EnginePaths.areaDirectory', () {
    final FixedEnginePaths paths = FixedEnginePaths(
      documents: Directory('/d'),
      support: Directory('/s'),
      temp: Directory('/t'),
    );

    test('引擎区域按登记的根解析，与具名 getter 一致', () async {
      expect(
        (await paths.videoCoversDirectory()).path,
        p.join('/d', 'video_covers'),
      );
      expect(
        (await paths.epubBooksDirectory()).path,
        p.join('/d', 'fushi_books'),
      );
      expect(
        (await paths.pickedVideoCopiesDirectory()).path,
        p.join('/s', 'imported_videos'),
      );
      expect(
        (await paths.areaDirectory(EngineStorageArea.asrJobs)).path,
        p.join('/s', 'asr_jobs'),
      );
    });

    test('宿主没有的根是编程错误', () {
      expect(
        paths.areaDirectory(
          const _Area('x', 'x', root: StorageRootId.hostData),
        ),
        throwsStateError,
      );
    });
  });
}
