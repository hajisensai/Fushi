import 'dart:io';

import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/source_mask.dart';
import '../helpers/test_storage_roots.dart';

/// 按树打包的类目 ↔ 存储区域（第 3 批设计 §4.1「类目 ↔ `StorageArea` 的对应从 D1 登记表派生，
/// 不再手写」）。库里存逻辑路径以后，恢复对不对完全取决于整树内容落回的目录是不是库里
/// `fushi-root://<根>/<rel>` 指向的区域；这里钉住：
/// - 每棵树都映射到登记表里唯一的区域，包内前缀就是区域名（持久化名，冻结）；
/// - 树内文件的逻辑路径就落在那个区域下（内容落回区域目录，值原样解析）；
/// - 导出 / 恢复 / 合并不收调用方传的内容根（没有「传错根、库里的值悬空」这条路）；
/// - 覆盖导入整树替换的目标（带同级暂存目录）就是这些树。
void main() {
  // 包内前缀是持久化名：旧包靠它们认内容，改了就读不回来。
  const Map<BackupArchiveTree, String> frozenPrefixes =
      <BackupArchiveTree, String>{
        BackupArchiveTree.dictionaries: 'dictionaryResources',
        BackupArchiveTree.books: 'fushi_books',
        BackupArchiveTree.audiobooks: 'audiobooks',
        BackupArchiveTree.fonts: 'custom_fonts',
        BackupArchiveTree.videos: 'videos',
        BackupArchiveTree.gameCovers: 'game_covers',
        BackupArchiveTree.srsMedia: 'srs_media',
      };

  test('每棵树映射到登记表里唯一的顶层区域，包内前缀就是区域名（冻结）', () {
    expect(<BackupArchiveTree, String>{
      for (final BackupArchiveTree t in BackupArchiveTree.values) t: t.prefix,
    }, frozenPrefixes);
    expect(BackupArchiveTree.books.legacyPrefixes, <String>['hoshi_books']);
    final Set<StorageArea> areas = <StorageArea>{
      for (final BackupArchiveTree t in BackupArchiveTree.values) t.area,
    };
    expect(areas, hasLength(BackupArchiveTree.values.length));
    for (final BackupArchiveTree t in BackupArchiveTree.values) {
      expect(kAppStorageAreas.areas, contains(t.area), reason: t.name);
      expect(t.prefix, isNot(contains('/')), reason: '${t.name} 不是顶层区域');
    }
    final Set<BackupCategory> categories = <BackupCategory>{
      for (final BackupArchiveTree t in BackupArchiveTree.values) t.category,
    };
    expect(categories, hasLength(BackupArchiveTree.values.length));
  });

  test('覆盖导入整树替换的目标就是词典以外的每棵树', () {
    expect(kTreeImportTargetAreas.toSet(), <StorageArea>{
      for (final BackupArchiveTree t in BackupArchiveTree.values)
        if (t != BackupArchiveTree.dictionaries) t.area,
    });
  });

  group('树内文件的逻辑路径落在该区域下', () {
    late Directory tmp;
    late String documents;
    late String support;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('fushi_backup_trees_');
      documents = p.join(tmp.path, 'documents');
      support = p.join(tmp.path, 'support');
      registerTestStorageRoots(documents: documents, support: support);
    });

    tearDown(() {
      restoreEmptyTestStorageRoots();
      tmp.deleteSync(recursive: true);
    });

    test('恢复落点 = 值解析到的地方', () {
      final StorageRootTable roots = backupTreeRoots(support);
      for (final BackupArchiveTree t in BackupArchiveTree.values) {
        final String? dir = t.directoryIn(roots);
        expect(dir, isNotNull, reason: t.name);
        final String file = p.join(dir!, 'k', 'f.bin');
        final StoredPath stored = rootRegistry.toStored(file);
        expect(
          stored.encode(),
          '${StoredPath.rootPrefix}${t.area.root.name}/${t.prefix}/k/f.bin',
          reason: t.name,
        );
        expect(p.equals(rootRegistry.resolve(stored), file), isTrue);
      }
    });

    test('操作的 support 根是它的库目录（主库所在）', () {
      final String other = p.join(tmp.path, 'other-db');
      final StorageRootTable roots = backupTreeRoots(other);
      expect(roots.pathOf(StorageRootId.support), other);
      expect(roots.pathOf(StorageRootId.documents), documents);
      expect(AppStorageArea.mainDatabase.root, StorageRootId.support);
      expect(
        BackupArchiveTree.srsMedia.directoryIn(roots),
        SrsMediaStore.mediaRootFor(Directory(other)).path,
      );
    });
  });

  test('宿主没有区域所在的根：这棵树不存在（不打包也不恢复）', () {
    final StorageRootTable onlySupport = StorageRootTable(
      <StorageRootId, String>{StorageRootId.support: p.join('/', 's')},
    );
    expect(BackupArchiveTree.books.directoryIn(onlySupport), isNull);
    expect(BackupArchiveTree.srsMedia.directoryIn(onlySupport), isNotNull);
  });

  test('导出 / 恢复 / 合并不收调用方传的内容根', () {
    final RegExp contentRoot = RegExp(
      r'\b(dictionaryResource|books|audiobooks|fonts|videos|gameCovers)'
      r'(Root)?Directory\b',
    );
    final String service = maskComments(
      File('lib/src/sync/backup_service.dart').readAsStringSync(),
    );
    final String restore = maskComments(
      File('lib/src/sync/backup_service/restore.part.dart').readAsStringSync(),
    );
    String signature(String code, String start) {
      final int i = code.indexOf(start);
      expect(i, greaterThan(-1), reason: '找不到 $start');
      return code.substring(i, code.indexOf('})', i));
    }

    for (final (String code, String start) in <(String, String)>[
      (service, 'BackupService({'),
      (restore, 'static Future<void> restoreBackup({'),
      (restore, 'mergeRestoreBackup({'),
    ]) {
      expect(
        contentRoot
            .allMatches(signature(code, start))
            .map((RegExpMatch m) => m.group(0))
            .toList(),
        isEmpty,
        reason: '$start：内容根从 BackupArchiveTree 派生，不收调用方传的目录',
      );
    }
    final RegExp passed = RegExp(
      r'\b(books|audiobooks|videos|gameCovers)RootDirectory:',
    );
    final List<String> problems = <String>[
      for (final File f
          in Directory('lib')
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart')))
        for (final RegExpMatch m in passed.allMatches(
          maskComments(f.readAsStringSync()),
        ))
          '${f.path}: ${m.group(0)}',
    ];
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('恢复里的暂存目录路径只经 TreeImportStaging 拼', () {
    final String restore = maskComments(
      File('lib/src/sync/backup_service/restore.part.dart').readAsStringSync(),
    );
    expect(restore, contains('TreeImportStaging.staged.siblingOf(root)'));
    expect(restore, contains('TreeImportStaging.aside.siblingOf(root)'));
    for (final TreeImportStaging s in TreeImportStaging.values) {
      expect(
        restore,
        isNot(contains(s.suffix)),
        reason: '后缀 ${s.suffix} 只该写在 fushi_engine 的 TreeImportStaging 里',
      );
    }
  });
}
