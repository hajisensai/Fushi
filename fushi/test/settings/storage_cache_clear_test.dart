import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';

import '../helpers/storage_test_owners.dart';

/// 反馈 jg3XoDVISk：存储页「清除全部缓存」的计划与执行原语。
///
/// 红线是「不碰用户数据」：逐条可删（[StorageEntryDeletability.confirm]）≠ 缓存
/// （[StorageEntryDeletability.cacheBulk]）。封面里有手动封面、浏览器数据里有登录态、
/// 备份包就是用户数据副本——这些最多只能逐条删。
void main() {
  // 每个用例换自己的删路径原语；明细带的是同一个「删除 = 删路径」的所有者。
  Future<String?> Function(List<String> paths) deleteFiles =
      (List<String> _) async => fail('本用例不该删东西');
  final StorageFilesOwner files = StorageFilesOwner(
    deleteFiles: (List<String> paths) => deleteFiles(paths),
  );

  StorageEntryUsage entry(
    String path,
    int bytes, {
    StorageEntryDeletability deletability = StorageEntryDeletability.cacheBulk,
    StorageEntryOwner? owner,
  }) => StorageEntryUsage(
    id: path,
    label: path,
    bytes: bytes,
    paths: <String>[path],
    owner: owner ?? files,
    deletability: deletability,
  );

  StorageCategoryUsage category(
    StorageCategoryId id,
    List<StorageEntryUsage> entries,
  ) => StorageCategoryUsage(
    id: id,
    bytes: entries.fold<int>(0, (int s, StorageEntryUsage e) => s + e.bytes),
    entries: entries,
  );

  group('一键清缓存的区域契约（登记表）', () {
    test('登记的区域里只有纯缓存区域可能进一键清缓存', () {
      for (final StorageArea area in kAppStorageAreas.areas) {
        if (area.entryDeletability == StorageEntryDeletability.cacheBulk) {
          expect(area.lifecycle, StorageLifecycle.cache, reason: area.id);
        }
      }
    });

    test('BUG-5613：封面与着色器区域连逐条删都不给（有库行指着、混着用户数据）', () {
      for (final StorageArea area in kAppStorageAreas.areas) {
        if (area.category != StorageCategoryId.covers &&
            area.category != StorageCategoryId.shaders) {
          continue;
        }
        expect(
          area.entryDeletability,
          StorageEntryDeletability.no,
          reason: area.id,
        );
      }
    });
  });

  group('一键清缓存绕不过各域的删除链（条目构造期）', () {
    // 审查：这条以前只是一个 assert（release 不生效），而且判的是「明细种类」。
    // 现在是构造期真校验，判的是所有者本身：删除不是「删路径」的所有者的明细
    // 根本造不出 cacheBulk，一键清缓存也就拿不到它。
    test('删除 = 删路径的所有者可以带 cacheBulk', () {
      expect(
        entry('/tmp/a', 1).deletability,
        StorageEntryDeletability.cacheBulk,
      );
    });

    test('有自己删除链的所有者带 cacheBulk 直接抛', () {
      final List<StorageEntryOwner> owners = <StorageEntryOwner>[
        const BackupArchivesOwner(),
        DictionaryStorageOwner(
          names: () async => const <String>[],
          deleteDictionary: (String _) async => null,
        ),
        VideoStorageOwner(
          videos: () async => const <StorageVideoRef>[],
          deleteVideo: (String _) async => null,
        ),
        InterconnectSyncDataOwner(prune: (String _) async => const <String>[]),
      ];
      for (final StorageEntryOwner owner in owners) {
        expect(owner.deletesPlainFiles, isFalse);
        expect(
          () => entry('/x', 1, owner: owner),
          throwsArgumentError,
          reason: owner.runtimeType.toString(),
        );
      }
    });

    test('只读明细不执行删除（裸删会绕过护栏）', () {
      expect(
        () => deleteStorageEntry(
          entry('/x', 1, deletability: StorageEntryDeletability.no),
        ),
        throwsStateError,
      );
    });
  });

  group('buildStorageCacheClearPlan', () {
    test('只挑所有者标成纯缓存的明细；逐条可删的用户数据不进计划', () {
      final StorageCacheClearPlan plan = buildStorageCacheClearPlan(
        <StorageCategoryUsage>[
          category(StorageCategoryId.covers, <StorageEntryUsage>[
            entry(
              '/docs/video_covers/manual.jpg',
              4096,
              deletability: StorageEntryDeletability.no,
            ),
          ]),
          category(StorageCategoryId.web, <StorageEntryUsage>[
            entry(
              '/docs/browser/Cookies',
              2048,
              deletability: StorageEntryDeletability.confirm,
            ),
          ]),
          category(StorageCategoryId.backups, <StorageEntryUsage>[
            entry(
              '/tmp/fushi_backup.zip',
              8192,
              owner: const BackupArchivesOwner(),
              deletability: StorageEntryDeletability.confirm,
            ),
          ]),
          category(StorageCategoryId.cache, <StorageEntryUsage>[
            entry('/tmp/remote_cover_cache', 1000),
            entry('/tmp/libCachedImageData', 3000),
          ]),
        ],
      );

      expect(
        plan.categories.map((StorageCategoryUsage u) => u.id),
        <StorageCategoryId>[StorageCategoryId.cache],
      );
      expect(plan.entries.map((StorageEntryUsage e) => e.id), <String>[
        '/tmp/remote_cover_cache',
        '/tmp/libCachedImageData',
      ]);
      expect(plan.bytes, 4000);
      expect(plan.isEmpty, isFalse);
    });

    test('缓存类目里的只读明细不进计划（只裸删无引用的派生文件）', () {
      final StorageCacheClearPlan plan = buildStorageCacheClearPlan(
        <StorageCategoryUsage>[
          category(StorageCategoryId.cache, <StorageEntryUsage>[
            entry('/tmp/a', 10),
            entry('/tmp/ro', 99, deletability: StorageEntryDeletability.no),
          ]),
        ],
      );
      expect(plan.entries.map((StorageEntryUsage e) => e.id), <String>[
        '/tmp/a',
      ]);
      expect(plan.bytes, 10);
    });

    test('缓存类目为空 / 没扫到 → 空计划', () {
      expect(
        buildStorageCacheClearPlan(<StorageCategoryUsage>[
          category(StorageCategoryId.cache, const <StorageEntryUsage>[]),
        ]).isEmpty,
        isTrue,
      );
      expect(
        buildStorageCacheClearPlan(const <StorageCategoryUsage>[]).isEmpty,
        isTrue,
      );
    });
  });

  group('clearStorageCache', () {
    // 删除前快照服务会对明细的路径 stat 一次（已经不在盘上的不再调删除原语），所以这里
    // 的明细指着盘上真有的文件。
    late Directory tmp;
    String real(String name) {
      final File f = File('${tmp.path}/$name')..writeAsBytesSync(<int>[1]);
      return f.path;
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('storage_cache_clear_plan');
    });
    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('逐条走 deleteFiles；一条失败不中断其余，失败逐条报出，只算成功的字节', () async {
      final String big = real('big');
      final String locked = real('locked');
      final String small = real('small');
      final StorageCacheClearPlan plan = buildStorageCacheClearPlan(
        <StorageCategoryUsage>[
          category(StorageCategoryId.cache, <StorageEntryUsage>[
            entry(big, 5000),
            entry(locked, 3000),
            entry(small, 1000),
          ]),
        ],
      );
      final List<List<String>> calls = <List<String>>[];

      deleteFiles = (List<String> paths) async {
        calls.add(paths);
        if (paths.single == locked) {
          throw FileSystemException('in use', locked);
        }
        return null;
      };
      final StorageCacheClearOutcome outcome = await clearStorageCache(
        inlineStorageService(),
        plan,
      );

      expect(calls, <List<String>>[
        <String>[big],
        <String>[locked],
        <String>[small],
      ]);
      expect(outcome.freedBytes, 6000);
      expect(outcome.changed, isTrue);
      expect(outcome.failures.keys, <String>[locked]);
      expect(storageCacheClearFailureReason(outcome), startsWith('$locked: '));
    });

    test('deleteFiles 返回失败原因同样记为失败；全失败时 changed=false', () async {
      final String x = real('x');
      final String y = real('y');
      final StorageCacheClearPlan plan = buildStorageCacheClearPlan(
        <StorageCategoryUsage>[
          category(StorageCategoryId.cache, <StorageEntryUsage>[
            entry(x, 1),
            entry(y, 2),
          ]),
        ],
      );
      deleteFiles = (List<String> paths) async => 'denied';
      final StorageCacheClearOutcome outcome = await clearStorageCache(
        inlineStorageService(),
        plan,
      );
      expect(outcome.freedBytes, 0);
      expect(outcome.changed, isFalse);
      expect(storageCacheClearFailureReason(outcome), '$x: denied (+1)');
    });

    test('已经不在盘上的明细不再调删除原语，按已删除算', () async {
      final StorageCacheClearPlan plan = buildStorageCacheClearPlan(
        <StorageCategoryUsage>[
          category(StorageCategoryId.cache, <StorageEntryUsage>[
            entry('${tmp.path}/gone', 9),
          ]),
        ],
      );
      deleteFiles = (List<String> _) async => fail('不该再删');
      final StorageCacheClearOutcome outcome = await clearStorageCache(
        inlineStorageService(),
        plan,
      );
      expect(outcome.freedBytes, 9);
      expect(outcome.failures, isEmpty);
    });

    test('全部成功 → 无失败摘要', () async {
      final String x = real('x');
      final StorageCacheClearPlan plan = buildStorageCacheClearPlan(
        <StorageCategoryUsage>[
          category(StorageCategoryId.cache, <StorageEntryUsage>[entry(x, 7)]),
        ],
      );
      deleteFiles = (List<String> _) async => null;
      final StorageCacheClearOutcome outcome = await clearStorageCache(
        inlineStorageService(),
        plan,
      );
      expect(outcome.freedBytes, 7);
      expect(storageCacheClearFailureReason(outcome), isNull);
    });
  });

  test('真实删除原语：整目录递归删掉，已不存在按成功', () async {
    final Directory tmp = Directory.systemTemp.createTempSync(
      'storage_cache_clear_test',
    );
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final Directory dir = Directory('${tmp.path}/remote_cover_cache')
      ..createSync();
    File('${dir.path}/c_a').writeAsBytesSync(<int>[1, 2, 3]);

    deleteFiles = deleteStorageDerivedFiles;
    final StorageCacheClearOutcome outcome = await clearStorageCache(
      inlineStorageService(),
      buildStorageCacheClearPlan(<StorageCategoryUsage>[
        category(StorageCategoryId.cache, <StorageEntryUsage>[
          entry(dir.path, 3),
          entry('${tmp.path}/already_gone', 0),
        ]),
      ]),
    );

    expect(dir.existsSync(), isFalse);
    expect(outcome.failures, isEmpty);
    expect(outcome.freedBytes, 3);
  });
}
