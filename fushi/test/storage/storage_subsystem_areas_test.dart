import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';

import '../helpers/storage_test_owners.dart';

/// 拍板台 design-arch-b1-storage-areas：support / 平台 support 根下各子系统的目录登记成
/// 区域后，存储页把它们从「数据库 · 只读」挪到各自的类目，条目级可删性由所有者给。
void main() {
  late Directory tempRoot;
  late Directory docs;
  late Directory support;
  late Directory cache;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('storage_subsystem_areas');
    docs = Directory(p.join(tempRoot.path, 'docs'))..createSync();
    support = Directory(p.join(tempRoot.path, 'support'))..createSync();
    cache = Directory(p.join(tempRoot.path, 'cache'))..createSync();
  });

  tearDown(() {
    try {
      tempRoot.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶发句柄延迟释放：留给系统临时目录清理。
    }
  });

  void writeFile(String path, int bytes) {
    final File f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(List<int>.filled(bytes, 0x61));
  }

  StorageUsageService service({Directory? platformSupport}) =>
      StorageUsageService(
        documentsRoot: () async => docs,
        supportRoot: () async => support,
        platformSupportRoot: platformSupport == null
            ? null
            : () async => platformSupport,
        cacheRoots: () async => <Directory>[cache],
        documentsRootIsFushiOwned: () async => true,
        sharedDocumentsRoots: () async => const <Directory>[],
      );

  Future<Map<StorageCategoryId, StorageCategoryUsage>> scan(
    StorageUsageService service, {
    List<StorageAreaOwner> subsystemOwners = const <StorageAreaOwner>[],
  }) async => <StorageCategoryId, StorageCategoryUsage>{
    await for (final StorageCategoryUsage u in service.scanCategories(
      owners: fakeStorageActions(subsystemOwners: subsystemOwners).owners,
    ))
      u.id: u,
  };

  StorageEntryUsage entryOf(StorageCategoryUsage usage, String label) =>
      usage.entries.singleWhere((StorageEntryUsage e) => e.label == label);

  test('模型 / 运行时从「数据库」挪到「模型」类目，区域级只读', () async {
    writeFile(p.join(support.path, 'asr_models', 'pack-a', 'model.bin'), 400);
    writeFile(p.join(support.path, 'gpu_runtime', 'cuda.dll'), 300);
    writeFile(p.join(support.path, 'feedback', 'tickets.json'), 20);
    writeFile(p.join(support.path, 'fushi.db'), 1000);

    final Map<StorageCategoryId, StorageCategoryUsage> usage = await scan(
      service(),
    );
    final StorageCategoryUsage models = usage[StorageCategoryId.models]!;
    expect(models.bytes, 700);
    expect(
      <String, bool>{
        for (final StorageEntryUsage e in models.entries) e.label: e.deletable,
      },
      <String, bool>{'asr_models/pack-a': false, 'gpu_runtime/cuda.dll': false},
    );
    // 数据库类目只剩真正归它的东西；没有任何字节被算两遍或漏掉。
    final StorageCategoryUsage database = usage[StorageCategoryId.database]!;
    expect(
      <String>{for (final StorageEntryUsage e in database.entries) e.label},
      <String>{'support/feedback', 'support/fushi.db'},
    );
    expect(database.entries.every((StorageEntryUsage e) => !e.deletable), true);
    expect(
      usage.values.fold<int>(0, (int s, StorageCategoryUsage u) => s + u.bytes),
      1720,
    );
  });

  test('子系统缓存进「缓存」类目：有自己删除协议的缓存经所有者逐条确认，不进一键清缓存', () async {
    writeFile(p.join(support.path, 'epub_image_index', 'abc.json'), 30);
    // 缓存自己的锁文件：互斥协议本身，不是条目。
    writeFile(p.join(support.path, 'epub_image_index', '.lock'), 0);
    writeFile(p.join(support.path, 'tts_cache', 'k1.json'), 5);
    writeFile(p.join(support.path, 'tts_cache', 'k1.audio'), 95);
    writeFile(p.join(cache.path, 'scratch.tmp'), 7);

    int cleared = 0;
    final Map<StorageCategoryId, StorageCategoryUsage> usage = await scan(
      service(),
      subsystemOwners: <StorageAreaOwner>[
        TtsCacheStorageOwner(
          clear: () async => cleared++,
          inUse: () => false,
          inUseChanges: () => const Stream<void>.empty(),
        ),
      ],
    );
    final StorageCategoryUsage cacheUsage = usage[StorageCategoryId.cache]!;
    expect(cacheUsage.bytes, 137);
    expect(
      <String, StorageEntryDeletability>{
        for (final StorageEntryUsage e in cacheUsage.entries)
          e.label: e.deletability,
      },
      <String, StorageEntryDeletability>{
        'cache/scratch.tmp': StorageEntryDeletability.cacheBulk,
        // 整个插图索引缓存是一条明细：锁文件不成条目。
        'epub_image_index': StorageEntryDeletability.confirm,
        // 整个朗读缓存是一条明细，不把按句哈希命名的文件逐个铺出来。
        'tts_cache': StorageEntryDeletability.confirm,
      },
    );
    final StorageEntryUsage epub = entryOf(cacheUsage, 'epub_image_index');
    expect(epub.bytes, 30);
    expect(epub.itemCount, 1);
    expect(epub.wireKind, EpubImageIndexStorageOwner.kWireKind);
    final StorageEntryUsage tts = entryOf(cacheUsage, 'tts_cache');
    expect(tts.bytes, 100);
    expect(tts.itemCount, 2);
    expect(tts.wireKind, TtsCacheStorageOwner.kWireKind);
    expect(
      usage[StorageCategoryId.database]!.entries,
      isEmpty,
      reason: '登记到别的类目的 support 区域不再出现在「数据库」里',
    );
    // 一键清缓存只收「删除 = 删路径」的纯缓存：朗读缓存（重新合成要花额度）与插图索引
    // （删除要持它的目录锁）都不在里面。
    expect(
      <String>{
        for (final StorageEntryUsage e in buildStorageCacheClearPlan(
          usage.values,
        ).entries)
          e.label,
      },
      <String>{'cache/scratch.tmp'},
    );

    // 插图索引的删除走缓存自己的清空原语：缓存文件没了，锁文件还在。
    final StorageEntryDeleteOutcome epubOutcome = await deleteStorageEntry(
      epub,
    );
    expect(epubOutcome.failure, isNull);
    expect(epubOutcome.changed, isTrue);
    expect(
      File(p.join(support.path, 'epub_image_index', 'abc.json')).existsSync(),
      isFalse,
    );
    expect(
      File(p.join(support.path, 'epub_image_index', '.lock')).existsSync(),
      isTrue,
    );

    // 删除走缓存自己的清空原语，不是裸删路径。
    final StorageEntryDeleteOutcome outcome = await deleteStorageEntry(tts);
    expect(outcome.failure, isNull);
    expect(cleared, 1);
    expect(
      File(p.join(support.path, 'tts_cache', 'k1.audio')).existsSync(),
      true,
    );
  });

  test('没有接朗读缓存所有者时，缓存目录只读（删除只经所有者的清空原语，不许裸删）', () async {
    writeFile(p.join(support.path, 'tts_cache', 'k1.audio'), 95);
    final StorageCategoryUsage cacheUsage = (await scan(
      service(),
    ))[StorageCategoryId.cache]!;
    expect(
      entryOf(cacheUsage, 'tts_cache/k1.audio').deletability,
      StorageEntryDeletability.no,
    );
  });

  test('朗读缓存有句子被钉着时不让清', () async {
    writeFile(p.join(support.path, 'tts_cache', 'k1.audio'), 95);
    bool pinned = true;
    int cleared = 0;
    final StreamController<void> pins = StreamController<void>.broadcast();
    addTearDown(pins.close);
    final StorageCategoryUsage cacheUsage = (await scan(
      service(),
      subsystemOwners: <StorageAreaOwner>[
        TtsCacheStorageOwner(
          clear: () async => cleared++,
          inUse: () => pinned,
          inUseChanges: () => pins.stream,
        ),
      ],
    ))[StorageCategoryId.cache]!;
    final StorageEntryUsage tts = cacheUsage.entries.single;
    expect(tts.owner.deleteBlock!.reasonOf(tts), isNotNull);
    final StorageEntryDeleteOutcome blocked = await deleteStorageEntry(tts);
    expect(blocked.failure, isNotNull);
    expect(blocked.changed, false);
    expect(cleared, 0);

    // 放开最后一句时所有者发变化事件，页面据此重建这一行（不必等重新扫描）。
    final Future<void> changed = tts.owner.deleteBlock!.changes!.first;
    pinned = false;
    pins.add(null);
    await changed;
    expect(tts.owner.deleteBlock!.reasonOf(tts), isNull);
    expect((await deleteStorageEntry(tts)).failure, isNull);
    expect(cleared, 1);
  });

  group('本地语音合成引擎', () {
    late String installed;
    late bool busy;
    late bool owned;
    late int removed;
    late StreamController<void> engineChanges;

    setUp(() {
      engineChanges = StreamController<void>.broadcast();
      addTearDown(engineChanges.close);
      installed = p.join(support.path, 'gpt_sovits', 'fushi-gpt-sovits');
      busy = false;
      owned = true;
      removed = 0;
      writeFile(p.join(installed, 'runtime', 'python.exe'), 900);
      // 同一个安装根里引擎不认识的东西（用户自己放的模型）。
      writeFile(p.join(support.path, 'gpt_sovits', 'my-voice', 'a.ckpt'), 50);
    });

    LocalTtsEnginesStorageOwner owner({String? dir}) =>
        LocalTtsEnginesStorageOwner(
          engines: () => <LocalTtsEngineRef>[
            LocalTtsEngineRef(
              label: 'GPT-SoVITS',
              installDir: () => dir ?? installed,
              canDeleteFiles: () => owned,
              isBusy: () => busy,
              busyChanges: () => engineChanges.stream,
              remove: () async {
                removed++;
                Directory(installed).deleteSync(recursive: true);
              },
            ),
          ],
        );

    test('装在默认位置的引擎是一条可删明细，安装根里别的东西仍只读', () async {
      final StorageCategoryUsage models = (await scan(
        service(),
        subsystemOwners: <StorageAreaOwner>[owner()],
      ))[StorageCategoryId.models]!;
      expect(models.bytes, 950);
      final StorageEntryUsage engine = entryOf(models, 'GPT-SoVITS');
      expect(engine.bytes, 900);
      expect(engine.deletability, StorageEntryDeletability.confirm);
      expect(engine.wireKind, LocalTtsEnginesStorageOwner.kWireKind);
      expect(entryOf(models, 'gpt_sovits/my-voice').deletable, false);
      expect(models.entries, hasLength(2));

      // 删除 = 引擎自己的卸载原语。
      final StorageEntryDeleteOutcome outcome = await deleteStorageEntry(
        engine,
      );
      expect(outcome.failure, isNull);
      expect(removed, 1);
      expect(
        File(
          p.join(support.path, 'gpt_sovits', 'my-voice', 'a.ckpt'),
        ).existsSync(),
        true,
      );
    });

    test('服务在跑 / 正在安装时不让删', () async {
      final StorageCategoryUsage models = (await scan(
        service(),
        subsystemOwners: <StorageAreaOwner>[owner()],
      ))[StorageCategoryId.models]!;
      final StorageEntryUsage engine = entryOf(models, 'GPT-SoVITS');
      // 服务起来时引擎发变化通知，所有者把它转成 deleteBlock.changes，页面据此重建这一行。
      final Future<void> changed = engine.owner.deleteBlock!.changes!.first;
      busy = true;
      engineChanges.add(null);
      await changed;
      expect(engine.owner.deleteBlock!.reasonOf(engine), isNotNull);
      final StorageEntryDeleteOutcome outcome = await deleteStorageEntry(
        engine,
      );
      expect(outcome.failure, isNotNull);
      expect(outcome.changed, false);
      expect(removed, 0);
      expect(Directory(installed).existsSync(), true);
    });

    test('用户接进来的目录（引擎不肯删文件）不放开删除', () async {
      owned = false;
      final StorageCategoryUsage models = (await scan(
        service(),
        subsystemOwners: <StorageAreaOwner>[owner()],
      ))[StorageCategoryId.models]!;
      expect(
        entryOf(models, 'gpt_sovits/fushi-gpt-sovits').deletable,
        false,
        reason: '没人认领 → 按安装根的区域登记只读',
      );
    });

    test('装在数据目录之外的引擎不占应用空间，不出现', () async {
      final Directory elsewhere = Directory(p.join(tempRoot.path, 'd-drive'))
        ..createSync();
      final StorageCategoryUsage models = (await scan(
        service(),
        subsystemOwners: <StorageAreaOwner>[
          owner(dir: p.join(elsewhere.path, 'fushi-gpt-sovits')),
        ],
      ))[StorageCategoryId.models]!;
      expect(models.entries.every((StorageEntryUsage e) => !e.deletable), true);
      expect(
        models.entries.any((StorageEntryUsage e) => e.label == 'GPT-SoVITS'),
        false,
      );
    });
  });

  group('平台 support 目录（数据根搬走以后不随根走）', () {
    late Directory platform;

    setUp(() {
      platform = Directory(p.join(tempRoot.path, 'platform'))..createSync();
      writeFile(p.join(platform.path, 'logs', 'error.log'), 40);
      writeFile(p.join(platform.path, 'camera', 'shot.jpg'), 60);
      // 平台目录里没登记的东西（搬走数据根后留下的旧库等）不归存储页管。
      writeFile(p.join(platform.path, 'stray.bin'), 999);
      writeFile(p.join(support.path, 'fushi.db'), 10);
    });

    test('与 support 根不是同一个目录：登记过的区域各归各的类目，只读', () async {
      final Map<StorageCategoryId, StorageCategoryUsage> usage = await scan(
        service(platformSupport: platform),
      );
      final StorageCategoryUsage database = usage[StorageCategoryId.database]!;
      expect(
        <String>{for (final StorageEntryUsage e in database.entries) e.label},
        <String>{'support/fushi.db', 'logs/error.log'},
      );
      final StorageCategoryUsage cacheUsage = usage[StorageCategoryId.cache]!;
      final StorageEntryUsage shot = entryOf(cacheUsage, 'camera/shot.jpg');
      expect(shot.deletable, false, reason: '制卡暂存登记为不可删');
      expect(
        usage.values.fold<int>(
          0,
          (int s, StorageCategoryUsage u) => s + u.bytes,
        ),
        110,
      );
    });

    test('平台目录下登记成区域的单个状态文件也算得进来（它自己就是唯一的子项），只读', () async {
      writeFile(p.join(platform.path, 'shared_preferences.json'), 25);
      writeFile(p.join(platform.path, 'fushi-browser-extension', 'm.json'), 5);
      final Map<StorageCategoryId, StorageCategoryUsage> usage = await scan(
        service(platformSupport: platform),
      );
      final StorageCategoryUsage database = usage[StorageCategoryId.database]!;
      expect(
        <String, int>{
          for (final StorageEntryUsage e in database.entries) e.label: e.bytes,
        },
        <String, int>{
          'support/fushi.db': 10,
          'logs/error.log': 40,
          'shared_preferences.json': 25,
          'fushi-browser-extension/m.json': 5,
        },
      );
      expect(
        database.entries.every((StorageEntryUsage e) => !e.deletable),
        true,
      );
    });

    test('与 support 根是同一个目录（默认数据根）：不重复计数', () async {
      final Map<StorageCategoryId, StorageCategoryUsage> usage = await scan(
        StorageUsageService(
          documentsRoot: () async => docs,
          supportRoot: () async => platform,
          cacheRoots: () async => <Directory>[cache],
          documentsRootIsFushiOwned: () async => true,
          sharedDocumentsRoots: () async => const <Directory>[],
        ),
      );
      expect(
        <String>{
          for (final StorageEntryUsage e
              in usage[StorageCategoryId.database]!.entries)
            e.label,
        },
        <String>{'platform/logs', 'platform/stray.bin'},
      );
      expect(
        entryOf(usage[StorageCategoryId.cache]!, 'camera/shot.jpg').deletable,
        false,
      );
      expect(
        usage.values.fold<int>(
          0,
          (int s, StorageCategoryUsage u) => s + u.bytes,
        ),
        40 + 60 + 999,
      );
    });
  });

  test('登记表里没有两个区域抢同一个磁盘位置（平台 support 与 support 可能重合）', () {
    final Map<String, String> seen = <String, String>{};
    for (final StorageArea a in kAppStorageAreas.areas) {
      if (a.root != StorageRootId.support &&
          a.root != StorageRootId.platformSupport) {
        continue;
      }
      final String key = a.topLevelName.toLowerCase();
      expect(seen[key], isNull, reason: '${a.id} 与 ${seen[key]} 在默认数据根下是同一个目录');
      seen[key] = a.id;
    }
  });
}
