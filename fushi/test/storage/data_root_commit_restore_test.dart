import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/startup/durable_shared_preferences.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show commitCustomDataRootForTesting;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// 桌面用的偏好存储写文件失败时只返回 false，内存缓存里的新值不撤；之后任何一次成功的写入
/// 都会把整个缓存（含那个新值）写进磁盘。提交 `data_root` 失败必须把旧值写回去，否则下次
/// 启动指向已经回滚、空着的新根。
void main() {
  const String rootKey = 'flutter.${AppPaths.dataRootPrefKey}';
  late SharedPreferencesStorePlatform original;
  late Directory tmp;
  late File file;

  setUp(() {
    original = SharedPreferencesStorePlatform.instance;
    tmp = Directory.systemTemp.createTempSync('fushi_commit_restore_');
    file = File(p.join(tmp.path, 'shared_preferences.json'));
  });
  tearDown(() {
    SharedPreferencesStorePlatform.instance = original;
    SharedPreferences.resetStatic();
    tmp.deleteSync(recursive: true);
  });

  Future<SharedPreferences> open() {
    SharedPreferencesStorePlatform.instance =
        DurableFileSharedPreferencesStore.at(file);
    SharedPreferences.resetStatic();
    return SharedPreferences.getInstance();
  }

  Object? onDisk() => (jsonDecode(file.readAsStringSync()) as Map)[rootKey];

  for (final String? previous in <String?>['/old/root', null]) {
    test(
      '写 data_root 失败 → 复原成 ${previous ?? '未设置'}，之后的偏好写入不会把新根带进磁盘',
      () async {
        file.writeAsStringSync(
          jsonEncode(<String, Object>{rootKey: ?previous}),
        );
        final SharedPreferences sp = await open();
        // 临时文件的位置被一个目录占着：原子写必失败。
        final Directory blocker = Directory('${file.path}.tmp')..createSync();

        await expectLater(
          commitCustomDataRootForTesting(sp, '/new/root'),
          throwsA(isA<DataRootMigrationException>()),
        );
        expect(sp.getString(AppPaths.dataRootPrefKey), previous);

        blocker.deleteSync();
        expect(await sp.setBool('anything_else', true), isTrue);
        expect(onDisk(), previous);
      },
    );
  }

  test('写成功 → 新根落盘', () async {
    final SharedPreferences sp = await open();
    await commitCustomDataRootForTesting(sp, '/new/root');
    expect(onDisk(), '/new/root');
  });
}
