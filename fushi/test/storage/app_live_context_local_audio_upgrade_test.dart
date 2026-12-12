import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi/src/storage/app_layout_step.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../packages/fushi_core/test/migration_v183/support/fixture_sql.dart';
import '../helpers/test_storage_roots.dart';

/// 上一个正式版 v3.4.2（schema 182）的入库冻结 fixture（`fushi_core` 的 v183 迁移夹具同一份；
/// `flutter test` 在 `fushi/` 包根跑，按工作目录定位）。
final File _v182Fixture = File(
  p.join(
    '..',
    'packages',
    'fushi_core',
    'test',
    'fixtures',
    'v182_release.sql',
  ),
);

/// 本机库用 `AppDatabaseHostContexts.live` 升级 v182 → v183 而**不跑宿主步骤**（Android
/// `:popup` 先于主进程开库的情形：它会执行 v183 库段，但不跑 `d2/layout_app`）：support 顶层
/// 本地发音库副本的值必须仍指文件实际所在的地方。改值与搬文件只在宿主步骤里、同一个提交点
/// 发生（设计 §2.5）；之后主进程跑宿主步骤，值与文件一起到库目录。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Directory support;
  late String copyName;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('fushi-live-local-audio-');
    // 平台目录落在本用例的临时目录（设了隔离测试根 `FUSHI_TEST_ROOT` 时 AppPaths 先用测试根）。
    AppPaths.debugResetDocumentsLayoutCache();
    AppPaths.debugDataRootReader = () async => '';
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async => switch (call.method) {
            'getApplicationDocumentsDirectory' => p.join(
              temp.path,
              'Documents',
            ),
            'getApplicationSupportDirectory' => p.join(temp.path, 'Support'),
            'getTemporaryDirectory' => p.join(temp.path, 'Temp'),
            'getApplicationCacheDirectory' => p.join(temp.path, 'Cache'),
            _ => null,
          },
        );
    support = await AppPaths.rootDirectory(StorageRootId.support);
    support.createSync(recursive: true);
    // 测试根可能被同批别的测试文件共用：副本名按本进程与时刻取，用完删。
    copyName = 'local_audio_$pid${DateTime.now().microsecondsSinceEpoch}.db';
  });

  tearDown(() {
    AppPaths.debugDataRootReader = null;
    AppPaths.debugResetDocumentsLayoutCache();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    for (final String path in <String>[
      p.join(support.path, copyName),
      p.join(support.path, 'local_audio', copyName),
    ]) {
      final File file = File(path);
      if (file.existsSync()) file.deleteSync();
    }
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  /// 还原 v182 fixture 到 `<temp>/db/fushi.db`，把本地发音库清单改成本机 support 顶层的副本
  /// （v182 复制模式导入的样子），返回库目录。
  Directory materializeLocalV182() {
    final Directory dir = Directory(p.join(temp.path, 'db'))..createSync();
    final sqlite.Database db = sqlite.sqlite3.open(
      p.join(dir.path, fushiDatabaseFileName),
    );
    try {
      loadDump(db, _v182Fixture.readAsStringSync());
      db.execute(
        "UPDATE preferences SET value = ? WHERE key = 'local_audio_dbs'",
        <Object?>[
          's:${jsonEncode(<Map<String, Object?>>[
            <String, Object?>{'path': p.join(support.path, copyName), 'displayName': 'Forvo', 'enabled': true},
          ])}',
        ],
      );
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      db.close();
    }
    File(p.join(support.path, copyName)).writeAsStringSync('audio');
    return dir;
  }

  Future<String> storedCopyPath(FushiDatabase db) async {
    final String raw = (await db.getPref('local_audio_dbs'))!;
    final List<dynamic> list =
        jsonDecode(PrefCodec.decode<String>(raw, '')) as List<dynamic>;
    return (list.single as Map<String, dynamic>)['path'] as String;
  }

  test('popup 用 live 上下文升级、不跑宿主步骤：本地发音库的值仍解析到有文件的地方；'
      '主进程跑完 d2/layout_app 后值与文件一起到库目录', () async {
    final Directory dbDir = materializeLocalV182();
    rootRegistry.reset();
    rootRegistry.registerRoots(await AppDatabaseHostContexts.liveRoots());
    addTearDown(restoreEmptyTestStorageRoots);

    final FushiDatabase popup = FushiDatabase(
      dbDir.path,
      hostContext: AppDatabaseHostContexts.live,
      isMainProcess: false,
    );
    final String afterUpgrade;
    try {
      afterUpgrade = await storedCopyPath(popup);
    } finally {
      await popup.close();
    }
    expect(afterUpgrade, 'fushi-root://support/$copyName');
    final String? resolved = rootRegistry.tryResolve(
      StoredPath.parse(afterUpgrade),
    );
    expect(resolved, isNotNull);
    expect(
      File(resolved!).existsSync(),
      isTrue,
      reason: '宿主步骤没跑、文件还在 support 顶层，值不能先指到库目录',
    );

    // 主进程：宿主步骤在账本事务里改值，然后搬文件。
    final FushiDatabase main = FushiDatabase(
      dbDir.path,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      final AppLayoutStep step = AppLayoutStep(
        supportDirectory: support,
        platformSupportDirectory: Directory(p.join(temp.path, 'platform')),
        removeRetiredIconPathPref: () async {},
      );
      await step.prepare();
      await main.transaction(() => step.apply(main));
      await step.finish();
      final String moved = await storedCopyPath(main);
      expect(moved, 'fushi-root://support/local_audio/$copyName');
      expect(
        File(
          rootRegistry.tryResolve(StoredPath.parse(moved))!,
        ).readAsStringSync(),
        'audio',
      );
    } finally {
      await main.close();
    }
  });
}
